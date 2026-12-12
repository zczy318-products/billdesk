import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'l10n.dart';

/// A staged electronic receipt handed off by native iOS Share Extension,
/// iOS Files / Open In, or Android ACTION_SEND / ACTION_VIEW.
class IncomingReceiptItem {
  final String id;
  final String path;
  final String name;
  final String kind;
  final String source;
  final String createdAt;
  final int size;
  final String error;

  const IncomingReceiptItem({
    required this.id,
    required this.path,
    required this.name,
    required this.kind,
    required this.source,
    required this.createdAt,
    required this.size,
    this.error = '',
  });

  bool get hasError => error.isNotEmpty || path.isEmpty;

  factory IncomingReceiptItem.fromMap(Map<Object?, Object?> raw) {
    return IncomingReceiptItem(
      id: '${raw['id'] ?? ''}',
      path: '${raw['path'] ?? ''}',
      name: '${raw['name'] ?? '外部单据'}',
      kind: '${raw['kind'] ?? ''}',
      source: '${raw['source'] ?? 'share_extension'}',
      createdAt: '${raw['createdAt'] ?? ''}',
      size: (raw['size'] as num?)?.toInt() ?? 0,
      error: '${raw['error'] ?? ''}',
    );
  }
}

/// Abstract bridge for draining and acknowledging staged native intake items.
abstract class IncomingIntakeBridge {
  Stream<void> get onIncoming;

  Future<List<IncomingReceiptItem>> drain();

  Future<bool> acknowledge(String id);

  void dispose();
}

/// Production bridge backed by MethodChannel("billdesk/intake").
class MethodChannelIncomingIntake implements IncomingIntakeBridge {
  static const _channel = MethodChannel('billdesk/intake');

  final StreamController<void> _controller = StreamController<void>.broadcast();
  bool _attached = false;

  MethodChannelIncomingIntake() {
    _attach();
  }

  void _attach() {
    if (_attached) return;
    _attached = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onIncomingFiles' && !_controller.isClosed) {
        _controller.add(null);
      }
    });
  }

  @override
  Stream<void> get onIncoming => _controller.stream;

  @override
  Future<List<IncomingReceiptItem>> drain() async {
    try {
      final raw = await _channel.invokeMethod<List<Object?>>('drainIncomingFiles');
      if (raw == null) return const [];
      return raw
          .whereType<Map<Object?, Object?>>()
          .map(IncomingReceiptItem.fromMap)
          .toList();
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  @override
  Future<bool> acknowledge(String id) async {
    try {
      return await _channel.invokeMethod<bool>('acknowledgeIncomingFile', id) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  void dispose() {
    if (_attached) {
      _channel.setMethodCallHandler(null);
      _attached = false;
    }
    _controller.close();
  }
}

/// File-backed intake harness mirroring the native App Group / local inbox
/// staging format (`<inbox>/<id>/payload.<ext>` + `meta.json`) for deterministic tests.
class DirectoryIncomingIntake implements IncomingIntakeBridge {
  final List<Directory> directories;
  final StreamController<void> _controller = StreamController<void>.broadcast();

  DirectoryIncomingIntake(this.directories);

  void notifyArrival() {
    if (!_controller.isClosed) {
      _controller.add(null);
    }
  }

  @override
  Stream<void> get onIncoming => _controller.stream;

  @override
  Future<List<IncomingReceiptItem>> drain() async {
    final items = <IncomingReceiptItem>[];
    for (final dir in directories) {
      if (!dir.existsSync()) continue;
      for (final entity in dir.listSync()) {
        if (entity is! Directory) continue;
        final metaFile = File(p.join(entity.path, 'meta.json'));
        if (!metaFile.existsSync()) continue;
        try {
          final parsed = jsonDecode(metaFile.readAsStringSync()) as Map<String, dynamic>;
          final id = '${parsed['id'] ?? p.basename(entity.path)}';
          final name = '${parsed['name'] ?? '外部单据'}';
          final kind = '${parsed['kind'] ?? ''}';
          final source = '${parsed['source'] ?? 'share_extension'}';
          final createdAt = '${parsed['createdAt'] ?? ''}';
          final size = (parsed['size'] as num?)?.toInt() ?? 0;
          final error = '${parsed['error'] ?? ''}';
          final fileName = '${parsed['file'] ?? ''}';
          if (error.isNotEmpty) {
            items.add(IncomingReceiptItem(
              id: id,
              path: '',
              name: name,
              kind: kind,
              source: source,
              createdAt: createdAt,
              size: size,
              error: error,
            ));
            continue;
          }
          final payloadPath = fileName.isEmpty ? '' : p.join(entity.path, fileName);
          if (payloadPath.isEmpty || !File(payloadPath).existsSync()) {
            items.add(IncomingReceiptItem(
              id: id,
              path: '',
              name: name,
              kind: kind,
              source: source,
              createdAt: createdAt,
              size: 0,
              error: tr('{0} is incomplete and could not be imported', [name]),
            ));
            continue;
          }
          items.add(IncomingReceiptItem(
            id: id,
            path: payloadPath,
            name: name,
            kind: kind,
            source: source,
            createdAt: createdAt,
            size: size,
          ));
        } catch (_) {
          continue;
        }
      }
    }
    items.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return items;
  }

  @override
  Future<bool> acknowledge(String id) async {
    if (id.contains('/') || id.contains('\\') || id.contains('..')) return false;
    var removed = false;
    for (final dir in directories) {
      final target = Directory(p.join(dir.path, id));
      if (target.existsSync()) {
        target.deleteSync(recursive: true);
        removed = true;
      }
    }
    return removed;
  }

  @override
  void dispose() {
    _controller.close();
  }
}
