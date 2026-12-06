import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

final _stageName =
    RegExp(r'^\.editors-pro-export-([1-9][0-9]*)-[A-Za-z0-9]{8}$');
final _outputName = RegExp(r'^export_[0-9]+\.(mp4|mov|avi|gif|webm)$');

Future<Directory> defaultExportsDirectory() async {
  final documents = await getApplicationDocumentsDirectory();
  return Directory(path.join(documents.path, 'exports'));
}

/// Removes one named output from the app's private export directory.
Future<bool> removeLocalExportCopy(Directory exports, String outputPath) async {
  final output = path.normalize(path.absolute(outputPath));
  final directory = path.normalize(path.absolute(exports.path));
  if (!path.equals(path.dirname(output), directory) ||
      !_outputName.hasMatch(path.basename(output)) ||
      await FileSystemEntity.type(directory, followLinks: false) !=
          FileSystemEntityType.directory) {
    return false;
  }
  final file = File(output);
  switch (await FileSystemEntity.type(output, followLinks: false)) {
    case FileSystemEntityType.notFound:
      return true;
    case FileSystemEntityType.file:
      final parent = await Directory(directory).resolveSymbolicLinks();
      final resolved = await file.resolveSymbolicLinks();
      if (!path.equals(path.dirname(resolved), parent)) return false;
      await file.delete();
      return true;
    default:
      return false;
  }
}

/// Android runs the editor and its foreground service in one app process.
/// Recovery can run alongside startup because it keeps this process's stages.
Future<void> recoverInterruptedDefaultExports() async {
  if (!Platform.isAndroid) return;

  try {
    final removed = await removeAbandonedExportStages(
      await defaultExportsDirectory(),
      currentProcessId: pid,
    );
    if (removed > 0) debugPrint('Removed $removed abandoned export stages.');
  } catch (error) {
    developer.log(
      'Unable to scan for interrupted exports (${error.runtimeType}).',
      name: 'ExportStagingRecovery',
    );
  }
}

/// Remove stages created by earlier processes in the app's default directory.
Future<int> removeAbandonedExportStages(
  Directory exports, {
  required int currentProcessId,
}) async {
  if (await FileSystemEntity.type(exports.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return 0;
  }

  var removed = 0;
  await for (final entry in exports.list(followLinks: false)) {
    final owner = _stageName.firstMatch(path.basename(entry.path));
    if (entry is! Directory ||
        owner == null ||
        owner[1] == '$currentProcessId') {
      continue;
    }

    try {
      final contents = await entry.list(followLinks: false).take(2).toList();
      if (contents.isNotEmpty) {
        if (contents.length != 1) continue;
        final output = contents.single;
        if (output is! File ||
            !_outputName.hasMatch(path.basename(output.path))) {
          continue;
        }
        await output.delete();
      }
      // Non-recursive deletion preserves anything unexpected in the directory.
      await entry.delete();
      removed++;
    } on FileSystemException {
      developer.log(
        'Unable to remove an interrupted export stage.',
        name: 'ExportStagingRecovery',
      );
    }
  }
  return removed;
}
