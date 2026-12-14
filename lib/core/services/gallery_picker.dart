import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;

import 'storage_service.dart';

/// Keep cancellation distinct from a missing or failed system gallery.
Future<List<XFile>> pickGallery({
  bool photosOnly = false,
  bool multiple = true,
  int limit = 20,
  Future<List<XFile>> Function()? gallery,
  Future<List<XFile>> Function()? documents,
}) async {
  Future<List<XFile>> openGallery() async {
    final picker = ImagePicker();
    if (multiple && !photosOnly) return picker.pickMultipleMedia(limit: limit);
    final file = photosOnly
        ? await picker.pickImage(source: ImageSource.gallery)
        : await picker.pickMedia();
    return [if (file != null) file];
  }

  Future<List<XFile>> openDocuments() async {
    final selection = await FilePicker.platform.pickFiles(
      type: photosOnly ? FileType.image : FileType.media,
      allowMultiple: multiple && !photosOnly,
    );
    if (selection == null) return [];
    return selection.files.take(20).map((file) {
      final path = file.path ?? file.identifier;
      if (path == null || path.isEmpty) {
        throw StateError('The gallery did not provide a readable file.');
      }
      return XFile(path, name: file.name);
    }).toList();
  }

  Future<List<XFile>> choose() async {
    try {
      return await (gallery ?? openGallery)();
    } on PlatformException catch (error) {
      if (error.code == 'already_active') rethrow;
    } on MissingPluginException {
      // The system file chooser may still be available.
    } on UnsupportedError {
      // Some platforms only implement document selection.
    }
    return (documents ?? openDocuments)();
  }

  final selected = await choose();
  if (!Platform.isAndroid) return selected;
  final files = <XFile>[];
  for (final item in selected) {
    try {
      var path = item.path;
      if (path.startsWith('content://')) {
        path = await StorageService.copyContentUriToTempFile(path) ?? '';
      }
      if (path.isEmpty)
        throw const FileSystemException('Cannot read gallery selection.');
      if (const {'.heic', '.heif', '.avif'}
          .contains(p.extension(path).toLowerCase())) {
        path = await StorageService.decodeGalleryPhoto(path);
      }
      files.add(path == item.path ? item : XFile(path));
    } on Exception {
      if (selected.length == 1) rethrow;
      // Keep the failed item in order for the editor's per-file error report.
      files.add(item);
    }
  }
  return files;
}

/// Whether the system camera can be launched from this platform.
///
/// True on Android and iOS only. Desktop and web have no system camera
/// surface, so [captureMedia] returns null there and callers should fall
/// back to [pickGallery].
bool get mediaCaptureSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Captures a photo (default) or video with the system camera.
///
/// Returns the captured [XFile], or null when the user cancels the camera or
/// when the platform has no system camera ([mediaCaptureSupported]) so
/// callers can fall back to [pickGallery].
///
/// Throws a [PlatformException] with a readable message when the camera
/// fails (permission denied, no camera app, plugin missing). Callers that
/// launch it should catch it and report the message.
///
/// The [camera] callback is injectable for tests, mirroring the gallery and
/// documents injection of [pickGallery]: it receives `video` and defaults to
/// `ImagePicker`'s camera source on supported platforms.
Future<XFile?> captureMedia({
  bool video = false,
  Future<XFile?> Function(bool video)? camera,
}) async {
  if (!mediaCaptureSupported) return null;
  try {
    return await (camera ?? _openCamera)(video);
  } on PlatformException catch (error) {
    throw PlatformException(
      code: error.code,
      message: error.message == null || error.message!.isEmpty
          ? 'The camera could not be opened.'
          : 'The camera could not be opened: ${error.message}',
      details: error.details,
    );
  } on MissingPluginException {
    throw PlatformException(
      code: 'camera_unavailable',
      message: 'The camera is not available on this device.',
    );
  }
}

Future<XFile?> _openCamera(bool video) {
  final picker = ImagePicker();
  return video
      ? picker.pickVideo(source: ImageSource.camera)
      : picker.pickImage(source: ImageSource.camera);
}
