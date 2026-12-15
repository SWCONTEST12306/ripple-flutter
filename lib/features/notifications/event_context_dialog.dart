import 'package:material_ui/material_ui.dart';

import '../itinerary/day_picker.dart';
import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import 'event_understanding.dart';
import 'notification_model.dart';

class EventContextDialog extends StatefulWidget {
  const EventContextDialog({
    super.key,
    required this.model,
    required this.repository,
    required this.text,
    required this.day,
  });
  final NotificationModel model;
  final PlanRepository repository;
  final String text;
  final DateTime day;

  @override
  State<EventContextDialog> createState() => _EventContextDialogState();
}

class _EventContextDialogState extends State<EventContextDialog> {
  late DateTime _day = widget.day;
  late Future<SavedPlan> _plan = widget.repository.load(_day);
  final _selected = <ItineraryTask>{};

  Future<void> _pick() async {
    final day = await pickPlanDay(context, _day);
    if (!mounted || day == null || day == _day) return;
    setState(() {
      _day = day;
      _selected.clear();
      _plan = widget.repository.load(_day);
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('附带行程'),
    scrollable: true,
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${widget.model.model} · ${widget.model.baseUrl.authority}'),
        const SizedBox(height: 12),
        const Text('勾选要随原文一起发送的行程。解析成功后会重新填入表单。'),
        const SizedBox(height: 12),
        Text(widget.text),
        const Divider(height: 28),
        TextButton.icon(
          onPressed: _pick,
          icon: const Icon(Icons.calendar_month_outlined),
          label: Text(planDayLabel(_day)),
        ),
        FutureBuilder<SavedPlan>(
          key: ValueKey(_day),
          future: _plan,
          builder: (context, snapshot) {
            if (snapshot.hasError) return const Text('日程读取失败，请稍后重试。');
            if (!snapshot.hasData) return const LinearProgressIndicator();
            final tasks = snapshot.data!.tasks;
            if (tasks.isEmpty) return const Text('当天没有行程，可换一天。');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('可选行程，最多 ${EventUnderstanding.maxTasks} 项'),
                for (final task in tasks)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _selected.contains(task),
                    title: Text('${clockTime(task.start)}  ${task.title}'),
                    subtitle: task.location.isEmpty && task.people.isEmpty
                        ? null
                        : Text(
                            [
                              if (task.location.isNotEmpty) task.location,
                              ...task.people,
                            ].join(' · '),
                          ),
                    onChanged:
                        _selected.length >= EventUnderstanding.maxTasks &&
                            !_selected.contains(task)
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _selected.add(task);
                            } else {
                              _selected.remove(task);
                            }
                          }),
                  ),
              ],
            );
          },
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _selected.isEmpty
            ? null
            : () => Navigator.pop(
                context,
                EventUnderstanding(_day, _selected.toList()),
              ),
        child: Text('附带 ${_selected.length} 项并解析'),
      ),
    ],
  );
}
