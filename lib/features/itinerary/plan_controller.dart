import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'habit_store.dart';
import 'itinerary.dart';

final planRepositoryProvider = Provider<PlanRepository>(
  (ref) => PlanRepository(),
);
final planWritesProvider = Provider<PlanWrites>((ref) => PlanWrites());
final itineraryProvider =
    AsyncNotifierProvider.family<PlanController, SavedPlan, DateTime>(
      PlanController.new,
    );

DateTime planDay(DateTime value) =>
    DateTime(value.year, value.month, value.day);

String planDayKey(DateTime day) =>
    planDay(day).toIso8601String().split('T').first;

int microStartMinute(DateTime day, DateTime now) {
  final today = planDay(now);
  if (day.isBefore(today)) return minutesPerDay;
  return day == today ? now.hour * 60 + now.minute : 0;
}

class SavedPlan {
  SavedPlan(
    Iterable<ItineraryTask> tasks, {
    this.appliedTitle,
    Iterable<String> appliedNotices = const [],
  }) : tasks = List.unmodifiable(tasks),
       appliedNotices = Set.unmodifiable(appliedNotices);

  final List<ItineraryTask> tasks;
  final String? appliedTitle;
  final Set<String> appliedNotices;

  SavedPlan withTasks(
    Iterable<ItineraryTask> tasks, {
    String? appliedTitle,
    String? noticeId,
  }) => SavedPlan(
    MicroPlanner.reconcile(tasks),
    appliedTitle: appliedTitle,
    appliedNotices: {...appliedNotices, ?noticeId},
  );

  Map<String, Object?> toJson() => {
    'tasks': [for (final task in tasks) task.toJson()],
    'appliedTitle': appliedTitle,
    if (appliedNotices.isNotEmpty) 'appliedNotices': appliedNotices.toList(),
  };
}

/// Serializes reads and writes that replace a day's plan, including imports.
class PlanWrites {
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() operation) {
    final next = _tail.then((_) => operation());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }
}

class PlanRepository {
  final _preferences = SharedPreferencesAsync();
  static const _legacyKey = 'ripple.plan.v1';
  static const _legacyDayKey = 'ripple.plan.legacyDay';
  Future<String?>? _legacyAssignment;

  String _key(DateTime day) => 'ripple.plan.v2.${planDayKey(day)}';

  Future<String?> _assignLegacyDay() async {
    final assigned = await _preferences.getString(_legacyDayKey);
    if (assigned != null || !await _preferences.containsKey(_legacyKey)) {
      return assigned;
    }
    final today = planDayKey(DateTime.now());
    await _preferences.setString(_legacyDayKey, today);
    return today;
  }

  Future<SavedPlan> load(DateTime day) async {
    String? legacyDay;
    try {
      legacyDay = await (_legacyAssignment ??= _assignLegacyDay());
    } catch (_) {
      _legacyAssignment = null;
      rethrow;
    }
    final raw =
        await _preferences.getString(_key(day)) ??
        (legacyDay == planDayKey(day)
            ? await _preferences.getString(_legacyKey)
            : null);
    if (raw == null) return SavedPlan([]);
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final tasks = (decoded['tasks'] as List).map(
      (task) => ItineraryTask.fromJson(task as Map<String, dynamic>),
    );
    return SavedPlan(
      tasks,
      appliedTitle: decoded['appliedTitle'] as String?,
      appliedNotices:
          (decoded['appliedNotices'] as List?)?.cast<String>() ?? const [],
    );
  }

  Future<void> save(DateTime day, SavedPlan plan) =>
      _preferences.setString(_key(day), jsonEncode(plan.toJson()));
}

class PlanController extends AsyncNotifier<SavedPlan> {
  PlanController(this.day);

  final DateTime day;
  static const planner = Planner();
  bool _saving = false;

  @override
  Future<SavedPlan> build() async {
    final plan = await ref.watch(planRepositoryProvider).load(day);
    planner.analyze(plan.tasks);
    return plan;
  }

