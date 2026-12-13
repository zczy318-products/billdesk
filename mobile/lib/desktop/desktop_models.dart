import '../bill.dart';
import '../client_ledger.dart';
import '../l10n.dart';

/// Company entities a member may handle. `all` keeps full access.
class ClientScope {
  final String mode;
  final List<int> clientIds;
  final bool includeUnassigned;

  const ClientScope({
    this.mode = 'all',
    this.clientIds = const [],
    this.includeUnassigned = false,
  });

  static const all = ClientScope();

  bool get isLimited => mode == 'limited';

  factory ClientScope.fromJson(Object? json) {
    if (json is! Map || json['mode'] != 'limited') return all;
    final ids = <int>{
      for (final value in (json['client_ids'] as List? ?? const []))
        if (value is num && value > 0) value.toInt(),
    }.toList()..sort();
    return ClientScope(
      mode: 'limited',
      clientIds: ids,
      includeUnassigned: json['include_unassigned'] == true,
    );
  }

  Map<String, Object?> toJson() => isLimited
      ? {
          'mode': 'limited',
          'client_ids': ({...clientIds}.toList()..sort()),
          'include_unassigned': includeUnassigned,
        }
      : {'mode': 'all', 'client_ids': <int>[], 'include_unassigned': false};

  /// Short label shown in the member list, matching `static/members.js`.
  String get summary {
    if (!isLimited) return tr('All entities');
    final parts = [
      clientIds.isEmpty
          ? tr('No entities selected')
          : tr('Selected entities: {0}', [clientIds.length]),
      if (includeUnassigned) tr('Including unassigned'),
    ];
    return parts.join(tr(', '));
  }
}

/// Authenticated member or admin account in the shared workspace.
class WorkspaceUser {
  final int id;
  final String email;
  final String role;
  final bool active;
  final String createdAt;
  final String appearanceId;
  final bool modernDefault;
  final String? deactivatedAt;
  final String? lastLoginAt;
  final ClientScope clientScope;

  const WorkspaceUser({
    required this.id,
    required this.email,
    required this.role,
    this.active = true,
    this.appearanceId = '',
    this.modernDefault = false,
    this.createdAt = '',
    this.deactivatedAt,
    this.lastLoginAt,
    this.clientScope = ClientScope.all,
  });

  bool get isAdmin => role == 'admin';

  factory WorkspaceUser.fromJson(Map<String, dynamic> json) => WorkspaceUser(
    id: (json['id'] as num).toInt(),
    email: json['email'] as String? ?? '',
    role: json['role'] as String? ?? 'member',
    active: json['active'] as bool? ?? true,
    appearanceId: json['appearance_id'] as String? ?? '',
    modernDefault: json['modern_default'] == true,
    createdAt: json['created_at'] as String? ?? '',
    deactivatedAt: json['deactivated_at'] as String?,
    lastLoginAt: json['last_login_at'] as String?,
    clientScope: ClientScope.fromJson(json['client_scope']),
  );
}

/// Workspace authentication and initialization state from `/api/auth/status`.
class AuthStatus {
  final bool initialized;
  final bool authenticated;
  final WorkspaceUser? user;
  final String? domain;
  final String? webOrigin;

  const AuthStatus({
    required this.initialized,
    required this.authenticated,
    this.user,
    this.domain,
    this.webOrigin,
  });

  factory AuthStatus.fromJson(Map<String, dynamic> json) {
    final workspace = json['workspace'] as Map<String, dynamic>?;
    final userJson = json['user'] as Map<String, dynamic>?;
    return AuthStatus(
      initialized: json['initialized'] as bool? ?? false,
      authenticated: json['authenticated'] as bool? ?? false,
      user: userJson == null ? null : WorkspaceUser.fromJson(userJson),
      domain: workspace?['domain'] as String?,
      webOrigin: workspace?['web_origin'] as String?,
    );
  }
}

class DesktopSettingsStatus {
  final String odooStatus;
  final String odooCompany;
  final String dataDirectory;

  const DesktopSettingsStatus({
    required this.odooStatus,
    this.odooCompany = '',
    this.dataDirectory = '',
  });

  factory DesktopSettingsStatus.fromJson(Map<String, dynamic> json) =>
      DesktopSettingsStatus(
        odooStatus: json['odoo_status'] as String,
        odooCompany: json['odoo_company'] as String? ?? '',
        dataDirectory: json['data_directory'] as String? ?? '',
      );
}

/// Inspectable one-time invite metadata returned by `/api/auth/invite/inspect`.
class InvitePreview {
  final String email;
  final String role;
  final String domain;
  final String expiresAt;

  const InvitePreview({
    required this.email,
    required this.role,
    required this.domain,
    required this.expiresAt,
  });

  factory InvitePreview.fromJson(Map<String, dynamic> json) => InvitePreview(
    email: json['email'] as String? ?? '',
    role: json['role'] as String? ?? 'member',
    domain: json['domain'] as String? ?? '',
    expiresAt: json['expires_at'] as String? ?? '',
  );
}

/// Admin member invitation record listed by `/api/admin/members`.
class WorkspaceInvite {
  final int id;
  final String email;
  final String status;
  final String createdAt;
  final String expiresAt;
  final String? usedAt;
  final String? revokedAt;

  const WorkspaceInvite({
    required this.id,
    required this.email,
    required this.status,
    required this.createdAt,
    required this.expiresAt,
    this.usedAt,
    this.revokedAt,
  });

  factory WorkspaceInvite.fromJson(Map<String, dynamic> json) =>
      WorkspaceInvite(
        id: (json['id'] as num).toInt(),
        email: json['email'] as String? ?? '',
        status: json['status'] as String? ?? 'pending',
        createdAt: json['created_at'] as String? ?? '',
        expiresAt: json['expires_at'] as String? ?? '',
        usedAt: json['used_at'] as String?,
        revokedAt: json['revoked_at'] as String?,
      );
}

