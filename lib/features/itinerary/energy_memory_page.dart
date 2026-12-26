import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'energy_store.dart';
import 'duration_memory.dart';
import 'habit_store.dart';
import 'itinerary.dart';
import 'plan_controller.dart';
import 'personal_memory_page.dart';

class EnergyMemoryPage extends ConsumerStatefulWidget {
  const EnergyMemoryPage({
    super.key,
    required this.day,
    this.habitsFirst = false,
  });
  final DateTime day;
  final bool habitsFirst;
  @override
  ConsumerState<EnergyMemoryPage> createState() => _EnergyMemoryPageState();
}

class _EnergyMemoryPageState extends ConsumerState<EnergyMemoryPage> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  bool _saving = false;
  Future<void> _save(LearningSettings value) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(learningSettingsProvider.notifier).save(value);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('设置未保存，请重试。')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _forget(LearningSettings settings) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重新学习精力习惯？'),
        content: const Text(
          '今天及以前的反馈将不再参与习惯学习，已停用的时段也会重置。每日反馈和作息仍然保留。从明天开始重新积累。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('重新学习'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _save(
        LearningSettings(
          enabled: settings.enabled,
          ignoreThrough: planDay(DateTime.now()),
        ),
      );
      if (mounted && _scroll.hasClients && !widget.habitsFirst) {
        _scroll.jumpTo(0);
      }
    }
  }

  Future<void> _saveHabit(Future<void> Function() write) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await write();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('安排习惯设置未保存，请重试。')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _clearHabit() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除安排习惯？'),
        content: const Text(
          '将删除改时记录、松紧反馈、手动偏好、用时记忆、人物地点和重规划选择，并关闭决策学习。日程和精力数据不受影响，清除后需要重新积累。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _saveHabit(() => ref.read(habitMemoryProvider.notifier).clear());
    }
  }

  List<Widget> _habitSection(ThemeData theme, AsyncValue<HabitMemory> state) {
    final memory = state.asData?.value;
    return [
      const SizedBox(height: 24),
      Text('安排习惯', style: theme.textTheme.titleMedium),
      const SizedBox(height: 4),
      const Text('根据改时和松紧反馈调整同成本方案的顺序，也会参考你确认的微步用时。'),
      const SizedBox(height: 6),
      if (state.hasError)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => ref.invalidate(habitMemoryProvider),
            child: const Text('安排习惯读取失败，点击重试'),
          ),
        )
      else if (memory == null)
        const LinearProgressIndicator()
      else ...[
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('参考安排习惯'),
          subtitle: const Text('关闭后停止记录，也不影响推荐'),
          value: memory.enabled,
          onChanged: _saving
              ? null
              : (value) => _saveHabit(
                  () =>
                      ref.read(habitMemoryProvider.notifier).setEnabled(value),
                ),
        ),
        if (!memory.enabled)
          const Text('已暂停。已有记录保留，重新开启后继续积累。')
        else
          ..._habitSummary(memory, theme),
        if (memory.enabled) ...[
          const SizedBox(height: 12),
          _preferences(memory),
          _durations(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.auto_awesome_outlined),
            title: const Text('个人记忆'),
            subtitle: const Text('一句话记住、人物与地点、重规划选择'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _saving
                ? null
                : () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const PersonalMemoryPage(),
                    ),
                  ),
          ),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.delete_sweep_outlined),
            label: const Text('清除安排习惯'),
            onPressed: _saving || memory.isEmpty ? null : _clearHabit,
          ),
        ),
      ],
    ];
  }

  Widget _preferences(HabitMemory memory) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    leading: const Icon(Icons.tune),
    title: const Text('偏好时段'),
    subtitle: Text(
      memory.manual.isEmpty
          ? '自动学习 · 可按活动类型指定'
          : '已手动指定 ${memory.manual.length} 类',
    ),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text('手动设置优先于学习结果，影响同成本的重规划方案和微步开始时间。选择自动即可恢复学习结果。'),
      for (final kind in EnergyKind.values)
        Row(
          children: [
            Text('${kind.label}类'),
            const SizedBox(width: 12),
            Expanded(
              child: DropdownButton<String>(
                isExpanded: true,
                itemHeight: null,
                value: memory.manual[kind]?.name ?? 'auto',
                items: [
                  const DropdownMenuItem(value: 'auto', child: Text('自动')),
                  for (final slot in HabitSlot.values)
                    DropdownMenuItem(
                      value: slot.name,
                      child: Text(
                        '${slot.label}  ${clockTime(slot.start)}–${slot.end == minutesPerDay ? '24:00' : clockTime(slot.end)}',
                      ),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (value) => _saveHabit(
                        () => ref
                            .read(habitMemoryProvider.notifier)
                            .setSlot(kind, HabitSlot.values.asNameMap()[value]),
                      ),
              ),
            ),
          ],
        ),
    ],
  );

  Widget _durations() {
    final provider = durationHistoryProvider(widget.day);
    final history = ref.watch(provider);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      leading: const Icon(Icons.timer_outlined),
      title: const Text('任务用时'),
      subtitle: Text('近 28 天 · ${history.asData?.value.length ?? 0} 项任务'),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '在微步中点计时图标，填写累计投入并将剩余设为 0。所有步骤都确认用时并保存后，按行程日期统计。满 3 天后，新建同名可调整行程会提示用时中位数。',
        ),
        if (history.hasError)
          TextButton(
            onPressed: () => ref.invalidate(provider),
            child: const Text('读取失败，点此重试'),
          )
        else if (history.isLoading)
          const LinearProgressIndicator()
        else
          for (final entry in history.requireValue.values)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(entry.title),
              subtitle: Text(
                [
                  entry.suggested == null
                      ? '再积累 ${HabitMemory.minimumDays - entry.daily.length} 天即可估时'
                      : '${entry.daily.length} 天 · 建议 ${entry.suggested} 分钟',
                  for (final s in entry.samples)
                    '${s.day.month}/${s.day.day} · 实际 ${s.minutes} 分钟',
                ].join('\n'),
              ),
              trailing: IconButton(
                tooltip: '忘记这项用时',
                icon: const Icon(Icons.delete_outline),
                onPressed: _saving ? null : () => _forgetDuration(entry),
              ),
            ),
      ],
    );
  }

  Future<void> _forgetDuration(DurationHistory entry) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('忘记「${entry.title}」的用时？'),
        content: const Text('移除这里列出的用时记录，保留原日程和微步进度。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('忘记'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      await _saveHabit(
        () => ref
            .read(habitMemoryProvider.notifier)
            .forgetTimings(entry.samples.map((s) => (day: s.day, id: s.id))),
      );
    }
  }

  List<Widget> _habitSummary(HabitMemory memory, ThemeData theme) {
    final learned = memory.learn(
      today: planDay(DateTime.now()),
      target: widget.day,
    );
    final rows = <Widget>[
      for (final entry in memory.manual.entries)
        Text('· ${entry.key.label}类优先安排在${entry.value.label}（手动设置）'),
      for (final rule in learned.slots.values.where(
        (r) => !memory.manual.containsKey(r.kind),
      ))
        Text(
          '· ${rule.kind.label}类安排倾向${rule.slot.label}'
          '（近 ${HabitMemory.window} 天 ${rule.days} 天改时）',
        ),
      if (learned.preferSpace)
        Text('· 近期常觉得安排偏紧，推荐会优先留白（${learned.tightDays} 天反馈）'),
    ];
    if (rows.isEmpty) {
      return [
        Text(
          memory.days.isEmpty
              ? '主动改时或在日程底部反馈松紧后，会在这里总结。'
              : '已有 ${memory.days.length} 天记录，至少 ${HabitMemory.minimumDays} 天且倾向过半才会生效。',
          style: theme.textTheme.bodySmall,
        ),
      ];
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(learningSettingsProvider);
    final settings = prefs.asData?.value;
    final learned = ref.watch(energyMemoryProvider(widget.day));
    final memory = learned.asData?.value;
    final habitState = ref.watch(habitMemoryProvider);
    final theme = Theme.of(context);
    final failed = prefs.hasError || learned.hasError;
    return Scaffold(
      appBar: AppBar(title: const Text('记忆中心')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
              children: [
                if (widget.habitsFirst) ...[
                  ..._habitSection(theme, habitState),
                  const Divider(height: 32),
                  Text('精力记忆', style: theme.textTheme.titleMedium),
                ],
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (settings != null)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('使用习惯校准'),
                        subtitle: const Text('根据本机反馈调整预测和排程'),
                        value: settings.enabled,
                        onChanged: _saving
                            ? null
                            : (v) => _save(settings.toggle(v)),
                      ),
                    const SizedBox(height: 14),
                    if (failed)
                      TextButton(
                        onPressed: () {
                          ref.invalidate(learningSettingsProvider);
                          ref.invalidate(energyProfileProvider);
                          ref.invalidate(energyMemoryProvider(widget.day));
                        },
                        child: const Text('记忆读取失败，点击重试'),
                      )
                    else if (memory == null || settings == null)
                      const LinearProgressIndicator()
                    else if (!settings.enabled)
                      const Text('已暂停校准。原有记录会保留，今天的反馈仍会影响当日预测。')
                    else ...[
                      _FeedbackHistory(day: widget.day, memory: memory),
                      if (settings.ignoreThrough case final date?)
                        Text(
                          '只采用 ${planDayKey(date)} 之后的反馈。',
                          style: theme.textTheme.bodySmall,
                        ),
                      const SizedBox(height: 20),
                      if (memory.rules.isEmpty) ...[
                        Text('还在了解你的作息', style: theme.textTheme.titleMedium),
                        const SizedBox(height: 6),
                        const Text('在「精力潮汐」选一项精力，点选当下的感受。今天的反馈从明天起参与学习。'),
                        const SizedBox(height: 6),
                        Text(
                          '同一时段记录满 ${EnergyMemory.minimumDays} 天，就能开始校准。',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ] else ...[
                        Text('分时段习惯', style: theme.textTheme.titleMedium),
                        const SizedBox(height: 6),
                      ],
                    ],
                  ],
                ),
                if (memory != null &&
                    settings != null &&
                    settings.enabled &&
                    !failed) ...[
                  for (final rule in memory.rules)
                    Card.filled(
                      child: ExpansionTile(
                        title: Text('${rule.axis.label}　${rule.period}'),
                        subtitle: Text(_summary(rule, settings)),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          12,
                        ),
                        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '${rule.sameType ? "同类日期" : "全部日期"} · ${rule.days.map((d) => "${d.month}月${d.day}日").join("、")}',
                          ),
                          if (rule.delta != 0)
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('应用这条习惯'),
                              value: !settings.muted.contains(rule.key),
                              onChanged: _saving
                                  ? null
                                  : (v) => _save(settings.include(rule.key, v)),
                            ),
                        ],
                      ),
                    ),
                ],
                const Divider(height: 32),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  shape: const Border(),
                  collapsedShape: const Border(),
                  leading: const Icon(Icons.info_outline_rounded, size: 20),
                  title: Text('精力曲线如何校准？', style: theme.textTheme.titleSmall),
                  childrenPadding: const EdgeInsets.only(bottom: 12),
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  children: const [
                    Text(
                      '每 4 小时为一个时段。同一时段至少需要 3 天反馈，同一天只算一次。只参考清醒时段，优先使用同为工作日或同为周末的记录。记录不足时合并计算。',
                    ),
                    SizedBox(height: 8),
                    Text('根据实际感受和原始估算的差值，每项最多修正 12 分。同一分钟内，单项反馈优先于综合反馈。'),
                  ],
                ),
                if (settings != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      icon: const Icon(Icons.refresh),
                      label: const Text('重新学习精力习惯'),
                      onPressed: _saving ? null : () => _forget(settings),
                    ),
                  ),
                if (!widget.habitsFirst) ..._habitSection(theme, habitState),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _summary(EnergyHabit rule, LearningSettings settings) {
    if (rule.days.length < EnergyMemory.minimumDays) {
      return '已记录 ${rule.days.length} 天，还需 ${EnergyMemory.minimumDays - rule.days.length} 天';
    }
    final label = rule.delta == 0
        ? '与原估算接近'
        : settings.muted.contains(rule.key)
        ? '已停用'
        : '校准 ${rule.adjustment} 分';
    return '${rule.days.length} 天反馈 · $label';
  }
}

