part of 'itinerary.dart';

enum EnergyKind {
  mental('脑力'),
  physical('体力'),
  social('社交'),
  routine('日常'),
  rest('恢复');

  const EnergyKind(this.label);
  final String label;
}

enum EnergyLevel {
  low('低', 5, 20),
  medium('中', 11, 45),
  high('高', 19, 70);

  const EnergyLevel(this.label, this.cost, this.target);
  final String label;
  final int cost;
  final int target;
}

enum EnergyAxis {
  mental('脑力'),
  physical('体力'),
  social('社交');

  const EnergyAxis(this.label);
  final String label;
}

class TaskEnergy {
  const TaskEnergy(this.kind, this.load, this.focus, {this.also});
  final EnergyKind kind;
  final EnergyAxis? also;
  EnergyAxis? get primary => switch (kind) {
    EnergyKind.mental => EnergyAxis.mental,
    EnergyKind.physical => EnergyAxis.physical,
    EnergyKind.social => EnergyAxis.social,
    _ => null,
  };
  String get axesLabel => primary == null
      ? (resting ? '恢复' : '综合')
      : [primary!.label, if (also != null) also!.label].join('＋');

  // A secondary dimension explicitly selected by the user is a full
  // requirement. Smaller incidental loads only affect later availability.
  double costFor(EnergyAxis axis) {
    if (resting) return 0;
    if (primary == axis || also == axis) return load.cost.toDouble();
    final factor = switch (kind) {
      EnergyKind.social when axis == EnergyAxis.mental => .6,
      EnergyKind.routine => .5,
      _ => .15,
    };
    return load.cost * factor;
  }

  // For rest, load denotes recovery strength and focus is unused.
  final EnergyLevel load;
  final EnergyLevel focus;
  bool get resting => kind == EnergyKind.rest;
  int get requiredEnergy => resting
      ? 0
      : kind == EnergyKind.physical
      ? max(load.target, focus.target)
      : focus.target;
  String get summary => resting
      ? '恢复 · 效果${load.label}'
      : '${primary == null ? kind.label : axesLabel} · 消耗${load.label} · 专注${focus.label}';

  Map<String, String> toJson() => {
    'kind': kind.name,
    'load': load.name,
    'focus': focus.name,
    if (also != null) 'also': also!.name,
  };

  static TaskEnergy? tryParse(Object? value) {
    if (value is! Map) return null;
    final kind = EnergyKind.values.asNameMap()[value['kind']];
    final load = EnergyLevel.values.asNameMap()[value['load']];
    final focus = EnergyLevel.values.asNameMap()[value['focus']];
    if (kind == null || load == null || focus == null) return null;
    final extra = EnergyAxis.values.asNameMap()[value['also']];
    return TaskEnergy(
      kind,
      load,
      restFocus(kind, focus),
      also:
          kind == EnergyKind.rest ||
              kind == EnergyKind.routine ||
              extra?.name == kind.name
          ? null
          : extra,
    );
  }

  static EnergyLevel restFocus(EnergyKind kind, EnergyLevel focus) =>
      kind == EnergyKind.rest ? EnergyLevel.low : focus;

  static TaskEnergy infer(String title) {
    const l = EnergyLevel.low, m = EnergyLevel.medium, h = EnergyLevel.high;
    if (RegExp('午休|午睡|小睡|睡觉|补觉|休息|冥想|放松|散步').hasMatch(title)) {
      return TaskEnergy(EnergyKind.rest, title.contains('睡') ? h : m, l);
    }
    if (RegExp('运动|体测|体育课|健身|跑步|长跑|游泳|体能训练|爬山|打球|羽毛球|篮球|骑行|足球|徒步')
        .hasMatch(title)) {
      return const TaskEnergy(EnergyKind.physical, h, l);
    }
    if (RegExp('编程|代码|开发|算法|论文|写作|讲稿|答辩稿|考试|复习|备考|刷题|设计|写报告|调试|实验')
        .hasMatch(title)) {
      return const TaskEnergy(EnergyKind.mental, h, h);
    }
    if (RegExp('答辩|面试|演讲|彩排').hasMatch(title)) {
      return const TaskEnergy(EnergyKind.social, h, h, also: EnergyAxis.mental);
    }
    if (RegExp('开会|会议|组会|讨论|聚会|聚餐|沟通|会面|会谈|集合').hasMatch(title)) {
      return const TaskEnergy(EnergyKind.social, m, m);
    }
    if (RegExp('上课|学习|阅读|作业|网课|整理笔记').hasMatch(title)) {
      return const TaskEnergy(EnergyKind.mental, m, m);
    }
    if (RegExp('整理|归档|快递|乘车|通勤|吃饭|午餐|晚餐|购物|取件').hasMatch(title)) {
      return const TaskEnergy(EnergyKind.routine, l, l);
    }
    return const TaskEnergy(EnergyKind.routine, m, m);
  }
}

