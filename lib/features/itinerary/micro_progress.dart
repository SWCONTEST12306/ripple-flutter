import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'itinerary.dart';

typedef MicroProgress = ({int spent, int left});

class MicroProgressDialog extends StatefulWidget {
  const MicroProgressDialog({super.key, required this.step});
  final MicroStep step;

  @override
  State<MicroProgressDialog> createState() => _MicroProgressDialogState();
}

class _MicroProgressDialogState extends State<MicroProgressDialog> {
  final _form = GlobalKey<FormState>();
  late final spent = TextEditingController(text: widget.step.spent.toString());
  late final left = TextEditingController(
    text: widget.step.remaining.toString(),
  );
  bool adjusted = false;

  @override
  void dispose() {
    spent.dispose();
    left.dispose();
    super.dispose();
  }

  Widget field(TextEditingController controller, String label) => TextFormField(
    controller: controller,
    decoration: InputDecoration(labelText: label, suffixText: '分钟'),
    keyboardType: TextInputType.number,
    inputFormatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(4),
    ],
    validator: (value) {
      final n = int.tryParse(value ?? '');
      return n == null || (controller == left && n >= minutesPerDay)
          ? '请输入有效的分钟数'
          : null;
    },
    onChanged: (value) {
      if (controller == left) {
        adjusted = true;
      } else if (!adjusted && !widget.step.done) {
        final delta = (int.tryParse(value) ?? 0) - widget.step.spent;
        left.text = max(0, widget.step.remaining - delta).toString();
      }
      setState(() {});
    },
  );

  @override
  Widget build(BuildContext context) {
    final done = int.tryParse(left.text) == 0;
    return AlertDialog(
      scrollable: true,
      title: const Text('记录进度'),
      content: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${widget.step.title} · 原估 ${widget.step.minutes} 分钟'),
            const SizedBox(height: 20),
            field(spent, '累计已投入'),
            const SizedBox(height: 16),
            field(left, '预计还需'),
            const SizedBox(height: 10),
            Text(done ? '请核对累计投入。剩余为 0 时，标记完成并确认实际用时。' : '可按实际进展修改剩余用时。'),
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
              Navigator.pop(context, (
                spent: int.parse(spent.text),
                left: int.parse(left.text),
              ));
            }
          },
          child: Text(done ? '标记完成' : '更新进度'),
        ),
      ],
    );
  }
}
