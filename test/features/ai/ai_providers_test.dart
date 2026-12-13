import 'package:editors_pro/features/ai/providers/ai_providers.dart';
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
}

class _RejectingStore extends InMemorySharedPreferencesStore {
  _RejectingStore.withData(super.data) : super.withData();

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      false;
}
