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

enum PhotoMaskShape { radial, linear }

/// Exposure applied around a point in the orientation-corrected original.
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
  });

  final PhotoMaskShape shape;
  final double centerX, centerY, size, angle, feather, exposure, opacity;

  bool get isValid =>
      [centerX, centerY, feather, opacity].every((v) => v >= 0 && v <= 1) &&
      size >= 0.05 &&
      size <= 1 &&
      angle.abs() <= 180 &&
      exposure.abs() <= 3;

  PhotoMask copyWith({
    PhotoMaskShape? shape,
    double? centerX,
    double? centerY,
    double? size,
    double? angle,
    double? feather,
    double? exposure,
    double? opacity,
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
        _ => throw const FormatException('Unknown photo mask shape'),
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
    this.masks = const [],
    this.cloneSpots = const [],
    this.curves = const PhotoCurves(),
    this.hsl = const PhotoHsl(),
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
  final List<PhotoMask> masks;
  final List<PhotoCloneSpot> cloneSpots;
  final PhotoCurves curves;
  final PhotoHsl hsl;

  bool get isValid =>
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
      [contrast, saturation, warmth]
          .every((value) => value.isFinite && value.abs() <= 1);

  PhotoRecipe copyWith({
    PhotoCrop? crop,
    int? quarterTurns,
    bool? flipHorizontal,
    bool? flipVertical,
    double? exposure,
    double? contrast,
    double? saturation,
    double? warmth,
    List<PhotoMask>? masks,
    List<PhotoCloneSpot>? cloneSpots,
    PhotoCurves? curves,
    PhotoHsl? hsl,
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
        masks: masks == null ? this.masks : List.unmodifiable(masks),
        cloneSpots: cloneSpots == null
            ? this.cloneSpots
            : List.unmodifiable(cloneSpots),
        curves: curves ?? this.curves,
        hsl: hsl ?? this.hsl,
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
        if (masks.isNotEmpty)
          'masks': masks.map((mask) => mask.toJson()).toList(),
        if (cloneSpots.isNotEmpty)
          'clone_spots': cloneSpots.map((spot) => spot.toJson()).toList(),
        if (!curves.isIdentity) 'curves': curves.toJson(),
        if (!hsl.isNeutral) 'hsl': hsl.toJson(),
      };

  factory PhotoRecipe.fromJson(Map<String, dynamic> json) {
    if (json.containsKey('masks') && json.containsKey('mask')) {
      throw const FormatException('Duplicate photo mask data');
    }
    final savedMasks = json['masks'] ?? json['mask'];
    final recipe = PhotoRecipe(
      crop: PhotoCrop.fromJson(json['crop'] as Map<String, dynamic>),
      quarterTurns: json['quarter_turns'] as int,
      flipHorizontal: json['flip_horizontal'] as bool,
      flipVertical: json['flip_vertical'] as bool,
      exposure: (json['exposure'] as num).toDouble(),
      contrast: (json['contrast'] as num).toDouble(),
      saturation: (json['saturation'] as num).toDouble(),
      warmth: (json['warmth'] as num).toDouble(),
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
