import 'package:flutter/material.dart';
import '../l10n.dart';

import '../desk_style.dart';
import 'backend_manager.dart';
import 'desktop_api.dart';
import 'desktop_models.dart';

/// Extracts a raw invite token from either a full `#invite=...` URL or a bare token string.
String extractInviteToken(String raw, {Uri? workspace}) {
  final value = raw.trim();
  final validToken = RegExp(r'^[A-Za-z0-9_-]+$');
  if (validToken.hasMatch(value)) return value;
  final link = Uri.tryParse(value);
  if (link == null ||
      !['https', 'http'].contains(link.scheme) ||
      link.host.isEmpty ||
      link.userInfo.isNotEmpty ||
      link.hasQuery ||
      (link.path.isNotEmpty && link.path != '/') ||
      !link.fragment.startsWith('invite=')) {
    return '';
  }
  final token = link.fragment.substring('invite='.length);
  if (!validToken.hasMatch(token)) return '';
  if (workspace != null && link.origin != workspace.origin) {
    throw FormatException(
      tr(
        'This invitation is for another workspace. Switch to its address in Connection settings first.',
      ),
    );
  }
  return token;
}

/// Shared desktop authentication gate supporting initial setup, member login, and invite activation.
class DesktopAuthGate extends StatefulWidget {
  final DesktopApiClient api;
  final DesktopBackendManager backend;
  final bool initialized;
  final String initialNotice;
  final ValueChanged<AuthStatus> onAuthenticated;
  final VoidCallback onConnectionSettings;

  const DesktopAuthGate({
    super.key,
    required this.api,
    required this.backend,
    required this.initialized,
    required this.onAuthenticated,
    required this.onConnectionSettings,
    this.initialNotice = '',
  });

  @override
  State<DesktopAuthGate> createState() => _DesktopAuthGateState();
}

enum _AuthMode { setup, login, invite }

class _DesktopAuthGateState extends State<DesktopAuthGate> {
  late _AuthMode _mode;
  bool _busy = false;
  String _error = '';
  late String _notice;

  // Setup controllers
  final _setupToken = TextEditingController();
  final _setupEmail = TextEditingController();
  final _setupPassword = TextEditingController();
  final _setupConfirm = TextEditingController();
  bool _showSetupPassword = false;

  // Login controllers
  final _loginEmail = TextEditingController();
  final _loginPassword = TextEditingController();
  bool _showLoginPassword = false;

  // Invite controllers
  final _inviteInput = TextEditingController();
  final _invitePassword = TextEditingController();
  final _inviteConfirm = TextEditingController();
  bool _showInvitePassword = false;
  InvitePreview? _invitePreview;
  String _verifiedInviteToken = '';

  @override
  void initState() {
    super.initState();
    _mode = widget.initialized ? _AuthMode.login : _AuthMode.setup;
    _notice = widget.initialNotice;
    if (!widget.initialized && widget.backend.canAutoReadBootstrapToken) {
      _fillLocalBootstrapToken(automatic: true);
    }
  }

