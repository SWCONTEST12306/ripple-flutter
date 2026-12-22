import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/micro_review.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';
import 'package:ripple_app/main.dart';

const light = TaskEnergy(EnergyKind.routine, EnergyLevel.low, EnergyLevel.low);
const input = EnergyInput(EnergyProfile(wake: 540, sleep: 600), {});
const planner = MicroPlanner();
const nextStart = minutesPerDay + 540;

ItineraryTask job(
  String id, {
  List<MicroStep> steps = const [],
  int start = 540,
  int duration = 60,
  Timing timing = Timing.flexible,
  List<String> after = const [],
}) => ItineraryTask(
  id: id,
  title: id,
  start: start,
  duration: duration,
  steps: steps,
  location: '',
  timing: timing,
  after: after,
);

final chain = job(
  '答辩准备',
  steps: [
    MicroStep('收集资料', 15, light, done: true, spent: 12),
    MicroStep('撰稿', 40, light, after: [1]),
    MicroStep('彩排', 25, light, after: [2]),
  ],
);

class _Store implements PlanRepository {
  final rows = <DateTime, SavedPlan>{};
  @override
  Future<SavedPlan> load(DateTime day) async => rows[day] ?? SavedPlan([]);
  @override
  Future<void> save(DateTime day, SavedPlan plan) async {
    rows[day] = SavedPlan(
      [
        for (final t in plan.tasks)
          ItineraryTask.fromJson(jsonDecode(jsonEncode(t))),
      ],
      appliedTitle: plan.appliedTitle,
      appliedNotices: plan.appliedNotices,
    );
  }
}

