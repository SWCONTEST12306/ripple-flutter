import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'energy_plot.dart';
import 'energy_store.dart';
import 'itinerary.dart';

class EnergyImpact extends ConsumerWidget {
  const EnergyImpact({
    super.key,
    required this.day,
    required this.tasks,
    required this.starts,
    this.durations = const {},
    this.allActive = false,
  });
  final DateTime day;
  final List<ItineraryTask> tasks;
  final Map<String, int> starts, durations;
  final bool allActive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(
        allActive ? '全部延误发生时的精力变化' : '精力影响',
        style: Theme.of(context).textTheme.titleSmall,
      ),
      children: [
        Consumer(builder: (context, ref, _) => _content(context, ref)),
      ],
    );
  }

  Widget _content(BuildContext context, WidgetRef ref) {
    final input = ref.watch(energyInputProvider(day));
    if (input == null) return const LinearProgressIndicator();
    final change = input.projection(
      tasks,
      const Planner().analyze(tasks),
      starts,
      durations: durations,
    );
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '新增 ${change.added.length} 项精力风险 · 按最早可开始时间试算',
            style: theme.textTheme.bodySmall,
          ),
          if (input.fallback) const Text('作息或反馈未能读取，缺失部分采用默认值。'),
          EnergyComparison(change: change, from: input.from, preview: true),
        ],
      ),
    );
  }
}

class EnergyComparison extends StatefulWidget {
  const EnergyComparison({
    super.key,
    required this.change,
    required this.from,
    this.preview = false,
  });
  final EnergyChange change;
  final int from;
  final bool preview;
  @override
  State<EnergyComparison> createState() => _EnergyComparisonState();
}

class _EnergyComparisonState extends State<EnergyComparison> {
  EnergyAxis? axis;
  EnergyChange get change => widget.change;
  bool get preview => widget.preview;
  int get from => widget.from;

  @override
  Widget build(BuildContext context) {
    final a = change.before, b = change.after;
    final colors = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodySmall;
    final differences = change.changed;
    final added = change.added;
    final risks = b.curve.risks;
    final pause = risks.isEmpty
        ? null
        : b.breakBefore(risks.first.task.start, from: from);
    // Include already scheduled portions of today's activities in the plot.
    // Risk and focus metrics still use the remaining time only.
    final start =
        change.tasks.fold<int>(from, (m, t) => t.start < m ? t.start : m) ~/
        60 *
        60;
    final label = preview ? '试算' : '方案';
    const minLabel = '任务最低精力';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '专注不足 ${a.shortMinutes} → ${b.shortMinutes} 分钟　风险 ${a.curve.risks.length} → ${risks.length} 项',
              style: style?.copyWith(
                color: b.shortMinutes > a.shortMinutes
                    ? colors.error
                    : colors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            PopupMenuButton<int>(
              tooltip: '切换对比维度',
              itemBuilder: (_) => [
                const PopupMenuItem(value: 0, child: Text('综合曲线')),
                for (final item in EnergyAxis.values)
                  PopupMenuItem(
                    value: item.index + 1,
                    child: Text('${item.label}曲线'),
                  ),
              ],
              onSelected: (index) => setState(
                () => axis = index == 0 ? null : EnergyAxis.values[index - 1],
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.waves_rounded, size: 18, color: colors.primary),
                    const SizedBox(width: 6),
                    Text(
                      '${axis?.label ?? "综合"}曲线',
                      style: style?.copyWith(color: colors.primary),
                    ),
                    const Icon(Icons.arrow_drop_down),
                  ],
                ),
              ),
            ),
          ],
        ),
        Semantics(
          label: '$minLabel从 ${a.minimum ?? "无"} 到 ${b.minimum ?? "无"}',
          child: EnergyPlot(
            original: a.curve,
            forecast: b.curve,
            start: start,
            axis: axis,
          ),
        ),
        Text(
          '虚线 原安排　实线 $label　柱形 任务负荷',
          style: style,
          textAlign: TextAlign.center,
        ),
        if (change.crossesDay)
          Text(
            '仅统计当日部分，跨日任务需另行核对。',
            style: style?.copyWith(color: colors.error),
          ),
        if (pause != null)
          Text(
            '可在 ${clockTime(pause)} 休息 15 分钟，再做「${risks.first.task.title}」。',
            style: style,
          ),
        if (preview && differences.isEmpty)
          Text('后续任务的最低精力没有变化。', style: style),
        if (preview)
          for (final task in differences) _detail(task, style, colors, added)
        else
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            dense: true,
            title: Text('查看精力明细', style: style),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '$minLabel　${a.minimum ?? "—"} → ${b.minimum ?? "—"}',
                style: style,
              ),
              Text('连续高负荷最长　${a.longest} → ${b.longest} 分钟', style: style),
              if (a.gap != b.gap)
                Text(
                  '加权专注缺口　${(a.gap / 60).toStringAsFixed(1)} → ${(b.gap / 60).toStringAsFixed(1)} 分·小时',
                  style: style,
                ),
              for (final task in change.tasks)
                if (b.low.containsKey(task.id) || a.low.containsKey(task.id))
                  _detail(task, style, colors, added),
              const SizedBox(height: 6),
              Text(
                '曲线从 ${clockTime(start)} 开始，风险从 ${clockTime(from)} 起统计。专注不足时长按任务分别累计，缺口按优先级加权，越低越好。',
                style: style,
              ),
            ],
          ),
      ],
    );
  }

  Widget _detail(
    ItineraryTask t,
    TextStyle? style,
    ColorScheme colors,
    Set<String> added,
  ) {
    final before = change.before.low[t.id], after = change.after.low[t.id];
    final alert = after != null && after < t.energy.requiredEnergy;
    final tag = added.contains(t.id)
        ? '新增风险 · '
        : alert
        ? '精力偏低 · '
        : '';
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Text(
        '$tag${t.title}　${t.energy.axesLabel}最低 ${before ?? "—"} → ${after ?? "—"}，需要 ${t.energy.requiredEnergy}',
        style: style?.copyWith(
          color: alert ? colors.error : colors.onSurfaceVariant,
        ),
      ),
    );
  }
}
