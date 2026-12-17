import 'dart:io';
import 'dart:math';

import 'package:ripple_app/features/itinerary/itinerary.dart';

// Reproducible synthetic days. Same hard constraints, no exhibition specials.
void main() {
  const planner = Planner();
  for (final size in [4, 8, 12]) {
    final random = Random(1729 + size);
    final fastTimes = <int>[], exactTimes = <int>[];
    int optimal = 0,
        improved = 0,
        extra = 0,
        unknown = 0,
        feasible = 0,
        fast = 0,
        impossible = 0;
    for (var trial = 0; trial < 30; trial++) {
      final tasks = [
        for (var i = 0; i < size; i++)
          ItineraryTask(
            id: '$i',
            title: '$i',
            location: '',
            start: 540 + 30 * i + random.nextInt(31),
            duration: 20 + 5 * random.nextInt(4),
            timing: i % 5 == 4 ? Timing.fixed : Timing.flexible,
            after: i > 0 && random.nextBool() ? ['${i - 1}'] : [],
            transfer: 5,
          ),
      ];
      final t = Stopwatch()..start();
      final baseline = planner.analyze(tasks);
      if (baseline.conflicts.isEmpty) {
        trial--;
        continue;
      }
      final local = planner.options(tasks, baseline).firstOrNull;
      fastTimes.add(t.elapsedMicroseconds);
      if (local != null) fast++;
      t.reset();
      final result = DayOptimizer(tasks).solve();
      exactTimes.add(t.elapsedMicroseconds);
      switch (result.status) {
        case SolveStatus.infeasible:
          impossible++;
        case SolveStatus.interrupted:
          unknown++;
        case SolveStatus.feasible:
          feasible++;
        case SolveStatus.optimal:
          optimal++;
      }
      if (result.option == null) {
        if (local != null && result.status == SolveStatus.infeasible) {
          throw StateError('False infeasible');
        }
        continue;
      }
      if (local == null) {
        extra++;
        continue;
      }
      final offsets = [
        for (var i = 0; i < size; i++)
          (tasks[i].start - local.tasks[i].start).abs(),
      ];
      final count = offsets.where((o) => o != 0).length,
          total = offsets.reduce((a, b) => a + b);
      final cost = result.cost!;
      if (cost[0] < count || cost[0] == count && cost[1] < total) improved++;
      if (result.status == SolveStatus.optimal &&
          (cost[0] > count || cost[0] == count && cost[1] > total)) {
        throw StateError('Suboptimal');
      }
    }
    fastTimes.sort();
    exactTimes.sort();
    int median(List<int> values) => ((values[14] + values[15]) / 2).round();
    stdout.writeln(
      'n=$size local=$fast optimal=$optimal feasible=$feasible infeasible=$impossible unknown=$unknown extra=$extra improved=$improved median-us=${median(fastTimes)}/${median(exactTimes)} max-us=${exactTimes.last}',
    );
  }
}
