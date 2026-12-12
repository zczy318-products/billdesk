import 'dart:convert';

import 'client_ledger.dart';
import 'l10n.dart';

const labels = {
  'supplier': '供应商',
  'date': '单据日期',
  'number': '单据编号',
  'item': '商品或服务',
  'category': '费用类别',
  'total': '含税金额',
  'tax': '税额',
};
const categories = [
  '\u529e\u516c\u91c7\u8d2d',
  '\u7269\u6d41\u8fd0\u8f93',
  '\u6280\u672f\u670d\u52a1',
  '\u5dee\u65c5\u4ea4\u901a',
  '\u5176\u4ed6',
  '\u4e91\u670d\u52a1\u8d39',
];

String categoryLabel(String value) =>
    categories.contains(value) ? serviceLabel(value) : value;

class BillHistoryEntry {
  final String stamp;
  final String action;
  final String actorEmail;
  final String actorDevice;

  const BillHistoryEntry({
    required this.stamp,
    required this.action,
    this.actorEmail = '',
    this.actorDevice = '',
  });

  factory BillHistoryEntry.fromJson(Map<String, dynamic> raw) =>
      BillHistoryEntry(
        stamp: '${raw['stamp'] ?? ''}',
        action: '${raw['action'] ?? ''}',
        actorEmail: '${raw['actor_email'] ?? ''}',
        actorDevice: '${raw['actor_device'] ?? ''}',
      );

  Map<String, String> toJson() => {
    'stamp': stamp,
    'action': action,
    'actor_email': actorEmail,
    'actor_device': actorDevice,
  };
}

class Bill {
  final int id, remoteRevision;
  final int? remoteId;
  final String digest;
  final String name, path, state, raw, error, approvedAt;
  final String syncState, syncError, sourceKind, approvedBy;
  final bool approvedByVerified;
  final List<BillHistoryEntry> history;
  final Map<String, String> fields;
  final int? clientHint;
  final DocClassification? classification;

  Bill.fromRow(Map<String, Object?> row)
    : id = row['id'] as int,
      digest = row['digest'] as String? ?? '',
      remoteId = row['remoteId'] as int?,
      remoteRevision = row['remoteRevision'] as int? ?? -1,
      name = row['name'] as String,
      path = row['path'] as String,
      state = row['state'] as String,
      raw = row['raw'] as String,
      error = row['error'] as String,
      approvedAt = row['approvedAt'] as String,
      syncState = _resolveSyncState(row),
      syncError = row['syncError'] as String? ?? '',
      sourceKind = row['sourceKind'] as String? ?? '',
      approvedBy = row['approvedBy'] as String? ?? '',
      approvedByVerified = (row['approvedByVerified'] as int? ?? 0) == 1,
      history = _parseHistory(row['historyJson'] as String?),
      fields = Map<String, String>.from(jsonDecode(row['fields'] as String)),
      clientHint = _readClientHint(row['clientHint']),
      classification = DocClassification.tryParse(row['classificationJson']);

  static int? _readClientHint(Object? value) {
    if (value is int) return value > 0 ? value : null;
    if (value is num && value == value.roundToDouble()) {
      final id = value.toInt();
      return id > 0 ? id : null;
    }
    return null;
  }

  static String _resolveSyncState(Map<String, Object?> row) {
    final explicit = row['syncState'] as String?;
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return row['remoteId'] != null ? 'sent' : 'local';
  }

  static List<BillHistoryEntry> _parseHistory(String? rawJson) {
    if (rawJson == null || rawJson.isEmpty) return const [];
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => BillHistoryEntry.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  bool get isPdf => path.endsWith('.pdf');
  bool get approved => state == 'approved';
  bool get ocrFailed => state == 'failed';
  bool get syncPending => syncState == 'pending';
  bool get syncSending => syncState == 'sending';
  bool get syncSent => syncState == 'sent';
  bool get syncFailed => syncState == 'failed';
}

bool matchesBillSearch(Bill bill, String query) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return true;
  final supplier = (bill.fields['supplier'] ?? '').toLowerCase();
  final number = (bill.fields['number'] ?? '').toLowerCase();
  final item = (bill.fields['item'] ?? '').toLowerCase();
  final fileName = bill.name.toLowerCase();
  return supplier.contains(needle) ||
      number.contains(needle) ||
      item.contains(needle) ||
      fileName.contains(needle);
}

String sourceKindLabel(String kind) => switch (kind) {
  'camera' => tr('Capture receipt'),
  'gallery' => tr('Imported from Photos'),
  'file' => tr('File import'),
  'share_extension' => tr('System share'),
  'open_in' => tr('Opened from files'),
  'android_share' => tr('System share'),
  'sample' => tr('Sample document'),
  _ => '',
};

