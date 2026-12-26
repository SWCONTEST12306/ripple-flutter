part of 'itinerary.dart';

enum MoveChoice {
  earlier('提前'),
  later('推迟');

  const MoveChoice(this.label);
  final String label;
}

typedef PlaceKey = ({bool person, String name});
typedef PlaceDiscovery = ({
  String person,
  String location,
  int days,
  int total,
});

class PersonalMemory {
  const PersonalMemory({
    this.places = const {},
    this.learning = false,
    this.choices = const {},
  });
  final Map<PlaceKey, String> places;
  final bool learning;
  final Map<DateTime, MoveChoice> choices;
  bool get isEmpty => places.isEmpty && choices.isEmpty && !learning;

  PersonalMemory change({
    Map<PlaceKey, String>? places,
    bool? learning,
    Map<DateTime, MoveChoice>? choices,
  }) => PersonalMemory(
    places: places == null ? this.places : Map.unmodifiable(places),
    learning: learning ?? this.learning,
    choices: choices == null ? this.choices : Map.unmodifiable(choices),
  );

  PersonalMemory setPlace(PlaceKey key, String? value) {
    final next = {...places}..remove(key);
    if (value != null) next[key] = value;
    return change(places: next);
  }

  Map<DateTime, MoveChoice> recent(DateTime now) {
    final end = DateTime(now.year, now.month, now.day);
    final start = DateTime(
      now.year,
      now.month,
      now.day - HabitMemory.window + 1,
    );
    return {...choices}
      ..removeWhere((d, _) => d.isBefore(start) || d.isAfter(end));
  }

  PersonalMemory record(DateTime now, MoveChoice value) {
    if (!learning) return this;
    return change(
      choices: recent(now)..[DateTime(now.year, now.month, now.day)] = value,
    );
  }

  MoveChoice? preference(DateTime now) {
    final samples = recent(now).values;
    if (!learning || samples.length < HabitMemory.minimumDays) return null;
    return MoveChoice.values
        .where(
          (v) => samples.where((s) => s == v).length * 3 >= samples.length * 2,
        )
        .firstOrNull;
  }

  Map<String, dynamic> toJson() => {
    'learning': learning,
    'choices': choices.map((d, v) => MapEntry(HabitMemory.dayKey(d), v.name)),
    'places': [
      for (final e in places.entries)
        {'person': e.key.person, 'name': e.key.name, 'location': e.value},
    ],
  };

  factory PersonalMemory.read(Object? raw) {
    if (raw is! Map) return const PersonalMemory();
    final places = <PlaceKey, String>{};
    final choices = <DateTime, MoveChoice>{};
    if (raw['places'] case final List rows) {
      for (final row in rows) {
        if (row case {
          'person': final bool person,
          'name': final String name,
          'location': final String location,
        }) {
          if (validPlace(name, location)) {
            places[(person: person, name: name)] = location;
          }
        }
      }
    }
    if (raw['choices'] case final Map data) {
      for (final e in data.entries) {
        if (e.key is! String) continue;
        final day = DateTime.tryParse(e.key as String);
        final value = MoveChoice.values.asNameMap()[e.value];
        if (day != null && HabitMemory.dayKey(day) == e.key && value != null) {
          choices[day] = value;
        }
      }
    }
    return const PersonalMemory().change(
      places: places,
      learning: raw['learning'] == true,
      choices: choices,
    );
  }

  static bool validPlace(String name, String location) =>
      name.trim().isNotEmpty &&
      name.length <= 40 &&
      location.trim().isNotEmpty &&
      location.length <= 64 &&
      !RegExp(r'[,，、;；。\n]').hasMatch(name + location);

