import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../domain/ai_provider.dart';
import 'ai_adapters.dart';

/// Minimal secret storage so tests never touch the real Android Keystore.
abstract class AiSecretStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Android Keystore-backed storage (encrypted shared preferences).
class FlutterSecureAiStorage implements AiSecretStorage {
  FlutterSecureAiStorage([
    this._storage = const FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
    ),
  ]);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Persists one connection per provider plus its API key. Keys are never
/// serialized into [AiConnection] or project files.
class AiCredentialsStore {
  AiCredentialsStore(this._storage);

  final AiSecretStorage _storage;
  static const _prefix = 'editors_pro.ai.connection.v1.';
  static const _defaultKey = 'editors_pro.ai.default.v1';

  String _keyFor(AiProviderId provider) => '$_prefix${provider.name}';

  Future<AiConnection?> load(AiProviderId provider) async {
    final stored = await _storage.read(_keyFor(provider));
    if (stored == null) return null;
    try {
      final doc = jsonDecode(stored);
      if (doc is! Map) return null;
      return AiConnection.fromJson(provider, doc.cast<String, Object?>());
    } on FormatException {
      // Corrupt credentials have no authority; treat as disconnected.
      return null;
    }
  }

  Future<Map<AiProviderId, AiConnection>> loadAll() async {
    final result = <AiProviderId, AiConnection>{};
    for (final provider in AiProviderId.values) {
      final connection = await load(provider);
      if (connection != null) result[provider] = connection;
    }
    return result;
  }

  Future<String?> readKey(AiProviderId provider) async {
    final stored = await _storage.read(_keyFor(provider));
    if (stored == null) return null;
    try {
      final doc = jsonDecode(stored);
      return doc is Map && doc['key'] is String ? doc['key'] as String : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> save(
    AiConnection connection, {
    required String apiKey,
  }) async {
    final key = apiKey.trim();
    if (connection.provider.requiresKey && !_plausibleKey(key)) {
      throw const FormatException('Enter a valid API key.');
    }
    final baseUrl = connection.baseUrl.trim();
    final uri = Uri.tryParse(baseUrl);
    if (baseUrl.isEmpty || uri == null || !uri.hasScheme) {
      throw const FormatException('Enter a valid base URL.');
    }
    if (uri.scheme != 'https' && !_isLocal(uri)) {
      throw const FormatException(
          'Remote AI endpoints must use HTTPS. HTTP is allowed only for local endpoints.');
    }
    await _storage.write(
      _keyFor(connection.provider),
      jsonEncode({...connection.toJson(), 'key': key}),
    );
  }

  Future<void> remove(AiProviderId provider) =>
      _storage.delete(_keyFor(provider));

  Future<AiProviderId?> readDefaultProvider() async {
    final name = await _storage.read(_defaultKey);
    for (final provider in AiProviderId.values) {
      if (provider.name == name) return provider;
    }
    return null;
  }

  Future<void> setDefaultProvider(AiProviderId? provider) async {
    if (provider == null) {
      await _storage.delete(_defaultKey);
    } else {
      await _storage.write(_defaultKey, provider.name);
    }
  }

  /// Local inference endpoints are explicitly allowed over plain HTTP.
  static bool _isLocal(Uri uri) {
    final host = uri.host;
    return host == 'localhost' || host == '127.0.0.1' || host == '::1' ||
        host.endsWith('.local') || host.startsWith('192.168.') ||
        host.startsWith('10.') || host.startsWith('172.16.');
  }

  static bool _plausibleKey(String key) =>
      key.length >= 8 &&
      key.length <= 512 &&
      !key.contains(RegExp(r'\s')) &&
      RegExp(r'^[A-Za-z0-9_\-.:/+=]+$').hasMatch(key);
}

/// Result of a real connection attempt.
class AiConnectionTestResult {
  const AiConnectionTestResult({
    required this.ok,
    required this.message,
    this.models = const [],
    this.error,
  });

  final bool ok;
  final String message;
  final List<AiModel> models;
  final AiErrorKind? error;
}

/// Validates credentials against the provider and, where supported, discovers
/// models. Success is only reported when the provider actually answered.
class AiConnectionTester {
  const AiConnectionTester();

  Future<AiConnectionTestResult> test({
    required AiConnection connection,
    required String apiKey,
    http.Client Function()? createClient,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final uri = Uri.tryParse(connection.baseUrl);
    if (uri == null || !uri.hasScheme) {
      return const AiConnectionTestResult(
          ok: false, message: 'Enter a valid base URL.');
    }
    if (uri.scheme != 'https' &&
        !AiCredentialsStore._isLocal(uri) &&
        connection.provider != AiProviderId.custom) {
      return const AiConnectionTestResult(
          ok: false,
          message: 'Remote endpoints must use HTTPS.');
    }
    if (connection.provider.requiresKey && apiKey.trim().isEmpty) {
      return const AiConnectionTestResult(
          ok: false,
          message: 'Enter an API key first.',
          error: AiErrorKind.auth);
    }
    final client = (createClient ?? http.Client.new)();
    try {
      final models = await adapterFor(connection.provider)
          .listModels(
            client: client,
            connection: connection,
            apiKey: apiKey.trim(),
            timeout: timeout,
          )
          .timeout(timeout);
      return AiConnectionTestResult(
        ok: true,
        message: models.isEmpty
            ? 'Connected. No models were listed; enter one manually.'
            : 'Connected. ${models.length} models available.',
        models: models,
      );
    } on AiRequestException catch (error) {
      return AiConnectionTestResult(
          ok: false, message: error.message, error: error.kind);
    } on TimeoutException {
      return const AiConnectionTestResult(
          ok: false,
          message: 'The provider timed out.',
          error: AiErrorKind.timeout);
    } catch (error) {
      return AiConnectionTestResult(
          ok: false,
          message: 'Connection failed: $error',
          error: AiErrorKind.badResponse);
    } finally {
      client.close();
    }
  }
}
