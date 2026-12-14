import 'dart:convert';
import 'dart:typed_data';

import 'package:editors_pro/features/photo_lab/data/photo_project_repository.dart';
import 'package:editors_pro/features/photo_lab/data/photo_recipe.dart';
import 'package:editors_pro/features/photo_lab/data/photo_render_service.dart';
import 'package:editors_pro/features/photo_lab/presentation/photo_lab_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A real 1x1 transparent PNG, so `Image.memory` decodes in the test.
final _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhf'
  'DwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

void main() {
  group('libraryRelativeTime', () {
    final now = DateTime(2026, 1, 10, 12);
    String ago(Duration elapsed) => libraryRelativeTime(
        now.subtract(elapsed).millisecondsSinceEpoch,
        now: now);

    test('stays short and human across the common ranges', () {
      expect(ago(const Duration(seconds: 20)), 'just now');
      expect(ago(const Duration(minutes: 5)), '5 min ago');
      expect(ago(const Duration(hours: 2)), '2 h ago');
      expect(ago(const Duration(days: 3)), '3 d ago');
    });

    test('a future timestamp from clock skew reads as just now', () {
      expect(ago(const Duration(minutes: -5)), 'just now');
    });
  });

  Future<void> pumpLibrary(
    WidgetTester tester,
    PhotoProjectRepository repository,
  ) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        photoProjectsProvider.overrideWithValue(repository),
        photoRendererProvider.overrideWithValue(_Render()),
      ],
      child: const MaterialApp(home: PhotoLabScreen()),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('empty library explains the formats and offers one import',
      (tester) async {
    await pumpLibrary(tester, _Projects([]));
    expect(find.text('Start your first edit'), findsOneWidget);
    expect(find.text('Import your first photo'), findsOneWidget);
    expect(find.byType(GridView), findsNothing);
    // The floating action button and the empty-state button must not
    // share a label, or either would be ambiguous to tap.
    expect(find.text('Import photo'), findsOneWidget);
  });

  testWidgets('library grid shows thumbnails, Edited and RAW badges',
      (tester) async {
    await pumpLibrary(
        tester,
        _Projects([
          _project('Sunset', recipe: const PhotoRecipe(exposure: 0.4)),
          _project('Portrait'),
          _project('Canyon raw', raw: true),
        ]));
    expect(find.byType(GridView), findsOneWidget);
    expect(find.text('PROJECTS'), findsOneWidget);
    // The dashed new-item tile leads the grid but is not a project image.
    expect(find.text('New photo'), findsOneWidget);
    expect(find.text('Sunset'), findsOneWidget);
    expect(find.text('Portrait'), findsOneWidget);
    expect(find.text('Canyon raw'), findsOneWidget);
    expect(find.byType(Image), findsNWidgets(3));
    // The 'Edited' filter chip also says Edited: count badges inside the
    // grid only, where exactly one project is edited.
    expect(
      find.descendant(of: find.byType(GridView), matching: find.text('Edited')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(GridView), matching: find.text('RAW')),
      findsOneWidget,
    );
    expect(find.textContaining('1600 × 1200'), findsNWidgets(3));
    // The metadata line carries dimensions, relative time and edit state.
    expect(find.textContaining('· Edited'), findsOneWidget);
  });

  testWidgets('project cards pair dimensions with relative time and edits',
      (tester) async {
    final updatedAt = DateTime.now()
        .subtract(const Duration(minutes: 5))
        .millisecondsSinceEpoch;
    await pumpLibrary(
        tester,
        _Projects([
          _project('Recent',
              recipe: const PhotoRecipe(exposure: 0.4), updatedAt: updatedAt),
        ]));
    expect(find.text('1600 × 1200 · 5 min ago · Edited'), findsOneWidget);
  });

  testWidgets('search and filter chips narrow the library', (tester) async {
    await pumpLibrary(
        tester,
        _Projects([
          _project('Sunset', recipe: const PhotoRecipe(exposure: 0.4)),
          _project('Portrait'),
          _project('Canyon raw', raw: true),
        ]));
    await tester.enterText(find.byType(TextField), 'sun');
    await tester.pumpAndSettle();
    expect(find.text('Sunset'), findsOneWidget);
    expect(find.text('Portrait'), findsNothing);
    expect(find.text('Canyon raw'), findsNothing);

    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, 'Edited'));
    await tester.pumpAndSettle();
    expect(find.text('Sunset'), findsOneWidget);
    expect(find.text('Portrait'), findsNothing);

    final rawChip = find.widgetWithText(FilterChip, 'RAW');
    await tester.ensureVisible(rawChip);
    await tester.pumpAndSettle();
    await tester.tap(rawChip);
    await tester.pumpAndSettle();
    expect(find.text('Canyon raw'), findsOneWidget);
    expect(find.text('Sunset'), findsNothing);

    await tester.enterText(find.byType(TextField), 'nothing matches');
    await tester.pumpAndSettle();
    expect(find.text('No photos match'), findsOneWidget);
    await tester.tap(find.text('Clear search and filters'));
    await tester.pumpAndSettle();
    expect(find.text('Sunset'), findsOneWidget);
    expect(find.text('Canyon raw'), findsOneWidget);
  });

  testWidgets('grid/list toggle and selection mode stay in sync',
      (tester) async {
    await pumpLibrary(
        tester, _Projects([_project('Sunset'), _project('Portrait')]));
    await tester.tap(find.byTooltip('Show as list'));
    await tester.pumpAndSettle();
    expect(find.byType(GridView), findsNothing);
    expect(find.text('New photo'), findsNothing);
    expect(find.byType(ListTile), findsNWidgets(2));
    await tester.tap(find.byTooltip('Show as grid'));
    await tester.pumpAndSettle();
    expect(find.byType(GridView), findsOneWidget);

    // Grid selection uses check badges on the tiles, not checkboxes.
    await tester.tap(find.byTooltip('Select photos for batch editing'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.tap(find.text('Sunset'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
    await tester.tap(find.byTooltip('Select all shown photos'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Select all shown photos'));
    await tester.pumpAndSettle();
    expect(find.text('0 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Close photo selection'));
    await tester.pumpAndSettle();

    // List selection keeps the checkbox rows.
    await tester.tap(find.byTooltip('Show as list'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Select photos for batch editing'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    await tester.tap(find.byTooltip('Select all shown photos'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
          .every((tile) => tile.value == true),
      isTrue,
    );
    await tester.tap(find.byTooltip('Close photo selection'));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsNothing);
  });
}

PhotoProject _project(String name,
        {PhotoRecipe recipe = const PhotoRecipe(),
        bool raw = false,
        int updatedAt = 1}) =>
    PhotoProject(
      id: name,
      name: name,
      sourcePath: '$name.png',
      width: 1600,
      height: 1200,
      updatedAt: updatedAt,
      recipe: recipe,
      isRawPreview: raw,
      rawFormat: raw ? 'CR3' : null,
    );

class _Projects extends PhotoProjectRepository {
  _Projects(this.projects);

  final List<PhotoProject> projects;

  @override
  Future<List<PhotoProject>> list() async => projects;
}

class _Render extends PhotoRenderService {
  @override
  Future<Uint8List> thumbnail(PhotoProject project, PhotoRecipe recipe,
          {int size = 512}) async =>
      _onePixelPng;
}
