import 'dart:convert';

import 'l10n.dart';

/// Ledger owner. A client owns the books; project names are tags and do not
/// create a second amount.
class LedgerClient {
  final int id;
  final String name;
  final String taxId;

  /// Older servers omit `active`; a missing value means active.
  final bool active;
  final bool isDefault;

  const LedgerClient({
    required this.id,
    required this.name,
    this.taxId = '',
    this.active = true,
    this.isDefault = false,
  });

  factory LedgerClient.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    if (id is! num || id <= 0) {
      throw const FormatException('invalid client id');
    }
    return LedgerClient(
      id: id.toInt(),
      name: (json['name'] ?? '').toString(),
      taxId: (json['tax_id'] ?? '').toString(),
      active: json['active'] != false,
      isDefault: json['is_default'] == true,
    );
  }
}

/// One invoice behind a discovered party.
class DiscoveryDoc {
  final int id;
  final int revision;
  final String status;
  final String role;
  final String number;
  final String supplier;
  final String buyer;
  final String date;
  final String total;
  final String currency;
  final String note;

  /// Locked rows cannot be batch-assigned at all.
  final bool locked;

  const DiscoveryDoc({
    required this.id,
    required this.revision,
    this.status = '',
    this.role = '',
    this.number = '',
    this.supplier = '',
    this.buyer = '',
    this.date = '',
    this.total = '',
    this.currency = '',
    this.note = '',
    this.locked = false,
  });

  bool get selectable => !locked;

  /// Selectable rows with a note need explicit consent (both sides are clients).
  bool get needsConsent => !locked && note.trim().isNotEmpty;

  static DiscoveryDoc? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! num || id <= 0) return null;
    String text(String key) => (raw[key] ?? '').toString();
    final revision = raw['revision'];
    return DiscoveryDoc(
      id: id.toInt(),
      revision: revision is num ? revision.toInt() : 0,
      status: text('status'),
      role: text('role'),
      number: text('number'),
      supplier: text('supplier'),
      buyer: text('buyer'),
      date: text('date'),
      total: text('total'),
      currency: text('currency'),
      note: text('note'),
      locked: raw['locked'] == true,
    );
  }
}

/// A buyer or seller found on invoices that have no client yet.
class DiscoveryCandidate {
  final String key;
  final String name;
  final String taxId;
  final int? clientId;
  final int buyerCount;
  final int sellerCount;
  final List<DiscoveryDoc> docs;

  const DiscoveryCandidate({
    required this.key,
    required this.name,
    this.taxId = '',
    this.clientId,
    this.buyerCount = 0,
    this.sellerCount = 0,
    this.docs = const [],
  });

  static List<DiscoveryCandidate> listFromJson(Object? raw) {
    final list = raw is Map ? raw['candidates'] : null;
    if (list is! List) return const [];
    final out = <DiscoveryCandidate>[];
    for (final item in list) {
      if (item is! Map) continue;
      final clientId = item['client_id'];
      final buyers = item['buyer_count'];
      final sellers = item['seller_count'];
      final docs = item['docs'];
      out.add(
        DiscoveryCandidate(
          key: (item['key'] ?? '').toString(),
          name: (item['name'] ?? '').toString(),
          taxId: (item['tax_id'] ?? '').toString(),
          clientId: clientId is num && clientId > 0 ? clientId.toInt() : null,
          buyerCount: buyers is num ? buyers.toInt() : 0,
          sellerCount: sellers is num ? sellers.toInt() : 0,
          docs: [
            if (docs is List)
              for (final doc in docs) ?DiscoveryDoc.tryParse(doc),
          ],
        ),
      );
    }
    return out;
  }
}

class AssignSkip {
  final int id;
  final String reason;

  const AssignSkip({required this.id, required this.reason});
}

class AssignResult {
  final LedgerClient? client;
  final bool created;
  final List<int> assigned;
  final List<AssignSkip> skipped;

  const AssignResult({
    this.client,
    this.created = false,
    this.assigned = const [],
    this.skipped = const [],
  });

