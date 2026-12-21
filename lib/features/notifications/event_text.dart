import '../itinerary/itinerary.dart';
import '../itinerary/plan_controller.dart';
import 'notification_analysis.dart';
import 'notification_event.dart';

/// Local suggestions, relative to the original receipt day.
class EventText {
  static const _venue = r'(?:会议室|教室|报告厅|实验室|礼堂|音乐厅|美术馆|博物馆|展览馆|纪念馆|图书馆|'
      r'体育馆|游泳馆|健身馆|会展中心|展览中心|文化馆|科技馆|航站楼|火车站|地铁站|公交站|'
      r'停车场|加油站|登机口|服务中心|会议中心|体育中心|购物中心|健身房|俱乐部|'
      r'咖啡厅|咖啡店|奶茶店|茶馆|便利店|书店|酒吧|餐厅|饭店|食堂|酒店|宾馆|民宿|'
      r'机场|车站|码头|广场|公园|医院|诊所|学校|大学|学院|幼儿园|操场|球场|'
      r'商场|超市|商店|门店|银行|邮局|公司|办公室|宿舍|小区|花园|景区|动物园|植物园|'
      r'游乐园|水上乐园|温泉|营地|基地|工作室|画室|琴房|排练厅|教堂|寺庙|'
      r'线上|腾讯会议|钉钉|飞书|家里|家门口|'
      r'馆|厅|室|楼|店|站|家|中心)';
  static const _afternoonParts = ['下午', '晚上', '今晚', '明晚', '中午', '午后', '傍晚', '夜里', '夜间'];

