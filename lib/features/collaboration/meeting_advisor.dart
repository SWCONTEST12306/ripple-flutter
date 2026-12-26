import 'dart:math';

import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import 'meeting_slots.dart';

/// Local proposal. Only the four numeric fields in summary may leave the device.
class SlotPlan {
  const SlotPlan(
    this.slot,
    this.score,
    this.energy,
    this.minutes,
    this.starts,
    this.reasons,
  );
  final int slot, score, energy, minutes;
  final Map<String, int> starts;
  final List<String> reasons;
  Map<String, int> get summary => {
    'slot': slot,
    'score': score,
    'energy': energy,
    'minutes': minutes,
  };
}

class MeetingAdvisor {
  const MeetingAdvisor(this.calendar, this.energy, this.habit);
  final MeetingDay calendar;
  final EnergyInput energy;
  final HabitPreference habit;

  static int _transfer(ItineraryTask task) =>
      task.after.isEmpty ? 0 : task.transfer;

  SlotPlan? suggest(
    int slot,
    int duration,
    String title,
    int now, {
    bool allowMoves = true,
  }) {
    final instant = localMinute(slot);
    final minute = instant.hour * 60 + instant.minute;
    final meeting = ItineraryTask(
      id: '@meeting/$slot',
      title: title,
      start: minute,
      duration: duration,
      location: '',
      timing: Timing.fixed,
    );
    Map<String, int> starts = const {};
    var day = calendar;
    if (!day.available(slot, duration, now)) {
      if (!allowMoves) return null;
      final proposals = _makeSpace(meeting, slot, now);
      if (proposals == null) return null;
      final moved = calendar.shifted(proposals, now);
      if (moved == null || !moved.available(slot, duration, now)) return null;
      day = moved;
      starts = proposals;
    }

    final forecast = EnergyForecast(
      energy.profile,
      [...microWorkload(day.today.tasks), meeting],
      energy.feedback,
      specific: energy.specific,
      memory: energy.memory,
      assessFrom: energy.from,
    );
    var low = 100;
    for (var m = minute; m < minute + duration; m++) {
      low = min(low, forecast.forTask(m, meeting.energy));
    }
    final deficit = max(0, meeting.energy.requiredEnergy - low);
    final preferred = habit.slotFor(meeting.energy.kind);
    final match = preferred == HabitSlot.of(minute);
    final buffer = habit.preferSpace ? 30 : 15;
    final before = day.available(slot - buffer, buffer, now);
    final after = day.available(slot + duration, buffer, now);
    var minutes = 0, preferredMoves = 0;
    for (final t in calendar.today.tasks) {
      final start = starts[t.id];
      if (start == null) continue;
      minutes += (start - t.start).abs();
      if (habit.direction ==
          (start < t.start ? MoveChoice.earlier : MoveChoice.later)) {
        preferredMoves++;
      }
    }
    final score =
        (36 +
                0.6 * low -
                0.45 * deficit +
                (preferred == null
                    ? 0
                    : match
                    ? 8
                    : -4) +
                (before ? 2 : -4) +
                (after ? 2 : -4) -
                min(40, starts.length * 5 + minutes / 8) +
                min(3, preferredMoves * 2))
            .round()
            .clamp(0, 100);
    return SlotPlan(slot, score, low, minutes, starts, [
      '${meeting.energy.kind.label}精力最低 $low 分${deficit > 0 ? '，低于需求 $deficit 分' : ''}',
      if (preferred != null) '${match ? '符合' : '偏离'}${preferred.label}偏好',
      if (before && after) '前后各有 $buffer 分钟缓冲' else '前后缓冲较紧',
      if (preferredMoves > 0) '符合以往${habit.direction!.label}安排的习惯',
      if (energy.fallback) '按基础作息估算',
    ]);
  }

  Map<String, int>? _makeSpace(ItineraryTask meeting, int slot, int now) {
    final tasks = calendar.today.tasks;
    final movable = {
      for (final t in tasks)
        if (calendar.canMove(t, now)) t.id,
    };
    if (movable.isEmpty || tasks.any((t) => t.id == meeting.id)) return null;
    final locked = MeetingDay(
      calendar.day,
      SavedPlan(tasks.where((t) => !movable.contains(t.id))),
      calendar.previous,
      calendar.profile,
    );
    if (!locked.available(slot, meeting.duration, now)) return null;

    // Represent each transfer as occupied time at the front of its task.
    final rows = <ItineraryTask>[];
    final blocked = List<bool>.generate(
      minutesPerDay,
      (i) => !calendar.profile.awake(i) || calendar.profile.napping(i),
    );
    void mark(int a, int b, bool value) {
      if (a < b) {
        blocked.fillRange(
          a.clamp(0, minutesPerDay),
          b.clamp(0, minutesPerDay),
          value,
        );
      }
    }

    for (final t in calendar.previous.tasks) {
      mark(0, t.end - minutesPerDay, true);
      for (final step in t.steps) {
        if (step.start != null && !step.done) {
          mark(step.start! - minutesPerDay, step.end! - minutesPerDay, true);
        }
      }
    }
    for (final t in tasks) {
      for (final step in t.steps) {
        if (step.start != null && !step.done) {
          mark(step.start!, step.end!, true);
        }
      }
    }
    for (final t in tasks) {
      final transfer = _transfer(t);
      final start = t.start - transfer;
      if (start < 0) return null;
      if (!movable.contains(t.id)) mark(start, max(t.start + 1, t.end), false);
      rows.add(
        ItineraryTask(
          id: t.id,
          title: t.title,
          start: start,
          duration: max(t.duration, 1) + transfer,
          location: '',
          after: t.after,
          priority: t.priority,
          timing: movable.contains(t.id) ? Timing.flexible : Timing.fixed,
        ),
      );
    }
    rows.add(meeting);
    for (var i = 0; i < minutesPerDay;) {
      if (!blocked[i]) {
        i++;
        continue;
      }
      final begin = i;
      while (i < minutesPerDay && blocked[i]) {
        i++;
      }
      final id = '@rest/$begin';
      if (tasks.any((t) => t.id == id)) return null;
      rows.add(
        ItineraryTask(
          id: id,
          title: '预留',
          start: begin,
          duration: i - begin,
          location: '',
          timing: Timing.fixed,
        ),
      );
    }
    final floor = microStartMinute(calendar.day, localMinute(now + 1));
    final result = DayOptimizer(
      rows,
      minimumStarts: {for (final id in movable) id: floor},
      nodeLimit: 800,
      timeLimit: const Duration(milliseconds: 45),
    ).solve().option;
    if (result == null) return null;
    final solved = {for (final t in result.tasks) t.id: t.start};
    return {
      for (final t in tasks)
        if (movable.contains(t.id) && solved[t.id]! + _transfer(t) != t.start)
          t.id: solved[t.id]! + _transfer(t),
    };
  }
}

typedef SlotRequest = ({
  Map<DateTime, MeetingAdvisor> advisors,
  List<int> slots,
  int duration,
  String title,
  int now,
  bool allowMoves,
});

/// CPU-bound search runs away from the UI isolate.
Map<int, SlotPlan> evaluateSlots(SlotRequest request) {
  final result = <int, SlotPlan>{};
  for (final slot in request.slots) {
    final advisor = request.advisors[planDay(localMinute(slot))];
    final plan = advisor?.suggest(
      slot,
      request.duration,
      request.title,
      request.now,
      allowMoves: request.allowMoves,
    );
    if (plan != null) result[slot] = plan;
  }
  return result;
}
