import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/engine_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/project_model.dart';
import '../../../src/rust/api/bridge_api.dart' show getCurrentMeters;
import '../../projects/providers/project_provider.dart';

/// Reads the current peak/RMS meters from the engine.
///
/// Overridable for tests so the meter can be exercised without a live
/// native engine.
typedef AudioMeterReader = Future<Map<String, dynamic>?> Function();

/// Real-time audio level meter bridge — a horizontal bar displayed at
/// the bottom of the editor showing per-track VU meters, a master stereo
/// meter (L/R), peak hold indicators, dB scale markings, and clip
/// indicators.
///
/// Levels are real: every 100ms the bridge polls `get_current_meters`,
/// which the Rust engine fills with the peak/RMS of the audio it last
/// mixed (during playback or export). A 50ms animation timer smooths the
/// changes, decays peak holds, and latches clip indicators. When playback
/// stops the last reading ages out and the meters fall to silence.
///
/// Color zones:
/// - Green: -60 dB to -20 dB
/// - Yellow: -20 dB to -6 dB
/// - Red: -6 dB to +6 dB
///
/// Clip indicator stays lit (red dot) if the level exceeds 0 dB.
class AudioMeterBridge extends ConsumerStatefulWidget {
  const AudioMeterBridge({super.key, this.meterReader});

  /// Optional meter source. Defaults to the native engine bridge; tests
  /// inject a fake reader.
  final AudioMeterReader? meterReader;

  @override
  ConsumerState<AudioMeterBridge> createState() => _AudioMeterBridgeState();
}

class _AudioMeterBridgeState extends ConsumerState<AudioMeterBridge> {
  /// 50ms animation tick: smooths level changes, decays peak holds.
  Timer? _animationTimer;

  /// 100ms poll of the engine's real peak/RMS meters.
  Timer? _pollTimer;
  bool _polling = false;

  /// Latest engine meter targets, keyed by track ID.
  final Map<String, _MeterTarget> _targets = {};
  double _targetMasterLevelL = _dbFloor;
  double _targetMasterLevelR = _dbFloor;
  double _targetMasterPeakL = _dbFloor;
  double _targetMasterPeakR = _dbFloor;

  /// Animation ticks since the last *fresh* engine reading. Readings older
  /// than [_staleTicks] decay to silence, which covers pause and stop.
  int _ticksSinceReading = 0;

  /// Last engine meter sequence observed. The engine stamps every mix with a
  /// new number, so an unchanged sequence means no new audio was rendered
  /// (playback paused or stopped) even though `get_current_meters` keeps
  /// returning the previous snapshot.
  int? _lastSequence;

  /// Displayed (smoothed) level per track, in dB.
  final Map<String, double> _trackLevels = {};

  /// Peak hold for each track (the thin line that falls slowly).
  final Map<String, double> _trackPeaks = {};

  /// Clip indicator state per track (true if level exceeded 0 dB).
  final Map<String, bool> _trackClipped = {};

  /// Master L/R channel levels in dB.
  double _masterL = -60.0;
  double _masterR = -60.0;

  /// Master L/R peak hold in dB.
  double _masterPeakL = -60.0;
  double _masterPeakR = -60.0;

  /// Master clip indicators.
  bool _masterClippedL = false;
  bool _masterClippedR = false;

  /// Peak hold decay rate in dB per tick (50ms).
  static const double _peakDecayRate = 1.5;

  /// Level release rate in dB per tick (50ms). Attack is instant.
  static const double _releaseRate = 2.0;

  /// The dB floor (silence).
  static const double _dbFloor = -60.0;

  /// The dB ceiling (max display).
  static const double _dbCeiling = 6.0;

  /// How often the engine is polled for fresh meters.
  static const Duration _pollInterval = Duration(milliseconds: 100);

  /// Readings older than this many 50ms animation ticks (≈400ms) are
  /// treated as silence because playback stopped.
  static const int _staleTicks = 8;

  @override
  void initState() {
    super.initState();
    _pollMeters();
    _pollTimer = Timer.periodic(_pollInterval, (_) => _pollMeters());
    _animationTimer =
        Timer.periodic(const Duration(milliseconds: 50), (_) => _animate());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _animationTimer?.cancel();
    super.dispose();
  }

