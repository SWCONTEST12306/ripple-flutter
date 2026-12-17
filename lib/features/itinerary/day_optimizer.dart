part of 'itinerary.dart';

enum SolveStatus { optimal, feasible, infeasible, interrupted }

class DaySolution {
  const DaySolution(this.status, this.option, this.visited, this.cost);
  final SolveStatus status;
  final ReplanOption? option;
  final int visited;
  final List<int>? cost;

  String get summary => switch (status) {
    SolveStatus.optimal => '已证明全日最优',
    SolveStatus.feasible => '达到搜索上限，已找到可行方案',
    SolveStatus.infeasible => '保留原预约、时长和依赖时，全日无解',
    SolveStatus.interrupted => '达到搜索上限，尚未找到可行方案',
  };
}

typedef _Arc = ({int from, int to, int gap});
typedef _Box = ({List<int> lo, List<int> hi, List<_Arc> edges});

/// Exact integer branch-and-bound for one day. Only flexible start minutes
/// are decision variables. No task can be dropped or shortened.
class DayOptimizer {
  const DayOptimizer(
    this.tasks, {
    this.minimumStarts = const {},
    this.locked = const {},
    this.nodeLimit = 20000,
    this.timeLimit = const Duration(milliseconds: 700),
  });
  final List<ItineraryTask> tasks;
  final Map<String, int> minimumStarts;
  final Set<String> locked;
  final int nodeLimit;
  final Duration timeLimit;

