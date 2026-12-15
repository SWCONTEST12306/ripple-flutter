import 'dart:convert';

import 'package:flutter/services.dart';

import 'notification_analysis.dart';

class AndroidNotice {
  AndroidNotice.fromMap(Map<Object?, Object?> map)
    : key = map['key'] as String,
      packageName = map['packageName'] as String? ?? '',
      source = map['source'] as String,
      title = map['title'] as String,
      text = map['text'] as String,
      postedAt = map['postedAt'] as int,
      utcOffsetMinutes = map['utcOffsetMinutes'] as int,
      local = map['local'] == true,
      rawAnalysis = map['analysis'] as String?,
      automatic = map['automatic'] == true,
      sensitive = map['sensitive'] == true,
      retrying = map['retrying'] == true,
      error = map['error'] as String? ?? '',
      analysis = _parseAnalysis(map['analysis'] as String?);

  final String key;
  final String packageName;
  final String source;
  final String title;
  final String text;
  final int postedAt;
  final int utcOffsetMinutes;
  final bool local;
  final String? rawAnalysis;
  final bool automatic;
  final bool sensitive;
  final bool retrying;
  final String error;
  final NotificationAnalysis? analysis;

  String get displayTitle => title.isEmpty ? text : title;

  DateTime get localPostedAt => DateTime.fromMillisecondsSinceEpoch(
    postedAt + utcOffsetMinutes * Duration.millisecondsPerMinute,
    isUtc: true,
  );

  static NotificationAnalysis? _parseAnalysis(String? data) {
    if (data == null || data.isEmpty) return null;
    try {
      return NotificationAnalysis.fromJson(
        jsonDecode(data) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }
}

class NotificationInbox {
  const NotificationInbox(this.authorized, this.entries);

  final bool authorized;
  final List<AndroidNotice> entries;

  static const _methods = MethodChannel('ripple/notifications');
  static const _updates = EventChannel('ripple/notifications/changes');

  static final changes = _updates.receiveBroadcastStream();

  static Future<NotificationInbox> read() async {
    final data = await _methods.invokeMapMethod<Object?, Object?>('inbox');
    return NotificationInbox(data!['authorized'] as bool, [
      for (final entry in data['entries'] as List)
        AndroidNotice.fromMap(entry as Map<Object?, Object?>),
    ]);
  }

  static Future<String> saveEvent({
    AndroidNotice? notice,
    ExtractedEvent? previous,
    required List<Map<String, dynamic>> events,
    required String text,
    bool shared = false,
  }) async {
    final existing = notice?.analysis?.events ?? const <ExtractedEvent>[];
    final updated = [
      for (final item in existing)
        identical(item, previous) ? events.single : item.fields,
      if (previous == null) ...events,
    ];
    final key = await _methods.invokeMethod<String>('saveEvent', {
      'key': notice?.key,
      'postedAt': notice?.postedAt,
      'previous': notice?.rawAnalysis,
      'local': notice?.local,
      'shared': shared,
      'text': text,
      'analysis': jsonEncode({
        'summary': updated.map((e) => e['title']).join('、'),
        'events': updated,
      }),
    });
    return key!;
  }

  static Future<void> openSettings() => _methods.invokeMethod('openSettings');
}
