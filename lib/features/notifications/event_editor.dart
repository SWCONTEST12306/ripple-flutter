import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../itinerary/day_picker.dart';
import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import '../settings/ai_notice.dart';
import 'event_context_dialog.dart';
import 'event_text.dart';
import 'event_understanding.dart';
import 'notification_analysis.dart';
import 'notification_event.dart';
import 'notification_inbox.dart';
import 'notification_model.dart';

class EventEditor extends ConsumerStatefulWidget {
  const EventEditor({
    super.key,
    this.notice,
    this.event,
    this.sharedText,
    this.day,
  });
  final AndroidNotice? notice;
  final ExtractedEvent? event;
  final String? sharedText;
  final DateTime? day;

  @override
  ConsumerState<EventEditor> createState() => _EventEditorState();
}

class _EventDraft {
  _EventDraft(this.event, DateTime? fallback)
    : evidence = event.evidence,
      title = event.title.characters.take(48).toString(),
      kind = event.kind,
      priority = event.priority,
      validity = event.validity,
      location = event.location ?? '',
      oldLocation = event.originalLocation ?? '',
      day =
          eventDate(event.date) ??
          (event.kind == EventKind.newEvent ? fallback : null),
      oldDay = eventDate(event.originalDate),
      time = eventMinutes(event.time),
      oldTime = eventMinutes(event.originalTime),
      delay = event.delayMinutes?.toString() ?? '',
      duration = event.durationMinutes?.toString() ?? '',
      people = event.people.join('、');

  final ExtractedEvent event;
  final String evidence;
  bool selected = true;
  String title, location, oldLocation, people, delay, duration;
  EventKind kind;
  TaskPriority priority;
  EventValidity validity;
  DateTime? day, oldDay;
  int? time, oldTime;

  static String? minuteError(String? s, int max) {
    if (s == null || s.isEmpty) return null;
    final value = int.tryParse(s);
    return value == null || value < 1 || value > max ? '请输入 1 到 $max 分钟' : null;
  }

  bool get invalid =>
      title.trim().isEmpty ||
      (kind == EventKind.delayed && minuteError(delay, 10080) != null) ||
      (kind != EventKind.cancelled && minuteError(duration, 1439) != null);

  Map<String, dynamic> fields(
    String source,
    AndroidNotice? notice,
    ExtractedEvent? previous,
  ) {
    final name = title.trim();
    final original = kind != EventKind.newEvent;
    final cancelled = kind == EventKind.cancelled;
    return {
      if (event.aiReview) ...event.fields,
      ...?previous?.fields,
      if (event.aiReview &&
          (kind != event.kind ||
              title.trim() != event.title ||
              oldDay != eventDate(event.originalDate) ||
              oldTime != eventMinutes(event.originalTime))) ...{
        'ai_candidates': null,
        'ai_reason': null,
        'activity': name,
      },
      'title': name,
      'kind': original ? kind.name : 'new',
      'priority': priority.name,
      'validity': validity.name,
      'tentative': validity == EventValidity.pending,
      'date': cancelled || day == null ? null : planDayKey(day!),
      'time': cancelled || time == null ? null : clockTime(time!),
      'original_date': !original || oldDay == null ? null : planDayKey(oldDay!),
      'original_time': !original || oldTime == null
          ? null
          : clockTime(oldTime!),
      'delay_minutes': kind == EventKind.delayed ? int.tryParse(delay) : null,
      'duration_minutes': cancelled ? null : int.tryParse(duration),
      'location': cancelled || location.trim().isEmpty ? null : location.trim(),
      'original_location': !original || oldLocation.trim().isEmpty
          ? null
          : oldLocation.trim(),
      'people': people
          .split(RegExp(r'[、,，\s]+'))
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList(),
      'evidence': event.aiReview ? evidence : previous?.evidence ?? source,
      if (previous != null && name != previous.title) 'activity': name,
      if (previous != null && notice != null) ...{
        'stable_id': notificationTaskId(notice, previous),
        if (previous.kind == EventKind.newEvent)
          'task_day':
              previous.taskDay ??
              previous.date ??
              planDayKey(notice.localPostedAt),
      },
      'revision': (previous?.revision ?? 0) + 1,
    };
  }
}

class _EventEditorState extends ConsumerState<EventEditor> {
  final _form = GlobalKey<FormState>();
  final _text = TextEditingController();
  final _received = DateTime.now();
  late List<_EventDraft> _drafts;
  int _index = 0;
  bool _saving = false;
  bool _analyzing = false;
  bool _sending = false;
  int _requestId = 0;
  late NotificationModel _model;
  late final Future<void> _configuration;
  String? _parsedText;
  _EventDraft get _draft => _drafts[_index];
  bool get _batch => _drafts.length > 1;