void main() {
  MicroPlan run(
    ItineraryTask owner, {
    int from = 540,
    List<ItineraryTask> others = const [],
    List<ItineraryTask> yesterday = const [],
    List<ItineraryTask>? next = const [],
    EnergyInput tomorrow = input,
  }) => planner.continuePlan(
    owner: owner,
    today: [owner, ...others],
    energy: input,
    previous: yesterday,
    from: from,
    tomorrow: next,
    nextEnergy: tomorrow,
  );

  test(
    'one ordered chain spans dates and keeps the actual completion gates',
    () {
      final result = run(chain);
      expect(result.steps.map((s) => s.start), [null, 540, nextStart]);
      expect(result.steps.completed, 1);
      expect(result.steps.last.timeLabel, '次日 09:00–09:25');
      expect(() => result.steps.toggle(2), throwsFormatException);
      final finished = result.steps.toggle(1);
      expect(finished[2].tomorrow, isTrue);
      expect(finished.toggle(2).completed, 3);
      expect(finished.toggle(1)[2].start, isNull);
      final original = chain.reschedule(steps: result.steps);
      expect(microWorkload([original]).single.title, '撰稿');
      expect(carriedSteps([original]).single.block.title, '彩排');
      final restored = ItineraryTask.fromJson(jsonDecode(jsonEncode(original)));
      expect(restored.toJson(), original.toJson());
    },
  );

  test('an early finish pulls work forward and a delay pushes it back', () {
    final steps = run(chain).steps;
    final faster = steps.progress(1, spent: 18, left: 10);
    expect(faster.spentMinutes, 30);
    expect(faster.remainingMinutes, 35);
    final revised = run(chain.reschedule(steps: faster), from: 560);
    expect(revised.scheduled, [1, 2]);
    expect(revised.steps[1].end! - revised.steps[1].start!, 10);
    expect(revised.steps[2].end!, lessThanOrEqualTo(600));
    expect(revised.steps[2].tomorrow, isFalse);
    final late = faster.progress(1, spent: 42, left: 30);
    final slipped = run(chain.reschedule(steps: late), from: 585);
    expect(slipped.steps[1].tomorrow, isTrue);
    expect(
      slipped.steps[2].start!,
      greaterThanOrEqualTo(slipped.steps[1].end!),
    );
    expect(slipped.steps[1].spent, 42);
    expect(slipped.steps[1].minutes, 40);
    expect(() => late.progress(2, spent: 2, left: 5), throwsFormatException);
    final ai = MicroStep.fromAI(jsonEncode({'steps': slipped.steps}));
    expect(ai.spentMinutes, 0);
    expect(ai[1].remaining, 40);
    expect(ai.hasTimes, isFalse);
  });

  test('protects fixed times, same-day successors and opt-out', () {
    for (final timing in [Timing.fixed, Timing.reservation]) {
      expect(run(job('锁定', steps: chain.steps, timing: timing)).pending, [2]);
    }
    expect(
      run(
        chain,
        others: [
          job('下游', start: 610, after: [chain.id]),
        ],
      ).pending,
      [2],
    );
    expect(run(chain, next: null).pending, [2]);
    expect(run(chain, next: [job('已满')]).pending, [2]);
  });

  test(
    'handles identical IDs, carried slots and actual next-day constraints',
    () {
      final other = job(
        '另一项',
        start: 720,
        steps: [MicroStep('先排', 10, light, start: nextStart)],
      );
      final result = run(
        chain,
        others: [other],
        next: [job(chain.id, start: 550, duration: 20)],
      );
      expect(result.steps.last.start, nextStart + 30);
      final prior = chain.reschedule(steps: result.steps);
      final carried = carriedSteps([prior]).single;
      expect(carried.conflicts([job('临时会', start: 580)]), isTrue);
      final local = run(
        job('当天', steps: [MicroStep('占用', 40, light)]),
        yesterday: [prior],
        next: null,
      );
      expect(local.scheduled, isEmpty);
      final shifted = run(
        chain,
        tomorrow: const EnergyInput(EnergyProfile(wake: 840, sleep: 900), {}),
      );
      expect(shifted.steps.last.start, minutesPerDay + 840);
    },
  );

  test('a displaced prerequisite releases both days and survives reload', () {
    final task = chain.reschedule(steps: run(chain).steps);
    final updated = SavedPlan([task]).withTasks([task, job('冲突', duration: 5)]);
    final read = ItineraryTask.fromJson(
      jsonDecode(jsonEncode(updated.tasks.first)),
    );
    expect(read.steps.hasTimes, isFalse);
    expect(read.steps[1].displaced, isTrue);
    expect(read.steps[2].displaced, isTrue);
    expect(read.steps.first.done, isTrue);
    expect(run(read).steps.any((s) => s.displaced), isFalse);
  });

  test(
    'rejects stale next-day preview, saves only one source record on retry',
    () async {
      final store = _Store();
      final day = adjacentDay(planDay(DateTime.now()), 1);
      final next = adjacentDay(day, 1);
      store.rows[day] = SavedPlan(
        [chain],
        appliedTitle: '方案',
        appliedNotices: ['n'],
      );
      final scope = ProviderContainer(
        overrides: [planRepositoryProvider.overrideWithValue(store)],
      );
      addTearDown(scope.dispose);
      final provider = itineraryProvider(day);
      final snapshot = await scope.read(provider.future);
      final controller = scope.read(provider.notifier);
      final empty = await store.load(next);
      final result = run(chain);
      Future<void> save() => controller.saveSteps(
        chain,
        result.steps,
        preview: snapshot,
        relatedDays: {next: empty},
      );
      store.rows[next] = SavedPlan([job('临时会')]);
      await expectLater(save(), throwsFormatException);
      expect(store.rows[day], same(snapshot));
      store.rows[next] = empty;
      await save();
      final saved = await store.load(day);
      expect(saved.tasks.single.steps.last.tomorrow, isTrue);
      expect(saved.appliedNotices, {'n'});
      expect(saved.appliedTitle, '方案');
      expect(await store.load(next), same(empty));
      await controller.saveSteps(
        saved.tasks.single,
        saved.tasks.single.steps.untimed,
      );
      expect(carriedSteps((await store.load(day)).tasks), isEmpty);
    },
  );

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> app(WidgetTester tester, _Store store) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final today = planDay(DateTime.now());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          planRepositoryProvider.overrideWithValue(store),
          energyInputProvider(today).overrideWithValue(
            const EnergyInput(EnergyProfile(), {}, from: minutesPerDay),
          ),
          energyInputProvider(adjacentDay(today, 1)).overrideWithValue(input),
        ],
        child: const RippleApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'record progress, preview both modes, confirm only the remaining minutes',
    (tester) async {
      final store = _Store();
      final today = planDay(DateTime.now());
      store.rows[today] = SavedPlan([
        job('准备报告', steps: [MicroStep('写报告', 40, light)]),
      ]);
      await app(tester, store);
      await tap(tester, find.byTooltip('微步拆解'));
      await tap(tester, find.byTooltip('记录第 1 步进度'));
      await tester.enterText(find.byType(TextFormField).first, '25');
      await tester.pumpAndSettle();
      await tap(tester, find.text('更新进度'));
      expect(find.textContaining('预计还需 15 分钟'), findsOneWidget);
      expect(find.textContaining('建议下一步'), findsOneWidget);
      await tap(tester, find.text('按进度重排'));
      expect(find.textContaining('其中 1 步续到次日'), findsOneWidget);
      await tap(tester, find.byType(SwitchListTile));
      expect(find.text('返回清单'), findsOneWidget);
      expect(store.rows[today]!.tasks.single.steps.spentMinutes, 0);
      await tap(tester, find.byType(SwitchListTile));
      await tap(tester, find.text('确认并保存'));
      final saved = store.rows[today]!.tasks.single.steps.single;
      expect(saved.spent, 25);
      expect(saved.remaining, 15);
      expect(saved.tomorrow, isTrue);
      expect(find.textContaining('次日续排 1 步'), findsOneWidget);
    },
  );

  testWidgets('an empty destination shows the carry and updates its source', (
    tester,
  ) async {
    final store = _Store();
    final yesterday = adjacentDay(planDay(DateTime.now()), -1);
    store.rows[yesterday] = SavedPlan([
      job('文稿', steps: [MicroStep('核对资料', 15, light, start: nextStart)]),
    ]);
    await app(tester, store);
    expect(find.text('微步安排 · 1 步'), findsOneWidget);
    await tap(tester, find.text('核对资料'));
    await tap(tester, find.byType(Checkbox).first);
    await tap(tester, find.text('保存微步'));
    expect(store.rows.length, 1);
    expect(store.rows[yesterday]!.tasks.single.steps.single.done, isTrue);
    expect(find.text('微步安排 · 1 步'), findsNothing);
  });
}
