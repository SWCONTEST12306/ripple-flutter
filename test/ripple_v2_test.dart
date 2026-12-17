import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';

ItineraryTask event(
  String id,
  int start, {
  int duration = 10,
  List<String> after = const [],
  Timing timing = Timing.flexible,
  int transfer = 0,
  TaskPriority priority = TaskPriority.normal,
  List<String> people = const [],
  String location = '',
}) => ItineraryTask(
  id: id,
  title: id,
  start: start,
  duration: duration,
  timing: timing,
  after: after,
  transfer: transfer,
  priority: priority,
  people: people,
  location: location,
);

void main() {
  test('independent sources at a join use joint probability, not a sum', () {
    final tasks = [
      event('A', 500),
      event('B', 510),
      event('C', 530, after: ['A', 'B'], timing: Timing.reservation),
    ];
    final report = RippleScenarios.evaluate(tasks, const {
      'A': DelaySource(40, percent: 50),
      'B': DelaySource(20, percent: 50),
    });
    expect(report.scenarioCount, 4);
    expect(report.conflictProbability, .75);
    expect(report.risks['C']!.probability, .75);
    expect(report.risks['C']!.expectedMinutes, 12.5);
    expect(report.allActive.changes.last.after, 550);
    expect(tasks.first.start, 500);
  });

  test('an overlap possible only in a subset still contributes to risk', () {
    final tasks = [event('A', 500), event('B', 520)];
    final result = RippleScenarios.evaluate(tasks, const {
      'A': DelaySource(20, percent: 50),
      'B': DelaySource(20, percent: 50),
    });
    expect(result.allActive.overlaps, isEmpty);
    expect(result.collisions[('A', 'B')], .25);
    expect(result.conflictProbability, .25);
  });

  test(
    'related sources share a baseline and cannot add the same minutes twice',
    () {
      final tasks = [
        event('A', 500),
        event('B', 510, after: ['A']),
        event('C', 530, after: ['B']),
      ];
      final result = RippleScenarios.evaluate(tasks, const {
        'A': DelaySource(30),
        'B': DelaySource(20),
      });
      expect(result.scenarioCount, 1);
      expect(result.allActive.changes.map((r) => r.after), [530, 540, 550]);
      expect(result.risks['C']!.expectedMinutes, 20);
    },
  );

  test('adjusting people and place weights affects reminders only', () {
    final tasks = [
      event('A', 500, people: ['小明'], location: '图书馆'),
      event('B', 530, people: [' 小明 '], location: ' 图书馆 '),
      event('C', 550, people: ['小明']),
    ];
    const inputs = {'A': DelaySource(10, percent: 50)};
    final result = RippleScenarios.evaluate(tasks, inputs);
    expect(result.context.first.score, closeTo(.25, 1e-9));
    expect(result.context.last.score, closeTo(.075, 1e-9));
    expect(result.allActive.affectedIds, {'A'});
    final muted = RippleScenarios.evaluate(
      tasks,
      inputs,
      peopleWeight: 0,
      placeWeight: 0,
    );
    expect(muted.context, isEmpty);
    expect(muted.conflictProbability, result.conflictProbability);
    expect(muted.risks, result.risks);
  });

  test('enumeration caps at 32 scenarios and validates inputs', () {
    final tasks = [for (var i = 0; i < 6; i++) event('$i', 500 + i * 30)];
    final sources = {
      for (var i = 0; i < 5; i++) '$i': const DelaySource(15, percent: 50),
    };
    expect(RippleScenarios.evaluate(tasks, sources).scenarioCount, 32);
    expect(
      () => RippleScenarios.evaluate(tasks, {
        ...sources,
        '5': const DelaySource(5),
      }),
      throwsArgumentError,
    );
    expect(
      () => RippleScenarios.evaluate(tasks, {
        '0': const DelaySource(10, percent: 110),
      }),
      throwsArgumentError,
    );
  });

  test('solver distinguishes a proven result from both cutoff outcomes', () {
    final tasks = [event('A', 530, timing: Timing.fixed), event('B', 530)];
    final early = DayOptimizer(tasks, nodeLimit: 1).solve();
    expect(early.status, SolveStatus.interrupted);
    expect(early.option, isNull);
    final partial = DayOptimizer(tasks, nodeLimit: 2).solve();
    expect(partial.status, SolveStatus.feasible);
    expect(partial.option, isNotNull);
    final proven = DayOptimizer(tasks).solve();
    expect(proven.status, SolveStatus.optimal);
    expect(proven.cost!.take(2), [1, 10]);
    expect(
      DayOptimizer(
        tasks,
        minimumStarts: const {'B': 530},
        locked: const {'B'},
      ).solve().status,
      SolveStatus.infeasible,
    );
  });

  test('exact search respects all source bounds, transfer, reservation and priority', () {
    final tasks = [
      event('A', 500),
      event('B', 510, after: ['A'], transfer: 5),
      event('C', 560, timing: Timing.reservation, after: ['B']),
    ];
    final result = DayOptimizer(
      tasks,
      minimumStarts: const {'A': 520, 'B': 530},
    ).solve();
    expect(result.status, SolveStatus.optimal);
    expect(result.option!.tasks.map((t) => t.start), [520, 535, 560]);
    final priority = DayOptimizer([
      event('a', 550, priority: TaskPriority.high),
      event('b', 550, priority: TaskPriority.low),
    ]).solve();
    expect(priority.option!.tasks.first.start, 550);
    expect(priority.cost!.take(2), [1, 10]);
  });

  test('an upstream shift can save a fixed commitment which forward-only repair misses', () {
    final tasks = [
      event('A', 500, duration: 30),
      event('B', 520, timing: Timing.fixed, after: ['A']),
    ];
    const planner = Planner();
    expect(planner.options(tasks, planner.analyze(tasks)), isEmpty);
    final result = DayOptimizer(tasks).solve();
    expect(result.status, SolveStatus.optimal);
    expect(result.option!.tasks.first.start, 490);
    expect(result.option!.tasks.last.start, 520);
  });

  test('exact results match independent exhaustive enumeration on 120 small schedules', () {
    final rng = Random(1729);
    for (var sample = 0; sample < 120; sample++) {
      final linked = rng.nextBool();
      final tasks = [
        for (var i = 0; i < 3; i++)
          event(
            '$i',
            1432 + rng.nextInt(7),
            duration: 1 + rng.nextInt(3),
            priority: TaskPriority.values[i],
            timing: i == 2 && rng.nextBool() ? Timing.fixed : Timing.flexible,
            after: i == 1 && linked ? ['0'] : [],
            transfer: i == 1 && linked ? rng.nextInt(2) : 0,
          ),
      ];
      final bounds = {for (final t in tasks) t.id: 1432 + rng.nextInt(2)};
      List<int>? best;
      for (var a = 1432; a < 1440; a++) {
        for (var b = 1432; b < 1440; b++) {
          for (var c = 1432; c < 1440; c++) {
            final x = [a, b, c];
            var valid = true;
            for (var i = 0; i < 3; i++) {
              final t = tasks[i];
              if (x[i] < bounds[t.id]! ||
                  x[i] + t.duration > 1440 ||
                  (t.timing == Timing.fixed && t.start != x[i])) {
                valid = false;
              }
              for (var j = 0; j < i; j++) {
                if (x[i] < x[j] + tasks[j].duration &&
                    x[j] < x[i] + t.duration) {
                  valid = false;
                }
              }
            }
            if (!valid ||
                (linked && a + tasks[0].duration + tasks[1].transfer > b)) {
              continue;
            }
            final offsets = [
              for (var i = 0; i < 3; i++) (x[i] - tasks[i].start).abs(),
            ];
            final cost = [
              offsets.where((v) => v != 0).length,
              offsets.reduce((a, b) => a + b),
              0,
              ...offsets,
            ];
            final previous = best;
            if (previous == null) {
              best = cost;
              continue;
            }
            for (var i = 0; i < cost.length; i++) {
              if (cost[i] == previous[i]) continue;
              if (cost[i] < previous[i]) best = cost;
              break;
            }
          }
        }
      }
      final result = DayOptimizer(tasks, minimumStarts: bounds).solve();
      expect(
        result.status,
        best == null ? SolveStatus.infeasible : SolveStatus.optimal,
        reason: 'sample $sample',
      );
      expect(result.cost, best, reason: 'sample $sample');
    }
  });
}
