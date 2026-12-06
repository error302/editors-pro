import 'dart:convert';

import 'package:editors_pro/features/photo_lab/data/openai_photo_suggestions.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const syntheticKey = 'sk-synthetic-photo-test-key';

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('explicit BYOK request sends only the prompt and adjustment values',
      () async {
    final service = OpenAiPhotoSuggestions(
        createClient: () => MockClient((request) async {
              expect(request.url.toString(),
                  'https://api.openai.com/v1/responses');
              expect(request.followRedirects, isFalse);
              expect(request.headers['authorization'], 'Bearer $syntheticKey');
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              expect(body['store'], isFalse);
              expect(body['max_output_tokens'], 400);
              final input =
                  jsonDecode(body['input'] as String) as Map<String, dynamic>;
              expect(input.keys,
                  unorderedEquals(['request', 'current_adjustments']));
              expect(input['request'], 'Increase exposure');
              expect(
                  (input['current_adjustments'] as Map).keys,
                  unorderedEquals(
                      ['exposure', 'contrast', 'saturation', 'warmth']));
              expect(request.body, isNot(contains(syntheticKey)));
              return http.Response(
                  _response(
                    '{"changes":[{"control":"exposure","value":1.2}]}',
                  ),
                  200);
            }));
    await service.save(model: 'gpt-test-model', apiKey: syntheticKey);
    expect(await service.configuredModel(), 'gpt-test-model');
    final plan =
        await service.propose('Increase exposure', const PhotoRecipe());
    expect(plan.apply(const PhotoRecipe()).exposure, 1.2);
    await service.forget();
    expect(await service.configuredModel(), isNull);
  });

  test('no saved key means no HTTP client or network request', () async {
    final service = OpenAiPhotoSuggestions(
        createClient: () => throw StateError('Unexpected client'));
    await expectLater(service.propose('Brighter', const PhotoRecipe()),
        throwsA(isA<PhotoSuggestionException>()));
  });

  test('provider errors and invalid plans do not surface response bodies',
      () async {
    var response = http.Response('untrusted error details: $syntheticKey', 401);
    final service = OpenAiPhotoSuggestions(
        createClient: () => MockClient((_) async => response));
    await service.save(model: 'gpt-test-model', apiKey: syntheticKey);
    await expectLater(
        service.propose('Brighter', const PhotoRecipe()),
        throwsA(isA<PhotoSuggestionException>().having((error) => error.message,
            'message', isNot(contains(syntheticKey)))));
    response = http.Response(
        _response('{"changes":[{"control":"copy_file","value":1}]}'), 200);
    await expectLater(service.propose('Brighter', const PhotoRecipe()),
        throwsA(isA<PhotoSuggestionException>()));
  });
}

String _response(String content) => jsonEncode({
      'status': 'completed',
      'output': [
        {
          'type': 'message',
          'role': 'assistant',
          'content': [
            {'type': 'output_text', 'text': content}
          ],
        },
      ],
    });
