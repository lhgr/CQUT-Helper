import 'dart:async';

import 'package:cqut_helper/pages/Settings/schedule_wallpaper_color_draft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('ignores a slower extraction for the previous wallpaper', () async {
    final first = Completer<Color?>();
    final latest = Completer<Color?>();
    final draft = ScheduleWallpaperColorDraft(
      extractColor: (path) => path == 'first' ? first.future : latest.future,
    );

    final oldResult = draft.analyze('first');
    final newResult = draft.analyze('latest');
    latest.complete(Colors.teal);
    expect(await newResult, isTrue);
    expect(draft.color, Colors.teal);

    first.complete(Colors.orange);
    expect(await oldResult, isFalse);
    expect(draft.color, Colors.teal);
    expect(draft.extracting, isFalse);
  });

  test('discarding a draft drops the in-flight result', () async {
    final pending = Completer<Color?>();
    final draft = ScheduleWallpaperColorDraft(
      extractColor: (_) => pending.future,
    );
    final extraction = draft.analyze('picked');

    draft.clear();
    pending.complete(Colors.teal);

    expect(await extraction, isFalse);
    expect(draft.color, isNull);
    expect(draft.failed, isFalse);
    expect(draft.extracting, isFalse);
  });

  test('a failed extraction can be retried', () async {
    Color? result;
    final draft = ScheduleWallpaperColorDraft(
      extractColor: (_) async => result,
    );

    expect(await draft.analyze('picked'), isTrue);
    expect(draft.failed, isTrue);
    expect(draft.color, isNull);

    result = Colors.teal;
    expect(await draft.analyze('picked'), isTrue);
    expect(draft.failed, isFalse);
    expect(draft.color, Colors.teal);
  });
}
