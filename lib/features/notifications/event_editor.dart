import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../itinerary/day_picker.dart';
import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import 'event_text.dart';
import 'notification_analysis.dart';
import 'notification_event.dart';
import 'notification_inbox.dart';

class EventEditor extends StatefulWidget {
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
  State<EventEditor> createState() => _EventEditorState();
}

class _EventEditorState extends State<EventEditor> {
  final _form = GlobalKey<FormState>();
  final _text = TextEditingController();
  final _title = TextEditingController();
  final _location = TextEditingController();
  final _oldLocation = TextEditingController();
  final _delay = TextEditingController();
  final _duration = TextEditingController();
  final _people = TextEditingController();
  final _received = DateTime.now();
  late EventKind _kind;
  late TaskPriority _priority;
  late EventValidity _validity;
  DateTime? _day, _oldDay;
  int? _time, _oldTime;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _text.text = widget.sharedText ?? widget.notice?.text ?? '';
    if (_text.text.isEmpty && widget.notice != null) {
      _text.text = widget.notice!.title;
    }
    _fill(widget.event ?? _suggest());
  }

  ExtractedEvent _suggest() => ExtractedEvent.fromJson(
    EventText.suggest(
      _text.text.trim(),
      widget.notice?.localPostedAt ?? _received,
    ),
  );

  void _fill(ExtractedEvent event) {
    _title.text = event.title.characters.take(48).toString();
    _kind = event.kind;
    _priority = event.priority;
    _validity = event.validity;
    _location.text = event.location ?? '';
    _oldLocation.text = event.originalLocation ?? '';
    _day =
        eventDate(event.date) ??
        (_kind == EventKind.newEvent ? widget.day : null);
    _oldDay = eventDate(event.originalDate);
    _time = eventMinutes(event.time);
    _oldTime = eventMinutes(event.originalTime);
    _delay.text = event.delayMinutes?.toString() ?? '';
    _duration.text = event.durationMinutes?.toString() ?? '';
    _people.text = event.people.join('、');
  }

  @override
  void dispose() {
    for (final controller in [
      _text,
      _title,
      _location,
      _oldLocation,
      _delay,
      _duration,
      _people,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    final notice = widget.notice;
    final previous = widget.event;
    final title = _title.text.trim();
    final text = _text.text.trim().isEmpty ? title : _text.text.trim();
    final original = _kind != EventKind.newEvent;
    final cancelled = _kind == EventKind.cancelled;
    final fields = <String, dynamic>{
      ...?previous?.fields,
      'title': title,
      'kind': original ? _kind.name : 'new',
      'priority': _priority.name,
      'validity': _validity.name,
      'tentative': _validity == EventValidity.pending,
      'date': cancelled || _day == null ? null : planDayKey(_day!),
      'time': cancelled || _time == null ? null : clockTime(_time!),
      'original_date': !original || _oldDay == null
          ? null
          : planDayKey(_oldDay!),
      'original_time': !original || _oldTime == null
          ? null
          : clockTime(_oldTime!),
      'delay_minutes': _kind == EventKind.delayed
          ? int.tryParse(_delay.text)
          : null,
      'duration_minutes': cancelled ? null : int.tryParse(_duration.text),
      'location': cancelled || _location.text.trim().isEmpty
          ? null
          : _location.text.trim(),
      'original_location': !original || _oldLocation.text.trim().isEmpty
          ? null
          : _oldLocation.text.trim(),
      'people': _people.text
          .split(RegExp(r'[、,，\s]+'))
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList(),
      'evidence': previous?.evidence ?? text,
      if (previous != null && title != previous.title) 'activity': title,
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
    setState(() => _saving = true);
    try {
      final key = await NotificationInbox.saveEvent(
        notice: notice,
        previous: previous,
        fields: fields,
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
  ) => DropdownButtonFormField<T>(
    key: ValueKey((label, value)),
    initialValue: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final item in values)
        DropdownMenuItem(value: item, child: Text(name(item))),
    ],
    onChanged: (next) => setState(() => update(next as T)),
  );

  Widget _when(bool old) {
    final date = old ? _oldDay : _day;
    final time = old ? _oldTime : _time;
    final prefix = old
        ? '原'
        : _kind == EventKind.newEvent
        ? ''
        : '新';
    void setDay(DateTime? day) => setState(() {
      if (old) {
        _oldDay = day;
      } else {
        _day = day;
      }
    });
    void setTime(int? value) => setState(() {
      if (old) {
        _oldTime = value;
      } else {
        _time = value;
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
              date ?? _oldDay ?? widget.day,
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

  Widget _minutes(String label, TextEditingController controller) =>
      TextFormField(
        controller: controller,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(labelText: label, suffixText: '分钟'),
        validator: (s) {
          if (s == null || s.isEmpty) return null;
          final value = int.tryParse(s);
          final max = controller == _duration ? 1439 : 10080;
          return value == null || value < 1 || value > max
              ? '请输入 1 到 $max 分钟'
              : null;
        },
      );

  @override
  Widget build(BuildContext context) {
    final editing = widget.notice != null;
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
          TextButton(
            onPressed: _saving ? null : _save,
            child: const Text('保存事件'),
          ),
        ],
      ),
      body: SafeArea(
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
                      Text('原文', style: Theme.of(context).textTheme.labelLarge),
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
                        ),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () {
                            if (_text.text.trim().isNotEmpty) {
                              setState(() => _fill(_suggest()));
                            }
                          },
                          icon: const Icon(Icons.auto_fix_high_outlined),
                          label: const Text('从原文填入下方字段'),
                        ),
                      ),
                    ],
                    TextFormField(
                      controller: _title,
                      maxLength: 48,
                      decoration: const InputDecoration(
                        labelText: '事件名称',
                        counterText: '',
                      ),
                      validator: (value) =>
                          value == null || value.trim().isEmpty
                          ? '请填写事件名称'
                          : null,
                    ),
                    _choice(
                      '事件类型',
                      EventKind.values,
                      _kind,
                      (v) => v.label,
                      (v) => _kind = v,
                    ),
                    if (_kind != EventKind.newEvent) ...[
                      _when(true),
                      TextFormField(
                        controller: _oldLocation,
                        maxLength: 64,
                        decoration: const InputDecoration(
                          labelText: '原地点',
                          counterText: '',
                        ),
                      ),
                    ],
                    if (_kind == EventKind.delayed) _minutes('预计延后', _delay),
                    if (_kind != EventKind.cancelled) ...[
                      _when(false),
                      TextFormField(
                        controller: _location,
                        maxLength: 64,
                        decoration: InputDecoration(
                          labelText: _kind == EventKind.newEvent ? '地点' : '新地点',
                          counterText: '',
                        ),
                      ),
                      _minutes('时长', _duration),
                    ],
                    TextFormField(
                      controller: _people,
                      decoration: const InputDecoration(
                        labelText: '参与人',
                        hintText: '多人用顿号分隔',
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
                            _priority,
                            (v) => v.label,
                            (v) => _priority = v,
                          ),
                        ),
                        Expanded(
                          child: _choice(
                            '有效状态',
                            EventValidity.values,
                            _validity,
                            (v) => v.label,
                            (v) => _validity = v,
                          ),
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
    );
  }
}
