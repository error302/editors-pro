import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/services/engine_service.dart';
import '../../../core/services/storage_service.dart';
import 'photo_project_repository.dart';
import 'photo_recipe.dart';

final photoProjectsProvider = Provider((ref) => PhotoProjectRepository());
final photoRendererProvider = Provider((ref) => PhotoRenderService());

enum PhotoExportFormat {
  jpeg('JPEG', 'jpg', 'image/jpeg'),
  png('PNG', 'png', 'image/png'),

  /// 16-bit-per-channel PNG from the same float pipeline (native
  /// serde name `png16`); the file extension stays `png`.
  png16('PNG 16-bit', 'png', 'image/png');

  const PhotoExportFormat(this.label, this.extension, this.mime);
  final String label;
  final String extension;
  final String mime;
}

class PhotoRenderService {
  Future<PhotoProbeResult> probe(String source) async {
    final info = await EngineService.instance.api.probePhotoInfo(source);
    return PhotoProbeResult(
      width: info.width,
      height: info.height,
      isRawPreview: info.isRawPreview,
      rawFormat: info.rawFormat,
    );
  }

  Future<Uint8List> preview(PhotoProject project, PhotoRecipe recipe) =>
      _render(
        project,
        recipe,
        PhotoExportFormat.png,
        previewSize: 960,
        publish: (file, _, __) => file.readAsBytes(),
      );

  /// Small JPEG for library tiles and preset previews. JPEG keeps the
  /// cache files small; [size] is the long-edge cap (the engine clamps
  /// preview renders to 32..2048 pixels).
  Future<Uint8List> thumbnail(
    PhotoProject project,
    PhotoRecipe recipe, {
    int size = 512,
  }) =>
      _render(
        project,
        recipe,
        PhotoExportFormat.jpeg,
        previewSize: size.clamp(32, 2048),
        publish: (file, _, __) => file.readAsBytes(),
      );

  Future<(int, int)> export(
    PhotoProject project,
    PhotoRecipe recipe,
    PhotoExportFormat format,
  ) =>
      _render(
        project,
        recipe,
        format,
        publish: (file, width, height) async {
          final uri = await StorageService.saveToMediaStore(
            filePath: file.path,
            displayName: p.basename(file.path),
            mimeType: format.mime,
          );
          if (uri == null)
            throw const FileSystemException(
                'Could not save the image to Gallery.');
          return (width, height);
        },
      );

  Future<T> _render<T>(
    PhotoProject project,
    PhotoRecipe recipe,
    PhotoExportFormat format, {
    required Future<T> Function(File, int, int) publish,
    int? previewSize,
  }) async {
    final temp =
        await (await getTemporaryDirectory()).createTemp('photo-render-');
    try {
      final safeName = project.name.replaceAll(RegExp(r'[^\w -]'), '').trim();
      final base = safeName.isEmpty ? 'Photo' : safeName;
      final name = '${base.length > 48 ? base.substring(0, 48) : base}'
          '-${DateTime.now().millisecondsSinceEpoch}.${format.extension}';
      final output = File(p.join(temp.path, name));
      final (width, height) = await EngineService.instance.api.renderPhoto(
        source: project.sourcePath,
        destination: output.path,
        recipe: recipe.toJson(),
        format: format.name,
        previewSize: previewSize,
      );
      return await publish(output, width, height);
    } finally {
      await temp.delete(recursive: true);
    }
  }
}
