import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/energy_memory_page.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/habit_feedback.dart';
import 'package:ripple_app/features/itinerary/habit_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';
import 'package:ripple_app/features/itinerary/review_page.dart';
import 'package:ripple_app/features/itinerary/task_editor.dart';
import 'package:ripple_app/main.dart';

class MemoryStore implements EnergyStore {
  final records = <String, Map<String, dynamic>>{};
  final throwing = <String>{};

  void put(String key, Map<String, dynamic> value) {
    records[key] = jsonDecode(jsonEncode(value)) as Map<String, dynamic>;
  }

  @override
  Future<Map<String, dynamic>> read(String key) async {
    if (throwing.contains(key)) throw StateError('read failed: $key');
    return jsonDecode(jsonEncode(records[key] ?? <String, dynamic>{}))
        as Map<String, dynamic>;
  }

  @override
  Future<void> save(String key, Map<String, dynamic> map) async {
    records[key] = jsonDecode(jsonEncode(map)) as Map<String, dynamic>;
  }
}

class _Repo implements PlanRepository {
  _Repo([Iterable<ItineraryTask> tasks = const []]) : plan = SavedPlan(tasks);
  SavedPlan plan;
  int writes = 0;

  @override
  Future<SavedPlan> load(DateTime day) async => plan;

  @override
  Future<void> save(DateTime day, SavedPlan next) async {
    plan = next;
    writes++;
  }
}

ItineraryTask _task(
  String id,
  int start,
  int duration, {
  Timing timing = Timing.flexible,
  TaskPriority priority = TaskPriority.normal,
}) => ItineraryTask(
  id: id,
  title: id,
  start: start,
  duration: duration,
  location: '',
  timing: timing,
  priority: priority,
);

/// Real conflict candidates used by the acceptance comparison:
/// A afternoon, B evening, C evening with more interior rest gap.
List<ItineraryTask> _scenario() => [
  _task('复习', 18 * 60 + 2, 60),
  _task('整理', 17 * 60 + 32, 120),
  _task('上课', 15 * 60 + 13, 60, timing: Timing.fixed),
];

const _slotReason = '最近几次你把脑力类安排改到了晚上，这次优先选了更符合的时段。';
const _tightReason = '最近几次你觉得安排有些紧，这次多留了些休息时间。';

