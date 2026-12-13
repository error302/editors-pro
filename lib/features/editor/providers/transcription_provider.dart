import 'dart:developer' as developer;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/models/project_model.dart';
import '../providers/editor_provider.dart';

/// Caption cues for the timeline — SRT/VTT import, editing and export.
///
/// Honest scope: the engine's audio transcription
/// (`engine/src/audio/transcription.rs`) currently runs
/// `simulate_transcription`, which invents canned phrases from the file
/// duration instead of recognizing speech. Nothing in this provider calls
/// it, and there is intentionally no "transcribe" action here. What this
/// provider does for real:
///
/// * parse SRT/VTT text the user supplies (file pick or pasted text)
///   into timed caption cues,
/// * let the user edit/select cues,
/// * generate SRT/VTT text from the selected cues (round-trippable), and
/// * create one text clip per selected cue on a text track via
///   `EditorNotifier.addTextClip`, so captions preview, export and
///   persist like any other text.
///
/// The historical `Transcription*` names are kept for compatibility with
/// existing imports; read them as "caption cue" types. `confidence` is 0
/// for imported cues — there is no recognition score because no
/// recognition happens.

/// Creates one text clip and returns its id, or null on failure.
/// Injectable for tests; the production default goes through
/// [EditorNotifier.addTextClip].
typedef CaptionTextClipAdder = Future<String?> Function({
  required String trackId,
  required String text,
  required int startMs,
  required int durationMs,
});

/// One caption cue with timing.
class TranscriptionSegmentData {
  const TranscriptionSegmentData({
    required this.id,
    required this.text,
    required this.startMs,
    required this.endMs,
    this.confidence = 0,
    this.selected = true,
  });

  final String id;
  final String text;
  final int startMs;
  final int endMs;

  /// Recognition confidence if a cue ever comes from a real recognizer.
  /// Imported cues have no recognizer, so this stays 0 ("not applicable")
  /// and the UI does not show a confidence indicator for them.
  final double confidence;
  final bool selected;

  int get durationMs => endMs - startMs;

  /// Format start time as M:SS
  String get startTimeFormatted {
    final seconds = startMs ~/ 1000;
    final minutes = seconds ~/ 60;
    final remainingSeconds = seconds % 60;
    return '$minutes:${remainingSeconds.toString().padLeft(2, '0')}';
  }

  /// Format end time as M:SS
  String get endTimeFormatted {
    final seconds = endMs ~/ 1000;
    final minutes = seconds ~/ 60;
    final remainingSeconds = seconds % 60;
    return '$minutes:${remainingSeconds.toString().padLeft(2, '0')}';
  }

  /// Duration of this cue
  String get durationFormatted {
    final durationMs = endMs - startMs;
    final seconds = durationMs ~/ 1000;
    if (seconds < 60) {
      return '${seconds}s';
    }
    final minutes = seconds ~/ 60;
    final remainingSeconds = seconds % 60;
    return '$minutes:${remainingSeconds.toString().padLeft(2, '0')}';
  }

  TranscriptionSegmentData copyWith({
    String? id,
    String? text,
    int? startMs,
    int? endMs,
    double? confidence,
    bool? selected,
  }) {
    return TranscriptionSegmentData(
      id: id ?? this.id,
      text: text ?? this.text,
      startMs: startMs ?? this.startMs,
      endMs: endMs ?? this.endMs,
      confidence: confidence ?? this.confidence,
      selected: selected ?? this.selected,
    );
  }
}

/// Caption state: the imported cues plus selection/editing.
class TranscriptionState {
  const TranscriptionState({
    this.segments = const [],
    this.errorMessage,
    this.sourceName,
    this.captionStyleId = 'caption_box',
  });

  final List<TranscriptionSegmentData> segments;
  final String? errorMessage;

  /// Id of the selected caption style (see `captionStylePresets`); unknown
  /// ids fall back to the default preset when clips are created.
  final String captionStyleId;

  /// Name of the imported file, when the cues came from one.
  final String? sourceName;

  bool get hasSegments => segments.isNotEmpty;

  bool get allSelected =>
      segments.isNotEmpty && segments.every((s) => s.selected);

  bool get noneSelected =>
      segments.isNotEmpty && segments.every((s) => !s.selected);

  int get selectedCount => segments.where((s) => s.selected).length;

  List<TranscriptionSegmentData> get selectedSegments =>
      segments.where((s) => s.selected).toList();

  /// Generate SRT content from selected segments.
  String toSrt() {
    final selected = selectedSegments;
    final buffer = StringBuffer();
    for (var i = 0; i < selected.length; i++) {
      final seg = selected[i];
      if (i > 0) buffer.writeln();
      buffer.writeln(i + 1);
      buffer.writeln(
        '${formatSrtTimestamp(seg.startMs)} --> ${formatSrtTimestamp(seg.endMs)}',
      );
      buffer.writeln(seg.text);
    }
    return buffer.toString();
  }

