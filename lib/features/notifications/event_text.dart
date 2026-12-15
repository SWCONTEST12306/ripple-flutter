import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import 'notification_analysis.dart';
import 'notification_event.dart';

/// Local suggestions, relative to the original receipt day.
class EventText {
  static final _change = RegExp(r'提前到|提前至|推迟到|推迟至|延期至|改到|改为|改至|调整到|调整至|变更为');
  static final _delay = RegExp(
    r'(?:晚到|迟到|延误|延后|推迟)\s*(?:(\d{1,4})\s*分钟|半(?:个)?小时|一小时|一个小时)',
  );
  static final _date = RegExp(
    r'\d{4}-\d{2}-\d{2}|今天|今日|明天|明日|后天|今晚|明晚|明早|'
    r'(下下|下|本|这)?(?:周|星期|礼拜)([一二三四五六日天])',
  );
  static final _period = RegExp(r'凌晨|上午|早上|中午|下午|晚上|今晚|明晚|明早');
  static final _time = RegExp(
    r'(?<!\d)(?<!\d[:：])(?:时间\s*[:：]\s*)?(凌晨|上午|早上|中午|下午|晚上|今晚|明晚|明早)?\s*(\d{1,2}|[零一二两三四五六七八九十]{1,3})(?:[:：](\d{2})(?!\d)|点(?:(半)|(\d{1,2})分?)?)',
  );
  static final _place = RegExp(
    r'(?:地点\s*[：:]?\s*在?|在)\s*([\w\u4e00-\u9fff-]{0,24}?(?:会议室|教室|大厅|楼|馆|室)'
    r'(?:\s*[a-zA-Z0-9][a-zA-Z0-9-]*(?![a-zA-Z0-9:：点]))?|[a-zA-Z]\d{1,5})',
  );
  static final _cancel = RegExp('取消|作废');

  static String? _day(String text, DateTime base) {
    final match = _date.firstMatch(text);
    if (match == null) return null;
    final value = match[0]!;
    if (value.contains('-')) return eventDate(value) == null ? null : value;
    if (match[2] case final weekday?) {
      final target = '一二三四五六日'.indexOf(weekday == '天' ? '日' : weekday) + 1;
      final weeks = switch (match[1]) {
        '下下' => 2,
        '下' => 1,
        null when target < base.weekday => 1,
        _ => 0,
      };
      return planDayKey(
        DateTime(
          base.year,
          base.month,
          base.day + 7 * weeks + target - base.weekday,
        ),
      );
    }
    final offset = value.startsWith('明')
        ? 1
        : value == '后天'
        ? 2
        : 0;
    return planDayKey(DateTime(base.year, base.month, base.day + offset));
  }

  static String? _clock(String text, String? period) {
    final match = _time.firstMatch(text);
    if (match == null) return null;
    final number = match[2]!.replaceAll('两', '二');
    var hour =
        int.tryParse(number) ??
        [
          '零',
          '一',
          '二',
          '三',
          '四',
          '五',
          '六',
          '七',
          '八',
          '九',
          '十',
          '十一',
          '十二',
        ].indexOf(number);
    final minute = match[4] == null
        ? int.parse(match[3] ?? match[5] ?? '0')
        : 30;
    if (hour < 0 || hour >= 24 || minute >= 60) return null;
    final part = match[1] ?? (number.startsWith('0') ? null : period);
    if (const ['下午', '晚上', '今晚', '明晚', '中午'].contains(part) &&
        hour < 12 &&
        hour > 0) {
      hour += 12;
    }
    if (part == '凌晨' && hour == 12) hour = 0;
    return clockTime(hour * 60 + minute);
  }

  static final _boundary = RegExp(
    r'(?:[，,、；;。！？!?\n\r]+\s*(?:然后|接着|随后)?(?:再)?|然后再?|接着|随后|'
    r'(?:再|以及|和|[ \t]+)(?=(?:\d|[一二三四五六七八九十两]|上午|下午|晚上|明天|后天)))',
  );
  static final _strong = RegExp(r'[；;。！？!?\n\r]|然后|接着|随后');
  static final _continuation = RegExp(
    r'^(?:(?:时间|地点|原时间|新时间)\s*[：:在]|备注|记得|别忘|请带|'
    r'(?:取消|作废|晚到|迟到|延误)(?:了|\d+分钟)?$)',
  );

  static bool _onlyWhen(String text) => text
      .replaceAll(_date, '')
      .replaceAll(_time, '')
      .replaceAll(_period, '')
      .replaceAll(RegExp(r'[\s：:，,]'), '')
      .isEmpty;

  static bool _hasAction(String text) =>
      _time.hasMatch(text) ||
      _cancel.hasMatch(text) ||
      _delay.hasMatch(text) ||
      _change.hasMatch(text);

