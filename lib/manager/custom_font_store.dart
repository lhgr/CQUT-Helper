import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CustomFont {
  final String digest;
  final String name;

  const CustomFont(this.digest, this.name);

  String get family => 'CqutCustom_$digest';
}

/// Keeps each font's bytes and display name together through import and restart.
class CustomFontStore {
  static const _selectionKey = 'appearance_custom_font';
  static final _digestPattern = RegExp(r'^[a-f0-9]{64}$');

  final _loadedFamilies = <String>{};
  final Directory? _supportDirectory;

  CustomFontStore() : _supportDirectory = null;
  CustomFontStore.inDirectory(this._supportDirectory);

  Future<CustomFont?> restore(SharedPreferences prefs) async {
    final selection = prefs.get(_selectionKey);
    if (selection == null) return null;

    try {
      final font = switch (selection is String ? jsonDecode(selection) : null) {
        [String digest, String name]
            when _digestPattern.hasMatch(digest) && name.isNotEmpty =>
          CustomFont(digest, name),
        _ => throw const FormatException('字体设置无效'),
      };
      final directory = await _fontDirectory();
      final file = _fontFile(directory, font.digest);
      if (!await file.exists()) throw const FormatException('字体文件已丢失');
      final bytes = await file.readAsBytes();
      if (sha256.convert(bytes).toString() != font.digest) {
        throw const FormatException('字体文件已损坏');
      }
      await _load(font, bytes);
      await _clean(directory, keeping: font.digest);
      return font;
    } on FormatException {
      try {
        await reset(prefs);
      } catch (_) {
        // A failed repair should still let the app start with its default font.
      }
      return null;
    } on Exception {
      return null;
    }
  }

  Future<CustomFont> install(
    SharedPreferences prefs, {
    required String fileName,
    required Uint8List bytes,
  }) async {
    final name = p.windows.basename(p.posix.basename(fileName)).trim();
    final extension = p.extension(name).toLowerCase();
    if (extension != '.ttf' && extension != '.otf') {
      throw const FormatException('请选择 TTF 或 OTF 字体文件');
    }

    final font = CustomFont(sha256.convert(bytes).toString(), name);
    await _load(font, bytes);
    final directory = await _fontDirectory();
    await directory.create(recursive: true);
    final file = _fontFile(directory, font.digest);
    if (!await file.exists() ||
        sha256.convert(await file.readAsBytes()).toString() != font.digest) {
      final stagedFile = File('${file.path}.tmp');
      await stagedFile.writeAsBytes(bytes, flush: true);
      await stagedFile.rename(file.path);
    }

    // Publish the selection only after the new font is available on disk.
    await _persist(prefs, jsonEncode([font.digest, font.name]));
    await _clean(directory, keeping: font.digest);
    return font;
  }

  Future<void> reset(SharedPreferences prefs) async {
    await _persist(prefs, null);
    try {
      await _clean(await _fontDirectory());
    } on Exception {
      // The default font is active once the saved selection has been removed.
    }
  }

  Future<Directory> _fontDirectory() async => Directory(
    p.join(
      (_supportDirectory ?? await getApplicationSupportDirectory()).path,
      'custom_fonts',
    ),
  );

  File _fontFile(Directory directory, String digest) =>
      File(p.join(directory.path, digest));

  Future<void> _persist(SharedPreferences prefs, String? selection) async {
    try {
      final saved = selection == null
          ? await prefs.remove(_selectionKey)
          : await prefs.setString(_selectionKey, selection);
      if (!saved) throw const FileSystemException('无法保存字体设置');
    } catch (_) {
      // Legacy SharedPreferences changes its in-memory cache before writing.
      await prefs.reload();
      rethrow;
    }
  }

  Future<void> _clean(Directory directory, {String? keeping}) async {
    try {
      if (!await directory.exists()) return;
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final digest = p.basenameWithoutExtension(name);
        if (_digestPattern.hasMatch(digest) &&
            (name == '$digest.tmp' || (name == digest && digest != keeping))) {
          await entity.delete();
        }
      }
    } on FileSystemException {
      // An obsolete copy can be cleaned up on the next font operation.
    }
  }

  Future<void> _load(CustomFont font, Uint8List bytes) async {
    if (_loadedFamilies.contains(font.family)) return;
    final data = ByteData.sublistView(bytes);
    _validateOpenType(data);
    final loader = FontLoader(font.family)..addFont(Future.value(data));
    await loader.load();
    _loadedFamilies.add(font.family);
  }

  // Flutter's font loader gives no success value when the native decoder
  // rejects a font. Check the SFNT directory and its required tables first.
  void _validateOpenType(ByteData data) {
    const invalid = FormatException('字体文件已损坏或格式不受支持');
    if (data.lengthInBytes < 12) throw invalid;
    final signature = data.getUint32(0);
    const trueType = 0x00010000;
    const appleTrueType = 0x74727565; // true
    const openType = 0x4f54544f; // OTTO
    if (signature != trueType &&
        signature != appleTrueType &&
        signature != openType) {
      throw invalid;
    }

    final tableCount = data.getUint16(4);
    final directoryEnd = 12 + tableCount * 16;
    if (directoryEnd > data.lengthInBytes) throw invalid;
    final tables = <String, ({int offset, int length})>{};
    for (var entry = 12; entry < directoryEnd; entry += 16) {
      final tag = String.fromCharCodes(
        data.buffer.asUint8List(data.offsetInBytes + entry, 4),
      );
      final offset = data.getUint32(entry + 8);
      final length = data.getUint32(entry + 12);
      if (offset < directoryEnd ||
          offset + length > data.lengthInBytes ||
          tables.containsKey(tag) ||
          _tableChecksum(data, offset, length, isHead: tag == 'head') !=
              data.getUint32(entry + 4)) {
        throw invalid;
      }
      tables[tag] = (offset: offset, length: length);
    }

    final head = tables['head'];
    final maxp = tables['maxp'];
    final cmap = tables['cmap'];
    if (head == null ||
        head.length < 54 ||
        data.getUint32(head.offset + 12) != 0x5f0f3cf5 ||
        maxp == null ||
        maxp.length < 6 ||
        data.getUint16(maxp.offset + 4) == 0 ||
        cmap == null ||
        cmap.length < 12 ||
        data.getUint16(cmap.offset + 2) == 0 ||
        4 + data.getUint16(cmap.offset + 2) * 8 > cmap.length ||
        (tables['hhea']?.length ?? 0) < 36 ||
        (tables['hmtx']?.length ?? 0) < 4) {
      throw invalid;
    }

    final hasOutlines = signature == openType
        ? (tables['CFF ']?.length ?? tables['CFF2']?.length ?? 0) >= 4
        : tables.containsKey('glyf') && (tables['loca']?.length ?? 0) >= 4;
    if (!hasOutlines) throw invalid;
  }

  int _tableChecksum(
    ByteData data,
    int offset,
    int length, {
    required bool isHead,
  }) {
    final end = offset + length;
    final fullWordsEnd = end - length % 4;
    var sum = 0;
    for (var word = offset; word < fullWordsEnd; word += 4) {
      // The head table's font-wide checkSumAdjustment is treated as zero.
      if (isHead && word == offset + 8) continue;
      sum += data.getUint32(word);
    }
    for (var byte = fullWordsEnd; byte < end; byte++) {
      sum += data.getUint8(byte) << (24 - (byte - fullWordsEnd) * 8);
    }
    return sum & 0xffffffff;
  }
}
