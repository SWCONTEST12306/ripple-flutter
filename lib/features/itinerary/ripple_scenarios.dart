part of 'itinerary.dart';

/// A user assumption, independent of any confidence in parsing a message.
class DelaySource {
  const DelaySource(this.minutes, {this.percent = 100});
  final int minutes, percent;
}

typedef DelayRisk = ({double probability, double expectedMinutes});
typedef ContextRisk = ({
  ItineraryTask from,
  ItineraryTask to,
  List<String> people,
  bool samePlace,
  double score,
});

typedef _ContextEdge = ({
  ItineraryTask to,
  List<String> people,
  bool samePlace,
  int gap,
  double weight,
});

class RippleScenarios {
  const RippleScenarios._(
    this.allActive,
    this.risks,
    this.context,
    this.collisions,
    this.conflictProbability,
    this.scenarioCount,
  );
  static const maxSources = 5;
  final RippleForecast allActive;
  final Map<String, DelayRisk> risks;
  final List<ContextRisk> context;
  final Map<(String, String), double> collisions;

  /// Probability of at least one new/worsened hard deadline or collision.
  final double conflictProbability;
  final int scenarioCount;

  static RippleScenarios evaluate(
    List<ItineraryTask> tasks,
    Map<String, DelaySource> sources, {
    PlanAnalysis? baseline,
    double peopleWeight = 0.6,
    double placeWeight = 0.4,
  }) {
    if (sources.isEmpty ||
        sources.length > maxSources ||
        sources.values.any(
          (s) => s.percent < 1 || s.percent > 100 || s.minutes < 0,
        ) ||
        ![
          peopleWeight,
          placeWeight,
        ].every((w) => w.isFinite && w >= 0 && w <= 1)) {
      throw ArgumentError('请选择 1 至 5 项延误，概率应为 1% 至 100%，权重应在 0 到 1 之间。');
    }
    final plan = baseline ?? const Planner().analyze(tasks);
    final byId = {for (final task in tasks) task.id: task};
    if (!sources.keys.every(byId.containsKey)) {
      throw const FormatException('变动行程已删除。');
    }
    final starts = <String, int>{};
    final likelihood = <String, double>{}, expected = <String, double>{};
    final context = <(String, String), ContextRisk>{};
    // A pair's shared context and original gap are constant across scenarios.
    final links = <String, List<_ContextEdge>>{};
    List<_ContextEdge> related(RippleStep row) {
      final id = row.task.id;
      final result = <_ContextEdge>[];
      for (final other in tasks) {
        if (other.id == id ||
            plan._ancestors[other.id]!.contains(id) ||
            plan._ancestors[id]!.contains(other.id)) {
          continue;
        }
        final gap =
            plan.earliestStarts[other.id]! - row.before - row.task.duration;
        if (gap < 0) continue;
        final shared = _sharedContext(row.task, other);
        final weight = min(
          1.0,
          (shared.people.isEmpty ? 0.0 : peopleWeight) +
              (shared.samePlace ? placeWeight : 0.0),
        );
        if (weight == 0) continue;
        result.add((
          to: other,
          people: shared.people,
          samePlace: shared.samePlace,
          gap: gap,
          weight: weight,
        ));
      }
      return result;
    }

    final collisions = <(String, String), double>{};
    double conflict = 0;
    int count = 0;
    late RippleForecast allActive;

    void accumulate(double mass) {
      count++;
      if (starts.isEmpty) return;
      final forecast = RippleForecast.simultaneous(
        tasks,
        starts,
        baseline: plan,
      );
      if (starts.length == sources.length) allActive = forecast;
      var hasConflict = forecast.overlaps.isNotEmpty;
      for (final issue in forecast.overlaps) {
        collisions[issue.pair] = (collisions[issue.pair] ?? 0) + mass;
      }
      for (final row in forecast.changes) {
        if (row.delta <= 0) continue;
        final id = row.task.id;
        likelihood[id] = (likelihood[id] ?? 0) + mass;
        expected[id] = (expected[id] ?? 0) + mass * row.delta;
        if ((row.task.timing != Timing.flexible &&
                row.after > row.task.start) ||
            row.after + max<int>(1, row.task.duration) > minutesPerDay) {
          hasConflict = true;
        }
        // Soft links consume the gap to another original commitment.
        // They never enter the temporal DAG, and cannot move a task.
        for (final edge in (links[id] ??= related(row))) {
          final key = (id, edge.to.id);
          final pressure = min(1.0, row.delta / max(1, edge.gap));
          final score =
              (context[key]?.score ?? 0) + mass * edge.weight * pressure;
          context[key] = (
            from: row.task,
            to: edge.to,
            people: edge.people,
            samePlace: edge.samePlace,
            score: score,
          );
        }
      }
      if (hasConflict) conflict += mass;
    }

    final entries = sources.entries.toList();
    void visit(int i, double mass) {
      if (i == entries.length) {
        accumulate(mass);
        return;
      }
      final entry = entries[i], event = entry.value;
      final p = event.percent / 100;
      if (p < 1) visit(i + 1, mass * (1 - p));
      starts[entry.key] = byId[entry.key]!.start + event.minutes;
      visit(i + 1, mass * p);
      starts.remove(entry.key);
    }

    visit(0, 1);
    final ranked = context.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    return RippleScenarios._(
      allActive,
      Map.unmodifiable({
        for (final row in allActive.changes)
          row.task.id: (
            probability: min<double>(1, likelihood[row.task.id] ?? 0),
            expectedMinutes: expected[row.task.id] ?? 0.0,
          ),
      }),
      List.unmodifiable(ranked),
      Map.unmodifiable(collisions),
      min(1.0, conflict),
      count,
    );
  }
}

({List<String> people, bool samePlace}) _sharedContext(
  ItineraryTask a,
  ItineraryTask b,
) {
  String normalize(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
  final names = b.people.map(normalize).toSet();
  final people = a.people
      .where(
        (name) => name.trim().isNotEmpty && names.contains(normalize(name)),
      )
      .toSet();
  return (
    people: List<String>.unmodifiable(people),
    samePlace:
        a.location.trim().isNotEmpty &&
        normalize(a.location) == normalize(b.location),
  );
}
