part of 'itinerary.dart';

/// V1 stored a single mood per minute. Keep that representation for whole-day
/// check-ins; independent, same-minute axis reports take precedence.
class EnergyLog {
  const EnergyLog({
    this.general = const {},
    this.specific = const {},
    this.expected = const {},
  });
  final Map<int, EnergyMood> general;
  final Map<EnergyAxis, Map<int, EnergyMood>> specific;
  // Model estimates before learning or direct feedback. No task content.
  final Map<int, List<int>> expected;

  Map<int, EnergyMood> forAxis(EnergyAxis? axis) =>
      axis == null ? general : specific[axis] ?? const {};
  Set<int> get minutes => {
    ...general.keys,
    for (final m in specific.values) ...m.keys,
  };
  EnergyLog change(
    int minute,
    EnergyMood? mood, {
    EnergyAxis? axis,
    List<int>? baseline,
  }) {
    RangeError.checkValueInInterval(minute, 0, minutesPerDay - 1);
    final values = {...forAxis(axis)};
    if (mood == null) {
      values.remove(minute);
    } else {
      values[minute] = mood;
    }
    final all = axis == null ? values : general;
    final individual = {...specific, ?axis: values};
    final predictions = {...expected};
    if (mood != null && baseline != null) {
      predictions.putIfAbsent(minute, () => List<int>.unmodifiable(baseline));
    }
    if (!all.containsKey(minute) &&
        !individual.values.any((m) => m.containsKey(minute))) {
      predictions.remove(minute);
    }
    return EnergyLog(general: all, specific: individual, expected: predictions);
  }

  Map<String, dynamic> toJson() => {
    for (final e in general.entries) '${e.key}': e.value.name,
    for (final a in specific.entries)
      for (final e in a.value.entries) '${a.key.name}@${e.key}': e.value.name,
    for (final e in expected.entries) 'expected@${e.key}': e.value,
  };

  factory EnergyLog.fromJson(Map<String, dynamic> json) {
    final all = <int, EnergyMood>{},
        axes = <EnergyAxis, Map<int, EnergyMood>>{},
        estimates = <int, List<int>>{};
    for (final e in json.entries) {
      final parts = e.key.split('@');
      final minute = int.tryParse(parts.last);
      if (minute == null ||
          minute < 0 ||
          minute >= minutesPerDay ||
          parts.length > 2) {
        continue;
      }
      final value = e.value;
      if (parts.first == 'expected' &&
          value is List &&
          value.length == 3 &&
          value.every((x) => x is int && x >= 0 && x <= 100)) {
        estimates[minute] = value.cast<int>();
        continue;
      }
      final mood = EnergyMood.values.asNameMap()[value];
      if (mood == null) continue;
      final axis = EnergyAxis.values.asNameMap()[parts.first];
      if (parts.length == 1) {
        all[minute] = mood;
      } else if (axis != null) {
        (axes[axis] ??= {})[minute] = mood;
      }
    }
    return EnergyLog(general: all, specific: axes, expected: estimates);
  }
}

class LearningSettings {
  const LearningSettings({
    this.enabled = true,
    this.muted = const {},
    this.ignoreThrough,
  });
  final bool enabled;
  final Set<String> muted;
  final DateTime? ignoreThrough;
  LearningSettings toggle(bool value) => LearningSettings(
    enabled: value,
    muted: muted,
    ignoreThrough: ignoreThrough,
  );
  LearningSettings include(String key, bool value) {
    final next = {...muted};
    if (value) {
      next.remove(key);
    } else {
      next.add(key);
    }
    return LearningSettings(
      enabled: enabled,
      muted: next,
      ignoreThrough: ignoreThrough,
    );
  }

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'muted': muted.toList(),
    'ignoreThrough': ignoreThrough?.toIso8601String(),
  };
  factory LearningSettings.fromJson(Map<String, dynamic> json) =>
      LearningSettings(
        enabled: json['enabled'] != false,
        muted: json['muted'] is List
            ? (json['muted'] as List).whereType<String>().toSet()
            : const {},
        ignoreThrough: DateTime.tryParse('${json['ignoreThrough']}'),
      );
}

