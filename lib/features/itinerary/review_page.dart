import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'energy_comparison.dart';
import 'energy_store.dart';
import 'itinerary.dart';
import 'plan_controller.dart';

typedef _Request = ({DayOptimizer solver, EnergySearch energy});
typedef _Result = ({DaySolution time, List<ReplanOption> alternatives});

_Result _solveDay(_Request request) {
  final time = request.solver.solve();
  return (
    time: time,
    alternatives: time.option == null
        ? <ReplanOption>[]
        : request.energy.alternatives(time.option!),
  );
}

bool _samePlan(ReplanOption a, ReplanOption b) =>
    jsonEncode(a.tasks) == jsonEncode(b.tasks);

class ReviewPage extends ConsumerStatefulWidget {
  const ReviewPage({
    super.key,
    required this.day,
    required this.plan,
    required this.analysis,
    required this.options,
    this.noticeId,
    this.minimumStarts = const {},
    this.locked = const {},
    this.extended,
    this.energyOnly = false,
  });

  final DateTime day;
  final SavedPlan plan;
  final PlanAnalysis analysis;
  final List<ReplanOption> options;
  final String? noticeId;
  final Map<String, int> minimumStarts;
  final Set<String> locked;
  final ItineraryTask? extended;
  final bool energyOnly;

  @override
  ConsumerState<ReviewPage> createState() => _ReviewPageState();
}

class _ReviewPageState extends ConsumerState<ReviewPage> {
  ReplanOption? _selection;
  bool _working = false;
  bool _solving = false;
  DaySolution? _solution;
  bool _solverError = false;
  bool _started = false;
  EnergyStrategy _strategy = EnergyStrategy.balanced;
  List<ReplanOption> _extra = const [];
  EnergyInput? _snapshot;
  final _scores = <ReplanOption, EnergyChoice>{};
  EnergyEvaluation? _baseline;

