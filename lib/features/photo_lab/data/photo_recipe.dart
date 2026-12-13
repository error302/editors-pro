/// Crop coordinates in the orientation-corrected, unrotated original.
class PhotoCrop {
  const PhotoCrop(
      {this.left = 0, this.top = 0, this.width = 1, this.height = 1});

  final double left;
  final double top;
  final double width;
  final double height;

  bool get isValid =>
      left.isFinite &&
      top.isFinite &&
      width.isFinite &&
      height.isFinite &&
      left >= 0 &&
      top >= 0 &&
      width > 0 &&
      height > 0 &&
      left + width <= 1.000000001 &&
      top + height <= 1.000000001;

  Map<String, double> toJson() => {
        'left': left,
        'top': top,
        'width': width,
        'height': height,
      };

  factory PhotoCrop.fromJson(Map<String, dynamic> json) {
    final crop = PhotoCrop(
      left: (json['left'] as num).toDouble(),
      top: (json['top'] as num).toDouble(),
      width: (json['width'] as num).toDouble(),
      height: (json['height'] as num).toDouble(),
    );
    if (!crop.isValid) throw const FormatException('Invalid photo crop');
    return crop;
  }
}

/// Centered crop with aspect ratio [ratio] (width / height) for a
/// [sourceWidth] x [sourceHeight] photo.
///
/// [PhotoCrop] coordinates are fractions of the original, unrotated image
/// and the engine crops *before* applying [quarterTurns] (see the crop in
/// `engine/src/photo_lab.rs`), so [ratio] is the aspect of the displayed /
/// exported result: with an odd quarter turn the stored crop uses the
/// reciprocal ratio in original pixels, which rotates back to [ratio].
/// With quarterTurns 0 or 2 the stored pixel ratio equals [ratio] exactly.
///
/// One dimension spans the full source and the other is derived from it,
/// so the ratio is preserved exactly in both landscape and portrait
/// sources (the derived fraction clamps at 1.0 on the spanning axis
/// instead of overflowing). The crop is centered on the slack axis.
PhotoCrop centeredCropForAspectRatio({
  required int sourceWidth,
  required int sourceHeight,
  required double ratio,
  int quarterTurns = 0,
}) {
  if (sourceWidth <= 0 || sourceHeight <= 0) {
    throw ArgumentError('Source dimensions must be positive');
  }
  if (!ratio.isFinite || ratio <= 0) {
    throw ArgumentError.value(ratio, 'ratio', 'Must be positive and finite');
  }
  final sourceRatio = sourceWidth / sourceHeight;
  final stored = quarterTurns.isOdd ? 1 / ratio : ratio;
  final width = (stored / sourceRatio).clamp(0.0, 1.0);
  final height = (sourceRatio / stored).clamp(0.0, 1.0);
  return PhotoCrop(
    left: (1 - width) / 2,
    top: (1 - height) / 2,
    width: width,
    height: height,
  );
}

enum PhotoMaskShape { radial, linear, brush }

/// One painted point, as a fraction of the orientation-corrected
/// original image (0..1 on both axes), mirroring the native brush
/// field coordinates in `engine/src/photo_lab.rs`.
class PhotoBrushPoint {
  const PhotoBrushPoint(this.x, this.y);

  final double x;
  final double y;

  bool get isValid => x.isFinite && y.isFinite && x >= 0 && x <= 1 && y >= 0 && y <= 1;

  List<double> toJson() => [x, y];

  @override
  bool operator ==(Object other) =>
      other is PhotoBrushPoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);
}

/// One brush stroke: the polyline through [points] (a lone point is a
/// single disc). [erase] strokes subtract from the mask's painted
/// field (`paint * (1 - erase)` natively) instead of adding to it.
/// Neutral (`erase == false`) is omitted from JSON.
class PhotoBrushStroke {
  const PhotoBrushStroke({required this.points, this.erase = false});

  final List<PhotoBrushPoint> points;
  final bool erase;

  bool get isValid =>
      points.isNotEmpty &&
      points.length <= PhotoMask.maxBrushPoints &&
      points.every((point) => point.isValid);

  Map<String, Object> toJson() => {
        if (erase) 'erase': true,
        'points': points.map((point) => point.toJson()).toList(),
      };

  factory PhotoBrushStroke.fromJson(Object? value) {
    if (value is! Map) throw const FormatException('Invalid photo brush stroke');
    for (final key in value.keys) {
      if (!{'erase', 'points'}.contains(key)) {
        throw const FormatException('Unknown photo brush stroke field');
      }
    }
    final erase = value['erase'] ?? false;
    if (erase is! bool) throw const FormatException('Invalid brush erase flag');
    final rawPoints = value['points'];
    if (rawPoints is! List) throw const FormatException('Invalid brush points');
    final points = <PhotoBrushPoint>[];
    for (final entry in rawPoints) {
      if (entry is! List || entry.length != 2 || entry[0] is! num || entry[1] is! num) {
        throw const FormatException('Invalid brush point');
      }
      points.add(PhotoBrushPoint(
          (entry[0] as num).toDouble(), (entry[1] as num).toDouble()));
    }
    final stroke = PhotoBrushStroke(
        points: List<PhotoBrushPoint>.unmodifiable(points), erase: erase);
    if (!stroke.isValid) throw const FormatException('Invalid photo brush stroke');
    return stroke;
  }
}

/// Exposure applied around a point in the orientation-corrected original.
///
/// The bounded adjustments ([contrast], [saturation], [warmth], each
/// -1..1 with neutral 0) were added after exposure-only masks. Neutral
/// values are omitted from JSON, so pre-existing recipes serialize
/// byte-identically and load with the new controls at neutral; the
/// native renderer treats a mask whose adjustments are all neutral
/// exactly like a legacy exposure-only mask.
class PhotoMask {
  const PhotoMask({
    required this.shape,
    this.centerX = 0.5,
    this.centerY = 0.5,
    this.size = 0.35,
    this.angle = 0,
    this.feather = 0.5,
    this.exposure = 0.75,
    this.opacity = 1,
    this.contrast = 0,
    this.saturation = 0,
    this.warmth = 0,
    this.strokes = const [],
  });

  /// Caps mirrored by the native validator (total points per mask).
  static const maxBrushStrokes = 64;
  static const maxBrushPoints = 200;

  final PhotoMaskShape shape;
  final double centerX, centerY, size, angle, feather, exposure, opacity;
  final double contrast, saturation, warmth;

