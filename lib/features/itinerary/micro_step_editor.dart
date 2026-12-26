import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'itinerary.dart';

class MicroStepEditor extends StatefulWidget {
  const MicroStepEditor({super.key, required this.steps, required this.index});
  final List<MicroStep> steps;
  final int index;

  @override
  State<MicroStepEditor> createState() => _MicroStepEditorState();
}

class _MicroStepEditorState extends State<MicroStepEditor> {
  final _form = GlobalKey<FormState>();
  late final _old = widget.steps.elementAtOrNull(widget.index);
  late String _title = _old?.title ?? '';
  late int _minutes = _old?.left ?? _old?.minutes ?? 10;
  late final _parents = {...?_old?.after};
  late TaskEnergy? _override = _old?.energy;
  TaskEnergy get _energy => _override ?? TaskEnergy.infer(_title);

  void _update({EnergyKind? kind, EnergyLevel? load, EnergyLevel? focus}) {
    final previous = _energy;
    final next = kind ?? previous.kind;
    setState(
      () => _override = TaskEnergy(
        next,
        load ?? previous.load,
        TaskEnergy.restFocus(next, focus ?? previous.focus),
        also: next == previous.kind ? previous.also : null,
      ),
    );
  }

  Widget _levels(
    String label,
    EnergyLevel selected,
    ValueChanged<EnergyLevel> set,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label),
      Wrap(
        spacing: 6,
        children: [
          for (final level in EnergyLevel.values)
            ChoiceChip(
              label: Text(level.label),
              selected: level == selected,
              showCheckmark: false,
              onSelected: (_) => set(level),
            ),
        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final energy = _energy;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(_old == null ? '添加微步' : '编辑微步'),
      content: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              initialValue: _title,
              autofocus: _old == null,
              decoration: const InputDecoration(
                labelText: '具体动作',
                hintText: '例如，列出答辩的三个要点',
              ),
              maxLength: 80,
              maxLines: 2,
              minLines: 1,
              onChanged: (v) => setState(() => _title = v.trim()),
              validator: (_) => _title.isEmpty ? '请输入具体动作' : null,
            ),
            TextFormField(
              initialValue: '$_minutes',
              decoration: InputDecoration(
                labelText: _old?.left == null ? '预计用时' : '预计还需',
                suffixText: '分钟',
              ),
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(4),
              ],
              onChanged: (v) => _minutes = int.tryParse(v) ?? 0,
              validator: (_) => _minutes > 0 && _minutes < minutesPerDay
                  ? null
                  : '请输入 1–1439 分钟',
            ),
            const SizedBox(height: 16),
            Text(_override == null ? '精力需求 · 本机估算' : '精力需求'),
            Wrap(
              spacing: 6,
              children: [
                for (final kind in EnergyKind.values)
                  ChoiceChip(
                    label: Text(kind.label),
                    selected: energy.kind == kind,
                    showCheckmark: false,
                    onSelected: (_) => _update(kind: kind),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            _levels(
              energy.resting ? '恢复效果' : '精力消耗',
              energy.load,
              (v) => _update(load: v),
            ),
            if (!energy.resting)
              _levels('专注需求', energy.focus, (v) => _update(focus: v)),
            if (widget.index > 0) ...[
              const Divider(),
              const Text('需先完成（可多选）'),
              for (final (i, parent) in widget.steps.take(widget.index).indexed)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${i + 1}. ${parent.title}'),
                  value: _parents.contains(i + 1),
                  onChanged: _old?.done == true && !parent.done
                      ? null
                      : (v) => setState(() {
                          if (v!) {
                            _parents.add(i + 1);
                          } else {
                            _parents.remove(i + 1);
                          }
                        }),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            if (_form.currentState!.validate()) {
              Navigator.pop(
                context,
                MicroStep(
                  _title,
                  _old?.left != null ? _old!.minutes : _minutes,
                  _energy,
                  after: _parents.toList()..sort(),
                  done: _old?.done ?? false,
                  spent: _old?.spent ?? 0,
                  confirmedTime: _old?.confirmedTime == true && _old?.title == _title,
                  left: _old?.left == null ? null : _minutes,
                ),
              );
            }
          },
          child: const Text('确定'),
        ),
      ],
    );
  }
}
