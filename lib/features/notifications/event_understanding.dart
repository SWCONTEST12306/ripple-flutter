import 'dart:convert';

import 'package:flutter/services.dart';

import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import 'event_text.dart';
import 'notification_analysis.dart';
import 'notification_event.dart';
import 'notification_model.dart';

/// One request's allowlist. Persisted IDs are never included in the prompt.
class EventUnderstanding {
  EventUnderstanding(this.day, List<ItineraryTask> selected)
    : tasks = {for (final (i, task) in selected.indexed) 's${i + 1}': task};

  static const _channel = MethodChannel('ripple/event-analysis');
  static const maxTasks = 12;
  final DateTime day;
  final Map<String, ItineraryTask> tasks;

  static DateTime contextDay(
    String text,
    DateTime received,
    DateTime? selected,
  ) {
    for (final fields in EventText.suggestAll(text, received)) {
      final date = eventDate(
        (fields['original_date'] ?? fields['date']) as String?,
      );
      if (date != null) return date;
    }
    return planDay(selected ?? received);
  }

  Future<List<ExtractedEvent>> analyze(
    NotificationModel model,
    String text,
    DateTime received,
  ) async {
    final response = await _channel
        .invokeMethod<String>('analyze', {
          'url': model.baseUrl.toString(),
          'model': model.model,
          'text': text,
          'received': received.millisecondsSinceEpoch,
          'offset': received.timeZoneOffset.inMinutes,
          'schedule': jsonEncode([
            for (final item in tasks.entries)
              {
                'ref': item.key,
                'date': planDayKey(day),
                'time': clockTime(item.value.start),
                'title': item.value.title,
                if (item.value.location.isNotEmpty)
                  'location': item.value.location,
                if (item.value.people.isNotEmpty) 'people': item.value.people,
              },
          ]),
        })
        .timeout(const Duration(seconds: 55));
    return decode(response!, text);
  }

  List<ExtractedEvent> decode(String response, String text) {
    final raw = jsonDecode(response)['events'] as List;
    if (raw.length > 8) throw const FormatException();
    return [for (final item in raw) _event(item as Map<String, dynamic>, text)];
  }

  ExtractedEvent _event(Map<String, dynamic> raw, String text) {
    final event = ExtractedEvent.fromJson(raw);
    if (event.title.trim().isEmpty ||
        event.evidence.trim().isEmpty ||
        !text.contains(event.evidence)) {
      throw const FormatException();
    }
    for (final value in [event.date, event.originalDate].nonNulls) {
      if (eventDate(value) == null) throw const FormatException();
    }
    for (final value in [event.time, event.originalTime].nonNulls) {
      if (eventMinutes(value) == null) throw const FormatException();
    }
    String? note(String key, {bool verbatim = false}) {
      final value = (raw[key] as String?)?.trim();
      if (value == null || value.isEmpty) return null;
      if (value.length > 160 || (verbatim && !text.contains(value))) {
        throw const FormatException();
      }
      return value;
    }

    final condition = note('condition', verbatim: true);
    final range = note('time_range', verbatim: true);
    final delay = event.delayMinutes;
    if ((delay != null && (delay < 1 || delay > 10080)) ||
        (event.durationMinutes ?? 0) >= minutesPerDay) {
      throw const FormatException();
    }
    final ids = <String>{};
    for (final token in raw['candidate_refs'] as List? ?? const []) {
      final task = tasks[token];
      if (task == null ||
          event.kind == EventKind.newEvent ||
          (event.originalDate != null &&
              event.originalDate != planDayKey(day))) {
        throw const FormatException();
      }
      ids.add(task.id);
    }
    final relative = delay != null && event.kind == EventKind.delayed;
    return ExtractedEvent.fromJson({
      'kind': event.kind == EventKind.newEvent ? 'new' : event.kind.name,
      'title': event.title.trim(),
      'date': event.date,
      'time': range != null || relative ? null : event.time,
      'original_date':
          event.originalDate ?? (ids.isEmpty ? null : planDayKey(day)),
      'original_time': relative && ids.isNotEmpty ? null : event.originalTime,
      'delay_minutes': delay,
      'duration_minutes': event.durationMinutes,
      'location': event.location,
      'original_location': event.originalLocation,
      'people': event.people,
      'priority': event.priority.name,
      'activity': event.activity,
      'reference': event.reference,
      'confidence': event.confidence,
      'evidence': event.evidence,
      'tentative':
          event.tentative ||
          condition != null ||
          range != null ||
          ids.length > 1,
      'ai_review': true,
      'ai_reason': note('reason'),
      'condition': condition,
      'time_range': range,
      if (ids.isNotEmpty) 'ai_candidates': ids.toList(),
    });
  }
}
