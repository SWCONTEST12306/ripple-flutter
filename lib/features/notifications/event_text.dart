import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import 'notification_analysis.dart';
import 'notification_event.dart';

/// Conservative suggestions for a single short message. The user reviews all
/// fields before anything is stored. Relative dates use the receipt day.
class EventText {
  static final _change = RegExp(r'提前到|提前至|推迟到|推迟至|延期至|改到|改为|改至|调整到|调整至|变更为');
  static final _delay = RegExp(r'(?:晚到|迟到|延误|延后|推迟)\s*(\d{1,4})\s*分钟');
  static final _date = RegExp(r'\d{4}-\d{2}-\d{2}|今天|今日|明天|明日|后天|今晚|明晚|明早');
  static final _time = RegExp(
    r'(?<!\d)(?<!\d[:：])(?:时间\s*[:：]\s*)?(凌晨|上午|早上|中午|下午|晚上|今晚|明晚|明早)?\s*(\d{1,2}|[零一二两三四五六七八九十]{1,3})(?:[:：](\d{2})(?!\d)|点(?:(半)|(\d{1,2})分?)?)',
  );
  static final _place = RegExp(
    r'(?:地点[：:]?|在)\s*([\w\u4e00-\u9fff-]{1,24}?(?:会议室|教室|大厅|楼|馆|室)|[a-zA-Z]\d{1,5})',
  );
  static final _cancel = RegExp('取消|作废');

  static String? _day(String text, DateTime base) {
    final value = _date.firstMatch(text)?[0];
    if (value == null) return null;
    if (value.contains('-')) return eventDate(value) == null ? null : value;
    final offset = value.startsWith('明')
        ? 1
        : value == '后天'
        ? 2
        : 0;
    return planDayKey(DateTime(base.year, base.month, base.day + offset));
  }

  static String? _clock(String text) {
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
    if (const ['下午', '晚上', '今晚', '明晚', '中午'].contains(match[1]) && hour < 12) {
      hour += 12;
    }
    if (match[1] == '凌晨' && hour == 12) hour = 0;
    return clockTime(hour * 60 + minute);
  }

  static Map<String, dynamic> suggest(String text, DateTime base) {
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
    final day = _day(before, base);
    final place = _place.firstMatch(before)?[1];
    final person = RegExp(
      r'^(?!我|今天|明天|后天|上午|下午|晚上|可能|大概)([\u4e00-\u9fff]{2,4}?)(?:今天|明天|后天)?(?:上午|下午|晚上)?(?:可能|大概)?(?:要|会)?(?:迟到|晚到)',
    ).firstMatch(before)?[1];
    final title = before
        .replaceAll(_place, '')
        .replaceAll(_time, '')
        .replaceAll(_date, '')
        .replaceAll(_cancel, '')
        .replaceAll(_delay, '')
        .replaceAll(
          RegExp(r'原定|紧急|重要|可选|上午|下午|晚上|凌晨|早上|中午|召开|举行|参加|[，。！：,!\s]'),
          '',
        )
        .replaceFirst(RegExp(r'^[的在]+|的$'), '');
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
      'validity': uncertainEventWording.hasMatch(text) ? 'pending' : 'valid',
      if (original) ...{
        'original_date': day,
        'original_time': _clock(before),
        'original_location': place,
        if (kind == EventKind.delayed)
          'delay_minutes': int.tryParse(delay?[1] ?? ''),
        if (change != null && kind == EventKind.changed) ...{
          'date': _day(after, base) ?? day,
          'time': _clock(after),
          'location':
              _place.firstMatch(after)?[1] ?? _place.firstMatch('在$after')?[1],
        },
      } else ...{
        'date': day,
        'time': _clock(before),
        'location': place,
      },
      'evidence': text,
    };
  }
}
