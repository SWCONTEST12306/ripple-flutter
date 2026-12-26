import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../itinerary/energy_store.dart';
import '../itinerary/plan_controller.dart';
import 'connection_api.dart';
import 'meeting_slots.dart';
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
  String? _error, _added;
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
    return {
      for (final day in days) day: await MeetingDay.load(repo, profile, day),
    };
  }

  Future<void> _apply(Json? meeting, int sequence) async {
    final days = await _readDays(meeting);
    if (!mounted || sequence != _sequence) return;
    setState(() {
      _round = meeting;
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
    if (_busy || _reading || _draft != null) return;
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
    await _change('start_meeting', {
      'begin': epochMinute(begin),
      'until': epochMinute(end),
      'offset': begin.timeZoneOffset.inMinutes,
      'duration': _duration,
    });
  });

  bool _free(int slot, Map<DateTime, MeetingDay> days) =>
      days[planDay(localMinute(slot))]?.available(
        slot,
        _round!['duration'],
        _now,
      ) ??
      false;

  Future<void> _submit(int? vote) => _run(() async {
    final days = await _readDays(_round);
    if (!mounted) return;
    final selected = vote == null ? _draft!.toList() : [vote];
    if (selected.any((t) => !_free(t, days))) {
      setState(() {
        _calendars
          ..clear()
          ..addAll(days);
        _draft?.removeWhere((t) => !_free(t, days));
      });
      throw const FormatException('部分时间已过或有新冲突，请重新检查可用时段。');
    }
    if (vote == null) {
      await _change('availability', {..._roundRef, 'slots': selected..sort()});
    } else {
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
    await days[day]!.addToPlan(
      ref.read(itineraryProvider(day).notifier),
      latest['id'],
      widget.task['title'],
      slot,
      latest['duration'],
      _now,
    );
    if (mounted) setState(() => _added = latest['id']);
  });

  Future<void> _cancel() async {
    ++_sequence;
    final fields = _roundRef;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('结束本轮协商？'),
        content: const Text('所有负责人的空档和选择将清除。已加入个人日程的安排需各自手动调整。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('结束协商'),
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
      FilledButton(onPressed: _start, child: const Text('发起时间协商')),
    ];
  }

  List<int> _available(Json round) {
    final int last = round['until'] - round['duration'];
    return [
      for (int t = round['begin']; t <= last; t += 30)
        if (_free(t, _calendars)) t,
    ];
  }

  List<Widget> _editor(Json round) {
    final free = _available(round);
    return [
      _heading('我的可用时段'),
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
                  slotLabel(t, round['duration'], date: _calendars.length > 1),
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
      if ((round['votes'] as Json).isNotEmpty)
        const Text('更改空档后，所有负责人需要重新确认时间。'),
      const SizedBox(height: 12),
      FilledButton(
        onPressed: () => _submit(null),
        child: Text(_draft!.isEmpty ? '提交无空档' : '提交 ${_draft!.length} 个时段'),
      ),
      TextButton(
        onPressed: () {
          setState(() => _draft = null);
          _refresh();
        },
        child: const Text('取消编辑'),
      ),
    ];
  }

  List<Widget> _content(Json round) {
    final int duration = round['duration'];
    final int? confirmed = round['confirmed'];
    if (confirmed != null) {
      final already =
          _added == round['id'] ||
          (_calendars[planDay(localMinute(confirmed))]?.today.tasks.any(
                (task) => task.id == 'meeting-${round['id']}',
              ) ??
              false);
      return [
        _heading('全部负责人已确认'),
        Text(
          slotLabel(confirmed, duration),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        if (already)
          const Text('已加入我的日程')
        else if (_free(confirmed, _calendars)) ...[
          const Text('将作为固定时间加入本机日程。团队后续改期或取消时，请自行调整个人日程。'),
          FilledButton.icon(
            onPressed: _add,
            icon: const Icon(Icons.event_available_outlined),
            label: const Text('加入我的日程'),
          ),
        ] else
          Text(confirmed <= _now ? '约定时间已到。' : '与本机行程或作息冲突，请先检查日程。'),
        TextButton(onPressed: _cancel, child: const Text('取消约定时间')),
      ];
    }
    final responded = (round['responded'] as List).cast<String>();
    final choices = (round['options'] as List).cast<int>();
    final votes = round['votes'] as Json;
    final people = _people;
    final all = responded.length == people.length;
    final expired = round['until'] - duration <= _now;
    return [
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
            onPressed: () {
              ++_sequence;
              setState(
                () => _draft = (round['mine'] as List)
                    .cast<int>()
                    .where((t) => _free(t, _calendars))
                    .toSet(),
              );
            },
            child: Text(responded.contains(_me) ? '修改我的空档' : '检查我的空档'),
          ),
          if (all) ...[
            _heading('共同空档'),
            if (choices.isEmpty)
              const Text('暂时没有共同空档。已排除其他约定时间，可以修改空档或结束本轮后换个日期。')
            else ...[
              const Text('点击一个时间确认，可改选。所有人选中同一时段后锁定。'),
              for (final t in choices)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    slotLabel(t, duration, date: _calendars.length > 1),
                  ),
                  subtitle: Text(
                    _free(t, _calendars)
                        ? '${votes.values.where((v) => v == t).length} 人已选'
                        : '本机已不可用，请修改空档',
                  ),
                  trailing: Icon(
                    votes[_me] == t
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                  ),
                  selected: votes[_me] == t,
                  enabled: _free(t, _calendars),
                  onTap: () => _submit(t),
                ),
            ],
          ],
        ],
        TextButton(onPressed: _cancel, child: const Text('结束本轮协商')),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('时间协商'),
      actions: [
        IconButton(
          tooltip: '刷新协商',
          onPressed: _busy || _draft != null ? null : _refresh,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 580),
          child: Column(
            children: [
              if (_busy || !_loaded && _error == null)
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
