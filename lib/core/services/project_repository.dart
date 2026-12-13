/// Repository that bridges the Drift database with the Rust engine.
///
/// This is the single source of truth for project persistence:
/// - Creating a project → insert into DB + create in engine
/// - Opening a project → read from DB + restore in engine
/// - Deleting a project → delete from DB + engine cleanup
///
/// The Drift database stores lightweight metadata (name, resolution, etc.)
/// while the Rust engine's .epp file stores the full timeline/clip state.
library;

import 'dart:developer' as developer;
import 'dart:io' show Directory, File;

import 'package:drift/drift.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart' as bridge
    show
        BridgeProjectSettings,
        MediaAssetInfo,
        ProjectInfo,
        cloneSavedProject,
        exportOtioToFile,
        exportProjectArchiveFromEpp,
        inspectProjectArchive,
        importProjectArchiveFile;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants/app_constants.dart';
import '../../core/services/database_provider.dart';
import '../../core/services/engine_service.dart';
import '../../core/services/project_preview_service.dart';
import '../../core/services/project_snapshots.dart';
import '../../data/database/app_database.dart';
import '../../data/models/project_model.dart';

typedef SavedProjectCloner = Future<Map<String, dynamic>> Function({
  required String sourcePath,
  required String outputPath,
  required String projectId,
  required String name,
});

/// Native interchange operations on saved files (injectable in tests,
/// mirroring [SavedProjectCloner]).
typedef OtioExporter = Future<String> Function({
  required String eppPath,
  required String outputPath,
});
typedef ArchiveExporter = Future<Map<String, dynamic>> Function({
  required String eppPath,
  required String outputPath,
});
typedef ArchiveInspector = Future<Map<String, dynamic>> Function({
  required String archivePath,
});
typedef ArchiveImporter = Future<Map<String, dynamic>> Function({
  required String archivePath,
  required String destinationDir,
  required String projectId,
});

/// Result of asking the engine to instantiate a template: the created
/// project's info plus the media assets it imported (stable engine IDs,
/// ready to persist as [MediaAssetModel]s under the new project).
class TemplateProjectInstantiation {
  const TemplateProjectInstantiation({
    required this.projectInfo,
    required this.assets,
  });
  final bridge.ProjectInfo projectInfo;
  final List<MediaAssetModel> assets;
}

class ProjectRepository {
  ProjectRepository(
    this._db,
    this._ref, {
    SavedProjectCloner? cloner,
    OtioExporter? otioExporter,
    ArchiveExporter? archiveExporter,
    ArchiveInspector? archiveInspector,
    ArchiveImporter? archiveImporter,
  })  : _cloner = cloner ?? bridge.cloneSavedProject,
        _otioExporter = otioExporter ?? bridge.exportOtioToFile,
        _archiveExporter =
            archiveExporter ?? bridge.exportProjectArchiveFromEpp,
        _archiveInspector = archiveInspector ?? bridge.inspectProjectArchive,
        _archiveImporter =
            archiveImporter ?? bridge.importProjectArchiveFile;
  final AppDatabase _db;
  final Ref _ref;
  final SavedProjectCloner _cloner;
  final OtioExporter _otioExporter;
  final ArchiveExporter _archiveExporter;
  final ArchiveInspector _archiveInspector;
  final ArchiveImporter _archiveImporter;

  final _uuid = const Uuid();

  // ─── Create ────────────────────────────────────────────────────

