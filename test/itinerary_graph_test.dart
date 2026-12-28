import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/itinerary_graph.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';
import 'package:ripple_app/main.dart';

import 'plan_day_helper.dart';

class _Store implements PlanRepository {
  _Store(List<ItineraryTask> tasks) : plan = SavedPlan(tasks);
  SavedPlan plan;
  int writes = 0;
  @override
  Future<SavedPlan> load(DateTime day) async => plan;
  @override
  Future<void> save(DateTime day, SavedPlan plan) async {
    this.plan = plan;
    writes++;
  }
}

ItineraryTask task(
  String id,
  int start, {
  List<String> after = const [],
  int transfer = 0,
  List<String> people = const [],
  String place = '',
}) => ItineraryTask(
  id: id,
  title: id,
  start: start,
  duration: 10,
  location: place,
  timing: Timing.flexible,
  after: after,
  transfer: transfer,
  people: people,
);

List<ItineraryTask> fork() => [
  task('独立', 720, people: ['小明'], place: ' 会议室 a '),
  task('汇合', 610, after: ['左', '右', '起点'], transfer: 5),
  task('右', 585, after: ['起点'], people: ['小明', '小明'], place: '会议室  A'),
  task('起点', 540),
  task('左', 555, after: ['起点']),
];

void main() {
  test('a fork, join, shortcut and unrelated task are all drawn once', () {
    final graph = ItineraryGraph(fork());
    expect(graph.rows.map((r) => r.map((t) => t.id).toList()).toList(), [
      ['起点'],
      ['左', '右'],
      ['汇合'],
      ['独立'],
    ]);
    expect(graph.reachable('起点'), {'左', '右', '汇合'});
    expect(graph.reachable('汇合', upstream: true), {'起点', '左', '右'});
    expect(graph.reachable('独立'), isEmpty);
    expect(graph.places.length, 1);
    expect(graph.places['会议室 a']!.map((t) => t.id), ['右', '独立']);
    expect(graph.people['小明']!.map((t) => t.id), ['右', '独立']);
    expect(graph.edges, hasLength(5));
    expect(graph.edges.singleWhere((e) => e.from == '右').slack, 10);
    expect(graph.analysis.conflicts, isEmpty);
    final preview = graph.delay('起点', 50);
    expect(preview.changes.map((row) => row.after), [590, 600, 600, 615]);
    expect(graph.analysis.earliestStarts['汇合'], 610);
  });

  test('a shifted successor can overlap an independent appointment', () {
    final graph = ItineraryGraph([
      task('集合', 540),
      task('进场', 555, after: ['集合']),
      task('取件', 580),
    ]);
    final projection = graph.delay('集合', 30);
    expect(projection.changes.map((row) => row.task.id), ['集合', '进场']);
    expect(projection.overlaps, hasLength(1));
    expect(graph.delay('集合', 0).overlaps, isEmpty);
    expect(graph.analysis.conflicts, isEmpty);
  });

  test('slack and downstream changes compare with existing conflicts', () {
    final original = const Planner().example();
    final graph = ItineraryGraph(original);
    expect(graph.edges.map((edge) => edge.slack), [20, 10]);
    expect(graph.delay(original.first.id, 40).changes.map((c) => c.after), [
      880,
      890,
      1030,
    ]);
    expect(graph.delay(original.first.id, 10).changes.last.after, 1020);
    final late = ItineraryGraph([
      original.first.reschedule(start: 880),
      ...original.skip(1),
    ]);
    expect(late.edges.map((edge) => edge.slack), [-20, -10]);
    expect(
      late
          .delay(original.first.id, 0)
          .changes
          .every((c) => c.after == c.before),
      isTrue,
    );
    expect(original.first.start, 840);
  });

  test(
    'edge changes reject cycles, deleted predecessors and stale plans',
    () async {
      final repo = _Store(fork());
      final container = ProviderContainer(
        overrides: [planRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);
      final provider = itineraryProvider(DateTime(2026, 12, 15));
      final saved = await container.read(provider.future);
      final ctrl = container.read(provider.notifier);
      await expectLater(
        ctrl.updateDependencies(saved, '起点', {'汇合'}, 5),
        throwsFormatException,
      );
      await expectLater(
        ctrl.updateDependencies(saved, '起点', {'不存在'}, 5),
        throwsFormatException,
      );
      await expectLater(
        ctrl.updateDependencies(saved, '起点', {'起点'}, 5),
        throwsFormatException,
      );
      expect(repo.writes, 0);
      await ctrl.updateDependencies(saved, '独立', {'右'}, 20);
      await expectLater(
        ctrl.updateDependencies(saved, '独立', {}, 0),
        throwsFormatException,
      );
      expect(repo.writes, 1);
      await ctrl.deleteTask(
        repo.plan.tasks.firstWhere((item) => item.id == '右'),
      );
      expect(repo.plan.tasks.first.after, isEmpty);
      expect(repo.plan.tasks.first.transfer, 0);
      expect(repo.plan.tasks[1].transfer, 5);
    },
  );

  Future<_Store> showGraph(
    WidgetTester tester,
    List<ItineraryTask> tasks,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final repo = _Store(tasks);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [planRepositoryProvider.overrideWithValue(repo)],
        child: const RippleApp(),
      ),
    );
    await tester.pumpAndSettle();
    await selectTomorrow(tester);
    await tester.tap(find.text('关系'));
    await tester.pumpAndSettle();
    return repo;
  }

  test(
    'confirmation preserves an unrelated conflict but rejects a new one',
    () async {
      final tasks = [task('原甲', 400), task('原乙', 405), task('出发', 500)];
      final repo = _Store(tasks);
      final container = ProviderContainer(
        overrides: [planRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);
      final provider = itineraryProvider(DateTime(2026, 12, 17));
      final current = await container.read(provider.future);
      final ctrl = container.read(provider.notifier);
      final invalid = ReplanOption('bad', '', [
        ...tasks.take(2),
        tasks.last.reschedule(start: 407),
      ]);
      await expectLater(
        ctrl.applyOption(invalid, current),
        throwsFormatException,
      );
      expect(repo.writes, 0);
      final only = const Planner()
          .replanChange(tasks, '出发', 530)
          .options
          .single;
      await ctrl.applyOption(only, current);
      expect(repo.writes, 1);
      expect(repo.plan.tasks.last.start, 530);
      expect(repo.plan.tasks.first, same(tasks.first));
    },
  );

  testWidgets(
    'two delay sources can be configured, optimized and explicitly confirmed',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final repo = await showGraph(tester, [task('开会', 500), task('购物', 650)]);
      Future<void> press(String label) async {
        final target = find.text(label).last;
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await press('延误试算');
      await press('多项延误与概率试算');
      expect(find.textContaining('计算 2 种情况'), findsOneWidget);
      await press('添加延误');
      await press('10:50　购物');
      expect(find.textContaining('计算 4 种情况'), findsOneWidget);
      await tester.drag(find.byType(ListView).last, const Offset(0, -580));
      await tester.pumpAndSettle();
      final review = find.text('按全部延误重规划');
      await tester.ensureVisible(review);
      await tester.pumpAndSettle();
      await tester.tap(review);
      for (var i = 0; i < 40 && find.text('这样调整可以吗？').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('这样调整可以吗？'), findsOneWidget);
      await press('「开会」改到 09:00，「购物」改到 11:10。');
      expect(repo.writes, 0);
      await press('确认并更新行程');
      expect(repo.writes, 1);
      expect(repo.plan.tasks.map((t) => t.start), [540, 670]);
    },
  );

  testWidgets('forecast can open a plan comparison without writing the day', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repo = await showGraph(tester, const Planner().example());
    await tester.tap(find.text('与朋友集合'));
    await tester.pumpAndSettle();
    expect(find.textContaining('依赖余量 20 分钟'), findsOneWidget);
    await tester.tap(find.text('延误试算'));
    await tester.pumpAndSettle();
    expect(find.textContaining('本段吸收 20 分钟延误'), findsOneWidget);
    final compare = find.text('对比重规划方案');
    await tester.ensureVisible(compare);
    await tester.pumpAndSettle();
    await tester.tap(compare);
    await tester.pumpAndSettle();
    expect(find.text('等朋友一起，15:00 入场，看 90 分钟。'), findsOneWidget);
    await tester.tap(find.text('全日优化'));
    final impossible = find.textContaining('保留原预约和时长时没有可行调整');
    for (var i = 0; i < 40 && impossible.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(impossible, findsOneWidget);
    expect(find.text('等朋友一起，15:00 入场，看 90 分钟。'), findsOneWidget);
    expect(repo.writes, 0);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(repo.writes, 0);
  });

  testWidgets(
    'mobile selection, what-if and dependency edit survive reloading',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final repo = await showGraph(tester, const Planner().example());
      final original = jsonEncode(repo.plan.toJson());
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap(find.text('与朋友集合'));
      expect(find.text('有 2 项后续行程'), findsOneWidget);
      await tap(find.text('延误试算'));
      expect(find.text('2 项后续行程推迟'), findsOneWidget);
      expect(find.textContaining('17:10'), findsOneWidget);
      await tap(find.text('返回图谱'));
      expect(jsonEncode(repo.plan.toJson()), original);
      await tap(find.text('设置前置'));
      expect(find.textContaining('不能形成循环'), findsNWidgets(2));
      await tap(find.text('取消'));
      await tap(find.text('展馆入场'));
      await tap(find.text('设置前置'));
      await tap(find.byKey(const ValueKey('parent-demo-meeting')));
      await tap(find.text('保存关系'));
      expect(repo.writes, 1);
      expect(repo.plan.tasks[1].after, isEmpty);
      expect(repo.plan.tasks[1].transfer, 0);
      expect(find.text('前置 1'), findsOneWidget);
      await tap(find.text('设置前置'));
      await tap(find.byKey(const ValueKey('parent-demo-meeting')));
      await tester.enterText(find.byType(TextFormField), '45');
      await tester.pumpAndSettle();
      expect(find.textContaining('比原定晚 15 分钟'), findsOneWidget);
      await tap(find.text('保存关系'));
      expect(repo.writes, 2);
      expect(repo.plan.tasks[1].transfer, 45);
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [planRepositoryProvider.overrideWithValue(repo)],
          child: const RippleApp(),
        ),
      );
      await tester.pumpAndSettle();
      await tap(find.text('关系'));
      expect(find.text('冲突 2'), findsOneWidget);
      await tap(find.text('冲突 2'));
      await tap(find.text('查看冲突方案'));
      expect(find.text('智能重规划'), findsOneWidget);
    },
  );

  testWidgets('people and places locate the correct node on a compact screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await showGraph(tester, fork());
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap(find.text('人物 1'));
    expect(find.text('小明'), findsOneWidget);
    await tap(find.text('独立'));
    expect(find.text('独立行程'), findsOneWidget);
    await tap(find.text('地点 1'));
    expect(find.text('2 项'), findsOneWidget);
    await tap(find.text('右'));
    expect(find.textContaining('在 09:00 起点'), findsOneWidget);
    await tap(find.byTooltip('查看列表'));
    expect(find.text('汇合'), findsOneWidget);
    await tap(find.byTooltip('查看图谱'));
    await tap(find.byTooltip('查看全图'));
    await tap(find.byTooltip('定位选中行程'));
    expect(tester.takeException(), isNull);
  });
}