  /// Paint/erase strokes for [PhotoMaskShape.brush] masks; for those,
  /// [size] is the brush radius as a fraction of the original short
  /// edge and [feather] its soft-edge fraction. Empty (and omitted
  /// from JSON) for radial/linear masks and legacy recipes.
  final List<PhotoBrushStroke> strokes;

  bool get isValid =>
      [centerX, centerY, feather, opacity].every((v) => v >= 0 && v <= 1) &&
      (shape == PhotoMaskShape.brush
          ? size >= 0.005 &&
              size <= 0.5 &&
              strokes.length <= maxBrushStrokes &&
              strokes.fold<int>(0, (sum, s) => sum + s.points.length) <=
                  maxBrushPoints &&
              strokes.every((stroke) => stroke.isValid)
          : size >= 0.05 && size <= 1 && strokes.isEmpty) &&
      angle.isFinite &&
      angle.abs() <= 180 &&
      exposure.isFinite &&
      exposure.abs() <= 3 &&
      [contrast, saturation, warmth].every((v) => v.isFinite && v.abs() <= 1);

  PhotoMask copyWith({
    PhotoMaskShape? shape,
    double? centerX,
    double? centerY,
    double? size,
    double? angle,
    double? feather,
    double? exposure,
    double? opacity,
    double? contrast,
    double? saturation,
    double? warmth,
    List<PhotoBrushStroke>? strokes,
  }) =>
      PhotoMask(
        shape: shape ?? this.shape,
        centerX: centerX ?? this.centerX,
        centerY: centerY ?? this.centerY,
        size: size ?? this.size,
        angle: angle ?? this.angle,
        feather: feather ?? this.feather,
        exposure: exposure ?? this.exposure,
        opacity: opacity ?? this.opacity,
        contrast: contrast ?? this.contrast,
        saturation: saturation ?? this.saturation,
        warmth: warmth ?? this.warmth,
        strokes: strokes == null ? this.strokes : List.unmodifiable(strokes),
      );

  Map<String, Object> toJson() => {
        'shape': shape.name,
        'center_x': centerX,
        'center_y': centerY,
        'size': size,
        'angle': angle,
        'feather': feather,
        'exposure': exposure,
        'opacity': opacity,
        if (contrast != 0) 'contrast': contrast,
        if (saturation != 0) 'saturation': saturation,
        if (warmth != 0) 'warmth': warmth,
        if (strokes.isNotEmpty)
          'strokes': strokes.map((stroke) => stroke.toJson()).toList(),
      };

  factory PhotoMask.fromJson(Map<String, dynamic> json) {
    if (json
        case {
          'shape': final String name,
          'center_x': final num centerX,
          'center_y': final num centerY,
          'size': final num size,
          'angle': final num angle,
          'feather': final num feather,
          'exposure': final num exposure,
          'opacity': final num opacity,
        }) {
      final shape = switch (name) {
        'radial' => PhotoMaskShape.radial,
        'linear' => PhotoMaskShape.linear,
        'brush' => PhotoMaskShape.brush,
        _ => throw const FormatException('Unknown photo mask shape'),
      };
      // Bounded adjustments are optional: legacy masks omit them and
      // load at neutral.
      double readAdjustment(String key) {
        final value = json[key];
        if (value == null) return 0;
        if (value is num) return value.toDouble();
        throw FormatException('Invalid photo mask adjustment: $key');
      }

      // Brush strokes are optional: legacy masks omit them.
      final rawStrokes = json['strokes'];
      final strokes = switch (rawStrokes) {
        null => const <PhotoBrushStroke>[],
        final List<dynamic> data => List<PhotoBrushStroke>.unmodifiable(
            data.map(PhotoBrushStroke.fromJson)),
        _ => throw const FormatException('Invalid photo brush strokes'),
      };

      final mask = PhotoMask(
        shape: shape,
        centerX: centerX.toDouble(),
        centerY: centerY.toDouble(),
        size: size.toDouble(),
        angle: angle.toDouble(),
        feather: feather.toDouble(),
        exposure: exposure.toDouble(),
        opacity: opacity.toDouble(),
        contrast: readAdjustment('contrast'),
        saturation: readAdjustment('saturation'),
        warmth: readAdjustment('warmth'),
        strokes: strokes,
      );
      if (mask.isValid) return mask;
    }
    throw const FormatException('Invalid photo mask');
  }
}

/// Source-space edits applied together when previewing or exporting.
class PhotoCloneSpot {
  const PhotoCloneSpot({
    required this.sourceX,
    required this.sourceY,
    required this.targetX,
    required this.targetY,
    required this.radius,
  });

  final double sourceX, sourceY, targetX, targetY, radius;

  bool get isValid =>
      [sourceX, sourceY, targetX, targetY].every((v) => v >= 0 && v <= 1) &&
      radius >= 0.005 &&
      radius <= 0.06;

  Map<String, double> toJson() => {
        'source_x': sourceX,
        'source_y': sourceY,
        'target_x': targetX,
        'target_y': targetY,
        'radius': radius,
      };

  factory PhotoCloneSpot.fromJson(Object? value) {
    if (value
        case {
          'source_x': num sourceX,
          'source_y': num sourceY,
          'target_x': num targetX,
          'target_y': num targetY,
          'radius': num radius,
        } when (value as Map).length == 5) {
      final spot = PhotoCloneSpot(
        sourceX: sourceX.toDouble(),
        sourceY: sourceY.toDouble(),
        targetX: targetX.toDouble(),
        targetY: targetY.toDouble(),
        radius: radius.toDouble(),
      );
      if (spot.isValid) return spot;
    }
    throw const FormatException('Invalid photo clone spot');
  }
}

/// One control point of a tone curve, in 0..1 input/output space.
class PhotoCurvePoint {
  const PhotoCurvePoint(this.x, this.y);

  final double x;
  final double y;

  PhotoCurvePoint copyWith({double? x, double? y}) =>
      PhotoCurvePoint(x ?? this.x, y ?? this.y);

  List<double> toJson() => [x, y];

  @override
  bool operator ==(Object other) =>
      other is PhotoCurvePoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);
}

enum PhotoCurveChannel { master, red, green, blue }

/// The straight-line curve: output equals input.
const straightCurve = [
  PhotoCurvePoint(0, 0),
  PhotoCurvePoint(1, 1),
];

bool _isStraightCurve(List<PhotoCurvePoint> points) =>
    points.length == 2 &&
    points[0] == straightCurve[0] &&
    points[1] == straightCurve[1];

