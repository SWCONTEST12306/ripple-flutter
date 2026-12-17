part of 'itinerary.dart';

/// A what-if uses the original deadlines even if the source is a reservation.
class RippleStep {
  const RippleStep({
    required this.task,
    required this.before,
    required this.after,
    required this.latest,
    required this.limit,
    this.cause,
    this.absorbedMinutes = 0,
  });

  final ItineraryTask task;
  final int before, after, latest, absorbedMinutes;
  final ItineraryTask? limit, cause;
  int get delta => after - before;
  int get slack => latest - after;
  bool get absorbed => delta == 0 && absorbedMinutes > 0;

  String get marginLabel {
    final target = limit == null ? '当天内完成' : '赶上「${limit!.title}」';
    if (slack < 0) return '要$target，还差 ${-slack} 分钟';
    if (slack == 0) return '刚好能$target，已无余量';
    return '要$target，还可晚 $slack 分钟';
  }
}

class RippleForecast {
  const RippleForecast._(
    this.changes,
    this.overlaps,
    this.affectedIds,
    this.sources,
  );

  /// Source first, then descendants in dependency order. Unchanged rows
  /// remain available to the graph, even beyond the absorption boundary.
  final List<RippleStep> changes;
  final List<TaskConflict> overlaps;
  final Set<String> affectedIds, sources;

  Iterable<RippleStep> get trace => changes.where(
    (row) => sources.contains(row.task.id) || row.delta != 0 || row.absorbed,
  );

  static RippleForecast compute(
    List<ItineraryTask> tasks,
    String id,
    int start, {
    PlanAnalysis? baseline,
  }) => simultaneous(tasks, {id: start}, baseline: baseline);

  /// All start changes use the same baseline. A downstream announcement
  /// constrains its own start even if another source also delays its parents.
  static RippleForecast simultaneous(
    List<ItineraryTask> tasks,
    Map<String, int> starts, {
    PlanAnalysis? baseline,
  }) {
    final plan = baseline ?? const Planner().analyze(tasks);
    final byId = {for (final task in tasks) task.id: task};
    if (!starts.keys.every(byId.containsKey)) {
      throw const FormatException('找不到变动行程。');
    }
    final original = plan.earliestStarts;
    final projected = Map.of(original);
    final changes = <RippleStep>[];
    final affected = starts.keys.toSet();
    for (final key in original.keys) {
      final source = starts.containsKey(key);
      if (!source && !starts.keys.any(plan._ancestors[key]!.contains)) continue;
      final task = byId[key]!;
      final before = original[key]!;
      var after = starts[key] ?? task.start;
      ItineraryTask? cause;
      int? latestArrival;
      // Only changed inputs transmit an effect. At a join, wait for the
      // latest arrival, never add the delays of parallel paths together.
      for (final parent in task.after) {
        final previous = byId[parent]!;
        final travel = previous.duration + task.transfer;
        final ready = projected[parent]! + travel;
        after = max(after, ready);
        if (projected[parent] == original[parent] ||
            (source && ready <= starts[key]!)) {
          continue;
        }
        final arrival = max(projected[parent]!, original[parent]!) + travel;
        if (latestArrival == null || arrival > latestArrival) {
          cause = previous;
          latestArrival = arrival;
        }
      }
      projected[key] = after;
      if (after != before) affected.add(key);
      final incoming = source || cause == null
          ? 0
          : projected[cause.id]! - original[cause.id]!;
      changes.add(
        RippleStep(
          task: task,
          before: before,
          after: after,
          latest: plan.latestStarts[key]!,
          limit: plan.limits[key],
          cause: cause,
          absorbedMinutes: max(0, incoming - max(0, after - before)),
        ),
      );
    }

    // Compare *both* projected schedules. A pre-existing overlap may already
    // be hidden by the original starts. Ignore unchanged or shorter collisions.
    Map<(String, String), TaskConflict> collisions(Map<String, int> times) {
      final rows = [
        for (final task in tasks)
          task.start == times[task.id]
              ? task
              : task.reschedule(start: times[task.id]),
      ];
      return {
        for (final issue in Planner._overlaps(rows, plan._ancestors))
          if (affected.contains(issue.task.id) ||
              affected.contains(issue.predecessor!.id))
            issue.pair: issue,
      };
    }

    final old = collisions(original);
    final overlaps = <TaskConflict>[];
    for (final entry in collisions(projected).entries) {
      final issue = entry.value;
      if (issue.overlapMinutes <= (old[entry.key]?.overlapMinutes ?? 0)) {
        continue;
      }
      overlaps.add(issue);
      affected.addAll([issue.task.id, issue.predecessor!.id]);
    }
    return RippleForecast._(
      List.unmodifiable(changes),
      List.unmodifiable(overlaps),
      Set.unmodifiable(affected),
      Set.unmodifiable(starts.keys),
    );
  }
}

extension OverlapDetails on TaskConflict {
  (String, String) get pair {
    final a = task.id, b = predecessor!.id;
    return a.compareTo(b) < 0 ? (a, b) : (b, a);
  }

  int get overlapMinutes =>
      min<int>(earliest, task.start + max<int>(1, task.duration)) - task.start;

  String get overlapLabel {
    final other = predecessor!;
    final shared = _sharedContext(task, other);
    final common = shared.people;
    final place = task.location.trim();
    return [
      '「${task.title}」与「${other.title}」重叠 $overlapMinutes 分钟',
      if (common.isNotEmpty) '共同参与人 ${common.join('、')}',
      if (shared.samePlace) '同一地点 $place',
    ].join(' · ');
  }
}
