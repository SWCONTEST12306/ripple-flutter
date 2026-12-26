import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'itinerary.dart';
import 'micro_review.dart';
import 'plan_controller.dart';

class MicroPlanPreview extends ConsumerStatefulWidget {
  const MicroPlanPreview({super.key, required this.request});
  final MicroRequest request;
  @override
  ConsumerState<MicroPlanPreview> createState() => _MicroPlanPreviewState();
}

class _MicroPlanPreviewState extends ConsumerState<MicroPlanPreview> {
  late MicroRequest request = widget.request;
  DateTime get day => request.day;
  ItineraryTask get task => request.original;
  DateTime get next => adjacentDay(day, 1);

  @override
  Widget build(BuildContext context) {
    final review = ref.watch(microReviewProvider(request));
    return Scaffold(
      appBar: AppBar(title: const Text('微步安排预览')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: review.when(
              loading: () => const CircularProgressIndicator(),
              error: (_, _) => TextButton(
                onPressed: () {
                  for (final d in [adjacentDay(day, -1), day, next]) {
                    ref.invalidate(itineraryProvider(d));
                  }
                },
                child: const Text('无法读取日程，点此重试'),
              ),
              data: (value) => _preview(context, value),
            ),
          ),
        ),
      ),
    );
  }

  Widget _preview(BuildContext context, MicroReview review) {
    final now = DateTime.now();
    final input = review.energy;
    final result = review.result;
    final scheduled = result.scheduled;
    final pending = result.pending;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final lowCount = scheduled
        .where((i) => result.scores[i]! < result.steps[i].energy.requiredEnergy)
        .length;
    final past = day.isBefore(planDay(now)) && !review.canSpill;
    final flexible = task.timing == Timing.flexible;
    final spilled = scheduled.where((i) => result.steps[i].tomorrow).length;
    final minutes = scheduled.fold(
      0,
      (sum, i) => sum + result.steps[i].remaining,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            children: [
              Text(task.title, style: theme.textTheme.titleLarge),
              const SizedBox(height: 6),
              Text(
                '${day.month} 月 ${day.day} 日 · ${flexible ? '当天可用空档' : '仅限原行程时段'}',
              ),
              if (!past)
                Text(
                  '按 ${clockTime(input.profile.wake)} 起床、${clockTime(input.profile.sleep)} 入睡的作息，避开${input.profile.nap == null ? '' : '午休、'}转场和其他安排。',
                  style: theme.textTheme.bodySmall,
                ),
              for (final entry in review.preferredSlots.entries)
                if (!past &&
                    scheduled.any(
                      (i) => result.steps[i].energy.kind == entry.key,
                    ))
                  Text(
                    '已参考偏好 · ${entry.key.label}类微步优先在${entry.value.label}开始，空档与精力也会影响安排。',
                    style: theme.textTheme.bodySmall,
                  ),
              if (review.canSpill)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('当天排不下时续到次日'),
                  subtitle: Text('检查 ${next.month} 月 ${next.day} 日的空档和精力'),
                  value: request.allowNext,
                  onChanged: (value) => setState(
                    () => request = (
                      day: day,
                      original: task,
                      steps: request.steps,
                      allowNext: value,
                    ),
                  ),
                )
              else if (flexible && !past)
                const Text('当天有后续行程依赖此任务，微步需在它之前完成。'),
              const SizedBox(height: 12),
              Card.filled(
                margin: EdgeInsets.zero,
                color: colors.secondaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        past
                            ? '这一天已经过去'
                            : scheduled.isEmpty
                            ? '没有可用的连续时段'
                            : '可安排 ${scheduled.length} 步 · $minutes 分钟',
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: colors.onSecondaryContainer,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        past
                            ? '请在今天或之后的日程中安排微步。'
                            : scheduled.isEmpty
                            ? '试试缩短步骤或调整行程时间。'
                            : '原行程时间不变。${spilled == 0 ? '' : '其中 $spilled 步续到次日。'}${pending.isEmpty ? '' : '另有 ${pending.length} 步待安排。'}${lowCount == 0 ? '' : '有 $lowCount 步的预计精力低于需求。'}',
                        style: TextStyle(color: colors.onSecondaryContainer),
                      ),
                    ],
                  ),
                ),
              ),
              if (review.fallback)
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: Text('部分精力数据读取失败，已用默认值补充。'),
                ),
              if (scheduled.isNotEmpty) ...[
                const SizedBox(height: 22),
                Text('按时间执行', style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  '精力分数取整个时段内的最低预测值，已计入微步消耗。',
                  style: theme.textTheme.bodySmall,
                ),
                for (final date in [day, next])
                  if (scheduled.any(
                    (i) => result.steps[i].tomorrow == (date == next),
                  )) ...[
                    const SizedBox(height: 14),
                    Text(
                      '${date.month} 月 ${date.day} 日',
                      style: theme.textTheme.titleSmall,
                    ),
                    for (final i in scheduled)
                      if (result.steps[i].tomorrow == (date == next))
                        _slot(context, result, i),
                  ],
              ],
              if (pending.isNotEmpty && !past) ...[
                const SizedBox(height: 18),
                Text('待安排', style: theme.textTheme.titleMedium),
                for (final i in pending)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.schedule_outlined),
                    title: Text('${i + 1}. ${result.steps[i].title}'),
                    subtitle: Text(result.reason(i)),
                  ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (scheduled.isNotEmpty &&
                  (request.steps.hasTimes || task.steps.hasTimes))
                const Padding(
                  padding: EdgeInsets.only(bottom: 6),
                  child: Text('确认后会保存当前进度，并替换未完成步骤的安排。'),
                ),
              FilledButton(
                onPressed: () =>
                    Navigator.pop(context, scheduled.isEmpty ? null : review),
                child: Text(scheduled.isEmpty ? '返回清单' : '确认并保存'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _slot(BuildContext context, MicroPlan plan, int i) {
    final step = plan.steps[i];
    final old = task.steps.elementAtOrNull(i);
    final score = plan.scores[i]!;
    final need = step.energy.requiredEnergy;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final low = score < need;
    final label = step.energy.resting
        ? '恢复'
        : '${step.energy.axesLabel} $score 分 · 需要 $need 分';
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${step.timeLabel}　${step.remaining} 分钟',
            style: theme.textTheme.labelLarge?.copyWith(color: colors.primary),
          ),
          const SizedBox(height: 4),
          Text('${i + 1}. ${step.title}', style: theme.textTheme.titleMedium),
          if (old != null &&
              old.title == step.title &&
              old.start != null &&
              old.timeLabel != step.timeLabel)
            Text('原安排 ${old.timeLabel}', style: theme.textTheme.bodySmall),
          if (step.spent > 0)
            Text(
              '已投入 ${step.spent} 分钟，本次只排剩余时间。',
              style: theme.textTheme.bodySmall,
            ),
          const SizedBox(height: 5),
          Row(
            children: [
              Icon(
                low ? Icons.warning_amber_rounded : Icons.bolt,
                size: 17,
                color: low ? colors.error : colors.primary,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  low ? '$label · 精力偏低' : label,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: low ? colors.error : colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
