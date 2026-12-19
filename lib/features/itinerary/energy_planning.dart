part of 'itinerary.dart';

enum EnergyStrategy {
  balanced('智能均衡'),
  stable('稳定优先'),
  energy('精力优先');

  const EnergyStrategy(this.label);
  final String label;
}

/// One day and one fixed feedback snapshot for every candidate in a comparison.
class EnergyInput {
  const EnergyInput(
    this.profile,
    this.feedback, {
    this.from = 0,
    this.fallback = false,
    this.specific = const {},
    this.memory = const EnergyMemory(),
  });
  final EnergyProfile profile;
  final Map<int, EnergyMood> feedback;
  final int from;
  final bool fallback;
  final Map<EnergyAxis, Map<int, EnergyMood>> specific;
  final EnergyMemory memory;

  EnergyEvaluation evaluate(List<ItineraryTask> tasks) {
    final curve = EnergyForecast(
      profile,
      tasks,
      feedback,
      assessFrom: from,
      specific: specific,
      memory: memory,
    );
    final scores = <String, int>{};
    var missing = 0, weighted = 0, streak = 0, longest = 0, minimum = 100;
    final heavy = [
      for (final _ in EnergyAxis.values) List.filled(minutesPerDay, false),
    ];
    for (final task in tasks) {
      if (task.energy.resting || task.duration == 0) continue;
      final start = max(from, task.start), end = min(task.end, minutesPerDay);
      if (start >= end) continue;
      int low = 100;
      final weight = switch (task.priority) {
        TaskPriority.high => 3,
        TaskPriority.normal => 2,
        TaskPriority.low => 1,
      };
      for (var t = start; t < end; t++) {
        final value = curve.forTask(t, task.energy);
        low = min(low, value);
        if (task.energy.load == EnergyLevel.high) {
          for (final axis in EnergyAxis.values) {
            if (task.energy.costFor(axis) == EnergyLevel.high.cost) {
              heavy[axis.index][t] = true;
            }
          }
        }
        final gap = task.energy.requiredEnergy - value;
        if (gap > 0) {
          missing++;
          weighted += gap * weight;
        }
      }
      scores[task.id] = low;
      minimum = min(minimum, low);
    }
    for (final channel in heavy) {
      streak = 0;
      for (final busy in channel) {
        streak = busy ? streak + 1 : 0;
        longest = max(streak, longest);
      }
    }
    return EnergyEvaluation(
      curve,
      scores,
      missing,
      weighted,
      longest,
      scores.isEmpty ? null : minimum,
    );
  }

  /// Propagate through the whole day, even beyond a time buffer, including
  /// tasks unrelated in the DAG. Project both sides using the same rules.
  EnergyChange projection(
    List<ItineraryTask> tasks,
    PlanAnalysis original,
    Map<String, int> starts, {
    Map<String, int> durations = const {},
  }) {
    List<ItineraryTask> earliest(List<ItineraryTask> rows, PlanAnalysis plan) =>
        [
          for (final task in rows)
            task.reschedule(start: plan.earliestStarts[task.id]),
        ];
    final before = earliest(tasks, original);
    final updated = [
      for (final t in tasks)
        t.reschedule(start: starts[t.id], duration: durations[t.id]),
    ];
    final after = earliest(updated, const Planner().analyze(updated));
    return EnergyChange(evaluate(before), evaluate(after), after);
  }
}

class EnergyEvaluation {
  const EnergyEvaluation(
    this.curve,
    this.low,
    this.shortMinutes,
    this.gap,
    this.longest,
    this.minimum,
  );
  final EnergyForecast curve;
  final Map<String, int> low;
  // shortMinutes counts task-minutes. gap integrates positive deficits only.
  final int shortMinutes, gap, longest;
  final int? minimum;
  int get penalty => gap + max(0, longest - 60) * 12;
  int? breakBefore(int start, {required int from}) {
    int run = 0;
    for (
      int t = min(start, minutesPerDay) - 1;
      t >= from && t >= start - 120;
      t--
    ) {
      run = curve._available[t] ? run + 1 : 0;
      if (run == 15) return t;
    }
    return null;
  }
}

