import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:editors_pro/core/theme/studio_tokens.dart';
import 'package:editors_pro/core/widgets/studio_motion.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/editor/providers/editor_provider.dart';
import 'package:editors_pro/features/editor/widgets/all_tools_sheet.dart';
import 'package:editors_pro/features/editor/widgets/effect_catalog.dart';
import 'package:editors_pro/features/editor/widgets/mobile_clip_tools.dart';
import 'package:editors_pro/features/editor/widgets/timeline_panel.dart';
import 'package:editors_pro/features/export/presentation/export_screen.dart';
import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/features/settings/providers/settings_provider.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Renders the reworked UI at a real phone viewport and writes PNGs to
/// `build/screenshots/` so the layout can be inspected rather than assumed.
///
/// These are Flutter renders of the actual widgets with fixture data, not
/// on-device captures: the preview canvas is empty because no engine is
/// attached in a widget test.
const _boundaryKey = ValueKey('screenshot-boundary');

class _ScreenshotEditor extends EditorNotifier {
  _ScreenshotEditor(super.ref) {
    state = const EditorState(
      selectedClipId: 'clip',
      durationMs: 24000,
      currentTimeMs: 6240,
    );
  }

  @override
  Future<List<TransitionTypeInfo>> getTransitionCatalog() async => [
        for (final name in const [
          'Barn Doors', 'Letterbox', 'Diamond', 'Blinds', 'Checkerboard',
          'Cross Iris', 'Circle Wipe', 'Diagonal Wipe', 'Clock Wipe',
          'Fade', 'Dissolve', 'Slide Left',
        ])
          TransitionTypeInfo(
            name: name,
            displayName: name,
            category: 'Basic',
            icon: name.toLowerCase().replaceAll(' ', '_'),
          ),
      ];

  @override
  Future<List<FilterTypeInfo>> getFilterCatalog() async => [
        for (final entry in const [
          ('Brightness', 'brightness', 'Color'),
          ('Contrast', 'contrast', 'Color'),
          ('Saturation', 'saturation', 'Color'),
          ('Hue', 'hue', 'Color'),
          ('Film Grain', 'film_grain', 'Analog'),
          ('Halation', 'halation', 'Light'),
          ('VHS', 'vhs', 'Digital'),
          ('Glitch', 'glitch', 'Digital'),
          ('Vignette', 'vignette', 'Optics'),
          ('Tilt Shift', 'tilt_shift', 'Optics'),
          ('Duotone', 'duotone', 'Creative'),
          ('Posterize', 'posterize', 'Stylize'),
        ])
          FilterTypeInfo.fromJson({
            'name': entry.$1,
            'icon': entry.$2,
            'category': entry.$3,
            'parameters': const <Map<String, dynamic>>[],
          })
      ];

  @override
  Future<List<FilterPresetInfo>> getFilterPresets() async => [
        for (final entry in const [
          ('Cinema 01', 'Balanced contrast with cool shadows'),
          ('Teal & Amber', 'Blockbuster complementary grade'),
          ('Golden Cinema', 'Warm highlight roll-off'),
          ('Classic Noir', 'Deep monochrome contrast'),
          ('Cold Steel', 'Desaturated blue shadows'),
          ('Film Fade', 'Lifted blacks, soft highlights'),
        ])
          FilterPresetInfo.fromJson({
            'id': entry.$1.toLowerCase().replaceAll(' ', '-'),
            'name': entry.$1,
            'description': entry.$2,
          })
      ];

  @override
  Future<List<EffectInfo>> getSelectedClipEffects() async => [
        EffectInfo(
          id: 'look:cinema-01:fixture',
          name: 'Cinema 01',
          effectType: 'Filter',
          enabled: true,
          parameters: [
            EffectParameterInfo(
              name: '__look_intensity',
              displayName: 'Look intensity',
              value: 0.75,
              minValue: 0,
              maxValue: 1,
              defaultValue: 1,
            ),
          ],
        ),
      ];

  @override
  Future<bool> setFilterLook(String presetId,
          {double intensity = 1, bool enabled = true}) async =>
      true;

  @override
  Future<String?> addEffect(String filterTypeName) async => 'adjustment';
}

