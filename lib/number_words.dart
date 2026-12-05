/// 数字卡（M14）：阿拉伯数字 ↔ 英文读法的纯 Dart 确定性转换，
/// 不调 API、不查词典。支持整数（千分位逗号）、小数、百分数、
/// 序数后缀与四位年份读法，量级到十亿（billion）组、整数部分
/// 最多 12 位（< 一万亿），超出返回 null（点词回退到词典未收录）。

/// 一张数字卡要展示的全部内容（纯数据，UI 在 widgets/number_sheet）。
class NumberCardData {
  /// 阿拉伯数字本体（原文 token；英文数字词反查时为换算出的数字）。
  final String token;

  /// 类型小标：整数 / 小数 / 百分数 / 序数。
  final String label;

  /// 主读法：该形态最自然的英文读法。
  final String reading;

  /// 基数词（与主读法不同时才给，如序数 token 的对应基数）。
  final String? cardinal;

  /// 序数词（整数 token 时给）。
  final String? ordinal;

  /// 年份读法（四位年份整数时给，如 2026 → twenty twenty-six）。
  final String? yearReading;

  const NumberCardData({
    required this.token,
    required this.label,
    required this.reading,
    this.cardinal,
    this.ordinal,
    this.yearReading,
  });
}

const _ones = [
  'zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight',
  'nine', 'ten', 'eleven', 'twelve', 'thirteen', 'fourteen', 'fifteen',
  'sixteen', 'seventeen', 'eighteen', 'nineteen',
];
const _tens = [
  '', '', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy',
  'eighty', 'ninety',
];

/// 基数词（美式读法，不带 and）：123 → one hundred twenty-three。
/// 支持 0 .. 999,999,999,999。
String cardinalWords(int n) {
  if (n < 0 || n > 999999999999) {
    throw ArgumentError('cardinalWords out of range: $n');
  }
  if (n < 20) return _ones[n];
  if (n < 100) {
    final t = _tens[n ~/ 10];
    final r = n % 10;
    return r == 0 ? t : '$t-${_ones[r]}';
  }
  if (n < 1000) {
    final h = '${_ones[n ~/ 100]} hundred';
    final r = n % 100;
    return r == 0 ? h : '$h ${cardinalWords(r)}';
  }
  const scales = [(1000000000, 'billion'), (1000000, 'million'), (1000, 'thousand')];
  for (final (scale, name) in scales) {
    if (n >= scale) {
      final head = '${cardinalWords(n ~/ scale)} $name';
      final r = n % scale;
      return r == 0 ? head : '$head ${cardinalWords(r)}';
    }
  }
  throw StateError('unreachable');
}

/// 序数词：123 → one hundred twenty-third。只改基数词的最后一个
/// 词元（one→first、two→second、three→third、five→fifth、
/// eight→eighth、nine→ninth、twelve→twelfth、-ty→-tieth，其余 +th）。
String ordinalWords(int n) {
  final card = cardinalWords(n);
  final cut = card.lastIndexOf(RegExp(r'[ -]'));
  final head = cut < 0 ? '' : card.substring(0, cut + 1);
  final last = cut < 0 ? card : card.substring(cut + 1);
  return '$head${_ordinalOfWord(last)}';
}

String _ordinalOfWord(String w) {
  switch (w) {
    case 'one':
      return 'first';
    case 'two':
      return 'second';
    case 'three':
      return 'third';
    case 'five':
      return 'fifth';
    case 'eight':
      return 'eighth';
    case 'nine':
      return 'ninth';
    case 'twelve':
      return 'twelfth';
  }
  if (w.endsWith('y')) return '${w.substring(0, w.length - 1)}ieth';
  return '${w}th';
}

/// 四位年份读法：2026 → twenty twenty-six；1900 → nineteen hundred；
/// 2000 → two thousand；2005 → two thousand five。
/// 非 1000–2099 的四位整数返回 null。
String? yearWords(int n) {
  if (n < 1000 || n > 2099) return null;
  if (n == 2000) return 'two thousand';
  if (n > 2000 && n < 2010) return 'two thousand ${_ones[n - 2000]}';
  final hi = n ~/ 100;
  final lo = n % 100;
  if (lo == 0) return '${cardinalWords(hi)} hundred';
  if (lo < 10) return '${cardinalWords(hi)} oh ${_ones[lo]}';
  return '${cardinalWords(hi)} ${cardinalWords(lo)}';
}

/// 小数读法：整数部分按基数、小数点读 point、小数位逐位读
/// （3.5 → three point five，3.05 → three point zero five）。
String decimalWords(String intPart, String fracPart) {
  final head = cardinalWords(int.parse(intPart));
  final digits = fracPart.split('').map((d) => _ones[int.parse(d)]).join(' ');
  return '$head point $digits';
}

final _ordinalSuffixRe = RegExp(r'^(.*?)(st|nd|rd|th)$', caseSensitive: false);

