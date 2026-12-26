import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show mapEquals;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../itinerary/energy_store.dart';
import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import 'connection_api.dart';
import 'meeting_slots.dart';
import 'meeting_impact.dart';
import 'meeting_comparison.dart';
import 'meeting_evaluation.dart';
import 'meeting_advisor.dart';
import 'team_editor.dart';

class MeetingPage extends ConsumerStatefulWidget {
  const MeetingPage({
    super.key,
    required this.api,
    required this.me,
    required this.team,
    required this.task,
  });
  final ConnectionApi api;
  final Identity me;
  final Json team, task;
  @override
  ConsumerState<MeetingPage> createState() => _MeetingPageState();
}

class _MeetingPageState extends ConsumerState<MeetingPage> {
  late final Timer _timer;
  late final AppLifecycleListener _life;
  late DateTime _day;
  int _duration = 60;
  static const _ranges = {
    '全天': (8, 22),
    '上午': (8, 12),
    '下午': (13, 18),
    '晚上': (18, 22),
  };
  String _range = '全天';
  Json? _round;
  bool _loaded = false, _busy = false, _foreground = true, _reading = false;
  int _sequence = 0;
  String? _error;
  bool _changing = false;
  String _reason = 'change';
  int _delay = 30;
  LinkedBooking? _linked;
  MeetingImpact? _impact;
  Set<int>? _draft;
  final _calendars = <DateTime, MeetingDay>{};

