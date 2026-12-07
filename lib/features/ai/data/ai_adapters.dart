import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../domain/ai_provider.dart';

/// Kinds of AI request failures the UI can explain honestly.
enum AiErrorKind {
  auth,
  quota,
  rateLimit,
  timeout,
  network,
  badResponse,
  unsupported,
  cancelled,
}

class AiRequestException implements Exception {
  const AiRequestException(this.kind, this.message);
  final AiErrorKind kind;
  final String message;
  @override
  String toString() => message;
}

/// What the AI is asked to do.
class AiPrompt {
  const AiPrompt({
    required this.instructions,
    this.input = '',
    this.jsonSchema,
  });

  final String instructions;
  final String input;

  /// Optional JSON schema; adapters that support native structured output use
  /// it, others are instructed to answer with JSON and the caller validates.
  final Map<String, Object>? jsonSchema;
}

/// One wire-format family. Each adapter owns its authentication, endpoint and
/// response parsing; nothing is assumed to be shared.
abstract class AiAdapter {
  const AiAdapter();

  /// Capabilities this adapter can genuinely perform (independent of model).
  Set<AiCapability> get supportedCapabilities;

  /// Fetch available models. Throws [AiRequestException] on failure.
  Future<List<AiModel>> listModels({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    Duration timeout,
  });

  /// Run one text/structured request. Adapters that cannot perform inference
  /// throw [AiErrorKind.unsupported].
  Future<String> complete({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    required AiPrompt prompt,
    Duration timeout,
  });
}

/// Resolves the adapter for a provider's wire format.
AiAdapter adapterFor(AiProviderId provider) {
  switch (provider.apiStyle) {
    case AiApiStyle.openAiCompatible:
    case AiApiStyle.huggingFace:
      return const OpenAiCompatibleAdapter();
    case AiApiStyle.gemini:
      return const GeminiAdapter();
    case AiApiStyle.anthropic:
      return const AnthropicAdapter();
    case AiApiStyle.replicate:
      return const ReplicateAdapter();
    case AiApiStyle.fal:
      return const FalAdapter();
  }
}

/// Shared HTTP error interpretation: never reports a failure as success.
Never _throwHttpError(http.Response response, String provider) {
  final body = _shortBody(response.body);
  final kind = switch (response.statusCode) {
    401 || 403 => AiErrorKind.auth,
    402 => AiErrorKind.quota,
    429 => AiErrorKind.rateLimit,
    404 => AiErrorKind.badResponse,
    400 || 422 => AiErrorKind.badResponse,
    _ => AiErrorKind.badResponse,
  };
  final message = switch (kind) {
    AiErrorKind.auth => '$provider rejected the API key.',
    AiErrorKind.quota => '$provider reports no remaining quota or billing.',
    AiErrorKind.rateLimit => '$provider is rate limiting. Try again shortly.',
    AiErrorKind.badResponse =>
      '$provider returned HTTP ${response.statusCode}.',
    _ => '$provider request failed.',
  };
  throw AiRequestException(
      kind, body.isEmpty ? message : '$message $body');
}

String _shortBody(String body) {
  final trimmed = body.trim();
  return trimmed.length > 200 ? '${trimmed.substring(0, 200)}…' : trimmed;
}

Future<http.Response> _send(
  http.Client client,
  http.BaseRequest request,
  Duration timeout,
) async {
  try {
    final streamed = await client.send(request).timeout(timeout);
    return await http.Response.fromStream(streamed).timeout(timeout);
  } on TimeoutException {
    throw const AiRequestException(
        AiErrorKind.timeout, 'The AI provider timed out.');
  } on http.ClientException catch (error) {
    throw AiRequestException(
        AiErrorKind.network, 'Could not reach the AI provider: ${error.message}');
  }
}

/// OpenAI's `/chat/completions` and `/models` format. Used by OpenAI,
/// OpenRouter, Groq, DeepSeek, xAI, Mistral, Together, Fireworks, DeepInfra,
/// Ollama and custom endpoints; each keeps its own base URL and key.
class OpenAiCompatibleAdapter extends AiAdapter {
  const OpenAiCompatibleAdapter();

