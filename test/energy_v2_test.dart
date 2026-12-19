import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/energy_comparison.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';
import 'package:ripple_app/features/itinerary/review_page.dart';
import 'package:ripple_app/features/itinerary/relationship_view.dart';

import 'energy_test.dart' show task, MemoryEnergy;

class _Repo implements PlanRepository {
  SavedPlan plan = SavedPlan([]);
  int writes = 0;
  @override
  Future<SavedPlan> load(DateTime day) async => plan;
  @override
  Future<void> save(DateTime day, SavedPlan next) async {
    plan = next;
    writes++;
  }
}

final day = DateTime(2050, 4, 1);
const input = EnergyInput(EnergyProfile(), {
  840: EnergyMood.tired,
  960: EnergyMood.full,
}, from: 840);

Future<_Repo> _example() async {
  final repo = _Repo();
  final container = ProviderContainer(
    overrides: [planRepositoryProvider.overrideWithValue(repo)],
  );
  addTearDown(container.dispose);
  final provider = itineraryProvider(day);
  await container.read(provider.future);
  await container.read(provider.notifier).addEnergyExample();
  await expectLater(
    container.read(provider.notifier).addEnergyExample(),
    throwsFormatException,
  );
  repo.writes = 0;
  return repo;
}

void main() {
  const planner = Planner();
  test('lost nap affects an independent task despite unchanged start', () {
    final rows = [task('组会', 750, 30), task('编程', 850, 10)];
    const model = EnergyInput(EnergyProfile(nap: 780), {});
    final change = model.projection(
      rows,
      planner.analyze(rows),
      {'组会': 750},
      durations: {'组会': 80},
    );
    expect(change.tasks.last.start, 850);
    expect(change.added, contains('编程'));
    expect(change.after.low['编程']!, lessThan(change.before.low['编程']!));
    expect(change.after.breakBefore(850, from: 0), 835);
    expect(rows.first.duration, 30);
  });

  test(
    'multiple delays use one dependency pass, skip past work and clip midnight',
    () {
      final rows = [
        task('已完成', 100, 50),
        task('开发', 1330, 20),
        task('复习', 1340, 20),
        task('答辩', 1380, 30).reschedule(after: ['开发', '复习'], transfer: 10),
      ];
      final change = input.projection(rows, planner.analyze(rows), {
        '开发': 1410,
        '复习': 1400,
      });
      expect(change.tasks.last.start, 1440);
      expect(change.crossesDay, isTrue);
      expect(change.after.low, isNot(contains('已完成')));
      expect(change.after.low, isNot(contains('答辩')));
      expect(change.before.low, contains('答辩'));
    },
  );

  test('energy search finds a better day without time conflicts and honours anchors', () async {
    final repo = await _example();
    final rows = repo.plan.tasks;
    final original = jsonEncode(rows);
    final search = EnergySearch(
      rows,
      input,
      minimumStarts: {'slides': 900},
      locked: {'team'},
    );
    final seed = ReplanOption('原安排', '', rows);
    final choices = search.alternatives(seed);
    expect(choices, isNotEmpty);
    final base = search.score(seed);
    for (final option in choices) {
      expect(planner.analyze(option.tasks).conflicts, isEmpty);
      expect(option.tasks[0].start, 750);
      expect(option.tasks[1].start, 780);
      expect(option.tasks[3].start, greaterThanOrEqualTo(900));
      expect(option.tasks.last.start, 1050);
      expect(option.tasks.map((t) => t.duration), rows.map((t) => t.duration));
      final score = search.score(option);
      expect(score.compare(base, EnergyStrategy.energy), lessThan(0));
      expect(score.compare(base, EnergyStrategy.stable), greaterThan(0));
    }
    expect(
      choices
          .map(search.score)
          .any((c) => c.compare(base, EnergyStrategy.balanced) < 0),
      isTrue,
    );
    expect(jsonEncode(rows), original);
    expect(repo.writes, 0);
  });

  test(
    'swap can improve a full window and locked sources cannot be swapped',
    () {
      final rows = [task('写论文', 840, 60), task('整理文件', 900, 60)];
      const model = EnergyInput(EnergyProfile(sleep: 960), {
        840: EnergyMood.tired,
        900: EnergyMood.full,
      }, from: 840);
      final seed = ReplanOption('原安排', '', rows);
      final options = EnergySearch(rows, model).alternatives(seed);
      expect(options.single.tasks.map((t) => t.start), [900, 840]);
      expect(
        EnergySearch(
          rows,
          model,
          locked: {'写论文'},
          minimumStarts: {'写论文': 840},
        ).alternatives(seed),
        isEmpty,
      );
      expect(
        EnergySearch(
          rows,
          model,
          minimumStarts: {'整理文件': 900},
        ).alternatives(seed),
        isEmpty,
      );
    },
  );

  test(
    'priority weights, streaks and pauses respect the assessment boundary',
    () {
      final rows = [task('编程', 840, 60), task('算法', 900, 60)];
      final normal = input.evaluate(rows);
      expect(normal.longest, 120);
      expect(normal.penalty, normal.gap + 60 * 12);
      final high = input.evaluate([
        for (final row in rows)
          ItineraryTask.fromJson({...row.toJson(), 'priority': 'high'}),
      ]);
      expect(high.gap * 2, normal.gap * 3);
      expect(high.shortMinutes, normal.shortMinutes);
      expect(normal.breakBefore(900, from: 840), isNull);
      expect(
        const EnergyInput(
          EnergyProfile(),
          {},
          from: 940,
        ).evaluate(rows).longest,
        20,
      );
    },
  );

  test('no energy alternatives without a deficit or when a collision is unresolved', () {
    final light = [task('取件', 600, 10)];
    const model = EnergyInput(EnergyProfile(), {});
    expect(
      EnergySearch(light, model).alternatives(ReplanOption('', '', light)),
      isEmpty,
    );
    final collision = [task('写论文', 840, 80), task('取件', 855, 20)];
    expect(
      EnergySearch(
        collision,
        input,
      ).alternatives(ReplanOption('', '', collision)),
      isEmpty,
    );
  });

  Future<void> tap(
    WidgetTester t,
    Finder target, {
    bool launchesSolver = false,
  }) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    if (launchesSolver) {
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      return;
    }
    await t.pumpAndSettle();
  }

  Future<void> solve(WidgetTester t) async {
    for (var i = 0; i < 80; i++) {
      if (find.text('正在搜索全日方案…').evaluate().isEmpty) break;
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await t.pump(const Duration(milliseconds: 80));
    }
    await t.pumpAndSettle();
  }

  Future<void> mount(
    WidgetTester tester,
    _Repo repo, {
    bool graph = false,
  }) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = MemoryEnergy();
    await store.save('ripple.energy.feedback.v1.2050-04-01', {
      '840': 'tired',
      '960': 'full',
    });
    final snapshot = repo.plan;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          planRepositoryProvider.overrideWithValue(repo),
          energyStoreProvider.overrideWithValue(store),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) {
              ref.watch(itineraryProvider(day));
              return Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => graph
                            ? Scaffold(
                                body: RelationshipView(
                                  day: day,
                                  plan: snapshot,
                                  onEdit: (_) {},
                                  onReview: (_) {},
                                  onChanged: () {},
                                  onAdd: () {},
                                ),
                              )
                            : ReviewPage(
                                day: day,
                                plan: snapshot,
                                analysis: planner.analyze(snapshot.tasks),
                                options: const [],
                                energyOnly: true,
                              ),
                      ),
                    ),
                    child: const Text('开始试算'),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tap(tester, find.text('开始试算'), launchesSolver: !graph);
  }

  testWidgets(
    'energy comparison shows curves, switching preference invalidates selection and only confirmation writes',
    (tester) async {
      final repo = await _example();
      await mount(tester, repo);
      await solve(tester);
      expect(find.byType(EnergyComparison), findsWidgets);
      final confirm = find.widgetWithText(FilledButton, '确认并更新行程');
      await tap(tester, find.byType(RadioListTile<ReplanOption>).first);
      expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
      await tester.drag(find.byType(ListView).last, const Offset(0, 460));
      await tester.pumpAndSettle();
      await tap(tester, find.byType(DropdownButton<EnergyStrategy>));
      await tap(tester, find.text('稳定优先').last);
      expect(find.text('推荐保持原安排'), findsOneWidget);
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      expect(repo.writes, 0);
      await tap(tester, find.byType(RadioListTile<ReplanOption>).first);
      await tap(tester, confirm);
      expect(repo.writes, 1);
      expect(planner.analyze(repo.plan.tasks).conflicts, isEmpty);
      expect(repo.plan.tasks.last.start, 1050);
    },
  );

  testWidgets(
    'duration extension is a preview until approved and fixes the meeting start',
    (tester) async {
      final repo = await _example();
      await mount(tester, repo, graph: true);
      await tap(tester, find.text('延误试算'));
      await tap(tester, find.text('延长时长'));
      expect(find.text('精力影响'), findsOneWidget);
      await tap(tester, find.text('对比重规划方案'), launchesSolver: true);
      await solve(tester);
      expect(repo.writes, 0);
      expect(repo.plan.tasks[1].duration, 60);
      await tap(tester, find.byType(RadioListTile<ReplanOption>).first);
      await tap(tester, find.widgetWithText(FilledButton, '确认并更新行程'));
      expect(repo.writes, 1);
      expect(repo.plan.tasks[1].duration, 100);
      expect(repo.plan.tasks[1].start, 780);
      expect(planner.analyze(repo.plan.tasks).conflicts, isEmpty);
    },
  );
}
