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
