import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../notifications/event_text.dart';
import '../notifications/event_understanding.dart';
import '../notifications/notification_event.dart';
import '../notifications/notification_inbox.dart';
import '../notifications/notification_model.dart';
import '../settings/ai_notice.dart';
import 'day_picker.dart';
import 'energy_editor.dart';
import 'duration_memory.dart';
import 'itinerary.dart';
import 'itinerary_graph.dart';
import 'micro_steps_page.dart';
import 'plan_controller.dart';
import 'personal_memory_page.dart';

class TaskDraft {
  const TaskDraft({
    required this.id,
    required this.title,
    this.location,
    this.priority = TaskPriority.normal,
    this.people = const [],
    this.start,
    this.duration,
  });

  final String id;
  final String title;
  final String? location;
  final TaskPriority priority;
  final List<String> people;
  final int? start;
  final int? duration;
}

/// A parsed sentence item, before it is copied into the manual form.
class _ParsedDraft {
  _ParsedDraft({
    required this.id,
    required this.title,
    required this.day,
    required this.start,
    required this.duration,
    required this.location,
    required this.people,
    required this.priority,
    required this.timing,
    required this.tentative,
    this.energy,
    this.fromAI = false,
  });

  static _ParsedDraft? fromFields(
    Map<String, dynamic> fields, {
    required String id,
    required DateTime fallbackDay,
    bool fromAI = false,
  }) {
    final kind = fields['kind'] as String? ?? 'new';
    if (kind == 'cancelled') return null;
    final title = (fields['title'] as String? ?? '').trim();
    if (title.isEmpty || title == '晚到') return null;
    final day =
        eventDate(fields['date'] as String?) ??
        eventDate(fields['original_date'] as String?) ??
        eventDate(fields['task_day'] as String?) ??
        fallbackDay;
    var start = eventMinutes(fields['time'] as String?);
    if (start == null) {
      final original = eventMinutes(fields['original_time'] as String?);
      if (original != null) {
        final delay = fields['delay_minutes'];
        start = original + (delay is int && delay > 0 ? delay : 0);
      }
    }
    final rawDuration = fields['duration_minutes'];
    final duration =
        rawDuration is int && rawDuration > 0 && rawDuration < minutesPerDay
        ? rawDuration
        : 30;
    var location = (fields['location'] as String? ?? '').trim();
    if (location.isEmpty) {
      location = (fields['original_location'] as String? ?? '').trim();
    }
    final rawPeople = fields['people'];
    final people = rawPeople is List
        ? rawPeople
              .whereType<String>()
              .map((name) => name.trim())
              .where((name) => name.isNotEmpty)
              .toList()
        : const <String>[];
    final priority = switch (fields['priority']) {
      'high' => TaskPriority.high,
      'low' => TaskPriority.low,
      _ => TaskPriority.normal,
    };
    final timing =
        Timing.values
            .where((value) => value.name == fields['timing'])
            .firstOrNull ??
        Timing.flexible;
    return _ParsedDraft(
      id: id,
      title: title.characters.take(48).toString(),
      day: planDay(day),
      start: min(max(start ?? 14 * 60, 0), minutesPerDay - 1),
      duration: duration,
      location: location.characters.take(64).toString(),
      people: people,
      priority: priority,
      timing: timing,
      tentative:
          fields['tentative'] == true || fields['validity'] == 'pending',
      energy: TaskEnergy.tryParse(fields['energy']),
      fromAI: fromAI,
    );
  }

  final String id;
  final String title;
  final DateTime day;
  final int start;
  final int duration;
  final String location;
  final List<String> people;
  final TaskPriority priority;
  final Timing timing;
  final bool tentative;
  final TaskEnergy? energy;
  final bool fromAI;
  bool selected = true;
}

class TaskEditor extends ConsumerStatefulWidget {
  const TaskEditor({
    super.key,
    required this.day,
    this.task,
    this.draft,
    this.initialText,
  });

  final DateTime? day;
  final ItineraryTask? task;
  final TaskDraft? draft;

  /// A shared or previously entered sentence, parsed locally on open.
  final String? initialText;

  @override
  ConsumerState<TaskEditor> createState() => _TaskEditorState();
}