  bool get _hasFreshReading => _ticksSinceReading <= _staleTicks;

  /// Poll the engine for the peak/RMS meters of the audio it last mixed.
  ///
  /// The engine refreshes these at ~30fps while audio plays (and during
  /// export). When playback stops the reading simply ages out and the
  /// meters fall to silence instead of freezing.
  Future<void> _pollMeters() async {
    if (_polling) return;
    final reader = widget.meterReader;
    if (reader == null && !EngineService.instance.isInitialized) return;
    _polling = true;
    try {
      final result = await (reader ?? getCurrentMeters)();
      if (!mounted || result == null) return;

      // The engine keeps the last snapshot available after playback stops.
      // Only a changed sequence proves the mixer rendered new audio; a
      // repeated one must age out so the meters fall instead of freezing.
      final sequence = result['sequence'];
      if (sequence is int) {
        if (sequence == _lastSequence) return;
        _lastSequence = sequence;
      }

      final targets = <String, _MeterTarget>{};
      final rawTracks = result['tracks'];
      if (rawTracks is List) {
        for (final raw in rawTracks) {
          if (raw is! Map) continue;
          final id = raw['track_id'];
          if (id is! String) continue;
          targets[id] = _MeterTarget(
            levelDb: _asDb(raw['rms_db']),
            peakDb: _asDb(raw['peak_db']),
          );
        }
      }
      setState(() {
        _targets
          ..clear()
          ..addAll(targets);
        _targetMasterLevelL = _asDb(result['master_rms_l_db']);
        _targetMasterLevelR = _asDb(result['master_rms_r_db']);
        _targetMasterPeakL = _asDb(result['master_peak_l_db']);
        _targetMasterPeakR = _asDb(result['master_peak_r_db']);
        _ticksSinceReading = 0;
      });
    } catch (error) {
      developer.log(
        'Audio meter poll failed: $error',
        name: 'AudioMeterBridge',
      );
    } finally {
      _polling = false;
    }
  }

  double _asDb(dynamic value) {
    final db = value is num ? value.toDouble() : _dbFloor;
    if (!db.isFinite) return _dbFloor;
    return db.clamp(_dbFloor, _dbCeiling);
  }

  /// Advance displayed levels one animation tick: instant attack, eased
  /// release, peak-hold decay and clip latching.
  void _animate() {
    if (!mounted) return;
    _ticksSinceReading++;
    final fresh = _hasFreshReading;
    final ids = <String>{
      ..._trackLevels.keys,
      ..._targets.keys,
      ...?ref.read(currentProjectProvider)?.tracks.map((track) => track.id),
    };
    var changed = false;

    for (final id in ids) {
      final target = fresh ? (_targets[id]?.levelDb ?? _dbFloor) : _dbFloor;
      final peakTarget = fresh ? (_targets[id]?.peakDb ?? _dbFloor) : _dbFloor;

      final oldLevel = _trackLevels[id] ?? _dbFloor;
      final level = _advance(oldLevel, target);
      if (level != oldLevel) {
        _trackLevels[id] = level;
        changed = true;
      }

      final oldPeak = _trackPeaks[id] ?? _dbFloor;
      final peak = _advancePeak(oldPeak, peakTarget);
      if (peak != oldPeak) {
        _trackPeaks[id] = peak;
        changed = true;
      }

      if (peakTarget >= 0.0 && _trackClipped[id] != true) {
        _trackClipped[id] = true;
        changed = true;
      }
    }

    final masterLevelL =
        _advance(_masterL, fresh ? _targetMasterLevelL : _dbFloor);
    final masterLevelR =
        _advance(_masterR, fresh ? _targetMasterLevelR : _dbFloor);
    if (masterLevelL != _masterL) {
      _masterL = masterLevelL;
      changed = true;
    }
    if (masterLevelR != _masterR) {
      _masterR = masterLevelR;
      changed = true;
    }

    final masterPeakL =
        _advancePeak(_masterPeakL, fresh ? _targetMasterPeakL : _dbFloor);
    final masterPeakR =
        _advancePeak(_masterPeakR, fresh ? _targetMasterPeakR : _dbFloor);
    if (masterPeakL != _masterPeakL) {
      _masterPeakL = masterPeakL;
      changed = true;
    }
    if (masterPeakR != _masterPeakR) {
      _masterPeakR = masterPeakR;
      changed = true;
    }

    if (fresh && _targetMasterPeakL >= 0.0 && !_masterClippedL) {
      _masterClippedL = true;
      changed = true;
    }
    if (fresh && _targetMasterPeakR >= 0.0 && !_masterClippedR) {
      _masterClippedR = true;
      changed = true;
    }

    if (changed) {
      setState(() {});
    }
  }

