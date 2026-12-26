import 'dart:convert';
import 'dart:math' show min, max, exp, pow;

part 'ripple_forecast.dart';
part 'ripple_scenarios.dart';
part 'day_optimizer.dart';
part 'energy.dart';
part 'energy_memory.dart';
part 'energy_planning.dart';
part 'micro_steps.dart';
part 'micro_planning.dart';
part 'micro_continuation.dart';
part 'habit_memory.dart';
part 'personal_memory.dart';

const minutesPerDay = 24 * 60;

String clockTime(int minutes) {
  final days = minutes ~/ minutesPerDay;
  final hours = (minutes ~/ 60 % 24).toString().padLeft(2, '0');
  final remainder = (minutes % 60).toString().padLeft(2, '0');
  final day = switch (days) {
    0 => '',
    1 => '次日 ',
    _ => '$days 天后 ',
  };
  return '$day$hours:$remainder';
}

enum Timing {
  flexible('可调整'),
  reservation('预约时段'),
  fixed('固定时间');

  const Timing(this.label);
  final String label;
}

enum TaskPriority {
  high('高'),
  normal('普通'),
  low('低');

  const TaskPriority(this.label);
  final String label;
}

class ItineraryTask {
  ItineraryTask({
    required this.id,
    required this.title,
    required this.start,
    required this.duration,
    required this.location,
    required this.timing,
    this.priority = TaskPriority.normal,
    this.energyOverride,
    Iterable<MicroStep> steps = const [],
    Iterable<String> people = const [],
    this.transfer = 0,
    Iterable<String> after = const [],
  }) : steps = List.unmodifiable(steps),
       people = List.unmodifiable(people),
       after = List.unmodifiable(after);

  final String id;
  final String title;
  final int start;
  final int duration;
  final String location;
  final Timing timing;
  final TaskPriority priority;
  final TaskEnergy? energyOverride;
  final List<MicroStep> steps;
  late final TaskEnergy energy = energyOverride ?? TaskEnergy.infer(title);
  final List<String> people;
  final int transfer;
  final List<String> after;

  int get end => start + duration;

  ItineraryTask reschedule({
    List<MicroStep>? steps,
    int? start,
    int? duration,
    String? location,
    List<String>? after,
    int? transfer,
  }) => ItineraryTask(
    id: id,
    title: title,
    start: start ?? this.start,
    duration: duration ?? this.duration,
    location: location ?? this.location,
    timing: timing,
    priority: priority,
    energyOverride: energyOverride,
    steps: steps ?? this.steps,
    people: people,
    transfer: transfer ?? this.transfer,
    after: after ?? this.after,
  );

  Map<String, Object> toJson() => {
    'id': id,
    'title': title,
    'start': start,
    'duration': duration,
    'location': location,
    'timing': timing.name,
    'priority': priority.name,
    if (energyOverride != null) 'energy': energyOverride!.toJson(),
    if (steps.isNotEmpty) 'steps': [for (final step in steps) step.toJson()],
    if (people.isNotEmpty) 'people': people,
    'transfer': transfer,
    'after': after,
  };

  factory ItineraryTask.fromJson(Map<String, dynamic> json) => ItineraryTask(
    id: json['id'] as String,
    title: json['title'] as String,
    start: json['start'] as int,
    duration: json['duration'] as int,
    location: json['location'] as String,
    timing: Timing.values.byName(json['timing'] as String),
    energyOverride: TaskEnergy.tryParse(json['energy']),
    steps: MicroStep.read(json['steps']),
    priority: TaskPriority.values.firstWhere(
      (priority) => priority.name == json['priority'],
      orElse: () => TaskPriority.normal,
    ),
    people: (json['people'] as List?)?.cast<String>() ?? const [],
    transfer: json['transfer'] as int,
    after: (json['after'] as List).cast<String>(),
  );
}

enum TaskIssue { dependency, overlap, beyondDay }

class TaskConflict {
  const TaskConflict(this.task, this.earliest, this.issue, {this.predecessor});

  final ItineraryTask task;
  final int earliest;
  final TaskIssue issue;
  final ItineraryTask? predecessor;

  String get summary => switch (issue) {
    TaskIssue.dependency =>
      '「${predecessor!.title}」结束并完成转场后，最早 ${clockTime(earliest)} 开始。',
    TaskIssue.overlap => '和「${predecessor!.title}」的时间重叠。',
    TaskIssue.beyondDay => '按当前安排，${task.title} 会跨到次日。',
  };
}

