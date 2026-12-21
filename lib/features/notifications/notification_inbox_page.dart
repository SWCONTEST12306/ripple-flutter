import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../itinerary/day_picker.dart';
import '../itinerary/energy_comparison.dart';
import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import '../itinerary/review_page.dart';
import '../itinerary/task_editor.dart';
import 'event_editor.dart';
import 'notification_analysis.dart';
import 'notification_association.dart';
import 'notification_event.dart';
import 'notification_impact.dart';
import 'notification_inbox.dart';
import 'notification_model_page.dart';
import 'schedule_matcher.dart';

class NotificationInboxPage extends ConsumerStatefulWidget {
  const NotificationInboxPage({
    super.key,
    required this.onViewPlan,
    this.associationsFirst = false,
    this.initialKey,
    this.relatedTask,
  });

  final ValueChanged<DateTime> onViewPlan;
  final bool associationsFirst;
  final String? initialKey;
  final ScheduleLink? relatedTask;

  @override
  ConsumerState<NotificationInboxPage> createState() =>
      _NotificationInboxPageState();
}

class _NotificationInboxPageState extends ConsumerState<NotificationInboxPage> {
  final _inbox = ValueNotifier<NotificationInbox?>(null);
  late final AppLifecycleListener _lifecycle;
  late final StreamSubscription<dynamic> _changes;
  String? _error;
  int _refreshVersion = 0;
  bool _openedInitial = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _changes = NotificationInbox.changes.listen(
      (_) => _refresh(),
      onError: (Object _) => _refresh(),
    );
    _refresh(match: true);
  }

  @override
  void dispose() {
    _changes.cancel();
    _lifecycle.dispose();
    _inbox.dispose();
    super.dispose();
  }

  Future<void> _refresh({bool match = false}) async {
    final version = ++_refreshVersion;
    final NotificationInbox inbox;
    try {
      inbox = await NotificationInbox.read();
      if (!mounted || version != _refreshVersion) return;
      setState(() {
        _inbox.value = inbox;
        _error = null;
      });
    } catch (_) {
      if (!mounted || version != _refreshVersion) return;
      setState(() {
        _inbox.value = null;
        _error = '本机通知读取失败，请重试。';
      });
      return;
    }
    if (!_openedInitial && widget.initialKey != null) {
      final entry = inbox.entries
          .where((e) => e.key == widget.initialKey)
          .firstOrNull;
      if (entry != null && ModalRoute.of(context)?.isCurrent == true) {
        _openedInitial = true;
        _view(entry);
      }
    }
    if (match) {
      try {
        await ref
            .read(notificationAssociationsProvider.notifier)
            .refresh(inbox);
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('暂时无法更新关联，请重试。')));
        }
      }
    }
  }

  Future<void> _openSettings() async {
    try {
      await NotificationInbox.openSettings();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法打开系统的通知读取设置。')));
      }
    }
  }

  void _view(AndroidNotice notice) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _NotificationDetail(
        noticeKey: notice.key,
        inbox: _inbox,
        refresh: () => _refresh(match: true),
        onViewPlan: widget.onViewPlan,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.relatedTask == null ? '最近通知与事件' : '关联事件'),
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: _content(),
        ),
      ),
    ),
  );

  Widget _content() {
    if (_error case final error?) {
      return _empty(
        error,
        action: TextButton(onPressed: _refresh, child: const Text('重试')),
      );
    }
    final inbox = _inbox.value;
    if (inbox == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (widget.relatedTask == null &&
        !inbox.authorized &&
        inbox.entries.isEmpty) {
      return _empty(
        '开启系统通知读取权限后，可以查看最近的通知。',
        action: FilledButton(
          onPressed: _openSettings,
          child: const Text('开启通知读取权限'),
        ),
      );
    }
    final links = ref.watch(notificationAssociationsProvider);
    final statuses = {
      for (final notice in inbox.entries)
        notice.key: [
          for (final event in notice.analysis?.events ?? <ExtractedEvent>[])
            ?links[notificationTaskId(notice, event)],
        ],
    };
    bool needsAttention(AndroidNotice notice) =>
        statuses[notice.key]!.any((link) => link.needsAttention);
    final related = widget.relatedTask;
    final entries = related != null
        ? inbox.entries.where((notice) {
            if (!inbox.authorized && !notice.local) return false;
            return notice.analysis?.events.any((event) {
                  final id = notificationTaskId(notice, event);
                  if (id == related.taskId) return true;
                  final link = links[id];
                  if (link == null) return false;
                  final target = link.target;
                  return target != null
                      ? target.day == related.day &&
                            target.task.id == related.taskId
                      : link.candidates.any(
                          (item) =>
                              item.day == related.day &&
                              item.task.id == related.taskId,
                        );
                }) ??
                false;
          }).toList()
        : widget.associationsFirst
        ? [
            ...inbox.entries.where(needsAttention),
            ...inbox.entries.where((notice) => !needsAttention(notice)),
          ]
        : inbox.entries;
    return RefreshIndicator(
      onRefresh: () => _refresh(match: true),
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        itemCount: entries.isEmpty ? 1 : entries.length,
        itemBuilder: (context, index) {
          if (entries.isEmpty) {
            if (related != null) {
              return const ListTile(
                leading: Icon(Icons.history_outlined),
                title: Text('最近 7 天没有找到关联事件'),
                subtitle: Text('这里会显示原始消息、关联的变动和待核对的候选事件。'),
              );
            }
            return const ListTile(
              leading: Icon(Icons.notifications_none),
              title: Text('还没有读取到通知'),
              subtitle: Text('在设置中打开需要读取的应用后，收到的新通知会显示在这里。'),
            );
          }
          final notice = entries[index];
          final result = notice.analysis;
          final status = statuses[notice.key]!;
          return Card.filled(
            child: ListTile(
              title: Text(
                notice.displayTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                [
                  '${notice.source} · ${_postedAt(notice)}',
                  if (result != null)
                    [
                      result.summary,
                      if (result.events.any(
                        (e) => e.validity == EventValidity.pending,
                      ))
                        '待确认'
                      else if (result.events.isNotEmpty &&
                          result.events.every(
                            (e) => e.validity == EventValidity.invalid,
                          ))
                        '已失效',
                    ].join(' · ')
                  else
                    _extractionStatus(notice),
                  if (result == null &&
                      !notice.sensitive &&
                      notice.text.isNotEmpty)
                    notice.text,
                  if (status.any((link) => link.needsChoice))
                    '待选择关联行程'
                  else if (status.any((link) => link.impact.needsAttention))
                    '有关联行程需要核对'
                  else if (status.any((link) => link.applied))
                    '已按此通知调整'
                  else if (status.any((link) => link.target != null))
                    '已关联行程',
                ].join('\n'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _view(notice),
            ),
          );
        },
      ),
    );
  }

  Widget _empty(String message, {required Widget action}) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          action,
        ],
      ),
    ),
  );
}

