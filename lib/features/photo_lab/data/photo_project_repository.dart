import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../editor/services/media_library_service.dart';
import 'photo_look_store.dart';
import 'photo_recipe.dart';

/// Dimensions from the engine probe, plus RAW honesty flags: for camera
/// RAW imports the engine edits the file's embedded JPEG preview, and
/// [isRawPreview]/[rawFormat] say so (defaults keep legacy probes valid).
class PhotoProbeResult {
  const PhotoProbeResult({
    required this.width,
    required this.height,
    this.isRawPreview = false,
    this.rawFormat,
  });

  final int width;
  final int height;
  final bool isRawPreview;
  final String? rawFormat;
}

class PhotoProject {
  const PhotoProject({
    required this.id,
    required this.name,
    required this.sourcePath,
    required this.width,
    required this.height,
    required this.updatedAt,
    required this.recipe,
    this.isRawPreview = false,
    this.rawFormat,
  });

  final String id;
  final String name;
  final String sourcePath;
  final int width;
  final int height;
  final int updatedAt;
  final PhotoRecipe recipe;
  final bool isRawPreview;
  final String? rawFormat;
}

/// Photo originals and versioned edit recipes live in their own project folders.
class PhotoProjectRepository {
  PhotoProjectRepository(
      {this.supportDirectory = getApplicationSupportDirectory});

  static const _maxSourceBytes = 128 * 1024 * 1024;
  static const _extensions = {
    '.jpg', '.jpeg', '.png', '.webp', '.bmp',
    // Camera RAW: imported at embedded-JPEG-preview quality (see probe).
    '.cr3', '.cr2', '.nef', '.arw', '.dng', '.orf', '.rw2', '.raf', '.pef',
  };
  static final _idPattern =
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  final Future<Directory> Function() supportDirectory;
  final _writes = <String, Future<void>>{};

  Future<Directory> _root() async {
    final support = await supportDirectory();
    return Directory(p.join(support.path, 'photo-projects'))
        .create(recursive: true);
  }

