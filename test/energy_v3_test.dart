import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/energy_card.dart';
import 'package:ripple_app/features/itinerary/energy_comparison.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';

import 'energy_test.dart' show MemoryEnergy, task;

const _mind = EnergyAxis.mental,
    _body = EnergyAxis.physical,
    _social = EnergyAxis.social;
const _profile = EnergyProfile();
final _today = DateTime(2026, 12, 19);
DateTime _ago(int n) => DateTime(_today.year, _today.month, _today.day - n);
EnergyLog _report(EnergyMood mood, {int at = 540, EnergyAxis? axis = _mind}) =>
    const EnergyLog().change(at, mood, axis: axis, baseline: [76, 76, 76]);
EnergyMemory _learn(
  Map<DateTime, EnergyLog> logs, {
  LearningSettings settings = const LearningSettings(),
  DateTime? target,
}) => EnergyMemory.learn(
  history: logs,
  today: _today,
  profile: _profile,
  target: target ?? _today,
  settings: settings,
);

void main() {
  test('workload and recovery propagate independently per axis', () {
    final run = task('跑步', 540, 60);
    final curve = EnergyForecast(_profile, [run], {});
    expect(curve.at(600, _body), lessThan(curve.at(600, _mind) - 10));
    expect(curve.at(600), curve.at(600, _body));
    expect(curve.risks.single.task, run);
    final meeting = EnergyForecast(_profile, [task('组会', 540, 60)], {});
    expect(meeting.at(600, _social), lessThan(meeting.at(600, _mind)));
    expect(meeting.at(600, _mind), lessThan(meeting.at(600, _body)));
    final nap = EnergyForecast(_profile, [run, task('午睡', 600, 30)], {});
    for (final axis in EnergyAxis.values) {
      expect(nap.at(630, axis), greaterThan(curve.at(630, axis)));
    }
  });

  test('an additional requirement survives editing, rescheduling and JSON', () {
    const energy = TaskEnergy(
      EnergyKind.mental,
      EnergyLevel.high,
      EnergyLevel.high,
      also: _social,
    );
    final saved = task('讲稿', 600, 10, energy: energy);
    final decoded = ItineraryTask.fromJson(jsonDecode(jsonEncode(saved)))
        .reschedule(start: 610);
    expect(decoded.energy.also, _social);
    final curve = EnergyForecast(
      _profile,
      [decoded],
      {},
      specific: {
        _social: {610: EnergyMood.tired},
      },
    );
    expect(curve.at(610, _mind), greaterThan(70));
    expect(curve.forTask(610, decoded.energy), 30);
    expect(curve.risks.single.task, decoded);
    expect(
      TaskEnergy.tryParse({...energy.toJson(), 'also': 'unknown'})!.also,
      isNull,
    );
    expect(
      TaskEnergy.tryParse({...energy.toJson(), 'also': 'mental'})!.also,
      isNull,
    );
  });

  test('overall and specific reports coexist, expire and undo separately', () {
    final legacy = EnergyLog.fromJson({
      '540': 'fair',
      'wrong@550': 'tired',
      'mental@-5': 'good',
      'expected@540': [1],
    });
    expect(legacy.toJson(), {'540': 'fair'});
    final log = legacy
        .change(540, EnergyMood.drained, axis: _body, baseline: [75, 72, 74])
        .change(540, EnergyMood.full, axis: _social);
    final reload = EnergyLog.fromJson(jsonDecode(jsonEncode(log.toJson())));
    final curve = EnergyForecast(
      _profile,
      [],
      reload.general,
      specific: reload.specific,
    );
    expect(curve.at(540, _body), 10);
    expect(curve.at(540, _mind), 50);
    expect(curve.at(540, _social), 90);
    expect(curve.at(720), EnergyForecast(_profile, [], {}).at(720));
    final undo = reload.change(540, null, axis: _body);
    expect(undo.forAxis(_body), isEmpty);
    expect(undo.expected[540], [75, 72, 74]);
    expect(
      undo.change(540, null).change(540, null, axis: _social).toJson(),
      isEmpty,
    );
  });

  test(
    'a tired body does not suppress mental focus or cause a writing alert',
    () {
      const model = EnergyInput(
        _profile,
        {},
        specific: {
          _body: {540: EnergyMood.drained},
        },
      );
      final free = model.evaluate([]).curve;
      expect(free.nextFocus(540), 540);
      expect(free.nextFocus(540, axis: _body), isNot(540));
      expect(model.evaluate([task('论文', 540, 10)]).gap, 0);
      expect(model.evaluate([task('跑步', 540, 10)]).gap, greaterThan(0));
      expect(
        model.evaluate([task('论文', 540, 45), task('跑步', 585, 45)]).longest,
        45,
      );
      expect(
        model.evaluate([task('论文', 540, 45), task('编程', 585, 45)]).longest,
        90,
      );
    },
  );

  test(
    'habit learning only uses distinct completed dates in the 28-day window',
    () {
      final repeated = EnergyLog(
        specific: {
          _mind: {for (int i = 540; i < 570; i++) i: EnergyMood.drained},
        },
      );
      final logs = {
        _ago(0): repeated,
        _ago(-1): repeated,
        _ago(29): repeated,
        _ago(1): repeated,
        _ago(2): repeated,
      };
      expect(_learn(logs).applied, isEmpty);
      logs[_ago(28)] = repeated;
      final learned = _learn(logs);
      expect(learned.dayCount, 3);
      expect(learned.feedbackDays, {_ago(1), _ago(2), _ago(28)});
      expect(learned.applied.single.days, [_ago(28), _ago(2), _ago(1)]);
      expect(learned.applied.single.delta, -12);
      expect(_learn(logs, target: _ago(2)).applied, isEmpty);
      final curve = EnergyForecast(_profile, [], {}, memory: learned);
      expect(curve.at(540, _body) - curve.at(540, _mind), 12);
      expect(curve.at(800, _body), curve.at(800, _mind));
      expect(
        EnergyForecast(_profile, [], {
          540: EnergyMood.full,
        }, memory: learned).at(540, _mind),
        90,
      );
    },
  );

  test('workday and weekend patterns diverge and ignore future samples', () {
    final history = {
      for (final n in [1, 2, 3]) _ago(n): _report(EnergyMood.tired),
      for (final n in [6, 7, 13]) _ago(n): _report(EnergyMood.full),
    };
    expect(_learn(history).applied.single.delta, greaterThan(0));
    final weekday = _learn(history, target: _ago(-2)).applied.single;
    expect(weekday.sameType, isTrue);
    expect(weekday.days.length, 3);
    expect(weekday.delta, -12);
  });

  test('matched baseline does not learn a scheduled fatigue twice', () {
    final history = {
      for (var i = 1; i <= 4; i++)
        _ago(i): const EnergyLog().change(
          540,
          EnergyMood.tired,
          axis: _mind,
          baseline: [30, 75, 76],
        ),
    };
    expect(_learn(history).applied, isEmpty);
    expect(_learn(history).rules.single.days.length, 4);
  });

  test(
    'habit affects planning and suppression or reset removes the effect',
    () {
      final logs = {
        for (var i = 1; i <= 4; i++) _ago(i): _report(EnergyMood.tired),
      };
      final learned = _learn(logs);
      final key = learned.applied.single.key;
      final rows = [task('写论文', 540, 10)];
      final seed = ReplanOption('原安排', '', rows);
      final model = EnergyInput(_profile, {}, memory: learned);
      expect(model.evaluate(rows).gap, greaterThan(0));
      expect(EnergySearch(rows, model).alternatives(seed), isNotEmpty);
      for (final setting in [
        learned.settings.toggle(false),
        learned.settings.include(key, false),
        LearningSettings(ignoreThrough: _today),
      ]) {
        final reloaded = LearningSettings.fromJson(
          jsonDecode(jsonEncode(setting.toJson())),
        );
        final ignore = _learn(logs, settings: reloaded);
        expect(ignore.applied, isEmpty);
        expect(EnergyInput(_profile, {}, memory: ignore).evaluate(rows).gap, 0);
      }
    },
  );

  testWidgets('small-screen feedback, habits, mute, pause, and reset persist', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = MemoryEnergy(), now = DateTime.now();
    final today = planDay(now);
    for (var i = 1; i <= 3; i++) {
      final key = planDayKey(DateTime(now.year, now.month, now.day - i));
      await store.save(
        'ripple.energy.feedback.v1.$key',
        _report(EnergyMood.tired).toJson(),
      );
    }
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    Future<void> mount() async {
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [energyStoreProvider.overrideWithValue(store)],
          child: MaterialApp(
            home: Scaffold(
              body: ListView(
                children: [EnergyCard(day: today, tasks: const [])],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(find.text('精力潮汐'));
    }

    await mount();
    await tap(find.text('体力'));
    await tap(find.text('有点累'));
    expect(find.textContaining('体力 · 有点累'), findsOneWidget);
    await tap(find.text('社交'));
    expect(find.textContaining('最近反馈'), findsNothing);
    await tap(find.text('精力记忆 · 1 条习惯'));
    expect(find.text('近 28 天有 3 天可用反馈'), findsOneWidget);
    await tap(find.textContaining('脑力　08:00'));
    await tap(find.text('应用这条习惯'));
    expect(find.textContaining('已停用'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, 420));
    await tester.pumpAndSettle();
    await tap(find.text('使用习惯校准'));
    await mount();
    await tap(find.text('体力'));
    expect(find.textContaining('体力 · 有点累'), findsOneWidget);
    await tap(find.text('精力记忆 · 已暂停'));
    await tap(find.text('使用习惯校准'));
    expect(find.textContaining('已停用'), findsOneWidget);
    await tap(find.text('重新学习精力习惯'));
    await tap(find.text('重新学习'));
    expect(find.text('还在了解你的作息'), findsOneWidget);
    await mount();
    expect(find.text('精力记忆 · 0 条习惯'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'large type keeps both ends of the chart and all moods accessible',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final day = planDay(DateTime.now());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [energyStoreProvider.overrideWithValue(MemoryEnergy())],
          child: MaterialApp(
            theme: ThemeData.dark(),
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
              child: Scaffold(
                body: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  children: [
                    EnergyCard(day: day, tasks: const [], onPlan: () {}),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        final match = find.text(label);
        await tester.ensureVisible(match);
        await tester.pumpAndSettle();
        await tester.tap(match);
        await tester.pumpAndSettle();
      }

      await tap('精力潮汐');
      await tap('脑力');
      final chart = find.byKey(const ValueKey('energy-tide-chart'));
      await tester.ensureVisible(chart);
      await tester.pumpAndSettle();
      final rect = tester.getRect(chart);
      await tester.tapAt(rect.centerLeft + const Offset(1, 0));
      await tester.pumpAndSettle();
      expect(find.text('00:00'), findsOneWidget);
      await tester.tapAt(rect.centerRight - const Offset(1, 0));
      await tester.pumpAndSettle();
      expect(find.text('23:45'), findsOneWidget);
      await tap('回到现在');
      expect(find.text('回到现在'), findsNothing);
      for (final mood in EnergyMood.values) {
        await tap(mood.label);
        expect(find.textContaining('脑力 · ${mood.label}'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('curve picker changes the plotted axis but not plan metrics', (
    tester,
  ) async {
    const model = EnergyInput(_profile, {});
    final change = EnergyChange(
      model.evaluate([]),
      model.evaluate([task('组会', 600, 30)]),
      [task('组会', 600, 30)],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: EnergyComparison(change: change, from: 0)),
      ),
    );
    await tester.tap(find.byTooltip('切换对比维度'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('社交曲线'));
    await tester.pumpAndSettle();
    expect(find.text('社交曲线'), findsOneWidget);
    expect(find.textContaining('专注不足 0 → 0'), findsOneWidget);
  });
}
