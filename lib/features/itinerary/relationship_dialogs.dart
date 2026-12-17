import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'itinerary.dart';
import 'itinerary_graph.dart';
import 'scenario_page.dart';

class DependencyDialog extends StatefulWidget {
  const DependencyDialog({
    super.key,
    required this.graph,
    required this.task,
    required this.save,
  });
  final ItineraryGraph graph;
  final ItineraryTask task;
  final Future<void> Function(Set<String>, int) save;

  @override
  State<DependencyDialog> createState() => _DependencyDialogState();
}

class _DependencyDialogState extends State<DependencyDialog> {
  late final _parents = {...widget.task.after};
  late final _blocked = widget.graph.reachable(widget.task.id);
  late String _minutes = widget.task.transfer.toString();
  bool _saving = false;
  String? _error;
  int? get _transfer => _parents.isEmpty ? 0 : int.tryParse(_minutes);

  Future<void> _save() async {
    if (_saving || _transfer == null || _transfer! >= minutesPerDay) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.save({..._parents}, _transfer!);
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = error is FormatException ? error.message : '保存失败，请稍后再试。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final graph = widget.graph;
    final valid = _transfer != null && _transfer! < minutesPerDay;
    final ready =
        _parents.fold<int>(0, (time, id) {
          final end =
              graph.analysis.earliestStarts[id]! + graph.byId[id]!.duration;
          return end > time ? end : time;
        }) +
        (_transfer ?? 0);
    final slack = task.start - ready;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: const Text('设置前置行程'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${clockTime(task.start)}  ${task.title}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            const Text('勾选必须先完成的行程。取消勾选可解除关系。'),
            for (final other in graph.ordered)
              if (other.id != task.id)
                CheckboxListTile(
                  key: ValueKey('parent-${other.id}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _parents.contains(other.id),
                  title: Text('${clockTime(other.start)}  ${other.title}'),
                  subtitle: _blocked.contains(other.id)
                      ? const Text('已是后续行程，不能形成循环')
                      : switch (graph.sharedContext(task, other)) {
                          final text? => Text(text),
                          null => null,
                        },
                  onChanged: _blocked.contains(other.id) || _saving
                      ? null
                      : (value) => setState(() {
                          if (value == true) {
                            _parents.add(other.id);
                          } else {
                            _parents.remove(other.id);
                          }
                        }),
                ),
            if (_parents.isNotEmpty) ...[
              const SizedBox(height: 12),
              TextFormField(
                enabled: !_saving,
                initialValue: _minutes,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(4),
                ],
                decoration: InputDecoration(
                  labelText: '转场时间',
                  suffixText: '分钟',
                  errorText: valid ? null : '请输入 0–1439 分钟',
                ),
                onChanged: (text) => setState(() => _minutes = text),
              ),
              if (valid)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    '最早 ${clockTime(ready)} 就绪，${slack < 0 ? '比原定晚 ${-slack} 分钟' : '还剩 $slack 分钟'}',
                    style: TextStyle(
                      color: slack < 0
                          ? Theme.of(context).colorScheme.error
                          : null,
                    ),
                  ),
                ),
            ],
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: !valid || _saving ? null : _save,
            child: const Text('保存关系'),
          ),
        ],
      ),
    );
  }
}

class DelayPreview extends StatefulWidget {
  const DelayPreview({super.key, required this.graph, required this.task});
  final ItineraryGraph graph;
  final ItineraryTask task;
  @override
  State<DelayPreview> createState() => _DelayPreviewState();
}

class _DelayPreviewState extends State<DelayPreview> {
  int _delay = 40;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = widget.graph.delay(widget.task.id, _delay);
    final changed = preview.changes
        .skip(1)
        .where((row) => row.after > row.before)
        .length;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('延误试算', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text('假设「${widget.task.title}」比原定晚 $_delay 分钟开始。试算不会修改日程。'),
            Slider(
              min: 0,
              max: 180,
              divisions: 36,
              value: _delay.toDouble(),
              label: '$_delay 分钟',
              onChanged: (v) => setState(() => _delay = v.round()),
            ),
            Text('$changed 项后续行程推迟', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              preview.changes.first.marginLabel,
              style: TextStyle(
                color: preview.changes.first.slack < 0
                    ? theme.colorScheme.error
                    : theme.colorScheme.primary,
              ),
            ),
            for (final row in preview.trace)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  row.after > row.before
                      ? Icons.schedule
                      : Icons.check_circle_outline,
                  color: row.after > row.before
                      ? theme.colorScheme.error
                      : theme.colorScheme.primary,
                ),
                title: Text(row.task.title),
                subtitle: Text(
                  [
                    if (row.before != row.task.start)
                      '原定 ${clockTime(row.task.start)}',
                    if (row.after == row.before)
                      '最早 ${clockTime(row.before)}，不变'
                    else
                      '${clockTime(row.before)} → ${clockTime(row.after)}，推迟 ${row.after - row.before} 分钟',
                    if (row.absorbedMinutes > 0)
                      '本段吸收 ${row.absorbedMinutes} 分钟延误',
                    if (row.cause != null &&
                        row.task.timing == Timing.flexible &&
                        row.limit != null)
                      row.marginLabel,
                    if (row.task.timing != Timing.flexible &&
                        row.after > row.task.start)
                      '可能错过${row.task.timing.label}',
                    if (row.after >= minutesPerDay ||
                        row.after + row.task.duration > minutesPerDay)
                      '将跨到次日',
                  ].join(' · '),
                ),
              ),
            for (final issue in preview.overlaps)
              Text(
                issue.overlapLabel,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            const SizedBox(height: 12),
            if (widget.task.timing == Timing.flexible &&
                _delay > 0 &&
                widget.task.start + _delay < minutesPerDay)
              FilledButton.icon(
                onPressed: () => Navigator.pop(context, {
                  widget.task.id: widget.task.start + _delay,
                }),
                icon: const Icon(Icons.alt_route),
                label: const Text('对比重规划方案'),
              ),
            OutlinedButton.icon(
              icon: const Icon(Icons.hub_outlined),
              label: const Text('多项延误与概率试算'),
              onPressed: () async {
                final starts = await Navigator.of(context)
                    .push<Map<String, int>>(
                      MaterialPageRoute(
                        builder: (_) => ScenarioPage(
                          graph: widget.graph,
                          initial: widget.task.id,
                          minutes: _delay,
                        ),
                      ),
                    );
                if (starts != null && context.mounted) {
                  Navigator.pop(context, starts);
                }
              },
            ),
            FilledButton.tonal(
              onPressed: () => Navigator.pop(context),
              child: const Text('返回图谱'),
            ),
          ],
        ),
      ),
    );
  }
}
