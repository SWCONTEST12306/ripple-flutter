import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/duration_memory.dart';
import 'package:ripple_app/features/itinerary/energy_memory_page.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/habit_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';
import 'package:ripple_app/features/itinerary/task_editor.dart';

import 'habit_memory_test.dart' show MemoryStore;

const light = TaskEnergy(EnergyKind.routine, EnergyLevel.low, EnergyLevel.low);
final today = planDay(DateTime.now());
DateTime ago(int n) => DateTime(today.year, today.month, today.day - n);
List<MicroStep> recorded(int minutes) =>
    [MicroStep('准备', 15, light)].progress(0, spent: minutes, left: 0);
ItineraryTask task(
  String id, {
  List<MicroStep> steps = const [],
  Timing timing = Timing.flexible,
}) => ItineraryTask(
  id: id,
  title: '制作 PPT',
  start: 540,
  duration: 30,
  location: '',
  timing: timing,
  steps: steps,
);

class Plans implements PlanRepository {
  final plans = <DateTime, SavedPlan>{};
  @override
  Future<SavedPlan> load(DateTime day) async => plans[day] ?? SavedPlan([]);
  @override
  Future<void> save(DateTime day, SavedPlan plan) async {
    plans[day] = plan;
  }
}

void main() {
  late Plans repo;
  late MemoryStore store;
  late ProviderContainer scope;
  setUp(() {
    repo = Plans();
    store = MemoryStore();
    scope = ProviderContainer(
      overrides: [
        planRepositoryProvider.overrideWithValue(repo),
        energyStoreProvider.overrideWithValue(store),
      ],
    );
  });
  tearDown(() => scope.dispose());
  Future<void> save(int n, int minutes) async {
    final day = ago(n);
    final provider = itineraryProvider(day);
    repo.plans.putIfAbsent(day, () => SavedPlan([task('item-$n')]));
    final original = (await scope.read(provider.future)).tasks.single;
    await scope.read(provider.notifier).saveSteps(original, recorded(minutes));
  }

  Future<void> seed() async {
    await save(1, 40);
    await save(2, 55);
    await save(3, 400);
  }

  test(
    'partial logs, checkbox, missing and generated values do not confirm time',
    () {
      final partial = [MicroStep('写作', 60, light)]
          .progress(0, spent: 10, left: 50);
      expect(partial.toggle(0).hasActualTime, isFalse);
      expect(recorded(0).hasActualTime, isFalse);
      expect(recorded(20).toggle(0).hasActualTime, isFalse);
      final json = recorded(23).single.toJson();
      expect(MicroStep.read([json]).hasActualTime, isTrue);
      expect(MicroStep.read([json], generated: true).hasActualTime, isFalse);
      expect(
        MicroStep.read([json..remove('confirmedTime')]).hasActualTime,
        isFalse,
      );
    },
  );

  test(
    'timings are date bounded and deduplicated, forget preserves progress',
    () async {
      await seed();
      await save(2, 52);
      await save(28, 10);
      await save(-1, 15);
      final memory = await scope.read(habitMemoryProvider.future);
      final encoded = jsonEncode(memory);
      expect(encoded, isNot(contains('制作')));
      expect(HabitMemory.fromJson(jsonDecode(encoded)).timed.length, 3);
      final provider = durationHistoryProvider(today);
      final entry = (await scope.read(provider.future))['制作 ppt']!;
      expect(entry.suggested, 52);
      expect(entry.samples.length, 3);
      expect(
        (await scope.read(durationHistoryProvider(ago(2)).future))
            .values
            .single
            .suggested,
        isNull,
      );
      await scope
          .read(habitMemoryProvider.notifier)
          .forgetTimings(entry.samples.map((s) => (day: s.day, id: s.id)));
      expect(await scope.read(provider.future), isEmpty);
      expect(repo.plans[ago(2)]!.tasks.single.steps.spentMinutes, 52);
    },
  );

  test('manual tie-break gives an explicit reason and keeps fixed tasks', () {
    ItineraryTask item(
      String id,
      int start,
      int length, {
      bool fixed = false,
    }) => ItineraryTask(
      id: id,
      title: id,
      start: start,
      duration: length,
      location: '',
      timing: fixed ? Timing.fixed : Timing.flexible,
    );
    final tasks = [
      item('复习', 1082, 60),
      item('整理', 1052, 120),
      item('上课', 913, 60, fixed: true),
    ];
    const planner = Planner();
    final options = planner.options(tasks, planner.analyze(tasks));
    final preference = const HabitMemory()
        .setSlot(EnergyKind.mental, HabitSlot.evening)
        .learn(today: today, target: today);
    final ranked = rankOptionsWithHabit(
      options: options,
      original: tasks,
      preference: preference,
    );
    expect(ranked.options.first, same(options[1]));
    expect(ranked.reason, contains('你设置的偏好'));
    expect(
      ranked.options.first.tasks.singleWhere((t) => t.id == '上课').start,
      913,
    );
  });

  test('each date has one vote despite multiple entries', () {
    final history = DurationHistory('复习', [
      for (final m in [10, 10, 10, 10]) (day: today, id: 'a', minutes: m),
      (day: ago(1), id: 'b', minutes: 60),
      (day: ago(2), id: 'c', minutes: 100),
    ]);
    expect(history.suggested, 60);
  });

  test(
    'disabling, reopening and deleting a task invalidate suggestions',
    () async {
      await seed();
      final control = scope.read(habitMemoryProvider.notifier);
      await control.setEnabled(false);
      await save(4, 10);
      expect(await scope.read(durationHistoryProvider(today).future), isEmpty);
      await control.setEnabled(true);
      expect(scope.read(habitMemoryProvider).requireValue.timed.length, 3);
      final provider = itineraryProvider(ago(1));
      final original = scope.read(provider).requireValue.tasks.single;
      await scope
          .read(provider.notifier)
          .saveSteps(original, original.steps.toggle(0));
      await scope
          .read(itineraryProvider(ago(2)).notifier)
          .deleteTask(task('item-2'));
      expect(
        (await scope.read(durationHistoryProvider(today).future))
            .values
            .single
            .samples
            .length,
        1,
      );
    },
  );

  test(
    'manual slot overrides learned slot until reset, round-trips and clears',
    () async {
      var memory = HabitMemory.fromJson({'days': {}});
      for (var i = 0; i < 3; i++) {
        memory = memory.withMove(
          ago(i),
          'x',
          const HabitMove(kind: EnergyKind.mental, from: 540, to: 840),
        );
      }
      store.put(HabitMemory.storageKey, memory.toJson());
      await scope.read(habitMemoryProvider.future);
      final control = scope.read(habitMemoryProvider.notifier);
      await control.setSlot(EnergyKind.mental, HabitSlot.evening);
      HabitSlot? current() =>
          HabitMemory.fromJson(store.records[HabitMemory.storageKey]!)
              .learn(today: today, target: today)
              .slotFor(EnergyKind.mental);
      expect(current(), HabitSlot.evening);
      await control.setSlot(EnergyKind.mental, null);
      expect(current(), HabitSlot.afternoon);
      await control.clear();
      expect(current(), isNull);
    },
  );

  test('soft start preference respects fixed boundaries and dependencies', () {
    const planner = MicroPlanner(
      preferredSlots: {EnergyKind.routine: HabitSlot.evening},
    );
    const input = EnergyInput(EnergyProfile(), {});
    final steps = [
      MicroStep('一', 10, light),
      MicroStep('二', 10, light, after: [1]),
    ];
    final flexible = task('a', steps: steps);
    final fixed = task('a', steps: steps, timing: Timing.fixed);
    expect(planner.plan([flexible], flexible, input).steps.first.start, 1080);
    final results = planner.plan([fixed], fixed, input).steps;
    expect(results.first.start, greaterThanOrEqualTo(540));
    expect(results.last.end, lessThanOrEqualTo(570));
    expect(results.last.start, greaterThanOrEqualTo(results.first.end!));
  });

  testWidgets('new flexible task adopts a suggestion only on tap', (
    tester,
  ) async {
    await seed();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(home: TaskEditor(day: today)),
      ),
    );
    await tester.pumpAndSettle();
    final title = find.widgetWithText(TextFormField, '行程名称');
    await tester.enterText(title, '制作 ppt');
    await tester.pumpAndSettle();
    expect(find.text('30'), findsOneWidget);
    await tester.ensureVisible(find.text('采用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('采用'));
    await tester.pumpAndSettle();
    expect(find.text('55'), findsOneWidget);
    expect(repo.plans.containsKey(today), isFalse);
  });

  testWidgets('compact memory center exposes evidence and forgets one task', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await seed();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          home: EnergyMemoryPage(day: today, habitsFirst: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('偏好时段'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('偏好时段'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('任务用时'));
    await tester.pumpAndSettle();
    expect(find.textContaining('建议 55 分钟'), findsOneWidget);
    final forget = find.byTooltip('忘记这项用时');
    await tester.ensureVisible(forget);
    await tester.pumpAndSettle();
    await tester.tap(forget);
    await tester.pumpAndSettle();
    await tester.tap(find.text('忘记'));
    await tester.pumpAndSettle();
    expect(find.textContaining('建议 55 分钟'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
