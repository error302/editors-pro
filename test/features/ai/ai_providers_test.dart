import 'package:editors_pro/features/ai/data/ai_credentials_store.dart';
import 'package:editors_pro/features/ai/domain/ai_provider.dart';
import 'package:editors_pro/features/ai/presentation/ai_connections_screen.dart';
import 'package:editors_pro/features/ai/providers/ai_providers.dart';
import 'package:editors_pro/features/onboarding/providers/onboarding_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('execution mode survives a restart round-trip', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final notifier = AiExecutionModeNotifier(prefs);
    addTearDown(notifier.dispose);
    expect(notifier.state, AiExecutionMode.auto);

    await notifier.select(AiExecutionMode.local);
    expect(notifier.state, AiExecutionMode.local);
    expect(prefs.getString('ai_execution_mode'), 'local');

    final restarted = AiExecutionModeNotifier(prefs);
    addTearDown(restarted.dispose);
    expect(restarted.state, AiExecutionMode.local);
    expect(restarted.state.allowsConnected, isFalse);
    expect(restarted.state.offersLocal, isTrue);
  });

  test('connected mode persists and gates local offers', () async {
    SharedPreferences.setMockInitialValues({'ai_execution_mode': 'connected'});
    final notifier =
        AiExecutionModeNotifier(await SharedPreferences.getInstance());
    addTearDown(notifier.dispose);
    expect(notifier.state, AiExecutionMode.connected);
    expect(notifier.state.allowsConnected, isTrue);
    expect(notifier.state.offersLocal, isFalse);
  });

  test('unknown stored mode falls back to auto', () async {
    SharedPreferences.setMockInitialValues({'ai_execution_mode': 'banana'});
    final notifier =
        AiExecutionModeNotifier(await SharedPreferences.getInstance());
    addTearDown(notifier.dispose);
    expect(notifier.state, AiExecutionMode.auto);
  });

  test('a rejected write reverts the visible mode', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    SharedPreferencesStorePlatform.instance = _RejectingStore.withData({});
    final notifier = AiExecutionModeNotifier(prefs);
    addTearDown(notifier.dispose);

    await notifier.select(AiExecutionMode.local);
    expect(notifier.state, AiExecutionMode.auto);
  });

  test('connections start loading, then settle with the stored data', () async {
    final storage = _MemoryAiStorage();
    await AiCredentialsStore(storage).save(
      const AiConnection(
        provider: AiProviderId.openai,
        baseUrl: 'https://api.openai.com/v1',
        model: 'gpt-4o',
      ),
      apiKey: 'sk-test-key-12345',
    );
    final notifier = AiConnectionsNotifier(AiCredentialsStore(storage));
    addTearDown(notifier.dispose);

    expect(notifier.state.isLoading, isTrue);
    await _settleConnections(notifier);
    expect(notifier.state.isLoading, isFalse);
    expect(notifier.state.loadError, isNull);
    expect(notifier.isLoaded, isTrue);
    expect(notifier.state.connections.keys, [AiProviderId.openai]);
  });

  test('a failed connection load is captured and Retry recovers', () async {
    final storage = _MemoryAiStorage(failReads: true);
    final notifier = AiConnectionsNotifier(AiCredentialsStore(storage));
    addTearDown(notifier.dispose);

    await _settleConnections(notifier);
    expect(notifier.state.isLoading, isFalse);
    expect(notifier.state.loadError, contains('secure storage unavailable'));
    expect(notifier.isLoaded, isFalse);

    storage.failReads = false;
    await notifier.reload();
    expect(notifier.state.loadError, isNull);
    expect(notifier.state.isLoading, isFalse);
    expect(notifier.isLoaded, isTrue);
  });

  testWidgets('load error shows Retry and recovers on retry', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = _MemoryAiStorage(failReads: true);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          aiSecretStorageProvider.overrideWithValue(storage),
        ],
        child: const MaterialApp(home: AiConnectionsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Could not load AI connections'),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsOneWidget);

    storage.failReads = false;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.text('Retry'), findsNothing);
    expect(find.text('Add a provider'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('disconnect asks first: Cancel keeps the key, confirm deletes it',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = _MemoryAiStorage();
    final store = AiCredentialsStore(storage);
    await store.save(
      const AiConnection(
        provider: AiProviderId.openai,
        baseUrl: 'https://api.openai.com/v1',
        model: 'gpt-4o',
      ),
      apiKey: 'sk-test-key-12345',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          aiSecretStorageProvider.overrideWithValue(storage),
        ],
        child: const MaterialApp(home: AiConnectionsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Manage OpenAI'));
    await tester.pumpAndSettle();

    final disconnectButton =
        find.widgetWithText(TextButton, 'Disconnect and delete key');
    await tester.ensureVisible(disconnectButton);
    await tester.pumpAndSettle();
    await tester.tap(disconnectButton);
    await tester.pumpAndSettle();
    expect(find.text('Disconnect OpenAI?'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await store.readKey(AiProviderId.openai), 'sk-test-key-12345');

    await tester.tap(disconnectButton);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Disconnect and delete key'),
      ),
    );
    await tester.pumpAndSettle();

    expect(await store.readKey(AiProviderId.openai), isNull);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _settleConnections(AiConnectionsNotifier notifier) async {
  for (var attempt = 0; attempt < 50 && notifier.state.isLoading; attempt++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class _MemoryAiStorage implements AiSecretStorage {
  _MemoryAiStorage({this.failReads = false});

  final Map<String, String> values = {};
  bool failReads;

  @override
  Future<String?> read(String key) async {
    if (failReads) throw StateError('secure storage unavailable');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _RejectingStore extends InMemorySharedPreferencesStore {
  _RejectingStore.withData(super.data) : super.withData();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}