/// Freshly generated one-time invitation returned by `POST /api/admin/invites`.
class CreatedInvite {
  final int id;
  final String email;
  final String role;
  final String expiresAt;
  final String webOrigin;
  final String token;
  final String inviteUrl;

  const CreatedInvite({
    required this.id,
    required this.email,
    required this.role,
    required this.expiresAt,
    required this.webOrigin,
    required this.token,
    required this.inviteUrl,
  });

  factory CreatedInvite.fromJson(Map<String, dynamic> json) => CreatedInvite(
    id: (json['id'] as num).toInt(),
    email: json['email'] as String? ?? '',
    role: json['role'] as String? ?? 'member',
    expiresAt: json['expires_at'] as String? ?? '',
    webOrigin: json['web_origin'] as String? ?? '',
    token: json['token'] as String? ?? '',
    inviteUrl: json['invite_url'] as String? ?? '',
  );
}

/// Snapshot of workspace members and invitations for administrators.
class MembersData {
  final String domain;
  final String webOrigin;
  final bool configuredWebOrigin;
  final List<WorkspaceUser> users;
  final List<WorkspaceInvite> invites;

  const MembersData({
    required this.domain,
    required this.webOrigin,
    required this.configuredWebOrigin,
    required this.users,
    required this.invites,
  });

  factory MembersData.fromJson(Map<String, dynamic> json) {
    final ws = json['workspace'] as Map<String, dynamic>? ?? const {};
    return MembersData(
      domain: ws['domain'] as String? ?? '',
      webOrigin: ws['web_origin'] as String? ?? '',
      configuredWebOrigin: ws['configured_web_origin'] as bool? ?? false,
      users: (json['users'] as List? ?? const [])
          .cast<Map<String, dynamic>>()
          .map(WorkspaceUser.fromJson)
          .toList(),
      invites: (json['invites'] as List? ?? const [])
          .cast<Map<String, dynamic>>()
          .map(WorkspaceInvite.fromJson)
          .toList(),
    );
  }
}

/// Audit history row attached to a document detail response.
class DocHistoryEntry {
  final String stamp;
  final String action;
  final String actorEmail;
  final String actorDevice;

  const DocHistoryEntry({
    required this.stamp,
    required this.action,
    this.actorEmail = '',
    this.actorDevice = '',
  });

  factory DocHistoryEntry.fromJson(Map<String, dynamic> json) =>
      DocHistoryEntry(
        stamp: json['stamp'] as String? ?? '',
        action: json['action'] as String? ?? '',
        actorEmail: json['actor_email'] as String? ?? '',
        actorDevice: json['actor_device'] as String? ?? '',
      );
}

/// Shared workspace document row/detail returned by `/api/docs` and `/api/docs/{id}/detail`.
class DesktopDoc {
  // These service values must stay independent of the display locale.
  static const _aliyunInvoiceSource =
      '\u963f\u91cc\u4e91\u5f00\u7968\u8bb0\u5f55';
  static const _webImportOrigin = '\u7f51\u9875\u5bfc\u5165';

  final int id;
  final String digest;
  final String name;
  final String kind;
  final String created;
  final String status;
  final Map<String, String> fields;
  final String source;
  final int pages;
  final String detail;
  final int revision;
  final String approved;
  final String approvedBy;
  final String origin;
  final String raw;
  final List<DocHistoryEntry> history;
  final Map<String, String> periods;
  final List<String> issues;
  final String categoryBasis;
  final bool categoryManual;
  final bool mismatch;
  final Map<int, String> attachments;
  final DocClassification? classification;

  const DesktopDoc({
    required this.id,
    required this.digest,
    required this.name,
    required this.kind,
    required this.created,
    required this.status,
    required this.fields,
    required this.source,
    required this.pages,
    required this.detail,
    required this.revision,
    required this.approved,
    this.approvedBy = '',
    required this.origin,
    this.raw = '',
    this.history = const [],
    this.periods = const {},
    this.issues = const [],
    this.categoryBasis = '',
    this.categoryManual = false,
    this.mismatch = false,
    this.attachments = const {},
    this.classification,
  });

  bool get isPdf => kind == 'application/pdf';
  bool get isApproved => status == 'approved';
  bool get isProcessing => status == 'processing';
  bool get isSourceScreenshot =>
      kind.startsWith('image/') && source == _aliyunInvoiceSource;

  String get displayTitle {
    final supplier = (fields['supplier'] ?? '').trim();
    return supplier.isEmpty ? name : supplier;
  }

  String get displaySubtitle {
    final number = (fields['number'] ?? '').trim();
    if (number.isNotEmpty) return number;
    if ((fields['supplier'] ?? '').trim().isNotEmpty) return name;
    if (isStructuredInvoice) return kind.contains('ofd') ? 'OFD' : 'XML';
    return isPdf ? 'PDF' : tr('Image');
  }

  int? get totalCents => cents(fields['total']);

  String get currencyCode => currencyCodeOf(fields);

  bool get isStructuredInvoice {
    final lowerName = name.toLowerCase();
    final lowerKind = kind.toLowerCase();
    return lowerName.endsWith('.xml') ||
        lowerName.endsWith('.ofd') ||
        lowerKind == 'application/xml' ||
        lowerKind == 'text/xml' ||
        lowerKind.contains('ofd');
  }

