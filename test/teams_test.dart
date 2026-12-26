import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/collaboration/connection_api.dart';
import 'package:ripple_app/features/collaboration/connections_page.dart';

import 'connections_test.dart' show Store, me;

class TeamApi implements ConnectionApi {
  bool invite = false, joined = false, offline = false, lost = false;
  String? name;
  Json? task;
  final requests = <Json>[];
  final other = 'aa12345678901234';

  @override
  Future<Identity> register(ServerAddress server, String name) =>
      throw UnimplementedError();

  @override
  Future<Json> call(
    Identity identity,
    String action, [
    Json body = const {},
  ]) async {
    if (action == 'state') {
      return {
        'id': me.id,
        'ttl': 0,
        'links': [],
        'team_invites': invite ? 1 : 0,
      };
    }
    expect(action, 'teams');
    requests.add(body);
    if (offline) throw const ConnectionFailure('暂时离线');
    switch (body['op']) {
      case 'list':
        return {
          'teams': [
            if (name != null)
              {
                'name': name,
                'id': 't',
                'member': 'a',
                'invited': invite ? 1 : 0,
                'leader': '小李',
                'owner': invite ? other : me.id,
              },
          ],
        };
      case 'create':
        name = body['name'];
      case 'invite':
        expect(body['peer'], other);
        invite = true;
      case 'accept':
        expect(body['member'], 'a');
        invite = false;
        joined = true;
      case 'task_create':
        task = {
          'id': 'task',
          'title': body['title'],
          'note': body['note'],
          'creator': 'a',
          'version': 1,
          'due': body['due'],
          'progress': <String, dynamic>{
            for (String id in body['assignees']) id: 'todo',
          },
        };
      case 'progress':
        expect(body['previous'], 'todo');
        task!['progress']['a'] = body['status'];
      case 'detail':
        if (lost) throw const ConnectionFailure('已退出', code: 'team_access');
    }
    return {
      'detail': {
        'id': 't',
        'name': name,
        'owner': joined ? other : me.id,
        'me': 'a',
        'members': [
          {'name': me.name, 'id': 'a', 'user': me.id, 'invited': 0},
          if (invite || joined)
            {'name': '小李', 'id': 'b', 'user': other, 'invited': invite ? 1 : 0},
        ],
        'partners': [
          if (!joined && !invite) {'name': '小李', 'id': other},
        ],
        'tasks': [if (task != null) task],
      },
    };
  }
}

void main() {
  late TeamApi api;
  setUp(() => api = TeamApi());
  Future<void> tap(WidgetTester tester, Finder target) async {
    if (target.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        target,
        120,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConnectionsPage(api: api, store: Store()..saved = me),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (api.invite) expect(find.text('有 1 条团队邀请待确认'), findsOneWidget);
    await tap(tester, find.text('我的团队'));
  }

  testWidgets(
    'owner creates team, invites partner and sees acceptance on refresh',
    (tester) async {
      await open(tester);
      await tap(tester, find.text('创建团队'));
      await tap(tester, find.text('确认创建'));
      expect(find.text('请填写团队名称'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '涟漪');
      api.offline = true;
      await tap(tester, find.text('确认创建'));
      expect(find.text('暂时离线'), findsOneWidget);
      expect(find.text('涟漪'), findsOneWidget);
      api.offline = false;
      await tap(tester, find.text('确认创建'));
      expect(api.name, '涟漪');
      await tap(tester, find.text('成员'));
      await tap(tester, find.text('邀请'));
      expect(find.text('等待确认'), findsOneWidget);
      api.invite = false;
      api.joined = true;
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
      expect(find.text('团队成员 · 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'join by consent, assign two members and sync completion on small screen',
    (tester) async {
      api.name = '涟漪';
      api.invite = true;
      await open(tester);
      expect(find.text('共同任务'), findsNothing);
      await tap(tester, find.text('加入团队'));
      await tap(tester, find.text('新建共同任务'));
      await tester.enterText(find.byType(TextFormField).first, '准备答辩');
      await tap(tester, find.text('小李'));
      await tap(tester, find.text('保存任务'));
      expect(api.requests.last['assignees'], ['a', 'b']);
      expect(find.text('已完成 0 / 2 人'), findsOneWidget);
      await tap(tester, find.widgetWithText(ChoiceChip, '已完成'));
      expect(find.text('已完成 1 / 2 人'), findsOneWidget);
      api.task!['progress']['b'] = 'done';
      await tap(tester, find.byTooltip('刷新团队'));
      expect(find.text('团队已完成 1 / 1 项'), findsOneWidget);
      await tap(tester, find.text('成员'));
      expect(find.text('退出团队'), findsOneWidget);
      expect(find.text('解散团队'), findsNothing);
      api.lost = true;
      await tap(tester, find.byTooltip('刷新团队'));
      expect(find.text('共同任务'), findsNothing);
      expect(find.text('我的团队'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
