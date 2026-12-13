import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../l10n.dart';

import '../client_ledger.dart';
import 'desktop_dashboard.dart';
import 'desktop_models.dart';
import 'desktop_monthly_export.dart';

/// Category suggestion returned by the local rules, with the optional on-box model.
class FieldSuggestion {
  final Map<String, String> fields;
  final String category;
  final bool manual;
  final String basis;

  const FieldSuggestion({
    required this.fields,
    required this.category,
    required this.manual,
    required this.basis,
  });
}

/// Structured error raised by [DesktopApiClient] with HTTP status and localized message.
class DesktopApiException implements Exception {
  final int statusCode;
  final String message;

  const DesktopApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

/// Raised when an in-flight response arrives after switching workspaces or signing out.
class DesktopStaleWorkspaceException extends DesktopApiException {
  DesktopStaleWorkspaceException()
    : super(
        0,
        tr(
          'The workspace or session changed. The previous response was ignored.',
        ),
      );
}

/// Persists desktop member session cookies privately per workspace origin.
abstract class DesktopSessionStore {
  Future<String?> loadSessionCookie(Uri origin);
  Future<void> saveSessionCookie(Uri origin, String? cookie);
}

/// File-backed session store under application support with owner-only permissions.
class FileDesktopSessionStore implements DesktopSessionStore {
  final Future<Directory> Function()? baseDirProvider;

  FileDesktopSessionStore({this.baseDirProvider});

  Future<File> _storeFile() async {
    final base =
        await (baseDirProvider?.call() ?? getApplicationSupportDirectory());
    final dir = await Directory(
      p.join(base.path, 'billdesk-desktop'),
    ).create(recursive: true);
    return File(p.join(dir.path, 'sessions.json'));
  }

  static String _originKey(Uri origin) =>
      '${origin.scheme}://${origin.host}:${origin.port}';

  Future<Map<String, String>> _readAll() async {
    final file = await _storeFile();
    if (!await file.exists()) return {};
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        return {
          for (final entry in decoded.entries)
            if (entry.key is String && entry.value is String)
              entry.key as String: entry.value as String,
        };
      }
    } catch (_) {
      // Ignore corrupt session cache; user simply signs in again.
    }
    return {};
  }

  Future<void> _writeAll(Map<String, String> values) async {
    final file = await _storeFile();
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(values), flush: true);
    if (!Platform.isWindows) {
      try {
        await Process.run('chmod', ['600', tmp.path]);
      } catch (_) {
        // Best-effort permission tightening.
      }
    }
    await tmp.rename(file.path);
  }

  @override
  Future<String?> loadSessionCookie(Uri origin) async {
    final all = await _readAll();
    final token = all[_originKey(origin)];
    return (token == null || token.isEmpty) ? null : token;
  }

  @override
  Future<void> saveSessionCookie(Uri origin, String? cookie) async {
    final all = await _readAll();
    final key = _originKey(origin);
    if (cookie == null || cookie.isEmpty) {
      all.remove(key);
    } else {
      all[key] = cookie;
    }
    await _writeAll(all);
  }
}

/// In-memory session store for tests and ephemeral sessions.
class MemoryDesktopSessionStore implements DesktopSessionStore {
  final Map<String, String> _tokens = {};

  static String _key(Uri origin) =>
      '${origin.scheme}://${origin.host}:${origin.port}';

  @override
  Future<String?> loadSessionCookie(Uri origin) async => _tokens[_key(origin)];

  @override
  Future<void> saveSessionCookie(Uri origin, String? cookie) async {
    if (cookie == null || cookie.isEmpty) {
      _tokens.remove(_key(origin));
    } else {
      _tokens[_key(origin)] = cookie;
    }
  }
}

/// HTTP client speaking the existing Billdesk member session protocol (`billdesk_session`).
///
/// Never uses mobile device tokens (`/api/pair` or port 8877); all desktop actions use
/// member/admin sessions authenticated through `/api/auth/*`.
class DesktopApiClient {
  static const sessionCookieName = 'billdesk_session';

  Uri _baseUri;
  final DesktopSessionStore sessionStore;
  final void Function(String reason)? onUnauthorized;

  String? _sessionCookie;
  bool _loadedFromStore = false;
  int _epoch = 0;

