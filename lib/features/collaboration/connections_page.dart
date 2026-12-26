import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'connection_api.dart';
import 'teams_page.dart';

class IdentityStore {
  const IdentityStore();
  static const channel = MethodChannel('ripple/connections');
  Future<Identity?> read() async {
    final raw = await channel.invokeMethod<String>('read');
    return raw == null ? null : Identity.read(jsonDecode(raw));
  }

  Future<void> save(Identity id) =>
      channel.invokeMethod<void>('save', jsonEncode(id));
  Future<void> clear() => channel.invokeMethod<void>('remove');
}

class ConnectionsPage extends StatefulWidget {
  const ConnectionsPage({
    super.key,
    this.api = const ConnectionApi(),
    this.store = const IdentityStore(),
  });
  final ConnectionApi api;
  final IdentityStore store;
  @override
  State<ConnectionsPage> createState() => _ConnectionsPageState();
}

class _ConnectionsPageState extends State<ConnectionsPage> {
  final _name = TextEditingController();
  final _address = TextEditingController();
  final _code = TextEditingController();
  final _scroll = ScrollController();
  Identity? _me;
  List<Json> _links = [];
  bool _loading = true,
      _busy = false,
      _refreshing = false,
      _invalid = false,
      _storageError = false;
  bool _foreground = true;
  String? _error, _invite;
  DateTime? _expires;
  int _revision = 0;
  int _teamInvites = 0;
  late final Timer _poll;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(
      onPause: () => _foreground = false,
      onResume: () {
        _foreground = true;
        _refresh();
      },
    );
    _poll = Timer.periodic(const Duration(seconds: 8), (_) {
      if (_foreground && ModalRoute.of(context)?.isCurrent == true) _refresh();
    });
    _load();
  }

  @override
  void dispose() {
    _poll.cancel();
    _life.dispose();
    _scroll.dispose();
    _name.dispose();
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      _me = await widget.store.read();
    } catch (_) {
      _storageError = true;
      _error = '本机身份读取失败，请重试或重置本机身份。';
    }
    if (mounted) {
      setState(() => _loading = false);
      await _refresh();
    }
  }

  void _snapshot(Json data) {
    if (data['id'] != _me?.id) {
      throw const ConnectionFailure('服务返回了其他身份，请核对服务地址。');
    }
    _teamInvites = data['team_invites'] ?? 0;
    _links = (data['links'] as List).cast<Json>().toList();
    final ttl = data['ttl'] as int;
    if (ttl <= 0) {
      _invite = null;
      _expires = null;
    } else {
      _expires = DateTime.now().add(Duration(seconds: ttl));
    }
    _error = null;
  }

  void _failure(Object e) {
    if (e is ConnectionFailure && e.invalidSession) _invalid = true;
    _error = e is ConnectionFailure ? e.message : '操作失败，请检查协同服务后重试。';
  }

  Future<void> _refresh() async {
    final me = _me;
    if (me == null || _busy || _refreshing || _invalid) return;
    final revision = _revision;
    _refreshing = true;
    try {
      final data = await widget.api.call(me, 'state');
      if (mounted && revision == _revision) setState(() => _snapshot(data));
    } catch (e) {
      if (mounted && revision == _revision) setState(() => _failure(e));
    } finally {
      _refreshing = false;
    }
  }

  void _notice(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_busy) return;
    _revision++;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await operation();
    } catch (e) {
      if (mounted) {
        _failure(e);
        _notice(_error!);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<String> _parts(String raw) => raw.trim().split(RegExp(r'\s+'));

  Future<void> _moveServer() => _run(() async {
    final old = _me!;
    final server = ServerAddress.parse(_address.text);
    if (old.server.pin.isEmpty || server.pin != old.server.pin) {
      throw const ConnectionFailure('只能更新同一局域网服务的地址，请核对证书指纹。');
    }
    final next = Identity(server, old.id, old.name, old.token);
    final store = widget.store;
    Json data;
    try {
      data = await widget.api.call(next, 'state');
    } on ConnectionFailure catch (e) {
      throw ConnectionFailure(e.message);
    }
    if (data['id'] != old.id) throw const ConnectionFailure('新地址与当前身份不匹配。');
    await store.save(next);
    if (!mounted) return;
    _me = next;
    _address.clear();
    _snapshot(data);
    _notice('已更新服务地址，保留原身份和连接。');
  });

  Future<void> _register() => _run(() async {
    final name = _name.text.trim();
    if (name.isEmpty || name.runes.length > 24) {
      throw const ConnectionFailure('请填写 1–24 字的昵称。');
    }
    final parts = _parts(_address.text);
    final server = ServerAddress.parse(parts.first);
    final code = parts.length == 1 ? '' : _validateCode(parts.skip(1).join());
    final api = widget.api, store = widget.store;
    final me = await api.register(server, name);
    try {
      await store.save(me);
    } catch (_) {
      try {
        await api.call(me, 'delete');
      } catch (_) {}
      throw const ConnectionFailure('无法保存本机身份，请稍后重试。');
    }
    if (!mounted) return;
    _me = me;
    _code.text = code;
    _address.clear();
    _name.clear();
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (code.isNotEmpty) _notice('已填入邀请码，核对后点「发送申请」。');
  });

  String _validateCode(String input) {
    final code = input.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
    if (!RegExp(r'^[A-HJ-NP-Z2-9]{10}$').hasMatch(code)) {
      throw const ConnectionFailure('请填写 10 位邀请码。');
    }
    return code;
  }

  Future<void> _send() => _run(() async {
    final parts = _parts(_code.text);
    if (parts.first.startsWith('https://')) {
      if (ServerAddress.parse(parts.removeAt(0)).address !=
          _me!.server.address) {
        throw const ConnectionFailure('对方使用了不同的协同服务，请先核对地址。');
      }
    }
    final code = _validateCode(parts.join());
    final data = await widget.api.call(_me!, 'request', {'code': code});
    if (!mounted) return;
    _snapshot(data);
    _code.clear();
    FocusScope.of(context).unfocus();
    _notice('申请已发送，等待对方确认。');
  });

  Future<void> _issue() => _run(() async {
    final data = await widget.api.call(_me!, 'invite');
    if (!mounted) return;
    _invite = data['code'] as String;
    _expires = DateTime.now().add(Duration(seconds: data['ttl'] as int));
  });

  Future<void> _change(String action, [String? id]) => _run(() async {
    final data = await widget.api.call(_me!, action, {'id': ?id});
    if (mounted) _snapshot(data);
  });

  Future<bool> _confirm(String title, String body, String label) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(label),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _reset({required bool local}) async {
    final ok = await _confirm(
      local ? '重置本机身份？' : '删除协同身份？',
      local
          ? '此设备将失去原身份的访问权限。服务器仍保留原身份、连接和团队关系。个人日程保留。'
          : '这会从协同服务删除「${_me!.name}」及其连接、邀请和团队成员身份。已创建的团队需先解散。共同任务归团队保留。',
      local ? '仅重置本机' : '删除身份',
    );
    if (!ok || !mounted) return;
    await _run(() async {
      final store = widget.store;
      if (!local) await widget.api.call(_me!, 'delete');
      await store.clear();
      if (!mounted) return;
      _invalid = _storageError = false;
      _me = null;
      _links = [];
      _teamInvites = 0;
      _invite = null;
      _expires = null;
      _code.clear();
      _address.clear();
    });
  }

  Widget _setup(ThemeData theme) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 20),
      Align(
        alignment: Alignment.centerLeft,
        child: CircleAvatar(
          radius: 30,
          backgroundColor: theme.colorScheme.primaryContainer,
          child: Icon(
            Icons.people_alt_outlined,
            size: 32,
            color: theme.colorScheme.onPrimaryContainer,
          ),
        ),
      ),
      const SizedBox(height: 20),
      Text('连接你的伙伴', style: theme.textTheme.headlineSmall),
      const SizedBox(height: 10),
      const Text('使用同一协同服务，通过一次性邀请码连接伙伴。加入团队后，成员可见彼此的昵称、编号、共同任务和进度。'),
      const SizedBox(height: 24),
      TextField(
        controller: _name,
        enabled: !_busy,
        maxLength: 24,
        decoration: const InputDecoration(
          labelText: '我的昵称',
          prefixIcon: Icon(Icons.person_outline),
        ),
      ),
      const SizedBox(height: 6),
      TextField(
        controller: _address,
        enabled: !_busy,
        autocorrect: false,
        enableSuggestions: false,
        maxLines: 4,
        minLines: 2,
        decoration: const InputDecoration(
          labelText: '服务地址或完整邀请',
          hintText: 'https://…',
          alignLabelWithHint: true,
        ),
      ),
      const SizedBox(height: 10),
      Text(
        '只使用你信任的服务。身份绑定当前安装，清除应用数据或卸载会失去访问权限。',
        style: theme.textTheme.bodySmall,
      ),
      const SizedBox(height: 20),
      FilledButton(
        onPressed: _busy ? null : _register,
        child: const Text('创建协同身份'),
      ),
      const SizedBox(height: 14),
      const ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text('服务地址从哪里来？'),
        children: [
          Text(
            '收到邀请时，直接粘贴对方发来的完整邀请。首次搭建可在电脑运行 server/start-lan.cmd，将窗口中包含指纹的整行 HTTPS 地址复制到这里。两部手机和电脑需在同一局域网，使用时保持服务运行。',
          ),
        ],
      ),
    ],
  );

  Future<void> _copy(String text, String feedback) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) _notice(feedback);
  }

  Widget _inviteCard(ThemeData theme) {
    final active = _expires?.isAfter(DateTime.now()) == true;
    final code = active ? _invite : null;
    final colors = theme.colorScheme;
    return Card.filled(
      margin: EdgeInsets.zero,
      color: colors.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '邀请伙伴',
              style: theme.textTheme.titleLarge?.copyWith(
                color: colors.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 8),
            if (code != null) ...[
              SelectableText(
                '${code.substring(0, 5)} ${code.substring(5)}',
                style: theme.textTheme.headlineSmall?.copyWith(
                  letterSpacing: 2,
                  color: colors.onPrimaryContainer,
                ),
              ),
              Text(
                '${TimeOfDay.fromDateTime(_expires!).format(context)} 前有效 · 仅限一人使用',
                style: TextStyle(color: colors.onPrimaryContainer),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: () =>
                    _copy('${_me!.server.address}\n$code', '已复制服务地址和邀请码'),
                icon: const Icon(Icons.copy),
                label: const Text('复制完整邀请'),
              ),
            ] else ...[
              Text(
                active ? '已有有效邀请。重新生成会使旧码失效。' : '邀请码 10 分钟内有效。收到申请后，由你决定是否连接。',
                style: TextStyle(color: colors.onPrimaryContainer),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _issue,
                icon: const Icon(Icons.person_add_alt_1_outlined),
                label: Text(active ? '重新生成邀请码' : '生成邀请码'),
              ),
            ],
            if (active)
              TextButton(
                onPressed: _busy ? null : () => _change('revoke'),
                child: const Text('撤销邀请码'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _row(Json item) {
    final status = item['status'];
    final name = item['name'] as String;
    final label = switch (status) {
      'incoming' => '拒绝',
      'outgoing' => '撤回',
      _ => '解除连接',
    };
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(name, style: Theme.of(context).textTheme.titleMedium),
            Text(
              '编号 ${item['peer']}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          if (await _confirm(
                                '$label · $name？',
                                status == 'connected'
                                    ? '双方的伙伴连接和待确认的团队邀请会移除。已加入的团队仍会保留。'
                                    : '这条申请将从双方的列表移除。',
                                label,
                              ) &&
                              mounted) {
                            await _change('remove', item['id']);
                          }
                        },
                  child: Text(label),
                ),
                if (status == 'incoming')
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : () => _change('accept', item['id']),
                    child: const Text('同意连接'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _home(Identity me, ThemeData theme) {
    final groups = {
      'incoming': '收到的申请',
      'outgoing': '等待对方确认',
      'connected': '已连接的伙伴',
    };
    return [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const CircleAvatar(child: Icon(Icons.person_outline)),
        title: Text(me.name),
        subtitle: SelectableText('编号 ${me.id}'),
        trailing: IconButton(
          tooltip: '刷新连接',
          onPressed: _busy ? null : _refresh,
          icon: const Icon(Icons.refresh),
        ),
      ),
      Text('伙伴可见昵称和编号，个人日程、通知和记忆保留在本机。', style: theme.textTheme.bodySmall),
      if (!_invalid) ...[
        const SizedBox(height: 18),
        Card.filled(
          margin: EdgeInsets.zero,
          child: ListTile(
            leading: const Icon(Icons.groups_outlined),
            title: const Text('我的团队'),
            subtitle: Text(
              _teamInvites > 0 ? '有 $_teamInvites 条团队邀请待确认' : '邀请伙伴，分配共同任务',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _busy
                ? null
                : () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => TeamsPage(me: me, api: widget.api),
                      ),
                    );
                    if (mounted) await _refresh();
                  },
          ),
        ),
        const SizedBox(height: 12),
        _inviteCard(theme),
        const SizedBox(height: 22),
        Text('我收到了邀请', style: theme.textTheme.titleMedium),
        const SizedBox(height: 10),
        TextField(
          controller: _code,
          enabled: !_busy,
          autocorrect: false,
          maxLines: 2,
          minLines: 1,
          decoration: const InputDecoration(labelText: '邀请码或完整邀请'),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          onPressed: _busy ? null : _send,
          child: const Text('发送申请'),
        ),
        for (final g in groups.entries)
          if (g.key == 'connected' ||
              _links.any((i) => i['status'] == g.key)) ...[
            const SizedBox(height: 20),
            Text(g.value, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            for (final item in _links.where((i) => i['status'] == g.key))
              _row(item),
            if (g.key == 'connected' &&
                !_links.any((i) => i['status'] == 'connected'))
              const Text('还没有伙伴。分享邀请后，请核对对方编号再同意。'),
          ],
      ],
      const SizedBox(height: 18),
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('身份与服务'),
        subtitle: Text(me.server.origin),
        children: [
          if (!_invalid && me.server.pin.isNotEmpty) ...[
            TextField(
              controller: _address,
              enabled: !_busy,
              maxLines: 3,
              minLines: 1,
              decoration: const InputDecoration(labelText: '电脑 IP 变化时粘贴新地址'),
            ),
            TextButton(
              onPressed: _busy ? null : _moveServer,
              child: const Text('更新服务地址'),
            ),
          ],
          if (!_invalid)
            TextButton(
              onPressed: _busy ? null : () => _reset(local: false),
              child: const Text('删除协同身份'),
            ),
          if (_error != null || _invalid)
            TextButton(
              onPressed: _busy ? null : () => _reset(local: true),
              child: const Text('仅重置本机身份'),
            ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580),
        child: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
            children: [
              if (_busy) const LinearProgressIndicator(),
              if (_error != null)
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              if (_storageError) ...[
                FilledButton(
                  onPressed: () {
                    setState(() {
                      _storageError = false;
                      _loading = true;
                      _error = null;
                    });
                    _load();
                  },
                  child: const Text('重试'),
                ),
                TextButton(
                  onPressed: () => _reset(local: true),
                  child: const Text('重置本机身份'),
                ),
              ] else if (_me == null)
                _setup(theme)
              else
                ..._home(_me!, theme),
            ],
          ),
        ),
      ),
    );
  }
}