  @override
  void didUpdateWidget(DesktopAuthGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialized != widget.initialized &&
        _mode != _AuthMode.invite) {
      _mode = widget.initialized ? _AuthMode.login : _AuthMode.setup;
    }
    if (oldWidget.initialNotice != widget.initialNotice &&
        widget.initialNotice.isNotEmpty) {
      _notice = widget.initialNotice;
    }
  }

  @override
  void dispose() {
    _setupToken.dispose();
    _setupEmail.dispose();
    _setupPassword.dispose();
    _setupConfirm.dispose();
    _loginEmail.dispose();
    _loginPassword.dispose();
    _inviteInput.dispose();
    _invitePassword.dispose();
    _inviteConfirm.dispose();
    super.dispose();
  }

  static bool _validEmail(String value) =>
      RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(value.trim());

  Future<void> _fillLocalBootstrapToken({bool automatic = false}) async {
    final backend = widget.backend;
    final origin = backend.targetOrigin;
    final pid = backend.managedPid;
    final token = await backend.readLocalBootstrapToken();
    if (!mounted ||
        _busy ||
        _mode != _AuthMode.setup ||
        backend != widget.backend ||
        !backend.canAutoReadBootstrapToken ||
        pid != backend.managedPid ||
        origin != widget.api.baseUri ||
        origin != backend.targetOrigin ||
        (automatic && _setupToken.text.isNotEmpty)) {
      return;
    }
    if (token == null) {
      setState(
        () => _error = tr(
          'Could not find bootstrap.token in the local data directory. Paste the setup code manually.',
        ),
      );
      return;
    }
    setState(() {
      _setupToken.text = token;
      _error = '';
      _notice = tr('Setup code loaded from the local data directory.');
    });
  }

  Future<void> _submitSetup() async {
    if (_busy) return;
    final token = _setupToken.text.trim();
    final email = _setupEmail.text.trim();
    final password = _setupPassword.text;
    final confirm = _setupConfirm.text;
    if (token.isEmpty) {
      setState(() => _error = tr('Enter the setup code from bootstrap.token.'));
      return;
    }
    if (!_validEmail(email)) {
      setState(() => _error = tr('Enter a valid work email.'));
      return;
    }
    if (password.length < 10 ||
        password.length > 128 ||
        password.trim().isEmpty) {
      setState(
        () => _error = tr(
          'Use 10 to 128 characters, including at least one non-space character.',
        ),
      );
      return;
    }
    if (confirm != password) {
      setState(() => _error = tr('Passwords do not match.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
      _notice = '';
    });
    try {
      final status = await widget.api.setupAdmin(
        bootstrapToken: token,
        email: email,
        password: password,
      );
      _setupToken.clear();
      _setupPassword.clear();
      _setupConfirm.clear();
      widget.onAuthenticated(status);
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submitLogin() async {
    if (_busy) return;
    final email = _loginEmail.text.trim();
    final password = _loginPassword.text;
    if (!_validEmail(email)) {
      setState(() => _error = tr('Enter a valid work email.'));
      return;
    }
    if (password.isEmpty) {
      setState(() => _error = tr('Enter your password.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
      _notice = '';
    });
    try {
      final status = await widget.api.login(email: email, password: password);
      _loginPassword.clear();
      widget.onAuthenticated(status);
    } on DesktopApiException catch (err) {
      _loginPassword.clear();
      if (mounted) setState(() => _error = err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _inspectInvite() async {
    if (_busy) return;
    final String token;
    try {
      token = extractInviteToken(
        _inviteInput.text,
        workspace: widget.api.baseUri,
      );
    } on FormatException catch (error) {
      setState(() => _error = error.message);
      return;
    }
    if (token.isEmpty) {
      setState(
        () => _error = tr(
          'Paste the invitation link or activation token from your administrator.',
        ),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
      _notice = '';
      _invitePreview = null;
    });
    try {
      final preview = await widget.api.inspectInvite(token);
      if (!mounted) return;
      setState(() {
        _invitePreview = preview;
        _verifiedInviteToken = token;
      });
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _activateInvite() async {
    if (_busy || _verifiedInviteToken.isEmpty) return;
    final password = _invitePassword.text;
    final confirm = _inviteConfirm.text;
    if (password.length < 10 ||
        password.length > 128 ||
        password.trim().isEmpty) {
      setState(
        () => _error = tr(
          'Use 10 to 128 characters, including at least one non-space character.',
        ),
      );
      return;
    }
    if (confirm != password) {
      setState(() => _error = tr('Passwords do not match.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final status = await widget.api.activateInvite(
        token: _verifiedInviteToken,
        password: password,
      );
      _inviteInput.clear();
      _invitePassword.clear();
      _inviteConfirm.clear();
      widget.onAuthenticated(status);
    } on DesktopApiException catch (err) {
      if (mounted) setState(() => _error = err.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  InputDecoration _fieldDecoration({
    required String label,
    String? hint,
    Widget? suffixIcon,
  }) => InputDecoration(
    labelText: label,
    hintText: hint,
    filled: true,
    fillColor: context.palette.well,
    suffixIcon: suffixIcon,
    border: UnderlineInputBorder(
      borderSide: BorderSide(color: context.palette.hairline, width: 1),
    ),
    enabledBorder: UnderlineInputBorder(
      borderSide: BorderSide(color: context.palette.hairline, width: 1),
    ),
    focusedBorder: UnderlineInputBorder(
      borderSide: BorderSide(color: context.palette.ink, width: 2),
    ),
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.palette.desk,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 480),
            child: Container(
              decoration: BoxDecoration(
                color: context.palette.paper,
                border: Border.all(color: context.palette.hairline),
              ),
              padding: const EdgeInsets.fromLTRB(32, 30, 32, 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Image.asset(
                        'assets/brand/ledger-mark.png',
                        width: 30,
                        height: 30,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        tr('Billdesk'),
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.6,
                        ),
                      ),
                      Container(
                        width: 1,
                        height: 18,
                        margin: const EdgeInsets.symmetric(horizontal: 12),
                        color: context.palette.hairline,
                      ),
                      Expanded(
                        child: Text(
                          widget.backend.isLocalTarget
                              ? tr('Local ledger')
                              : widget.backend.targetOrigin.authority,
                          style: context.deskMeta,
                        ),
                      ),
                      const LanguagePicker(),
                    ],
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _busy ? null : widget.onConnectionSettings,
                      style: TextButton.styleFrom(
                        foregroundColor: context.palette.secondaryInk,
                      ),
                      icon: const Icon(Icons.tune, size: 16),
                      label: Text(tr('Connection settings')),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    switch (_mode) {
                      _AuthMode.setup => tr('Create workspace administrator'),
                      _AuthMode.login => tr('Sign in to your workspace'),
                      _AuthMode.invite => tr('Activate your workspace account'),
                    },
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w900,
                      color: context.palette.ink,
                    ),
                  ),
                  if (_mode != _AuthMode.login) ...[
                    const SizedBox(height: 6),
                    Text(
                      _mode == _AuthMode.setup
                          ? tr(
                              'Use your setup code to create the first administrator account.',
                            )
                          : tr(
                              'Paste your invitation link, check your email address and set a password.',
                            ),
                      style: context.deskMeta,
                    ),
                  ],
                  if (_notice.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: context.palette.well,
                        border: Border.all(color: context.palette.hairline),
                      ),
                      child: Text(
                        tr(serviceLabel(_notice)),
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                  if (_error.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: context.palette.errorSurface,
                        border: Border.all(color: context.palette.errorInk),
                      ),
                      child: Text(
                        tr(serviceLabel(_error)),
                        style: TextStyle(
                          color: context.palette.errorInk,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  if (_mode == _AuthMode.setup) _buildSetupForm(),
                  if (_mode == _AuthMode.login) _buildLoginForm(),
                  if (_mode == _AuthMode.invite) _buildInviteForm(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSetupForm() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              key: const Key('setup-token-field'),
              controller: _setupToken,
              enabled: !_busy,
              obscureText: true,
              decoration: _fieldDecoration(
                label: tr('Local setup code'),
                hint: tr('bootstrap.token in the data directory'),
              ),
            ),
          ),
          if (widget.backend.canAutoReadBootstrapToken) ...[
            const SizedBox(width: 8),
            OutlinedButton(
              key: const Key('setup-autoread-token-button'),
              style: OutlinedButton.styleFrom(
                shape: controlShape,
                minimumSize: Size(0, 44),
                side: BorderSide(color: context.palette.hairline),
              ),
              onPressed: _busy ? null : _fillLocalBootstrapToken,
              child: Text(tr('Read code')),
            ),
          ],
        ],
      ),
      const SizedBox(height: 14),
      TextField(
        key: const Key('setup-email-field'),
        controller: _setupEmail,
        enabled: !_busy,
        keyboardType: TextInputType.emailAddress,
        decoration: _fieldDecoration(
          label: tr('Work email'),
          hint: tr('e.g. finance@company.com'),
        ),
      ),
      const SizedBox(height: 14),
      TextField(
        key: const Key('setup-password-field'),
        controller: _setupPassword,
        enabled: !_busy,
        obscureText: !_showSetupPassword,
        decoration: _fieldDecoration(
          label: tr('Set password (at least 10 characters)'),
          suffixIcon: IconButton(
            tooltip: _showSetupPassword
                ? tr('Hide password')
                : tr('Show password'),
            onPressed: () =>
                setState(() => _showSetupPassword = !_showSetupPassword),
            icon: Icon(
              _showSetupPassword
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 18,
            ),
          ),
        ),
      ),
      const SizedBox(height: 14),
      TextField(
        key: const Key('setup-confirm-field'),
        controller: _setupConfirm,
        enabled: !_busy,
        obscureText: !_showSetupPassword,
        onSubmitted: (_) => _submitSetup(),
        decoration: _fieldDecoration(label: tr('Confirm password')),
      ),
      const SizedBox(height: 22),
      FilledButton(
        key: const Key('setup-submit-button'),
        onPressed: _busy ? null : _submitSetup,
        child: Text(
          _busy ? tr('Setting up…') : tr('Set up and open workspace'),
        ),
      ),
    ],
  );

  Widget _buildLoginForm() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        key: const Key('login-email-field'),
        controller: _loginEmail,
        enabled: !_busy,
        keyboardType: TextInputType.emailAddress,
        textInputAction: TextInputAction.next,
        decoration: _fieldDecoration(
          label: tr('Work email'),
          hint: tr('e.g. finance@company.com'),
        ),
      ),
      const SizedBox(height: 14),
      TextField(
        key: const Key('login-password-field'),
        controller: _loginPassword,
        enabled: !_busy,
        obscureText: !_showLoginPassword,
        onSubmitted: (_) => _submitLogin(),
        decoration: _fieldDecoration(
          label: tr('Password'),
          suffixIcon: IconButton(
            tooltip: _showLoginPassword
                ? tr('Hide password')
                : tr('Show password'),
            onPressed: () =>
                setState(() => _showLoginPassword = !_showLoginPassword),
            icon: Icon(
              _showLoginPassword
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 18,
            ),
          ),
        ),
      ),
      const SizedBox(height: 22),
      FilledButton(
        key: const Key('login-submit-button'),
        onPressed: _busy ? null : _submitLogin,
        child: Text(_busy ? tr('Signing in…') : tr('Sign in')),
      ),
      SizedBox(height: 12),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(tr('Have an invitation?'), style: context.deskMeta),
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                    _mode = _AuthMode.invite;
                    _error = '';
                    _invitePreview = null;
                  }),
            child: Text(tr('Activate with link')),
          ),
        ],
      ),
    ],
  );

  Widget _buildInviteForm() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              key: const Key('invite-token-field'),
              controller: _inviteInput,
              onChanged: (_) {
                if (_invitePreview != null) {
                  setState(() {
                    _invitePreview = null;
                    _verifiedInviteToken = '';
                    _invitePassword.clear();
                    _inviteConfirm.clear();
                  });
                }
              },
              enabled: !_busy,
              decoration: _fieldDecoration(
                label: tr('Invitation link or token'),
                hint: tr('Paste a link with #invite=... or a token'),
              ),
              onSubmitted: (_) => _inspectInvite(),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              shape: controlShape,
              minimumSize: Size(0, 44),
              side: BorderSide(color: context.palette.hairline),
            ),
            onPressed: _busy ? null : _inspectInvite,
            child: Text(tr('Verify invitation')),
          ),
        ],
      ),
      if (_invitePreview != null) ...[
        SizedBox(height: 16),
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
                _invitePreview!.email,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                tr('Workspace domain @{0} · Expires {1}', [
                  _invitePreview!.domain,
                  formatTimestamp(_invitePreview!.expiresAt),
                ]),
                style: context.deskMeta,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          key: const Key('invite-password-field'),
          controller: _invitePassword,
          enabled: !_busy,
          obscureText: !_showInvitePassword,
          decoration: _fieldDecoration(
            label: tr('Set password (at least 10 characters)'),
            suffixIcon: IconButton(
              onPressed: () =>
                  setState(() => _showInvitePassword = !_showInvitePassword),
              icon: Icon(
                _showInvitePassword
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                size: 18,
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          key: const Key('invite-confirm-field'),
          controller: _inviteConfirm,
          enabled: !_busy,
          obscureText: !_showInvitePassword,
          onSubmitted: (_) => _activateInvite(),
          decoration: _fieldDecoration(label: tr('Confirm password')),
        ),
        const SizedBox(height: 20),
        FilledButton(
          key: const Key('invite-activate-button'),
          onPressed: _busy ? null : _activateInvite,
          child: Text(
            _busy ? tr('Activating…') : tr('Activate and open workspace'),
          ),
        ),
      ],
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                  _mode = widget.initialized
                      ? _AuthMode.login
                      : _AuthMode.setup;
                  _error = '';
                }),
          child: Text(tr('← Back to sign in')),
        ),
      ),
    ],
  );
}
