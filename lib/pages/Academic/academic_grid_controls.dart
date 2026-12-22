import 'package:cqut_helper/api/jwxt/jwxt_query_grid.dart';
import 'package:cqut_helper/manager/academic_query_session.dart';
import 'package:cqut_helper/pages/Login/Login.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

void revealAcademicQueryResult(GlobalKey key) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final context = key.currentContext;
    if (context == null) return;
    Scrollable.ensureVisible(
      context,
      alignment: 0.55,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  });
}

class AcademicQuerySelect extends StatelessWidget {
  const AcademicQuerySelect({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String label;
  final String value;
  final List<JwxtQueryOption> options;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<String>(
    key: ValueKey((label, value)),
    initialValue: value,
    isExpanded: true,
    itemHeight: null,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final option in options)
        DropdownMenuItem(
          value: option.value,
          child: Text(
            option.label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
    ],
    onChanged: onChanged == null
        ? null
        : (value) {
            if (value != null) onChanged!(value);
          },
  );
}

class AcademicGridError extends StatelessWidget {
  const AcademicGridError({
    super.key,
    required this.error,
    required this.onRetry,
  });

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final (title, action) = switch (error) {
      AcademicQueryAuthenticationException() => ('请重新登录后查询', '重新登录'),
      JwxtQueryVerificationException() => ('本次查询需在学校教务系统完成验证', null),
      AcademicQueryAccountChangedException() => ('登录账号已切换，请重新查询', '重试'),
      _ => ('查询失败，请稍后重试', '重试'),
    };
    return AppGroupSurface(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title),
            if (action != null)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton(
                  onPressed: () async {
                    if (error is AcademicQueryAuthenticationException &&
                        (!await requestReauthentication(context) ||
                            !context.mounted)) {
                      return;
                    }
                    onRetry();
                  },
                  child: Text(action),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
