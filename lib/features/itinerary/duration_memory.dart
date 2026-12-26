import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'habit_store.dart';
import 'itinerary.dart';
import 'plan_controller.dart';

String durationKey(String title) =>
    title.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

typedef TimingSample = ({DateTime day, String id, int minutes});

class DurationHistory {
  DurationHistory(this.title, this.samples);
  final String title;
  final List<TimingSample> samples;

  // Reduce repeats on one busy day to one observation before combining days.
  late final Map<DateTime, double> daily = _daily();
  Map<DateTime, double> _daily() {
    final groups = <DateTime, List<double>>{};
    for (final s in samples) {
      (groups[s.day] ??= []).add(s.minutes.toDouble());
    }
    return groups.map((day, values) => MapEntry(day, _median(values)));
  }

  static double _median(List<double> values) {
    values.sort();
    return (values[(values.length - 1) ~/ 2] + values[values.length ~/ 2]) / 2;
  }

  int? get suggested => daily.length < HabitMemory.minimumDays
      ? null
      : _median(daily.values.toList()).round();
}

// Only read dates indexed by successful checklist saves. React to edits,
// reopened steps and deletions rather than keeping a duplicate task database.
final durationHistoryProvider = FutureProvider.autoDispose
    .family<Map<String, DurationHistory>, DateTime>((ref, target) async {
      final memory = await ref.watch(habitMemoryProvider.future);
      if (!ref.mounted || !memory.enabled) return {};
      final today = planDay(DateTime.now());
      final end = target.isBefore(today) ? planDay(target) : today;
      final start = DateTime(
        end.year,
        end.month,
        end.day - HabitMemory.window + 1,
      );
      final days =
          memory.timed.keys
              .where((day) => !day.isBefore(start) && !day.isAfter(end))
              .toList()
            ..sort((a, b) => b.compareTo(a));
      final plans = await Future.wait([
        for (final day in days) ref.watch(itineraryProvider(day).future),
      ]);
      final grouped = <String, DurationHistory>{};
      for (final (i, day) in days.indexed) {
        for (final task in plans[i].tasks) {
          if (!memory.timed[day]!.contains(task.id) ||
              !task.steps.hasActualTime) {
            continue;
          }
          final key = durationKey(task.title);
          if (key.isEmpty) continue;
          (grouped[key] ??= DurationHistory(task.title, [])).samples.add((
            day: day,
            id: task.id,
            minutes: task.steps.spentMinutes,
          ));
        }
      }
      return grouped;
    });
