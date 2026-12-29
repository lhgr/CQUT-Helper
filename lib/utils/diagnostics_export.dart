import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'diagnostic_report.dart';
import 'diagnostics_storage.dart';
import 'document_file_service.dart';

class DiagnosticDevice {
  const DiagnosticDevice({
    required this.version,
    required this.operatingSystem,
    required this.operatingSystemVersion,
    required this.model,
    required this.timeZone,
    required this.utcOffsetMinutes,
  });

  final String version, operatingSystem, operatingSystemVersion, timeZone;
  final String? model;
  final int utcOffsetMinutes;

  static Future<DiagnosticDevice> read(String version, DateTime now) async {
    String? model;
    if (Platform.isAndroid || Platform.isIOS) {
      model = await AndroidDiagnosticStorage.channel.invokeMethod<String>(
        'deviceModel',
      );
    }
    final local = now.toLocal();
    return DiagnosticDevice(
      version: version,
      operatingSystem: Platform.operatingSystem,
      operatingSystemVersion: Platform.operatingSystemVersion,
      model: model,
      timeZone: local.timeZoneName,
      utcOffsetMinutes: local.timeZoneOffset.inMinutes,
    );
  }

  Map<String, Object?> toJson() => {
    'version': version,
    'operatingSystem': operatingSystem,
    'operatingSystemVersion': operatingSystemVersion,
    'model': model,
    'timeZone': timeZone,
    'utcOffsetMinutes': utcOffsetMinutes,
  };
}

class DiagnosticExport {
  DiagnosticExport(this.directory);

  final Directory directory;
  static const _workPrefix = 'export-';
  static const _mimeType = 'application/zip';

  static Future<DiagnosticExport> temporary() async {
    final root = await getTemporaryDirectory();
    return DiagnosticExport(
      Directory(p.join(root.path, 'cqut-diagnostic-exports')),
    );
  }

  Future<File> create(
    DiagnosticStorage storage, {
    required DiagnosticDevice device,
    required DateTime now,
  }) async {
    await directory.create(recursive: true);
    final work = await directory.createTemp(_workPrefix);
    final suffix = p.basename(work.path).substring(_workPrefix.length);
    final archive = File(
      p.join(
        work.path,
        'cqut_diagnostic_${now.millisecondsSinceEpoch}_$suffix.zip',
      ),
    );
    try {
      final snapshot = await storage.snapshotFiles();
      try {
        final request = (
          files: snapshot.files,
          work: work,
          archive: archive,
          device: device.toJson(),
          now: now,
        );
        await Isolate.run(() => _writeArchive(request));
      } finally {
        await snapshot.release();
      }
      return archive;
    } catch (_) {
      await _remove(work);
      rethrow;
    }
  }

  /// The platform copies the selected file before resolving the export action.
  /// Both a completed action and a cancellation release the temporary archive.
  static Future<String?> deliver(File archive) async {
    try {
      if (Platform.isAndroid) {
        final destination = await AndroidDiagnosticStorage.channel
            .invokeMethod<String>('publishExport', {'path': archive.path});
        if (destination == null || destination.isEmpty) {
          throw const FileSystemException('Diagnostic export failed');
        }
        return destination;
      }
      if (Platform.isIOS) {
        return await DocumentFileService.exportFile(
          path: archive.path,
          mimeType: _mimeType,
        );
      }
      final root =
          await getDownloadsDirectory() ??
          await getApplicationDocumentsDirectory();
      final destination = Directory(p.join(root.path, 'CQUT-Helper', 'log'));
      await destination.create(recursive: true);
      final published = await archive.copy(
        p.join(destination.path, p.basename(archive.path)),
      );
      return published.path;
    } finally {
      try {
        await archive.delete();
        await archive.parent.delete();
      } on FileSystemException {
        // Startup cleanup picks up any temporary export left on disk.
      }
    }
  }

  /// Called on foreground startup, before any export is offered.
  Future<void> cleanUp() async {
    if (!await directory.exists()) return;
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is Directory &&
          p.basename(entry.path).startsWith(_workPrefix)) {
        await _remove(entry);
      }
    }
  }
}

typedef _ArchiveRequest = ({
  List<File> files,
  Directory work,
  File archive,
  Map<String, Object?> device,
  DateTime now,
});

Future<void> _writeArchive(_ArchiveRequest request) async {
  final report = File(p.join(request.work.path, 'report.txt'));
  final compressedReport = File(p.join(request.work.path, 'report.deflate'));
  try {
    final coverage = writeDiagnosticReport(request.files, report);
    var crc = 0;
    final reportBytes = report.openRead().map((bytes) {
      crc = getCrc32(bytes, crc);
      return bytes;
    });
    await ZLibCodec(raw: true).encoder
        .bind(reportBytes)
        .pipe(compressedReport.openWrite());
    final device = {
      ...request.device,
      'exportedAt': request.now.toUtc().toIso8601String(),
      'coverage': coverage.toJson(),
    };
    final encoder = ZipFileEncoder();
    encoder.create(request.archive.path);
    try {
      // Pass already-compressed bytes to archive so it can stream a report of
      // any size. The original JSONL segments can be compressed one at a time.
      final source = InputFileStream(compressedReport.path);
      try {
        final entry = ArchiveFile.file(
          'report.txt',
          report.lengthSync(),
          _DeflatedReport(source),
        )..crc32 = crc;
        encoder.addArchiveFile(entry);
      } finally {
        source.closeSync();
      }
      encoder.addArchiveFile(
        ArchiveFile.string(
          'device.json',
          '${const JsonEncoder.withIndent('  ').convert(device)}\n',
        ),
      );
      for (final file in request.files) {
        final source = InputFileStream(file.path);
        try {
          encoder.addArchiveFile(
            ArchiveFile.stream('logs/${p.basename(file.path)}', source),
          );
        } finally {
          source.closeSync();
        }
      }
    } finally {
      encoder.closeSync();
    }
  } finally {
    if (report.existsSync()) report.deleteSync();
    if (compressedReport.existsSync()) compressedReport.deleteSync();
  }
}

class _DeflatedReport extends FileContentStream {
  _DeflatedReport(super.stream);

  @override
  bool get isCompressed => true;
}

Future<void> _remove(Directory directory) async {
  try {
    if (await directory.exists()) await directory.delete(recursive: true);
  } on FileSystemException {
    // The next startup retries cleanup of temporary export directories.
  }
}
