import 'package:cqut_helper/model/course_preference_model.dart';
import 'package:cqut_helper/pages/ClassSchedule/course_preference_editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> openEditor(
    WidgetTester tester, {
    required ValueChanged<CoursePreference?> onResult,
    CoursePreference? initial,
    Future<void> Function(CoursePreference)? onSave,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                final result = await showCoursePreferenceEditor(
                  context,
                  userId: '20260001',
                  yearTerm: '2026-2027-1',
                  courseKey: 'course:Calculus|Teacher A',
                  currentName: 'Calculus',
                  currentTeacher: 'Teacher A',
                  currentLocation: 'Room 201',
                  initial: initial,
                  onSave: onSave ?? (_) async {},
                );
                onResult(result);
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('saving without changes closes cleanly and returns no override', (
    tester,
  ) async {
    CoursePreference? result;
    var completed = false;
    var writes = 0;
    await openEditor(
      tester,
      onResult: (value) {
        result = value;
        completed = true;
      },
      onSave: (_) async => writes++,
    );

    final saveButton = find.byType(FilledButton);
    await tester.ensureVisible(saveButton);
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(completed, isTrue);
    expect(result, isNull);
    expect(writes, 0);
  });

  testWidgets('only changed fields are returned as course overrides', (
    tester,
  ) async {
    CoursePreference? result;
    await openEditor(tester, onResult: (value) => result = value);

    await tester.enterText(find.byType(TextField).first, 'Advanced Calculus');
    final saveButton = find.byType(FilledButton);
    await tester.ensureVisible(saveButton);
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(result?.displayName, 'Advanced Calculus');
    expect(result?.teacher, isNull);
    expect(result?.location, isNull);
  });

  testWidgets('editing one field preserves existing local overrides', (
    tester,
  ) async {
    CoursePreference? result;
    final initial = CoursePreference(
      userId: '20260001',
      yearTerm: '2026-2027-1',
      courseKey: 'course:Calculus|Teacher A',
      displayName: 'Advanced Calculus',
      teacher: null,
      location: 'Room 301',
      note: '',
      hidden: false,
      reminderMinutes: null,
      colorIndex: null,
      updatedAt: DateTime(2026),
    );
    await openEditor(
      tester,
      initial: initial,
      onResult: (value) => result = value,
    );

    await tester.enterText(find.byType(TextField).at(1), 'Teacher B');
    final saveButton = find.byType(FilledButton);
    await tester.ensureVisible(saveButton);
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(result?.displayName, 'Advanced Calculus');
    expect(result?.teacher, 'Teacher B');
    expect(result?.location, 'Room 301');
  });

  testWidgets('changing a field back allows Cancel without asking', (
    tester,
  ) async {
    var completed = false;
    await openEditor(tester, onResult: (_) => completed = true);
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'Draft');
    await tester.enterText(field, 'Calculus');
    await tester.pump();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(completed, isTrue);
    expect(find.text('修改尚未保存'), findsNothing);
    expect(find.text('课程个性化'), findsNothing);
  });

  testWidgets(
    'back, Cancel, the barrier and downward drag ask about the draft',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(480, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var completed = false;
      var writes = 0;
      await openEditor(
        tester,
        onResult: (_) => completed = true,
        onSave: (_) async => writes++,
      );
      await tester.enterText(find.byType(TextField).first, 'Draft');
      await tester.pumpAndSettle();

      Future<void> continueEditing() async {
        await tester.pumpAndSettle();
        expect(find.text('修改尚未保存'), findsOneWidget);
        await tester.tap(find.text('继续编辑'));
        await tester.pumpAndSettle();
        expect(find.text('Draft'), findsOneWidget);
        expect(completed, isFalse);
      }

      await tester.binding.handlePopRoute();
      await continueEditing();

      await tester.tap(find.text('取消'));
      await continueEditing();

      await tester.tapAt(const Offset(18, 16));
      await continueEditing();

      await tester.drag(
        find.byKey(const ValueKey('course-preference-drag-handle')),
        const Offset(0, 96),
      );
      await tester.pumpAndSettle();
      expect(find.text('修改尚未保存'), findsOneWidget);
      await tester.tap(find.text('放弃修改'));
      await tester.pumpAndSettle();
      expect(writes, 0);
      expect(completed, isTrue);
      expect(find.text('课程个性化'), findsNothing);
    },
  );

  testWidgets('failed save from the dialog retains the draft for a retry', (
    tester,
  ) async {
    var writes = 0;
    CoursePreference? result;
    await openEditor(
      tester,
      onResult: (value) => result = value,
      onSave: (value) async {
        expect(value.displayName, 'Draft');
        if (++writes == 1) throw StateError('write unavailable');
      },
    );
    await tester.enterText(find.byType(TextField).first, 'Draft');
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('保存')),
    );
    await tester.pumpAndSettle();

    expect(find.text('课程个性化保存失败，请重试'), findsOneWidget);
    expect(find.text('Draft'), findsOneWidget);
    expect(result, isNull);
    expect(writes, 1);

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result?.displayName, 'Draft');
    expect(writes, 2);
    expect(find.text('课程个性化'), findsNothing);
  });
}