int? cents(String? text) {
  if (text == null || !RegExp(r'^\d{1,12}(?:\.\d{1,2})?$').hasMatch(text)) {
    return null;
  }
  final parts = text.split('.');
  return int.parse(parts[0]) * 100 +
      (parts.length == 1 ? 0 : int.parse(parts[1].padRight(2, '0')));
}

String money(int value) =>
    '${value ~/ 100}.${(value % 100).toString().padLeft(2, '0')}';

DateTime? billDate(String s) {
  final match = RegExp(
    r'^(\d{4})[-./年](\d{1,2})[-./月](\d{1,2})日?$',
  ).firstMatch(s);
  if (match == null) return null;
  final y = int.parse(match[1]!),
      m = int.parse(match[2]!),
      d = int.parse(match[3]!);
  final date = DateTime(y, m, d);
  return date.year == y && date.month == m && date.day == d ? date : null;
}

String normalizeDate(DateTime date) => date.toIso8601String().split('T').first;

const _currencyNames = {
  '人民币': 'CNY',
  '美元': 'USD',
  '欧元': 'EUR',
  '英镑': 'GBP',
  '日元': 'JPY',
  '港币': 'HKD',
  '港元': 'HKD',
  '新台币': 'TWD',
  '韩元': 'KRW',
  '円': 'JPY',
};

const _currencyCodes = {
  'CNY': 'CNY',
  'RMB': 'CNY',
  'USD': 'USD',
  'US\$': 'USD',
  'EUR': 'EUR',
  'EURO': 'EUR',
  'GBP': 'GBP',
  'JPY': 'JPY',
  'HKD': 'HKD',
  'HK\$': 'HKD',
  'SGD': 'SGD',
  'S\$': 'SGD',
  'AUD': 'AUD',
  'A\$': 'AUD',
  'CAD': 'CAD',
  'C\$': 'CAD',
  'CHF': 'CHF',
  'TWD': 'TWD',
  'NT\$': 'TWD',
  'KRW': 'KRW',
  'NZD': 'NZD',
  'THB': 'THB',
  'MYR': 'MYR',
  'INR': 'INR',
  'AED': 'AED',
  'SAR': 'SAR',
};

Map<String, String> get documentTypeLabels => {
  'unsupported': tr('Unsupported document'),
  'invoice': tr('Invoice'),
  'receipt': tr('Receipt'),
  'quote': tr('Quotation'),
  'proforma': tr('Pro forma invoice'),
  'credit_note': tr('Credit note'),
};

final _isoCodes =
    '''
AED AFN ALL AMD ANG AOA ARS AUD AWG AZN BAM BBD BDT BGN BHD BIF BMD BND BOB
BRL BSD BTN BWP BYN BZD CAD CDF CHF CLP CNY COP CRC CUP CVE CZK DJF DKK DOP
DZD EGP ERN ETB EUR FJD FKP GBP GEL GHS GIP GMD GNF GTQ GYD HKD HNL HTG HUF
IDR ILS INR IQD IRR ISK JMD JOD JPY KES KGS KHR KMF KPW KRW KWD KYD KZT LAK
LBP LKR LRD LSL LYD MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR MWK MXN MYR MZN
NAD NGN NIO NOK NPR NZD OMR PAB PEN PGK PHP PKR PLN PYG QAR RON RSD RUB RWF
SAR SBD SCR SDG SEK SGD SHP SLE SOS SRD SSP STN SVC SYP SZL THB TJS TMT TND
TOP TRY TTD TWD TZS UAH UGX USD UYU UZS VES VND VUV WST XAF XCD XOF XPF YER
ZAR ZMW ZWL
'''
        .trim()
        .split(RegExp(r'\s+'))
        .toSet();

/// Known ISO code, or blank when the token is missing, symbolic, or unknown.
String canonicalCurrency(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed == r'$' || trimmed == '＄') return '';
  final named = _currencyNames[trimmed];
  if (named != null) return named;
  if (trimmed == '€') return 'EUR';
  if (trimmed == '£') return 'GBP';
  final compact = trimmed.toUpperCase().replaceAll(RegExp(r'[\s_\-]+'), '');
  return _currencyCodes[compact] ??
      (_isoCodes.contains(compact) ? compact : '');
}

/// Missing currency on a pre-international row stays CNY. A stored blank or
/// unknown code stays blank so it is not folded into the yuan total.
String currencyCodeOf(Map<String, String> fields) {
  if (!fields.containsKey('currency')) return 'CNY';
  return canonicalCurrency(fields['currency'] ?? '');
}

String initialCurrency(Map<String, String> fields) => currencyCodeOf(fields);

