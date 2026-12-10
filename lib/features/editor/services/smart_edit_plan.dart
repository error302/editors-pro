import 'dart:convert';

import '../../../data/models/project_model.dart';

enum SmartEditCommand { split, trimStart, trimEnd, keepRange }

typedef SmartEditTarget = ({
  String projectId,
  String trackId,
  String clipId,
  String assetId,
  int startMs,
  int durationMs,
  int sourceInMs,
  int sourceOutMs,
  double speed,
});

SmartEditTarget? smartEditTarget(ProjectModel? project, String? selectedId) {
  if (project == null || selectedId == null) return null;
  for (final track in project.tracks) {
    if (track.locked ||
        (track.trackType != TrackType.video &&
            track.trackType != TrackType.audio)) {
      continue;
    }
    for (final clip in track.clips) {
      if (clip.id == selectedId && !clip.locked) {
        return (
          projectId: project.id,
          trackId: track.id,
          clipId: clip.id,
          assetId: clip.assetId,
          startMs: clip.startMs,
          durationMs: clip.durationMs,
          sourceInMs: clip.trimStartMs,
          sourceOutMs: clip.trimEndMs,
          speed: clip.speed,
        );
      }
    }
  }
  return null;
}

/// A validated edit or cut batch, fixed to the clip and timeline reviewed.
class SmartEditPlan {
  const SmartEditPlan._(this.command, this.timesMs, this.target, this.revision,
      {this.keep});

  final SmartEditCommand command;
  final List<int> timesMs;
  final ({int startMs, int endMs})? keep;
  int get timeMs => keep?.startMs ?? timesMs.first;
  final SmartEditTarget target;
  final int revision;

  static final _request = RegExp(
    r'^(split|cut|trim start|trim end)(?: (?:this |selected )?clip)? (?:at|to) (.+)$',
  );
  static final _seconds =
      RegExp(r'^(\d{1,6})(?:\.(\d{1,3}))? *(?:s|sec|seconds?)$');
  static final _clock =
      RegExp(r'^(\d{1,2}):([0-5]\d)(?::([0-5]\d))?(?:\.(\d{1,3}))?$');
  static final _separators = RegExp(r' *, *(?:and +)?| +and +');
  static final _keepRequest = RegExp(
    r'^keep(?: (?:this |selected )?clip)? (?:from )?(.+?) to (.+?)(?: and split at (.+))?$',
  );

  factory SmartEditPlan.fromAudioAnalysis({
    required SmartEditTarget target,
    required int revision,
    required (int, int)? keep,
    required List<int> cutsMs,
  }) {
    final start = target.startMs;
    if (keep case (final from, final to)) {
      return _range(start + from, start + to, const [], target, revision);
    }
    return _validated(SmartEditCommand.split,
        cutsMs.map((time) => start + time).toList(), target, revision);
  }

  factory SmartEditPlan.fromRequest(
    String request, {
    required SmartEditTarget target,
    required int playheadMs,
    required int revision,
  }) {
    if (request.length > 160)
      throw const FormatException('Use one short edit request.');
    final normalized =
        request.trim().toLowerCase().replaceAll(RegExp(r' +'), ' ');
    int timelinePoint(String token) => switch (token) {
          'playhead' || 'the playhead' => playheadMs,
          'clip start' => target.startMs,
          'clip end' => target.startMs + target.durationMs,
          _ => _parseTime(token),
        };
    if (_keepRequest.firstMatch(normalized) case final range?) {
      final cuts =
          range.group(3)?.split(_separators).map(timelinePoint).toList() ??
              <int>[];
      return _range(
        timelinePoint(range.group(1)!),
        timelinePoint(range.group(2)!),
        cuts,
        target,
        revision,
      );
    }
    final match = _request.firstMatch(normalized);
    if (match == null) {
      throw const FormatException(
          'Try “split at playhead” or “trim end to 00:08”.');
    }
    final tokens = match.group(2)!.split(_separators);
    final command = switch (match.group(1)) {
      'trim start' => SmartEditCommand.trimStart,
      'trim end' => SmartEditCommand.trimEnd,
      _ => SmartEditCommand.split,
    };
    return _validated(
      command,
      tokens.map(timelinePoint).toList(),
      target,
      revision,
    );
  }