  double _advance(double current, double target) {
    final next =
        target >= current ? target : math.max(target, current - _releaseRate);
    return next.clamp(_dbFloor, _dbCeiling);
  }

  double _advancePeak(double current, double target) {
    final next =
        target >= current ? target : math.max(_dbFloor, current - _peakDecayRate);
    return next.clamp(_dbFloor, _dbCeiling);
  }

  @override
  Widget build(BuildContext context) {
    final project = ref.watch(currentProjectProvider);
    final tracks = project?.tracks ?? [];

    return Container(
      height: 44,
      decoration: const BoxDecoration(
        color: AppTheme.surface,
        border: Border(top: BorderSide(color: AppTheme.border)),
      ),
      child: Row(
        children: [
          // dB scale markings
          _buildDbScale(),

          // Vertical divider
          Container(width: 1, color: AppTheme.border),

          // Per-track VU meters
          Expanded(
            child: tracks.isEmpty
                ? const Center(
                    child: Text(
                      'No tracks',
                      style: TextStyle(
                        color: AppTheme.textDisabled,
                        fontSize: 10,
                      ),
                    ),
                  )
                : ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    itemCount: tracks.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 4),
                    itemBuilder: (context, index) {
                      final track = tracks[index];
                      final level = _trackLevels[track.id] ?? _dbFloor;
                      final peak = _trackPeaks[track.id] ?? _dbFloor;
                      final clipped = _trackClipped[track.id] ?? false;
                      return _TrackMeter(
                        trackName: track.name,
                        trackType: track.trackType,
                        level: level,
                        peak: peak,
                        clipped: clipped,
                        onClearClip: () {
                          setState(() {
                            _trackClipped[track.id] = false;
                          });
                        },
                      );
                    },
                  ),
          ),

          // Vertical divider
          Container(width: 1, color: AppTheme.border),

          // Master stereo meter (L/R)
          _buildMasterMeter(),
        ],
      ),
    );
  }

  /// Build the dB scale markings on the left side.
  Widget _buildDbScale() {
    const markings = [-60, -40, -20, -10, -6, -3, 0, 3, 6];

    return SizedBox(
      width: 36,
      child: CustomPaint(
        painter: _DbScalePainter(markings: markings),
        size: Size.infinite,
      ),
    );
  }

  /// Build the master stereo meter (L/R channels).
  Widget _buildMasterMeter() {
    return Semantics(
      container: true,
      label: 'Master meter',
      value: 'left ${_formatMeterDb(_masterL)}, right ${_formatMeterDb(_masterR)}',
      child: Container(
      width: 80,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Row(
        children: [
          // Label
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text(
                'M',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                  fontSize: 8,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              // Clip reset button
              if (_masterClippedL || _masterClippedR)
                GestureDetector(
                  onTap: () {
                    setState(() {
                      _masterClippedL = false;
                      _masterClippedR = false;
                    });
                  },
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: AppTheme.error,
                      shape: BoxShape.circle,
                    ),
                  ),
                )
              else
                Container(
                  width: 8,
                  height: 8,
                  decoration: const BoxDecoration(
                    color: AppTheme.border,
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
          const SizedBox(width: 4),

          // L channel
          _StereoChannelMeter(
            label: 'L',
            level: _masterL,
            peak: _masterPeakL,
            clipped: _masterClippedL,
          ),
          const SizedBox(width: 2),

          // R channel
          _StereoChannelMeter(
            label: 'R',
            level: _masterR,
            peak: _masterPeakR,
            clipped: _masterClippedR,
          ),
        ],
      ),
      ),
    );
  }
}

/// Engine-provided meter target for one track.
class _MeterTarget {
  const _MeterTarget({required this.levelDb, required this.peakDb});
  final double levelDb;
  final double peakDb;
}