  static final _change = RegExp(
    r'提前到|提前至|提前在|推迟到|推迟至|延期到|延期至|改到|改为|改至|改在|调整到|调整至|调整在|变更为|换成|换到|换至|挪到|挪至',
  );
  static final _delayVerb = RegExp(r'晚到|迟到|延误|延后|推迟|延迟');
  static final _delayPhrase = RegExp(
    r'(?:晚到|迟到|延误|延后|推迟|延迟|晚)\s*了?\s*'
    r'((?:'
    r'(?:\d+(?:\.\d+)?|[零一二两三四五六七八九十百]+)\s*个?\s*半\s*个?\s*小时|'
    r'半\s*个?\s*小时|'
    r'(?:\d+(?:\.\d+)?|[零一二两三四五六七八九十百]+)\s*个?\s*小时\s*(?:(?:\d+|[零一二两三四五六七八九十]+)\s*(?:分钟|分))?|'
    r'(?:\d+|[零一二两三四五六七八九十百]+)\s*(?:分钟|分)'
    r'))',
  );
  static final _advancePhrase = RegExp(
    r'(?:提前|提早)\s*了?\s*'
    r'(?:'
    r'(?:\d+(?:\.\d+)?|[零一二两三四五六七八九十百]+)\s*个?\s*半\s*个?\s*小时|'
    r'半\s*个?\s*小时|'
    r'(?:\d+(?:\.\d+)?|[零一二两三四五六七八九十百]+)\s*个?\s*小时\s*(?:(?:\d+|[零一二两三四五六七八九十]+)\s*(?:分钟|分))?|'
    r'(?:\d+|[零一二两三四五六七八九十百]+)\s*(?:分钟|分)'
    r')',
  );
  static final _date = RegExp(
    r'(?<iso>\d{4}[-/年]\d{1,2}[-/月]\d{1,2}日?)'
    r'|(?<md>(?<month>\d{1,2})月(?<mday>\d{1,2})[日号]?)'
    r'|(?<rel>大后天|后天|明天|明日|今天|今日|今晚|明晚|明早)'
    r'|(?<week>(?<weeks>下下|下|本|这)?(?:周|星期|礼拜)(?<weekday>[一二三四五六日天]))',
  );
  static final _period = RegExp(
    r'凌晨|清晨|早晨|上午|早上|中午|午后|下午|傍晚|晚上|夜里|夜间|今晚|明晚|明早',
  );
  static final _time = RegExp(
    r'(?<![\d零一二两三四五六七八九十])(?<!\d[:：])'
    r'(?:时间\s*[:：]\s*)?'
    r'(凌晨|清晨|早晨|上午|早上|中午|午后|下午|傍晚|晚上|夜里|夜间|今晚|明晚|明早)?\s*'
    r'(\d{1,2}|二十[一二三四]?|十[一二三四五六七八九]?|[零一二两三四五六七八九])'
    r'(?:[:：](\d{2})(?!\d)|点(?:(半)|(\d{1,2})分?|(一刻)|(三刻))?钟?)',
  );
  static final _timeRange = RegExp(
    '${_time.pattern}\\s*(?:到|至|~|-|—|–|－)\\s*${_time.pattern}',
  );
  static final _fuzzyTime = RegExp(
    r'(凌晨|清晨|早晨|上午|早上|中午|午后|下午|傍晚|晚上|夜里|夜间)?\s*'
    r'([一二两三四五六七八九])([一二两三四五六七八九])[点時时]',
  );
  static final _place = RegExp(
    r'(?:(?:地点|地址|位置)\s*(?:[:：]\s*|在\s*|是\s*)?|(?:在|去|到|于)\s*)'
    r'('
    r'(?:[\w\u4e00-\u9fff-]{0,20}' +
    _venue +
    r'(?:\s?[A-Za-z0-9][A-Za-z0-9-]*)?'
    r'|[A-Za-z]\d{1,5}'
    r'))'
    r'|(?:地点|地址|位置)\s*[:：]\s*([^\s，,。;；!！？?\n]{1,24})'
    r'|在\s*([\u4e00-\u9fffA-Za-z0-9·]{2,16}?)'
    r'(?=开会|会议|吃饭|用餐|看展|健身|跑步|上课|参加|举行|进行|召开|见面|见|取|买|逛|玩|看电影|听|做|等|约|[，,。；;！!？?\s]|$)',
  );
  static final _placeVenueOnly = RegExp(
    r'(?:(?:地点|地址|位置)\s*(?:[:：]\s*|在\s*|是\s*)?|(?:在|去|到|于)\s*)'
    r'('
    r'(?:[\w\u4e00-\u9fff-]{0,20}' +
    _venue +
    r'(?:\s?[A-Za-z0-9][A-Za-z0-9-]*)?'
    r'|[A-Za-z]\d{1,5}'
    r'))',
  );
  static final _duration = RegExp(
    r'([零一二两三四五六七八九十百]+|\d+(?:\.\d+)?)\s*个\s*半\s*个?\s*(?:小时|钟头|钟)'
    r'|半\s*个?\s*(?:小时|钟头|钟)'
    r'|([零一二两三四五六七八九十百]+|\d+(?:\.\d+)?)\s*个?\s*(?:小时|钟头|钟)\s*(?:零\s*)?(?:([零一二两三四五六七八九十百]+|\d+)\s*(?:分钟|分))?'
    r'|([零一二两三四五六七八九十百]+|\d+)\s*(?:分钟|分)'
    r'|(\d+)\s*(?:min|mins|minute|minutes)\b'
    r'|(\d+(?:\.\d+)?)\s*(?:h|hr|hrs|hour|hours)\b',
    caseSensitive: false,
  );
  static final _durationLabeled = RegExp(
    r'(?:(?:时长|持续时间|持续|用时|耗时|共计|合计|一共|总共|大概|大约|预计|需要|约|共)\s*[:：]?\s*)?'
    '(?:${_duration.pattern})',
    caseSensitive: false,
  );
  static final _cancel = RegExp('取消|作废');

