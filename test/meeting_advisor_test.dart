import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/collaboration/connection_api.dart';
import 'package:ripple_app/features/collaboration/meeting_advisor.dart';
import 'package:ripple_app/features/collaboration/meeting_evaluation.dart';
import 'package:ripple_app/features/collaboration/meeting_page.dart';
import 'package:ripple_app/features/collaboration/meeting_slots.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';

import 'connections_test.dart' show me;

final date = DateTime(2031, 2, 13);
final base = epochMinute(date);
const profile = EnergyProfile(nap: 720);
const normal = EnergyInput(profile, {});
ItineraryTask item(
  String id,
  int start, {
  int duration = 60,
  Timing timing = Timing.flexible,
  TaskPriority priority = TaskPriority.normal,
  List<String> after = const [],
  int transfer = 0,
  List<MicroStep> steps = const [],
}) => ItineraryTask(
  id: id,
  title: '私人安排-$id',
  timing: timing,
  location: '本机私密地点',
  start: start,
  duration: duration,
  priority: priority,
  after: after,
  transfer: transfer,
  steps: steps,
);

MeetingAdvisor advisor(
  List<ItineraryTask> tasks, {
  EnergyInput input = normal,
  HabitPreference habit = const HabitPreference(),
  List<ItineraryTask> previous = const [],
}) => MeetingAdvisor(
  MeetingDay(date, SavedPlan(tasks), SavedPlan(previous), profile),
  input,
  habit,
);

class _Store implements PlanRepository {
  final plans = <DateTime, SavedPlan>{};
  int writes = 0;
  @override
  Future<SavedPlan> load(DateTime day) async => plans[day] ?? SavedPlan([]);
  @override
  Future<void> save(DateTime day, SavedPlan plan) async {
    writes++;
    plans[day] = plan;
  }
}

class _Energy implements EnergyStore {
  @override
  Future<Map<String, dynamic>> read(String key) async => {};
  @override
  Future<void> save(String key, Map<String, dynamic> map) async {}
}

class _Server implements ConnectionApi {
  _Server(int begin)
    : meeting = {
        'id': 'x',
        'revision': 1,
        'begin': begin,
        'until': begin + 60,
        'duration': 60,
        'mine': [],
        'my_scores': [],
        'ranking_enabled': true,
        'ranking': [],
        'options': [],
        'responded': ['b'],
        'votes': <String, dynamic>{},
        'confirmed': null,
      };
  Json meeting;
  final requests = <Json>[];
  @override
  Future<Identity> register(ServerAddress server, String name) =>
      throw UnimplementedError();
  @override
  Future<Json> call(Identity who, String action, [Json body = const {}]) async {
    requests.add(body);
    if (body['op'] == 'availability') {
      final summary = body['scores'].single;
      meeting = {
        ...meeting,
        'options': body['slots'],
        'mine': body['slots'],
        'my_scores': body['scores'],
        'responded': ['a', 'b'],
        'ranking': [
          {
            'slot': summary['slot'],
            'people': 1,
            'minutes': summary['minutes'],
            'score': 74,
            'fairness': 0,
            'energy': 73,
          },
        ],
      };
    } else if (body['op'] == 'vote') {
      meeting = {
        ...meeting,
        'confirmed': body['slot'],
        'revision': 2,
        'my_minutes': meeting['my_scores'].single['minutes'],
      };
    }
    return {'meeting': meeting};
  }
}

