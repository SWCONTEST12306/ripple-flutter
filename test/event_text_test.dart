import 'package:flutter_test/flutter_test.dart';
import 'package:ripple_app/features/notifications/event_text.dart';
import 'package:ripple_app/features/notifications/notification_analysis.dart';

void main() {
  final base = DateTime(2026, 12, 15, 23, 50);
  List<ExtractedEvent> parse(String text, [DateTime? received]) =>
      EventText.suggestAll(
        text,
        received ?? base,
      ).map(ExtractedEvent.fromJson).toList();

  test('same-day changes inherit the period unless explicitly overridden', () {
    final moved = parse('明天下午三点的会议改到四点').single;
    expect(moved.kind, EventKind.changed);
    expect(moved.originalDate, '2026-12-16');
    expect(moved.date, moved.originalDate);
    expect(moved.originalTime, '15:00');
    expect(moved.time, '16:00');
    expect(moved.title, '会议');
    expect(parse('明天下午三点的会议，改到上午十点').single.time, '10:00');
    expect(parse('下午三点开会推迟到四点半').single.time, '16:30');
    expect(parse('下午三点开会改到04:00').single.time, '04:00');
    expect(parse('今天下午三点开会改到明天九点').single.time, '09:00');
    expect(parse('下午三点开会改到25:00').single.time, isNull);
  });

  test('week references use the receipt week, including year rollover', () {
    final meeting = parse('下周一上午九点开会').single;
    expect(meeting.date, '2026-12-21');
    expect(meeting.title, '开会');
    expect(meeting.time, '09:00');
    expect(parse('本周日看展').single.date, '2026-12-20');
    expect(parse('周一上课').single.date, '2026-12-21');
    expect(parse('周二上课').single.date, '2026-12-15');
    expect(parse('下星期一开会', DateTime(2026, 12, 31)).single.date, '2027-01-04');
    expect(parse('下周一开会', DateTime(2026, 12, 20)).single.date, '2026-12-21');
    expect(parse('下下周一开会').single.date, '2026-12-28');
  });

  test('room numbers stay with the venue and out of the title', () {
    for (final room in ['会议室A', '会议室 A', 'A1会议室', '会议室B203', '教室301', 'A101']) {
      final event = parse('明天上午十点在$room开会').single;
      expect(event.title, '开会');
      expect(event.location, room);
    }
    final moved = parse('明天在会议室A开会改到会议室B').single;
    expect(moved.originalLocation, '会议室A');
    expect(moved.location, '会议室B');
  });

  test('multiple tasks inherit the same afternoon, keeping exact evidence', () {
    final batch = parse('明天下午两点开会，四点取快递');
    expect(batch.map((e) => e.title), ['开会', '取快递']);
    expect(batch.map((e) => e.date), ['2026-12-16', '2026-12-16']);
    expect(batch.map((e) => e.time), ['14:00', '16:00']);
    expect(batch.map((e) => e.evidence), ['明天下午两点开会', '四点取快递']);
    expect(parse('明天下午两点开会，然后四点取快递').last.title, '取快递');
    expect(parse('明天14:00开会，四点取快递').last.time, '16:00');
    expect(parse('明天上午九点开会 下午三点取快递').last.time, '15:00');
    expect(parse('明天上午九点开会 然后去取快递').last.title, '去取快递');
    expect(parse('明天下午三点开会改到 下午四点').single.time, '16:00');
    final next = parse('明天下午两点开会；后天九点上课\n晚上七点跑步');
    expect(next.map((e) => e.date), ['2026-12-16', '2026-12-17', '2026-12-17']);
    expect(next.map((e) => e.time), ['14:00', '09:00', '19:00']);
  });

  test(
    'changes, delays and cancellations remain separate from nearby tasks',
    () {
      final events = parse('明天下午三点的会议改到四点，五点取快递；取消晚餐。小明可能晚到40分钟');
      expect(events.map((e) => e.kind), [
        EventKind.changed,
        EventKind.newEvent,
        EventKind.cancelled,
        EventKind.delayed,
      ]);
      expect(events.first.time, '16:00');
      expect(events[1].time, '17:00');
      expect(events[2].originalDate, '2026-12-16');
      expect(events.last.delayMinutes, 40);
      expect(events.last.validity, EventValidity.pending);
      expect(events.first.validity, EventValidity.valid);
    },
  );

  test('headings, notes, and repeated punctuation stay with their event', () {
    final list = parse('明天下午：\n两点开会，地点在会议室A。记得带电脑！\n四点取快递');
    expect(list.map((e) => e.title), ['开会', '取快递']);
    expect(list.map((e) => e.time), ['14:00', '16:00']);
    expect(list.first.location, '会议室A');
    expect(list.first.evidence, contains('记得带电脑'));
    expect(parse('在会议室 10:00开会').single.time, '10:00');
    expect(parse('下周一开会').single.validity, EventValidity.pending);
  });

  test('field labels, participants and ranges do not create extra events', () {
    final item = parse('项目评审，时间：15:30，地点：A1会议室').single;
    expect(item.title, '项目评审');
    expect(item.location, 'A1会议室');
    expect(parse('明天两点和小明、小李开会'), hasLength(1));
    expect(parse('明天14:00到16:00开会'), hasLength(1));
  });

  test('durations come from labels, ranges and end-time phrases', () {
    final labeled = parse('明天下午两点在会议室A开会，时长1个半小时').single;
    expect(labeled.title, '开会');
    expect(labeled.location, '会议室A');
    expect(labeled.time, '14:00');
    expect(labeled.durationMinutes, 90);
    expect(parse('明天14:00到16:00开会').single.durationMinutes, 120);
    expect(parse('两点开会，四点结束').single.durationMinutes, 120);
    expect(parse('两点开会，持续到四点').single.durationMinutes, 120);
    expect(parse('开会1小时30分钟').single.durationMinutes, 90);
    expect(parse('开会半小时').single.durationMinutes, 30);
    expect(parse('开会1.5h').single.durationMinutes, 90);
    final quick = parse('今晚8点写半个钟作业', DateTime(2026, 12, 21, 21)).single;
    expect(quick.title, '写作业');
    expect(quick.date, '2026-12-21');
    expect(quick.time, '20:00');
    expect(quick.durationMinutes, 30);
    expect(parse('开会一个钟').single.durationMinutes, 60);
  });
}
