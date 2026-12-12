import 'package:flutter/material.dart';

import 'client_ledger.dart';
import 'desk_style.dart';
import 'l10n.dart';

/// Shared review controls for client ownership, direction, kind, and tags.
class ClientReviewSection extends StatelessWidget {
  final bool locked;
  final DocClassification? classification;
  final Map<String, String> fields;
  final String clientId;
  final String direction;
  final TextEditingController invoiceKind;
  final TextEditingController tags;
  final bool confirmClient;
  final bool rememberRule;
  final TextEditingController ruleKeyword;
  final List<LedgerClient> catalog;
  final ClientCatalogPresence catalogPresence;
  final bool allowRememberRule;
  final ValueChanged<String>? onClientId;
  final ValueChanged<String>? onDirection;
  final ValueChanged<bool>? onConfirm;
  final ValueChanged<bool>? onRemember;
  final VoidCallback? onEdited;
  final VoidCallback? onRefreshCatalog;
  final bool refreshingCatalog;
  final bool? showSection;
  final bool showConfirmation;
  final Widget? ownershipDetails;

  const ClientReviewSection({
    super.key,
    required this.locked,
    required this.classification,
    required this.fields,
    required this.clientId,
    required this.direction,
    required this.invoiceKind,
    required this.tags,
    required this.confirmClient,
    required this.rememberRule,
    required this.ruleKeyword,
    required this.catalog,
    required this.catalogPresence,
    required this.allowRememberRule,
    this.onClientId,
    this.onDirection,
    this.onConfirm,
    this.onRemember,
    this.onEdited,
    this.onRefreshCatalog,
    this.refreshingCatalog = false,
    this.showSection,
    this.showConfirmation = true,
    this.ownershipDetails,
  });