String normalizeDocumentType(String raw) {
  final trimmed = raw.trim();
  final compact = trimmed.toLowerCase().replaceAll(RegExp(r'[\s_\-]+'), '');
  switch (compact) {
    case 'receipt':
    case 'paymentreceipt':
    case '\u6536\u636e':
      return 'receipt';
    case 'invoice':
    case 'taxinvoice':
    case '发票':
      return 'invoice';
    case 'quote':
    case 'quotation':
    case '报价':
    case '报价单':
      return 'quote';
    case 'proforma':
    case 'proformainvoice':
    case '形式发票':
      return 'proforma';
    case 'creditnote':
    case 'creditmemo':
    case '贷项通知':
    case '贷项通知单':
      return 'credit_note';
    default:
      return trimmed;
  }
}

String documentTypeLabel(String raw) {
  final code = normalizeDocumentType(raw);
  return documentTypeLabels[code] ?? code;
}

String? blockedExpenseMessage(String documentType) => switch (documentType) {
  'unsupported' => tr('This format is not supported yet. Keep the original'),
  'quote' => tr('Quotations cannot be recorded as regular expenses'),
  'proforma' => tr('Pro forma invoices cannot be recorded as regular expenses'),
  'credit_note' => tr('Credit notes cannot be recorded as regular expenses'),
  _ => null,
};

String detectDocumentType(String text) {
  if (RegExp(
    r'credit\s*note|credit\s*memo|贷项通知|红字发票|负数发票',
    caseSensitive: false,
  ).hasMatch(text)) {
    return 'credit_note';
  }
  if (RegExp(r'pro[\s\-]*forma|形式发票', caseSensitive: false).hasMatch(text)) {
    return 'proforma';
  }
  if (RegExp(
    r'quotation|\bquote\b|\bestimate\b|报价单',
    caseSensitive: false,
  ).hasMatch(text)) {
    return 'quote';
  }
  if (RegExp(
    r'^\s*(?:page \d+ of \d+\s+)?(?:payment )?receipt(?: from [^\n]+)?(?:\r?\n|$)',
    caseSensitive: false,
  ).hasMatch(text)) {
    return 'receipt';
  }
  if (RegExp(r'\binvoice\b|发票', caseSensitive: false).hasMatch(text)) {
    return 'invoice';
  }
  return '';
}

bool _chineseInvoice(String text) =>
    RegExp(r'发票|价税合计|税额|开票日期|纳税人|供应商|购买方|销售方').hasMatch(text);

final _explicitCurrency = RegExp(
  r'(?<![A-Za-z])(?:CNY|RMB|USD|EURO|EUR|GBP|JPY|HKD|SGD|AUD|CAD|CHF|TWD|KRW|NZD|THB|MYR|INR|AED|SAR)(?![A-Za-z])|US\s*\$|HK\s*\$|NT\s*\$|S\s*\$|A\s*\$|C\s*\$|人民币|美元|欧元|英镑|日元|港币|港元|新台币|韩元|円',
  caseSensitive: false,
);

Set<String> explicitCurrencies(String text) {
  final found = <String>{};
  for (final match in _explicitCurrency.allMatches(text)) {
    final code = canonicalCurrency(match.group(0) ?? '');
    if (code.isNotEmpty) found.add(code);
  }
  for (final match in RegExp(
    r'(?:currency\s*[:：]\s*|total\s*[:：]\s*)([A-Z]{3})\b',
    caseSensitive: false,
  ).allMatches(text)) {
    final code = canonicalCurrency(match[1]!);
    if (code.isNotEmpty) found.add(code);
  }
  if (text.contains('€')) found.add('EUR');
  if (text.contains('£')) found.add('GBP');
  return found;
}

String inferCurrency(String text) {
  final found = explicitCurrencies(text);
  if (found.length == 1) return found.single;
  if (found.isNotEmpty) return '';
  final domestic = RegExp(
    r'电子发票|增值税|价税合计|模拟账单|开票日期.{0,60}纳税人',
    dotAll: true,
  ).hasMatch(text);
  if (domestic && !hasAmbiguousDollar(text)) return 'CNY';
  return '';
}

bool hasAmbiguousDollar(String text) {
  final stripped = text.replaceAll(
    RegExp(r'(?:US|HK|NT|S|A|C)\s*\$', caseSensitive: false),
    '',
  );
  return stripped.contains(r'$') || stripped.contains('＄');
}

bool hasAmbiguousYen(String text) {
  if (!RegExp(r'[¥￥]').hasMatch(text)) return false;
  if (_chineseInvoice(text)) return false;
  if (explicitCurrencies(text).isNotEmpty) return false;
  return true;
}

bool needsCurrencyReview(String text) {
  final found = explicitCurrencies(text);
  if (found.length > 1) return true;
  if (found.isNotEmpty) return false;
  return hasAmbiguousDollar(text) || hasAmbiguousYen(text);
}