class _FeedbackHistory extends StatelessWidget {
  const _FeedbackHistory({required this.day, required this.memory});
  final DateTime day;
  final EnergyMemory memory;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final today = planDay(DateTime.now());
    final end = day.isBefore(today) ? day : today;
    final dates = List.generate(
      EnergyMemory.window,
      (i) => DateTime(end.year, end.month, end.day - EnergyMemory.window + i),
    );
    String date(DateTime d) => '${d.month}月${d.day}日';
    return Card.filled(
      margin: EdgeInsets.zero,
      color: Color.alphaBlend(
        colors.primary.withValues(alpha: .075),
        colors.surface,
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${planDayKey(day)} · ${day.weekday <= 5 ? "工作日" : "周末"}',
              style: muted,
            ),
            const SizedBox(height: 6),
            Text(
              '已应用 ${memory.applied.length} 条习惯',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 22),
            Text(
              '近 ${EnergyMemory.window} 天有 ${memory.dayCount} 天可用反馈',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 10),
            Semantics(
              label: memory.feedbackDays.isEmpty
                  ? '暂无可用反馈'
                  : '有反馈的日期：${dates.where(memory.feedbackDays.contains).map(date).join("、")}',
              child: Row(
                children: [
                  for (var i = 0; i < dates.length; i++) ...[
                    if (i > 0) SizedBox(width: i % 7 == 0 ? 6 : 2),
                    Expanded(
                      child: Container(
                        height: 24,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(3),
                          color: memory.feedbackDays.contains(dates[i])
                              ? colors.primary
                              : colors.onSurface.withValues(alpha: .12),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                Text(date(dates.first), style: muted),
                Text(date(dates.last), style: muted),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
