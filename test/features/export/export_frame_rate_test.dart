import 'package:editors_pro/core/services/export_job_journal.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/export/presentation/export_screen.dart';
import 'package:editors_pro/features/editor/widgets/batch_export_queue.dart';
import 'package:editors_pro/features/export/providers/export_provider.dart';
import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/features/settings/providers/settings_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('interrupted project restores the export settings for review',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    const project = ProjectModel(
      id: 'recovery',
      name: 'Saved edit',
      createdAt: 0,
      updatedAt: 0,
      width: 1920,
      height: 1080,
      fps: 30,
    );
    final exporting = _CaptureExportNotifier();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        currentProjectProvider.overrideWithValue(project),
        sharedPreferencesProvider.overrideWithValue(preferences),
        settingsProvider.overrideWith((ref) => SettingsNotifier(preferences)),
        exportProvider.overrideWith((ref) => exporting),
        interruptedExportProvider.overrideWith((ref) => const InterruptedExport(
          projectId: 'recovery',
          outputName: 'export_100.mov',
          preset: '720p',
          codec: 'H.265',
          format: 'MOV',
          fps: 60,
        )),
      ],
      child: const MaterialApp(home: ExportScreen(projectId: 'recovery')),
    ));
    await tester.pump();
    expect(find.textContaining('previous export was interrupted'), findsOneWidget);
    expect(exporting.fps, isNull);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('export-submit')),
      275,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('export-submit')));
    await tester.pump();
    expect(exporting.fps, 60);
    expect(exporting.dimensions, (1280, 720));
    expect(exporting.codec, 'H.265');
    expect(exporting.format, 'MOV');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('export defaults retain project dimensions and 120 fps', (tester) async {
    SharedPreferences.setMockInitialValues({'settings_default_codec': 'H.265'});
    final preferences = await SharedPreferences.getInstance();
    final exporting = _CaptureExportNotifier();
    const project = ProjectModel(id: '120', name: 'Fast motion', createdAt: 0,
        updatedAt: 0, width: 1280, height: 720, fps: 120);
    await tester.pumpWidget(ProviderScope(overrides: [
      currentProjectProvider.overrideWithValue(project),
      sharedPreferencesProvider.overrideWithValue(preferences),
      settingsProvider.overrideWith((ref) => SettingsNotifier(preferences)),
      exportProvider.overrideWith((ref) => exporting),
      isAndroidPlatformProvider.overrideWithValue(false),
    ], child: const MaterialApp(home: ExportScreen(projectId: '120'))));
    await tester.pump();
    await tester.drag(find.byType(ListView), const Offset(0, -650));
    await tester.pump();
    final summary = find.byKey(const ValueKey('export-summary'));
    expect(find.descendant(of: summary, matching: find.text('120 fps')), findsOneWidget);
    expect(find.descendant(of: summary, matching: find.text('1280 × 720')), findsOneWidget);
    expect(find.descendant(of: summary, matching: find.text('H.265')), findsOneWidget);
    final rate = find.byKey(const ValueKey('export-frame-rate'));
    await tester.scrollUntilVisible(rate.hitTestable(), -120,
        scrollable: find.byType(Scrollable).first);
    await tester.pump();
    expect(find.textContaining('For TikTok, export at 60 fps or lower.'), findsOneWidget);
    await tester.tap(rate);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('50 fps').last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.scrollUntilVisible(find.byKey(const ValueKey('export-submit')), 250,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byKey(const ValueKey('export-submit')));
    await tester.pump();
    expect(exporting.fps, 50);
    expect(exporting.dimensions, (1280, 720));
    expect(exporting.codec, 'H.265');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Social Portrait preset is reachable and exports at 1080x1350',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final exporting = _CaptureExportNotifier();
    const project = ProjectModel(
        id: 'portrait',
        name: 'Portrait',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30);
    await tester.pumpWidget(ProviderScope(overrides: [
      currentProjectProvider.overrideWithValue(project),
      sharedPreferencesProvider.overrideWithValue(preferences),
      settingsProvider.overrideWith((ref) => SettingsNotifier(preferences)),
      exportProvider.overrideWith((ref) => exporting),
      isAndroidPlatformProvider.overrideWithValue(false),
    ], child: const MaterialApp(home: ExportScreen(projectId: 'portrait'))));
    await tester.pump();

    final portrait = find.text('Social Portrait');
    await tester.scrollUntilVisible(portrait.hitTestable(), -160,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(portrait.hitTestable());
    await tester.pump();

    final summary = find.byKey(const ValueKey('export-summary'));
    await tester.scrollUntilVisible(summary, 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.descendant(of: summary, matching: find.text('1080 × 1350')),
        findsOneWidget);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('export-submit')),
        200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byKey(const ValueKey('export-submit')));
    await tester.pump();
    expect(exporting.preset, 'Social Portrait');
    expect(exporting.dimensions, (1080, 1350));

    // The batch queue section is present and enqueues the current settings.
    expect(find.text('Batch queue'), findsOneWidget);
    expect(find.byType(BatchExportPanel), findsOneWidget);
    final addJob = find.text('Add job');
    await tester.scrollUntilVisible(addJob.hitTestable(), -160,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(addJob.hitTestable());
    await tester.pump();
    expect(find.textContaining('Social Portrait'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('failed defaults keep export disabled until Retry succeeds',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    const project = ProjectModel(
        id: 'defaults',
        name: 'Defaults',
        createdAt: 0,
        updatedAt: 0,
        width: 1920,
        height: 1080,
        fps: 30);
    await tester.pumpWidget(ProviderScope(overrides: [
      currentProjectProvider.overrideWithValue(project),
      sharedPreferencesProvider.overrideWithValue(preferences),
      settingsProvider
          .overrideWith((ref) => _FailOnceSettingsNotifier(preferences)),
      isAndroidPlatformProvider.overrideWithValue(false),
    ], child: const MaterialApp(home: ExportScreen(projectId: 'defaults'))));
    await tester.pump(const Duration(milliseconds: 100));

    // The error + Retry sit below the fold in the (lazy) ListView, so
    // scroll the submit button into view first to build that section.
    final submit = find.byKey(const ValueKey('export-submit'));
    await tester.scrollUntilVisible(submit, 200,
        scrollable: find.byType(Scrollable).first);
    expect(
        find.textContaining('Could not load export defaults'), findsOneWidget);
    expect(tester.widget<InkWell>(submit).onTap, isNull,
        reason: 'export must stay disabled while defaults are unloaded');
    expect(find.text('Loading defaults…'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Retry loading defaults'), -200,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Retry loading defaults'));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.scrollUntilVisible(submit, -200,
        scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('Could not load export defaults'), findsNothing);
    expect(tester.widget<InkWell>(submit).onTap, isNotNull,
        reason: 'a successful retry must re-enable export');
    await tester.pumpWidget(const SizedBox());
  });
}

class _CaptureExportNotifier extends ExportNotifier {
  double? fps;
  (int?, int?)? dimensions;
  String? codec;
  String? format;
  String? preset;

  @override
  Future<void> startExport({required String preset, String? outputPath,
      String codec = 'H.264', String format = 'MP4', double fps = 30,
      int? customWidth, int? customHeight, int? customBitrate}) async {
    this.fps = fps;
    dimensions = (customWidth, customHeight);
    this.codec = codec;
    this.format = format;
    this.preset = preset;
  }
}

/// Fails the first defaults load, then succeeds — the export screen's
/// disabled-button + Retry state for a failed load.
class _FailOnceSettingsNotifier extends SettingsNotifier {
  _FailOnceSettingsNotifier(super.prefs);

  bool _failed = false;

  @override
  Future<void> ensureLoaded() async {
    if (!_failed) {
      _failed = true;
      throw StateError('preferences unavailable');
    }
  }
}
