import 'package:cqut_helper/pages/Academic/classrooms_page.dart';
import 'package:cqut_helper/pages/Academic/graduation_page.dart';
import 'package:cqut_helper/pages/Academic/grades_page.dart';
import 'package:cqut_helper/pages/Academic/preselection_page.dart';
import 'package:cqut_helper/pages/Exams/exams_page.dart';
import 'package:cqut_helper/theme/app_theme.dart';
import 'package:cqut_helper/widgets/app_group.dart';
import 'package:material_ui/material_ui.dart';

class AcademicServicesPage extends StatelessWidget {
  const AcademicServicesPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppTheme.pageBackground(context),
    appBar: AppTheme.pageAppBar(context, '教务服务'),
    body: ListView(
      padding: AppTheme.pagePadding,
      children: [
        AppGroup(
          children: [
            AppGroupTile(
              icon: Icons.assignment_outlined,
              iconColor: Colors.deepPurple,
              title: '考试安排',
              subtitle: '查看考试时间与地点',
              onTap: () => _open(context, const ExamsPage()),
            ),
            AppGroupTile(
              icon: Icons.grade_outlined,
              iconColor: Colors.blue,
              title: '成绩查询',
              subtitle: '按学年和学期查看课程成绩',
              onTap: () => _open(context, const GradesPage()),
            ),
            AppGroupTile(
              icon: Icons.meeting_room_outlined,
              iconColor: Colors.teal,
              title: '空闲教室',
              subtitle: '按校区、周次和节次查找空教室',
              onTap: () => _open(context, const ClassroomsPage()),
            ),
            AppGroupTile(
              icon: Icons.how_to_vote_outlined,
              iconColor: Colors.orange,
              title: '课程预选',
              subtitle: '查看可预选和已预选的课程',
              onTap: () => _open(context, const PreselectionPage()),
            ),
            AppGroupTile(
              icon: Icons.school_outlined,
              iconColor: Colors.indigo,
              title: '学业情况',
              subtitle: '查看培养方案要求与完成情况',
              onTap: () => _open(context, const GraduationPage()),
            ),
          ],
        ),
      ],
    ),
  );

  static void _open(BuildContext context, Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }
}
