import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'client_ledger.dart';
import 'l10n.dart';

typedef DeskInvite = ({Uri address, String pin, String code});

typedef DeskReviewResult = ({
  Map<String, dynamic> detail,
  bool operatorRecorded,
  String approvedBy,
  String operatorDevice,
});

typedef DeskDeviceIdentity = ({
  String operatorEmail,
  bool operatorVerified,
  String deviceName,
});

DeskInvite parseDeskInvite(String input, [String typedCode = '']) {
  final supplied = Uri.tryParse(input.trim());
  if (supplied == null ||
      supplied.scheme != 'https' ||
      supplied.host.isEmpty ||
      supplied.authority.contains('@') ||
      supplied.hasQuery ||
      (supplied.path.isNotEmpty && supplied.path != '/') ||
      supplied.port < 1 ||
      supplied.port > 65535) {
    throw FormatException(
      tr(
        'Enter the HTTPS address shown under “Connect phone” in Billdesk on the computer',
      ),
    );
  }
  final code = (typedCode.trim().isEmpty ? supplied.fragment : typedCode)
      .replaceAll(RegExp(r'[-\s]'), '')
      .toLowerCase();
  if (!RegExp(r'^[a-f0-9]{12}[0-9]{8}$').hasMatch(code)) {
    throw FormatException(
      tr('Enter the five groups of the pairing code shown on the computer'),
    );
  }
  return (
    address: Uri(scheme: 'https', host: supplied.host, port: supplied.port),
    pin: code.substring(0, 12),
    code: code.substring(12),
  );
}

class DeskClient {
  final Uri address;
  final String fingerprint;
  final String token;
  String operatorEmail;
  bool operatorVerified;
  final http.Client Function()? _testTransportFactory;

  DeskClient._(
    this.address,
    this.fingerprint,
    this.token, {
    this.operatorEmail = '',
    this.operatorVerified = false,
    this._testTransportFactory,
  });

  @visibleForTesting
  factory DeskClient.forTesting({
    required Uri address,
    required String fingerprint,
    required String token,
    String operatorEmail = '',
    bool operatorVerified = false,
    http.Client Function()? transportFactory,
  }) => DeskClient._(
    address,
    fingerprint,
    token,
    operatorEmail: operatorEmail,
    operatorVerified: operatorVerified,
    testTransportFactory: transportFactory ?? http.Client.new,
  );

  static IOClient _transport(Uri origin, String pin) {
    final io = HttpClient(context: SecurityContext(withTrustedRoots: false));
    io.findProxy = (_) => 'DIRECT';
    io.connectionTimeout = const Duration(seconds: 6);
    io.badCertificateCallback = (cert, host, port) {
      final now = DateTime.now();
      return host == origin.host &&
          port == origin.port &&
          now.isAfter(cert.startValidity) &&
          now.isBefore(cert.endValidity) &&
          sha256.convert(cert.der).toString().startsWith(pin);
    };
    return IOClient(io);
  }