  Future<void> addExample() => _mutate((current) {
    if (current.tasks.isNotEmpty) {
      throw const FormatException('请先清空行程，再创建看展示例。');
    }
    return current.withTasks(planner.example());
  });

  Future<void> addEnergyExample() => _mutate((current) {
    if (current.tasks.isNotEmpty) throw const FormatException('请选择空白日期创建精力示例。');
    ItineraryTask item(
      String id,
      String title,
      int start,
      int length, {
      List<String> after = const [],
      bool fixed = false,
    }) => ItineraryTask(
      id: id,
      title: title,
      start: start,
      duration: length,
      location: '',
      after: after,
      timing: fixed ? Timing.fixed : Timing.flexible,
    );
    return current.withTasks([
      item('meal', '午餐', 750, 30, fixed: true),
      item('team', '项目组会', 780, 60, after: ['meal']),
      item('speech', '撰写答辩讲稿', 840, 45, after: ['team']),
      item('slides', '整理项目截图', 960, 45, after: ['team']),
      item('nap', '午睡', 900, 45, fixed: true),
      item(
        'rehearsal',
        '团队彩排',
        1050,
        30,
        after: ['speech', 'slides'],
        fixed: true,
      ),
    ]);
  });

  Future<void> saveTask(ItineraryTask task, {bool userReschedule = false}) async {
    SavedPlan? before;
    SavedPlan? after;
    await _mutate((current) {
      before = current;
      final next = current.withTasks([
        for (final item in current.tasks) item.id == task.id ? task : item,
        if (!current.tasks.any((item) => item.id == task.id)) task,
      ]);
      after = next;
      return next;
    });
    if (!userReschedule || !ref.mounted) return;
    final savedBefore = before;
    final savedAfter = after;
    if (savedBefore == null || savedAfter == null) return;
    try {
      await ref
          .read(habitMemoryProvider.notifier)
          .recordReschedule(
            day: day,
            before: savedBefore.tasks,
            after: savedAfter.tasks,
            taskId: task.id,
          );
    } catch (_) {
      // Habit learning is best-effort; a saved schedule must never fail for it.
    }
  }

  Future<void> saveSteps(ItineraryTask original, List<MicroStep> steps, {
    SavedPlan? preview, Map<DateTime, SavedPlan> relatedDays = const {},
  }) async {
      await _mutate((current) {
        if (preview != null) {
          if (jsonEncode(preview) != jsonEncode(current)) {
            throw const FormatException('当天日程已变化，请重新安排微步。');
          }
          final now = DateTime.now();
          final next = DateTime(day.year, day.month, day.day + 1);
          if (steps.any((s) => s.start != null &&
              s.start! % minutesPerDay < microStartMinute(s.tomorrow ? next : day, now))) {
            throw const FormatException('预览中的开始时间已过，请重新安排。');
          }
          if (steps.any((s) => s.tomorrow) &&
              (!relatedDays.containsKey(next) || !canContinue(current.tasks, original))) {
            throw const FormatException('请重新核对次日安排。');
          }
          final outbound = carriedSteps([original.reschedule(steps: steps)]);
          if (outbound.isNotEmpty) {
            final occupied = [
              ...relatedDays[next]!.tasks,
              for (final slot in carriedSteps(current.tasks))
                if (slot.owner.id != original.id) slot.block,
            ];
            for (final slot in outbound) {
              if (slot.conflicts(occupied)) {
                throw const FormatException('次日空档已被占用，请重新安排。');
              }
              occupied.add(slot.block);
            }
          }
        }
        final saved = current.tasks.where((t) => t.id == original.id).firstOrNull;
        if (saved == null || jsonEncode(saved) != jsonEncode(original)) {
          throw const FormatException('行程已更新，请重新打开微步拆解。');
        }
        return current.withTasks([
          for (final task in current.tasks)
            if (task.id == original.id) task.reschedule(steps: steps) else task,
        ], appliedTitle: current.appliedTitle);
      }, relatedDays: relatedDays);
      if (!ref.mounted) return;
      try {
        await ref.read(habitMemoryProvider.notifier)
            .recordTiming(day, original.id, steps.hasActualTime);
      } catch (_) {
        // The checklist is already saved. Learning is best effort.
      }
  }

