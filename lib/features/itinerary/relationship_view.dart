import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'graph_canvas.dart';
import 'itinerary.dart';
import 'itinerary_graph.dart';
import 'plan_controller.dart';
import 'relationship_dialogs.dart';
import 'review_page.dart';

enum _Layer { flow, people, places, conflicts }

class RelationshipView extends ConsumerStatefulWidget {
  const RelationshipView({
    super.key,
    required this.day,
    required this.plan,
    required this.onEdit,
    required this.onReview,
    required this.onChanged,
    required this.onAdd,
    this.onEvents,
  });

  final DateTime day;
  final SavedPlan plan;
  final ValueChanged<ItineraryTask> onEdit;
  final ValueChanged<PlanAnalysis> onReview;
  final VoidCallback onChanged;
  final VoidCallback onAdd;
  final ValueChanged<ItineraryTask>? onEvents;

  @override
  ConsumerState<RelationshipView> createState() => _RelationshipViewState();
}

class _RelationshipViewState extends ConsumerState<RelationshipView> {
  late ItineraryGraph _graph = ItineraryGraph(widget.plan.tasks);
  _Layer _layer = _Layer.flow;
  bool _list = false;
  String? _selection;

  ItineraryTask get _selected =>
      _graph.byId[_selection] ??
      _graph.ordered.firstWhere(
        (task) => task.after.isNotEmpty,
        orElse: () => _graph.ordered.first,
      );

