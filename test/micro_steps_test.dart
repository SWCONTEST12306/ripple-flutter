import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/micro_steps_page.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';
import 'package:ripple_app/features/itinerary/task_editor.dart';
import 'package:ripple_app/main.dart';

final day = DateTime(2026, 12, 22);
final task = ItineraryTask(
  id: 'talk',
  title: '准备答辩',
  start: 840,
  duration: 30,
  location: '教室',
  people: ['小明'],
  timing: Timing.flexible,
);
const energy = TaskEnergy(
  EnergyKind.mental,
  EnergyLevel.medium,
  EnergyLevel.high,
);
final steps = [
  MicroStep('整理素材', 5, energy),
  MicroStep('写提纲', 10, energy, after: [1]),
  MicroStep('试讲', 20, energy, after: [1, 2]),
];

class _Store implements PlanRepository {
  final plans = {
    day: SavedPlan([task], appliedTitle: '保留方案', appliedNotices: ['n']),
  };
  @override
  Future<SavedPlan> load(DateTime day) async => plans[day] ?? SavedPlan([]);
  @override
  Future<void> save(DateTime day, SavedPlan plan) async {
    plans[day] = plan;
  }
}

void main() {
  test(
    'legacy plans, edits and JSON round trip retain the correct checklist',
    () {
      expect(task.toJson().containsKey('steps'), isFalse);
      expect(ItineraryTask.fromJson(task.toJson()).steps, isEmpty);
      final edited = task
          .reschedule(steps: steps.toggle(0))
          .reschedule(start: 845);
      final read = ItineraryTask.fromJson(jsonDecode(jsonEncode(edited)));
      expect(read.steps.completed, 1);
      expect(read.steps.remainingMinutes, 30);
      expect(read.steps.totalMinutes, 35);
      expect(read.steps.last.after, [1, 2]);
      expect(read.steps.last.energy.focus, EnergyLevel.high);
      expect(read.toJson(), edited.toJson());
    },
  );

  test(
    'AI cannot mark steps done or inject broken dependencies, energy or times',
    () {
      final first = steps.first.toJson();
      List<MicroStep> parse(Map<String, Object> changes) => MicroStep.fromAI(
        jsonEncode({
          'steps': [
            {...first, ...changes},
          ],
        }),
      );
      expect(parse({'done': true}).single.done, isFalse);
      for (final bad in <Map<String, Object>>[
        {'title': '  '},
        {
          'after': [0],
        },
        {
          'after': [1],
        },
        {
          'after': ['2'],
        },
        {'minutes': 0},
        {'minutes': 1440},
        {'minutes': 1.1},
        {'energy': {}},
      ]) {
        expect(() => parse(bad), throwsFormatException);
      }
      expect(() => MicroStep.fromAI('{"steps":[]}'), throwsFormatException);
    },
  );

  test('parent checks and renumbering survive deletion', () {
    expect(() => steps.toggle(1), throwsFormatException);
    final checked = steps.toggle(0).toggle(1);
    expect(() => checked.toggle(0), throwsFormatException);
    expect(checked.toggle(1).toggle(0).completed, 0);
    final removed = checked.without(0);
    expect(removed.first.after, isEmpty);
    expect(removed.last.after, [1]);
    expect(removed.toggle(1).completed, 2);
  });

  test(
    'saving steps preserves plan metadata and rejects stale changes',
    () async {
      final store = _Store();
      final scope = ProviderContainer(
        overrides: [planRepositoryProvider.overrideWithValue(store)],
      );
      addTearDown(scope.dispose);
      final provider = itineraryProvider(day);
      await scope.read(provider.future);
      final controller = scope.read(provider.notifier);
      await controller.saveSteps(task, steps);
      final plan = await store.load(day);
      expect(plan.appliedTitle, '保留方案');
      expect(plan.appliedNotices, {'n'});
      expect(plan.tasks.single.duration, 30);
      await expectLater(controller.saveSteps(task, []), throwsFormatException);
      expect((await store.load(day)).tasks.single.steps, hasLength(3));
    },
  );

  test(
    'next-day planning and applying the move preserve partial progress',
    () async {
      final store = _Store();
      final timed = steps.toggle(0)..[1] = steps[1].at(600);
      final original = task.reschedule(steps: timed);
      final fixed = ItineraryTask(
        id: 'fixed',
        title: '上课',
        start: 840,
        duration: 60,
        location: '',
        timing: Timing.fixed,
      );
      final plan = SavedPlan([fixed, original]);
      store.plans[day] = plan;
      final scope = ProviderContainer(
        overrides: [planRepositoryProvider.overrideWithValue(store)],
      );
      addTearDown(scope.dispose);
      final provider = itineraryProvider(day);
      await scope.read(provider.future);
      const planner = Planner();
      final option = planner
          .nextDayOptions(plan.tasks, planner.analyze(plan.tasks), [])
          .single;
      await scope.read(provider.notifier).applyOption(option, plan);
      final tomorrow = await store.load(day.add(const Duration(days: 1)));
      expect(tomorrow.tasks.single.steps.completed, 1);
      expect(tomorrow.tasks.single.steps.hasTimes, isFalse);
      expect(tomorrow.tasks.single.steps.last.after, [1, 2]);
      expect((await store.load(day)).tasks.single.id, 'fixed');
    },
  );

  testWidgets('timeline opens steps and shows saved progress after reloading', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final today = planDay(DateTime.now());
    final store = _Store();
    store.plans[today] = SavedPlan([task.reschedule(steps: steps)]);
    Widget app() => ProviderScope(
      key: UniqueKey(),
      overrides: [planRepositoryProvider.overrideWithValue(store)],
      child: const RippleApp(),
    );
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final button = find.byTooltip('微步拆解');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存微步'));
    await tester.pumpAndSettle();
    expect(find.textContaining('微步 1/3'), findsOneWidget);
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.textContaining('微步 1/3'), findsOneWidget);
  });

  const channel = MethodChannel('ripple/event-analysis');
  void mockAI(Future<Object?> Function(MethodCall) handler) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, handler);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  Future<void> open(
    WidgetTester tester,
    _Store store, {
    bool editor = false,
  }) async {
    final scope = ProviderContainer(
      overrides: [planRepositoryProvider.overrideWithValue(store)],
    );
    addTearDown(scope.dispose);
    await scope.read(itineraryProvider(day).future);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scope,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  if (editor && store.plans[day]!.tasks.single.steps.isEmpty) {
                    Navigator.push<DateTime>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => TaskEditor(day: day, task: task),
                      ),
                    );
                  } else {
                    Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => MicroStepsPage(
                          day: day,
                          task: store.plans[day]!.tasks.single,
                        ),
                      ),
                    );
                  }
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'AI draft, edits, dependency checks and explicit save on a phone',
    (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = _Store();
      mockAI((call) async {
        expect(call.method, 'microSteps');
        expect(call.arguments, {'title': task.title, 'duration': 30});
        return jsonEncode({'steps': steps});
      });
      await open(tester, store);
      await tester.tap(find.text('AI 拆解'));
      await tester.pumpAndSettle();
      expect(find.textContaining('超出行程 5 分钟'), findsOneWidget);
      expect(store.plans[day]!.tasks.single.steps, isEmpty);
      await tester.tap(find.byType(Checkbox).at(1));
      await tester.pumpAndSettle();
      expect(find.textContaining('请先完成'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('1. 整理素材'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, '收集截图');
      await tester.enterText(find.byType(TextFormField).last, '7');
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI 拆解'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存微步'));
      await tester.pumpAndSettle();
      expect(find.text('打开'), findsOneWidget);
      final saved = store.plans[day]!.tasks.single;
      expect(saved.steps.completed, 1);
      expect(saved.steps.first.title, '收集截图');
      expect(saved.steps.first.minutes, 7);
      expect(saved.steps.remainingMinutes, 30);
    },
  );

  testWidgets('save from editor, manually add without a model and reopen', (
    tester,
  ) async {
    final store = _Store();
    await open(tester, store, editor: true);
    await tester.ensureVisible(find.text('保存并拆解微步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存并拆解微步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('手动添加'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '整理图片');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存微步'));
    await tester.pumpAndSettle();
    expect(store.plans[day]!.tasks.single.steps.single.title, '整理图片');
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('1. 整理图片'), findsOneWidget);
    await tester.tap(find.byTooltip('删除第 1 步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('放弃'));
    await tester.pumpAndSettle();
    expect(store.plans[day]!.tasks.single.steps, hasLength(1));
  });

  testWidgets('blocked and malformed responses keep existing progress', (
    tester,
  ) async {
    final store = _Store();
    store.plans[day] = SavedPlan([task.reschedule(steps: steps.toggle(0))]);
    var blocked = true;
    mockAI((_) async {
      if (blocked) throw PlatformException(code: 'debug_blocked');
      return '{"steps":[{}]}';
    });
    await open(tester, store);
    await tester.tap(find.text('AI 拆解'));
    await tester.pumpAndSettle();
    expect(find.text('调试模式已开启'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();
    blocked = false;
    await tester.tap(find.text('AI 拆解'));
    await tester.pumpAndSettle();
    expect(find.textContaining('AI 返回的步骤'), findsOneWidget);
    expect(find.textContaining('已完成 1/3'), findsOneWidget);
  });
}
