import 'package:flutter_test/flutter_test.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_preview.dart';

ItineraryTask _task(
  String id,
  int start,
  int duration, {
  List<String> after = const [],
  int transfer = 0,
  Timing timing = Timing.flexible,
}) => ItineraryTask(
  id: id,
  title: id,
  start: start,
  duration: duration,
  location: '',
  timing: timing,
  after: after,
  transfer: transfer,
);

void main() {
  const planner = Planner();

  // A fixed event overlaps the flexible task, so the task must leave the day.
  List<ReplanOption> move(
    ItineraryTask task, {
    List<ItineraryTask> nextDay = const [],
    EnergyProfile profile = const EnergyProfile(),
  }) {
    final tasks = [
      _task('固定活动', task.start, 60, timing: Timing.fixed),
      task,
    ];
    return planner.nextDayOptions(
      tasks,
      planner.analyze(tasks),
      nextDay,
      profile: profile,
    );
  }

  int startOf(ReplanOption option, String id) =>
      option.tasks.firstWhere((task) => task.id == id).start - minutesPerDay;

  test('keeps the same time on the next day when it is free', () {
    expect(startOf(move(_task('复习', 14 * 60, 60)).single, '复习'), 14 * 60);
  });

  test('a late task moves to the last slot before sleep', () {
    final option = move(_task('复习', 22 * 60 + 30, 60)).single;
    expect(startOf(option, '复习'), 22 * 60);
  });

  test('an early task moves to the wake time', () {
    final option = move(_task('复习', 5 * 60, 60)).single;
    expect(startOf(option, '复习'), 7 * 60);
  });

  test('never uses the night when the waking hours are full', () {
    final busy = [_task('全天活动', 7 * 60, 16 * 60, timing: Timing.fixed)];
    expect(move(_task('复习', 14 * 60, 60), nextDay: busy), isEmpty);
  });

  test('takes the nearest free waking slot around next day tasks', () {
    final busy = [_task('上课', 13 * 60, 3 * 60, timing: Timing.fixed)];
    final option = move(_task('复习', 14 * 60, 60), nextDay: busy).single;
    expect(startOf(option, '复习'), anyOf(12 * 60, 16 * 60));
  });

  test('respects a sleep time after midnight', () {
    const owl = EnergyProfile(wake: 10 * 60, sleep: 2 * 60);
    final late = move(_task('复习', 23 * 60, 60), profile: owl).single;
    expect(startOf(late, '复习'), 23 * 60);
    final early = move(_task('复习', 8 * 60, 60), profile: owl).single;
    expect(startOf(early, '复习'), 10 * 60);
  });

  test('tells the user which links are dropped', () {
    final tasks = [
      _task('组会', 9 * 60, 60),
      _task('写报告', 11 * 60, 60, after: ['组会'], transfer: 10),
    ];
    ReplanOption option(ItineraryTask moved) =>
        ReplanOption('', '', [tasks.first, moved]);
    expect(
      nextDayNotices(
        tasks,
        option(
          tasks.last.reschedule(
            start: minutesPerDay + 11 * 60,
            after: const [],
            transfer: 0,
          ),
        ),
      ),
      ['「写报告」移到次日后，会解除与「组会」的前后关系，并清除 10 分钟转场时间。'],
    );
    // Same-day changes keep their links and need no notice.
    expect(
      nextDayNotices(tasks, option(tasks.last.reschedule(start: 12 * 60))),
      isEmpty,
    );
  });
}
