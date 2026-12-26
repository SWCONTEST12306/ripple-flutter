import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';

int epochMinute(DateTime time) => time.millisecondsSinceEpoch ~/ 60000;
DateTime localMinute(int instant) =>
    DateTime.fromMillisecondsSinceEpoch(instant * 60000);

String slotLabel(int slot, int duration, {bool date = true}) {
  final start = localMinute(slot), end = localMinute(slot + duration);
  String time(DateTime value) => clockTime(value.hour * 60 + value.minute);
  final prefix = date ? '${planDayKey(start)}  ' : '';
  final next = planDay(start) == planDay(end) ? '' : '次日 ';
  return '$prefix${time(start)}–$next${time(end)}';
}

/// Projects local plans onto a day, including spillover from the previous one.
/// The only value shared with the service is a user-approved list of instants.
class MeetingDay {
  MeetingDay(this.day, this.today, this.previous, this.profile);
  final DateTime day;
  final SavedPlan today, previous;
  final EnergyProfile profile;
  DateTime get yesterday => DateTime(day.year, day.month, day.day - 1);

  static Future<MeetingDay> load(
    PlanRepository repo,
    EnergyProfile profile,
    DateTime day,
  ) async {
    final today = await repo.load(day);
    final previous = await repo.load(
      DateTime(day.year, day.month, day.day - 1),
    );
    return MeetingDay(day, today, previous, profile);
  }

  bool available(int slot, int duration, int now) {
    final start = localMinute(slot), finish = localMinute(slot + duration);
    final minute = start.hour * 60 + start.minute;
    final until = minute + duration;
    if (slot <= now ||
        duration <= 0 ||
        planDay(start) != day ||
        start.timeZoneOffset != finish.timeZoneOffset ||
        until > minutesPerDay) {
      return false;
    }
    for (var m = minute; m < until; m++) {
      if (!profile.awake(m) || profile.napping(m)) return false;
    }
    bool conflict(SavedPlan plan, int shift) {
      bool overlaps(int a, int b) => a + shift < until && b + shift > minute;
      for (final task in plan.tasks) {
        final transfer = task.after.isEmpty ? 0 : task.transfer;
        if (overlaps(
          task.start - transfer,
          task.duration == 0 ? task.start + 1 : task.end,
        )) {
          return true;
        }
        for (final step in task.steps) {
          if (!step.done &&
              step.start != null &&
              overlaps(step.start!, step.end!)) {
            return true;
          }
        }
      }
      return false;
    }

    return !conflict(today, 0) && !conflict(previous, -minutesPerDay);
  }

  Future<void> addToPlan(
    PlanController controller,
    String round,
    String title,
    int slot,
    int duration,
    int now,
  ) async {
    final id = 'meeting-$round';
    if (today.tasks.any((t) => t.id == id)) {
      throw const FormatException('这次协同安排已加入日程。');
    }
    if (!available(slot, duration, now)) {
      throw const FormatException('该时间已过或与本机安排冲突，请先检查日程。');
    }
    final start = localMinute(slot);
    await controller.addMeeting(
      ItineraryTask(
        id: id,
        title: title,
        start: start.hour * 60 + start.minute,
        duration: duration,
        location: '',
        timing: Timing.fixed,
      ),
      preview: today,
      previous: previous,
    );
  }
}
