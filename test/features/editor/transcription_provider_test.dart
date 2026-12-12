import 'package:editors_pro/features/editor/providers/transcription_provider.dart';
import 'package:editors_pro/features/editor/widgets/auto_caption.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _srtSample = '''1
00:00:00,000 --> 00:00:03,000
Hello world

2
00:00:04,500 --> 00:00:07,250
Goodbye
for now

3
00:00:08,000 --> 00:00:09,000
<i>Third</i> cue
''';

const _vttSample = '''WEBVTT

NOTE this is a comment block

00:01.500 --> 00:04.000
VTT cue one

cue-identifier
00:00:05.000 --> 00:00:06.500
VTT cue two
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SRT parsing', () {
    test('parses cues with times and multiline text', () {
      final segments = parseSrtCaptions(_srtSample);
      expect(segments, hasLength(3));
      expect(segments[0].text, 'Hello world');
      expect(segments[0].startMs, 0);
      expect(segments[0].endMs, 3000);
      expect(segments[1].text, 'Goodbye\nfor now');
      expect(segments[1].startMs, 4500);
      expect(segments[1].endMs, 7250);
    });

    test('strips inline markup tags from cue text', () {
      final segments = parseSrtCaptions(_srtSample);
      expect(segments[2].text, 'Third cue');
    });

    test('skips blocks without usable timing or duration', () {
      final segments = parseSrtCaptions('''
not a cue at all

1
00:00:05,000 --> 00:00:05,000
Zero duration is skipped

2
00:00:06,000 --> 00:00:07,000
Kept
''');
      expect(segments, hasLength(1));
      expect(segments.single.text, 'Kept');
    });

    test('SRT round-trips through generation', () {
      final segments = parseSrtCaptions(_srtSample);
      final state = TranscriptionState(segments: segments);
      final regenerated = state.toSrt();
      expect(regenerated, contains('00:00:04,500 --> 00:00:07,250'));
      expect(regenerated, contains('Goodbye\nfor now'));
      final reparsed = parseSrtCaptions(regenerated);
      expect(reparsed.map((s) => s.text), segments.map((s) => s.text));
      expect(reparsed.map((s) => s.startMs), segments.map((s) => s.startMs));
      expect(reparsed.map((s) => s.endMs), segments.map((s) => s.endMs));
    });

    test('throws when no cues can be parsed', () {
      expect(() => parseSrtCaptions('hello\n\nworld'),
          throwsFormatException);
      expect(() => parseSrtCaptions(''), throwsFormatException);
    });
  });

  group('VTT parsing', () {
    test('parses cues, skips header and NOTE blocks', () {
      final segments = parseVttCaptions(_vttSample);
      expect(segments.map((s) => s.text),
          ['VTT cue one', 'VTT cue two']);
      expect(segments[0].startMs, 1500);
      expect(segments[0].endMs, 4000);
      expect(segments[1].startMs, 5000);
    });

    test('VTT round-trips through generation', () {
      final segments = parseVttCaptions(_vttSample);
      final state = TranscriptionState(segments: segments);
      final regenerated = state.toVtt();
      expect(regenerated, startsWith('WEBVTT'));
      final reparsed = parseVttCaptions(regenerated);
      expect(reparsed.map((s) => s.text), segments.map((s) => s.text));
      expect(reparsed.map((s) => s.endMs), segments.map((s) => s.endMs));
    });
  });

  group('TranscriptionSegmentData', () {
    test('formats times', () {
      const seg = TranscriptionSegmentData(
        id: '1',
        text: 'Hello',
        startMs: 65000,
        endMs: 125000,
      );
      expect(seg.startTimeFormatted, '1:05');
      expect(seg.endTimeFormatted, '2:05');
      expect(seg.durationFormatted, '1:00');
      expect(seg.durationMs, 60000);
    });

    test('copyWith overrides specified fields', () {
      const seg = TranscriptionSegmentData(
        id: '1',
        text: 'Hello',
        startMs: 0,
        endMs: 1000,
      );
      final updated = seg.copyWith(text: 'Updated', selected: false);
      expect(updated.text, 'Updated');
      expect(updated.selected, isFalse);
      expect(updated.id, seg.id);
    });
  });

  group('TranscriptionState', () {
    test('selection getters', () {
      const state = TranscriptionState(segments: [
        TranscriptionSegmentData(
            id: '1', text: 'A', startMs: 0, endMs: 1000),
        TranscriptionSegmentData(
            id: '2',
            text: 'B',
            startMs: 1000,
            endMs: 2000,
            selected: false),
      ]);
      expect(state.hasSegments, isTrue);
      expect(state.allSelected, isFalse);
      expect(state.noneSelected, isFalse);
      expect(state.selectedCount, 1);
      expect(state.selectedSegments.single.id, '1');
    });

    test('toSrt only includes selected segments', () {
      const state = TranscriptionState(segments: [
        TranscriptionSegmentData(
            id: '1', text: 'Hello world', startMs: 0, endMs: 3000),
        TranscriptionSegmentData(
            id: '2',
            text: 'Goodbye',
            startMs: 4000,
            endMs: 7000,
            selected: false),
      ]);
      final srt = state.toSrt();
      expect(srt, contains('Hello world'));
      expect(srt, contains('00:00:00,000'));
      expect(srt, isNot(contains('Goodbye')));
    });

    test('toVtt generates valid VTT output', () {
      const state = TranscriptionState(segments: [
        TranscriptionSegmentData(
            id: '1', text: 'Test subtitle', startMs: 1000, endMs: 4000),
      ]);
      final vtt = state.toVtt();
      expect(vtt, startsWith('WEBVTT'));
      expect(vtt, contains('00:00:01.000'));
    });
  });

  group('TranscriptionNotifier', () {
    TranscriptionNotifier makeNotifier(CaptionTextClipAdder adder) {
      final container = ProviderContainer(overrides: [
        transcriptionProvider.overrideWith(
          (ref) => TranscriptionNotifier(ref, addTextClip: adder),
        ),
      ]);
      addTearDown(container.dispose);
      return container.read(transcriptionProvider.notifier);
    }

    test('importCaptions replaces cues and records the source',
        () async {
      final notifier = makeNotifier(({
        required trackId,
        required text,
        required startMs,
        required durationMs,
      }) async =>
          'clip');
      notifier.importCaptions(_srtSample, isVtt: false, sourceName: 'a.srt');
      expect(notifier.state.segments, hasLength(3));
      expect(notifier.state.sourceName, 'a.srt');
      expect(notifier.state.errorMessage, isNull);
    });

    test('failed import keeps previous cues and sets an error', () async {
      final notifier = makeNotifier(({
        required trackId,
        required text,
        required startMs,
        required durationMs,
      }) async =>
          'clip');
      notifier.importCaptions(_srtSample, isVtt: false);
      notifier.importCaptions('garbage', isVtt: false);
      expect(notifier.state.segments, hasLength(3));
      expect(notifier.state.errorMessage, contains('No caption cues'));
    });

    test('addSelectedToTimeline creates clips only for selected cues',
        () async {
      final created = <({String trackId, String text, int startMs, int durationMs})>[];
      final notifier = makeNotifier(({
        required trackId,
        required text,
        required startMs,
        required durationMs,
      }) async {
        created.add(
            (trackId: trackId, text: text, startMs: startMs, durationMs: durationMs));
        return 'clip-${created.length}';
      });
      notifier.importCaptions(_srtSample, isVtt: false);
      notifier.toggleSegmentSelection('cue-2');
      final added =
          await notifier.addSelectedToTimeline(trackId: 'text-1');
      expect(added, 2);
      expect(created.map((c) => c.text), ['Hello world', 'Third cue']);
      expect(created.first.trackId, 'text-1');
      expect(created.first.startMs, 0);
      expect(created.first.durationMs, 3000);
      expect(created.last.durationMs, 1000);
    });

    test('failed clip creation is reported as zero added, not success',
        () async {
      final notifier = makeNotifier(({
        required trackId,
        required text,
        required startMs,
        required durationMs,
      }) async =>
          null);
      notifier.importCaptions(_srtSample, isVtt: false);
      final added =
          await notifier.addSelectedToTimeline(trackId: 'text-1');
      expect(added, 0);
      expect(notifier.state.errorMessage, contains('No captions were added'));
    });

    test('edit and select-all mutate state', () async {
      final notifier = makeNotifier(({
        required trackId,
        required text,
        required startMs,
        required durationMs,
      }) async =>
          'clip');
      notifier.importCaptions(_srtSample, isVtt: false);
      notifier.updateSegmentText('cue-1', 'Edited');
      expect(notifier.state.segments.first.text, 'Edited');
      notifier.toggleSelectAll();
      expect(notifier.state.noneSelected, isTrue);
      notifier.toggleSelectAll();
      expect(notifier.state.allSelected, isTrue);
    });
  });

  group('AutoCaption widget', () {
    testWidgets('pasted SRT imports cues and adds them to the text track',
        (tester) async {
      final created = <String>[];
      const project = ProjectModel(
        id: 'p1',
        name: 'P',
        createdAt: 0,
        updatedAt: 0,
        width: 1280,
        height: 720,
        fps: 30,
        tracks: [
          TrackModel(
            id: 'text-1',
            name: 'Text',
            trackType: TrackType.text,
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentProjectProvider.overrideWithValue(project),
            transcriptionProvider.overrideWith(
              (ref) => TranscriptionNotifier(ref, addTextClip: ({
                required trackId,
                required text,
                required startMs,
                required durationMs,
              }) async {
                created.add('$trackId:$text@$startMs+$durationMs');
                return 'clip-${created.length}';
              }),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SingleChildScrollView(child: AutoCaption())),
          ),
        ),
      );
      await tester.pump();

      // No fake transcription affordances.
      expect(find.text('Transcribe Audio'), findsNothing);
      expect(find.text('Import SRT/VTT file'), findsOneWidget);

      await tester.enterText(
          find.byKey(const ValueKey('caption-paste-input')), _srtSample);
      await tester.tap(find.byKey(const ValueKey('caption-import-pasted')));
      await tester.pump();
      expect(find.text('Hello world'), findsOneWidget);
      expect(find.text('Goodbye\nfor now'), findsOneWidget);

      await tester
          .tap(find.byKey(const ValueKey('caption-add-to-timeline')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(created, [
        'text-1:Hello world@0+3000',
        'text-1:Goodbye\nfor now@4500+2750',
        'text-1:Third cue@8000+1000',
      ]);
      expect(find.textContaining('Added 3 of 3 captions'), findsOneWidget);
    });
  });
}