  factory AssignResult.fromJson(Map<String, dynamic> json) {
    final rawClient = json['client'];
    LedgerClient? client;
    if (rawClient is Map) {
      try {
        client = LedgerClient.fromJson(Map<String, dynamic>.from(rawClient));
      } on FormatException {
        client = null;
      }
    }
    final assigned = json['assigned'];
    final skipped = json['skipped'];
    return AssignResult(
      client: client,
      created: json['created'] == true,
      assigned: [
        if (assigned is List)
          for (final id in assigned)
            if (id is num) id.toInt(),
      ],
      skipped: [
        if (skipped is List)
          for (final item in skipped)
            if (item is Map && item['id'] is num)
              AssignSkip(
                id: (item['id'] as num).toInt(),
                reason: (item['reason'] ?? '').toString(),
              ),
      ],
    );
  }
}

class ClientCandidate {
  final int id;
  final String name;

  const ClientCandidate({required this.id, required this.name});
}

/// Server classification attached to a document list row and its detail.
class DocClassification {
  final String status;
  final String reason;
  final List<ClientCandidate> candidates;
  final int? hintId;

  const DocClassification({
    required this.status,
    required this.reason,
    this.candidates = const [],
    this.hintId,
  });

  bool get needsExplicitResolution =>
      status == 'conflict' || status == 'ambiguous';

  Map<String, Object?> toJson() => {
    'status': status,
    'reason': reason,
    'candidates': [
      for (final candidate in candidates)
        {'id': candidate.id, 'name': candidate.name},
    ],
    if (hintId != null) 'hint_id': hintId,
  };

  static DocClassification? tryParse(Object? raw) {
    if (raw is String) {
      final text = raw.trim();
      if (text.isEmpty) return null;
      try {
        return tryParse(jsonDecode(text));
      } catch (_) {
        return null;
      }
    }
    if (raw is! Map) return null;
    final status = (raw['status'] ?? '').toString().trim();
    if (status.isEmpty) return null;
    final candidates = <ClientCandidate>[];
    final rawCandidates = raw['candidates'];
    if (rawCandidates is List) {
      for (final item in rawCandidates) {
        if (item is! Map) continue;
        final id = item['id'];
        if (id is! num || id <= 0) continue;
        candidates.add(
          ClientCandidate(
            id: id.toInt(),
            name: (item['name'] ?? '').toString(),
          ),
        );
      }
    }
    int? hintId;
    final hintRaw = raw['hint_id'];
    if (hintRaw is num) hintId = hintRaw.toInt();
    return DocClassification(
      status: status,
      reason: (raw['reason'] ?? '').toString(),
      candidates: candidates,
      hintId: hintId,
    );
  }
}

/// Whether the central client catalog endpoint exists on this workspace.
enum ClientCatalogPresence { unknown, present, absent }

class ClientCatalogSnapshot {
  final ClientCatalogPresence presence;
  final List<LedgerClient> clients;

  const ClientCatalogSnapshot({
    required this.presence,
    this.clients = const [],
  });

  String get presenceToken => switch (presence) {
    ClientCatalogPresence.unknown => '',
    ClientCatalogPresence.present => 'present',
    ClientCatalogPresence.absent => 'absent',
  };

  static ClientCatalogPresence presenceFromToken(String? token) =>
      switch (token) {
        'present' => ClientCatalogPresence.present,
        'absent' => ClientCatalogPresence.absent,
        _ => ClientCatalogPresence.unknown,
      };
}

List<LedgerClient> parseClientList(Object? raw) {
  if (raw is! List) return const [];
  final clients = <LedgerClient>[];
  for (final item in raw) {
    if (item is! Map) continue;
    try {
      clients.add(LedgerClient.fromJson(Map<String, dynamic>.from(item)));
    } on FormatException {
      continue;
    }
  }
  return clients;
}

/// Exact document filters combined with AND. Blank dimensions are omitted.
class DocFilter {
  static const unassignedClient = '__unassigned__';

  final String clientId;
  final String invoiceKind;
  final String direction;
  final String category;
  final String tag;

  const DocFilter({
    this.clientId = '',
    this.invoiceKind = '',
    this.direction = '',
    this.category = '',
    this.tag = '',
  });

