import 'package:cqut_helper/manager/app_backup_service.dart';
import 'package:cqut_helper/utils/document_file_service.dart';
import 'package:cqut_helper/utils/diagnostic_operation.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

enum _BackupAction { export, restore }

class BackupRestorePage extends StatefulWidget {
  const BackupRestorePage({super.key});

  @override
  State<BackupRestorePage> createState() => _BackupRestorePageState();
}

class _BackupRestorePageState extends State<BackupRestorePage> {
  _BackupAction? _action;
  String? _exportStatus;
  String? _restoreStatus;

  void _showStatus(_BackupAction action, String value) {
    if (!mounted) return;
    setState(() {
      switch (action) {
        case _BackupAction.export:
          _exportStatus = value;
        case _BackupAction.restore:
          _restoreStatus = value;
      }
    });
  }

  String _failureMessage(Object error, {required String fallback}) {
    if (error is StateError) {
      final message = error.message.toString();
      if (message == '请先登录后再备份' || message == '请先登录后再恢复') {
        return message;
      }
    }
    if (error is FormatException) {
      final message = error.message.toString();
      const knownMessages = {
        '备份文件格式错误',
        '这不是 CQUT Helper 备份文件',
        '备份版本不受支持，请升级应用后重试',
      };
      if (knownMessages.contains(message)) return message;
      return '备份文件格式无效，请选择 CQUT Helper 导出的备份文件';
    }
    return fallback;
  }

  Future<void> _export() => traceDiagnosticWork(
    'settings.backupExport',
    trigger: 'manual',
    body: _exportBackup,
  );

  Future<void> _exportBackup(DiagnosticOperation operation) async {
    if (_action != null) {
      operation.finish('skipped', reason: 'request_in_flight');
      return;
    }
    setState(() {
      _action = _BackupAction.export;
      _exportStatus = null;
    });
    try {
      final content = await AppBackupService.createBackup();
      final now = DateTime.now();
      String two(int value) => value.toString().padLeft(2, '0');
      final name =
          'CQUT-Helper-${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}.json';
      final uri = await DocumentFileService.saveText(
        fileName: name,
        mimeType: 'application/json',
        content: content,
      );
      if (uri == null) operation.finish('cancelled', reason: 'save_cancelled');
      _showStatus(_BackupAction.export, uri == null ? '已取消导出' : '备份已保存');
    } catch (error, stackTrace) {
      operation.finish('failed', error: error, stackTrace: stackTrace);
      _showStatus(
        _BackupAction.export,
        _failureMessage(error, fallback: '备份未能导出，请稍后重试'),
      );
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  Future<void> _restore() => traceDiagnosticWork(
    'settings.backupRestore',
    trigger: 'manual',
    body: _restoreBackup,
  );

  Future<void> _restoreBackup(DiagnosticOperation operation) async {
    if (_action != null) {
      operation.finish('skipped', reason: 'request_in_flight');
      return;
    }
    setState(() {
      _action = _BackupAction.restore;
      _restoreStatus = null;
    });
    try {
      final content = await DocumentFileService.openText();
      if (content == null) {
        operation.finish('cancelled', reason: 'file_selection_cancelled');
        _showStatus(_BackupAction.restore, '已取消选择备份文件');
        return;
      }
      final preview = AppBackupService.preview(content);
      if (!mounted) {
        operation.finish('skipped', reason: 'page_disposed');
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) {
          final localizations = MaterialLocalizations.of(context);
          final date = localizations.formatShortDate(preview.createdAt);
          final time = localizations.formatTimeOfDay(
            TimeOfDay.fromDateTime(preview.createdAt),
          );
          return AlertDialog(
            scrollable: true,
            title: const Text('恢复这份备份？'),
            content: Text(
              '备份账号：${preview.sourceAccount}\n'
              '创建时间：$date $time\n'
              '应用设置：${preview.preferenceCount} 项\n'
              '课程个性化：${preview.coursePreferenceCount} 项\n\n'
              '同名设置和课程偏好将被覆盖。登录账号、凭据和教务服务授权会保留。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('确认恢复'),
              ),
            ],
          );
        },
      );
      if (confirmed != true) {
        operation.finish('cancelled', reason: 'restore_cancelled');
        _showStatus(_BackupAction.restore, '已取消恢复');
        return;
      }
      final result = await AppBackupService.restore(content);
      operation.finish(
        'succeeded',
        fields: {
          'settings_count': result.preferenceCount,
          'course_preferences_count': result.coursePreferenceCount,
        },
      );
      _showStatus(
        _BackupAction.restore,
        '已恢复 ${result.preferenceCount} 项设置、${result.coursePreferenceCount} 项课程偏好',
      );
    } catch (error, stackTrace) {
      operation.finish('failed', error: error, stackTrace: stackTrace);
      _showStatus(
        _BackupAction.restore,
        _failureMessage(error, fallback: '备份未能恢复，请稍后重试'),
      );
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final background = AppTheme.pageBackground(context);
    return Scaffold(
      backgroundColor: background,
      appBar: AppBar(backgroundColor: background, title: const Text('备份与恢复')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          AppGroup(
            title: '导出',
            children: [
              _BackupActionPanel(
                description: '将课表布局、提醒、主题和课程个性化设置保存为 JSON。备份使用学号关联课程偏好。',
                status: _exportStatus,
                child: FilledButton.icon(
                  onPressed: _action == null ? _export : null,
                  icon: _action == _BackupAction.export
                      ? const _BackupProgress()
                      : const Icon(Icons.file_upload_outlined),
                  label: Text(
                    _action == _BackupAction.export ? '正在导出…' : '导出备份文件',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          AppGroup(
            title: '恢复',
            children: [
              _BackupActionPanel(
                description: '选取之前导出的 JSON 文件，查看内容后确认恢复。',
                status: _restoreStatus,
                child: OutlinedButton.icon(
                  onPressed: _action == null ? _restore : null,
                  icon: _action == _BackupAction.restore
                      ? const _BackupProgress()
                      : const Icon(Icons.file_download_outlined),
                  label: Text(
                    _action == _BackupAction.restore ? '正在处理…' : '选择备份文件恢复',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BackupActionPanel extends StatelessWidget {
  const _BackupActionPanel({
    required this.description,
    required this.status,
    required this.child,
  });

  final String description;
  final String? status;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(description),
          const SizedBox(height: 12),
          child,
          if (status case final result?) ...[
            const SizedBox(height: 10),
            Semantics(liveRegion: true, child: Text(result)),
          ],
        ],
      ),
    );
  }
}

class _BackupProgress extends StatelessWidget {
  const _BackupProgress();

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 18,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}
