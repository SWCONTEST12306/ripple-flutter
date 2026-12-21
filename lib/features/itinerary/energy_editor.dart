import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../settings/ai_notice.dart';
import 'itinerary.dart';

class EnergyEditor extends StatefulWidget {
  const EnergyEditor({
    super.key,
    required this.title,
    required this.duration,
    required this.initial,
    required this.onChanged,
  });
  final TextEditingController title, duration;
  final TaskEnergy? initial;
  final ValueChanged<TaskEnergy?> onChanged;

  @override
  State<EnergyEditor> createState() => _EnergyEditorState();
}

class _EnergyEditorState extends State<EnergyEditor> {
  static const _channel = MethodChannel('ripple/event-analysis');
  late TaskEnergy? _override = widget.initial;
  late String _title = widget.title.text, _duration = widget.duration.text;
  int _revision = 0;
  bool _waiting = false, _fromAI = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.title.addListener(_input);
    widget.duration.addListener(_input);
  }

  @override
  void dispose() {
    widget.title.removeListener(_input);
    widget.duration.removeListener(_input);
    super.dispose();
  }

  void _input() {
    if (_title == widget.title.text && _duration == widget.duration.text) {
      return;
    }
    _title = widget.title.text;
    _duration = widget.duration.text;
    _set(_fromAI ? null : _override);
  }

  void _set(TaskEnergy? value, {bool ai = false}) {
    setState(() {
      _revision++;
      _waiting = false;
      _fromAI = ai;
      _error = null;
      _override = value;
    });
    widget.onChanged(value);
  }

  Future<void> _recommend() async {
    final duration = int.tryParse(_duration);
    if (_title.trim().isEmpty ||
        duration == null ||
        duration < 0 ||
        duration >= minutesPerDay) {
      setState(() => _error = '请先填写行程名称和有效时长。');
      return;
    }
    final ticket = ++_revision;
    setState(() {
      _waiting = true;
      _error = null;
    });
    try {
      final raw = await _channel
          .invokeMethod<String>('energy', {
            'title': _title.trim(),
            'duration': duration,
          })
          .timeout(const Duration(seconds: 50));
      if (!mounted || ticket != _revision) return;
      final value = TaskEnergy.tryParse(jsonDecode(raw ?? 'null'));
      if (value == null) throw const FormatException();
      _set(value, ai: true);
    } on PlatformException catch (e) {
      if (!mounted || ticket != _revision) return;
      setState(() {
        _waiting = false;
        _error = null;
      });
      if (await showAiFailureNotice(context, code: e.code)) return;
      if (!mounted || ticket != _revision) return;
      setState(() {
        _error = e.message ?? '未获得有效推荐，已保留当前设置。';
      });
    } catch (_) {
      if (!mounted || ticket != _revision) return;
      setState(() {
        _waiting = false;
        _error = '未获得有效推荐，已保留当前设置。';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final energy = _override ?? TaskEnergy.infer(_title);
    final source = _override == null
        ? '本机估算'
        : _fromAI
        ? 'AI 推荐'
        : '已指定';
    final theme = Theme.of(context);
    void change({EnergyKind? kind, EnergyLevel? load, EnergyLevel? focus}) {
      final next = kind ?? energy.kind;
      _set(
        TaskEnergy(
          next,
          load ?? energy.load,
          TaskEnergy.restFocus(next, focus ?? energy.focus),
          also: next == energy.kind ? energy.also : null,
        ),
      );
    }

    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      leading: const Icon(Icons.bolt_outlined),
      title: const Text('精力需求'),
      subtitle: Text(
        '$source · ${energy.summary}',
        style: theme.textTheme.bodySmall,
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('任务性质'),
        Wrap(
          spacing: 6,
          children: [
            for (final kind in EnergyKind.values)
              ChoiceChip(
                label: Text(kind.label),
                selected: energy.kind == kind,
                onSelected: (_) => change(kind: kind),
              ),
          ],
        ),
        if (energy.primary != null) ...[
          const SizedBox(height: 8),
          const Text('同时需要（选填一项）'),
          Wrap(
            spacing: 8,
            children: [
              for (final axis in EnergyAxis.values)
                if (axis != energy.primary)
                  FilterChip(
                    label: Text(axis.label),
                    selected: axis == energy.also,
                    onSelected: (v) => _set(
                      TaskEnergy(
                        energy.kind,
                        energy.load,
                        energy.focus,
                        also: v ? axis : null,
                      ),
                    ),
                  ),
            ],
          ),
        ],
        Text(
          energy.resting
              ? '同时恢复脑力、体力和社交精力。'
              : '按${energy.axesLabel}评估，最低需求 ${energy.requiredEnergy} 分。',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Text(energy.resting ? '恢复效果' : '精力消耗'),
        _levels(energy.load, (v) => change(load: v)),
        if (!energy.resting) ...[
          const SizedBox(height: 8),
          const Text('专注需求'),
          _levels(energy.focus, (v) => change(focus: v)),
        ],
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
          Text('点「AI 推荐」会使用设置中的 AI 模型，调试模式可阻断并查看请求日志。', style: theme.textTheme.bodySmall),
        Wrap(
          spacing: 8,
          children: [
            if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
              TextButton.icon(
                onPressed: _waiting ? null : _recommend,
                icon: const Icon(Icons.auto_awesome_outlined),
                label: Text(_waiting ? '正在推荐…' : 'AI 推荐'),
              ),
            if (_override != null || _waiting)
              TextButton(
                onPressed: () => _set(null),
                child: const Text('使用本机估算'),
              ),
          ],
        ),
        if (_error != null)
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
      ],
    );
  }

  Widget _levels(EnergyLevel value, ValueChanged<EnergyLevel> select) => Wrap(
    spacing: 10,
    children: [
      for (final level in EnergyLevel.values)
        ChoiceChip(
          label: Text(level.label),
          selected: value == level,
          onSelected: (_) => select(level),
        ),
    ],
  );
}