  static final _personConnector = RegExp(
    r'(?:和|跟|与|同|约了?|叫上|带上|邀请|请|还有)\s*([^\s，,。；;！!？?]+)',
  );
  static final _personStop = RegExp(
    r'(?:一起|开会|会议|吃饭|用餐|看展|健身|跑步|上课|参加|举行|进行|召开|见面|讨论|学习|上班|'
    r'取|买|做|见|聊|谈|玩|逛|打|写|复习|考试|答辩|评审|培训|出差|就诊|看病|体检|搬家|面试|'
    r'带|拿|送|接|办|交|回|去|到|在|来|时间|地点|开始|结束|的)',
  );
  static final _genericPeople = RegExp(
    r'^(?:我|我们|你|你们|他|他们|她|大家|各位|所有人|别人|对方|自己|今天|明天|后天|上午|下午|晚上|一起|可能|大概|应该|时间|地点)$',
  );

  static final _boundary = RegExp(
    r'(?:[，,、；;。！？!?\n\r]+\s*(?:然后|接着|随后)?(?:再)?|然后再?|接着|随后|'
    r'(?:再|以及|和|[ \t]+)(?=(?:\d|[一二三四五六七八九十两]|上午|下午|晚上|明天|后天)))',
  );
  static final _strong = RegExp(r'[；;。！？!?\n\r]|然后|接着|随后');
  static final _continuation = RegExp(
    r'^(?:(?:时间|地点|原时间|新时间|开始时间|结束时间|时长|持续时间|持续|用时|耗时|备注|记得|别忘|请带)'
    r'|(?:取消|作废|晚到|迟到|延误)(?:了|\d+分钟)?$)',
  );

  static int? _number(String token) {
    if (RegExp(r'^\d+$').hasMatch(token)) return int.tryParse(token);
    var total = 0, current = 0;
    for (final ch in token.split('')) {
      final digit = '零一二三四五六七八九'.indexOf(ch);
      if (digit >= 0) {
        current = digit;
      } else if (ch == '两') {
        current = 2;
      } else if (ch == '十') {
        if (current == 0) current = 1;
        total += current * 10;
        current = 0;
      } else if (ch == '百') {
        if (current == 0) current = 1;
        total += current * 100;
        current = 0;
      } else {
        return null;
      }
    }
    return total + current;
  }

  static double? _decimal(String token) =>
      double.tryParse(token) ?? _number(token)?.toDouble();

  static int? _durationValue(String text) {
    final match = _duration.firstMatch(text);
    if (match == null) return null;
    if (match[1] != null) {
      final value = _number(match[1]!);
      return value == null ? null : value * 60 + 30;
    }
    if (match[2] != null) {
      final hours = _decimal(match[2]!);
      if (hours == null) return null;
      final extra = match[3] == null ? 0 : _number(match[3]!);
      if (extra == null) return null;
      return (hours * 60).round() + extra;
    }
    if (match[4] != null) return _number(match[4]!);
    if (match[5] != null) return int.tryParse(match[5]!);
    if (match[6] != null) {
      final hours = double.tryParse(match[6]!);
      return hours == null ? null : (hours * 60).round();
    }
    // The only remaining alternative is “半小时”.
    return 30;
  }