  factory DesktopDoc.fromJson(Map<String, dynamic> json) {
    final rawFields = json['fields'] as Map<String, dynamic>? ?? const {};
    final normalizedFields = <String, String>{
      for (final entry in rawFields.entries)
        entry.key: (entry.value ?? '').toString().trim(),
    };
    for (final key in labels.keys) {
      normalizedFields.putIfAbsent(key, () => '');
    }
    if (rawFields.containsKey('currency')) {
      normalizedFields['currency'] = canonicalCurrency(
        normalizedFields['currency'] ?? '',
      );
    }
    if (rawFields.containsKey('document_type')) {
      normalizedFields['document_type'] = normalizeDocumentType(
        normalizedFields['document_type'] ?? '',
      );
    }
    final rawPeriods = json['periods'] as Map<String, dynamic>? ?? const {};
    return DesktopDoc(
      id: (json['id'] as num).toInt(),
      digest: json['digest'] as String? ?? '',
      name: json['name'] as String? ?? '',
      kind: json['kind'] as String? ?? '',
      created: json['created'] as String? ?? '',
      status: json['status'] as String? ?? 'review',
      fields: normalizedFields,
      source: json['source'] as String? ?? '',
      pages: (json['pages'] as num?)?.toInt() ?? 0,
      detail: json['detail'] as String? ?? '',
      revision: (json['revision'] as num?)?.toInt() ?? 0,
      approved: json['approved'] as String? ?? '',
      approvedBy: json['approved_by'] as String? ?? '',
      origin: json['origin'] as String? ?? _webImportOrigin,
      raw: json['raw'] as String? ?? '',
      history: (json['history'] as List? ?? const [])
          .cast<Map<String, dynamic>>()
          .map(DocHistoryEntry.fromJson)
          .toList(),
      periods: {
        for (final entry in rawPeriods.entries)
          entry.key: entry.value.toString(),
      },
      issues: (json['issues'] as List? ?? const [])
          .map((item) => item.toString())
          .toList(),
      categoryBasis: json['category_basis'] as String? ?? '',
      categoryManual: json['category_manual'] == true,
      mismatch: json['mismatch'] == true || json['status'] == 'mismatch',
      attachments: {
        for (final entry
            in (json['attachments'] as List? ?? const []).whereType<Map>())
          if (entry['id'] is int && entry['name'] is String)
            entry['id'] as int: entry['name'] as String,
      },
      classification: DocClassification.tryParse(json['classification']),
    );
  }
}

/// Issued invoice row read from the Alibaba Cloud billing console.
class AliyunInvoiceRow {
  final String? id;
  final int page;
  final int? importedDocId;
  final bool hasPdf;
  final String number;
  final String code;
  final String ref;
  final String date;
  final String requested;
  final String buyer;
  final String seller;
  final String amount;
  final String tax;
  final String status;
  final String item;
  final String? currency;

  const AliyunInvoiceRow({
    required this.id,
    required this.page,
    required this.importedDocId,
    required this.hasPdf,
    required this.number,
    required this.code,
    required this.ref,
    required this.date,
    required this.requested,
    required this.buyer,
    required this.seller,
    required this.amount,
    required this.tax,
    required this.status,
    required this.item,
    this.currency,
  });

  String get displayAmount {
    if (amount.isEmpty) return '—';
    final code = currency;
    if (code == null || code.isEmpty) return amount;
    if (code == 'CNY') return '¥ $amount';
    return '$code $amount';
  }

  bool get selectable => id != null && id!.isNotEmpty && importedDocId == null;
  bool get recordOnly => !hasPdf;
  String get displayNumber =>
      number.isNotEmpty ? number : (ref.isNotEmpty ? ref : '—');

  factory AliyunInvoiceRow.fromJson(Map<String, dynamic> json) =>
      AliyunInvoiceRow(
        id: json['id'] as String?,
        page: (json['page'] as num?)?.toInt() ?? 1,
        importedDocId: (json['imported'] as num?)?.toInt(),
        hasPdf: json['pdf'] as bool? ?? false,
        number: json['number'] as String? ?? '',
        code: json['code'] as String? ?? '',
        ref: json['ref'] as String? ?? '',
        date: json['date'] as String? ?? '',
        requested: json['requested'] as String? ?? '',
        buyer: json['buyer'] as String? ?? '',
        seller: json['seller'] as String? ?? '',
        amount: json['amount'] as String? ?? '',
        tax: json['tax'] as String? ?? '',
        status: json['status'] as String? ?? '',
        item: json['item'] as String? ?? '',
        currency: json.containsKey('currency')
            ? canonicalCurrency('${json['currency'] ?? ''}')
            : null,
      );
}

/// Response from `/api/aliyun/invoices`.
class AliyunPageData {
  final String state;
  final int page;
  final bool hasNext;
  final String month;
  final int unknownDates;
  final List<AliyunInvoiceRow> rows;

  const AliyunPageData({
    required this.state,
    required this.page,
    required this.hasNext,
    required this.rows,
    this.month = '',
    this.unknownDates = 0,
  });

  bool get connected => state == 'records';

  factory AliyunPageData.fromJson(Map<String, dynamic> json) => AliyunPageData(
    state: json['state'] as String? ?? 'closed',
    page: (json['page'] as num?)?.toInt() ?? 1,
    hasNext: json['next'] as bool? ?? false,
    month: json['month'] as String? ?? '',
    unknownDates: (json['unknown_dates'] as num?)?.toInt() ?? 0,
    rows: (json['rows'] as List? ?? const [])
        .cast<Map<String, dynamic>>()
        .map(AliyunInvoiceRow.fromJson)
        .toList(),
  );
}

/// Detected file in the workspace delivery folder.
class IntakeRow {
  final String id;
  final String number;
  final String seller;
  final String amount;
  final String date;
  final Map<String, String> periods;
  final String status;
  final String source;
  final String? currency;

  const IntakeRow({
    required this.id,
    required this.number,
    required this.seller,
    required this.amount,
    required this.date,
    required this.periods,
    required this.status,
    required this.source,
    this.currency,
  });

