part of 'itinerary.dart';

/// Time-of-day buckets for habit learning. Edit here to change the scale.
enum HabitSlot {
  night('夜间', 0, 5 * 60),
  early('早晨', 5 * 60, 9 * 60),
  morning('上午', 9 * 60, 12 * 60),
  afternoon('下午', 12 * 60, 18 * 60),
  evening('晚上', 18 * 60, 24 * 60);

  const HabitSlot(this.label, this.start, this.end);
  final String label;
  final int start;
  final int end;

  static HabitSlot of(int minute) {
    final m = minute % minutesPerDay;
    for (final slot in values) {
      if (m >= slot.start && m < slot.end) return slot;
    }
    return night;
  }
}

enum DayTightness {
  tight('有点紧'),
  ok('刚刚好'),
  loose('比较宽松');

  const DayTightness(this.label);
  final String label;
}

/// One voluntary time change. Only the month/day key, task id, category and
/// start minutes are stored; never titles or note text.
class HabitMove {
  const HabitMove({required this.kind, required this.from, required this.to});

  final EnergyKind kind;
  final int from;
  final int to;

  HabitSlot get fromSlot => HabitSlot.of(from);
  HabitSlot get toSlot => HabitSlot.of(to);

  Map<String, dynamic> toJson() => {'kind': kind.name, 'from': from, 'to': to};

  static HabitMove? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final kind = EnergyKind.values.asNameMap()[raw['kind']];
    final from = raw['from'];
    final to = raw['to'];
    if (kind == null || from is! int || to is! int) return null;
    if (from < 0 || from >= minutesPerDay || to < 0 || to >= minutesPerDay) {
      return null;
    }
    if (from == to) return null;
    return HabitMove(kind: kind, from: from, to: to);
  }
}

class HabitDay {
  const HabitDay({this.moves = const {}, this.tightness});

  /// Latest voluntary change per task id on this day.
  final Map<String, HabitMove> moves;
  final DayTightness? tightness;

  bool get isEmpty => moves.isEmpty && tightness == null;

  HabitDay withMove(String taskId, HabitMove? move) {
    final next = {...moves};
    if (move == null) {
      next.remove(taskId);
    } else {
      next[taskId] = move;
    }
    return HabitDay(moves: Map.unmodifiable(next), tightness: tightness);
  }

  HabitDay withTightness(DayTightness? value) =>
      HabitDay(moves: moves, tightness: value);

  Map<String, dynamic> toJson() => {
    if (moves.isNotEmpty)
      'moves': {
        for (final entry in moves.entries) entry.key: entry.value.toJson(),
      },
    if (tightness != null) 'tightness': tightness!.name,
  };

  factory HabitDay.fromJson(Map<String, dynamic> json) {
    final moves = <String, HabitMove>{};
    final raw = json['moves'];
    if (raw is Map) {
      for (final entry in raw.entries) {
        final key = entry.key;
        if (key is! String || key.isEmpty) continue;
        final move = HabitMove.tryParse(entry.value);
        if (move != null) moves[key] = move;
      }
    }
    return HabitDay(
      moves: Map.unmodifiable(moves),
      tightness: DayTightness.values.asNameMap()[json['tightness']],
    );
  }
}

class HabitSlotRule {
  const HabitSlotRule({
    required this.kind,
    required this.slot,
    required this.days,
    required this.validDays,
  });

  final EnergyKind kind;
  final HabitSlot slot;

  /// Valid days supporting [slot].
  final int days;

  /// All days that cast a valid vote for this category.
  final int validDays;
}

/// Learned, read-only view of the local habit records for one target day.
class HabitPreference {
  const HabitPreference({
    this.slots = const {},
    this.tightDays = 0,
    this.okDays = 0,
    this.looseDays = 0,
    this.preferSpace = false,
    this.direction,
    this.manual = const {},
  });

  final Map<EnergyKind, HabitSlotRule> slots;
  final int tightDays;
  final int okDays;
  final int looseDays;

  /// Set only when tight feedback is the clear majority.
  final bool preferSpace;
  final MoveChoice? direction;
  final Map<EnergyKind, HabitSlot> manual;

  int get tightnessDays => tightDays + okDays + looseDays;
  bool get active =>
      direction != null || manual.isNotEmpty || slots.isNotEmpty || preferSpace;
  HabitSlot? slotFor(EnergyKind kind) => manual[kind] ?? slots[kind]?.slot;
}