  static String? _day(String text, DateTime base) {
    final match = _date.firstMatch(text);
    if (match == null) return null;
    if (match.namedGroup('iso') case final value?) {
      final parts = value
          .replaceAll(RegExp(r'[年月/日]'), '-')
          .split('-')
          .where((part) => part.isNotEmpty)
          .toList();
      if (parts.length != 3) return null;
      final year = int.tryParse(parts[0]);
      final month = int.tryParse(parts[1]);
      final day = int.tryParse(parts[2]);
      if (year == null || month == null || day == null) return null;
      final date = DateTime(year, month, day);
      if (date.year != year || date.month != month || date.day != day) {
        return null;
      }
      return planDayKey(date);
    }
    if (match.namedGroup('month') case final monthToken?) {
      final month = int.tryParse(monthToken);
      final day = int.tryParse(match.namedGroup('mday') ?? '');
      if (month == null || day == null) return null;
      var date = DateTime(base.year, month, day);
      if (date.month != month || date.day != day) return null;
      final today = DateTime(base.year, base.month, base.day);
      if (date.isBefore(today)) date = DateTime(base.year + 1, month, day);
      return planDayKey(date);
    }
    if (match.namedGroup('weekday') case final weekday?) {
      final target = '一二三四五六日'.indexOf(weekday == '天' ? '日' : weekday) + 1;
      final weeks = switch (match.namedGroup('weeks')) {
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
    final value = match.namedGroup('rel')!;
    final offset = value == '大后天'
        ? 3
        : value == '后天'
        ? 2
        : value.startsWith('明')
        ? 1
        : 0;
    return planDayKey(DateTime(base.year, base.month, base.day + offset));
  }

  static int? _minuteOf(RegExpMatch match, String? fallbackPeriod) {
    final hour = _number(match[2]!);
    if (hour == null || hour < 0 || hour >= 24) return null;
    final minute = match[3] != null
        ? int.tryParse(match[3]!)
        : match[4] != null
        ? 30
        : match[5] != null
        ? int.tryParse(match[5]!)
        : match[6] != null
        ? 15
        : match[7] != null
        ? 45
        : 0;
    if (minute == null || minute >= 60) return null;
    final part = match[1] ?? (match[2]!.startsWith('0') ? null : fallbackPeriod);
    var value = hour;
    if (_afternoonParts.contains(part) && value < 12 && value > 0) value += 12;
    if (part == '凌晨' && value == 12) value = 0;
    return value * 60 + minute;
  }

  static String? _clock(String text, String? period) {
    final match = _time.firstMatch(text);
    if (match == null) return null;
    final value = _minuteOf(match, period);
    return value == null ? null : clockTime(value);
  }

  static RegExpMatch? _fuzzy(String text) {
    for (final match in _fuzzyTime.allMatches(text)) {
      final first = _number(match[2]!);
      final second = _number(match[3]!);
      if (first != null && second != null && first < second) return match;
    }
    return null;
  }

  static String _stripWhen(String text) => text
      .replaceAll(_date, '')
      .replaceAll(_fuzzyTime, '')
      .replaceAll(_timeRange, '')
      .replaceAll(_time, '')
      .replaceAll(_period, '');

  static String? _placeText(String text, {bool labelled = true}) {
    final cleaned = _stripWhen(text);
    final match = (labelled ? _place : _placeVenueOnly).firstMatch(cleaned);
    if (match == null) return null;
    final value = (match[1] ?? match[2] ?? match[3])?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  static int? _rangeDuration(String before, String? period, String start) {
    final times = _time.allMatches(before).toList();
    if (times.length < 2) return null;
    final between = before.substring(times[0].end, times[1].start).trim();
    final afterEnd = before.substring(times[1].end).trim();
    final connector =
        RegExp(r'^(?:到|至|~|-|—|–|－)$').hasMatch(between) ||
        RegExp(r'(?:到|至|~|-|—|–|－)\s*$').hasMatch(between) ||
        RegExp(r'^(?:结束|截止|散会|完毕|为止)').hasMatch(afterEnd);
    if (!connector) return null;
    final startMinute = eventMinutes(start);
    if (startMinute == null) return null;
    var endMinute = _minuteOf(times[1], period);
    if (endMinute == null) return null;
    final explicit = times[1][1] != null || times[1][2]!.startsWith('0');
    if (endMinute <= startMinute) {
      if (explicit) {
        endMinute += 24 * 60;
      } else {
        final raw = _minuteOf(times[1], null);
        if (raw == null) return null;
        if (raw == 12 * 60 && startMinute >= 12 * 60) {
          endMinute = raw + 12 * 60;
        } else if (raw <= startMinute) {
          endMinute = raw + 24 * 60;
        } else if (raw < endMinute) {
          endMinute = raw + 24 * 60;
        } else {
          endMinute += 24 * 60;
        }
      }
    }
    final duration = endMinute - startMinute;
    return duration > 0 && duration < minutesPerDay ? duration : null;
  }

  static ({List<String> names, String text}) _extractPeople(String input) {
    var text = input;
    final names = <String>[];
    var searching = true;
    while (searching) {
      searching = false;
      for (final match in _personConnector.allMatches(text)) {
        final token = match[1]!;
        final cut = _personStop.firstMatch(token)?.start ?? token.length;
        final core = token.substring(0, cut).trim();
        if (core.isEmpty) continue;
        final boundary =
            match.start == 0 ||
            RegExp(r'[，,；;。！!？?\s]').hasMatch(text[match.start - 1]);
        final followedByAction = _personStop.hasMatch(token.substring(cut));
        if (!boundary && !followedByAction) continue;
        final valid = <String>[];
        for (final part in core.split(RegExp(r'[、,，和与跟同/\s]+'))) {
          final name = part.trim();
          if (name.length < 2 || name.length > 4) continue;
          if (_genericPeople.hasMatch(name) || _personStop.hasMatch(name)) {
            continue;
          }
          valid.add(name);
        }
        if (valid.isEmpty) continue;
        names.addAll(valid);
        text = text.replaceRange(match.start, match.end - token.length + cut, '');
        searching = true;
        break;
      }
    }
    return (names: names, text: text);
  }

  static Timing _timing(String text) {
    if (RegExp(
      r'固定(?:时间|安排)?|不可调整|不能改|必须准时|准时到场|时间固定',
    ).hasMatch(text)) {
      return Timing.fixed;
    }
    if (RegExp(r'预约(?:时段)?|预订了|已预订|订座|订位|挂号').hasMatch(text)) {
      return Timing.reservation;
    }
    return Timing.flexible;
  }

  static bool _onlyWhen(String text) => text
      .replaceAll(_date, '')
      .replaceAll(_fuzzyTime, '')
      .replaceAll(_time, '')
      .replaceAll(_period, '')
      .replaceAll(_durationLabeled, '')
      .replaceAll(RegExp(r'[\s：:，,；;]'), '')
      .isEmpty;

  static bool _endOnly(String text) => RegExp(
    r'^(?:结束|截止|散会|完毕|为止)$',
  ).hasMatch(
    _stripWhen(text).replaceAll(RegExp(r'[\s：:，,；;。！!？?]'), ''),
  );

  static bool _hasAction(String text) =>
      _time.hasMatch(text) ||
      _fuzzyTime.hasMatch(text) ||
      _cancel.hasMatch(text) ||
      _delayVerb.hasMatch(text) ||
      _delayPhrase.hasMatch(text) ||
      _change.hasMatch(text) ||
      _advancePhrase.hasMatch(text);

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
          _endOnly(right) ||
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
    final delay = _delayPhrase.firstMatch(text);
    final kind = _cancel.hasMatch(text)
        ? EventKind.cancelled
        : change != null
        ? EventKind.changed
        : delay != null || _delayVerb.hasMatch(text)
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
    var duration = _rangeDuration(before, period, time ?? '');
    final fuzzy = _fuzzy(before);
    // Ignore the duration of a “late by …” phrase when looking for the task's
    // own length; the delay is reported separately.
    final durationSource = text
        .replaceAll(_delayPhrase, '')
        .replaceAll(_advancePhrase, '')
        .replaceAll(_date, '')
        .replaceAll(_fuzzyTime, '')
        .replaceAll(_time, '')
        .replaceAll(_period, '');
    duration ??= _durationValue(durationSource);
    if (duration != null &&
        (duration <= 0 || duration >= minutesPerDay)) {
      duration = null;
    }
    final place = _placeText(before);
    final latePerson = RegExp(
      r'^(?!我|今天|明天|后天|上午|下午|晚上|可能|大概)([\u4e00-\u9fff]{2,4}?)'
      r'(?:今天|明天|后天)?(?:上午|下午|晚上)?(?:可能|大概)?(?:要|会)?(?:迟到|晚到)',
    ).firstMatch(before)?[1];
    final noteSplit = before
        .split(RegExp(r'[，,；;。！!\n\r]+\s*(?:备注|记得|别忘|请带)'))
        .first;
    var titleSource = _stripWhen(noteSplit);
    titleSource = titleSource
        .replaceAll(_place, '')
        .replaceAll(_durationLabeled, '')
        .replaceAll(_delayPhrase, '')
        .replaceAll(_advancePhrase, '');
    if (duration != null) {
      titleSource = titleSource.replaceAll(
        RegExp(
          r'左右|前后|以内|之内|差不多|大概|大约|预计|开始|结束|截止|散会|完毕|为止|'
          r'持续|用时|耗时|共计|合计|一共|总共',
        ),
        '',
      );
    }
    final peopleResult = _extractPeople(titleSource);
    final title = peopleResult.text
        .replaceAll(_delayVerb, '')
        .replaceAll(_cancel, '')
        .replaceAll(
          RegExp(
            r'原定|紧急|重要|必须|务必|可选|不着急|随意|优先|'
            r'可能|大概|也许|或许|应该|估计|'
            r'召开|举行|参加|然后|接着|随后|还要|还有|需要|记得|别忘|'
            r'固定时间|固定安排|时间固定|不可调整|不能改|必须准时|准时到场|'
            r'预约时段|预约了|预订了|已预订|订座|订位',
          ),
          '',
        )
        .replaceAll(RegExp(r'一起'), '')
        .replaceAll(RegExp(r'[（(]\s*[）)]'), '')
        .replaceAll(RegExp(r'[，。！：,!?？；;、\s~\-—–－]'), '')
        .replaceAll(RegExp(r'^[在我的从到至]+|的$'), '')
        .replaceAll(RegExp(r'^(?:到|至)|(?:到|至|从)$'), '');
    final names = latePerson != null
        ? <String>[latePerson]
        : peopleResult.names;
    final priority = RegExp('紧急|重要|必须|务必').hasMatch(text)
        ? 'high'
        : RegExp('可选|不着急|随意').hasMatch(text)
        ? 'low'
        : 'normal';
    final validity =
        uncertainEventWording.hasMatch(text) ||
            fuzzy != null ||
            (!original && text.isNotEmpty && time == null)
        ? 'pending'
        : 'valid';
    final timing = _timing(text);
    String? newPlace;
    if (change != null && kind == EventKind.changed) {
      newPlace = _placeText(after, labelled: false);
      if (newPlace == null) {
        final fallback = _placeVenueOnly.firstMatch(_stripWhen('在$after'));
        newPlace = fallback?[1]?.trim();
      }
      if (newPlace == null &&
          !RegExp(r'时间|几点|点|分').hasMatch(after.trim()) &&
          RegExp('地点|地址|位置').hasMatch(before)) {
        final token = after.split(RegExp(r'[，,；;。！!？?\n]')).first.trim();
        if (token.isNotEmpty && token.length <= 24) newPlace = token;
      }
    }
    return {
      'title': latePerson != null
          ? '$latePerson晚到'
          : kind == EventKind.delayed &&
                (title.isEmpty || title.startsWith('我'))
          ? '晚到'
          : title,
      if (names.isNotEmpty) 'people': names,
      'kind': kind == EventKind.newEvent ? 'new' : kind.name,
      'priority': priority,
      'validity': validity,
      'timing': timing.name,
      if (duration != null) 'duration_minutes': duration,
      if (fuzzy != null) 'tentative': true,
      if (original) ...{
        'original_date': day,
        'original_time': time,
        'original_location': place,
        if (kind == EventKind.delayed)
          'delay_minutes': delay == null
              ? null
              : _durationValue(delay[1] ?? ''),
        if (change != null && kind == EventKind.changed) ...{
          'date': newDay,
          'time': _clock(
            after,
            _period.firstMatch(after)?[0] ??
                (newDay == day ? _numericPeriod(before) ?? period : null),
          ),
          'location': newPlace,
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