  String get _me => widget.team['me'];
  Json get _ref => {
    'team': widget.team['id'],
    'task': widget.task['id'],
    'version': widget.task['version'],
  };
  Json get _roundRef => {
    'meeting': _round!['id'],
    'revision': _round!['revision'],
  };
  int get _now => epochMinute(DateTime.now());
  List<Json> get _people => (widget.team['members'] as List)
      .cast<Json>()
      .where((m) => (widget.task['progress'] as Json).containsKey(m['id']))
      .toList();

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final due = widget.task['due'];
    _day = due != null && due.compareTo(planDayKey(tomorrow)) < 0
        ? planDay(now)
        : tomorrow;
    _life = AppLifecycleListener(
      onPause: () => _foreground = false,
      onResume: () {
        _foreground = true;
        _poll();
      },
    );
    _timer = Timer.periodic(const Duration(seconds: 8), (_) => _poll());
    _refresh();
  }

  @override
  void dispose() {
    _timer.cancel();
    _life.dispose();
    super.dispose();
  }

  void _poll() {
    if (_foreground &&
        _draft == null &&
        !_changing &&
        ModalRoute.of(context)?.isCurrent == true) {
      _refresh();
    }
  }

  Future<Json?> _request(String op, [Json fields = const {}]) async {
    final response = await widget.api.call(widget.me, 'teams', {
      'op': op,
      ..._ref,
      ...fields,
    });
    return response['meeting'] as Json?;
  }

  Future<Map<DateTime, MeetingDay>> _readDays(Json? meeting) async {
    if (meeting == null || !mounted) return {};
    final repo = ref.read(planRepositoryProvider);
    final profile = await ref.read(energyProfileProvider.future);
    final days = <DateTime>{
      planDay(localMinute(meeting['begin'])),
      planDay(localMinute(meeting['until'] - 1)),
    };
    final result = <DateTime, MeetingDay>{};
    for (final day in days) {
      final calendar = await MeetingDay.load(repo, profile, day);
      result[day] = meeting['original'] == null
          ? calendar
          : withoutBooking(calendar, 'meeting-${meeting['id']}');
    }
    return result;
  }

  Future<void> _apply(Json? meeting, int sequence) async {
    final days = await _readDays(meeting);
    if (!mounted || sequence != _sequence) return;
    LinkedBooking? linked;
    MeetingImpact? impact;
    if (meeting != null &&
        (meeting['confirmed'] != null || meeting['original'] != null)) {
      final repo = ref.read(planRepositoryProvider);
      final cache = <DateTime, Future<SavedPlan>>{};
      Future<SavedPlan> load(DateTime day) =>
          cache.putIfAbsent(day, () => repo.load(day));
      linked = await LinkedBooking.find(meeting, load);
      if (meeting['confirmed'] != null) {
        impact = await MeetingImpact.detect(
          {...meeting, 'due': widget.task['due']},
          load,
          days.values.first.profile,
          _now,
        );
      }
    }
    if (!mounted || sequence != _sequence) return;
    setState(() {
      _round = meeting;
      _linked = linked;
      _impact = impact;
      _changing = false;
      _loaded = true;
      _draft = null;
      _calendars
        ..clear()
        ..addAll(days);
      _error = null;
    });
  }

  void _failure(Object error) {
    if (!mounted) return;
    final message = switch (error) {
      ConnectionFailure e => e.message,
      FormatException e => e.message,
      _ => '读取或保存失败，请检查本机日程与连接后重试。',
    };
    if (error is ConnectionFailure &&
        (error.invalidSession ||
            {
              'team_stale',
              'team_access',
              'round_access',
            }.contains(error.code))) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
      if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
      return;
    }
    setState(() => _error = message);
  }

  Future<void> _refresh() async {
    if (_busy || _reading || _draft != null || _changing) return;
    _reading = true;
    final sequence = ++_sequence;
    try {
      final meeting = await _request('meeting');
      if (mounted && sequence == _sequence) await _apply(meeting, sequence);
    } catch (e) {
      if (sequence == _sequence) _failure(e);
    } finally {
      _reading = false;
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    ++_sequence;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (!mounted) return;
      if (e is ConnectionFailure &&
          {'round_stale', 'round_option'}.contains(e.code)) {
        try {
          final current = await _request('meeting');
          if (mounted) await _apply(current, _sequence);
        } catch (failure) {
          _failure(failure);
          return;
        }
      }
      _failure(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _change(String op, Json fields) async {
    final next = await _request(op, fields);
    if (mounted) await _apply(next, _sequence);
  }

  Future<void> _start() => _run(() async {
    final (a, b) = _ranges[_range]!;
    final begin = DateTime(_day.year, _day.month, _day.day, a);
    final end = DateTime(_day.year, _day.month, _day.day, b);
    if (begin.timeZoneOffset != end.timeZoneOffset) {
      throw const FormatException('该时段跨越时区切换，请缩小范围。');
    }
    if (epochMinute(end) - _duration <= _now) {
      throw const FormatException('当天剩余时间不足，请换个日期或时段。');
    }
    if (_changing &&
        ![
          for (
            int t = epochMinute(begin);
            t <= epochMinute(end) - _duration;
            t += 30
          )
            t,
        ].any(
          (t) => _allowed(t, {
            'original': _round!['confirmed'],
            'delay': _reason == 'delay' ? _delay : 0,
          }),
        )) {
      throw const FormatException('当前范围没有合适的新时间，请改选日期或范围。');
    }
    await _change(_changing ? 'reschedule' : 'start_meeting', {
      if (_changing) ...{
        ..._roundRef,
        'reason': _reason,
        'delay': _reason == 'delay' ? _delay : 0,
      },
      'begin': epochMinute(begin),
      'until': epochMinute(end),
      'offset': begin.timeZoneOffset.inMinutes,
      if (!_changing) 'duration': _duration,
    });
  });

  bool _allowed(int slot, Json round) {
    final int? original = round['original'];
    final int delay = round['delay'] ?? 0;
    return slot > _now &&
        (original == null ||
            (slot != original && (delay == 0 || slot >= original + delay)));
  }

  void _beginChange() {
    ++_sequence;
    final original = planDay(localMinute(_round!['confirmed']));
    final String? due = widget.task['due'];
    setState(() {
      _changing = true;
      _range = '全天';
      _duration = _round!['duration'];
      _reason = _impact == null ? 'change' : 'conflict';
      _day = original;
      if (due != null && due.compareTo(planDayKey(original)) < 0) {
        _reason = 'deadline';
        _day = DateTime.parse(due);
      }
      if (_day.isBefore(planDay(DateTime.now()))) {
        _day = planDay(DateTime.now());
      }
    });
  }

  Future<void> _syncBooking() => _run(() async {
    final latest = await _request('meeting');
    if (!mounted) return;
    if (latest == null ||
        latest['id'] != _round!['id'] ||
        latest['revision'] != _round!['revision'] ||
        latest['confirmed'] == null) {
      await _apply(latest, _sequence);
      throw const FormatException('约定已变化，请重新核对。');
    }
    final int slot = latest['confirmed'], duration = latest['duration'];
    final target = localMinute(slot);
    final day = planDay(target);
    final repo = ref.read(planRepositoryProvider);
    final source = await LinkedBooking.find(latest, repo.load);
    if (!mounted) return;
    if (source == null || source.matches(slot, duration)) {
      await _apply(latest, _sequence);
      return;
    }
    await ref.read(itineraryProvider(day).future);
    if (!mounted) return;
    final raw = (await _readDays(latest))[day]!;
    final preview = withoutBooking(raw, source.task.id);
    if (!mounted) return;
    final plan = (await _evaluate({day: preview}, [slot]))[slot];
    if (!mounted) return;
    if (plan == null) throw const FormatException('新时间仍有冲突，原日程已保留。请检查行程或再次协商。');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('更新本机约定？'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('原安排\n${slotLabel(source.slot, source.task.duration)}'),
            Text('新安排\n${slotLabel(slot, duration)}'),
            const Divider(),
            PersonalImpact(plan: plan, day: preview),
            const Text('确认后替换本机原约定，并应用上方列出的调整。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('暂不更新'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认替换'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final check = await _request('meeting');
    if (!mounted) return;
    if (check?['id'] != latest['id'] ||
        check?['revision'] != latest['revision'] ||
        check?['confirmed'] != slot) {
      await _apply(check, _sequence);
      throw const FormatException('团队约定已变更，原日程已保留。');
    }
    if (preview.shifted(plan.starts, _now)?.available(slot, duration, _now) !=
        true) {
      throw const FormatException('时间已过或行程冲突，请重新检查。');
    }
    await ref
        .read(itineraryProvider(day).notifier)
        .replaceMeeting(
          id: source.task.id,
          sourceDay: source.day,
          source: source.plan,
          destination: raw.today,
          previous: raw.previous,
          start: target.hour * 60 + target.minute,
          duration: duration,
          starts: plan.starts,
        );
    if (mounted) await _apply(check, _sequence);
  });

  bool _free(int slot, Map<DateTime, MeetingDay> days) =>
      days[planDay(localMinute(slot))]?.available(
        slot,
        _round!['duration'],
        _now,
      ) ??
      false;

  bool get _ranking => _round?['ranking_enabled'] == true;
  Map<int, SlotPlan> _plans = {};
  bool _showMoves = false;
  List<Json> get _myScores =>
      (_round?['my_scores'] as List? ?? const []).cast<Json>();
  int _submittedCost(int t) =>
      _myScores.where((r) => r['slot'] == t).firstOrNull?['minutes'] ?? 0;

  Future<Map<int, SlotPlan>> _evaluate(
    Map<DateTime, MeetingDay> days,
    List<int> slots,
  ) async {
    final advisors = <DateTime, MeetingAdvisor>{};
    final evaluate = ref.read(slotEvaluatorProvider);
    for (final entry in days.entries) {
      if (!mounted) return {};
      MeetingInputs inputs;
      try {
        inputs = await ref.read(meetingInputsProvider(entry.key).future);
      } catch (_) {
        inputs = (
          energy: EnergyInput(entry.value.profile, const {}, fallback: true),
          habit: const HabitPreference(),
        );
      }
      advisors[entry.key] = MeetingAdvisor(
        entry.value,
        inputs.energy,
        inputs.habit,
      );
    }
    if (!mounted) return {};
    final round = _round!;
    final replacing =
        round['original'] != null ||
        (round['confirmed'] != null && _linked != null);
    final source = replacing
        ? await LinkedBooking.find(round, ref.read(planRepositoryProvider).load)
        : null;
    if (!mounted) return {};
    final options = await evaluate((
      advisors: advisors,
      slots: slots,
      title: widget.task['title'],
      duration: _round!['duration'],
      now: _now,
      allowMoves: true,
    ));
    if (source != null) {
      options.removeWhere((slot, option) {
        final local = localMinute(slot);
        final target = planDay(local);
        try {
          PlanController.previewMeetingChange(
            id: source.task.id,
            sourceDay: source.day,
            source: source.plan,
            day: target,
            destination: source.day == target
                ? source.plan
                : days[target]!.today,
            start: local.hour * 60 + local.minute,
            duration: round['duration'],
            starts: option.starts,
          );
          return false;
        } on FormatException {
          return true;
        }
      });
    }
    return options;
  }

  Future<void> _editAvailability() => _run(() async {
    final round = _round!;
    final days = await _readDays(round);
    if (!mounted) return;
    final slots = [
      for (
        int t = round['begin'];
        t <= round['until'] - round['duration'];
        t += 30
      )
        if (_allowed(t, round)) t,
    ];
    final plans = _ranking ? await _evaluate(days, slots) : <int, SlotPlan>{};
    if (!mounted) return;
    setState(() {
      _calendars
        ..clear()
        ..addAll(days);
      _plans = plans;
      _draft = (round['mine'] as List)
          .cast<int>()
          .where(
            (slot) =>
                (_free(slot, days) && (!_ranking || plans.containsKey(slot))) ||
                (_submittedCost(slot) > 0 &&
                    plans[slot]?.minutes == _submittedCost(slot)),
          )
          .toSet();
      _showMoves =
          _draft!.any((slot) => _submittedCost(slot) > 0) ||
          (_ranking
              ? !plans.values.any((p) => p.starts.isEmpty)
              : _available(round).isEmpty);
    });
  });

  Future<bool> _review(
    SlotPlan plan,
    MeetingDay day, {
    required bool applying,
  }) async {
    final chosen = _round!['votes']?[_me] == plan.slot;
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(slotLabel(plan.slot, _round!['duration'])),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_round?['original'] != null)
              Text(
                '原约定 · ${slotLabel(_round!['original'], _round!['duration'])}',
              ),
            PersonalImpact(plan: plan, day: day),
            const SizedBox(height: 12),
            Text(
              applying
                  ? '确认后将同时调整以上安排，并把共同任务作为固定行程加入。'
                  : '选择时间后，本机日程保持原样。等全员确认后，再由你决定是否应用调整。',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('返回'),
          ),
          if (applying || !chosen)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(applying ? '确认调整并加入' : '选择这个时间'),
            ),
        ],
      ),
    );
    return result == true && mounted;
  }

  Future<void> _submit(int? vote) => _run(() async {
    final days = await _readDays(_round);
    if (!mounted) return;
    final selected = vote == null ? (_draft!.toList()..sort()) : [vote];
    final plans = _ranking
        ? await _evaluate(days, selected)
        : <int, SlotPlan>{};
    if (!mounted) return;
    final invalid = selected.where((slot) {
      if (!_ranking) return !_free(slot, days);
      final plan = plans[slot];
      if (plan == null) return true;
      if (vote != null) {
        return plan.minutes > 0 && plan.minutes != _submittedCost(slot);
      }
      final old = _plans[slot];
      final date = planDay(localMinute(slot));
      return old == null ||
          !mapEquals(old.starts, plan.starts) ||
          (plan.starts.isNotEmpty &&
              jsonEncode(days[date]!.today) !=
                  jsonEncode(_calendars[date]!.today));
    }).toSet();
    if (invalid.isNotEmpty) {
      setState(() {
        _calendars
          ..clear()
          ..addAll(days);
        _draft = null;
      });
      throw const FormatException('部分时间已过或有新冲突，请重新检查可用时段。');
    }
    if (vote == null) {
      // Submit exactly the estimates shown on the selection screen.
      await _change('availability', {
        ..._roundRef,
        'slots': selected,
        if (_ranking) 'scores': [for (final t in selected) _plans[t]!.summary],
      });
    } else {
      if (_ranking &&
          !await _review(
            plans[vote]!,
            days[planDay(localMinute(vote))]!,
            applying: false,
          )) {
        return;
      }
      await _change('vote', {..._roundRef, 'slot': vote});
    }
  });

  Future<void> _add() => _run(() async {
    final latest = await _request('meeting');
    if (!mounted) return;
    if (latest == null ||
        latest['id'] != _round!['id'] ||
        latest['confirmed'] != _round!['confirmed']) {
      await _apply(latest, _sequence);
      throw const FormatException('约定时间已变化，请先查看最新结果。');
    }
    final int slot = latest['confirmed'];
    final day = planDay(localMinute(slot));
    await ref.read(itineraryProvider(day).future);
    if (!mounted) return;
    final days = await _readDays(latest);
    if (!mounted) return;
    Map<String, int> starts = const {};
    if (!_free(slot, days) && (latest['my_minutes'] ?? 0) > 0) {
      final plan = (await _evaluate(days, [slot]))[slot];
      if (!mounted) return;
      if (plan == null) throw const FormatException('当前无法安全调整，请先检查个人日程。');
      if (!await _review(plan, days[day]!, applying: true)) return;
      final check = await _request('meeting');
      if (!mounted) return;
      if (check?['id'] != latest['id'] || check?['confirmed'] != slot) {
        await _apply(check, _sequence);
        throw const FormatException('约定时间已变化，请查看最新结果。');
      }
      starts = plan.starts;
    }
    await days[day]!.addToPlan(
      ref.read(itineraryProvider(day).notifier),
      latest['id'],
      widget.task['title'],
      slot,
      latest['duration'],
      _now,
      starts: starts,
    );
    if (mounted) await _apply(latest, _sequence);
  });

  Future<void> _cancel() async {
    ++_sequence;
    final fields = _roundRef;
    final changing = _round!['original'] != null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(changing ? '保留原约定？' : '结束本轮协商？'),
        content: Text(
          changing
              ? '结束这次改期，原时间和个人日程保持不变。'
              : '所有负责人的空档和选择将清除。已加入个人日程的安排需各自手动调整。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(changing ? '保留原时间' : '结束协商'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _run(() => _change('cancel_meeting', fields));
    }
  }

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 6),
    child: Text(title, style: Theme.of(context).textTheme.titleMedium),
  );

  List<Widget> _setup() {
    final today = planDay(DateTime.now());
    final due = widget.task['due'];
    final limit = DateTime(today.year, today.month, today.day + 365);
    final last = due == null || due.compareTo(planDayKey(limit)) > 0
        ? limit
        : DateTime.parse(due);
    if (last.isBefore(today)) return [const Text('任务已经逾期，请先调整截止日期。')];
    return [
      if (_changing) ...[
        Text('原约定 · ${slotLabel(_round!['confirmed'], _duration)}'),
        const Text('新时间需全员同意。协商期间保留原时间，不会共享私人行程明细。'),
        _heading('改期原因'),
        Wrap(
          spacing: 8,
          children: [
            for (final reason in changeReasons.entries)
              ChoiceChip(
                label: Text(reason.value),
                selected: _reason == reason.key,
                onSelected: (_) => setState(() => _reason = reason.key),
              ),
          ],
        ),
        if (_reason == 'delay')
          Wrap(
            spacing: 8,
            children: [
              for (final d in [15, 30, 60, 90, 120])
                ChoiceChip(
                  label: Text('延误 $d 分钟'),
                  selected: _delay == d,
                  onSelected: (_) => setState(() => _delay = d),
                ),
            ],
          ),
      ] else
        const Text('先选一个日期和时间范围。每位负责人在自己的手机上检查空档，选出愿意参加的时间。'),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.event_outlined),
        title: Text(planDayKey(_day)),
        subtitle: Text(due == null ? '协商日期' : '任务截止 $due'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () async {
          final value = await showDatePicker(
            context: context,
            firstDate: today,
            lastDate: last,
            initialDate: _day.isBefore(today) ? today : _day,
            helpText: '选择协商日期',
            confirmText: '确定',
            cancelText: '取消',
          );
          if (mounted && value != null) setState(() => _day = value);
        },
      ),
      _heading('时间范围'),
      Wrap(
        spacing: 6,
        children: [
          for (final range in _ranges.keys)
            ChoiceChip(
              label: Text(range),
              selected: _range == range,
              onSelected: (_) => setState(() => _range = range),
            ),
        ],
      ),
      Text('${_ranges[_range]!.$1}:00–${_ranges[_range]!.$2}:00 · 每半小时一个起点'),
      if (!_changing) ...[
        _heading('需要多久'),
        Wrap(
          spacing: 6,
          children: [
            for (final d in [30, 60, 90, 120])
              ChoiceChip(
                label: Text('$d 分钟'),
                selected: d == _duration,
                onSelected: (_) => setState(() => _duration = d),
              ),
          ],
        ),
        const SizedBox(height: 22),
      ] else
        Text('保持原时长 · $_duration 分钟'),
      FilledButton(
        onPressed: _start,
        child: Text(_changing ? '发送改期请求' : '发起时间协商'),
      ),
    ];
  }

  List<int> _available(Json round) {
    final int last = round['until'] - round['duration'];
    return [
      for (int t = round['begin']; t <= last; t += 30)
        if (_allowed(t, round) && _free(t, _calendars)) t,
    ];
  }

  Widget _personalOptions(Json round, List<int> free) {
    final ordered = _plans.values.toList()
      ..sort((a, b) {
        final score = b.score.compareTo(a.score);
        return score == 0 ? a.slot.compareTo(b.slot) : score;
      });
    final flexible = ordered.where((p) => p.starts.isNotEmpty).toList();
    Widget option(SlotPlan p) {
      final selected = _draft!.contains(p.slot);
      return Card.outlined(
        child: InkWell(
          onTap: () => setState(() {
            if (selected) {
              _draft!.remove(p.slot);
            } else {
              _draft!.add(p.slot);
            }
          }),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        slotLabel(
                          p.slot,
                          round['duration'],
                          date: _calendars.length > 1,
                        ),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    Checkbox(
                      value: selected,
                      onChanged: (checked) => setState(() {
                        if (checked == true) {
                          _draft!.add(p.slot);
                        } else {
                          _draft!.remove(p.slot);
                        }
                      }),
                    ),
                  ],
                ),
                PersonalImpact(
                  plan: p,
                  day: _calendars[planDay(localMinute(p.slot))]!,
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('按精力、偏好和前后缓冲评分。仅分享勾选的时段、适合度、预测精力分和移动分钟数。行程明细留在本机。'),
        if (ordered.isEmpty) const Text('未找到可用方案，请换个时间范围或提交无空档。'),
        Wrap(
          children: [
            if (free.isNotEmpty)
              TextButton(
                onPressed: () => setState(
                  () => _draft!.addAll(free.where(_plans.containsKey)),
                ),
                child: const Text('全选无需调整的时段'),
              ),
            TextButton(
              onPressed: () => setState(() => _draft!.clear()),
              child: const Text('清空'),
            ),
          ],
        ),
        if (flexible.isNotEmpty) ...[
          OutlinedButton.icon(
            icon: const Icon(Icons.swap_vert),
            onPressed: () => setState(() => _showMoves = !_showMoves),
            label: Text(
              _showMoves ? '收起调整方案' : '查看调整后可用的 ${flexible.length} 个时段',
            ),
          ),
          if (_showMoves) ...[
            const Text('逐项勾选愿意调整的方案。提交和投票都不会移动个人行程。'),
            for (final p in flexible) option(p),
          ],
        ],
        if (free.isNotEmpty) _heading('无需调整 · ${free.length} 个时段'),
        for (final p in ordered)
          if (p.starts.isEmpty) option(p),
      ],
    );
  }

  List<Widget> _editor(Json round) {
    final free = _ranking
        ? [
            for (final plan in _plans.values)
              if (plan.starts.isEmpty) plan.slot,
          ]
        : _available(round);
    return [
      _heading('我的可用时段'),
      if (round['original'] != null && _linked != null)
        const Text('已在本机试算替换原约定的影响。与前后行程冲突的方案不会显示，跨天前需先解除相关依赖，有定时微步时请先调整微步。'),
      if (_ranking)
        _personalOptions(round, free)
      else ...[
        const Text('已在本机避开行程、转场、微步、睡眠和午休。仅提交勾选的时段，其他负责人可见共同空档。'),
        if (free.isEmpty) const Text('这个范围内没有可用时段，可以提交无空档。'),
        if (free.isNotEmpty) ...[
          Wrap(
            children: [
              TextButton(
                onPressed: () => setState(() => _draft = free.toSet()),
                child: const Text('全选可用时段'),
              ),
              TextButton(
                onPressed: () => setState(() => _draft!.clear()),
                child: const Text('清空'),
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            children: [
              for (final t in free)
                FilterChip(
                  label: Text(
                    slotLabel(
                      t,
                      round['duration'],
                      date: _calendars.length > 1,
                    ),
                  ),
                  selected: _draft!.contains(t),
                  onSelected: (v) => setState(() {
                    if (v) {
                      _draft!.add(t);
                    } else {
                      _draft!.remove(t);
                    }
                  }),
                ),
            ],
          ),
        ],
      ],
      if ((round['votes'] as Json).isNotEmpty)
        const Text('更改空档或评分后，所有负责人需要重新确认时间。'),
    ];
  }

  List<Widget> _content(Json round) {
    if (_changing) {
      return [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () {
              setState(() => _changing = false);
              _refresh();
            },
            child: const Text('返回原约定'),
          ),
        ),
        ..._setup(),
      ];
    }
    final int duration = round['duration'];
    final int? confirmed = round['confirmed'];
    if (confirmed != null) {
      final already = _linked?.matches(confirmed, duration) == true;
      return [
        _heading('全部负责人已确认'),
        Text(
          slotLabel(confirmed, duration),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        if (_impact != null)
          Card.filled(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text('${_impact!.label}\n${_impact!.detail}'),
            ),
          ),
        if (already)
          const Text('已加入我的日程')
        else if (_linked != null)
          FilledButton(onPressed: _syncBooking, child: const Text('预览并更新本机日程'))
        else if (_free(confirmed, _calendars)) ...[
          const Text('将作为固定时间加入本机日程。后续改期可在此确认同步，取消后保留本机行程。'),
          FilledButton.icon(
            onPressed: _add,
            icon: const Icon(Icons.event_available_outlined),
            label: const Text('加入我的日程'),
          ),
        ] else if (confirmed > _now && (round['my_minutes'] ?? 0) > 0) ...[
          const Text('这个时间需要调整个人安排。请先核对最新方案，确认后再写入日程。'),
          FilledButton(onPressed: _add, child: const Text('预览调整并加入日程')),
        ] else
          Text(confirmed <= _now ? '约定时间已到。' : '与本机行程或作息冲突，请先检查日程。'),
        if (round['can_reschedule'] == true && confirmed + duration > _now)
          OutlinedButton.icon(
            onPressed: _beginChange,
            icon: const Icon(Icons.event_repeat_outlined),
            label: const Text('发起改期'),
          ),
        TextButton(onPressed: _cancel, child: const Text('取消约定时间')),
      ];
    }
    final responded = (round['responded'] as List).cast<String>();
    final choices = (round['options'] as List).cast<int>();
    final votes = round['votes'] as Json;
    final people = _people;
    final all = responded.length == people.length;
    final ranking = (round['ranking'] as List? ?? const []).cast<Json>();
    final expired = round['until'] - duration <= _now;
    final changing = round['original'] != null;
    final starter = people
        .where((m) => m['id'] == round['starter'])
        .firstOrNull;
    return [
      if (changing)
        Card.filled(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              '${starter?['name'] ?? '负责人'} 发起改期 · ${changeLabel(round)}\n原约定 ${slotLabel(round['original'], duration)} 仍生效。新时间需全员确认。',
            ),
          ),
        ),
      Text(
        '${slotLabel(round['begin'], round['until'] - round['begin'])} · $duration 分钟',
      ),
      if (_draft != null)
        ..._editor(round)
      else ...[
        _heading('已提交空档 ${responded.length} / ${people.length} 人'),
        LinearProgressIndicator(value: responded.length / people.length),
        for (final m in people)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(memberLabel(m, people, _me)),
            subtitle: Text(
              votes[m['id']] != null
                  ? '已选 ${slotLabel(votes[m['id']], duration, date: _calendars.length > 1)}'
                  : responded.contains(m['id'])
                  ? '已提交'
                  : '等待提交',
            ),
          ),
        if (expired)
          const Text('本轮时间已过，请结束后重新发起。')
        else ...[
          OutlinedButton(
            onPressed: _editAvailability,
            child: Text(responded.contains(_me) ? '修改我的空档' : '检查我的空档'),
          ),
          if (all) ...[
            if (ranking.isEmpty) _heading('共同空档'),
            if (choices.isEmpty)
              const Text('暂时没有共同空档。已排除其他约定时间，可以修改空档或结束本轮后换个日期。')
            else if (ranking.isNotEmpty)
              MeetingComparison(
                ranking: ranking,
                myScores: _myScores,
                duration: duration,
                votes: votes,
                me: _me,
                choose: _submit,
                available: (slot) => _free(slot, _calendars),
                showDate: _calendars.length > 1,
              )
            else ...[
              if (_ranking) const Text('有成员尚未提供评分，按时间顺序展示。'),
              const Text('点击一个时间确认，可改选。所有人选中同一时段后锁定。'),
              for (final t in choices)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    slotLabel(t, duration, date: _calendars.length > 1),
                  ),
                  subtitle: Text(
                    (_free(t, _calendars) || _submittedCost(t) > 0)
                        ? '${votes.values.where((v) => v == t).length} 人已选'
                        : '本机已不可用，请修改空档',
                  ),
                  trailing: Icon(
                    votes[_me] == t
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                  ),
                  selected: votes[_me] == t,
                  enabled: _free(t, _calendars) || _submittedCost(t) > 0,
                  onTap: () => _submit(t),
                ),
            ],
          ],
        ],
        TextButton(
          onPressed: _cancel,
          child: Text(changing ? '结束改期并保留原时间' : '结束本轮协商'),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (_ranking) {
      for (final day in _calendars.keys) {
        ref.watch(meetingInputsProvider(day));
      }
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('时间协商'),
        actions: [
          IconButton(
            tooltip: '刷新协商',
            onPressed: _busy || _draft != null || _changing ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      bottomNavigationBar: _draft == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () {
                              setState(() => _draft = null);
                              _refresh();
                            },
                      child: const Text('取消编辑'),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        onPressed: _busy ? null : () => _submit(null),
                        child: Text(
                          _draft!.isEmpty
                              ? '提交无空档'
                              : '提交 ${_draft!.length} 个时段',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: Column(
              children: [
                if ((_busy && ModalRoute.of(context)?.isCurrent == true) ||
                    !_loaded && _error == null)
                  const LinearProgressIndicator(),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                Expanded(
                  child: AbsorbPointer(
                    absorbing: _busy,
                    child: ListView(
                      key: ValueKey((
                        _round?['id'],
                        _round?['confirmed'],
                        _draft != null,
                        _changing,
                      )),
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 36),
                      children: [
                        Text(
                          widget.task['title'],
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        Text('${_people.length} 位负责人 · 按本机时间显示'),
                        const SizedBox(height: 12),
                        if (_loaded)
                          ...(_round == null ? _setup() : _content(_round!)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
