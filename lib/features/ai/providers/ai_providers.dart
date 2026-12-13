import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../onboarding/providers/onboarding_provider.dart';
import '../data/ai_credentials_store.dart';
import '../domain/ai_provider.dart';

enum AiExecutionMode {
  auto('Auto'),
  local('Local AI'),
  connected('Connected AI');

  const AiExecutionMode(this.label);

  final String label;
  bool get allowsConnected => this != local;
  bool get offersLocal => this != connected;
}

final aiExecutionModeProvider =
    StateNotifierProvider<AiExecutionModeNotifier, AiExecutionMode>((ref) {
  return AiExecutionModeNotifier(ref.watch(sharedPreferencesProvider));
});

class AiExecutionModeNotifier extends StateNotifier<AiExecutionMode> {
  AiExecutionModeNotifier(this._prefs)
      : super(
          AiExecutionMode.values
                  .where((mode) => mode.name == _prefs.getString(_key))
                  .firstOrNull ??
              AiExecutionMode.auto,
        );

  static const _key = 'ai_execution_mode';
  final SharedPreferences _prefs;

  Future<void> select(AiExecutionMode mode) async {
    final previous = state;
    state = mode;
    // A rejected write must not leave the UI claiming a mode that will
    // not survive restart: revert so controlled widgets snap back.
    if (!await _prefs.setString(_key, mode.name) && mounted) {
      state = previous;
    }
  }
}

/// Secure storage seam (overridden in tests with an in-memory store).
final aiSecretStorageProvider = Provider<AiSecretStorage>(
  (ref) => FlutterSecureAiStorage(),
);

final aiCredentialsStoreProvider = Provider<AiCredentialsStore>(
  (ref) => AiCredentialsStore(ref.watch(aiSecretStorageProvider)),
);

final aiConnectionTesterProvider =
    Provider<AiConnectionTester>((ref) => const AiConnectionTester());

/// All configured connections, plus the user's default provider.
class AiConnectionsState {
  const AiConnectionsState({
    this.connections = const {},
    this.defaultProvider,
    this.isLoading = false,
    this.loadError,
  });

  final Map<AiProviderId, AiConnection> connections;
  final AiProviderId? defaultProvider;

  /// True while credentials are being read from secure storage.
  final bool isLoading;

  /// User-facing message when loading failed; Retry re-runs the load.
  final String? loadError;

  List<AiConnection> get list => connections.values.toList();

  AiConnection? get defaultConnection =>
      defaultProvider == null ? null : connections[defaultProvider];

  AiConnectionsState copyWith({
    Map<AiProviderId, AiConnection>? connections,
    AiProviderId? defaultProvider,
    bool clearDefault = false,
    bool? isLoading,
    String? loadError,
    bool clearLoadError = false,
  }) =>
      AiConnectionsState(
        connections: connections ?? this.connections,
        defaultProvider:
            clearDefault ? null : (defaultProvider ?? this.defaultProvider),
        isLoading: isLoading ?? this.isLoading,
        loadError: clearLoadError ? null : (loadError ?? this.loadError),
      );
}

class AiConnectionsNotifier extends StateNotifier<AiConnectionsState> {
  AiConnectionsNotifier(this._store)
      : super(const AiConnectionsState(isLoading: true)) {
    _load();
  }

  final AiCredentialsStore _store;
  bool _loaded = false;

  bool get isLoaded => _loaded;

  /// Re-runs the credential load, e.g. from the screen's Retry action.
  Future<void> reload() => _load();

  Future<void> _load() async {
    if (mounted) {
      state = state.copyWith(isLoading: true, clearLoadError: true);
    }
    try {
      final connections = await _store.loadAll();
      final defaultProvider = await _store.readDefaultProvider();
      _loaded = true;
      if (!mounted) return;
      state = AiConnectionsState(
        connections: connections,
        defaultProvider: defaultProvider ??
            (connections.isEmpty ? null : connections.keys.first),
      );
    } catch (error) {
      if (!mounted) return;
      state = state.copyWith(
        isLoading: false,
        loadError: 'Could not load AI connections: $error',
      );
    }
  }

  Future<void> save(AiConnection connection, {required String apiKey}) async {
    await _store.save(connection, apiKey: apiKey);
    final connections = {...state.connections, connection.provider: connection};
    final defaultProvider = state.defaultProvider ?? connection.provider;
    await _store.setDefaultProvider(defaultProvider);
    state = AiConnectionsState(
      connections: connections,
      defaultProvider: defaultProvider,
    );
  }

  Future<void> remove(AiProviderId provider) async {
    await _store.remove(provider);
    final connections = {...state.connections}..remove(provider);
    var defaultProvider = state.defaultProvider;
    if (defaultProvider == provider) {
      defaultProvider = connections.isEmpty ? null : connections.keys.first;
      await _store.setDefaultProvider(defaultProvider);
    }
    state = AiConnectionsState(
      connections: connections,
      defaultProvider: defaultProvider,
    );
  }

  Future<void> setDefault(AiProviderId provider) async {
    await _store.setDefaultProvider(provider);
    state = state.copyWith(defaultProvider: provider);
  }

  /// Assigns a task to a specific model on a provider.
  Future<void> assignTask(
    AiTask task,
    AiProviderId? provider,
    String? model,
  ) async {
    final connections = {...state.connections};
    for (final entry in connections.entries.toList()) {
      final assigned = {...entry.value.assignedTasks};
      if (provider == entry.key && model != null) {
        assigned[task] = model;
      } else {
        assigned.remove(task);
      }
      connections[entry.key] = entry.value.copyWith(assignedTasks: assigned);
    }
    for (final entry in connections.entries) {
      final key = await _store.readKey(entry.key);
      if (key != null) {
        await _store.save(entry.value, apiKey: key);
      }
    }
    state = state.copyWith(connections: connections);
  }
}

final aiConnectionsProvider =
    StateNotifierProvider<AiConnectionsNotifier, AiConnectionsState>(
  (ref) => AiConnectionsNotifier(ref.watch(aiCredentialsStoreProvider)),
);

/// Routes tasks to connected models using verified capabilities.
final aiRouterProvider = Provider<AiRouter>((ref) {
  return AiRouter(ref.watch(aiConnectionsProvider).list);
});