  @override
  void initState() {
    super.initState();
    _text.text = widget.sharedText ?? widget.notice?.text ?? '';
    if (_text.text.isEmpty && widget.notice != null) {
      _text.text = widget.notice!.title;
    }
    _suggest();
    if (widget.notice == null) {
      _configuration = _loadModel();
      if (widget.sharedText != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _analyze();
        });
      }
    }
  }

  Future<void> _loadModel() async {
    final model = await NotificationModel.readOrDefault();
    if (mounted) setState(() => _model = model);
  }

  void _suggest() {
    final text = _text.text.trim();
    final base = widget.notice?.localPostedAt ?? _received;
    _parsedText = text.isEmpty ? null : text;
    _index = 0;
    _drafts = [
      if (widget.event case final event?)
        _EventDraft(event, widget.day)
      else if (text.isEmpty)
        _EventDraft(
          ExtractedEvent.fromJson(EventText.suggest('', base)),
          widget.day,
        )
      else
        for (final fields in EventText.suggestAll(text, base))
          _EventDraft(ExtractedEvent.fromJson(fields), widget.day),
    ];
  }

  void _useLocal() {
    // Ignore any late response after the user has started editing locally.
    _requestId++;
    setState(() {
      _analyzing = false;
      _sending = false;
      _suggest();
    });
  }

  Future<void> _analyze({bool attach = false}) async {
    if (_analyzing || _saving || widget.notice != null) return;
    FocusScope.of(context).unfocus();
    final text = _text.text.trim();
    final messages = ScaffoldMessenger.of(context);
    if (text.isEmpty) {
      if (_parsedText != null) setState(_suggest);
      messages.showSnackBar(const SnackBar(content: Text('请先输入原文。')));
      return;
    }
    final id = ++_requestId;
    setState(() {
      _analyzing = true;
      if (!attach && widget.sharedText == null) _suggest();
    });
    try {
      await _configuration;
      if (!mounted || id != _requestId) return;
      final model = _model;
      final request = attach
          ? await showDialog<EventUnderstanding>(
              context: context,
              builder: (_) => EventContextDialog(
                model: model,
                text: text,
                repository: ref.read(planRepositoryProvider),
                day: EventUnderstanding.contextDay(text, _received, widget.day),
              ),
            )
          : EventUnderstanding(widget.day ?? planDay(_received), const []);
      if (request == null || !mounted || id != _requestId) return;
      setState(() => _sending = true);
      final events = await request.analyze(model, text, _received);
      if (!mounted || id != _requestId || _text.text.trim() != text) return;
      if (events.isEmpty) {
        messages.showSnackBar(
          const SnackBar(content: Text('未识别到明确安排，请核对下方内容。')),
        );
        return;
      }
      setState(() {
        _parsedText = text;
        _index = 0;
        _drafts = [for (final event in events) _EventDraft(event, widget.day)];
      });
    } on PlatformException catch (error) {
      if (!mounted || id != _requestId) return;
      final handled = await showAiFailureNotice(context, code: error.code);
      if (handled || !mounted || id != _requestId) return;
      final reason = error.message?.trim();
      messages.showSnackBar(
        SnackBar(
          content: Text(
            '${reason == null || reason.isEmpty ? '模型解析未完成。' : reason}请核对下方内容。',
          ),
        ),
      );
    } catch (error) {
      if (!mounted || id != _requestId) return;
      final reason = error is PlatformException && error.message != null
          ? error.message!
          : '模型解析未完成。';
      messages.showSnackBar(SnackBar(content: Text('$reason请核对下方内容。')));
    } finally {
      if (mounted && id == _requestId) {
        setState(() {
          _analyzing = false;
          _sending = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || _analyzing) return;
    final notice = widget.notice;
    final previous = widget.event;
    final text = _text.text.trim().isEmpty
        ? _draft.title.trim()
        : _text.text.trim();
    if ((_batch || _draft.event.aiReview) && _parsedText != _text.text.trim()) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('原文已修改，请重新从原文填入并核对事件。')));
      return;
    }
    final invalid = _drafts.indexWhere((d) => d.selected && d.invalid);
    if (invalid >= 0) {
      setState(() => _index = invalid);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _form.currentState!.validate();
      });
      return;
    }
    final events = [
      for (final (index, draft) in _drafts.indexed)
        if (draft.selected)
          {
            ...draft.fields(_batch ? draft.evidence : text, notice, previous),
            if (_batch) 'source_index': index,
          },
    ];
    if (events.isEmpty) return;
    setState(() => _saving = true);
    try {
      final key = await NotificationInbox.saveEvent(
        notice: notice,
        previous: previous,
        events: events,
        text: text,
        shared: widget.sharedText != null,
      );
      if (mounted) Navigator.pop(context, key);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error is PlatformException && error.message != null
                ? error.message!
                : '事件保存失败，请重试。',
          ),
        ),
      );
    }
  }

  Widget _choice<T>(
    String label,
    List<T> values,
    T value,
    String Function(T) name,
    ValueChanged<T> update,
    IconData icon,
  ) => DropdownButtonFormField<T>(
    key: ValueKey((label, value)),
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon),
    ),
    items: [
      for (final item in values)
        DropdownMenuItem(
          value: item,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18),
              const SizedBox(width: 8),
              Text(name(item)),
            ],
          ),
        ),
    ],
    onChanged: (next) => setState(() => update(next as T)),
  );

  Widget _when(bool old) {
    final date = old ? _draft.oldDay : _draft.day;
    final time = old ? _draft.oldTime : _draft.time;
    final prefix = old
        ? '原'
        : _draft.kind == EventKind.newEvent
        ? ''
        : '新';
    void setDay(DateTime? day) => setState(() {
      if (old) {
        _draft.oldDay = day;
      } else {
        _draft.day = day;
      }
    });
    void setTime(int? value) => setState(() {
      if (old) {
        _draft.oldTime = value;
      } else {
        _draft.time = value;
      }
    });
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        InputChip(
          label: Text(
            date == null ? '$prefix日期' : '$prefix ${planDayKey(date)}'.trim(),
          ),
          avatar: const Icon(Icons.calendar_today_outlined, size: 16),
          onDeleted: date == null ? null : () => setDay(null),
          onPressed: () async {
            final selected = await pickPlanDay(
              context,
              date ?? _draft.oldDay ?? widget.day,
            );
            if (mounted && selected != null) setDay(selected);
          },
        ),
        InputChip(
          label: Text(
            time == null ? '$prefix时间' : '$prefix ${clockTime(time)}'.trim(),
          ),
          avatar: const Icon(Icons.schedule, size: 16),
          onDeleted: time == null ? null : () => setTime(null),
          onPressed: () async {
            final selected = await showTimePicker(
              context: context,
              initialEntryMode: TimePickerEntryMode.input,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(alwaysUse24HourFormat: true),
                child: child!,
              ),
              initialTime: time == null
                  ? TimeOfDay.now()
                  : TimeOfDay(hour: time ~/ 60, minute: time % 60),
            );
            if (mounted && selected != null) {
              setTime(selected.hour * 60 + selected.minute);
            }
          },
        ),
      ],
    );
  }

  Widget _minutes(
    String label,
    String value,
    int max,
    ValueChanged<String> update,
    IconData icon,
  ) => TextFormField(
    key: ValueKey(label),
    initialValue: value,
    onChanged: update,
    keyboardType: TextInputType.number,
    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
    decoration: InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon),
      suffixText: '分钟',
    ),
    validator: (s) => _EventDraft.minuteError(s, max),
  );

  Widget _selection() => SizedBox(
    height: 64.0 * (_drafts.length > 3 ? 3 : _drafts.length),
    child: ListView.builder(
      primary: false,
      itemCount: _drafts.length,
      itemExtent: 64,
      itemBuilder: (context, i) {
        final d = _drafts[i];
        final day = d.day ?? d.oldDay;
        final time = d.time ?? d.oldTime;
        return ListTile(
          dense: true,
          selected: i == _index,
          selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          contentPadding: const EdgeInsets.only(right: 12),
          leading: Checkbox(
            value: d.selected,
            semanticLabel: '保存第${i + 1}项',
            onChanged: (v) => setState(() => d.selected = v!),
          ),
          title: Text(
            '${i + 1}. ${d.title.isEmpty ? '请填写事件名称' : d.title}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            [
              d.kind.label,
              if (day != null) planDayKey(day),
              if (time != null) clockTime(time),
            ].join('  '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Icon(
            i == _index ? Icons.edit_outlined : Icons.chevron_right,
            size: 18,
          ),
          onTap: () {
            FocusScope.of(context).unfocus();
            setState(() => _index = i);
          },
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final editing = widget.notice != null;
    final count = _drafts.where((d) => d.selected).length;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          editing
              ? '核对事件'
              : widget.sharedText != null
              ? '分享文本'
              : '录入事件',
        ),
        actions: [
          if (_sending)
            TextButton(onPressed: _useLocal, child: const Text('用本地结果'))
          else
            TextButton(
              onPressed: _saving || _analyzing || count == 0 ? null : _save,
              child: Text(_batch ? '保存 $count 项' : '保存事件'),
            ),
        ],
      ),
      body: AbsorbPointer(
        absorbing: _analyzing || _saving,
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Form(
                key: _form,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      if (editing || widget.sharedText != null) ...[
                        Text(
                          '原文',
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        SelectableText(widget.event?.evidence ?? _text.text),
                      ] else ...[
                        TextFormField(
                          controller: _text,
                          maxLines: 3,
                          minLines: 2,
                          maxLength: 4000,
                          decoration: const InputDecoration(
                            labelText: '原文（选填）',
                            hintText: '明天下午的会议提前到上午十点。',
                            counterText: '',
                            prefixIcon: Icon(Icons.notes_outlined),
                          ),
                        ),
                      ],
                      if (!editing)
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          children: [
                            TextButton.icon(
                              onPressed: () => _analyze(attach: true),
                              icon: const Icon(Icons.attach_file, size: 18),
                              label: const Text('附带行程'),
                            ),
                            FilledButton.tonalIcon(
                              onPressed: _analyzing ? null : _analyze,
                              icon: const Icon(
                                Icons.auto_fix_high_outlined,
                                size: 18,
                              ),
                              label: Text(
                                _analyzing
                                    ? '正在解析…'
                                    : widget.sharedText == null
                                    ? '从原文填入下方字段'
                                    : '重新解析',
                              ),
                            ),
                          ],
                        ),
                      if (_sending) const LinearProgressIndicator(),
                      if (_batch) ...[
                        Text('识别到 ${_drafts.length} 项，点选核对，勾选保存'),
                        _selection(),
                        Text(
                          '第 ${_index + 1} 项 · ${_draft.evidence}',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ],
                      if (_draft.event.aiReview) Text(_draft.event.reviewNote),
                      Column(
                        key: ObjectKey(_draft),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 12,
                        children: [
                          TextFormField(
                            initialValue: _draft.title,
                            onChanged: (value) =>
                                setState(() => _draft.title = value),
                            maxLength: 48,
                            decoration: const InputDecoration(
                              labelText: '事件名称',
                              counterText: '',
                              prefixIcon: Icon(Icons.title),
                            ),
                            validator: (value) =>
                                value == null || value.trim().isEmpty
                                ? '请填写事件名称'
                                : null,
                          ),
                          // The home record flow keeps the kind parsed from the
                          // text; only notification review may change it.
                          if (editing)
                            _choice(
                              '事件类型',
                              EventKind.values,
                              _draft.kind,
                              (v) => v.label,
                              (v) => _draft.kind = v,
                              Icons.category_outlined,
                            ),
                          if (_draft.kind != EventKind.newEvent) ...[
                            _when(true),
                            TextFormField(
                              key: const ValueKey('oldLocation'),
                              initialValue: _draft.oldLocation,
                              onChanged: (value) => _draft.oldLocation = value,
                              maxLength: 64,
                              decoration: const InputDecoration(
                                labelText: '原地点',
                                counterText: '',
                                prefixIcon: Icon(Icons.place_outlined),
                              ),
                            ),
                          ],
                          if (_draft.kind == EventKind.delayed)
                            _minutes(
                              '预计延后',
                              _draft.delay,
                              10080,
                              (v) => _draft.delay = v,
                              Icons.hourglass_bottom,
                            ),
                          if (_draft.kind != EventKind.cancelled) ...[
                            _when(false),
                            TextFormField(
                              key: const ValueKey('location'),
                              initialValue: _draft.location,
                              onChanged: (value) => _draft.location = value,
                              maxLength: 64,
                              decoration: InputDecoration(
                                labelText: _draft.kind == EventKind.newEvent
                                    ? '地点'
                                    : '新地点',
                                counterText: '',
                                prefixIcon: const Icon(Icons.place_outlined),
                              ),
                            ),
                            _minutes(
                              '时长',
                              _draft.duration,
                              1439,
                              (v) => _draft.duration = v,
                              Icons.timer_outlined,
                            ),
                          ],
                          TextFormField(
                            key: const ValueKey('people'),
                            initialValue: _draft.people,
                            onChanged: (value) => _draft.people = value,
                            decoration: const InputDecoration(
                              labelText: '参与人',
                              hintText: '多人用顿号分隔',
                              prefixIcon: Icon(Icons.people_outline),
                            ),
                          ),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 12,
                            children: [
                              Expanded(
                                child: _choice(
                                  '重要程度',
                                  TaskPriority.values,
                                  _draft.priority,
                                  (v) => v.label,
                                  (v) => _draft.priority = v,
                                  Icons.flag_outlined,
                                ),
                              ),
                              Expanded(
                                child: _choice(
                                  '有效状态',
                                  EventValidity.values,
                                  _draft.validity,
                                  (v) => v.label,
                                  (v) => _draft.validity = v,
                                  Icons.fact_check_outlined,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      Text(
                        '事件在本机最多保留 7 天。保存后可查看关联或加入行程，已有日程保持原样。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
