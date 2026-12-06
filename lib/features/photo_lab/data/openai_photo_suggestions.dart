import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../../../core/services/openai_edit_client.dart';
import 'photo_edit_plan.dart';
import 'photo_recipe.dart';

final openAiPhotoSuggestionsProvider = Provider(
  (ref) =>
      OpenAiPhotoSuggestions.withClient(ref.watch(openAiEditClientProvider)),
);
final openAiPhotoModelProvider = FutureProvider<String?>(
  (ref) => ref.watch(openAiPhotoSuggestionsProvider).configuredModel(),
);

class OpenAiPhotoSuggestions {
  OpenAiPhotoSuggestions({
    FlutterSecureStorage storage = const FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
    ),
    http.Client Function() createClient = http.Client.new,
  }) : this.withClient(
            OpenAiEditClient(storage: storage, createClient: createClient));

  OpenAiPhotoSuggestions.withClient(this._client);

  final OpenAiEditClient _client;

  Future<String?> configuredModel() => _client.configuredModel();

  Future<void> save({required String model, required String apiKey}) =>
      _client.save(model: model, apiKey: apiKey);

  Future<void> forget() => _client.forget();

  Future<PhotoEditPlan> propose(String prompt, PhotoRecipe recipe) async {
    final input = prompt.trim();
    if (input.isEmpty || input.length > 200 || !recipe.isValid) {
      throw const PhotoSuggestionException(
        'Enter a photo adjustment request of up to 200 characters.',
      );
    }
    try {
      final result = await _client.request(
        schemaName: 'photo_edit_plan',
        instructions:
            'Propose absolute adjustment values for one existing photo recipe. '
            'Use only the controls in the schema. Exposure is between -3 and 3. '
            'Contrast, saturation and warmth are each between -1 and 1. '
            'Return an empty changes array if the request cannot be expressed with these controls.',
        input: {
          'request': input,
          'current_adjustments': {
            for (final control in PhotoAdjustment.values)
              control.name: control.read(recipe),
          },
        },
        schema: {
          'type': 'object',
          'additionalProperties': false,
          'required': ['changes'],
          'properties': {
            'changes': {
              'type': 'array',
              'items': {
                'type': 'object',
                'additionalProperties': false,
                'required': ['control', 'value'],
                'properties': {
                  'control': {
                    'type': 'string',
                    'enum': [
                      for (final control in PhotoAdjustment.values) control.name
                    ],
                  },
                  'value': {'type': 'number'},
                },
              },
            },
          },
        },
      );
      return PhotoEditPlan.fromProvider(result);
    } on OpenAiEditException catch (error) {
      throw PhotoSuggestionException(error.message);
    } on FormatException {
      throw const PhotoSuggestionException(
          'OpenAI did not return valid photo adjustments.');
    }
  }
}

class PhotoSuggestionException implements Exception {
  const PhotoSuggestionException(this.message);

  final String message;

  @override
  String toString() => message;
}