  bool get isBlank =>
      clientId.isEmpty &&
      invoiceKind.isEmpty &&
      direction.isEmpty &&
      category.isEmpty &&
      tag.isEmpty;

  Map<String, String> exactQuery() {
    final query = <String, String>{};
    if (clientId.isNotEmpty) {
      query['client_id'] = clientId == unassignedClient ? '' : clientId;
    }
    if (invoiceKind.isNotEmpty) query['invoice_kind'] = invoiceKind;
    if (direction.isNotEmpty) query['direction'] = direction;
    if (category.isNotEmpty) query['category'] = category;
    if (tag.isNotEmpty) query['tag'] = tag;
    return query;
  }
}

String pathWithDocFilter(String path, DocFilter filter) {
  final query = filter.exactQuery();
  if (query.isEmpty) return path;
  return Uri(path: path, queryParameters: query).toString();
}

List<String> normalizedTags(String raw) {
  final seen = <String>{};
  final tags = <String>[];
  for (final part in raw.split(RegExp(r'[,，;；\n]+'))) {
    final tag = part.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (tag.isEmpty) continue;
    if (seen.add(tag.toLowerCase())) tags.add(tag);
  }
  return tags;
}

String normalizeTagList(String raw) => normalizedTags(raw).join(',');

bool tagListContainsExact(String raw, String tag) {
  final needle = tag.trim();
  if (needle.isEmpty) return true;
  return normalizedTags(raw).any((item) => item == needle);
}

bool docFieldsMatchFilter(Map<String, String> fields, DocFilter filter) {
  final clientId = filter.clientId == DocFilter.unassignedClient
      ? ''
      : filter.clientId;
  if (filter.clientId.isNotEmpty &&
      (fields['client_id'] ?? '').trim() != clientId) {
    return false;
  }
  if (filter.invoiceKind.isNotEmpty &&
      (fields['invoice_kind'] ?? '').trim() != filter.invoiceKind) {
    return false;
  }
  if (filter.direction.isNotEmpty &&
      (fields['direction'] ?? '').trim() != filter.direction) {
    return false;
  }
  if (filter.category.isNotEmpty &&
      (fields['category'] ?? '').trim() != filter.category) {
    return false;
  }
  if (filter.tag.isNotEmpty &&
      !tagListContainsExact(fields['tags'] ?? '', filter.tag)) {
    return false;
  }
  return true;
}

bool documentShowsClassification(
  Map<String, String> fields,
  DocClassification? classification,
) {
  if (classification != null) return true;
  for (final key in const [
    'client_id',
    'client_name',
    'direction',
    'invoice_kind',
    'tags',
  ]) {
    if ((fields[key] ?? '').trim().isNotEmpty) return true;
  }
  return false;
}

/// Client shown before a person decides. [classification] is accepted so
/// callers pass the hint explicitly; hintId is never copied into the result.
String displayedClientId({
  required Map<String, String> fields,
  DocClassification? classification,
}) {
  return (fields['client_id'] ?? '').trim();
}

String? clientResolutionBlock({
  required bool approve,
  required bool confirmClient,
  required String? classificationStatus,
  required String originalClientId,
  required String editedClientId,
}) {
  if (!approve) return null;
  final original = originalClientId.trim();
  final edited = editedClientId.trim();
  final changed = edited != original;
  final explicit =
      classificationStatus == 'conflict' || classificationStatus == 'ambiguous';
  if (!explicit && !changed) return null;
  final id = int.tryParse(edited);
  if (id == null || id <= 0) return tr('Select a company before confirming');
  if (!confirmClient) {
    return tr(
      'Check the confirmation box to record this entry under the selected company',
    );
  }
  return null;
}

bool canRememberClientRule({
  required String clientId,
  required String supplier,
  required String keyword,
}) {
  final id = int.tryParse(clientId.trim());
  return id != null &&
      id > 0 &&
      supplier.trim().isNotEmpty &&
      keyword.trim().isNotEmpty;
}

