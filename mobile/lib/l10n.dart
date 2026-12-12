import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const chinese = Locale('zh', 'CN');
const english = Locale('en');
final appLocale = ValueNotifier<Locale>(chinese);
final _localizedLabels = <String, String>{};
final _messages = <String, String>{};
final _placeholder = RegExp(r'\{(\d+)\}');

String tr(String message, [List<Object?> args = const []]) {
  final text = appLocale.value == chinese
      ? _messages[message] ?? message
      : message;
  if (args.isEmpty) return text;
  return text.replaceAllMapped(_placeholder, (match) {
    final index = int.parse(match[1]!);
    return index < args.length ? '${args[index]}' : match[0]!;
  });
}

// Only call this for fixed service labels, never for invoice fields or names.
String serviceLabel(String value) =>
    appLocale.value == english ? _localizedLabels[value] ?? value : value;

// Only the specified argument is a category. Names and evidence stay verbatim.
const _reasons = <String, int?>{
  'Classified as {1} based on “{0}”.': 1,
  'Suggested category based on “{0}”: {1}': 1,
  'Company rule suggests {0}': 0,
  'Both buyer and seller match “{0}”. Confirm the direction manually.': null,
  'Buyer tax ID matches “{0}”. This is a purchase.': null,
  'Seller tax ID matches “{0}”. This is a sale.': null,
  'Buyer name matches “{0}” with no conflicting tax ID. This is a purchase.':
      null,
  'Seller name matches “{0}” with no conflicting tax ID. This is a sale.': null,
  'The other party matches {0} by name but has a conflicting tax ID. Match ignored.':
      null,
  'Name matches {0} but tax IDs conflict. Confirm the company manually.': null,
  'Kept saved company “{0}”.': null,
  'Kept saved company “{0}”. The detected company “{1}” was not applied automatically.':
      null,
};
final _patterns = <String, RegExp>{};

String classificationReasonLabel(String reason) {
  if (appLocale.value != english || reason.isEmpty) return reason;
  return reason
      .split(_messages['; ']!)
      .map((part) {
        for (final entry in _patterns.entries) {
          final match = entry.value.firstMatch(part);
          if (match == null) continue;
          final args = List.generate(match.groupCount, (i) => match[i + 1]!);
          final category = _reasons[entry.key];
          if (category != null) args[category] = serviceLabel(args[category]);
          return tr(entry.key, args);
        }
        return serviceLabel(part);
      })
      .join(' ');
}

Future<void> loadTranslations({Future<String> Function(String)? read}) async {
  final load = read ?? rootBundle.loadString;
  for (final name in ['workbench', 'finance', 'admin', 'mobile', 'settings']) {
    final data = await load('assets/i18n/$name.json');
    _messages.addAll((jsonDecode(data) as Map).cast<String, String>());
  }
  for (final key in _reasons.keys) {
    final parts = _messages[key]!.split(_placeholder).map(RegExp.escape);
    _patterns[key] = RegExp('^${parts.join("(.+?)")}\$');
  }
  for (final entry in _messages.entries) {
    _localizedLabels[entry.value] = entry.key;
  }
}

Future<File> _preferenceFile() async => File(
  p.join((await getApplicationSupportDirectory()).path, 'billdesk-language'),
);

Future<void> restoreLanguage({File? preference}) async {
  try {
    final file = preference ?? await _preferenceFile();
    appLocale.value =
        await file.exists() && (await file.readAsString()).trim() == 'en'
        ? english
        : chinese;
  } on Exception {
    appLocale.value = chinese;
  }
}

Future<void> selectLanguage(Locale locale, {File? preference}) async {
  final file = preference ?? await _preferenceFile();
  await file.parent.create(recursive: true);
  await file.writeAsString(locale.languageCode, flush: true);
  appLocale.value = locale;
}

String get companyLegalName => _messages['Company legal name']!;
String get chineseName => _messages['Simplified Chinese']!;

class LanguagePicker extends StatelessWidget {
  const LanguagePicker({super.key});

  @override
  Widget build(BuildContext context) {
    final locale = Localizations.localeOf(context);
    return PopupMenuButton<Locale>(
      key: const Key('language-picker'),
      icon: const Icon(Icons.language, size: 20),
      tooltip: tr('Language'),
      initialValue: locale,
      itemBuilder: (_) => [
        PopupMenuItem(value: chinese, child: Text(chineseName)),
        const PopupMenuItem(value: english, child: Text('English')),
      ],
      onSelected: (locale) async {
        try {
          await selectLanguage(locale);
        } on Exception {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(tr('Unable to save language preference.')),
              ),
            );
          }
        }
      },
    );
  }
}