class PlanAnalysis {
  const PlanAnalysis._(
    this.conflicts,
    this.earliestStarts,
    this.latestStarts,
    this.limits,
    this._ancestors,
  );

  /// Latest starts respecting dependencies, reservations, fixed times and midnight.
  final Map<String, int> latestStarts;

  /// The tightest deadline, or null for the end of the day.
  final Map<String, ItineraryTask?> limits;
  final Map<String, Set<String>> _ancestors;

  /// Only an identical conflict on unchanged tasks can be carried forward.
  List<TaskConflict> changedConflicts(PlanAnalysis original) {
    String signature(TaskConflict issue) => jsonEncode([
      issue.issue.name,
      issue.earliest,
      issue.task.toJson(),
      issue.predecessor?.toJson(),
    ]);
    final existing = original.conflicts.map(signature).toSet();
    return conflicts
        .where((issue) => !existing.contains(signature(issue)))
        .toList();
  }

  int slack(String id) => latestStarts[id]! - earliestStarts[id]!;
  final List<TaskConflict> conflicts;
  final Map<String, int> earliestStarts;
}

class ReplanOption {
  const ReplanOption(this.title, this.description, this.tasks);
  final String title;
  final String description;
  final List<ItineraryTask> tasks;
}

class Planner {
  const Planner();

  static const demoMeeting = 'demo-meeting';
  static const demoExhibition = 'demo-exhibition';
  static const demoReturn = 'demo-return';
  static const _demoExhibitionTitle = '展馆入场';
  static const originalEntry = 14 * 60 + 30;
  static const laterEntry = 15 * 60;
  static const laterDuration = 90;

  List<ItineraryTask> example() => [
    ItineraryTask(
      id: demoMeeting,
      title: '与朋友集合',
      start: 14 * 60,
      duration: 0,
      location: '地铁站 A 口',
      timing: Timing.flexible,
      priority: TaskPriority.high,
      people: ['小明'],
    ),
    ItineraryTask(
      id: demoExhibition,
      title: _demoExhibitionTitle,
      start: originalEntry,
      duration: 120,
      location: '城市美术馆',
      timing: Timing.reservation,
      priority: TaskPriority.high,
      transfer: 10,
      after: [demoMeeting],
    ),
    ItineraryTask(
      id: demoReturn,
      title: '乘车返程',
      start: 17 * 60,
      duration: 0,
      location: '返程车站',
      timing: Timing.fixed,
      priority: TaskPriority.high,
      transfer: 20,
      after: [demoExhibition],
    ),
  ];

  String? summaryTitle(List<ItineraryTask> tasks) {
    if (tasks.isEmpty) return null;
    final main = tasks.reduce(
      (a, b) => _compareSummaryPriority(a, b) <= 0 ? a : b,
    );
    if (main.id == demoExhibition && main.title == _demoExhibitionTitle) {
      return '周末看展';
    }
    return main.title;
  }

  int _compareSummaryPriority(ItineraryTask a, ItineraryTask b) {
    final aReservation = a.timing == Timing.reservation;
    final bReservation = b.timing == Timing.reservation;
    if (aReservation != bReservation) return aReservation ? -1 : 1;
    final byDuration = b.duration.compareTo(a.duration);
    return byDuration == 0 ? a.start.compareTo(b.start) : byDuration;
  }