class _TaskEditorState extends ConsumerState<TaskEditor> {
  final _form = GlobalKey<FormState>();
  late final _title = TextEditingController(
    text: widget.task?.title ?? widget.draft?.title,
  );
  late final _location = TextEditingController(
    text: widget.task?.location ?? widget.draft?.location,
  );
  late final _people = TextEditingController(
    text: widget.task?.people.join('、') ?? widget.draft?.people.join('、'),
  );
  late final _duration = TextEditingController(
    text: '${widget.task?.duration ?? widget.draft?.duration ?? 30}',
  );
  late final _transfer = TextEditingController(
    text: '${widget.task?.transfer ?? 0}',
  );
  late final _sentence = TextEditingController(text: widget.initialText ?? '');
  late DateTime? _day = widget.day;
  late int? _start = widget.draft == null
      ? widget.task?.start ?? 14 * 60
      : widget.draft!.start;
  late Timing _timing = widget.task?.timing ?? Timing.flexible;
  late TaskPriority _priority =
      widget.task?.priority ?? widget.draft?.priority ?? TaskPriority.normal;
  late final _after = {...?widget.task?.after};
  late TaskEnergy? _energy = widget.task?.energyOverride;
  List<_ParsedDraft> _drafts = const [];
  String _draftSource = '本地';
  bool _aiBusy = false;
  String? _error;
  bool _saving = false;

  bool get _canUseSentence => widget.task == null && widget.draft == null;

