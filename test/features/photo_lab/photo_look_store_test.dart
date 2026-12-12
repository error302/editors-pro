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

  test('looks carry curves and HSL, replacing the whole color grade', () async {
    SharedPreferences.setMockInitialValues({});
    final store = PhotoLookStore(await SharedPreferences.getInstance());
    const graded = PhotoRecipe(
      exposure: 0.2,
      curves: PhotoCurves(master: [
        PhotoCurvePoint(0, 0),
        PhotoCurvePoint(0.5, 0.25),
        PhotoCurvePoint(1, 1),
      ]),
      hsl: PhotoHsl(hue: [0, 0, 0, 0, 0, 45, 0, 0]),
    );
    final saved = await store.save('Graded', graded);
    final portable = jsonDecode(store.exportPreset(saved));
    expect(portable.keys, containsAll(<String>['curves', 'hsl']));

    final imported = await store.importPreset(store.exportPreset(saved));
    expect(imported.curves?.master, graded.curves.master);
    expect(imported.hsl?.hue, graded.hsl.hue);

    // Applying replaces curves/HSL but leaves geometry and masks alone.
    const target = PhotoRecipe(
      crop: PhotoCrop(width: 0.8),
      quarterTurns: 2,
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
    expect(applied.crop, same(target.crop));
    expect(applied.quarterTurns, target.quarterTurns);
    expect(applied.masks, same(target.masks));

    // A built-in look resets curves/HSL to neutral.
    final reset = PhotoLook.builtIn.first.applyTo(graded);
    expect(reset.curves.isIdentity, isTrue);
    expect(reset.hsl.isNeutral, isTrue);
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
    ]) {
      await expectLater(
          store.importPreset(jsonEncode(invalid)), throwsFormatException);
    }
    expect((await store.load()).single.id, saved.id);
  });
}