  PlanAnalysis analyze(List<ItineraryTask> tasks) {
    final byId = {for (final task in tasks) task.id: task};
    if (byId.length != tasks.length) throw const FormatException('行程编号重复。');
    final visiting = <String>{};
    final earliest = <String, int>{};
    final ancestors = <String, Set<String>>{};
    final conflicts = <TaskConflict>[];

    int calculate(ItineraryTask task) {
      final cached = earliest[task.id];
      if (cached != null) return cached;
      if (!visiting.add(task.id)) {
        throw const FormatException('行程依赖形成了循环，请调整前置行程。');
      }
      var start = task.start;
      ItineraryTask? blocking;
      final preceding = <String>{};
      for (final id in task.after) {
        final predecessor = byId[id];
        if (predecessor == null) throw const FormatException('有一项前置行程已不存在。');
        final ready =
            calculate(predecessor) + predecessor.duration + task.transfer;
        preceding.add(id);
        preceding.addAll(ancestors[id]!);
        if (ready > start) {
          start = ready;
          blocking = predecessor;
        }
      }
      if (blocking != null) {
        conflicts.add(
          TaskConflict(
            task,
            start,
            TaskIssue.dependency,
            predecessor: blocking,
          ),
        );
      }
      if (start >= minutesPerDay || start + task.duration > minutesPerDay) {
        conflicts.add(TaskConflict(task, start, TaskIssue.beyondDay));
      }
      visiting.remove(task.id);
      ancestors[task.id] = preceding;
      return earliest[task.id] = start;
    }

    for (final task in tasks) {
      calculate(task);
    }
    // calculate inserts parents before children, even for unordered input.
    final latest = <String, int>{};
    final limits = <String, ItineraryTask?>{};
    for (final id in earliest.keys.toList().reversed) {
      final task = byId[id]!;
      final dayEnd = minutesPerDay - max<int>(1, task.duration);
      if (dayEnd < (latest[id] ?? minutesPerDay)) {
        latest[id] = dayEnd;
        limits[id] = null;
      }
      if (task.timing != Timing.flexible && task.start <= latest[id]!) {
        latest[id] = task.start;
        limits[id] = task;
      }
      for (final parent in task.after) {
        final bound = latest[id]! - task.transfer - byId[parent]!.duration;
        if (bound < (latest[parent] ?? minutesPerDay)) {
          latest[parent] = bound;
          limits[parent] = limits[id];
        }
      }
    }
    conflicts.addAll(_overlaps(tasks, ancestors));
    return PlanAnalysis._(
      List.unmodifiable(conflicts),
      Map.unmodifiable(earliest),
      Map.unmodifiable(latest),
      Map.unmodifiable(limits),
      ancestors,
    );
  }

  static Iterable<TaskConflict> _overlaps(
    List<ItineraryTask> tasks,
    Map<String, Set<String>> ancestors,
  ) sync* {
    final ordered = [...tasks]
      ..sort(
        (a, b) => a.start == b.start
            ? a.id.compareTo(b.id)
            : a.start.compareTo(b.start),
      );
    for (var index = 0; index < ordered.length; index++) {
      final current = ordered[index];
      final occupiedUntil =
          current.start + (current.duration == 0 ? 1 : current.duration);
      for (final next
          in ordered
              .skip(index + 1)
              .takeWhile((next) => next.start < occupiedUntil)) {
        if (ancestors[next.id]!.contains(current.id) ||
            ancestors[current.id]!.contains(next.id)) {
          continue;
        }
        yield TaskConflict(
          next,
          occupiedUntil,
          TaskIssue.overlap,
          predecessor: current,
        );
      }
    }
  }

  /// Compare candidates with the saved day, before changing the source.
  ({PlanAnalysis analysis, List<ReplanOption> options}) replanChange(
    List<ItineraryTask> saved,
    String id,
    int start, {
    bool lockAnchor = false,
    int from = 0,
    Set<String> locked = const {},
    Map<String, int> minimumStarts = const {},
    List<ItineraryTask>? nextDayTasks,
  }) {
    final proposed = [
      for (final item in saved)
        item.id == id ? item.reschedule(start: start) : item,
    ];
    final analysis = analyze(proposed);
    return (
      analysis: analysis,
      options: options(
        proposed,
        analysis,
        anchorId: id,
        lockAnchor: lockAnchor,
        original: saved,
        from: from,
        locked: locked,
        minimumStarts: minimumStarts,
        nextDayTasks: nextDayTasks,
      ),
    );
  }