  @override
  Set<AiCapability> get supportedCapabilities => const {
        AiCapability.textGeneration,
        AiCapability.structuredOutputs,
        AiCapability.toolCalling,
      };

  Uri _url(AiConnection connection, String path) {
    final base = connection.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base$path');
  }

  @override
  Future<List<AiModel>> listModels({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final request = http.Request('GET', _url(connection, '/models'))
      ..headers.addAll({
        if (apiKey.isNotEmpty) 'authorization': 'Bearer $apiKey',
        'accept': 'application/json',
      });
    final response = await _send(client, request, timeout);
    if (response.statusCode != 200) {
      _throwHttpError(response, connection.provider.label);
    }
    final decoded = _decodeJson(response.body, connection.provider.label);
    final raw = decoded['data'];
    if (raw is! List) {
      throw AiRequestException(AiErrorKind.badResponse,
          '${connection.provider.label} returned an unexpected model list.');
    }
    final models = <AiModel>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final id = item['id'];
      if (id is! String || id.isEmpty) continue;
      models.add(AiModel(
        id: id,
        displayName: item['name'] as String?,
        capabilities: _capabilitiesFromMetadata(item),
      ));
    }
    models.sort((a, b) => a.id.compareTo(b.id));
    return models;
  }

  /// OpenRouter (and some gateways) expose modality metadata; trust only what
  /// is actually declared.
  Set<AiCapability> _capabilitiesFromMetadata(Map<dynamic, dynamic> item) {
    final caps = <AiCapability>{AiCapability.textGeneration};
    final architecture = item['architecture'];
    final modalities = architecture is Map ? architecture['input_modalities'] : null;
    if (modalities is List) {
      for (final modality in modalities) {
        if (modality == 'image') caps.add(AiCapability.imageUnderstanding);
        if (modality == 'audio') caps.add(AiCapability.audioUnderstanding);
        if (modality == 'video') caps.add(AiCapability.videoUnderstanding);
      }
    }
    return caps;
  }

  @override
  Future<String> complete({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    required AiPrompt prompt,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final model = connection.model;
    if (model == null || model.isEmpty) {
      throw const AiRequestException(
          AiErrorKind.unsupported, 'Choose a model for this provider first.');
    }
    final body = <String, Object>{
      'model': model,
      'messages': [
        {'role': 'system', 'content': prompt.instructions},
        {'role': 'user', 'content': prompt.input},
      ],
      'temperature': 0.2,
      if (prompt.jsonSchema != null)
        'response_format': {
          'type': 'json_schema',
          'json_schema': {
            'name': 'editors_pro_response',
            'schema': prompt.jsonSchema!,
            'strict': true,
          },
        },
    };
    final request = http.Request('POST', _url(connection, '/chat/completions'))
      ..headers.addAll({
        if (apiKey.isNotEmpty) 'authorization': 'Bearer $apiKey',
        'content-type': 'application/json',
        'accept': 'application/json',
      })
      ..body = jsonEncode(body);
    final response = await _send(client, request, timeout);
    if (response.statusCode != 200) {
      _throwHttpError(response, connection.provider.label);
    }
    final decoded = _decodeJson(response.body, connection.provider.label);
    final choices = decoded['choices'];
    final first = choices is List && choices.isNotEmpty ? choices.first : null;
    final message = first is Map ? first['message'] : null;
    final content = message is Map ? message['content'] : null;
    if (content is! String || content.trim().isEmpty) {
      throw AiRequestException(AiErrorKind.badResponse,
          '${connection.provider.label} returned no text.');
    }
    return content;
  }
}

/// Google Gemini `generateContent` format (key in the query string).
class GeminiAdapter extends AiAdapter {
  const GeminiAdapter();

  @override
  Set<AiCapability> get supportedCapabilities => const {
        AiCapability.textGeneration,
        AiCapability.structuredOutputs,
        AiCapability.imageUnderstanding,
        AiCapability.videoUnderstanding,
        AiCapability.audioUnderstanding,
      };