  @override
  Widget build(BuildContext context) {
    if (!(showSection ?? documentShowsClassification(fields, classification))) {
      return const SizedBox.shrink();
    }
    final choices = clientChoices(
      selectedId: clientId,
      selectedName: fields['client_name'] ?? '',
      candidates: classification?.candidates ?? const [],
      catalog: catalog,
    );
    final hint = clientHintCaption(classification);
    final status = classification == null
        ? ''
        : classificationStatusLabel(classification!.status);
    final reason = classificationReasonLabel(
      classification?.reason.trim() ?? '',
    );
    final directionValue = directionChoices(direction).contains(direction)
        ? direction
        : '';

    return Container(
      key: Key('review-classification'),
      margin: const EdgeInsets.only(top: 16),
      decoration: BoxDecoration(
        border: Border.all(color: context.palette.hairline),
      ),
      child: Material(
        color: context.palette.well,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr('Company and classification'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                tr(
                  'The entry belongs to the company. Projects are tags and do not create additional entries.',
                ),
                style: context.deskMeta,
              ),
              if (status.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  reason.isEmpty
                      ? tr('Automatic classification: {0}', [status])
                      : tr('Automatic classification: {0} · {1}', [
                          status,
                          reason,
                        ]),
                  key: const Key('review-classification-reason'),
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.35,
                    color: classification?.needsExplicitResolution == true
                        ? context.palette.orange
                        : context.palette.ink,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (hint.isNotEmpty) ...[
                SizedBox(height: 4),
                Text(
                  hint,
                  key: const Key('review-client-hint'),
                  style: context.deskMeta,
                ),
              ],
              const SizedBox(height: 10),
              _label(context, tr('Assigned company')),
              if (catalogPresence == ClientCatalogPresence.absent &&
                  choices.isEmpty)
                Text(
                  tr(
                    'This workspace has no company directory. You cannot change the company.',
                  ),
                  key: Key('review-catalog-absent'),
                  style: context.deskMeta,
                )
              else if (locked)
                Text(
                  clientId.isEmpty
                      ? tr('Unspecified')
                      : clientNameFor(
                          clientId,
                          choices,
                          fields['client_name'] ?? '',
                        ),
                )
              else
                DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: const Key('review-client-field'),
                    isExpanded: true,
                    value: clientId.isEmpty ? null : clientId,
                    hint: Text(tr('Select a company'), style: context.deskMeta),
                    items: [
                      for (final choice in choices)
                        DropdownMenuItem(
                          value: '${choice.id}',
                          child: Text(
                            _choiceLabel(choice),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: onClientId == null
                        ? null
                        : (value) => onClientId!(value ?? ''),
                  ),
                ),
              if (!locked && onRefreshCatalog != null) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const Key('review-refresh-catalog'),
                    onPressed: refreshingCatalog ? null : onRefreshCatalog,
                    child: Text(
                      refreshingCatalog
                          ? tr('Loading company directory…')
                          : tr('Load company directory'),
                    ),
                  ),
                ),
              ],
              if (catalogPresence == ClientCatalogPresence.unknown)
                Text(
                  tr(
                    'Company directory not synced yet. You can still save drafts offline.',
                  ),
                  style: context.deskMeta,
                ),
              const SizedBox(height: 8),
              ?ownershipDetails,
              _label(context, tr('Direction')),
              DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: const Key('review-direction'),
                  isExpanded: true,
                  value: directionValue,
                  items: [
                    for (final value in directionChoices(direction))
                      DropdownMenuItem(
                        value: value,
                        child: Text(directionLabel(value)),
                      ),
                  ],
                  onChanged: locked || onDirection == null
                      ? null
                      : (value) => onDirection!(value ?? ''),
                ),
              ),
              const SizedBox(height: 8),
              _label(context, tr('Invoice type')),
              DropdownButtonFormField<String>(
                key: const Key('review-invoice-kind'),
                initialValue: invoiceKind.text,
                isExpanded: true,
                items: [
                  for (final kind in {
                    '',
                    ...invoiceKindValues,
                    invoiceKind.text,
                  })
                    DropdownMenuItem(
                      value: kind,
                      child: Text(
                        kind.isEmpty
                            ? tr('To confirm')
                            : invoiceKindLabel(kind),
                      ),
                    ),
                ],
                onChanged: locked
                    ? null
                    : (kind) {
                        invoiceKind.text = kind ?? '';
                        onEdited?.call();
                      },
              ),
              const SizedBox(height: 8),
              _label(context, tr('Project or tags')),
              TextField(
                key: const Key('review-tags'),
                controller: tags,
                readOnly: locked,
                onChanged: (_) => onEdited?.call(),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: tr(
                    'Separate tags with commas. Tags do not create entries',
                  ),
                  hintStyle: context.deskMeta,
                ),
              ),
              if (!locked) ...[
                if (showConfirmation)
                  CheckboxListTile(
                    key: const Key('review-confirm-client'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: confirmClient,
                    onChanged: onConfirm == null
                        ? null
                        : (value) => onConfirm!(value ?? false),
                    title: Text(tr('Confirm selected company')),
                    subtitle: Text(
                      tr(
                        'Confirmation is required when changing companies or resolving a conflict.',
                      ),
                      style: context.deskMeta,
                    ),
                  ),
                if (allowRememberRule)
                  CheckboxListTile(
                    key: const Key('review-remember-rule'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: rememberRule,
                    onChanged: onRemember == null
                        ? null
                        : (value) => onRemember!(value ?? false),
                    title: Text(tr('Remember rule for this company only')),
                    subtitle: Text(
                      tr(
                        'A supplier and item keyword are required. Only corrected categories and tags are saved.',
                      ),
                      style: context.deskMeta,
                    ),
                  ),
                if (allowRememberRule && rememberRule)
                  TextField(
                    key: const Key('review-rule-keyword'),
                    controller: ruleKeyword,
                    onChanged: (_) => onEdited?.call(),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: tr('Item keyword'),
                      hintText: tr('Example: copy paper'),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

String _choiceLabel(LedgerClient choice) {
  final name = choice.name.isEmpty
      ? tr('Company {0}', [choice.id])
      : choice.name;
  return choice.active ? name : tr('{0} (inactive)', [name]);
}

Widget _label(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.only(bottom: 2),
  child: Text(
    text,
    style: TextStyle(fontSize: 12, color: context.palette.secondaryInk),
  ),
);

List<String> directionChoices(String current) {
  const base = ['', 'purchase', 'sale'];
  if (current.isNotEmpty && !base.contains(current)) {
    return [...base, current];
  }
  return base;
}
