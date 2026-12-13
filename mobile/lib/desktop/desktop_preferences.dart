import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../desk_style.dart';

final desktopThemeMode = ValueNotifier<ThemeMode>(ThemeMode.system);
final desktopAppearance = ValueNotifier(const DeskAppearanceSettings());
ThemeMode _deviceMode = ThemeMode.system;
Directory? _supportDirectory;
File? _accountFile;
int _generation = 0;
bool _modernDefault = false;
bool _signedIn = false;

Future<File> _themeFile() async => File(
  p.join((await getApplicationSupportDirectory()).path, 'billdesk-theme'),
);

Future<void> restoreDesktopTheme({File? preference}) async {
  _supportDirectory = null;
  try {
    final file = preference ?? await _themeFile();
    _supportDirectory = file.parent;
    final value = await file.exists() ? (await file.readAsString()).trim() : '';
    _deviceMode = ThemeMode.values.asNameMap()[value] ?? ThemeMode.system;
  } on Exception {
    _deviceMode = ThemeMode.system;
  }
  leaveAccountAppearance();
}

Future<void> selectDesktopTheme(ThemeMode mode, {File? preference}) async {
  if (_signedIn && preference == null) {
    return selectAppearance(desktopAppearance.value, mode: mode);
  }
  final file = preference ?? await _themeFile();
  await file.parent.create(recursive: true);
  await file.writeAsString(mode.name, flush: true);
  _deviceMode = mode;
  if (!_signedIn) desktopThemeMode.value = mode;
}

void leaveAccountAppearance() {
  _generation++;
  _signedIn = false;
  _accountFile = null;
  _modernDefault = false;
  desktopAppearance.value = const DeskAppearanceSettings();
  desktopThemeMode.value = _deviceMode;
}

DeskAppearanceSettings get _defaultStyle => _modernDefault
    ? DeskAppearanceSettings.jade
    : const DeskAppearanceSettings();
ThemeMode get _defaultMode => _modernDefault ? ThemeMode.system : _deviceMode;

Future<void> restoreAccountAppearance(
  String identity, {
  required bool modernDefault,
  Directory? directory,
}) async {
  final generation = ++_generation;
  final key = sha256.convert(utf8.encode(identity));
  File? file;
  Map<String, dynamic> values = {};
  try {
    final dir = directory ?? _supportDirectory;
    if (dir != null) file = File(p.join(dir.path, 'appearance', '$key.json'));
    if (file != null && await file.exists()) {
      final data = jsonDecode(await file.readAsString());
      if (data is Map<String, dynamic>) values = data;
    }
  } on Exception {
    // An unavailable or damaged local preference must never block sign-in.
  }
  if (generation != _generation) return;
  _signedIn = true;
  _accountFile = file;
  _modernDefault = modernDefault;
  desktopAppearance.value = DeskAppearanceSettings(
    tone: DeskTone.values.asNameMap()[values['tone']] ?? _defaultStyle.tone,
    modern: values['modern'] is bool ? values['modern'] : modernDefault,
    compact: values['compact'] == true,
  );
  desktopThemeMode.value =
      ThemeMode.values.asNameMap()[values['mode']] ?? _defaultMode;
}

Future<void> selectAppearance(
  DeskAppearanceSettings settings, {
  ThemeMode? mode,
}) async {
  final generation = _generation;
  final file = _accountFile;
  if (file == null) {
    throw const FileSystemException('No local profile directory');
  }
  final nextMode = mode ?? desktopThemeMode.value;
  await file.parent.create(recursive: true);
  final temp = File('${file.path}.$pid.tmp');
  await temp.writeAsString(
    jsonEncode({
      'tone': settings.tone.name,
      'modern': settings.modern,
      'compact': settings.compact,
      'mode': nextMode.name,
    }),
    flush: true,
  );
  await temp.rename(file.path);
  if (generation != _generation) return;
  desktopAppearance.value = settings;
  desktopThemeMode.value = nextMode;
}

Future<void> resetAccountAppearance() =>
    selectAppearance(_defaultStyle, mode: _defaultMode);
