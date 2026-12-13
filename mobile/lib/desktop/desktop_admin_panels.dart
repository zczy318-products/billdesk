import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../client_ledger.dart';
import '../desk_style.dart';
import '../l10n.dart';
import 'backend_manager.dart';
import 'desktop_api.dart';
import 'desktop_models.dart';
import 'desktop_platform.dart';
import 'desktop_updater.dart';

/// Admin-only member and invitation management panel mirroring `static/members.js`.
class DesktopMembersPanel extends StatefulWidget {
  final DesktopApiClient api;
  final WorkspaceUser currentUser;

  const DesktopMembersPanel({
    super.key,
    required this.api,
    required this.currentUser,
  });

  @override
  State<DesktopMembersPanel> createState() => _DesktopMembersPanelState();
}

class _DesktopMembersPanelState extends State<DesktopMembersPanel> {
  MembersData? _data;
  bool _loading = true;
  bool _busy = false;
  ValueGetter<String>? _error;
  ValueGetter<String>? _status;
  final _emailController = TextEditingController();
  CreatedInvite? _lastInvite;
  String _lastEmailBody = '';
  Uri? _lastMailto;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await widget.api.listMembers();
      if (mounted) {
        setState(() {
          _data = data;
          _loading = false;
        });
      }
    } on DesktopApiException catch (err) {
      if (mounted) {
        setState(() {
          _error = () => err.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _createInvite() async {
    if (_busy) return;
    final email = _emailController.text.trim().toLowerCase();
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(email)) {
      setState(() => _error = () => tr('Enter a valid work email.'));
      return;
    }
    if (_data != null &&
        _data!.domain.isNotEmpty &&
        !email.endsWith('@${_data!.domain}')) {
      final domain = _data!.domain;
      setState(
        () => _error = () => tr(
          'You can only invite email addresses in the @{0} company domain.',
          [domain],
        ),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      final created = await widget.api.createInvite(email);
      final draft = buildInviteEmailDraft(
        email: created.email,
        inviteUrl: created.inviteUrl,
        formattedExpiry: formatTimestamp(created.expiresAt),
      );
      if (!mounted) return;
      setState(() {
        _lastInvite = created;
        _lastEmailBody = draft.body;
        _lastMailto = draft.mailtoUri;
        _emailController.clear();
        _status = () => tr(
          'One-time invitation link created. Opening a draft in your default email app. If you use webmail, copy the message body to send it.',
        );
      });
      await openExternalUri(draft.mailtoUri);
      await _load();
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = () => err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deactivateUser(WorkspaceUser user) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.paper,
        shape: controlShape,
        title: Text(tr('Deactivate member account')),
        content: Text(
          tr(
            'Deactivate “{0}”?\nAll active sessions for this member will end immediately.',
            [user.email],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Confirm deactivation')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await widget.api.deactivateUser(user.id);
      if (mounted) {
        setState(
          () => _status = () => tr(
            'Deactivated {0} and immediately ended all active sessions.',
            [user.email],
          ),
        );
      }
      await _load();
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = () => err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editScope(WorkspaceUser user) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    List<LedgerClient> clients;
    try {
      clients = await widget.api.listClients(all: true);
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = () => err.message);
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    final chosen = await showDialog<ClientScope>(
      context: context,
      builder: (_) => DesktopClientScopeDialog(
        email: user.email,
        clients: clients,
        initial: user.clientScope,
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final saved = await widget.api.updateUserScope(user.id, chosen);
      if (mounted) {
        setState(
          () => _status = () => tr(
            'Updated the entities assigned to {0}: {1}',
            [user.email, saved.summary],
          ),
        );
      }
      await _load();
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = () => err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _revokeInvite(WorkspaceInvite inv) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.paper,
        shape: controlShape,
        title: Text(tr('Revoke invitation')),
        content: Text(
          tr('Revoke the pending invitation link sent to “{0}”?', [inv.email]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Confirm revocation')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await widget.api.revokeInvite(inv.id);
      if (mounted) {
        setState(() {
          if (_lastInvite?.email == inv.email) _lastInvite = null;
          _status = () =>
              tr('Revoked the invitation link for {0}.', [inv.email]);
        });
      }
      await _load();
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = () => err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error?.call() ?? '';
    final status = _status?.call() ?? '';
    final data = _data;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (data != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              data.configuredWebOrigin
                  ? tr('Colleagues can access the workbench at {0}.', [
                      data.webOrigin,
                    ])
                  : tr(
                      'This invitation uses the local address {0}. Set up an internal HTTPS address before colleagues join from other computers.',
                      [data.webOrigin],
                    ),
              style: context.deskMeta,
            ),
          ),
        // Invite creation card
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: context.palette.paper,
            border: Border.all(color: context.palette.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr('Invite company members'),
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Text(
                data == null
                    ? tr(
                        'A draft will open in your default email app. The invitation link is valid for 72 hours.',
                      )
                    : tr(
                        'Invite colleagues at @{0}. Links are valid for 72 hours. Inviting the same email address again invalidates the previous link.',
                        [data.domain],
                      ),
                style: context.deskMeta,
              ),
              const SizedBox(height: 14),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _emailController,
                      enabled: !_busy,
                      onSubmitted: (_) => _createInvite(),
                      decoration: InputDecoration(
                        labelText: tr('Member’s work email'),
                        hintText: data == null
                            ? ''
                            : 'colleague@${data.domain}',
                        filled: true,
                        fillColor: context.palette.well,
                        border: const UnderlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton(
                    onPressed: _busy ? null : _createInvite,
                    child: Text(tr('Invite from my work email')),
                  ),
                ],
              ),
              if (error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    error,
                    style: TextStyle(
                      color: context.palette.errorInk,
                      fontSize: 13,
                    ),
                  ),
                ),
              if (status.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    status,
                    style: context.deskMeta.copyWith(
                      color: context.palette.ink,
                    ),
                  ),
                ),
              if (_lastInvite != null) ...[
                SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: context.palette.well,
                    border: Border.all(color: context.palette.hairline),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('One-time invitation link (valid until {0})', [
                          formatTimestamp(_lastInvite!.expiresAt),
                        ]),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 6),
                      SelectableText(
                        _lastInvite!.inviteUrl,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (_lastMailto != null)
                            FilledButton(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 38),
                                textStyle: const TextStyle(fontSize: 13),
                              ),
                              onPressed: () => openExternalUri(_lastMailto!),
                              child: Text(tr('Reopen email draft')),
                            ),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              shape: controlShape,
                              minimumSize: Size(0, 38),
                              side: BorderSide(color: context.palette.hairline),
                              foregroundColor: context.palette.ink,
                            ),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: _lastInvite!.inviteUrl),
                              );
                              if (mounted) {
                                setState(
                                  () =>
                                      _status = () =>
                                          tr('Invitation link copied.'),
                                );
                              }
                            },
                            child: Text(tr('Copy invitation link')),
                          ),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              shape: controlShape,
                              minimumSize: Size(0, 38),
                              side: BorderSide(color: context.palette.hairline),
                              foregroundColor: context.palette.ink,
                            ),
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: _lastEmailBody),
                              );
                              if (mounted) {
                                setState(
                                  () => _status = () => tr(
                                    'Message body copied. Paste it into webmail to send.',
                                  ),
                                );
                              }
                            },
                            child: Text(tr('Copy message body')),
                          ),
                          TextButton(
                            onPressed: () => setState(() => _lastInvite = null),
                            child: Text(tr('Collapse')),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),
        if (_loading && data == null)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (data != null) ...[
          _buildMembersTable(data.users),
          const SizedBox(height: 20),
          _buildInvitesTable(data.invites),
        ],
      ],
    );
  }

  Widget _buildMembersTable(List<WorkspaceUser> users) => Container(
    decoration: BoxDecoration(
      color: context.palette.paper,
      border: Border.all(color: context.palette.hairline),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 12),
          child: Row(
            children: [
              Text(
                tr('Workspace members'),
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              SizedBox(width: 10),
              Text(tr('Members: {0}', [users.length]), style: context.deskMeta),
            ],
          ),
        ),
        Divider(height: 1, color: context.palette.hairline),
        DataTable(
          headingRowColor: WidgetStateProperty.all(context.palette.well),
          horizontalMargin: 24,
          columns: [
            DataColumn(label: Text(tr('Work email'))),
            DataColumn(label: Text(tr('Role'))),
            DataColumn(label: Text(tr('Status'))),
            DataColumn(label: Text(tr('Assigned entities'))),
            DataColumn(label: Text(tr('Last sign-in'))),
            DataColumn(label: Text(tr('Actions'))),
          ],
          rows: [
            for (final user in users)
              DataRow(
                cells: [
                  DataCell(
                    Text(
                      user.email,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  DataCell(
                    Text(user.isAdmin ? tr('Administrator') : tr('Member')),
                  ),
                  DataCell(
                    Text(user.active ? tr('Active') : tr('Deactivated')),
                  ),
                  DataCell(
                    user.isAdmin
                        ? Text(tr('All entities'), style: context.deskMeta)
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                user.clientScope.summary,
                                key: Key('member-scope-${user.id}'),
                              ),
                              const SizedBox(width: 4),
                              TextButton(
                                key: Key('member-scope-edit-${user.id}'),
                                onPressed: _busy
                                    ? null
                                    : () => _editScope(user),
                                child: Text(tr('Configure')),
                              ),
                            ],
                          ),
                  ),
                  DataCell(
                    Text(
                      user.lastLoginAt == null
                          ? tr('Never signed in')
                          : formatTimestamp(user.lastLoginAt),
                    ),
                  ),
                  DataCell(
                    user.id == widget.currentUser.id
                        ? Text(tr('Current account'), style: context.deskMeta)
                        : user.active
                        ? TextButton(
                            style: TextButton.styleFrom(
                              foregroundColor: context.palette.errorInk,
                            ),
                            onPressed: _busy
                                ? null
                                : () => _deactivateUser(user),
                            child: Text(tr('Deactivate')),
                          )
                        : Text('—', style: context.deskMeta),
                  ),
                ],
              ),
          ],
        ),
      ],
    ),
  );

  Widget _buildInvitesTable(List<WorkspaceInvite> invites) => Container(
    decoration: BoxDecoration(
      color: context.palette.paper,
      border: Border.all(color: context.palette.hairline),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 12),
          child: Row(
            children: [
              Text(
                tr('Invitation history'),
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              SizedBox(width: 10),
              Text(
                tr('Invitations: {0}', [invites.length]),
                style: context.deskMeta,
              ),
            ],
          ),
        ),
        Divider(height: 1, color: context.palette.hairline),
        if (invites.isEmpty)
          Padding(
            padding: EdgeInsets.all(24),
            child: Text(tr('No invitations yet'), style: context.deskMeta),
          )
        else
          DataTable(
            headingRowColor: WidgetStateProperty.all(context.palette.well),
            horizontalMargin: 24,
            columns: [
              DataColumn(label: Text(tr('Invited email address'))),
              DataColumn(label: Text(tr('Status'))),
              DataColumn(label: Text(tr('Expires on'))),
              DataColumn(label: Text(tr('Actions'))),
            ],
            rows: [
              for (final inv in invites)
                DataRow(
                  cells: [
                    DataCell(
                      Text(
                        inv.email,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    DataCell(Text(inviteStatusNames[inv.status] ?? inv.status)),
                    DataCell(Text(formatTimestamp(inv.expiresAt))),
                    DataCell(
                      inv.status == 'pending'
                          ? TextButton(
                              style: TextButton.styleFrom(
                                foregroundColor: context.palette.errorInk,
                              ),
                              onPressed: _busy
                                  ? null
                                  : () => _revokeInvite(inv),
                              child: Text(tr('Revoke')),
                            )
                          : Text(
                              inv.usedAt != null ? tr('Used') : '—',
                              style: context.deskMeta,
                            ),
                    ),
                  ],
                ),
            ],
          ),
      ],
    ),
  );
}

