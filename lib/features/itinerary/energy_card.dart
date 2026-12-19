import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'energy_memory_page.dart';
import 'energy_store.dart';
import 'itinerary.dart';
import 'plan_controller.dart';

class EnergyCard extends ConsumerStatefulWidget {
  const EnergyCard({
    super.key,
    required this.day,
    required this.tasks,
    this.onPlan,
  });
  final VoidCallback? onPlan;
  final DateTime day;
  final List<ItineraryTask> tasks;
  @override
  ConsumerState<EnergyCard> createState() => _EnergyCardState();
}

class _EnergyCardState extends ConsumerState<EnergyCard>
    with AutomaticKeepAliveClientMixin {
  bool _open = false, _saving = false;
  int? _selected;
  EnergyAxis? _axis;
  DateTime _lastDay = planDay(DateTime.now());
  late final Timer _timer;
  late final AppLifecycleListener _lifecycle;
  @override
  bool get wantKeepAlive => _open;
  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _tick());
    _lifecycle = AppLifecycleListener(onResume: _tick);
  }

  void _tick() {
    if (!mounted) return;
    final today = planDay(DateTime.now());
    if (today != _lastDay) {
      _lastDay = today;
      ref.invalidate(energyMemoryProvider);
    }
    setState(() {});
  }

  @override
  void dispose() {
    _timer.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _save(Future<void> Function() write) async {
    setState(() => _saving = true);
    try {
      await write();
      if (mounted) setState(() => _selected = null);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('精力设置保存失败，请重试。')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _configure(EnergyProfile profile) async {
    final result = await showDialog<EnergyProfile>(
      context: context,
      builder: (_) => _ProfileDialog(profile),
    );
    if (!mounted || result == null) return;
    await _save(() => ref.read(energyProfileProvider.notifier).save(result));
  }

  Future<void> _record(EnergyMood mood, EnergyProfile profile) async {
    final now = DateTime.now();
    if (planDay(now) != widget.day) {
      _tick();
      return;
    }
    final minute = now.hour * 60 + now.minute;
    final raw = EnergyForecast(profile, widget.tasks, const {});
    await _save(
      () => ref
          .read(energyFeedbackProvider(widget.day).notifier)
          .record(
            minute,
            mood,
            axis: _axis,
            baseline: [for (final a in EnergyAxis.values) raw.at(minute, a)],
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final now = DateTime.now();
    final today = planDay(now);
    final current = widget.day == today;
    final future = widget.day.isAfter(today);
    final minute = now.hour * 60 + now.minute;
    final profiles = ref.watch(energyProfileProvider);
    final history = ref.watch(energyFeedbackProvider(widget.day));
    final profile = profiles.asData?.value ?? const EnergyProfile();
    final learned = ref.watch(energyMemoryProvider(widget.day));
    final memory = learned.asData?.value ?? const EnergyMemory();
    final log = history.asData?.value ?? const EnergyLog();
    final reports = log.forAxis(_axis);
    final forecast = EnergyForecast(
      profile,
      widget.tasks,
      log.general,
      specific: log.specific,
      memory: memory,
      assessFrom: current ? minute : 0,
    );
    final risks = forecast.risks;
    final focus = forecast.nextFocus(
      current ? minute : 0,
      axis: _axis ?? EnergyAxis.mental,
    );
    final last = reports.keys
        .where((t) => !current || t <= minute)
        .fold(-1, (a, b) => a > b ? a : b);
    final at = _selected ?? (current ? minute : focus ?? profile.wake);
    final score = forecast.at(at, _axis);
    final dimension = _axis?.label ?? '综合';
    final applied = memory.applied
        .where(
          (h) =>
              h.block == at ~/ 240 &&
              (_axis == null || h.axis == _axis) &&
              profile.awake(at),
        )
        .toList();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = current
        ? '综合 ${forecast.at(minute)} · ${EnergyMood.forScore(forecast.at(minute)).label}'
        : '${profile.rhythm.label} · 全天估算';
    final active = current && _selected == null;
    final failed = profiles.hasError || history.hasError || learned.hasError;
    final busy =
        _saving || history.isLoading || profiles.isLoading || learned.isLoading;
    return Card.filled(
      color: Color.alphaBlend(
        colors.primary.withValues(alpha: .055),
        colors.surface,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            expanded: _open,
            button: true,
            child: InkWell(
              onTap: () {
                setState(() {
                  _open = !_open;
                  _selected = null;
                });
                updateKeepAlive();
              },
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  14,
                  _open ? 4 : 13,
                  10,
                  _open ? 4 : 13,
                ),
                child: Row(
                  children: [
                    Icon(Icons.waves_rounded, color: colors.primary, size: 22),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 2,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            '精力潮汐',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (_open)
                            TextButton.icon(
                              onPressed: busy || profiles.hasError
                                  ? null
                                  : () => _configure(profile),
                              icon: const Icon(Icons.tune_rounded, size: 16),
                              label: Text(
                                '作息 · ${profile.rhythm.label}',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: colors.primary,
                                ),
                              ),
                            )
                          else
                            Wrap(
                              spacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(label, style: theme.textTheme.bodySmall),
                                if (risks.isNotEmpty)
                                  Text(
                                    '${risks.length} 项需留意',
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(color: colors.error),
                                  ),
                              ],
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      _open ? Icons.expand_less : Icons.expand_more,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (failed)
                    TextButton(
                      onPressed: () {
                        ref.invalidate(energyProfileProvider);
                        ref.invalidate(energyFeedbackProvider(widget.day));
                        ref.invalidate(learningSettingsProvider);
                        ref.invalidate(energyMemoryProvider(widget.day));
                      },
                      child: const Text('作息或反馈读取失败，点此重试'),
                    ),
                  _AxisSelector(
                    forecast: forecast,
                    minute: at,
                    selected: _axis,
                    onSelect: (axis) => setState(() => _axis = axis),
                  ),
                  const SizedBox(height: 10),
                  Semantics(
                    label: '$dimension曲线，${clockTime(at)} 预计 $score 分',
                    onIncrease: at < 1425
                        ? () => setState(() => _selected = (at ~/ 15 + 1) * 15)
                        : null,
                    onDecrease: at > 0
                        ? () =>
                              setState(() => _selected = ((at - 1) ~/ 15) * 15)
                        : null,
                    child: _TideChart(
                      forecast: forecast,
                      axis: _axis,
                      at: at,
                      active: active,
                      onSelect: (t) => setState(() => _selected = t),
                    ),
                  ),
                  if (applied.isNotEmpty)
                    Text(
                      '习惯校准　${applied.map((h) => "${h.axis.label} ${h.adjustment}").join(" · ")}',
                      style: theme.textTheme.bodySmall,
                    ),
                  if (_selected != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => setState(() => _selected = null),
                        child: Text(current ? '回到现在' : '回到默认时段'),
                      ),
                    ),
                  const SizedBox(height: 12),
                  _Insight(
                    icon: Icons.schedule_rounded,
                    color: focus == null
                        ? colors.onSurfaceVariant
                        : colors.primary,
                    text: focus == null
                        ? '暂无${_axis?.label ?? "脑力"}充足的 30 分钟空档'
                        : '${clockTime(focus)} – ${clockTime(focus + 30)}　${_axis?.label ?? "脑力"}充足',
                  ),
                  for (final r in risks)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: _Insight(
                        icon: Icons.trending_down_rounded,
                        color: colors.error,
                        text:
                            '${clockTime(r.task.start)} ${r.task.title} · ${r.task.energy.axesLabel}最低 ${r.score}，需要 ${r.task.energy.requiredEnergy}',
                      ),
                    ),
                  if (current || last >= 0)
                    Divider(height: last >= 0 ? 12 : 24),
                  if (last >= 0)
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '最近反馈　${clockTime(last)} · $dimension · ${reports[last]!.label}',
                          style: theme.textTheme.bodySmall,
                        ),
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => _save(
                                  () => ref
                                      .read(
                                        energyFeedbackProvider(widget.day)
                                            .notifier,
                                      )
                                      .record(last, null, axis: _axis),
                                ),
                          child: const Text('撤销反馈'),
                        ),
                      ],
                    ),
                  if (current) ...[
                    if (last < 0) ...[
                      Text(switch (_axis) {
                        null => '现在整体感觉怎么样？',
                        EnergyAxis.mental => '现在能集中注意力吗？',
                        EnergyAxis.physical => '现在体力怎么样？',
                        EnergyAxis.social => '现在有精力和人交流吗？',
                      }, style: theme.textTheme.titleSmall),
                      const SizedBox(height: 6),
                    ],
                    _MoodPicker(
                      recent: last >= 0 && minute - last < 180
                          ? reports[last]
                          : null,
                      onSelect: busy || history.hasError || profiles.hasError
                          ? null
                          : (mood) => _record(mood, profile),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 4,
                    children: [
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                        ),
                        onPressed: _saving
                            ? null
                            : () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) =>
                                      EnergyMemoryPage(day: widget.day),
                                ),
                              ),
                        icon: const Icon(Icons.history, size: 18),
                        label: Text(
                          memory.settings.enabled
                              ? '精力记忆 · ${memory.applied.length} 条习惯'
                              : '精力记忆 · 已暂停',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      if (widget.onPlan != null && (current || future))
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                          ),
                          onPressed: busy || failed ? null : widget.onPlan,
                          icon: const Icon(
                            Icons.event_repeat_rounded,
                            size: 17,
                          ),
                          label: const Text('按精力重规划'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.only(right: 44),
                    child: Text(
                      future
                          ? '综合取三项最低值。点按曲线查看各时段。'
                          : '综合取三项最低值。综合反馈影响三项，单项只调一条曲线。反馈在 3 小时内逐渐减弱。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Insight extends StatelessWidget {
  const _Insight({required this.icon, required this.color, required this.text});
  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, color: color, size: 18),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          text,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: color),
        ),
      ),
    ],
  );
}