  // Keep field labels and continuations like “会议，改到四点” together.
  static Iterable<String> _clauses(String text) sync* {
    final breaks = _boundary.allMatches(text).toList();
    var start = 0;
    for (final (i, separator) in breaks.indexed) {
      final left = text.substring(start, separator.start).trim();
      final end = i + 1 < breaks.length ? breaks[i + 1].start : text.length;
      final right = text.substring(separator.end, end).trim();
      if (left.isEmpty || right.isEmpty) continue;
      if (_continuation.hasMatch(right) ||
          _change.matchAsPrefix(right) != null ||
          _onlyWhen(left) ||
          _onlyWhen(right)) {
        continue;
      }
      if (!_strong.hasMatch(separator[0]!) &&
          (!_hasAction(left) || !_hasAction(right))) {
        continue;
      }
      yield left;
      start = separator.end;
    }
    final rest = text.substring(start).trim();
    if (rest.isNotEmpty) yield rest;
  }

  static List<Map<String, dynamic>> suggestAll(String text, DateTime base) {
    final events = <Map<String, dynamic>>[];
    String? day, period;
    for (final clause in _clauses(text)) {
      final fields = _parse(clause, base, day, period);
      events.add(fields);
      // A reschedule's destination is local to that event.
      final before = clause.split(_change).first;
      if (_date.hasMatch(before)) {
        day = _day(before, base);
        period = null;
      }
      period =
          _period.firstMatch(before)?[0] ?? _numericPeriod(before) ?? period;
    }
    return events;
  }

  static Map<String, dynamic> suggest(String text, DateTime base) =>
      _parse(text, base, null, null);

  // A 24-hour time can also supply the omitted period in “14:00开会，四点取件”.
  static String? _numericPeriod(String text) {
    final hour = int.tryParse(_time.firstMatch(text)?[2] ?? '');
    if (hour == null || hour > 23) return null;
    if (hour >= 13) return '下午';
    return RegExp(r'0\d[:：]').hasMatch(text) ? '上午' : null;
  }

  static Map<String, dynamic> _parse(
    String text,
    DateTime base,
    String? inheritedDay,
    String? inheritedPeriod,
  ) {
    final change = _change.firstMatch(text);
    final delay = _delay.firstMatch(text);
    final kind = _cancel.hasMatch(text)
        ? EventKind.cancelled
        : change != null
        ? EventKind.changed
        : delay != null || RegExp('迟到|延误|晚到').hasMatch(text)
        ? EventKind.delayed
        : EventKind.newEvent;
    final before = change == null ? text : text.substring(0, change.start);
    final after = change == null ? '' : text.substring(change.end);
    final original = kind != EventKind.newEvent;
    final hasDay = _date.hasMatch(before);
    final day = hasDay ? _day(before, base) : inheritedDay;
    final period =
        _period.firstMatch(before)?[0] ?? (hasDay ? null : inheritedPeriod);
    final newDay = _date.hasMatch(after) ? _day(after, base) : day;
    final time = _clock(before, period);
    final place = _place.firstMatch(before)?[1];
    final person = RegExp(
      r'^(?!我|今天|明天|后天|上午|下午|晚上|可能|大概)([\u4e00-\u9fff]{2,4}?)(?:今天|明天|后天)?(?:上午|下午|晚上)?(?:可能|大概)?(?:要|会)?(?:迟到|晚到)',
    ).firstMatch(before)?[1];
    final title = before
        .split(RegExp(r'[，,；;。！!\n\r]+\s*(?:备注|记得|别忘|请带)'))
        .first
        .replaceAll(_place, '')
        .replaceAll(_time, '')
        .replaceAll(_date, '')
        .replaceAll(_cancel, '')
        .replaceAll(_delay, '')
        .replaceAll(
          RegExp(r'原定|紧急|重要|可选|上午|下午|晚上|凌晨|早上|中午|召开|举行|参加|[，。！：,!?？；;、\s]'),
          '',
        )
        .replaceAll(RegExp(r'^[的在]+|的$'), '');
    return {
      'title': person != null
          ? '$person晚到'
          : kind == EventKind.delayed &&
                (title.isEmpty || title.startsWith('我'))
          ? '晚到'
          : title,
      if (person != null) 'people': [person],
      'kind': kind == EventKind.newEvent ? 'new' : kind.name,
      'priority': RegExp('紧急|重要|必须').hasMatch(text)
          ? 'high'
          : RegExp('可选|不着急').hasMatch(text)
          ? 'low'
          : 'normal',
      'validity':
          uncertainEventWording.hasMatch(text) ||
              (!original && text.isNotEmpty && time == null)
          ? 'pending'
          : 'valid',
      if (original) ...{
        'original_date': day,
        'original_time': time,
        'original_location': place,
        if (kind == EventKind.delayed)
          'delay_minutes': delay == null
              ? null
              : int.tryParse(delay[1] ?? '') ??
                    (delay[0]!.contains('半') ? 30 : 60),
        if (change != null && kind == EventKind.changed) ...{
          'date': newDay,
          'time': _clock(
            after,
            _period.firstMatch(after)?[0] ??
                (newDay == day ? _numericPeriod(before) ?? period : null),
          ),
          'location':
              _place.firstMatch(after)?[1] ?? _place.firstMatch('在$after')?[1],
        },
      } else ...{
        'date': day,
        'time': time,
        'location': place,
      },
      'evidence': text,
    };
  }
}
