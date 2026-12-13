/// Proxy workflow state management for EDITORS-PRO.
///
/// Manages proxy generation settings, active proxy tracking, and
/// provides a Riverpod StateNotifier that wraps the engine bridge API.
library;

import 'dart:developer' as developer;

import 'package:editors_pro/src/rust/api/bridge_api.dart' show ProxyInfo;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/engine_service.dart';
import '../../onboarding/providers/onboarding_provider.dart';

// ─── Data Classes ──────────────────────────────────────────────────

/// Immutable snapshot of the proxy workflow state.
class ProxyState {
  const ProxyState({
    this.quality = '480p',
    this.autoProxyEnabled = true,
    this.activeProxyCount = 0,
    this.pendingProxyCount = 0,
    this.cacheSizeBytes = 0,
    this.proxyInfo = const {},
    this.generatingAssetId,
    this.isGenerating = false,
    this.errorMessage,
  });

  /// Current proxy quality setting: "Off", "360p", "480p", "720p"
  final String quality;

  /// Whether auto-proxy generation is enabled on import
  final bool autoProxyEnabled;

  /// Number of assets that currently have proxy files
  final int activeProxyCount;

  /// Background proxy jobs queued or running on the native worker
  final int pendingProxyCount;

  /// Total size of the proxy cache in bytes
  final int cacheSizeBytes;

  /// Per-asset proxy info keyed by asset ID
  final Map<String, ProxyInfoData> proxyInfo;

  /// The asset ID currently being proxied (null when idle)
  final String? generatingAssetId;

  /// Whether a proxy generation operation is in progress
  final bool isGenerating;

  /// Last error message, if any
  final String? errorMessage;