void main() {
  const planner = Planner();
  final today = DateTime(2050, 4, 10);

  HabitMemory history({
    int moves = 0,
    int tight = 0,
    EnergyKind kind = EnergyKind.mental,
    int to = 19 * 60,
    bool enabled = true,
  }) {
    var memory = HabitMemory(enabled: enabled);
    for (var i = 1; i <= moves; i++) {
      memory = memory.withMove(
        DateTime(today.year, today.month, today.day - i),
        'task-$i',
        HabitMove(kind: kind, from: 14 * 60, to: to),
      );
    }
    for (var i = 1; i <= tight; i++) {
      memory = memory.withTightness(
        DateTime(today.year, today.month, today.day - i),
        DayTightness.tight,
      );
    }
    return memory;
  }

  HabitRanking rank(
    List<ReplanOption> options,
    HabitMemory memory, {
    EnergyProfile profile = const EnergyProfile(),
    DateTime? day,
  }) => rankOptionsWithHabit(
    options: options,
    original: _scenario(),
    preference: memory.learn(today: today, target: day ?? today),
    profile: profile,
  );

  group('real candidate path', () {
    late List<ItineraryTask> tasks;
    late List<ReplanOption> options;

    setUp(() {
      tasks = _scenario();
      options = planner.options(tasks, planner.analyze(tasks));
    });

    int startOf(ReplanOption option, String id) =>
        option.tasks.firstWhere((task) => task.id == id).start;

    test('Planner.options yields tied A, B, C in original order', () {
      expect(options, hasLength(3));
      // A: 复习 moves to 16:32 (afternoon), interior gap 19 min.
      expect(startOf(options[0], '复习'), 16 * 60 + 32);
      expect(HabitSlot.of(startOf(options[0], '复习')), HabitSlot.afternoon);
      expect(habitRestGap(options[0].tasks), 19);
      // B: 复习 moves to 19:32 (evening), interior gap 79 min.
      expect(startOf(options[1], '复习'), 19 * 60 + 32);
      expect(HabitSlot.of(startOf(options[1], '复习')), HabitSlot.evening);
      expect(habitRestGap(options[1].tasks), 79);
      // C: 整理 moves after 复习; 复习 stays 18:02 (evening), gap 109 min.
      expect(startOf(options[2], '复习'), 18 * 60 + 2);
      expect(HabitSlot.of(startOf(options[2], '复习')), HabitSlot.evening);
      expect(habitRestGap(options[2].tasks), 109);
      for (final option in options) {
        expect(
          option.tasks.firstWhere((t) => t.id == '上课').start,
          15 * 60 + 13,
        );
        expect(planner.analyze(option.tasks).conflicts, isEmpty);
      }
    });

    test('stable evening preference picks B; tight feedback then picks C', () {
      final none = rank(options, history());
      expect(identical(none.options.first, options.first), isTrue);
      expect(none.reason, isNull);

      final evening = rank(options, history(moves: 3));
      expect(startOf(evening.options.first, '复习'), 19 * 60 + 32);
      expect(evening.reason, _slotReason);
      // B and C tie on the slot preference, so original order keeps B first.
      expect(evening.options[1], same(options[2]));
      expect(evening.options[2], same(options[0]));

      final both = rank(options, history(moves: 3, tight: 3));
      expect(startOf(both.options.first, '复习'), 18 * 60 + 2);
      expect(both.reason, _tightReason);
      expect(both.options[1], same(options[1]));
      expect(both.options[2], same(options[0]));
    });

    test(
      'no history, off, cleared, expired, weak or wrong category keep A',
      () {
        for (final memory in [
          history(),
          history(moves: 3, tight: 3, enabled: false),
          history(moves: 3, tight: 3)
              .withMove(today.subtract(const Duration(days: 1)), 'task-1', null)
              .withTightness(today.subtract(const Duration(days: 1)), null),
          // 2 days only.
          history(moves: 2, tight: 2),
          // Right evidence but for another category.
          history(moves: 3, kind: EnergyKind.physical),
        ]) {
          final ranked = rank(options, memory);
          expect(identical(ranked.options.first, options.first), isTrue);
          expect(ranked.reason, isNull);
        }
        var expired = HabitMemory();
        for (var d = 0; d < 3; d++) {
          expired = expired
              .withMove(
                DateTime(today.year, today.month, today.day - 28 - d),
                'old-$d',
                const HabitMove(
                  kind: EnergyKind.mental,
                  from: 14 * 60,
                  to: 19 * 60,
                ),
              )
              .withTightness(
                DateTime(today.year, today.month, today.day - 28 - d),
                DayTightness.tight,
              );
        }
        final stale = rank(options, expired);
        expect(identical(stale.options.first, options.first), isTrue);
        expect(stale.reason, isNull);
      },
    );

    test('new evidence replaces an old preference', () {
      var memory = history(moves: 3);
      expect(
        memory.learn(today: today, target: today).slotFor(EnergyKind.mental),
        HabitSlot.evening,
      );
      for (var i = 1; i <= 4; i++) {
        memory = memory.withMove(
          DateTime(today.year, today.month, today.day - (i + 3)),
          'new-$i',
          const HabitMove(kind: EnergyKind.mental, from: 19 * 60, to: 15 * 60),
        );
      }
      final learned = memory.learn(today: today, target: today);
      expect(learned.slotFor(EnergyKind.mental), HabitSlot.afternoon);
      final ranked = rank(options, memory);
      // A is already afternoon; it stays first and needs no explanation.
      expect(identical(ranked.options.first, options.first), isTrue);
      expect(ranked.reason, isNull);
    });

    test(
      'repeated recorded edits become the category preference end-to-end',
      () {
        var memory = HabitMemory();
        for (var i = 1; i <= 3; i++) {
          final day = DateTime(today.year, today.month, today.day - i);
          memory = recordHabitReschedule(
            memory,
            day: day,
            before: [_task('复习', 14 * 60, 60)],
            after: [_task('复习', 19 * 60, 60)],
            taskId: '复习',
          );
        }
        final learned = memory.learn(today: today, target: today);
        expect(learned.slotFor(EnergyKind.mental), HabitSlot.evening);
        expect(learned.slots.containsKey(EnergyKind.physical), isFalse);
        final ranked = rank(options, memory);
        expect(startOf(ranked.options.first, '复习'), 19 * 60 + 32);

        // Physical edits change only the physical category, not this ranking.
        var physical = HabitMemory();
        for (var i = 1; i <= 3; i++) {
          physical = recordHabitReschedule(
            physical,
            day: DateTime(today.year, today.month, today.day - i),
            before: [_task('跑步', 14 * 60, 60)],
            after: [_task('跑步', 19 * 60, 60)],
            taskId: '跑步',
          );
        }
        final other = physical.learn(today: today, target: today);
        expect(other.slotFor(EnergyKind.physical), HabitSlot.evening);
        expect(other.slotFor(EnergyKind.mental), isNull);
        final unchanged = rank(options, physical);
        expect(identical(unchanged.options.first, options.first), isTrue);
        expect(unchanged.reason, isNull);
      },
    );

    test('single option, already-best and equal gaps stay unchanged', () {
      final tight = history(tight: 3);
      final single = rank(options.sublist(0, 1), tight);
      expect(single.options, hasLength(1));
      expect(single.reason, isNull);

      // If C were already first, tight preference cannot add anything.
      final already = rank([options[2], options[1], options[0]], tight);
      expect(already.options.first, same(options[2]));
      expect(already.reason, isNull);

      // If the original winner already matches the slot preference, no reason.
      final alreadySlot = rank([
        options[1],
        options[0],
        options[2],
      ], history(moves: 3));
      expect(alreadySlot.options.first, same(options[1]));
      expect(alreadySlot.reason, isNull);

      // Equal rest gaps (two adjacent candidates): no change, no reason.
      final tieTasks = [
        _task('复习', 14 * 60, 60),
        _task('整理', 14 * 60 + 30, 60),
      ];
      final tieOptions = planner.options(tieTasks, planner.analyze(tieTasks));
      expect(tieOptions.length, greaterThan(1));
      expect(tieOptions.map((o) => habitRestGap(o.tasks)).toSet().length, 1);
      final ranked = rankOptionsWithHabit(
        options: tieOptions,
        original: tieTasks,
        preference: tight.learn(today: today, target: today),
      );
      expect(identical(ranked.options.first, tieOptions.first), isTrue);
      expect(ranked.reason, isNull);
    });

    test('sleep and day bounds are never crossed for more rest', () {
      final late = [_task('复习', 22 * 60 + 30, 60), _task('整理', 22 * 60, 60)];
      final lateOptions = planner.options(late, planner.analyze(late));
      expect(lateOptions, isNotEmpty);
      expect(
        lateOptions.any((option) => habitRestGap(option.tasks) == null),
        isTrue,
      );
      final ranked = rankOptionsWithHabit(
        options: lateOptions,
        original: late,
        preference: history(tight: 3).learn(today: today, target: today),
      );
      expect(identical(ranked.options.first, lateOptions.first), isTrue);
      expect(ranked.reason, isNull);
      for (final option in ranked.options) {
        expect(planner.analyze(option.tasks).conflicts, isEmpty);
      }
    });
  });

  group('learning rules', () {
    test('majority over voting days, ties and same-day conflicts', () {
      HabitMemory moves(
        Map<int, List<int>> dayToTargets, {
        bool enabled = true,
      }) {
        var memory = HabitMemory(enabled: enabled);
        dayToTargets.forEach((offset, targets) {
          for (var i = 0; i < targets.length; i++) {
            memory = memory.withMove(
              DateTime(today.year, today.month, today.day - offset),
              't-$offset-$i',
              HabitMove(kind: EnergyKind.mental, from: 9 * 60, to: targets[i]),
            );
          }
        });
        return memory;
      }

      // Two evening vs one afternoon: strict majority.
      var learned = moves({
        1: [19 * 60],
        2: [20 * 60],
        3: [15 * 60],
      }).learn(today: today, target: today);
      expect(learned.slotFor(EnergyKind.mental), HabitSlot.evening);
      expect(learned.slots[EnergyKind.mental]!.days, 2);
      expect(learned.slots[EnergyKind.mental]!.validDays, 3);

      // Same day with two different target slots does not vote at all.
      learned = moves({
        1: [19 * 60],
        2: [19 * 60],
        3: [19 * 60],
        4: [19 * 60, 15 * 60],
      }).learn(today: today, target: today);
      expect(learned.slotFor(EnergyKind.mental), HabitSlot.evening);
      expect(learned.slots[EnergyKind.mental]!.days, 3);
      expect(learned.slots[EnergyKind.mental]!.validDays, 3);

      // Only two voting days after removing the conflicted day: not enough.
      learned = moves({
        1: [19 * 60],
        2: [19 * 60],
        3: [19 * 60, 15 * 60],
      }).learn(today: today, target: today);
      expect(learned.slotFor(EnergyKind.mental), isNull);

      // Tie 2 vs 2: no rule.
      learned = moves({
        1: [19 * 60],
        2: [19 * 60],
        3: [15 * 60],
        4: [15 * 60],
      }).learn(today: today, target: today);
      expect(learned.slotFor(EnergyKind.mental), isNull);

      // A move within the same slot carries no slot vote.
      var sameSlot = HabitMemory();
      for (final (offset, to) in [(1, 13 * 60), (2, 14 * 60), (3, 15 * 60)]) {
        sameSlot = sameSlot.withMove(
          DateTime(today.year, today.month, today.day - offset),
          'same-$offset',
          HabitMove(kind: EnergyKind.mental, from: 16 * 60, to: to),
        );
      }
      learned = sameSlot.learn(today: today, target: today);
      expect(learned.slotFor(EnergyKind.mental), isNull);

      // Same-day same-slot moves count once for that day.
      var compact = HabitMemory();
      for (var offset = 1; offset <= 3; offset++) {
        final day = DateTime(today.year, today.month, today.day - offset);
        compact = compact
            .withMove(
              day,
              'a-$offset',
              const HabitMove(
                kind: EnergyKind.mental,
                from: 9 * 60,
                to: 19 * 60,
              ),
            )
            .withMove(
              day,
              'b-$offset',
              const HabitMove(
                kind: EnergyKind.mental,
                from: 10 * 60,
                to: 20 * 60,
              ),
            );
      }
      learned = compact.learn(today: today, target: today);
      expect(learned.slots[EnergyKind.mental]!.days, 3);
      expect(learned.slots[EnergyKind.mental]!.validDays, 3);
    });

    test('28-day window boundary and target/today anchoring', () {
      var memory = HabitMemory();
      final oldest = DateTime(today.year, today.month, today.day - 27);
      final expired = DateTime(today.year, today.month, today.day - 28);
      for (final (key, day) in [('a', oldest), ('b', expired)]) {
        memory = memory.withMove(
          day,
          key,
          const HabitMove(kind: EnergyKind.mental, from: 14 * 60, to: 19 * 60),
        );
      }
      memory = memory
          .withMove(
            DateTime(today.year, today.month, today.day - 1),
            'c',
            const HabitMove(
              kind: EnergyKind.mental,
              from: 14 * 60,
              to: 19 * 60,
            ),
          )
          .withMove(
            DateTime(today.year, today.month, today.day + 1),
            'future',
            const HabitMove(
              kind: EnergyKind.mental,
              from: 14 * 60,
              to: 19 * 60,
            ),
          );
      // today-27 counts, today-28 and future do not: only 2 valid days.
      expect(
        memory.learn(today: today, target: today).slotFor(EnergyKind.mental),
        isNull,
      );
      // One more day inside the window activates evening.
      final withThree = memory.withMove(
        DateTime(today.year, today.month, today.day - 2),
        'd',
        const HabitMove(kind: EnergyKind.mental, from: 14 * 60, to: 19 * 60),
      );
      final learned = withThree.learn(today: today, target: today);
      expect(learned.slotFor(EnergyKind.mental), HabitSlot.evening);
      expect(learned.slots[EnergyKind.mental]!.days, 3);

      // A past target anchors the window at that target.
      final past = withThree.withMove(
        DateTime(today.year, today.month, today.day - 5),
        'later',
        const HabitMove(kind: EnergyKind.mental, from: 14 * 60, to: 15 * 60),
      );
      final atPast = past.learn(
        today: today,
        target: DateTime(today.year, today.month, today.day - 6),
      );
      expect(atPast.slotFor(EnergyKind.mental), isNull);
    });

    test('tightness needs a majority of voting days; loose adds nothing', () {
      HabitMemory feedback(List<DayTightness> values, {bool enabled = true}) {
        var memory = HabitMemory(enabled: enabled);
        for (var i = 0; i < values.length; i++) {
          memory = memory.withTightness(
            DateTime(today.year, today.month, today.day - i - 1),
            values[i],
          );
        }
        return memory;
      }

      expect(
        feedback([DayTightness.tight, DayTightness.tight, DayTightness.ok])
            .learn(today: today, target: today)
            .preferSpace,
        isTrue,
      );
      expect(
        feedback([DayTightness.tight, DayTightness.tight])
            .learn(today: today, target: today)
            .preferSpace,
        isFalse,
      );
      expect(
        feedback([DayTightness.tight, DayTightness.loose])
            .learn(today: today, target: today)
            .preferSpace,
        isFalse,
      );
      expect(
        feedback([
          DayTightness.tight,
          DayTightness.tight,
          DayTightness.loose,
          DayTightness.loose,
        ]).learn(today: today, target: today).preferSpace,
        isFalse,
      );
      final loose = feedback([
        DayTightness.loose,
        DayTightness.loose,
        DayTightness.loose,
      ]).learn(today: today, target: today);
      expect(loose.preferSpace, isFalse);
      expect(loose.looseDays, 3);
      expect(loose.okDays, 0);

      // No feedback at all is not a failure: simply no preference.
      final silent = const HabitMemory().learn(today: today, target: today);
      expect(silent.active, isFalse);

      // Disabled ignores both kinds of records.
      final off = history(
        moves: 4,
        tight: 4,
        enabled: false,
      ).learn(today: today, target: today);
      expect(off.active, isFalse);
    });

    test('serialization round-trips and tolerates malformed legacy data', () {
      final memory = history(moves: 3, tight: 2);
      final encoded = jsonEncode(memory.toJson());
      final decoded = HabitMemory.fromJson(
        jsonDecode(encoded) as Map<String, dynamic>,
      );
      expect(jsonEncode(decoded.toJson()), encoded);
      expect(encoded.contains('task-'), isTrue);
      expect(encoded.contains('复习'), isFalse);

      final broken = HabitMemory.fromJson({
        'enabled': false,
        'days': {
          'not-a-date': {'tightness': 'tight'},
          '2050-04-09': {
            'moves': {
              'bad-kind': {'kind': 'unknown', 'from': 600, 'to': 700},
              'out-of-range': {'kind': 'mental', 'from': -5, 'to': 700},
              'same': {'kind': 'mental', 'from': 600, 'to': 600},
              'ok!!': {'kind': 'mental', 'from': 600, 'to': 1140},
            },
            'tightness': 'unknown',
          },
          '2050-04-08': 'nope',
        },
      });
      expect(broken.enabled, isFalse);
      expect(broken.days.keys, [DateTime(2050, 4, 9)]);
      expect(broken.day(DateTime(2050, 4, 9)).moves.keys, ['ok!!']);
      expect(broken.tightnessOn(DateTime(2050, 4, 9)), isNull);
      expect(const HabitMemory().toJson(), {
        'enabled': true,
        'days': <String, Object?>{},
      });
    });

    test('rest gap skips sleep, leading/trailing and required transfers', () {
      final base = [
        _task('上课', 15 * 60 + 13, 60, timing: Timing.fixed),
        _task('整理', 17 * 60 + 32, 120),
        _task('复习', 19 * 60 + 32, 60),
      ];
      final gap = habitRestGap(base)!;
      expect(gap, 79);
      // Adding 30 min required transfer before 整理 eats into the gap.
      final withTransfer = [
        base[0],
        base[1].reschedule(after: ['上课'], transfer: 30),
        base[2],
      ];
      expect(habitRestGap(withTransfer), 49);
      // A task crossing sleep time is not comparable.
      expect(habitRestGap([_task('复习', 22 * 60 + 45, 60)]), isNull);
      expect(habitRestGap([_task('复习', 23 * 60 + 30, 20)]), isNull);
      // Custom waking window that crosses midnight.
      const owl = EnergyProfile(wake: 22 * 60, sleep: 2 * 60);
      final overnight = [_task('整理', 23 * 60, 30), _task('复习', 60, 30)];
      expect(habitRestGap(overnight, owl), 90);
    });
  });

  group('recording active reschedules', () {
    final day = DateTime(2050, 4, 10);

    Future<
      ({
        ProviderContainer container,
        PlanController controller,
        _Repo repo,
        MemoryStore store,
      })
    >
    open(List<ItineraryTask> tasks, {bool enabled = true}) async {
      final repo = _Repo(tasks);
      final store = MemoryStore();
      if (!enabled) {
        store.put(HabitMemory.storageKey, {'enabled': false, 'days': {}});
      }
      final container = ProviderContainer(
        overrides: [
          planRepositoryProvider.overrideWithValue(repo),
          energyStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);
      final provider = itineraryProvider(day);
      await container.read(provider.future);
      return (
        container: container,
        controller: container.read(provider.notifier),
        repo: repo,
        store: store,
      );
    }

    HabitMemory stored(MemoryStore store) => HabitMemory.fromJson(
      store.records[HabitMemory.storageKey] ?? <String, dynamic>{},
    );

    test(
      'keeps one final sample per task and withdraws on returning',
      () async {
        final session = await open([
          _task('复习', 14 * 60, 60),
          _task('整理', 10 * 60, 60),
        ]);
        var task = session.repo.plan.tasks.first;

        await session.controller.saveTask(
          task.reschedule(start: 19 * 60),
          userReschedule: true,
        );
        var move = stored(session.store).day(day).moves['复习'];
        expect(move, isNotNull);
        expect(move!.kind, EnergyKind.mental);
        expect(move.from, 14 * 60);
        expect(move.to, 19 * 60);

        // Saving the same time again does not add a second sample.
        await session.controller.saveTask(
          session.repo.plan.tasks.first,
          userReschedule: true,
        );
        expect(stored(session.store).day(day).moves, hasLength(1));

        // A later edit same day replaces the target, keeping the first origin.
        task = session.repo.plan.tasks.first;
        await session.controller.saveTask(
          task.reschedule(start: 20 * 60),
          userReschedule: true,
        );
        move = stored(session.store).day(day).moves['复习'];
        expect(stored(session.store).day(day).moves, hasLength(1));
        expect(move!.from, 14 * 60);
        expect(move.to, 20 * 60);

        // Editing back to the original start is an undo: no sample remains.
        task = session.repo.plan.tasks.first;
        await session.controller.saveTask(
          task.reschedule(start: 14 * 60),
          userReschedule: true,
        );
        expect(stored(session.store).day(day).moves, isEmpty);
      },
    );

    test(
      'forced, non-manual, imported and disabled edits do not count',
      () async {
        // 14:00 is no longer feasible because a fixed class covers it.
        final forced = await open([
          _task('复习', 14 * 60, 60),
          _task('上课', 13 * 60, 120, timing: Timing.fixed),
        ]);
        await forced.controller.saveTask(
          forced.repo.plan.tasks.first.reschedule(start: 16 * 60),
          userReschedule: true,
        );
        expect(stored(forced.store).days, isEmpty);

        final manual = await open([_task('复习', 14 * 60, 60)]);
        // Same write without the editor's user flag (e.g. demo/import path).
        await manual.controller.saveTask(
          manual.repo.plan.tasks.first.reschedule(start: 19 * 60),
        );
        expect(stored(manual.store).days, isEmpty);

        // addImportedTask never records a preference sample.
        await manual.controller.addImportedTask(_task('复习2', 19 * 60, 60));
        expect(stored(manual.store).days, isEmpty);

        final disabled = await open([_task('复习', 14 * 60, 60)], enabled: false);
        await disabled.controller.saveTask(
          disabled.repo.plan.tasks.first.reschedule(start: 19 * 60),
          userReschedule: true,
        );
        expect(stored(disabled.store).days, isEmpty);
      },
    );

    test('deleting a task removes its sample', () async {
      final session = await open([_task('复习', 14 * 60, 60)]);
      await session.controller.saveTask(
        session.repo.plan.tasks.first.reschedule(start: 19 * 60),
        userReschedule: true,
      );
      expect(stored(session.store).day(day).moves, contains('复习'));
      await session.controller.deleteTask(session.repo.plan.tasks.first);
      expect(stored(session.store).day(day).moves, isEmpty);
    });

    test('accepting a system recommendation does not reinforce it', () async {
      final tasks = _scenario();
      final session = await open(tasks);
      final options = planner.options(tasks, planner.analyze(tasks));
      // Accepting B (the habit-preferred option) is the system's change.
      await session.controller.applyOption(options[1], session.repo.plan);
      expect(session.repo.writes, 1);
      expect(
        session.repo.plan.tasks.firstWhere((t) => t.id == '复习').start,
        19 * 60 + 32,
      );
      expect(stored(session.store).days, isEmpty);
    });

    test(
      'editing the same task back and forth through edits keeps one sample',
      () async {
        final session = await open([_task('复习', 14 * 60, 60)]);
        for (final start in [19 * 60, 20 * 60, 19 * 60]) {
          await session.controller.saveTask(
            session.repo.plan.tasks.first.reschedule(start: start),
            userReschedule: true,
          );
        }
        final moves = stored(session.store).day(day).moves;
        expect(moves, hasLength(1));
        expect(moves['复习']!.from, 14 * 60);
        expect(moves['复习']!.to, 19 * 60);
      },
    );
  });

  group('persistence and compatibility', () {
    final day = DateTime(2050, 4, 10);

    test('survives restart; clear keeps schedule and energy records', () async {
      final store = MemoryStore();
      store.put('ripple.plan.v2.2050-04-10', {
        'tasks': [_task('复习', 14 * 60, 60).toJson()],
      });
      store.put('ripple.energy.profile.v1', {
        'rhythm': 'balanced',
        'wake': 420,
        'sleep': 1380,
        'peak': 600,
      });
      store.put('ripple.energy.feedback.v1.2050-04-10', {'840': 'tired'});
      final snapshot = jsonEncode(store.records);
      final before = Map.of(store.records);

      final first = ProviderContainer(
        overrides: [energyStoreProvider.overrideWithValue(store)],
      );
      addTearDown(first.dispose);
      await first.read(habitMemoryProvider.future);
      await first
          .read(habitMemoryProvider.notifier)
          .setTightness(day, DayTightness.tight);
      await first
          .read(habitMemoryProvider.notifier)
          .recordReschedule(
            day: day,
            before: [_task('复习', 14 * 60, 60)],
            after: [_task('复习', 19 * 60, 60)],
            taskId: '复习',
          );
      expect(store.records[HabitMemory.storageKey], isNotNull);
      final persisted = store.records[HabitMemory.storageKey]!;
      expect(persisted['days']["2050-04-10"]['tightness'], 'tight');

      // Restart: a fresh container reads the same data back.
      final second = ProviderContainer(
        overrides: [energyStoreProvider.overrideWithValue(store)],
      );
      addTearDown(second.dispose);
      final reloaded = await second.read(habitMemoryProvider.future);
      expect(reloaded.tightnessOn(day), DayTightness.tight);
      expect(reloaded.day(day).moves['复习']!.to, 19 * 60);

      // Clearing habit data leaves the schedule and energy data untouched.
      await second.read(habitMemoryProvider.notifier).clear();
      expect(
        HabitMemory.fromJson(store.records[HabitMemory.storageKey]!).days,
        isEmpty,
      );
      expect(
        store.records['ripple.plan.v2.2050-04-10'],
        before['ripple.plan.v2.2050-04-10'],
      );
      expect(
        store.records['ripple.energy.profile.v1'],
        before['ripple.energy.profile.v1'],
      );
      expect(
        store.records['ripple.energy.feedback.v1.2050-04-10'],
        before['ripple.energy.feedback.v1.2050-04-10'],
      );
      expect(snapshot, isNotEmpty);
    });

    test(
      'old data without habit key loads empty and malformed data is safe',
      () async {
        final store = MemoryStore();
        store.put('ripple.energy.feedback.v1.2050-04-10', {'840': 'tired'});
        final container = ProviderContainer(
          overrides: [energyStoreProvider.overrideWithValue(store)],
        );
        addTearDown(container.dispose);
        final memory = await container.read(habitMemoryProvider.future);
        expect(memory.days, isEmpty);
        expect(memory.enabled, isTrue);
        expect(memory.learn(today: day, target: day).active, isFalse);

        store.put(HabitMemory.storageKey, {
          'enabled': 'yes',
          'days': {
            'bad': 'value',
            '2050-04-10': {'moves': 'not a map', 'tightness': 7},
          },
        });
        final container2 = ProviderContainer(
          overrides: [energyStoreProvider.overrideWithValue(store)],
        );
        addTearDown(container2.dispose);
        final broken = await container2.read(habitMemoryProvider.future);
        expect(broken.enabled, isTrue);
        expect(broken.days, isEmpty);
      },
    );

    test('disabled habit memory stops recording feedback too', () async {
      final store = MemoryStore();
      store.put(HabitMemory.storageKey, {'enabled': false, 'days': {}});
      final container = ProviderContainer(
        overrides: [energyStoreProvider.overrideWithValue(store)],
      );
      addTearDown(container.dispose);
      await container.read(habitMemoryProvider.future);
      await container
          .read(habitMemoryProvider.notifier)
          .setTightness(day, DayTightness.tight);
      final memory = HabitMemory.fromJson(
        store.records[HabitMemory.storageKey]!,
      );
      expect(memory.days, isEmpty);
      expect(memory.enabled, isFalse);
    });

    test(
      'pruning keeps the 28-day horizon without losing newer future data',
      () {
        var memory = HabitMemory();
        for (var i = 0; i < 40; i++) {
          memory = memory.withTightness(
            DateTime(day.year, day.month, day.day - i),
            DayTightness.tight,
          );
        }
        final pruned = memory.pruned(day);
        expect(pruned.days.length, 28);
        expect(pruned.day(day).tightness, DayTightness.tight);
        expect(
          pruned.day(DateTime(day.year, day.month, day.day - 27)).tightness,
          DayTightness.tight,
        );
        expect(
          pruned.day(DateTime(day.year, day.month, day.day - 28)).isEmpty,
          isTrue,
        );
      },
    );
  });

  group('interface', () {
    Future<void> pumpReview(
      WidgetTester tester, {
      required MemoryStore store,
      required _Repo repo,
      required List<ItineraryTask> tasks,
      required List<ReplanOption> options,
      required DateTime day,
    }) async {
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            planRepositoryProvider.overrideWithValue(repo),
            energyStoreProvider.overrideWithValue(store),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                ref.watch(itineraryProvider(day));
                return ReviewPage(
                  day: day,
                  plan: SavedPlan(tasks),
                  analysis: planner.analyze(tasks),
                  options: options,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    int firstRadioStart(WidgetTester tester, String id) {
      final tile = tester
          .widgetList<RadioListTile<ReplanOption>>(
            find.byType(RadioListTile<ReplanOption>),
          )
          .first;
      return tile.value.tasks.firstWhere((t) => t.id == id).start;
    }

    testWidgets(
      'ReviewPage shows B with a real reason, then C; nothing saves before confirmation',
      (tester) async {
        final now = planDay(DateTime.now());
        final day = DateTime(now.year + 1, 4, 1);
        final tasks = _scenario();
        final options = planner.options(tasks, planner.analyze(tasks));
        final store = MemoryStore();
        var memory = HabitMemory();
        for (var i = 1; i <= 3; i++) {
          memory = memory
              .withMove(
                DateTime(now.year, now.month, now.day - i),
                'task-$i',
                const HabitMove(
                  kind: EnergyKind.mental,
                  from: 14 * 60,
                  to: 19 * 60,
                ),
              )
              .withTightness(
                DateTime(now.year, now.month, now.day - i),
                DayTightness.tight,
              );
        }
        store.put(HabitMemory.storageKey, memory.toJson());
        final repo = _Repo(tasks);
        await pumpReview(
          tester,
          store: store,
          repo: repo,
          tasks: tasks,
          options: options,
          day: day,
        );

        expect(firstRadioStart(tester, '复习'), 18 * 60 + 2);
        expect(find.text(_tightReason), findsOneWidget);
        expect(repo.writes, 0);
        expect(
          repo.plan.tasks.firstWhere((t) => t.id == '复习').start,
          18 * 60 + 2,
        );

        final habitBefore = jsonEncode(store.records[HabitMemory.storageKey]);
        await tester.tap(find.byType(RadioListTile<ReplanOption>).first);
        await tester.pumpAndSettle();
        expect(repo.writes, 0);
        await tester.tap(find.widgetWithText(FilledButton, '确认并更新行程'));
        await tester.pumpAndSettle();
        expect(repo.writes, 1);
        expect(
          repo.plan.tasks.firstWhere((t) => t.id == '复习').start,
          18 * 60 + 2,
        );
        // Accepting the recommendation did not reinforce the habit record.
        expect(jsonEncode(store.records[HabitMemory.storageKey]), habitBefore);
      },
    );

    testWidgets(
      'turning habit memory off returns ReviewPage to A without a reason',
      (tester) async {
        final now = planDay(DateTime.now());
        final day = DateTime(now.year + 1, 4, 1);
        final tasks = _scenario();
        final options = planner.options(tasks, planner.analyze(tasks));
        final store = MemoryStore();
        var memory = HabitMemory(enabled: false);
        for (var i = 1; i <= 3; i++) {
          memory = memory
              .withMove(
                DateTime(now.year, now.month, now.day - i),
                'task-$i',
                const HabitMove(
                  kind: EnergyKind.mental,
                  from: 14 * 60,
                  to: 19 * 60,
                ),
              )
              .withTightness(
                DateTime(now.year, now.month, now.day - i),
                DayTightness.tight,
              );
        }
        store.put(HabitMemory.storageKey, memory.toJson());
        await pumpReview(
          tester,
          store: store,
          repo: _Repo(tasks),
          tasks: tasks,
          options: options,
          day: day,
        );
        expect(firstRadioStart(tester, '复习'), 16 * 60 + 32);
        expect(find.text(_slotReason), findsNothing);
        expect(find.text(_tightReason), findsNothing);
      },
    );

    testWidgets(
      'habit read failure falls back to the original ranking quietly',
      (tester) async {
        final now = planDay(DateTime.now());
        final day = DateTime(now.year + 1, 4, 1);
        final tasks = _scenario();
        final options = planner.options(tasks, planner.analyze(tasks));
        final store = MemoryStore()..throwing.add(HabitMemory.storageKey);
        await pumpReview(
          tester,
          store: store,
          repo: _Repo(tasks),
          tasks: tasks,
          options: options,
          day: day,
        );
        expect(firstRadioStart(tester, '复习'), 16 * 60 + 32);
        expect(find.text(_slotReason), findsNothing);
        expect(find.text(_tightReason), findsNothing);
      },
    );

    testWidgets('day tightness card can be skipped, changed and withdrawn', (
      tester,
    ) async {
      final store = MemoryStore();
      final day = DateTime(2026, 12, 20);
      Future<void> mount() async {
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [energyStoreProvider.overrideWithValue(store)],
            child: MaterialApp(
              home: Scaffold(
                body: ListView(children: [DayTightnessCard(day: day)]),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await mount();
      expect(find.text('这一天的安排感觉如何？'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('有点紧'), findsOneWidget);
      expect(find.text('刚刚好'), findsOneWidget);
      expect(find.text('比较宽松'), findsOneWidget);

      await tester.tap(find.text('有点紧'));
      await tester.pumpAndSettle();
      expect(
        HabitMemory.fromJson(store.records[HabitMemory.storageKey]!)
            .tightnessOn(day),
        DayTightness.tight,
      );
      expect(find.text('撤回'), findsOneWidget);

      // Changing the same day overwrites instead of adding.
      await tester.tap(find.text('刚刚好'));
      await tester.pumpAndSettle();
      var memory = HabitMemory.fromJson(store.records[HabitMemory.storageKey]!);
      expect(memory.tightnessOn(day), DayTightness.ok);
      expect(memory.days, hasLength(1));

      // Withdraw clears the day and the persisted record.
      await tester.tap(find.text('撤回'));
      await tester.pumpAndSettle();
      memory = HabitMemory.fromJson(store.records[HabitMemory.storageKey]!);
      expect(memory.tightnessOn(day), isNull);
      expect(memory.days, isEmpty);
      expect(find.text('撤回'), findsNothing);

      // Persisted selection survives a fresh mount.
      await tester.tap(find.text('比较宽松'));
      await tester.pumpAndSettle();
      await mount();
      expect(find.text('撤回'), findsOneWidget);
      expect(
        HabitMemory.fromJson(store.records[HabitMemory.storageKey]!)
            .tightnessOn(day),
        DayTightness.loose,
      );
    });

    testWidgets('memory page shows habits, toggles them and clears data', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final now = planDay(DateTime.now());
      final store = MemoryStore();
      store.put('ripple.energy.learning.v3', {'enabled': false});
      store.put('ripple.energy.feedback.v1.${planDayKey(now)}', {
        '840': 'tired',
      });
      var memory = HabitMemory();
      for (var i = 1; i <= 3; i++) {
        memory = memory
            .withMove(
              DateTime(now.year, now.month, now.day - i),
              'task-$i',
              const HabitMove(
                kind: EnergyKind.mental,
                from: 14 * 60,
                to: 19 * 60,
              ),
            )
            .withTightness(
              DateTime(now.year, now.month, now.day - i),
              DayTightness.tight,
            );
      }
      store.put(HabitMemory.storageKey, memory.toJson());
      final energySnapshot = jsonEncode(
        store.records['ripple.energy.feedback.v1.${planDayKey(now)}'],
      );

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [energyStoreProvider.overrideWithValue(store)],
          child: MaterialApp(home: EnergyMemoryPage(day: now)),
        ),
      );
      await tester.pumpAndSettle();

      // The energy calibration switch is off, yet the habit switch is usable.
      expect(find.text('已暂停校准。原有记录会保留，今天的反馈仍会影响当日预测。'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('参考安排习惯'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('脑力类安排倾向晚上'), findsOneWidget);
      expect(find.textContaining('近期常觉得安排偏紧'), findsOneWidget);

      await tester.tap(find.text('参考安排习惯'));
      await tester.pumpAndSettle();
      expect(
        HabitMemory.fromJson(store.records[HabitMemory.storageKey]!).enabled,
        isFalse,
      );
      expect(find.text('已暂停。已有记录保留，重新开启后继续积累。'), findsOneWidget);

      await tester.tap(find.text('参考安排习惯'));
      await tester.pumpAndSettle();
      expect(
        HabitMemory.fromJson(store.records[HabitMemory.storageKey]!).enabled,
        isTrue,
      );

      await tester.scrollUntilVisible(
        find.text('清除安排习惯'),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除安排习惯'));
      await tester.pumpAndSettle();
      expect(find.text('清除安排习惯？'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '清除'));
      await tester.pumpAndSettle();
      expect(
        HabitMemory.fromJson(store.records[HabitMemory.storageKey]!).days,
        isEmpty,
      );
      expect(
        jsonEncode(
          store.records['ripple.energy.feedback.v1.${planDayKey(now)}'],
        ),
        energySnapshot,
      );
    });

    testWidgets('manual editor save records the active reschedule', (
      tester,
    ) async {
      final day = DateTime(2050, 4, 10);
      final store = MemoryStore();
      final repo = _Repo([_task('复习', 14 * 60, 60)]);
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            planRepositoryProvider.overrideWithValue(repo),
            energyStoreProvider.overrideWithValue(store),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                ref.watch(itineraryProvider(day));
                return TaskEditor(day: day, task: repo.plan.tasks.first);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('开始时间　14:00'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始时间　14:00'));
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.at(0), '19');
      await tester.enterText(fields.at(1), '00');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('开始时间　19:00'), findsOneWidget);
      await tester.ensureVisible(find.text('保存行程'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存行程'));
      await tester.pumpAndSettle();
      expect(repo.writes, 1);
      final memory = HabitMemory.fromJson(
        store.records[HabitMemory.storageKey]!,
      );
      final move = memory.day(day).moves['复习'];
      expect(move, isNotNull);
      expect(move!.from, 14 * 60);
      expect(move.to, 19 * 60);
    });

    testWidgets('schedule bottom shows the optional tightness check-in', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final now = planDay(DateTime.now());
      final store = MemoryStore();
      final repo = _Repo([_task('复习', 14 * 60, 60)]);
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            planRepositoryProvider.overrideWithValue(repo),
            energyStoreProvider.overrideWithValue(store),
          ],
          child: const RippleApp(),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byType(ListView);
      await tester.dragUntilVisible(
        find.text('今天的安排感觉如何？'),
        list,
        const Offset(0, -200),
      );
      await tester.pumpAndSettle();
      expect(find.text('今天的安排感觉如何？'), findsOneWidget);
      expect(find.text('有点紧'), findsOneWidget);
      expect(find.text('刚刚好'), findsOneWidget);
      expect(find.text('比较宽松'), findsOneWidget);
      expect(now, isNotNull);
    });
  });
}