class _NotificationDetail extends StatefulWidget {
  const _NotificationDetail({
    required this.noticeKey,
    required this.inbox,
    required this.refresh,
    required this.onViewPlan,
  });

  final String noticeKey;
  final ValueNotifier<NotificationInbox?> inbox;
  final Future<void> Function() refresh;
  final ValueChanged<DateTime> onViewPlan;

  @override
  State<_NotificationDetail> createState() => _NotificationDetailState();
}

class _NotificationDetailState extends State<_NotificationDetail> {
  final _added = <String, DateTime>{};
  bool _editing = false;
  bool _reviewing = false;

  Future<void> _editEvent(AndroidNotice notice, ExtractedEvent? event) async {
    final saved = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => EventEditor(notice: notice, event: event),
      ),
    );
    if (mounted && saved != null) await widget.refresh();
  }

  Future<void> _add(
    AndroidNotice notice,
    String id,
    ExtractedEvent event,
    DateTime? day,
  ) async {
    if (_editing) return;
    _editing = true;
    try {
      final saved = await Navigator.of(context).push<DateTime>(
        MaterialPageRoute(
          builder: (_) => TaskEditor(
            day: day,
            draft: TaskDraft(
              id: id,
              title: event.title,
              location: event.location,
              priority: event.priority,
              people: event.people,
              start: eventMinutes(event.time),
              duration: event.durationMinutes,
            ),
          ),
        ),
      );
      if (!mounted || saved == null) return;
      setState(() => _added[id] = saved);
      if (planDayKey(saved) !=
          (event.taskDay ?? event.date ?? planDayKey(notice.localPostedAt))) {
        try {
          await NotificationInbox.saveEvent(
            notice: notice,
            previous: event,
            text: notice.text,
            events: [
              {...event.fields, 'task_day': planDayKey(saved)},
            ],
          );
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(const SnackBar(content: Text('行程已保存，原消息的日期关联未更新。')));
          }
        }
      }
    } finally {
      _editing = false;
    }
  }

  void _viewPlan(DateTime day) {
    Navigator.of(context).popUntil((route) => route.isFirst);
    widget.onViewPlan(day);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('事件详情')),
    body: SafeArea(
      child: ValueListenableBuilder(
        valueListenable: widget.inbox,
        builder: (context, inbox, _) {
          if (inbox == null) return const Center(child: Text('本机通知读取失败。'));
          final notice = inbox.entries
              .where((entry) => entry.key == widget.noticeKey)
              .firstOrNull;
          if (!inbox.authorized && notice?.local != true) {
            return const Center(child: Text('通知读取权限已关闭。'));
          }
          if (notice == null) return const Center(child: Text('这条通知已不在收件箱中。'));
          return _content(context, notice);
        },
      ),
    ),
  );

  Widget _content(BuildContext context, AndroidNotice notice) {
    final theme = Theme.of(context);
    final result = notice.analysis;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            Text(
              '${notice.source} · ${_postedAt(notice)}',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            if (notice.title.isNotEmpty)
              SelectableText(notice.title, style: theme.textTheme.titleLarge),
            if (notice.text.isNotEmpty) ...[
              const SizedBox(height: 8),
              SelectableText(notice.text),
            ],
            const SizedBox(height: 24),
            if (result == null) ...[
              Semantics(
                liveRegion: true,
                child: Text(_extractionStatus(notice)),
              ),
              if (!notice.automatic && !notice.sensitive)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => _openModelSettings(context),
                    child: const Text('打开 AI 模型设置'),
                  ),
                ),
            ],
            if (result != null) ...[
              Text(
                notice.local ? '事件信息' : '提取结果',
                style: theme.textTheme.titleMedium,
              ),
              if (result.events.isEmpty || result.events.length > 1)
                Text(result.summary),
              for (final event in result.events)
                _EventCard(
                  event,
                  showEvidence:
                      event.evidence != notice.text &&
                      event.evidence != notice.title,
                  onEdit: () => _editEvent(notice, event),
                  action: event.validity == EventValidity.invalid
                      ? null
                      : event.kind == EventKind.newEvent
                      ? _scheduleAction(notice, event)
                      : _associationAction(notice, event),
                ),
            ],
            if (!notice.sensitive &&
                (result?.events.isEmpty ?? !notice.automatic))
              TextButton.icon(
                onPressed: () => _editEvent(notice, null),
                icon: const Icon(Icons.edit_note),
                label: const Text('手动整理事件'),
              ),
          ],
        ),
      ),
    );
  }

  Widget _scheduleAction(AndroidNotice notice, ExtractedEvent event) {
    final id = notificationTaskId(notice, event);
    final day = eventDate(event.date) ?? planDay(notice.localPostedAt);
    final linkedDay = _added[id] ?? eventDate(event.taskDay) ?? day;
    return Consumer(
      builder: (context, ref, _) {
        final added =
            ref
                .watch(itineraryProvider(linkedDay))
                .asData
                ?.value
                .tasks
                .any((task) => task.id == id) ==
            true;
        return added
            ? TextButton.icon(
                onPressed: () => _viewPlan(linkedDay),
                icon: const Icon(Icons.check),
                label: const Text('已加入 · 查看行程'),
              )
            : FilledButton.tonalIcon(
                onPressed: () => _add(notice, id, event, day),
                icon: const Icon(Icons.event_available_outlined),
                label: const Text('加入行程'),
              );
      },
    );
  }

  Widget _associationAction(AndroidNotice notice, ExtractedEvent event) {
    final id = notificationTaskId(notice, event);
    return Consumer(
      builder: (context, ref, _) {
        final association = ref.watch(
          notificationAssociationsProvider.select((links) => links[id]),
        );
        if (association == null) return const SizedBox.shrink();
        final target = association.target;
        if (target == null) {
          if (association.applied) return const Text('已按此通知调整');
          if (association.needsChoice) {
            return FilledButton.tonalIcon(
              onPressed: () => _choose(ref, id, event, association.candidates),
              icon: const Icon(Icons.link),
              label: const Text('选择关联行程'),
            );
          }
          return Text(association.dismissed ? '已忽略此关联' : '未找到相关行程');
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '已关联：${target.task.title}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text(_candidateDetails(target)),
            if (association.applied) const Text('已按此通知调整'),
            if (target.evidence.isNotEmpty) Text(target.evidence.join('、')),
            if (association.impact.alerts.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '请核对行程',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              for (final alert in association.impact.alerts) Text(alert),
            ],
            TextButton.icon(
              onPressed: () => _viewPlan(target.day),
              icon: const Icon(Icons.event_outlined),
              label: const Text('查看关联行程'),
            ),
            if (association.impact.replanningStart != null)
              FilledButton.tonalIcon(
                onPressed: () => _reviewReplanning(ref, id, event, target),
                icon: const Icon(Icons.alt_route),
                label: const Text('对比重规划方案'),
              ),
            if (association.impact.steps.isNotEmpty)
              _ImpactPreview(association.impact.steps),
            if (association.impact.replanningStart case final start?)
              if (ref.watch(itineraryProvider(target.day)).asData?.value
                  case final plan?)
                EnergyImpact(
                  day: target.day,
                  tasks: plan.tasks,
                  starts: {target.task.id: start},
                ),
          ],
        );
      },
    );
  }

  Future<void> _reviewReplanning(
    WidgetRef ref,
    String id,
    ExtractedEvent event,
    ScheduleCandidate target,
  ) async {
    if (_reviewing) return;
    _reviewing = true;
    try {
      final day = target.day;
      final plan = await ref.read(itineraryProvider(day).future);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final task = plan.tasks
          .where((task) => task.id == target.task.id)
          .firstOrNull;
      if (plan.appliedNotices.contains(id)) {
        throw const FormatException('这条通知的方案已应用。');
      }
      if (task == null) throw const FormatException('关联行程已更新，请刷新通知。');
      final current = ScheduleCandidate(day, task, target.evidence);
      final start = notificationImpact(
        event,
        current,
        plan.tasks,
      ).replanningStart;
      if (start == null) throw const FormatException('请核对最新行程时间。');
      final now = DateTime.now();
      final from = day == planDay(now) ? now.hour * 60 + now.minute : 0;
      final (:analysis, :options) = PlanController.planner.replanChange(
        plan.tasks,
        task.id,
        start,
        lockAnchor: event.kind == EventKind.changed && event.time != null,
        from: from,
      );
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      final applied = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => ReviewPage(
            day: day,
            plan: plan,
            analysis: analysis,
            options: options,
            minimumStarts: {task.id: start},
            locked: {
              if (event.kind == EventKind.changed && event.time != null)
                task.id,
            },
            noticeId: id,
          ),
        ),
      );
      if (!mounted || applied != true) return;
      try {
        if (widget.inbox.value case final inbox?) {
          await ref
              .read(notificationAssociationsProvider.notifier)
              .refresh(inbox);
        }
      } catch (_) {
        // The plan and its notification marker are already saved.
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) _viewPlan(day);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException ? error.message : '暂时无法生成方案，请重试。',
            ),
          ),
        );
      }
    } finally {
      _reviewing = false;
    }
  }

  Future<void> _choose(
    WidgetRef ref,
    String id,
    ExtractedEvent event,
    List<ScheduleCandidate> candidates,
  ) async {
    final choice = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('选择关联行程'),
        children: [
          for (final (index, candidate) in candidates.indexed)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, index),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(candidate.task.title),
                subtitle: Text(
                  [
                    _candidateDetails(candidate),
                    ...candidate.evidence,
                  ].join(' · '),
                ),
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, -1),
            child: const Text('忽略关联'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    try {
      await ref
          .read(notificationAssociationsProvider.notifier)
          .choose(id, event, choice < 0 ? null : candidates[choice]);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException ? error.message : '保存关联失败，请重试。',
            ),
          ),
        );
      }
    }
  }

  String _candidateDetails(ScheduleCandidate candidate) => [
    '${planDayLabel(candidate.day)} ${clockTime(candidate.task.start)}',
    if (candidate.task.location.isNotEmpty) candidate.task.location,
  ].join(' · ');
}

