import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';
import 'package:ripple_app/main.dart';

const light = TaskEnergy(EnergyKind.routine, EnergyLevel.low, EnergyLevel.low);
const focus = TaskEnergy(EnergyKind.mental, EnergyLevel.high, EnergyLevel.high);
const input = EnergyInput(EnergyProfile(), {});
const planner = MicroPlanner();

ItineraryTask item(
  String id,
  int start,
  int length, {
  List<MicroStep> steps = const [],
  List<String> after = const [],
  int transfer = 0,
  Timing timing = Timing.flexible,
}) => ItineraryTask(
  id: id,
  title: id,
  start: start,
  duration: length,
  location: '',
  timing: timing,
  after: after,
  transfer: transfer,
  steps: steps,
);

class _Plans implements PlanRepository {
  _Plans(this.plan);
  SavedPlan plan;
  @override
  Future<SavedPlan> load(DateTime day) async => plan;
  @override
  Future<void> save(DateTime day, SavedPlan next) async {
    plan = next;
  }
}

void main() {
  test(
    'uses two exact gaps around transit without blocking a later dependent',
    () {
      final task = item(
        '答辩',
        590,
        50,
        after: ['课'],
        transfer: 5,
        steps: [
          MicroStep('列出要点', 10, light),
          MicroStep('写提纲', 20, focus, after: [1]),
        ],
      );
      final plan = planner.plan(
        [
          item('课', 500, 70),
          task,
          item('开会', 590, 20),
          item('彩排', 640, 30, after: ['答辩'], transfer: 10),
        ],
        task,
        input,
      );
      expect(plan.steps.map((s) => s.start), [575, 610]);
      expect(task.steps.hasTimes, isFalse);
      expect(plan.pending, isEmpty);
    },
  );

  test(
    'respects sleep, naps, a point event, other micro steps and current time',
    () {
      final task = item('写作', 540, 15, steps: [MicroStep('草稿', 15, light)]);
      final other = item(
        '整理',
        480,
        15,
        steps: [MicroStep('归档', 15, light, start: 570)],
      );
      final rows = [task, other, item('提醒', 539, 0)];
      const short = EnergyInput(
        EnergyProfile(wake: 500, sleep: 600, nap: 540),
        {},
        from: 525,
      );
      expect(planner.plan(rows, task, short).steps.single.start, 585);
      expect(planner.plan(rows, task, short, from: 586).scheduled, isEmpty);
      expect(
        planner.plan(rows, task, input, from: minutesPerDay).scheduled,
        isEmpty,
      );
      expect(
        microStartMinute(DateTime(2026, 1, 1), DateTime(2026, 1, 2)),
        minutesPerDay,
      );
      expect(
        microStartMinute(DateTime(2026, 1, 2), DateTime(2026, 1, 2, 10, 12)),
        612,
      );
    },
  );

  test('work follows a personal peak and independent axis feedback', () {
    final task = item('写作', 500, 20, steps: [MicroStep('初稿', 20, focus)]);
    int start(EnergyInput e) =>
        planner.plan([task], task, e).steps.single.start!;
    final early = start(
      const EnergyInput(EnergyProfile(rhythm: Rhythm.early), {}),
    );
    final late = start(
      const EnergyInput(EnergyProfile(rhythm: Rhythm.late), {}),
    );
    expect(late - early, greaterThan(300));
    const mental = EnergyInput(
      EnergyProfile(),
      {},
      from: 600,
      specific: {
        EnergyAxis.mental: {600: EnergyMood.drained},
      },
    );
    const physical = EnergyInput(
      EnergyProfile(),
      {},
      from: 600,
      specific: {
        EnergyAxis.physical: {600: EnergyMood.drained},
      },
    );
    expect(start(mental), greaterThan(start(physical) + 80));
  });

  test('uses small gap before a long step and never double counts the parent workload', () {
    final task = item(
      '写作',
      540,
      100,
      steps: [MicroStep('写初稿', 40, focus), MicroStep('找资料', 10, light)],
      timing: Timing.fixed,
    );
    final plan = planner.plan([task, item('会议', 550, 50)], task, input);
    expect(plan.scheduled, [1, 0]);
    expect(plan.steps.first.start, 600);
    final work = microWorkload([task.reschedule(steps: plan.steps)]);
    expect(work.map((t) => t.title), ['写初稿', '找资料']);
    expect(work.fold<int>(0, (total, t) => total + t.duration), 50);
  });

  test(
    'unplaceable chains stay pending while independent work fits a reservation',
    () {
      final task = item(
        '演示',
        780,
        15,
        timing: Timing.reservation,
        steps: [
          MicroStep('演示', 20, light),
          MicroStep('答疑', 5, light, after: [1]),
          MicroStep('开场', 15, light),
          MicroStep('已做', 5, light, done: true),
        ],
      );
      final plan = planner.plan([task], task, input);
      expect(plan.pending, [0, 1]);
      expect(plan.reason(1), contains('前置'));
      expect(plan.scheduled, [2]);
      expect(plan.steps[2].start, 780);
      expect(plan.steps.last.done, isTrue);
    },
  );

  test('persisted slots survive JSON and imports invalidate only conflicting chains', () {
    final task = item(
      '答辩',
      780,
      30,
      steps: [
        MicroStep('写提纲', 20, focus, start: 600),
        MicroStep('试讲', 10, light, start: 640, after: [1]),
        MicroStep('找图片', 5, light, start: 720),
      ],
    );
    final loaded = ItineraryTask.fromJson(jsonDecode(jsonEncode(task)));
    expect(loaded.steps.first.timeLabel, '10:00–10:20');
    final next = SavedPlan([loaded]).withTasks([loaded, item('临时会', 610, 10)]);
    expect(next.tasks.first.steps.map((s) => s.start), [null, null, 720]);
    expect(loaded.steps.toggle(0)[1].start, 640);
    expect(loaded.steps.toggle(0).toggle(0)[1].start, isNull);
    expect(
      MicroStep.fromAI(jsonEncode({'steps': loaded.steps})).hasTimes,
      isFalse,
    );
  });

  test(
    'a changed day aborts saving a preview even if the owner did not change',
    () async {
      final task = item('答辩', 900, 40, steps: [MicroStep('演练', 10, light)]);
      final store = _Plans(SavedPlan([task]));
      final scope = ProviderContainer(
        overrides: [planRepositoryProvider.overrideWithValue(store)],
      );
      addTearDown(scope.dispose);
      final provider = itineraryProvider(
        planDay(DateTime.now().add(const Duration(days: 2))),
      );
      final snapshot = await scope.read(provider.future);
      final result = planner.plan(snapshot.tasks, task, input);
      store.plan = SavedPlan([
        task,
        item('临时会', result.steps.first.start!, 30),
      ]);
      await expectLater(
        scope
            .read(provider.notifier)
            .saveSteps(task, result.steps, preview: snapshot),
        throwsFormatException,
      );
      expect(store.plan.tasks, hasLength(2));
      expect(store.plan.tasks.first.steps.hasTimes, isFalse);
    },
  );

  test(
    'seeded fragmented days never overlap, violate chains or leave awake hours',
    () {
      final random = Random(282);
      for (var sample = 0; sample < 35; sample++) {
        final task = item(
          'task',
          600,
          35,
          steps: [
            for (int i = 0; i < 8; i++)
              MicroStep(
                'step $i',
                random.nextInt(45) + 1,
                random.nextBool() ? focus : light,
                after: i > 0 && random.nextBool()
                    ? [random.nextInt(i) + 1]
                    : [],
              ),
          ],
        );
        final busy = [
          for (int i = 0; i < 10; i++)
            item('busy$i', 420 + random.nextInt(550), 1 + random.nextInt(80)),
        ];
        final profile = EnergyProfile(sleep: 1020, nap: 730);
        final from = 420 + random.nextInt(350);
        final p = planner.plan(
          [task, ...busy],
          task,
          EnergyInput(profile, {}, from: from),
        );
        int end = from;
        for (final i in p.scheduled) {
          final s = p.steps[i];
          expect(s.start!, greaterThanOrEqualTo(end));
          end = s.end!;
          for (final n in s.after) {
            expect(p.steps[n - 1].end!, lessThanOrEqualTo(s.start!));
          }
          for (var t = s.start!; t < end; t++) {
            if (!profile.awake(t) ||
                profile.napping(t) ||
                busy.any((b) => b.start <= t && t < b.end)) {
              fail('overlap on day $sample at $t');
            }
          }
        }
      }
    },
  );

  testWidgets(
    'timeline preview cancels safely, confirms and clears on a compact screen',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final task = item(
        '答辩准备',
        900,
        25,
        steps: [
          MicroStep('草稿', 15, focus),
          MicroStep('核对', 10, light, after: [1]),
        ],
      );
      final store = _Plans(SavedPlan([task]));
      final today = planDay(DateTime.now());
      final tomorrow = DateTime(today.year, today.month, today.day + 1);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            planRepositoryProvider.overrideWithValue(store),
            energyInputProvider(tomorrow).overrideWithValue(
              const EnergyInput(EnergyProfile(wake: 0, sleep: 1439), {}),
            ),
          ],
          child: const RippleApp(),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.byIcon(Icons.calendar_today_outlined).first);
      final calendar = find.byType(CalendarDatePicker);
      final labels = MaterialLocalizations.of(tester.element(calendar));
      if (tomorrow.month != today.month) {
        await tap(find.byTooltip(labels.nextMonthTooltip));
      }
      await tap(
        find.descendant(of: calendar, matching: find.text('${tomorrow.day}')),
      );
      await tap(find.text(labels.okButtonLabel));
      await tap(find.byTooltip('微步拆解'));
      await tap(find.text('智能安排'));
      expect(find.text('微步安排预览'), findsOneWidget);
      expect(store.plan.tasks.single.steps.hasTimes, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap(find.text('智能安排'));
      await tap(find.text('确认并保存'));
      expect(store.plan.tasks.single.steps.hasTimes, isTrue);
      await tap(find.text('微步安排 · 2 步'));
      await tap(find.text('草稿'));
      await tap(find.text('清除微步时间'));
      await tap(find.text('保存微步'));
      expect(store.plan.tasks.single.steps.hasTimes, isFalse);
      expect(store.plan.tasks.single.steps.length, 2);
    },
  );
}