  /// Create a new project, persist it to the database, and initialize
  /// it in the Rust engine.
  ///
  /// Returns the fully-hydrated [ProjectModel] on success.
  Future<ProjectModel> createProject(
    String name, {
    int width = 1920,
    int height = 1080,
    double fps = 30.0,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = _uuid.v4();

    // Initialize in the Rust engine
    if (!EngineService.instance.isInitialized) {
      throw StateError('The editing engine is not ready.');
    }
    await EngineService.instance.api.createProject(
      name: name,
      settings: bridge.BridgeProjectSettings(
        width: width,
        height: height,
        fps: fps,
      ),
    );

    // Create default tracks in the model
    final videoTrackId = _uuid.v4();
    final audioTrackId = _uuid.v4();
    final textTrackId = _uuid.v4();

    final project = ProjectModel(
      id: id,
      name: name,
      createdAt: now,
      updatedAt: now,
      width: width,
      height: height,
      fps: fps,
      tracks: [
        TrackModel(
          id: videoTrackId,
          name: 'Video 1',
          trackType: TrackType.video,
          orderIndex: 0,
        ),
        TrackModel(
          id: audioTrackId,
          name: 'Audio 1',
          trackType: TrackType.audio,
          orderIndex: 1,
        ),
        TrackModel(
          id: textTrackId,
          name: 'Text',
          trackType: TrackType.text,
          orderIndex: 2,
        ),
      ],
    );
    await saveProjectToEngine(project);
    return (await getProject(id))!;
  }

  /// Instantiate a template in the engine and return its project info
  /// together with the assets the engine imported for the assigned slots.
  ///
  /// The engine project is left active; callers persist it through the
  /// same [addMediaAsset]/[saveProjectToEngine] path as a normal project.
  /// Throws when the engine is unavailable or instantiation/import fails.
  Future<TemplateProjectInstantiation> instantiateTemplateProject({
    required String templateId,
    required Map<String, String> assignments,
  }) async {
    if (!EngineService.instance.isInitialized) {
      throw StateError('The editing engine is not ready.');
    }
    final projectInfo = await EngineService.instance.api.instantiateTemplate(
      templateId: templateId,
      assignments: assignments,
    );
    final assetInfos = await EngineService.instance.api.getMediaAssets();
    return TemplateProjectInstantiation(
      projectInfo: projectInfo,
      assets: assetInfos
          .map(
            (asset) => MediaAssetModel(
              id: asset.id,
              filePath: asset.filePath,
              fileName: asset.fileName,
              mediaType: _mediaTypeFromString(asset.mediaType),
              durationMs: asset.durationMs,
              width: asset.width,
              height: asset.height,
              fileSizeBytes: asset.fileSizeBytes,
              codec: asset.codec,
              bitrate: asset.bitrate,
              detectedFps: asset.detectedFps,
              detectedColorMatrix: asset.detectedColorMatrix,
              detectedColorRange: asset.detectedColorRange,
              detectedRotationDegrees: asset.detectedRotationDegrees,
            ),
          )
          .toList(),
    );
  }

  // ─── Read ──────────────────────────────────────────────────────

  /// Load all projects from the database, converting DB rows to
  /// lightweight [ProjectModel] instances (without clips/assets loaded).
  Future<List<ProjectModel>> getAllProjects() async {
    final rows = await _db.getAllProjects();
    return rows.map(_dbRowToModel).toList();
  }

  /// Load a single project by ID, including its media assets.
  Future<ProjectModel?> getProject(String id) async {
    final row = await _db.getProject(id);
    if (row == null) return null;

    final assets = await _db.getAssetsForProject(id);
    final model = _dbRowToModel(row);

    // Attach media assets
    return model.copyWith(
      mediaAssets: assets.map(_assetDbRowToModel).toList(),
    );
  }

  // ─── Update ────────────────────────────────────────────────────

  /// Update a project's metadata in the database.
  Future<void> updateProject(ProjectModel project) async {
    await _db.upsertProject(
      ProjectEntriesCompanion(
        id: Value(project.id),
        name: Value(project.name),
        width: Value(project.width),
        height: Value(project.height),
        fps: Value(project.fps),
        durationMs: Value(project.durationMs),
        createdAt: Value(project.createdAt),
        updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
        thumbnailPath: Value(project.thumbnailPath),
      ),
    );
  }

  /// Save a project's full state via the Rust engine (.epp format).
  Future<void> saveProjectToEngine(ProjectModel project) async {
    if (!EngineService.instance.isInitialized) {
      throw StateError('The editing engine is not ready.');
    }
    try {
      final dir = await getApplicationDocumentsDirectory();
      final projectsDir = p.join(dir.path, AppConstants.projectsDir);
      await Directory(projectsDir).create(recursive: true);
      final eppPath = p.join(
        projectsDir,
        '${project.id}${AppConstants.projectFileExtension}',
      );

      final savedDuration = await EngineService.instance.api
          .saveProjectAndGetDuration(filePath: eppPath);

      // Publish metadata from the durable timeline snapshot. Preserve
      // the persisted cover path (previously wiped to null on every
      // save, forcing every home-screen cover to re-render through a
      // spinner on each cold start); freshness is gated by mtime in
      // ProjectCover, and the preview cache re-validates by hash.
      final existing = await _db.getProject(project.id);
      await _db.upsertProject(
        ProjectEntriesCompanion(
          id: Value(project.id),
          name: Value(project.name),
          width: Value(project.width),
          height: Value(project.height),
          fps: Value(project.fps),
          durationMs: Value(savedDuration ?? project.durationMs),
          createdAt: Value(project.createdAt),
          thumbnailPath:
              Value(existing?.thumbnailPath ?? project.thumbnailPath),
          eppFilePath: Value(eppPath),
          updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
        ),
      );
      _ref.read(projectPreviewServiceProvider).invalidate(project.id);
    } catch (e) {
      developer.log(
        'saveProjectToEngine failed: $e',
        name: 'ProjectRepository',
      );
      rethrow;
    }
  }

  /// Phase E.15: read the raw `.epp` bytes for a project from disk.
  ///
  /// Used by the snapshot system to copy the current project state into
  /// a versioned snapshot file. Returns `null` if the project has never
  /// been saved (no .epp file exists yet).
  Future<List<int>?> readProjectEppBytes(String projectId) async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final projectsDir = p.join(dir.path, AppConstants.projectsDir);
      final eppPath =
          p.join(projectsDir, '$projectId${AppConstants.projectFileExtension}');
      final file = File(eppPath);
      if (!file.existsSync()) return null;
      return await file.readAsBytes();
    } catch (e) {
      developer.log(
        'readProjectEppBytes failed: $e',
        name: 'ProjectRepository',
      );
      return null;
    }
  }

  /// Load a project's full timeline state from the Rust engine (.epp).
  Future<void> loadProjectFromEngine(String eppFilePath) async {
    if (!EngineService.instance.isInitialized) {
      throw StateError('The editing engine is not ready.');
    }
    try {
      await EngineService.instance.api.loadProject(filePath: eppFilePath);
    } catch (e) {
      developer.log(
        'loadProjectFromEngine failed: $e',
        name: 'ProjectRepository',
      );
      rethrow;
    }
  }

  // ─── Media Assets ──────────────────────────────────────────────

  /// Persist a media asset record to the database.
  Future<void> addMediaAsset(String projectId, MediaAssetModel asset) async {
    await _db.upsertMediaAsset(
      MediaAssetEntriesCompanion(
        id: Value(asset.id),
        projectId: Value(projectId),
        filePath: Value(asset.filePath),
        fileName: Value(asset.fileName),
        mediaType: Value(asset.mediaType.name),
        durationMs: Value(asset.durationMs),
        width: Value(asset.width),
        height: Value(asset.height),
        fileSizeBytes: Value(asset.fileSizeBytes),
        codec: Value(asset.codec),
        bitrate: Value(asset.bitrate),
        thumbnailPath: Value(asset.thumbnailPath),
        importedAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  /// Register an app-owned media file in the native project using its stable
  /// database ID, so saved clips can resolve it after reopening.
  Future<void> restoreMediaAssetInEngine(MediaAssetModel asset) async {
    await EngineService.instance.api.restoreMediaAsset(
      asset: bridge.MediaAssetInfo(
        id: asset.id,
        filePath: asset.filePath,
        fileName: asset.fileName,
        mediaType: asset.mediaType.name,
        durationMs: asset.durationMs,
        width: asset.width,
        height: asset.height,
        fileSizeBytes: asset.fileSizeBytes,
        codec: asset.codec,
        bitrate: asset.bitrate,
      ),
    );
  }

  // ─── Delete ────────────────────────────────────────────────────

  /// Delete a project and all its associated data.
  Future<void> deleteProject(String projectId) async {
    final docs = await getApplicationDocumentsDirectory();
    final projectsDir =
        p.normalize(p.join(docs.path, AppConstants.projectsDir));
    final eppPath = p.normalize(
      p.join(projectsDir, '$projectId${AppConstants.projectFileExtension}'),
    );
    if (!p.isWithin(projectsDir, eppPath)) {
      throw ArgumentError.value(projectId, 'projectId', 'Invalid project ID');
    }

    final eppFile = File(eppPath);
    if (await eppFile.exists()) {
      await eppFile.delete();
    }
    await ProjectSnapshots.deleteAllForProject(projectId);

    await _db.transaction(() async {
      await _db.deleteAssetsForProject(projectId);
      await _db.deleteProject(projectId);
    });
    await _ref.read(projectPreviewServiceProvider).removeProject(projectId);
  }

  // ─── Conversion helpers ────────────────────────────────────────

  ProjectModel _dbRowToModel(ProjectEntry row) {
    return ProjectModel(
      id: row.id,
      name: row.name,
      width: row.width,
      height: row.height,
      fps: row.fps,
      durationMs: row.durationMs,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      thumbnailPath: row.thumbnailPath,
      eppFilePath: row.eppFilePath,
    );
  }

  MediaAssetModel _assetDbRowToModel(MediaAssetEntry row) {
    return MediaAssetModel(
      id: row.id,
      filePath: row.filePath,
      fileName: row.fileName,
      mediaType: _mediaTypeFromString(row.mediaType),
      durationMs: row.durationMs,
      width: row.width,
      height: row.height,
      fileSizeBytes: row.fileSizeBytes,
      codec: row.codec,
      bitrate: row.bitrate,
      thumbnailPath: row.thumbnailPath,
    );
  }

  MediaType _mediaTypeFromString(String type) {
    switch (type.toLowerCase()) {
      case 'video':
        return MediaType.video;
      case 'audio':
        return MediaType.audio;
      case 'image':
        return MediaType.image;
      default:
        return MediaType.video;
    }
  }
}

/// Engine activation lives outside [ProjectRepository]'s interface so
/// editor test repositories do not need to depend on native project APIs.
extension ProjectRepositoryEngineActivation on ProjectRepository {
  /// The native clone preserves the edited timeline and assigns new asset IDs.
  /// Source files remain shared; database ownership is never reassigned.
  Future<ProjectModel> duplicateSavedProject(String projectId) async {
    final source = await getProject(projectId);
    if (source == null) throw StateError('The original project is missing.');
    final documents = await getApplicationDocumentsDirectory();
    final projects =
        p.normalize(p.join(documents.path, AppConstants.projectsDir));
    final input =
        p.normalize(source.eppFilePath ?? p.join(projects, '$projectId.epp'));
    if (!p.isWithin(projects, input) || !await File(input).exists()) {
      throw StateError('The original saved timeline is missing.');
    }
    final id = _uuid.v4();
    final output = p.join(projects, '$id.epp');
    final cloned = await _cloner(
      sourcePath: input,
      outputPath: output,
      projectId: id,
      name: '${source.name} (copy)',
    );
    try {
      final now = (cloned['created_at'] as num).toInt();
      final timeline = (cloned['timeline'] as Map).cast<String, dynamic>();
      final settings = (cloned['settings'] as Map).cast<String, dynamic>();
      await _db.transaction(() async {
        await _db.into(_db.projectEntries).insert(
              ProjectEntriesCompanion(
                id: Value(id),
                name: Value('${source.name} (copy)'),
                width: Value((settings['width'] as num).toInt()),
                height: Value((settings['height'] as num).toInt()),
                fps: Value((settings['fps'] as num).toDouble()),
                durationMs: Value((timeline['duration_ms'] as num).toInt()),
                createdAt: Value(now),
                updatedAt: Value(now),
                eppFilePath: Value(output),
              ),
            );
        for (final entry in cloned['media_assets'] as List) {
          final asset = (entry as Map).cast<String, dynamic>();
          await _db.into(_db.mediaAssetEntries).insert(
                MediaAssetEntriesCompanion(
                  id: Value(asset['id'] as String),
                  projectId: Value(id),
                  filePath: Value(asset['file_path'] as String),
                  fileName: Value(asset['file_name'] as String),
                  mediaType: Value(asset['media_type'] as String),
                  durationMs: Value((asset['duration_ms'] as num?)?.toInt()),
                  width: Value((asset['width'] as num?)?.toInt()),
                  height: Value((asset['height'] as num?)?.toInt()),
                  fileSizeBytes:
                      Value((asset['file_size_bytes'] as num).toInt()),
                  codec: Value(asset['codec'] as String?),
                  bitrate: Value((asset['bitrate'] as num?)?.toInt()),
                  importedAt: Value(now),
                ),
              );
        }
      });
    } catch (_) {
      // This UUID path was created exclusively by this clone operation.
      final copy = File(output);
      if (await copy.exists()) await copy.delete();
      rethrow;
    }
    return (await getProject(id))!;
  }

  /// Write OpenTimelineIO JSON for the saved project at [eppPath].
  /// Operates on the file only; the active editing project is untouched.
  Future<String> exportOtioFromEpp(String eppPath, String outputPath) =>
      _otioExporter(eppPath: eppPath, outputPath: outputPath);

  /// Export the saved project at [eppPath] with its media to a portable
  /// archive zip. Returns the output path and how many referenced media
  /// files were missing at export time (archive still written honestly).
  Future<({String path, int missingAssets})> exportArchiveFromEpp(
    String eppPath,
    String outputPath,
  ) async {
    final manifest = await _archiveExporter(
      eppPath: eppPath,
      outputPath: outputPath,
    );
    final missing = manifest['missing_asset_ids'] as List? ?? const [];
    return (path: outputPath, missingAssets: missing.length);
  }

  /// Restore a portable project archive into the library.
  ///
  /// The archived project ID is preserved when it is free (fresh
  /// device hand-off); when it already exists in the library the
  /// import is registered under a new project ID and the native
  /// restore remaps asset IDs to match, so nothing collides with the
  /// existing entry. Registration happens only after the native
  /// restore succeeds; on any failure the restored files are removed
  /// and no library row remains.
  Future<({ProjectModel project, int missingAssets, int restoredAssets})>
      importProjectArchive(String archivePath) async {
    final manifest = await _archiveInspector(archivePath: archivePath);
    final manifestProject =
        (manifest['project'] as Map).cast<String, dynamic>();
    final originalId = manifestProject['id'] as String;

    final documents = await getApplicationDocumentsDirectory();
    final projects =
        p.normalize(p.join(documents.path, AppConstants.projectsDir));
    await Directory(projects).create(recursive: true);
    final existing = await _db.getProject(originalId);
    final existingFile = File(p.join(
      projects,
      '$originalId${AppConstants.projectFileExtension}',
    ));
    final projectId = (existing == null && !await existingFile.exists())
        ? originalId
        : _uuid.v4();

    final result = await _archiveImporter(
      archivePath: archivePath,
      destinationDir: projects,
      projectId: projectId,
    );
    final eppPath = result['epp_path'] as String;
    final projectJson = (result['project'] as Map).cast<String, dynamic>();
    final settings = (projectJson['settings'] as Map).cast<String, dynamic>();
    final timeline = (projectJson['timeline'] as Map).cast<String, dynamic>();
    final now = DateTime.now().millisecondsSinceEpoch;

    try {
      await _db.transaction(() async {
        await _db.into(_db.projectEntries).insert(
              ProjectEntriesCompanion(
                id: Value(projectId),
                name: Value(projectJson['name'] as String),
                width: Value((settings['width'] as num).toInt()),
                height: Value((settings['height'] as num).toInt()),
                fps: Value((settings['fps'] as num).toDouble()),
                durationMs: Value((timeline['duration_ms'] as num).toInt()),
                createdAt: Value(now),
                updatedAt: Value(now),
                eppFilePath: Value(eppPath),
              ),
            );
        for (final entry in projectJson['media_assets'] as List) {
          final asset = (entry as Map).cast<String, dynamic>();
          await _db.into(_db.mediaAssetEntries).insert(
                MediaAssetEntriesCompanion(
                  id: Value(asset['id'] as String),
                  projectId: Value(projectId),
                  filePath: Value(asset['file_path'] as String),
                  fileName: Value(asset['file_name'] as String),
                  mediaType: Value(asset['media_type'] as String),
                  durationMs: Value((asset['duration_ms'] as num?)?.toInt()),
                  width: Value((asset['width'] as num?)?.toInt()),
                  height: Value((asset['height'] as num?)?.toInt()),
                  fileSizeBytes:
                      Value((asset['file_size_bytes'] as num).toInt()),
                  codec: Value(asset['codec'] as String?),
                  bitrate: Value((asset['bitrate'] as num?)?.toInt()),
                  importedAt: Value(now),
                ),
              );
        }
      });
    } catch (_) {
      // Registration failed after a successful native restore: remove
      // the restored files so no orphan project/media remains.
      try {
        final file = File(eppPath);
        if (await file.exists()) await file.delete();
      } catch (_) {
        // Best effort; the original registration error matters more.
      }
      try {
        final dir = Directory(p.join(projects, projectId));
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {
        // Best effort; the original registration error matters more.
      }
      rethrow;
    }

    final restored = (await getProject(projectId))!;
    final missing =
        (result['missing_asset_ids'] as List? ?? const []).length;
    final restoredCount =
        (result['restored_asset_ids'] as List? ?? const []).length;
    return (
      project: restored,
      missingAssets: missing,
      restoredAssets: restoredCount,
    );
  }

  /// Make a persisted project the engine's active project before editing.
  /// Projects that have not been saved yet start as an empty native project.
  Future<void> activateProjectInEngine(ProjectModel project) async {
    final service = EngineService.instance;
    if (!service.isInitialized) {
      throw StateError('The editing engine is not ready.');
    }

    final documentsDirectory = await getApplicationDocumentsDirectory();
    final projectsDirectory = p.normalize(
      p.join(documentsDirectory.path, AppConstants.projectsDir),
    );
    final defaultPath = p.join(
      projectsDirectory,
      '${project.id}${AppConstants.projectFileExtension}',
    );
    final eppPath = project.eppFilePath == null
        ? defaultPath
        : p.normalize(project.eppFilePath!);

    if (!p.isWithin(projectsDirectory, eppPath)) {
      throw StateError('The saved project file path is invalid.');
    }

    final eppFile = File(eppPath);
    if (await eppFile.exists()) {
      await service.api.loadProject(filePath: eppPath);
    } else {
      if (project.eppFilePath != null ||
          project.durationMs > 0 ||
          project.tracks.any((track) => track.clips.isNotEmpty) ||
          project.mediaAssets.isNotEmpty) {
        throw StateError(
          'The saved project file is missing. The timeline has not been replaced.',
        );
      }
      await Directory(projectsDirectory).create(recursive: true);
      await service.api.createProject(
        name: project.name,
        settings: bridge.BridgeProjectSettings(
          width: project.width,
          height: project.height,
          fps: project.fps,
        ),
      );
    }

    for (final asset in project.mediaAssets) {
      try {
        await restoreMediaAssetInEngine(asset);
      } catch (error, stackTrace) {
        developer.log(
          'Could not restore media asset ${asset.id}',
          name: 'ProjectRepository',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }
}

/// Provider for the [ProjectRepository].
final projectRepositoryProvider = Provider<ProjectRepository>((ref) {
  final db = ref.watch(databaseProvider);
  return ProjectRepository(db, ref);
});