  DaySolution solve() {
    const planner = Planner();
    final timer = Stopwatch()..start();
    final plan = planner.analyze(tasks);
    final ids = {for (final (i, t) in tasks.indexed) t.id: i};
    final originals = {for (final t in tasks) t.id: t};
    if (!minimumStarts.keys.every(ids.containsKey) ||
        !locked.every(minimumStarts.containsKey) ||
        tasks.any((t) => t.duration < 0 || t.transfer < 0)) {
      throw const FormatException('请核对变动行程、时长和转场时间。');
    }
    final lo = <int>[], hi = <int>[], edges = <_Arc>[];
    for (final (i, t) in tasks.indexed) {
      final fixed = t.timing != Timing.flexible;
      final bound = minimumStarts[t.id] ?? 0;
      lo.add(max(max(0, bound), fixed ? t.start : 0));
      hi.add(
        min(
          plan.latestStarts[t.id]!,
          locked.contains(t.id) ? bound : minutesPerDay - 1,
        ),
      );
      for (final p in t.after) {
        edges.add((
          from: ids[p]!,
          to: i,
          gap: originals[p]!.duration + t.transfer,
        ));
      }
    }
    final stack = <_Box>[(lo: lo, hi: hi, edges: edges)];
    var visited = 0;
    List<int>? bestCost;
    List<ItineraryTask>? best;

    bool improves(List<int> cost) {
      final incumbent = bestCost;
      if (incumbent == null) return true;
      for (var k = 0; k < cost.length; k++) {
        if (cost[k] != incumbent[k]) return cost[k] < incumbent[k];
      }
      return false;
    }

    while (stack.isNotEmpty &&
        visited < nodeLimit &&
        timer.elapsed < timeLimit) {
      final box = stack.removeLast();
      visited++;
      if (!_tighten(box)) continue;
      // Each coordinate is individually closest to its original start.
      // Its cost vector bounds every assignment in this box from below.
      final x = [
        for (final (i, t) in tasks.indexed) t.start.clamp(box.lo[i], box.hi[i]),
      ];
      final candidate = [
        for (final (i, t) in tasks.indexed)
          t.start == x[i] ? t : t.reschedule(start: x[i]),
      ];
      final cost = planner._replanCost(originals, candidate);
      if (!improves(cost)) continue;

      // A disjoint set of violated pairs yields an additive lower bound.
      // At least one endpoint must move. Because x is the nearest point
      // in its interval, every extra minute increases absolute deviation.
      if (bestCost != null) {
        final bound = List.of(cost);
        final used = <int>{};
        void requireMove(int i, int j, int distance) {
          if (distance <= 0 || used.contains(i) || used.contains(j)) return;
          used.addAll([i, j]);
          if (x[i] == tasks[i].start && x[j] == tasks[j].start) bound[0]++;
          bound[1] += distance;
        }

        for (final edge in box.edges) {
          requireMove(edge.from, edge.to, x[edge.from] + edge.gap - x[edge.to]);
        }
        for (final clash in Planner._overlaps(candidate, plan._ancestors)) {
          final i = ids[clash.predecessor!.id]!, j = ids[clash.task.id]!;
          requireMove(
            i,
            j,
            min<int>(
              clash.earliest - x[j],
              x[j] + max<int>(1, tasks[j].duration) - x[i],
            ),
          );
        }
        if (!improves(bound)) continue;
      }
      final violation = box.edges
          .where((e) => x[e.from] + e.gap > x[e.to])
          .firstOrNull;
      if (violation != null) {
        // Split the predecessor into disjoint integer intervals. In the
        // upper half the successor must also be later by at least gap.
        final i = violation.from, j = violation.to;
        // First separate keeping a task unchanged from moving it. Once
        // both starts have moved, bisect the remaining disagreement.
        final cut = x[i] == tasks[i].start
            ? x[i] - 1
            : x[j] == tasks[j].start
            ? x[j] - violation.gap
            : ((x[i] + x[j] - violation.gap - 1) / 2).floor();
        final early = (
          lo: List.of(box.lo),
          hi: List.of(box.hi)..[i] = cut,
          edges: box.edges,
        );
        final late = (
          lo: List.of(box.lo)..[i] = cut + 1,
          hi: List.of(box.hi),
          edges: box.edges,
        );
        if (tasks[i].priority.index <= tasks[j].priority.index) {
          stack.addAll([early, late]);
        } else {
          stack.addAll([late, early]);
        }
        continue;
      }

      final overlap = Planner._overlaps(candidate, plan._ancestors).firstOrNull;
      if (overlap != null) {
        final a = ids[overlap.predecessor!.id]!, b = ids[overlap.task.id]!;
        // Every collision-free schedule has one of these two orders.
        for (final (i, j) in [(b, a), (a, b)]) {
          stack.add((
            lo: List.of(box.lo),
            hi: List.of(box.hi),
            edges: [
              ...box.edges,
              (from: i, to: j, gap: max(1, tasks[i].duration)),
            ],
          ));
        }
        continue;
      }
      best = candidate;
      bestCost = cost;
    }

    final status = stack.isEmpty
        ? best == null
              ? SolveStatus.infeasible
              : SolveStatus.optimal
        : best == null
        ? SolveStatus.interrupted
        : SolveStatus.feasible;
    if (best == null) return DaySolution(status, null, visited, null);
    if (planner.analyze(best).conflicts.isNotEmpty) {
      throw StateError('优化结果未通过日程校验');
    }
    final cost = List<int>.unmodifiable(bestCost!);
    final option = ReplanOption(
      status == SolveStatus.optimal ? '全日最优方案' : '全日可行方案',
      '调整 ${cost[0]} 项，开始时间共偏移 ${cost[1]} 分钟。保留预约、固定时间和时长。',
      List.unmodifiable(best),
    );
    return DaySolution(status, option, visited, cost);
  }

  // Difference constraints. A change after n passes indicates a positive
  // cycle. Both bounds propagate, including new disjunctive ordering edges.
  static bool _tighten(_Box box) {
    final (:lo, :hi, :edges) = box;
    for (var i = 0; i < lo.length; i++) {
      if (lo[i] > hi[i]) return false;
    }
    for (var pass = 0; pass < lo.length; pass++) {
      var changed = false;
      for (final e in edges) {
        final i = e.from, j = e.to;
        if (lo[i] + e.gap > hi[j]) return false;
        if (lo[j] < lo[i] + e.gap) {
          lo[j] = lo[i] + e.gap;
          changed = true;
        }
        if (hi[i] > hi[j] - e.gap) {
          hi[i] = hi[j] - e.gap;
          changed = true;
        }
      }
      if (!changed) return true;
    }
    return lo.isEmpty;
  }
}