  Future<PhotoProject> create({
    required String fileName,
    required Stream<List<int>> source,
    required Future<PhotoProbeResult> Function(String path) probe,
  }) async {
    final extension = p.extension(fileName).toLowerCase();
    if (!_extensions.contains(extension)) {
      throw const FormatException(
          'Choose a JPEG, PNG, WebP, BMP or camera RAW image.');
    }
    final id = const Uuid().v4();
    final root = await _root();
    final staging = await root.createTemp('.import-');
    final destination = Directory(p.join(root.path, id));
    try {
      var copied = 0;
      final bounded = source.map((chunk) {
        copied += chunk.length;
        if (copied > _maxSourceBytes) {
          throw const FormatException('Photo files must be 128 MB or smaller.');
        }
        return chunk;
      });
      final original = await MediaLibraryService(storageDirectory: staging)
          .copyIntoLibrary(
              sourcePath: '', fileName: fileName, readStream: bounded);
      final probed = await probe(original.path);
      if (probed.width <= 0 || probed.height <= 0)
        throw const FormatException('Invalid photo dimensions');
      final originalRelative = p.relative(original.path, from: staging.path);
      final updatedAt = DateTime.now().millisecondsSinceEpoch;
      final name = p.basenameWithoutExtension(fileName);
      const recipe = PhotoRecipe();
      await _writeRecord(staging, {
        'version': 1,
        'name': name,
        'original': originalRelative.replaceAll(r'\', '/'),
        'width': probed.width,
        'height': probed.height,
        'updated_at': updatedAt,
        'recipe': recipe.toJson(),
        // Only RAW imports carry the honesty flags; legacy records
        // without them reopen as ordinary photos.
        if (probed.isRawPreview) ...{
          'is_raw_preview': true,
          if (probed.rawFormat != null) 'raw_format': probed.rawFormat,
        },
      });
      await staging.rename(destination.path);
      return PhotoProject(
        id: id,
        name: name,
        sourcePath: p.join(destination.path, originalRelative),
        width: probed.width,
        height: probed.height,
        updatedAt: updatedAt,
        recipe: recipe,
        isRawPreview: probed.isRawPreview,
        rawFormat: probed.rawFormat,
      );
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }

  Future<PhotoProject> open(String id) async {
    if (!_idPattern.hasMatch(id))
      throw const FormatException('Invalid photo project ID');
    final dir = Directory(p.join((await _root()).path, id));
    final record = await _readRecord(dir);
    final relative = record['original'] as String;
    final parts = relative.split('/');
    if (parts.length != 2 ||
        parts.first == '.' ||
        parts.first == '..' ||
        parts.last == '.' ||
        parts.last == '..' ||
        parts.any((part) =>
            part.isEmpty || part.contains(r'\') || part.contains(':'))) {
      throw const FormatException('Invalid original photo path');
    }
    final sourcePath = p.join(dir.path, parts.first, parts.last);
    if (await FileSystemEntity.type(p.join(dir.path, parts.first),
                followLinks: false) !=
            FileSystemEntityType.directory ||
        await FileSystemEntity.type(sourcePath, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const FileSystemException('The original photo is unavailable.');
    }
    return PhotoProject(
      id: id,
      name: record['name'] as String,
      sourcePath: sourcePath,
      width: record['width'] as int,
      height: record['height'] as int,
      updatedAt: record['updated_at'] as int,
      recipe: PhotoRecipe.fromJson(record['recipe'] as Map<String, dynamic>),
      isRawPreview: record['is_raw_preview'] == true,
      rawFormat: record['raw_format'] as String?,
    );
  }

  Future<List<PhotoProject>> list() async {
    final projects = <PhotoProject>[];
    await for (final entry in (await _root()).list(followLinks: false)) {
      final id = p.basename(entry.path);
      if (entry is! Directory || !_idPattern.hasMatch(id)) continue;
      try {
        projects.add(await open(id));
      } on FileSystemException {
        // A damaged or removed project cannot prevent opening other projects.
      } on FormatException {
        // Unrecognized project versions stay on disk.
      } on TypeError {
        // Project metadata may be incomplete.
      }
    }
    projects.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return projects;
  }

  Future<void> save(String id, PhotoRecipe recipe) =>
      _serialize(id, () => _save(id, recipe));

  Future<void> _save(String id, PhotoRecipe recipe) async {
    if (!_idPattern.hasMatch(id) || !recipe.isValid) {
      throw const FormatException('Invalid photo project or edit recipe');
    }
    final dir = Directory(p.join((await _root()).path, id));
    final record = await _readRecord(dir);
    record['recipe'] = recipe.toJson();
    record['updated_at'] = DateTime.now().millisecondsSinceEpoch;
    await _writeRecord(dir, record);
  }

  /// Saves independent, atomic edits and returns the project IDs to retry.
  /// [look] is applied as a whole grade via [PhotoLook.applyTo]: its color
  /// adjustments, curves, HSL, tone and finish replace those parts of each
  /// selected recipe while crop, geometry, masks and retouching stay.
  Future<Set<String>> applyColorPreset(
      Iterable<String> projectIds, PhotoLook look) async {
    final failed = <String>{};
    for (final id in projectIds.toSet()) {
      try {
        await _serialize(id, () async {
          final recipe = (await open(id)).recipe;
          final target = look.applyTo(recipe);
          if (jsonEncode(target.toJson()) != jsonEncode(recipe.toJson())) {
            await _save(id, target);
          }
        });
      } on FileSystemException {
        failed.add(id);
      } on FormatException {
        failed.add(id);
      } on TypeError {
        failed.add(id);
      }
    }
    return failed;
  }

  /// Batch "sync adjustments": copies [source]'s adjustment fields
  /// (see [PhotoRecipe.syncAdjustmentsFrom] — tone/WB/detail/B&W/
  /// grading/curves/HSL, never crop, geometry, masks or clone spots)
  /// onto each selected project's latest saved recipe. Saves are
  /// independent and serialized per project; returns the project IDs
  /// to retry. [onProgress] reports (done, total) after each project.
  Future<Set<String>> applySyncedAdjustments(
    Iterable<String> projectIds,
    PhotoRecipe source, {
    void Function(int done, int total)? onProgress,
  }) async {
    final failed = <String>{};
    final ids = projectIds.toSet().toList();
    var done = 0;
    for (final id in ids) {
      try {
        await _serialize(id, () async {
          final recipe = (await open(id)).recipe;
          final synced = recipe.syncAdjustmentsFrom(source);
          if (jsonEncode(synced.toJson()) != jsonEncode(recipe.toJson())) {
            await _save(id, synced);
          }
        });
      } on FileSystemException {
        failed.add(id);
      } on FormatException {
        failed.add(id);
      } on TypeError {
        failed.add(id);
      } finally {
        done++;
        onProgress?.call(done, ids.length);
      }
    }
    return failed;
  }

  Future<void> _serialize(String id, Future<void> Function() change) {
    final previous = _writes[id] ?? Future<void>.value();
    final next = previous.then((_) => change());
    final barrier =
        next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _writes[id] = barrier;
    return next.whenComplete(() {
      if (identical(_writes[id], barrier)) _writes.remove(id);
    });
  }

  Future<void> delete(String id) => _serialize(id, () => _delete(id));

  Future<void> _delete(String id) async {
    final root = await _root();
    final project = await open(id);
    final dir = Directory(p.join(root.path, project.id));
    final resolvedRoot = await root.resolveSymbolicLinks();
    final resolvedDir = await dir.resolveSymbolicLinks();
    if (p.dirname(resolvedDir) != resolvedRoot ||
        p.basename(resolvedDir) != project.id ||
        await FileSystemEntity.type(dir.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw const FileSystemException(
          'Could not verify the photo project folder.');
    }
    await Directory(resolvedDir).delete(recursive: true);
  }

  Future<Map<String, dynamic>> _readRecord(Directory dir) async {
    final file = File(p.join(dir.path, 'project.json'));
    if (await FileSystemEntity.type(dir.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() > 32 * 1024) {
      throw const FormatException('Photo project metadata is unavailable');
    }
    final data = jsonDecode(await file.readAsString());
    if (data is! Map<String, dynamic> || data['version'] != 1) {
      throw const FormatException('Unknown photo project version');
    }
    return data;
  }

  Future<void> _writeRecord(Directory dir, Map<String, dynamic> body) async {
    final temporary =
        File(p.join(dir.path, '.project-${const Uuid().v4()}.tmp'));
    try {
      await temporary.writeAsString(jsonEncode(body), flush: true);
      await temporary.rename(p.join(dir.path, 'project.json'));
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }
}