// ═══════════════════════════════════════════════════════════════════════
// Per-track VU meter
// ═══════════════════════════════════════════════════════════════════════

/// A thin vertical VU meter for a single track.
///
/// Shows:
/// - A filled bar indicating the current level (color-coded by zone)
/// - A thin peak hold line that falls slowly
/// - A clip indicator (red dot) if the level exceeded 0 dB
/// - The track name abbreviated below
/// Formats a meter level for accessibility and tests.
String _formatMeterDb(double db) {
  if (db <= -59.5) return 'silent';
  final sign = db > 0 ? '+' : '';
  return '$sign${db.toStringAsFixed(1)} dB';
}

class _TrackMeter extends StatelessWidget {
  const _TrackMeter({
    required this.trackName,
    required this.trackType,
    required this.level,
    required this.peak,
    required this.clipped,
    required this.onClearClip,
  });
  final String trackName;
  final TrackType trackType;
  final double level; // in dB
  final double peak; // in dB
  final bool clipped;
  final VoidCallback onClearClip;

  @override
  Widget build(BuildContext context) {
    final trackColor = _trackTypeColor(trackType);

    return Semantics(
      container: true,
      label: '$trackName meter',
      value: _formatMeterDb(level),
      child: GestureDetector(
        onTap: clipped ? onClearClip : null,
        child: Column(
        children: [
          // Meter bar
          Expanded(
            child: CustomPaint(
              painter: _VuMeterPainter(
                level: level,
                peak: peak,
                clipped: clipped,
                trackColor: trackColor,
              ),
              size: const Size(12, double.infinity),
            ),
          ),
          const SizedBox(height: 2),

          // Track name (abbreviated)
          Text(
            trackName.length > 3 ? trackName.substring(0, 3) : trackName,
            style: TextStyle(
              color: trackColor.withValues(alpha: 0.7),
              fontSize: 7,
              fontWeight: FontWeight.w600,
            ),
          ),
          ],
        ),
      ),
    );
  }