/// Evaluate a curve at [x] with Catmull-Rom interpolation. Mirrors the
/// native renderer's sampling so the editor draws what will export.
double evaluatePhotoCurve(List<PhotoCurvePoint> points, double x) {
  if (points.isEmpty) return x.clamp(0, 1).toDouble();
  final input = x.clamp(0, 1).toDouble();
  var segment = points.length - 2;
  for (var i = 0; i < points.length - 1; i++) {
    if (input <= points[i + 1].x) {
      segment = i;
      break;
    }
  }
  final p1 = points[segment];
  final p2 = points[segment + 1];
  if (p2.x <= p1.x) return p1.y;
  // Phantom points are mirrored copies of the end segments, so a
  // two-point curve stays exactly linear instead of easing.
  final p0 = segment == 0
      ? PhotoCurvePoint(2 * p1.x - p2.x, 2 * p1.y - p2.y)
      : points[segment - 1];
  final p3 = segment + 2 >= points.length
      ? PhotoCurvePoint(2 * p2.x - p1.x, 2 * p2.y - p1.y)
      : points[segment + 2];
  final t = (input - p1.x) / (p2.x - p1.x);
  final t2 = t * t;
  final value = 0.5 *
      (2 * p1.y +
          (-p0.y + p2.y) * t +
          (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2 +
          (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t2 * t);
  return value.clamp(0, 1).toDouble();
}

/// Master plus per-channel tone curves. The master curve applies to
/// every channel first, then each channel curve its own channel.
class PhotoCurves {
  const PhotoCurves({
    this.master = straightCurve,
    this.red = straightCurve,
    this.green = straightCurve,
    this.blue = straightCurve,
  });

  static const maxPoints = 8;

  final List<PhotoCurvePoint> master;
  final List<PhotoCurvePoint> red;
  final List<PhotoCurvePoint> green;
  final List<PhotoCurvePoint> blue;

  List<PhotoCurvePoint> pointsFor(PhotoCurveChannel channel) =>
      switch (channel) {
        PhotoCurveChannel.master => master,
        PhotoCurveChannel.red => red,
        PhotoCurveChannel.green => green,
        PhotoCurveChannel.blue => blue,
      };

  PhotoCurves withChannel(
      PhotoCurveChannel channel, List<PhotoCurvePoint> points) {
    final safe = List<PhotoCurvePoint>.unmodifiable(points);
    return switch (channel) {
      PhotoCurveChannel.master =>
        PhotoCurves(master: safe, red: red, green: green, blue: blue),
      PhotoCurveChannel.red =>
        PhotoCurves(master: master, red: safe, green: green, blue: blue),
      PhotoCurveChannel.green =>
        PhotoCurves(master: master, red: red, green: safe, blue: blue),
      PhotoCurveChannel.blue =>
        PhotoCurves(master: master, red: red, green: green, blue: safe),
    };
  }

  bool get isIdentity =>
      _isStraightCurve(master) &&
      _isStraightCurve(red) &&
      _isStraightCurve(green) &&
      _isStraightCurve(blue);

  bool get isValid => [master, red, green, blue].every(_curveIsValid);

  static bool _curveIsValid(List<PhotoCurvePoint> points) =>
      points.length >= 2 &&
      points.length <= maxPoints &&
      points.first.x == 0 &&
      points.last.x == 1 &&
      points.every((point) =>
          point.x >= 0 &&
          point.x <= 1 &&
          point.y >= 0 &&
          point.y <= 1 &&
          point.x.isFinite &&
          point.y.isFinite) &&
      _strictlyIncreasing(points);

  static bool _strictlyIncreasing(List<PhotoCurvePoint> points) {
    for (var i = 1; i < points.length; i++) {
      if (points[i].x <= points[i - 1].x) return false;
    }
    return true;
  }

  Map<String, Object> toJson() => {
        'master': master.map((point) => point.toJson()).toList(),
        'red': red.map((point) => point.toJson()).toList(),
        'green': green.map((point) => point.toJson()).toList(),
        'blue': blue.map((point) => point.toJson()).toList(),
      };

  factory PhotoCurves.fromJson(Object? value) {
    if (value == null) return const PhotoCurves();
    if (value is! Map) throw const FormatException('Invalid photo curves');
    List<PhotoCurvePoint> read(Object? channel, String name) {
      if (channel == null) return straightCurve;
      if (channel is! List ||
          channel.length < 2 ||
          channel.length > maxPoints) {
        throw FormatException('Invalid photo curve: $name');
      }
      final points = <PhotoCurvePoint>[];
      for (final entry in channel) {
        if (entry is! List ||
            entry.length != 2 ||
            entry[0] is! num ||
            entry[1] is! num) {
          throw FormatException('Invalid photo curve point: $name');
        }
        points.add(PhotoCurvePoint(
            (entry[0] as num).toDouble(), (entry[1] as num).toDouble()));
      }
      if (!_curveIsValid(points)) {
        throw FormatException('Invalid photo curve: $name');
      }
      return List<PhotoCurvePoint>.unmodifiable(points);
    }

    for (final key in value.keys) {
      if (!{'master', 'red', 'green', 'blue'}.contains(key)) {
        throw const FormatException('Unknown photo curve channel');
      }
    }
    return PhotoCurves(
      master: read(value['master'], 'master'),
      red: read(value['red'], 'red'),
      green: read(value['green'], 'green'),
      blue: read(value['blue'], 'blue'),
    );
  }
}

/// Eight-band HSL mixer. [hue] shifts are degrees (-180..180);
/// [saturation] and [luminance] are -1..1 per band.
class PhotoHsl {
  const PhotoHsl({
    this.hue = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.saturation = const [0, 0, 0, 0, 0, 0, 0, 0],
    this.luminance = const [0, 0, 0, 0, 0, 0, 0, 0],
  });

  static const bandCount = 8;
  static const bandNames = [
    'Red',
    'Orange',
    'Yellow',
    'Green',
    'Aqua',
    'Blue',
    'Purple',
    'Magenta',
  ];

  final List<double> hue;
  final List<double> saturation;
  final List<double> luminance;

  bool get isNeutral =>
      hue.every((value) => value == 0) &&
      saturation.every((value) => value == 0) &&
      luminance.every((value) => value == 0);

  bool get isValid =>
      hue.length == bandCount &&
      saturation.length == bandCount &&
      luminance.length == bandCount &&
      hue.every((value) => value.isFinite && value.abs() <= 180) &&
      saturation.every((value) => value.isFinite && value.abs() <= 1) &&
      luminance.every((value) => value.isFinite && value.abs() <= 1);

  PhotoHsl copyWithBand(int band,
      {double? hue, double? saturation, double? luminance}) {
    List<double> replace(List<double> values, double? value) => value == null
        ? values
        : List<double>.unmodifiable([...values]..[band] = value);
    return PhotoHsl(
      hue: replace(this.hue, hue),
      saturation: replace(this.saturation, saturation),
      luminance: replace(this.luminance, luminance),
    );
  }

  Map<String, Object> toJson() => {
        'hue': hue,
        'saturation': saturation,
        'luminance': luminance,
      };

  factory PhotoHsl.fromJson(Object? value) {
    if (value == null) return const PhotoHsl();
    if (value is! Map) throw const FormatException('Invalid photo HSL mixer');
    for (final key in value.keys) {
      if (!{'hue', 'saturation', 'luminance'}.contains(key)) {
        throw const FormatException('Unknown photo HSL control');
      }
    }
    List<double> read(Object? entry, String name) {
      if (entry == null) return const [0, 0, 0, 0, 0, 0, 0, 0];
      if (entry is! List ||
          entry.length != bandCount ||
          entry.any((v) => v is! num)) {
        throw FormatException('Invalid photo HSL values: $name');
      }
      return List<double>.unmodifiable(entry.map((v) => (v as num).toDouble()));
    }

    final hsl = PhotoHsl(
      hue: read(value['hue'], 'hue'),
      saturation: read(value['saturation'], 'saturation'),
      luminance: read(value['luminance'], 'luminance'),
    );
    if (!hsl.isValid) throw const FormatException('Invalid photo HSL mixer');
    return hsl;
  }
}

/// The tone controls added after the original four adjustments:
/// Highlights/Shadows/Whites/Blacks (-1..1 tonal placement), Vibrance
/// (-1..1 selective saturation), Clarity/Texture (-1..1 local
/// contrast), Vignette (-1 brighten .. +1 darken corners) and Grain
/// (0..1). Captured as one value by a saved look so applying it
/// replaces the whole grade, mirroring curves/HSL. The native engine in
/// `engine/src/photo_lab.rs` defines the exact math per control.
class PhotoToneControls {
  const PhotoToneControls({
    this.highlights = 0,
    this.shadows = 0,
    this.whites = 0,
    this.blacks = 0,
    this.vibrance = 0,
    this.clarity = 0,
    this.texture = 0,
    this.vignette = 0,
    this.grain = 0,
  });

  static const names = [
    'highlights',
    'shadows',
    'whites',
    'blacks',
    'vibrance',
    'clarity',
    'texture',
    'vignette',
    'grain',
  ];

  final double highlights;
  final double shadows;
  final double whites;
  final double blacks;
  final double vibrance;
  final double clarity;
  final double texture;
  final double vignette;
  final double grain;

  factory PhotoToneControls.capture(PhotoRecipe recipe) => PhotoToneControls(
        highlights: recipe.highlights,
        shadows: recipe.shadows,
        whites: recipe.whites,
        blacks: recipe.blacks,
        vibrance: recipe.vibrance,
        clarity: recipe.clarity,
        texture: recipe.texture,
        vignette: recipe.vignette,
        grain: recipe.grain,
      );

  PhotoRecipe applyTo(PhotoRecipe recipe) => recipe.copyWith(
        highlights: highlights,
        shadows: shadows,
        whites: whites,
        blacks: blacks,
        vibrance: vibrance,
        clarity: clarity,
        texture: texture,
        vignette: vignette,
        grain: grain,
      );

  bool get isNeutral =>
      highlights == 0 &&
      shadows == 0 &&
      whites == 0 &&
      blacks == 0 &&
      vibrance == 0 &&
      clarity == 0 &&
      texture == 0 &&
      vignette == 0 &&
      grain == 0;

  bool get isValid =>
      [
        highlights,
        shadows,
        whites,
        blacks,
        vibrance,
        clarity,
        texture,
        vignette,
      ].every((value) => value.isFinite && value.abs() <= 1) &&
      grain.isFinite &&
      grain >= 0 &&
      grain <= 1;

  /// Only non-neutral entries, so a neutral tone block adds nothing
  /// to a recipe or look payload.
  Map<String, Object> toJson() => {
        if (highlights != 0) 'highlights': highlights,
        if (shadows != 0) 'shadows': shadows,
        if (whites != 0) 'whites': whites,
        if (blacks != 0) 'blacks': blacks,
        if (vibrance != 0) 'vibrance': vibrance,
        if (clarity != 0) 'clarity': clarity,
        if (texture != 0) 'texture': texture,
        if (vignette != 0) 'vignette': vignette,
        if (grain != 0) 'grain': grain,
      };

  factory PhotoToneControls.fromJson(Object? value) {
    if (value == null) return const PhotoToneControls();
    if (value is! Map) {
      throw const FormatException('Invalid photo tone controls');
    }
    for (final key in value.keys) {
      if (!names.contains(key)) {
        throw const FormatException('Unknown photo tone control');
      }
    }
    double read(String name) {
      final entry = value[name];
      if (entry == null) return 0;
      if (entry is num) return entry.toDouble();
      throw FormatException('Invalid photo tone value: $name');
    }

    final tone = PhotoToneControls(
      highlights: read('highlights'),
      shadows: read('shadows'),
      whites: read('whites'),
      blacks: read('blacks'),
      vibrance: read('vibrance'),
      clarity: read('clarity'),
      texture: read('texture'),
      vignette: read('vignette'),
      grain: read('grain'),
    );
    if (!tone.isValid) {
      throw const FormatException('Invalid photo tone controls');
    }
    return tone;
  }

  @override
  bool operator ==(Object other) =>
      other is PhotoToneControls &&
      other.highlights == highlights &&
      other.shadows == shadows &&
      other.whites == whites &&
      other.blacks == blacks &&
      other.vibrance == vibrance &&
      other.clarity == clarity &&
      other.texture == texture &&
      other.vignette == vignette &&
      other.grain == grain;

  @override
  int get hashCode => Object.hash(highlights, shadows, whites, blacks, vibrance,
      clarity, texture, vignette, grain);
}

/// The "finishing" part of a grade that [PhotoLook] presets capture:
/// white balance, detail (sharpen/NR), the B&W mixer and zone grading.
/// Same contract as [PhotoToneControls]: legacy looks have no finish
/// and apply with every one of these neutral.
class PhotoFinish {
  const PhotoFinish({
    this.temp = 0,
    this.tint = 0,
    this.sharpenAmount = 0,
    this.sharpenRadius = 0,
    this.sharpenThreshold = 0,
    this.luminanceNr = 0,
    this.colorNr = 0,
    this.monoEnabled = false,
    this.monoWeights = const [0, 0, 0, 0, 0, 0],
    this.gradingShadows = const [0, 0, 0],
    this.gradingMidtones = const [0, 0, 0],
    this.gradingHighlights = const [0, 0, 0],
  });

  final double temp;
  final double tint;
  final double sharpenAmount;
  final double sharpenRadius;
  final double sharpenThreshold;
  final double luminanceNr;
  final double colorNr;
  final bool monoEnabled;
  final List<double> monoWeights;
  final List<double> gradingShadows;
  final List<double> gradingMidtones;
  final List<double> gradingHighlights;

  factory PhotoFinish.capture(PhotoRecipe recipe) => PhotoFinish(
        temp: recipe.temp,
        tint: recipe.tint,
        sharpenAmount: recipe.sharpenAmount,
        sharpenRadius: recipe.sharpenRadius,
        sharpenThreshold: recipe.sharpenThreshold,
        luminanceNr: recipe.luminanceNr,
        colorNr: recipe.colorNr,
        monoEnabled: recipe.monoEnabled,
        monoWeights: recipe.monoWeights,
        gradingShadows: recipe.gradingShadows,
        gradingMidtones: recipe.gradingMidtones,
        gradingHighlights: recipe.gradingHighlights,
      );

  PhotoRecipe applyTo(PhotoRecipe recipe) => recipe.copyWith(
        temp: temp,
        tint: tint,
        sharpenAmount: sharpenAmount,
        sharpenRadius: sharpenRadius,
        sharpenThreshold: sharpenThreshold,
        luminanceNr: luminanceNr,
        colorNr: colorNr,
        monoEnabled: monoEnabled,
        monoWeights: monoWeights,
        gradingShadows: gradingShadows,
        gradingMidtones: gradingMidtones,
        gradingHighlights: gradingHighlights,
      );

  bool get isNeutral =>
      temp == 0 &&
      tint == 0 &&
      sharpenAmount == 0 &&
      sharpenRadius == 0 &&
      sharpenThreshold == 0 &&
      luminanceNr == 0 &&
      colorNr == 0 &&
      !monoEnabled &&
      monoWeights.every((value) => value == 0) &&
      gradingShadows.every((value) => value == 0) &&
      gradingMidtones.every((value) => value == 0) &&
      gradingHighlights.every((value) => value == 0);

  Map<String, Object> toJson() => {
        if (temp != 0) 'temp': temp,
        if (tint != 0) 'tint': tint,
        if (sharpenAmount != 0) 'sharpen_amount': sharpenAmount,
        if (sharpenRadius != 0) 'sharpen_radius': sharpenRadius,
        if (sharpenThreshold != 0) 'sharpen_threshold': sharpenThreshold,
        if (luminanceNr != 0) 'luminance_nr': luminanceNr,
        if (colorNr != 0) 'color_nr': colorNr,
        if (monoEnabled) 'mono_enabled': true,
        if (monoWeights.any((value) => value != 0))
          'mono_weights': monoWeights,
        if (!_gradingIsNeutral)
          'grading': {
            if (gradingShadows.any((value) => value != 0))
              'shadows': gradingShadows,
            if (gradingMidtones.any((value) => value != 0))
              'midtones': gradingMidtones,
            if (gradingHighlights.any((value) => value != 0))
              'highlights': gradingHighlights,
          },
      };

  factory PhotoFinish.fromJson(Object? value) {
    if (value == null) return const PhotoFinish();
    if (value is! Map) {
      throw const FormatException('Invalid photo finish');
    }
    const allowedKeys = {
      'temp',
      'tint',
      'sharpen_amount',
      'sharpen_radius',
      'sharpen_threshold',
      'luminance_nr',
      'color_nr',
      'mono_enabled',
      'mono_weights',
      'grading',
    };
    if (!value.keys.every(allowedKeys.contains)) {
      throw const FormatException('Unknown photo finish field');
    }
    double scalar(String name) {
      final entry = value[name];
      if (entry == null) return 0;
      if (entry is num) return entry.toDouble();
      throw FormatException('Invalid photo finish value: $name');
    }

    List<double> vector(Object? entry, int length, String name) {
      if (entry == null) return List<double>.filled(length, 0);
      if (entry is! List ||
          entry.length != length ||
          entry.any((item) => item is! num)) {
        throw FormatException('Invalid photo finish vector: $name');
      }
      return List<double>.unmodifiable(
          entry.map((item) => (item as num).toDouble()));
    }

    final monoFlag = value['mono_enabled'];
    if (monoFlag != null && monoFlag is! bool) {
      throw const FormatException('Invalid photo finish mono flag');
    }
    final grading = value['grading'];
    var shadows = const [0.0, 0.0, 0.0];
    var midtones = const [0.0, 0.0, 0.0];
    var highlights = const [0.0, 0.0, 0.0];
    if (grading != null) {
      if (grading is! Map ||
          !grading.keys
              .every({'shadows', 'midtones', 'highlights'}.contains)) {
        throw const FormatException('Invalid photo finish grading');
      }
      shadows = vector(grading['shadows'], 3, 'grading.shadows');
      midtones = vector(grading['midtones'], 3, 'grading.midtones');
      highlights = vector(grading['highlights'], 3, 'grading.highlights');
    }
    final finish = PhotoFinish(
      temp: scalar('temp'),
      tint: scalar('tint'),
      sharpenAmount: scalar('sharpen_amount'),
      sharpenRadius: scalar('sharpen_radius'),
      sharpenThreshold: scalar('sharpen_threshold'),
      luminanceNr: scalar('luminance_nr'),
      colorNr: scalar('color_nr'),
      monoEnabled: monoFlag == true,
      monoWeights: vector(value['mono_weights'], 6, 'mono_weights'),
      gradingShadows: shadows,
      gradingMidtones: midtones,
      gradingHighlights: highlights,
    );
    if (!finish.isValid) {
      throw const FormatException('Photo finish values are out of range');
    }
    return finish;
  }

  bool get isValid =>
      [temp, tint].every((value) => value.isFinite && value.abs() <= 1) &&
      sharpenAmount.isFinite &&
      sharpenAmount >= 0 &&
      sharpenAmount <= 2 &&
      [sharpenRadius, sharpenThreshold, luminanceNr, colorNr]
          .every((value) => value.isFinite && value >= 0 && value <= 1) &&
      monoWeights.length == 6 &&
      monoWeights.every((value) => value.isFinite && value.abs() <= 1) &&
      [gradingShadows, gradingMidtones, gradingHighlights].every((zone) =>
          zone.length == 3 &&
          zone.every((value) => value.isFinite && value.abs() <= 1));

  bool get _gradingIsNeutral =>
      gradingShadows.every((value) => value == 0) &&
      gradingMidtones.every((value) => value == 0) &&
      gradingHighlights.every((value) => value == 0);
}

class PhotoRecipe {
  const PhotoRecipe({
    this.crop = const PhotoCrop(),
    this.quarterTurns = 0,
    this.flipHorizontal = false,
    this.flipVertical = false,
    this.exposure = 0,
    this.contrast = 0,
    this.saturation = 0,
    this.warmth = 0,
    this.highlights = 0,
    this.shadows = 0,
    this.whites = 0,
    this.blacks = 0,
    this.vibrance = 0,
    this.clarity = 0,
    this.texture = 0,
    this.vignette = 0,
    this.grain = 0,
    this.masks = const [],
    this.cloneSpots = const [],
    this.curves = const PhotoCurves(),
    this.hsl = const PhotoHsl(),
    this.fineRotate = 0,
    this.perspectiveVertical = 0,
    this.perspectiveHorizontal = 0,
    this.temp = 0,
    this.tint = 0,
    this.sharpenAmount = 0,
    this.sharpenRadius = 0,
    this.sharpenThreshold = 0,
    this.luminanceNr = 0,
    this.colorNr = 0,
    this.monoEnabled = false,
    this.monoWeights = const [0, 0, 0, 0, 0, 0],
    this.gradingShadows = const [0, 0, 0],
    this.gradingMidtones = const [0, 0, 0],
    this.gradingHighlights = const [0, 0, 0],
    this.lensDistortion = 0,
    this.lensCa = 0,
  });

  static const maxMasks = 8;
  static const maxCloneSpots = 12;

  final PhotoCrop crop;
  final int quarterTurns;
  final bool flipHorizontal;
  final bool flipVertical;
  final double exposure;
  final double contrast;
  final double saturation;
  final double warmth;
  final double highlights;
  final double shadows;
  final double whites;
  final double blacks;
  final double vibrance;
  final double clarity;
  final double texture;
  final double vignette;
  final double grain;
  final List<PhotoMask> masks;
  final List<PhotoCloneSpot> cloneSpots;
  final PhotoCurves curves;
  final PhotoHsl hsl;

  /// Fine straighten angle in degrees (-45..45, neutral 0), applied
  /// with the perspective warp before the crop rectangle natively.
  final double fineRotate;

  /// Keystone perspective (-1..1, neutral 0) in the original
  /// (pre-quarter-turn) orientation.
  final double perspectiveVertical;
  final double perspectiveHorizontal;

  /// White balance (-1..1, neutral 0; sliders show -100..100):
  /// additional linear gains applied before legacy [warmth].
  final double temp;
  final double tint;

  /// Detail group: unsharp sharpening (amount 0..2, radius selector
  /// 0..1 small..large, threshold 0..1) and luminance/colour noise
  /// reduction (0..1 each).
  final double sharpenAmount;
  final double sharpenRadius;
  final double sharpenThreshold;
  final double luminanceNr;
  final double colorNr;

  /// B&W mixer: weighted-luma mono conversion (R,G,B,Y,C,M weights,
  /// -1..1 each) applied in linear light before tone/curves.
  final bool monoEnabled;
  final List<double> monoWeights;

  /// Colour-grading zone tints (shadows/midtones/highlights, each
  /// [r, g, b] in -1..1), applied in linear light by zone weight.
  final List<double> gradingShadows;
  final List<double> gradingMidtones;
  final List<double> gradingHighlights;

  /// Lens correction applied before geometry (see the native
  /// `photo_lab.rs` render): radial distortion -1..1 (negative pulls edge
  /// samples inward for barrel, positive pushes out for pincushion) and
  /// lateral chromatic aberration 0..1.
  final double lensDistortion;
  final double lensCa;

  static const monoWeightNames = ['R', 'G', 'B', 'Y', 'C', 'M'];
  static const gradingZoneNames = ['Shadows', 'Midtones', 'Highlights'];

  bool get isValid =>
      lensDistortion.isFinite &&
      lensDistortion.abs() <= 1 &&
      lensCa.isFinite &&
      lensCa >= 0 &&
      lensCa <= 1 &&
      crop.isValid &&
      quarterTurns >= 0 &&
      quarterTurns < 4 &&
      exposure.isFinite &&
      exposure.abs() <= 3 &&
      masks.length <= maxMasks &&
      masks.every((mask) => mask.isValid) &&
      cloneSpots.length <= maxCloneSpots &&
      cloneSpots.every((spot) => spot.isValid) &&
      curves.isValid &&
      hsl.isValid &&
      [
        contrast,
        saturation,
        warmth,
        highlights,
        shadows,
        whites,
        blacks,
        vibrance,
        clarity,
        texture,
        vignette,
      ].every((value) => value.isFinite && value.abs() <= 1) &&
      grain.isFinite &&
      grain >= 0 &&
      grain <= 1 &&
      fineRotate.isFinite &&
      fineRotate.abs() <= 45 &&
      [
        perspectiveVertical,
        perspectiveHorizontal,
        temp,
        tint,
      ].every((value) => value.isFinite && value.abs() <= 1) &&
      sharpenAmount.isFinite &&
      sharpenAmount >= 0 &&
      sharpenAmount <= 2 &&
      [sharpenRadius, sharpenThreshold, luminanceNr, colorNr]
          .every((value) => value.isFinite && value >= 0 && value <= 1) &&
      monoWeights.length == 6 &&
      monoWeights.every((value) => value.isFinite && value.abs() <= 1) &&
      [gradingShadows, gradingMidtones, gradingHighlights].every((zone) =>
          zone.length == 3 &&
          zone.every((value) => value.isFinite && value.abs() <= 1));

  bool get _gradingIsNeutral =>
      gradingShadows.every((value) => value == 0) &&
      gradingMidtones.every((value) => value == 0) &&
      gradingHighlights.every((value) => value == 0);

  bool get _monoWeightsAreNeutral =>
      monoWeights.every((value) => value == 0);

  /// True when this recipe changes the photo at all. Drives the
  /// "Edited" badge in the PhotoLab library so a saved project never
  /// claims an edit it does not have (and vice versa).
  bool get hasEdits =>
      crop.left != 0 ||
      crop.top != 0 ||
      crop.width != 1 ||
      crop.height != 1 ||
      quarterTurns != 0 ||
      flipHorizontal ||
      flipVertical ||
      exposure != 0 ||
      contrast != 0 ||
      saturation != 0 ||
      warmth != 0 ||
      highlights != 0 ||
      shadows != 0 ||
      whites != 0 ||
      blacks != 0 ||
      vibrance != 0 ||
      clarity != 0 ||
      texture != 0 ||
      vignette != 0 ||
      grain != 0 ||
      masks.isNotEmpty ||
      cloneSpots.isNotEmpty ||
      !curves.isIdentity ||
      !hsl.isNeutral ||
      fineRotate != 0 ||
      perspectiveVertical != 0 ||
      perspectiveHorizontal != 0 ||
      temp != 0 ||
      tint != 0 ||
      sharpenAmount != 0 ||
      sharpenRadius != 0 ||
      sharpenThreshold != 0 ||
      luminanceNr != 0 ||
      colorNr != 0 ||
      monoEnabled ||
      !_monoWeightsAreNeutral ||
      !_gradingIsNeutral ||
      lensDistortion != 0 ||
      lensCa != 0;

  /// Returns a copy carrying [source]'s adjustments (exposure/WB,
  /// tone, detail, B&W, grading, curves, HSL) on this recipe's
  /// image-specific geometry: crop, quarter turns, flips, fine
  /// rotate, perspective, masks and clone spots stay with this
  /// photo. This is the batch "sync adjustments" contract.
  PhotoRecipe syncAdjustmentsFrom(PhotoRecipe source) => copyWith(
        exposure: source.exposure,
        contrast: source.contrast,
        saturation: source.saturation,
        warmth: source.warmth,
        temp: source.temp,
        tint: source.tint,
        highlights: source.highlights,
        shadows: source.shadows,
        whites: source.whites,
        blacks: source.blacks,
        vibrance: source.vibrance,
        clarity: source.clarity,
        texture: source.texture,
        vignette: source.vignette,
        grain: source.grain,
        sharpenAmount: source.sharpenAmount,
        sharpenRadius: source.sharpenRadius,
        sharpenThreshold: source.sharpenThreshold,
        luminanceNr: source.luminanceNr,
        colorNr: source.colorNr,
        monoEnabled: source.monoEnabled,
        monoWeights: source.monoWeights,
        gradingShadows: source.gradingShadows,
        gradingMidtones: source.gradingMidtones,
        gradingHighlights: source.gradingHighlights,
        curves: source.curves,
        hsl: source.hsl,
      );

  PhotoRecipe copyWith({
    PhotoCrop? crop,
    int? quarterTurns,
    bool? flipHorizontal,
    bool? flipVertical,
    double? exposure,
    double? contrast,
    double? saturation,
    double? warmth,
    double? highlights,
    double? shadows,
    double? whites,
    double? blacks,
    double? vibrance,
    double? clarity,
    double? texture,
    double? vignette,
    double? grain,
    List<PhotoMask>? masks,
    List<PhotoCloneSpot>? cloneSpots,
    PhotoCurves? curves,
    PhotoHsl? hsl,
    double? fineRotate,
    double? perspectiveVertical,
    double? perspectiveHorizontal,
    double? temp,
    double? tint,
    double? sharpenAmount,
    double? sharpenRadius,
    double? sharpenThreshold,
    double? luminanceNr,
    double? colorNr,
    bool? monoEnabled,
    List<double>? monoWeights,
    List<double>? gradingShadows,
    List<double>? gradingMidtones,
    List<double>? gradingHighlights,
    double? lensDistortion,
    double? lensCa,
  }) =>
      PhotoRecipe(
        crop: crop ?? this.crop,
        quarterTurns: quarterTurns ?? this.quarterTurns,
        flipHorizontal: flipHorizontal ?? this.flipHorizontal,
        flipVertical: flipVertical ?? this.flipVertical,
        exposure: exposure ?? this.exposure,
        contrast: contrast ?? this.contrast,
        saturation: saturation ?? this.saturation,
        warmth: warmth ?? this.warmth,
        highlights: highlights ?? this.highlights,
        shadows: shadows ?? this.shadows,
        whites: whites ?? this.whites,
        blacks: blacks ?? this.blacks,
        vibrance: vibrance ?? this.vibrance,
        clarity: clarity ?? this.clarity,
        texture: texture ?? this.texture,
        vignette: vignette ?? this.vignette,
        grain: grain ?? this.grain,
        masks: masks == null ? this.masks : List.unmodifiable(masks),
        cloneSpots: cloneSpots == null
            ? this.cloneSpots
            : List.unmodifiable(cloneSpots),
        curves: curves ?? this.curves,
        hsl: hsl ?? this.hsl,
        fineRotate: fineRotate ?? this.fineRotate,
        perspectiveVertical:
            perspectiveVertical ?? this.perspectiveVertical,
        perspectiveHorizontal:
            perspectiveHorizontal ?? this.perspectiveHorizontal,
        temp: temp ?? this.temp,
        tint: tint ?? this.tint,
        sharpenAmount: sharpenAmount ?? this.sharpenAmount,
        sharpenRadius: sharpenRadius ?? this.sharpenRadius,
        sharpenThreshold: sharpenThreshold ?? this.sharpenThreshold,
        luminanceNr: luminanceNr ?? this.luminanceNr,
        colorNr: colorNr ?? this.colorNr,
        monoEnabled: monoEnabled ?? this.monoEnabled,
        monoWeights: monoWeights == null
            ? this.monoWeights
            : List.unmodifiable(monoWeights),
        gradingShadows: gradingShadows == null
            ? this.gradingShadows
            : List.unmodifiable(gradingShadows),
        gradingMidtones: gradingMidtones == null
            ? this.gradingMidtones
            : List.unmodifiable(gradingMidtones),
        gradingHighlights: gradingHighlights == null
            ? this.gradingHighlights
            : List.unmodifiable(gradingHighlights),
        lensDistortion: lensDistortion ?? this.lensDistortion,
        lensCa: lensCa ?? this.lensCa,
      );

  Map<String, Object> toJson() => {
        'crop': crop.toJson(),
        'quarter_turns': quarterTurns,
        'flip_horizontal': flipHorizontal,
        'flip_vertical': flipVertical,
        'exposure': exposure,
        'contrast': contrast,
        'saturation': saturation,
        'warmth': warmth,
        if (highlights != 0) 'highlights': highlights,
        if (shadows != 0) 'shadows': shadows,
        if (whites != 0) 'whites': whites,
        if (blacks != 0) 'blacks': blacks,
        if (vibrance != 0) 'vibrance': vibrance,
        if (clarity != 0) 'clarity': clarity,
        if (texture != 0) 'texture': texture,
        if (vignette != 0) 'vignette': vignette,
        if (grain != 0) 'grain': grain,
        if (masks.isNotEmpty)
          'masks': masks.map((mask) => mask.toJson()).toList(),
        if (cloneSpots.isNotEmpty)
          'clone_spots': cloneSpots.map((spot) => spot.toJson()).toList(),
        if (!curves.isIdentity) 'curves': curves.toJson(),
        if (!hsl.isNeutral) 'hsl': hsl.toJson(),
        if (fineRotate != 0) 'fine_rotate': fineRotate,
        if (perspectiveVertical != 0)
          'perspective_vertical': perspectiveVertical,
        if (perspectiveHorizontal != 0)
          'perspective_horizontal': perspectiveHorizontal,
        if (temp != 0) 'temp': temp,
        if (tint != 0) 'tint': tint,
        if (sharpenAmount != 0) 'sharpen_amount': sharpenAmount,
        if (sharpenRadius != 0) 'sharpen_radius': sharpenRadius,
        if (sharpenThreshold != 0) 'sharpen_threshold': sharpenThreshold,
        if (luminanceNr != 0) 'luminance_nr': luminanceNr,
        if (colorNr != 0) 'color_nr': colorNr,
        if (monoEnabled) 'mono_enabled': true,
        if (!_monoWeightsAreNeutral) 'mono_weights': monoWeights,
        if (!_gradingIsNeutral)
          'grading': {
            if (gradingShadows.any((value) => value != 0))
              'shadows': gradingShadows,
            if (gradingMidtones.any((value) => value != 0))
              'midtones': gradingMidtones,
            if (gradingHighlights.any((value) => value != 0))
              'highlights': gradingHighlights,
          },
        if (lensDistortion != 0) 'lens_distortion': lensDistortion,
        if (lensCa != 0) 'lens_ca': lensCa,
      };

  factory PhotoRecipe.fromJson(Map<String, dynamic> json) {
    if (json.containsKey('masks') && json.containsKey('mask')) {
      throw const FormatException('Duplicate photo mask data');
    }
    final savedMasks = json['masks'] ?? json['mask'];
    // Tone keys are optional: legacy recipes load them at neutral.
    double toneValue(String name) {
      final value = json[name];
      if (value == null) return 0;
      if (value is num) return value.toDouble();
      throw FormatException('Invalid photo tone value: $name');
    }

    List<double> vectorValue(Object? value, int length, String name) {
      if (value == null) return List<double>.filled(length, 0);
      if (value is! List ||
          value.length != length ||
          value.any((entry) => entry is! num)) {
        throw FormatException('Invalid photo vector value: $name');
      }
      return List<double>.unmodifiable(
          value.map((entry) => (entry as num).toDouble()));
    }

    final monoFlag = json['mono_enabled'];
    if (monoFlag != null && monoFlag is! bool) {
      throw const FormatException('Invalid photo mono flag');
    }
    final gradingJson = json['grading'];
    List<double> gradingZone(String name) => const [0, 0, 0];
    var gradingShadows = gradingZone('shadows');
    var gradingMidtones = gradingZone('midtones');
    var gradingHighlights = gradingZone('highlights');
    if (gradingJson != null) {
      if (gradingJson is! Map) {
        throw const FormatException('Invalid photo grading');
      }
      for (final key in gradingJson.keys) {
        if (!{'shadows', 'midtones', 'highlights'}.contains(key)) {
          throw const FormatException('Unknown photo grading zone');
        }
      }
      gradingShadows =
          vectorValue(gradingJson['shadows'], 3, 'grading.shadows');
      gradingMidtones =
          vectorValue(gradingJson['midtones'], 3, 'grading.midtones');
      gradingHighlights =
          vectorValue(gradingJson['highlights'], 3, 'grading.highlights');
    }

    final recipe = PhotoRecipe(
      crop: PhotoCrop.fromJson(json['crop'] as Map<String, dynamic>),
      quarterTurns: json['quarter_turns'] as int,
      flipHorizontal: json['flip_horizontal'] as bool,
      flipVertical: json['flip_vertical'] as bool,
      exposure: (json['exposure'] as num).toDouble(),
      contrast: (json['contrast'] as num).toDouble(),
      saturation: (json['saturation'] as num).toDouble(),
      warmth: (json['warmth'] as num).toDouble(),
      highlights: toneValue('highlights'),
      shadows: toneValue('shadows'),
      whites: toneValue('whites'),
      blacks: toneValue('blacks'),
      vibrance: toneValue('vibrance'),
      clarity: toneValue('clarity'),
      texture: toneValue('texture'),
      vignette: toneValue('vignette'),
      grain: toneValue('grain'),
      masks: switch (savedMasks) {
        null => const [],
        final List<dynamic> data when data.length <= maxMasks =>
          List<PhotoMask>.unmodifiable(data.map(_readMask)),
        final Map<String, dynamic> data =>
          List<PhotoMask>.unmodifiable([PhotoMask.fromJson(data)]),
        _ => throw const FormatException('Invalid photo masks'),
      },
      cloneSpots: switch (json['clone_spots']) {
        null when !json.containsKey('clone_spots') => const [],
        final List<dynamic> data when data.length <= maxCloneSpots =>
          List<PhotoCloneSpot>.unmodifiable(data.map(PhotoCloneSpot.fromJson)),
        _ => throw const FormatException('Invalid photo clone spots'),
      },
      curves: PhotoCurves.fromJson(json['curves']),
      hsl: PhotoHsl.fromJson(json['hsl']),
      fineRotate: toneValue('fine_rotate'),
      perspectiveVertical: toneValue('perspective_vertical'),
      perspectiveHorizontal: toneValue('perspective_horizontal'),
      temp: toneValue('temp'),
      tint: toneValue('tint'),
      sharpenAmount: toneValue('sharpen_amount'),
      sharpenRadius: toneValue('sharpen_radius'),
      sharpenThreshold: toneValue('sharpen_threshold'),
      luminanceNr: toneValue('luminance_nr'),
      colorNr: toneValue('color_nr'),
      monoEnabled: monoFlag == true,
      monoWeights: vectorValue(json['mono_weights'], 6, 'mono_weights'),
      gradingShadows: gradingShadows,
      gradingMidtones: gradingMidtones,
      gradingHighlights: gradingHighlights,
      lensDistortion: toneValue('lens_distortion'),
      lensCa: toneValue('lens_ca'),
    );
    if (!recipe.isValid)
      throw const FormatException('Invalid photo edit recipe');
    return recipe;
  }

  static PhotoMask _readMask(Object? value) {
    if (value is Map<String, dynamic>) return PhotoMask.fromJson(value);
    throw const FormatException('Invalid photo mask');
  }
}