class EnergyChange {
  const EnergyChange(this.before, this.after, this.tasks);
  final EnergyEvaluation before, after;
  final List<ItineraryTask> tasks;
  Set<String> get added => after.curve.risks
      .map((r) => r.task.id)
      .toSet()
      .difference(before.curve.risks.map((r) => r.task.id).toSet());
  List<ItineraryTask> get changed => [
    for (final t in tasks)
      if (before.low[t.id] != after.low[t.id]) t,
  ]..sort((a, b) => a.start.compareTo(b.start));
  bool get crossesDay =>
      tasks.any((t) => t.start >= minutesPerDay || t.end > minutesPerDay);
}

class EnergyChoice {
  EnergyChoice(this.option, this.evaluation, this.cost);
  final ReplanOption option;
  final EnergyEvaluation evaluation;
  final List<int> cost;
  int get disruption =>
      cost[0] * 180 + cost[1] * 3 + cost[2] * 120 + cost[3] * 2 + cost[4];
  int compare(EnergyChoice b, EnergyStrategy strategy) {
    final primary = switch (strategy) {
      EnergyStrategy.balanced => (evaluation.penalty + disruption).compareTo(
        b.evaluation.penalty + b.disruption,
      ),
      EnergyStrategy.energy => evaluation.penalty.compareTo(
        b.evaluation.penalty,
      ),
      EnergyStrategy.stable => 0,
    };
    if (primary != 0) return primary;
    for (var i = 0; i < cost.length; i++) {
      if (cost[i] != b.cost[i]) return cost[i].compareTo(b.cost[i]);
    }
    return evaluation.penalty.compareTo(b.evaluation.penalty);
  }
}

/// Bounded neighbourhood search *after* time feasibility. Never reuse the
/// time solver's optimality certificate for an energy objective.
class EnergySearch {
  EnergySearch(
    this.original,
    this.input, {
    this.minimumStarts = const {},
    this.locked = const {},
  });
  final List<ItineraryTask> original;
  final EnergyInput input;
  final Map<String, int> minimumStarts;
  final Set<String> locked;
  late final _byId = {for (final t in original) t.id: t};
  static const _planner = Planner();
  EnergyChoice score(ReplanOption option) => EnergyChoice(
    option,
    input.evaluate(option.tasks),
    _planner._replanCost(_byId, option.tasks),
  );