bool hasAmbiguousDate(String text) {
  final expression = RegExp(
    r'(?<!\d)(\d{1,2})[./-](\d{1,2})[./-](\d{2,4})(?!\d)',
  );
  for (final match in expression.allMatches(text)) {
    final first = int.parse(match.group(1)!);
    final second = int.parse(match.group(2)!);
    if (first > 12 || second > 12 || first == second) continue;
    var year = int.parse(match.group(3)!);
    if (year < 100) year += 2000;
    final monthFirst = billDate('$year-$first-$second');
    final dayFirst = billDate('$year-$second-$first');
    if (monthFirst != null && dayFirst != null) return true;
  }
  return false;
}

bool _legacyChinese(Map<String, String> fields, String raw) {
  if (raw.trim().isEmpty) return true;
  if (!_chineseInvoice(raw)) return false;
  final found = explicitCurrencies(raw);
  return found.isEmpty || (found.length == 1 && found.single == 'CNY');
}

/// Overlay [incoming] onto [stored]. Keys the edit or older payload omits stay.
/// Currency is canonicalized when present, and a legacy Chinese row without a
/// currency key becomes CNY. Unknown codes are stored as an empty string.
Map<String, String> mergeBillFields(
  Map<String, String> stored,
  Map<String, String> incoming, {
  String raw = '',
}) {
  final merged = Map<String, String>.from(stored);
  final storedHadCurrency = stored.containsKey('currency');
  final incomingHasCurrency = incoming.containsKey('currency');
  for (final entry in incoming.entries) {
    if (entry.key == 'currency' || entry.key == 'document_type') continue;
    merged[entry.key] = entry.value.trim();
  }
  if (incomingHasCurrency) {
    merged['currency'] = canonicalCurrency(incoming['currency'] ?? '');
  } else if (storedHadCurrency) {
    merged['currency'] = canonicalCurrency(stored['currency'] ?? '');
  } else {
    merged['currency'] = _legacyChinese(stored, raw) ? 'CNY' : '';
  }
  if (incoming.containsKey('document_type')) {
    merged['document_type'] = normalizeDocumentType(
      incoming['document_type'] ?? '',
    );
  } else if (stored.containsKey('document_type')) {
    merged['document_type'] = normalizeDocumentType(
      stored['document_type'] ?? '',
    );
  } else {
    final detected = detectDocumentType(raw);
    if (detected.isNotEmpty) merged['document_type'] = detected;
  }
  for (final key in labels.keys) {
    merged.putIfAbsent(key, () => '');
  }
  return merged;
}

Map<String, String> decodeFieldMap(String? raw) {
  if (raw == null || raw.isEmpty) return {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return {};
    return {
      for (final entry in decoded.entries)
        entry.key.toString(): '${entry.value ?? ''}',
    };
  } catch (_) {
    return {};
  }
}

class CurrencyTotal {
  final String code;
  final int amountCents;

  const CurrencyTotal(this.code, this.amountCents);
}

List<CurrencyTotal> totalsByCurrency(Iterable<Map<String, String>> rows) {
  final sums = <String, int>{};
  for (final fields in rows) {
    final amount = cents(fields['total']);
    if (amount == null) continue;
    final code = currencyCodeOf(fields);
    sums.update(code, (value) => value + amount, ifAbsent: () => amount);
  }
  final codes = sums.keys.toList()
    ..sort((a, b) {
      int rank(String code) => code == 'CNY' ? 0 : (code.isEmpty ? 2 : 1);
      final byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : a.compareTo(b);
    });
  return [for (final code in codes) CurrencyTotal(code, sums[code]!)];
}

String? documentProblem(String raw) {
  final numbers = RegExp(
    r'(?:单据编号|账单编号|发票号码|发票号|invoice\s*(?:no\.?|number))[\s:：]*([A-Za-z0-9][A-Za-z0-9-]{3,48})',
    caseSensitive: false,
  ).allMatches(raw).map((m) => m[1]!.toUpperCase()).toSet();
  if (numbers.length > 1) {
    return tr(
      'Multiple document numbers found. Split the file into separate documents before importing.',
    );
  }
  return blockedExpenseMessage(detectDocumentType(raw));
}

String? intakeWarning(Map<String, String> fields, {String raw = ''}) {
  final blocked = blockedExpenseMessage(
    normalizeDocumentType(fields['document_type'] ?? ''),
  );
  if (blocked != null) return blocked;
  if (currencyCodeOf(fields).isEmpty) {
    return tr('Currency unclear. Enter the ISO code before reviewing');
  }
  final dateText = (fields['date'] ?? '').trim();
  if (billDate(dateText) == null &&
      (hasAmbiguousDate(raw) || hasAmbiguousDate(dateText))) {
    return tr('Ambiguous date. Use the format 2026-12-01');
  }
  return null;
}

