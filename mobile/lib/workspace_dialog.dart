import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n.dart';
import 'pair_scanner.dart';
import 'workspace_client.dart';

class PairWorkspaceDialog extends StatefulWidget {
  final bool fromBrowser;
  const PairWorkspaceDialog({super.key, this.fromBrowser = false});
  @override
  State<PairWorkspaceDialog> createState() => _PairWorkspaceDialogState();
}

class _PairWorkspaceDialogState extends State<PairWorkspaceDialog> {
  final address = TextEditingController();
  final code = TextEditingController();
  bool connecting = false;
  String error = '';

  @override
  void dispose() {
    address.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> scan() async {
    if (connecting || ModalRoute.of(context)?.isCurrent != true) return;
    FocusScope.of(context).unfocus();
    final link = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const PairScanner()),
    );
    if (mounted && link != null) await connect(link);
  }

  Future<void> paste() async {
    try {
      final clipboard = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted || connecting) return;
      final invite = parseDeskInvite(clipboard?.text ?? '');
      address.text = invite.address.toString();
      final value = (invite.pin + invite.code).toUpperCase();
      code.text = RegExp('.{4}').allMatches(value).map((m) => m[0]!).join('-');
      setState(() => error = '');
    } on FormatException {
      if (mounted) {
        setState(
          () => error = tr(
            'First select “Copy pairing link” on the computer or on the page opened by the QR code.',
          ),
        );
      }
    } on PlatformException {
      if (mounted) {
        setState(
          () => error = tr(
            'Allow pasting or use Billdesk to scan the QR code on the computer.',
          ),
        );
      }
    }
  }

  Future<void> connect([String? link]) async {
    if (connecting) return;
    FocusScope.of(context).unfocus();
    setState(() {
      connecting = true;
      error = '';
    });
    try {
      final client = await DeskClient.pair(
        link ?? address.text,
        link == null ? code.text : '',
      );
      if (mounted) Navigator.pop(context, client);
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is FormatException
              ? serviceLabel(e.message)
              : tr('Connection failed. Generate a new pairing code'),
        );
      }
    } finally {
      if (mounted) setState(() => connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !connecting,
    child: AlertDialog(
      title: Text(tr('Connect to workbench')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.fromBrowser
                  ? tr(
                      'Paste the pairing link, check the computer address and tap “Connect”.',
                    )
                  : tr(
                      'Connect your phone and computer to the same network, then select “Connect phone” in Billdesk on the computer.',
                    ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: connecting
                    ? null
                    : (widget.fromBrowser ? paste : scan),
                icon: Icon(
                  widget.fromBrowser
                      ? Icons.content_paste
                      : Icons.qr_code_scanner,
                ),
                label: Text(
                  widget.fromBrowser
                      ? tr('Paste pairing link')
                      : tr('Scan to pair'),
                ),
              ),
            ),
            TextButton.icon(
              onPressed: connecting
                  ? null
                  : (widget.fromBrowser ? scan : paste),
              icon: Icon(
                widget.fromBrowser
                    ? Icons.qr_code_scanner
                    : Icons.content_paste,
              ),
              label: Text(
                widget.fromBrowser
                    ? tr('Scan to pair')
                    : tr('Paste pairing link'),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              tr('Or enter manually'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: address,
              enabled: !connecting,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(
                labelText: tr('Workspace address'),
                hintText: tr('https://computer-address:8877'),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: code,
              enabled: !connecting,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              onSubmitted: (_) => connect(),
              decoration: InputDecoration(
                labelText: tr('Pairing code'),
                hintText: tr('Five groups shown on the computer'),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              tr(
                'New documents will go to the shared inbox once connected. You can choose which existing local documents to submit.',
              ),
              style: const TextStyle(fontSize: 13),
            ),
            if (error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(liveRegion: true, child: Text(error)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: connecting ? null : () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        OutlinedButton(
          onPressed: connecting ? null : () => connect(),
          child: Text(connecting ? tr('Connecting…') : tr('Connect')),
        ),
      ],
    ),
  );
}