  static Future<DeskClient> pair(String input, String typedCode) async {
    final invite = parseDeskInvite(input, typedCode);
    final origin = invite.address;
    final pin = invite.pin;
    final request = http.Request('POST', origin.resolve('/api/pair'))
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode({
        'code': invite.code,
        'name': Platform.isIOS ? '青账 · iPhone' : '青账 · Android',
      });
    final response = await _send(origin, pin, request);
    final payload = _object(response);
    final full = payload['workspace'] as String;
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(full) || !full.startsWith(pin)) {
      throw FormatException(
        tr('Workspace identity does not match the pairing code'),
      );
    }
    final email = (payload['operator_email'] as String? ?? '').trim();
    final verified = payload['operator_verified'] == true && email.isNotEmpty;
    return DeskClient._(
      origin,
      full,
      payload['token'] as String,
      operatorEmail: email,
      operatorVerified: verified,
    );
  }

  String encode() => jsonEncode({
    'address': address.toString(),
    'workspace': fingerprint,
    'token': token,
    'operator_email': operatorEmail,
    'operator_verified': operatorVerified,
  });

  factory DeskClient.restore(String value) {
    final data = jsonDecode(value) as Map<String, dynamic>;
    final email = (data['operator_email'] as String? ?? '').trim();
    final verified = data['operator_verified'] == true && email.isNotEmpty;
    return DeskClient._(
      Uri.parse(data['address'] as String),
      data['workspace'] as String,
      data['token'] as String,
      operatorEmail: email,
      operatorVerified: verified,
    );
  }

  static Future<http.Response> _send(
    Uri origin,
    String pin,
    http.BaseRequest request, {
    http.Client Function()? transportFactory,
    bool allowNotFound = false,
  }) async {
    final client = transportFactory != null
        ? transportFactory()
        : _transport(origin, pin);
    request.headers['Accept-Language'] = appLocale.value.toLanguageTag();
    request.followRedirects = false;
    try {
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 45));
      if (allowNotFound && response.statusCode == 404) {
        return response;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        String message = '工作台暂时无法处理请求';
        try {
          final data = jsonDecode(utf8.decode(response.bodyBytes));
          if (data is Map && data['detail'] is String) message = data['detail'];
        } on FormatException {
          /* Keep the fallback for non-JSON errors. */
        }
        throw FormatException(message);
      }
      return response;
    } on FormatException {
      rethrow;
    } on TimeoutException {
      throw const FormatException('工作台连接超时，请检查同一网络和电脑服务');
    } catch (_) {
      throw const FormatException('无法连接工作台，请检查网络、地址和配对码');
    } finally {
      client.close();
    }
  }

  static Map<String, dynamic> _object(http.Response r) =>
      jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;

  Future<http.Response> _authorized(
    http.BaseRequest r, {
    bool allowNotFound = false,
  }) {
    r.headers['Authorization'] = 'Bearer $token';
    return _send(
      address,
      fingerprint,
      r,
      transportFactory: _testTransportFactory,
      allowNotFound: allowNotFound,
    );
  }

  /// Queries the server-verified member binding for this paired device.
  /// Returns null when talking to an older pre-0.4.2 backend (404).
  Future<DeskDeviceIdentity?> fetchDeviceIdentity() async {
    final r = await _authorized(
      http.Request('GET', address.resolve('/api/device/me')),
      allowNotFound: true,
    );
    if (r.statusCode == 404) return null;
    final data = _object(r);
    final email = (data['operator_email'] as String? ?? '').trim();
    final verified = data['operator_verified'] == true && email.isNotEmpty;
    operatorEmail = email;
    operatorVerified = verified;
    return (
      operatorEmail: email,
      operatorVerified: verified,
      deviceName: (data['device_name'] as String? ?? '').trim(),
    );
  }

  /// Null means this workspace has no client catalog (older deployment).
  Future<List<LedgerClient>?> listClients() async {
    final response = await _authorized(
      http.Request('GET', address.resolve('/api/clients')),
      allowNotFound: true,
    );
    if (response.statusCode == 404) return null;
    final data = _object(response);
    return parseClientList(data['clients']);
  }

  Future<List<Map<String, dynamic>>> list({
    DocFilter filter = const DocFilter(),
  }) async {
    final r = await _authorized(
      http.Request(
        'GET',
        address.resolve(pathWithDocFilter('/api/docs', filter)),
      ),
    );
    return (jsonDecode(utf8.decode(r.bodyBytes)) as List)
        .cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>> detail(int id) async => _object(
    await _authorized(
      http.Request('GET', address.resolve('/api/docs/$id/detail')),
    ),
  );

  Future<Uint8List> original(int id) async => (await _authorized(
    http.Request('GET', address.resolve('/api/docs/$id/original')),
  )).bodyBytes;

  Future<Map<String, dynamic>> submit(
    File original,
    String name,
    Map<String, String> fields,
    String raw, {
    String ocrStatus = 'review',
    String ocrDetail = '',
    int? clientHint,
  }) async {
    final request =
        http.MultipartRequest('POST', address.resolve('/api/mobile/import'))
          ..fields['fields'] = jsonEncode(fields)
          ..fields['raw'] = raw
          ..fields['ocr_status'] = ocrStatus
          ..fields['ocr_detail'] = ocrDetail
          ..files.add(
            await http.MultipartFile.fromPath(
              'file',
              original.path,
              filename: name,
            ),
          );
    if (clientHint != null) {
      request.fields['client_hint'] = '$clientHint';
    }
    return _object(await _authorized(request));
  }

  Future<DeskReviewResult> review(
    int id,
    int revision,
    Map<String, String> fields,
    bool approve, {
    bool confirmClient = false,
    bool rememberRule = false,
    String ruleKeyword = '',
  }) async {
    final r = http.Request('POST', address.resolve('/api/docs/$id/review'))
      ..headers['Content-Type'] = 'application/json'
      ..body = jsonEncode({
        'fields': fields,
        'revision': revision,
        'approve': approve,
        ...reviewRequestExtras(
          confirmClient: confirmClient,
          rememberRule: rememberRule,
          ruleKeyword: ruleKeyword,
        ),
      });
    final resp = await _authorized(r);
    final ack = _object(resp);
    final recorded = ack['operator_recorded'] == true;
    final approvedBy = (ack['approved_by'] as String? ?? '').trim();
    final operatorDevice = (ack['operator_device'] as String? ?? '').trim();
    final updated = await detail(id);
    return (
      detail: updated,
      operatorRecorded: recorded && approvedBy.isNotEmpty,
      approvedBy: approvedBy,
      operatorDevice: operatorDevice,
    );
  }
}
