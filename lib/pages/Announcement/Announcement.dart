import 'package:cqut_helper/manager/announcement_manager.dart';
import 'package:cqut_helper/model/announcement_model.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/announcement_dialog.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

class AnnouncementListPage extends StatefulWidget {
  const AnnouncementListPage({super.key});

  @override
  State<AnnouncementListPage> createState() => _AnnouncementListPageState();
}

class _AnnouncementListPageState extends State<AnnouncementListPage> {
  late Future<AnnouncementListResult> _future;

  @override
  void initState() {
    super.initState();
    _future = _load(forceRefresh: false);
  }

  Future<AnnouncementListResult> _load({required bool forceRefresh}) async {
    return AnnouncementManager().getAnnouncements(
      forceRefresh: forceRefresh,
      activeOnly: false,
    );
  }

  String _formatTime(String raw) {
    final dt = DateTime.tryParse(raw)?.toLocal();
    if (dt == null) return raw;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  Future<void> _refresh() async {
    setState(() {
      _future = _load(forceRefresh: true);
    });
    await _future;
    if (mounted) setState(() {});
  }

  void _openDetail(AnnouncementModel item) {
    final detailFuture = AnnouncementManager().getAnnouncementDetail(item.id);
    showDialog(
      context: context,
      builder: (context) {
        return FutureBuilder<AnnouncementDetailResult>(
          future: detailFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return AlertDialog(
                scrollable: true,
                title: Text(item.title),
                content: const SizedBox(
                  height: 112,
                  child: Center(child: CircularProgressIndicator()),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text('关闭'),
                  ),
                ],
              );
            }

            final result = snapshot.data;
            final failure = result?.failure;
            final detail = result?.item;

            if (detail == null) {
              final text = failure == null
                  ? '获取公告详情失败，请稍后重试'
                  : announcementFailureDisplayText(failure);
              return AlertDialog(
                scrollable: true,
                title: Text(item.title),
                content: Text(text),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text('关闭'),
                  ),
                ],
              );
            }

            return AnnouncementDialog(item: detail);
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.pageBackground(context),
      appBar: AppTheme.pageAppBar(context, '公告'),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: FutureBuilder<AnnouncementListResult>(
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: const [
                  SizedBox(height: 180),
                  Center(child: CircularProgressIndicator()),
                  SizedBox(height: 180),
                ],
              );
            }

            final data = snapshot.data;
            final items = data?.items ?? const <AnnouncementModel>[];
            final failure = data?.failure;
            final showFailureBanner = failure != null && items.isNotEmpty;

            if (items.isEmpty) {
              if (failure != null) {
                final text = announcementFailureDisplayText(failure);
                return ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: AppTheme.pagePadding,
                  children: [
                    _AnnouncementState(
                      icon: Icons.cloud_off_outlined,
                      title: '公告暂时无法加载',
                      message: text,
                    ),
                  ],
                );
              }
              return ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: AppTheme.pagePadding,
                children: const [
                  _AnnouncementState(
                    icon: Icons.campaign_outlined,
                    title: '暂无公告',
                    message: '有新消息时会显示在这里。',
                  ),
                ],
              );
            }

            return ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: AppTheme.pagePadding,
              itemCount: items.length + (showFailureBanner ? 1 : 0),
              separatorBuilder: (_, _) =>
                  const SizedBox(height: AppTheme.groupSpacing),
              itemBuilder: (context, index) {
                if (showFailureBanner && index == 0) {
                  final text = announcementFailureDisplayText(failure);
                  return AppGroupSurface(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const AppGroupIcon(icon: Icons.info_outline),
                          const SizedBox(width: 12),
                          Expanded(child: Text(text)),
                        ],
                      ),
                    ),
                  );
                }

                final item = items[showFailureBanner ? index - 1 : index];
                return AppGroupSurface(
                  child: AppGroupTile(
                    icon: Icons.campaign_outlined,
                    iconColor: Colors.amber,
                    title: item.title,
                    subtitle: _formatTime(item.updatedAt),
                    onTap: () => _openDetail(item),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _AnnouncementState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;

  const _AnnouncementState({
    required this.icon,
    required this.title,
    required this.message,
  });

  @override
  Widget build(BuildContext context) {
    return AppGroupSurface(
      child: AppGroupTile(icon: icon, title: title, subtitle: message),
    );
  }
}