  /// Generate VTT content from selected segments.
  String toVtt() {
    final selected = selectedSegments;
    final buffer = StringBuffer('WEBVTT\n\n');
    for (var i = 0; i < selected.length; i++) {
      final seg = selected[i];
      if (i > 0) buffer.writeln();
      buffer.writeln(i + 1);
      buffer.writeln(
        '${formatVttTimestamp(seg.startMs)} --> ${formatVttTimestamp(seg.endMs)}',
      );
      buffer.writeln(seg.text);
    }
    return buffer.toString();
  }

  /// Format milliseconds as SRT timestamp (HH:MM:SS,mmm)
  static String formatSrtTimestamp(int ms) {
    final hours = ms ~/ 3600000;
    final minutes = (ms % 3600000) ~/ 60000;
    final seconds = (ms % 60000) ~/ 1000;
    final millis = ms % 1000;
    final milliseconds = millis.toString().padLeft(3, '0');
    return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')},$milliseconds';
  }

  /// Format milliseconds as VTT timestamp (HH:MM:SS.mmm)
  static String formatVttTimestamp(int ms) {
    final hours = ms ~/ 3600000;
    final minutes = (ms % 3600000) ~/ 60000;
    final seconds = (ms % 60000) ~/ 1000;
    final millis = ms % 1000;
    final milliseconds = millis.toString().padLeft(3, '0');
    return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}.$milliseconds';
  }

  TranscriptionState copyWith({
    List<TranscriptionSegmentData>? segments,
    String? errorMessage,
    bool clearError = false,
    String? sourceName,
    bool clearSourceName = false,
    String? captionStyleId,
  }) {
    return TranscriptionState(
      segments: segments ?? this.segments,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      sourceName: clearSourceName ? null : (sourceName ?? this.sourceName),
      captionStyleId: captionStyleId ?? this.captionStyleId,
    );
  }
}

/// Parse SRT text into caption cues.
///
/// Tolerates a missing/odd index line, blank-line variations and
/// `\r\n`. Blocks without a parseable `start --> end` timing line, or
/// with non-positive duration, are skipped. Throws [FormatException]
/// when no usable cue remains so callers can tell the user instead of
/// silently importing nothing.
List<TranscriptionSegmentData> parseSrtCaptions(String content) =>
    _parseCaptionContent(content);

/// Parse WebVTT text into caption cues (the `WEBVTT` header and `NOTE`
/// blocks are skipped).
List<TranscriptionSegmentData> parseVttCaptions(String content) =>
    _parseCaptionContent(content);

final _timingLine = RegExp(
  r'(\d+):(\d{2})(?::(\d{2}))?[,.](\d{3})\s*-->\s*(\d+):(\d{2})(?::(\d{2}))?[,.](\d{3})',
);

int _timestampToMs(String a, String b, String? c, String millis) {
  final parts = c == null
      ? [int.parse(a), int.parse(b)]
      : [int.parse(a), int.parse(b), int.parse(c)];
  var ms = int.parse(millis);
  if (parts.length == 3) {
    ms += parts[2] * 1000 + parts[1] * 60000 + parts[0] * 3600000;
  } else {
    ms += parts[1] * 1000 + parts[0] * 60000;
  }
  return ms;
}

List<TranscriptionSegmentData> _parseCaptionContent(String content) {
  final normalized = content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final blocks = normalized.split(RegExp(r'\n[ \t]*\n'));
  final segments = <TranscriptionSegmentData>[];
  for (final block in blocks) {
    final lines = block
        .split('\n')
        .map((line) => line.trimRight())
        .where((line) => line.trim().isNotEmpty)
        .toList();
    if (lines.isEmpty) continue;
    // WebVTT header / NOTE blocks carry no timing line and are skipped
    // by the timing search below.
    final timingIndex = lines.indexWhere((l) => l.contains('-->'));
    if (timingIndex < 0) continue;
    final match = _timingLine.firstMatch(lines[timingIndex]);
    if (match == null) continue;
    final startMs =
        _timestampToMs(match[1]!, match[2]!, match[3], match[4]!);
    final endMs =
        _timestampToMs(match[5]!, match[6]!, match[7], match[8]!);
    if (endMs <= startMs) continue;
    final textLines = lines.sublist(timingIndex + 1);
    if (textLines.isEmpty) continue;
    // Cue text is plain text on the timeline; drop inline markup tags
    // (<i>, <b>, <font ...>) rather than rendering them literally.
    final text = textLines
        .join('\n')
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .trim();
    if (text.isEmpty) continue;
    segments.add(
      TranscriptionSegmentData(
        id: 'cue-${segments.length + 1}',
        text: text,
        startMs: startMs,
        endMs: endMs,
      ),
    );
  }
  if (segments.isEmpty) {
    throw const FormatException(
        'No caption cues found. Paste or pick a valid SRT or VTT file.');
  }
  return segments;
}

