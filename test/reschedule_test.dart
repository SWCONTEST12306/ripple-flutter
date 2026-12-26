import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/collaboration/connection_api.dart';
import 'package:ripple_app/features/collaboration/meeting_alerts.dart';
import 'package:ripple_app/features/collaboration/meeting_advisor.dart';
import 'package:ripple_app/features/collaboration/meeting_evaluation.dart';
import 'package:ripple_app/features/collaboration/meeting_impact.dart';
import 'package:ripple_app/features/collaboration/meeting_slots.dart';
import 'package:ripple_app/features/itinerary/energy_store.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';

import 'connections_test.dart' show Store, me;

class _Repo implements PlanRepository {
  final plans = <DateTime, SavedPlan>{};
  DateTime? failOn;
  @override
  Future<SavedPlan> load(DateTime day) async => plans[day] ?? SavedPlan([]);
  @override
  Future<void> save(DateTime day, SavedPlan plan) async {
    if (day == failOn) throw StateError('simulate storage failure');
    plans[day] = plan;
  }
}

class _Energy implements EnergyStore {
  @override
  Future<Map<String, dynamic>> read(String key) async => {};
  @override
  Future<void> save(String key, Map<String, dynamic> map) async {}
}

ItineraryTask item(String id, int minute, {List<String> after = const []}) =>
    ItineraryTask(
      id: id,
      start: minute,
      duration: 60,
      timing: Timing.fixed,
      location: '本机地点',
      title: id,
      after: after,
    );

class _Api implements ConnectionApi {
  _Api(int start)
    : meeting = {
        'id': 'x',
        'revision': 2,
        'confirmed': start,
        'begin': start,
        'until': start + 180,
        'duration': 60,
        'history': [],
        'can_reschedule': true,
      };
  Json meeting;
  final requests = <Json>[];
  final task = <String, dynamic>{
    'id': 't',
    'title': '团队彩排',
    'version': 1,
    'progress': <String, dynamic>{'a': 'todo', 'b': 'todo'},
  };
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
      case 'agenda':
        return {
          'agenda': [
            {
              ...meeting,
              'title': '团队彩排',
              'task': 't',
              'team': 'g',
              'team_name': '研发组',
            },
          ],
        };
      case 'detail':
        return {
          'detail': {
            'me': 'a',
            'id': 'g',
            'members': [
              {'id': 'a', 'name': '甲'},
              {'id': 'b', 'name': '乙'},
            ],
            'tasks': [task],
          },
        };
      case 'reschedule':
        meeting = {
          ...meeting,
          'revision': 3,
          'original': meeting['confirmed'],
          'confirmed': null,
          'begin': body['begin'],
          'until': body['until'],
          'reason': body['reason'],
          'delay': body['delay'],
          'starter': 'a',
          'responded': [],
          'votes': <String, dynamic>{},
          'mine': [],
          'options': [],
        };
      case 'cancel_meeting':
        meeting = {...meeting, 'revision': 4, 'confirmed': meeting['original']}
          ..remove('original')
          ..remove('reason');
    }
    return {'meeting': meeting};
  }
}

