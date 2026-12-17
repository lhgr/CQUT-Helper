import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/background_color_extractor.dart';
import 'package:material_ui/material_ui.dart';

/// Holds the latest wallpaper extraction until the layout is saved.
class ScheduleWallpaperColorDraft {
  ScheduleWallpaperColorDraft({Future<Color?> Function(String)? extractColor})
    : _extractColor = extractColor ?? BackgroundColorExtractor.extractFromPath;

  final Future<Color?> Function(String) _extractColor;
  int _generation = 0;
  Color? _color;
  bool _failed = false;
  bool _extracting = false;

  Color? get color => _color;
  bool get failed => _failed;
  bool get extracting => _extracting;

  void clear() {
    _generation++;
    _color = null;
    _failed = false;
    _extracting = false;
  }

  /// Returns whether this result still belongs to the selected wallpaper.
  Future<bool> analyze(String path) async {
    final generation = ++_generation;
    _extracting = true;
    _failed = false;
    Color? extracted;
    try {
      extracted = await _extractColor(path);
    } catch (error, stackTrace) {
      AppLogger.I.logOperationFailure(
        'ScheduleSettings',
        'extract background theme color failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (generation != _generation) return false;
    _extracting = false;
    _color = extracted;
    _failed = extracted == null;
    return true;
  }
}