class EnergyHabit {
  const EnergyHabit(
    this.axis,
    this.block,
    this.days,
    this.delta,
    this.sameType,
  );
  final EnergyAxis axis;
  final int block, delta;
  final List<DateTime> days;
  final bool sameType;
  String get key => '${axis.name}-$block';
  String get period =>
      '${clockTime(block * 240)}–${block == 5 ? "24:00" : clockTime((block + 1) * 240)}';
  String get adjustment => delta > 0 ? '+$delta' : '$delta';
}

class EnergyMemory {
  static const window = 28;
  static const minimumDays = 3;
  const EnergyMemory({
    this.rules = const [],
    this.settings = const LearningSettings(),
    this.feedbackDays = const {},
  });
  final List<EnergyHabit> rules;
  final LearningSettings settings;
  // Show all eligible days, including those outside a rule's weekday filter.
  final Set<DateTime> feedbackDays;
  int get dayCount => feedbackDays.length;
  bool active(EnergyHabit rule) =>
      settings.enabled && !settings.muted.contains(rule.key) && rule.delta != 0;
  Iterable<EnergyHabit> get applied => rules.where(active);

  /// Each calendar day contributes at most one observation per channel/slot.
  /// A shrinkage prior and cap keep the short history from dominating.
  static EnergyMemory learn({
    required Map<DateTime, EnergyLog> history,
    required EnergyProfile profile,
    required DateTime today,
    required DateTime target,
    LearningSettings settings = const LearningSettings(),
  }) {
    final buckets = <(EnergyAxis, int), Map<DateTime, List<double>>>{};
    final end = today.isBefore(target) ? today : target;
    final start = DateTime(end.year, end.month, end.day - window);
    final seen = <DateTime>{};
    for (final entry in history.entries) {
      final date = DateTime(entry.key.year, entry.key.month, entry.key.day);
      if (date.isBefore(start) ||
          !date.isBefore(end) ||
          settings.ignoreThrough != null &&
              !date.isAfter(settings.ignoreThrough!)) {
        continue;
      }
      final log = entry.value;
      for (final minute in log.minutes) {
        if (!profile.awake(minute)) continue;
        for (final axis in EnergyAxis.values) {
          final mood = log.specific[axis]?[minute] ?? log.general[minute];
          if (mood == null) continue;
          final expected =
              log.expected[minute]?[axis.index] ??
              profile.baseline(minute).round();
          final days = buckets[(axis, minute ~/ 240)] ??= {};
          (days[date] ??= []).add(
            (mood.score - expected).clamp(-35, 35).toDouble(),
          );
          seen.add(date);
        }
      }
    }
    final habits = <EnergyHabit>[];
    for (final e in buckets.entries) {
      final (axis, block) = e.key;
      final same = e.value.keys
          .where((d) => (d.weekday <= 5) == (target.weekday <= 5))
          .toList();
      final specific = same.length >= minimumDays;
      final days = (specific ? same : e.value.keys.toList())..sort();
      double total = 0;
      for (final day in days) {
        final points = e.value[day]!;
        total += points.reduce((a, b) => a + b) / points.length;
      }
      final delta = days.length < minimumDays
          ? 0
          : (total / (days.length + 4)).round().clamp(-12, 12);
      habits.add(EnergyHabit(axis, block, days, delta, specific));
    }
    habits.sort(
      (a, b) => a.block == b.block
          ? a.axis.index.compareTo(b.axis.index)
          : a.block.compareTo(b.block),
    );
    return EnergyMemory(
      rules: habits,
      settings: settings,
      feedbackDays: Set.unmodifiable(seen),
    );
  }
}