void main() {
  final day = DateTime(2032, 1, 10);
  final next = DateTime(2032, 1, 11);
  final base = epochMinute(day);
  test('detects imported event, dependency delay, local edits and a changed deadline', () async {
    final repo = _Repo();
    final row = <String, dynamic>{
      'id': 'x',
      'confirmed': base + 600,
      'duration': 60,
    };
    Future<MeetingImpact?> check() =>
        MeetingImpact.detect(row, repo.load, const EnergyProfile(), base);
    repo.plans[day] = SavedPlan([item('meeting-x', 600)]);
    expect(await check(), isNull);
    repo.plans[day] = SavedPlan([item('meeting-x', 600), item('私人通知', 630)]);
    expect((await check())!.detail, contains('私人通知'));
    repo.plans[day] = SavedPlan([
      item('meeting-x', 600),
      item('前置', 520),
      item('迟到', 540, after: ['前置']),
    ]);
    expect((await check())!.detail, contains('迟到'));
    repo.plans[day] = SavedPlan([item('meeting-x', 660)]);
    expect((await check())!.label, contains('本机时间'));
    row['due'] = '2032-01-09';
    repo.plans[day] = SavedPlan([item('meeting-x', 600)]);
    expect((await check())!.label, contains('截止日期'));
  });

  test(
    'same-day change keeps one local copy and preserves custom fields',
    () async {
      final repo = _Repo()
        ..plans[day] = SavedPlan([item('meeting-x', 600), item('私人通知', 600)]);
      final container = ProviderContainer(
        overrides: [planRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);
      final initial = await container.read(itineraryProvider(day).future);
      await container
          .read(itineraryProvider(day).notifier)
          .replaceMeeting(
            id: 'meeting-x',
            sourceDay: day,
            source: initial,
            destination: initial,
            previous: SavedPlan([]),
            start: 720,
            duration: 60,
            starts: {},
          );
      final tasks = repo.plans[day]!.tasks;
      expect(tasks.length, 2);
      expect(tasks.singleWhere((t) => t.id == 'meeting-x').location, '本机地点');
      expect(tasks.singleWhere((t) => t.id == 'meeting-x').start, 720);
      expect(tasks.singleWhere((t) => t.id == '私人通知').start, 600);
    },
  );

  test('cross-day update guards stale plans, rolls back storage error and rejects duplicates', () async {
    final repo = _Repo()
      ..plans[day] = SavedPlan([item('meeting-x', 600), item('私人通知', 600)]);
    final container = ProviderContainer(
      overrides: [planRepositoryProvider.overrideWithValue(repo)],
    );
    addTearDown(container.dispose);
    final original = repo.plans[day]!;
    final dest = await container.read(itineraryProvider(next).future);
    Future<void> replace() => container
        .read(itineraryProvider(next).notifier)
        .replaceMeeting(
          id: 'meeting-x',
          sourceDay: day,
          source: original,
          destination: dest,
          previous: original,
          start: 840,
          duration: 60,
          starts: {},
        );
    repo.plans[next] = SavedPlan([item('其他', 840)]);
    await expectLater(replace(), throwsFormatException);
    repo.plans[next] = dest;
    repo.failOn = day;
    await expectLater(replace(), throwsStateError);
    expect(repo.plans[day], same(original));
    expect(repo.plans[next]!.tasks, isEmpty);
    repo.failOn = null;
    await replace();
    await expectLater(replace(), throwsFormatException);
    expect(repo.plans[day]!.tasks.single.id, '私人通知');
    expect(repo.plans[next]!.tasks.single.start, 840);
    final linked = await LinkedBooking.find({
      'id': 'x',
      'confirmed': base + 3000,
      'history': [base + 600, epochMinute(next) + 840],
    }, repo.load);
    expect(linked!.day, next);
  });

  test('preview refuses a new dependency conflict and cross-day orphan', () {
    final plan = SavedPlan([
      item('meeting-x', 600),
      item('接续', 690, after: ['meeting-x']),
    ]);
    SavedPlan preview(DateTime target, int start) =>
        PlanController.previewMeetingChange(
          id: 'meeting-x',
          sourceDay: day,
          source: plan,
          day: target,
          destination: target == day ? plan : SavedPlan([]),
          start: start,
          duration: 60,
          starts: {},
        );
    expect(preview(day, 630).tasks.length, 2);
    expect(() => preview(day, 660), throwsFormatException);
    expect(() => preview(next, 630), throwsFormatException);
  });

  testWidgets(
    'foreground warning opens the right meeting and protects local edits through rescheduling',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final now = DateTime.now();
      final target = DateTime(now.year, now.month, now.day + 1);
      final old = epochMinute(target) + 600;
      final repo = _Repo()
        ..plans[target] = SavedPlan([
          item('meeting-x', 600),
          item('私人通知', 600),
        ]);
      final api = _Api(old);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            planRepositoryProvider.overrideWithValue(repo),
            energyStoreProvider.overrideWithValue(_Energy()),
            slotEvaluatorProvider.overrideWithValue(
              (r) async => evaluateSlots(r),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              appBar: AppBar(
                actions: [
                  MeetingAlerts(
                    store: Store()..saved = me,
                    plan: repo.plans[target]!,
                    tab: 0,
                    api: api,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('团队日程变化'));
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        final f = find.text(label);
        if (f.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            f,
            120,
            scrollable: find.byType(Scrollable).first,
            maxScrolls: 18,
          );
        }
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap('研发组 · 团队彩排');
      await tap('发起改期');
      await tap('行程延误');
      await tap('延误 60 分钟');
      await tap('发送改期请求');
      final change = api.requests.firstWhere((r) => r['op'] == 'reschedule');
      expect(change['delay'], 60);
      expect(api.requests.toString(), isNot(contains('私人通知')));
      expect(repo.plans[target]!.tasks.first.start, 600);
      expect(find.textContaining('仍生效'), findsOneWidget);
      await tap('结束改期并保留原时间');
      await tap('保留原时间');
      expect(api.meeting['confirmed'], old);
      api.meeting = {
        ...api.meeting,
        'revision': 6,
        'confirmed': old + 90,
        'history': [old],
      };
      await tester.tap(find.byTooltip('刷新协商'));
      await tester.pumpAndSettle();
      await tap('预览并更新本机日程');
      await tap('暂不更新');
      expect(repo.plans[target]!.tasks.first.start, 600);
      await tap('预览并更新本机日程');
      await tap('确认替换');
      expect(
        repo.plans[target]!.tasks.singleWhere((t) => t.id == 'meeting-x').start,
        690,
      );
      expect(repo.plans[target]!.tasks.length, 2);
      expect(tester.takeException(), isNull);
    },
  );
}
