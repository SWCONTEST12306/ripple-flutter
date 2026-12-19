import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'itinerary.dart';

typedef PlanMove = ({ItineraryTask before, ItineraryTask after});

List<PlanMove> planMoves(List<ItineraryTask> tasks, ReplanOption option) {
  final original = {for (final t in tasks) t.id: t};
  return [
    for (final next in option.tasks)
      if (original[next.id] case final old?)
        if (old.start != next.start ||
            old.duration != next.duration ||
            old.location != next.location ||
            old.transfer != next.transfer ||
            old.after.length != next.after.length ||
            !old.after.every(next.after.contains))
          (before: old, after: next),
  ]..sort((a, b) => a.after.start.compareTo(b.after.start));
}

enum EntryChoice { together, alone }

// Generated text is display-only. Reject missing or reordered times, durations,
// task names and the key decision in the exhibition example.
bool validPlanSentence(String draft, String text) {
  if (text.isEmpty ||
      text.length > 84 ||
      RegExp(r'[\r\n]|[。！？].+').hasMatch(text)) {
    return false;
  }
  final facts = RegExp(r'「[^」]+」|\d+(?::\d\d)?');
  String key(String s) => facts.allMatches(s).map((m) => m[0]).join('|');
  if (key(draft) != key(text)) return false;
  if (draft.startsWith('等朋友') &&
      (!text.contains('一起') || text.contains('不等'))) {
    return false;
  }
  if (draft.contains('先入场') &&
      (!text.contains('先') || !text.contains('出口') || text.contains('一起入场'))) {
    return false;
  }
  return true;
}

EntryChoice? entryChoice(ReplanOption option) {
  final entry = option.tasks
      .where((t) => t.id == Planner.demoExhibition && t.title == '展馆入场')
      .firstOrNull;
  final friend = option.tasks
      .where((t) => t.id == Planner.demoMeeting && t.title == '与朋友集合')
      .firstOrNull;
  if (friend == null || entry == null) return null;
  if (entry.after.contains(friend.id) && entry.start == Planner.laterEntry) {
    return EntryChoice.together;
  }
  if (friend.after.contains(entry.id) && entry.start == Planner.originalEntry) {
    return EntryChoice.alone;
  }
  return null;
}

String planSentence(List<ItineraryTask> tasks, ReplanOption option) {
  final choice = entryChoice(option);
  if (choice != null) {
    final entry = option.tasks.firstWhere(
      (t) => t.id == Planner.demoExhibition,
    );
    final friend = option.tasks.firstWhere((t) => t.id == Planner.demoMeeting);
    return choice == EntryChoice.together
        ? '等朋友一起，${clockTime(entry.start)} 入场，看 ${entry.duration} 分钟。'
        : '${clockTime(entry.start)} 先入场，${clockTime(friend.start)} 在出口和朋友会合。';
  }
  final moves = planMoves(tasks, option);
  if (moves.isEmpty) return '保持原安排。';
  String describe(PlanMove m) {
    final t = m.after;
    final name = t.title.characters.take(12).toString();
    final title = '「$name${name == t.title ? "" : "…"}」';
    if (m.before.duration != t.duration) {
      return '$title改为 ${clockTime(t.start)} 到 ${clockTime(t.end)}';
    }
    if (m.before.start != t.start) return '$title改到 ${clockTime(t.start)}';
    if (m.before.location != t.location) return '更换$title的地点';
    return '调整$title的先后顺序';
  }

  if (moves.length == 1) return '${describe(moves.single)}。';
  if (moves.length == 2) {
    return '${describe(moves.first)}，${describe(moves.last)}。';
  }
  return '${describe(moves.first)}，另有 ${moves.length - 1} 项调整。';
}

/// The same task stays on the same line while its time and duration change.
class PlanPreview extends StatefulWidget {
  const PlanPreview({
    super.key,
    required this.tasks,
    required this.option,
    required this.index,
    this.compact = false,
  });
  final bool compact;
  final List<ItineraryTask> tasks;
  final ReplanOption option;
  final int index;