enum Rhythm {
  early('早晨型'),
  afternoon('午后型'),
  late('夜猫型'),
  balanced('均衡型'),
  custom('自定义');

  const Rhythm(this.label);
  final String label;
}

class EnergyProfile {
  const EnergyProfile({
    this.rhythm = Rhythm.balanced,
    this.wake = 420,
    this.sleep = 1380,
    this.peak = 600,
    this.nap,
  });
  final Rhythm rhythm;
  final int wake, sleep, peak;
  // A habitual 30-minute break only applies where no task is scheduled.
  final int? nap;
  int get span => (sleep - wake) % minutesPerDay;
  bool awake(int t) => (t - wake) % minutesPerDay < span;
  bool napping(int t) => nap != null && (t - nap!) % minutesPerDay < 30;
  String? get error {
    if (span == 0) return '起床和入睡时间需要不同。';
    if (rhythm == Rhythm.custom && !awake(peak)) return '请把专注高峰设在清醒时段。';
    if (nap != null && ((nap! - wake) % minutesPerDay + 30 > span)) {
      return '请在清醒时段内留出 30 分钟午休。';
    }
    return null;
  }

  Map<String, Object?> toJson() => {
    'rhythm': rhythm.name,
    'wake': wake,
    'sleep': sleep,
    'peak': peak,
    'nap': nap,
  };
  factory EnergyProfile.fromJson(Map<String, dynamic> json) {
    int? minute(Object? v) =>
        v is int && v >= 0 && v < minutesPerDay ? v : null;
    final p = EnergyProfile(
      rhythm: Rhythm.values.asNameMap()[json['rhythm']] ?? Rhythm.balanced,
      wake: minute(json['wake']) ?? 420,
      sleep: minute(json['sleep']) ?? 1380,
      peak: minute(json['peak']) ?? 600,
      nap: minute(json['nap']),
    );
    return p.error == null ? p : const EnergyProfile();
  }

  double baseline(int t) {
    if (!awake(t)) return 12;
    final x = (t - wake) % minutesPerDay / span;
    final center = switch (rhythm) {
      Rhythm.early => .16,
      Rhythm.afternoon => .55,
      Rhythm.late => .81,
      Rhythm.custom => (peak - wake) % minutesPerDay / span,
      Rhythm.balanced => .32,
    };
    double hill(double at, double width) => exp(-pow((x - at) / width, 2));
    final base = rhythm == Rhythm.balanced
        ? 76 - 11 * hill(.4, .085)
        : 58 + 33 * hill(center, .21);
    return base - 16 * hill(0, .07) - 23 * hill(1, .08);
  }
}

enum EnergyMood {
  drained('非常疲惫', 10),
  tired('有点累', 30),
  fair('一般', 50),
  good('状态不错', 70),
  full('精力充沛', 90);

  const EnergyMood(this.label, this.score);
  final String label;
  final int score;
  static EnergyMood forScore(int score) => values[min(4, score ~/ 20)];
}

class EnergyForecast {
  EnergyForecast._(this._axes, this._available, this._work);
  final List<List<double>> _work;
  double loadAt(int minute, EnergyAxis? axis) => axis == null
      ? max(_work[0][minute], max(_work[1][minute], _work[2][minute]))
      : _work[axis.index][minute];
  final List<List<int>> _axes;
  final risks = <({ItineraryTask task, int score})>[];
  final List<bool> _available;
  int at(int minute, [EnergyAxis? axis]) => axis == null
      ? min(_axes[0][minute], min(_axes[1][minute], _axes[2][minute]))
      : _axes[axis.index][minute];
  int forTask(int minute, TaskEnergy energy) {
    final primary = at(minute, energy.primary);
    return energy.also == null
        ? primary
        : min(primary, at(minute, energy.also));
  }

  List<int> get samples => List.generate(96, (i) => at(i * 15));

