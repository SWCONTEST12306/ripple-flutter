import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/energy_card.dart';
import 'package:ripple_app/features/itinerary/energy_editor.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';

class MemoryEnergy implements EnergyStore {
  final records = <String, Map<String, dynamic>>{};
  @override
  Future<Map<String, dynamic>> read(String key) async => records[key] ?? {};
  @override
  Future<void> save(String key, Map<String, dynamic> map) async {
    records[key] = map;
  }
}

ItineraryTask task(String title, int start, int length, {TaskEnergy? energy}) =>
    ItineraryTask(
      id: title,
      title: title,
      start: start,
      duration: length,
      location: '',
      timing: Timing.flexible,
      energyOverride: energy,
    );

void main() {
  const base = EnergyProfile();
  test('old records infer load, explicit edits survive saving and moving', () {
    final raw = task('写论文', 540, 60).toJson();
    expect(raw.containsKey('energy'), isFalse);
    expect(ItineraryTask.fromJson(raw).energy.focus, EnergyLevel.high);
    expect(
      ItineraryTask.fromJson({
        ...raw,
        'energy': {'load': 'other'},
      }).energy.focus,
      EnergyLevel.high,
    );
    final changed = task('写论文', 540, 60, energy: TaskEnergy.infer('整理截图'));
    final restored = ItineraryTask.fromJson(changed.toJson())
        .reschedule(start: 750);
    expect(restored.energy.focus, EnergyLevel.low);
    expect(restored.energy.kind, EnergyKind.routine);
    expect(TaskEnergy.infer('跑步').kind, EnergyKind.physical);
    expect(TaskEnergy.infer('组会').kind, EnergyKind.social);
    expect(TaskEnergy.infer('午休').requiredEnergy, 0);
  });

  test('profiles follow the active window including midnight', () {
    for (final type in Rhythm.values) {
      final p = EnergyProfile(rhythm: type, peak: 600);
      expect(EnergyProfile.fromJson(p.toJson()).toJson(), p.toJson());
      final values = EnergyForecast(p, [], {}).samples;
      expect(values, hasLength(96));
      expect(values, everyElement(inInclusiveRange(0, 100)));
    }
    const night = EnergyProfile(
      rhythm: Rhythm.custom,
      wake: 600,
      sleep: 120,
      peak: 0,
    );
    expect(night.error, isNull);
    expect(night.awake(60), isTrue);
    expect(night.awake(120), isFalse);
    expect(night.baseline(0), greaterThan(night.baseline(1050)));
    expect(const EnergyProfile(sleep: 420).error, isNotNull);
    expect(const EnergyProfile(nap: 1370).error, isNotNull);
    expect(
      const EnergyProfile(rhythm: Rhythm.custom, peak: 120).error,
      isNotNull,
    );
    expect(
      const EnergyProfile(rhythm: Rhythm.late).baseline(1200),
      greaterThan(const EnergyProfile(rhythm: Rhythm.early).baseline(1200)),
    );
  });

  test(
    'reports anchor exactly, fade within three hours and never rewrite history',
    () {
      final plain = EnergyForecast(base, [], {});
      final checked = EnergyForecast(base, [], {847: EnergyMood.tired});
      expect(checked.at(846), plain.at(846));
      expect(checked.at(847), 30);
      expect(checked.at(900), lessThan(plain.at(900)));
      expect(checked.at(1027), plain.at(1027));
      expect(
        EnergyForecast(base, [], {
          847: EnergyMood.tired,
          850: EnergyMood.full,
        }).at(850),
        90,
      );
    },
  );

  test('consecutive heavy work, short tasks and overlapping tasks', () {
    final empty = EnergyForecast(base, [], {});
    final heavy = task('编程', 540, 120);
    final full = EnergyForecast(base, [heavy], {});
    expect(full.risks.single.task, heavy);
    expect(
      EnergyForecast(base, [heavy], {}, assessFrom: heavy.end).risks,
      isEmpty,
    );
    expect(
      EnergyForecast(
        base,
        [heavy],
        {640: EnergyMood.full},
        assessFrom: 640,
      ).risks,
      isEmpty,
    );
    expect(empty.at(660) - full.at(660), greaterThan(38));
    expect(
      EnergyForecast(base, [heavy, task('开会', 555, 50)], {}).samples,
      full.samples,
    );
    expect(
      EnergyForecast(base, [task('编程', 550, 5)], {}).at(555),
      lessThan(empty.at(555)),
    );
    expect(
      EnergyForecast(base, [task('编程', 550, 0)], {}).samples,
      empty.samples,
    );
    expect(EnergyForecast(base, [task('写论文', 1435, 60)], {}).risks, isNotEmpty);
  });

  test('rest restores energy, scheduled work replaces habitual nap', () {
    const p = EnergyProfile(nap: 780);
    final meeting = task('会议', 660, 120);
    final free = EnergyForecast(base, [meeting], {});
    final nap = EnergyForecast(p, [meeting], {});
    final explicit = EnergyForecast(base, [meeting, task('午睡', 780, 30)], {});
    expect(nap.at(810), greaterThan(free.at(810)));
    expect(explicit.at(810), greaterThan(free.at(810)));
    expect(
      EnergyForecast(p, [meeting, task('午睡', 780, 30)], {}).at(810),
      explicit.at(810),
    );
    final extended = meeting.reschedule(duration: 150);
    expect(
      EnergyForecast(p, [extended], {}).samples,
      EnergyForecast(base, [extended], {}).samples,
    );
  });

  test('a focus window must be free for all 30 minutes including travel', () {
    final a = task('集合', 540, 0);
    final b = task('取件', 570, 0).reschedule(after: [a.id], transfer: 10);
    expect(EnergyForecast(base, [], {}).nextFocus(540), 540);
    expect(EnergyForecast(base, [a, b], {}).nextFocus(540), 570);
    expect(EnergyForecast(base, [task('整理', 560, 5)], {}).nextFocus(540), 565);
    expect(EnergyForecast(base, [], {}).nextFocus(1430), isNull);
  });

  testWidgets(
    'small screen supports profile, day-local feedback, reload and undo',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = MemoryEnergy();
      final today = planDay(DateTime.now());
      Future<void> mount(DateTime day) async {
        await tester.pumpWidget(
          ProviderScope(
            key: UniqueKey(),
            overrides: [energyStoreProvider.overrideWithValue(store)],
            child: MaterialApp(
              home: Scaffold(
                body: ListView(
                  children: [EnergyCard(day: day, tasks: const [])],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('精力潮汐'));
        await tester.pumpAndSettle();
      }

      Future<void> tap(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await mount(today);
      await tap('作息 · 均衡型');
      await tap('午后型');
      await tap('保存作息');
      await tap('有点累');
      expect(find.textContaining('最近反馈'), findsOneWidget);
      await mount(today.add(const Duration(days: 1)));
      expect(find.textContaining('最近反馈'), findsNothing);
      expect(find.text('有点累'), findsNothing);
      expect(find.text('作息 · 午后型'), findsOneWidget);
      await mount(today);
      expect(find.textContaining('最近反馈'), findsOneWidget);
      await tap('撤销反馈');
      expect(find.textContaining('最近反馈'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AI sends title and duration only and never overwrites later user edits',
    (tester) async {
      const channel = MethodChannel('ripple/event-analysis');
      final pending = Completer<String>();
      var calls = 0;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'energy');
        expect(call.arguments, {'title': '读书', 'duration': 60});
        calls++;
        if (calls == 1) return jsonEncode(TaskEnergy.infer('团队答辩').toJson());
        if (calls == 2) return '{"load":"bad"}';
        return pending.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final title = TextEditingController(text: '读书'),
          duration = TextEditingController(text: '60');
      addTearDown(title.dispose);
      addTearDown(duration.dispose);
      TaskEnergy? value;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                EnergyEditor(
                  title: title,
                  duration: duration,
                  initial: null,
                  onChanged: (v) => value = v,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('精力需求'));
      await tester.pumpAndSettle();
      expect(calls, 0);
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.text('AI 推荐'));
        await tester.pumpAndSettle();
        expect(value?.focus, EnergyLevel.high);
        expect(value?.also, EnergyAxis.mental);
      }
      await tester.tap(find.text('恢复'));
      pending.complete(jsonEncode(TaskEnergy.infer('组会').toJson()));
      await tester.pumpAndSettle();
      expect(value?.resting, isTrue);
      await tester.tap(find.text('使用本机估算'));
      await tester.pumpAndSettle();
      expect(value, isNull);
    },
  );
}