  @override
  State<PlanPreview> createState() => _PlanPreviewState();
}

class _PlanPreviewState extends State<PlanPreview> {
  Timer? _timer;
  bool _after = true, _paused = false, _reduceMotion = false;
  static const _period = Duration(milliseconds: 2700);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _restart();
  }

  @override
  void didUpdateWidget(PlanPreview old) {
    super.didUpdateWidget(old);
    if (old.option != widget.option) {
      _after = true;
      _restart();
    }
  }

  void _restart() {
    _timer?.cancel();
    if (!_paused && !_reduceMotion && TickerMode.valuesOf(context).enabled) {
      _timer = Timer.periodic(_period, (_) => setState(() => _after = !_after));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final moves = planMoves(widget.tasks, widget.option);
    final changed = moves.map((m) => m.before.id).toSet();
    final rows = moves.take(widget.compact ? 2 : 4).toList();
    final others = widget.tasks.where((t) => !changed.contains(t.id));
    // Include a nearby unchanged event for context in small plans.
    if (widget.tasks.length <= 4 && !widget.compact) {
      rows.addAll(others.map((t) => (before: t, after: t)));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    rows.sort((a, b) => a.before.start.compareTo(b.before.start));
    final all = rows.expand((m) => [m.before, m.after]);
    final start = all.map((t) => t.start).reduce(math.min) ~/ 30 * 30;
    final end = math.max(
      start + 30,
      ((all.map((t) => t.end).reduce(math.max) + 29) ~/ 30) * 30,
    );
    final duration = Duration(milliseconds: _reduceMotion ? 0 : 650);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 2, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '方案 ${widget.index + 1}',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _after = !_after;
                      _paused = true;
                    });
                    _restart();
                  },
                  child: Text(_after ? '调整后' : '调整前'),
                ),
                if (!_reduceMotion)
                  IconButton(
                    tooltip: _paused ? '继续演示' : '暂停演示',
                    onPressed: () {
                      setState(() => _paused = !_paused);
                      _restart();
                    },
                    icon: Icon(
                      _paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                      size: 20,
                    ),
                  ),
              ],
            ),
            for (final row in rows)
              Builder(
                builder: (context) {
                  final t = _after ? row.after : row.before;
                  final isChange = changed.contains(t.id);
                  final color = !isChange
                      ? colors.outline
                      : _after
                      ? colors.primary
                      : colors.tertiary;
                  final time = t.duration == 0
                      ? clockTime(t.start)
                      : '${clockTime(t.start)} – ${clockTime(t.end)}';
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 9),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                            const SizedBox(width: 4),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth:
                                    MediaQuery.sizeOf(context).width * .49,
                              ),
                              child: Text(
                                time,
                                textAlign: TextAlign.end,
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: isChange
                                      ? color
                                      : colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          height: 10,
                          child: LayoutBuilder(
                            builder: (context, box) {
                              final unit = (box.maxWidth - 10) / (end - start);
                              return Stack(
                                alignment: Alignment.centerLeft,
                                children: [
                                  Container(
                                    height: 3,
                                    color: colors.outlineVariant.withValues(
                                      alpha: .55,
                                    ),
                                  ),
                                  if (isChange)
                                    Positioned(
                                      left: (row.before.start - start) * unit,
                                      child: Container(
                                        height: 10,
                                        width: row.before.duration * unit + 10,
                                        decoration: BoxDecoration(
                                          border: Border.all(
                                            color: colors.outline,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                      ),
                                    ),
                                  AnimatedPositioned(
                                    duration: duration,
                                    curve: Curves.easeInOutCubic,
                                    left: (t.start - start) * unit,
                                    width: t.duration * unit + 10,
                                    child: AnimatedContainer(
                                      duration: duration,
                                      height: 10,
                                      decoration: BoxDecoration(
                                        color: color,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(clockTime(start), style: muted),
                if (moves.length > rows.length)
                  Text('另有 ${moves.length - rows.length} 项', style: muted),
                Text(end == 1440 ? '24:00' : clockTime(end), style: muted),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
