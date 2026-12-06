import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import 'export_staging_recovery.dart';

final _exportFileName = RegExp(r'^export_[0-9]+\.(mp4|mov)$');

/// Settings from the last attempted export of a saved project.
class InterruptedExport {
  const InterruptedExport({
    required this.projectId,
    required this.outputName,
    required this.preset,
    required this.codec,
    required this.format,
    required this.fps,
  });

  final String projectId;
  final String outputName;
  final String preset;
  final String codec;
  final String format;
  final double fps;
}

class ExportJobJournal {
  ExportJobJournal({
    this.exportsDirectory = defaultExportsDirectory,
    int? processId,
  }) : _processId = processId ?? pid;

  final Future<Directory> Function() exportsDirectory;
  final int _processId;
  Future<void> _writes = Future<void>.value();

  File _journal(Directory directory) =>
      File(path.join(directory.path, '.pending-video-export.json'));

  Future<void> record(InterruptedExport job) => _serialize(() async {
        final directory = await exportsDirectory();
        final journal = _journal(directory);
        // Write beside the journal so publication is a same-filesystem rename.
        final temporary = File('${journal.path}.tmp');
        await temporary.writeAsString(
          jsonEncode({
            'version': 1,
            'owner': _processId,
            'project': job.projectId,
            'output': job.outputName,
            'preset': job.preset,
            'codec': job.codec,
            'format': job.format,
            'fps': job.fps,
          }),
          flush: true,
        );
        await temporary.rename(journal.path);
      });

  Future<void> clear(String outputName) => _serialize(() async {
        final journal = _journal(await exportsDirectory());
        if ((await _read(journal))?['output'] == outputName) {
          await journal.delete();
        }
      });

  Future<InterruptedExport?> readInterrupted() async {
    final directory = await exportsDirectory();
    final data = await _read(_journal(directory));
    if (data == null || data['version'] != 1) return null;

    final owner = data['owner'];
    final projectId = data['project'];
    final output = data['output'];
    final preset = data['preset'];
    final codec = data['codec'];
    final format = data['format'];
    final fps = data['fps'];
    if (owner is! int ||
        owner <= 0 ||
        owner == _processId ||
        projectId is! String ||
        projectId.isEmpty ||
        output is! String ||
        !_exportFileName.hasMatch(output) ||
        preset is! String ||
        codec is! String ||
        !const {'H.264', 'H.265'}.contains(codec) ||
        format is! String ||
        !const {'MP4', 'MOV'}.contains(format) ||
        !output.endsWith('.${format.toLowerCase()}') ||
        fps is! num ||
        !fps.isFinite ||
        fps < 1 ||
        fps > 240 ||
        fps != fps.round()) {
      return null;
    }

    // The encoder publishes this path only after the muxer has finished.
    if (await FileSystemEntity.type(
          path.join(directory.path, output),
          followLinks: false,
        ) ==
        FileSystemEntityType.file) {
      return null;
    }

    return InterruptedExport(
      projectId: projectId,
      outputName: output,
      preset: preset,
      codec: codec,
      format: format,
      fps: fps.toDouble(),
    );
  }

  Future<Map<String, dynamic>?> _read(File journal) async {
    // Incomplete or corrupt local recovery metadata must not block editing.
    try {
      if (!await journal.exists() || await journal.length() > 4096) return null;
      final data = jsonDecode(await journal.readAsString());
      return data is Map<String, dynamic> ? data : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> _serialize(Future<void> Function() write) {
    final operation = _writes.then((_) => write());
    _writes = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }
}