  Uri _url(AiConnection connection, String path, String apiKey) {
    final base = connection.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base$path').replace(queryParameters: {'key': apiKey});
  }

  @override
  Future<List<AiModel>> listModels({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final request = http.Request('GET', _url(connection, '/models', apiKey));
    final response = await _send(client, request, timeout);
    if (response.statusCode != 200) {
      _throwHttpError(response, connection.provider.label);
    }
    final decoded = _decodeJson(response.body, connection.provider.label);
    final raw = decoded['models'];
    if (raw is! List) {
      throw AiRequestException(AiErrorKind.badResponse,
          '${connection.provider.label} returned an unexpected model list.');
    }
    final models = <AiModel>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final name = item['name'];
      if (name is! String) continue;
      final id = name.startsWith('models/') ? name.substring(7) : name;
      final methods = item['supportedGenerationMethods'];
      final caps = <AiCapability>{};
      if (methods is List && methods.contains('generateContent')) {
        caps.add(AiCapability.textGeneration);
        caps.add(AiCapability.structuredOutputs);
        caps.add(AiCapability.imageUnderstanding);
      }
      models.add(AiModel(
        id: id,
        displayName: item['displayName'] as String?,
        capabilities: caps,
      ));
    }
    models.sort((a, b) => a.id.compareTo(b.id));
    return models;
  }

  @override
  Future<String> complete({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    required AiPrompt prompt,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final model = connection.model;
    if (model == null || model.isEmpty) {
      throw const AiRequestException(
          AiErrorKind.unsupported, 'Choose a model for this provider first.');
    }
    final body = <String, Object>{
      'systemInstruction': {
        'parts': [
          {'text': prompt.instructions}
        ]
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {
              'text': prompt.input.isEmpty
                  ? 'Return the result as JSON.'
                  : prompt.input
            }
          ]
        }
      ],
      'generationConfig': {
        'temperature': 0.2,
        if (prompt.jsonSchema != null)
          'responseMimeType': 'application/json',
      },
    };
    final request = http.Request(
        'POST', _url(connection, '/models/$model:generateContent', apiKey))
      ..headers['content-type'] = 'application/json'
      ..body = jsonEncode(body);
    final response = await _send(client, request, timeout);
    if (response.statusCode != 200) {
      _throwHttpError(response, connection.provider.label);
    }
    final decoded = _decodeJson(response.body, connection.provider.label);
    final candidates = decoded['candidates'];
    final first = candidates is List && candidates.isNotEmpty
        ? candidates.first
        : null;
    final content = first is Map ? first['content'] : null;
    final parts = content is Map ? content['parts'] : null;
    final text = parts is List
        ? parts
            .whereType<Map<Object?, Object?>>()
            .map((part) => part['text'])
            .whereType<String>()
            .join()
        : '';
    if (text.trim().isEmpty) {
      throw AiRequestException(
          AiErrorKind.badResponse, '${connection.provider.label} returned no text.');
    }
    return text;
  }
}

/// Anthropic Messages API (`x-api-key` + `anthropic-version`).
class AnthropicAdapter extends AiAdapter {
  const AnthropicAdapter();

  @override
  Set<AiCapability> get supportedCapabilities => const {
        AiCapability.textGeneration,
        AiCapability.structuredOutputs,
        AiCapability.imageUnderstanding,
        AiCapability.toolCalling,
      };

  Map<String, String> _headers(String apiKey) => {
        'x-api-key': apiKey,
        'anthropic-version': '2023-06-01',
        'content-type': 'application/json',
      };

  Uri _url(AiConnection connection, String path) {
    final base = connection.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base$path');
  }

