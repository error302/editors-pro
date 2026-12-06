import 'dart:convert';

import 'package:editors_pro/core/services/openai_edit_client.dart';
import 'package:editors_pro/features/editor/services/openai_smart_edit.dart';
import 'package:editors_pro/features/editor/services/smart_edit_plan.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const syntheticKey = 'sk-synthetic-timeline-test-key';
  const target = (
    projectId: 'private-project-id',
    trackId: 'private-track-id',
    clipId: 'private-clip-id',
    assetId: 'private-asset-id',
    startMs: 2500,
    durationMs: 8000,
    sourceInMs: 3000,
    sourceOutMs: 10000,
    speed: 1.0,
  );

  Future<SmartEditPlan> propose(OpenAiSmartEdit service) => service.propose(
        prompt: 'Keep the first two seconds of this clip',
        target: target,
        playheadMs: 5500,
        revision: 9,
        confirmedModel: 'model-for-test',
      );

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('sends only prompt and timing and binds the proposal locally', () async {
    final client = OpenAiEditClient(
        createClient: () => MockClient((request) async {
              expect(request.url.toString(),
                  'https://api.openai.com/v1/responses');
              expect(request.headers['authorization'], 'Bearer $syntheticKey');
              expect(request.followRedirects, isFalse);
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              expect(body['store'], isFalse);
              expect(body['max_output_tokens'], 400);
              expect(body['model'], 'model-for-test');
              expect(jsonDecode(body['input'] as String), {
                'request': 'Keep the first two seconds of this clip',
                'clip_start_ms': 2500,
                'clip_end_ms': 10500,
                'playhead_ms': 5500,
              });
              expect(request.body, isNot(contains('private-')));
              expect(request.body, isNot(contains(syntheticKey)));
              return _response(_plan('trim_end', [4500]));
            }));
    await client.save(model: 'model-for-test', apiKey: syntheticKey);
    final plan = await propose(OpenAiSmartEdit(client));
    expect(plan.command, SmartEditCommand.trimEnd);
    expect(plan.timeMs, 4500);
    expect(plan.matches(target, 9), isTrue);
    expect(plan.matches(target, 10), isFalse);
  });

  test('requires the user-confirmed model before starting a request', () async {
    final client = OpenAiEditClient(
        createClient: () => throw StateError('No request allowed'));
    final service = OpenAiSmartEdit(client);
    expect(await service.configuredModel(), isNull);
    await expectLater(propose(service), throwsA(isA<OpenAiEditException>()));
    await client.save(model: 'different-model', apiKey: syntheticKey);
    await expectLater(propose(service), throwsA(isA<OpenAiEditException>()));
  });

  test('rejects untrusted commands, non-integer timing, and ambiguous plans',
      () async {
    var payload = '';
    final client = OpenAiEditClient(
        createClient: () => MockClient((_) async => _response(payload)));
    await client.save(model: 'model-for-test', apiKey: syntheticKey);
    for (final invalid in [
      _plan('export', [4500]),
      _plan('split', [4500], extras: {'clip_id': 'other'}),
      _plan('trim_start', [4500.5]),
      _plan('trim_end', [10500]),
      _plan('split', [2000]),
      _plan('unsupported', []),
      _plan('split', ['4500']),
      '[{"command":"split","times_ms":[4500]}]',
      _plan('split', [4500, 4500]),
      _plan('trim_end', [4500, 5500]),
      _plan('keep_range', [7000], start: 3000, end: 7000),
      _plan('keep_range', [], start: 3000),
      _plan('split', [4500], start: 3000, end: 7000),
    ]) {
      payload = invalid;
      await expectLater(
          propose(OpenAiSmartEdit(client)), throwsFormatException);
    }
  });

  test('orders multiple cuts in a bounded provider proposal', () {
    final plan = SmartEditPlan.fromProvider(
      _plan('split', [6500, 4500, 5500]),
      target: target,
      revision: 0,
    );
    expect(plan.timesMs, [4500, 5500, 6500]);
  });

  test('validates retained bounds and orders cuts within them', () {
    final plan = SmartEditPlan.fromProvider(
      _plan('keep_range', [6500, 4500], start: 3500, end: 7500),
      target: target,
      revision: 0,
    );
    expect(plan.keep, (startMs: 3500, endMs: 7500));
    expect(plan.timesMs, [4500, 6500]);
    expect(plan.removedMs, 4000);
  });
}

String _plan(String command, List<Object> times,
        {int? start, int? end, Map<String, Object> extras = const {}}) =>
    jsonEncode({
      'command': command,
      'times_ms': times,
      'keep_start_ms': start,
      'keep_end_ms': end,
      ...extras,
    });

http.Response _response(String text) => http.Response(
    jsonEncode({
      'status': 'completed',
      'output': [
        {
          'type': 'message',
          'role': 'assistant',
          'content': [
            {'type': 'output_text', 'text': text}
          ],
        },
      ],
    }),
    200);