  Future<void> addMeeting(
    ItineraryTask task, {
    required SavedPlan preview,
    required SavedPlan previous,
    Map<String, int> starts = const {},
  }) => _mutate((current) {
    if (current.tasks.any((t) => t.id == task.id)) {
      throw const FormatException('这次协同安排已加入日程。');
    }
    if (jsonEncode(current) != jsonEncode(preview)) {
      throw const FormatException('当天行程已变化，请重新检查空档。');
    }
    if (starts.isEmpty) return current.withTasks([...current.tasks, task]);
    final updated = [
      for (final item in current.tasks)
        if (starts.containsKey(item.id))
          item.reschedule(start: starts[item.id])
        else
          item,
      task,
    ];
    final next = current.withTasks(updated);
    if (planner.analyze(updated).conflicts.isNotEmpty ||
        jsonEncode(next.tasks) != jsonEncode(updated)) {
      throw const FormatException('调整会影响现有行程或微步，请重新选择。');
    }
    return next;
  }, relatedDays: {DateTime(day.year, day.month, day.day - 1): previous});

  /// Check the original dependency graph both before sharing a proposal and
  /// under the write lock. Search itself temporarily releases the old event.
  static SavedPlan previewMeetingChange({
    required String id,
    required DateTime sourceDay,
    required SavedPlan source,
    required DateTime day,
    required SavedPlan destination,
    required int start,
    required int duration,
    required Map<String, int> starts,
  }) {
    final across = sourceDay != day;
    final old = source.tasks.where((t) => t.id == id).firstOrNull;
    if (old == null || !id.startsWith('meeting-')) {
      throw const FormatException('原约定已变化。');
    }
    if (across &&
        (destination.tasks.any((t) => t.id == id) ||
            old.after.isNotEmpty ||
            source.tasks.any((t) => t.after.contains(id)))) {
      throw const FormatException('原约定有关联行程或目标日已存在该任务，请先核对。');
    }
    if (old.steps.hasTimes) throw const FormatException('请先清除原约定已排定的微步时间。');
    final nextTasks = [
      for (final item in destination.tasks)
        if (item.id != id)
          if (starts.containsKey(item.id))
            item.reschedule(start: starts[item.id])
          else
            item,
      ItineraryTask.fromJson({
        ...old.toJson(),
        'start': start,
        'duration': duration,
        'timing': Timing.fixed.name,
      }),
    ];
    final next = destination.withTasks(nextTasks);
    final affected = {id, ...starts.keys};
    final impact = const Planner().analyze(nextTasks);
    if (impact.conflicts.any(
          (c) =>
              affected.contains(c.task.id) ||
              affected.contains(c.predecessor?.id),
        ) ||
        jsonEncode(next.tasks) != jsonEncode(nextTasks)) {
      throw const FormatException('更新会影响关联行程或微步，请先检查日程。');
    }
    return next;
  }

