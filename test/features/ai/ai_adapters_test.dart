import 'dart:convert';

import 'package:editors_pro/features/ai/data/ai_adapters.dart';
import 'package:editors_pro/features/ai/data/ai_credentials_store.dart';
import 'package:editors_pro/features/ai/domain/ai_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _MemoryStorage implements AiSecretStorage {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

AiConnection _connection(
  AiProviderId provider, {
  String? model,
  List<AiModel> models = const [],
}) =>
    AiConnection(
      provider: provider,
      baseUrl: provider.defaultBaseUrl.isEmpty
          ? 'https://example.com/v1'
          : provider.defaultBaseUrl,
      model: model,
      models: models,
    );

void main() {
  group('OpenAI-compatible adapter', () {
    test('lists models and reads declared modalities', () async {
      final client = MockClient((request) async {
        expect(request.url.path, endsWith('/models'));
        expect(request.headers['authorization'], 'Bearer sk-test-123456');
        return http.Response(
          jsonEncode({
            'data': [
              {
                'id': 'text-model',
                'architecture': {
                  'input_modalities': ['text']
                }
              },
              {
                'id': 'vision-model',
                'architecture': {
                  'input_modalities': ['text', 'image', 'audio']
                }
              },
            ]
          }),
          200,
        );
      });
      final models = await const OpenAiCompatibleAdapter().listModels(
        client: client,
        connection: _connection(AiProviderId.openrouter),
        apiKey: 'sk-test-123456',
        timeout: const Duration(seconds: 5),
      );
      expect(models.map((m) => m.id), ['text-model', 'vision-model']);
      final vision = models.firstWhere((m) => m.id == 'vision-model');
      expect(vision.capabilities, contains(AiCapability.imageUnderstanding));
      expect(vision.capabilities, contains(AiCapability.audioUnderstanding));
      // A text-only model must not claim to accept media.
      final text = models.firstWhere((m) => m.id == 'text-model');
      expect(text.capabilities, isNot(contains(AiCapability.imageUnderstanding)));
    });

    test('maps 401 to an auth error', () async {
      final client = MockClient((_) async => http.Response('nope', 401));
      await expectLater(
        const OpenAiCompatibleAdapter().listModels(
          client: client,
          connection: _connection(AiProviderId.openai),
          apiKey: 'sk-test-123456',
          timeout: const Duration(seconds: 5),
        ),
        throwsA(isA<AiRequestException>().having(
            (e) => e.kind, 'kind', AiErrorKind.auth)),
      );
    });

    test('maps 429 to rate limit and 402 to quota', () async {
      for (final (status, kind) in [
        (429, AiErrorKind.rateLimit),
        (402, AiErrorKind.quota),
      ]) {
        final client = MockClient((_) async => http.Response('', status));
        await expectLater(
          const OpenAiCompatibleAdapter().listModels(
            client: client,
            connection: _connection(AiProviderId.groq),
            apiKey: 'sk-test-123456',
            timeout: const Duration(seconds: 5),
          ),
          throwsA(isA<AiRequestException>()
              .having((e) => e.kind, 'kind', kind)),
        );
      }
    });

    test('sends chat completions and returns the message text', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/v1/chat/completions');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['model'], 'test-model');
        expect((body['messages'] as List).length, 2);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'hello'}
              }
            ]
          }),
          200,
        );
      });
      final text = await const OpenAiCompatibleAdapter().complete(
        client: client,
        connection: _connection(AiProviderId.mistral, model: 'test-model'),
        apiKey: 'sk-test-123456',
        prompt: const AiPrompt(instructions: 'sys', input: 'user'),
        timeout: const Duration(seconds: 5),
      );
      expect(text, 'hello');
    });
  });

  group('Gemini adapter', () {
    test('lists models using the key query parameter', () async {
      final client = MockClient((request) async {
        expect(request.url.host, 'generativelanguage.googleapis.com');
        expect(request.url.queryParameters['key'], 'AIza-test-123456');
        return http.Response(
          jsonEncode({
            'models': [
              {
                'name': 'models/gemini-pro',
                'displayName': 'Gemini Pro',
                'supportedGenerationMethods': ['generateContent'],
              }
            ]
          }),
          200,
        );
      });
      final models = await const GeminiAdapter().listModels(
        client: client,
        connection: _connection(AiProviderId.gemini),
        apiKey: 'AIza-test-123456',
        timeout: const Duration(seconds: 5),
      );
      expect(models.single.id, 'gemini-pro');
      expect(models.single.capabilities, contains(AiCapability.textGeneration));
    });

    test('parses generateContent parts', () async {
      final client = MockClient((request) async {
        expect(request.url.path, contains(':generateContent'));
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'gemini '},
                    {'text': 'answer'}
                  ]
                }
              }
            ]
          }),
          200,
        );
      });
      final text = await const GeminiAdapter().complete(
        client: client,
        connection: _connection(AiProviderId.gemini, model: 'gemini-pro'),
        apiKey: 'AIza-test-123456',
        prompt: const AiPrompt(instructions: 'sys', input: 'user'),
        timeout: const Duration(seconds: 5),
      );
      expect(text, 'gemini answer');
    });
  });

  group('Anthropic adapter', () {
    test('uses x-api-key and anthropic-version headers', () async {
      final client = MockClient((request) async {
        expect(request.headers['x-api-key'], 'sk-ant-123456789');
        expect(request.headers['anthropic-version'], isNotNull);
        expect(request.url.path, '/v1/messages');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['system'], 'sys');
        return http.Response(
          jsonEncode({
            'content': [
              {'type': 'text', 'text': 'claude answer'}
            ]
          }),
          200,
        );
      });
      final text = await const AnthropicAdapter().complete(
        client: client,
        connection: _connection(AiProviderId.anthropic, model: 'claude-x'),
        apiKey: 'sk-ant-123456789',
        prompt: const AiPrompt(instructions: 'sys', input: 'user'),
        timeout: const Duration(seconds: 5),
      );
      expect(text, 'claude answer');
    });
  });

  group('media providers', () {
    test('Replicate validates the token against /account', () async {
      final client = MockClient((request) async {
        expect(request.url.path, '/v1/account');
        expect(request.headers['authorization'], 'Token r8-test-123456');
        return http.Response(jsonEncode({'username': 'someone'}), 200);
      });
      final models = await const ReplicateAdapter().listModels(
        client: client,
        connection: _connection(AiProviderId.replicate),
        apiKey: 'r8-test-123456',
        timeout: const Duration(seconds: 5),
      );
      expect(models, isEmpty);
    });

    test('Replicate rejects an invalid token', () async {
      final client = MockClient((_) async => http.Response('', 401));
      await expectLater(
        const ReplicateAdapter().listModels(
          client: client,
          connection: _connection(AiProviderId.replicate),
          apiKey: 'r8-test-123456',
          timeout: const Duration(seconds: 5),
        ),
        throwsA(isA<AiRequestException>()
            .having((e) => e.kind, 'kind', AiErrorKind.auth)),
      );
    });

    test('fal.ai reports that it has no shared model list', () async {
      await expectLater(
        const FalAdapter().listModels(
          client: MockClient((_) async => http.Response('', 200)),
          connection: _connection(AiProviderId.fal),
          apiKey: 'fal-test-123456',
          timeout: const Duration(seconds: 5),
        ),
        throwsA(isA<AiRequestException>()
            .having((e) => e.kind, 'kind', AiErrorKind.unsupported)),
      );
    });
  });

  group('connection tester', () {
    test('reports success only after a real provider response', () async {
      final result = await const AiConnectionTester().test(
        connection: _connection(AiProviderId.openai),
        apiKey: 'sk-test-123456',
        createClient: () => MockClient((_) async => http.Response(
            jsonEncode({
              'data': [
                {'id': 'gpt-x'}
              ]
            }),
            200)),
      );
      expect(result.ok, isTrue);
      expect(result.models.single.id, 'gpt-x');
    });

    test('reports failure for a rejected key', () async {
      final result = await const AiConnectionTester().test(
        connection: _connection(AiProviderId.openai),
        apiKey: 'sk-test-123456',
        createClient: () =>
            MockClient((_) async => http.Response('invalid', 401)),
      );
      expect(result.ok, isFalse);
      expect(result.error, AiErrorKind.auth);
    });

    test('refuses plain HTTP for a remote endpoint', () async {
      final result = await const AiConnectionTester().test(
        connection: AiConnection(
            provider: AiProviderId.openai, baseUrl: 'http://example.com/v1'),
        apiKey: 'sk-test-123456',
        createClient: () => MockClient((_) async => http.Response('{}', 200)),
      );
      expect(result.ok, isFalse);
      expect(result.message, contains('HTTPS'));
    });

    test('allows HTTP for a local Ollama endpoint', () async {
      final result = await const AiConnectionTester().test(
        connection: AiConnection(
            provider: AiProviderId.ollama, baseUrl: 'http://localhost:11434/v1'),
        apiKey: '',
        createClient: () => MockClient((_) async => http.Response(
            jsonEncode({
              'data': [
                {'id': 'llama3'}
              ]
            }),
            200)),
      );
      expect(result.ok, isTrue);
    });
  });

  group('credentials store', () {
    test('round-trips a connection and its key, then removes it', () async {
      final storage = _MemoryStorage();
      final store = AiCredentialsStore(storage);
      final connection = _connection(AiProviderId.groq, model: 'llama-3');
      await store.save(connection, apiKey: 'gsk-test-123456');

      final loaded = await store.load(AiProviderId.groq);
      expect(loaded?.model, 'llama-3');
      expect(await store.readKey(AiProviderId.groq), 'gsk-test-123456');
      // The key must never be part of the serialized connection.
      expect(storage.values.values.single, contains('gsk-test-123456'));
      expect(jsonEncode(loaded!.toJson()), isNot(contains('gsk-test-123456')));

      await store.remove(AiProviderId.groq);
      expect(await store.load(AiProviderId.groq), isNull);
    });

    test('rejects a missing key for a provider that requires one', () async {
      final store = AiCredentialsStore(_MemoryStorage());
      expect(
        () => store.save(_connection(AiProviderId.openai), apiKey: ''),
        throwsFormatException,
      );
    });

    test('rejects plain HTTP for remote endpoints', () async {
      final store = AiCredentialsStore(_MemoryStorage());
      expect(
        () => store.save(
          AiConnection(provider: AiProviderId.openai, baseUrl: 'http://api.example.com'),
          apiKey: 'sk-test-123456',
        ),
        throwsFormatException,
      );
    });
  });

  group('task routing', () {
    test('never routes a media task to a text-only model', () {
      final router = AiRouter([
        _connection(AiProviderId.openai, model: 'text-only', models: const [
          AiModel(id: 'text-only', capabilities: {AiCapability.textGeneration, AiCapability.structuredOutputs}),
        ]),
      ]);
      expect(router.canPerform(AiTask.smartEdit), isTrue);
      expect(router.canPerform(AiTask.imageAnalysis), isFalse);
      expect(router.canPerform(AiTask.captions), isFalse);
    });

    test('prefers a model explicitly assigned to the task', () {
      final router = AiRouter([
        _connection(AiProviderId.openai, model: 'a', models: const [
          AiModel(id: 'a', capabilities: {AiCapability.textGeneration, AiCapability.structuredOutputs}),
        ]),
        _connection(AiProviderId.anthropic,
            model: 'b',
            models: const [
              AiModel(id: 'b', capabilities: {AiCapability.textGeneration, AiCapability.structuredOutputs}),
            ]).copyWith(assignedTasks: {AiTask.smartEdit: 'b'}),
      ]);
      final candidates = router.candidates(AiTask.smartEdit);
      expect(candidates.first.$2.id, 'b');
    });
  });
}
