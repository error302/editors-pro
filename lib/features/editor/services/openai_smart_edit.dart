import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/openai_edit_client.dart';
import 'smart_edit_plan.dart';

final openAiSmartEditProvider = Provider(
  (ref) => OpenAiSmartEdit(ref.watch(openAiEditClientProvider)),
);

class OpenAiSmartEdit {
  OpenAiSmartEdit(this._client);

  final OpenAiEditClient _client;
  Future<String?> configuredModel() => _client.configuredModel();

  Future<SmartEditPlan> propose({
    required String prompt,
    required SmartEditTarget target,
    required int playheadMs,
    required int revision,
    required String confirmedModel,
  }) async {
    final request = prompt.trim();
    if (request.isEmpty || request.length > 160) {
      throw const FormatException(
          'Enter one edit request of up to 160 characters.');
    }
    final result = await _client.request(
      expectedModel: confirmedModel,
      schemaName: 'timeline_edit_proposal',
      instructions:
          'Propose up to eight splits, one trim_start or trim_end, or one keep_range on the selected clip. '
          'A keep_range retains a continuous timeline interval and can have up to eight splits inside it. '
          'Use integer absolute timeline timestamps in milliseconds. A retained range may meet a clip boundary. '
          'Cut or trim times must be inside the clip and any retained range. Use the supplied bounds or playhead '
          'for relative requests. Set keep_start_ms and keep_end_ms to null except for keep_range. '
          'If the request is ambiguous, requires inspecting media, targets another clip, or is outside these '
          'capabilities, return unsupported with null bounds and an empty times_ms array.',
      input: {
        'request': request,
        'clip_start_ms': target.startMs,
        'clip_end_ms': target.startMs + target.durationMs,
        'playhead_ms': playheadMs,
      },
      schema: const {
        'type': 'object',
        'additionalProperties': false,
        'required': ['command', 'times_ms', 'keep_start_ms', 'keep_end_ms'],
        'properties': {
          'command': {
            'type': 'string',
            'enum': [
              'split',
              'trim_start',
              'trim_end',
              'keep_range',
              'unsupported'
            ],
          },
          'times_ms': {
            'type': 'array',
            'items': {'type': 'integer'},
          },
          'keep_start_ms': {
            'type': ['integer', 'null']
          },
          'keep_end_ms': {
            'type': ['integer', 'null']
          },
        },
      },
    );
    return SmartEditPlan.fromProvider(result,
        target: target, revision: revision);
  }
}