/// Manages imported caption cues and writing them to the timeline.
class TranscriptionNotifier extends StateNotifier<TranscriptionState> {
  TranscriptionNotifier(this._ref, {CaptionTextClipAdder? addTextClip})
      : _addTextClipOverride = addTextClip,
        super(const TranscriptionState());

  final Ref _ref;
  final CaptionTextClipAdder? _addTextClipOverride;

  /// Replace the current cues with cues parsed from [content].
  /// [isVtt] only documents the detected format; both parsers share the
  /// cue grammar. On failure the previous cues stay and [errorMessage]
  /// explains why nothing was imported.
  void importCaptions(
    String content, {
    required bool isVtt,
    String? sourceName,
  }) {
    try {
      final segments = isVtt
          ? parseVttCaptions(content)
          : parseSrtCaptions(content);
      state = TranscriptionState(segments: segments, sourceName: sourceName);
      developer.log(
        'Imported ${segments.length} caption cues${sourceName != null ? ' from $sourceName' : ''}',
        name: 'TranscriptionNotifier',
      );
    } on FormatException catch (e) {
      state = state.copyWith(errorMessage: e.message);
    } catch (e) {
      state = state.copyWith(errorMessage: 'Could not import captions: $e');
    }
  }

  /// Add every selected cue as a text clip on [trackId] through the
  /// editor's real text-clip path, at the cue's own start/duration.
  /// Returns how many clips were actually created; cues whose creation
  /// fails (engine not ready, engine rejected) are counted out, never
  /// reported as added.
  Future<int> addSelectedToTimeline({required String trackId}) async {
    var added = 0;
    for (final seg in state.selectedSegments) {
      if (seg.durationMs <= 0) continue;
      final clipId = await _createTextClip(
        trackId: trackId,
        text: seg.text,
        startMs: seg.startMs,
        durationMs: seg.durationMs,
      );
      if (clipId != null) added++;
    }
    if (added == 0 && state.selectedCount > 0) {
      state = state.copyWith(
        errorMessage:
            'No captions were added. The editing engine may not be ready.',
      );
    }
    return added;
  }

  Future<String?> _createTextClip({
    required String trackId,
    required String text,
    required int startMs,
    required int durationMs,
  }) async {
    final override = _addTextClipOverride;
    if (override != null) {
      return override(
        trackId: trackId,
        text: text,
        startMs: startMs,
        durationMs: durationMs,
      );
    }
    // Caption style chosen in the Captions panel (default: dark box,
    // bottom-centre) — the same preset definitions the Text panel uses.
    final style = captionStylePresetById(state.captionStyleId).properties;
    final clip = await _ref.read(editorProvider.notifier).addTextClip(
          trackId: trackId,
          text: text,
          fontFamily: style.fontFamily,
          fontSize: style.fontSize,
          colorHex: style.colorHex,
          positionX: style.positionX,
          positionY: style.positionY,
          startMs: startMs,
          durationMs: durationMs,
          styleExtras: style.styleExtras,
        );
    return clip?.id;
  }

  void toggleSegmentSelection(String segmentId) {
    final segments = state.segments.map((s) {
      if (s.id == segmentId) {
        return s.copyWith(selected: !s.selected);
      }
      return s;
    }).toList();
    state = state.copyWith(segments: segments);
  }

  void selectAllSegments() {
    final segments =
        state.segments.map((s) => s.copyWith(selected: true)).toList();
    state = state.copyWith(segments: segments);
  }

  void deselectAllSegments() {
    final segments =
        state.segments.map((s) => s.copyWith(selected: false)).toList();
    state = state.copyWith(segments: segments);
  }

  void toggleSelectAll() {
    if (state.allSelected) {
      deselectAllSegments();
    } else {
      selectAllSegments();
    }
  }

  /// Choose the caption style applied to cues added to the timeline.
  /// Unknown ids are ignored so a stale persisted choice cannot break
  /// caption creation (creation itself also falls back to the default).
  void selectCaptionStyle(String styleId) {
    if (!captionStylePresets.any((preset) => preset.id == styleId)) return;
    if (state.captionStyleId == styleId) return;
    state = state.copyWith(captionStyleId: styleId);
  }

  void updateSegmentText(String segmentId, String newText) {
    final segments = state.segments.map((s) {
      if (s.id == segmentId) {
        return s.copyWith(text: newText);
      }
      return s;
    }).toList();
    state = state.copyWith(segments: segments);
  }

  void clearErrorMessage() {
    state = state.copyWith(clearError: true);
  }

  void clearTranscription() {
    state = const TranscriptionState();
  }
}

/// Provider for the caption-cue notifier.
final transcriptionProvider =
    StateNotifierProvider<TranscriptionNotifier, TranscriptionState>((ref) {
  return TranscriptionNotifier(ref);
});
