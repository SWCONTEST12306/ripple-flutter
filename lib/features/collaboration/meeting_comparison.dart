import 'package:material_ui/material_ui.dart';

import '../itinerary/itinerary.dart';
import 'connection_api.dart';
import 'meeting_advisor.dart';
import 'meeting_slots.dart';

class PersonalImpact extends StatelessWidget {
  const PersonalImpact({super.key, required this.plan, required this.day});
  final SlotPlan plan;
  final MeetingDay day;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('我的适合度 ${plan.score} 分', style: text.titleSmall),
        Text(plan.reasons.join(' · '), style: text.bodySmall),
        if (plan.starts.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '需调整 ${plan.starts.length} 项 · 共移动 ${plan.minutes} 分钟',
            style: text.titleSmall,
          ),
          for (final t in day.today.tasks)
            if (plan.starts.containsKey(t.id)) ...[
              Text(t.title),
              Text(
                '${clockTime(t.start)}–${clockTime(t.end)} → ${clockTime(plan.starts[t.id]!)}–${clockTime(plan.starts[t.id]! + t.duration)}',
                style: text.bodySmall,
              ),
            ],
        ],
      ],
    );
  }
}

class MeetingComparison extends StatelessWidget {
  const MeetingComparison({
    super.key,
    required this.ranking,
    required this.myScores,
    required this.duration,
    required this.votes,
    required this.me,
    required this.choose,
    required this.available,
    required this.showDate,
  });
  final List<Json> ranking, myScores;
  final int duration;
  final Json votes;
  final String me;
  final ValueChanged<int> choose;
  final bool Function(int) available;
  final bool showDate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final metrics = {for (final r in myScores) r['slot']: r};
    final primary = ranking.take(3).toList();
    final other = <Json>[];
    for (final row in ranking.skip(3)) {
      // Keep existing choices visible even if a better time overtakes them.
      if (votes.containsValue(row['slot'])) {
        primary.add(row);
      } else {
        other.add(row);
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '团队方案对比 · ${ranking.length} 个时段',
          style: theme.textTheme.titleMedium,
        ),
        const Text('兼顾平均分和最低分，减少同一成员反复调整。所有人选中同一时段后锁定。'),
        for (final (index, row) in primary.indexed)
          _card(theme, row, metrics[row['slot']]!, index == 0),
        if (other.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text('再看 ${other.length} 个时段'),
            children: [
              for (final row in other)
                _card(theme, row, metrics[row['slot']]!, false),
            ],
          ),
      ],
    );
  }

  Widget _card(ThemeData theme, Json row, Json personal, bool top) {
    final int slot = row['slot'];
    final picked = votes[me] == slot;
    final count = votes.values.where((v) => v == slot).length;
    final canTry = available(slot) || personal['minutes'] > 0;
    return Card.outlined(
      margin: const EdgeInsets.only(top: 12),
      color: top ? theme.colorScheme.secondaryContainer : null,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${top ? '推荐 · ' : ''}团队 ${row['score']} 分',
              style: theme.textTheme.labelLarge,
            ),
            Text(
              slotLabel(slot, duration, date: showDate),
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            Text(
              '平均精力 ${row['energy']} 分 · ${row['people'] == 0 ? '无人需要调整' : '${row['people']} 人调整，共 ${row['minutes']} 分钟'}',
            ),
            if (row['fairness'] > 0) Text('考虑近期重复调整，已扣 ${row['fairness']} 分'),
            const Divider(),
            Text(
              '我提交的评分 ${personal['score']} 分 · ${personal['minutes'] == 0 ? '无需调整' : '移动 ${personal['minutes']} 分钟'}',
            ),
            Text('$count 人已选${picked ? ' · 我已选择' : ''}'),
            if (!canTry) const Text('本机出现新冲突，请修改空档。'),
            FilledButton.tonal(
              onPressed: canTry ? () => choose(slot) : null,
              child: Text(picked ? '查看我的选择' : '查看影响并选择'),
            ),
          ],
        ),
      ),
    );
  }
}
