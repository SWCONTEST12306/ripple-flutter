import 'dart:collection';

import 'itinerary.dart';

typedef Dependency = ({String from, String to, int slack});
typedef DelayChange = ({ItineraryTask task, int before, int after});

/// Only explicit dependencies affect the planner. People and places are
/// indices over this day's tasks, never implicit scheduling constraints.
class ItineraryGraph {
  ItineraryGraph(List<ItineraryTask> tasks)
    : ordered = [...tasks]..sort(_byTime),
      analysis = const Planner().analyze(tasks) {
    for (final task in ordered) {
      byId[task.id] = task;
      children[task.id] = [];
      for (final person in task.people) {
        _index(people, person, task);
      }
      _index(places, task.location, task);
    }
    for (final task in ordered) {
      for (final id in task.after.toSet()) {
        children[id]!.add(task.id);
        edges.add((
          from: id,
          to: task.id,
          slack:
              task.start -
              analysis.earliestStarts[id]! -
              byId[id]!.duration -
              task.transfer,
        ));
      }
    }
    for (final issue in analysis.conflicts) {
      conflicts.add(issue.task.id);
      if (issue.issue == TaskIssue.overlap) {
        conflicts.add(issue.predecessor!.id);
      }
    }
  }

  final List<ItineraryTask> ordered;
  final PlanAnalysis analysis;
  final byId = <String, ItineraryTask>{};
  final children = <String, List<String>>{};
  final edges = <Dependency>[];
  final conflicts = <String>{};
  final people = _groups();
  final places = _groups();

  static Map<String, List<ItineraryTask>> _groups() =>
      LinkedHashMap<String, List<ItineraryTask>>(
        equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
        hashCode: (a) => a.toLowerCase().hashCode,
      );

  static int _byTime(ItineraryTask a, ItineraryTask b) =>
      a.start != b.start ? a.start.compareTo(b.start) : a.id.compareTo(b.id);

  static void _index(
    Map<String, List<ItineraryTask>> index,
    String label,
    ItineraryTask task,
  ) {
    final name = label.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (name.isEmpty) return;
    final items = index.putIfAbsent(name, () => []);
    if (items.isEmpty || items.last.id != task.id) items.add(task);
  }

  Set<String> reachable(String id, {bool upstream = false}) {
    final seen = <String>{};
    final queue = [id];
    for (var i = 0; i < queue.length; i++) {
      final next = upstream ? byId[queue[i]]!.after : children[queue[i]]!;
      for (final other in next) {
        if (seen.add(other)) queue.add(other);
      }
    }
    return seen;
  }

  /// Keep independent chains together, and put merges after every parent.
  /// Isolated tasks share rows of two to keep the mobile canvas narrow.
  late final List<List<ItineraryTask>> rows = _layoutRows();

  List<List<ItineraryTask>> _layoutRows() {
    final seen = <String>{};
    final result = <List<ItineraryTask>>[];
    final isolated = <ItineraryTask>[];
    final depths = <String, int>{};
    int depth(String id) =>
        depths[id] ??= byId[id]!.after.fold<int>(0, (d, parent) {
          final next = depth(parent) + 1;
          return next > d ? next : d;
        });
    for (final task in ordered) {
      if (!seen.add(task.id)) continue;
      if (task.after.isEmpty && children[task.id]!.isEmpty) {
        isolated.add(task);
        continue;
      }
      final group = [task];
      final levels = <int, List<ItineraryTask>>{};
      for (var i = 0; i < group.length; i++) {
        final item = group[i];
        (levels[depth(item.id)] ??= []).add(item);
        for (final other in [...item.after, ...children[item.id]!]) {
          if (seen.add(other)) group.add(byId[other]!);
        }
      }
      for (var i = 0; i < levels.length; i++) {
        result.add(levels[i]!..sort(_byTime));
      }
    }
    for (var i = 0; i < isolated.length; i += 2) {
      result.add(isolated.skip(i).take(2).toList());
    }
    return result;
  }

  String describe(ItineraryTask task) {
    if (task.after.isEmpty) {
      final count = reachable(task.id).length;
      return count == 0 ? '独立行程' : '有 $count 项后续行程';
    }
    final previous = task.after
        .map((id) => '${clockTime(byId[id]!.start)} ${byId[id]!.title}')
        .join('、');
    return '在 $previous 之后开始';
  }

  /// Matching a place or a person is evidence to review, never a new edge.
  String? sharedContext(ItineraryTask task, ItineraryTask other) {
    final names = [
      for (final group in people.entries)
        if (group.value.contains(task) && group.value.contains(other))
          group.key,
    ];
    final samePlace = places.values.any(
      (items) => items.contains(task) && items.contains(other),
    );
    if (names.isEmpty && !samePlace) return null;
    return [
      if (names.isNotEmpty) '共同参与人 ${names.join('、')}',
      if (samePlace) '同一地点',
    ].join(' · ');
  }

  /// A read-only what-if. Compare with the current earliest times, so an
  /// existing conflict is not counted as a consequence of this delay.
  ({List<DelayChange> changes, List<TaskConflict> overlaps}) delay(
    String id,
    int minutes,
  ) {
    final revised = const Planner().analyze([
      for (final task in ordered)
        task.id == id ? task.reschedule(start: task.start + minutes) : task,
    ]);
    final scope = reachable(id)..add(id);
    final changes = <DelayChange>[
      for (final task in rows.expand((row) => row))
        if (scope.contains(task.id))
          (
            task: task,
            before: analysis.earliestStarts[task.id]!,
            after: revised.earliestStarts[task.id]!,
          ),
    ];
    // Check the resulting time windows too. A shifted successor can run into
    // an unrelated appointment even when the source has no overlap itself.
    final shifted = changes
        .where((change) => change.after > change.before)
        .map((change) => change.task.id)
        .toSet();
    final projected = const Planner().analyze([
      for (final item in ordered)
        item.reschedule(start: revised.earliestStarts[item.id]!),
    ]);
    final overlaps = projected.conflicts
        .where(
          (issue) =>
              issue.issue == TaskIssue.overlap &&
              (shifted.contains(issue.task.id) ||
                  shifted.contains(issue.predecessor?.id)),
        )
        .toList();
    return (changes: changes, overlaps: overlaps);
  }
}