/// Optional review flags. Omitted keys keep the previous request body.
Map<String, Object> reviewRequestExtras({
  required bool confirmClient,
  required bool rememberRule,
  required String ruleKeyword,
}) {
  final extra = <String, Object>{};
  if (confirmClient) extra['confirm_client'] = true;
  if (rememberRule) {
    extra['remember_rule'] = true;
    extra['rule_keyword'] = ruleKeyword.trim();
  }
  return extra;
}

/// Service values for invoice kind pickers. Use invoiceKindLabel for display.
const invoiceKindValues = [
  '\u666e\u901a\u53d1\u7968',
  '\u4e13\u7528\u53d1\u7968',
  '\u6570\u7535\u53d1\u7968',
  '\u5546\u4e1a\u53d1\u7968',
  '\u5f62\u5f0f\u53d1\u7968',
  '\u62a5\u4ef7\u5355',
  '\u7ea2\u5b57\u53d1\u7968',
  '\u8d37\u9879\u901a\u77e5\u5355',
  'Peppol \u53d1\u7968',
  'Peppol \u8d37\u9879\u901a\u77e5\u5355',
];

String invoiceKindLabel(String value) =>
    invoiceKindValues.contains(value) ? serviceLabel(value) : value;

String directionLabel(String value) => switch (value) {
  'purchase' => tr('Purchase'),
  'sale' => tr('Sale'),
  '' => tr('Not specified'),
  _ => value,
};

String classificationStatusLabel(String status) => switch (status) {
  'matched' => tr('Matched'),
  'unassigned' => tr('Unassigned'),
  'ambiguous' => tr('Needs confirmation (multiple companies)'),
  'conflict' => tr('Conflicts with the selected company'),
  'manual' => tr('Manually assigned'),
  _ => status,
};

String classificationSummary({
  required Map<String, String> fields,
  DocClassification? classification,
}) {
  final parts = <String>[];
  if (classification != null) {
    parts.add(classificationStatusLabel(classification.status));
  }
  final name = (fields['client_name'] ?? '').trim();
  if (name.isNotEmpty) parts.add(name);
  final direction = (fields['direction'] ?? '').trim();
  if (direction.isNotEmpty) parts.add(directionLabel(direction));
  final kind = (fields['invoice_kind'] ?? '').trim();
  if (kind.isNotEmpty) parts.add(invoiceKindLabel(kind));
  final tags = (fields['tags'] ?? '').trim();
  if (tags.isNotEmpty) parts.add(tags);
  final reason = classification?.reason.trim() ?? '';
  if (reason.isNotEmpty) parts.add(classificationReasonLabel(reason));
  return parts.join(' · ');
}

String clientHintCaption(DocClassification? classification) {
  final hintId = classification?.hintId;
  if (hintId == null) return '';
  final named = classification!.candidates.where((item) => item.id == hintId);
  if (named.isEmpty || named.first.name.trim().isEmpty) {
    return tr('Company ID selected at upload: {0}', [hintId]);
  }
  return tr('Company selected at upload: {0}', [named.first.name.trim()]);
}

List<LedgerClient> clientChoices({
  required String selectedId,
  required String selectedName,
  required List<ClientCandidate> candidates,
  required List<LedgerClient> catalog,
}) {
  final byId = <int, LedgerClient>{};
  for (final candidate in candidates) {
    byId[candidate.id] = LedgerClient(id: candidate.id, name: candidate.name);
  }
  for (final client in catalog) {
    byId[client.id] = client;
  }
  final current = int.tryParse(selectedId.trim());
  if (current != null && current > 0 && !byId.containsKey(current)) {
    final name = selectedName.trim().isEmpty
        ? tr('Company {0}', [current])
        : selectedName.trim();
    byId[current] = LedgerClient(id: current, name: name);
  }
  final choices = byId.values.toList()
    ..sort((a, b) => a.name.compareTo(b.name));
  return choices;
}

String clientNameFor(
  String clientId,
  List<LedgerClient> choices,
  String fallback,
) {
  final id = int.tryParse(clientId.trim());
  if (id == null) return '';
  for (final choice in choices) {
    if (choice.id == id) return choice.name;
  }
  return fallback.trim();
}
