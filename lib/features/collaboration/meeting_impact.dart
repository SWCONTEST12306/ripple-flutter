import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import 'connection_api.dart';
import 'meeting_slots.dart';

const changeReasons = {
  'conflict': '日程冲突',
  'delay': '行程延误',
  'deadline': '截止日期变化',
  'change': '主动改期',
};

String changeLabel(Json row) {
  final delay = row['delay'] ?? 0;
  return delay > 0 ? '预计延误 $delay 分钟' : changeReasons[row['reason']] ?? '改期';
}

class LinkedBooking {
  const LinkedBooking(this.day, this.plan, this.task);
  final DateTime day;
  final SavedPlan plan;
  final ItineraryTask task;
  int get slot =>
      epochMinute(DateTime(day.year, day.month, day.day, 0, task.start));
  bool matches(int target, int duration) =>
      slot == target && task.duration == duration;

  static Future<LinkedBooking?> find(
    Json row,
    Future<SavedPlan> Function(DateTime) load,
  ) async {
    final dates = <DateTime>{
      for (final t in [
        row['original'] ?? row['confirmed'],
        ...?row['history'] as List?,
      ])
        if (t is int) planDay(localMinute(t)),
    };
    LinkedBooking? found;
    for (final day in dates) {
      final plan = await load(day);
      final item = plan.tasks
          .where((t) => t.id == 'meeting-${row['id']}')
          .firstOrNull;
      if (item != null) {
        if (found != null) throw const FormatException('多个日期存在同一约定，请先检查并保留一条。');
        found = LinkedBooking(day, plan, item);
      }
    }
    return found;
  }
}

/// Release only this booking in a hypothetical plan. Real dependencies are
/// checked against the original snapshots again at commit.
MeetingDay withoutBooking(MeetingDay calendar, String id) {
  SavedPlan exclude(SavedPlan plan) => SavedPlan([
    for (final t in plan.tasks)
      if (t.id != id)
        if (t.after.contains(id))
          t.reschedule(after: t.after.where((p) => p != id).toList())
        else
          t,
  ]);
  return MeetingDay(
    calendar.day,
    exclude(calendar.today),
    exclude(calendar.previous),
    calendar.profile,
  );
}

class MeetingImpact {
  const MeetingImpact(this.row, this.label, this.detail);
  final Json row;
  final String label, detail;

  static Future<MeetingImpact?> detect(
    Json row,
    Future<SavedPlan> Function(DateTime) load,
    EnergyProfile profile,
    int now,
  ) async {
    final int slot = row['confirmed'], duration = row['duration'];
    final day = planDay(localMinute(slot));
    final label = slotLabel(slot, duration);
    if (row['reason'] != null) {
      final action = row['replied'] == 1 ? '查看进度' : '待提交空档';
      return MeetingImpact(
        row,
        '改期协商 · $action',
        '${changeLabel(row)}，原约定 $label 仍有效',
      );
    }
    if (slot + duration <= now) return null;
    final local = await LinkedBooking.find(row, load);
    if (local != null && !local.matches(slot, duration)) {
      final changed = (row['history'] as List? ?? []).contains(local.slot);
      return MeetingImpact(
        row,
        changed ? '团队已改期 · 待同步' : '本机时间与团队不同',
        '本机 ${slotLabel(local.slot, local.task.duration)}\n团队 $label',
      );
    }
    if (row['due'] != null && planDayKey(day).compareTo(row['due']) > 0) {
      return MeetingImpact(row, '约定晚于任务截止日期', '$label · 截止 ${row['due']}');
    }
    final plan = await load(day);
    final id = 'meeting-${row['id']}';
    final other = plan.tasks.where((t) => t.id != id);
    final calendar = MeetingDay(
      day,
      SavedPlan(other),
      await load(DateTime(day.year, day.month, day.day - 1)),
      profile,
    );
    final start = localMinute(slot).hour * 60 + localMinute(slot).minute;
    final end = start + duration;
    final analysis = const Planner().analyze(plan.tasks);
    final affected = <String>{};
    for (final t in other) {
      final earliest = analysis.earliestStarts[t.id]!;
      final transfer = t.after.isEmpty ? 0 : t.transfer;
      if ((t.start - transfer < end &&
              t.start + (t.duration == 0 ? 1 : t.duration) > start) ||
          (earliest - transfer < end && earliest + t.duration > start) ||
          t.steps.any(
            (s) =>
                !s.done && s.start != null && s.start! < end && s.end! > start,
          )) {
        affected.add(t.title);
      }
    }
    if (local != null && analysis.earliestStarts[id]! > start) {
      affected.add('前置行程延误');
    }
    if (affected.isNotEmpty || !calendar.available(slot, duration, slot - 1)) {
      final reason = affected.isEmpty ? '作息或跨日安排' : affected.take(2).join('、');
      return MeetingImpact(row, '团队约定有冲突', '$label · 影响来自$reason');
    }
    if (local == null &&
        (row['history'] as List? ?? []).isNotEmpty &&
        slot > now) {
      return MeetingImpact(row, '团队已改期 · 可加入日程', label);
    }
    return null;
  }
}
