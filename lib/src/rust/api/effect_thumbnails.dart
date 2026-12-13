import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/services/engine_service.dart';

/// Source of the artwork for an Effects library tile.
enum EffectThumbnailKind { look, effect }

/// One shared cache for the whole app, so opening the library twice does not
/// render the same tiles again.
final effectThumbnailServiceProvider = Provider<EffectThumbnailService>(
  (ref) => EffectThumbnailService(),
);

/// Renders each look or filter through the native effect pipeline and caches
/// the result, so the library shows the actual grade rather than the raw frame.
///
/// Results are cached twice: in memory (bounded) and on disk, keyed by clip
/// source, grade, position and width. Anything that cannot be rendered returns
/// `null`, which callers turn into an honest ungraded fallback — never a stock
/// image pretending to be the effect.
class EffectThumbnailService {
  EffectThumbnailService({this.maxWidth = 360, this.memoryEntries = 96});

  final int maxWidth;
  final int memoryEntries;

  final _memory = LinkedHashMap<String, Uint8List>();
  final _diskPaths = <String, File>{};
  final _pending = <String, Future<Uint8List?>>{};
  Future<void> _queue = Future<void>.value();
  int _inFlight = 0;
  Directory? _directory;

  /// Returns graded JPEG bytes for one tile, or `null` when the engine cannot
  /// produce them (no clip, unsupported grade, decode failure).
  Future<Uint8List?> thumbnail({
    required String clipId,
    required EffectThumbnailKind kind,
    required String gradeId,
    required int timeMs,
    double intensity = 1,
    int revision = 0,
  }) {
    if (clipId.isEmpty || gradeId.isEmpty) return Future.value(null);
    if (!EngineService.instance.isInitialized) return Future.value(null);

    // Bucket the playhead so a scrub does not invalidate every tile.
    // The render revision is part of the key: a tile is rendered over
    // the clip's *current* effect chain, so editing any effect on
    // the clip changes what its tiles should show even at the same
    // playhead second — without the revision the disk cache served
    // the pre-edit grade indefinitely.
    final bucket = timeMs ~/ 1000;
    final key = _key(clipId, kind, gradeId, intensity, bucket, revision);
    final memoryHit = _memory[key];
    if (memoryHit != null) return Future.value(memoryHit);
    final pending = _pending[key];
    if (pending != null) return pending;

    final future = _enqueue(() => _loadOrRender(
          key: key,
          clipId: clipId,
          kind: kind,
          gradeId: gradeId,
          intensity: intensity,
          timeMs: bucket * 1000,
        ));
    _pending[key] = future;
    future.whenComplete(() => _pending.remove(key));
    return future;
  }

  /// Drops cached artwork for a clip whose grade changed underneath it.
  void invalidateClip(String clipId) {
    // Keys are 'v3|$clipId|…' — the prefix must include the version
    // segment or this matched nothing at all.
    bool matches(String key) => key.startsWith('v3|$clipId|');
    _memory.removeWhere((key, _) => matches(key));
    _pending.removeWhere((key, _) => matches(key));
    // Disk entries are keyed by hash, so forgetting the map entry
    // alone would leave the file to be re-found by hash on the next
    // load; delete the files too.
    final stale = _diskPaths.entries
        .where((entry) => matches(entry.key))
        .map((entry) => entry.value)
        .toList();
    _diskPaths.removeWhere((key, _) => matches(key));
    for (final file in stale) {
      file.delete().ignore();
    }
  }

  String _key(
    String clipId,
    EffectThumbnailKind kind,
    String gradeId,
    double intensity,
    int bucket,
    int revision,
  ) =>
      'v3|$clipId|${kind.name}:$gradeId|${(intensity * 100).round()}|$bucket|'
      'r$revision|$maxWidth';

  Future<T> _enqueue<T>(Future<T> Function() task) {
    final result = _queue.then((_) async {
      while (_inFlight >= 2) {
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
      _inFlight++;
      try {
        return await task();
      } finally {
        _inFlight--;
      }
    });
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<Uint8List?> _loadOrRender({
    required String key,
    required String clipId,
    required EffectThumbnailKind kind,
    required String gradeId,
    required double intensity,
    required int timeMs,
  }) async {
    final file = await _fileFor(key);
    if (file != null) {
      try {
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          if (bytes.isNotEmpty) {
            _remember(key, bytes);
            return bytes;
          }
        }
      } catch (error) {
        debugPrint('Effect thumbnail cache read failed: $error');
      }
    }

    try {
      final bytes = await EngineService.instance.api.renderEffectPreview(
        clipId: clipId,
        presetId: kind == EffectThumbnailKind.look ? gradeId : '',
        effectName: kind == EffectThumbnailKind.effect ? gradeId : '',
        intensity: intensity,
        timeMs: BigInt.from(timeMs),
        maxWidth: maxWidth,
      );
      if (bytes.isEmpty) return null;
      _remember(key, bytes);
      if (file != null) {
        try {
          await file.writeAsBytes(bytes, flush: false);
        } catch (error) {
          debugPrint('Effect thumbnail cache write failed: $error');
        }
      }
      return bytes;
    } catch (error) {
      debugPrint('Effect thumbnail render failed for $gradeId: $error');
      return null;
    }
  }

  void _remember(String key, Uint8List bytes) {
    _memory.remove(key);
    _memory[key] = bytes;
    while (_memory.length > memoryEntries) {
      _memory.remove(_memory.keys.first);
    }
  }

  Future<File?> _fileFor(String key) async {
    try {
      _directory ??= Directory(
        '${(await getTemporaryDirectory()).path}/effect-thumbnails',
      );
      await _directory!.create(recursive: true);
      return _diskPaths[key] ??= File('${_directory!.path}/${_hash(key)}.jpg');
    } catch (error) {
      debugPrint('Effect thumbnail cache unavailable: $error');
      return null;
    }
  }

  /// FNV-1a, so the file name is stable and cheap without extra dependencies.
  String _hash(String value) {
    var hash = 0xcbf29ce484222325;
    for (final unit in value.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }
}
