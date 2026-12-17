import '../itinerary/itinerary.dart';
import 'notification_analysis.dart';
import 'notification_event.dart';
import 'schedule_matcher.dart';

class ImpactStep {
  const ImpactStep({
    required this.task,
    required this.baseline,
    this.earliest,
    this.predecessor,
    this.absorbed = false,
    this.ripple,
  });

  final ItineraryTask task;
  final int baseline;
  final int? earliest;
  final ItineraryTask? predecessor;
  final bool absorbed;
  final RippleStep? ripple;

  int get lateMinutes => (earliest ?? task.start) - task.start;
  bool get worsens => earliest != null && earliest! > baseline;
}

class NotificationImpact {
  const NotificationImpact({
    this.steps = const [],
    this.alerts = const [],
    this.replanningStart,
  });

  final List<ImpactStep> steps;
  final List<String> alerts;
  final int? replanningStart;

  bool get needsAttention =>
      alerts.isNotEmpty || steps.skip(1).any((step) => step.worsens);
}

/// Reuses the itinerary's dependency calculation for the plan and its preview.
NotificationImpact notificationImpact(
  ExtractedEvent event,
  ScheduleCandidate candidate,
  List<ItineraryTask> tasks,
) {
  final source = candidate.task;
  if (event.aiReview &&
      event.validity == EventValidity.pending &&
      (event.fields['condition'] != null ||
          event.fields['time_range'] != null)) {
    return const NotificationImpact(alerts: ['请核对条件或时间范围，确认后将事件标为有效。']);
  }
  final children = <String, List<ItineraryTask>>{};
  for (final task in tasks) {
    for (final id in task.after) {
      (children[id] ??= []).add(task);
    }
  }

  final newDate = eventDate(event.date);
  final start = eventMinutes(event.time);
  final relativeDelay = event.delayMinutes;
  final newStart =
      start ??
      (relativeDelay == null
          ? null
          : (event.aiReview
                    ? source.start
                    : eventMinutes(event.originalTime) ?? source.start) +
                relativeDelay);
  final movesToAnotherDay = newDate != null && newDate != candidate.day;
  final alerts = <String>[
    if (event.kind == EventKind.cancelled) '通知提到取消，请核对原行程。',
    if (movesToAnotherDay || (newStart != null && newStart >= minutesPerDay))
      '通知涉及跨日调整，请核对原行程和新日期。',
  ];
  final location = event.location?.trim();
  final movesLocation =
      event.kind == EventKind.changed &&
      location != null &&
      location.isNotEmpty &&
      location != source.location.trim();
  if (movesLocation) {
    alerts.add('通知地点为$location，请核对原地点。');
  }
  if (event.kind == EventKind.cancelled ||
      (movesToAnotherDay && start == null)) {
    final order = <ItineraryTask>[source];
    final visited = {source.id};
    final steps = [ImpactStep(task: source, baseline: source.start)];
    for (var index = 0; index < order.length; index++) {
      final parent = order[index];
      for (final child in children[parent.id] ?? <ItineraryTask>[]) {
        if (!visited.add(child.id)) continue;
        order.add(child);
        steps.add(
          ImpactStep(task: child, baseline: child.start, predecessor: parent),
        );
      }
    }
    return NotificationImpact(steps: steps, alerts: alerts);
  }

  if (newStart == null) return NotificationImpact(alerts: alerts);
  final offset = movesToAnotherDay
      ? DateTime.utc(newDate.year, newDate.month, newDate.day)
                .difference(
                  DateTime.utc(
                    candidate.day.year,
                    candidate.day.month,
                    candidate.day.day,
                  ),
                )
                .inDays *
            minutesPerDay
      : 0;
  final revisedStart = newStart + offset;
  // Negative offsets are valid for a plan moved to an earlier date. The
  // preview can still calculate the starts of the other tasks on the old day.
  if (revisedStart == source.start) return NotificationImpact(alerts: alerts);
  if (source.timing != Timing.flexible &&
      !movesToAnotherDay &&
      newStart < minutesPerDay) {
    alerts.add('通知时间为 ${clockTime(newStart)}，请核对原${source.timing.label}。');
  }
  final forecast = RippleForecast.compute(tasks, source.id, revisedStart);
  final steps = [
    for (final row in forecast.trace)
      ImpactStep(
        task: row.task,
        baseline: row.before,
        earliest: row.after,
        predecessor: row.cause,
        absorbed: row.absorbed,
        ripple: row,
      ),
  ];
  alerts.addAll(forecast.overlaps.map((issue) => issue.overlapLabel));
  for (final row in forecast.trace) {
    bool beyond(int t) =>
        t >= minutesPerDay || t + row.task.duration > minutesPerDay;
    if (!movesToAnotherDay &&
        newStart < minutesPerDay &&
        beyond(row.after) &&
        !beyond(row.before)) {
      alerts.add('「${row.task.title}」将跨到次日。');
    }
  }

  return NotificationImpact(
    steps: steps,
    alerts: alerts,
    replanningStart:
        source.timing == Timing.flexible &&
            !movesToAnotherDay &&
            !movesLocation &&
            revisedStart >= 0 &&
            revisedStart < minutesPerDay
        ? revisedStart
        : null,
  );
}
