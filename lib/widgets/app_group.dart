import 'package:cqut_helper/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

const _rowPadding = EdgeInsets.symmetric(horizontal: 12, vertical: 3);
const _iconSize = 34.0;
const _titleGap = 12.0;
const _minRowHeight = 50.0;

TextStyle? _titleStyle(BuildContext context) =>
    Theme.of(context).textTheme.titleMedium
        ?.copyWith(fontWeight: FontWeight.w600);

class AppGroup extends StatelessWidget {
  const AppGroup({
    super.key,
    this.title,
    this.caption,
    this.dividerStart = 12 + _iconSize + _titleGap,
    required this.children,
  });

  final String? title;
  final String? caption;
  final double dividerStart;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title case final heading?)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 6, bottom: 7),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 2,
              children: [
                Semantics(
                  container: true,
                  header: true,
                  child: Text(
                    heading,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (caption case final label?)
                  Text(
                    label,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        AppGroupSurface(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var index = 0; index < children.length; index++) ...[
                if (index > 0)
                  Padding(
                    padding: EdgeInsetsDirectional.only(
                      start: dividerStart,
                      end: _rowPadding.right,
                    ),
                    child: Divider(
                      height: 1,
                      thickness: 1,
                      color: colors.outlineVariant.withValues(alpha: 0.55),
                    ),
                  ),
                children[index],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class AppGroupSurface extends StatelessWidget {
  const AppGroupSurface({super.key, required this.child, this.color});

  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color ?? AppTheme.groupSurface(context),
      borderRadius: BorderRadius.circular(AppTheme.groupRadius),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

class AppGroupIcon extends StatelessWidget {
  const AppGroupIcon({super.key, required this.icon, this.color});

  final IconData icon;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = color ?? colors.onSurfaceVariant;
    final dark = colors.brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          accent.withValues(alpha: dark ? 0.22 : 0.12),
          AppTheme.groupSurface(context),
        ),
        borderRadius: BorderRadius.circular(9),
      ),
      child: SizedBox.square(
        dimension: _iconSize,
        child: Icon(
          icon,
          size: 19,
          color: color == null
              ? colors.onSurfaceVariant
              : Color.lerp(accent, colors.onSurface, dark ? 0.56 : 0.32),
        ),
      ),
    );
  }
}

class AppGroupTile extends StatelessWidget {
  const AppGroupTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.value,
    this.iconColor,
    this.trailing,
    this.showChevron = true,
    this.selected = false,
    this.enabled = true,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? value;
  final Color? iconColor;
  final Widget? trailing;
  final bool showChevron;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final valueStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final arrow =
        trailing ??
        (onTap == null || !showChevron
            ? null
            : Icon(
                Icons.chevron_right_rounded,
                size: 19,
                color: theme.colorScheme.onSurfaceVariant,
              ));
    return LayoutBuilder(
      builder: (context, constraints) {
        final currentValue = value;
        final scaler = MediaQuery.textScalerOf(context);
        final trailingValueWidth = constraints.maxWidth / 3;
        final useTrailingValue =
            currentValue != null &&
            constraints.maxWidth >= scaler.scale(14) * 24 &&
            TextPainter.computeWidth(
                  text: TextSpan(text: currentValue, style: valueStyle),
                  textDirection: Directionality.of(context),
                  textScaler: scaler,
                  maxLines: 1,
                ) <=
                trailingValueWidth;
        return Semantics(
          container: true,
          child: ListTile(
            shape: const RoundedRectangleBorder(),
            minTileHeight: _minRowHeight,
            minLeadingWidth: _iconSize,
            horizontalTitleGap: _titleGap,
            contentPadding: _rowPadding,
            leading: AppGroupIcon(icon: icon, color: iconColor),
            title: Text(title),
            titleTextStyle: _titleStyle(context),
            subtitle: switch ((
              subtitle,
              useTrailingValue ? null : currentValue,
            )) {
              (final subtitle?, final value?) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(subtitle),
                  Text(value, style: valueStyle),
                ],
              ),
              (final subtitle?, null) => Text(subtitle),
              (null, final value?) => Text(value, style: valueStyle),
              (null, null) => null,
            },
            trailing: useTrailingValue
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(currentValue, style: valueStyle),
                      ?arrow,
                    ],
                  )
                : arrow,
            enabled: enabled,
            selected: selected,
            onTap: onTap,
          ),
        );
      },
    );
  }
}

class AppGroupSwitchTile extends StatelessWidget {
  const AppGroupSwitchTile({
    super.key,
    required this.icon,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.iconColor,
  });

  final IconData icon;
  final String title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? subtitle;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      shape: const RoundedRectangleBorder(),
      contentPadding: _rowPadding,
      minTileHeight: _minRowHeight,
      minLeadingWidth: _iconSize,
      horizontalTitleGap: _titleGap,
      controlAffinity: ListTileControlAffinity.trailing,
      secondary: AppGroupIcon(icon: icon, color: iconColor),
      title: Text(title, style: _titleStyle(context)),
      subtitle: subtitle == null ? null : Text(subtitle!),
      value: value,
      onChanged: onChanged,
    );
  }
}