  ProxyState copyWith({
    String? quality,
    bool? autoProxyEnabled,
    int? activeProxyCount,
    int? pendingProxyCount,
    int? cacheSizeBytes,
    Map<String, ProxyInfoData>? proxyInfo,
    String? generatingAssetId,
    bool clearGeneratingAssetId = false,
    bool? isGenerating,
    String? errorMessage,
    bool clearError = false,
  }) {
    return ProxyState(
      quality: quality ?? this.quality,
      autoProxyEnabled: autoProxyEnabled ?? this.autoProxyEnabled,
      activeProxyCount: activeProxyCount ?? this.activeProxyCount,
      pendingProxyCount: pendingProxyCount ?? this.pendingProxyCount,
      cacheSizeBytes: cacheSizeBytes ?? this.cacheSizeBytes,
      proxyInfo: proxyInfo ?? this.proxyInfo,
      generatingAssetId: clearGeneratingAssetId
          ? null
          : (generatingAssetId ?? this.generatingAssetId),
      isGenerating: isGenerating ?? this.isGenerating,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Proxy information for a single asset.
class ProxyInfoData {
  const ProxyInfoData({
    required this.assetId,
    required this.originalPath,
    required this.quality,
    required this.originalWidth,
    required this.originalHeight,
    this.proxyPath,
    this.proxyWidth,
    this.proxyHeight,
    this.fileSizeBytes,
  });

  /// Create from a bridge [ProxyInfo] DTO.
  factory ProxyInfoData.fromBridge(ProxyInfo info) {
    return ProxyInfoData(
      assetId: info.assetId,
      originalPath: info.originalPath,
      proxyPath: info.proxyPath,
      quality: info.quality,
      originalWidth: info.originalWidth,
      originalHeight: info.originalHeight,
      proxyWidth: info.proxyWidth,
      proxyHeight: info.proxyHeight,
      fileSizeBytes: info.fileSizeBytes,
    );
  }
  final String assetId;
  final String originalPath;
  final String? proxyPath;
  final String quality;
  final int originalWidth;
  final int originalHeight;
  final int? proxyWidth;
  final int? proxyHeight;
  final int? fileSizeBytes;

  /// Whether this asset has a generated proxy file
  bool get hasProxy => proxyPath != null;

  /// Human-readable file size (e.g. "4.8 MB")
  String get formattedSize {
    final bytes = fileSizeBytes ?? 0;
    if (bytes <= 0) return '—';
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    } else if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    } else if (bytes >= 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }

  /// Resolution label like "4K→720p"
  String get resolutionDisplayLabel {
    final origLabel = resolutionLabel(originalWidth, originalHeight);
    if (proxyWidth != null && proxyHeight != null) {
      return '$origLabel→${resolutionLabel(proxyWidth!, proxyHeight!)}';
    }
    return origLabel;
  }

  /// Convert width/height to a human-readable resolution name.
  static String resolutionLabel(int w, int h) {
    if (w >= 3840 || h >= 2160) return '4K';
    if (w >= 2560 || h >= 1440) return '1440p';
    if (w >= 1920 || h >= 1080) return '1080p';
    if (w >= 1280 || h >= 720) return '720p';
    if (w >= 854 || h >= 480) return '480p';
    if (w >= 640 || h >= 360) return '360p';
    return '${w}x$h';
  }
}

// ─── Notifier ──────────────────────────────────────────────────────

/// Riverpod StateNotifier that manages proxy workflow state.
///
/// All methods call the engine bridge API and update the state
/// accordingly.  Errors are caught and stored in [ProxyState.errorMessage].
class ProxyNotifier extends StateNotifier<ProxyState> {
  ProxyNotifier({SharedPreferences? prefs})
      : _prefs = prefs,
        super(_initialState(prefs));

  final SharedPreferences? _prefs;

  static const _qualityKey = 'proxy_quality';
  static const _autoProxyKey = 'proxy_auto_enabled';
  static const _qualities = ['Off', '360p', '480p', '720p'];

  /// The engine keeps proxy settings only in memory (they reset on every
  /// app start), so the persisted preference is the source of truth:
  /// it seeds the initial state and is re-applied to the engine by
  /// [loadSettings]. Without prefs (some tests) the engine is trusted.
  static ProxyState _initialState(SharedPreferences? prefs) {
    if (prefs == null) return const ProxyState();
    final storedQuality = prefs.get(_qualityKey);
    final quality = storedQuality is String
        ? _qualities.firstWhere(
            (q) => q.toLowerCase() == storedQuality.toLowerCase(),
            orElse: () => '480p',
          )
        : '480p';
    final storedAuto = prefs.get(_autoProxyKey);
    return ProxyState(
      quality: quality,
      autoProxyEnabled: storedAuto is bool ? storedAuto : true,
    );
  }

  /// Load current settings from the engine.
  Future<void> loadSettings() async {
    try {
      final engine = EngineService.instance;
      if (!engine.isInitialized) return;

      if (_prefs != null) {
        // Re-apply the persisted preference: a fresh engine starts at its
        // defaults (480p / auto-proxy on) regardless of past sessions.
        await engine.setProxyQuality(state.quality);
        await engine.setAutoProxy(state.autoProxyEnabled);
      }

      final count = await engine.getProxyCount();
      final cacheSize = await engine.getProxyCacheSize();
      final pending = await engine.getPendingProxyCount();

      if (!mounted) return;
      if (_prefs == null) {
        state = state.copyWith(
          quality: await engine.getProxyQuality(),
          autoProxyEnabled: await engine.isAutoProxyEnabled(),
          activeProxyCount: count,
          pendingProxyCount: pending,
          isGenerating: pending > 0,
          cacheSizeBytes: cacheSize,
        );
      } else {
        state = state.copyWith(
          activeProxyCount: count,
          pendingProxyCount: pending,
          isGenerating: pending > 0,
          cacheSizeBytes: cacheSize,
        );
      }
    } catch (e) {
      developer.log(
        'loadSettings failed: $e',
        name: 'ProxyNotifier',
      );
    }
  }

  /// Set the proxy quality level.
  ///
  /// Valid values: "Off", "360p", "480p", "720p" (matching the engine's
  /// `display_name`/`from_str_lossy` spellings). Returns `true` only when
  /// the preference was persisted and, if the engine is up, verified there
  /// by reading it back — `EngineService` swallows bridge errors, so the
  /// read-back is what makes failures visible instead of fake success.
  /// When the engine is not initialized yet the preference is still saved
  /// and applied by the next [loadSettings].
  Future<bool> setQuality(String quality) async {
    if (!_qualities.contains(quality)) {
      if (mounted) {
        state = state.copyWith(
          errorMessage: 'Unknown proxy quality: $quality',
        );
      }
      return false;
    }
    try {
      final engine = EngineService.instance;
      if (engine.isInitialized) {
        await engine.setProxyQuality(quality);
        final applied = await engine.getProxyQuality();
        if (applied.toLowerCase() != quality.toLowerCase()) {
          if (mounted) {
            state = state.copyWith(
              errorMessage: 'Failed to set proxy quality.',
            );
          }
          return false;
        }
      }
      final prefs = _prefs;
      if (prefs != null && !await prefs.setString(_qualityKey, quality)) {
        if (engine.isInitialized) {
          // Best-effort rollback so the engine does not keep a quality
          // the UI/prefs rejected.
          await engine.setProxyQuality(state.quality);
        }
        if (mounted) {
          state = state.copyWith(
            errorMessage: 'Could not save proxy quality.',
          );
        }
        return false;
      }
      if (!mounted) return true;
      state = state.copyWith(quality: quality, clearError: true);
      return true;
    } catch (e) {
      developer.log('setQuality failed: $e', name: 'ProxyNotifier');
      if (mounted) {
        state = state.copyWith(errorMessage: 'Failed to set quality: $e');
      }
      return false;
    }
  }

  /// Enable or disable automatic proxy generation on import. Returns
  /// `true` only when persisted and (engine up) verified by read-back;
  /// see [setQuality].
  Future<bool> setAutoProxy(bool enabled) async {
    try {
      final engine = EngineService.instance;
      if (engine.isInitialized) {
        await engine.setAutoProxy(enabled);
        if (await engine.isAutoProxyEnabled() != enabled) {
          if (mounted) {
            state = state.copyWith(
              errorMessage: 'Failed to toggle auto-proxy.',
            );
          }
          return false;
        }
      }
      final prefs = _prefs;
      if (prefs != null && !await prefs.setBool(_autoProxyKey, enabled)) {
        if (engine.isInitialized) {
          await engine.setAutoProxy(state.autoProxyEnabled);
        }
        if (mounted) {
          state = state.copyWith(
            errorMessage: 'Could not save auto-proxy setting.',
          );
        }
        return false;
      }
      if (!mounted) return true;
      state = state.copyWith(autoProxyEnabled: enabled, clearError: true);
      return true;
    } catch (e) {
      developer.log('setAutoProxy failed: $e', name: 'ProxyNotifier');
      if (mounted) {
        state = state.copyWith(errorMessage: 'Failed to toggle auto-proxy: $e');
      }
      return false;
    }
  }

  /// Generate a proxy for the given asset.
  Future<void> generateProxy(String assetId, String sourcePath) async {
    if (state.isGenerating) return; // prevent concurrent generation

    try {
      if (!mounted) return;
      state = state.copyWith(
        generatingAssetId: assetId,
        isGenerating: true,
        clearError: true,
      );

      final engine = EngineService.instance;
      if (!engine.isInitialized) return;

      final proxyPath = await engine.generateProxy(assetId, sourcePath);

      if (!mounted) return;

      // Fetch updated proxy info for this asset
      final info = await engine.getProxyInfo(assetId);
      final newProxyInfo = Map<String, ProxyInfoData>.from(state.proxyInfo);
      if (info != null) {
        newProxyInfo[assetId] = ProxyInfoData.fromBridge(info);
      } else if (proxyPath != null) {
        // Fallback: create minimal info
        newProxyInfo[assetId] = ProxyInfoData(
          assetId: assetId,
          originalPath: sourcePath,
          proxyPath: proxyPath,
          quality: state.quality,
          originalWidth: 0,
          originalHeight: 0,
        );
      }

      state = state.copyWith(
        proxyInfo: newProxyInfo,
        generatingAssetId: assetId,
        clearGeneratingAssetId: true,
        isGenerating: false,
        activeProxyCount: state.activeProxyCount + 1,
      );
    } catch (e) {
      developer.log(
        'generateProxy failed: $e',
        name: 'ProxyNotifier',
      );
      if (!mounted) return;
      state = state.copyWith(
        isGenerating: false,
        clearGeneratingAssetId: true,
        errorMessage: 'Failed to generate proxy: $e',
      );
    }
  }

  /// Regenerate the proxy for an asset (e.g., after quality change).
  Future<void> regenerateProxy(String assetId) async {
    if (state.isGenerating) return;

    try {
      if (!mounted) return;
      state = state.copyWith(
        generatingAssetId: assetId,
        isGenerating: true,
        clearError: true,
      );

      final engine = EngineService.instance;
      if (!engine.isInitialized) return;

      await engine.regenerateProxy(assetId);

      // Refresh proxy info for this asset
      final info = await engine.getProxyInfo(assetId);
      final newProxyInfo = Map<String, ProxyInfoData>.from(state.proxyInfo);
      if (info != null) {
        newProxyInfo[assetId] = ProxyInfoData.fromBridge(info);
      }

      if (!mounted) return;
      state = state.copyWith(
        proxyInfo: newProxyInfo,
        generatingAssetId: assetId,
        clearGeneratingAssetId: true,
        isGenerating: false,
      );
    } catch (e) {
      developer.log(
        'regenerateProxy failed: $e',
        name: 'ProxyNotifier',
      );
      if (!mounted) return;
      state = state.copyWith(
        isGenerating: false,
        clearGeneratingAssetId: true,
        errorMessage: 'Failed to regenerate proxy: $e',
      );
    }
  }

  /// Clear all proxy files from the cache. Returns false when the
  /// engine is unavailable or the clear failed, so callers only
  /// report success when it actually happened.
  Future<bool> clearProxyCache() async {
    try {
      final engine = EngineService.instance;
      if (!engine.isInitialized) return false;

      await engine.clearProxyCache();

      // EngineService.clearProxyCache swallows bridge failures and
      // returns 0, so success is verified by re-reading the cache size:
      // only report success when the engine now agrees it is empty.
      final size = await engine.getProxyCacheSize();
      final count = await engine.getProxyCount();
      final pending = await engine.getPendingProxyCount();
      final cleared = size == 0;
      if (!mounted) return cleared;
      state = state.copyWith(
        activeProxyCount: count,
        pendingProxyCount: pending,
        isGenerating: pending > 0,
        cacheSizeBytes: size,
        proxyInfo: cleared ? {} : state.proxyInfo,
        clearError: cleared,
        errorMessage: cleared ? null : 'Failed to clear cache',
      );
      return cleared;
    } catch (e) {
      developer.log(
        'clearProxyCache failed: $e',
        name: 'ProxyNotifier',
      );
      if (!mounted) return false;
      state = state.copyWith(errorMessage: 'Failed to clear cache: $e');
      return false;
    }
  }

  /// Refresh proxy count and cache size from the engine.
  Future<void> refreshProxyInfo() async {
    try {
      final engine = EngineService.instance;
      if (!engine.isInitialized) return;

      final count = await engine.getProxyCount();
      final cacheSize = await engine.getProxyCacheSize();
      final pending = await engine.getPendingProxyCount();

      if (!mounted) return;
      state = state.copyWith(
        activeProxyCount: count,
        pendingProxyCount: pending,
        isGenerating: pending > 0,
        cacheSizeBytes: cacheSize,
      );
    } catch (e) {
      developer.log(
        'refreshProxyInfo failed: $e',
        name: 'ProxyNotifier',
      );
    }
  }
}

// ─── Provider ──────────────────────────────────────────────────────

/// Provider that exposes [ProxyNotifier] and the current [ProxyState].
///
/// Uses the app's SharedPreferences when the top-level scope provides it
/// (production `main.dart` does); in tests without that override the
/// notifier falls back to engine-only state instead of throwing.
final proxyProvider = StateNotifierProvider<ProxyNotifier, ProxyState>(
  (ref) {
    SharedPreferences? prefs;
    try {
      prefs = ref.read(sharedPreferencesProvider);
    } catch (_) {
      prefs = null;
    }
    return ProxyNotifier(prefs: prefs);
  },
);