  List<ReplanOption> alternatives(ReplanOption seed, {int limit = 160}) {
    final base = score(seed);
    if (limit <= 0 ||
        base.evaluation.penalty == 0 ||
        seed.tasks.any(
          (t) =>
              t.start < (minimumStarts[t.id] ?? 0) ||
              t.start != _byId[t.id]!.start &&
                  (t.start < input.from || _byId[t.id]!.start < input.from) ||
              locked.contains(t.id) &&
                  t.start != (minimumStarts[t.id] ?? _byId[t.id]!.start),
        ) ||
        _planner.analyze(seed.tasks).conflicts.isNotEmpty) {
      return [];
    }
    final seen = <String>{};
    final results = <EnergyChoice>[];
    var attempts = 0, evaluated = 0;
    bool canMove(ItineraryTask t) =>
        t.timing == Timing.flexible &&
        !locked.contains(t.id) &&
        t.start >= input.from &&
        _byId[t.id]!.start >= input.from;
    bool allowed(ItineraryTask t, int start) {
      if (!canMove(t) ||
          start < max(input.from, minimumStarts[t.id] ?? 0) ||
          start >= minutesPerDay ||
          start + t.duration > minutesPerDay) {
        return false;
      }
      final p = input.profile;
      return p.awake(start) &&
          (start - p.wake) % minutesPerDay + t.duration <= p.span;
    }

    // Each subsequent pass can move one more task or swap a pair.
    void explore(EnergyChoice parent, int budget) {
      final rows = parent.option.tasks;
      final risky = parent.evaluation.curve.risks.map((r) => r.task.id).toSet();
      final movable = rows.where(canMove).toList();
      int order(ItineraryTask t) => risky.contains(t.id)
          ? 0
          : t.energy.load == EnergyLevel.high
          ? 1
          : t.energy.resting
          ? 2
          : 3;
      movable.sort((a, b) {
        final cmp = order(a).compareTo(order(b));
        return cmp == 0 ? a.start.compareTo(b.start) : cmp;
      });
      final targets = movable.where((t) => t.duration > 0).take(12).toList();
      final stopAt = evaluated + budget;
      bool exhausted() => evaluated >= stopAt || attempts >= limit * 16;
      void offer(Map<String, int> moves) {
        if (exhausted()) return;
        attempts++;
        final next = [
          for (final t in rows)
            if (moves.containsKey(t.id))
              t.reschedule(start: moves[t.id])
            else
              t,
        ];
        final key = next.map((t) => t.start).join(',');
        if (!seen.add(key) || _planner.analyze(next).conflicts.isNotEmpty) {
          return;
        }
        final cost = _planner._replanCost(_byId, next);
        if (cost.first == 0) return;
        evaluated++;
        final evaluation = input.evaluate(next);
        if (evaluation.penalty >= base.evaluation.penalty) return;
        results.add(
          EnergyChoice(ReplanOption('精力调整', '', next), evaluation, cost),
        );
      }

      // Try swaps first, so a full calendar can still be improved.
      for (final a in targets.take(5)) {
        for (final b in movable) {
          if (exhausted()) return;
          if (b.duration > 0 &&
              a.id != b.id &&
              allowed(a, b.start) &&
              allowed(b, a.start)) {
            offer({a.id: b.start, b.id: a.start});
          }
        }
      }
      // Interleave nearby slots and high-energy windows across tasks.
      final slots = <List<int>>[];
      for (final t in targets) {
        final starts = <int>{
          for (var i = 1; i <= 4; i++) ...[t.start + i * 15, t.start - i * 15],
          for (final other in rows) ...[other.end, other.start - t.duration],
          for (int i = 0; i < minutesPerDay; i += 15) i,
        }.where((s) => s != t.start && allowed(t, s)).toList();
        int rank(int s) {
          final level = parent.evaluation.curve.forTask(s, t.energy);
          return (s - t.start).abs() +
              max(0, t.energy.requiredEnergy - level) * 15;
        }

        starts.sort((a, b) => rank(a).compareTo(rank(b)));
        slots.add(starts);
      }
      for (var n = 0; slots.any((list) => list.length > n); n++) {
        for (final (i, t) in targets.indexed) {
          if (exhausted()) return;
          if (n < slots[i].length) offer({t.id: slots[i][n]});
        }
      }
    }

    explore(base, max(1, limit * 2 ~/ 3));
    if (results.isEmpty) return [];
    results.sort((a, b) => a.compare(b, EnergyStrategy.energy));
    explore(results.first, limit - evaluated);
    final chosen = <EnergyChoice>{};
    for (final strategy in EnergyStrategy.values) {
      results.sort((a, b) => a.compare(b, strategy));
      chosen.add(results.first);
    }
    return [
      for (final c in chosen)
        ReplanOption(
          c.cost.first == 1
              ? _singleTitle(c.option.tasks)
              : '调整 ${c.cost.first} 项行程',
          '开始时间共偏移 ${c.cost[1]} 分钟，保留预约和前置关系。',
          List.unmodifiable(c.option.tasks),
        ),
    ];
  }

  String _singleTitle(List<ItineraryTask> tasks) {
    final moved = tasks.where((t) => _byId[t.id]!.start != t.start).firstOrNull;
    return moved == null
        ? '调整行程时长'
        : '${moved.title}改到 ${clockTime(moved.start)}';
  }
}
