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
