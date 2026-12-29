import 'dart:io';

import 'package:cqut_helper/manager/cache_cleanup_manager.dart';
import 'package:cqut_helper/utils/app_logger.dart';
import 'package:cqut_helper/utils/diagnostics_export.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

class ClearCachePage extends StatefulWidget {
  const ClearCachePage({super.key});

  @override
  State<ClearCachePage> createState() => _ClearCachePageState();
}

class _ClearCachePageState extends State<ClearCachePage> {
  bool _loading = false;
  bool _clearing = false;
  bool _exporting = false;
  bool _usageFailed = false;
  List<AppCacheUsage> _usages = const [];
  final Set<AppCacheType> _selected = {};

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final usages = await CacheCleanupManager.getUsages();
      if (!mounted) return;
      setState(() {
        _usages = usages;
        _selected.removeWhere(
          (t) => !usages.any((u) => u.type == t && u.supported),
        );
        _usageFailed = false;
        _loading = false;
      });
    } catch (error, stackTrace) {
      AppLogger.I.logOperationFailure(
        'StorageDiagnostic',
        'cache usage read failed',
        error: error,
        stackTrace: stackTrace,
        fields: const {'stage': 'usage_read', 'outcome': 'empty_usage_shown'},
      );
      if (!mounted) return;
      setState(() {
        _usages = const [];
        _selected.clear();
        _usageFailed = true;
        _loading = false;
      });
    }
  }

  int? get _selectedBytes {
    int total = 0;
    for (final u in _usages) {
      if (!_selected.contains(u.type)) continue;
      final b = u.bytes;
      if (b == null) return null;
      total += b;
    }
    return total;
  }

  bool get _canClear {
    return !_loading &&
        !_clearing &&
        !_exporting &&
        _selected.isNotEmpty &&
        _usages.any((u) => _selected.contains(u.type) && u.supported);
  }

  Future<void> _confirmAndClear() async {
    if (!_canClear) return;

    final selected = Set<AppCacheType>.of(_selected);
    final selectedTypes = _usages
        .where((usage) => selected.contains(usage.type))
        .map((usage) => usage.title)
        .join('、');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          scrollable: true,
          title: const Text('清理缓存？'),
          content: Text('将清理$selectedTypes。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认清理'),
            ),
          ],
        );
      },
    );

    if (!mounted || confirmed != true || !_canClear) return;

    setState(() => _clearing = true);
    try {
      final cleared = await CacheCleanupManager.clear(selected);
      if (!mounted) return;
      final details = cleared.entries
          .where((e) => e.value > 0)
          .map((e) => '${CacheCleanupManager.titleOf(e.key)} ${e.value}项')
          .join('，');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(details.isEmpty ? '已清理所选缓存' : '已清理：$details')),
      );
      setState(() => _selected.clear());
      await _refresh();
    } catch (e, stackTrace) {
      AppLogger.I.logOperationFailure(
        'StorageDiagnostic',
        'cache cleanup failed',
        error: e,
        stackTrace: stackTrace,
        fields: const {'stage': 'cache_clear', 'outcome': 'failed'},
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('缓存清理失败，请稍后重试')));
    } finally {
      if (mounted) setState(() => _clearing = false);
    }
  }

  Future<void> _exportLogs() async {
    if (_exporting || _clearing) return;
    setState(() => _exporting = true);
    try {
      final sourcePath = await AppLogger.I.exportLogs();
      final path = await DiagnosticExport.deliver(File(sourcePath));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        path == null
            ? const SnackBar(content: Text('已取消导出日志'))
            : SnackBar(
                content: SelectableText('问题日志已保存：\n$path'),
                duration: const Duration(seconds: 8),
              ),
      );
      await _refresh();
    } catch (e, stackTrace) {
      AppLogger.I.logOperationFailure(
        'StorageDiagnostic',
        'diagnostic export failed',
        error: e,
        stackTrace: stackTrace,
        fields: const {'stage': 'diagnostic_export', 'outcome': 'failed'},
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('日志导出失败，请稍后重试')));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final background = AppTheme.pageBackground(context);
    final selectedBytes = _selectedBytes;
    final selectedSizeText = selectedBytes == null
        ? '无法统计'
        : _formatBytes(selectedBytes);

    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(
        backgroundColor: background,
        title: const Text('存储与日志'),
        actions: [
          IconButton(
            onPressed: _clearing || _exporting || _loading ? null : _refresh,
            tooltip: '刷新用量',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading && _usages.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                if (_loading) const LinearProgressIndicator(),
                AppGroup(
                  title: '缓存用量',
                  children: [
                    if (_usageFailed)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('暂时无法读取缓存用量'),
                            TextButton(
                              onPressed: _loading ? null : _refresh,
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    for (final usage in _usages) _buildUsageTile(usage),
                  ],
                ),
                if (_usages.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      '已选占用：$selectedSizeText',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: _canClear ? _confirmAndClear : null,
                    icon: _clearing
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.cleaning_services_outlined),
                    label: Text(_clearing ? '正在清理…' : '清理所选'),
                  ),
                ],
                const SizedBox(height: 16),
                AppGroup(
                  title: '问题日志',
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const Text('保存近期错误记录，便于排查问题。'),
                          const SizedBox(height: 8),
                          OutlinedButton.icon(
                            onPressed: _loading || _clearing || _exporting
                                ? null
                                : _exportLogs,
                            icon: _exporting
                                ? const SizedBox.square(
                                    dimension: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.upload_file_outlined),
                            label: Text(_exporting ? '正在导出…' : '导出问题日志'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
    );
  }

  Widget _buildUsageTile(AppCacheUsage u) {
    final selected = _selected.contains(u.type);
    final sizeText = u.bytes == null ? '无法统计' : _formatBytes(u.bytes!);
    final subtitle =
        '${u.description}\n占用：$sizeText${u.supported ? '' : '（不可清理）'}';

    return CheckboxListTile(
      value: selected,
      onChanged: !u.supported || _clearing || _loading || _exporting
          ? null
          : (v) {
              setState(() {
                if (v == true) {
                  _selected.add(u.type);
                } else {
                  _selected.remove(u.type);
                }
              });
            },
      title: Text(u.title),
      subtitle: Text(subtitle),
      controlAffinity: ListTileControlAffinity.leading,
    );
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const k = 1024;
    if (bytes < k) return '$bytes B';
    final kb = bytes / k;
    if (kb < k) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / k;
    if (mb < k) return '${mb.toStringAsFixed(1)} MB';
    final gb = mb / k;
    return '${gb.toStringAsFixed(1)} GB';
  }
}
