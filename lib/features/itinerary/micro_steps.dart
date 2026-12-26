part of 'itinerary.dart';

/// Step numbers start at 1. Only earlier steps can be prerequisites.
class MicroStep {
  MicroStep(
    this.title,
    this.minutes,
    this.energy, {
    Iterable<int> after = const [],
    this.done = false,
    this.start,
    this.spent = 0,
    this.confirmedTime = false,
    this.left,
    this.displaced = false,
  }) : after = List.unmodifiable(after);

  final String title;
  final int minutes;
  final TaskEnergy energy;
  final List<int> after;
  final bool done;
  // Absolute minute relative to the checklist date, including the next day.
  final int? start;
  final int spent;
  // A checkbox can finish a partially logged step without a final time.
  final bool confirmedTime;
  final int? left;
  final bool displaced;
  int get remaining => done ? 0 : left ?? minutes;
  bool get tomorrow => start != null && start! >= minutesPerDay;
  int? get end => start == null ? null : start! + remaining;
  String get timeLabel {
    if (start == null) return '待安排';
    final local = start! % minutesPerDay;
    final finish = local + remaining;
    return '${tomorrow ? '次日 ' : ''}${clockTime(local)}–${finish == minutesPerDay ? '24:00' : clockTime(finish)}';
  }

  MicroStep at(int? minute, {bool displaced = false}) => MicroStep(
    title,
    minutes,
    energy,
    after: after,
    done: done,
    start: done ? null : minute,
    spent: spent,
    confirmedTime: confirmedTime,
    left: left,
    displaced: displaced,
  );

  Map<String, Object> toJson() => {
    'title': title,
    'minutes': minutes,
    'energy': energy.toJson(),
    'after': after,
    'done': done,
    'start': ?start,
    if (spent > 0) 'spent': spent,
    if (confirmedTime) 'confirmedTime': true,
    'left': ?left,
    if (displaced) 'displaced': true,
  };

  static List<MicroStep> fromAI(String raw) {
    final data = jsonDecode(raw);
    if (data is! Map) throw const FormatException();
    return read(data['steps'], generated: true);
  }

  static List<MicroStep> read(Object? data, {bool generated = false}) {
    if (!generated && data == null) return const [];
    if (data is! List || (generated && (data.isEmpty || data.length > 12))) {
      throw const FormatException('拆解结果缺少有效的步骤清单。');
    }
    final steps = <MicroStep>[];
    for (final item in data) {
      if (item is! Map) throw const FormatException();
      final title = item['title'];
      final minutes = item['minutes'];
      final energy = TaskEnergy.tryParse(item['energy']);
      final after = item['after'];
      final done = !generated && item['done'] == true;
      final start = item['start'];
      final spent = item['spent'];
      final left = item['left'];
      final remaining =
          !generated && left is int && left > 0 && left < minutesPerDay
          ? left
          : null;
      if (title is! String ||
          title.trim().isEmpty ||
          (generated && title.length > 80) ||
          minutes is! int ||
          minutes <= 0 ||
          minutes >= minutesPerDay ||
          energy == null ||
          after is! List ||
          after.any(
            (n) =>
                n is! int ||
                n < 1 ||
                n > steps.length ||
                (done && !steps[n - 1].done),
          )) {
        throw const FormatException('请检查微步名称、时长、精力和前置关系。');
      }
      steps.add(
        MicroStep(
          title.trim(),
          minutes,
          energy,
          after: after.cast<int>().toSet(),
          done: done,
          confirmedTime:
              done &&
              item['confirmedTime'] == true &&
              spent is int &&
              spent > 0,
          spent: !generated && spent is int && spent >= 0 ? spent : 0,
          left: remaining,
          displaced: !generated && !done && item['displaced'] == true,
          start:
              !generated &&
                  !done &&
                  start is int &&
                  start >= 0 &&
                  start < 2 * minutesPerDay &&
                  start % minutesPerDay + (remaining ?? minutes) <=
                      minutesPerDay
              ? start
              : null,
        ),
      );
    }
    return steps.consistentTimes;
  }
}

extension MicroSteps on List<MicroStep> {
  bool get hasTimes => any((s) => s.start != null);
  List<MicroStep> get untimed => [
    for (final step in this)
      step.start == null && !step.displaced ? step : step.at(null),
  ];

  // Only keep times whose unfinished prerequisites are still scheduled.
  List<MicroStep> get consistentTimes {
    final result = <MicroStep>[];
    for (final step in this) {
      final blocked =
          step.start != null &&
          step.after.any((n) {
            final previous = result[n - 1];
            return !previous.done &&
                (previous.end == null || previous.end! > step.start!);
          });
      result.add(blocked ? step.at(null, displaced: true) : step);
    }
    return result;
  }

  int get completed => where((s) => s.done).length;
  int get totalMinutes => fold(0, (sum, s) => sum + s.minutes);
  bool get hasActualTime =>
      isNotEmpty &&
      every((s) => s.done && s.confirmedTime && s.spent > 0) &&
      spentMinutes < minutesPerDay;

  int get spentMinutes => fold(0, (sum, s) => sum + s.spent);
  int get remainingMinutes => fold(0, (sum, s) => sum + s.remaining);

  String? lockedReason(int index) {
    final step = this[index];
    if (step.done) {
      for (final child in this) {
        if (child.done && child.after.contains(index + 1)) {
          return '请先取消「${child.title}」的完成状态。';
        }
      }
    } else {
      for (final parent in step.after) {
        if (!this[parent - 1].done) return '请先完成「${this[parent - 1].title}」。';
      }
    }
    return null;
  }

  List<MicroStep> toggle(int index) {
    final step = this[index];
    return progress(
      index,
      spent: step.spent,
      viaCheckbox: true,
      left: step.done ? step.left ?? step.minutes : 0,
    );
  }

  List<MicroStep> progress(
    int index, {
    required int spent,
    required int left,
    bool viaCheckbox = false,
  }) {
    if (spent < 0 || left < 0 || left >= minutesPerDay) {
      throw const FormatException('请检查已投入和剩余时间。');
    }
    final reason = lockedReason(index);
    final s = this[index];
    if (reason != null && !(s.done && left == 0)) throw FormatException(reason);
    final result = [...this]
      ..[index] = MicroStep(
        s.title,
        s.minutes,
        s.energy,
        after: s.after,
        done: left == 0,
        confirmedTime: !viaCheckbox && left == 0 && spent > 0,
        spent: spent,
        left: left == 0 ? s.left : (left == s.minutes ? null : left),
        start: left > 0 && left == s.remaining ? s.start : null,
        displaced:
            left > 0 &&
            (s.displaced || (s.start != null && left != s.remaining)),
      );
    return result.consistentTimes;
  }

  List<MicroStep> without(int index) => [
    for (final (i, s) in indexed)
      if (i != index)
        MicroStep(
          s.title,
          s.minutes,
          s.energy,
          done: s.done,
          start: s.start,
          spent: s.spent,
          confirmedTime: s.confirmedTime,
          left: s.left,
          displaced: s.displaced,
          after: [
            for (final n in s.after)
              if (n != index + 1) n > index + 1 ? n - 1 : n,
          ],
        ),
  ];
}
