import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../onboarding/providers/onboarding_provider.dart';
import 'photo_edit_plan.dart';
import 'photo_recipe.dart';

class PhotoLook {
  const PhotoLook(this.id, this.name, this.adjustments,
      {this.curves, this.hsl, this.tone, this.finish});

  final String id;
  final String name;
  final PhotoEditPlan adjustments;

  /// Tone curves / HSL mixer captured with the look. Null on built-in
  /// and legacy looks, which apply with identity curves and a neutral
  /// HSL mixer: a look replaces the whole colour grade, while geometry
  /// and masks stay with the target photo.
  final PhotoCurves? curves;
  final PhotoHsl? hsl;

  /// Tone controls captured with the look, same contract as
  /// [curves]/[hsl]: null on built-in and legacy looks, which apply
  /// with every tone control neutral.
  final PhotoToneControls? tone;

  /// White balance, detail, B&W mixer and grading captured with the
  /// look, same contract again: legacy looks carry no finish.
  final PhotoFinish? finish;

  PhotoRecipe applyTo(PhotoRecipe base) => (finish ?? const PhotoFinish())
      .applyTo((tone ?? const PhotoToneControls()).applyTo(
          adjustments.apply(base).copyWith(
                curves: curves ?? const PhotoCurves(),
                hsl: hsl ?? const PhotoHsl(),
              )));

  static final builtIn = List<PhotoLook>.unmodifiable([
    for (final (name, exposure, contrast, saturation, warmth) in const [
      ('Warm light', 0.2, 0.08, 0.12, 0.32),
      ('Cool shade', 0.1, 0.1, -0.1, -0.28),
      ('Vivid', 0.05, 0.22, 0.35, 0.0),
      ('Black & white', 0.0, 0.15, -1.0, 0.0),
      ('Reset color', 0.0, 0.0, 0.0, 0.0),
    ])
      PhotoLook(
          name,
          name,
          PhotoEditPlan({
            PhotoAdjustment.exposure: exposure,
            PhotoAdjustment.contrast: contrast,
            PhotoAdjustment.saturation: saturation,
            PhotoAdjustment.warmth: warmth,
          })),
  ]);

  Map<String, Object> _shareData() => {
        'format': 'editors-pro.photo-look',
        'version': 1,
        'name': name,
        'changes': [
          for (final entry in adjustments.values.entries)
            {'control': entry.key.name, 'value': entry.value},
        ],
        if (curves != null && !curves!.isIdentity) 'curves': curves!.toJson(),
        if (hsl != null && !hsl!.isNeutral) 'hsl': hsl!.toJson(),
        if (tone != null && !tone!.isNeutral) 'tone': tone!.toJson(),
        if (finish != null && !finish!.isNeutral) 'finish': finish!.toJson(),
      };
}

/// Local and portable color presets. Geometry and masks remain image-specific.
class PhotoLookStore {
  PhotoLookStore(this._preferences);

  static const _storageKey = 'editors_pro_photo_looks_v1';
  static const _limit = 50;
  final SharedPreferences _preferences;
  Future<void> _pending = Future.value();

  Future<List<PhotoLook>> load() async {
    await _pending;
    return _read();
  }

  List<PhotoLook> _read() {
    final raw = _preferences.getString(_storageKey);
    if (raw == null) return [];
    final data = jsonDecode(raw);
    if (data is! List || data.length > _limit) {
      throw const FormatException('Invalid PhotoLab preset library');
    }
    final seen = <String>{};
    return [
      for (final item in data)
        if (item
            case {
              'id': final String id,
              'preset': final Map<String, Object?> preset
            } when seen.add(id))
          _decode(id, preset)
        else
          throw const FormatException('Invalid saved PhotoLab preset'),
    ];
  }

  Future<PhotoLook> save(String name, PhotoRecipe recipe) => _save(
        PhotoLook(
          const Uuid().v4(),
          _validateName(name),
          PhotoEditPlan({
            for (final control in PhotoAdjustment.values)
              control: control.read(recipe),
          }),
          curves: recipe.curves,
          hsl: recipe.hsl,
          tone: PhotoToneControls.capture(recipe),
          finish: PhotoFinish.capture(recipe),
        ),
      );

  String exportPreset(PhotoLook look) => jsonEncode(look._shareData());

  Future<PhotoLook> importPreset(String text) async {
    if (text.length > 4096) {
      throw const FormatException('Choose a PhotoLab preset recipe');
    }
    final data = jsonDecode(text);
    if (data is! Map<String, Object?>) {
      throw const FormatException('Choose a PhotoLab preset recipe');
    }
    return _save(_decode(const Uuid().v4(), data));
  }

  PhotoLook _decode(String id, Map<String, Object?> data) {
    const allowedKeys = {
      'format',
      'version',
      'name',
      'changes',
      'curves',
      'hsl',
      'tone',
      'finish',
    };
    if (data.length < 4 ||
        data.length > allowedKeys.length ||
        !data.keys.every(allowedKeys.contains) ||
        data['format'] != 'editors-pro.photo-look' ||
        data['version'] != 1) {
      throw const FormatException('Unknown PhotoLab preset format');
    }
    final plan =
        PhotoEditPlan.fromProvider(jsonEncode({'changes': data['changes']}));
    if (plan.values.length != PhotoAdjustment.values.length) {
      throw const FormatException(
          'The preset needs all four color adjustments');
    }
    return PhotoLook(
      id,
      _validateName(data['name']),
      plan,
      curves: data.containsKey('curves')
          ? PhotoCurves.fromJson(data['curves'])
          : null,
      hsl: data.containsKey('hsl') ? PhotoHsl.fromJson(data['hsl']) : null,
      tone: data.containsKey('tone')
          ? PhotoToneControls.fromJson(data['tone'])
          : null,
      finish: data.containsKey('finish')
          ? PhotoFinish.fromJson(data['finish'])
          : null,
    );
  }

  String _validateName(Object? name) {
    if (name is! String ||
        name.trim().isEmpty ||
        name.trim().length > 64 ||
        name.contains(RegExp(r'[\x00-\x1f]'))) {
      throw const FormatException('Use a name between 1 and 64 characters');
    }
    return name.trim();
  }

  Future<PhotoLook> _save(PhotoLook look) => _write(() async {
        final looks = _read();
        if (looks.length >= _limit) {
          throw StateError('Remove a saved preset before adding another');
        }
        await _persist([...looks, look]);
        return look;
      });

  Future<void> delete(String id) =>
      _write(() => _persist(_read().where((look) => look.id != id)));

  Future<T> _write<T>(Future<T> Function() action) {
    final result = _pending.then((_) => action());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<void> _persist(Iterable<PhotoLook> looks) async {
    final text = jsonEncode([
      for (final look in looks) {'id': look.id, 'preset': look._shareData()}
    ]);
    try {
      if (!await _preferences.setString(_storageKey, text)) {
        throw StateError('PhotoLab preset storage could not be updated');
      }
    } catch (_) {
      await _preferences.reload();
      rethrow;
    }
  }
}

final photoLookStoreProvider = Provider<PhotoLookStore>(
  (ref) => PhotoLookStore(ref.watch(sharedPreferencesProvider)),
);

final savedPhotoLooksProvider = FutureProvider<List<PhotoLook>>(
  (ref) => ref.watch(photoLookStoreProvider).load(),
);
