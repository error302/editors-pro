import 'package:editors_pro/features/cloud/providers/cloud_provider.dart';
import 'package:editors_pro/features/editor/providers/proxy_provider.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/features/settings/providers/settings_provider.dart';
import 'package:editors_pro/features/settings/settings_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  testWidgets('failed changes show an error and keep the saved codec selected',
      (tester) async {
    SharedPreferences.setMockInitialValues({'settings_default_codec': 'H.264'});
    final prefs = await SharedPreferences.getInstance();
    SharedPreferencesStorePlatform.instance = _RejectingStore.withData({
      'flutter.settings_default_codec': 'H.264',
    });
    final container = ProviderContainer(
      overrides: [
        settingsProvider.overrideWith((ref) => SettingsNotifier(prefs)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Default Export Codec'), 250);
    final dropdown = find.descendant(
      of: find.ancestor(
        of: find.text('Default Export Codec'),
        matching: find.byType(ListTile),
      ),
      matching: find.byType(DropdownButton<String>),
    );
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('H.265').last);
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).defaultCodec, 'H.264');
    expect(tester.widget<DropdownButton<String>>(dropdown).value, 'H.264');
    expect(find.byType(SnackBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'settings reflects canonical defaults and persists resolution edits',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'settings_default_resolution': '4K',
      'settings_default_fps': 120.0,
      'settings_auto_save_enabled': false,
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        settingsProvider.overrideWith((ref) => SettingsNotifier(prefs)),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('120 fps'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile).first).value,
      isFalse,
    );
    final resolution = find.byType(DropdownButton<String>).first;
    expect(tester.widget<DropdownButton<String>>(resolution).value, '4K');
    await tester.tap(resolution);
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p').last);
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).defaultResolution, '720p');
    expect(prefs.getString('settings_default_resolution'), '720p');
    expect(tester.takeException(), isNull);
  });

  testWidgets('cloud selection reflects the active cloud provider',
      (tester) async {
    SharedPreferences.setMockInitialValues(
      {'settings_experimental_cloud_sync': true},
    );
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        settingsProvider.overrideWith((ref) => SettingsNotifier(prefs)),
      ],
    );
    addTearDown(container.dispose);
    container.read(cloudSyncProvider.notifier).setProvider('Google Drive');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Cloud Provider'), 300);
    expect(find.text('Google Drive'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  Future<ProviderContainer> pumpSettings(
    WidgetTester tester, {
    List<Override> extraOverrides = const [],
    Map<String, Object> values = const {},
    TransitionBuilder? builder,
  }) async {
    SharedPreferences.setMockInitialValues(values);
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        settingsProvider.overrideWith((ref) => SettingsNotifier(prefs)),
        ...extraOverrides,
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: builder,
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('theme selection persists to preferences', (tester) async {
    final container = await pumpSettings(tester);
    await tester.scrollUntilVisible(find.text('Theme'), 250);
    final dropdown = find.descendant(
      of: find.ancestor(
        of: find.text('Theme'),
        matching: find.byType(ListTile),
      ),
      matching: find.byType(DropdownButton<String>),
    );
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark').last);
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).themeMode, 'dark');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('settings_theme_mode'), 'dark');
    expect(tester.takeException(), isNull);
  });

  testWidgets('proxy clear success is reported as cleared', (tester) async {
    await pumpSettings(
      tester,
      extraOverrides: [
        proxyProvider.overrideWith((ref) => _FakeProxyNotifier(true)),
      ],
    );
    await tester.scrollUntilVisible(find.text('Proxy cache'), 300);
    await tester.ensureVisible(find.text('Clear'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Proxy cache cleared.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('proxy clear failure is reported honestly', (tester) async {
    await pumpSettings(
      tester,
      extraOverrides: [
        proxyProvider.overrideWith((ref) => _FakeProxyNotifier(false)),
      ],
    );
    await tester.scrollUntilVisible(find.text('Proxy cache'), 300);
    await tester.ensureVisible(find.text('Clear'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Proxy cache cleared.'), findsNothing);
    expect(find.text('Could not clear the proxy cache.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('delete all confirms and reports the deleted count',
      (tester) async {
    await pumpSettings(
      tester,
      extraOverrides: [
        projectProvider.overrideWith(
          (ref) => _FakeProjectNotifier(ref, error: null),
        ),
      ],
    );
    await tester.scrollUntilVisible(find.text('Delete All Projects'), 300);
    await tester.tap(find.text('Delete All Projects'));
    await tester.pumpAndSettle();
    expect(find.text('Delete All Projects?'), findsOneWidget);
    await tester.tap(find.text('Delete All'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        '3 projects deleted; original media files were left untouched',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('delete all failure surfaces an error, not success',
      (tester) async {
    await pumpSettings(
      tester,
      extraOverrides: [
        projectProvider.overrideWith(
          (ref) => _FakeProjectNotifier(ref, error: StateError('db locked')),
        ),
      ],
    );
    await tester.scrollUntilVisible(find.text('Delete All Projects'), 300);
    await tester.tap(find.text('Delete All Projects'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete All'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Could not delete all projects'),
      findsOneWidget,
    );
    expect(find.textContaining('projects deleted'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone size with 1.5x text scrolls without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await pumpSettings(
      tester,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.5),
        ),
        child: child!,
      ),
    );
    expect(tester.takeException(), isNull);

    // The last rows must be reachable by scrolling at this size/scale.
    await tester.scrollUntilVisible(find.text('APPEARANCE'), 300);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Open Source Notices'), 300);
    expect(find.text('Open Source Notices'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sign out asks for confirmation before disconnecting',
      (tester) async {
    late _FakeCloudNotifier cloud;
    await pumpSettings(
      tester,
      values: {'settings_experimental_cloud_sync': true},
      extraOverrides: [
        cloudSyncProvider.overrideWith((ref) => cloud = _FakeCloudNotifier()),
      ],
    );

    await tester.scrollUntilVisible(find.text('Sign Out'), 300);
    await tester.tap(find.text('Sign Out'));
    await tester.pumpAndSettle();
    expect(find.text('Sign Out?'), findsOneWidget);
    expect(
      find.textContaining('disconnect your Google Drive account'),
      findsOneWidget,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(cloud.signOutCalls, 0);
    expect(find.text('Sign Out'), findsOneWidget);

    await tester.tap(find.text('Sign Out'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Sign Out'),
      ),
    );
    await tester.pumpAndSettle();
    expect(cloud.signOutCalls, 1);
    expect(tester.takeException(), isNull);
  });
}

class _RejectingStore extends InMemorySharedPreferencesStore {
  _RejectingStore.withData(super.data) : super.withData();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}

/// Proxy notifier with a non-empty cache whose clear outcome is scripted,
/// so the Settings snackbar honesty can be tested without an engine.
class _FakeProxyNotifier extends ProxyNotifier {
  _FakeProxyNotifier(this._clearResult) : super(prefs: null) {
    state = state.copyWith(cacheSizeBytes: 2048, activeProxyCount: 2);
  }

  final bool _clearResult;

  @override
  Future<void> loadSettings() async {}

  @override
  Future<bool> clearProxyCache() async => _clearResult;
}

class _FakeProjectNotifier extends ProjectNotifier {
  _FakeProjectNotifier(super.ref, {required this.error});

  final StateError? error;

  @override
  Future<int> deleteAllProjects() async {
    final failure = error;
    if (failure != null) throw failure;
    return 3;
  }
}

class _FakeCloudNotifier extends CloudSyncNotifier {
  _FakeCloudNotifier() {
    state = state.copyWith(
      isAuthenticated: true,
      accountName: 'studio@example.com',
      providerName: 'Google Drive',
    );
  }

  int signOutCalls = 0;

  @override
  Future<void> signOut() async {
    signOutCalls++;
    state = state.copyWith(isAuthenticated: false, clearAccount: true);
  }
}
