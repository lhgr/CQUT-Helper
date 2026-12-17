import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

class MineUserInfoCard extends StatelessWidget {
  final String realName;
  final String username;
  final String campusName;

  const MineUserInfoCard({
    super.key,
    required this.realName,
    required this.username,
    required this.campusName,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final initial = realName.isNotEmpty
        ? String.fromCharCode(realName.runes.first)
        : '?';
    final initialStyle = theme.textTheme.titleLarge?.copyWith(
      color: colors.onPrimaryContainer,
    );
    final initialMetrics = TextPainter(
      text: TextSpan(
        text: initial,
        style: DefaultTextStyle.of(context).style.merge(initialStyle),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    final initialSize = initialMetrics.width > initialMetrics.height
        ? initialMetrics.width
        : initialMetrics.height;
    final avatarSize = (initialSize + 16).clamp(52.0, double.infinity);
    initialMetrics.dispose();
    final detailsStyle = theme.textTheme.bodyMedium?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return AppGroupSurface(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Container(
                width: avatarSize,
                height: avatarSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.primaryContainer,
                ),
                child: Center(child: Text(initial, style: initialStyle)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(realName, style: theme.textTheme.titleLarge),
                  const SizedBox(height: 4),
                  Text('学号：$username', style: detailsStyle),
                  if (campusName.isNotEmpty)
                    Text(campusName, style: detailsStyle),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
