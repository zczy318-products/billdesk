import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:excel/excel.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:paddle_ocr_flutter/paddle_ocr_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart';
import 'package:sqflite/sqflite.dart';

import 'bill.dart';
import 'client_ledger.dart';
import 'l10n.dart';
import 'workspace_client.dart';

typedef OcrRecognizer = Future<String> Function(
  Bill bill,
  File originalFile,
  void Function(String) progress,
);

typedef SaveOutcome = ({
  bool approved,
  bool operatorRecorded,
  String approvedBy,
  bool standaloneLocal,
});

class Ledger {
  final Database db;
  final Directory folder;
  final DeskClient? remote;
  final OcrRecognizer? _ocrOverride;
  Future<void>? _syncing;

  Ledger._(this.db, this.folder, this.remote, {this._ocrOverride});

  static Future<Set<String>> _columnNames(Database db, String table) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return {for (final r in rows) '${r['name']}'};
  }

  static Future<void> _workspaceSchema(Database db) async {
    final cols = await _columnNames(db, 'bills');
    if (!cols.contains('remoteId')) {
      await db.execute('ALTER TABLE bills ADD COLUMN remoteId INTEGER');
    }
    if (!cols.contains('remoteRevision')) {
      await db.execute(
        'ALTER TABLE bills ADD COLUMN remoteRevision INTEGER NOT NULL DEFAULT -1',
      );
    }
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS bills_remote ON bills(remoteId)',
    );
    await db.execute(
      'CREATE TABLE IF NOT EXISTS preferences(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    );
  }

  static Future<void> _syncAndAttributionSchema(
    Database db, {
    required bool isShared,
  }) async {
    final cols = await _columnNames(db, 'bills');
    if (!cols.contains('syncState')) {
      await db.execute(
        "ALTER TABLE bills ADD COLUMN syncState TEXT NOT NULL DEFAULT 'local'",
      );
    }
    if (!cols.contains('syncError')) {
      await db.execute(
        "ALTER TABLE bills ADD COLUMN syncError TEXT NOT NULL DEFAULT ''",
      );
    }
    if (!cols.contains('sourceKind')) {
      await db.execute(
        "ALTER TABLE bills ADD COLUMN sourceKind TEXT NOT NULL DEFAULT ''",
      );
    }
    if (!cols.contains('approvedBy')) {
      await db.execute(
        "ALTER TABLE bills ADD COLUMN approvedBy TEXT NOT NULL DEFAULT ''",
      );
    }
    if (!cols.contains('approvedByVerified')) {
      await db.execute(
        'ALTER TABLE bills ADD COLUMN approvedByVerified INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (!cols.contains('historyJson')) {
      await db.execute(
        "ALTER TABLE bills ADD COLUMN historyJson TEXT NOT NULL DEFAULT '[]'",
      );
    }
    if (isShared) {
      await db.execute(
        "UPDATE bills SET syncState='sent' WHERE remoteId IS NOT NULL",
      );
      await db.execute(
        "UPDATE bills SET syncState='pending' WHERE remoteId IS NULL AND syncState IN ('', 'local')",
      );
    } else {
      await db.execute("UPDATE bills SET syncState='local' WHERE syncState=''");
    }
  }

  static Future<void> _clientLedgerSchema(Database db) async {
    final cols = await _columnNames(db, 'bills');
    if (!cols.contains('clientHint')) {
      await db.execute('ALTER TABLE bills ADD COLUMN clientHint INTEGER');
    }
    if (!cols.contains('classificationJson')) {
      await db.execute(
        "ALTER TABLE bills ADD COLUMN classificationJson TEXT NOT NULL DEFAULT ''",
      );
    }
  }

  Future<DeskClient?> remembered() async {
    final rows = await db.query(
      'preferences',
      where: 'key=?',
      whereArgs: ['desk'],
    );
    return rows.isEmpty
        ? null
        : DeskClient.restore(rows.first['value'] as String);
  }

  Future<void> remember(DeskClient? client) async {
    if (client == null) {
      await db.delete('preferences', where: 'key=?', whereArgs: ['desk']);
    } else {
      await db.insert('preferences', {
        'key': 'desk',
        'value': client.encode(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<String> _pref(String key) async {
    final rows = await db.query(
      'preferences',
      where: 'key=?',
      whereArgs: [key],
    );
    if (rows.isEmpty) return '';
    return (rows.first['value'] as String?)?.trim() ?? '';
  }

  Future<void> _setPref(String key, String? value) async {
    if (value == null || value.isEmpty) {
      await db.delete('preferences', where: 'key=?', whereArgs: [key]);
    } else {
      await db.insert('preferences', {
        'key': key,
        'value': value,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<ClientCatalogSnapshot> readClientCatalog() async {
    final presence = ClientCatalogSnapshot.presenceFromToken(
      await _pref('client_catalog_presence'),
    );
    if (presence != ClientCatalogPresence.present) {
      return ClientCatalogSnapshot(presence: presence);
    }
    Object? decoded;
    try {
      final raw = await _pref('client_catalog_json');
      decoded = raw.isEmpty ? const [] : jsonDecode(raw);
    } catch (_) {
      decoded = const [];
    }
    return ClientCatalogSnapshot(
      presence: ClientCatalogPresence.present,
      clients: parseClientList(decoded),
    );
  }

  Future<void> writeClientCatalog(ClientCatalogSnapshot snapshot) async {
    await _setPref('client_catalog_presence', snapshot.presenceToken);
    if (snapshot.presence == ClientCatalogPresence.present) {
      await _setPref(
        'client_catalog_json',
        jsonEncode([
          for (final client in snapshot.clients)
            {
              'id': client.id,
              'name': client.name,
              'tax_id': client.taxId,
            },
        ]),
      );
    } else if (snapshot.presence == ClientCatalogPresence.absent) {
      await _setPref('client_catalog_json', '[]');
      await setScanClientHint(null);
    }
  }

  /// Returns null when the catalog request fails. A 404 is stored as absent.
  Future<ClientCatalogSnapshot?> refreshClientCatalog() async {
    final client = remote;
    if (client == null) return null;
    try {
      final listed = await client.listClients();
      final snapshot = listed == null
          ? const ClientCatalogSnapshot(presence: ClientCatalogPresence.absent)
          : ClientCatalogSnapshot(
              presence: ClientCatalogPresence.present,
              clients: listed,
            );
      await writeClientCatalog(snapshot);
      return snapshot;
    } on FormatException {
      return null;
    }
  }

  Future<int?> scanClientHint() async {
    final id = int.tryParse(await _pref('scan_client_id'));
    return id != null && id > 0 ? id : null;
  }

  Future<void> setScanClientHint(int? id) async {
    await _setPref('scan_client_id', id == null || id <= 0 ? null : '$id');
  }

  Future<String> localOperatorLabel() async {
    final rows = await db.query(
      'preferences',
      where: 'key=?',
      whereArgs: ['local_operator'],
    );
    return rows.isEmpty ? '' : (rows.first['value'] as String).trim();
  }

  Future<void> setLocalOperatorLabel(String value) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      await db.delete(
        'preferences',
        where: 'key=?',
        whereArgs: ['local_operator'],
      );
    } else {
      await db.insert('preferences', {
        'key': 'local_operator',
        'value': trimmed,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  static Future<Ledger> open({
    String workspace = 'billdesk',
    DeskClient? remote,
    Directory? baseDirectory,
    DatabaseFactory? databaseFactoryOverride,
    OcrRecognizer? ocrOverride,
  }) async {
    final base = baseDirectory ?? await getApplicationSupportDirectory();
    final dir = await Directory(
      remote == null
          ? p.join(base.path, workspace)
          : p.join(base.path, workspace, 'shared', remote.fingerprint),
    ).create(recursive: true);
    final isShared = remote != null;
    final dbPath = p.join(dir.path, 'ledger.sqlite');
    final options = OpenDatabaseOptions(
      version: 4,
      onUpgrade: (db, old, _) async {
        if (old < 2) await _workspaceSchema(db);
        if (old < 3) await _syncAndAttributionSchema(db, isShared: isShared);
        if (old < 4) await _clientLedgerSchema(db);
      },
      onCreate: (db, version) async {
        await db.execute(
          """CREATE TABLE bills(id INTEGER PRIMARY KEY, digest TEXT UNIQUE NOT NULL,
          name TEXT NOT NULL, path TEXT NOT NULL, fields TEXT NOT NULL DEFAULT '{}',
          raw TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT 'pending',
          error TEXT NOT NULL DEFAULT '', approvedAt TEXT NOT NULL DEFAULT '')""",
        );
        await _workspaceSchema(db);
        await _syncAndAttributionSchema(db, isShared: isShared);
        await _clientLedgerSchema(db);
      },
    );
    final db = databaseFactoryOverride != null
        ? await databaseFactoryOverride.openDatabase(dbPath, options: options)
        : await openDatabase(
            dbPath,
            version: options.version,
            onUpgrade: options.onUpgrade,
            onCreate: options.onCreate,
          );
    if (isShared) {
      // Recover any receipt whose transmission was interrupted by an app crash/kill.
      await db.execute(
        "UPDATE bills SET syncState='pending' WHERE remoteId IS NULL AND syncState='sending'",
      );
    }
    return Ledger._(db, dir, remote, ocrOverride: ocrOverride);
  }

  Future<List<Bill>> all() async =>
      (await db.query('bills', orderBy: 'id DESC')).map(Bill.fromRow).toList();

  Future<Bill> byId(int id) async => Bill.fromRow(
    (await db.query('bills', where: 'id=?', whereArgs: [id])).single,
  );

  Future<({int id, bool fresh})> add(
    Uint8List data,
    String name, {
    required bool pdf,
    String sourceKind = '',
    int? clientHint,
  }) async {
    if (data.isEmpty || data.length > 20 * 1024 * 1024) {
      throw FormatException(tr('Each file must be 20 MB or smaller'));
    }
    if (pdf &&
        !ascii
            .decode(data.take(5).toList(), allowInvalid: true)
            .startsWith('%PDF-')) {
      throw FormatException(tr('This file is not a valid PDF'));
    }
    if (remote != null && !pdf && !_webImage(data)) {
      final buffer = await ui.ImmutableBuffer.fromUint8List(data);
      final codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (w, h) => w >= h
            ? ui.TargetImageSize(width: math.min(w, 2600))
            : ui.TargetImageSize(height: math.min(h, 2600)),
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          final png = await frame.image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          if (png == null || png.lengthInBytes > 20 * 1024 * 1024) {
            throw FormatException(tr('Select an image of 20 MB or less'));
          }
          data = png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
          name = p.setExtension(name, '.png');
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    }
    final digest = sha256.convert(data).toString();
    return db.transaction((tx) async {
      final existing = await tx.query(
        'bills',
        columns: ['id'],
        where: 'digest=?',
        whereArgs: [digest],
      );
      if (existing.isNotEmpty) {
        return (id: existing.first['id'] as int, fresh: false);
      }
      final fileName = '$digest.${pdf ? "pdf" : "img"}';
      final file = File(p.join(folder.path, fileName));
      final partial = File('${file.path}.part');
      await partial.writeAsBytes(data, flush: true);
      await partial.rename(file.path);
      final id = await tx.insert('bills', {
        'name': p.basename(name),
        'path': fileName,
        'digest': digest,
        'syncState': remote == null ? 'local' : 'pending',
        'syncError': '',
        'sourceKind': sourceKind,
        'clientHint': clientHint,
      });
      return (id: id, fresh: true);
    });
  }

  static bool _webImage(Uint8List b) =>
      b.length >= 12 &&
      ((b[0] == 255 && b[1] == 216 && b[2] == 255) ||
          (b[0] == 137 && b[1] == 80 && b[2] == 78 && b[3] == 71) ||
          (ascii.decode(b.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
              ascii.decode(b.sublist(8, 12), allowInvalid: true) == 'WEBP'));

  File original(Bill bill) => File(p.join(folder.path, bill.path));

  Future<void> ensureOriginal(Bill bill) async {
    final target = original(bill);
    if (await target.exists()) return;
    if (remote == null || bill.remoteId == null) {
      throw FormatException(tr('Original not found on this device'));
    }
    final bytes = await remote!.original(bill.remoteId!);
    if (bytes.length > 20 * 1024 * 1024 ||
        sha256.convert(bytes).toString() != bill.digest) {
      throw FormatException(
        tr('Original file verification failed. Reopen the document'),
      );
    }
    final temp = await folder.createTemp('download-');
    try {
      await (await File(
        p.join(temp.path, 'source'),
      ).writeAsBytes(bytes, flush: true)).rename(target.path);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<bool> copyFrom(Ledger local, Bill bill) async {
    final entry = await add(
      await local.original(bill).readAsBytes(),
      bill.name,
      pdf: bill.isPdf,
      sourceKind: bill.sourceKind,
    );
    if (!entry.fresh) return false;
    final preservedState = bill.state == 'failed' ? 'failed' : 'review';
    await db.update(
      'bills',
      {
        'fields': jsonEncode(bill.fields),
        'raw': bill.raw,
        'state': preservedState,
        'error': bill.error,
        'syncState': 'pending',
        'syncError': '',
        'clientHint': bill.clientHint,
        'classificationJson': bill.classification == null
            ? ''
            : jsonEncode(bill.classification!.toJson()),
      },
      where: 'id=? AND remoteId IS NULL',
      whereArgs: [entry.id],
    );
    return true;
  }

  Future<int> copyBatchFrom(Ledger local, List<Bill> bills) async {
    var added = 0;
    for (final bill in bills) {
      if (await copyFrom(local, bill)) added++;
    }
    return added;
  }

  Future<void> _submit(Bill bill) async {
    await db.update(
      'bills',
      {'syncState': 'sending', 'syncError': ''},
      where: 'id=? AND remoteId IS NULL',
      whereArgs: [bill.id],
    );
    try {
      final catalog = await readClientCatalog();
      final hint = catalog.presence == ClientCatalogPresence.present
          ? bill.clientHint
          : null;
      final row = await remote!.submit(
        original(bill),
        bill.name,
        bill.fields,
        bill.raw,
        ocrStatus: bill.state == 'failed' ? 'failed' : 'review',
        ocrDetail: bill.state == 'failed' ? bill.error : '',
        clientHint: hint,
      );
      await _apply(row);
    } on FormatException catch (e) {
      // Preserve OCR state and error strictly; only mark transmission failed.
      await db.update(
        'bills',
        {'syncState': 'failed', 'syncError': e.message},
        where: 'id=? AND remoteId IS NULL',
        whereArgs: [bill.id],
      );
      rethrow;
    } catch (_) {
      await db.update(
        'bills',
        {'syncState': 'failed', 'syncError': '发送失败，请检查网络连接后重试'},
        where: 'id=? AND remoteId IS NULL',
        whereArgs: [bill.id],
      );
      throw FormatException(
        tr('Could not send. Check the network connection and try again'),
      );
    }
  }

  Future<void> retrySync(int id) async {
    if (remote == null) return;
    final bill = await byId(id);
    if (bill.remoteId != null) return;
    if (bill.state == 'pending') return;
    await _submit(bill);
  }

  Future<void> sync({Future<void> Function(DeskClient)? onIdentityUpdated}) {
    if (remote == null) return Future.value();
    return _syncing ??= _runSync(onIdentityUpdated: onIdentityUpdated)
        .whenComplete(() {
          _syncing = null;
        });
  }

  Future<void> _runSync({
    Future<void> Function(DeskClient)? onIdentityUpdated,
  }) async {
    try {
      final beforeEmail = remote!.operatorEmail;
      final beforeVerified = remote!.operatorVerified;
      final identity = await remote!.fetchDeviceIdentity();
      if (identity != null &&
          (identity.operatorEmail != beforeEmail ||
              identity.operatorVerified != beforeVerified)) {
        await onIdentityUpdated?.call(remote!);
      }
    } on FormatException {
      // Let list() surface auth/network errors consistently.
    }
    await refreshClientCatalog();

    final rows = await remote!.list();
    final local = {for (final bill in await all()) bill.digest: bill};
    for (final row in rows) {
      final existing = local[row['digest']];
      final serverApprovedBy = '${row['approved_by'] ?? ''}';
      final needsRefresh =
          existing == null ||
          existing.remoteRevision != row['revision'] ||
          (serverApprovedBy.isNotEmpty && existing.approvedBy != serverApprovedBy);
      if (needsRefresh) {
        await _apply(await remote!.detail(row['id'] as int));
      }
    }
    final pending = await db.query(
      'bills',
      where:
          "remoteId IS NULL AND state IN ('review','failed') AND syncState IN ('pending','failed','local')",
      orderBy: 'id ASC',
    );
    FormatException? failure;
    for (final row in pending) {
      try {
        await _submit(Bill.fromRow(row));
      } on FormatException catch (e) {
        failure ??= e;
      }
    }
    if (failure != null) throw failure;
  }

  Future<void> _apply(
    Map<String, dynamic> row, {
    bool? operatorRecordedOverride,
  }) async {
    final digest = row['digest'] as String;
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      throw FormatException(tr('Invalid workspace document ID'));
    }
    final status = row['status'] as String;
    final approvedBy = '${row['approved_by'] ?? ''}'.trim();
    final verified = operatorRecordedOverride ?? approvedBy.isNotEmpty;
    final historyList = (row['history'] is List)
        ? (row['history'] as List)
              .whereType<Map>()
              .map((e) => BillHistoryEntry.fromJson(Map<String, dynamic>.from(e)).toJson())
              .toList()
        : const <Map<String, String>>[];
    final rawText = '${row['raw'] ?? ''}';
    await db.transaction((tx) async {
      final existing = await tx.query(
        'bills',
        columns: ['id', 'fields'],
        where: 'digest=?',
        whereArgs: [digest],
      );
      final stored = existing.isEmpty
          ? <String, String>{}
          : decodeFieldMap(existing.first['fields'] as String?);
      final incomingRaw = row['fields'];
      final incoming = <String, String>{};
      if (incomingRaw is Map) {
        for (final entry in incomingRaw.entries) {
          incoming[entry.key.toString()] = '${entry.value ?? ''}'.trim();
        }
      }
      final values = <String, Object?>{
        'digest': digest,
        'name': row['name'],
        'path': digest + (row['kind'] == 'application/pdf' ? '.pdf' : '.img'),
        'state': status == 'processing' ? 'pending' : status,
        'raw': rawText,
        'fields': jsonEncode(
          mergeBillFields(stored, incoming, raw: rawText),
        ),
        'error': status == 'failed' ? (row['detail'] ?? '') : '',
        'approvedAt': row['approved'] ?? '',
        'approvedBy': approvedBy,
        'approvedByVerified': verified ? 1 : 0,
        'historyJson': jsonEncode(historyList),
        'syncState': 'sent',
        'syncError': '',
        'remoteId': row['id'],
        'remoteRevision': row['revision'],
        'classificationJson': row['classification'] is Map
            ? jsonEncode(row['classification'])
            : '',
      };
      if (existing.isEmpty) {
        await tx.insert('bills', values);
      } else {
        await tx.update(
          'bills',
          values,
          where: 'digest=? AND remoteRevision<=?',
          whereArgs: [digest, row['revision']],
        );
      }
    });
  }

  final _androidOcr = PaddleOcrFlutter();
  bool _androidReady = false;

  Future<String> _readImage(String path) async {
    if (Platform.isIOS) {
      return await const MethodChannel(
            'billdesk/vision',
          ).invokeMethod<String>('recognize', path) ??
          '';
    }
    if (!_androidReady) {
      await _androidOcr.init();
      _androidReady = true;
    }
    final results = await _androidOcr.recognize(path, maxSizeLen: 1280);
    return results.map((line) => line.text).join('\n');
  }

  Future<String> _readPhoto(File source) async {
    if (!Platform.isAndroid) return _readImage(source.path);
    // Android's OCR plugin reads raw bitmap pixels and ignores EXIF orientation.
    final buffer = await ui.ImmutableBuffer.fromFilePath(source.path);
    final codec = await ui.instantiateImageCodecWithSize(
      buffer,
      getTargetSize: (w, h) => w >= h
          ? ui.TargetImageSize(width: math.min(w, 2400))
          : ui.TargetImageSize(height: math.min(h, 2400)),
    );
    final work = await Directory.systemTemp.createTemp('billdesk-photo-');
    try {
      final frame = await codec.getNextFrame();
      try {
        final bytes = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (bytes == null) throw const FormatException('无法读取照片');
        final input = await File(p.join(work.path, 'photo.png')).writeAsBytes(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        );
        return await _readImage(input.path);
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
      await work.delete(recursive: true);
    }
  }

  Future<void> recognize(Bill bill, void Function(String) progress) async {
    if (bill.approved || bill.remoteId != null) return;
    try {
      String raw;
      if (_ocrOverride != null) {
        raw = await _ocrOverride(bill, original(bill), progress);
      } else if (bill.isPdf) {
        final pdf = await PdfDocument.openFile(original(bill).path);
        final work = await Directory.systemTemp.createTemp('billdesk-page-');
        try {
          if (pdf.pagesCount > 15) {
            throw const FormatException('单份 PDF 最多支持 15 页，请拆分后导入');
          }
          final pages = <String>[];
          for (var i = 1; i <= pdf.pagesCount; i++) {
            progress(tr('Recognizing page {0} of {1}', [i, pdf.pagesCount]));
            final page = await pdf.getPage(i);
            try {
              final scale = math.min(
                2200 / math.max(page.width, page.height),
                3.0,
              );
              final rendered = await page.render(
                width: page.width * scale,
                height: page.height * scale,
                backgroundColor: '#FFFFFF',
                format: PdfPageImageFormat.png,
              );
              if (rendered == null) throw const FormatException('无法读取 PDF 页面');
              final image = await File(
                p.join(work.path, 'page.png'),
              ).writeAsBytes(rendered.bytes);
              pages.add(await _readImage(image.path));
            } finally {
              await page.close();
            }
          }
          raw = pages.join('\n\n');
        } finally {
          await pdf.close();
          await work.delete(recursive: true);
        }
      } else {
        progress(tr('Recognizing photo on this device'));
        raw = await _readPhoto(original(bill));
      }
      final emptyText = raw.trim().isEmpty;
      // Keep syncState and syncError untouched; OCR outcome is tracked separately.
      await db.update(
        'bills',
        {
          'raw': raw,
          'fields': jsonEncode(extractFields(raw)),
          'state': emptyText ? 'failed' : 'review',
          'error': emptyText ? '未识别到文字，请对照原件填写或重新拍摄。' : '',
        },
        where: 'id=?',
        whereArgs: [bill.id],
      );
    } catch (e) {
      final message = e is FormatException ? e.message : '识别失败，请查看原件后重试或手动录入。';
      await db.update(
        'bills',
        {'state': 'failed', 'error': message},
        where: 'id=?',
        whereArgs: [bill.id],
      );
    }
  }

  Future<SaveOutcome> save(
    int id,
    Map<String, String> fields, {
    required bool approve,
    int? expectedRevision,
    bool confirmClient = false,
    bool rememberRule = false,
    String ruleKeyword = '',
  }) async {
    final existing = await byId(id);
    final f = mergeBillFields(existing.fields, fields, raw: existing.raw);
    final resolution = clientResolutionBlock(
      approve: approve,
      confirmClient: confirmClient,
      classificationStatus: existing.classification?.status,
      originalClientId: existing.fields['client_id'] ?? '',
      editedClientId: f['client_id'] ?? '',
    );
    if (resolution != null) throw FormatException(resolution);
    if (rememberRule) {
      if (remote == null) {
        throw FormatException(
          tr('Rules can only be saved in a shared workspace'),
        );
      }
      if (!canRememberClientRule(
        clientId: f['client_id'] ?? '',
        supplier: f['supplier'] ?? '',
        keyword: ruleKeyword,
      )) {
        throw FormatException(
          tr(
            'To save a rule, select a company and enter a supplier and an item keyword',
          ),
        );
      }
    }
    if (approve) {
      final problem =
          documentProblem(existing.raw) ?? reviewProblem(f, raw: existing.raw);
      if (problem != null) throw FormatException(problem);
      f['date'] = normalizeDate(billDate(f['date']!)!);
    }
    if (remote != null) {
      // Resolve an in-flight upload before writing a draft against the local row.
      try {
        await _syncing;
      } on FormatException {
        // An unsent draft may still be saved locally after a connection failure.
      }
      var bill = await byId(id);
      if (bill.remoteId == null && !approve) {
        final saved = await db.update(
          'bills',
          {
            'fields': jsonEncode(f),
            'state': 'review',
            'error': '',
            'syncState': bill.syncFailed ? 'failed' : 'pending',
          },
          where: 'id=? AND remoteId IS NULL',
          whereArgs: [id],
        );
        if (saved == 1) {
          return (
            approved: false,
            operatorRecorded: false,
            approvedBy: '',
            standaloneLocal: false,
          );
        }
        bill = await byId(id);
      }
      var revision = expectedRevision ?? bill.remoteRevision;
      if (bill.remoteId == null) {
        await _submit(bill);
        bill = await byId(id);
        if (bill.approved || bill.remoteRevision != 0) {
          throw FormatException(
            tr(
              'This document is already in the workspace. Reopen it to check the details',
            ),
          );
        }
        revision = bill.remoteRevision;
      }
      final result = await remote!.review(
        bill.remoteId!,
        revision,
        f,
        approve,
        confirmClient: confirmClient,
        rememberRule: rememberRule,
        ruleKeyword: ruleKeyword,
      );
      await _apply(
        result.detail,
        operatorRecordedOverride: approve ? result.operatorRecorded : null,
      );
      return (
        approved: approve,
        operatorRecorded: result.operatorRecorded,
        approvedBy: result.approvedBy,
        standaloneLocal: false,
      );
    }

    final localLabel = approve ? await localOperatorLabel() : '';
    await db.transaction((tx) async {
      if (approve && f['number']!.isNotEmpty) {
        final approved = await tx.query(
          'bills',
          columns: ['fields'],
          where: "state='approved' AND id<>?",
          whereArgs: [id],
        );
        for (final row in approved) {
          final other = jsonDecode(row['fields'] as String);
          if (other['supplier'] == f['supplier'] &&
              other['number'].toString().toUpperCase() ==
                  f['number']!.toUpperCase()) {
            throw FormatException(
              tr(
                'This supplier already has an entry with the same number. Check for duplicate documents',
              ),
            );
          }
        }
      }
      final updated = await tx.update(
        'bills',
        {
          'fields': jsonEncode(f),
          'state': approve ? 'approved' : 'review',
          'approvedAt': approve ? DateTime.now().toIso8601String() : '',
          'approvedBy': approve ? localLabel : '',
          'approvedByVerified': 0,
          'error': '',
        },
        where: "id=? AND state IN ('review','failed')",
        whereArgs: [id],
      );
      if (updated != 1) {
        throw FormatException(
          tr('Document status changed. Reopen the document'),
        );
      }
    });
    return (
      approved: approve,
      operatorRecorded: false,
      approvedBy: localLabel,
      standaloneLocal: true,
    );
  }

  Future<File> exportReviewed() async {
    final reviewed = (await all()).where((b) => b.approved).toList();
    if (reviewed.isEmpty) {
      throw FormatException(
        tr('Confirm the review of at least one document first'),
      );
    }
    final book = Excel.createExcel();
    book.rename('Sheet1', '已复核账单');
    final sheet = book['已复核账单'];
    sheet.appendRow(
      [
        '单据编号',
        '单据日期',
        '供应商',
        '商品或服务',
        '费用类别',
        '币种',
        '含税金额',
        '税额',
        '原文件名',
        '复核时间',
      ].map(TextCellValue.new).toList(),
    );
    final grouped = <String, List<Bill>>{};
    for (final bill in reviewed.reversed) {
      grouped.putIfAbsent(currencyCodeOf(bill.fields), () => []).add(bill);
    }
    final order = totalsByCurrency(reviewed.map((bill) => bill.fields))
        .map((group) => group.code)
        .toList();
    for (final code in grouped.keys) {
      if (!order.contains(code)) order.add(code);
    }
    for (final code in order) {
      final rows = grouped[code] ?? const <Bill>[];
      var sum = 0;
      for (final b in rows) {
        final f = b.fields;
        final day = billDate(f['date'] ?? '');
        final total = cents(f['total']);
        if (total != null) sum += total;
        sheet.appendRow([
          TextCellValue(f['number'] ?? ''),
          if (day == null)
            TextCellValue(f['date'] ?? '')
          else
            DateCellValue(year: day.year, month: day.month, day: day.day),
          TextCellValue(f['supplier'] ?? ''),
          TextCellValue(f['item'] ?? ''),
          TextCellValue(f['category'] ?? ''),
          TextCellValue(code.isEmpty ? '未标明币种' : code),
          if (total == null) null else DoubleCellValue(total / 100),
          if ((f['tax'] ?? '').isEmpty)
            null
          else
            DoubleCellValue(cents(f['tax'])! / 100),
          TextCellValue(b.name),
          TextCellValue(b.approvedAt),
        ]);
      }
      if (rows.isNotEmpty) {
        sheet.appendRow([
          TextCellValue('合计'),
          null,
          TextCellValue(code.isEmpty ? '未标明币种' : code),
          null,
          null,
          TextCellValue(code.isEmpty ? '未标明币种' : code),
          DoubleCellValue(sum / 100),
          null,
          null,
          null,
        ]);
      }
    }
    for (var i = 0; i < 10; i++) {
      sheet.setColumnWidth(
        i,
        [22, 17, 34, 32, 16, 14, 16, 14, 32, 28][i].toDouble(),
      );
    }
    final dir = await getTemporaryDirectory();
    return File(
      p.join(dir.path, '青账-已复核账单.xlsx'),
    ).writeAsBytes(book.encode()!, flush: true);
  }
}
