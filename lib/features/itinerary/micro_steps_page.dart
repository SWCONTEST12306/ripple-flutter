import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../settings/ai_notice.dart';
import 'habit_store.dart';
import 'itinerary.dart';
import 'micro_plan_preview.dart';
import 'micro_progress.dart';
import 'micro_review.dart';
import 'micro_step_editor.dart';
import 'plan_controller.dart';

class MicroStepsPage extends ConsumerStatefulWidget {
  const MicroStepsPage({super.key, required this.day, required this.task});
  final DateTime day;
  final ItineraryTask task;

  @override
  ConsumerState<MicroStepsPage> createState() => _MicroStepsPageState();
}

class _MicroStepsPageState extends ConsumerState<MicroStepsPage> {
  static const _channel = MethodChannel('ripple/event-analysis');
  late List<MicroStep> _steps = widget.task.steps;
  bool _generating = false, _saving = false;
  bool _progressChanged = false;
  MicroRequest get _request =>
      (day: widget.day, original: widget.task, steps: _steps, allowNext: true);
  bool get _dirty => !identical(_steps, widget.task.steps);
  bool get _busy => _generating || _saving;

  late final Timer _timer;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _refresh());
    _lifecycle = AppLifecycleListener(onResume: _refresh);
  }

  void _refresh() {
    if (!mounted || _busy || ModalRoute.of(context)?.isCurrent != true) return;
    if (_steps.completed == _steps.length) return;
    ref.invalidate(microReviewProvider(_request));
    setState(() {});
  }

  @override
  void dispose() {
    _timer.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  void _message(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<bool> _confirm(String title, String message, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _generate() async {
    setState(() => _generating = true);
    try {
      final data = await _channel
          .invokeMethod<String>('microSteps', {
            'title': widget.task.title,
            'duration': widget.task.duration,
          })
          .timeout(const Duration(seconds: 50))
          .whenComplete(() {
            if (mounted) setState(() => _generating = false);
          });
      if (!mounted) return;
      final result = MicroStep.fromAI(data ?? 'null');
      if (_steps.isNotEmpty) {
        final preview = result
            .map((s) => '${s.title} · ${s.minutes} 分钟')
            .join('\n');
        final replace = await _confirm(
          '替换现有 ${_steps.length} 步？',
          '替换后会清除当前完成进度。新方案共 ${result.totalMinutes} 分钟。\n\n$preview',
          '替换',
        );
        if (!mounted || !replace) return;
      }
      setState(() {
        _steps = result;
        _progressChanged = false;
      });
    } on PlatformException catch (e) {
      if (!mounted) return;
      final handled = await showAiFailureNotice(context, code: e.code);
      if (mounted && !handled) _message(e.message ?? '请求失败，请稍后重试。');
    } on MissingPluginException {
      if (mounted) _message('请在 Android 上使用 AI 拆解，或手动添加微步。');
    } on FormatException {
      if (mounted) _message('AI 返回的步骤或前置关系有误，请重试或手动添加。');
    } catch (_) {
      if (mounted) _message('AI 拆解暂不可用，请稍后重试或手动添加。');
    }
  }

  Future<void> _edit(int index) async {
    final step = await showDialog<MicroStep>(
      context: context,
      builder: (_) => MicroStepEditor(steps: _steps, index: index),
    );
    if (!mounted || step == null) return;
    setState(
      () => _steps = [
        ..._steps.take(index),
        step,
        ..._steps.skip(index + 1),
      ].consistentTimes,
    );
  }

  Future<void> _delete(int index) async {
    final count = _steps.where((s) => s.after.contains(index + 1)).length;
    final confirmed = await _confirm(
      '删除「${_steps[index].title}」？',
      count == 0 ? '其余步骤会自动重新编号。' : '另有 $count 个步骤依赖这一步，删除后将解除这些关联。',
      '删除',
    );
    if (mounted && confirmed) setState(() => _steps = _steps.without(index));
  }

  Future<void> _record(int index) async {
    final step = _steps[index];
    final locked = _steps.lockedReason(index);
    if (!step.done && locked != null) {
      _message(locked);
      return;
    }
    final progress = await showDialog<MicroProgress>(
      context: context,
      builder: (_) => MicroProgressDialog(step: step),
    );
    if (!mounted || progress == null) return;
    try {
      final updated = _steps.progress(
        index,
        spent: progress.spent,
        left: progress.left,
      );
      setState(() {
        _steps = updated;
        _progressChanged = true;
      });
    } on FormatException catch (e) {
      _message(e.message);
    }
  }

  Future<void> _plan() async {
    final request = _request;
    ref.invalidate(microReviewProvider(request));
    final result = await Navigator.push<MicroReview>(
      context,
      MaterialPageRoute(builder: (_) => MicroPlanPreview(request: request)),
    );
    if (mounted && result != null) {
      await _save(review: result);
    }
  }

  Future<void> _save({MicroReview? review}) async {
    setState(() => _saving = true);
    try {
      await ref
          .read(itineraryProvider(widget.day).notifier)
          .saveSteps(
            widget.task,
            review?.result.steps ?? _steps,
            preview: review?.days[widget.day],
            relatedDays: review?.days ?? const {},
          );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        _message(e is FormatException ? e.message : '保存失败，请重试。');
      }
    }
  }

  Widget _summary(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final budget = widget.task.duration;
    final total = _steps.totalMinutes;
    final finished = _steps.completed;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: DefaultTextStyle(
        style: theme.textTheme.bodyMedium!.copyWith(
          color: colors.onPrimaryContainer,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.task.title,
              style: theme.textTheme.titleLarge?.copyWith(
                color: colors.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 10),
            if (_steps.isEmpty)
              Text(
                budget > 0
                    ? '行程时长 $budget 分钟 · 拆成几个可以逐一完成的动作。'
                    : '拆成几个可以逐一完成的动作，估算每一步的用时。',
              )
            else ...[
              Text(
                finished == _steps.length
                    ? '全部完成 · 原估 $total 分钟'
                    : '已完成 $finished/${_steps.length} 步　预计还需 ${_steps.remainingMinutes} 分钟',
              ),
              if (_steps.spentMinutes > 0)
                Text('已记录投入 ${_steps.spentMinutes} 分钟'),
              if (_steps.any((s) => s.tomorrow))
                Text(
                  '原行程 ${widget.day.month} 月 ${widget.day.day} 日 · 次日续排 ${_steps.where((s) => s.tomorrow).length} 步',
                ),
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: finished / _steps.length,
                minHeight: 6,
                backgroundColor: colors.surface,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 10),
              Text(
                budget == 0
                    ? '合计 $total 分钟 · 行程未设时长'
                    : total > budget
                    ? '合计 $total 分钟，超出行程 ${total - budget} 分钟。原时长保持不变。'
                    : '合计 $total 分钟 · 行程时长 $budget 分钟',
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, int index) {
    final step = _steps[index];
    final theme = Theme.of(context);
    final reason = _steps.lockedReason(index);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      horizontalTitleGap: 6,
      leading: Checkbox(
        value: step.done,
        semanticLabel: step.title,
        onChanged: _busy
            ? null
            : (_) {
                if (reason != null) {
                  _message(reason);
                } else {
                  setState(() {
                    _steps = _steps.toggle(index);
                    _progressChanged = true;
                  });
                }
              },
      ),
      title: Text(
        '${index + 1}. ${step.title}',
        style: step.done
            ? TextStyle(
                decoration: TextDecoration.lineThrough,
                color: theme.colorScheme.onSurfaceVariant,
              )
            : null,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (step.start != null)
            Text(
              step.timeLabel,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          if (step.displaced)
            Text('时间已失效，需重排', style: theme.textTheme.labelMedium)
          else if (step.start == null && !step.done && _steps.hasTimes)
            Text('待安排', style: theme.textTheme.labelMedium),
          Text(
            '${step.minutes} 分钟 · ${step.energy.summary}',
            style: theme.textTheme.bodySmall,
          ),
          if (step.spent > 0 || step.left != null)
            Text(
              '已投入 ${step.spent} 分钟 · 剩余 ${step.remaining} 分钟',
              style: theme.textTheme.bodySmall,
            ),
          if (step.done &&
              !step.confirmedTime &&
              ref.watch(habitMemoryProvider).asData?.value.enabled == true)
            Text('点计时图标确认实际用时', style: theme.textTheme.bodySmall),
          if (step.after.isNotEmpty)
            Text(
              '前置 · 第 ${step.after.join('、')} 步',
              style: theme.textTheme.bodySmall?.copyWith(
                color: !step.done && reason != null
                    ? theme.colorScheme.primary
                    : null,
              ),
            ),
        ],
      ),
      onTap: _busy ? null : () => _edit(index),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '记录第 ${index + 1} 步进度',
            icon: const Icon(Icons.timer_outlined, size: 20),
            onPressed: _busy ? null : () => _record(index),
          ),
          IconButton(
            tooltip: '删除第 ${index + 1} 步',
            icon: const Icon(Icons.delete_outline, size: 20),
            onPressed: _busy ? null : () => _delete(index),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final expired = _steps.any(
      (s) =>
          s.start != null &&
          s.start! % minutesPerDay <
              microStartMinute(
                s.tomorrow ? adjacentDay(widget.day, 1) : widget.day,
                now,
              ),
    );
    final upcoming = _steps.any((s) => s.tomorrow)
        ? ref.watch(itineraryProvider(adjacentDay(widget.day, 1))).asData?.value
        : null;
    final conflict =
        upcoming != null &&
        carriedSteps([widget.task.reschedule(steps: _steps)])
            .any((item) => item.conflicts(upcoming.tasks));
    final suggest =
        _steps.completed < _steps.length &&
        (_progressChanged ||
            expired ||
            conflict ||
            (_steps.completed > 0 && _steps.hasTimes) ||
            _steps.any((s) => s.left != null || s.displaced));
    final advice = suggest
        ? ref.watch(microReviewProvider(_request)).asData?.value.result
        : null;
    return PopScope(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _saving) return;
        final leave = await _confirm('放弃更改？', '微步和完成进度尚未保存。', '放弃');
        if (leave && context.mounted) Navigator.pop(context);
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('微步拆解')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(18, 8, 18, 20),
                      children: [
                        _summary(context),
                        const SizedBox(height: 16),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: _busy ? null : _generate,
                              icon: const Icon(
                                Icons.auto_awesome_outlined,
                                size: 18,
                              ),
                              label: Text(_generating ? '正在拆解…' : 'AI 拆解'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () => _edit(_steps.length),
                              icon: const Icon(Icons.add, size: 20),
                              label: const Text('手动添加'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'AI 拆解只会将行程名称和时长发给已配置的模型。',
                          style: theme.textTheme.bodySmall,
                        ),
                        if (_generating) ...[
                          const SizedBox(height: 12),
                          const LinearProgressIndicator(),
                        ],
                        const SizedBox(height: 20),
                        if (_steps.isEmpty) ...[
                          const SizedBox(height: 32),
                          Icon(
                            Icons.checklist_rounded,
                            size: 50,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '第一步可以很小',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            '比如准备答辩时，先花 5 分钟\n列出最想让评委记住的三个亮点。',
                            textAlign: TextAlign.center,
                          ),
                        ] else ...[
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text('执行清单', style: theme.textTheme.titleMedium),
                              if (_steps.completed < _steps.length)
                                FilledButton.tonalIcon(
                                  onPressed: _busy ? null : _plan,
                                  icon: const Icon(Icons.more_time, size: 18),
                                  label: Text(
                                    suggest
                                        ? '按进度重排'
                                        : _steps.hasTimes
                                        ? '重新安排'
                                        : '智能安排',
                                  ),
                                ),
                            ],
                          ),
                          Text(
                            '点计时器记录进度，点步骤编辑内容。',
                            style: theme.textTheme.bodySmall,
                          ),
                          if (advice != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                '${conflict
                                    ? '次日续排与日程冲突。'
                                    : expired
                                    ? '有步骤已过计划开始时间。'
                                    : ''}'
                                '${advice.scheduled.isEmpty ? '暂时没有合适空档。' : '建议下一步 · ${advice.steps[advice.scheduled.first].timeLabel} ${advice.steps[advice.scheduled.first].title}'}',
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            ),
                          if (_steps.hasTimes)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => setState(
                                        () => _steps = _steps.untimed,
                                      ),
                                icon: const Icon(
                                  Icons.event_busy_outlined,
                                  size: 16,
                                ),
                                label: const Text('清除微步时间'),
                              ),
                            ),
                          for (var i = 0; i < _steps.length; i++) ...[
                            if (i > 0) const Divider(height: 1),
                            _row(context, i),
                          ],
                        ],
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
                    child: FilledButton(
                      onPressed: _busy || !_dirty ? null : _save,
                      child: Text(_saving ? '正在保存…' : '保存微步'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