String? reviewProblem(Map<String, String> f, {String raw = ''}) {
  final warning = intakeWarning(f, raw: raw);
  if (warning != null) return warning;
  if ((f['supplier'] ?? '').trim().isEmpty) {
    return tr('Please enter the supplier');
  }
  if (billDate(f['date'] ?? '') == null) {
    return tr('Enter a valid date, such as 2026-12-01');
  }
  if (!categories.contains(f['category'])) {
    return tr('Select an expense category');
  }
  final total = cents(f['total']);
  if (total == null) {
    return currencyCodeOf(f) == 'CNY'
        ? tr(
            'Check the total including tax in CNY. Use up to two decimal places',
          )
        : tr('Check the total including tax. Use up to two decimal places');
  }
  if ((f['tax'] ?? '').isNotEmpty) {
    final tax = cents(f['tax']);
    if (tax == null || tax > total) {
      return tr('Tax must be between zero and the total including tax');
    }
  }
  return null;
}

const _categoryRules = <(String, List<String>)>[
  ('办公采购', ['打印纸', '复印纸', '文具', '耗材', '硒鼓', '墨盒', '办公']),
  ('物流运输', ['运费', '快递', '货运', '物流', '运输']),
  ('技术服务', ['软件', '系统维护', '咨询', '技术']),
  ('差旅交通', ['机票', '住宿', '差旅', '高铁', '铁路']),
];

const _itemHeaders = {
  '规格型号',
  '单位',
  '数量',
  '单价',
  '金额',
  '税率',
  '税额',
  '项目名称',
  '商品名称',
};

/// Deterministic expense category. More than one category, or none, stays blank.
(String, String) suggestCategory(String item, [String text = '']) {
  final source = item.trim().isNotEmpty ? item.trim() : text.trim();
  if (source.isEmpty) {
    return (
      '',
      tr('No clear expense category keyword found. Select a category manually'),
    );
  }
  final hits = <(String, String)>[];
  for (final rule in _categoryRules) {
    for (final word in rule.$2) {
      if (source.contains(word)) {
        hits.add((rule.$1, word));
        break;
      }
    }
  }
  final found = hits.map((hit) => hit.$1).toSet();
  if (found.length == 1) {
    final hit = hits.firstWhere((item) => found.contains(item.$1));
    return (
      hit.$1,
      tr('Suggested category based on “{0}”: {1}', [
        hit.$2,
        categoryLabel(hit.$1),
      ]),
    );
  }
  if (found.length > 1) {
    return ('', tr('Multiple expense categories matched. Select one manually'));
  }
  return (
    '',
    tr('No clear expense category keyword found. Select a category manually'),
  );
}

List<String> _unique(Iterable<String> values) {
  final found = <String>[];
  for (final raw in values) {
    final value = raw.replaceAll(RegExp(r'^[ ：:;]+|[ ：:;]+$'), '');
    if (value.isNotEmpty && !found.contains(value)) found.add(value);
  }
  return found;
}

List<String> _labeled(String text, String labels, String pattern) {
  final expression = RegExp(
    '(?:$labels)(?![\\u3400-\\u9fffA-Za-z])[ \\t:]*\\n?[ \\t:]*($pattern)',
    caseSensitive: false,
  );
  return _unique(
    expression.allMatches(text).map((match) => match.group(1) ?? ''),
  );
}

String? _parsedDate(String raw) {
  final compact = raw.replaceAll(RegExp(r'\s+'), '');
  final separated = RegExp(
    r'^(\d{4})[-./年](\d{1,2})[-./月](\d{1,2})日?$',
  ).firstMatch(compact);
  if (separated != null) {
    final date = billDate('${separated[1]}-${separated[2]}-${separated[3]}');
    return date == null ? null : normalizeDate(date);
  }
  final packed = RegExp(r'^(\d{4})[-./]?(\d{2})(\d{2})$').firstMatch(compact);
  if (packed == null) return null;
  final date = billDate('${packed[1]}-${packed[2]}-${packed[3]}');
  return date == null ? null : normalizeDate(date);
}

const _monthNumbers = {
  'jan': 1,
  'january': 1,
  'feb': 2,
  'february': 2,
  'mar': 3,
  'march': 3,
  'apr': 4,
  'april': 4,
  'may': 5,
  'jun': 6,
  'june': 6,
  'jul': 7,
  'july': 7,
  'aug': 8,
  'august': 8,
  'sep': 9,
  'sept': 9,
  'september': 9,
  'oct': 10,
  'october': 10,
  'nov': 11,
  'november': 11,
  'dec': 12,
  'december': 12,
};

