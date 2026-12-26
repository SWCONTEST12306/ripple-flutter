import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/energy_memory_page.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/habit_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/personal_memory_page.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';
import 'package:ripple_app/features/itinerary/review_page.dart';
import 'package:ripple_app/features/itinerary/task_editor.dart';

import 'habit_memory_test.dart' show MemoryStore;
import 'memory_v2_test.dart' show Plans;

final today = planDay(DateTime.now());
DateTime ago(int n) => DateTime(today.year, today.month, today.day - n);
const key = (person: true, name: '小明');
const alias = (person: false, name: '实验室');
ItineraryTask task(
  String id,
  int start,
  int duration, {
  bool fixed = false,
  String location = '',
  List<String> people = const [],
}) => ItineraryTask(
  id: id,
  title: id,
  start: start,
  duration: duration,
  timing: fixed ? Timing.fixed : Timing.flexible,
  location: location,
  people: people,
);
final tasks = [
  task('复习', 1082, 60),
  task('整理', 1052, 120),
  task('上课', 913, 60, fixed: true),
];
const planner = Planner();
final options = planner.options(tasks, planner.analyze(tasks));
final meeting = task('讨论', 700, 30, location: '图书馆', people: ['小明']);

void main() {
  late MemoryStore store;
  late Plans repo;
  late ProviderContainer scope;
  setUp(() {
    store = MemoryStore();
    repo = Plans();
    scope = ProviderContainer(
      overrides: [
        energyStoreProvider.overrideWithValue(store),
        planRepositoryProvider.overrideWithValue(repo),
      ],
    );
  });
  tearDown(() => scope.dispose());

  test(
    'local sentences give typed drafts and reject unsupported instructions',
    () {
      for (final line in ['记住，和小明见面通常在图书馆。', '我和小明一般在图书馆见面', '跟小明讨论项目在图书馆']) {
        final draft = MemoryDraft.parse(line) as PlaceDraft;
        expect(draft.key, key);
        expect(draft.location, '图书馆');
      }
      for (final line in ['实验室就是计算机楼 403', '以后我说实验室，默认就是计算机楼 403']) {
        final draft = MemoryDraft.parse(line) as PlaceDraft;
        expect(draft.key, alias);
        expect(draft.location, '计算机楼 403');
      }
      for (final line in ['我喜欢晚上编程', '把脑力类任务安排在晚上', '我习惯在晚上写代码']) {
        final draft = MemoryDraft.parse(line) as SlotDraft;
        expect(draft.kind, EnergyKind.mental);
        expect(draft.slot, HabitSlot.evening);
      }
      for (final line in [
        '我不喜欢晚上编程',
        '实验室不是东楼',
        '今天和小明见面在东楼',
        '不知道',
        '和小明、小王见面在学校',
      ]) {
        expect(MemoryDraft.parse(line), isNull, reason: line);
      }
    },
  );

  test('old and damaged records are ignored without losing V2', () {
    final data = const HabitMemory()
        .setSlot(EnergyKind.mental, HabitSlot.evening)
        .toJson();
    expect(HabitMemory.fromJson(data).personal.isEmpty, isTrue);
    data['personal'] = {
      'places': [
        null,
        {},
        {'name': 42},
        {'name': '', 'location': 'A', 'person': true},
      ],
      'choices': {
        '2026-02-31': 'later',
        'wrong': 'earlier',
        '2026-10-10': 'invalid',
      },
    };
    final restored = HabitMemory.fromJson(data);
    expect(restored.personal.isEmpty, isTrue);
    expect(restored.manual[EnergyKind.mental], HabitSlot.evening);
  });

  test(
    'place votes ignore ambiguity, group events, demo tasks and repeats',
    () {
      final other = meeting.reschedule(location: '东楼');
      final group = task('群聊', 500, 40, location: '东楼', people: ['小明', '小王']);
      final days = [
        [meeting, meeting],
        [meeting],
        [other],
        [meeting, other],
        [group],
        planner.example(),
      ];
      expect(PersonalMemory.discover(days), isEmpty);
      days.add([meeting]);
      expect(PersonalMemory.discover(days).single, (
        person: '小明',
        location: '图书馆',
        days: 3,
        total: 4,
      ));
      expect(
        PersonalMemory.discover([
          ...days,
          [other],
          [other],
        ]),
        isEmpty,
      );
    },
  );

  test(
    'a V3 record survives unrelated writes, can be replaced and cleared',
    () async {
      await scope.read(habitMemoryProvider.future);
      final c = scope.read(habitMemoryProvider.notifier);
      await c.remember(MemoryDraft.parse('和小明见面在图书馆')!);
      final change = MemoryDraft.parse('和小明见面在东楼')!;
      expect(
        change.previous(scope.read(habitMemoryProvider).requireValue),
        '图书馆',
      );
      await c.remember(change);
      await c.remember(MemoryDraft.parse('我喜欢晚上编程')!);
      await c.setTightness(today, DayTightness.tight);
      await c.recordTiming(today, 'abc', true);
      await c.recordChoice(MoveChoice.earlier);
      final data = store.records[HabitMemory.storageKey]!;
      expect(jsonEncode(data), isNot(contains('我喜欢')));
      final loaded = HabitMemory.fromJson(data);
      expect(loaded.personal.places[key], '东楼');
      expect(loaded.personal.choices, isEmpty);
      expect(loaded.manual[EnergyKind.mental], HabitSlot.evening);
      await c.forgetPlace(key);
      expect(
        scope.read(habitMemoryProvider).requireValue.personal.places,
        isEmpty,
      );
      await c.enableChoices(true);
      await c.setEnabled(false);
      await c.recordChoice(MoveChoice.later);
      expect(
        scope.read(habitMemoryProvider).requireValue.personal.choices,
        isEmpty,
      );
      await c.clear();
      expect(scope.read(habitMemoryProvider).requireValue.isEmpty, isTrue);
    },
  );

  test('direction needs a real choice with the same task and cost', () {
    expect(comparableChoice(tasks, options, options.first), MoveChoice.earlier);
    expect(comparableChoice(tasks, options, options[1]), MoveChoice.later);
    expect(comparableChoice(tasks, options, options[2]), isNull);
    expect(comparableChoice(tasks, [options.first], options.first), isNull);
    for (final changed in [
      tasks.first.reschedule(start: 1200),
      tasks.first.reschedule(start: 1172, duration: 40),
      tasks.first.reschedule(start: 1500),
    ]) {
      final other = ReplanOption('调整', '', [changed, ...tasks.skip(1)]);
      expect(comparableChoice(tasks, [options.first, other], other), isNull);
    }
  });

  test(
    'one direction per confirmation day, expiry, threshold and manual priority',
    () {
      var p = const PersonalMemory(learning: true)
          .record(ago(28), MoveChoice.earlier)
          .record(ago(2), MoveChoice.earlier)
          .record(ago(1), MoveChoice.later)
          .record(ago(1), MoveChoice.earlier);
      expect(p.preference(today), isNull);
      p = p.record(ago(1), MoveChoice.later).record(today, MoveChoice.later);
      expect(p.choices.length, 3);
      expect(p.preference(today), MoveChoice.later);
      final m = HabitMemory.fromJson(
        jsonDecode(jsonEncode(HabitMemory(personal: p))),
      );
      HabitRanking rank(HabitMemory h) => rankOptionsWithHabit(
        options: options,
        original: tasks,
        preference: h.learn(today: today, target: today),
      );
      expect(rank(m).options.first, same(options[1]));
      expect(rank(m).reason, contains('推迟'));
      expect(
        rank(m.setSlot(EnergyKind.mental, HabitSlot.afternoon)).options.first,
        same(options.first),
      );
      expect(rank(m.withEnabled(false)).options.first, same(options.first));
      expect(p.change(learning: false).preference(today), isNull);
    },
  );

  Future<void> mount(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(home: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('small screen draft is confirmed, replaced and forgotten', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await mount(tester, EnergyMemoryPage(day: today, habitsFirst: true));
    await tap(tester, find.text('个人记忆'));
    await tap(tester, find.text('和小明见面通常在图书馆'));
    expect(
      scope.read(habitMemoryProvider).requireValue.personal.places,
      isEmpty,
    );
    await tap(tester, find.text('确认记住'));
    expect(
      scope.read(habitMemoryProvider).requireValue.personal.places[key],
      '图书馆',
    );
    await tester.enterText(find.byType(TextField), '和小明见面在食堂');
    await tester.pumpAndSettle();
    expect(find.textContaining('将替换原设置'), findsOneWidget);
    await tap(tester, find.text('确认记住'));
    expect(
      scope.read(habitMemoryProvider).requireValue.personal.places[key],
      '食堂',
    );
    await tap(tester, find.byTooltip('忘记小明'));
    await tap(tester, find.text('忘记'));
    expect(
      scope.read(habitMemoryProvider).requireValue.personal.places,
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('lookup is user initiated and finding is accepted explicitly', (
    tester,
  ) async {
    for (final n in [1, 2, 3, 29, 0]) {
      repo.plans[ago(n)] = SavedPlan([meeting]);
    }
    await mount(tester, const PersonalMemoryPage());
    await tap(tester, find.text('从过去 28 天查找常见地点'));
    expect(find.textContaining('3 天有明确地点'), findsOneWidget);
    expect(
      scope.read(habitMemoryProvider).requireValue.personal.places,
      isEmpty,
    );
    await tap(tester, find.text('记住'));
    expect(
      scope.read(habitMemoryProvider).requireValue.personal.places[key],
      '图书馆',
    );
  });

  testWidgets(
    'new task suggests exact participant or alias without replacing input',
    (tester) async {
      store.put(
        HabitMemory.storageKey,
        const HabitMemory(
          personal: PersonalMemory(places: {key: '图书馆', alias: '东楼'}),
        ).toJson(),
      );
      await mount(tester, TaskEditor(day: today));
      final person = find.widgetWithText(TextFormField, '参与人（选填）');
      final location = find.widgetWithText(TextFormField, '地点（选填）');
      await tester.enterText(person, '小明、小王');
      await tester.pumpAndSettle();
      expect(find.text('填入地点'), findsNothing);
      await tester.enterText(person, '小明');
      await tester.pumpAndSettle();
      expect(find.text('图书馆'), findsOneWidget);
      await tester.enterText(location, '其他地点');
      await tester.pumpAndSettle();
      expect(find.text('填入地点'), findsNothing);
      await tester.enterText(location, '实验室');
      await tester.pumpAndSettle();
      await tap(tester, find.text('填入地点'));
      expect(find.text('东楼'), findsOneWidget);
      expect(repo.plans, isEmpty);
      await scope.read(habitMemoryProvider.notifier).setEnabled(false);
      await tester.enterText(location, '');
      await tester.pumpAndSettle();
      expect(find.text('填入地点'), findsNothing);
    },
  );

  for (final stale in [false, true]) {
    testWidgets(
      'only successful review confirmation records a vote, stale=$stale',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(420, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final day = ago(-1);
        final plan = SavedPlan(tasks);
        repo.plans[day] = plan;
        store.put(
          HabitMemory.storageKey,
          const HabitMemory(personal: PersonalMemory(learning: true)).toJson(),
        );
        await mount(
          tester,
          Consumer(
            builder: (context, ref, _) {
              ref.watch(itineraryProvider(day));
              return ReviewPage(
                day: day,
                plan: plan,
                analysis: planner.analyze(tasks),
                options: options,
              );
            },
          ),
        );
        await tap(tester, find.byType(RadioListTile<ReplanOption>).at(1));
        expect(
          scope.read(habitMemoryProvider).requireValue.personal.choices,
          isEmpty,
        );
        if (stale) repo.plans[day] = SavedPlan([]);
        await tap(tester, find.widgetWithText(FilledButton, '确认并更新行程'));
        expect(
          scope.read(habitMemoryProvider).requireValue.personal.choices[today],
          stale ? null : MoveChoice.later,
        );
      },
    );
  }
}
