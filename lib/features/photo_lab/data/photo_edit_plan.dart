import 'dart:convert';

import 'photo_recipe.dart';

enum PhotoAdjustment {
  exposure('Exposure', -3, 3),
  contrast('Contrast', -1, 1),
  saturation('Saturation', -1, 1),
  warmth('Warmth', -1, 1);

  const PhotoAdjustment(this.label, this.minimum, this.maximum);
  final String label;
  final double minimum;
  final double maximum;

  double read(PhotoRecipe recipe) => switch (this) {
        exposure => recipe.exposure,
        contrast => recipe.contrast,
        saturation => recipe.saturation,
        warmth => recipe.warmth,
      };

  PhotoRecipe write(PhotoRecipe recipe, double value) => switch (this) {
        exposure => recipe.copyWith(exposure: value),
        contrast => recipe.copyWith(contrast: value),
        saturation => recipe.copyWith(saturation: value),
        warmth => recipe.copyWith(warmth: value),
      };
}

/// A suggested adjustment can only affect the four typed photo controls.
/// It carries no filenames, scripts, export directives, or provider data.
class PhotoEditPlan {
  PhotoEditPlan(Map<PhotoAdjustment, double> values)
      : values = Map.unmodifiable(values) {
    if (values.isEmpty ||
        values.entries.any((entry) =>
            !entry.value.isFinite ||
            entry.value < entry.key.minimum ||
            entry.value > entry.key.maximum)) {
      throw const FormatException(
          'The photo edit plan contains an invalid adjustment.');
    }
  }

  final Map<PhotoAdjustment, double> values;

  factory PhotoEditPlan.fromProvider(String payload) {
    if (payload.length > 4096)
      throw const FormatException('The photo edit plan is too large.');
    final decoded = jsonDecode(payload);
    if (decoded is! Map<String, dynamic> ||
        decoded.keys.length != 1 ||
        decoded['changes'] is! List<dynamic>) {
      throw const FormatException(
          'The provider did not return a photo edit plan.');
    }
    final changes = decoded['changes'] as List<dynamic>;
    if (changes.isEmpty || changes.length > PhotoAdjustment.values.length) {
      throw const FormatException(
          'The photo edit plan has an invalid number of changes.');
    }
    final values = <PhotoAdjustment, double>{};
    for (final change in changes) {
      if (change is! Map<String, dynamic> ||
          change.length != 2 ||
          change['control'] is! String ||
          change['value'] is! num) {
        throw const FormatException(
            'The photo edit plan contains an invalid control.');
      }
      final adjustment = PhotoAdjustment.values
          .where((control) => control.name == change['control'])
          .firstOrNull;
      if (adjustment == null || values.containsKey(adjustment)) {
        throw const FormatException(
            'The photo edit plan contains an unsupported or repeated control.');
      }
      values[adjustment] = (change['value'] as num).toDouble();
    }
    return PhotoEditPlan(values);
  }

  /// Local shortcuts remain available with no network connection.
  static PhotoEditPlan? local(String prompt, PhotoRecipe base) {
    if (prompt.length > 512) return null;
    const rules = [
      ('brighter', PhotoAdjustment.exposure, 0.5),
      ('darken', PhotoAdjustment.exposure, -0.5),
      ('warmer', PhotoAdjustment.warmth, 0.3),
      ('cooler', PhotoAdjustment.warmth, -0.3),
      ('more contrast', PhotoAdjustment.contrast, 0.2),
      ('less contrast', PhotoAdjustment.contrast, -0.2),
      ('more saturation', PhotoAdjustment.saturation, 0.25),
      ('less saturation', PhotoAdjustment.saturation, -0.25),
    ];
    final values = <PhotoAdjustment, double>{};
    final lower = prompt.toLowerCase();
    if (RegExp(r"\b(no|not|never|don.t|avoid|without)\b").hasMatch(lower)) {
      return null;
    }
    for (final (phrase, control, delta) in rules) {
      if (!RegExp(r'\b' + phrase + r'\b').hasMatch(lower)) continue;
      final old = control.read(base);
      final next =
          (old + delta).clamp(control.minimum, control.maximum).toDouble();
      if (values.containsKey(control)) return null;
      if (old != next) values[control] = next;
    }
    return values.isEmpty ? null : PhotoEditPlan(values);
  }

  PhotoRecipe apply(PhotoRecipe base) {
    var recipe = base;
    for (final entry in values.entries) {
      recipe = entry.key.write(recipe, entry.value);
    }
    return recipe;
  }
}
