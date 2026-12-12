import 'package:flutter/material.dart';

import '../client_ledger.dart';
import '../desk_style.dart';
import '../l10n.dart';
import 'desktop_api.dart';

const monthlyBasisInvoiceDate = 'invoice_date';
const monthlyBasisApproved = 'approved';
Map<String, String> get monthlyBasisLabels => {
  monthlyBasisInvoiceDate: tr('By invoice date'),
  monthlyBasisApproved: tr('By review date'),
};

final _monthPattern = RegExp(r'^(?:19|20)\d{2}-(?:0[1-9]|1[0-2])$');

String normalizedMonthlyBasis(String basis) =>
    basis == monthlyBasisApproved ? basis : monthlyBasisInvoiceDate;

/// Months with approved invoices, newest first, per summary basis.
class MonthlyExportMonths {
  final List<String> invoiceDate;
  final List<String> approved;

  const MonthlyExportMonths({
    this.invoiceDate = const [],
    this.approved = const [],
  });

  factory MonthlyExportMonths.fromJson(Object? json) {
    List<String> read(String key) {
      final raw = json is Map ? json[key] : null;
      if (raw is! List) return const [];
      final months = {
        for (final item in raw)
          if (item is String && _monthPattern.hasMatch(item)) item,
      }.toList()..sort((a, b) => b.compareTo(a));
      return months;
    }

    return MonthlyExportMonths(
      invoiceDate: read(monthlyBasisInvoiceDate),
      approved: read(monthlyBasisApproved),
    );
  }

  List<String> forBasis(String basis) =>
      basis == monthlyBasisApproved ? approved : invoiceDate;
}

class MonthlyExportChoice {
  final String month;
  final String basis;

  const MonthlyExportChoice({required this.month, required this.basis});
}

String monthlyExportPath(DocFilter filter, String month, String basis) => Uri(
  path: '/api/export/monthly',
  queryParameters: {
    ...filter.exactQuery(),
    'month': month,
    'basis': normalizedMonthlyBasis(basis),
  },
).toString();

String monthlyExportFilename(String month, String basis) =>
    'billdesk-monthly-$month'
    '${normalizedMonthlyBasis(basis) == monthlyBasisApproved ? '-approved' : ''}'
    '.xlsx';

String monthlyMonthLabel(String month) {
  if (!_monthPattern.hasMatch(month)) return month;
  if (appLocale.value == english) return month;
  final parts = month.split('-');
  return tr('{0}-{1}', [parts[0], int.parse(parts[1])]);
}

Future<MonthlyExportChoice?> showMonthlyExportDialog(
  BuildContext context, {
  required Future<MonthlyExportMonths> Function() loadMonths,
  bool filtered = false,
}) {
  return showDialog<MonthlyExportChoice>(
    context: context,
    builder: (_) =>
        MonthlyExportDialog(loadMonths: loadMonths, filtered: filtered),
  );
}

class MonthlyExportDialog extends StatefulWidget {
  final Future<MonthlyExportMonths> Function() loadMonths;
  final bool filtered;

  const MonthlyExportDialog({
    super.key,
    required this.loadMonths,
    this.filtered = false,
  });

  @override
  State<MonthlyExportDialog> createState() => _MonthlyExportDialogState();
}

class _MonthlyExportDialogState extends State<MonthlyExportDialog> {
  MonthlyExportMonths? _months;
  Object? _error;
  String _basis = monthlyBasisInvoiceDate;
  String _month = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final months = await widget.loadMonths();
      if (!mounted) return;
      setState(() {
        _months = months;
        _month = _pick(months.forBasis(_basis), _month);
      });
    } catch (err) {
      if (mounted) setState(() => _error = err);
    }
  }

  String _pick(List<String> months, String previous) =>
      months.contains(previous) ? previous : (months.isEmpty ? '' : months[0]);

  void _setBasis(String basis) {
    setState(() {
      _basis = basis;
      _month = _pick(_months?.forBasis(basis) ?? const [], _month);
    });
  }

  @override
  Widget build(BuildContext context) {
    final months = _months?.forBasis(_basis) ?? const <String>[];
    final Widget body;
    final error = _error;
    if (error != null) {
      body = Text(
        error is DesktopApiException
            ? error.message
            : tr('Failed to load months: {0}', [error]),
        key: Key('monthly-export-error'),
        style: TextStyle(color: context.palette.orange),
      );
    } else if (_months == null) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: LinearProgressIndicator(minHeight: 2),
      );
    } else if (months.isEmpty) {
      body = Text(
        tr('No reviewed documents to summarize on this basis.'),
        key: Key('monthly-export-empty'),
        style: context.deskMeta,
      );
    } else {
      body = Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: context.palette.paper,
          border: Border.all(color: context.palette.hairline),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: Key('monthly-export-month'),
            value: _month,
            isExpanded: true,
            dropdownColor: context.palette.paper,
            items: [
              for (final month in months)
                DropdownMenuItem(
                  value: month,
                  child: Text(monthlyMonthLabel(month)),
                ),
            ],
            onChanged: (value) => setState(() => _month = value ?? _month),
          ),
        ),
      );
    }
    return AlertDialog(
      backgroundColor: context.palette.paper,
      shape: controlShape,
      title: Text(tr('Export monthly summary')),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<String>(
              key: const Key('monthly-export-basis'),
              showSelectedIcon: false,
              segments: [
                for (final entry in monthlyBasisLabels.entries)
                  ButtonSegment(
                    value: entry.key,
                    label: Text(entry.value, key: Key('basis-${entry.key}')),
                  ),
              ],
              selected: {_basis},
              onSelectionChanged: (selection) => _setBasis(selection.first),
            ),
            const SizedBox(height: 14),
            body,
            const SizedBox(height: 12),
            Text(
              widget.filtered
                  ? tr(
                      'Includes summaries by company and expense category, supplier totals, input VAT on special invoices, and details. Only reviewed documents matching the current filters are included.',
                    )
                  : tr(
                      'Includes summaries by company and expense category, supplier totals, input VAT on special invoices, and details.',
                    ),
              style: context.deskMeta,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel')),
        ),
        FilledButton(
          key: const Key('monthly-export-confirm'),
          onPressed: _month.isEmpty
              ? null
              : () => Navigator.pop(
                  context,
                  MonthlyExportChoice(month: _month, basis: _basis),
                ),
          child: Text(tr('Export Excel')),
        ),
      ],
    );
  }
}