class _MoodPicker extends StatelessWidget {
  const _MoodPicker({required this.recent, required this.onSelect});
  final EnergyMood? recent;
  final ValueChanged<EnergyMood>? onSelect;

  static IconData _face(EnergyMood mood) => switch (mood) {
    EnergyMood.drained => Icons.sentiment_very_dissatisfied_rounded,
    EnergyMood.tired => Icons.sentiment_dissatisfied_rounded,
    EnergyMood.fair => Icons.sentiment_neutral_rounded,
    EnergyMood.good => Icons.sentiment_satisfied_rounded,
    EnergyMood.full => Icons.sentiment_very_satisfied_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, box) {
        final minWidth = MediaQuery.textScalerOf(context).scale(12) * 4 + 1;
        final fit = (box.maxWidth / minWidth).floor().clamp(1, 5);
        final count = fit == 4 ? 3 : fit;
        return Wrap(
          alignment: WrapAlignment.center,
          runSpacing: 4,
          children: [
            for (final mood in EnergyMood.values)
              SizedBox(
                width: box.maxWidth / count,
                child: Semantics(
                  button: true,
                  selected: mood == recent,
                  child: Material(
                    color: mood == recent
                        ? colors.primaryContainer
                        : Colors.transparent,
                    clipBehavior: Clip.antiAlias,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      onTap: onSelect == null ? null : () => onSelect!(mood),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        child: Column(
                          children: [
                            Icon(
                              _face(mood),
                              size: 24,
                              color: mood == recent
                                  ? colors.onPrimaryContainer
                                  : colors.onSurfaceVariant,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              mood.label,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.labelMedium?.copyWith(
                                letterSpacing: 0,
                                color: mood == recent
                                    ? colors.onPrimaryContainer
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _AxisSelector extends StatelessWidget {
  const _AxisSelector({
    required this.forecast,
    required this.minute,
    required this.selected,
    required this.onSelect,
  });
  final EnergyForecast forecast;
  final int minute;
  final EnergyAxis? selected;
  final ValueChanged<EnergyAxis?> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    Widget tab(EnergyAxis? a) {
      final chosen = a == selected;
      return Expanded(
        child: Semantics(
          selected: chosen,
          button: true,
          child: InkWell(
            onTap: () => onSelect(a),
            borderRadius: BorderRadius.circular(10),
            child: Column(
              children: [
                Text(
                  a?.label ?? '综合',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: chosen ? colors.primary : colors.onSurfaceVariant,
                  ),
                ),
                Text(
                  '${forecast.at(minute, a)}',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: chosen ? FontWeight.w700 : FontWeight.w500,
                    color: chosen ? colors.primary : colors.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Container(
                  height: 3,
                  width: 32,
                  decoration: BoxDecoration(
                    color: chosen ? colors.primary : Colors.transparent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Row(children: [tab(null), ...EnergyAxis.values.map(tab)]);
  }
}

class _TideChart extends StatelessWidget {
  const _TideChart({
    required this.forecast,
    required this.axis,
    required this.at,
    required this.active,
    required this.onSelect,
  });
  final EnergyForecast forecast;
  final EnergyAxis? axis;
  final int at;
  final bool active;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final style = theme.textTheme.labelSmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final scale = MediaQuery.textScalerOf(context).scale(11);
    final gutter = scale * 2;
    const height = 96.0;
    return ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, box) {
          final width = box.maxWidth - gutter;
          void inspect(Offset p) {
            final slot = ((p.dx - gutter) / width * 96).round().clamp(0, 95);
            onSelect(slot * 15);
          }

          // Clamp the time badge at midnight without moving the cursor.
          final badgeWidth = (scale * (active ? 5.9 : 3.8) + 12).clamp(
            0.0,
            box.maxWidth,
          );
          final left = (gutter + width * at / minutesPerDay - badgeWidth / 2)
              .clamp(0.0, box.maxWidth - badgeWidth);
          return GestureDetector(
            key: const ValueKey('energy-tide-chart'),
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => inspect(d.localPosition),
            onHorizontalDragUpdate: (d) => inspect(d.localPosition),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.only(left: left),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      width: badgeWidth,
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      decoration: BoxDecoration(
                        color: colors.primaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '${active ? "现在 " : ""}${clockTime(at)}',
                        textAlign: TextAlign.center,
                        style: style?.copyWith(
                          color: colors.onPrimaryContainer,
                          letterSpacing: 0,
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  children: [
                    SizedBox(
                      width: gutter,
                      height: height,
                      child: Stack(
                        children: [
                          for (final level in EnergyLevel.values)
                            Positioned(
                              top:
                                  height -
                                  6 -
                                  (height - 12) * level.target / 100 -
                                  scale / 2,
                              child: Text(
                                '${level.target}',
                                style: style?.copyWith(
                                  height: 1,
                                  letterSpacing: 0,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    CustomPaint(
                      size: Size(width, height),
                      painter: _TidePainter(forecast, at, colors, axis),
                    ),
                  ],
                ),
                Padding(
                  padding: EdgeInsets.only(left: gutter),
                  child: Row(
                    children: [
                      for (final tick in [0, 6, 12, 18, 24])
                        Expanded(
                          flex: tick == 0 || tick == 24 ? 1 : 2,
                          child: Text(
                            '$tick',
                            style: style,
                            textAlign: switch (tick) {
                              0 => TextAlign.left,
                              24 => TextAlign.right,
                              _ => TextAlign.center,
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _TidePainter extends CustomPainter {
  _TidePainter(this.forecast, this.at, this.colors, this.axis);
  final EnergyAxis? axis;
  final EnergyForecast forecast;
  final int at;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    double y(int value) => h - 6 - (h - 12) * value / 100;
    final grid = Paint()
      ..color = colors.outlineVariant
      ..strokeWidth = 1;
    for (final level in [20, 45, 70]) {
      canvas.drawLine(Offset(0, y(level)), Offset(w, y(level)), grid);
    }
    int score(int t) => forecast.at(t, axis);
    final path = Path()..moveTo(0, y(score(0)));
    // Include off-grid check-ins and sharp changes at their actual minute.
    for (var i = 1; i < minutesPerDay; i++) {
      final jump = (score(i) - score(i - 1)).abs() > 2;
      if (i % 15 == 0 || i == at || jump) {
        if (i > 1 && jump) {
          path.lineTo(w * (i - 1) / minutesPerDay, y(score(i - 1)));
        }
        path.lineTo(w * i / minutesPerDay, y(score(i)));
      }
    }
    path.lineTo(w, y(score(1439)));
    final area = Path.from(path)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(
      area,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            colors.primary.withValues(alpha: .33),
            colors.primary.withValues(alpha: .015),
          ],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..color = colors.primary
        ..strokeWidth = 2.4,
    );
    final p = Offset(w * at / minutesPerDay, y(score(at)));
    canvas.drawLine(
      Offset(p.dx, 0),
      Offset(p.dx, h),
      Paint()..color = colors.primary.withValues(alpha: .55),
    );
    canvas.drawCircle(p, 6, Paint()..color = colors.surface);
    canvas.drawCircle(p, 4, Paint()..color = colors.primary);
  }

  @override
  bool shouldRepaint(_TidePainter old) =>
      old.axis != axis ||
      old.at != at ||
      old.forecast != forecast ||
      old.colors != colors;
}

class _ProfileDialog extends StatefulWidget {
  const _ProfileDialog(this.initial);
  final EnergyProfile initial;
  @override
  State<_ProfileDialog> createState() => _ProfileDialogState();
}

class _ProfileDialogState extends State<_ProfileDialog> {
  late Rhythm rhythm = widget.initial.rhythm;
  late int wake = widget.initial.wake,
      sleep = widget.initial.sleep,
      peak = widget.initial.peak;
  late int? nap = widget.initial.nap;

  Widget time(String label, int minute, ValueChanged<int> assign) => ListTile(
    contentPadding: EdgeInsets.zero,
    dense: true,
    title: Text(label),
    trailing: Text(
      clockTime(minute),
      style: TextStyle(color: Theme.of(context).colorScheme.primary),
    ),
    onTap: () async {
      final t = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        ),
      );
      if (t != null && mounted) setState(() => assign(t.hour * 60 + t.minute));
    },
  );

  @override
  Widget build(BuildContext context) {
    final next = EnergyProfile(
      rhythm: rhythm,
      wake: wake,
      sleep: sleep,
      peak: peak,
      nap: nap,
    );
    return AlertDialog(
      title: const Text('日常作息'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('选择平时最容易专注的时段。作息适用于所有日期。'),
          Wrap(
            spacing: 6,
            children: [
              for (final type in Rhythm.values)
                ChoiceChip(
                  label: Text(type.label),
                  selected: rhythm == type,
                  onSelected: (_) => setState(() => rhythm = type),
                ),
            ],
          ),
          time('起床', wake, (v) => wake = v),
          time('入睡', sleep, (v) => sleep = v),
          if (rhythm == Rhythm.custom) time('专注高峰', peak, (v) => peak = v),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('午休 30 分钟'),
            value: nap != null,
            onChanged: (v) => setState(() => nap = v ? 780 : null),
          ),
          if (nap != null) ...[
            time('午休开始', nap!, (v) => nap = v),
            const Text('仅在空闲时估算午休恢复，已有行程优先。'),
          ],
          if (next.error != null)
            Text(
              next.error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: next.error != null
              ? null
              : () => Navigator.pop(context, next),
          child: const Text('保存作息'),
        ),
      ],
    );
  }
}