/// All habit data lives in one local JSON value. Learning only ever looks at
/// the recent [window] days; pruning keeps the same horizon on disk.
class HabitMemory {
  const HabitMemory({
    this.days = const {},
    this.enabled = true,
    this.manual = const {},
    this.timed = const {},
    this.personal = const PersonalMemory(),
  });

  final Map<EnergyKind, HabitSlot> manual;
  // References only. Titles and actual times stay in the saved plan.
  final Map<DateTime, Set<String>> timed;
  final PersonalMemory personal;
  bool get isEmpty =>
      manual.isEmpty && days.isEmpty && timed.isEmpty && personal.isEmpty;

  HabitMemory copyWith({
    bool? enabled,
    Map<DateTime, HabitDay>? days,
    Map<EnergyKind, HabitSlot>? manual,
    Map<DateTime, Set<String>>? timed,
    PersonalMemory? personal,
  }) => HabitMemory(
    days: days ?? this.days,
    enabled: enabled ?? this.enabled,
    manual: manual ?? this.manual,
    timed: timed ?? this.timed,
    personal: personal ?? this.personal,
  );

  HabitMemory setSlot(EnergyKind kind, HabitSlot? slot) {
    final next = {...manual};
    if (slot == null) {
      next.remove(kind);
    } else {
      next[kind] = slot;
    }
    return copyWith(manual: Map.unmodifiable(next));
  }

  HabitMemory withTiming(DateTime date, String id, bool include) {
    final key = _day(date);
    final ids = {...?timed[key]};
    if (ids.contains(id) == include) return this;
    if (include) {
      ids.add(id);
    } else {
      ids.remove(id);
    }
    final next = {...timed}..remove(key);
    if (ids.isNotEmpty) next[key] = Set.unmodifiable(ids);
    return copyWith(timed: Map.unmodifiable(next));
  }

  static const window = 28;
  static const minimumDays = 3;
  static const storageKey = 'ripple.habit.v1';

  final Map<DateTime, HabitDay> days;
  final bool enabled;

