import 'package:material_ui/material_ui.dart';

import 'connection_api.dart';

String memberLabel(Json member, List<Json> members, String me) {
  final name = member['name'];
  final duplicate = members.any(
    (m) => m['id'] != member['id'] && m['name'] == name,
  );
  return '$name${duplicate ? ' · ${member['user']}' : ''}${member['id'] == me ? '（我）' : ''}';
}

/// Keep the draft on screen until the server accepts it.
class TeamEditor extends StatefulWidget {
  const TeamEditor({
    super.key,
    required this.me,
    required this.api,
    this.team,
    this.task,
  });
  final Identity me;
  final ConnectionApi api;
  final Json? team, task;
  @override
  State<TeamEditor> createState() => _TeamEditorState();
}

class _TeamEditorState extends State<TeamEditor> {
  late String _title = widget.task?['title'] ?? '';
  late String _note = widget.task?['note'] ?? '';
  late String? _due = widget.task?['due'];
  late final Set<String> _selected = widget.task == null
      ? {if (widget.team != null) widget.team!['me'] as String}
      : (widget.task!['progress'] as Json).keys.toSet();
  bool _saving = false;
  String? _error;

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _due == null ? DateTime.now() : DateTime.parse(_due!),
      firstDate: DateTime(1),
      lastDate: DateTime(9999, 12, 31),
      helpText: '截止日期',
      cancelText: '取消',
      confirmText: '确定',
    );
    if (mounted && date != null) {
      setState(() => _due = date.toIso8601String().split('T').first);
    }
  }

  Future<void> _save() async {
    final team = widget.team;
    final task = widget.task;
    if (_title.trim().isEmpty || (team != null && _selected.isEmpty)) {
      setState(
        () => _error = _title.trim().isEmpty
            ? (team == null ? '请填写团队名称' : '请填写任务名称')
            : '请至少选择一位负责人',
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await widget.api.call(
        widget.me,
        'teams',
        team == null
            ? {'op': 'create', 'name': _title.trim()}
            : {
                'op': task == null ? 'task_create' : 'task_edit',
                'team': team['id'],
                if (task != null) ...{
                  'task': task['id'],
                  'version': task['version'],
                },
                'title': _title.trim(),
                'note': _note.trim(),
                'due': _due,
                'assignees': _selected.toList(),
              },
      );
      if (mounted) Navigator.pop(context, result['detail']);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e is ConnectionFailure ? e.message : '保存失败，请稍后重试。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final team = widget.team;
    final members = team == null
        ? <Json>[]
        : (team['members'] as List)
              .cast<Json>()
              .where((m) => m['invited'] == 0)
              .toList();
    final creating = team == null;
    final label = creating ? '创建团队' : (widget.task == null ? '新建共同任务' : '编辑任务');
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(title: Text(label)),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 580),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
                children: [
                  TextFormField(
                    initialValue: _title,
                    autofocus: true,
                    enabled: !_saving,
                    maxLength: creating ? 32 : 64,
                    decoration: InputDecoration(
                      labelText: creating ? '团队名称' : '任务名称',
                    ),
                    onChanged: (v) => _title = v,
                  ),
                  if (team != null) ...[
                    TextFormField(
                      initialValue: _note,
                      enabled: !_saving,
                      minLines: 2,
                      maxLines: 5,
                      maxLength: 300,
                      decoration: const InputDecoration(labelText: '任务说明（选填）'),
                      onChanged: (v) => _note = v,
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.event_outlined),
                      title: Text(_due ?? '设置截止日期（选填）'),
                      onTap: _saving ? null : _pickDate,
                      trailing: _due == null
                          ? null
                          : IconButton(
                              tooltip: '清除日期',
                              onPressed: _saving
                                  ? null
                                  : () => setState(() => _due = null),
                              icon: const Icon(Icons.close),
                            ),
                    ),
                    const Divider(),
                    Text(
                      '负责人 · 可多选',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    for (final m in members)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(memberLabel(m, members, team['me'])),
                        value: _selected.contains(m['id']),
                        onChanged: _saving
                            ? null
                            : (v) => setState(() {
                                if (v == true) {
                                  _selected.add(m['id']);
                                } else {
                                  _selected.remove(m['id']);
                                }
                              }),
                      ),
                    const Text('全体成员可查看任务和进度。每位负责人分别更新自己的进度。'),
                    if (widget.task != null)
                      const Text('移除负责人会清除该成员在这项任务中的进度。'),
                    if (widget.task != null &&
                        (widget.task!['progress'] as Json).length > 1)
                      const Text(
                        '更换负责人会清除团队约定。修改截止日期会结束未完成的协商，已确认的时间保留，可另行发起改期。',
                      ),
                  ] else
                    const Text('创建后你将成为队长，可以邀请已连接的伙伴加入。'),
                  const SizedBox(height: 18),
                  if (_error != null)
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  FilledButton(
                    onPressed: _saving ? null : _save,
                    child: Text(
                      _saving
                          ? '正在保存…'
                          : creating
                          ? '确认创建'
                          : '保存任务',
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