  String get displayAmount {
    if (amount.isEmpty) return '—';
    final code = currency;
    if (code == null || code.isEmpty) return amount;
    if (code == 'CNY') return '¥ $amount';
    return '$code $amount';
  }

  String periodText() {
    if (periods.isEmpty) return tr('Pending confirmation');
    return periods.entries
        .map((entry) {
          final code = currency;
          if (code == null || code == 'CNY') {
            return '${entry.key} ¥${entry.value}';
          }
          if (code.isEmpty) return '${entry.key} ${entry.value}';
          return '${entry.key} $code ${entry.value}';
        })
        .join(' / ');
  }

  bool get eligible => status == 'pending' || status == 'metadata';

  factory IntakeRow.fromJson(Map<String, dynamic> json) {
    final rawPeriods = json['periods'] as Map<String, dynamic>? ?? const {};
    return IntakeRow(
      id: json['id'] as String? ?? '',
      number: json['number'] as String? ?? '',
      seller: json['seller'] as String? ?? '',
      amount: json['amount'] as String? ?? '',
      date: json['date'] as String? ?? '',
      periods: {
        for (final entry in rawPeriods.entries)
          entry.key: entry.value.toString(),
      },
      status: json['status'] as String? ?? 'pending',
      source: json['source'] as String? ?? '',
      currency: json.containsKey('currency')
          ? canonicalCurrency('${json['currency'] ?? ''}')
          : null,
    );
  }
}

/// Snapshot returned by `/api/intake`.
class IntakeDirectoryData {
  final String path;
  final List<IntakeRow> rows;
  final List<String> warnings;

  const IntakeDirectoryData({
    required this.path,
    required this.rows,
    required this.warnings,
  });