/// 把一个数字 token 解析成数字卡；不是数字 token 或超出量级返回 null。
NumberCardData? numberCardForToken(String token) {
  final t = token.trim();
  if (t.isEmpty) return null;

  // 百分数：50% / 3.5%
  if (t.endsWith('%')) {
    final body = t.substring(0, t.length - 1);
    final value = _plainValueReading(body);
    if (value == null) return null;
    return NumberCardData(
      token: t,
      label: '百分数',
      reading: '$value percent',
      cardinal: value,
    );
  }

  // 序数：1st / 2nd / 23rd / 4th
  final ordMatch = _ordinalSuffixRe.firstMatch(t);
  if (ordMatch != null) {
    final digits = ordMatch.group(1)!.replaceAll(',', '');
    final n = _parseBoundedInt(digits);
    if (n == null) return null;
    return NumberCardData(
      token: t,
      label: '序数',
      reading: ordinalWords(n),
      cardinal: cardinalWords(n),
    );
  }

  // 小数：3.5（可带千分位整数部分）
  if (t.contains('.')) {
    final parts = t.split('.');
    if (parts.length != 2) return null;
    final intDigits = parts[0].replaceAll(',', '');
    final frac = parts[1];
    if (!_allDigits(intDigits) || !_allDigits(frac)) return null;
    if (_parseBoundedInt(intDigits) == null) return null;
    return NumberCardData(
      token: t,
      label: '小数',
      reading: decimalWords(intDigits, frac),
    );
  }

  // 整数：123 / 1,000
  final digits = t.replaceAll(',', '');
  final n = _parseBoundedInt(digits);
  if (n == null) return null;
  final hasComma = t.contains(',');
  return NumberCardData(
    token: t,
    label: '整数',
    reading: cardinalWords(n),
    ordinal: ordinalWords(n),
    // 带千分位逗号的不是年份写法，不给年份读法。
    yearReading: hasComma ? null : yearWords(n),
  );
}

/// 纯数字/小数的读法（百分数主体用）：非法返回 null。
String? _plainValueReading(String body) {
  if (body.contains('.')) {
    final parts = body.split('.');
    if (parts.length != 2) return null;
    final intDigits = parts[0].replaceAll(',', '');
    if (!_allDigits(intDigits) || !_allDigits(parts[1])) return null;
    if (_parseBoundedInt(intDigits) == null) return null;
    return decimalWords(intDigits, parts[1]);
  }
  final n = _parseBoundedInt(body.replaceAll(',', ''));
  return n == null ? null : cardinalWords(n);
}

bool _allDigits(String s) =>
    s.isNotEmpty && s.codeUnits.every((c) => c >= 0x30 && c <= 0x39);

/// 整数部分最多 12 位（< 一万亿）；超界或非数字返回 null。
int? _parseBoundedInt(String digits) {
  if (!_allDigits(digits) || digits.length > 12) return null;
  return int.parse(digits);
}

/// 英文数字词反查表（搜索用）：0–19、整十、hundred/thousand/
/// million/billion。组合形（twenty-three、two hundred）在
/// [numberCardForQuery] 里拼。
const _wordToNumber = <String, int>{
  'zero': 0, 'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5,
  'six': 6, 'seven': 7, 'eight': 8, 'nine': 9, 'ten': 10,
  'eleven': 11, 'twelve': 12, 'thirteen': 13, 'fourteen': 14,
  'fifteen': 15, 'sixteen': 16, 'seventeen': 17, 'eighteen': 18,
  'nineteen': 19,
  'twenty': 20, 'thirty': 30, 'forty': 40, 'fifty': 50, 'sixty': 60,
  'seventy': 70, 'eighty': 80, 'ninety': 90,
  'hundred': 100, 'thousand': 1000, 'million': 1000000,
  'billion': 1000000000,
};
const _tensWords = {
  'twenty': 20, 'thirty': 30, 'forty': 40, 'fifty': 50, 'sixty': 60,
  'seventy': 70, 'eighty': 80, 'ninety': 90,
};
const _scaleWords = {
  'hundred': 100, 'thousand': 1000, 'million': 1000000,
  'billion': 1000000000,
};

/// 搜索查询 → 数字卡：纯数字 token 直接解析；英文数字词（含
/// twenty-three / twenty three / two hundred 这类两词组合）反查
/// 成阿拉伯数字再出卡。都不命中返回 null。
NumberCardData? numberCardForQuery(String query) {
  final q = query.trim();
  if (q.isEmpty) return null;
  final direct = numberCardForToken(q);
  if (direct != null) return direct;

  final words =
      q.toLowerCase().replaceAll('-', ' ').split(RegExp(r'\s+'));
  int? value;
  if (words.length == 1) {
    value = _wordToNumber[words[0]];
  } else if (words.length == 2) {
    final a = words[0], b = words[1];
    if (_tensWords.containsKey(a) &&
        _wordToNumber.containsKey(b) &&
        _wordToNumber[b]! >= 1 &&
        _wordToNumber[b]! <= 9) {
      value = _tensWords[a]! + _wordToNumber[b]!;
    } else if (_wordToNumber.containsKey(a) &&
        _wordToNumber[a]! >= 1 &&
        _wordToNumber[a]! <= 9 &&
        _scaleWords.containsKey(b)) {
      value = _wordToNumber[a]! * _scaleWords[b]!;
    }
  }
  if (value == null) return null;
  return numberCardForToken('$value');
}