  factory SmartEditPlan.fromProvider(
    String payload, {
    required SmartEditTarget target,
    required int revision,
  }) {
    if (payload.length > 1024) {
      throw const FormatException('The OpenAI proposal was too large.');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } on FormatException {
      throw const FormatException(
          'OpenAI did not return a valid timeline edit.');
    }
    if (decoded is! Map<String, dynamic> ||
        decoded.length != 4 ||
        !decoded.containsKey('command') ||
        !decoded.containsKey('keep_start_ms') ||
        !decoded.containsKey('keep_end_ms') ||
        decoded['times_ms'] is! List<dynamic>) {
      throw const FormatException(
          'OpenAI did not return a valid timeline edit.');
    }
    final times = decoded['times_ms'] as List<dynamic>;
    if (times.length > 8 || times.any((time) => time is! int)) {
      throw const FormatException(
          'The proposal needs up to eight whole millisecond times.');
    }
    final start = decoded['keep_start_ms'];
    final end = decoded['keep_end_ms'];
    if (decoded['command'] == 'keep_range') {
      if (start is! int || end is! int) {
        throw const FormatException(
            'The retained range needs two whole millisecond times.');
      }
      return _range(start, end, times.cast<int>(), target, revision);
    }
    if (start != null || end != null) {
      throw const FormatException(
          'The proposal combines incompatible edit operations.');
    }
    if (decoded['command'] == 'unsupported' && times.isEmpty) {
      throw const FormatException(
          'That request needs an edit beyond split or trim.');
    }
    final command = switch (decoded['command']) {
      'split' => SmartEditCommand.split,
      'trim_start' => SmartEditCommand.trimStart,
      'trim_end' => SmartEditCommand.trimEnd,
      _ => throw const FormatException('OpenAI proposed an unsupported edit.'),
    };
    return _validated(command, times.cast<int>(), target, revision);
  }

  static SmartEditPlan _range(int start, int end, List<int> cuts,
      SmartEditTarget target, int revision) {
    final clipEnd = target.startMs + target.durationMs;
    if (start < target.startMs || end > clipEnd || start >= end) {
      throw const FormatException(
          'Choose a positive range within the selected clip.');
    }
    if (start == target.startMs && end == clipEnd && cuts.isEmpty) {
      throw const FormatException(
          'The retained range is already the entire clip.');
    }
    if (cuts.length > 8 ||
        cuts.toSet().length != cuts.length ||
        cuts.any((time) => time <= start || time >= end)) {
      throw const FormatException(
          'Choose up to eight distinct cut times inside the retained range.');
    }
    return SmartEditPlan._(
      SmartEditCommand.keepRange,
      List.unmodifiable([...cuts]..sort()),
      target,
      revision,
      keep: (startMs: start, endMs: end),
    );
  }

  static SmartEditPlan _validated(SmartEditCommand command, List<int> times,
      SmartEditTarget target, int revision) {
    if (times.isEmpty ||
        times.length > (command == SmartEditCommand.split ? 8 : 1)) {
      throw const FormatException('Choose up to eight cuts or a single trim.');
    }
    if (times.any((time) =>
        time <= target.startMs || time >= target.startMs + target.durationMs)) {
      throw const FormatException('Choose times inside the selected clip.');
    }
    if (times.toSet().length != times.length) {
      throw const FormatException('Choose a different time for each cut.');
    }
    return SmartEditPlan._(
      command,
      List.unmodifiable([...times]..sort()),
      target,
      revision,
    );
  }

  bool matches(SmartEditTarget? current, int currentRevision) =>
      target == current && revision == currentRevision;

  int get removedMs => switch (command) {
        SmartEditCommand.split => 0,
        SmartEditCommand.trimStart => timeMs - target.startMs,
        SmartEditCommand.trimEnd => target.startMs + target.durationMs - timeMs,
        SmartEditCommand.keepRange =>
          target.durationMs - (keep!.endMs - keep!.startMs),
      };

  static int _parseTime(String token) {
    if (_seconds.firstMatch(token) case final match?) {
      return int.parse(match.group(1)!) * 1000 + _milliseconds(match.group(2));
    }
    if (_clock.firstMatch(token) case final match?) {
      final first = int.parse(match.group(1)!);
      final second = int.parse(match.group(2)!);
      final third = match.group(3);
      final seconds = third == null
          ? first * 60 + second
          : first * 3600 + second * 60 + int.parse(third);
      return seconds * 1000 + _milliseconds(match.group(4));
    }
    throw const FormatException(
        'Use a timeline time such as 8s, 00:08.500, or playhead.');
  }

  static int _milliseconds(String? digits) =>
      digits == null ? 0 : int.parse(digits.padRight(3, '0'));
}
