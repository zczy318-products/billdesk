import 'dart:async';
import 'dart:io';

import 'package:billdesk_mobile/l10n.dart';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  await loadTranslations(read: (name) => File(name).readAsString());
  await testMain();
}
