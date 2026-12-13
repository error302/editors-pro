import 'package:editors_pro/features/photo_lab/data/photo_edit_plan.dart';
import 'package:editors_pro/features/photo_lab/data/photo_look_store.dart';
import 'package:editors_pro/features/photo_lab/data/photo_project_repository.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:editors_pro/features/photo_lab/data/photo_render_service.dart';
import 'package:editors_pro/features/photo_lab/presentation/photo_lab_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('batch presets apply to the explicitly selected projects',
      (tester) async {
    final repository = _Projects();
    SharedPreferences.setMockInitialValues({});
    final store = PhotoLookStore(await SharedPreferences.getInstance());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        photoProjectsProvider.overrideWithValue(repository),
        photoLookStoreProvider.overrideWithValue(store),
      ],
      child: const MaterialApp(home: PhotoLabScreen()),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Select photos for batch editing'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('First'));
    await tester.tap(find.text('Second'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.widgetWithText(FloatingActionButton, 'Apply preset'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Vivid'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(repository.applied, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'Apply preset'));
    await tester.pumpAndSettle();
    expect(repository.applied, {'First', 'Second'});
    expect(
        repository.look?.adjustments.values[PhotoAdjustment.saturation], .35);
    expect(find.text('Preset saved on 2 photos.'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
  });
}

class _Projects extends PhotoProjectRepository {
  Set<String> applied = {};
  PhotoLook? look;

  @override
  Future<List<PhotoProject>> list() async => [
        for (final name in ['First', 'Second', 'Third'])
          PhotoProject(
            id: name,
            name: name,
            sourcePath: '$name.png',
            width: 1200,
            height: 1600,
            updatedAt: 1,
            recipe: const PhotoRecipe(),
          ),
      ];

  @override
  Future<Set<String>> applyColorPreset(
      Iterable<String> projectIds, PhotoLook look) async {
    applied = projectIds.toSet();
    this.look = look;
    return {};
  }
}
