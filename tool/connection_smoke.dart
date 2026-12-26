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
    Future<Json> teams(Identity who, String op, [Json fields = const {}]) =>
        api.call(who, 'teams', {'op': op, ...fields});
    final created = (await teams(a, 'create', {'name': '涟漪'}))['detail'];
    final team = {'team': created['id']};
    try {
      await teams(a, 'invite', {...team, 'peer': b.id});
      await fails(teams(b, 'detail', team), '团队');
      final invite = (await teams(b, 'list'))['teams'].single;
      final joined = (await teams(b, 'accept', {
        'member': invite['member'],
      }))['detail'];
      final task = (await teams(b, 'task_create', {
        ...team,
        'title': '准备答辩',
        'assignees': [created['me'], joined['me']],
      }))['detail']['tasks'].single;
      final when = {...team, 'task': task['id'], 'version': task['version']};
      final tomorrow = DateTime.now().toUtc().add(const Duration(days: 1));
      final start =
          DateTime.utc(
            tomorrow.year,
            tomorrow.month,
            tomorrow.day,
            10,
          ).millisecondsSinceEpoch ~/
          60000;
      final round = (await teams(a, 'start_meeting', {
        ...when,
        'begin': start,
        'until': start + 180,
        'offset': 0,
        'duration': 60,
      }))['meeting'];
      final meeting = {
        ...when,
        'meeting': round['id'],
        'revision': round['revision'],
      };
      await fails(teams(c, 'meeting', when), '团队');
      Json score(int slot, int fit, int minutes) => {
        'slot': slot,
        'score': fit,
        'energy': 72,
        'minutes': minutes,
      };
      await Future.wait([
        teams(a, 'availability', {
          ...meeting,
          'slots': [start, start + 30],
          'scores': [score(start, 80, 0), score(start + 30, 87, 0)],
        }),
        teams(b, 'availability', {
          ...meeting,
          'slots': [start + 30, start + 60],
          'scores': [score(start + 30, 74, 60), score(start + 60, 92, 0)],
        }),
      ]);
      final visible = (await teams(a, 'meeting', when))['meeting'];
      final best = visible['ranking'].single;
      check(
        best['slot'] == start + 30 &&
            best['minutes'] == 60 &&
            best['people'] == 1 &&
            best['score'] == 78 &&
            visible['my_scores'].every((s) => s['minutes'] == 0),
        'private team rating',
      );
      check(
        visible['options'].single == start + 30 && visible['mine'].length == 2,
        'intersection',
      );
      await Future.wait([
        for (final who in [a, b])
          teams(who, 'vote', {...meeting, 'slot': start + 30}),
      ]);
      final accepted = (await teams(b, 'meeting', when))['meeting'];
      check(
        accepted['confirmed'] == start + 30 &&
            accepted['my_minutes'] == 60 &&
            !accepted.containsKey('mine'),
        'unanimous time',
      );
      final change = (await teams(a, 'reschedule', {
        ...meeting,
        'revision': accepted['revision'],
        'begin': start,
        'until': start + 240,
        'offset': 0,
        'reason': 'delay',
        'delay': 60,
      }))['meeting'];
      final agenda = (await teams(b, 'agenda'))['agenda'].single;
      check(
        agenda['confirmed'] == start + 30 &&
            agenda['reason'] == 'delay' &&
            (await teams(c, 'agenda'))['agenda'].isEmpty,
        'reserved original and private notice',
      );
      final next = {...meeting, 'revision': change['revision']};
      await Future.wait([
        for (final who in [a, b])
          teams(who, 'availability', {
            ...next,
            'slots': [start + 90],
            'scores': [score(start + 90, 82, 0)],
          }),
      ]);
      await Future.wait([
        for (final who in [a, b])
          teams(who, 'vote', {...next, 'slot': start + 90}),
      ]);
      final finalSlot = (await teams(b, 'agenda'))['agenda'].single;
      check(
        finalSlot['confirmed'] == start + 90 &&
            finalSlot['history'].single == start + 30 &&
            finalSlot['reason'] == null,
        'move after unanimous confirmation',
      );
      final done = {
        ...team,
        'task': task['id'],
        'version': task['version'],
        'previous': 'todo',
        'status': 'done',
      };
      await fails(teams(c, 'progress', done), '团队');
      await Future.wait([
        teams(a, 'progress', done),
        teams(b, 'progress', done),
      ]);
      final Json progress = (await teams(
        a,
        'detail',
        team,
      ))['detail']['tasks'].single['progress'];
      check(
        progress.length == 2 && progress.values.every((s) => s == 'done'),
        'joint completion',
      );
    } finally {
      await teams(a, 'dissolve', team);
    }
    check((await teams(b, 'list'))['teams'].isEmpty, 'dissolved');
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
    'PASS · TLS, 3 identities, teams, private ratings, adjustment cost, availability, unanimous vote, reschedule, concurrent task completion, consent, one-use race, stale actions, unlink, delete',
  );
}