  factory IntakeDirectoryData.fromJson(Map<String, dynamic> json) =>
      IntakeDirectoryData(
        path: json['path'] as String? ?? '',
        rows: (json['rows'] as List? ?? const [])
            .cast<Map<String, dynamic>>()
            .map(IntakeRow.fromJson)
            .toList(),
        warnings: (json['warnings'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
      );
}

/// Paired phone device entry from `/api/devices`.
class PairedDevice {
  final int id;
  final String name;
  final String created;
  final int? ownerUserId;
  final String ownerEmail;

  const PairedDevice({
    required this.id,
    required this.name,
    required this.created,
    this.ownerUserId,
    this.ownerEmail = '',
  });

  factory PairedDevice.fromJson(Map<String, dynamic> json) => PairedDevice(
    id: (json['id'] as num).toInt(),
    name: json['name'] as String? ?? '',
    created: json['created'] as String? ?? '',
    ownerUserId: (json['owner_user_id'] as num?)?.toInt(),
    ownerEmail: json['owner_email'] as String? ?? '',
  );
}

/// Active single-use pairing QR invitation from `POST /api/devices/invite`.
class PhoneInvitation {
  final String id;
  final String address;
  final String pin;
  final String code;
  final int expiresIn;
  final String link;
  final String qrImage;
  final int? ownerUserId;
  final String ownerEmail;

  const PhoneInvitation({
    required this.id,
    required this.address,
    required this.pin,
    required this.code,
    required this.expiresIn,
    required this.link,
    required this.qrImage,
    this.ownerUserId,
    this.ownerEmail = '',
  });

  String get formattedCode {
    final full = (pin + code).toUpperCase();
    return RegExp('.{1,4}').allMatches(full).map((m) => m[0]!).join('-');
  }

  factory PhoneInvitation.fromJson(Map<String, dynamic> json) =>
      PhoneInvitation(
        id: json['id'] as String? ?? '',
        address: json['address'] as String? ?? '',
        pin: json['pin'] as String? ?? '',
        code: json['code'] as String? ?? '',
        expiresIn: (json['expires_in'] as num?)?.toInt() ?? 300,
        link: json['link'] as String? ?? '',
        qrImage: json['qr_image'] as String? ?? '',
        ownerUserId: (json['owner_user_id'] as num?)?.toInt(),
        ownerEmail: json['owner_email'] as String? ?? '',
      );
}

/// Devices status snapshot returned by `/api/devices`.
class DevicesData {
  final String address;
  final String invitationId;
  final String invitationStatus;
  final List<PairedDevice> devices;

  const DevicesData({
    required this.address,
    required this.invitationId,
    required this.invitationStatus,
    required this.devices,
  });

  factory DevicesData.fromJson(Map<String, dynamic> json) {
    final inv = json['invitation'] as Map<String, dynamic>? ?? const {};
    return DevicesData(
      address: json['address'] as String? ?? '',
      invitationId: inv['id'] as String? ?? '',
      invitationStatus: inv['status'] as String? ?? 'idle',
      devices: (json['devices'] as List? ?? const [])
          .cast<Map<String, dynamic>>()
          .map(PairedDevice.fromJson)
          .toList(),
    );
  }
}

/// One document's Odoo vendor-bill result from `GET` or `POST /api/odoo/vendor-bills`.
///
/// The desktop client never sees the server-side API key. [retry] is the only
/// signal that another send is allowed.
class OdooVendorBillResult {
  static const retryStates = {
    'failed',
    'claimed',
    'uncertain',
    'pending',
    'unverified',
    'none',
  };

  final int docId;
  final bool ok;
  final String state;
  final int? remoteId;
  final bool retry;
  final String detail;

  const OdooVendorBillResult({
    required this.docId,
    required this.ok,
    required this.state,
    required this.remoteId,
    required this.retry,
    required this.detail,
  });

  bool get needsAttention =>
      state == 'failed' ||
      state == 'diverged' ||
      state == 'uncertain' ||
      state == 'cancelled';

  /// Short ledger label. Draft numbers stay visible after reload.
  String get headline {
    if (state == 'created' && remoteId != null) {
      return tr('Draft #{0}', [remoteId]);
    }
    if (detail.isNotEmpty) return serviceLabel(detail);
    if (remoteId != null) return '#$remoteId';
    return tr('Not sent to Odoo yet.');
  }

  factory OdooVendorBillResult.fromJson(Map<String, dynamic> json) {
    final state = (json['state'] as String?)?.trim();
    final normalized = state == null || state.isEmpty ? 'failed' : state;
    final remoteId = _positiveInt(json['remote_id']);
    final retryValue = json['retry'];
    return OdooVendorBillResult(
      docId: (json['doc_id'] as num).toInt(),
      ok: json['ok'] == true,
      state: normalized,
      remoteId: remoteId,
      retry: retryValue is bool ? retryValue : retryStates.contains(normalized),
      detail: (json['detail'] as String? ?? '').trim(),
    );
  }

  static List<OdooVendorBillResult> listFromJson(Object? body) {
    if (body is! Map) return const [];
    final raw = body['results'];
    if (raw is! List) return const [];
    final parsed = <OdooVendorBillResult>[];
    for (final item in raw) {
      if (item is! Map) continue;
      try {
        parsed.add(
          OdooVendorBillResult.fromJson(Map<String, dynamic>.from(item)),
        );
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    return parsed;
  }

  static int? _positiveInt(Object? value) {
    if (value is int) return value > 0 ? value : null;
    if (value is num && value > 0 && value == value.roundToDouble()) {
      return value.toInt();
    }
    return null;
  }
}

/// Pending invoice that cannot be approved as it stands.
class ReviewQueueItem {
  final int id;
  final int revision;
  final List<String> kinds;
  final List<String> issues;

  const ReviewQueueItem({
    required this.id,
    required this.revision,
    this.kinds = const [],
    this.issues = const [],
  });
}

class ReviewQueueData {
  /// Display order of the kind chips.
  static const kindOrder = [
    'failed',
    'attribution',
    'duplicate',
    'amount',
    'missing',
    'kind',
    'other',
  ];

  final List<ReviewQueueItem> items;
  final Map<String, int> counts;

  const ReviewQueueData({this.items = const [], this.counts = const {}});

  factory ReviewQueueData.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final rawCounts = json['counts'];
    List<String> strings(Object? raw) => [
      if (raw is List)
        for (final item in raw) item.toString(),
    ];
    return ReviewQueueData(
      items: [
        if (rawItems is List)
          for (final item in rawItems)
            if (item is Map && item['id'] is num)
              ReviewQueueItem(
                id: (item['id'] as num).toInt(),
                revision: item['revision'] is num
                    ? (item['revision'] as num).toInt()
                    : 0,
                kinds: strings(item['kinds']),
                issues: strings(item['issues']),
              ),
      ],
      counts: {
        if (rawCounts is Map)
          for (final entry in rawCounts.entries)
            if (entry.value is num)
              entry.key.toString(): (entry.value as num).toInt(),
      },
    );
  }

  List<ReviewQueueItem> itemsOfKind(String kind) => [
    for (final item in items)
      if (item.kinds.contains(kind)) item,
  ];
}

Map<String, String> get reviewQueueKindNames => {
  'failed': tr('Recognition failed'),
  'attribution': tr('Assignment conflict'),
  'duplicate': tr('Possible duplicate'),
  'amount': tr('Amount mismatch'),
  'missing': tr('Missing fields'),
  'kind': tr('Bill type'),
  'other': tr('Other'),
};

/// Status display labels matching the web workbench.
Map<String, String> get desktopStatusNames => {
  'processing': tr('Recognizing'),
  'review': tr('Pending review'),
  'failed': tr('Manual action required'),
  'approved': tr('Reviewed'),
};

Map<String, String> get intakeStatusNames => {
  'pending': tr('Pending import'),
  'imported': tr('Imported'),
  'metadata': tr('Billing periods can be added'),
  'conflict': tr('Needs verification'),
};

Map<String, String> get importOutcomeNames => {
  'imported': tr('Imported'),
  'duplicate': tr('Duplicate, no new document'),
  'metadata': tr('Billing periods added'),
  'unsupported': tr('Currently unsupported'),
  'out_of_scope': tr('Imported, outside your assigned scope'),
  'error': tr('Failed'),
};

String importOutcomeLabel(String? result) =>
    importOutcomeNames[result] ?? tr('Failed');

Map<String, String> get inviteStatusNames => {
  'pending': tr('Pending activation'),
  'used': tr('Activated'),
  'expired': tr('Expired'),
  'revoked': tr('Revoked'),
};

String formatTimestamp(String? iso) {
  if (iso == null || iso.isEmpty) return '—';
  final dt = DateTime.tryParse(iso)?.toLocal();
  if (dt == null) return iso.replaceFirst('T', ' ').split('.').first;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
}

/// Mailbox provider preset matching `static/mail.js`.
class MailPreset {
  final String key;
  final String name;
  final String host;
  final int port;
  final bool unsupported;

  const MailPreset(
    this.key,
    this.name,
    this.host, {
    this.port = 993,
    this.unsupported = false,
  });
}

List<MailPreset> get mailPresets => [
  MailPreset('exmail', tr('Tencent Business Mail'), 'imap.exmail.qq.com'),
  MailPreset('qq', tr('QQ Mail'), 'imap.qq.com'),
  MailPreset('163', tr('NetEase 163 Mail'), 'imap.163.com'),
  MailPreset('126', tr('NetEase 126 Mail'), 'imap.126.com'),
  MailPreset('aliyun', tr('Alibaba Mail'), 'imap.qiye.aliyun.com'),
  MailPreset('qiye163', tr('NetEase Enterprise Mail'), 'imap.qiye.163.com'),
  const MailPreset('gmail', 'Gmail / Google Workspace', 'imap.gmail.com'),
  MailPreset(
    'microsoft',
    tr('Microsoft 365 / Outlook (currently unsupported)'),
    '',
    unsupported: true,
  ),
  MailPreset('custom', tr('Other email provider'), ''),
];

String get mailAuthCodeNote => tr(
  'These providers require an authorization code instead of your webmail password. Enable IMAP in your webmail settings, then generate an authorization code.',
);
String get mailGmailNote => tr(
  'For Gmail, enable two-step verification, then generate a 16-character password under Security → App passwords in your Google Account. Enter it as the authorization code. Google Workspace administrators must allow app passwords. In mainland China, your device needs network access to Google to use Gmail.',
);
String get mailOAuthNote => tr(
  'Microsoft 365 and Outlook require OAuth sign-in, which Billdesk does not currently support.',
);
String get mailLinkNote => tr(
  'If no attachment is imported, Billdesk can download invoices from this mailbox’s trusted HTTPS hosts. Include redirect hosts too. For pages requiring sign-in, a code or scripts, download and upload manually.',
);

String mailPresetForHost(String host) {
  final clean = host.trim().toLowerCase();
  if (clean.isEmpty) return 'exmail';
  for (final preset in mailPresets) {
    if (preset.host.isNotEmpty && preset.host == clean) return preset.key;
  }
  return 'custom';
}

String mailPresetNote(String key) => switch (key) {
  'microsoft' => mailOAuthNote,
  'gmail' => mailGmailNote,
  _ => mailAuthCodeNote,
};

String mailResultText(String result, String reason) => switch (result) {
  'imported' => tr('Imported'),
  'duplicate' => tr('Duplicate, no new document'),
  'skipped' => reason.isEmpty ? tr('Skipped') : tr('Skipped: {0}', [reason]),
  _ => reason.isEmpty ? tr('Failed') : tr('Import failed: {0}', [reason]),
};

/// Keeps the sender-side clock time, as the web workbench does.
String formatMailTime(String value) {
  final match = RegExp(r'^(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2})').firstMatch(value);
  return match == null ? value : '${match.group(1)} ${match.group(2)}';
}

int _int(Object? value, int fallback) =>
    value is int ? value : int.tryParse('${value ?? ''}') ?? fallback;

/// The server only reports whether an authorization code is saved.
class MailSettings {
  final int id;
  final String name;
  final String host;
  final int port;
  final String username;
  final String folder;
  final String linkHosts;
  final String linkSenders;
  final bool enabled;
  final int intervalMinutes;
  final int lookbackDays;
  final bool hasPassword;

  const MailSettings({
    this.id = 0,
    this.name = '',
    this.host = '',
    this.port = 993,
    this.username = '',
    this.folder = 'INBOX',
    this.linkHosts = '',
    this.linkSenders = '',
    this.enabled = false,
    this.intervalMinutes = 10,
    this.lookbackDays = 30,
    this.hasPassword = false,
  });

  factory MailSettings.fromJson(Map<String, dynamic> json) => MailSettings(
    id: _int(json['id'], 0),
    name: json['name'] as String? ?? '',
    host: json['host'] as String? ?? '',
    port: _int(json['port'], 993),
    username: json['username'] as String? ?? '',
    folder: json['folder'] as String? ?? 'INBOX',
    linkHosts: json['link_hosts'] as String? ?? '',
    linkSenders: json['link_senders'] as String? ?? '',
    enabled: json['enabled'] == true,
    intervalMinutes: _int(json['interval_minutes'], 10),
    lookbackDays: _int(json['lookback_days'], 30),
    hasPassword: json['has_password'] == true,
  );

  String get label => name.isEmpty ? username : name;

  Map<String, Object?> toJson() => {
    'name': name,
    'host': host,
    'port': port,
    'username': username,
    'folder': folder,
    if (linkHosts.isNotEmpty) 'link_hosts': linkHosts,
    if (linkSenders.isNotEmpty) 'link_senders': linkSenders,
    'enabled': enabled,
    'interval_minutes': intervalMinutes,
    'lookback_days': lookbackDays,
  };
}

/// A single fetch or the aggregate with one result per mailbox.
class MailSyncResult {
  final int id;
  final String error;
  final int failedAccounts;
  final List<MailSyncResult> results;
  final int messages;
  final int imported;
  final int duplicate;
  final int skipped;
  final int failed;
  final bool more;

  const MailSyncResult({
    this.id = 0,
    this.error = '',
    this.failedAccounts = 0,
    this.results = const [],
    this.messages = 0,
    this.imported = 0,
    this.duplicate = 0,
    this.skipped = 0,
    this.failed = 0,
    this.more = false,
  });

  factory MailSyncResult.fromJson(Map<String, dynamic> json) => MailSyncResult(
    id: _int(json['id'], 0),
    error: json['error'] as String? ?? '',
    failedAccounts: _int(json['failed_accounts'], 0),
    results: (json['results'] as List? ?? const [])
        .cast<Map<String, dynamic>>()
        .map(MailSyncResult.fromJson)
        .toList(),
    messages: _int(json['messages'], 0),
    imported: _int(json['imported'], 0),
    duplicate: _int(json['duplicate'], 0),
    skipped: _int(json['skipped'], 0),
    failed: _int(json['failed'], 0),
    more: json['more'] == true,
  );

  String get summary {
    if (error.isNotEmpty) return error;
    if (failedAccounts > 0) {
      final failures = tr('Mailboxes that failed to sync: {0}.', [
        failedAccounts,
      ]);
      return messages == 0 ? failures : '$counts $failures';
    }
    return counts;
  }

  String get counts {
    if (messages == 0) return tr('No new emails.');
    final parts = [
      if (imported > 0) tr('Sent for review: {0}', [imported]),
      if (duplicate > 0) tr('Duplicate invoices skipped: {0}', [duplicate]),
      if (skipped > 0) tr('Items skipped: {0}', [skipped]),
      if (failed > 0) tr('Items failed: {0}', [failed]),
    ];
    var text = parts.isEmpty
        ? tr('Emails checked: {0}.', [messages])
        : tr('Emails checked: {0}. {1}.', [messages, parts.join(tr(', '))]);
    if (more) text = tr('{0} More emails remain. Sync again later.', [text]);
    return text;
  }
}

/// One attachment decision from the mailbox intake log.
class MailLogEntry {
  final int accountId;
  final String mailbox;
  final int id;
  final String created;
  final String sent;
  final String sender;
  final String subject;
  final String filename;
  final String result;
  final String reason;
  final int? doc;

  const MailLogEntry({
    this.accountId = 0,
    this.mailbox = '',
    required this.id,
    this.created = '',
    this.sent = '',
    this.sender = '',
    this.subject = '',
    this.filename = '',
    required this.result,
    this.reason = '',
    this.doc,
  });

  factory MailLogEntry.fromJson(Map<String, dynamic> json) => MailLogEntry(
    accountId: _int(json['account_id'], 0),
    mailbox: json['mailbox'] as String? ?? '',
    id: _int(json['id'], 0),
    created: json['created'] as String? ?? '',
    sent: json['sent'] as String? ?? '',
    sender: json['sender'] as String? ?? '',
    subject: json['subject'] as String? ?? '',
    filename: json['filename'] as String? ?? '',
    result: json['result'] as String? ?? 'failed',
    reason: json['reason'] as String? ?? '',
    doc: json['doc'] as int?,
  );

  String get time => formatMailTime(sent.isNotEmpty ? sent : created);
  String get resultText => mailResultText(result, reason);
}

/// Mailbox intake status from `/api/mail/status`, visible to every member.
class MailStatus {
  final int id;
  final String name;
  // Older servers omit accounts. An empty list supports creating the first mailbox.
  final List<MailStatus>? accounts;
  final bool configured;
  final bool enabled;
  final String address;
  final String folder;
  final int intervalMinutes;
  final bool running;
  final String lastAttempt;
  final String lastSync;
  final MailSyncResult? lastResult;
  final String lastError;
  final List<MailLogEntry> log;

  const MailStatus({
    this.id = 0,
    this.name = '',
    this.accounts,
    this.configured = false,
    this.enabled = false,
    this.address = '',
    this.folder = 'INBOX',
    this.intervalMinutes = 10,
    this.running = false,
    this.lastAttempt = '',
    this.lastSync = '',
    this.lastResult,
    this.lastError = '',
    this.log = const [],
  });

  factory MailStatus.fromJson(Map<String, dynamic> json) => MailStatus(
    id: _int(json['id'], 0),
    name: json['name'] as String? ?? '',
    accounts: (json['accounts'] as List?)
        ?.cast<Map<String, dynamic>>()
        .map(MailStatus.fromJson)
        .toList(),
    configured: json['configured'] == true,
    enabled: json['enabled'] == true,
    address: json['address'] as String? ?? '',
    folder: json['folder'] as String? ?? 'INBOX',
    intervalMinutes: _int(json['interval_minutes'], 10),
    running: json['running'] == true,
    lastAttempt: json['last_attempt'] as String? ?? '',
    lastSync: json['last_sync'] as String? ?? '',
    lastResult: json['last_result'] is Map<String, dynamic>
        ? MailSyncResult.fromJson(json['last_result'] as Map<String, dynamic>)
        : null,
    lastError: json['last_error'] as String? ?? '',
    log: (json['log'] as List? ?? const [])
        .cast<Map<String, dynamic>>()
        .map(MailLogEntry.fromJson)
        .toList(),
  );

  String get label => name.isEmpty ? address : name;

  String get schedule => [
    enabled
        ? tr('Sync every {0} minutes', [intervalMinutes])
        : tr('Automatic sync off'),
    if (lastSync.isNotEmpty) tr('Last sync: {0}', [formatMailTime(lastSync)]),
  ].join(' · ');

  String get line {
    if (!configured) return tr('No invoice mailbox configured.');
    return [
      tr('Invoice mailbox: {0}', [
        name.isEmpty || name == address ? address : '$name · $address',
      ]),
      if (id > 0 && folder != 'INBOX') folder,
      schedule,
    ].join(' · ');
  }
}

const desktopPartyFields = {
  'supplier': 'Supplier',
  'supplier_tax_id': 'Supplier tax ID',
  'buyer': 'Buyer',
  'buyer_tax_id': 'Buyer tax ID',
};

const desktopOptionalAmounts = {
  'subtotal': 'Subtotal before tax',
  'paid': 'Amount paid',
  'balance': 'Outstanding balance',
};

// ---- AI fill ----

const aiFillableKeys = [
  'supplier',
  'supplier_tax_id',
  'buyer',
  'buyer_tax_id',
  'date',
  'number',
  'item',
  'subtotal',
  'tax',
  'total',
  'currency',
  'category',
];
String get aiKeyNote => tr(
  'Copy the workspace API key and endpoint from the Alibaba Cloud Model Studio console. Both must be in the same region.',
);
String get aiPrivacyNote => tr(
  'AI fill sends the text recognized on this invoice to the model provider.',
);
String get aiModelHint => tr('Common models: qwen-plus, qwen-max, qwen-turbo');

/// One model service preset from `/api/ai/settings`.
class AiProvider {
  final String key;
  final String name;
  final String baseUrl;
  final String model;
  final String visionModel;

  const AiProvider({
    required this.key,
    required this.name,
    this.baseUrl = '',
    this.model = '',
    this.visionModel = '',
  });

  factory AiProvider.fromJson(Map<String, dynamic> json) => AiProvider(
    key: json['key'] as String? ?? '',
    name: json['name'] as String? ?? '',
    baseUrl: json['base_url'] as String? ?? '',
    model: json['model'] as String? ?? '',
    visionModel: json['vision_model'] as String? ?? '',
  );
}

/// Admin view of the model settings. The API key itself is never returned.
class AiSettings {
  final String provider;
  final String baseUrl;
  final String model;
  final String visionModel;
  final bool enabled;
  final bool hasApiKey;
  final List<AiProvider> providers;

  const AiSettings({
    this.provider = 'bailian',
    this.baseUrl = '',
    this.model = '',
    this.visionModel = '',
    this.enabled = false,
    this.hasApiKey = false,
    this.providers = const [],
  });

  factory AiSettings.fromJson(Map<String, dynamic> json) => AiSettings(
    provider: json['provider'] as String? ?? 'bailian',
    baseUrl: json['base_url'] as String? ?? '',
    model: json['model'] as String? ?? '',
    visionModel: json['vision_model'] as String? ?? '',
    enabled: json['enabled'] == true,
    hasApiKey: json['has_api_key'] == true,
    providers: (json['providers'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(AiProvider.fromJson)
        .toList(),
  );
}

/// Whether reviewers can use AI fill, from `/api/ai/status`.
class AiStatus {
  final bool enabled;
  final String label;
  final VisionTarget? vision;

  const AiStatus({this.enabled = false, this.label = '', this.vision});

  static const off = AiStatus();

  factory AiStatus.fromJson(Map<String, dynamic> json) => AiStatus(
    enabled: json['enabled'] == true,
    label: json['label'] as String? ?? '',
    vision: VisionTarget.fromJson(json['vision']),
  );
}

class VisionTarget {
  final String host;
  final String model;
  final String target;

  const VisionTarget(this.host, this.model, this.target);

  static VisionTarget? fromJson(Object? value) {
    if (value case {
      'host': String host,
      'model': String model,
      'target': String target,
    }) {
      if (host.isNotEmpty && model.isNotEmpty && target.isNotEmpty) {
        return VisionTarget(host, model, target);
      }
    }
    return null;
  }
}

class VisionComparison {
  final String field;
  final String ocr;
  final String vision;
  final bool different;

  const VisionComparison(this.field, this.ocr, this.vision, this.different);

  factory VisionComparison.fromJson(Map<String, dynamic> json) =>
      VisionComparison(
        json['field'] as String,
        json['ocr'] as String,
        json['vision'] as String,
        json['different'] == true,
      );
}

/// Model proposals for blank fields. Nothing is saved by the server.
Map<String, String> get expenseKindLabels => {
  '': tr('Company expense'),
  'personal': tr('Issued to an individual'),
  'advance': tr('Paid by employee'),
  'personal_advance': tr('Issued to and paid by an individual'),
  'pending': tr('Unassigned expense'),
};

bool expenseRequiresAdvance(String kind) =>
    kind == 'advance' || kind == 'personal_advance';

class AiFillResult {
  final Map<String, String> fields;
  final Map<String, String> evidence;
  final List<String> rejected;
  final String label;
  final List<Map<String, String>> companySuggestions;
  final List<Map<String, String>> anomalies;

  const AiFillResult({
    this.fields = const {},
    this.evidence = const {},
    this.rejected = const [],
    this.label = '',
    this.companySuggestions = const [],
    this.anomalies = const [],
  });

  factory AiFillResult.fromJson(Map<String, dynamic> json) {
    Map<String, String> strings(Object? raw) => {
      if (raw is Map)
        for (final entry in raw.entries) '${entry.key}': '${entry.value ?? ''}',
    };
    List<Map<String, String>> rows(Object? raw) => [
      if (raw is List)
        for (final item in raw)
          if (item is Map) strings(item),
    ];
    return AiFillResult(
      fields: strings(json['fields']),
      evidence: strings(json['evidence']),
      companySuggestions: rows(json['company_suggestions']),
      anomalies: rows(json['anomalies']),
      rejected: (json['rejected'] as List? ?? const [])
          .map((item) => '$item')
          .toList(),
      label: json['label'] as String? ?? '',
    );
  }

  String message(int applied) {
    final name = label.trim().isEmpty ? 'AI' : label.trim();
    final text = applied > 0
        ? tr('{0} filled {1} blank fields. Check them against the original.', [
            name,
            applied,
          ])
        : companySuggestions.isNotEmpty || anomalies.isNotEmpty
        ? tr('Check the invoice analysis results.')
        : tr('No fields could be filled.');
    return rejected.isEmpty
        ? text
        : tr(
            '{0} Additional results discarded for mismatching the original: {1}.',
            [text, rejected.length],
          );
  }
}

/// Fillable keys whose input is present in [values] and still blank.
List<String> aiBlankKeys(Map<String, String> values) => [
  for (final key in aiFillableKeys)
    if (values.containsKey(key) && values[key]!.trim().isEmpty) key,
];

/// Keys of [result] that may go into [values]: still blank, non-empty, and for
/// category one of [categoryList].
List<String> aiApplicableKeys(
  Map<String, String> values,
  AiFillResult result,
  List<String> categoryList,
) => [
  for (final entry in result.fields.entries)
    if (aiFillableKeys.contains(entry.key) &&
        values.containsKey(entry.key) &&
        values[entry.key]!.trim().isEmpty &&
        entry.value.trim().isNotEmpty &&
        (entry.key != 'category' || categoryList.contains(entry.value.trim())))
      entry.key,
];
