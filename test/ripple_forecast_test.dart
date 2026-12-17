import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/itinerary_graph.dart';
import 'package:ripple_app/features/notifications/notification_analysis.dart';
import 'package:ripple_app/features/notifications/notification_impact.dart';
import 'package:ripple_app/features/notifications/schedule_matcher.dart';

ItineraryTask item(
  String id,
  int start, {
  int duration = 10,
  int transfer = 0,
  List<String> after = const [],
  Timing timing = Timing.flexible,
  List<String> people = const [],
  String place = '',
}) => ItineraryTask(
  id: id,
  title: id,
  start: start,
  duration: duration,
  timing: timing,
  location: place,
  people: people,
  after: after,
  transfer: transfer,
);

NotificationImpact delay(List<ItineraryTask> tasks, int minutes) =>
    notificationImpact(
      ExtractedEvent.fromJson({
        'kind': 'delayed',
        'title': '集合',
        'evidence': '迟到',
        'delay_minutes': minutes,
      }),
      ScheduleCandidate(DateTime(2026, 12, 17), tasks.first, []),
      tasks,
    );

void main() {
  const planner = Planner();
  test('reverse pass respects the booking before the return and shows exact boundaries', () {
    final tasks = planner.example();
    final graph = ItineraryGraph(tasks.reversed.toList());
    final id = tasks.first.id;
    expect(graph.analysis.slack(id), 20);
    expect(graph.analysis.latestStarts[id], 860);
    expect(graph.analysis.limits[id], same(tasks[1]));
    final limit = graph.delay(id, 20);
    expect(limit.changes.first.slack, 0);
    expect(limit.trace.last.absorbed, isTrue);
    expect(limit.trace, hasLength(2));
    expect(limit.affectedIds, {id});
    final late = graph.delay(id, 40);
    expect(late.changes.map((row) => row.delta), [40, 20, 10]);
    expect(late.changes.map((row) => row.slack), [-20, -20, -10]);
    expect(late.changes.map((row) => row.absorbedMinutes), [0, 20, 10]);
    expect(tasks.first.start, 840);
  });

  test('the most restrictive branch wins even through flexible nodes', () {
    final plan = planner.analyze([
      item('出发', 500, duration: 20),
      item('宽松', 640, timing: Timing.fixed, after: ['出发']),
      item('约定', 600, timing: Timing.fixed, after: ['换乘'], transfer: 15),
      item('换乘', 540, after: ['出发'], transfer: 5, duration: 25),
    ]);
    expect(plan.latestStarts['出发'], 535);
    expect(plan.limits['出发']!.id, '约定');
    expect(plan.slack('出发'), 35);
  });

  test(
    'a join takes the latest arrival and does not count parallel delays twice',
    () {
      final tasks = [
        item('A', 500),
        item('D', 555, after: ['A', 'B', 'C'], transfer: 5),
        item('B', 520, after: ['A']),
        item('C', 530, after: ['A'], duration: 20),
      ];
      final result = ItineraryGraph(tasks).delay('A', 40);
      final join = result.changes.singleWhere((row) => row.task.id == 'D');
      expect(join.cause!.id, 'C');
      expect(join.after, 575);
      expect(join.delta, 20);
      expect(delay(tasks, 40).steps.last.earliest, join.after);
    },
  );

  test('independent collisions surface in both previews with context but never create dependencies', () {
    final tasks = [
      item('集合', 540),
      item('进场', 555, after: ['集合'], people: ['小明'], place: '会场 A'),
      item('取件', 580, people: [' 小明 '], place: '会场  a'),
      item('晚餐', 1020, people: ['小明']),
    ];
    final projection = ItineraryGraph(tasks).delay('集合', 30);
    expect(projection.affectedIds, {'集合', '进场', '取件'});
    final impact = delay(tasks, 30);
    expect(impact.alerts.single, projection.overlaps.single.overlapLabel);
    expect(impact.alerts.single, contains('共同参与人'));
    expect(impact.alerts.single, contains('同一地点'));
    expect(impact.steps.map((s) => s.task.id), ['集合', '进场']);
    expect(tasks[2].after, isEmpty);
  });

  test('ignore old projected collisions, report worsened overlaps and earlier moves', () {
    final tasks = [
      item('a', 500, duration: 60),
      item('b', 545, after: ['a'], transfer: 10),
      item('c', 566, duration: 30),
      item('d', 480),
    ];
    expect(ItineraryGraph(tasks).delay('a', 5).overlaps, isEmpty);
    expect(RippleForecast.compute(tasks, 'a', 480).overlaps.single.pair, (
      'a',
      'd',
    ));
    final pair = [item('a', 500), item('b', 508)];
    expect(
      ItineraryGraph(pair).delay('a', 3).overlaps.single.overlapMinutes,
      5,
    );
  });

  test('the last minute of the day is available for a point event', () {
    final tasks = [
      item('a', 1400),
      item('b', 1439, duration: 0, after: ['a']),
    ];
    expect(planner.analyze(tasks).latestStarts['a'], 1429);
    expect(delay(tasks, 30).alerts.single, contains('跨到次日'));
  });

  test('local search follows secondary conflicts and leaves unrelated old conflicts alone', () {
    final tasks = [
      item('旧甲', 100, timing: Timing.fixed),
      item('旧乙', 105, timing: Timing.fixed),
      item('集合', 500, duration: 30),
      item('进场', 530, after: ['集合']),
      item('购物', 560, duration: 20),
      item('课程', 580, timing: Timing.fixed),
    ];
    final result = planner.replanChange(tasks, '集合', 530, lockAnchor: true);
    expect(result.options, isNotEmpty);
    for (final option in result.options) {
      final revised = option.tasks;
      expect(revised.first, same(tasks.first));
      expect(revised[1], same(tasks[1]));
      expect(revised[2].start, 530);
      expect(revised[3].start, greaterThanOrEqualTo(560));
      expect(revised.last, same(tasks.last));
      expect(planner.analyze(revised).conflicts.single.pair, ('旧乙', '旧甲'));
    }
  });

  test(
    'incremental predictions match a full recomputation on shuffled DAGs',
    () {
      final random = Random(42);
      for (var i = 0; i < 80; i++) {
        final tasks = [
          for (var j = 0; j < 12; j++)
            item(
              '$j',
              400 + random.nextInt(180),
              after: [
                for (var k = 0; k < j; k++)
                  if (random.nextInt(4) == 0) '$k',
              ],
              transfer: random.nextInt(10),
              duration: random.nextInt(35),
            ),
        ]..shuffle(random);
        final start = tasks.first.start + random.nextInt(180) - 60;
        final result = RippleForecast.compute(tasks, tasks.first.id, start);
        final expected = planner.analyze([
          tasks.first.reschedule(start: start),
          ...tasks.skip(1),
        ]);
        final times = {
          ...planner.analyze(tasks).earliestStarts,
          for (final row in result.changes) row.task.id: row.after,
        };
        expect(times, expected.earliestStarts);
      }
    },
  );
}