  Future<void> _optimize(EnergyInput input) async {
    if (_solving || _working) return;
    setState(() {
      _solving = true;
      _selection = null;
      _solverError = false;
      _extra = const [];
      _solution = null;
      _scores.clear();
    });
    try {
      final starts = {...widget.minimumStarts};
      final locked = {...widget.locked};
      final rows = [
        for (final t in widget.plan.tasks)
          if (t.id == widget.extended?.id) widget.extended! else t,
      ];
      if (widget.energyOnly || widget.extended != null) {
        for (final t in rows) {
          if (t.timing != Timing.flexible || locked.contains(t.id)) continue;
          if (t.start < input.from) {
            starts[t.id] = t.start;
            locked.add(t.id);
          } else if ((starts[t.id] ?? 0) < input.from) {
            starts[t.id] = input.from;
          }
        }
      }
      final result = await compute(_solveDay, (
        solver: DayOptimizer(rows, minimumStarts: starts, locked: locked),
        energy: EnergySearch(
          widget.plan.tasks,
          input,
          minimumStarts: starts,
          locked: locked,
        ),
      ));
      if (mounted) {
        setState(() {
          _solution = result.time;
          _extra = widget.day.isBefore(planDay(DateTime.now()))
              ? const []
              : result.alternatives;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _solverError = true);
    } finally {
      if (mounted) setState(() => _solving = false);
    }
  }

  Future<void> _apply() async {
    final selection = _selection;
    if (_working || selection == null) return;
    setState(() => _working = true);
    try {
      if (widget.energyOnly || _extra.contains(selection)) {
        final now = DateTime.now();
        final today = planDay(now);
        final cutoff = widget.day == today ? now.hour * 60 + now.minute : 0;
        final starts = {for (final t in widget.plan.tasks) t.id: t.start};
        if (widget.day.isBefore(today) ||
            selection.tasks.any(
              (t) =>
                  t.start != starts[t.id] &&
                  (t.start < cutoff || starts[t.id]! < cutoff),
            )) {
          throw const FormatException('部分行程已经开始，请返回日程重新试算。');
        }
      }
      await ref
          .read(itineraryProvider(widget.day).notifier)
          .applyOption(selection, widget.plan, noticeId: widget.noticeId);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException ? error.message : '应用失败，请重试。',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final loaded = ref.watch(energyInputProvider(widget.day));
    _snapshot ??= loaded;
    final input = _snapshot;
    final auto =
        widget.energyOnly ||
        widget.extended != null ||
        widget.minimumStarts.length > 1;
    if (auto && !_started && input != null) {
      _started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _optimize(input);
      });
    }
    final waiting = _solving || auto && _solution == null && !_solverError;
    final optimized = _solution?.option;
    final choices = <EnergyChoice>[];
    final options = <ReplanOption>[];
    final canKeep = widget.energyOnly && widget.analysis.conflicts.isEmpty;
    final original = ReplanOption('保持原安排', '', widget.plan.tasks);
    final search = input == null
        ? null
        : EnergySearch(widget.plan.tasks, input);
    if (input != null) _baseline ??= input.evaluate(widget.plan.tasks);
    for (final option in [?optimized, ...widget.options, ..._extra]) {
      if (canKeep && _samePlan(original, option)) continue;
      if (options.any((o) => _samePlan(o, option))) continue;
      options.add(option);
      if (search != null) {
        choices.add(_scores.putIfAbsent(option, () => search.score(option)));
      }
    }
    if (choices.isNotEmpty) {
      choices.sort((a, b) => a.compare(b, _strategy));
      options
        ..clear()
        ..addAll(choices.map((c) => c.option));
    }
    final keep =
        canKeep &&
        (choices.isEmpty ||
            search!.score(original).compare(choices.first, _strategy) <= 0);
    final names = {for (final task in widget.plan.tasks) task.id: task.title};
    final originals = {for (final task in widget.plan.tasks) task.id: task};
    final fixed = widget.plan.tasks.where(
      (task) => task.timing == Timing.fixed,
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('智能重规划'),
        actions: [
          TextButton(
            onPressed: waiting || _working || input == null
                ? null
                : () => _optimize(input),
            child: const Text('全日优化'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 630),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 25),
              children: [
                if (widget.extended case final task?)
                  Text(
                    '「${task.title}」从 ${clockTime(task.start)} 开始，延长至 ${clockTime(task.end)}。确认后更新时长。',
                  ),
                if (waiting) ...[
                  const LinearProgressIndicator(),
                  const Text('正在搜索全日方案…'),
                ] else if (_solverError)
                  const Text('全日优化未完成，请重试。')
                else if (_solution case final result?) ...[
                  if (!canKeep)
                    Text(result.summary, style: theme.textTheme.titleMedium),
                  if (!canKeep)
                    Text(
                      '时间求解检查了 ${result.visited} 个分支，先减少改动项数，再减少总偏移。精力建议只比较候选方案。',
                    ),
                  if (widget.minimumStarts.length > 1)
                    const Text('按所选延误同时发生计算。'),
                  const SizedBox(height: 12),
                ],
                if (widget.analysis.conflicts.isNotEmpty) ...[
                  Text('时间冲突', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 8),
                  for (final conflict in widget.analysis.conflicts)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.schedule),
                      iconColor: theme.colorScheme.error,
                      title: Text(
                        '${clockTime(conflict.task.start)}　${conflict.task.title}',
                      ),
                      subtitle: Text(conflict.summary),
                    ),
                  const Divider(height: 30),
                ],
                if (input?.fallback == true) const Text('作息或反馈未能读取，缺失部分采用默认值。'),
                if (input != null && input.memory.applied.isNotEmpty)
                  Text(
                    '已按 ${input.memory.applied.length} 条精力习惯校准。',
                    style: theme.textTheme.bodySmall,
                  ),
                if (canKeep &&
                    !waiting &&
                    !_solverError &&
                    options.isEmpty) ...[
                  Text('建议保持原安排', style: theme.textTheme.titleLarge),
                  Text(
                    _baseline?.penalty == 0
                        ? '当前没有专注缺口或连续高负荷超时。'
                        : '在保留已开始行程、预约和前置关系的情况下，暂未找到更合适的时段。',
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('返回日程'),
                  ),
                ] else if (options.isEmpty && !waiting && !_solverError) ...[
                  Text('需要手动调整', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 8),
                  const Text('暂未找到符合时间约束的方案。可在日程中核对时间、时长或前置行程。'),
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(widget.noticeId == null ? '返回时间轴' : '返回通知详情'),
                    ),
                  ),
                ] else if (options.isNotEmpty) ...[
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('对比方案', style: theme.textTheme.titleLarge),
                      DropdownButton<EnergyStrategy>(
                        value: _strategy,
                        items: [
                          for (final s in EnergyStrategy.values)
                            DropdownMenuItem(value: s, child: Text(s.label)),
                        ],
                        onChanged: waiting || _working
                            ? null
                            : (s) => setState(() {
                                _strategy = s!;
                                _selection = null;
                              }),
                      ),
                    ],
                  ),
                  if (!auto && _solution == null && !_solving)
                    Text(
                      '点「全日优化」可继续查找更适合专注的时段。',
                      style: theme.textTheme.bodySmall,
                    ),
                  if (input != null)
                    Text(switch (_strategy) {
                      EnergyStrategy.balanced => '兼顾改动成本、专注缺口和连续高负荷时长。',
                      EnergyStrategy.stable => '先减少改动项数，再减少开始时间偏移。',
                      EnergyStrategy.energy => '优先减少专注缺口和连续高负荷时长。',
                    }, style: theme.textTheme.bodySmall),
                  if (canKeep)
                    TextButton(
                      onPressed: _working ? null : () => Navigator.pop(context),
                      child: Text(keep ? '推荐保持原安排' : '保持原安排'),
                    ),
                  const SizedBox(height: 10),
                  if (fixed.isNotEmpty)
                    Text(
                      '保留固定时间　${fixed.map((task) => '${task.title} ${clockTime(task.start)}').join('、')}',
                    ),
                  RadioGroup<ReplanOption>(
                    groupValue: _selection,
                    onChanged: (option) => setState(() => _selection = option),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final option in options)
                          Card.filled(
                            key: ObjectKey(option),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                RadioListTile<ReplanOption>(
                                  enabled: !_working && !_solving,
                                  value: option,
                                  selected: option == _selection,
                                  title: Text(option.title),
                                  subtitle: Text(
                                    !keep && option == options.first
                                        ? '推荐　${option.description}'
                                        : option.description,
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    0,
                                    20,
                                    14,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      for (final task in option.tasks)
                                        if (!identical(
                                          task,
                                          originals[task.id],
                                        ))
                                          ..._changes(
                                            originals[task.id]!,
                                            task,
                                            names,
                                            theme.colorScheme,
                                          ),
                                      if (input != null)
                                        EnergyComparison(
                                          change: EnergyChange(
                                            _baseline!,
                                            _scores[option]!.evaluation,
                                            option.tasks,
                                          ),
                                          from: input.from,
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: options.isEmpty
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: Align(
                alignment: Alignment.bottomCenter,
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 590),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _working || _solving || _selection == null
                          ? null
                          : _apply,
                      child: Text(_working ? '正在应用…' : '确认并更新行程'),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  List<Widget> _changes(
    ItineraryTask before,
    ItineraryTask after,
    Map<String, String> names,
    ColorScheme scheme,
  ) {
    final changes = [
      if (before.start != after.start)
        '${clockTime(before.start)} → ${clockTime(after.start)}',
      if (before.duration != after.duration)
        '${before.duration} → ${after.duration} 分钟',
      if (before.location != after.location) '地点改为 ${after.location}',
      if (before.transfer != after.transfer)
        '转场 ${before.transfer} → ${after.transfer} 分钟',
      if (before.after.toSet().difference(after.after.toSet()).isNotEmpty ||
          after.after.toSet().difference(before.after.toSet()).isNotEmpty)
        after.after.isEmpty
            ? '解除前置行程'
            : '改为在 ${after.after.map((id) => names[id]).join('、')} 之后',
    ];
    if (changes.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          '${after.title}（${before.priority.label}优先级）　${changes.join('　')}',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      ),
    ];
  }
}
