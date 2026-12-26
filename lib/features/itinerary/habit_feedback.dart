import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'habit_store.dart';
import 'itinerary.dart';
import 'plan_controller.dart';

/// Optional, quiet check-in at the bottom of a day's schedule. It never opens
/// a dialog or reminds the user; the same day can be changed or withdrawn.
class DayTightnessCard extends ConsumerWidget {
  const DayTightnessCard({super.key, required this.day});

  final DateTime day;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final snapshot = ref.watch(habitMemoryProvider);
    final memory = snapshot.asData?.value;
    final selected = memory?.tightnessOn(day);
    final today = planDay(DateTime.now());

    Future<void> record(DayTightness? value) async {
      try {
        await ref.read(habitMemoryProvider.notifier).setTightness(day, value);
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('松紧反馈未保存，请重试。')));
        }
      }
    }

    return Card.filled(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    day == today ? '今天的安排感觉如何？' : '这一天的安排感觉如何？',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (selected != null && memory?.enabled == true)
                  TextButton(
                    onPressed: snapshot.isLoading ? null : () => record(null),
                    child: const Text('撤回'),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            if (snapshot.hasError)
              TextButton(
                onPressed: () => ref.invalidate(habitMemoryProvider),
                child: const Text('反馈读取失败，点击重试'),
              )
            else if (memory == null)
              const LinearProgressIndicator()
            else if (!memory.enabled)
              Text('安排习惯已关闭，不会记录这一天的反馈。', style: theme.textTheme.bodySmall)
            else ...[
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final option in DayTightness.values)
                    ChoiceChip(
                      label: Text(option.label),
                      selected: selected == option,
                      onSelected: snapshot.isLoading
                          ? null
                          : (_) => record(selected == option ? null : option),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '可跳过。只代表这一天的松紧感受，用来让之后的推荐更合适。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