  List<ReplanOption> options(
    List<ItineraryTask> tasks,
    PlanAnalysis analysis, {
    List<ItineraryTask>? original,
    String? anchorId,
    bool lockAnchor = false,
    int from = 0,
    Set<String> locked = const {},
    Map<String, int> minimumStarts = const {},
    List<ItineraryTask>? nextDayTasks,
  }) {
    if (analysis.conflicts.isEmpty && anchorId == null) return const [];
    final byId = {for (final task in tasks) task.id: task};
    final baseline = original == null ? null : analyze(original);
    final costBasis = original == null
        ? byId
        : {for (final task in original) task.id: task};
    final anchor = byId[anchorId];
    if (anchorId != null && anchor?.timing != Timing.flexible) return const [];
    final lockedIds = {
      ...locked,
      if (from > 0)
        for (final task in tasks)
          if (task.start < from) task.id,
    };
    final meeting = byId[demoMeeting];
    final exhibition = byId[demoExhibition];
    final options = <String, ReplanOption>{};

    // An unrelated pre-existing conflict must never trigger a move.
    List<TaskConflict> pending(PlanAnalysis plan) =>
        baseline == null ? plan.conflicts : plan.changedConflicts(baseline);

    List<ItineraryTask>? settle(List<ItineraryTask> revised) {
      final PlanAnalysis preview;
      try {
        preview = analyze(revised);
      } on FormatException {
        return null;
      }
      final blocked = {
        for (final issue in pending(preview))
          if (issue.issue == TaskIssue.dependency) issue.task.id,
      };
      final settled = [
        for (final task in revised)
          if (task.timing == Timing.flexible &&
              blocked.contains(task.id) &&
              !lockedIds.contains(task.id))
            task.reschedule(start: preview.earliestStarts[task.id]!)
          else
            task,
      ];
      if (settled.any(
        (task) {
          final before = costBasis[task.id];
          final lower = max(from, minimumStarts[task.id] ?? 0);
          return task.start < 0 ||
              task.start >= minutesPerDay ||
              task.duration < 0 ||
              task.end > minutesPerDay ||
              (lockAnchor &&
                  task.id == anchorId &&
                  task.start != anchor!.start) ||
              (before != null &&
                  before.start != task.start &&
                  task.start < lower);
        },
      )) {
        return null;
      }
      return settled;
    }

    void offer(String title, String description, List<ItineraryTask>? settled) {
      if (settled == null) return;
      final result = analyze(settled);
      if (pending(result).isNotEmpty) return;
      if (result.conflicts.isNotEmpty) {
        description += ' 保留原有的 ${result.conflicts.length} 处无关冲突。';
      }
      final key = jsonEncode([for (final task in settled) task.toJson()]);
      options.putIfAbsent(
        key,
        () => ReplanOption(title, description, List.unmodifiable(settled)),
      );
    }

    final hasExhibitionConflict = pending(analysis).any(
      (item) =>
          item.task.id == demoExhibition && item.predecessor?.id == demoMeeting,
    );
    if (meeting != null &&
        exhibition != null &&
        hasExhibitionConflict &&
        exhibition.timing == Timing.reservation &&
        exhibition.start == originalEntry) {
      final revisedDuration = exhibition.duration.clamp(0, laterDuration);
      offer(
        '改到 ${clockTime(laterEntry)} 入场',
        '使用演示预约的可用场次，参观 $revisedDuration 分钟。',
        settle([
          for (final task in tasks)
            if (task.id == demoExhibition)
              task.reschedule(start: laterEntry, duration: revisedDuration)
            else
              task,
        ]),
      );

      if (meeting.timing == Timing.flexible && meeting.after.isEmpty) {
        offer(
          '按原时间入场，看完展再会合',
          '保留预约，参观结束后再和朋友碰面。',
          settle([
            for (final task in tasks)
              switch (task.id) {
                demoExhibition => task.reschedule(
                  after: task.after.where((id) => id != demoMeeting).toList(),
                ),
                demoMeeting => task.reschedule(
                  start: meeting.start > exhibition.end
                      ? meeting.start
                      : exhibition.end,
                  location:
                      '${exhibition.location.isEmpty ? exhibition.title : exhibition.location}出口',
                  after: [demoExhibition],
                  transfer: 0,
                ),
                demoReturn
                    when task.after.contains(demoExhibition) &&
                        !task.after.contains(demoMeeting) =>
                  task.reschedule(after: [...task.after, demoMeeting]),
                _ => task,
              },
          ]),
        );
      }
    }

    final queue = [tasks];
    final visited = <String>{};
    // Only move flexible tasks around independent conflicts. Dependencies,
    // fixed times and real reservations are checked again after each move.
    const searchLimit = 64;
    for (var index = 0; index < queue.length && index < searchLimit; index++) {
      final requested = queue[index];
      final key = requested.map((task) => task.start).join(',');
      if (!visited.add(key)) continue;
      final revised = settle(requested);
      if (revised == null) continue;
      final settledAnalysis = analyze(revised);
      final conflicts = pending(settledAnalysis);
      if (conflicts.isEmpty) {
        final changed = revised.where(
          (task) => task.start != byId[task.id]!.start,
        );
        final first = changed.firstOrNull;
        final title = first == null
            ? '按变更时间调整'
            : index == 0
            ? '顺延可调整的行程'
            : '调整「${first.title}」至 ${clockTime(first.start)}';
        offer(title, '保留固定时间和预约，按前置关系安排可调整的行程。', revised);
        continue;
      }
      final overlap = conflicts
          .where((issue) => issue.issue == TaskIssue.overlap)
          .firstOrNull;
      if (overlap == null) continue;
      final pair = [overlap.task, overlap.predecessor!];
      for (final (i, task) in pair.indexed) {
        if (task.timing != Timing.flexible ||
            lockedIds.contains(task.id) ||
            (lockAnchor && task.id == anchorId)) {
          continue;
        }
        final other = pair[1 - i];
        for (final start in [
          other.start - (task.duration == 0 ? 1 : task.duration),
          other.start + (other.duration == 0 ? 1 : other.duration),
        ]) {
          final lower = max(from, minimumStarts[task.id] ?? 0);
          if (start < 0 ||
              start < lower ||
              start > settledAnalysis.latestStarts[task.id]! ||
              (anchor?.id == task.id && start < anchor!.start)) {
            continue;
          }
          queue.add([
            for (final item in requested)
              item.id == task.id ? item.reschedule(start: start) : item,
          ]);
        }
      }
    }

    final ranked =
        [
          for (final option in options.values)
            (option: option, cost: _replanCost(costBasis, option.tasks)),
        ]..sort((a, b) {
          for (var i = 0; i < a.cost.length; i++) {
            final change = a.cost[i].compareTo(b.cost[i]);
            if (change != 0) return change;
          }
      return a.option.title.compareTo(b.option.title);
    });
    final result = [for (final row in ranked.take(3)) row.option];
    if (result.isEmpty && nextDayTasks != null) {
      return nextDayOptions(
        tasks,
        analysis,
        nextDayTasks,
        original: original,
        anchorId: anchorId,
        lockAnchor: lockAnchor,
        from: from,
        locked: locked,
        minimumStarts: minimumStarts,
      );
    }
    return result;
  }

