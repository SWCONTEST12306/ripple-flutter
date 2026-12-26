import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'connection_api.dart';
import 'meeting_page.dart';
import 'meeting_slots.dart';
import 'team_editor.dart';

const _statuses = {'todo': '未开始', 'doing': '进行中', 'done': '已完成'};

class TeamsPage extends StatefulWidget {
  const TeamsPage({
    super.key,
    required this.me,
    required this.api,
    this.initialTeam,
  });
  final Identity me;
  final ConnectionApi api;
  final Json? initialTeam;

  @override
  State<TeamsPage> createState() => _TeamsPageState();
}

class _TeamsPageState extends State<TeamsPage> {
  late Json? _team = widget.initialTeam;
  List<Json>? _teams;
  late final Timer _poll;
  late final AppLifecycleListener _life;
  bool _foreground = true, _busy = false, _refreshing = false, _mine = false;
  String? _error;
  int _revision = 0;

  bool get _visible => mounted && ModalRoute.of(context)?.isCurrent == true;
  bool get _owner => _team?['owner'] == widget.me.id;
  List<Json> get _members => (_team!['members'] as List).cast<Json>();

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(
      onPause: () => _foreground = false,
      onResume: () {
        _foreground = true;
        _syncIfVisible();
      },
    );
    _poll = Timer.periodic(const Duration(seconds: 8), (_) => _syncIfVisible());
    if (_team == null) _refresh();
  }

  void _syncIfVisible() {
    if (_foreground && ModalRoute.of(context)?.isCurrent == true) _refresh();
  }

  @override
  void dispose() {
    _life.dispose();
    _poll.cancel();
    super.dispose();
  }

  void _notice(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void _failure(Object e) {
    final message = e is ConnectionFailure ? e.message : '操作失败，请检查协同服务。';
    if (e is ConnectionFailure &&
        (e.invalidSession || e.code == 'team_access') &&
        _team != null) {
      _notice(message);
      Navigator.pop(context);
    } else {
      setState(() => _error = message);
    }
  }

  Future<void> _refresh() async {
    if (_busy || _refreshing) return;
    _refreshing = true;
    final revision = _revision;
    try {
      final data = await widget.api.call(
        widget.me,
        'teams',
        _team == null ? {'op': 'list'} : {'op': 'detail', 'team': _team!['id']},
      );
      if (!_visible || revision != _revision) return;
      setState(() {
        _error = null;
        if (_team == null) {
          _teams = (data['teams'] as List).cast<Json>();
        } else {
          _team = data['detail'];
        }
      });
    } catch (e) {
      if (_visible && revision == _revision) _failure(e);
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _open(Json team) async {
    _revision++;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            TeamsPage(me: widget.me, api: widget.api, initialTeam: team),
      ),
    );
    if (mounted) await _refresh();
  }

  Future<void> _edit([Json? task]) async {
    _revision++;
    final result = await Navigator.push<Json>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            TeamEditor(me: widget.me, api: widget.api, team: _team, task: task),
      ),
    );
    if (!mounted) return;
    if (result == null) {
      await _refresh();
    } else if (_team == null) {
      await _open(result);
    } else {
      setState(() {
        _team = result;
        _error = null;
        _mine = false;
      });
    }
  }

  Future<void> _act(String op, [Json fields = const {}]) async {
    if (_busy) return;
    _revision++;
    setState(() => _busy = true);
    try {
      final data = await widget.api.call(widget.me, 'teams', {
        'op': op,
        if (_team != null) 'team': _team!['id'],
        ...fields,
      });
      if (!_visible) return;
      if (_team == null && data['detail'] != null) {
        setState(() => _busy = false);
        await _open(data['detail']);
      } else if (_team != null && data['teams'] != null) {
        if (mounted) Navigator.pop(context);
      } else {
        setState(() {
          _error = null;
          if (data['detail'] != null) {
            _team = data['detail'];
          } else {
            _teams = (data['teams'] as List).cast<Json>();
          }
        });
      }
    } catch (e) {
      if (!_visible) return;
      _failure(e);
      if (e is ConnectionFailure &&
          {'team_stale', 'team_partner', 'team_assignees'}.contains(e.code)) {
        _notice(e.message);
        setState(() => _busy = false);
        await _refresh();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirm(
    String label,
    String reason,
    String op, [
    Json fields = const {},
  ]) async {
    _revision++;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$label？'),
        content: Text(reason),
        scrollable: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(label),
          ),
        ],
      ),
    );
    if (mounted && ok == true) await _act(op, fields);
  }

  Widget _list(List<Widget> children) => RefreshIndicator(
    onRefresh: _refresh,
    child: ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
      children: children,
    ),
  );

  Widget _overview() {
    if (_teams == null) {
      return _error == null
          ? const Center(child: CircularProgressIndicator())
          : _list([]);
    }
    final pending = _teams!.where((t) => t['invited'] == 1);
    final joined = _teams!.where((t) => t['invited'] == 0);
    return _list([
      FilledButton.icon(
        onPressed: () => _edit(),
        icon: const Icon(Icons.add),
        label: const Text('创建团队'),
      ),
      if (pending.isNotEmpty) ...[
        _heading('团队邀请'),
        for (final t in pending)
          Card.outlined(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t['name'],
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text('队长 ${t['leader']} 邀请你加入\n编号 ${t['owner']}'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => _confirm(
                          '拒绝邀请',
                          '将移除「${t['name']}」的邀请。',
                          'decline',
                          {'member': t['member']},
                        ),
                        child: const Text('拒绝'),
                      ),
                      FilledButton(
                        onPressed: () =>
                            _act('accept', {'member': t['member']}),
                        child: const Text('加入团队'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
      _heading('已加入 · ${joined.length}'),
      if (joined.isEmpty) const Text('创建一个团队，或等伙伴邀请你加入。加入后可以一起分配任务、跟进进度。'),
      for (final t in joined)
        Card.outlined(
          child: ListTile(
            title: Text(t['name']),
            subtitle: Text(
              t['owner'] == widget.me.id ? '我是队长' : '队长 · ${t['leader']}',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _act('detail', {'team': t['id']}),
          ),
        ),
    ]);
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );

  Widget _people() {
    final team = _team!;
    final active = _members.where((m) => m['invited'] == 0);
    final pending = _members.where((m) => m['invited'] == 1);
    final partners = (team['partners'] as List?)?.cast<Json>() ?? [];
    return _list([
      _heading('团队成员 · ${active.length}'),
      for (final m in active)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(
            '${m['name']}${m['user'] == team['owner'] ? ' · 队长' : ''}${m['user'] == widget.me.id ? '（我）' : ''}',
          ),
          subtitle: Text('编号 ${m['user']}'),
          trailing: _owner && m['user'] != widget.me.id
              ? IconButton(
                  tooltip: '移除成员',
                  icon: const Icon(Icons.person_remove_outlined),
                  onPressed: () => _confirm(
                    '移除成员',
                    '移除 ${m['name']}（${m['user']}）及其任务分配和进度，保留团队任务。',
                    'remove',
                    {'member': m['id']},
                  ),
                )
              : null,
        ),
      if (_owner) ...[
        if (pending.isNotEmpty) _heading('等待确认'),
        for (final m in pending)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(m['name']),
            subtitle: Text('编号 ${m['user']}'),
            trailing: TextButton(
              onPressed: () => _act('revoke', {'member': m['id']}),
              child: const Text('撤销邀请'),
            ),
          ),
        _heading('邀请伙伴'),
        if (partners.isEmpty) const Text('暂无可邀请的伙伴。回到「协同」连接新伙伴后，就能在这里邀请。'),
        for (final p in partners)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(p['name']),
            subtitle: Text('编号 ${p['id']}'),
            trailing: FilledButton.tonal(
              onPressed: () => _act('invite', {'peer': p['id']}),
              child: const Text('邀请'),
            ),
          ),
      ],
      const Divider(height: 36),
      TextButton(
        style: TextButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.error,
        ),
        onPressed: () => _owner
            ? _confirm(
                '解散团队',
                '「${team['name']}」的全部任务、进度和团队邀请将永久删除。',
                'dissolve',
              )
            : _confirm(
                '退出团队',
                '将移除你在「${team['name']}」的任务分配和进度，团队保留你创建的任务。',
                'leave',
              ),
        child: Text(_owner ? '解散团队' : '退出团队'),
      ),
    ]);
  }

  bool _complete(Json t) {
    final progress = t['progress'] as Json;
    return progress.isNotEmpty && progress.values.every((s) => s == 'done');
  }

  Widget _board() {
    final team = _team!;
    final tasks = (team['tasks'] as List).cast<Json>();
    final done = tasks.where(_complete).length;
    final visible = tasks.where(
      (t) => !_mine || (t['progress'] as Json).containsKey(team['me']),
    );
    return _list([
      Card.filled(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '团队已完成 $done / ${tasks.length} 项',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: tasks.isEmpty ? 0 : done / tasks.length,
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => _edit(),
                icon: const Icon(Icons.add),
                label: const Text('新建共同任务'),
              ),
            ],
          ),
        ),
      ),
      if (tasks.isEmpty)
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            _owner
                ? '在「成员」里邀请已连接的伙伴。对方加入后，就能一起负责同一项任务。'
                : '还没有共同任务。创建一项任务，选出一起负责的成员。',
          ),
        ),
      if (tasks.isNotEmpty) ...[
        Align(
          alignment: Alignment.centerLeft,
          child: FilterChip(
            label: const Text('只看我负责的'),
            selected: _mine,
            onSelected: (v) => setState(() => _mine = v),
          ),
        ),
        if (visible.isEmpty) const Text('暂时没有分配给你的任务。'),
        for (final t in visible.where((t) => !_complete(t))) _task(t),
        for (final t in visible.where(_complete)) _task(t),
      ],
    ]);
  }

  Future<void> _meeting(Json task) async {
    _revision++;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => MeetingPage(
          me: widget.me,
          api: widget.api,
          team: _team!,
          task: task,
        ),
      ),
    );
    if (mounted) await _refresh();
  }

  Widget _task(Json t) {
    final team = _team!;
    final theme = Theme.of(context);
    final progress = t['progress'] as Json;
    final own = progress[team['me']];
    final done = progress.values.where((v) => v == 'done').length;
    final ref = {'task': t['id'], 'version': t['version']};
    final due = t['due'] as String?;
    final overdue =
        due != null &&
        !_complete(t) &&
        due.compareTo(DateTime.now().toIso8601String().split('T').first) < 0;
    final members = _members.where((m) => m['invited'] == 0).toList();
    return Card.outlined(
      key: ValueKey(t['id']),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(t['title'], style: theme.textTheme.titleMedium),
                ),
                if (_owner || team['me'] == t['creator'])
                  PopupMenuButton<String>(
                    tooltip: '管理任务',
                    onSelected: (v) {
                      if (v == 'edit') {
                        _edit(t);
                      } else {
                        _confirm(
                          '删除任务',
                          '「${t['title']}」和全部成员进度将永久删除。',
                          'task_delete',
                          ref,
                        );
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'edit', child: Text('编辑任务')),
                      PopupMenuItem(value: 'delete', child: Text('删除任务')),
                    ],
                  ),
              ],
            ),
            if (t['note'] != '') Text(t['note']),
            if (due != null)
              Text(
                '${overdue ? '已逾期' : '截止'} · $due',
                style: TextStyle(
                  color: overdue ? theme.colorScheme.error : null,
                ),
              ),
            const SizedBox(height: 8),
            Text(
              progress.isEmpty ? '待重新分配' : '已完成 $done / ${progress.length} 人',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
            for (final m in members)
              if (progress.containsKey(m['id']))
                Row(
                  children: [
                    Expanded(child: Text(memberLabel(m, members, team['me']))),
                    Text(_statuses[progress[m['id']]]!),
                  ],
                ),
            if (t['meeting']?['confirmed'] != null)
              Text(
                '约定时间 · ${slotLabel(t['meeting']['confirmed'], t['meeting']['duration'])}',
              ),
            if (own != null &&
                progress.length > 1 &&
                (t['meeting'] != null || !_complete(t)))
              OutlinedButton.icon(
                onPressed: () => _meeting(t),
                icon: const Icon(Icons.event_available_outlined),
                label: Text(
                  t['meeting'] == null
                      ? '协商时间'
                      : t['meeting']['changing'] == true
                      ? '参与改期'
                      : t['meeting']['confirmed'] == null
                      ? '参与时间协商'
                      : '查看约定时间',
                ),
              ),
            if (own != null) ...[
              const Divider(height: 22),
              const Text('我的进度'),
              Wrap(
                spacing: 6,
                children: [
                  for (final s in _statuses.entries)
                    ChoiceChip(
                      label: Text(s.value),
                      selected: own == s.key,
                      onSelected: (v) {
                        if (v) {
                          _act('progress', {
                            ...ref,
                            'previous': own,
                            'status': s.key,
                          });
                        }
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final detail = _team != null;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _team?['name'] ?? '我的团队',
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            IconButton(
              tooltip: '刷新团队',
              onPressed: _busy ? null : _refresh,
              icon: const Icon(Icons.refresh),
            ),
          ],
          bottom: detail
              ? const TabBar(
                  tabs: [
                    Tab(text: '共同任务'),
                    Tab(text: '成员'),
                  ],
                )
              : null,
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                children: [
                  if (_busy) const LinearProgressIndicator(),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  Expanded(
                    child: AbsorbPointer(
                      absorbing: _busy,
                      child: detail
                          ? TabBarView(children: [_board(), _people()])
                          : _overview(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