  // One unambiguous vote per person per day. Don't infer a personal
  // meeting place from a group event or a date with several locations.
  static List<PlaceDiscovery> discover(Iterable<List<ItineraryTask>> dates) {
    final votes = <String, Map<String, int>>{};
    for (final tasks in dates) {
      final today = <String, Set<String>>{};
      for (final task in tasks) {
        if (task.people.length != 1 || task.id.startsWith('demo-')) continue;
        final name = task.people.single.trim(), place = task.location.trim();
        if (validPlace(name, place)) (today[name] ??= {}).add(place);
      }
      for (final e in today.entries) {
        if (e.value.length != 1) continue;
        final counts = votes[e.key] ??= {};
        counts.update(e.value.single, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final results = <PlaceDiscovery>[];
    for (final e in votes.entries) {
      final total = e.value.values.fold(0, (a, b) => a + b);
      for (final location in e.value.entries) {
        if (location.value >= HabitMemory.minimumDays &&
            location.value * 2 > total) {
          results.add((
            person: e.key,
            location: location.key,
            days: location.value,
            total: total,
          ));
        }
      }
    }
    return results..sort((a, b) => b.days.compareTo(a.days));
  }
}

// Constrained local grammar. Confirm the structured result before writing.
// The original sentence is never persisted.
sealed class MemoryDraft {
  const MemoryDraft();
  String get summary;
  String? previous(HabitMemory memory);
  HabitMemory apply(HabitMemory memory);

  static MemoryDraft? parse(String text) {
    final line = text
        .trim()
        .replaceFirst(RegExp(r'^(?:请)?(?:帮我)?记住[，,：:\s]*'), '')
        .replaceFirst(RegExp(r'[。！!]+$'), '')
        .trim();
    if (line.isEmpty ||
        line.length > 120 ||
        RegExp(r'不要|不喜欢|不想|别把|不在|暂时|这周|本周|今天|明天|下周|这次|本月|近期|[？?；;\n]')
            .hasMatch(line)) {
      return null;
    }
    final meet = RegExp(
      r'^(?:我)?(?:和|跟)(.{1,40}?)(?:见面|碰面|开会|讨论项目)(?:通常|一般|常常|默认|都)?在(.+)$',
    ).firstMatch(line);
    final meetAt = RegExp(
      r'^(?:我)?(?:和|跟)(.{1,40}?)(?:通常|一般|常常|默认|都)?在(.+?)(?:见面|碰面|开会|讨论项目)$',
    ).firstMatch(line);
    final alias = RegExp(
      r'^(?:以后)?(?:我说的?|地点)?(.{1,40}?)[，,]?(?:默认就是|默认是|就是|指的是|指|是|=)(.+)$',
    ).firstMatch(line);
    final match = meet ?? meetAt ?? alias;
    if (match != null) {
      final name = match[1]!.trim(), place = match[2]!.trim();
      if (!PersonalMemory.validPlace(name, place) ||
          name == place ||
          (identical(match, alias) &&
              RegExp(r'^(?:我|和|跟|不)|不是|不$').hasMatch(name))) {
        return null;
      }
      return PlaceDraft((
        person: meet != null || meetAt != null,
        name: name,
      ), place);
    }
    final subject = line.replaceFirst(
      RegExp(r'^(?:我)?(?:喜欢|偏好|习惯|希望|优先|把)?(?:在)?'),
      '',
    );
    const kinds = {
      '编程': EnergyKind.mental,
      '写代码': EnergyKind.mental,
      '学习': EnergyKind.mental,
      '写作': EnergyKind.mental,
      '运动': EnergyKind.physical,
      '跑步': EnergyKind.physical,
      '聚会': EnergyKind.social,
      '开会': EnergyKind.social,
      '休息': EnergyKind.rest,
    };
    final labels = {
      ...kinds,
      for (final k in EnergyKind.values) '${k.label}类': k,
      for (final k in EnergyKind.values) '${k.label}类任务': k,
    };
    final times = {
      for (final slot in HabitSlot.values) slot.label: slot,
      '早上': HabitSlot.early,
      '晚间': HabitSlot.evening,
    };
    for (final e in times.entries) {
      String? activity;
      if (subject.startsWith(e.key)) {
        activity = subject
            .substring(e.key.length)
            .replaceFirst(RegExp(r'^安排'), '');
      } else if (subject.endsWith(e.key)) {
        activity = subject
            .substring(0, subject.length - e.key.length)
            .replaceFirst(RegExp(r'(?:优先|尽量)?(?:安排在|放在|在)?$'), '');
      }
      final kind = labels[activity];
      if (kind != null) return SlotDraft(kind, e.value);
    }
    return null;
  }
}

class PlaceDraft extends MemoryDraft {
  const PlaceDraft(this.key, this.location);
  final PlaceKey key;
  final String location;
  @override
  String get summary => key.person
      ? '和${key.name}见面时，建议地点为$location'
      : '地点「${key.name}」指$location';
  @override
  String? previous(HabitMemory memory) => memory.personal.places[key];
  @override
  HabitMemory apply(HabitMemory memory) =>
      memory.copyWith(personal: memory.personal.setPlace(key, location));
}

class SlotDraft extends MemoryDraft {
  const SlotDraft(this.kind, this.slot);
  final EnergyKind kind;
  final HabitSlot slot;
  @override
  String get summary => '所有${kind.label}类活动优先安排在${slot.label}';
  @override
  String? previous(HabitMemory memory) => memory.manual[kind]?.label;
  @override
  HabitMemory apply(HabitMemory memory) => memory.setSlot(kind, slot);
}

// Only compare pure time changes to the same flexible task. A change of
// venue, duration, dependencies or a second moved task confounds the vote.
({String id, MoveChoice direction})? _singleMove(
  Map<String, ItineraryTask> before,
  ReplanOption option,
) {
  if (option.tasks.length != before.length) return null;
  ({String id, MoveChoice direction})? move;
  for (final t in option.tasks) {
    final old = before[t.id];
    if (old == null ||
        t.start < 0 ||
        t.start >= minutesPerDay ||
        t.end > minutesPerDay ||
        t.duration != old.duration ||
        t.location != old.location ||
        t.transfer != old.transfer ||
        t.timing != old.timing ||
        t.after.length != old.after.length ||
        !t.after.every(old.after.contains)) {
      return null;
    }
    if (old.start == t.start) continue;
    if (move != null || t.timing != Timing.flexible) return null;
    move = (
      id: t.id,
      direction: t.start < old.start ? MoveChoice.earlier : MoveChoice.later,
    );
  }
  return move;
}

MoveChoice? comparableChoice(
  List<ItineraryTask> original,
  List<ReplanOption> options,
  ReplanOption selected,
) {
  if (!options.contains(selected)) return null;
  final before = {for (final t in original) t.id: t};
  final chosen = _singleMove(before, selected);
  if (chosen == null) return null;
  final cost = const Planner()._replanCost(before, selected.tasks);
  for (final other in options) {
    final move = _singleMove(before, other);
    if (move == null ||
        move.id != chosen.id ||
        move.direction == chosen.direction) {
      continue;
    }
    final alt = const Planner()._replanCost(before, other.tasks);
    if (cost.indexed.every((e) => e.$2 == alt[e.$1])) return chosen.direction;
  }
  return null;
}
