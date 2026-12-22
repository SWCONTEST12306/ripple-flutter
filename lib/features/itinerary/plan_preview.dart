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

/// Moving a task to the next day drops its links to the current day. Say so
/// before the user confirms.
List<String> nextDayNotices(List<ItineraryTask> tasks, ReplanOption option) {
  final names = {for (final task in tasks) task.id: task.title};
  return [
    for (final (:before, :after) in planMoves(tasks, option))
      if (after.start >= minutesPerDay &&
          before.after.isNotEmpty &&
          after.after.isEmpty)
        '「${before.title}」移到次日后，会解除与'
            '${before.after.map((id) => '「${names[id] ?? '前置行程'}」').join('、')}的前后关系'
            '${before.transfer > 0 ? '，并清除 ${before.transfer} 分钟转场时间' : ''}。',
  ];
}

/// A horizontal timeline keeps every task on one row while comparing before
/// and after. The morph only plays when switching from before to after.
class PlanPreview extends StatefulWidget {
  const PlanPreview({
    super.key,
    required this.tasks,
    required this.option,
    required this.index,
    this.compact = false,
    this.otherTasks = const [],
  });
  final bool compact;
  final List<ItineraryTask> tasks;
  final List<ItineraryTask> otherTasks;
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
    final changed = {for (final move in moves) move.before.id};
    final originals = {for (final task in widget.tasks) task.id: task};
    final afters = {for (final task in widget.option.tasks) task.id: task};
    final rows = <({String id, ItineraryTask before, ItineraryTask after, bool other})>[];
    for (final id in {...originals.keys, ...afters.keys}) {
      final after = afters[id] ?? originals[id]!;
      rows.add((id: id, before: originals[id] ?? after, after: after, other: false));
    }
    for (final task in widget.otherTasks) {
      rows.add((id: 'other-${task.id}', before: task, after: task, other: true));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    final all = [for (final row in rows) ...([row.before, row.after])];
    final start = all.map((task) => task.start).reduce(math.min) ~/ 30 * 30;
    final end = math.max(
      start + 30,
      ((all.map((task) => task.end).reduce(math.max) + 29) ~/ 30) * 30,
    );
    final duration = Duration(milliseconds: _after && !_reduceMotion ? 650 : 0);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final shownMoves = moves.take(widget.compact ? 2 : 4).toList();
    final hasGrey = rows.any((row) => !changed.contains(row.id));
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
            SizedBox(
              height: 26,
              child: LayoutBuilder(
                builder: (context, box) {
                  final axisWidth = math.max(box.maxWidth, 1.0);
                  final unit = axisWidth / (end - start);
                  double leftFor(ItineraryTask task) {
                    final raw =
                        (task.start - start) * unit + (task.duration > 0 ? 1 : 0);
                    return raw
                        .clamp(0.0, math.max(0.0, axisWidth - 4))
                        .toDouble();
                  }

                  double widthFor(ItineraryTask task) {
                    final raw = task.duration > 0
                        ? task.duration * unit - 2
                        : 4.0;
                    final left = leftFor(task);
                    return raw
                        .clamp(4.0, math.max(4.0, axisWidth - left))
                        .toDouble();
                  }

                  Widget bar({
                    required Key barKey,
                    required ItineraryTask task,
                    required bool isChanged,
                    required bool isOther,
                    required bool ghost,
                  }) {
                    final color = isOther || !isChanged
                        ? colors.outline.withValues(alpha: .5)
                        : _after
                        ? colors.primary
                        : colors.tertiary;
                    return AnimatedPositioned(
                      key: barKey,
                      duration: ghost ? Duration.zero : duration,
                      curve: Curves.easeInOutCubic,
                      left: leftFor(task),
                      top: 7,
                      width: widthFor(task),
                      height: 12,
                      child: AnimatedContainer(
                        duration: ghost ? Duration.zero : duration,
                        decoration: BoxDecoration(
                          color: ghost ? null : color,
                          border: ghost
                              ? Border.all(color: colors.tertiary, width: 1.2)
                              : null,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    );
                  }

                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 12,
                        child: Container(
                          height: 3,
                          color: colors.outlineVariant.withValues(alpha: .55),
                        ),
                      ),
                      for (final row in rows)
                        if (!changed.contains(row.id))
                          bar(
                            barKey: ValueKey('bar-${row.id}'),
                            task: _after ? row.after : row.before,
                            isChanged: false,
                            isOther: row.other,
                            ghost: false,
                          ),
                      for (final row in rows)
                        if (changed.contains(row.id) && _after)
                          bar(
                            barKey: ValueKey('ghost-${row.id}'),
                            task: row.before,
                            isChanged: true,
                            isOther: false,
                            ghost: true,
                          ),
                      for (final row in rows)
                        if (changed.contains(row.id))
                          bar(
                            barKey: ValueKey('bar-${row.id}'),
                            task: _after ? row.after : row.before,
                            isChanged: true,
                            isOther: false,
                            ghost: false,
                          ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 2),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(clockTime(start), style: muted),
                if (moves.length > shownMoves.length)
                  Text('另有 ${moves.length - shownMoves.length} 项', style: muted)
                else if (hasGrey)
                  Text('灰色为其他安排', style: muted),
                Text(end == 1440 ? '24:00' : clockTime(end), style: muted),
              ],
            ),
            const SizedBox(height: 6),
            for (final move in shownMoves)
              Builder(
                builder: (context) {
                  final task = _after ? move.after : move.before;
                  final time = task.duration == 0
                      ? clockTime(task.start)
                      : '${clockTime(task.start)} – ${clockTime(task.end)}';
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 7),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            task.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ),
                        const SizedBox(width: 4),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.sizeOf(context).width * .49,
                          ),
                          child: Text(
                            time,
                            textAlign: TextAlign.end,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: _after
                                  ? colors.primary
                                  : colors.tertiary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