/// Admin settings for AI fill, mirroring the section in `static/ai.js`.
class DesktopAiSettingsCard extends StatefulWidget {
  final DesktopApiClient api;
  final WorkspaceUser currentUser;

  const DesktopAiSettingsCard({
    super.key,
    required this.api,
    required this.currentUser,
  });

  @override
  State<DesktopAiSettingsCard> createState() => _DesktopAiSettingsCardState();
}

class _DesktopAiSettingsCardState extends State<DesktopAiSettingsCard> {
  AiSettings? _settings;
  String _provider = 'bailian';
  bool _enabled = false;
  bool _busy = false;
  ValueGetter<String>? _message;
  final _baseUrl = TextEditingController();
  final _model = TextEditingController();
  final _visionModel = TextEditingController();
  final _apiKey = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.currentUser.isAdmin) _load();
  }

  @override
  void dispose() {
    _baseUrl.dispose();
    _model.dispose();
    _visionModel.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  bool _stillValid(int startEpoch) => mounted && widget.api.epoch == startEpoch;

  void _fill(AiSettings settings) {
    setState(() {
      _settings = settings;
      _provider = settings.provider;
      _baseUrl.text = settings.baseUrl;
      _model.text = settings.model;
      _visionModel.text = settings.visionModel;
      _apiKey.clear();
      _enabled = settings.enabled;
    });
  }

  Future<void> _load() async {
    final startEpoch = widget.api.epoch;
    try {
      final settings = await widget.api.aiSettings();
      if (_stillValid(startEpoch)) _fill(settings);
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) setState(() => _message = () => err.message);
    }
  }

  Future<void> _run(Future<void> Function(int startEpoch) task) async {
    if (_busy || !mounted) return;
    final startEpoch = widget.api.epoch;
    setState(() => _busy = true);
    try {
      await task(startEpoch);
    } on DesktopStaleWorkspaceException {
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() => _run((startEpoch) async {
    try {
      final saved = await widget.api.saveAiSettings(
        provider: _provider,
        baseUrl: _baseUrl.text,
        model: _model.text,
        visionModel: _visionModel.text,
        apiKey: _apiKey.text,
        enabled: _enabled,
      );
      if (!_stillValid(startEpoch)) return;
      _fill(saved);
      setState(() => _message = () => tr('Saved.'));
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) {
        setState(
          () => _message = () => err.message == 'vision_invalid_model'
              ? tr('Enter a valid vision model name, such as qwen3-vl-plus.')
              : err.message,
        );
      }
    }
  });

  Future<void> _test() => _run((startEpoch) async {
    setState(
      () =>
          _message = () =>
              tr('Connecting to the model with the saved settings…'),
    );
    try {
      final label = await widget.api.testAi();
      if (_stillValid(startEpoch)) {
        setState(() => _message = () => tr('Connected to {0}.', [label]));
      }
    } on DesktopApiException catch (err) {
      if (_stillValid(startEpoch)) setState(() => _message = () => err.message);
    }
  });

  Widget _field(
    String key,
    String label,
    TextEditingController controller, {
    bool obscure = false,
    String? hint,
    String? helper,
  }) => SizedBox(
    width: 360,
    child: TextField(
      key: Key(key),
      controller: controller,
      enabled: !_busy,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helper,
        filled: true,
        fillColor: context.palette.well,
        border: const UnderlineInputBorder(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (!widget.currentUser.isAdmin) return const SizedBox.shrink();
    final message = _message?.call() ?? '';
    final settings = _settings;
    final saved = settings?.hasApiKey ?? false;
    final providers = settings?.providers ?? const <AiProvider>[];
    return Container(
      key: Key('ai-settings'),
      margin: const EdgeInsets.only(top: 20),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: context.palette.paper,
        border: Border(
          top: BorderSide(color: context.palette.actionInk, width: 2),
          left: BorderSide(color: context.palette.hairline),
          right: BorderSide(color: context.palette.hairline),
          bottom: BorderSide(color: context.palette.hairline),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('AI fill'),
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            tr(
              'During review, the model can fill in blank fields. It only updates the form. Changes are saved when you confirm the review.',
            ),
            style: context.deskMeta,
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 16,
            runSpacing: 12,
            children: [
              SizedBox(
                key: const Key('ai-provider'),
                width: 360,
                child: DropdownButtonFormField<String>(
                  // Re-seeds the selection once providers load or change.
                  key: ValueKey('ai-provider-${providers.length}-$_provider'),
                  initialValue: providers.any((p) => p.key == _provider)
                      ? _provider
                      : null,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: tr('Provider'),
                    filled: true,
                    fillColor: context.palette.well,
                    border: UnderlineInputBorder(),
                  ),
                  items: [
                    for (final provider in providers)
                      DropdownMenuItem(
                        value: provider.key,
                        child: Text(
                          serviceLabel(provider.name),
                          key: Key('ai-provider-${provider.key}'),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) {
                          if (value == null) return;
                          final preset = providers.firstWhere(
                            (p) => p.key == value,
                          );
                          setState(() {
                            _provider = value;
                            _baseUrl.text = preset.baseUrl;
                            _model.text = preset.model;
                            _visionModel.text = preset.visionModel;
                          });
                        },
                ),
              ),
              _field('ai-base-url', tr('API endpoint'), _baseUrl),
              _field('ai-model', tr('Model'), _model, helper: aiModelHint),
              _field('ai-vision-model', tr('Vision model'), _visionModel),
              _field(
                'ai-api-key',
                'API Key',
                _apiKey,
                obscure: true,
                hint: saved
                    ? tr('Saved. Leave blank to keep the current value')
                    : null,
                helper: saved ? tr('Saved') : tr('No API key saved'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Switch(
                key: const Key('ai-enabled'),
                value: _enabled,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _enabled = value),
              ),
              const SizedBox(width: 6),
              Text(
                tr('Enable AI fill'),
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          SizedBox(height: 6),
          Text(aiKeyNote, style: context.deskMeta),
          SizedBox(height: 4),
          Text(aiPrivacyNote, style: context.deskMeta),
          const SizedBox(height: 4),
          Text(
            tr(
              'With AI fill enabled, reviewers can confirm sending invoice images for a separate check. Supports images and PDFs up to 5 pages. Custom providers require a vision model.',
            ),
            style: context.deskMeta,
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              OutlinedButton(
                key: const Key('ai-test'),
                style: OutlinedButton.styleFrom(
                  shape: controlShape,
                  minimumSize: Size(0, 40),
                  side: BorderSide(color: context.palette.hairline),
                  foregroundColor: context.palette.ink,
                ),
                onPressed: _busy ? null : _test,
                child: Text(tr('Test connection')),
              ),
              const SizedBox(width: 8),
              FilledButton(
                key: const Key('ai-save'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 40),
                  textStyle: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                onPressed: _busy ? null : _save,
                child: Text(tr('Save')),
              ),
            ],
          ),
          if (message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                message,
                key: Key('ai-form-message'),
                style: context.deskMeta.copyWith(color: context.palette.ink),
              ),
            ),
        ],
      ),
    );
  }
}

/// Admin dialog choosing which company entities one member may handle.
class DesktopClientScopeDialog extends StatefulWidget {
  final String email;
  final List<LedgerClient> clients;
  final ClientScope initial;

  const DesktopClientScopeDialog({
    super.key,
    required this.email,
    required this.clients,
    required this.initial,
  });

  @override
  State<DesktopClientScopeDialog> createState() =>
      _DesktopClientScopeDialogState();
}

class _DesktopClientScopeDialogState extends State<DesktopClientScopeDialog> {
  late String _mode = widget.initial.isLimited ? 'limited' : 'all';
  late final Set<int> _ids = {...widget.initial.clientIds};
  late bool _includeUnassigned = widget.initial.includeUnassigned;

  List<LedgerClient> get _ordered => [...widget.clients]
    ..sort(
      (a, b) =>
          a.active == b.active ? a.id.compareTo(b.id) : (a.active ? -1 : 1),
    );

  ClientScope get _result => _mode == 'limited'
      ? ClientScope(
          mode: 'limited',
          clientIds: _ids.toList()..sort(),
          includeUnassigned: _includeUnassigned,
        )
      : ClientScope.all;

  @override
  Widget build(BuildContext context) {
    final limited = _mode == 'limited';
    return AlertDialog(
      backgroundColor: context.palette.paper,
      shape: controlShape,
      title: Text(tr('Assigned entities')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.email, style: context.deskMeta),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                key: const Key('scope-mode'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: 'all',
                    label: Text(tr('All entities'), key: Key('scope-mode-all')),
                  ),
                  ButtonSegment(
                    value: 'limited',
                    label: Text(
                      tr('Selected entities'),
                      key: Key('scope-mode-limited'),
                    ),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (selection) =>
                    setState(() => _mode = selection.first),
              ),
              if (limited) ...[
                const SizedBox(height: 8),
                if (widget.clients.isEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      tr(
                        'No companies configured yet. Add one under “Companies”.',
                      ),
                      style: context.deskMeta,
                    ),
                  ),
                for (final client in _ordered)
                  CheckboxListTile(
                    key: Key('scope-client-${client.id}'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _ids.contains(client.id),
                    onChanged: (value) => setState(() {
                      if (value == true) {
                        _ids.add(client.id);
                      } else {
                        _ids.remove(client.id);
                      }
                    }),
                    title: Text(
                      client.active
                          ? client.name
                          : tr('{0} (deactivated)', [client.name]),
                      style: client.active ? null : context.deskMeta,
                    ),
                  ),
                Divider(height: 1, color: context.palette.hairline),
                CheckboxListTile(
                  key: const Key('scope-unassigned'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _includeUnassigned,
                  onChanged: (value) =>
                      setState(() => _includeUnassigned = value ?? false),
                  title: Text(tr('Allow access to unassigned invoices')),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                tr(
                  'This member can only view and process invoices for the selected companies. The same limits apply to linked phones.',
                ),
                style: context.deskMeta,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          key: const Key('scope-save'),
          onPressed: () => Navigator.pop(context, _result),
          child: Text(tr('Save')),
        ),
      ],
    );
  }
}

/// Admin-only dialog to pair mobile phones via QR code or manual code and revoke paired devices.
class DesktopPairPhoneDialog extends StatefulWidget {
  final DesktopApiClient api;

  const DesktopPairPhoneDialog({super.key, required this.api});

  @override
  State<DesktopPairPhoneDialog> createState() => _DesktopPairPhoneDialogState();
}

class _DesktopPairPhoneDialogState extends State<DesktopPairPhoneDialog> {
  DevicesData? _devices;
  List<WorkspaceUser> _activeMembers = const [];
  int? _selectedOwnerId;
  PhoneInvitation? _invitation;
  int _remainingSeconds = 0;
  ValueGetter<String>? _message;
  bool _loading = true;
  bool _updatingDevice = false;
  Timer? _countdownTimer;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _init();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _invitation == null || _remainingSeconds <= 0) return;
      setState(() => _remainingSeconds--);
      if (_remainingSeconds == 0) {
        _refreshDevices();
      }
    });
    _pollTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _refreshDevices(),
    );
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    final startEpoch = widget.api.epoch;
    await _loadActiveMembers(expectedEpoch: startEpoch);
    if (!mounted || widget.api.epoch != startEpoch) return;
    await _refreshDevices(expectedEpoch: startEpoch);
    if (!mounted || widget.api.epoch != startEpoch) return;
    await _issueInvite(reuse: true);
  }

  Future<void> _loadActiveMembers({int? expectedEpoch}) async {
    final startEpoch = expectedEpoch ?? widget.api.epoch;
    try {
      final members = await widget.api.listMembers();
      if (!mounted || widget.api.epoch != startEpoch) return;
      final active = members.users.where((u) => u.active).toList();
      setState(() {
        _activeMembers = active;
        _selectedOwnerId ??= active.isNotEmpty ? active.first.id : null;
      });
    } on DesktopApiException {
      // Allow pairing to continue with server default owner when members list fails.
    }
  }

  Future<void> _refreshDevices({int? expectedEpoch}) async {
    final startEpoch = expectedEpoch ?? widget.api.epoch;
    if (!mounted || widget.api.epoch != startEpoch) return;
    try {
      final data = await widget.api.listDevices();
      if (!mounted || widget.api.epoch != startEpoch) return;
      setState(() {
        _devices = data;
        _loading = false;
        if (_invitation != null) {
          if (data.invitationId != _invitation!.id) {
            _invitation = null;
            _message = () => tr(
              'The pairing code has changed. You can generate a new QR code.',
            );
          } else if (data.invitationStatus == 'used') {
            _invitation = null;
            _message = () => tr(
              'Paired successfully. Generate a new QR code to connect another phone.',
            );
          } else if (data.invitationStatus != 'active') {
            _invitation = null;
            _message = () =>
                tr('The pairing code has expired. Generate a new QR code.');
          }
        }
      });
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (mounted && widget.api.epoch == startEpoch) {
        setState(() {
          _message = () => err.message;
          _loading = false;
        });
      }
    }
  }

  Future<void> _issueInvite({required bool reuse}) async {
    try {
      final inv = await widget.api.issueDeviceInvite(
        reuse: reuse,
        ownerUserId: _selectedOwnerId,
      );
      if (!mounted) return;
      setState(() {
        _invitation = inv;
        _selectedOwnerId = inv.ownerUserId ?? _selectedOwnerId;
        _remainingSeconds = inv.expiresIn;
        _message = null;
      });
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _message = () => err.message);
    }
  }

  Future<void> _bindDeviceOwner(PairedDevice device) async {
    if (_activeMembers.isEmpty || _updatingDevice) {
      await _loadActiveMembers();
      if (!mounted || _activeMembers.isEmpty) {
        setState(
          () =>
              _message = () =>
                  tr('No active workspace members available to link'),
        );
        return;
      }
    }
    var chosen =
        device.ownerUserId != null &&
            _activeMembers.any((u) => u.id == device.ownerUserId)
        ? device.ownerUserId!
        : _activeMembers.first.id;
    final selected = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: context.palette.paper,
          shape: controlShape,
          title: Text(tr('Link device to member')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr(
                  'Link “{0}” to an active workspace member. Confirmed reviews on this phone will be attributed to that member without pairing again.',
                  [device.name],
                ),
                style: context.deskMeta,
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<int>(
                initialValue: chosen,
                decoration: InputDecoration(
                  labelText: tr('Device owner'),
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (final user in _activeMembers)
                    DropdownMenuItem(
                      value: user.id,
                      child: Text(
                        user.isAdmin
                            ? tr('{0} (administrator)', [user.email])
                            : user.email,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) setDialogState(() => chosen = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, chosen),
              child: Text(tr('Confirm link')),
            ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    setState(() => _updatingDevice = true);
    try {
      final updated = await widget.api.bindDeviceOwner(
        deviceId: device.id,
        ownerUserId: selected,
      );
      if (!mounted) return;
      setState(() {
        _message = () =>
            tr('Linked “{0}” to {1}.', [updated.name, updated.ownerEmail]);
      });
      await _refreshDevices();
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _message = () => err.message);
    } finally {
      if (mounted) setState(() => _updatingDevice = false);
    }
  }

  Future<void> _revokeDevice(PairedDevice device) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: context.palette.paper,
        shape: controlShape,
        title: Text(tr('Unpair phone')),
        content: Text(tr('Revoke access for “{0}”?', [device.name])),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Unpair')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.revokeDevice(device.id);
      await _refreshDevices();
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _message = () => err.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final message = _message?.call() ?? '';
    final inv = _invitation;
    final qrData = inv == null ? null : parseReportLabQrSvg(inv.qrImage);
    final minutes = (_remainingSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (_remainingSeconds % 60).toString().padLeft(2, '0');

    return Dialog(
      backgroundColor: context.palette.paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.zero,
        side: BorderSide(color: context.palette.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 740),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(24, 14, 16, 14),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: context.palette.hairline),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('Connect phone'),
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: tr('Close'),
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      tr(
                        'Connect the phone and computer to the same network. In the Billdesk app, tap “Connect to workbench → Scan to pair”. Newly paired devices are linked to the member selected below so the server can record who confirmed each review.',
                      ),
                      style: context.deskMeta,
                    ),
                    if (_activeMembers.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        initialValue:
                            _activeMembers.any((u) => u.id == _selectedOwnerId)
                            ? _selectedOwnerId
                            : _activeMembers.first.id,
                        decoration: InputDecoration(
                          labelText: tr('Member for newly paired phones'),
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          for (final user in _activeMembers)
                            DropdownMenuItem(
                              value: user.id,
                              child: Text(
                                user.isAdmin
                                    ? tr('{0} (administrator)', [user.email])
                                    : user.email,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) {
                          if (v == null || v == _selectedOwnerId) return;
                          setState(() => _selectedOwnerId = v);
                          unawaited(_issueInvite(reuse: false));
                        },
                      ),
                    ],
                    const SizedBox(height: 16),
                    if (_loading)
                      const Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else if (inv != null) ...[
                      Center(
                        child: Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: context.palette.paper,
                            border: Border.all(color: context.palette.hairline),
                          ),
                          child: Column(
                            children: [
                              if (qrData != null)
                                SizedBox.square(
                                  dimension: 204,
                                  child: ColoredBox(
                                    color: Colors.white,
                                    child: CustomPaint(
                                      painter: QrSvgPainter(qrData),
                                    ),
                                  ),
                                )
                              else
                                SizedBox(
                                  width: 204,
                                  height: 204,
                                  child: Center(
                                    child: Text(
                                      tr(
                                        'QR code unavailable. Enter the code manually',
                                      ),
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 8),
                              Text(
                                tr('Single use · {0}:{1} remaining', [
                                  minutes,
                                  seconds,
                                ]),
                                style: context.deskMeta,
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: context.palette.well,
                          border: Border.all(color: context.palette.hairline),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tr('Workspace URL: {0}', [inv.address]),
                              style: context.deskMeta,
                            ),
                            if (inv.ownerEmail.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                tr('Member: {0}', [inv.ownerEmail]),
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: context.palette.ink,
                                ),
                              ),
                            ],
                            SizedBox(height: 4),
                            SelectableText(
                              inv.formattedCode,
                              style: context.deskFigure.copyWith(fontSize: 22),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                shape: controlShape,
                                minimumSize: Size(0, 36),
                                side: BorderSide(
                                  color: context.palette.hairline,
                                ),
                                foregroundColor: context.palette.ink,
                              ),
                              onPressed: () async {
                                await Clipboard.setData(
                                  ClipboardData(text: inv.link),
                                );
                                if (mounted) {
                                  setState(
                                    () =>
                                        _message = () =>
                                            tr('Pairing link copied.'),
                                  );
                                }
                              },
                              child: Text(tr('Copy pairing link')),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          shape: controlShape,
                          minimumSize: Size(0, 40),
                          side: BorderSide(color: context.palette.hairline),
                          foregroundColor: context.palette.ink,
                        ),
                        onPressed: () => _issueInvite(reuse: false),
                        child: Text(tr('Generate new QR code')),
                      ),
                    ),
                    if (message.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          message,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    const SizedBox(height: 20),
                    Text(
                      tr('Paired devices'),
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    SizedBox(height: 8),
                    if (_devices == null || _devices!.devices.isEmpty)
                      Text(tr('No paired devices yet'), style: context.deskMeta)
                    else
                      for (final dev in _devices!.devices)
                        Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: context.palette.hairline,
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      dev.name,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      formatTimestamp(dev.created),
                                      style: context.deskMeta,
                                    ),
                                    Text(
                                      dev.ownerEmail.isNotEmpty
                                          ? tr('Linked member: {0}', [
                                              dev.ownerEmail,
                                            ])
                                          : tr(
                                              'No member linked. Only uploads and drafts are available until you link a member for review.',
                                            ),
                                      style: dev.ownerEmail.isNotEmpty
                                          ? context.deskMeta.copyWith(
                                              color: context.palette.ink,
                                            )
                                          : context.deskMeta.copyWith(
                                              color: context.palette.orange,
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                              TextButton(
                                onPressed: _updatingDevice
                                    ? null
                                    : () => _bindDeviceOwner(dev),
                                child: Text(
                                  dev.ownerEmail.isNotEmpty
                                      ? tr('Change member')
                                      : tr('Link member'),
                                ),
                              ),
                              TextButton(
                                style: TextButton.styleFrom(
                                  foregroundColor: context.palette.errorInk,
                                ),
                                onPressed: _updatingDevice
                                    ? null
                                    : () => _revokeDevice(dev),
                                child: Text(tr('Unpair')),
                              ),
                            ],
                          ),
                        ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shows local backend status, runtime paths, and local-delivery vs test-update-feed status.
class DesktopServiceDialog extends StatefulWidget {
  final DesktopBackendManager backend;
  final DesktopUpdater updater;
  final Future<void> Function() onPrepareExit;

  const DesktopServiceDialog({
    super.key,
    required this.backend,
    required this.updater,
    required this.onPrepareExit,
  });

  @override
  State<DesktopServiceDialog> createState() => _DesktopServiceDialogState();
}

class _DesktopServiceDialogState extends State<DesktopServiceDialog> {
  bool _checking = false;
  bool _installing = false;
  ValueGetter<String>? _updateMessage;
  SignedUpdateRelease? _available;

  Future<void> _checkUpdate() async {
    setState(() {
      _checking = true;
      _updateMessage = null;
      _available = null;
    });
    try {
      final release = await widget.updater.checkForUpdate();
      if (!mounted) return;
      setState(() {
        _available = release;
        _updateMessage = () => release == null
            ? tr('Version v{0} is up to date.', [widget.updater.currentVersion])
            : tr('Signed release v{0} available: {1}', [
                release.version,
                release.notes,
              ]);
      });
    } on FormatException catch (err) {
      if (mounted) setState(() => _updateMessage = () => err.message);
    } catch (err) {
      if (mounted) {
        setState(
          () => _updateMessage = () => tr('Update check failed: {0}', [err]),
        );
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _installAndRestart() async {
    final release = _available;
    if (release == null || _installing) return;
    final blocked = widget.updater.maintenanceBlockReason(widget.backend);
    if (blocked != null) {
      setState(() => _updateMessage = () => blocked);
      return;
    }
    setState(() {
      _installing = true;
      _updateMessage = () => tr(
        'Downloading and verifying the SHA-256 hash, package identity and Ed25519 signature…',
      );
    });
    try {
      await widget.updater.performSafeMacOsUpdate(
        release: release,
        backend: widget.backend,
        beforeExit: widget.onPrepareExit,
        onProgress: (msg) {
          if (mounted) setState(() => _updateMessage = () => msg);
        },
      );
    } on FormatException catch (err) {
      if (mounted) {
        setState(() {
          _updateMessage = () => err.message;
          _installing = false;
        });
      }
    } catch (err) {
      if (mounted) {
        setState(() {
          _updateMessage = () => tr('Update installation failed: {0}', [err]);
          _installing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final updateMessage = _updateMessage?.call() ?? '';
    final layout = widget.backend.layout;
    return Dialog(
      backgroundColor: context.palette.paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.zero,
        side: BorderSide(color: context.palette.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('Service and delivery status'),
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Divider(height: 16, color: context.palette.hairline),
              _infoRow(
                tr('Workspace URL'),
                widget.backend.targetOrigin.toString(),
              ),
              _infoRow(
                tr('Backend status'),
                widget.backend.ownershipDescription,
              ),
              if (layout != null) ...[
                _infoRow(tr('Backend directory'), layout.backendDir),
                _infoRow(tr('Python runtime'), layout.pythonExecutable),
                _infoRow(tr('Ledger data directory'), layout.dataDir),
                _infoRow(
                  tr('OCR model directory'),
                  layout.modelsDir ??
                      tr('Default directory (loaded on demand)'),
                ),
              ],
              Divider(height: 24, color: context.palette.hairline),
              Text(
                tr('Version and update channel'),
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
              ),
              SizedBox(height: 6),
              Text(widget.updater.statusLabel, style: context.deskMeta),
              if (widget.updater.mode == UpdateChannelMode.localDeliveryOnly)
                Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    tr(
                      'This is a local desktop build. The official website and online OSS update feed are not enabled yet. To test local updates, launch with the test feed and public key environment variables set.',
                    ),
                    style: context.deskMeta,
                  ),
                ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      shape: controlShape,
                      minimumSize: Size(0, 40),
                      side: BorderSide(color: context.palette.hairline),
                      foregroundColor: context.palette.ink,
                    ),
                    onPressed:
                        (_checking ||
                            _installing ||
                            widget.updater.mode !=
                                UpdateChannelMode.configuredFeed)
                        ? null
                        : _checkUpdate,
                    child: Text(
                      _checking
                          ? tr('Checking…')
                          : tr('Check test update feed'),
                    ),
                  ),
                  if (_available != null)
                    FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 40),
                        textStyle: const TextStyle(fontSize: 14),
                      ),
                      onPressed: _installing ? null : _installAndRestart,
                      child: Text(
                        _installing
                            ? tr('Verifying and installing…')
                            : tr('Verify signature and upgrade to v{0}', [
                                _available!.version,
                              ]),
                      ),
                    ),
                ],
              ),
              if (updateMessage.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    updateMessage,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 104, child: Text(label, style: context.deskMeta)),
        Expanded(
          child: SelectableText(
            value,
            style: TextStyle(fontSize: 13, color: context.palette.ink),
          ),
        ),
      ],
    ),
  );
}