  Color _trackTypeColor(TrackType type) {
    switch (type) {
      case TrackType.video:
        return AppTheme.videoTrackColor;
      case TrackType.audio:
        return AppTheme.audioTrackColor;
      case TrackType.text:
        return AppTheme.textTrackColor;
      case TrackType.effect:
        return AppTheme.effectTrackColor;
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════
// Stereo channel meter (L/R for master)
// ═══════════════════════════════════════════════════════════════════════

/// A single channel meter for the master stereo display.
class _StereoChannelMeter extends StatelessWidget {
  const _StereoChannelMeter({
    required this.label,
    required this.level,
    required this.peak,
    required this.clipped,
  });
  final String label;
  final double level; // in dB
  final double peak; // in dB
  final bool clipped;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Label
        Text(
          label,
          style: const TextStyle(
            color: AppTheme.textDisabled,
            fontSize: 7,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 1),

        // Meter bar
        Expanded(
          child: CustomPaint(
            painter: _VuMeterPainter(
              level: level,
              peak: peak,
              clipped: clipped,
              trackColor: AppTheme.primary,
            ),
            size: const Size(16, double.infinity),
          ),
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════
// VU Meter Painter
// ═══════════════════════════════════════════════════════════════════════

/// Custom painter that renders a vertical VU meter bar with color zones,
/// peak hold indicator, and clip indicator.
///
/// Color zones:
/// - Green: -60 dB to -20 dB
/// - Yellow: -20 dB to -6 dB
/// - Red: -6 dB to +6 dB
class _VuMeterPainter extends CustomPainter {
  _VuMeterPainter({
    required this.level,
    required this.peak,
    required this.clipped,
    required this.trackColor,
  });
  final double level; // in dB
  final double peak; // in dB
  final bool clipped;
  final Color trackColor;

  static const double _dbFloor = -60.0;
  static const double _dbCeiling = 6.0;

  // Zone boundaries in dB
  static const double _greenYellow = -20.0;
  static const double _yellowRed = -6.0;

  // Zone colors
  static const Color _greenColor = Color(0xFF00D9A0);
  static const Color _yellowColor = Color(0xFFFFB84D);
  static const Color _redColor = Color(0xFFFF5C5C);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final width = size.width;
    final height = size.height;

    // Background
    final bgPaint = Paint()..color = const Color(0xFF0A0A14);
    final bgRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, width, height),
      Radius.circular(width / 4),
    );
    canvas.drawRRect(bgRect, bgPaint);

    // Calculate level as a fraction of the total range
    final levelFraction = _dbToFraction(level);
    final peakFraction = _dbToFraction(peak);

    // Draw segmented meter bars
    final segmentCount = (height / 3).floor(); // 3px segments with 1px gaps
    const segmentHeight = 2.0;
    const gapHeight = 1.0;
    const totalSegmentSpace = segmentHeight + gapHeight;

    for (var i = 0; i < segmentCount; i++) {
      // i=0 is the top (highest dB), i=segmentCount-1 is the bottom (lowest dB)
      final segmentFraction = 1.0 - (i / segmentCount);

      // Only draw segments up to the current level
      if (segmentFraction > levelFraction) continue;

      final y = height - (i + 1) * totalSegmentSpace;
      if (y < 0) break;

      final segmentDb = _fractionToDb(segmentFraction);
      final color = _zoneColor(segmentDb);

      canvas.drawRect(
        Rect.fromLTWH(1, y, width - 2, segmentHeight),
        Paint()..color = color,
      );
    }

    // Draw peak hold indicator (a thin bright line)
    if (peak > _dbFloor + 1) {
      final peakY = height * (1 - peakFraction);
      final peakColor = _zoneColor(_fractionToDb(peakFraction));
      canvas.drawLine(
        Offset(0, peakY),
        Offset(width, peakY),
        Paint()
          ..color = peakColor
          ..strokeWidth = 1.5,
      );
    }

    // Draw clip indicator (red dot at the top)
    if (clipped) {
      canvas.drawCircle(
        Offset(width / 2, 3),
        2.5,
        Paint()..color = _redColor,
      );
    }
  }

  /// Convert a dB value to a fraction (0.0 = silence, 1.0 = max).
  double _dbToFraction(double db) {
    if (db <= _dbFloor) return 0.0;
    if (db >= _dbCeiling) return 1.0;
    return (db - _dbFloor) / (_dbCeiling - _dbFloor);
  }

  /// Convert a fraction back to dB.
  double _fractionToDb(double fraction) {
    return _dbFloor + fraction * (_dbCeiling - _dbFloor);
  }

  /// Get the color for a given dB level.
  Color _zoneColor(double db) {
    if (db >= _yellowRed) return _redColor;
    if (db >= _greenYellow) return _yellowColor;
    return _greenColor;
  }

  @override
  bool shouldRepaint(covariant _VuMeterPainter oldDelegate) =>
      level != oldDelegate.level ||
      peak != oldDelegate.peak ||
      clipped != oldDelegate.clipped;
}

// ═══════════════════════════════════════════════════════════════════════
// dB Scale Painter
// ═══════════════════════════════════════════════════════════════════════

/// Custom painter that renders dB scale markings on the left side of
/// the meter bridge.
class _DbScalePainter extends CustomPainter {
  _DbScalePainter({required this.markings});
  final List<int> markings;

  static const double _dbFloor = -60.0;
  static const double _dbCeiling = 6.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // Draw tick marks and labels
    for (final db in markings) {
      final fraction = (db - _dbFloor) / (_dbCeiling - _dbFloor);
      final y = size.height * (1 - fraction);

      // Tick mark
      canvas.drawLine(
        Offset(size.width - 4, y),
        Offset(size.width, y),
        Paint()
          ..color = AppTheme.textDisabled.withValues(alpha: 0.4)
          ..strokeWidth = 0.5,
      );

      // Label
      final label = db >= 0 ? '+$db' : '$db';
      final textSpan = TextSpan(
        text: label,
        style: TextStyle(
          color: db >= 0
              ? AppTheme.error.withValues(alpha: 0.7)
              : AppTheme.textDisabled.withValues(alpha: 0.6),
          fontSize: 6,
          fontFamily: 'monospace',
        ),
      );
      final textPainter = TextPainter(
        text: textSpan,
        textDirection: TextDirection.ltr,
      );
      textPainter.layout();
      textPainter.paint(
        canvas,
        Offset(size.width - 6 - textPainter.width, y - textPainter.height / 2),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DbScalePainter oldDelegate) =>
      markings != oldDelegate.markings;
}