class _ImpactPreview extends StatelessWidget {
  const _ImpactPreview(this.steps);

  final List<ImpactStep> steps;

  String _time(int minutes) {
    if (minutes >= 0) return clockTime(minutes);
    final daysBack = (-minutes + minutesPerDay - 1) ~/ minutesPerDay;
    final day = daysBack == 1 ? '前一日' : '$daysBack 天前';
    return '$day ${clockTime(minutes % minutesPerDay)}';
  }

  String? _reason(ImpactStep step) {
    final predecessor = step.predecessor;
    if (predecessor == null) return null;
    if (step.earliest == null) return '请先核对前置行程「${predecessor.title}」。';
    if (step.absorbed) return '「${predecessor.title}」的延误已被本段缓冲吸收。';
    if (!step.worsens) return '「${predecessor.title}」更早就绪。';
    final transfer = step.task.transfer;
    return transfer == 0
        ? '需要等「${predecessor.title}」完成。'
        : '「${predecessor.title}」完成后需转场 $transfer 分钟。';
  }

  String? _timeRisk(ImpactStep step) {
    if (!step.worsens || step.lateMinutes <= 0) return null;
    final late = '晚 ${step.lateMinutes} 分钟';
    return switch (step.task.timing) {
      Timing.flexible => '预计$late',
      Timing.reservation => '可能错过预约（$late）',
      Timing.fixed => '可能赶不上固定时间（$late）',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('事件影响预览', style: theme.textTheme.titleMedium),
          for (final step in steps)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '「${step.task.title}」',
                    style: theme.textTheme.titleSmall,
                  ),
                  Text(
                    [
                      '原定 ${_time(step.task.start)}',
                      if (step.earliest != null &&
                          step.baseline != step.task.start)
                        '变动前最早 ${_time(step.baseline)}',
                      if (step.earliest case final earliest?)
                        '预计最早 ${_time(earliest)}'
                      else
                        '时间待核对',
                    ].join(' · '),
                  ),
                  if (_reason(step) case final reason?) Text(reason),
                  if (step.ripple case final row?) ...[
                    if (row.absorbedMinutes > 0 && !row.absorbed)
                      Text('本段吸收 ${row.absorbedMinutes} 分钟延误'),
                    if (row.limit != null && row.cause == null && row.delta > 0)
                      Text(row.marginLabel),
                  ],
                  if (_timeRisk(step) case final risk?)
                    Text(
                      risk,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

String _extractionStatus(AndroidNotice notice) {
  if (notice.sensitive) return '包含验证码，这条通知只保存在本机。';
  if (!notice.automatic) return '尚未解析，检查通知读取开关和 AI 模型设置。';
  if (notice.retrying) return '${notice.error} 稍后会自动重试。';
  return notice.error.isNotEmpty ? notice.error : '正在用 AI 解析…';
}

class _EventCard extends StatelessWidget {
  const _EventCard(
    this.event, {
    required this.onEdit,
    required this.showEvidence,
    this.action,
  });
  final bool showEvidence;
  final VoidCallback onEdit;

  final ExtractedEvent event;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final original = [
      event.originalDate,
      event.originalTime,
    ].nonNulls.join(' ');
    final time = [event.date, event.time].nonNulls.join(' ');
    return Card.filled(
      semanticContainer: false,
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(event.kind.label, style: theme.textTheme.labelLarge),
                      Text(event.title, style: theme.textTheme.titleMedium),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: onEdit,
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('核对事件'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (original.isNotEmpty) Text('原时间　$original'),
            if (time.isNotEmpty)
              Text('${event.kind == EventKind.newEvent ? '时间' : '新时间'}　$time'),
            if (time.isEmpty &&
                original.isEmpty &&
                event.kind == EventKind.newEvent)
              const Text('时间待确认'),
            if (event.delayMinutes case final minutes?)
              Text('预计延后　$minutes 分钟'),
            if (event.aiReview) Text(event.reviewNote),
            if (event.validity == EventValidity.pending &&
                event.kind != EventKind.newEvent)
              const Text('变动待确认'),
            Text(
              [
                '重要程度 ${event.priority.label}',
                event.validity.label,
                if (event.confidence case final score?)
                  '提取置信度 ${(score * 100).round()}%',
                if (event.revision > 0)
                  '手动保存'
                else if (event.confidence == null)
                  '未提供置信度',
              ].join(' · '),
              style: theme.textTheme.bodySmall,
            ),
            if (event.people.isNotEmpty) Text('参与人　${event.people.join('、')}'),
            if (event.durationMinutes case final minutes?)
              Text('时长　$minutes 分钟'),
            if (event.originalLocation case final location?)
              Text('原地点　$location'),
            if (event.location case final location?) Text('地点　$location'),
            if (event.reference case final reference?) Text('行程编号　$reference'),
            if (showEvidence) ...[
              const SizedBox(height: 8),
              Text('原文依据', style: theme.textTheme.labelMedium),
              SelectableText(event.evidence),
            ],
            if (action != null) ...[const SizedBox(height: 12), action!],
          ],
        ),
      ),
    );
  }
}

String _postedAt(AndroidNotice notice) {
  final at = notice.localPostedAt;
  final hour = at.hour.toString().padLeft(2, '0');
  final minute = at.minute.toString().padLeft(2, '0');
  return '${at.year}年${at.month}月${at.day}日 $hour:$minute';
}

Future<void> _openModelSettings(BuildContext context) => Navigator.of(
  context,
).push<void>(MaterialPageRoute(builder: (_) => const NotificationModelPage()));
