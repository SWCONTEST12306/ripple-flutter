import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/itinerary/itinerary.dart';
import 'package:ripple_app/features/itinerary/plan_controller.dart';
import 'package:ripple_app/features/notifications/event_editor.dart';
import 'package:ripple_app/features/notifications/event_text.dart';
import 'package:ripple_app/features/notifications/event_understanding.dart';
import 'package:ripple_app/features/notifications/notification_analysis.dart';
import 'package:ripple_app/features/notifications/notification_association.dart';
import 'package:ripple_app/features/notifications/notification_event.dart';
import 'package:ripple_app/features/notifications/notification_import.dart';
import 'package:ripple_app/features/notifications/notification_inbox.dart';
import 'package:ripple_app/features/notifications/notification_inbox_page.dart';
import 'package:ripple_app/main.dart';

void main() {
  testWidgets(
    'the graph shows source and linked changes for just the selected task',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final day = planDay(DateTime.now());
      final source = {..._notice(), 'local': true, 'automatic': false};
      final notice = AndroidNotice.fromMap(source);
      final id = notificationTaskId(notice, notice.analysis!.events.single);
      final repo = _MemoryPlans()
        ..days[day] = SavedPlan([
          ItineraryTask(
            id: id,
            title: '项目评审',
            start: 930,
            duration: 45,
            location: '会议室 A',
            timing: Timing.flexible,
          ),
        ]);
      final changed = {
        ...source,
        'key': 'delay:1',
        'title': '评审改期通知',
        'analysis': jsonEncode({
          'summary': '评审改期',
          'events': [
            {
              'kind': 'changed',
              'title': '项目评审',
              'original_date': planDayKey(day),
              'evidence': '项目评审',
              'time': '16:00',
            },
          ],
        }),
      };
      final other = {...source, 'key': 'unrelated', 'title': '无关的取件通知'};
      _mockChannels(
        tester.binding.defaultBinaryMessenger,
        model: () => null,
        onModelSave: (_) {},
        sources: () => {'authorized': false, 'master': false},
        onSourcesSave: (_) {},
        inbox: () => {
          'authorized': false,
          'entries': [source, changed, other],
        },
      );
      await tester.pumpWidget(_app(repo, _MemoryImportStore()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关系'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('查看关联事件'));
      await tester.pumpAndSettle();
      expect(find.text('项目评审安排'), findsOneWidget);
      expect(find.text('评审改期通知'), findsOneWidget);
      expect(find.text('无关的取件通知'), findsNothing);
    },
  );

  for (final shared in [false, true]) {
    testWidgets(
      'add selected tasks from ${shared ? "Android share" : "the add menu"}',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final messenger = tester.binding.defaultBinaryMessenger;
        _mockChannels(
          messenger,
          model: () => {'url': 'https://example.org', 'model': 'test'},
          onModelSave: (_) {},
          sources: () => {'authorized': false, 'master': false},
          onSourcesSave: (_) {},
          inbox: () => {'authorized': false, 'entries': []},
        );
        const text = '明天下午两点在会议室A开会，四点取快递；晚上七点跑步';
        const share = MethodChannel('ripple/event-text');
        const analysis = MethodChannel('ripple/event-analysis');
        String? pending = shared ? text : null;
        messenger.setMockMethodCallHandler(share, (call) async {
          expect(call.method, 'take');
          final message = pending;
          pending = null;
          return message;
        });
        var requests = 0;
        messenger.setMockMethodCallHandler(analysis, (_) async {
          requests++;
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(share, null);
          messenger.setMockMethodCallHandler(analysis, null);
        });

        final repository = _MemoryPlans();
        final now = DateTime.now();
        final tomorrow = DateTime(now.year, now.month, now.day + 1);
        await tester.pumpWidget(_app(repository, _MemoryImportStore()));
        await tester.pumpAndSettle();
        Future<void> tap(Finder target) async {
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        if (!shared) {
          await tap(find.byTooltip('添加行程'));
          await tap(find.text('添加行程'));
          await tester.enterText(find.byType(TextField).first, text);
          await tap(find.text('本地识别'));
        }
        expect(find.text('一句话添加'), findsOneWidget);
        expect(find.text('全部加入行程（3）'), findsOneWidget);
        await tap(find.byType(Checkbox).at(2));
        expect(repository.days, isEmpty);
        await tap(find.text('全部加入行程（2）'));
        expect(requests, 0);
        expect(repository.days.keys, [tomorrow]);
        final tasks = repository.days[tomorrow]!.tasks;
        expect(tasks.map((task) => task.title), ['开会', '取快递']);
        expect(tasks.map((task) => task.start), [14 * 60, 16 * 60]);
        expect(tasks.first.location, '会议室A');
        expect(find.text('一句话添加'), findsNothing);
      },
    );
  }

  for (final useLocal in [false, true]) {
    testWidgets('shared text analyzes once on open, local override=$useLocal', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger = tester.binding.defaultBinaryMessenger;
      const analysis = MethodChannel('ripple/event-analysis');
      const text = '明天九点开会';
      var calls = 0;
      final reply = Completer<String>();
      messenger.setMockMethodCallHandler(analysis, (call) async {
        calls++;
        expect(call.method, 'analyze');
        expect(call.arguments['text'], text);
        expect(call.arguments['schedule'], '[]');
        return reply.future;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(analysis, null);
      });
      _mockChannels(
        messenger,
        model: () => {'url': 'https://example.org', 'model': 'test'},
        onModelSave: (_) {},
        sources: () => {'authorized': false, 'master': false},
        onSourcesSave: (_) {},
        inbox: () => {'authorized': false, 'entries': []},
      );
      final repo = _MemoryPlans();
      await tester.pumpWidget(_app(repo, _MemoryImportStore()));
      await tester.pumpAndSettle();
      unawaited(_openEventEditor(tester, sharedText: text));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(calls, 1);
      expect(find.text('AI 理解'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      if (useLocal) {
        await tester.tap(find.text('用本地结果'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField).first, '已手动修改');
      }
      reply.complete(
        jsonEncode({
          'events': [
            {'title': '会议安排', 'kind': 'new', 'time': '09:00', 'evidence': text},
          ],
        }),
      );
      await tester.pumpAndSettle();
      expect(find.text(useLocal ? '已手动修改' : '会议安排'), findsOneWidget);
      expect(find.text('保存事件'), findsOneWidget);
      expect(calls, 1);
      expect(repo.days, isEmpty);
    });
  }

  test(
    'AI only accepts grounded events and request-scoped candidate references',
    () {
      final day = DateTime(2026, 12, 16);
      final task = const Planner().example().first;
      final request = EventUnderstanding(day, [task]);
      const text = '明天那个会推迟半小时';
      final data = <String, dynamic>{
        'title': '会议',
        'kind': 'delayed',
        'delay_minutes': 30,
        'evidence': text,
        'candidate_refs': ['s1'],
        'time': '05:00',
        'original_time': '04:30',
        'stable_id': 'forged',
        'validity': 'valid',
        'confidence': 0.5,
      };
      ExtractedEvent parse(Map<String, dynamic> change) => request
          .decode(
            jsonEncode({
              'events': [
                {...data, ...change},
              ],
            }),
            text,
          )
          .single;
      final event = parse({});
      expect(event.candidateIds, [task.id]);
      expect(event.originalDate, '2026-12-16');
      expect(event.originalTime, isNull);
      expect(event.time, isNull);
      expect(event.stableId, isNull);
      expect(event.validity, EventValidity.pending);
      expect(EventText.suggest(text, day)['delay_minutes'], 30);
      for (final patch in [
        {
          'candidate_refs': ['s2'],
        },
        {'original_date': '2026-12-17'},
        {'time': '24:35'},
        {'delay_minutes': -1},
        {'evidence': '明天要开会'},
        {'condition': '若下雨'},
        {'kind': 'new'},
      ]) {
        expect(() => parse(patch), throwsFormatException);
      }
    },
  );

  test('AI keeps time ranges and conditional cancellations pending', () {
    const text = '明天下午三四点取快递，如果下雨就取消打球';
    final items = EventUnderstanding(DateTime(2026, 12, 16), []).decode(
      jsonEncode({
        'events': [
          {
            'title': '取快递',
            'kind': 'new',
            'time': '15:00',
            'time_range': '下午三四点',
            'evidence': '明天下午三四点取快递',
          },
          {
            'title': '打球',
            'kind': 'cancelled',
            'condition': '如果下雨',
            'evidence': '如果下雨就取消打球',
          },
        ],
      }),
      text,
    );
    expect(items.first.time, isNull);
    expect(items.first.reviewNote, contains('下午三四点'));
    expect(items.last.reviewNote, contains('如果下雨'));
    expect(items.every((e) => e.validity == EventValidity.pending), isTrue);
  });

  testWidgets(
    'manual fill calls the model directly and only attaches selected tasks',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('ripple/event-analysis');
      const text = '明天那个会推迟半小时';
      final now = DateTime.now();
      final day = DateTime(now.year, now.month, now.day + 1);
      final repo = _MemoryPlans();
      final original = SavedPlan([
        for (final (i, title) in ['产品晨会', '项目评审会', '私人预约'].indexed)
          ItineraryTask(
            id: 'private-id-$i',
            title: title,
            start: 9 * 60 + i * 180,
            duration: 30,
            location: '会议室A',
            timing: Timing.flexible,
          ),
      ]);
      repo.days[day] = original;
      final entries = <Map<String, Object?>>[];
      final links = _MemoryLinkStore();
      _mockChannels(
        messenger,
        model: () => {'url': 'https://example.org', 'model': 'test'},
        onModelSave: (_) {},
        sources: () => {'authorized': false, 'master': false},
        onSourcesSave: (_) {},
        inbox: () => {'authorized': false, 'entries': entries},
        saveEvent: (data) {
          entries.add({
            ..._notice(),
            'text': text,
            'local': true,
            'title': '',
            'key': 'input:ai',
            'analysis': data['analysis'],
          });
          return 'input:ai';
        },
      );
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        final args = call.arguments as Map;
        expect(args['text'], text);
        expect(args.toString(), isNot(contains('私人预约')));
        expect(args.toString(), isNot(contains('private-id')));
        expect(args.containsKey('credential'), isFalse);
        final schedule = jsonDecode(args['schedule'] as String) as List;
        if (calls == 1) {
          expect(schedule, isEmpty);
          throw PlatformException(code: 'network', message: '离线。');
        }
        expect(schedule.map((s) => s['title']), ['产品晨会', '项目评审会']);
        return jsonEncode({
          'summary': '会议延后',
          'events': [
            {
              'kind': 'delayed',
              'title': '会议',
              'evidence': text,
              'delay_minutes': 30,
              'candidate_refs': ['s1', 's2'],
              'reason': '两场会议都符合',
            },
          ],
        });
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(_app(repo, _MemoryImportStore(), links));
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      unawaited(_openEventEditor(tester));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, text);
      expect(find.text('AI 理解'), findsNothing);
      await tap(find.text('附带行程'));
      await tap(find.text('取消'));
      expect(calls, 0);
      await tap(find.text('从原文填入下方字段'));
      expect(calls, 1);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.textContaining('离线。'), findsOneWidget);
      expect(find.text('30'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tap(find.text('附带行程'));
      await tap(find.textContaining('产品晨会'));
      await tap(find.textContaining('项目评审会'));
      await tap(find.text('附带 2 项并解析'));
      expect(find.textContaining('两场会议都符合'), findsOneWidget);
      expect(entries, isEmpty);
      await tap(find.text('保存事件'));
      expect(links.links, isEmpty);
      await tap(find.text('选择关联行程'));
      await tap(find.text('项目评审会'));
      expect(links.links.values.single?.taskId, 'private-id-1');
      expect(find.text('已关联：项目评审会'), findsOneWidget);
      expect(find.textContaining('12:30'), findsWidgets);
      expect(repo.days[day], same(original));
      expect(calls, 2);
    },
  );

  test(
    'labeled times and uncertain notifications are handled conservatively',
    () {
      final event = ExtractedEvent.fromJson(
        EventText.suggest('项目评审，时间：15:30，地点：A1会议室', DateTime(2026, 12, 13)),
      );
      expect(event.time, '15:30');
      expect(event.title, '项目评审');
      expect(event.location, 'A1会议室');
      expect(eventDate('0000-01-01'), isNull);
      final uncertain = ExtractedEvent.fromJson({
        'kind': 'new',
        'title': '评审',
        'time': '15:30',
        'evidence': '也许15:30评审',
      });
      expect(uncertain.validity, EventValidity.pending);
    },
  );

  test('a meeting moved from tomorrow afternoon has no invented old time', () {
    const message = '明天下午的会议提前到上午十点。';
    final day = DateTime(2026, 12, 31, 23, 55);
    final fields = EventText.suggest(message, day);
    expect(EventText.suggest(message, day), fields);
    final event = ExtractedEvent.fromJson(fields);
    expect(event.kind, EventKind.changed);
    expect(event.title, '会议');
    expect(event.originalDate, '2027-01-01');
    expect(event.originalTime, isNull);
    expect(event.date, '2027-01-01');
    expect(event.time, '10:00');
    expect(event.evidence, message);
  });

  test(
    'local parsing covers priority, place, cancellation, delays and bad times',
    () {
      ExtractedEvent parse(String text) => ExtractedEvent.fromJson(
        EventText.suggest(text, DateTime(2026, 12, 13)),
      );
      final meeting = parse('重要：明天下午三点半在A1会议室召开项目评审');
      expect(meeting.title, '项目评审');
      expect(meeting.location, 'A1会议室');
      expect(meeting.priority, TaskPriority.high);
      expect(meeting.time, '15:30');
      final cancelled = parse('取消明天09:00的例会');
      expect(cancelled.kind, EventKind.cancelled);
      expect(cancelled.originalTime, '09:00');
      expect(cancelled.time, isNull);
      final late = parse('小明可能晚到40分钟');
      expect(late.delayMinutes, 40);
      expect(late.people, ['小明']);
      expect(parse('我今天下午可能要晚到40分钟').people, isEmpty);
      expect(late.validity, EventValidity.pending);
      expect(parse('会议 26:30').time, isNull);
      expect(parse('2026-02-30 项目评审').date, isNull);
    },
  );

  test(
    'only confident fresh system events auto-import, retaining priority',
    () async {
      final repository = _MemoryPlans();
      final importer = NotificationImporter(
        repository: repository,
        writes: PlanWrites(),
        store: _MemoryImportStore(),
        onChanged: (_) {},
      );
      AndroidNotice make(
        String key,
        Map<String, dynamic> extras, {
        bool local = false,
      }) => AndroidNotice.fromMap({
        ..._notice(),
        'key': key,
        'local': local,
        'analysis': jsonEncode({
          'summary': '评审',
          'events': [
            {
              'kind': 'new',
              'title': '评审',
              'date': '2026-12-14',
              'time': '14:00',
              'evidence': '明天14:00评审',
              ...extras,
            },
          ],
        }),
      });
      final inbox = NotificationInbox(true, [
        make('high', {'priority': 'high', 'confidence': 0.95}),
        make('tentative', {'tentative': true}),
        make('low', {'confidence': 0.41}),
        make('invalid', {'validity': 'invalid'}),
        make('local', {}, local: true),
        make('edited', {'revision': 1}),
      ]);
      expect((await importer.sync(inbox: inbox)).added, 1);
      expect((await importer.sync(inbox: inbox)).added, 0);
      expect(
        repository.days.values.single.tasks.single.priority,
        TaskPriority.high,
      );
    },
  );

  testWidgets(
    'shared text without notification access opens a review and supports correction',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger = tester.binding.defaultBinaryMessenger;
      const text = '明天15:30在A1会议室召开项目评审';
      final entries = <Map<String, Object?>>[];
      _mockChannels(
        messenger,
        model: () => null,
        onModelSave: (_) {},
        sources: () => {'authorized': false, 'master': false},
        onSourcesSave: (_) {},
        inbox: () => {'authorized': false, 'entries': entries},
        saveEvent: (data) {
          if (entries.isEmpty) {
            expect(data['shared'], true);
            expect(data['text'], text);
            entries.add({
              ..._notice(),
              'key': 'input:1',
              'local': true,
              'text': text,
              'source': '分享文本',
              'title': '',
            });
          } else {
            expect(data['previous'], entries.single['analysis']);
          }
          entries.single['analysis'] = data['analysis'];
          return 'input:1';
        },
      );
      final repository = _MemoryPlans();
      await tester.pumpWidget(_app(repository, _MemoryImportStore()));
      await tester.pumpAndSettle();
      unawaited(_openEventEditor(tester, sharedText: text));
      await tester.pumpAndSettle();
      expect(find.text('分享文本'), findsOneWidget);
      expect(find.text('项目评审'), findsOneWidget);
      expect(entries, isEmpty);
      await tester.tap(find.text('保存事件'));
      await tester.pumpAndSettle();
      expect(find.text('核对事件'), findsOneWidget);
      final notice = AndroidNotice.fromMap(entries.single);
      final id = notificationTaskId(notice, notice.analysis!.events.single);
      await tester.tap(find.text('核对事件'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, '设计评审');
      await tester.tap(find.text('保存事件'));
      await tester.pumpAndSettle();
      final saved = AndroidNotice.fromMap(entries.single);
      final event = saved.analysis!.events.single;
      expect(event.title, '设计评审');
      expect(event.evidence, text);
      expect(notificationTaskId(saved, event), id);
      expect(repository.days, isEmpty);
      expect(find.text('加入行程'), findsOneWidget);
    },
  );

  test(
    'local changes relink after correction and stop contributing once invalid',
    () async {
      final day = DateTime(2026, 11, 25);
      final repository = _MemoryPlans()
        ..days[day] = SavedPlan(const Planner().example());
      final links = _MemoryLinkStore();
      final container = ProviderContainer(
        overrides: [
          planRepositoryProvider.overrideWithValue(repository),
          notificationLinkStoreProvider.overrideWithValue(links),
        ],
      );
      addTearDown(container.dispose);
      final associations = container.read(
        notificationAssociationsProvider.notifier,
      );
      Future<NotificationAssociation?> refresh(
        String title,
        int revision, {
        bool invalid = false,
      }) async {
        final notice = AndroidNotice.fromMap({
          ..._delayNotice(),
          'local': true,
          'title': '',
          'text': '行程变更',
          'analysis': jsonEncode({
            'summary': title,
            'events': [
              {
                'kind': 'changed',
                'title': title,
                'original_date': '2026-11-25',
                'time': '14:45',
                'evidence': '行程变更',
                'stable_id': 'notice-one',
                'revision': revision,
                'validity': invalid ? 'invalid' : 'valid',
              },
            ],
          }),
        });
        await associations.refresh(NotificationInbox(false, [notice]));
        return container.read(notificationAssociationsProvider)['notice-one'];
      }

      expect((await refresh('与朋友集合', 1))?.target?.task.title, '与朋友集合');
      expect((await refresh('展馆入场', 2))?.target?.task.title, '展馆入场');
      expect(await refresh('展馆入场', 3, invalid: true), isNull);
      expect(repository.days[day]!.tasks.first.start, 14 * 60);
    },
  );

  testWidgets('manual entry requires a title and cancelling leaves no record', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _mockChannels(
      tester.binding.defaultBinaryMessenger,
      model: () => null,
      onModelSave: (_) {},
      sources: () => {'authorized': false, 'master': false},
      onSourcesSave: (_) {},
      inbox: () => {'authorized': false, 'entries': []},
    );
    final repository = _MemoryPlans();
    await tester.pumpWidget(_app(repository, _MemoryImportStore()));
    await tester.pumpAndSettle();
    unawaited(_openEventEditor(tester));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存事件'));
    await tester.pumpAndSettle();
    expect(find.text('请填写事件名称'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, '明天下午的会议提前到上午十点。');
    await tester.tap(find.text('从原文填入下方字段'));
    await tester.pumpAndSettle();
    expect(find.text('会议'), findsOneWidget);
    expect(find.text('新 10:00'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(repository.days, isEmpty);
  });

  for (final shared in [false, true]) {
    testWidgets('batch review preserves edits and evidence (shared=$shared)', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger = tester.binding.defaultBinaryMessenger;
      const text = '明天下午两点在会议室A开会，四点取快递；晚上七点跑步';
      final entries = <Map<String, Object?>>[];
      var writes = 0;
      _mockChannels(
        messenger,
        model: () => null,
        onModelSave: (_) {},
        sources: () => {'authorized': false, 'master': false},
        onSourcesSave: (_) {},
        inbox: () => {'authorized': false, 'entries': entries},
        saveEvent: (data) {
          writes++;
          if (entries.isEmpty) {
            expect(data['shared'], shared);
            expect(data['text'], text);
            entries.add({
              ..._notice(),
              'key': 'input:batch',
              'local': true,
              'text': text,
              'title': '',
              'source': shared ? '分享文本' : '手动输入',
            });
          } else {
            expect(data['previous'], entries.single['analysis']);
          }
          entries.single['analysis'] = data['analysis'];
          return 'input:batch';
        },
      );
      final repository = _MemoryPlans();
      await tester.pumpWidget(_app(repository, _MemoryImportStore()));
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      unawaited(_openEventEditor(tester, sharedText: shared ? text : null));
      await tester.pumpAndSettle();
      if (!shared) {
        await tester.enterText(find.byType(TextFormField).first, text);
        await tap(find.text('从原文填入下方字段'));
      }
      expect(find.text('保存 3 项'), findsOneWidget);
      await tap(find.byType(Checkbox).last);
      await tap(find.text('2. 取快递'));
      expect(find.text('16:00'), findsOneWidget);
      final title = find.byType(TextFormField).at(shared ? 0 : 1);
      await tester.enterText(title, '');
      await tap(find.text('1. 开会'));
      await tap(find.text('保存 2 项'));
      expect(find.text('请填写事件名称'), findsOneWidget);
      expect(writes, 0);
      await tester.enterText(title, '去驿站取件');
      await tap(find.text('1. 开会'));
      expect(find.text('会议室A'), findsOneWidget);
      await tap(find.text('保存 2 项'));
      expect(writes, 1);
      final notice = AndroidNotice.fromMap(entries.single);
      final events = notice.analysis!.events;
      expect(events.map((e) => e.title), ['开会', '去驿站取件']);
      expect(events.map((e) => e.time), ['14:00', '16:00']);
      expect(events.map((e) => e.evidence), ['明天下午两点在会议室A开会', '四点取快递']);
      expect(events.first.location, '会议室A');
      expect(events.last.location, isNull);
      expect(events.first.date, events.last.date);
      expect(find.text('加入行程'), findsNWidgets(2));
      await tap(find.text('核对事件').last);
      await tester.enterText(find.byType(TextFormField).first, '取件');
      await tap(find.text('保存事件'));
      final saved = AndroidNotice.fromMap(entries.single);
      expect(saved.analysis!.events.first.fields, events.first.fields);
      expect(saved.analysis!.events.last.title, '取件');
      expect(
        notificationTaskId(saved, saved.analysis!.events.last),
        notificationTaskId(notice, events.last),
      );
      expect(repository.days, isEmpty);
    });
  }

  testWidgets('the settings page stores the model and the readable apps', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final messenger = tester.binding.defaultBinaryMessenger;
    final repository = _MemoryPlans();
    final store = _MemoryImportStore();
    Map<String, Object?>? savedModel;
    const authorized = true;
    var master = false;
    final enabledApps = <String, String>{};

    _mockChannels(
      messenger,
      model: () => savedModel,
      onModelSave: (arguments) {
        savedModel = arguments;
      },
      sources: () => {
        'authorized': authorized,
        'master': master,
        'apps': Map<String, String>.of(enabledApps),
      },
      onSourcesSave: (arguments) {
        master = arguments['master'] as bool;
        enabledApps
          ..clear()
          ..addAll((arguments['apps'] as Map).cast<String, String>());
      },
      inbox: () => {'authorized': authorized, 'entries': const <Object?>[]},
    );

    await tester.pumpWidget(_app(repository, store));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(NavigationDestination, '设置'));
    await tester.pumpAndSettle();
    expect(find.text('允许读取通知的应用'), findsOneWidget);
    expect(find.text('查看最近通知'), findsOneWidget);
    expect(find.text('AI 模型设置'), findsOneWidget);

    await tester.tap(find.text('AI 模型设置'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).last, 'test-key');
    await tester.ensureVisible(find.text('保存模型配置'));
    await tester.tap(find.text('保存模型配置'));
    await tester.pumpAndSettle();
    expect(savedModel?['credential'], 'test-key');
    expect(find.text('允许读取通知的应用'), findsOneWidget);

    await tester.tap(find.text('允许读取通知的应用'));
    await tester.pumpAndSettle();
    expect(find.text('会务应用'), findsOneWidget);
    await tester.tap(find.text('允许读取应用通知'));
    await tester.pumpAndSettle();
    expect(master, isTrue);
    await tester.tap(find.text('会务应用'));
    await tester.pumpAndSettle();
    expect(enabledApps, {'example.meetings': '会务应用'});
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('已开启 1 个应用'), findsOneWidget);
  });

  testWidgets('a parsed notification is added and reviewed on the next start', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final messenger = tester.binding.defaultBinaryMessenger;
    final repository = _MemoryPlans();
    final store = _MemoryImportStore();
    final notice = _notice();

    _mockChannels(
      messenger,
      model: () => {
        'url': 'https://api.deepseek.com',
        'model': 'deepseek-flash',
      },
      onModelSave: (_) {},
      sources: () => {
        'authorized': true,
        'master': true,
        'apps': {'example.meetings': '会务应用'},
      },
      onSourcesSave: (_) {},
      inbox: () => {
        'authorized': true,
        'entries': [notice],
      },
    );

    await tester.pumpWidget(_app(repository, store));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    final plannedDay = DateTime(2026, 11, 25);
    expect(repository.days[plannedDay]!.tasks.single.title, '项目评审');
    expect(repository.days[plannedDay]!.tasks.single.start, 15 * 60 + 30);
    expect(find.text('已自动加入日程'), findsOneWidget);
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.text('项目评审')),
      findsOneWidget,
    );

    await tester.tap(find.descendant(of: dialog, matching: find.text('项目评审')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(repository.days[plannedDay]!.tasks, isEmpty);
    expect(store.pendingItems, isEmpty);
    expect(store.importedIds, hasLength(1));
  });

  testWidgets('a repeated notification that disagrees with the edited time', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final messenger = tester.binding.defaultBinaryMessenger;
    final repository = _MemoryPlans();
    final notice = _notice();
    final parsed =
        jsonDecode(notice['analysis'] as String) as Map<String, dynamic>;
    final event = ExtractedEvent.fromJson(
      (parsed['events'] as List).first as Map<String, dynamic>,
    );
    final id = notificationTaskId(AndroidNotice.fromMap(notice), event);
    final day = DateTime(2026, 11, 25);
    // 用户把自动加入的 15:30 改成了 16:00。
    repository.days[day] = SavedPlan([
      ItineraryTask(
        id: id,
        title: '项目评审',
        start: 16 * 60,
        duration: 45,
        location: '会议室 A',
        timing: Timing.flexible,
      ),
    ]);
    final store = _MemoryImportStore(imported: [id]);

    _mockChannels(
      messenger,
      model: () => {
        'url': 'https://api.deepseek.com',
        'model': 'deepseek-flash',
      },
      onModelSave: (_) {},
      sources: () => {
        'authorized': true,
        'master': true,
        'apps': {'example.meetings': '会务应用'},
      },
      onSourcesSave: (_) {},
      inbox: () => {
        'authorized': true,
        'entries': [notice],
      },
    );

    await tester.pumpWidget(_app(repository, store));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    expect(find.text('又收到相同的通知'), findsOneWidget);
    expect(find.textContaining('当前日程　16:00'), findsOneWidget);
    await tester.tap(find.text('另加一项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    expect(repository.days[day]!.tasks, hasLength(2));
    final copy = repository.days[day]!.tasks.firstWhere(
      (task) => task.id != id,
    );
    expect(copy.title, '项目评审');
    expect(copy.start, 15 * 60 + 30);
    expect(store.pendingItems, isEmpty);
  });

  testWidgets('reviewed events can still be added from the notification', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final messenger = tester.binding.defaultBinaryMessenger;
    final repository = _MemoryPlans();
    var settingsOpened = 0;
    final notice = _notice();
    final parsed =
        jsonDecode(notice['analysis'] as String) as Map<String, dynamic>;
    final event = ExtractedEvent.fromJson(
      (parsed['events'] as List).first as Map<String, dynamic>,
    );
    final store = _MemoryImportStore(
      imported: [notificationTaskId(AndroidNotice.fromMap(notice), event)],
    );

    _mockChannels(
      messenger,
      model: () => {
        'url': 'https://api.deepseek.com',
        'model': 'deepseek-flash',
      },
      onModelSave: (_) {},
      sources: () => {
        'authorized': true,
        'master': true,
        'apps': {'example.meetings': '会务应用'},
      },
      onSourcesSave: (_) {},
      inbox: () => {
        'authorized': true,
        'entries': [notice],
      },
      onOpenSettings: () => settingsOpened++,
    );

    await tester.pumpWidget(_app(repository, store));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.widgetWithText(NavigationDestination, '设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看最近通知'));
    await tester.pumpAndSettle();
    expect(find.text('项目评审安排'), findsOneWidget);
    expect(settingsOpened, 0);

    await tester.tap(find.text('项目评审安排'));
    await tester.pumpAndSettle();
    expect(find.text('时间　2026-11-25 15:30'), findsOneWidget);
    final add = find.text('加入行程');
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(repository.days, isEmpty);
    expect(find.text('2026年11月25日'), findsOneWidget);
    expect(find.text('开始时间　15:30'), findsOneWidget);
    expect(find.text('会议室 A'), findsOneWidget);
    final save = find.text('保存行程');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    final plannedDay = DateTime(2026, 11, 25);
    final saved = repository.days[plannedDay]!.tasks.single;
    expect(saved.title, '项目评审');
    expect(saved.start, 15 * 60 + 30);
    expect(saved.duration, 45);
    expect(saved.location, '会议室 A');
    final view = find.text('已加入 · 查看行程');
    await tester.ensureVisible(view);
    await tester.tap(view);
    await tester.pumpAndSettle();
    expect(find.text('2026年11月25日'), findsOneWidget);
    expect(find.text('15:30'), findsOneWidget);
    expect(find.text('1 项行程'), findsOneWidget);
  });

  testWidgets(
    'a delay propagates from the meeting to the exhibition and return',
    (tester) async {
      final day = DateTime(2026, 11, 25);
      final repository = _MemoryPlans()
        ..days[day] = SavedPlan(const Planner().example());
      final links = _MemoryLinkStore();
      final before = repository.days[day];
      _mockAssociationInbox(tester, _delayNotice());

      await tester.pumpWidget(_app(repository, _MemoryImportStore(), links));
      await tester.pumpAndSettle();
      expect(links.links.values.single?.taskId, Planner.demoMeeting);
      await _openAssociation(tester);
      expect(find.text('已关联：与朋友集合'), findsOneWidget);
      expect(find.text('变动待确认'), findsOneWidget);
      expect(find.text('事件影响预览'), findsOneWidget);
      expect(find.text('「展馆入场」'), findsOneWidget);
      expect(find.text('原定 14:30 · 预计最早 14:50'), findsOneWidget);
      expect(find.text('可能错过预约（晚 20 分钟）'), findsOneWidget);
      expect(find.text('「乘车返程」'), findsOneWidget);
      expect(find.text('原定 17:00 · 预计最早 17:10'), findsOneWidget);
      expect(find.text('可能赶不上固定时间（晚 10 分钟）'), findsOneWidget);
      expect(find.text('加入行程'), findsNothing);
      expect(repository.days[day], same(before));
      final view = find.text('查看关联行程');
      await tester.ensureVisible(view);
      await tester.tap(view);
      await tester.pumpAndSettle();
      expect(find.text('2026年11月25日'), findsOneWidget);
    },
  );

  testWidgets(
    'the delayed notice compares two plans and saves only the selected one',
    (tester) async {
      final now = DateTime.now();
      final day = DateTime(now.year, now.month, now.day + 1);
      final before = SavedPlan(const Planner().example());
      final repository = _MemoryPlans()..days[day] = before;
      final imports = _MemoryImportStore();
      final links = _MemoryLinkStore();
      final notice = {
        ..._delayNotice(),
        'postedAt': DateTime.utc(
          day.year,
          day.month,
          day.day,
        ).millisecondsSinceEpoch,
      };
      _mockAssociationInbox(tester, notice);

      await tester.pumpWidget(_app(repository, imports, links));
      await tester.pumpAndSettle();
      await _openAssociation(tester);
      final compare = find.text('对比重规划方案');
      await tester.ensureVisible(compare);
      await tester.tap(compare);
      await tester.pumpAndSettle();
      expect(find.text('智能重规划'), findsOneWidget);
      expect(find.text('保留固定时间　乘车返程 17:00'), findsOneWidget);
      expect(find.text('等朋友一起，15:00 入场，看 90 分钟。'), findsOneWidget);
      final confirm = find.widgetWithText(FilledButton, '确认并更新行程');
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

      final alternative = find.text('14:30 先入场，16:30 在出口和朋友会合。');
      await tester.ensureVisible(alternative);
      await tester.pumpAndSettle();
      await tester.tap(alternative);
      await tester.pumpAndSettle();
      expect(repository.days[day], same(before));
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      final saved = repository.days[day]!;
      final [meeting, exhibition, returning] = saved.tasks;
      expect(meeting.start, 16 * 60 + 30);
      expect(exhibition.start, Planner.originalEntry);
      expect(exhibition.duration, 120);
      expect(returning.start, 17 * 60);
      expect(const Planner().analyze(saved.tasks).conflicts, isEmpty);
      expect(saved.appliedNotices, hasLength(1));
      expect(find.textContaining('已应用方案'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.pumpWidget(_app(repository, imports, links));
      await tester.pumpAndSettle();
      expect(find.byTooltip('查看通知关联'), findsNothing);
      await tester.tap(find.widgetWithText(NavigationDestination, '设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看最近通知'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('小明'));
      await tester.pumpAndSettle();
      expect(find.text('已按此通知调整'), findsOneWidget);
      expect(find.text('对比重规划方案'), findsNothing);
      expect(repository.days[day], same(saved));
    },
  );

  testWidgets('a sufficient buffer absorbs the delay before the next task', (
    tester,
  ) async {
    final day = DateTime(2026, 11, 25);
    final [meeting, exhibition, returning] = const Planner().example();
    final before = SavedPlan([
      meeting,
      exhibition.reschedule(start: 15 * 60),
      returning.reschedule(start: 18 * 60),
    ]);
    final repository = _MemoryPlans()..days[day] = before;
    _mockAssociationInbox(tester, _delayNotice());

    await tester.pumpWidget(_app(repository, _MemoryImportStore()));
    await tester.pumpAndSettle();
    expect(find.byTooltip('查看通知关联'), findsNothing);
    await tester.tap(find.widgetWithText(NavigationDestination, '设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看最近通知'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('小明'));
    await tester.pumpAndSettle();
    expect(find.text('「展馆入场」'), findsOneWidget);
    expect(find.text('原定 15:00 · 预计最早 15:00'), findsOneWidget);
    expect(find.textContaining('延误已被本段缓冲吸收'), findsOneWidget);
    expect(find.text('「乘车返程」'), findsNothing);
    expect(repository.days[day], same(before));
  });

  testWidgets('an unrelated itinerary is outside the impact preview', (
    tester,
  ) async {
    final day = DateTime(2026, 11, 25);
    final unrelated = ItineraryTask(
      id: 'reading',
      title: '图书馆自习',
      start: 10 * 60,
      duration: 30,
      location: '图书馆',
      timing: Timing.fixed,
    );
    final before = SavedPlan([unrelated, ...const Planner().example()]);
    final repository = _MemoryPlans()..days[day] = before;
    _mockAssociationInbox(tester, _delayNotice());

    await tester.pumpWidget(_app(repository, _MemoryImportStore()));
    await tester.pumpAndSettle();
    await _openAssociation(tester);
    expect(find.text('事件影响预览'), findsOneWidget);
    expect(find.text('「乘车返程」'), findsOneWidget);
    expect(find.textContaining('图书馆自习'), findsNothing);
    expect(repository.days[day], same(before));
    expect(repository.days[day]!.tasks.first, same(unrelated));
    expect(unrelated.start, 10 * 60);
  });

  testWidgets('two plausible events require a choice and keep it on restart', (
    tester,
  ) async {
    final day = DateTime(2026, 11, 25);
    final before = SavedPlan([
      ItineraryTask(
        id: 'exhibition',
        title: '和小明看展',
        start: 14 * 60,
        duration: 60,
        location: '美术馆',
        timing: Timing.flexible,
      ),
      ItineraryTask(
        id: 'meet',
        title: '与小明喝咖啡',
        start: 16 * 60,
        duration: 30,
        location: '咖啡馆',
        timing: Timing.flexible,
      ),
    ]);
    final repository = _MemoryPlans()..days[day] = before;
    final links = _MemoryLinkStore();
    final imports = _MemoryImportStore();
    _mockAssociationInbox(tester, _delayNotice());

    await tester.pumpWidget(_app(repository, imports, links));
    await tester.pumpAndSettle();
    expect(links.links, isEmpty);
    await _openAssociation(tester);
    final select = find.text('选择关联行程');
    await tester.ensureVisible(select);
    await tester.tap(select);
    await tester.pumpAndSettle();
    expect(find.text('和小明看展'), findsOneWidget);
    expect(find.text('与小明喝咖啡'), findsOneWidget);
    await tester.tap(find.text('与小明喝咖啡'));
    await tester.pumpAndSettle();
    expect(find.text('已关联：与小明喝咖啡'), findsOneWidget);
    expect(links.links.values.single?.taskId, 'meet');
    expect(repository.days[day], same(before));

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(repository, imports, links));
    await tester.pumpAndSettle();
    expect(find.byTooltip('查看通知关联'), findsNothing);
    expect(links.links.values.single?.taskId, 'meet');
  });

  testWidgets('ordinary chat leaves the plan and reminders unchanged', (
    tester,
  ) async {
    final day = DateTime(2026, 11, 25);
    final before = SavedPlan(const Planner().example());
    final repository = _MemoryPlans()..days[day] = before;
    final links = _MemoryLinkStore();
    final imports = _MemoryImportStore();
    _mockAssociationInbox(tester, _delayNotice(ordinary: true));

    await tester.pumpWidget(_app(repository, imports, links));
    await tester.pumpAndSettle();
    expect(links.links, isEmpty);
    expect(imports.pendingItems, isEmpty);
    expect(find.byTooltip('查看通知关联'), findsNothing);
    expect(repository.days[day], same(before));
  });

  testWidgets(
    'explicit changes use the original date and never add duplicates',
    (tester) async {
      final day = DateTime(2026, 11, 25);
      final plan = SavedPlan([
        ItineraryTask(
          id: 'review',
          title: '项目评审',
          start: 14 * 60,
          duration: 30,
          location: '会议室 A',
          timing: Timing.reservation,
        ),
        ItineraryTask(
          id: 'dinner',
          title: '晚餐预约',
          start: 18 * 60,
          duration: 60,
          location: '餐厅',
          timing: Timing.reservation,
        ),
      ]);
      final repository = _MemoryPlans()..days[day] = plan;
      final links = _MemoryLinkStore();
      final imports = _MemoryImportStore();
      _mockAssociationInbox(tester, {
        ..._notice(),
        'title': '安排有变',
        'text': '明天 14:00 的项目评审推迟到后天 15:30。明天的晚餐预约取消。',
        'analysis': jsonEncode({
          'summary': '项目评审改期，晚餐预约取消',
          'events': [
            {
              'kind': 'changed',
              'title': '项目评审',
              'original_date': '2026-11-25',
              'original_time': '14:00',
              'date': '2026-11-26',
              'time': '15:30',
              'evidence': '明天 14:00 的项目评审推迟到后天 15:30。',
            },
            {'kind': 'cancelled', 'title': '晚餐预约', 'evidence': '明天的晚餐预约取消。'},
          ],
        }),
      });

      await tester.pumpWidget(_app(repository, imports, links));
      await tester.pumpAndSettle();
      expect(links.links.values.map((link) => link?.taskId), [
        'review',
        'dinner',
      ]);
      expect(links.links.values.map((link) => link?.day), everyElement(day));
      expect(repository.days, {day: plan});
      expect(imports.pendingItems, isEmpty);
      expect(find.byTooltip('查看通知关联'), findsOneWidget);
    },
  );
}

// Test the event editor's review and correction contract independently of
// the unified task entry screen used by the add button and Android shares.
Future<void> _openEventEditor(WidgetTester tester, {String? sharedText}) async {
  final navigator = tester.state<NavigatorState>(find.byType(Navigator));
  final key = await navigator.push<String>(
    MaterialPageRoute(
      builder: (_) =>
          EventEditor(sharedText: sharedText, day: planDay(DateTime.now())),
    ),
  );
  if (key == null || !navigator.mounted) return;
  await navigator.push<void>(
    MaterialPageRoute(
      builder: (_) =>
          NotificationInboxPage(initialKey: key, onViewPlan: (_) {}),
    ),
  );
}

Widget _app(
  PlanRepository repository,
  NotificationImportStore store, [
  NotificationLinkStore? links,
]) => ProviderScope(
  overrides: [
    planRepositoryProvider.overrideWithValue(repository),
    notificationImportStoreProvider.overrideWithValue(store),
    notificationLinkStoreProvider.overrideWithValue(
      links ?? _MemoryLinkStore(),
    ),
  ],
  child: const RippleApp(),
);

Map<String, Object?> _notice() => {
  'key': 'notice-1',
  'packageName': 'example.meetings',
  'source': '会务应用',
  'title': '项目评审安排',
  'text': '明天 15:30 召开项目评审，会议室 A。',
  'postedAt': DateTime.utc(2026, 11, 24, 1).millisecondsSinceEpoch,
  'utcOffsetMinutes': 480,
  'automatic': true,
  'analysis': jsonEncode({
    'summary': '评审安排在明天下午',
    'events': [
      {
        'kind': 'new',
        'title': '项目评审',
        'date': '2026-11-25',
        'time': '15:30',
        'location': '会议室 A',
        'duration_minutes': 45,
        'evidence': '明天 15:30 召开项目评审，会议室 A。',
      },
    ],
  }),
};

Map<String, Object?> _delayNotice({bool ordinary = false}) {
  final message = ordinary ? '我刚看到消息，晚点聊。' : '我今天下午可能要晚到40分钟。';
  return {
    ..._notice(),
    'title': '小明',
    'text': message,
    'postedAt': DateTime.utc(2026, 11, 24, 17).millisecondsSinceEpoch,
    'analysis': jsonEncode({
      'summary': ordinary ? '未发现行程事件' : '小明可能晚到 40 分钟',
      'events': [
        if (!ordinary)
          {
            'kind': 'delayed',
            'title': '小明可能迟到',
            'people': ['小明'],
            'delay_minutes': 40,
            'tentative': true,
            'evidence': message,
          },
      ],
    }),
  };
}

void _mockAssociationInbox(WidgetTester tester, Map<String, Object?> notice) {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  _mockChannels(
    tester.binding.defaultBinaryMessenger,
    model: () => null,
    onModelSave: (_) {},
    sources: () => {'authorized': true, 'master': true},
    onSourcesSave: (_) {},
    inbox: () => {
      'authorized': true,
      'entries': [notice],
    },
  );
}

Future<void> _openAssociation(WidgetTester tester) async {
  await tester.tap(find.byTooltip('查看通知关联'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('小明'));
  await tester.pumpAndSettle();
}

class _MemoryLinkStore implements NotificationLinkStore {
  Map<String, ScheduleLink?> links = {};

  @override
  Future<Map<String, ScheduleLink?>> read() async => Map.of(links);

  @override
  Future<void> write(Map<String, ScheduleLink?> values) async =>
      links = Map.of(values);
}

void _mockChannels(
  TestDefaultBinaryMessenger messenger, {
  required Map<String, Object?>? Function() model,
  required void Function(Map<String, Object?> arguments) onModelSave,
  required Map<String, Object?> Function() sources,
  required void Function(Map<String, Object?> arguments) onSourcesSave,
  required Map<String, Object?> Function() inbox,
  String Function(Map<String, Object?>)? saveEvent,
  void Function()? onOpenSettings,
}) {
  const methods = MethodChannel('ripple/notifications');
  const changes = MethodChannel('ripple/notifications/changes');
  const modelChannel = MethodChannel('ripple/model');
  const sourcesChannel = MethodChannel('ripple/notification-sources');
  const debugChannel = MethodChannel('ripple/debug');

  messenger.setMockMethodCallHandler(changes, (_) async => null);
  messenger.setMockMethodCallHandler(debugChannel, (call) async {
    expect(call.method, 'read');
    return {'blockApi': false};
  });
  messenger.setMockMethodCallHandler(modelChannel, (call) async {
    if (call.method == 'save') {
      onModelSave(Map<String, Object?>.from(call.arguments as Map));
      return null;
    }
    expect(call.method, 'read');
    return model();
  });
  messenger.setMockMethodCallHandler(sourcesChannel, (call) async {
    switch (call.method) {
      case 'read':
        return sources();
      case 'save':
        onSourcesSave(Map<String, Object?>.from(call.arguments as Map));
        return null;
      case 'apps':
        return [
          {'packageName': 'example.meetings', 'label': '会务应用'},
        ];
      case 'icon':
        return null;
      default:
        throw PlatformException(code: 'unexpected_sources_call');
    }
  });
  messenger.setMockMethodCallHandler(methods, (call) async {
    if (call.method == 'openSettings') {
      onOpenSettings?.call();
      return null;
    }
    if (call.method == 'saveEvent' && saveEvent != null) {
      return saveEvent(Map<String, Object?>.from(call.arguments as Map));
    }
    expect(call.method, 'inbox');
    return inbox();
  });
  addTearDown(() {
    messenger.setMockMethodCallHandler(methods, null);
    messenger.setMockMethodCallHandler(changes, null);
    messenger.setMockMethodCallHandler(modelChannel, null);
    messenger.setMockMethodCallHandler(sourcesChannel, null);
    messenger.setMockMethodCallHandler(debugChannel, null);
  });
}

class _MemoryImportStore implements NotificationImportStore {
  _MemoryImportStore({Iterable<String> imported = const []}) {
    importedIds.addAll(imported);
  }

  final pendingItems = <PendingAddition>[];
  final importedIds = <String>{};
  final reminderKeys = <String>{};

  @override
  Future<List<PendingAddition>> pending() async => List.of(pendingItems);

  @override
  Future<void> writePending(List<PendingAddition> items) async {
    pendingItems
      ..clear()
      ..addAll(items);
  }

  @override
  Future<Set<String>> imported() async => Set.of(importedIds);

  @override
  Future<void> markImported(Iterable<String> ids) async {
    importedIds.addAll(ids);
  }

  @override
  Future<Set<String>> reminders() async => Set.of(reminderKeys);

  @override
  Future<void> markReminded(Iterable<String> keys) async {
    reminderKeys.addAll(keys);
  }
}

class _MemoryPlans implements PlanRepository {
  final days = <DateTime, SavedPlan>{};

  @override
  Future<SavedPlan> load(DateTime day) async => days[day] ?? SavedPlan([]);

  @override
  Future<void> save(DateTime day, SavedPlan plan) async => days[day] = plan;
}
