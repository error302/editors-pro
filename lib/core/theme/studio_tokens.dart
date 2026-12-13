import 'package:flutter/material.dart';

/// Editors Pro canonical design tokens (master plan §4.4.A).
///
/// Neutral controls, near-black canvas, graphite panels. Everything in the
/// editor and studio chrome should read from here rather than inventing
/// per-screen values, so a change lands everywhere at once.
class StudioColors {
  StudioColors._();

  // Neutral chrome keeps the viewer and color tools visually independent.
  static const Color control = Color(0xFFDEE1E5);
  static const Color controlSoft = Color(0x1FDEE1E5);
  static const Color controlBorder = Color(0x66DEE1E5);
  static const Color blue = Color(0xFF328BFF); // Blue histogram channel.

  // Surfaces.
  static const Color canvas = Color(0xFF0B0C0F);
  static const Color surface = Color(0xFF16181D);
  static const Color elevated = Color(0xFF24272E);
  static const Color elevatedHigh = Color(0xFF2C3038);
  static const Color hairline = Color(0xFF2A2E36);
  static const Color videoCanvas = Color(0xFF000000);

  // Text.
  static const Color textPrimary = Color(0xFFF5F5F7);
  static const Color textSecondary = Color(0xFF989DA8);
  static const Color textTertiary = Color(0xFF6C727E);

  // Semantics.
  static const Color success = Color(0xFF30D158);
  static const Color warning = Color(0xFFFFB340);
  static const Color error = Color(0xFFFF453A);

  // Track accents — distinguishable, low saturation.
  static const Color trackVideo = Color(0xFF91A7B9);
  static const Color trackAudio = Color(0xFF84AF9F);
  static const Color trackText = Color(0xFFB2A5C3);
  static const Color trackOverlay = Color(0xFFC6AB85);
  static const Color playhead = Color(0xFFE67D70);
}

class StudioSpace {
  StudioSpace._();
  static const double x1 = 4;
  static const double x2 = 8;
  static const double x3 = 12;
  static const double x4 = 16;
  static const double x5 = 20;
  static const double x6 = 24;
  static const double x8 = 32;
  static const double screenGutter = 16;
  static const double panelGutter = 10;
  static const double touchTarget = 48;
}

class StudioRadius {
  StudioRadius._();
  static const double control = 10;
  static const double card = 14;
  static const double sheet = 26;
  static const double capsule = 999;
}

/// Motion language: short, physical, and never in the way of the picture.
///
/// The durations follow the master plan (150–250 ms for controls, 250–320 ms
/// for sheets) and every curve is a real Material cubic so reduced-motion
/// fallbacks stay predictable.
class StudioMotion {
  StudioMotion._();

  static const Duration instant = Duration(milliseconds: 90);
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration normal = Duration(milliseconds: 220);

  /// Snappy timing — fast out of the gate, settled landing.
  static const Curve snappy = Cubic(0.2, 0.9, 0.1, 1);

  /// Slow in & slow out — symmetric ease for larger movements.
  static const Curve standard = Cubic(0.32, 0.72, 0, 1);

  /// Overshoot for press release / sheet spring.
  static const Curve spring = Cubic(0.18, 1.32, 0.4, 1);

  /// Honour the platform's reduced-motion setting.
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;
}

/// Shared text styles that keep timecode and numeric fields on tabular
/// figures (master plan §4.4.A typography).
class StudioText {
  StudioText._();

  static const List<FontFeature> tabular = [FontFeature.tabularFigures()];

  static const TextStyle timecode = TextStyle(
    fontFamily: 'monospace',
    fontSize: 12,
    height: 1.1,
    letterSpacing: 0.2,
    color: StudioColors.textPrimary,
    fontFeatures: tabular,
  );

  static const TextStyle sectionLabel = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.2,
    color: StudioColors.textSecondary,
  );
}
