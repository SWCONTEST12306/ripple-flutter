import 'dart:convert';

import 'package:flutter/foundation.dart'
    show compute, defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../settings/ai_notice.dart';
import 'energy_comparison.dart';
import 'energy_store.dart';
import 'habit_store.dart';
import 'itinerary.dart';
import 'plan_controller.dart';
import 'plan_preview.dart';

typedef _Request = ({DayOptimizer solver, EnergySearch? energy});
typedef _Result = ({DaySolution time, List<ReplanOption> alternatives});

_Result _solveDay(_Request request) {
  final time = request.solver.solve();
  return (
    time: time,
    alternatives: time.option == null || request.energy == null
        ? <ReplanOption>[]
        : request.energy!.alternatives(time.option!),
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
  late bool _useEnergy = widget.energyOnly;
  bool _rerun = false;
  List<ReplanOption> _fallback = const [];
  List<ItineraryTask> _nextDayTasks = const [];
  bool _summarizing = false;
  final _summaries = <ReplanOption, String>{};
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  List<ItineraryTask> _searchRows() => [
    for (final task in widget.plan.tasks)
      if (widget.extended?.id == task.id)
        widget.extended!
      else if (task.timing == Timing.flexible &&
          ((widget.minimumStarts[task.id] ?? task.start) > task.start ||
              (widget.locked.contains(task.id) &&
                  widget.minimumStarts.containsKey(task.id) &&
                  widget.minimumStarts[task.id] != task.start)))
        task.reschedule(start: widget.minimumStarts[task.id])
      else
        task,
  ];

  int _preferredNextDayStart(ItineraryTask task, EnergyProfile profile) {
    var best = profile.wake % minutesPerDay;
    var bestScore = double.negativeInfinity;
    for (var start = 0; start < minutesPerDay; start += 15) {
      if (!profile.awake(start) ||
          (start - profile.wake) % minutesPerDay + task.duration >
              profile.span) {
        continue;
      }
      final score = profile.baseline(start);
      if (score > bestScore) {
        bestScore = score;
        best = start;
      }
    }
    return best;
  }

  // Sleep hours also apply when planning by time only.
  Future<EnergyProfile> _sleepProfile() async {
    try {
      return await ref
          .read(energyProfileProvider.future)
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      return const EnergyProfile();
    }
  }

  Future<void> _summarize(List<ReplanOption> options) async {
    if (_summarizing) return;
    final drafts = [
      for (final o in options) planSentence(widget.plan.tasks, o),
    ];
    setState(() => _summarizing = true);
    try {
      const channel = MethodChannel('ripple/event-analysis');
      final raw = await channel.invokeMethod<String>('planSummaries', {
        'drafts': drafts,
      });
      if (!mounted) return;
      final rows = jsonDecode(raw!)['summaries'] as List;
      if (rows.length != options.length) throw const FormatException();
      final checked = <ReplanOption, String>{};
      for (var i = 0; i < rows.length; i++) {
        final sentence = (rows[i] as String).trim();
        if (!validPlanSentence(drafts[i], sentence)) {
          throw const FormatException();
        }
        checked[options[i]] = sentence;
      }
      _summaries.addAll(checked);
    } on PlatformException catch (error) {
      if (mounted) {
        final handled = await showAiFailureNotice(context, code: error.code);
        if (!handled && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('AI 简述暂不可用，已保留本地摘要。')),
          );
        }
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('AI 简述暂不可用，已保留本地摘要。')));
      }
    } finally {
      if (mounted) setState(() => _summarizing = false);
    }
  }

  Future<void> _optimize(EnergyInput? input) async {
    if (_solving || _working) return;
    setState(() {
      _solving = true;
      _selection = null;
      _solverError = false;
      _extra = const [];
      _fallback = const [];
      _solution = null;
      _scores.clear();
    });
    try {
      final now = DateTime.now();
      final today = planDay(now);
      final from =
          input?.from ??
          (widget.day == today ? now.hour * 60 + now.minute : 0);
      final starts = {...widget.minimumStarts};
      final locked = {...widget.locked};
      final rows = _searchRows();
      for (final t in rows) {
        if (t.timing != Timing.flexible || locked.contains(t.id)) continue;
        if (t.start < from) {
          starts[t.id] = t.start;
          locked.add(t.id);
        } else if ((starts[t.id] ?? 0) < from) {
          starts[t.id] = from;
        }
      }
      var nextDayTasks = const <ItineraryTask>[];
      try {
        final next = await ref
            .read(planRepositoryProvider)
            .load(planDay(widget.day.add(const Duration(days: 1))));
        nextDayTasks = next.tasks;
      } catch (_) {}
      final energySearch = input == null
          ? null
          : EnergySearch(
              widget.plan.tasks,
              input,
              minimumStarts: starts,
              locked: locked,
            );
      final fullDayInput = input == null
          ? null
          : EnergyInput(
              input.profile,
              input.feedback,
              fallback: input.fallback,
              specific: input.specific,
              memory: input.memory,
            );
      final result = await compute(_solveDay, (
        solver: DayOptimizer(rows, minimumStarts: starts, locked: locked),
        energy: energySearch,
      ));
      var fallback = const <ReplanOption>[];
      try {
        if (input != null &&
            (result.time.option == null ||
                fullDayInput!.evaluate(widget.plan.tasks).penalty > 0)) {
          final analysis = PlanController.planner.analyze(rows);
          final raw = PlanController.planner.nextDayOptions(
            rows,
            analysis,
            nextDayTasks,
            original: widget.plan.tasks,
            // 精力重规划允许把已开始但尚未锁定的灵活行程延后到次日：
            // 当前时刻之前开始的任务会被上面的 from 锁排除，
            // 这里改用完整的一天计算候选，避免 23 点的低精力任务无解。
            from: 0,
            locked: widget.locked,
            minimumStarts: starts,
            force: true,
            energyReason: true,
            preferredStart: (task) =>
                _preferredNextDayStart(task, input.profile),
            profile: input.profile,
            limit: 64,
          );
          final fullDaySearch = EnergySearch(
            widget.plan.tasks,
            fullDayInput!,
            minimumStarts: starts,
            locked: locked,
          );
          final scored = [
            for (final option in raw) fullDaySearch.score(option),
          ]..sort((a, b) => a.compare(b, EnergyStrategy.energy));
          fallback = [
            for (final choice in scored.take(3)) choice.option,
          ];
        } else if (widget.options.isEmpty && result.time.option == null) {
          final analysis = PlanController.planner.analyze(rows);
          fallback = PlanController.planner.nextDayOptions(
            rows,
            analysis,
            nextDayTasks,
            original: widget.plan.tasks,
            from: from,
            locked: locked,
            minimumStarts: starts,
            profile: input?.profile ?? await _sleepProfile(),
          );
        }
      } catch (_) {}
      if (mounted) {
        final past = widget.day.isBefore(planDay(DateTime.now()));
        setState(() {
          _solution = result.time;
          _nextDayTasks = nextDayTasks;
          _extra = past ? const [] : result.alternatives;
          _fallback = past ? const [] : fallback;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _solverError = true);
    } finally {
      if (mounted) setState(() => _solving = false);
    }
  }

  bool get _ordinaryReview =>
      !_useEnergy && !_started && _solution == null && _fallback.isEmpty;

  Future<void> _apply(List<ReplanOption> options) async {
    final selection = _selection;
    if (_working || selection == null) return;
    final habits = ref.read(habitMemoryProvider).asData?.value;
    final vote = _ordinaryReview &&
            habits?.enabled == true &&
            habits?.personal.learning == true
        ? comparableChoice(widget.plan.tasks, options, selection)
        : null;
    setState(() => _working = true);
    try {
      final now = DateTime.now();
      final today = planDay(now);
      final cutoff = widget.day == today ? now.hour * 60 + now.minute : 0;
      final starts = {for (final t in widget.plan.tasks) t.id: t.start};
      if (widget.day.isBefore(today) ||
          selection.tasks.any(
            (t) => t.start != starts[t.id] && t.start < cutoff,
          )) {
        throw const FormatException('部分行程已经开始，请返回日程重新试算。');
      }
      await ref
          .read(itineraryProvider(widget.day).notifier)
          .applyOption(selection, widget.plan, noticeId: widget.noticeId);
      if (mounted && vote != null) {
        try {
          await ref.read(habitMemoryProvider.notifier).recordChoice(vote);
        } catch (_) {
          // The schedule was already committed. A memory failure is non-fatal.
        }
      }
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
    final habitMemory =
        ref.watch(habitMemoryProvider).asData?.value ?? const HabitMemory();
    final habitProfile =
        ref.watch(energyProfileProvider).asData?.value ??
        const EnergyProfile();
    if (_useEnergy) {
      final loaded = ref.watch(energyInputProvider(widget.day));
      _snapshot ??= loaded;
    }
    final input = _useEnergy ? _snapshot : null;
    final loading = _useEnergy && input == null;
    final auto =
        widget.energyOnly ||
        widget.extended != null ||
        widget.minimumStarts.length > 1 ||
        (widget.options.isEmpty && widget.analysis.conflicts.isNotEmpty);
    if ((auto || _rerun) && !_started && !loading) {
      _started = true;
      _rerun = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _optimize(input);
      });
    }
    final waiting =
        loading ||
        _solving ||
        (auto || _started) && _solution == null && !_solverError;
    final optimized = _solution?.option;
    final choices = <EnergyChoice>[];
    final options = <ReplanOption>[];
    final crossDayOptions = <ReplanOption>[];
    final canKeep = widget.energyOnly && widget.analysis.conflicts.isEmpty;
    final original = ReplanOption('保持原安排', '', widget.plan.tasks);
    final search = input == null
        ? null
        : EnergySearch(widget.plan.tasks, input);
    final fullDaySearch = input == null
        ? null
        : EnergySearch(
            widget.plan.tasks,
            EnergyInput(
              input.profile,
              input.feedback,
              fallback: input.fallback,
              specific: input.specific,
              memory: input.memory,
            ),
          );
    if (input != null) _baseline ??= input.evaluate(widget.plan.tasks);
    final now = DateTime.now();
    final today = planDay(now);
    final cutoff = widget.day == today ? now.hour * 60 + now.minute : 0;
    final originalStarts = {
      for (final task in widget.plan.tasks) task.id: task.start,
    };
    for (final option in [
      ?optimized,
      ...widget.options,
      if (_useEnergy) ..._extra,
      ..._fallback,
    ]) {
      if (widget.day == today &&
          option.tasks.any(
            (task) =>
                task.start != originalStarts[task.id] && task.start < cutoff,
          )) {
        continue;
      }
      if (canKeep && _samePlan(original, option)) continue;
      if (options.any((o) => _samePlan(o, option))) continue;
      options.add(option);
      final crossDay = option.tasks.any(
        (task) => task.start >= minutesPerDay,
      );
      if (search != null && !crossDay) {
        choices.add(_scores.putIfAbsent(option, () => search.score(option)));
      } else if (search != null && crossDay) {
        crossDayOptions.add(option);
      }
    }
    if (choices.isNotEmpty) {
      choices.sort((a, b) => a.compare(b, _strategy));
      final ordered = [for (final choice in choices) choice.option];
      for (final option in crossDayOptions) {
        if (!ordered.any((item) => _samePlan(item, option))) {
          ordered.add(option);
        }
      }
      options
        ..clear()
        ..addAll(ordered);
    }
    EnergyChoice? best;
    if (choices.isNotEmpty) best = choices.first;
    for (final option in crossDayOptions) {
      final choice = _scores.putIfAbsent(
        option,
        () => fullDaySearch!.score(option),
      );
      if (best == null || choice.compare(best, _strategy) < 0) best = choice;
    }
    final crossDayBest =
        best != null &&
        best.option.tasks.any((task) => task.start >= minutesPerDay);
    final baselineChoice = crossDayBest
        ? fullDaySearch!.score(original)
        : search?.score(original);
    final keep =
        canKeep &&
        (best == null ||
            baselineChoice!.compare(best, _strategy) <= 0);
    String? habitReason;
    if (_ordinaryReview && options.isNotEmpty) {
      final ranked = rankOptionsWithHabit(
        options: options,
        original: widget.plan.tasks,
        preference: habitMemory.learn(
          today: planDay(DateTime.now()),
          target: widget.day,
        ),
        profile: habitProfile,
      );
      final next = List<ReplanOption>.of(ranked.options);
      options
        ..clear()
        ..addAll(next);
      habitReason = ranked.reason;
    }
    final preview = _selection ?? options.firstOrNull;
    final nextDayPreview =
        preview != null &&
        preview.tasks.any((task) => task.start >= minutesPerDay);
    final otherTasks = nextDayPreview
        ? [
            for (final task in _nextDayTasks)
              task.reschedule(start: task.start + minutesPerDay),
          ]
        : <ItineraryTask>[];
    final askFriend = options
        .map(entryChoice)
        .toSet()
        .containsAll(EntryChoice.values);
    final disabled = waiting || _working;
    final colors = theme.colorScheme;
    final fixed = widget.plan.tasks.where(
      (task) => task.timing == Timing.fixed,
    );
    final showAI = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    return Scaffold(
      appBar: AppBar(
        title: const Text('智能重规划'),
        actions: [
          TextButton(
            onPressed: disabled ? null : () => _optimize(input),
            child: const Text('全日优化'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 630),
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (!widget.energyOnly)
                          FilterChip(
                            showCheckmark: false,
                            avatar: const Icon(Icons.waves_rounded, size: 17),
                            selected: _useEnergy,
                            label: const Text('考虑精力'),
                            onSelected: disabled
                                ? null
                                : (value) => setState(() {
                                    _useEnergy = value;
                                    _selection = null;
                                    _rerun = _solution != null || _solverError;
                                    _started = false;
                                    _extra = const [];
                                    _fallback = const [];
                                    _solution = null;
                                    _solverError = false;
                                  }),
                          ),
                        if (_useEnergy)
                          DropdownButton<EnergyStrategy>(
                            value: _strategy,
                            items: [
                              for (final s in EnergyStrategy.values)
                                DropdownMenuItem(
                                  value: s,
                                  child: Text(s.label),
                                ),
                            ],
                            onChanged: disabled
                                ? null
                                : (s) => setState(() {
                                    _strategy = s!;
                                    _selection = null;
                                  }),
                          ),
                        if (preview != null)
                          TextButton.icon(
                            icon: const Icon(Icons.list_alt_rounded, size: 18),
                            onPressed: () => _details(preview),
                            label: const Text('查看详情'),
                          ),
                      ],
                    ),
                    if (widget.extended case final task?)
                      Text('「${task.title}」延长至 ${clockTime(task.end)}，开始时间不变。'),
                    if (widget.minimumStarts.length > 1)
                      const Text('按所选延误同时发生计算。'),
                    if (waiting) ...[
                      const LinearProgressIndicator(),
                      const Text('正在搜索全日方案…'),
                    ] else if (_solverError)
                      const Text('全日优化未完成，请重试。')
                    else if (_solution?.option == null &&
                        _solution != null &&
                        options.isNotEmpty)
                      Text(
                        _solution!.status == SolveStatus.infeasible
                            ? '保留原预约和时长时没有可行调整，仍可选择下方方案。'
                            : '暂未找到更多方案。',
                        style: theme.textTheme.bodySmall,
                      ),
                    if (preview != null && !waiting) ...[
                      const SizedBox(height: 6),
                      PlanPreview(
                        tasks: widget.plan.tasks,
                        option: preview,
                        index: options.indexOf(preview),
                        compact: _useEnergy,
                        otherTasks: otherTasks,
                      ),
                      for (final notice in nextDayNotices(
                        widget.plan.tasks,
                        preview,
                      ))
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.link_off_rounded,
                                size: 18,
                                color: colors.tertiary,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  notice,
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (input != null) ...[
                        if (input.fallback) const Text('作息或反馈未能读取，缺失部分采用默认值。'),
                        if (input.memory.applied.isNotEmpty)
                          Text(
                            '已按 ${input.memory.applied.length} 条精力习惯校准。',
                            style: theme.textTheme.bodySmall,
                          ),
                        if (_baseline != null &&
                            _scores[preview] != null &&
                            !nextDayPreview)
                          EnergyComparison(
                            change: EnergyChange(
                              _baseline!,
                              _scores[preview]!.evaluation,
                              preview.tasks,
                            ),
                            from: input.from,
                          ),
                      ],
                      if (habitReason case final reason?)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.insights_rounded,
                                size: 17,
                                color: colors.primary,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  reason,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.primary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 6),
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            askFriend
                                ? '要等朋友一起入场吗？'
                                : options.length == 1
                                ? '这样调整可以吗？'
                                : '你想怎么安排？',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (showAI)
                            TextButton.icon(
                              onPressed: _summarizing || _working
                                  ? null
                                  : () => _summarize(options),
                              icon: const Icon(
                                Icons.auto_awesome_outlined,
                                size: 16,
                              ),
                              label: Text(
                                _summarizing
                                    ? '生成中…'
                                    : options.every(_summaries.containsKey)
                                    ? '重新简述'
                                    : 'AI 简述',
                              ),
                            ),
                        ],
                      ),
                      if (canKeep)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton(
                            onPressed: _working
                                ? null
                                : () => Navigator.pop(context),
                            child: Text(keep ? '推荐保持原安排' : '保持原安排'),
                          ),
                        ),
                      RadioGroup<ReplanOption>(
                        groupValue: _selection,
                        onChanged: (option) {
                          if (disabled) return;
                          setState(() => _selection = option);
                          if (_scroll.hasClients && _scroll.offset > 40) {
                            _scroll.animateTo(
                              0,
                              duration: MediaQuery.disableAnimationsOf(context)
                                  ? const Duration(milliseconds: 1)
                                  : const Duration(milliseconds: 280),
                              curve: Curves.easeOut,
                            );
                          }
                        },
                        child: Column(
                          children: [
                            for (final (i, option) in options.indexed)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Material(
                                  key: ObjectKey(option),
                                  clipBehavior: Clip.antiAlias,
                                  color: option == _selection
                                      ? colors.primaryContainer
                                      : colors.surfaceContainer,
                                  borderRadius: BorderRadius.circular(14),
                                  child: RadioListTile<ReplanOption>(
                                    enabled: !disabled,
                                    value: option,
                                    contentPadding: const EdgeInsets.only(
                                      right: 12,
                                    ),
                                    title: Text(
                                      _summaries[option] ??
                                          planSentence(
                                            widget.plan.tasks,
                                            option,
                                          ),
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            color: option == _selection
                                                ? colors.onPrimaryContainer
                                                : colors.onSurface,
                                          ),
                                    ),
                                    secondary: Text(
                                      '${i + 1}',
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (fixed.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 14),
                          child: Text(
                            '保留固定时间　${fixed.map((task) => '${task.title} ${clockTime(task.start)}').join('、')}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                    ] else if (!waiting && !_solverError) ...[
                      const SizedBox(height: 18),
                      Text(
                        canKeep ? '建议保持原安排' : '需要手动调整',
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        canKeep
                            ? (_baseline?.penalty == 0
                                  ? '当前安排的精力充足。'
                                  : '保留已开始的行程和预约后，暂未找到更合适的时段。')
                            : '请核对时间、时长或前置行程，也可以试试全日优化。',
                      ),
                      if (!canKeep) ..._conflicts(),
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(
                          widget.noticeId == null ? '返回日程' : '返回通知详情',
                        ),
                      ),
                    ],
                  ],
                ),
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
                      onPressed: disabled || _selection == null
                          ? null
                          : () => _apply(options),
                      child: Text(_working ? '正在应用…' : '确认并更新行程'),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  List<Widget> _conflicts() => [
    for (final conflict in widget.analysis.conflicts)
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('${clockTime(conflict.task.start)}　${conflict.task.title}'),
        subtitle: Text(conflict.summary),
      ),
  ];

  void _details(ReplanOption option) {
    final names = {for (final task in widget.plan.tasks) task.id: task.title};
    final theme = Theme.of(context);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('调整详情', style: theme.textTheme.titleLarge),
              const SizedBox(height: 10),
              Text(option.title, style: theme.textTheme.titleMedium),
              Text(option.description),
              for (final move in planMoves(widget.plan.tasks, option))
                ..._changes(move.before, move.after, names, theme.colorScheme),
              if (widget.analysis.conflicts.isNotEmpty) ...[
                const Divider(height: 28),
                Text('调整前的冲突', style: theme.textTheme.titleMedium),
                ..._conflicts(),
              ],
              if (_solution case final result?) ...[
                const Divider(height: 24),
                Text(
                  '仅按时间优化的结果　${result.summary}',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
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
