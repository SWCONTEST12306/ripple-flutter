import 'package:material_ui/material_ui.dart';

import 'energy_comparison.dart';
import 'itinerary.dart';
import 'itinerary_graph.dart';

class ScenarioPage extends StatefulWidget {
  const ScenarioPage({
    super.key,
    required this.graph,
    required this.day,
    required this.initial,
    required this.minutes,
  });
  final ItineraryGraph graph;
  final DateTime day;
  final String initial;
  final int minutes;
  @override
  State<ScenarioPage> createState() => _ScenarioPageState();
}

class _ScenarioPageState extends State<ScenarioPage> {
  final _scroll = ScrollController();
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  late final sources = <String, DelaySource>{
    widget.initial: DelaySource(widget.minutes, percent: 50),
  };
  double peopleWeight = .6, placeWeight = .4;

  Future<void> _add() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('选择另一项行程'),
        children: [
          for (final task in widget.graph.ordered)
            if (!sources.containsKey(task.id))
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, task.id),
                child: Text('${clockTime(task.start)}　${task.title}'),
              ),
        ],
      ),
    );
    if (mounted && choice != null) {
      setState(() => sources[choice] = const DelaySource(20, percent: 50));
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  String _percent(double risk) {
    if (risk > 0 && risk < .001) return '<0.1%';
    if (risk > .999 && risk < 1 - 1e-10) return '>99.9%';
    return '${(risk * 100).toStringAsFixed(1)}%';
  }

  @override
  Widget build(BuildContext context) {
    final graph = widget.graph;
    final report = RippleScenarios.evaluate(
      graph.ordered,
      sources,
      baseline: graph.analysis,
      peopleWeight: peopleWeight,
      placeWeight: placeWeight,
    );
    final type = Theme.of(context).textTheme;
    final starts = {
      for (final entry in sources.entries)
        if (entry.value.minutes > 0)
          entry.key: graph.byId[entry.key]!.start + entry.value.minutes,
    };
    final canPlan =
        starts.isNotEmpty &&
        starts.entries.every(
          (e) =>
              graph.byId[e.key]!.timing == Timing.flexible &&
              e.value < minutesPerDay,
        );
    return Scaffold(
      appBar: AppBar(title: const Text('多项延误与概率试算')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
              children: [
                Text(
                  '发生冲突的概率　${_percent(report.conflictProbability)}',
                  style: type.titleLarge,
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(value: report.conflictProbability),
                const SizedBox(height: 8),
                Text(
                  '按你设定的独立概率计算 ${report.scenarioCount} 种情况。统计新增或加重的重叠、错过预约或固定时间、跨日风险。',
                ),
                const SizedBox(height: 14),
                for (final entry in sources.entries)
                  _source(graph.byId[entry.key]!, entry.value),
                if (sources.length < graph.ordered.length &&
                    sources.length < RippleScenarios.maxSources)
                  OutlinedButton.icon(
                    onPressed: _add,
                    icon: const Icon(Icons.add),
                    label: const Text('添加延误'),
                  ),
                const SizedBox(height: 18),
                Text('行程推迟概率', style: type.titleMedium),
                const Text('平均延误包含没有推迟的情况。'),
                for (final step in report.allActive.trace)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(step.task.title),
                    subtitle: Text(
                      '平均延误 ${report.risks[step.task.id]!.expectedMinutes.toStringAsFixed(1)} 分钟 · 全部发生时最早 ${clockTime(step.after)}',
                    ),
                    trailing: Text(
                      _percent(report.risks[step.task.id]!.probability),
                      style: type.titleSmall,
                    ),
                  ),
                for (final collision in report.collisions.entries)
                  Text(
                    '「${graph.byId[collision.key.$1]!.title}」与「${graph.byId[collision.key.$2]!.title}」重叠加重或新增的概率 ${_percent(collision.value)}',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                const Divider(height: 28),
                Text('关联提醒', style: type.titleMedium),
                const Text('提醒分数由共同参与人、地点和空档消耗比例加权计算，只用于排序。'),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('调整提醒权重'),
                  children: [
                    _slider(
                      '共同参与人',
                      peopleWeight * 100,
                      0,
                      100,
                      10,
                      (v) => setState(() => peopleWeight = v / 100),
                    ),
                    _slider(
                      '同一地点',
                      placeWeight * 100,
                      0,
                      100,
                      10,
                      (v) => setState(() => placeWeight = v / 100),
                    ),
                  ],
                ),
                if (report.context.isEmpty) const Text('没有需要额外核对的关联行程。'),
                for (final link in report.context)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${link.from.title} → ${link.to.title}'),
                    subtitle: Text(
                      [
                        if (link.people.isNotEmpty)
                          '共同参与人 ${link.people.join('、')}',
                        if (link.samePlace) '同一地点 ${link.from.location}',
                      ].join(' · '),
                    ),
                    trailing: Text('${(link.score * 100).round()} 分'),
                  ),
                const SizedBox(height: 18),
                if (canPlan) ...[
                  const Text('按全部延误同时发生对比方案，确认前保留原日程。'),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, starts),
                    child: const Text('按全部延误重规划'),
                  ),
                ] else
                  const Text('仅当延误涉及当天可调整的行程时，才能进入重规划。'),
                EnergyImpact(
                  day: widget.day,
                  tasks: graph.ordered,
                  starts: starts,
                  allActive: true,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _source(ItineraryTask task, DelaySource source) => Card.filled(
    key: ValueKey('source-${task.id}'),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${clockTime(task.start)}　${task.title}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (sources.length > 1)
                IconButton(
                  tooltip: '移除${task.title}',
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => sources.remove(task.id)),
                ),
            ],
          ),
          _slider(
            '延误分钟',
            source.minutes.toDouble(),
            0,
            180,
            36,
            (v) => setState(
              () => sources[task.id] = DelaySource(
                v.round(),
                percent: source.percent,
              ),
            ),
          ),
          _slider(
            '发生概率',
            source.percent.toDouble(),
            5,
            100,
            19,
            (v) => setState(
              () => sources[task.id] = DelaySource(
                source.minutes,
                percent: v.round(),
              ),
            ),
            suffix: '%',
          ),
        ],
      ),
    ),
  );

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    int divisions,
    ValueChanged<double> onChanged, {
    String suffix = '',
  }) => Row(
    children: [
      Text(label),
      Expanded(
        child: Slider(
          min: min,
          max: max,
          divisions: divisions,
          value: value,
          onChanged: onChanged,
        ),
      ),
      Text('${value.round()}$suffix'),
    ],
  );
}