  /// Apply the approved replacement under the same write queue as imports.
  /// Never delete the source until the destination has been saved.
  Future<void> replaceMeeting({
    required String id,
    required DateTime sourceDay,
    required SavedPlan source,
    required SavedPlan destination,
    required SavedPlan previous,
    required int start,
    required int duration,
    required Map<String, int> starts,
  }) async {
    if (_saving || state.asData == null) {
      throw const FormatException('日程正在变化，请稍后再试。');
    }
    _saving = true;
    try {
      final repository = ref.read(planRepositoryProvider);
      await ref.read(planWritesProvider).run(() async {
        final across = sourceDay != day;
        final prior = DateTime(day.year, day.month, day.day - 1);
        for (final entry in [
          (sourceDay, source),
          (day, destination),
          (prior, previous),
        ]) {
          if (jsonEncode(await repository.load(entry.$1)) !=
              jsonEncode(entry.$2)) {
            throw const FormatException('日程已变化，请重新预览改期。');
          }
        }
        final next = previewMeetingChange(
          id: id,
          sourceDay: sourceDay,
          source: source,
          day: day,
          destination: destination,
          start: start,
          duration: duration,
          starts: starts,
        );
        if (!ref.mounted) throw const FormatException('请重新打开日程后重试。');
        await repository.save(day, next);
        if (across) {
          try {
            await repository.save(
              sourceDay,
              source.withTasks(source.tasks.where((t) => t.id != id)),
            );
          } catch (_) {
            await repository.save(day, destination);
            rethrow;
          } finally {
            if (ref.mounted) ref.invalidate(itineraryProvider(sourceDay));
          }
        }
        if (ref.mounted) state = AsyncData(next);
      });
    } finally {
      _saving = false;
    }
  }

  Future<void> addImportedTask(ItineraryTask task) => _mutate((current) {
    if (current.tasks.any((item) => item.id == task.id)) {
      throw const FormatException('这条通知里的安排已加入当天行程。');
    }
    return current.withTasks([...current.tasks, task]);
  });

  Future<void> deleteTask(ItineraryTask task) async {
    await _mutate(
      (current) => current.withTasks([
        for (final item in current.tasks)
          if (item.id != task.id)
            item.reschedule(
              after: item.after.where((id) => id != task.id).toList(),
              transfer:
                  item.after.contains(task.id) &&
                      item.after.every((id) => id == task.id)
                  ? 0
                  : item.transfer,
            ),
      ]),
    );
    if (!ref.mounted) return;
    try {
      await ref.read(habitMemoryProvider.notifier).removeTask(day, task.id);
    } catch (_) {}
  }

  Future<void> updateDependencies(
    SavedPlan reviewed,
    String id,
    Set<String> parents,
    int transfer,
  ) => _mutate((current) {
    if (jsonEncode(current.toJson()) != jsonEncode(reviewed.toJson())) {
      throw const FormatException('行程已更新，请重新核对前置关系。');
    }
    if (transfer < 0 ||
        transfer >= minutesPerDay ||
        !current.tasks.any((task) => task.id == id)) {
      throw const FormatException('请检查行程和转场时间。');
    }
    return current.withTasks([
      for (final task in current.tasks)
        if (task.id == id)
          task.reschedule(
            after: parents.toList(),
            transfer: parents.isEmpty ? 0 : transfer,
          )
        else
          task,
    ]);
  });

