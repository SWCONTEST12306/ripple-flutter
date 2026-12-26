// Run with the address printed by a disposable local server.
import 'dart:io';

import 'package:ripple_app/features/collaboration/connection_api.dart';

const api = ConnectionApi();
void check(bool value, String text) {
  if (!value) throw StateError(text);
}

Future<void> fails(Future<dynamic> request, String reason) async {
  try {
    await request;
  } on ConnectionFailure catch (e) {
    check(e.message.contains(reason), 'expected $reason, got $e');
    return;
  }
  throw StateError('expected rejection');
}

Future<void> main(List<String> args) async {
  final server = ServerAddress.parse(args.single);
  if (server.pin.isEmpty || !server.origin.startsWith('https://127.0.0.1:')) {
    throw ArgumentError('Use the loopback test service');
  }
  final wrong = ServerAddress.parse('${server.origin}#${'0' * 64}');
  await fails(api.register(wrong, 'bad'), '证书');
  final a = await api.register(server, '甲');
  final b = await api.register(server, '乙');
  final c = await api.register(server, '丙');
  try {
    final invalid = Identity(server, a.id, a.name, 'invalid');
    await fails(api.call(invalid, 'state'), '身份');
    Future<List> list(Identity user) async =>
        (await api.call(user, 'state'))['links'];
    Future<String> invite() async => (await api.call(a, 'invite'))['code'];
    Future<Json> send(Identity user, String code) =>
        api.call(user, 'request', {'code': code});
    final first = await invite();
    await fails(send(a, first), '自己');
    await api.call(a, 'revoke');
    await fails(send(b, first), '无效');
    final code = await invite();
    await send(b, code);
    await fails(send(c, code), '无效');
    final link = (await list(a)).single;
    check(
      link['status'] == 'incoming' &&
          link['peer'] == b.id &&
          link['name'] == '乙',
      'incoming',
    );
    check((await list(b)).single['status'] == 'outgoing', 'outgoing');
    final body = {'id': link['id']};
    await fails(api.call(b, 'accept', body), '变化');
    await fails(api.call(c, 'remove', body), '变化');
    await api.call(a, 'accept', body);
    for (final user in [a, b]) {
      check((await list(user)).single['status'] == 'connected', 'mutual');
    }
    await fails(send(b, await invite()), '已连接');
    await api.call(b, 'remove', body);
    check((await list(a)).isEmpty && (await list(b)).isEmpty, 'disconnected');
    final race = await invite();
    Future<bool> join(Identity user) async {
      try {
        await send(user, race);
        return true;
      } on ConnectionFailure {
        return false;
      }
    }

    final results = await Future.wait([join(b), join(c)]);
    check(results.where((v) => v).length == 1, 'single use');
    await fails(api.call(a, 'accept', body), '变化');
    await api.call(a, 'remove', {'id': (await list(a)).single['id']});
    check((await list(b)).isEmpty && (await list(c)).isEmpty, 'declined');
    await send(c, await invite());
    await api.call(c, 'remove', {'id': (await list(c)).single['id']});
    check((await list(a)).isEmpty, 'cancelled');
  } finally {
    for (final user in [a, b, c]) {
      await api.call(user, 'delete');
    }
  }
  await fails(api.call(a, 'state'), '身份');
  stdout.writeln(
    'PASS · TLS, 3 identities, consent, one-use race, stale actions, unlink, delete',
  );
}
