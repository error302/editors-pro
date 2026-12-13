import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../../features/ai/domain/ai_provider.dart';
import '../../features/ai/providers/ai_providers.dart';

/// The SmartEdit/PhotoLab credential (saved in SmartEdit settings)
/// wins; otherwise fall back to the OpenAI connection registered on
/// the AI Connections screen, so connecting there actually enables
/// SmartEdit/PhotoLab instead of dead-ending in a separate registry.
final openAiEditClientProvider = Provider((ref) {
  final store = ref.watch(aiCredentialsStoreProvider);
  return OpenAiEditClient(fallbackCredentials: () async {
    final connections = await store.loadAll();
    final connection = connections[AiProviderId.openai];
    final model = connection?.model;
    if (model == null) return null;
    final key = await store.readKey(AiProviderId.openai);
    if (key == null || key.isEmpty) return null;
    return (model: model, key: key);
  });
});

/// Optional BYOK requests use the provider's fixed HTTPS endpoint.
class OpenAiEditClient {
  OpenAiEditClient({
    FlutterSecureStorage storage = const FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
    ),
    http.Client Function() createClient = http.Client.new,
    Future<({String model, String key})?> Function()? fallbackCredentials,
  })  : _storage = storage,
        _createClient = createClient,
        _fallbackCredentials = fallbackCredentials;

  // Keep the original storage key so configured PhotoLab accounts migrate.
  static const _credentialKey = 'editors_pro.openai.photo.v1';
  static final _endpoint = Uri.https('api.openai.com', '/v1/responses');
  static const _timeout = Duration(seconds: 20);
  static final _modelPattern = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,99}$');
  static final _keyPattern = RegExp(r'^[a-zA-Z0-9_-]{16,512}$');
  final FlutterSecureStorage _storage;
  final http.Client Function() _createClient;
  final Future<({String model, String key})?> Function()? _fallbackCredentials;

  Future<String?> configuredModel() async => (await _credentials())?.model;

  Future<void> save({required String model, required String apiKey}) {
    final normalizedModel = model.trim();
    final normalizedKey = apiKey.trim();
    if (!_modelPattern.hasMatch(normalizedModel) ||
        !_keyPattern.hasMatch(normalizedKey)) {
      throw const FormatException('Enter a valid OpenAI model ID and API key.');
    }
    return _storage.write(
      key: _credentialKey,
      value: jsonEncode({'model': normalizedModel, 'key': normalizedKey}),
    );
  }

  Future<void> forget() => _storage.delete(key: _credentialKey);

  Future<({String model, String key})?> _credentials() async {
    final stored = await _storage.read(key: _credentialKey);
    if (stored == null) {
      final fallback = await _fallbackCredentials?.call();
      if (fallback != null &&
          _modelPattern.hasMatch(fallback.model) &&
          _keyPattern.hasMatch(fallback.key)) {
        return fallback;
      }
      return null;
    }
    try {
      final doc = jsonDecode(stored);
      if (doc is Map<String, dynamic> &&
          doc['key'] is String &&
          doc['model'] is String) {
        final model = doc['model'] as String;
        final key = doc['key'] as String;
        if (_modelPattern.hasMatch(model) && _keyPattern.hasMatch(key)) {
          return (model: model, key: key);
        }
      }
    } on FormatException {
      // A corrupted credential has no authority to make a network request.
    }
    return null;
  }

  Future<String> request({
    required String schemaName,
    required Map<String, Object> schema,
    required String instructions,
    required Map<String, Object> input,
    String? expectedModel,
  }) async {
    final credentials = await _credentials();
    if (credentials == null) {
      throw const OpenAiEditException(
          'Connect your OpenAI account in SmartEdit settings first.');
    }
    if (expectedModel != null && credentials.model != expectedModel) {
      throw const OpenAiEditException(
          'The OpenAI model changed. Confirm the request again.');
    }
    final client = _createClient();
    try {
      return await _send(
        client,
        credentials,
        schemaName: schemaName,
        schema: schema,
        instructions: instructions,
        input: input,
      ).timeout(_timeout);
    } on TimeoutException {
      throw const OpenAiEditException(
          'OpenAI timed out. Try again when the connection is stable.');
    } on http.ClientException {
      throw const OpenAiEditException('Could not connect to OpenAI.');
    } on FormatException {
      throw const OpenAiEditException(
          'OpenAI did not return a valid proposal.');
    } finally {
      client.close();
    }
  }

  Future<String> _send(
    http.Client client,
    ({String model, String key}) credentials, {
    required String schemaName,
    required Map<String, Object> schema,
    required String instructions,
    required Map<String, Object> input,
  }) async {
    final request = http.Request('POST', _endpoint)
      ..followRedirects = false
      ..headers.addAll({
        'authorization': 'Bearer ${credentials.key}',
        'content-type': 'application/json',
      })
      ..body = jsonEncode({
        'model': credentials.model,
        'store': false,
        'max_output_tokens': 400,
        'instructions': instructions,
        'input': jsonEncode(input),
        'text': {
          'format': {
            'type': 'json_schema',
            'name': schemaName,
            'strict': true,
            'schema': schema,
          },
        },
      });
    final response = await client.send(request);
    if (response.statusCode != 200) {
      final message = switch (response.statusCode) {
        401 || 403 => 'OpenAI declined the API key or model access.',
        429 => 'OpenAI reported a rate or billing limit.',
        _ => 'OpenAI could not complete the request.',
      };
      throw OpenAiEditException(message);
    }
    final bytes = <int>[];
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > 64 * 1024) {
        throw const FormatException('Provider response is too large.');
      }
      bytes.addAll(chunk);
    }
    final body = jsonDecode(utf8.decode(bytes));
    if (body is! Map<String, dynamic> ||
        body['status'] != 'completed' ||
        body['output'] is! List<dynamic>) {
      throw const FormatException('Provider response is incomplete.');
    }
    final messages = <String>[];
    for (final item in body['output'] as List<dynamic>) {
      if (item is! Map<String, dynamic> ||
          item['type'] != 'message' ||
          item['role'] != 'assistant' ||
          item['content'] is! List<dynamic>) {
        continue;
      }
      for (final part in item['content'] as List<dynamic>) {
        if (part is Map<String, dynamic> &&
            part['type'] == 'output_text' &&
            part['text'] is String) {
          messages.add(part['text'] as String);
        }
      }
    }
    if (messages.length != 1)
      throw const FormatException('Provider returned no single edit plan.');
    return messages.single;
  }
}

class OpenAiEditException implements Exception {
  const OpenAiEditException(this.message);

  final String message;

  @override
  String toString() => message;
}
