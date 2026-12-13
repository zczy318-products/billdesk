import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../desk_style.dart';
import '../l10n.dart';
import 'backend_manager.dart';
import 'desktop_admin_panels.dart';
import 'desktop_api.dart';
import 'desktop_backups.dart';
import 'desktop_models.dart';
import 'desktop_platform.dart';
import 'desktop_preferences.dart';
import 'desktop_sources.dart';
import 'desktop_updater.dart';

enum SettingsPage {
  general('General', Icons.tune),
  appearance('Appearance', Icons.palette_outlined),
  connection('Workspace connection', Icons.lan_outlined),
  data('Data and backups', Icons.storage_outlined, admin: true),
  devices('Devices and sync', Icons.devices_outlined, admin: true),
  ai('Recognition and AI', Icons.document_scanner_outlined, admin: true),
  mail('Invoice mailbox', Icons.mail_outline, admin: true),
  integrations('Integrations', Icons.extension_outlined, admin: true),
  about('About Billdesk', Icons.info_outline);

  final String title;
  final IconData icon;
  final bool admin;
  const SettingsPage(this.title, this.icon, {this.admin = false});
}

class _ThemeSample extends StatelessWidget {
  final DeskTone tone;
  final bool selected;
  final VoidCallback? onSelect;
  const _ThemeSample({
    required this.tone,
    required this.selected,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final active = context.palette;
    final preview = DeskPalette(
      tone == DeskTone.midnight || (active.tone == tone && active.dark),
      active.appearance.copyWith(tone: tone),
    );
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        onTap: onSelect,
        key: Key('appearance-${tone.name}'),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            border: Border.all(
              color: selected ? active.actionInk : active.hairline,
              width: 1.5,
            ),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(5),
                child: SizedBox(
                  height: 64,
                  child: ColoredBox(
                    color: preview.desk,
                    child: Flex(
                      direction: preview.modern
                          ? Axis.horizontal
                          : Axis.vertical,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ColoredBox(
                          color: preview.modern ? preview.side : preview.paper,
                          child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: Align(
                              widthFactor: 1,
                              heightFactor: 1,
                              alignment: Alignment.topLeft,
                              child: Container(
                                width: 8,
                                height: 8,
                                color: preview.orange,
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.all(5),
                            child: ColoredBox(
                              color: preview.paper,
                              child: Padding(
                                padding: const EdgeInsets.all(5),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      height: 4,
                                      width: 26,
                                      color: preview.ink,
                                    ),
                                    const Spacer(),
                                    Expanded(
                                      flex: 4,
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        children: [
                                          for (final h in [
                                            .44,
                                            .68,
                                            .54,
                                            .82,
                                            .7,
                                            1.0,
                                          ])
                                            Expanded(
                                              child: FractionallySizedBox(
                                                heightFactor: h,
                                                widthFactor: .64,
                                                child: ColoredBox(
                                                  color: preview.actionInk,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      tr(tone.label),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: active.ink,
                      ),
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.check_circle, size: 15, color: active.actionInk),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DesktopSettings extends StatefulWidget {
  final WorkspaceUser? user;
  final DesktopBackendManager backend;
  final DesktopApiClient api;
  final DesktopUpdater updater;
  final SettingsPage initialPage;
  final VoidCallback onConnect, onService, onPair, onRestored;

  const DesktopSettings({
    super.key,
    required this.user,
    required this.backend,
    required this.api,
    required this.updater,
    required this.initialPage,
    required this.onConnect,
    required this.onService,
    required this.onPair,
    required this.onRestored,
  });

  @override
  State<DesktopSettings> createState() => _DesktopSettingsState();
}

class _DesktopSettingsState extends State<DesktopSettings> {
  late final pages = SettingsPage.values
      .where((page) => page != SettingsPage.appearance || widget.user != null)
      .where((page) => !page.admin || widget.user?.isAdmin == true)
      .toList();
  late SettingsPage selected = pages.contains(widget.initialPage)
      ? widget.initialPage
      : SettingsPage.general;
  late final visited = {selected};
  late final status = widget.api.settingsStatus();
  bool saving = false;
  String? saveError;

  Future<void> _save(Future<void> Function() update, String error) async {
    setState(() {
      saving = true;
      saveError = null;
    });
    try {
      await update();
    } on Exception {
      if (mounted) setState(() => saveError = error);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget _nav(SettingsPage page) {
    final active = selected == page;
    final colors = context.palette;
    return ListTile(
      key: Key('settings-${page.name}'),
      minTileHeight: 46,
      horizontalTitleGap: 10,
      leading: Icon(page.icon, size: 19),
      selected: active,
      selectedColor: colors.ink,
      selectedTileColor: colors.paper,
      title: Text(
        tr(page.title),
        style: TextStyle(
          fontSize: 14,
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
      onTap: () {
        FocusScope.of(context).unfocus();
        setState(() {
          selected = page;
          visited.add(page);
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    Localizations.localeOf(context);
    final colors = context.palette;
    return Dialog(
      key: const Key('desktop-settings'),
      backgroundColor: colors.paper,
      shape: controlShape,
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.all(24),
      child: SizedBox(
        width: 980,
        height: 680,
        child: Row(
          children: [
            SizedBox(
              width: 216,
              child: Material(
                color: colors.well,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 22, 16, 20),
                      child: Text(tr('Settings'), style: context.deskSection),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        children: [
                          for (final page in pages) ...[
                            if (page == SettingsPage.data ||
                                page == SettingsPage.about)
                              const Divider(height: 20),
                            _nav(page),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            VerticalDivider(width: 1, color: colors.hairline),
            Expanded(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 12, 12, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            tr(selected.title),
                            style: context.deskSection,
                          ),
                        ),
                        IconButton(
                          key: const Key('settings-close'),
                          tooltip: tr('Close'),
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close, size: 21),
                        ),
                      ],
                    ),
                  ),
                  colors.rule,
                  // Load privileged forms only when requested and keep unsaved edits across tabs.
                  Expanded(
                    child: IndexedStack(
                      index: pages.indexOf(selected),
                      children: [
                        for (final page in pages)
                          if (!visited.contains(page))
                            const SizedBox.shrink()
                          else
                            SingleChildScrollView(
                              primary: false,
                              padding: const EdgeInsets.all(28),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (page.admin)
                                    Text(
                                      tr(
                                        'These changes apply to the shared workspace.',
                                      ),
                                      style: context.deskMeta,
                                    ),
                                  ..._content(page),
                                ],
                              ),
                            ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(String title, String detail, {Widget? trailing}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (detail.isNotEmpty) ...[
                const SizedBox(height: 6),
                SelectableText(detail, style: context.deskMeta),
              ],
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 14), trailing],
      ],
    ),
  );

  Widget _appearance() {
    final colors = context.palette;
    final current = colors.appearance;
    const failure =
        'Unable to save appearance. Check local storage and try again.';
    void apply(DeskAppearanceSettings style, {ThemeMode? mode}) {
      _save(() => selectAppearance(style, mode: mode), failure);
    }

    Widget label(String title) => Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 10),
      child: Text(
        title,
        style: TextStyle(
          color: colors.ink,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    Widget choice(
      String key,
      bool value,
      String a,
      String b,
      void Function(bool) change,
    ) => SegmentedButton<bool>(
      key: Key(key),
      segments: [
        ButtonSegment(value: false, label: Text(a)),
        ButtonSegment(value: true, label: Text(b)),
      ],
      selected: {value},
      onSelectionChanged: saving ? null : (v) => change(v.single),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tr(
            'Saved for your account on this device. Changes take effect immediately.',
          ),
          style: context.deskMeta,
        ),
        label(tr('Layout')),
        choice(
          'appearance-layout',
          current.modern,
          tr('Top navigation'),
          tr('Modern sidebar'),
          (v) => apply(current.copyWith(modern: v)),
        ),
        label(tr('Color theme')),
        LayoutBuilder(
          builder: (context, box) {
            final columns = box.maxWidth >= 510 ? 4 : 2;
            return Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final tone in DeskTone.values)
                  SizedBox(
                    width: (box.maxWidth - 10 * (columns - 1)) / columns,
                    child: _ThemeSample(
                      tone: tone,
                      selected: current.tone == tone,
                      onSelect: saving
                          ? null
                          : () {
                              final mode = tone == DeskTone.midnight
                                  ? ThemeMode.dark
                                  : desktopThemeMode.value;
                              apply(current.copyWith(tone: tone), mode: mode);
                            },
                    ),
                  ),
              ],
            );
          },
        ),
        label(tr('Brightness')),
        _brightness(),
        label(tr('Information density')),
        choice(
          'appearance-density',
          current.compact,
          tr('Standard'),
          tr('Compact'),
          (v) => apply(current.copyWith(compact: v)),
        ),
        const SizedBox(height: 18),
        colors.rule,
        TextButton.icon(
          key: const Key('appearance-reset'),
          onPressed: saving
              ? null
              : () => _save(resetAccountAppearance, failure),
          icon: const Icon(Icons.restart_alt, size: 19),
          label: Text(tr('Restore appearance defaults')),
        ),
        if (saveError != null)
          Text(tr(saveError!), style: TextStyle(color: colors.errorInk)),
      ],
    );
  }

  Widget _brightness() => ValueListenableBuilder<ThemeMode>(
    valueListenable: desktopThemeMode,
    builder: (_, mode, _) => SegmentedButton<ThemeMode>(
      key: const Key('settings-theme'),
      segments: [
        ButtonSegment(
          value: ThemeMode.system,
          icon: const Icon(Icons.brightness_auto_outlined),
          label: Text(tr('System')),
        ),
        ButtonSegment(
          value: ThemeMode.light,
          icon: const Icon(Icons.light_mode_outlined),
          label: Text(tr('Light')),
        ),
        ButtonSegment(
          value: ThemeMode.dark,
          icon: const Icon(Icons.dark_mode_outlined),
          label: Text(tr('Dark')),
        ),
      ],
      selected: {mode},
      onSelectionChanged: saving
          ? null
          : (modes) => _save(
              () => selectDesktopTheme(modes.single),
              'Unable to save appearance. Check local storage and try again.',
            ),
    ),
  );

  List<Widget> _content(SettingsPage page) {
    final user = widget.user;
    final colors = context.palette;
    switch (page) {
      case SettingsPage.appearance:
        return [_appearance()];
      case SettingsPage.general:
        return [
          Text(
            tr('Language and appearance apply only to this device.'),
            style: context.deskMeta,
          ),
          _row(
            tr('Language'),
            '',
            trailing: DropdownButton<Locale>(
              key: const Key('settings-language'),
              value: appLocale.value,
              items: [
                DropdownMenuItem(value: chinese, child: Text(chineseName)),
                const DropdownMenuItem(value: english, child: Text('English')),
              ],
              onChanged: saving
                  ? null
                  : (locale) {
                      if (locale != null) {
                        _save(
                          () => selectLanguage(locale),
                          'Unable to save language preference.',
                        );
                      }
                    },
            ),
          ),
          colors.rule,
          if (user == null) ...[
            _row(tr('Appearance'), ''),
            _brightness(),
          ] else
            ListTile(
              title: Text(tr('Appearance')),
              subtitle: Text(tr(colors.tone.label)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => setState(() {
                selected = SettingsPage.appearance;
                visited.add(selected);
              }),
            ),
          if (saveError != null)
            Text(tr(saveError!), style: TextStyle(color: colors.errorInk)),
          if (user != null) ...[
            const SizedBox(height: 24),
            colors.rule,
            _row(
              tr('Signed in as'),
              user.email,
              trailing: Text(tr(user.isAdmin ? 'Administrator' : 'Member')),
            ),
          ],
        ];
      case SettingsPage.connection:
        return [
          _row(
            tr(
              widget.backend.isLocalTarget
                  ? 'Local ledger'
                  : 'Office workspace',
            ),
            widget.backend.targetOrigin.toString(),
            trailing: OutlinedButton(
              key: const Key('settings-connect'),
              onPressed: widget.onConnect,
              child: Text(tr('Connection settings')),
            ),
          ),
          colors.rule,
          _row(tr('Backend status'), widget.backend.ownershipDescription),
          _serviceButton(),
        ];
      case SettingsPage.data:
        return [
          _statusCard(data: true),
          DesktopBackups(api: widget.api, onRestored: widget.onRestored),
        ];
      case SettingsPage.devices:
        return [
          _row(
            tr('Connect phone'),
            tr(
              'Pair a phone, change its owner or revoke access to this workspace.',
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              key: const Key('pair-phone-button'),
              onPressed: widget.onPair,
              icon: const Icon(Icons.qr_code_2),
              label: Text(tr('Manage phones')),
            ),
          ),
        ];
      case SettingsPage.ai:
        return [DesktopAiSettingsCard(api: widget.api, currentUser: user!)];
      case SettingsPage.mail:
        return [DesktopMailboxSettings(api: widget.api)];
      case SettingsPage.integrations:
        return [
          _statusCard(data: false),
          Text(
            tr(
              'The service reads Odoo settings from its environment. This checks configuration only. Send draft bills from the reviewed ledger.',
            ),
            style: context.deskMeta,
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(tr('Server configuration')),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr(
                  'Set the following variables on the workspace server and restart the service. Keep the API key on that server.',
                ),
                style: context.deskMeta,
              ),
              const SizedBox(height: 12),
              const SelectableText(
                'BILLDESK_ODOO_URL\nBILLDESK_ODOO_DB\nBILLDESK_ODOO_LOGIN\nBILLDESK_ODOO_API_KEY\nBILLDESK_ODOO_COMPANY\nBILLDESK_ODOO_EXPENSE_ACCOUNT',
              ),
              const SizedBox(height: 12),
            ],
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Reviewed ledger')),
          ),
        ];
      case SettingsPage.about:
        return [
          Row(
            children: [
              Image.asset(
                'assets/brand/ledger-mark.png',
                width: 48,
                height: 48,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _row(
                  tr('Billdesk'),
                  tr('Version {0}', [widget.updater.currentVersion]),
                ),
              ),
            ],
          ),
          SelectableText(companyLegalName),
          const SizedBox(height: 24),
          colors.rule,
          _row(tr('Version and update channel'), widget.updater.statusLabel),
          _serviceButton(updates: true),
          const SizedBox(height: 24),
          colors.rule,
          _row(tr('Open-source licenses'), ''),
          Wrap(
            spacing: 12,
            children: [
              OutlinedButton(
                onPressed: _license,
                child: const Text('Apache License 2.0'),
              ),
              TextButton(
                onPressed: () => showLicensePage(
                  context: context,
                  applicationName: tr('Billdesk'),
                  applicationVersion: widget.updater.currentVersion,
                  applicationLegalese: companyLegalName,
                ),
                child: Text(tr('Third-party licenses')),
              ),
            ],
          ),
        ];
    }
  }

  Widget _serviceButton({bool updates = false}) => Align(
    alignment: Alignment.centerLeft,
    child: OutlinedButton(
      key: const Key('service-status-button'),
      onPressed: widget.onService,
      child: Text(
        tr(updates ? 'View update options' : 'Service and delivery status'),
      ),
    ),
  );

  Widget _statusCard({required bool data}) =>
      FutureBuilder<DesktopSettingsStatus>(
        future: status,
        builder: (context, snapshot) {
          final value = snapshot.data;
          if (data) {
            final local = widget.backend.isLocalTarget;
            final path = local
                ? widget.backend.layout?.dataDir ?? value?.dataDirectory ?? ''
                : '';
            return _row(
              tr('Ledger data directory'),
              !local
                  ? tr('This workspace stores its files on the office server.')
                  : path.isNotEmpty
                  ? path
                  : snapshot.connectionState == ConnectionState.waiting
                  ? '…'
                  : tr('This service did not report a local data directory.'),
              trailing: widget.backend.layout == null || path.isEmpty
                  ? null
                  : OutlinedButton(
                      onPressed: () async {
                        final opened = await openLocalFile(path);
                        if (!opened && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                tr('Could not open the data directory.'),
                              ),
                            ),
                          );
                        }
                      },
                      child: Text(tr('Open folder')),
                    ),
            );
          }
          final label = switch (value?.odooStatus) {
            'configured' => tr('Configuration complete'),
            'missing' => tr('Incomplete configuration'),
            'invalid' => tr('Invalid configuration'),
            _ =>
              snapshot.connectionState == ConnectionState.waiting
                  ? '…'
                  : tr('Configuration status unavailable'),
          };
          return _row(
            tr('Odoo 18 vendor bills'),
            [
              label,
              if (value != null && value.odooCompany.isNotEmpty)
                value.odooCompany,
            ].join(' · '),
          );
        },
      );

  Future<void> _license() async {
    final text = await rootBundle.loadString('assets/licenses/Apache-2.0.txt');
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Apache License 2.0'),
        content: SizedBox(
          width: 680,
          child: SingleChildScrollView(child: SelectableText(text)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Close')),
          ),
        ],
      ),
    );
  }
}
