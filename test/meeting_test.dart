import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/collaboration/connection_api.dart';
import 'package:ripple_app/features/collaboration/meeting_page.dart';
import 'package:ripple_app/features/collaboration/meeting_slots.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';

import 'connections_test.dart' show me;

class _Repo implements PlanRepository {
  final days = <DateTime, SavedPlan>{};
  @override
  Future<SavedPlan> load(DateTime day) async => days[day] ?? SavedPlan([]);
  @override
  Future<void> save(DateTime day, SavedPlan plan) async {
    days[day] = plan;
  }
}

class _Profile extends ProfileController {
  @override
  Future<EnergyProfile> build() async => const EnergyProfile();
}

ItineraryTask _item(int start, int duration, {int transfer = 0, int? step}) =>
    ItineraryTask(
      id: '$start',
      title: '私人课程',
      location: '私人地点',
      timing: Timing.fixed,
      start: start,
      duration: duration,
      transfer: transfer,
      after: transfer == 0 ? [] : ['540'],
      steps: [
        if (step != null)
          MicroStep('私人微步', 30, TaskEnergy.infer('工作'), start: step),
      ],
    );

class _Service implements ConnectionApi {
  Json? round;
  final requests = <Json>[];
  @override
  Future<Identity> register(ServerAddress server, String name) =>
      throw UnimplementedError();
  @override
  Future<Json> call(
    Identity identity,
    String action, [
    Json body = const {},
  ]) async {
    requests.add(body);
    switch (body['op']) {
      case 'start_meeting':
        round = {
          'begin': body['begin'],
          'until': body['until'],
          'duration': body['duration'],
          'confirmed': null,
          'revision': 1,
          'id': 'meeting',
          'mine': [],
          'options': [],
          'responded': ['b'],
          'votes': <String, dynamic>{},
        };
      case 'availability':
        final List slots = body['slots'];
        round = {
          ...round!,
          'responded': ['a', 'b'],
          'mine': slots,
          'options': slots,
        };
      case 'vote':
        round = {...round!, 'confirmed': body['slot'], 'revision': 2};
      case 'cancel_meeting':
        round = null;
    }
    return {'meeting': round};
  }
}

void main() {
  final day = DateTime(2030, 1, 15);
  final base = epochMinute(day);
  test('free windows respect transfers, micro steps on both days, rest and boundaries', () {
    final schedule = MeetingDay(
      day,
      SavedPlan([_item(540, 30, step: 810), _item(600, 30, transfer: 10)]),
      SavedPlan([_item(500, 30, step: 1440 + 450)]),
      const EnergyProfile(nap: 720),
    );
    bool free(int t, [int length = 30]) =>
        schedule.available(base + t, length, base);
    expect(free(390), isFalse);
    expect(free(420), isTrue);
    expect(free(450), isFalse);
    expect(free(480, 60), isTrue);
    expect(free(510, 60), isFalse);
    expect(free(570), isFalse);
    expect(free(630), isTrue);
    expect(free(720), isFalse);
    expect(free(810), isFalse);
    expect(free(840), isTrue);
    expect(schedule.available(base + 630, 30, base + 630), isFalse);
    expect(free(1370, 60), isFalse);
  });
  test('fixed import is idempotent and guarded by current and previous plan snapshots', () async {
    final repo = _Repo();
    final container = ProviderContainer(
      overrides: [planRepositoryProvider.overrideWithValue(repo)],
    );
    addTearDown(container.dispose);
    await container.read(itineraryProvider(day).future);
    final controller = container.read(itineraryProvider(day).notifier);
    final preview = await MeetingDay.load(repo, const EnergyProfile(), day);
    Future<void> add() =>
        preview.addToPlan(controller, 'm', '答辩', base + 540, 60, base);
    repo.days[day] = SavedPlan([_item(545, 5)]);
    await expectLater(add(), throwsFormatException);
    repo.days.clear();
    repo.days[preview.yesterday] = SavedPlan([
      _item(550, 30, step: 1440 + 540),
    ]);
    await expectLater(add(), throwsFormatException);
    repo.days.clear();
    await add();
    await expectLater(add(), throwsFormatException);
    expect(repo.days[day]!.tasks.single.timing, Timing.fixed);
    expect(repo.days[day]!.tasks.single.start, 540);
  });

  testWidgets(
    'time poll shares selected instants only and adds the agreed slot once',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final api = _Service();
      final repo = _Repo();
      final now = DateTime.now();
      final tomorrow = DateTime(now.year, now.month, now.day + 1);
      repo.days[tomorrow] = SavedPlan([_item(540, 60)]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            planRepositoryProvider.overrideWithValue(repo),
            energyProfileProvider.overrideWith(_Profile.new),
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
                'version': 1,
                'title': '共同答辩',
                'progress': <String, dynamic>{'a': 'todo', 'b': 'todo'},
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String text) async {
        final f = find.text(text);
        if (f.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            f,
            120,
            scrollable: find.byType(Scrollable).first,
          );
        }
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap('上午');
      await tap('发起时间协商');
      await tap('检查我的空档');
      expect(find.text('09:00–10:00'), findsNothing);
      expect(find.text('08:30–09:30'), findsNothing);
      await tap('10:00–11:00');
      await tap('提交 1 个时段');
      expect(api.requests.last['slots'], [epochMinute(tomorrow) + 600]);
      expect(api.requests.toString(), isNot(contains('私人')));
      expect(find.text('共同空档'), findsOneWidget);
      repo.days[tomorrow] = SavedPlan([_item(540, 85)]);
      await tap('10:00–11:00');
      expect(find.textContaining('新冲突'), findsOneWidget);
      expect(api.requests.last['op'], 'availability');
      repo.days[tomorrow] = SavedPlan([_item(540, 60)]);
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
      await tap('10:00–11:00');
      expect(find.text('全部负责人已确认'), findsOneWidget);
      await tap('加入我的日程');
      expect(find.text('已加入我的日程'), findsOneWidget);
      expect(repo.days[tomorrow]!.tasks.last.title, '共同答辩');
      expect(repo.days[tomorrow]!.tasks.last.start, 600);
      await tap('取消约定时间');
      await tap('结束协商');
      expect(repo.days[tomorrow]!.tasks.length, 2);
      expect(api.round, isNull);
      expect(tester.takeException(), isNull);
    },
  );
}