void main() {
  test('slot scoring uses energy feedback, preferred time, buffers and summary privacy', () {
    int score(MeetingAdvisor a) => a.suggest(base + 600, 60, '讨论', base)!.score;
    final initial = advisor([]);
    expect(
      score(
        advisor(
          [],
          habit: const HabitPreference(
            manual: {EnergyKind.social: HabitSlot.morning},
          ),
        ),
      ),
      greaterThan(score(initial)),
    );
    expect(
      score(
        advisor(
          [],
          input: const EnergyInput(profile, {600: EnergyMood.drained}),
        ),
      ),
      lessThan(score(initial)),
    );
    expect(score(advisor([item('next', 660)])), lessThan(score(initial)));
    expect(
      initial.suggest(base + 600, 60, '讨论', base)!.summary.keys,
      unorderedEquals(['slot', 'energy', 'score', 'minutes']),
    );
  });

  test('search runs off the UI isolate and respects dependencies, transfers and breaks', () async {
    final a = advisor([
      item('fixed', 480, timing: Timing.fixed),
      item('flex', 570, after: ['fixed'], transfer: 30),
      item('last', 840, timing: Timing.fixed, after: ['flex']),
    ]);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final options = await container.read(slotEvaluatorProvider)((
      advisors: {date: a},
      slots: [base + 570, base + 720],
      duration: 60,
      title: '讨论',
      now: base,
      allowMoves: true,
    ));
    final result = options[base + 570]!;
    expect(result.starts, {'flex': 660});
    expect(result.minutes, 90);
    expect(options.containsKey(base + 720), isFalse);
    expect(a.calendar.today.tasks[1].start, 570);
    expect(a.suggest(base + 570, 60, '讨论', base, allowMoves: false), isNull);
  });

  test(
    'fixed, high priority, reserved, started and micro-planned work stay put',
    () {
      for (final t in [
        item('fixed', 540, timing: Timing.fixed),
        item('high', 540, priority: TaskPriority.high),
        item('reserved', 540, timing: Timing.reservation),
        item(
          'step',
          540,
          steps: [MicroStep('一步', 30, TaskEnergy.infer('准备'), start: 550)],
        ),
      ]) {
        expect(
          advisor([t, item('other', 840)]).suggest(base + 540, 60, '讨论', base),
          isNull,
        );
      }
      expect(
        advisor([item('started', 540)])
            .suggest(base + 570, 30, '讨论', base + 545),
        isNull,
      );
      final previous = item(
        'old',
        600,
        steps: [MicroStep('跨天', 30, TaskEnergy.infer('准备'), start: 1440 + 540)],
      );
      expect(
        advisor(
          [item('flex', 540)],
          previous: [previous],
        ).suggest(base + 540, 60, '讨论', base),
        isNull,
      );
    },
  );

  test('schedule changed after preview aborts the entire adjustment', () async {
    final repo = _Store();
    final a = advisor([item('a', 600)]);
    final plan = a.suggest(base + 600, 60, '讨论', base)!;
    repo.plans[date] = SavedPlan([item('a', 600), item('b', 900)]);
    final container = ProviderContainer(
      overrides: [planRepositoryProvider.overrideWithValue(repo)],
    );
    addTearDown(container.dispose);
    await container.read(itineraryProvider(date).future);
    await expectLater(
      a.calendar.addToPlan(
        container.read(itineraryProvider(date).notifier),
        'm',
        '讨论',
        base + 600,
        60,
        base,
        starts: plan.starts,
      ),
      throwsFormatException,
    );
    expect(repo.writes, 0);
    expect(repo.plans[date]!.tasks.first.start, 600);
  });

  testWidgets(
    'flex proposal is private and only applied with explicit final approval',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final now = DateTime.now();
      final day = DateTime(now.year, now.month, now.day + 1);
      final repo = _Store()
        ..plans[day] = SavedPlan([
          item('课程', 540, timing: Timing.fixed),
          item('整理', 600),
        ]);
      final api = _Server(epochMinute(day) + 600);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            planRepositoryProvider.overrideWithValue(repo),
            energyStoreProvider.overrideWithValue(_Energy()),
            slotEvaluatorProvider.overrideWithValue(
              (request) async => evaluateSlots(request),
            ),
          ],
          child: MaterialApp(
            home: MeetingPage(
              api: api,
              me: me,
              team: {
                'id': 'team',
                'me': 'a',
                'members': [
                  {'id': 'a', 'name': '甲'},
                  {'id': 'b', 'name': '乙'},
                ],
              },
              task: {
                'id': 'task',
                'title': '讨论',
                'version': 1,
                'progress': <String, dynamic>{'a': 'todo', 'b': 'todo'},
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        final f = find.text(label);
        if (f.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            f,
            130,
            scrollable: find.byType(Scrollable).first,
            maxScrolls: 12,
          );
        }
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap('检查我的空档');
      await tap('私人安排-整理');
      await tap('提交 1 个时段');
      expect(api.requests.last['scores'].single['minutes'], 60);
      expect(api.requests.toString(), isNot(contains('私人')));
      expect(api.requests.toString(), isNot(contains('整理')));
      expect(find.text('推荐 · 团队 74 分'), findsOneWidget);
      await tap('查看影响并选择');
      await tap('选择这个时间');
      expect(repo.writes, 0);
      await tap('预览调整并加入日程');
      await tap('返回');
      expect(repo.writes, 0);
      await tap('预览调整并加入日程');
      await tap('确认调整并加入');
      expect(repo.writes, 1);
      expect(repo.plans[day]!.tasks.map((t) => t.start), [540, 660, 600]);
      expect(repo.plans[day]!.tasks.last.timing, Timing.fixed);
      expect(tester.takeException(), isNull);
    },
  );
}
