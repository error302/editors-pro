import 'dart:convert';

import 'package:editors_pro/features/photo_lab/data/photo_look_store.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const recipe = PhotoRecipe(
    exposure: 0.7,
    contrast: 0.4,
    saturation: -0.5,
    warmth: 0.1,
    masks: [PhotoMask(shape: PhotoMaskShape.radial)],
  );

  test('persists concurrent saves and transfers only the four color controls',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final store = PhotoLookStore(preferences);
    final saved = await Future.wait([
      store.save('Daylight', recipe),
      store.save('Soft light', recipe.copyWith(contrast: 0.15)),
    ]);
    final reopened = PhotoLookStore(preferences);
    expect((await reopened.load()).map((preset) => preset.name),
        ['Daylight', 'Soft light']);

    final portable = reopened.exportPreset(saved.first);
    expect(jsonDecode(portable).keys.toSet(),
        {'format', 'version', 'name', 'changes'});
    final imported = await reopened.importPreset(portable);
    expect(imported.id, isNot(saved.first.id));
    const target = PhotoRecipe(
      crop: PhotoCrop(width: 0.8),
      quarterTurns: 1,
      masks: [PhotoMask(shape: PhotoMaskShape.linear)],
    );
    final applied = imported.adjustments.apply(target);
    expect(applied.exposure, recipe.exposure);
    expect(applied.contrast, recipe.contrast);
    expect(applied.saturation, recipe.saturation);
    expect(applied.warmth, recipe.warmth);
    expect(applied.crop, same(target.crop));
    expect(applied.quarterTurns, target.quarterTurns);
    expect(applied.masks, same(target.masks));
    await reopened.delete(saved.first.id);
    expect((await reopened.load()).map((preset) => preset.id),
        [saved.last.id, imported.id]);
  });

  test('looks carry curves, HSL and tone, replacing the whole color grade',
      () async {
    SharedPreferences.setMockInitialValues({});
    final store = PhotoLookStore(await SharedPreferences.getInstance());
    const graded = PhotoRecipe(
      exposure: 0.2,
      highlights: 0.6,
      shadows: -0.4,
      whites: 0.25,
      blacks: -0.3,
      vibrance: 0.7,
      clarity: 0.3,
      texture: -0.2,
      vignette: 0.45,
      grain: 0.25,
      curves: PhotoCurves(master: [
        PhotoCurvePoint(0, 0),
        PhotoCurvePoint(0.5, 0.25),
        PhotoCurvePoint(1, 1),
      ]),
      hsl: PhotoHsl(hue: [0, 0, 0, 0, 0, 45, 0, 0]),
    );
    final saved = await store.save('Graded', graded);
    final portable = jsonDecode(store.exportPreset(saved));
    expect(portable.keys, containsAll(<String>['curves', 'hsl', 'tone']));
    expect(portable['tone'], {
      'highlights': 0.6,
      'shadows': -0.4,
      'whites': 0.25,
      'blacks': -0.3,
      'vibrance': 0.7,
      'clarity': 0.3,
      'texture': -0.2,
      'vignette': 0.45,
      'grain': 0.25,
    });

    final imported = await store.importPreset(store.exportPreset(saved));
    expect(imported.curves?.master, graded.curves.master);
    expect(imported.hsl?.hue, graded.hsl.hue);
    expect(imported.tone, PhotoToneControls.capture(graded));

    // Applying replaces curves/HSL/tone but leaves geometry/masks alone.
    const target = PhotoRecipe(
      crop: PhotoCrop(width: 0.8),
      quarterTurns: 2,
      highlights: -0.9,
      grain: 0.9,
      curves: PhotoCurves(green: [
        PhotoCurvePoint(0, 0.2),
        PhotoCurvePoint(1, 0.8),
      ]),
      hsl: PhotoHsl(saturation: [0.5, 0, 0, 0, 0, 0, 0, 0]),
      masks: [PhotoMask(shape: PhotoMaskShape.linear)],
    );
    final applied = imported.applyTo(target);
    expect(applied.curves.master, graded.curves.master);
    expect(applied.hsl.hue, graded.hsl.hue);
    expect(
        PhotoToneControls.capture(applied), PhotoToneControls.capture(graded));
    expect(applied.crop, same(target.crop));
    expect(applied.quarterTurns, target.quarterTurns);
    expect(applied.masks, same(target.masks));

    // A built-in look resets curves/HSL/tone to neutral.
    final reset = PhotoLook.builtIn.first.applyTo(graded);
    expect(reset.curves.isIdentity, isTrue);
    expect(reset.hsl.isNeutral, isTrue);
    expect(PhotoToneControls.capture(reset).isNeutral, isTrue);
  });

  test('looks carry white balance, detail, B&W and grading', () async {
    SharedPreferences.setMockInitialValues({});
    final store = PhotoLookStore(await SharedPreferences.getInstance());
    const finished = PhotoRecipe(
      exposure: 0.1,
      temp: 0.35,
      tint: -0.2,
      sharpenAmount: 0.8,
      sharpenRadius: 0.4,
      sharpenThreshold: 0.25,
      luminanceNr: 0.3,
      colorNr: 0.15,
      monoEnabled: true,
      monoWeights: [0.2, -0.1, 0.3, 0, 0, 0],
      gradingShadows: [-0.2, 0.1, 0],
      gradingMidtones: [0, 0.15, -0.1],
      gradingHighlights: [0.05, 0, 0.2],
    );
    final saved = await store.save('Finished', finished);
    final portable =
        jsonDecode(store.exportPreset(saved)) as Map<String, dynamic>;
    expect(portable['finish'], {
      'temp': 0.35,
      'tint': -0.2,
      'sharpen_amount': 0.8,
      'sharpen_radius': 0.4,
      'sharpen_threshold': 0.25,
      'luminance_nr': 0.3,
      'color_nr': 0.15,
      'mono_enabled': true,
      'mono_weights': [0.2, -0.1, 0.3, 0, 0, 0],
      'grading': {
        'shadows': [-0.2, 0.1, 0],
        'midtones': [0, 0.15, -0.1],
        'highlights': [0.05, 0, 0.2],
      },
    });

    final imported = await store.importPreset(jsonEncode(portable));
    final applied =
        imported.applyTo(const PhotoRecipe(crop: PhotoCrop(width: 0.5)));
    expect(applied.temp, 0.35);
    expect(applied.tint, -0.2);
    expect(applied.sharpenAmount, 0.8);
    expect(applied.luminanceNr, 0.3);
    expect(applied.monoEnabled, isTrue);
    expect(applied.monoWeights, [0.2, -0.1, 0.3, 0, 0, 0]);
    expect(applied.gradingShadows, [-0.2, 0.1, 0]);
    expect(applied.gradingHighlights, [0.05, 0, 0.2]);
    expect(applied.crop.width, 0.5);

    // A legacy preset without a finish still imports and resets the
    // finishing controls to neutral (same contract as tone).
    final legacy = {...portable}..remove('finish');
    final legacyImported = await store.importPreset(jsonEncode(legacy));
    expect(legacyImported.finish, isNull);
    final reset = legacyImported.applyTo(finished);
    expect(reset.temp, 0);
    expect(reset.monoEnabled, isFalse);
    expect(reset.gradingMidtones, [0, 0, 0]);
  });

  test('rejects malformed and unsupported recipes without altering storage',
      () async {
    SharedPreferences.setMockInitialValues({});
    final store = PhotoLookStore(await SharedPreferences.getInstance());
    final saved = await store.save('Daylight', recipe);
    final valid = jsonDecode(store.exportPreset(saved)) as Map<String, dynamic>;
    for (final invalid in [
      {...valid, 'format': 'editors-pro.look'},
      {...valid, 'version': 2},
      {...valid, 'source_path': 'photo.png'},
      {
        ...valid,
        'changes': [
          {'control': 'warmth', 'value': 2}
        ]
      },
      {
        ...valid,
        'tone': {'highlights': 2}
      },
      {
        ...valid,
        'tone': {'grain': -1}
      },
      {
        ...valid,
        'tone': {'bogus': 1}
      },
      {
        ...valid,
        'finish': {'temp': 5}
      },
      {
        ...valid,
        'finish': {'grain': 1}
      },
    ]) {
      await expectLater(
          store.importPreset(jsonEncode(invalid)), throwsFormatException);
    }
    expect((await store.load()).single.id, saved.id);
  });

  group('built-in looks', () {
    test('include at least nineteen uniquely named looks', () {
      final looks = PhotoLook.builtIn;
      expect(looks.length, greaterThanOrEqualTo(19));
      expect(looks.map((look) => look.name).toSet(), hasLength(looks.length));
      expect(looks.map((look) => look.id).toSet(), hasLength(looks.length));
    });

    test('apply to a neutral recipe as valid, non-neutral, distinct edits', () {
      final applied = <String, PhotoRecipe>{};
      for (final look in PhotoLook.builtIn) {
        final recipe = look.applyTo(const PhotoRecipe());
        expect(recipe.isValid, isTrue, reason: look.name);
        if (look.name == 'Reset color') {
          expect(recipe.hasEdits, isFalse, reason: look.name);
        } else {
          expect(recipe.hasEdits, isTrue, reason: look.name);
        }
        applied[look.name] = recipe;
      }
      final encoded = {
        for (final entry in applied.entries)
          entry.key: jsonEncode(entry.value.toJson()),
      };
      expect(encoded.values.toSet(), hasLength(encoded.length));
    });

    test('authored looks carry their intended grade', () {
      PhotoRecipe apply(String name) => PhotoLook.builtIn
          .firstWhere((look) => look.name == name)
          .applyTo(const PhotoRecipe());

      expect(apply('Silver print').monoEnabled, isTrue);
      final golden = apply('Golden hour');
      expect(golden.temp, greaterThan(0));
      expect(golden.highlights, lessThan(0));
      final landscape = apply('Crisp landscape');
      expect(landscape.clarity, greaterThan(0));
      expect(landscape.sharpenAmount, greaterThan(0));
    });

    test('export and import preserve a built-in finish and curves', () async {
      SharedPreferences.setMockInitialValues({});
      final store = PhotoLookStore(await SharedPreferences.getInstance());
      final original =
          PhotoLook.builtIn.firstWhere((look) => look.name == 'Silver print');
      final imported = await store.importPreset(store.exportPreset(original));
      expect(imported.name, original.name);
      expect(imported.finish?.monoEnabled, isTrue);
      expect(imported.curves?.master, original.curves?.master);
      final applied = imported.applyTo(const PhotoRecipe());
      expect(applied.monoEnabled, isTrue);
      expect(applied.curves.master, original.curves!.master);
    });
  });
}