  DesktopApiClient({
    required Uri baseUri,
    DesktopSessionStore? sessionStore,
    this.onUnauthorized,
  }) : _baseUri = _normalizeBase(baseUri),
       sessionStore = sessionStore ?? FileDesktopSessionStore();

  Uri get baseUri => _baseUri;

  String? get sessionCookie => _sessionCookie;

  int get epoch => _epoch;

  static Uri _normalizeBase(Uri uri) => Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80),
  );

  static bool isLoopbackHost(String host) =>
      host == '127.0.0.1' || host == 'localhost' || host == '::1';

  Future<void> setBaseUri(Uri next) async {
    final normalized = _normalizeBase(next);
    _epoch++;
    _baseUri = normalized;
    _loadedFromStore = false;
    _sessionCookie = null;
    await restoreSession();
  }

  Future<void> restoreSession() async {
    if (_loadedFromStore) return;
    final targetOrigin = _baseUri;
    final targetEpoch = _epoch;
    final loaded = await sessionStore.loadSessionCookie(targetOrigin);
    if (_epoch != targetEpoch || _baseUri != targetOrigin) return;
    _sessionCookie = loaded;
    _loadedFromStore = true;
  }

  Future<void> clearLocalSession() async {
    final targetOrigin = _baseUri;
    _epoch++;
    _sessionCookie = null;
    _loadedFromStore = true;
    await sessionStore.saveSessionCookie(targetOrigin, null);
  }

  IOClient _newClient(Uri origin) {
    final io = HttpClient();
    io.connectionTimeout = const Duration(seconds: 10);
    if (isLoopbackHost(origin.host)) {
      io.findProxy = (_) => 'DIRECT';
    }
    return IOClient(io);
  }

  Future<void> _captureSessionCookie(
    http.BaseResponse response, {
    required Uri requestOrigin,
    required int requestEpoch,
  }) async {
    if (_epoch != requestEpoch || _baseUri != requestOrigin) {
      return;
    }
    final rawSetCookie = response.headers['set-cookie'];
    if (rawSetCookie == null || rawSetCookie.isEmpty) return;
    final match = RegExp(
      '(?:^|,\\s*)$sessionCookieName=([^;]*)',
    ).firstMatch(rawSetCookie);
    if (match == null) return;
    final value = match.group(1)?.trim() ?? '';
    final cleared =
        value.isEmpty ||
        rawSetCookie.toLowerCase().contains('max-age=0') ||
        value == '""';
    if (_epoch != requestEpoch || _baseUri != requestOrigin) {
      return;
    }
    _sessionCookie = cleared ? null : value;
    _loadedFromStore = true;
    await sessionStore.saveSessionCookie(requestOrigin, _sessionCookie);
  }

  Future<http.Response> _send(
    http.BaseRequest Function(Uri origin) buildRequest, {
    bool skipAuthReset = false,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final requestOrigin = _baseUri;
    final requestEpoch = _epoch;
    await restoreSession();
    if (_epoch != requestEpoch || _baseUri != requestOrigin) {
      throw DesktopStaleWorkspaceException();
    }
    final request = buildRequest(requestOrigin);
    request.headers['Accept-Language'] = appLocale.value.toLanguageTag();
    request.followRedirects = false;
    final cookieAtSend = _sessionCookie;
    if (cookieAtSend != null && cookieAtSend.isNotEmpty) {
      request.headers['Cookie'] = '$sessionCookieName=$cookieAtSend';
    }
    final client = _newClient(requestOrigin);
    try {
      final streamed = await client.send(request).timeout(timeout);
      final response = await http.Response.fromStream(
        streamed,
      ).timeout(timeout);
      if (_epoch != requestEpoch || _baseUri != requestOrigin) {
        throw DesktopStaleWorkspaceException();
      }
      await _captureSessionCookie(
        response,
        requestOrigin: requestOrigin,
        requestEpoch: requestEpoch,
      );
      if (_epoch != requestEpoch || _baseUri != requestOrigin) {
        throw DesktopStaleWorkspaceException();
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        var message = tr('Request failed ({0})', [response.statusCode]);
        try {
          final parsed = jsonDecode(utf8.decode(response.bodyBytes));
          if (parsed is Map && parsed['detail'] is String) {
            message = parsed['detail'] as String;
          }
        } on FormatException {
          // Keep generic error when body is not JSON.
        }
        if (response.statusCode == 401 && !skipAuthReset) {
          if (_epoch == requestEpoch && _baseUri == requestOrigin) {
            await clearLocalSession();
            onUnauthorized?.call(
              tr('Session expired or account disabled. Please sign in again.'),
            );
          }
        }
        throw DesktopApiException(response.statusCode, message);
      }
      return response;
    } on DesktopApiException {
      rethrow;
    } on TimeoutException {
      throw DesktopApiException(
        0,
        tr('Connection timed out. Check the local service.'),
      );
    } on SocketException {
      throw DesktopApiException(
        0,
        tr('Cannot connect. Check the service or workspace URL.'),
      );
    } on HandshakeException {
      throw DesktopApiException(
        0,
        tr(
          'HTTPS verification failed. Check that this device trusts the workspace certificate.',
        ),
      );
    } catch (err) {
      throw DesktopApiException(0, tr('Workspace request failed: {0}', [err]));
    } finally {
      client.close();
    }
  }

  Future<dynamic> _getJson(
    String path, {
    bool skipAuthReset = false,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final response = await _send(
      (origin) => http.Request('GET', origin.resolve(path)),
      skipAuthReset: skipAuthReset,
      timeout: timeout,
    );
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<dynamic> _jsonRequest(
    String method,
    String path, {
    Object? body,
    bool skipAuthReset = false,
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final response = await _send(
      (origin) {
        final request = http.Request(method, origin.resolve(path));
        if (body != null) {
          request.headers['Content-Type'] = 'application/json';
          request.body = jsonEncode(body);
        }
        return request;
      },
      skipAuthReset: skipAuthReset,
      timeout: timeout,
    );
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  // ---- Auth & Member APIs ----

  Future<AuthStatus> authStatus() async {
    final json = await _getJson(
      '/api/auth/status',
      skipAuthReset: true,
      timeout: const Duration(seconds: 8),
    );
    return AuthStatus.fromJson(json as Map<String, dynamic>);
  }

  Future<AuthStatus> setupAdmin({
    required String bootstrapToken,
    required String email,
    required String password,
  }) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/auth/setup',
              body: {
                'bootstrap_token': bootstrapToken,
                'email': email,
                'password': password,
              },
              skipAuthReset: true,
            )
            as Map<String, dynamic>;
    return AuthStatus.fromJson({
      'initialized': true,
      'authenticated': true,
      'user': json['user'],
      'workspace': json['workspace'],
    });
  }

  Future<AuthStatus> login({
    required String email,
    required String password,
  }) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/auth/login',
              body: {'email': email, 'password': password},
              skipAuthReset: true,
            )
            as Map<String, dynamic>;
    return AuthStatus.fromJson({
      'initialized': true,
      'authenticated': true,
      'user': json['user'],
      'workspace': json['workspace'],
    });
  }

  Future<void> logout() async {
    try {
      await _jsonRequest('POST', '/api/auth/logout', skipAuthReset: true);
    } finally {
      await clearLocalSession();
    }
  }

  Future<InvitePreview> inspectInvite(String token) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/auth/invite/inspect',
              body: {'token': token},
              skipAuthReset: true,
            )
            as Map<String, dynamic>;
    return InvitePreview.fromJson(json);
  }

  Future<AuthStatus> activateInvite({
    required String token,
    required String password,
  }) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/auth/invite/activate',
              body: {'token': token, 'password': password},
              skipAuthReset: true,
            )
            as Map<String, dynamic>;
    return AuthStatus.fromJson({
      'initialized': true,
      'authenticated': true,
      'user': json['user'],
      'workspace': json['workspace'],
    });
  }

  Future<DesktopSettingsStatus> settingsStatus() async {
    final json = await _getJson('/api/admin/settings/status');
    return DesktopSettingsStatus.fromJson(json as Map<String, dynamic>);
  }

  Future<Map<String, dynamic>> ledgerBackups() async =>
      await _getJson('/api/admin/backups') as Map<String, dynamic>;

  Future<void> createLedgerBackup() async {
    await _jsonRequest(
      'POST',
      '/api/admin/backups',
      timeout: const Duration(minutes: 10),
    );
  }

  Future<void> restoreLedger(String id) async {
    await _jsonRequest(
      'POST',
      '/api/admin/backups/${Uri.encodeComponent(id)}/restore',
      body: {'confirm': true, 'backup_id': id},
      timeout: const Duration(minutes: 10),
    );
  }

  Future<MembersData> listMembers() async {
    final json = await _getJson('/api/admin/members') as Map<String, dynamic>;
    return MembersData.fromJson(json);
  }

  Future<CreatedInvite> createInvite(String email) async {
    final json =
        await _jsonRequest('POST', '/api/admin/invites', body: {'email': email})
            as Map<String, dynamic>;
    return CreatedInvite.fromJson(json);
  }

  Future<void> revokeInvite(int inviteId) async {
    await _jsonRequest('DELETE', '/api/admin/invites/$inviteId');
  }

  Future<void> deactivateUser(int userId) async {
    await _jsonRequest(
      'PATCH',
      '/api/admin/users/$userId',
      body: {'active': false},
    );
  }

  Future<ClientScope> updateUserScope(int userId, ClientScope scope) async {
    final json =
        await _jsonRequest(
              'PUT',
              '/api/admin/users/$userId/scope',
              body: scope.toJson(),
            )
            as Map<String, dynamic>;
    return ClientScope.fromJson(json['client_scope']);
  }

  // ---- Document & Review APIs ----

  /// Active clients by default. [all] also returns deactivated clients.
  Future<List<LedgerClient>> listClients({bool all = false}) async {
    final json =
        await _getJson(all ? '/api/clients?all=1' : '/api/clients')
            as Map<String, dynamic>;
    return parseClientList(json['clients']);
  }

  Future<void> setDefaultCompany(int? clientId) async {
    await _jsonRequest(
      'PUT',
      '/api/preferences/company',
      body: {'client_id': clientId},
    );
  }

  Future<LedgerClient> updateClient(
    int id, {
    String? name,
    String? taxId,
    bool? active,
  }) async {
    final json =
        await _jsonRequest(
              'PATCH',
              '/api/clients/$id',
              body: {'name': ?name, 'tax_id': ?taxId, 'active': ?active},
            )
            as Map<String, dynamic>;
    return LedgerClient.fromJson(json);
  }

  Future<void> deleteClient(int id) async {
    await _jsonRequest('DELETE', '/api/clients/$id');
  }

  /// Moves invoices and rules of [id] into [into]; the source is deleted.
  Future<int> mergeClient(int id, int into) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/clients/$id/merge',
              body: {'into': into},
            )
            as Map<String, dynamic>;
    final moved = json['moved'];
    return moved is num ? moved.toInt() : 0;
  }

  Future<List<DiscoveryCandidate>> discoverClients() async {
    final json = await _getJson('/api/clients/discover');
    return DiscoveryCandidate.listFromJson(json);
  }

  /// Pass [clientId] for an existing client, or [name] and [taxId] to create one.
  /// [allowTwoClient] confirms rows whose other side is also a client.
  Future<AssignResult> assignClients({
    int? clientId,
    String name = '',
    String taxId = '',
    required List<DiscoveryDoc> docs,
    bool allowTwoClient = false,
  }) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/clients/assign',
              body: {
                if (clientId != null)
                  'client_id': clientId
                else ...{
                  'name': name,
                  'tax_id': taxId,
                },
                'docs': [
                  for (final doc in docs)
                    {'id': doc.id, 'revision': doc.revision},
                ],
                if (allowTwoClient) 'allow_two_client': true,
              },
            )
            as Map<String, dynamic>;
    return AssignResult.fromJson(json);
  }

  Future<ReviewQueueData> reviewQueue() async {
    final json = await _getJson('/api/review-queue') as Map<String, dynamic>;
    return ReviewQueueData.fromJson(json);
  }

  Future<LedgerClient> createClient({
    required String name,
    required String taxId,
  }) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/clients',
              body: {'name': name, 'tax_id': taxId},
            )
            as Map<String, dynamic>;
    return LedgerClient.fromJson(json);
  }

  Future<List<DesktopDoc>> listDocs({
    DocFilter filter = const DocFilter(),
  }) async {
    final json = await _getJson(pathWithDocFilter('/api/docs', filter)) as List;
    return json.cast<Map<String, dynamic>>().map(DesktopDoc.fromJson).toList();
  }

  Future<List<Map<String, dynamic>>> documentLinks(int id) async {
    final data = await _getJson('/api/docs/$id/links');
    return (data['items'] as List).cast<Map<String, dynamic>>();
  }

  Future<void> changeDocumentLink(
    DesktopDoc doc,
    DesktopDoc other,
    String action,
  ) async {
    await _jsonRequest(
      'POST',
      '/api/docs/${doc.id}/links',
      body: {
        'other_id': other.id,
        'action': action,
        'revision': doc.revision,
        'other_revision': other.revision,
      },
    );
  }

  Future<Map<String, dynamic>> batchSuggestions(List<int> ids) async =>
      await _jsonRequest('POST', '/api/batch/suggestions', body: {'ids': ids});

  Future<Map<String, dynamic>> batchReview(
    List<Map<String, Object>> docs, {
    required bool approve,
  }) async => await _jsonRequest(
    'POST',
    '/api/batch/review',
    body: {'docs': docs, 'approve': approve},
  );

  Future<List<Map<String, dynamic>>> listRules() async {
    final data = await _getJson('/api/rules');
    return (data['rules'] as List).cast<Map<String, dynamic>>();
  }

  Future<void> setRuleEnabled(int id, bool enabled) async {
    await _jsonRequest('PATCH', '/api/rules/$id', body: {'enabled': enabled});
  }

  Future<Map<String, dynamic>> testRule(int id) async =>
      await _jsonRequest('POST', '/api/rules/$id/dry-run', body: {});

  Future<DesktopDoc> docDetail(int id) async {
    final json = await _getJson('/api/docs/$id/detail') as Map<String, dynamic>;
    return DesktopDoc.fromJson(json);
  }

  Future<Uint8List> docOriginal(int id) async {
    final response = await _send(
      (origin) => http.Request('GET', origin.resolve('/api/docs/$id/original')),
    );
    return response.bodyBytes;
  }

  Future<Uint8List> docAttachment(int docId, int attachmentId) async {
    final response = await _send(
      (origin) => http.Request(
        'GET',
        origin.resolve('/api/docs/$docId/attachments/$attachmentId'),
      ),
    );
    return response.bodyBytes;
  }

  Future<Uint8List> docPdfPage(int id, int page) async {
    final response = await _send(
      (origin) =>
          http.Request('GET', origin.resolve('/api/docs/$id/page/$page')),
    );
    return response.bodyBytes;
  }

  Future<Map<String, dynamic>?> docTranscript(int id) async {
    final json = await _getJson('/api/docs/$id/transcript');
    return json is Map<String, dynamic> ? json : null;
  }

  Future<Map<String, dynamic>> importFile({
    required String filename,
    required Uint8List bytes,
    int? clientHint,
  }) async {
    final response = await _send((origin) {
      final request =
          http.MultipartRequest('POST', origin.resolve('/api/import'))
            ..files.add(
              http.MultipartFile.fromBytes('file', bytes, filename: filename),
            );
      if (clientHint != null) {
        request.fields['client_hint'] = '$clientHint';
      }
      return request;
    }, timeout: const Duration(seconds: 90));
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<List<Map<String, dynamic>>> loadSamples() async {
    final json = await _jsonRequest('POST', '/api/samples', body: {}) as List;
    return json.cast<Map<String, dynamic>>();
  }

  Future<void> reviewDoc({
    required int id,
    required int revision,
    required Map<String, String> fields,
    required bool approve,
    bool categoryManual = false,
    bool confirmClient = false,
    bool rememberRule = false,
    String ruleKeyword = '',
  }) async {
    await _jsonRequest(
      'POST',
      '/api/docs/$id/review',
      body: {
        'fields': fields,
        'revision': revision,
        'approve': approve,
        'category_manual': categoryManual,
        ...reviewRequestExtras(
          confirmClient: confirmClient,
          rememberRule: rememberRule,
          ruleKeyword: ruleKeyword,
        ),
      },
    );
  }

  Future<List<String>> previewIssues(
    int id,
    Map<String, String> fields, {
    bool confirmClient = false,
  }) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/docs/$id/issues',
              body: {
                'fields': fields,
                if (confirmClient) 'confirm_client': true,
              },
            )
            as Map<String, dynamic>;
    return (json['issues'] as List? ?? const [])
        .map((item) => item.toString())
        .toList();
  }

  Future<FieldSuggestion> suggestFields(int id) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/docs/$id/suggest',
              body: {},
              timeout: const Duration(seconds: 90),
            )
            as Map<String, dynamic>;
    final raw = json['fields'] as Map<String, dynamic>? ?? const {};
    return FieldSuggestion(
      fields: {
        for (final entry in raw.entries) entry.key: entry.value.toString(),
      },
      category: json['category'] as String? ?? '',
      manual: json['manual'] == true,
      basis: json['basis'] as String? ?? '',
    );
  }

  Future<Uint8List> exportExcel({DocFilter filter = const DocFilter()}) async {
    final response = await _send(
      (origin) => http.Request(
        'GET',
        origin.resolve(pathWithDocFilter('/api/export', filter)),
      ),
      timeout: const Duration(seconds: 60),
    );
    return response.bodyBytes;
  }

  Future<DashboardData> dashboard({String month = ''}) async {
    final path = Uri(
      path: '/api/dashboard',
      queryParameters: month.isEmpty ? null : {'month': month},
    ).toString();
    return DashboardData.fromJson(await _getJson(path));
  }

  Future<MonthlyExportMonths> exportMonths({
    DocFilter filter = const DocFilter(),
  }) async {
    final json = await _getJson(
      pathWithDocFilter('/api/export/months', filter),
    );
    return MonthlyExportMonths.fromJson(json);
  }

  Future<Uint8List> exportMonthly({
    required String month,
    required String basis,
    DocFilter filter = const DocFilter(),
  }) async {
    final response = await _send(
      (origin) => http.Request(
        'GET',
        origin.resolve(monthlyExportPath(filter, month, basis)),
      ),
      timeout: const Duration(seconds: 60),
    );
    return response.bodyBytes;
  }

  Future<Uint8List> exportCsv({DocFilter filter = const DocFilter()}) async {
    final response = await _send(
      (origin) => http.Request(
        'GET',
        origin.resolve(pathWithDocFilter('/api/export.csv', filter)),
      ),
      timeout: const Duration(seconds: 60),
    );
    return response.bodyBytes;
  }

  /// JSON body for Odoo routes. Malformed or non-UTF-8 payloads become
  /// [DesktopApiException] with the HTTP status kept. Workspace switches still
  /// surface from [_send] as [DesktopStaleWorkspaceException].
  dynamic _decodeOdooJson(http.Response response) {
    try {
      return jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw DesktopApiException(
        response.statusCode,
        tr('Request failed ({0})', [response.statusCode]),
      );
    }
  }

  /// Reads persisted Odoo vendor-bill state. Credentials stay on the server.
  Future<List<OdooVendorBillResult>> odooVendorBillStatus(
    List<int> docIds,
  ) async {
    final query = [
      for (final id in docIds)
        if (id > 0) 'doc_id=$id',
    ].join('&');
    if (query.isEmpty) return const [];
    final response = await _send(
      (origin) => http.Request(
        'GET',
        origin.replace(path: '/api/odoo/vendor-bills', query: query),
      ),
    );
    return OdooVendorBillResult.listFromJson(_decodeOdooJson(response));
  }

  /// Sends one approved document. The body is only `{"doc_ids":[id]}`.
  Future<List<OdooVendorBillResult>> sendOdooVendorBill(int docId) async {
    final response = await _send((origin) {
      final request = http.Request(
        'POST',
        origin.resolve('/api/odoo/vendor-bills'),
      );
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode({
        'doc_ids': [docId],
      });
      return request;
    }, timeout: const Duration(seconds: 120));
    return OdooVendorBillResult.listFromJson(_decodeOdooJson(response));
  }

  // ---- Alibaba Cloud Invoice Source APIs ----

  Future<String> aliyunOpen({bool resume = false}) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/aliyun/open',
              body: {'resume': resume},
              timeout: const Duration(seconds: 90),
            )
            as Map<String, dynamic>;
    return json['state'] as String? ?? 'closed';
  }

  Future<String> aliyunSession() async {
    final json = await _getJson('/api/aliyun/session') as Map<String, dynamic>;
    return json['state'] as String? ?? 'closed';
  }

  Future<({int page, int? pages})?> aliyunProgress() async {
    final json = await _getJson('/api/aliyun/progress');
    if (json is! Map<String, dynamic>) return null;
    return (
      page: (json['page'] as num?)?.toInt() ?? 1,
      pages: (json['pages'] as num?)?.toInt(),
    );
  }

  Future<AliyunPageData> aliyunInvoices({String month = ''}) async {
    final path = month.isEmpty
        ? '/api/aliyun/invoices'
        : '/api/aliyun/invoices?month=${Uri.encodeQueryComponent(month)}';
    final json =
        await _getJson(path, timeout: const Duration(minutes: 4))
            as Map<String, dynamic>;
    return AliyunPageData.fromJson(json);
  }

  Future<void> aliyunSetPage(int page) async {
    await _jsonRequest('POST', '/api/aliyun/page', body: {'page': page});
  }

  Future<String> aliyunQueryMonth(String text) async {
    final json =
        await _jsonRequest('POST', '/api/aliyun/query', body: {'text': text})
            as Map<String, dynamic>;
    return json['month'] as String? ?? '';
  }

  Future<List<Map<String, dynamic>>> aliyunImport({
    required List<Map<String, Object>> selected,
    required String destination,
  }) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/aliyun/import',
              body: {'selected': selected, 'destination': destination},
              timeout: const Duration(minutes: 4),
            )
            as List;
    return json.cast<Map<String, dynamic>>();
  }

  // ---- Intake Delivery Folder APIs ----

  Future<IntakeDirectoryData> listIntake() async {
    final json = await _getJson('/api/intake') as Map<String, dynamic>;
    return IntakeDirectoryData.fromJson(json);
  }

  Future<void> openIntakeFolder() async {
    await _jsonRequest('POST', '/api/intake/open', body: {});
  }

  Future<List<Map<String, dynamic>>> importIntake(List<String> keys) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/intake/import',
              body: {'selected': keys},
              timeout: const Duration(minutes: 2),
            )
            as List;
    return json.cast<Map<String, dynamic>>();
  }

  // ---- Mailbox Intake ----

  Future<MailStatus> mailStatus() async {
    final json = await _getJson('/api/mail/status') as Map<String, dynamic>;
    return MailStatus.fromJson(json);
  }

  Future<MailSettings> mailSettings() async {
    final json = await _getJson('/api/mail/settings') as Map<String, dynamic>;
    return MailSettings.fromJson(json);
  }

  /// Leave `password` out of [body] to keep the saved auth code.
  Future<MailSettings> saveMailSettings(Map<String, Object?> body) async {
    final json =
        await _jsonRequest('PUT', '/api/mail/settings', body: body)
            as Map<String, dynamic>;
    return MailSettings.fromJson(json);
  }

  Future<List<MailSettings>> mailAccounts() async {
    final json = await _getJson('/api/mail/accounts') as Map<String, dynamic>;
    return (json['accounts'] as List)
        .cast<Map<String, dynamic>>()
        .map(MailSettings.fromJson)
        .toList();
  }

  Future<MailSettings> saveMailAccount(
    int id,
    Map<String, Object?> body,
  ) async {
    final json =
        await _jsonRequest(
              id == 0 ? 'POST' : 'PUT',
              id == 0 ? '/api/mail/accounts' : '/api/mail/accounts/$id',
              body: body,
            )
            as Map<String, dynamic>;
    return MailSettings.fromJson(json);
  }

  Future<void> deleteMailAccount(int id) async {
    await _jsonRequest('DELETE', '/api/mail/accounts/$id');
  }

  Future<({int messages, String folder})> testMail(Map<String, Object?> body) =>
      testMailAccount(null, body);

  Future<({int messages, String folder})> testMailAccount(
    int? id,
    Map<String, Object?> body,
  ) async {
    final json =
        await _jsonRequest(
              'POST',
              id == null ? '/api/mail/test' : '/api/mail/test?account_id=$id',
              body: body,
            )
            as Map<String, dynamic>;
    return (
      messages: json['messages'] as int? ?? 0,
      folder: json['folder'] as String? ?? '',
    );
  }

  Future<MailSyncResult> syncMail() => _syncMail('/api/mail/sync');

  Future<MailSyncResult> syncMailAccount(int id) =>
      _syncMail('/api/mail/sync?account_id=$id');

  Future<MailSyncResult> syncAllMail() => _syncMail('/api/mail/sync-all');

  Future<MailSyncResult> _syncMail(String path) async {
    final json =
        await _jsonRequest(
              'POST',
              path,
              body: {},
              timeout: const Duration(minutes: 10),
            )
            as Map<String, dynamic>;
    return MailSyncResult.fromJson(json);
  }

  // ---- AI Fill ----

  Future<AiSettings> aiSettings() async {
    final json = await _getJson('/api/ai/settings') as Map<String, dynamic>;
    return AiSettings.fromJson(json);
  }

  /// A null or empty [apiKey] keeps the saved key.
  Future<AiSettings> saveAiSettings({
    required String provider,
    required String baseUrl,
    required String model,
    String? visionModel,
    String? apiKey,
    required bool enabled,
  }) async {
    final key = apiKey?.trim() ?? '';
    final json =
        await _jsonRequest(
              'PUT',
              '/api/ai/settings',
              body: {
                'provider': provider,
                'base_url': baseUrl.trim(),
                'model': model.trim(),
                if (visionModel != null) 'vision_model': visionModel.trim(),
                'api_key': key.isEmpty ? null : key,
                'enabled': enabled,
              },
            )
            as Map<String, dynamic>;
    return AiSettings.fromJson(json);
  }

  /// Label of the saved model when the test call succeeds.
  Future<String> testAi() async {
    final json =
        await _jsonRequest('POST', '/api/ai/test', body: {})
            as Map<String, dynamic>;
    return json['label'] as String? ?? '';
  }

  Future<AiStatus> aiStatus() async {
    final json = await _getJson('/api/ai/status') as Map<String, dynamic>;
    return AiStatus.fromJson(json);
  }

  Future<AiFillResult> aiFill(int id, List<String> blank) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/docs/$id/ai-fill',
              body: {'blank': blank},
              timeout: const Duration(seconds: 90),
            )
            as Map<String, dynamic>;
    return AiFillResult.fromJson(json);
  }

  Future<List<VisionComparison>> checkVision(
    DesktopDoc doc,
    VisionTarget vision, {
    required bool confirmImage,
  }) async {
    final json =
        await _jsonRequest(
              'POST',
              '/api/docs/${doc.id}/ai-vision',
              body: {
                'revision': doc.revision,
                'digest': doc.digest,
                'target': vision.target,
                'confirm_image': confirmImage,
              },
              timeout: const Duration(seconds: 90),
            )
            as Map<String, dynamic>;
    return (json['comparisons'] as List)
        .cast<Map<String, dynamic>>()
        .map(VisionComparison.fromJson)
        .toList();
  }

  // ---- Paired Mobile Device APIs (Admin Only) ----

  Future<DevicesData> listDevices() async {
    final json = await _getJson('/api/devices') as Map<String, dynamic>;
    return DevicesData.fromJson(json);
  }

  Future<PhoneInvitation> issueDeviceInvite({
    bool reuse = false,
    int? ownerUserId,
  }) async {
    final query = StringBuffer(
      '/api/devices/invite?reuse=${reuse ? 'true' : 'false'}',
    );
    if (ownerUserId != null) {
      query.write('&owner_user_id=$ownerUserId');
    }
    final json =
        await _jsonRequest('POST', query.toString(), body: {})
            as Map<String, dynamic>;
    return PhoneInvitation.fromJson(json);
  }

  Future<PairedDevice> bindDeviceOwner({
    required int deviceId,
    required int ownerUserId,
  }) async {
    final json =
        await _jsonRequest(
              'PATCH',
              '/api/devices/$deviceId',
              body: {'owner_user_id': ownerUserId},
            )
            as Map<String, dynamic>;
    return PairedDevice.fromJson(json);
  }

  Future<void> revokeDevice(int deviceId) async {
    await _jsonRequest('DELETE', '/api/devices/$deviceId');
  }
}