  @override
  void didUpdateWidget(RelationshipView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.plan != widget.plan) {
      _graph = ItineraryGraph(widget.plan.tasks);
      if (!_graph.byId.containsKey(_selection)) _selection = null;
    }
  }

  void _locate(String id) => setState(() {
    _selection = id;
    _list = false;
    _layer = _Layer.flow;
  });

  Future<void> _manage(ItineraryTask task) async {
    final plan = widget.plan;
    final provider = itineraryProvider(widget.day);
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => DependencyDialog(
        graph: _graph,
        task: task,
        save: (parents, transfer) => ref
            .read(provider.notifier)
            .updateDependencies(plan, task.id, parents, transfer),
      ),
    );
    if (mounted && saved == true) {
      _locate(task.id);
      widget.onChanged();
    }
  }

  Future<void> _preview(ItineraryTask task) async {
    final snapshot = widget.plan;
    final request = await showModalBottomSheet<DelayRequest>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => DelayPreview(graph: _graph, task: task, day: widget.day),
    );
    if (!mounted || request == null) return;
    final (:starts, :extended) = request;
    if (widget.plan != snapshot) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('行程已更新，请重新试算。')));
      return;
    }
    const planner = PlanController.planner;
    final now = DateTime.now();
    final from = widget.day == planDay(now)
        ? now.hour * 60 + now.minute
        : 0;
    final result = starts.length == 1 && extended == null
        ? planner.replanChange(
            snapshot.tasks,
            starts.keys.single,
            starts.values.single,
            from: from,
          )
        : (
            analysis: planner.analyze([
              for (final t in snapshot.tasks)
                if (extended != null && t.id == extended.id)
                  extended
                else if (starts.containsKey(t.id))
                  t.reschedule(start: starts[t.id])
                else
                  t,
            ]),
            options: const <ReplanOption>[],
          );
    final day = widget.day;
    final applied = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ReviewPage(
          day: day,
          plan: snapshot,
          analysis: result.analysis,
          options: result.options,
          minimumStarts: starts,
          extended: extended,
          locked: {if (extended != null) extended.id},
        ),
      ),
    );
    if (mounted && applied == true) widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final flow = _layer == _Layer.flow;
    final issues = _graph.analysis.conflicts;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('行程关系', style: theme.textTheme.titleLarge),
                  ),
                  if (flow)
                    IconButton(
                      tooltip: _list ? '查看图谱' : '查看列表',
                      onPressed: () => setState(() => _list = !_list),
                      icon: Icon(
                        _list
                            ? Icons.account_tree_outlined
                            : Icons.format_list_bulleted,
                      ),
                    ),
                  IconButton(
                    tooltip: '添加行程',
                    icon: const Icon(Icons.add),
                    onPressed: widget.onAdd,
                  ),
                ],
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  spacing: 6,
                  children: [
                    for (final item in _Layer.values)
                      ChoiceChip(
                        showCheckmark: false,
                        label: Text(switch (item) {
                          _Layer.flow => '前置 ${_graph.edges.length}',
                          _Layer.people => '人物 ${_graph.people.length}',
                          _Layer.places => '地点 ${_graph.places.length}',
                          _Layer.conflicts => '冲突 ${issues.length}',
                        }),
                        selected: _layer == item,
                        onSelected: (_) => setState(() => _layer = item),
                        labelStyle:
                            item == _Layer.conflicts && issues.isNotEmpty
                            ? TextStyle(color: theme.colorScheme.error)
                            : null,
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: switch (_layer) {
                  _Layer.flow => _list ? _allTasks() : _flow(),
                  _Layer.people => _groups(_graph.people, true),
                  _Layer.places => _groups(_graph.places, false),
                  _Layer.conflicts => _issues(),
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _flow() {
    final task = _selected;
    final theme = Theme.of(context);
    final earliest = _graph.analysis.earliestStarts[task.id]!;
    final slack = _graph.analysis.slack(task.id);
    final hint = [
      if (task.timing == Timing.flexible &&
          _graph.analysis.limits[task.id] != null)
        slack < 0 ? '已超时 ${-slack} 分钟' : '依赖余量 $slack 分钟',
      if (task.transfer > 0 && task.after.isNotEmpty) '转场 ${task.transfer} 分钟',
      if (earliest > task.start) '最早 ${clockTime(earliest)}',
      if (task.location.isNotEmpty) task.location,
      if (task.people.isNotEmpty) task.people.join('、'),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxHeight < 380;
        final footer = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${clockTime(task.start)}  ${task.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                if (widget.onEvents case final showEvents?)
                  IconButton(
                    tooltip: '查看关联事件',
                    icon: const Icon(Icons.history_outlined, size: 21),
                    onPressed: () => showEvents(task),
                  ),
                IconButton(
                  tooltip: '编辑行程',
                  icon: const Icon(Icons.edit_outlined, size: 20),
                  onPressed: () => widget.onEdit(task),
                ),
              ],
            ),
            Text(
              _graph.describe(task),
              style: theme.textTheme.bodyMedium,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            if (hint.isNotEmpty)
              Text(
                hint.join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall!.copyWith(
                  color: earliest > task.start
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.start,
              children: [
                if (_graph.ordered.length > 1)
                  FilledButton.tonalIcon(
                    onPressed: () => _manage(task),
                    icon: const Icon(Icons.account_tree_outlined, size: 17),
                    label: const Text('设置前置'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => _preview(task),
                  icon: const Icon(Icons.more_time, size: 18),
                  label: const Text('延误试算'),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
        );
        final canvas = GraphCanvas(
          graph: _graph,
          selected: task.id,
          onSelect: _locate,
        );
        if (compact || MediaQuery.textScalerOf(context).scale(16) > 20) {
          return SingleChildScrollView(
            child: Column(
              children: [
                SizedBox(height: 310, child: canvas),
                footer,
              ],
            ),
          );
        }
        return Column(
          children: [
            Expanded(child: canvas),
            footer,
          ],
        );
      },
    );
  }

  Widget _row(ItineraryTask task, {String? details}) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 6),
    leading: Text(
      clockTime(task.start),
      style: Theme.of(context).textTheme.titleSmall,
    ),
    title: Text(task.title),
    subtitle: details == null ? null : Text(details),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => _locate(task.id),
  );

  Widget _allTasks() => ListView(
    key: const ValueKey('all-tasks'),
    children: [
      for (final task in _graph.ordered)
        _row(
          task,
          details: [
            _graph.describe(task),
            if (task.transfer > 0 && task.after.isNotEmpty)
              '转场 ${task.transfer} 分钟',
            for (final issue in _graph.analysis.conflicts)
              if (issue.task.id == task.id) issue.summary,
          ].join('\n'),
        ),
    ],
  );

  Widget _groups(Map<String, List<ItineraryTask>> groups, bool people) {
    if (groups.isEmpty) {
      return _empty(
        people ? '还没有参与人' : '还没有地点',
        people ? '编辑行程，填写参与人后即可按人查看。' : '编辑行程，填写地点后即可按地点查看。',
      );
    }
    final entries = groups.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.length.compareTo(a.value.length);
        return byCount != 0
            ? byCount
            : a.value.first.start.compareTo(b.value.first.start);
      });
    final theme = Theme.of(context);
    return ListView(
      key: ValueKey(_layer),
      padding: const EdgeInsets.only(bottom: 20),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            people ? '同一人参与的行程，按时间排列。' : '同一地点的行程，按时间排列。',
            style: theme.textTheme.bodySmall,
          ),
        ),
        for (final group in entries) ...[
          Row(
            children: [
              CircleAvatar(
                radius: 17,
                backgroundColor: theme.colorScheme.secondaryContainer,
                child: Icon(
                  people ? Icons.person_outline : Icons.place_outlined,
                  size: 20,
                  color: theme.colorScheme.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(group.key, style: theme.textTheme.titleMedium),
              ),
              Text(
                '${group.value.length} 项',
                style: theme.textTheme.labelMedium,
              ),
            ],
          ),
          Container(
            margin: const EdgeInsets.only(left: 16, bottom: 16, top: 2),
            padding: const EdgeInsets.only(left: 18),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: theme.colorScheme.outlineVariant,
                  width: 2,
                ),
              ),
            ),
            child: Column(
              children: [
                for (final task in group.value)
                  _row(
                    task,
                    details: people
                        ? (task.location.isEmpty ? null : task.location)
                        : (task.people.isEmpty ? null : task.people.join('、')),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _issues() {
    if (_graph.analysis.conflicts.isEmpty) {
      return _empty('当前没有时间冲突', '可以在前置图中选中行程，试算延误带来的变化。');
    }
    return ListView(
      key: const ValueKey('issues'),
      children: [
        for (final issue in _graph.analysis.conflicts)
          _row(issue.task, details: issue.summary),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () => widget.onReview(_graph.analysis),
          child: const Text('查看冲突方案'),
        ),
      ],
    );
  }

  Widget _empty(String title, String body) => Center(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(body, textAlign: TextAlign.center),
          TextButton(
            onPressed: () => setState(() {
              _layer = _Layer.flow;
              _list = true;
            }),
            child: const Text('查看全部行程'),
          ),
        ],
      ),
    ),
  );
}
