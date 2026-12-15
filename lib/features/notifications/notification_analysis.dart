import '../itinerary/itinerary.dart';

enum EventValidity {
  pending('待确认'),
  valid('有效'),
  invalid('已失效');

  const EventValidity(this.label);
  final String label;
}

class NotificationAnalysis {
  NotificationAnalysis.fromJson(Map<String, dynamic> json)
    : summary = json['summary'] as String,
      events = [
        for (final event in json['events'] as List)
          ExtractedEvent.fromJson(event as Map<String, dynamic>),
      ];

  final String summary;
  final List<ExtractedEvent> events;
}

enum EventKind {
  newEvent('新增安排'),
  changed('行程变更'),
  delayed('迟到或延误'),
  cancelled('行程取消');

  const EventKind(this.label);
  final String label;
}

final uncertainEventWording = RegExp(r'可能|大概|不确定|待定|也许');

class ExtractedEvent {
  ExtractedEvent.fromJson(Map<String, dynamic> json)
    : fields = Map.unmodifiable(json),
      kind = json['kind'] == 'new'
          ? EventKind.newEvent
          : EventKind.values.byName(json['kind'] as String),
      title = json['title'] as String,
      date = json['date'] as String?,
      time = json['time'] as String?,
      originalDate = json['original_date'] as String?,
      originalTime = json['original_time'] as String?,
      delayMinutes = json['delay_minutes'] as int?,
      durationMinutes = json['duration_minutes'] as int?,
      location = json['location'] as String?,
      originalLocation = json['original_location'] as String?,
      people =
          (json['people'] as List?)?.whereType<String>().toList() ?? const [],
      activity = json['activity'] as String?,
      tentative = json['tentative'] == true,
      reference = json['reference'] as String?,
      evidence = json['evidence'] as String;

  // Preserve untouched fields and evidence when editing one event in a batch.
  final Map<String, dynamic> fields;
  bool get aiReview => fields['ai_review'] == true;
  List<String> get candidateIds =>
      (fields['ai_candidates'] as List?)?.whereType<String>().toList() ??
      const [];
  String get reviewNote => [
    'AI 建议，请核对',
    if (fields['ai_reason'] case final String reason) reason,
    if (fields['condition'] case final String condition) '条件 · $condition',
    if (fields['time_range'] case final String range) '时间范围 · $range',
    if (candidateIds.isNotEmpty)
      'AI 提供了 ${candidateIds.length} 项候选行程，关联以你的选择为准。',
  ].join('\n');
  String? get stableId => fields['stable_id'] as String?;
  String? get taskDay => fields['task_day'] as String?;
  int get revision => fields['revision'] as int? ?? 0;
  TaskPriority get priority => TaskPriority.values.firstWhere(
    (p) => p.name == fields['priority'],
    orElse: () => TaskPriority.normal,
  );
  double? get confidence {
    final value = fields['confidence'];
    return value is num && value >= 0 && value <= 1 ? value.toDouble() : null;
  }

  EventValidity get validity {
    final explicit = fields['validity'];
    if (explicit == 'invalid') return EventValidity.invalid;
    if (explicit == 'valid') return EventValidity.valid;
    if (explicit == 'pending' ||
        tentative ||
        uncertainEventWording.hasMatch(evidence) ||
        (confidence ?? 1) < 0.7 ||
        (kind == EventKind.newEvent && time == null)) {
      return EventValidity.pending;
    }
    return EventValidity.valid;
  }

  final EventKind kind;
  final String title;
  final String? date;
  final String? time;
  final String? originalDate;
  final String? originalTime;
  final int? delayMinutes;
  final int? durationMinutes;
  final String? location;
  final String? originalLocation;
  final List<String> people;
  final String? activity;
  final bool tentative;
  final String? reference;
  final String evidence;
}
