import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final desktopThemeMode = ValueNotifier<ThemeMode>(ThemeMode.system);

Future<File> _themeFile() async => File(
  p.join((await getApplicationSupportDirectory()).path, 'billdesk-theme'),
);

Future<void> restoreDesktopTheme({File? preference}) async {
  try {
    final file = preference ?? await _themeFile();
    final value = await file.exists() ? (await file.readAsString()).trim() : '';
    desktopThemeMode.value =
        ThemeMode.values.asNameMap()[value] ?? ThemeMode.system;
  } on Exception {
    desktopThemeMode.value = ThemeMode.system;
  }
}

Future<void> selectDesktopTheme(ThemeMode mode, {File? preference}) async {
  final file = preference ?? await _themeFile();
  await file.parent.create(recursive: true);
  await file.writeAsString(mode.name, flush: true);
  desktopThemeMode.value = mode;
}