String? _englishDate(String raw) {
  final text = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  final named = RegExp(
    r'^(?:(\d{1,2})\s+([A-Za-z]{3,9})\s+(\d{4})|([A-Za-z]{3,9})\s+(\d{1,2}),?\s+(\d{4}))$',
  ).firstMatch(text);
  if (named != null) {
    if (named.group(1) != null) {
      final month = _monthNumbers[named.group(2)!.toLowerCase()];
      if (month == null) return null;
      final date = billDate('${named.group(3)}-$month-${named.group(1)}');
      return date == null ? null : normalizeDate(date);
    }
    final month = _monthNumbers[named.group(4)!.toLowerCase()];
    if (month == null) return null;
    final date = billDate('${named.group(6)}-$month-${named.group(5)}');
    return date == null ? null : normalizeDate(date);
  }
  final numeric = RegExp(
    r'^(\d{1,2})[./-](\d{1,2})[./-](\d{2,4})$',
  ).firstMatch(text);
  if (numeric == null) return null;
  final first = int.parse(numeric.group(1)!);
  final second = int.parse(numeric.group(2)!);
  var year = int.parse(numeric.group(3)!);
  if (year < 100) year += 2000;
  final monthFirst = billDate('$year-$first-$second');
  final dayFirst = billDate('$year-$second-$first');
  if (monthFirst != null && dayFirst != null && first != second) return null;
  if (monthFirst != null && dayFirst == null) return normalizeDate(monthFirst);
  if (dayFirst != null && monthFirst == null) return normalizeDate(dayFirst);
  if (monthFirst != null && first == second) return normalizeDate(monthFirst);
  return null;
}

String? _interpretDate(String raw) => _parsedDate(raw) ?? _englishDate(raw);

List<String> _dates(String text, String labels) {
  final found = <String>[];
  for (final value in _labeled(
    text,
    labels,
    r'\d{4}\s*[-./年]\s*\d{1,2}\s*[-./月]\s*\d{1,2}\s*日?|\d{4}\s*[-./]?\d{4}|\d{1,2}\s*[./-]\s*\d{1,2}\s*[./-]\s*\d{2,4}|\d{1,2}\s+[A-Za-z]{3,9}\s+\d{4}|[A-Za-z]{3,9}\s+\d{1,2},?\s+\d{4}',
  )) {
    final parsed = _interpretDate(value);
    if (parsed != null && !found.contains(parsed)) found.add(parsed);
  }
  return found;
}

String _cleanParty(String value) {
  final cut = RegExp(r'纳税人|统一社会|识别号|地址|电话').firstMatch(value);
  final head = cut == null ? value : value.substring(0, cut.start);
  return head.replaceAll(RegExp(r'^[ ：:;]+|[ ：:;]+$'), '');
}

(List<String>, List<String>) _parties(String text) {
  final sellers = <String>[];
  final buyers = <String>[];
  String? pending;
  final sellerDirect = RegExp(
    r'(?:供应商(?:名称)?|销售方?名称|销方名称|收款单位|supplier|vendor|seller|sold\s+by|^from\s*:)[ \t:]*([^\n:]{2,80})',
    caseSensitive: false,
  );
  final buyerDirect = RegExp(
    r'(?:购买方?名称|购方名称|买方名称|受票方名称|buyer(?:\s+name)?|bill(?:ed)?\s+to|sold\s+to)[ \t:]*([^\n:]{2,80})',
    caseSensitive: false,
  );
  final shortSeller = RegExp(r'(?<![售买])销名称[ \t:]*([^\n:]{2,80})');
  final shortBuyer = RegExp(r'(?<![售买])购名称[ \t:]*([^\n:]{2,80})');
  final bareName = RegExp(r'(?:^|\s)名称[ \t:]+([^\n:]{2,80})');
  for (final rawLine in text.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (RegExp(r'项目名称|商品名称|货物或应税劳务').hasMatch(line)) {
      pending = null;
      continue;
    }
    final seller = sellerDirect.firstMatch(line);
    final buyer = buyerDirect.firstMatch(line);
    if (seller != null && buyer == null) {
      sellers.add(_cleanParty(seller.group(1)!));
      pending = 'seller';
      continue;
    }
    if (buyer != null && seller == null) {
      buyers.add(_cleanParty(buyer.group(1)!));
      pending = 'buyer';
      continue;
    }
    if (shortSeller.hasMatch(line) || shortBuyer.hasMatch(line)) {
      for (final match in shortSeller.allMatches(line)) {
        sellers.add(_cleanParty(match.group(1)!));
      }
      for (final match in shortBuyer.allMatches(line)) {
        buyers.add(_cleanParty(match.group(1)!));
      }
      continue;
    }
    final sellerBlock = RegExp(r'销售方|销方|卖方').hasMatch(line);
    final buyerBlock = RegExp(r'购买方|购方|买方|受票方').hasMatch(line);
    if (sellerBlock && !buyerBlock) {
      pending = 'seller';
    } else if (buyerBlock && !sellerBlock) {
      pending = 'buyer';
    }
    final name = bareName.firstMatch(line);
    if (name != null && pending != null) {
      (pending == 'seller' ? sellers : buyers).add(_cleanParty(name.group(1)!));
    }
  }
  return (_unique(sellers), _unique(buyers));
}

