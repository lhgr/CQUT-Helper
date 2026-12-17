import 'package:material_ui/material_ui.dart';

enum UnsavedScheduleAction { discard, save }

Future<UnsavedScheduleAction?> showUnsavedScheduleChanges(
  BuildContext context, {
  required String subject,
}) => showDialog<UnsavedScheduleAction>(
  context: context,
  builder: (dialogContext) => AlertDialog(
    title: const Text('修改尚未保存'),
    content: Text('离开前是否保存“$subject”的修改？'),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(dialogContext),
        child: const Text('继续编辑'),
      ),
      TextButton(
        onPressed: () =>
            Navigator.pop(dialogContext, UnsavedScheduleAction.discard),
        child: const Text('放弃修改'),
      ),
      FilledButton(
        onPressed: () =>
            Navigator.pop(dialogContext, UnsavedScheduleAction.save),
        child: const Text('保存'),
      ),
    ],
  ),
);
