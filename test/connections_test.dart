import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ripple_app/features/collaboration/connection_api.dart';
import 'package:ripple_app/features/collaboration/connections_page.dart';

final server = ServerAddress.parse('https://test.invalid#${'a' * 64}');
final me = Identity(server, '1234567890abcdef', '小明', 'private');
const code = 'ABC2345678';

class Store implements IdentityStore {
  Identity? saved;
  @override
  Future<Identity?> read() async => saved;
  @override
  Future<void> save(Identity id) async {
    saved = id;
  }

  @override
  Future<void> clear() async {
    saved = null;
  }
}

class Api implements ConnectionApi {
  final calls = <String>[];
  String? status;
  int ttl = 0;
  bool offline = false;
  @override
  Future<Identity> register(ServerAddress address, String name) async {
    expect(address.address, server.address);
    expect(name, me.name);
    calls.add('register');
    return me;
  }

  @override
  Future<Json> call(
    Identity identity,
    String action, [
    Json body = const {},
  ]) async {
    calls.add(action);
    expect(identity.token, 'private');
    if (offline) throw const ConnectionFailure('暂时离线');
    switch (action) {
      case 'request':
        expect(body, {'code': code});
        status = 'outgoing';
      case 'invite':
        ttl = 600;
        return {'code': code, 'ttl': ttl};
      case 'revoke':
        ttl = 0;
      case 'accept':
        expect(body['id'], 'request-id');
        status = 'connected';
      case 'remove':
        expect(body['id'], 'request-id');
        status = null;
    }
    return {
      'id': me.id,
      'name': me.name,
      'ttl': ttl,
      'links': <Json>[
        if (status != null)
          {
            'status': status,
            'name': '小李',
            'peer': 'acbd001122334455',
            'id': 'request-id',
          },
      ],
    };
  }
}

void main() {
  late Store store;
  late Api api;
  setUp(() {
    store = Store();
    api = Api();
  });
  Future<void> open(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConnectionsPage(store: store, api: api),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    if (finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        finder,
        160,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  test('HTTPS only, full pins, no credentials, path or query', () {
    expect(ServerAddress.parse(server.address).address, server.address);
    for (final url in [
      'http://host',
      'https://user@host',
      'https://host?key=x',
      'https://host/sub',
      'https://host#abc',
      'https://host:99999',
    ]) {
      expect(() => ServerAddress.parse(url), throwsA(isA<ConnectionFailure>()));
    }
  });
  testWidgets('full invitation is prefilled and requires separate consent', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byType(TextField).first, me.name);
    await tester.enterText(
      find.byType(TextField).last,
      '${server.address}\n$code',
    );
    await tap(tester, find.text('创建协同身份'));
    expect(store.saved?.id, me.id);
    expect(api.calls, ['register']);
    expect(find.text(code), findsOneWidget);
    await tap(tester, find.text('发送申请'));
    expect(api.status, 'outgoing');
    await tap(tester, find.text('撤回'));
    await tap(tester, find.text('取消'));
    expect(api.status, 'outgoing');
    await tap(tester, find.text('撤回'));
    await tap(tester, find.widgetWithText(FilledButton, '撤回'));
    expect(api.status, isNull);
    expect(tester.takeException(), isNull);
  });
  testWidgets('restore, accept, refresh and unlink from small screen', (
    tester,
  ) async {
    store.saved = me;
    api.status = 'incoming';
    await open(tester);
    expect(api.calls, ['state']);
    await tap(tester, find.text('同意连接'));
    expect(api.status, 'connected');
    await tap(tester, find.text('解除连接'));
    await tap(tester, find.widgetWithText(FilledButton, '解除连接'));
    expect(api.status, isNull);
    await tester.pump(const Duration(seconds: 8));
    await tester.pumpAndSettle();
    expect(api.calls.last, 'state');
    expect(find.text('private'), findsNothing);
  });
  testWidgets('issue and revoke, reject other server before transmission', (
    tester,
  ) async {
    store.saved = me;
    await open(tester);
    await tap(tester, find.text('生成邀请码'));
    expect(find.text('复制完整邀请'), findsOneWidget);
    await tap(tester, find.text('撤销邀请码'));
    expect(api.ttl, 0);
    await tester.enterText(
      find.byType(TextField).first,
      'https://other.invalid\n$code',
    );
    await tap(tester, find.text('发送申请'));
    expect(api.calls, isNot(contains('request')));
    expect(find.textContaining('不同的协同服务'), findsWidgets);
  });
  testWidgets('temporary failure retains identity and refresh recovers', (
    tester,
  ) async {
    store.saved = me;
    api.offline = true;
    await open(tester);
    expect(find.text('暂时离线'), findsOneWidget);
    api.offline = false;
    await tap(tester, find.byTooltip('刷新连接'));
    expect(find.text('暂时离线'), findsNothing);
    expect(store.saved, same(me));
  });
}