  Future<void> applyOption(
    ReplanOption option,
    SavedPlan reviewedPlan, {
    String? noticeId,
  }) async {
    if (state.asData == null || _saving) {
      throw const FormatException('行程正在保存或载入，请稍后再试。');
    }
    _saving = true;
    try {
      final repository = ref.read(planRepositoryProvider);
      await ref.read(planWritesProvider).run(() async {
        if (!ref.mounted) {
          throw const FormatException('行程已更新，请重试。');
        }
        final current = await repository.load(day);
        if (noticeId != null && current.appliedNotices.contains(noticeId)) {
          throw const FormatException('这条通知的方案已应用。');
        }
        if (jsonEncode(current.toJson()) != jsonEncode(reviewedPlan.toJson())) {
          throw const FormatException('行程已更新，请重新查看方案。');
        }
        final proposed = {for (final task in option.tasks) task.id: task};
        if (proposed.length != option.tasks.length ||
            proposed.length != current.tasks.length ||
            current.tasks.any((task) {
              final next = proposed[task.id];
              return next == null ||
                  next.timing != task.timing ||
                  (task.timing == Timing.fixed &&
                      (next.start != task.start ||
                          next.duration != task.duration));
            })) {
          throw const FormatException('方案必须保留原行程和固定时间。');
        }
        final currentPart = [
          for (final task in option.tasks)
            if (task.start < minutesPerDay) task,
        ];
        final moved = [
          for (final task in option.tasks)
            if (task.start >= minutesPerDay) task,
        ];
        final PlanAnalysis savedAnalysis;
        final PlanAnalysis currentAnalysis;
        try {
          savedAnalysis = planner.analyze(current.tasks);
          currentAnalysis = planner.analyze(currentPart);
        } on FormatException catch (error) {
          throw FormatException(error.message);
        }
        if (currentAnalysis.changedConflicts(savedAnalysis).isNotEmpty) {
          throw const FormatException('当天剩余行程还有新的时间冲突，请重新查看方案。');
        }
        final nextDay = planDay(day.add(const Duration(days: 1)));
        SavedPlan? nextPlan;
        if (moved.isNotEmpty) {
          final nextRepositoryPlan = await repository.load(nextDay);
          final usedIds = {
            for (final task in nextRepositoryPlan.tasks) task.id,
          };
          final additions = <ItineraryTask>[];
          for (final task in moved) {
            if (task.timing != Timing.flexible) {
              throw const FormatException('只能把可调整的行程移到第二天。');
            }
            var id = task.id;
            if (usedIds.contains(id)) {
              var suffix = 2;
              while (usedIds.contains('$id-$suffix')) {
                suffix++;
              }
              id = '$id-$suffix';
            }
            usedIds.add(id);
            additions.add(
              ItineraryTask(
                id: id,
                title: task.title,
                start: task.start - minutesPerDay,
                duration: task.duration,
                location: task.location,
                timing: task.timing,
                priority: task.priority,
                energyOverride: task.energyOverride,
                steps: task.steps.untimed,
                people: task.people,
                transfer: 0,
                after: const [],
              ),
            );
          }
          final nextTasks = [...nextRepositoryPlan.tasks, ...additions];
          try {
            final nextSavedAnalysis = planner.analyze(
              nextRepositoryPlan.tasks,
            );
            final nextAnalysis = planner.analyze(nextTasks);
            if (nextAnalysis
                .changedConflicts(nextSavedAnalysis)
                .isNotEmpty) {
              throw const FormatException('次日空余时间不足，请重新选择方案。');
            }
          } on FormatException catch (error) {
            throw FormatException(error.message);
          }
          nextPlan = nextRepositoryPlan.withTasks(
            nextTasks,
            appliedTitle: nextRepositoryPlan.appliedTitle,
          );
        }
        final next = current.withTasks(
          currentPart,
          appliedTitle: option.title,
          noticeId: noticeId,
        );
        if (nextPlan != null) {
          await repository.save(nextDay, nextPlan);
        }
        await repository.save(day, next);
        if (ref.mounted) {
          state = AsyncData(next);
          if (moved.isNotEmpty) {
            ref.invalidate(itineraryProvider(nextDay));
          }
        }
      });
    } finally {
      _saving = false;
    }
  }

  Future<void> _mutate(SavedPlan Function(SavedPlan) update, {
    Map<DateTime, SavedPlan> relatedDays = const {},
  }) async {
    if (state.asData == null || _saving) {
      throw const FormatException('行程正在保存或载入，请稍后再试。');
    }
    _saving = true;
    try {
      final repository = ref.read(planRepositoryProvider);
      await ref.read(planWritesProvider).run(() async {
        if (!ref.mounted) {
          throw const FormatException('行程已更新，请重试。');
        }
        final current = await repository.load(day);
        for (final entry in relatedDays.entries) {
          if (entry.key == day) continue;
          final latest = await repository.load(entry.key);
          if (jsonEncode(entry.value) != jsonEncode(latest)) {
            throw const FormatException('相邻日期的安排已变化，请重新预览。');
          }
        }
        final next = update(current);
        planner.analyze(next.tasks);
        await repository.save(day, next);
        if (ref.mounted) state = AsyncData(next);
      });
    } finally {
      _saving = false;
    }
  }
}
