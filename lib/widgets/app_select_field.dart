import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

@immutable
class AppSelectOption<T> {
  final T value;
  final String label;
  final String? description;
  final IconData? icon;

  const AppSelectOption({
    required this.value,
    required this.label,
    this.description,
    this.icon,
  });
}

class AppSelectField<T> extends StatelessWidget {
  final T value;
  final String labelText;
  final String? sheetTitle;
  final List<AppSelectOption<T>> options;
  final ValueChanged<T>? onChanged;

  const AppSelectField({
    super.key,
    required this.value,
    required this.labelText,
    required this.options,
    required this.onChanged,
    this.sheetTitle,
  });

  AppSelectOption<T>? get _selectedOption {
    for (final option in options) {
      if (option.value == value) return option;
    }
    return null;
  }

  Future<void> _openOptions(BuildContext context) => showAppSelectOptions(
    context: context,
    title: sheetTitle ?? labelText,
    value: value,
    options: options,
    onSelected: (result) => onChanged?.call(result),
  );

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    final selected = _selectedOption;
    final colorScheme = Theme.of(context).colorScheme;

    return Semantics(
      button: true,
      enabled: enabled,
      label: labelText,
      value: selected?.label ?? '',
      child: InkWell(
        onTap: enabled ? () => _openOptions(context) : null,
        borderRadius: BorderRadius.circular(AppTheme.controlRadius),
        child: InputDecorator(
          isEmpty: selected == null,
          decoration: InputDecoration(
            labelText: labelText,
            enabled: enabled,
            suffixIcon: Icon(
              Icons.expand_more_rounded,
              color: enabled
                  ? colorScheme.onSurfaceVariant
                  : colorScheme.onSurface.withAlpha(95),
            ),
          ),
          child: Text(
            selected?.label ?? '请选择',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: enabled
                  ? colorScheme.onSurface
                  : colorScheme.onSurface.withAlpha(95),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> showAppSelectOptions<T>({
  required BuildContext context,
  required String title,
  required T value,
  required List<AppSelectOption<T>> options,
  required ValueChanged<T> onSelected,
  bool revealSelection = false,
}) async {
  final result = await showModalBottomSheet<_AppSelectResult<T>>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: AppTheme.pageBackground(context),
    builder: (_) => _AppSelectSheet<T>(
      title: title,
      value: value,
      options: options,
      revealSelection: revealSelection,
    ),
  );
  if (result != null && context.mounted) onSelected(result.value);
}

class _AppSelectSheet<T> extends StatefulWidget {
  const _AppSelectSheet({
    required this.title,
    required this.value,
    required this.options,
    required this.revealSelection,
  });

  final String title;
  final T value;
  final List<AppSelectOption<T>> options;
  final bool revealSelection;

  @override
  State<_AppSelectSheet<T>> createState() => _AppSelectSheetState<T>();
}

class _AppSelectSheetState<T> extends State<_AppSelectSheet<T>> {
  final _selectedKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (widget.revealSelection) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final selected = _selectedKey.currentContext;
        if (selected != null) Scrollable.ensureVisible(selected);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .72,
        ),
        child: Padding(
          padding: AppTheme.pagePadding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(
                child: SingleChildScrollView(
                  child: AppGroup(
                    dividerStart: 16,
                    children: [
                      for (final option in widget.options)
                        ListTile(
                          key: option.value == widget.value
                              ? _selectedKey
                              : null,
                          shape: const RoundedRectangleBorder(),
                          minTileHeight: 50,
                          leading: option.icon == null
                              ? null
                              : AppGroupIcon(icon: option.icon!),
                          title: Text(option.label),
                          subtitle: option.description == null
                              ? null
                              : Text(option.description!),
                          trailing: option.value == widget.value
                              ? const Icon(Icons.check_rounded)
                              : null,
                          selected: option.value == widget.value,
                          selectedColor: colors.onSecondaryContainer,
                          selectedTileColor: colors.secondaryContainer,
                          onTap: () =>
                              Navigator.of(context)
                                  .pop(_AppSelectResult(option.value)),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AppSelectResult<T> {
  final T value;

  const _AppSelectResult(this.value);
}