  @override
  Future<List<AiModel>> listModels({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final request = http.Request('GET', _url(connection, '/models'))
      ..headers.addAll(_headers(apiKey));
    final response = await _send(client, request, timeout);
    if (response.statusCode != 200) {
      _throwHttpError(response, connection.provider.label);
    }
    final decoded = _decodeJson(response.body, connection.provider.label);
    final raw = decoded['data'];
    if (raw is! List) {
      throw AiRequestException(AiErrorKind.badResponse,
          '${connection.provider.label} returned an unexpected model list.');
    }
    final models = <AiModel>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final id = item['id'];
      if (id is! String) continue;
      models.add(AiModel(
        id: id,
        displayName: item['display_name'] as String?,
        capabilities: const {
          AiCapability.textGeneration,
          AiCapability.structuredOutputs,
          AiCapability.imageUnderstanding,
        },
      ));
    }
    models.sort((a, b) => a.id.compareTo(b.id));
    return models;
  }

  @override
  Future<String> complete({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    required AiPrompt prompt,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final model = connection.model;
    if (model == null || model.isEmpty) {
      throw const AiRequestException(
          AiErrorKind.unsupported, 'Choose a model for this provider first.');
    }
    final body = <String, Object>{
      'model': model,
      'max_tokens': 2048,
      'temperature': 0.2,
      'system': prompt.instructions,
      'messages': [
        {'role': 'user', 'content': prompt.input},
      ],
    };
    final request = http.Request('POST', _url(connection, '/messages'))
      ..headers.addAll(_headers(apiKey))
      ..body = jsonEncode(body);
    final response = await _send(client, request, timeout);
    if (response.statusCode != 200) {
      _throwHttpError(response, connection.provider.label);
    }
    final decoded = _decodeJson(response.body, connection.provider.label);
    final content = decoded['content'];
    final text = content is List
        ? content
            .whereType<Map<Object?, Object?>>()
            .where((part) => part['type'] == 'text')
            .map((part) => part['text'])
            .whereType<String>()
            .join()
        : '';
    if (text.trim().isEmpty) {
      throw AiRequestException(
          AiErrorKind.badResponse, '${connection.provider.label} returned no text.');
    }
    return text;
  }
}

/// Replicate has no model listing; a connection is validated by fetching the
/// account. Inference is prediction-based and not wired to the chat surface.
class ReplicateAdapter extends AiAdapter {
  const ReplicateAdapter();

  @override
  Set<AiCapability> get supportedCapabilities => const {
        AiCapability.imageGeneration,
        AiCapability.videoGeneration,
      };

  @override
  Future<List<AiModel>> listModels({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    // There is no model list endpoint; validate the token with /account.
    final base = connection.baseUrl.replaceAll(RegExp(r'/+$'), '');
    final request = http.Request('GET', Uri.parse('$base/account'))
      ..headers.addAll({
        'authorization': 'Token $apiKey',
        'accept': 'application/json',
      });
    final response = await _send(client, request, timeout);
    if (response.statusCode != 200) {
      _throwHttpError(response, connection.provider.label);
    }
    return const [];
  }

  @override
  Future<String> complete({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    required AiPrompt prompt,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    throw const AiRequestException(AiErrorKind.unsupported,
        'Replicate runs per-model predictions, not chat completions.');
  }
}

/// fal.ai exposes per-model HTTPS endpoints with no shared catalog.
class FalAdapter extends AiAdapter {
  const FalAdapter();

  @override
  Set<AiCapability> get supportedCapabilities => const {
        AiCapability.imageGeneration,
        AiCapability.videoGeneration,
      };

  @override
  Future<List<AiModel>> listModels({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    throw const AiRequestException(AiErrorKind.unsupported,
        'fal.ai has no shared model list. Enter the model ID manually.');
  }

  @override
  Future<String> complete({
    required http.Client client,
    required AiConnection connection,
    required String apiKey,
    required AiPrompt prompt,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    throw const AiRequestException(AiErrorKind.unsupported,
        'fal.ai is for media generation, not text chat.');
  }
}

Map<String, Object?> _decodeJson(String body, String provider) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map<String, Object?>) return decoded;
    if (decoded is Map) return decoded.cast<String, Object?>();
    throw const FormatException('not an object');
  } on FormatException {
    throw AiRequestException(
        AiErrorKind.badResponse, '$provider returned malformed JSON.');
  }
}
