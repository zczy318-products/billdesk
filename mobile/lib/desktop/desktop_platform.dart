import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import '../l10n.dart';

/// Launches an external URI (`mailto:` or `https:`) with the desktop OS handler.
Future<bool> openExternalUri(Uri uri) async {
  if (uri.scheme != 'mailto' && uri.scheme != 'https' && uri.scheme != 'http') {
    return false;
  }
  final target = uri.toString();
  try {
    if (Platform.isMacOS) {
      final result = await Process.run('open', [target]);
      return result.exitCode == 0;
    }
    if (Platform.isWindows) {
      final result = await Process.run('rundll32', [
        'url.dll,FileProtocolHandler',
        target,
      ]);
      return result.exitCode == 0;
    }
    if (Platform.isLinux) {
      final result = await Process.run('xdg-open', [target]);
      return result.exitCode == 0;
    }
  } on ProcessException {
    return false;
  }
  return false;
}

/// Opens a local file (e.g. exported Excel or original PDF) in the system viewer.
Future<bool> openLocalFile(String path) async {
  try {
    if (Platform.isMacOS) {
      final result = await Process.run('open', [path]);
      return result.exitCode == 0;
    }
    if (Platform.isWindows) {
      final result = await Process.run('explorer.exe', [path]);
      return result.exitCode == 0 || result.exitCode == 1;
    }
    if (Platform.isLinux) {
      final result = await Process.run('xdg-open', [path]);
      return result.exitCode == 0;
    }
  } on ProcessException {
    return false;
  }
  return false;
}

/// Reveals a local file inside Finder / Explorer / the desktop file manager.
Future<bool> revealLocalFile(String path) async {
  try {
    if (Platform.isMacOS) {
      final result = await Process.run('open', ['-R', path]);
      return result.exitCode == 0;
    }
    if (Platform.isWindows) {
      final result = await Process.run('explorer.exe', ['/select,$path']);
      return result.exitCode == 0 || result.exitCode == 1;
    }
    if (Platform.isLinux) {
      final parent = File(path).parent.path;
      final result = await Process.run('xdg-open', [parent]);
      return result.exitCode == 0;
    }
  } on ProcessException {
    return false;
  }
  return false;
}

/// Builds the same one-time corporate email invitation draft as the web console.
({String subject, String body, Uri mailtoUri}) buildInviteEmailDraft({
  required String email,
  required String inviteUrl,
  required String formattedExpiry,
}) {
  final subject = tr('Invitation to join Billdesk');
  final body = [
    tr('Hello,'),
    '',
    tr(
      'In Billdesk Desktop, connect to the workspace, choose Activate with link and paste this link to set a password for {0}.',
      [email],
    ),
    inviteUrl,
    '',
    tr('This link can only be used once. It expires on {0}.', [
      formattedExpiry,
    ]),
  ].join('\r\n');
  final atIndex = email.indexOf('@');
  final recipient = atIndex > 0
      ? '${Uri.encodeComponent(email.substring(0, atIndex))}@${email.substring(atIndex + 1)}'
      : email;
  final uri = Uri.parse(
    'mailto:$recipient?subject=${Uri.encodeComponent(subject)}&body=${Uri.encodeComponent(body)}',
  );
  return (subject: subject, body: body, mailtoUri: uri);
}

/// Parsed vector geometry for ReportLab's QR SVG payload returned by `/api/devices/invite`.
class QrSvgData {
  final double size;
  final List<Rect> modules;

  const QrSvgData({required this.size, required this.modules});
}

/// Extracts filled QR modules from a `data:image/svg+xml;base64,...` string.
QrSvgData? parseReportLabQrSvg(String dataUri) {
  const prefix = 'data:image/svg+xml;base64,';
  if (!dataUri.startsWith(prefix)) return null;
  final String svg;
  try {
    svg = utf8.decode(base64Decode(dataUri.substring(prefix.length).trim()));
  } on FormatException {
    return null;
  }
  final viewBoxMatch = RegExp(
    r'viewBox="0\s+0\s+([0-9.]+)\s+([0-9.]+)"',
  ).firstMatch(svg);
  final height = double.tryParse(viewBoxMatch?[2] ?? '') ?? 222.0;
  final flippedY = svg.contains('scale(1,-1)');
  final rects = <Rect>[];
  final rectRe = RegExp(r'<rect\s+([^>]+?)/?>');
  final attrRe = RegExp(r'(\w+)="([^"]*)"');
  for (final match in rectRe.allMatches(svg)) {
    final attrs = <String, String>{};
    for (final a in attrRe.allMatches(match.group(1)!)) {
      attrs[a.group(1)!] = a.group(2)!;
    }
    final style = attrs['style'] ?? '';
    final fill = attrs['fill'] ?? '';
    final isDark =
        style.contains('rgb(0%,0%,0%)') ||
        style.contains('#000') ||
        fill == '#000' ||
        fill == '#000000' ||
        fill == 'black';
    if (!isDark) continue;
    final x = double.tryParse(attrs['x'] ?? '');
    final y = double.tryParse(attrs['y'] ?? '');
    final w = double.tryParse(attrs['width'] ?? '');
    final h = double.tryParse(attrs['height'] ?? '');
    if (x == null || y == null || w == null || h == null) continue;
    final top = flippedY ? (height - y - h) : y;
    rects.add(Rect.fromLTWH(x, top, w, h));
  }
  if (rects.isEmpty) return null;
  return QrSvgData(size: height, modules: rects);
}

/// Renders a ReportLab QR SVG cleanly onto a Flutter canvas without extra dependencies.
class QrSvgPainter extends CustomPainter {
  final QrSvgData data;
  final Color color;

  const QrSvgPainter(this.data, {this.color = const Color(0xFF141414)});

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / data.size;
    final dx = (size.width - data.size * scale) / 2;
    final dy = (size.height - data.size * scale) / 2;
    final paint = Paint()
      ..color = color
      ..isAntiAlias = false;
    canvas.save();
    canvas.translate(dx, dy);
    canvas.scale(scale, scale);
    for (final rect in data.modules) {
      // Slight 0.12 expansion prevents hairline subpixel gaps between adjacent modules.
      canvas.drawRect(rect.inflate(0.12), paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(QrSvgPainter oldDelegate) =>
      oldDelegate.data != data || oldDelegate.color != color;
}