String _firstAmount(String snippet) {
  final expression = RegExp(
    r'(?:人民币|CNY|RMB|[¥￥])?\s*(-?\d[\d,]*(?:\.\d{1,2})?)',
    caseSensitive: false,
  );
  for (final match in expression.allMatches(snippet)) {
    final value = (match.group(1) ?? '').replaceAll(',', '');
    if (RegExp(r'^\d{9,}$').hasMatch(value)) continue;
    return value;
  }
  return '';
}

// The next labeled field ends this value. Uppercase and lowercase amount
// qualifiers belong to the same amount, so they are not a boundary.
// A colon is enough for any label. Known labels also stop the window when
// the colon is missing but a value, currency mark, or line break follows.
final _nextAmountField = RegExp(
  r'(?<![\u3400-\u9fffA-Za-z])(?:'
  r'(?!大写|小写)[\u3400-\u9fff]{2,16}'
  r'|invoice\s*(?:no\.?|number)|invoice\s*date|tax\s*amount|grand\s*total|amount\s*due|amount\s*paid|balance\s*due|sub\s*total|bill\s*to|currency|date'
  r')(?:[ \t]*[（(][^）)\n]{0,16}[)）])?[ \t]*[:：]'
  r'|'
  r'(?<![\u3400-\u9fffA-Za-z])(?:'
  r'纳税人识别号|统一社会信用代码|价税合计|含税总额|应付金额|应付合计|实付金额|'
  r'税额合计|合计税额|发票号码|单据编号|账单编号|开票日期|账单日期|打印日期|'
  r'认证日期|到期日期|商品名称|项目名称|服务内容|规格型号|总金额|发票号|识别号|'
  r'税额|金额|税率|单价|数量|日期|'
  r'invoice\s*(?:no\.?|number)|invoice\s*date|tax\s*amount|grand\s*total|amount\s*due|amount\s*paid|balance\s*due|sub\s*total|bill\s*to|currency|date'
  r')(?![\u3400-\u9fffA-Za-z])'
  r'(?:[ \t]*[（(][^）)\n]{0,16}[)）])?'
  r'(?=[ \t]*(?:[:：]|[¥￥$€£]|\d)|\n)',
  caseSensitive: false,
);

List<String> _amounts(String text, String labels) {
  final found = <String>[];
  for (final match in RegExp(
    '(?:$labels)',
    caseSensitive: false,
  ).allMatches(text)) {
    final windowEnd = match.end + 96;
    var window = text.substring(
      match.end,
      windowEnd > text.length ? text.length : windowEnd,
    );
    final boundary = _nextAmountField.firstMatch(window);
    if (boundary != null) window = window.substring(0, boundary.start);
    final small = RegExp(r'[（(]\s*小写\s*[)）]|小写').firstMatch(window);
    final headEnd = window.length < 32 ? window.length : 32;
    final head = small != null && small.start <= 48
        ? window.substring(0, small.start)
        : window.substring(0, headEnd);
    var value = _firstAmount(head);
    if (value.isEmpty && small != null && small.start <= 48) {
      final tailStart = small.end;
      final tailEnd = tailStart + 32;
      value = _firstAmount(
        window.substring(
          tailStart,
          tailEnd > window.length ? window.length : tailEnd,
        ),
      );
    }
    if (value.isNotEmpty && !found.contains(value)) found.add(value);
  }
  return found;
}

/// Reasons that block approval. Wording matches the service checks.
List<String> approvalIssues(
  Map<String, String> fields, {
  String raw = '',
  bool duplicate = false,
}) {
  final issues = <String>[];
  if ((fields['supplier'] ?? '').trim().isEmpty) {
    issues.add(tr('Missing supplier'));
  }
  final dateText = (fields['date'] ?? '').trim();
  if (billDate(dateText) == null) {
    issues.add(
      hasAmbiguousDate(raw) || hasAmbiguousDate(dateText)
          ? tr('Ambiguous date. Use the format 2026-12-01')
          : tr('Missing or invalid date'),
    );
  }
  if (!categories.contains(fields['category'])) {
    issues.add(tr('Choose a category'));
  }
  int? readAmount(String key) {
    final value = fields[key] ?? '';
    if (key == 'tax' && value.isEmpty) return null;
    return cents(value);
  }

  final total = readAmount('total');
  final tax = readAmount('tax');
  if ((fields['total'] ?? '').isEmpty || total == null) {
    issues.add(tr('Missing or invalid total including tax'));
  }
  if ((fields['tax'] ?? '').isNotEmpty && tax == null) {
    issues.add(tr('Missing or invalid tax amount'));
  }
  if (total != null && tax != null && tax > total) {
    issues.add(tr('Tax exceeds the total including tax'));
  }
  for (final problem in [
    documentProblem(raw),
    intakeWarning(fields, raw: raw),
  ]) {
    if (problem == null) continue;
    final text = problem.replaceAll('。', '');
    if (!issues.contains(text)) issues.add(text);
  }
  if (duplicate) {
    issues.add(
      tr(
        'A reviewed document with this number already exists for this supplier',
      ),
    );
  }
  return issues;
}