  /// Moves a flexible task into an empty slot on the next day when the whole
  /// current day has no workable arrangement left.
  List<ReplanOption> nextDayOptions(
    List<ItineraryTask> tasks,
    PlanAnalysis analysis,
    List<ItineraryTask> nextDayTasks, {
    List<ItineraryTask>? original,
    String? anchorId,
    bool lockAnchor = false,
    int from = 0,
    Set<String> locked = const {},
    Map<String, int> minimumStarts = const {},
    bool force = false,
    bool energyReason = false,
    int Function(ItineraryTask task)? preferredStart,
    EnergyProfile profile = const EnergyProfile(),
    int limit = 3,
  }) {
    if (!force && analysis.conflicts.isEmpty && anchorId == null) {
      return const [];
    }
    final byId = {for (final task in tasks) task.id: task};
    final baseline = original == null ? null : analyze(original);
    final nextBaseline = analyze(nextDayTasks);
    final costBasis = original == null
        ? byId
        : {for (final task in original) task.id: task};
    List<TaskConflict> pending(PlanAnalysis plan) =>
        baseline == null ? plan.conflicts : plan.changedConflicts(baseline);
    final pendingCurrent = pending(analysis);
    final conflictIds = {
      for (final issue in pendingCurrent) issue.task.id,
      for (final issue in pendingCurrent)
        if (issue.predecessor != null) issue.predecessor!.id,
    };
    final hasDependents = {
      for (final task in tasks)
        for (final parent in task.after) parent,
    };
    final lockedIds = {
      ...locked,
      if (from > 0)
        for (final task in tasks)
          if (task.start < from) task.id,
    };
    final candidates = [
      for (final task in tasks)
        if (task.timing == Timing.flexible &&
            !lockedIds.contains(task.id) &&
            !hasDependents.contains(task.id) &&
            !(lockAnchor && task.id == anchorId) &&
            !nextDayTasks.any((item) => item.id == task.id))
          task,
    ]..sort((a, b) {
      final priority =
          (conflictIds.contains(a.id) ? 0 : 1).compareTo(
            conflictIds.contains(b.id) ? 0 : 1,
          );
      if (priority != 0) return priority;
      final byStart = a.start.compareTo(b.start);
      return byStart == 0 ? a.id.compareTo(b.id) : byStart;
    });
    final seen = <String>{};
    final options = <ReplanOption>[];
    for (final task in candidates) {
      final currentPart = [
        for (final item in tasks)
          if (item.id != task.id) item,
      ];
      final PlanAnalysis currentAnalysis;
      try {
        currentAnalysis = analyze(currentPart);
      } on FormatException {
        continue;
      }
      if (pending(currentAnalysis).isNotEmpty) continue;
      final preferred =
          preferredStart?.call(task) ?? task.start % minutesPerDay;
      for (final start in _nextDayStarts(
        task.duration,
        preferred,
        nextDayTasks,
        profile,
      )) {
        final nextRev = [
          ...nextDayTasks,
          task.reschedule(start: start, after: const [], transfer: 0),
        ];
        final PlanAnalysis nextAnalysis;
        try {
          nextAnalysis = analyze(nextRev);
        } on FormatException {
          continue;
        }
        if (nextAnalysis.changedConflicts(nextBaseline).isNotEmpty) continue;
        final optionTasks = [
          ...currentPart,
          task.reschedule(
            start: start + minutesPerDay,
            after: const [],
            transfer: 0,
          ),
        ];
        final key = jsonEncode([
          for (final item in optionTasks) item.toJson(),
        ]);
        if (!seen.add(key)) continue;
        options.add(
          ReplanOption(
            '移到${clockTime(start + minutesPerDay)}',
            energyReason
                ? '当前时段的精力条件不合适，移到次日空余时段；固定时间和预约不变。'
                : '当天没有可行时段，利用次日空余时间；固定时间和预约不变。',
            List.unmodifiable(optionTasks),
          ),
        );
        break;
      }
    }
    options.sort((a, b) {
      final aCost = _replanCost(costBasis, a.tasks);
      final bCost = _replanCost(costBasis, b.tasks);
      for (var i = 0; i < aCost.length; i++) {
        final change = aCost[i].compareTo(bCost[i]);
        if (change != 0) return change;
      }
      return a.title.compareTo(b.title);
    });
    return options.take(limit).toList();
  }