  @override
  void initState() {
    super.initState();
    if (_canUseSentence && widget.initialText?.trim().isNotEmpty == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _parseLocally(announce: false);
      });
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _people.dispose();
    _duration.dispose();
    _transfer.dispose();
    _sentence.dispose();
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _showSource() async {
    try {
      final inbox = await NotificationInbox.read();
      if (!mounted) return;
      final notice = inbox.entries
          .where(
            (item) =>
                (item.local || inbox.authorized) &&
                item.analysis?.events.any(
                      (event) =>
                          notificationTaskId(item, event) == widget.task!.id,
                    ) ==
                    true,
          )
          .firstOrNull;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('事件来源'),
          scrollable: true,
          content: notice == null
              ? const Text('最近 7 天的收件箱中已找不到这条原文。')
              : SelectableText(
                  [
                    '${notice.source} · ${planDayLabel(notice.localPostedAt)} ${clockTime(notice.localPostedAt.hour * 60 + notice.localPostedAt.minute)}',
                    if (notice.title.isNotEmpty) notice.title,
                    notice.text,
                  ].join('\n\n'),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('暂时无法读取来源，请重试。')));
      }
    }
  }

  Future<void> _pickTime() async {
    final start = _start ?? 14 * 60;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: start ~/ 60, minute: start % 60),
      initialEntryMode: TimePickerEntryMode.input,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (time != null && mounted) {
      setState(() => _start = time.hour * 60 + time.minute);
    }
  }

  Future<void> _pickDay() async {
    final day = await pickPlanDay(context, _day);
    if (!mounted || day == null || day == _day) return;
    setState(() {
      _day = day;
      _after.clear();
      _error = null;
    });
  }

  void _applyDraft(_ParsedDraft draft) {
    if (_saving) return;
    setState(() {
      _title.text = draft.title;
      _location.text = draft.location;
      _people.text = draft.people.join('、');
      _duration.text = '${draft.duration}';
      _day = draft.day;
      _start = draft.start;
      _timing = draft.timing;
      _priority = draft.priority;
      _energy = draft.energy;
      _after.clear();
      _transfer.text = '0';
      _error = null;
    });
  }

  void _acceptDrafts(List<_ParsedDraft> drafts, {required String source}) {
    if (!mounted) return;
    if (drafts.isEmpty) {
      _snack('未识别到可加入的事项，请补充事项名称或时间。');
      return;
    }
    setState(() {
      _drafts = drafts;
      _draftSource = source;
      _error = null;
    });
    _applyDraft(drafts.first);
    _snack(
      drafts.length == 1
          ? '$source已填入下方，请核对后保存。'
          : '$source识别到 ${drafts.length} 项，点选填入下方，或全部加入。',
    );
  }

  void _parseLocally({bool announce = true}) {
    if (_saving || _aiBusy) return;
    final text = _sentence.text.trim();
    if (text.isEmpty) {
      _snack('请先输入一句话。');
      return;
    }
    if (announce) FocusScope.of(context).unfocus();
    final now = DateTime.now();
    final fallbackDay = _day ?? planDay(now);
    final drafts = <_ParsedDraft>[];
    try {
      for (final (index, fields) in EventText.suggestAll(text, now).indexed) {
        final draft = _ParsedDraft.fromFields(
          fields,
          id: 'local-${now.microsecondsSinceEpoch}-$index',
          fallbackDay: fallbackDay,
        );
        if (draft != null) drafts.add(draft);
      }
    } catch (error) {
      debugPrint('Local event parse failed: $error');
      _snack('本地识别失败，请换个说法再试。');
      return;
    }
    _acceptDrafts(drafts, source: '本地识别');
  }

  Future<void> _parseWithAi() async {
    if (_saving || _aiBusy) return;
    final text = _sentence.text.trim();
    if (text.isEmpty) {
      _snack('请先输入一句话。');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _aiBusy = true;
      _error = null;
    });
    try {
      final model = await NotificationModel.readOrDefault();
      if (!mounted) return;
      final now = DateTime.now();
      final day = EventUnderstanding.contextDay(text, now, _day);
      var tasks = const <ItineraryTask>[];
      try {
        tasks = (await ref.read(itineraryProvider(day).future)).tasks;
      } catch (_) {
        // The schedule is optional context for the model.
      }
      if (!mounted) return;
      final events = await EventUnderstanding(
        day,
        tasks.take(EventUnderstanding.maxTasks).toList(),
      ).analyze(model, text, now);
      if (!mounted) return;
      final drafts = <_ParsedDraft>[];
      for (final (index, event) in events.indexed) {
        final draft = _ParsedDraft.fromFields(
          event.fields,
          id: 'ai-${now.microsecondsSinceEpoch}-$index',
          fallbackDay: _day ?? planDay(now),
          fromAI: true,
        );
        if (draft != null) drafts.add(draft);
      }
      _acceptDrafts(drafts, source: 'AI 识别');
    } on PlatformException catch (error) {
      if (mounted) {
        final handled = await showAiFailureNotice(context, code: error.code);
        if (!handled && mounted) {
          _snack(
            error.message?.trim().isNotEmpty == true
                ? error.message!
                : 'AI 识别失败，请稍后重试。',
          );
        }
      }
    } on FormatException catch (error) {
      if (mounted) {
        _snack(
          error.message.isEmpty ? 'AI 返回的内容无法使用，请重试。' : error.message,
        );
      }
    } catch (_) {
      if (mounted) _snack('AI 识别失败，请稍后重试。');
    } finally {
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  ItineraryTask _draftTask(_ParsedDraft draft) => ItineraryTask(
    id: draft.id,
    title: draft.title,
    start: draft.start,
    duration: draft.duration,
    location: draft.location,
    timing: draft.timing,
    priority: draft.priority,
    energyOverride: draft.energy,
    people: draft.people,
  );

  Future<void> _saveAllDrafts() async {
    if (_saving || _aiBusy) return;
    final selected = _drafts.where((draft) => draft.selected).toList();
    if (selected.isEmpty) {
      _snack('请先勾选要加入行程的事项。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      for (final draft in selected) {
        await ref
            .read(itineraryProvider(draft.day).notifier)
            .saveTask(_draftTask(draft));
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, selected.first.day);
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = '保存失败，请重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _change(
    Future<void> Function(PlanController) operation, {
    ItineraryTask? openSteps,
  }) async {
    if (_saving) return;
    final day = _day!;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await operation(ref.read(itineraryProvider(day).notifier));
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        if (openSteps == null) {
          Navigator.pop(context, day);
        } else {
          Navigator.of(context).pushReplacement<void, DateTime>(
            MaterialPageRoute(
              builder: (_) => MicroStepsPage(day: day, task: openSteps),
            ),
            result: day,
          );
        }
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = '保存失败，请重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _save({bool decompose = false}) {
    if (!_form.currentState!.validate()) return;
    final start = _start;
    if (_day == null || start == null) {
      setState(() => _error = _day == null ? '请选择行程日期。' : '请选择开始时间。');
      return;
    }
    final draft = widget.draft;
    final task = ItineraryTask(
      id:
          widget.task?.id ??
          draft?.id ??
          'task-${DateTime.now().microsecondsSinceEpoch}',
      title: _title.text.trim(),
      start: start,
      duration: int.parse(_duration.text),
      location: _location.text.trim(),
      timing: _timing,
      priority: _priority,
      energyOverride: _energy,
      steps: widget.task?.steps ?? const [],
      people: _people.text
          .split(RegExp(r'[、,，;；\n]'))
          .map((name) => name.trim())
          .where((name) => name.isNotEmpty)
          .toSet(),
      transfer: _after.isEmpty ? 0 : int.parse(_transfer.text),
      after: _after,
    );
    _change(
      (controller) => draft == null
          ? controller.saveTask(task, userReschedule: widget.task != null)
          : controller.addImportedTask(task),
      openSteps: decompose ? task : null,
    );
  }

  Future<void> _delete() async {
    final task = widget.task!;
    final used =
        ref
            .read(itineraryProvider(_day!))
            .asData
            ?.value
            .tasks
            .any((item) => item.after.contains(task.id)) ==
        true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('删除「${task.title}」？'),
        content: Text(used ? '以这项为前置行程的关联也会解除。' : '这项行程将从时间轴移除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _change((controller) => controller.deleteTask(task));
    }
  }

  Widget _minutes(
    String label,
    TextEditingController controller, {
    required IconData icon,
  }) => TextFormField(
    controller: controller,
    decoration: InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon),
      suffixText: '分钟',
    ),
    keyboardType: TextInputType.number,
    inputFormatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(4),
    ],
    validator: (value) {
      final number = int.tryParse(value ?? '');
      return number != null && number < minutesPerDay ? null : '请输入 0–1439 分钟';
    },
  );

  static IconData _timingIcon(Timing timing) => switch (timing) {
    Timing.fixed => Icons.lock_outline,
    Timing.reservation => Icons.event_outlined,
    Timing.flexible => Icons.swap_horiz,
  };

  static IconData _priorityIcon(TaskPriority priority) => switch (priority) {
    TaskPriority.high => Icons.priority_high,
    TaskPriority.normal => Icons.drag_handle,
    TaskPriority.low => Icons.low_priority,
  };

  Widget _meta(IconData icon, String text) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
        ),
      ],
    );
  }

  Widget _sentenceCard() {
    final theme = Theme.of(context);
    final selectedCount = _drafts.where((draft) => draft.selected).length;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.notes_outlined, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '一句话添加',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _sentence,
              minLines: 2,
              maxLines: 4,
              enabled: !_saving && !_aiBusy,
              decoration: const InputDecoration(
                hintText: '例如：明天下午两点在会议室 A 开会，时长 1 小时，和小明一起',
                prefixIcon: Icon(Icons.chat_bubble_outline),
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: _saving || _aiBusy ? null : _parseLocally,
                  icon: const Icon(Icons.offline_bolt_outlined),
                  label: const Text('本地识别'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _saving || _aiBusy ? null : _parseWithAi,
                  icon: _aiBusy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.auto_awesome_outlined),
                  label: Text(_aiBusy ? '正在识别…' : 'AI 识别'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '本地识别只在本机匹配；AI 识别会使用设置中的模型。',
              style: theme.textTheme.bodySmall,
            ),
            if (_drafts.isNotEmpty) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Icon(
                    Icons.checklist_outlined,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _drafts.length == 1
                          ? '$_draftSource结果（点击填入下方）'
                          : '识别到 ${_drafts.length} 项，点击填入下方，或勾选全部加入',
                      style: theme.textTheme.labelLarge,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (final draft in _drafts)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: _saving ? null : () => _applyDraft(draft),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Checkbox(
                            value: draft.selected,
                            onChanged: _saving
                                ? null
                                : (value) => setState(
                                    () => draft.selected = value ?? false,
                                  ),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        draft.title,
                                        style: theme.textTheme.titleSmall,
                                      ),
                                    ),
                                    if (draft.tentative)
                                      Tooltip(
                                        message: '可能或待定',
                                        child: Icon(
                                          Icons.help_outline,
                                          size: 16,
                                          color: theme
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                      ),
                                    if (draft.fromAI)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          left: 4,
                                        ),
                                        child: Tooltip(
                                          message: 'AI 识别',
                                          child: Icon(
                                            Icons.auto_awesome_outlined,
                                            size: 16,
                                            color: theme.colorScheme.primary,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 4,
                                  children: [
                                    _meta(
                                      Icons.calendar_today_outlined,
                                      planDayLabel(draft.day),
                                    ),
                                    _meta(
                                      Icons.schedule,
                                      clockTime(draft.start),
                                    ),
                                    _meta(
                                      Icons.timer_outlined,
                                      '${draft.duration} 分钟',
                                    ),
                                    if (draft.location.isNotEmpty)
                                      _meta(
                                        Icons.place_outlined,
                                        draft.location,
                                      ),
                                    if (draft.people.isNotEmpty)
                                      _meta(
                                        Icons.people_outline,
                                        draft.people.join('、'),
                                      ),
                                    if (draft.timing != Timing.flexible)
                                      _meta(
                                        _timingIcon(draft.timing),
                                        draft.timing.label,
                                      ),
                                    if (draft.priority != TaskPriority.normal)
                                      _meta(
                                        Icons.flag_outlined,
                                        '优先级${draft.priority.label}',
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: _saving
                                ? null
                                : () => setState(() {
                                    _drafts = [
                                      for (final item in _drafts)
                                        if (item != draft) item,
                                    ];
                                  }),
                            icon: const Icon(Icons.delete_outline, size: 20),
                            tooltip: '移除这一项',
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (_drafts.length > 1)
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonalIcon(
                    onPressed: _saving || _aiBusy ? null : _saveAllDrafts,
                    icon: const Icon(Icons.playlist_add_check),
                    label: Text('全部加入行程（$selectedCount）'),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final day = _day;
    final plan = day == null ? null : ref.watch(itineraryProvider(day));
    final busy = _saving || _aiBusy || plan?.isLoading == true || plan?.hasError == true;
    final tasks = plan?.asData?.value.tasks ?? const <ItineraryTask>[];
    final otherTasks = tasks.where((task) => task.id != widget.task?.id);
    final blocked =
        widget.task == null || !tasks.any((t) => t.id == widget.task!.id)
        ? const <String>{}
        : ItineraryGraph(tasks).reachable(widget.task!.id);
    final draft = widget.draft;
    final start = _start;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          draft != null
              ? '加入行程'
              : widget.task == null
              ? '添加行程'
              : '编辑行程',
        ),
        actions: [
          if (widget.task?.id.startsWith('notice-') == true)
            IconButton(
              onPressed: _showSource,
              icon: const Icon(Icons.source_outlined),
              tooltip: '查看事件来源',
            ),
          if (widget.task != null)
            IconButton(
              onPressed: _saving ? null : _delete,
              icon: const Icon(Icons.delete_outline),
              tooltip: '删除行程',
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(22, 16, 22, 32),
              child: Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_canUseSentence) ...[
                      _sentenceCard(),
                      const SizedBox(height: 20),
                    ],
                    TextFormField(
                      controller: _title,
                      maxLength: max(
                        48,
                        (draft?.title ?? widget.task?.title ?? '')
                            .characters
                            .length,
                      ),
                      decoration: const InputDecoration(
                        labelText: '行程名称',
                        prefixIcon: Icon(Icons.title),
                      ),
                      validator: (value) =>
                          value == null || value.trim().isEmpty
                          ? '请输入行程名称'
                          : null,
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: _location,
                      maxLength: max(
                        64,
                        (draft?.location ?? widget.task?.location ?? '')
                            .characters
                            .length,
                      ),
                      decoration: const InputDecoration(
                        labelText: '地点（选填）',
                        prefixIcon: Icon(Icons.place_outlined),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: _people,
                      maxLength: max(
                        100,
                        (widget.task?.people ?? widget.draft?.people ?? [])
                            .join('、')
                            .characters
                            .length,
                      ),
                      decoration: const InputDecoration(
                        labelText: '参与人（选填）',
                        hintText: '多人可用顿号分隔',
                        prefixIcon: Icon(Icons.people_outline),
                      ),
                    ),
                    if (_canUseSentence && !_saving)
                      PlaceHint(people: _people, location: _location),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _saving || widget.task != null
                          ? null
                          : _pickDay,
                      icon: const Icon(Icons.calendar_today_outlined),
                      label: Text(
                        day == null ? '选择日期' : planDayLabel(day),
                      ),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: _saving ? null : _pickTime,
                      icon: const Icon(Icons.schedule),
                      label: Text(
                        start == null ? '选择开始时间' : '开始时间　${clockTime(start)}',
                      ),
                    ),
                    const SizedBox(height: 16),
                    _minutes('时长', _duration, icon: Icons.timer_outlined),
                    if (_canUseSentence && _timing == Timing.flexible && !_saving)
                      ValueListenableBuilder(
                        valueListenable: _title,
                        builder: (context, value, _) => _DurationHint(
                          title: value.text, day: day ?? planDay(DateTime.now()),
                          duration: _duration,
                        ),
                      ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<Timing>(
                      initialValue: _timing,
                      decoration: InputDecoration(
                        labelText: '时间约束',
                        prefixIcon: Icon(_timingIcon(_timing)),
                      ),
                      items: [
                        for (final timing in Timing.values)
                          DropdownMenuItem(
                            value: timing,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(_timingIcon(timing), size: 18),
                                const SizedBox(width: 8),
                                Text(timing.label),
                              ],
                            ),
                          ),
                      ],
                      onChanged: _saving
                          ? null
                          : (value) => setState(() => _timing = value!),
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<TaskPriority>(
                      initialValue: _priority,
                      decoration: InputDecoration(
                        labelText: '优先级',
                        prefixIcon: Icon(_priorityIcon(_priority)),
                      ),
                      items: [
                        for (final priority in TaskPriority.values)
                          DropdownMenuItem(
                            value: priority,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(_priorityIcon(priority), size: 18),
                                const SizedBox(width: 8),
                                Text(priority.label),
                              ],
                            ),
                          ),
                      ],
                      onChanged: _saving
                          ? null
                          : (value) => setState(() => _priority = value!),
                    ),
                    EnergyEditor(
                      title: _title,
                      duration: _duration,
                      initial: _energy,
                      onChanged: (value) => _energy = value,
                    ),
                    if (otherTasks.isNotEmpty) ...[
                      const SizedBox(height: 24),
                      Row(
                        children: [
                          Icon(
                            Icons.link_outlined,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '前置行程',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ],
                      ),
                      const Text('勾选必须先完成的行程。'),
                      for (final task in otherTasks)
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(task.title),
                          subtitle: Text(
                            blocked.contains(task.id)
                                ? '后续行程，不能设为前置'
                                : clockTime(task.start),
                          ),
                          value: _after.contains(task.id),
                          onChanged: _saving || blocked.contains(task.id)
                              ? null
                              : (selected) => setState(() {
                                  if (selected == true) {
                                    _after.add(task.id);
                                  } else {
                                    _after.remove(task.id);
                                  }
                                }),
                        ),
                    ],
                    if (_after.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      _minutes(
                        '前置行程结束后的转场时间',
                        _transfer,
                        icon: Icons.swap_horiz,
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 14),
                      Semantics(
                        liveRegion: true,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.error_outline,
                              size: 20,
                              color: Theme.of(context).colorScheme.error,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                _error!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 24),
                    if (plan?.hasError == true)
                      TextButton.icon(
                        onPressed: () =>
                            ref.invalidate(itineraryProvider(day!)),
                        icon: const Icon(Icons.refresh),
                        label: const Text('重新读取这一天的行程'),
                      ),
                    FilledButton.icon(
                      onPressed: busy ? null : _save,
                      icon: const Icon(Icons.check_circle_outline),
                      label: Text(_saving ? '正在保存…' : '保存行程'),
                    ),
                    OutlinedButton.icon(
                      onPressed: busy ? null : () => _save(decompose: true),
                      icon: const Icon(Icons.checklist_rounded),
                      label: const Text('保存并拆解微步'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DurationHint extends ConsumerWidget {
  const _DurationHint({required this.title, required this.day, required this.duration});
  final String title;
  final DateTime day;
  final TextEditingController duration;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = durationKey(title);
    if (key.isEmpty) return const SizedBox.shrink();
    final history = ref.watch(durationHistoryProvider(day)).asData?.value[key];
    final minutes = history?.suggested;
    if (minutes == null || history == null) return const SizedBox.shrink();
    return ValueListenableBuilder(
      valueListenable: duration,
      builder: (context, value, _) {
        final matches = int.tryParse(value.text) == minutes;
        return Card.filled(
          margin: const EdgeInsets.only(top: 8),
          child: ListTile(
            title: Text('同名任务通常用时 $minutes 分钟'),
            subtitle: Text('取自 ${history.daily.length} 天确认用时的中位数，同一天先取中位数。'),
            trailing: matches ? const Icon(Icons.check) : TextButton(
              onPressed: () => duration.text = minutes.toString(),
              child: const Text('采用'),
            ),
          ),
        );
      },
    );
  }
}
