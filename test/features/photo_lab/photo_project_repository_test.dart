import 'dart:io';

import 'package:editors_pro/features/photo_lab/data/photo_edit_plan.dart';
import 'package:editors_pro/features/photo_lab/data/photo_look_store.dart';
import 'package:editors_pro/features/photo_lab/data/photo_project_repository.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory directory;
  late PhotoProjectRepository repository;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('editors-pro-photo-qa-');
    repository =
        PhotoProjectRepository(supportDirectory: () async => directory);
  });
  tearDown(() => directory.delete(recursive: true));

  test('a recipe without a mask still loads and invalid mask data is rejected',
      () {
    final legacy = const PhotoRecipe().toJson();
    expect(legacy.containsKey('mask'), isFalse);
    expect(PhotoRecipe.fromJson(legacy).masks, isEmpty);
    final mask = const PhotoMask(shape: PhotoMaskShape.radial).toJson();
    expect(
        PhotoRecipe.fromJson({...legacy, 'mask': mask}).masks.single.toJson(),
        mask);
    expect(
      () => PhotoRecipe.fromJson({...legacy, 'masks': List.filled(9, mask)}),
      throwsFormatException,
    );
    expect(
      () => PhotoRecipe.fromJson({
        ...legacy,
        'mask': {...mask, 'shape': 'other'}
      }),
      throwsFormatException,
    );
    expect(
      () => PhotoRecipe.fromJson({
        ...legacy,
        'mask': {...mask, 'opacity': 2}
      }),
      throwsFormatException,
    );
  });

  test('mask bounded adjustments round-trip and legacy masks load neutral', () {
    // Neutral bounded adjustments are omitted, keeping legacy
    // recipes byte-compatible.
    const neutral = PhotoMask(shape: PhotoMaskShape.radial);
    final neutralJson = neutral.toJson();
    expect(neutralJson.containsKey('contrast'), isFalse);
    expect(neutralJson.containsKey('saturation'), isFalse);
    expect(neutralJson.containsKey('warmth'), isFalse);

    // Legacy JSON (no bounded keys at all) loads at neutral.
    final legacyLoaded =
        PhotoMask.fromJson(Map<String, dynamic>.from(neutralJson));
    expect(legacyLoaded.contrast, 0);
    expect(legacyLoaded.saturation, 0);
    expect(legacyLoaded.warmth, 0);
    expect(legacyLoaded.toJson(), neutralJson);

    // Non-neutral adjustments survive a round-trip exactly.
    const adjusted = PhotoMask(
      shape: PhotoMaskShape.linear,
      contrast: 0.4,
      saturation: -0.7,
      warmth: 0.25,
    );
    final roundTripped =
        PhotoMask.fromJson(Map<String, dynamic>.from(adjusted.toJson()));
    expect(roundTripped.contrast, 0.4);
    expect(roundTripped.saturation, -0.7);
    expect(roundTripped.warmth, 0.25);
    expect(roundTripped.toJson(), adjusted.toJson());

    // Only non-neutral entries are written.
    const partial = PhotoMask(shape: PhotoMaskShape.radial, saturation: 0.5);
    expect(partial.toJson().keys, containsAll(<String>['saturation']));
    expect(partial.toJson().containsKey('contrast'), isFalse);
    expect(partial.toJson().containsKey('warmth'), isFalse);

    // Out-of-range adjustments are rejected, through the recipe too.
    expect(
      () => PhotoMask.fromJson({...neutralJson, 'contrast': 1.5}),
      throwsFormatException,
    );
    expect(
        () => PhotoRecipe.fromJson({
              ...const PhotoRecipe().toJson(),
              'masks': [
                {...adjusted.toJson(), 'warmth': -2}
              ],
            }),
        throwsFormatException);
  });

  test('save and reopen preserves the photo bytes and the edit recipe',
      () async {
    final original = File(p.join(directory.path, 'Handheld.png'));
    await original.writeAsBytes([11, 12, 21, 22]);
    final draft = await repository.create(
      fileName: 'Handheld.png',
      source: original.openRead(),
      probe: (path) async {
        expect(await File(path).readAsBytes(), [11, 12, 21, 22]);
        return const PhotoProbeResult(width: 1200, height: 1600);
      },
    );
    expect(draft.sourcePath, isNot(original.path));
    expect((draft.width, draft.height), (1200, 1600));
    expect(draft.recipe.masks, isEmpty);
    final recipe = draft.recipe.copyWith(
      exposure: 1.25,
      quarterTurns: 1,
      flipHorizontal: true,
      crop: const PhotoCrop(left: 0.1, width: 0.8),
      masks: const [
        PhotoMask(
            shape: PhotoMaskShape.linear,
            centerX: 0.3,
            angle: -45,
            opacity: 0.5),
        PhotoMask(shape: PhotoMaskShape.radial, centerY: 0.8, exposure: -1),
      ],
    );
    await repository.save(draft.id, recipe);
    final reopened = await repository.open(draft.id);
    expect(reopened.recipe.toJson(), recipe.toJson());
    expect(await File(reopened.sourcePath).readAsBytes(), [11, 12, 21, 22]);
    expect(await original.readAsBytes(), [11, 12, 21, 22]);
    expect((await repository.list()).single.id, draft.id);
    await repository.delete(draft.id);
    expect(await repository.list(), isEmpty);
    expect(await File(reopened.sourcePath).exists(), isFalse);
    expect(await original.readAsBytes(), [11, 12, 21, 22]);
  });

  test('batch color uses latest saved edits and reports only failed projects',
      () async {
    Future<PhotoProject> create(String name) => repository.create(
          fileName: '$name.png',
          source: Stream.value([8, 6, 7]),
          probe: (_) async =>
              const PhotoProbeResult(width: 1200, height: 1600),
        );
    final first = await create('First');
    final second = await create('Second');
    final unselected = await create('Unselected');
    const missing = '00000000-0000-0000-0000-000000000000';
    final edited = first.recipe.copyWith(
      crop: const PhotoCrop(left: .1, width: .8),
      quarterTurns: 2,
      masks: const [PhotoMask(shape: PhotoMaskShape.radial)],
      cloneSpots: const [
        PhotoCloneSpot(
          sourceX: .2,
          sourceY: .4,
          targetX: .3,
          targetY: .5,
          radius: .03,
        )
      ],
    );
    final save = repository.save(first.id, edited);
    final look = PhotoLook(
        'test-look', 'Test look', PhotoEditPlan({PhotoAdjustment.warmth: .4}));
    final failures = await repository
        .applyColorPreset([first.id, missing, second.id, first.id], look);
    await save;
    expect(failures, {missing});
    final reopened = await repository.open(first.id);
    expect(reopened.recipe.toJson(), look.applyTo(edited).toJson());
    expect((await repository.open(second.id)).recipe.warmth, .4);
    expect((await repository.open(unselected.id)).recipe.warmth, 0);
    expect(await File(reopened.sourcePath).readAsBytes(), [8, 6, 7]);
    expect(await repository.applyColorPreset([first.id], look), isEmpty);
    expect((await repository.open(first.id)).updatedAt, reopened.updatedAt);
  });

  test('RAW import persists the preview honesty flags and reopens them',
      () async {
    final source = File(p.join(directory.path, 'IMG_0001.CR3'));
    await source.writeAsBytes([1, 2, 3, 4]);
    final draft = await repository.create(
      fileName: 'IMG_0001.CR3',
      source: source.openRead(),
      probe: (_) async => const PhotoProbeResult(
        width: 6000,
        height: 4000,
        isRawPreview: true,
        rawFormat: 'CR3',
      ),
    );
    expect(draft.isRawPreview, isTrue);
    expect(draft.rawFormat, 'CR3');
    final reopened = await repository.open(draft.id);
    expect(reopened.isRawPreview, isTrue);
    expect(reopened.rawFormat, 'CR3');

    // Legacy records without the flags reopen as ordinary photos.
    final recordFile = File(p.join(
        directory.path, 'photo-projects', draft.id, 'project.json'));
    final record = await recordFile.readAsString();
    await recordFile.writeAsString(record
        .replaceAll('"is_raw_preview":true,', '')
        .replaceAll('"raw_format":"CR3",', '')
        .replaceAll(',"raw_format":"CR3"', ''));
    final legacy = await repository.open(draft.id);
    expect(legacy.isRawPreview, isFalse);
    expect(legacy.rawFormat, isNull);
  });

  test('rejected import cleans only its unpublished staging directory',
      () async {
    final source = File(p.join(directory.path, 'corrupt.png'));
    await source.writeAsBytes([9, 8, 7]);
    await expectLater(
      repository.create(
        fileName: 'corrupt.png',
        source: source.openRead(),
        probe: (_) async => throw const FormatException('Invalid image'),
      ),
      throwsFormatException,
    );
    expect(await repository.list(), isEmpty);
    expect(
        await Directory(p.join(directory.path, 'photo-projects'))
            .list()
            .toList(),
        isEmpty);
    expect(await source.readAsBytes(), [9, 8, 7]);
    await expectLater(repository.open('../corrupt'), throwsFormatException);
  });
}
