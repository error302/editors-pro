import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/services/storage_service.dart';

class MediaLibraryService {
  MediaLibraryService({Directory? storageDirectory})
      : _storageDirectory = storageDirectory;
  static const _supportedExtensions = {
    '.mp4',
    '.mov',
    '.mkv',
    '.webm',
    '.avi',
    '.m4v',
    '.wmv',
    '.flv',
    '.3gp',
    '.mpg',
    '.mpeg',
    '.ts',
    '.mp3',
    '.wav',
    '.aac',
    '.m4a',
    '.ogg',
    '.flac',
    '.opus',
    '.wma',
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.bmp',
    '.gif',
    // Camera RAW stills (PhotoLab imports; the engine edits the embedded
    // JPEG preview and flags it via the probe's RAW honesty fields).
    '.cr3',
    '.cr2',
    '.nef',
    '.arw',
    '.dng',
    '.raf',
    '.orf',
    '.rw2',
    '.pef',
    '.srw',
  };

  final Directory? _storageDirectory;

  Future<Directory> _mediaDirectory() async {
    var storageDirectory = _storageDirectory;
    if (storageDirectory == null && Platform.isAndroid) {
      storageDirectory = await getExternalStorageDirectory();
    }
    storageDirectory ??= await getApplicationSupportDirectory();
    final mediaDirectory =
        Directory(p.join(storageDirectory.path, AppConstants.mediaDir));
    await mediaDirectory.create(recursive: true);
    return mediaDirectory;
  }

  static String _safeFileName(String name) =>
      name.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  Future<File> _writeJpeg(String fileName, List<int> jpegBytes) async {
    if (jpegBytes.isEmpty) {
      throw ArgumentError('A thumbnail needs JPEG bytes.');
    }
    final mediaDirectory = await _mediaDirectory();
    final thumbnailDirectory =
        Directory(p.join(mediaDirectory.path, 'thumbnails'));
    await thumbnailDirectory.create(recursive: true);
    final destination = File(p.join(thumbnailDirectory.path, fileName));
    final partial = File('${destination.path}.partial');
    try {
      await partial.writeAsBytes(jpegBytes, flush: true);
      if (await partial.length() == 0) {
        throw FileSystemException('The decoded thumbnail is empty.', fileName);
      }
      return await partial.rename(destination.path);
    } catch (_) {
      if (await partial.exists()) await partial.delete();
      rethrow;
    }
  }

  /// Persist a real decoded JPEG thumbnail with an atomic rename. The source
  /// media remains untouched and a zero-byte render is never published.
  Future<File> writeThumbnail({
    required String assetId,
    required List<int> jpegBytes,
  }) async {
    if (assetId.isEmpty) {
      throw ArgumentError('A thumbnail needs an asset ID.');
    }
    return _writeJpeg('${_safeFileName(assetId)}.jpg', jpegBytes);
  }

  /// Persist one filmstrip tile (`<asset>_tile<index>.jpg`) decoded at a real
  /// timestamp inside the clip.
  Future<File> writeFilmstripTile({
    required String assetId,
    required int index,
    required List<int> jpegBytes,
  }) {
    if (assetId.isEmpty || index < 0) {
      throw ArgumentError('A filmstrip tile needs an asset ID and index.');
    }
    return _writeJpeg('${_safeFileName(assetId)}_tile$index.jpg', jpegBytes);
  }

  /// Bounded-content fingerprint for duplicate detection: SHA-256 over the
  /// first, middle and last 256 KiB. Identical files always match; different
  /// files that merely share a size do not collide in practice.
  static Future<String> sampledFingerprint(String path) async {
    final file = File(path);
    final length = await file.length();
    if (length == 0) return sha256.convert(const []).toString();
    const chunk = 256 * 1024;
    final starts = <int>{
      0,
      (length ~/ 2 - chunk ~/ 2).clamp(0, length),
      (length - chunk).clamp(0, length),
    };
    final buffer = <int>[];
    final raf = await file.open();
    try {
      for (final start in starts) {
        await raf.setPosition(start);
        buffer.addAll(await raf.read(chunk));
      }
    } finally {
      await raf.close();
    }
    return sha256.convert(buffer).toString();
  }

  Future<File> copyIntoLibrary({
    required String sourcePath,
    required String fileName,
    Stream<List<int>>? readStream,
  }) async {
    final extension = p.extension(fileName).toLowerCase();
    if (!_supportedExtensions.contains(extension)) {
      throw const FormatException(
        'The selected media format is not supported.',
      );
    }

    var input = readStream;
    if (input == null) {
      var localPath = sourcePath;
      final uri = Uri.tryParse(sourcePath);
      if (uri?.scheme == 'content') {
        localPath =
            await StorageService.copyContentUriToTempFile(sourcePath) ?? '';
      } else if (uri?.scheme == 'file') {
        localPath = uri!.toFilePath();
      }
      final source = File(localPath);
      if (localPath.isEmpty || !await source.exists()) {
        throw FileSystemException(
            'The selected file is no longer available.', sourcePath);
      }
      if (await source.length() == 0) {
        throw FileSystemException('The selected file is empty.', sourcePath);
      }
      input = source.openRead();
    }

    final mediaDirectory = await _mediaDirectory();
    final destination = File(
      p.join(mediaDirectory.path, '${const Uuid().v4()}$extension'),
    );
    final partial = File('${destination.path}.partial');
    try {
      final sink = partial.openWrite();
      try {
        await sink.addStream(input);
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (await partial.length() == 0) {
        throw FileSystemException('The selected file is empty.', sourcePath);
      }
      return await partial.rename(destination.path);
    } catch (_) {
      if (await partial.exists()) await partial.delete();
      if (await destination.exists()) {
        await destination.delete();
      }
      rethrow;
    }
  }
}