  static DateTime _day(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  static String dayKey(DateTime value) {
    final d = _day(value);
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  HabitDay day(DateTime value) => days[_day(value)] ?? const HabitDay();

  DayTightness? tightnessOn(DateTime value) => day(value).tightness;

  HabitMemory withEnabled(bool value) => copyWith(enabled: value);

  HabitMemory withMove(DateTime value, String taskId, HabitMove? move) {
    final key = _day(value);
    final current = days[key] ?? const HabitDay();
    final next = current.withMove(taskId, move);
    final updated = {...days};
    if (next.isEmpty) {
      updated.remove(key);
    } else {
      updated[key] = next;
    }
    return copyWith(days: Map.unmodifiable(updated));
  }

  HabitMemory withTightness(DateTime value, DayTightness? tightness) {
    final key = _day(value);
    final current = days[key] ?? const HabitDay();
    final next = current.withTightness(tightness);
    final updated = {...days};
    if (next.isEmpty) {
      updated.remove(key);
    } else {
      updated[key] = next;
    }
    return copyWith(days: Map.unmodifiable(updated));
  }

  /// Drops entries older than the 28-day horizon anchored at the latest known
  /// day (so a device date change never wipes newer test/import data).
  HabitMemory pruned(DateTime now) {
    if (days.isEmpty && timed.isEmpty) return this;
    var latest = _day(now);
    for (final key in days.keys) {
      if (key.isAfter(latest)) latest = key;
    }
    final cutoff = DateTime(
      latest.year,
      latest.month,
      latest.day - (window - 1),
    );
    final kept = <DateTime, HabitDay>{
      for (final entry in days.entries)
        if (!entry.key.isBefore(cutoff)) entry.key: entry.value,
    };
    final actualCutoff = DateTime(now.year, now.month, now.day - window + 1);
    final recent = {...timed}..removeWhere((d, _) => d.isBefore(actualCutoff));
    if (kept.length == days.length && recent.length == timed.length) {
      return this;
    }
    return copyWith(
      days: Map.unmodifiable(kept),
      timed: Map.unmodifiable(recent),
    );
  }

  /// Defaults live here: 28-day window, at least 3 distinct days and a strict
  /// majority (over voting days) for a signal to become active. Days whose
  /// changes for one category point to different slots cast no vote.
  HabitPreference learn({required DateTime today, required DateTime target}) {
    if (!enabled) return const HabitPreference();
    final end = _day(today.isBefore(target) ? today : target);
    final start = DateTime(end.year, end.month, end.day - (window - 1));
    final votes = <EnergyKind, Map<DateTime, HabitSlot?>>{};
    final tightness = <DayTightness, int>{};
    for (final entry in days.entries) {
      final date = _day(entry.key);
      if (date.isBefore(start) || date.isAfter(end)) continue;
      final record = entry.value;
      if (record.tightness case final value?) {
        tightness[value] = (tightness[value] ?? 0) + 1;
      }
      final byKind = <EnergyKind, Set<HabitSlot>>{};
      for (final move in record.moves.values) {
        final from = move.fromSlot;
        final to = move.toSlot;
        if (from == to) continue;
        (byKind[move.kind] ??= {}).add(to);
      }
      for (final item in byKind.entries) {
        final perKind = votes[item.key] ??= <DateTime, HabitSlot?>{};
        perKind[date] = item.value.length == 1 ? item.value.single : null;
      }
    }
    final rules = <EnergyKind, HabitSlotRule>{};
    for (final kind in EnergyKind.values) {
      final perDay = votes[kind];
      if (perDay == null) continue;
      final valid = perDay.values.whereType<HabitSlot>().toList();
      if (valid.length < minimumDays) continue;
      final counts = <HabitSlot, int>{};
      for (final slot in valid) {
        counts[slot] = (counts[slot] ?? 0) + 1;
      }
      for (final item in counts.entries) {
        if (item.value * 2 > valid.length) {
          rules[kind] = HabitSlotRule(
            kind: kind,
            slot: item.key,
            days: item.value,
            validDays: valid.length,
          );
          break;
        }
      }
    }
    final tight = tightness[DayTightness.tight] ?? 0;
    final ok = tightness[DayTightness.ok] ?? 0;
    final loose = tightness[DayTightness.loose] ?? 0;
    final total = tight + ok + loose;
    return HabitPreference(
      slots: Map.unmodifiable(rules),
      direction: personal.preference(end),
      manual: manual,
      tightDays: tight,
      okDays: ok,
      looseDays: loose,
      preferSpace: total >= minimumDays && tight * 2 > total,
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    if (!personal.isEmpty) 'personal': personal.toJson(),
    if (manual.isNotEmpty)
      'manual': manual.map((kind, slot) => MapEntry(kind.name, slot.name)),
    if (timed.isNotEmpty)
      'timed': timed.map((day, ids) => MapEntry(dayKey(day), ids.toList())),
    'days': {
      for (final entry in days.entries)
        if (!entry.value.isEmpty) dayKey(entry.key): entry.value.toJson(),
    },
  };

  factory HabitMemory.fromJson(Map<String, dynamic> json) {
    final days = <DateTime, HabitDay>{};
    final raw = json['days'];
    if (raw is Map) {
      for (final entry in raw.entries) {
        final key = entry.key;
        if (key is! String || entry.value is! Map) continue;
        final parsed = DateTime.tryParse(key);
        if (parsed == null) continue;
        final record = HabitDay.fromJson(
          (entry.value as Map).cast<String, dynamic>(),
        );
        if (!record.isEmpty) days[_day(parsed)] = record;
      }
    }
    return HabitMemory(
      days: Map.unmodifiable(days),
      enabled: json['enabled'] != false,
      personal: PersonalMemory.read(json['personal']),
      manual: Map.unmodifiable({
        if (json['manual'] case final Map entries)
          for (final kind in EnergyKind.values)
            kind: ?HabitSlot.values.asNameMap()[entries[kind.name]],
      }),
      timed: Map.unmodifiable({
        if (json['timed'] case final Map records)
          for (final entry in records.entries)
            if (entry.key is String && entry.value is List)
              if (DateTime.tryParse(entry.key as String) case final date?)
                _day(date): Set<String>.unmodifiable(
                  (entry.value as List).whereType<String>().where(
                    (id) => id.isNotEmpty,
                  ),
                ),
      }),
    );
  }
}

/// Free minutes strictly between occupied blocks inside the waking window.
/// Sleep never counts as rest; required transfer time counts as occupied.
/// Returns null when a task falls outside the waking window, so such a
/// candidate can never be promoted as having "more rest time".
int? habitRestGap(
  List<ItineraryTask> tasks, [
  EnergyProfile profile = const EnergyProfile(),
]) {
  final span = profile.span;
  if (span <= 0) return 0;
  final busy = List.filled(minutesPerDay, false);
  for (final task in tasks) {
    if (task.start < 0 ||
        task.start >= minutesPerDay ||
        task.duration < 0 ||
        task.end > minutesPerDay) {
      return null;
    }
    if (!profile.awake(task.start) ||
        (task.start - profile.wake) % minutesPerDay + task.duration > span) {
      return null;
    }
    if (task.after.isNotEmpty && task.transfer > 0) {
      for (var t = max(0, task.start - task.transfer); t < task.start; t++) {
        busy[t] = true;
      }
    }
    final end = task.start + max(1, task.duration);
    for (var t = task.start; t < end; t++) {
      busy[t] = true;
    }
  }
  var total = 0;
  var run = 0;
  var seenBusy = false;
  for (var i = 0; i < span; i++) {
    final minute = (profile.wake + i) % minutesPerDay;
    if (busy[minute]) {
      if (seenBusy && run > 0) total += run;
      run = 0;
      seenBusy = true;
    } else if (seenBusy) {
      run++;
    }
  }
  return total;
}

/// Adds or clears the single sample for [taskId] on [day]. Only a deliberate
/// change counts: the old slot must still fit, the new plan must not be in
/// conflict, the task stays flexible, and its category must be unchanged.
/// Moving back to the original start withdraws the sample.
HabitMemory recordHabitReschedule(
  HabitMemory memory, {
  required DateTime day,
  required List<ItineraryTask> before,
  required List<ItineraryTask> after,
  required String taskId,
}) {
  if (!memory.enabled) return memory;
  final old = before.where((task) => task.id == taskId).firstOrNull;
  final next = after.where((task) => task.id == taskId).firstOrNull;
  if (old == null || next == null) return memory;
  if (old.start == next.start) return memory;
  final key = HabitMemory._day(day);
  final existing = memory.day(key).moves[taskId];
  final flexible =
      old.timing == Timing.flexible && next.timing == Timing.flexible;
  if (!flexible || old.energy.kind != next.energy.kind) {
    return existing == null ? memory : memory.withMove(key, taskId, null);
  }
  final from = existing?.from ?? old.start;
  if (next.start == from) {
    return existing == null ? memory : memory.withMove(key, taskId, null);
  }
  const planner = Planner();
  bool fits(List<ItineraryTask> tasks) {
    try {
      final analysis = planner.analyze(tasks);
      return !analysis.conflicts.any(
        (issue) => issue.task.id == taskId || issue.predecessor?.id == taskId,
      );
    } on FormatException {
      return false;
    }
  }

  final restored = [
    for (final task in after)
      task.id == taskId ? next.reschedule(start: old.start) : task,
  ];
  if (!fits(restored) || !fits(after)) return memory;
  return memory.withMove(
    key,
    taskId,
    HabitMove(kind: next.energy.kind, from: from, to: next.start),
  );
}

class HabitRanking {
  const HabitRanking(this.options, this.reason);
  final List<ReplanOption> options;

  /// Non-null only when habit memory actually changed the top choice.
  final String? reason;
}

/// Secondary ordering inside the original winner's cost tier only. The
/// original rule stays primary and its winner is kept for comparison; no
/// candidate is generated or searched here. Tight-space preference comes
/// first, then slot preference, then original order.
HabitRanking rankOptionsWithHabit({
  required List<ReplanOption> options,
  required List<ItineraryTask> original,
  required HabitPreference preference,
  EnergyProfile profile = const EnergyProfile(),
}) {
  HabitRanking unchanged() => HabitRanking(options, null);
  if (options.length < 2 || !preference.active) return unchanged();
  if (options.any(
    (option) => option.tasks.any(
      (task) => task.start < 0 || task.start >= minutesPerDay,
    ),
  )) {
    return unchanged();
  }
  final before = {for (final task in original) task.id: task};
  if (options.any(
    (option) =>
        option.tasks.length != before.length ||
        option.tasks.any((task) => !before.containsKey(task.id)),
  )) {
    return unchanged();
  }
  const planner = Planner();
  List<int> cost(ReplanOption option) =>
      planner._replanCost(before, option.tasks);
  bool same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  final winnerCost = cost(options.first);
  final tier = <int>[
    for (var i = 0; i < options.length; i++)
      if (same(cost(options[i]), winnerCost)) i,
  ];
  if (tier.length < 2) return unchanged();

  final gaps = <ReplanOption, int?>{};
  final aligned = <ReplanOption, Map<EnergyKind, int>>{};
  final alignedTotal = <ReplanOption, int>{};
  for (final index in tier) {
    final option = options[index];
    gaps[option] = habitRestGap(option.tasks, profile);
    final counts = <EnergyKind, int>{};
    var total = 0;
    // Keep the user's waking hours as a hard boundary: a candidate outside
    // them gains no habit credit at all.
    if (gaps[option] != null) {
      for (final task in option.tasks) {
        if (task.timing != Timing.flexible) continue;
        final kind = task.energy.kind;
        if (HabitSlot.of(task.start) == preference.slotFor(kind)) {
          counts[kind] = (counts[kind] ?? 0) + 1;
          total++;
        }
      }
    }
    aligned[option] = counts;
    alignedTotal[option] = total;
  }
  final winner = options[tier.first];
  final useSpace = preference.preferSpace && gaps[winner] != null;
  int spaceOf(ReplanOption option) => useSpace ? (gaps[option] ?? -1) : 0;

  final ordered = [...tier]
    ..sort((a, b) {
      final oa = options[a];
      final ob = options[b];
      if (useSpace) {
        final gap = spaceOf(ob).compareTo(spaceOf(oa));
        if (gap != 0) return gap;
      }
      final slot = alignedTotal[ob]!.compareTo(alignedTotal[oa]!);
      if (slot != 0) return slot;
      return a.compareTo(b);
    });
  // Exchange only two directions of the very same move after the
  // established ranking. Unrelated alternatives keep their positions.
  var usedDirection = false;
  if (preference.direction != null) {
    final first = options[ordered.first];
    for (int i = 1; i < ordered.length; i++) {
      final other = options[ordered[i]];
      if (gaps[first] == null ||
          gaps[other] == null ||
          spaceOf(first) != spaceOf(other) ||
          alignedTotal[first] != alignedTotal[other]) {
        continue;
      }
      if (comparableChoice(original, [first, other], other) ==
          preference.direction) {
        final index = ordered.first;
        ordered[0] = ordered[i];
        ordered[i] = index;
        usedDirection = true;
        break;
      }
    }
  }
  final result = List<ReplanOption>.of(options);
  for (var i = 0; i < tier.length; i++) {
    result[tier[i]] = options[ordered[i]];
  }
  if (identical(result.first, options.first)) {
    return HabitRanking(result, null);
  }
  final oldWinner = options.first;
  final newWinner = result.first;
  String? reason;
  if (useSpace && spaceOf(newWinner) > spaceOf(oldWinner)) {
    reason = '最近几次你觉得安排有些紧，这次多留了些休息时间。';
  } else if (alignedTotal[newWinner]! > alignedTotal[oldWinner]!) {
    final changes = <String>[];
    final explicit = <String>[];
    for (final kind in EnergyKind.values) {
      final gain =
          (aligned[newWinner]![kind] ?? 0) - (aligned[oldWinner]![kind] ?? 0);
      if (gain > 0) {
        final slot = preference.slotFor(kind)!;
        if (preference.manual.containsKey(kind)) {
          explicit.add('${kind.label}类优先安排在${slot.label}');
        } else {
          changes.add('${kind.label}类安排改到了${slot.label}');
        }
      }
    }
    if (explicit.isNotEmpty) {
      reason = '根据你设置的偏好，${explicit.join('、')}。';
    } else if (changes.isNotEmpty) {
      reason = changes.length == 1
          ? '最近几次你把${changes.single}，这次优先选了更符合的时段。'
          : '最近几次你把${changes.join('、')}，这次优先选了更符合的时段。';
    }
  }
  if (reason == null && usedDirection) {
    reason = '同等调整成本下，你过去更常选择${preference.direction!.label}，已优先展示这一方案。';
  }
  return HabitRanking(result, reason);
}