  int? nextFocus(int from, {EnergyAxis? axis = EnergyAxis.mental}) {
    var run = 0;
    for (var i = from; i < minutesPerDay; i++) {
      run = _available[i] && at(i, axis) >= EnergyLevel.high.target
          ? run + 1
          : 0;
      if (run == 30) return i - 29;
    }
    return null;
  }

  factory EnergyForecast(
    EnergyProfile profile,
    List<ItineraryTask> tasks,
    Map<int, EnergyMood> feedback, {
    int assessFrom = 0,
    Iterable<ItineraryTask> reserved = const [],
    Map<EnergyAxis, Map<int, EnergyMood>> specific = const {},
    EnergyMemory memory = const EnergyMemory(),
  }) {
    const axes = EnergyAxis.values;
    final work = [for (final _ in axes) List.filled(minutesPerDay, 0.0)];
    final rest = List.filled(minutesPerDay, 0);
    final transit = List.filled(minutesPerDay, false);
    for (final task in tasks) {
      final e = task.energy;
      if (task.after.isNotEmpty && task.transfer > 0) {
        final end = task.start.clamp(0, minutesPerDay);
        transit.fillRange(max(0, end - task.transfer), end, true);
      }
      final costs = [for (final axis in axes) e.costFor(axis)];
      for (int t = max(0, task.start); t < min(task.end, minutesPerDay); t++) {
        if (e.resting) {
          rest[t] = max(rest[t], e.load.cost * 2);
        } else {
          for (int a = 0; a < axes.length; a++) {
            work[a][t] = max(work[a][t], costs[a]);
          }
        }
      }
    }
    final adjustments = [for (final _ in axes) List.filled(6, 0)];
    for (final rule in memory.applied) {
      adjustments[rule.axis.index][rule.block] = rule.delta;
    }
    final values = [for (final _ in axes) List.filled(minutesPerDay, 0)];
    final free = List.filled(minutesPerDay, false);
    final debts = List.filled(3, 0.0), corrections = List.filled(3, 0.0);
    final streaks = List.filled(3, 0), since = List.filled(3, -180);
    final individual = [
      for (final axis in axes) specific[axis] ?? const <int, EnergyMood>{},
    ];
    for (var t = 0; t < minutesPerDay; t++) {
      final awake = profile.awake(t);
      final nap = !transit[t] && profile.napping(t);
      final baseline = profile.baseline(t);
      final busy = work[0][t] > 0;
      free[t] = awake && !nap && !transit[t] && !busy && rest[t] == 0;
      for (var a = 0; a < axes.length; a++) {
        final raw =
            baseline - debts[a] + (awake ? adjustments[a][t ~/ 240] : 0);
        final report = individual[a][t] ?? feedback[t];
        if (report != null) {
          corrections[a] = report.score - raw;
          since[a] = t;
        }
        final effect = corrections[a] * max(0, 1 - (t - since[a]) / 180);
        values[a][t] = (raw + effect).round().clamp(0, 100);
        final effort = work[a][t];
        if (busy) {
          streaks[a] = effort == EnergyLevel.high.cost ? streaks[a] + 1 : 0;
          debts[a] += effort / 60 * (streaks[a] > 60 ? 1.35 : 1);
        } else {
          streaks[a] = 0;
          if (rest[t] > 0 || nap) {
            debts[a] -= (rest[t] > 0 ? rest[t] : 30) / 60;
          } else {
            debts[a] *= awake ? .996 : .975;
          }
        }
        debts[a] = debts[a].clamp(-12, 100);
      }
    }
    for (final task in reserved) {
      final start = task.start.clamp(0, minutesPerDay);
      final end = (task.start + max<int>(1, task.duration)).clamp(start, minutesPerDay);
      free.fillRange(start, end, false);
    }
    final forecast = EnergyForecast._(values, free, work);
    for (final task in tasks) {
      if (task.duration <= 0 ||
          task.end <= assessFrom ||
          task.start >= minutesPerDay ||
          task.energy.resting) {
        continue;
      }
      var low = 100;
      for (
        var t = max(assessFrom, task.start);
        t < min(minutesPerDay, task.end);
        t++
      ) {
        low = min(low, forecast.forTask(t, task.energy));
      }
      if (low < task.energy.requiredEnergy) {
        forecast.risks.add((task: task, score: low));
      }
    }
    forecast.risks.sort((a, b) => a.task.start.compareTo(b.task.start));
    return forecast;
  }
}