  List<int> _nextDayStarts(
    int duration,
    int preferred,
    List<ItineraryTask> occupiedTasks,
    EnergyProfile profile,
  ) {
    final occupied = [
      for (final task in occupiedTasks)
        if (task.start >= 0 && task.start < minutesPerDay) task,
    ]..sort((a, b) => a.start.compareTo(b.start));
    final slots = <int>{};
    int atLeastOne(int value) => value < 1 ? 1 : value;
    void add(int start) {
      if (start < 0 ||
          start >= minutesPerDay ||
          start + duration > minutesPerDay) {
        return;
      }
      // Keep the whole task inside waking hours.
      if (!profile.awake(start) ||
          (start - profile.wake) % minutesPerDay + duration > profile.span) {
        return;
      }
      final end = start + atLeastOne(duration);
      for (final task in occupied) {
        final taskEnd = task.start + atLeastOne(task.duration);
        if (start < taskEnd && task.start < end) return;
      }
      slots.add(start);
    }

    add(preferred);
    add(0);
    // The closest waking slots when the preferred time falls in sleep.
    add(profile.wake);
    add((profile.sleep - atLeastOne(duration)) % minutesPerDay);
    add(minutesPerDay - atLeastOne(duration));
    var cursor = 0;
    for (final task in occupied) {
      final taskEnd = task.start + atLeastOne(task.duration);
      if (task.start > cursor) add(cursor);
      if (taskEnd > cursor) cursor = taskEnd;
      add(taskEnd);
      add(task.start - atLeastOne(duration));
    }
    if (cursor < minutesPerDay) add(cursor);
    final result = slots.toList()
      ..sort((a, b) {
        final distance = (a - preferred).abs().compareTo(
          (b - preferred).abs(),
        );
        return distance == 0 ? a.compareTo(b) : distance;
      });
    return result;
  }

  List<int> _replanCost(
    Map<String, ItineraryTask> original,
    List<ItineraryTask> revised,
  ) {
    // Break ties by priority after minimizing disruption to the day.
    final cost = List.filled(3 + TaskPriority.values.length, 0);
    for (final task in revised) {
      final before = original[task.id]!;
      final sameDependencies =
          task.after.length == before.after.length &&
          task.after.every(before.after.contains);
      final offset = (task.start - before.start).abs();
      final edits = [
        task.duration != before.duration,
        task.transfer != before.transfer,
        task.location != before.location,
        !sameDependencies,
      ].where((changed) => changed).length;
      if (offset == 0 && edits == 0) continue;
      cost[0]++;
      cost[1] += offset;
      cost[2] += edits;
      cost[3 + before.priority.index] += offset + edits;
    }
    return cost;
  }
}