Map<String, String> extractFields(String raw) {
  var text = raw
      .replaceAll('：', ':')
      .replaceAll('￥', '¥')
      .replaceAll('，', ',')
      .replaceAll('（', '(')
      .replaceAll('）', ')')
      .replaceAll('\r', '')
      .replaceAllMapped(
        RegExp(r'[０-９]'),
        (m) => String.fromCharCode(m[0]!.codeUnitAt(0) - 0xfee0),
      );
  text = text.replaceAll(
    RegExp(r'(?<=[\u3400-\u9fff])[ \t]+(?=[\u3400-\u9fff])'),
    '',
  );
  final fields = {for (final key in labels.keys) key: ''};
  final parties = _parties(text);
  if (parties.$1.length == 1) fields['supplier'] = parties.$1.first;
  final taxIds = _labeled(
    text,
    r'纳税人识别号|统一社会信用代码|识别号',
    r'[0-9A-Za-z]{8,30}',
  ).map((value) => value.toUpperCase()).toSet();
  final numbers = _labeled(
    text,
    r'发票号码|发票号|单据编号|账单编号|invoice\s*(?:no\.?|number)',
    r'[A-Za-z0-9][A-Za-z0-9-]{3,48}',
  ).where((value) => !taxIds.contains(value.toUpperCase())).toList();
  if (numbers.length == 1) fields['number'] = numbers.first;
  final issued = _dates(text, r'开票日期|invoice\s*date|date\s*of\s*issue');
  if (issued.length == 1) {
    fields['date'] = issued.first;
  } else if (issued.isEmpty) {
    final other = _dates(
      text,
      r'账单日期|bill\s*date|(?<!开票)(?<!打印)(?<!认证)(?<!到期)日期|(?:^|\n)[ \t]*date(?![A-Za-z])',
    );
    if (other.length == 1) fields['date'] = other.first;
  }
  final items = _labeled(
    text,
    r'商品名称|项目名称|服务内容|摘要|description',
    r'[^\n:]{2,120}',
  ).where((value) => !_itemHeaders.contains(value)).toList();
  if (items.length == 1) fields['item'] = items.first;
  var totals = _amounts(text, r'价税合计');
  if (totals.isEmpty) {
    totals = _amounts(
      text,
      r'含税总额|应付金额|应付合计|总金额|grand\s*total|invoice\s*total|total\s*amount|amount\s*total',
    );
  }
  if (totals.isEmpty) {
    totals = _amounts(text, r'(?:^|\n)[ \t]*total\s*:');
  }
  if (totals.length == 1) fields['total'] = totals.first;
  var taxes = _amounts(text, r'税额合计|合计税额');
  if (taxes.isEmpty) {
    taxes = _amounts(
      text,
      r'税额|(?<![A-Za-z])tax\s*amount|(?<![A-Za-z])vat(?![A-Za-z])|(?<![A-Za-z])tax(?!\s*invoice)(?![A-Za-z])',
    );
  }
  if (taxes.length == 1) fields['tax'] = taxes.first;
  final paid = _amounts(
    text,
    r'实付金额|已付金额|(?<![A-Za-z])amount\s*paid|(?<![A-Za-z])total\s*paid',
  );
  if (paid.length == 1) fields['paid'] = paid.first;
  final balance = _amounts(
    text,
    r'未付金额|应付余额|(?<![A-Za-z])balance\s*due|(?<![A-Za-z])amount\s*due',
  );
  if (balance.length == 1) fields['balance'] = balance.first;
  final subtotal = _amounts(text, r'不含税金额|不含税合计|(?<![A-Za-z])sub\s*total');
  if (subtotal.length == 1) fields['subtotal'] = subtotal.first;
  if (parties.$2.length == 1) fields['buyer'] = parties.$2.first;
  for (final entry in {
    'buyer_tax_id':
        r'(?:购买方?|购方)(?:纳税人?识别号|统一社会信用代码)|(?:buyer|customer)\s+(?:vat|tax)\s*(?:id|no\.?|number)',
    'supplier_tax_id':
        r'(?:销售方?|销方)(?:纳税人?识别号|统一社会信用代码)|(?:seller|supplier|vendor)\s+(?:vat|tax)\s*(?:id|no\.?|number)',
  }.entries) {
    final ids = _labeled(text, entry.value, r'[A-Za-z0-9-]{6,30}').toSet();
    if (ids.length == 1) fields[entry.key] = ids.single.toUpperCase();
  }
  fields['document_type'] = detectDocumentType(text);
  fields['currency'] = inferCurrency(text);
  fields['category'] = suggestCategory(fields['item'] ?? '').$1;
  return fields;
}