final _project = ProjectModel(
  id: 'screenshot',
  name: 'Cinematic edit',
  createdAt: 0,
  updatedAt: 0,
  width: 1920,
  height: 1080,
  fps: 30,
  tracks: [
    TrackModel(
      id: 'track',
      name: 'Video 1',
      trackType: TrackType.video,
      orderIndex: 0,
      clips: const [
        ClipModel(
          id: 'clip',
          assetId: 'media',
          startMs: 0,
          durationMs: 12000,
        ),
        ClipModel(
          id: 'second',
          assetId: 'media',
          startMs: 12000,
          durationMs: 12000,
        )
      ],
    ),
  ],
  mediaAssets: const [
    MediaAssetModel(
      id: 'media',
      fileName: 'Sample.mp4',
      filePath: '/tmp/sample.mp4',
      mediaType: MediaType.video,
      durationMs: 24000,
    ),
  ],
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(393, 852),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
        settingsProvider.overrideWith(
            (ref) => SettingsNotifier(ref.read(sharedPreferencesProvider))),
        currentProjectProvider.overrideWithValue(_project),
        editorProvider.overrideWith((ref) => _ScreenshotEditor(ref)),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          scaffoldBackgroundColor: StudioColors.canvas,
          fontFamily: 'Inter',
          colorScheme: const ColorScheme.dark(
            primary: StudioColors.control,
            surface: StudioColors.surface,
          ),
        ),
        home: Scaffold(
          backgroundColor: StudioColors.canvas,
          body: RepaintBoundary(
            key: _boundaryKey,
            child: ColoredBox(color: StudioColors.canvas, child: child),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _capture(WidgetTester tester, String name) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundaryKey),
  );
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data;
  });
  final dir = Directory('build/screenshots');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  File('${dir.path}/$name.png')
      .writeAsBytesSync(Uint8List.view((bytes as ByteData).buffer));
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final inter = FontLoader('Inter');
    for (final weight in const [
      'Inter-Regular',
      'Inter-Medium',
      'Inter-SemiBold',
      'Inter-Bold',
    ]) {
      inter.addFont(rootBundle.load('assets/fonts/$weight.ttf'));
    }
    await inter.load();

    // Material icons ship with the Flutter SDK rather than the app bundle.
    final iconPaths = [
      for (final root in [
        Platform.environment['FLUTTER_ROOT'],
        'C:/Users/user/Downloads/flutter_windows_3.44.2-stable/flutter',
      ])
        if (root != null)
          '$root/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
    ];
    for (final path in iconPaths) {
      final file = File(path);
      if (!file.existsSync()) continue;
      final bytes = await file.readAsBytes();
      final icons = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.view(bytes.buffer)));
      await icons.load();
      break;
    }
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('transitions at a valid video cut', (tester) async {
    await _pump(tester, const SizedBox.expand(child: EffectCatalog(initialTab: 3)));
    await tester.pumpAndSettle();
    expect(find.text('Barn Doors'), findsOneWidget);
    await _capture(tester, 'transitions-393x852');
    await tester.tap(find.text('Preview motion'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    expect(find.text('Barn Doors'), findsOneWidget);
    await tester.longPress(find.text('Barn Doors'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Replay transition'), findsOneWidget);
    await tester.tap(find.byTooltip('Replay transition'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Replay transition'), findsNothing);
  });

  testWidgets('compact timeline and ruler', (tester) async {
    await _pump(tester, const TimelinePanel(compact: true, height: 152),
        size: const Size(393, 152));
    await tester.pumpAndSettle();
    await _capture(tester, 'timeline-393x152');
  });

  testWidgets('export configuration on a phone', (tester) async {
    await _pump(tester, ExportScreen(projectId: _project.id));
    await tester.pumpAndSettle();
    expect(find.text('Export Video'), findsOneWidget);
    await _capture(tester, 'export-393x852');
  });

  testWidgets('effects library screenshot', (tester) async {
    await _pump(tester, const SizedBox.expand(child: EffectCatalog()));
    await tester.pumpAndSettle();
    expect(find.text('Cinema 01'), findsWidgets);
    await _capture(tester, 'effects-looks-393x852');
  });

  testWidgets('effects visual fx screenshot', (tester) async {
    await _pump(tester, const SizedBox.expand(child: EffectCatalog()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('FX'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fx-Hue')), findsOneWidget);
    await _capture(tester, 'effects-visual-fx-393x852');
  });

  testWidgets('all tools sheet screenshot', (tester) async {
    await _pump(
      tester,
      const Align(
        alignment: Alignment.bottomCenter,
        child: AllToolsSheetView(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('All tools'), findsOneWidget);
    await _capture(tester, 'all-tools-393x852');
  });

  testWidgets('contextual dock screenshot', (tester) async {
    await _pump(
      tester,
      Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          const Spacer(),
          MobileClipTools(
            onOpenTools: (_) {},
            onInspector: () {},
            onTransition: () {},
            onSmartEdit: () {},
            onSave: () {},
            onAddMedia: () {},
            onOpenAllTools: () {},
          ),
        ],
      ),
    );
    expect(find.text('Tools'), findsOneWidget);
    expect(find.byTooltip('All editor tools'), findsOneWidget);
    expect(find.byType(StudioPressable), findsWidgets);
    await _capture(tester, 'editor-dock-393x852');
  });
}
