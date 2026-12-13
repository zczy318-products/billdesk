import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../bill.dart' show canonicalCurrency, categoryLabel;
import '../l10n.dart';

import '../desk_style.dart';
import 'desktop_api.dart';
import 'desktop_models.dart';
import 'desktop_monthly_export.dart' show monthlyMonthLabel;

part 'desktop_modern_dashboard.dart';

final _monthPattern = RegExp(r'^(?:19|20)\d{2}-(?:0[1-9]|1[0-2])$');
final _amountPattern = RegExp(r'^(-?)(\d{1,15})(?:\.(\d{1,2}))?$');

/// Exact cents of a decimal string such as "-12.5", or null.
int? dashboardCents(Object? value) {
  final match = _amountPattern.firstMatch('${value ?? ''}'.trim());
  if (match == null) return null;
  final cents =
      int.parse(match[2]!) * 100 + int.parse((match[3] ?? '').padRight(2, '0'));
  return match[1]!.isEmpty ? cents : -cents;
}

String dashboardMoney(String currency, int cents) {
  final prefix = switch (currency) {
    'CNY' => '¥ ',
    '' => '',
    _ => '$currency ',
  };
  final sign = cents < 0 ? '-' : '';
  return '$prefix$sign${ledgerAmount(cents.abs())}';
}

/// Whole yuan below 10,000, otherwise locale-specific compact units, for narrow bar labels.
String dashboardCompact(int cents) {
  final yuan = cents.abs() ~/ 100;
  final sign = cents < 0 ? '-' : '';
  if (yuan < 10000) {
    return sign +
        '$yuan'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  }
  if (appLocale.value == english) {
    return '$sign${yuan ~/ 1000}.${(yuan % 1000) ~/ 100}k';
  }
  return tr('{0}{1}.{2} ten thousand', [
    sign,
    yuan ~/ 10000,
    (yuan % 10000) ~/ 1000,
  ]);
}

String dashboardCurrentMonth([DateTime? now]) {
  final today = now ?? DateTime.now();
  return '${today.year}-${today.month.toString().padLeft(2, '0')}';
}

String dashboardShortMonth(String month) => !_monthPattern.hasMatch(month)
    ? ''
    : appLocale.value == english
    ? const [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec',
      ][int.parse(month.substring(5)) - 1]
    : tr('Month {0}', [int.parse(month.substring(5))]);

int _count(Object? value) => value is num && value > 0 ? value.toInt() : 0;

class DashboardTotal {
  final String currency;
  final int total;
  final int count;

  const DashboardTotal({
    required this.currency,
    required this.total,
    this.count = 0,
  });

  static List<DashboardTotal> listFrom(Object? raw) => [
    if (raw is List)
      for (final line in raw)
        if (line is Map &&
            line['currency'] is String &&
            dashboardCents(line['total']) != null)
          DashboardTotal(
            currency: line['currency'] as String,
            total: dashboardCents(line['total'])!,
            count: _count(line['count']),
          ),
  ];
}

class DashboardRanked {
  final String key;
  final String name;
  final String currency;
  final int total;
  final int count;

  const DashboardRanked({
    required this.key,
    required this.name,
    required this.currency,
    required this.total,
    required this.count,
  });

  static List<DashboardRanked> listFrom(Object? raw, String keyName) => [
    if (raw is List)
      for (final line in raw)
        if (line is Map && dashboardCents(line['total']) != null)
          DashboardRanked(
            key: '${line[keyName] ?? ''}',
            name: '${line['name'] ?? ''}',
            currency: '${line['currency'] ?? ''}',
            total: dashboardCents(line['total'])!,
            count: _count(line['count']),
          ),
  ];
}

class DashboardTrendMonth {
  final String month;
  final List<DashboardTotal> totals;

  const DashboardTrendMonth({required this.month, required this.totals});

  DashboardTotal? of(String currency) {
    for (final line in totals) {
      if (line.currency == currency) return line;
    }
    return null;
  }
}

class DashboardSource {
  final String key;
  final String name;
  final bool configured;
  final String lastRun;
  final bool? ok;
  final String message;

  const DashboardSource({
    required this.key,
    required this.name,
    this.configured = false,
    this.lastRun = '',
    this.ok,
    this.message = '',
  });

  String get statusLabel => ok == false
      ? tr('Failed')
      : ok == true
      ? tr('Healthy')
      : configured
      ? ''
      : tr('Not configured');

  String get runLabel {
    final match = RegExp(
      r'^(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2})',
    ).firstMatch(lastRun);
    return match == null
        ? tr('No runs yet')
        : tr('Last run {0} {1}', [match[1], match[2]]);
  }
}

class DashboardData {
  final int pending;
  final Map<String, int> kinds;
  final int processing;
  final String month;
  final int approvedCount;
  final List<DashboardTotal> totals;
  final List<DashboardTotal> previousTotals;
  final int deductibleTax;
  final List<DashboardRanked> byEntity;
  final List<DashboardRanked> byCategory;
  final List<DashboardTrendMonth> trend;
  final List<DashboardSource> sources;

  const DashboardData({
    this.pending = 0,
    this.kinds = const {},
    this.processing = 0,
    this.month = '',
    this.approvedCount = 0,
    this.totals = const [],
    this.previousTotals = const [],
    this.deductibleTax = 0,
    this.byEntity = const [],
    this.byCategory = const [],
    this.trend = const [],
    this.sources = const [],
  });

  factory DashboardData.fromJson(Object? json) {
    final body = json is Map ? json : const {};
    final todo = body['todo'] is Map ? body['todo'] as Map : const {};
    final month = body['month'] is Map ? body['month'] as Map : const {};
    final rawKinds = todo['kinds'] is Map ? todo['kinds'] as Map : const {};
    final rawTrend = body['trend'];
    final rawSources = body['sources'];
    final monthKey = '${month['month'] ?? ''}';
    return DashboardData(
      pending: _count(todo['pending']),
      kinds: {
        for (final kind in ReviewQueueData.kindOrder)
          kind: _count(rawKinds[kind]),
      },
      processing: _count(todo['processing']),
      month: _monthPattern.hasMatch(monthKey) ? monthKey : '',
      approvedCount: _count(month['approved_count']),
      totals: DashboardTotal.listFrom(month['totals']),
      previousTotals: DashboardTotal.listFrom(month['previous_totals']),
      deductibleTax: dashboardCents(month['deductible_tax']) ?? 0,
      byEntity: DashboardRanked.listFrom(month['by_entity'], 'client_id'),
      byCategory: DashboardRanked.listFrom(month['by_category'], 'category'),
      trend: [
        if (rawTrend is List)
          for (final entry in rawTrend)
            if (entry is Map &&
                _monthPattern.hasMatch('${entry['month'] ?? ''}'))
              DashboardTrendMonth(
                month: entry['month'] as String,
                totals: DashboardTotal.listFrom(entry['totals']),
              ),
      ],
      sources: [
        if (rawSources is List)
          for (final source in rawSources)
            if (source is Map && source['key'] is String)
              DashboardSource(
                key: source['key'] as String,
                name: '${source['name'] ?? source['key']}',
                configured: source['configured'] == true,
                lastRun: '${source['last_run'] ?? ''}',
                ok: source['ok'] is bool ? source['ok'] as bool : null,
                message: '${source['message'] ?? ''}',
              ),
      ],
    );
  }

  /// Change against the previous month, compared within one currency only.
  String changeOf(DashboardTotal line) {
    DashboardTotal? before;
    for (final item in previousTotals) {
      if (item.currency == line.currency) before = item;
    }
    if (before == null || before.total == 0) {
      return tr('No comparable total last month');
    }
    if (before.total == line.total) return tr('Unchanged from last month');
    final delta = line.total - before.total;
    final tenths =
        BigInt.from(delta.abs()) *
        BigInt.from(1000) ~/
        BigInt.from(before.total.abs());
    final ten = BigInt.from(10);
    final percent = '${tenths ~/ ten}.${tenths % ten}%';
    return delta > 0
        ? tr('Up {0} from last month', [percent])
        : tr('Down {0} from last month', [percent]);
  }
}

List<String> dashboardMonthOptions(String current, List<String> listed) {
  final months = <String>{
    if (_monthPattern.hasMatch(current))
      for (var offset = 0; offset < 6; offset++)
        dashboardCurrentMonth(
          DateTime(
            int.parse(current.substring(0, 4)),
            int.parse(current.substring(5)) - offset,
          ),
        ),
    for (final month in listed)
      if (_monthPattern.hasMatch(month)) month,
  }.toList()..sort((a, b) => b.compareTo(a));
  return months;
}

/// Overview of pending work, the month's approved totals, a six-month trend and intake status.
class DesktopDashboardPanel extends StatefulWidget {
  final DesktopApiClient api;

  /// Changes whenever the ledger changes; the overview reloads on change.
  final String refreshKey;
  final String month;
  final ValueChanged<String> onMonthChanged;
  final ValueChanged<String> onOpenQueue;
  final ValueChanged<String> onOpenEntity;
  final ValueChanged<String> onOpenSource;
  final VoidCallback onOpenInbox;
  final List<DesktopDoc> docs;
  final Future<void> Function(int docId)? onOpenDocumentReview;

  const DesktopDashboardPanel({
    super.key,
    required this.api,
    required this.refreshKey,
    required this.month,
    required this.onMonthChanged,
    required this.onOpenQueue,
    required this.onOpenEntity,
    required this.onOpenSource,
    required this.onOpenInbox,
    this.docs = const [],
    this.onOpenDocumentReview,
  });

  @override
  State<DesktopDashboardPanel> createState() => _DesktopDashboardPanelState();
}

class _DesktopDashboardPanelState extends State<DesktopDashboardPanel> {
  DashboardData? _data;
  String _error = '';
  List<String> _listed = const [];
  int _ticket = 0;
  int _monthsTicket = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(DesktopDashboardPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshKey != widget.refreshKey) {
      unawaited(_reload());
    } else if (oldWidget.month != widget.month) {
      unawaited(_load());
    }
  }

  Future<void> _reload() async {
    await Future.wait([_load(), _loadMonths()]);
  }

  Future<void> _load() async {
    final ticket = ++_ticket;
    try {
      final data = await widget.api.dashboard(month: widget.month);
      if (!mounted || ticket != _ticket) return;
      setState(() {
        _data = data;
        _error = '';
      });
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException catch (err) {
      if (!mounted || ticket != _ticket) return;
      setState(() => _error = err.message);
    }
  }

  Future<void> _loadMonths() async {
    final ticket = ++_monthsTicket;
    try {
      final months = await widget.api.exportMonths();
      if (!mounted || ticket != _monthsTicket) return;
      setState(() => _listed = months.invoiceDate);
    } on DesktopStaleWorkspaceException {
      return;
    } on DesktopApiException {
      return;
    }
  }

  void _pickMonth(String? month) {
    if (month == null) return;
    if (month != widget.month) {
      widget.onMonthChanged(month);
    } else if (_error.isNotEmpty) {
      unawaited(_load());
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (context.palette.modern) {
      if (data == null || _error.isNotEmpty) {
        return _Card(
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _error.isEmpty ? tr('Loading overview…') : _error,
                  key: Key(
                    data == null ? 'dashboard-status' : 'dashboard-error',
                  ),
                  style: _error.isEmpty
                      ? context.deskMeta
                      : context.deskMeta.copyWith(
                          color: context.palette.errorInk,
                        ),
                ),
              ),
              if (_error.isNotEmpty)
                TextButton(onPressed: _reload, child: Text(tr('Retry'))),
            ],
          ),
        );
      }
      return _ModernDashboard(
        panel: widget,
        data: data,
        months: dashboardMonthOptions(dashboardCurrentMonth(), [
          ..._listed,
          widget.month,
          data.month,
        ]),
        pickMonth: _pickMonth,
        sources: _buildSources(data),
        rankings: _buildRankings(data),
      );
    }
    if (data == null) {
      return _Card(
        child: Text(
          _error.isEmpty ? tr('Loading overview…') : _error,
          key: Key('dashboard-status'),
          style: _error.isEmpty
              ? context.deskMeta
              : TextStyle(color: context.palette.errorInk, fontSize: 14),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 900;
        final month = _buildMonth(data);
        final side = [
          _buildTrend(data),
          const SizedBox(height: 16),
          _buildSources(data),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  _error,
                  key: Key('dashboard-error'),
                  style: TextStyle(
                    color: context.palette.errorInk,
                    fontSize: 14,
                  ),
                ),
              ),
            _buildTodo(data),
            const SizedBox(height: 16),
            if (wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: month),
                  const SizedBox(width: 16),
                  Expanded(
                    flex: 2,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: side,
                    ),
                  ),
                ],
              )
            else ...[
              month,
              const SizedBox(height: 16),
              ...side,
            ],
          ],
        );
      },
    );
  }

  Widget _buildTodo(DashboardData data) {
    final kinds = [
      for (final kind in ReviewQueueData.kindOrder)
        if ((data.kinds[kind] ?? 0) > 0) kind,
    ];
    return _Card(
      key: const Key('dashboard-todo'),
      child: Wrap(
        spacing: 32,
        runSpacing: 14,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('Pending'), style: context.deskSection),
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    '${data.pending}',
                    key: Key('dashboard-pending'),
                    style: context.deskFigure.copyWith(fontSize: 44),
                  ),
                  SizedBox(width: 6),
                  Text(tr('invoices'), style: context.deskMeta),
                ],
              ),
            ],
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (data.pending == 0)
                  Text(tr('No pending invoices.'), style: context.deskMeta),
                if (kinds.isNotEmpty)
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final kind in kinds)
                        ActionChip(
                          key: Key('dashboard-kind-$kind'),
                          label: Text(
                            '${reviewQueueKindNames[kind] ?? kind} ${data.kinds[kind]}',
                          ),
                          shape: controlShape,
                          side: BorderSide(color: context.palette.hairline),
                          backgroundColor: context.palette.paper,
                          labelStyle: TextStyle(
                            fontSize: 13,
                            color: context.palette.ink,
                          ),
                          onPressed: () => widget.onOpenQueue(kind),
                        ),
                    ],
                  ),
                if (data.processing > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    tr('{0} still processing', [data.processing]),
                    key: Key('dashboard-processing'),
                    style: context.deskMeta,
                  ),
                ],
              ],
            ),
          ),
          OutlinedButton(
            key: const Key('dashboard-open-inbox'),
            style: OutlinedButton.styleFrom(
              shape: controlShape,
              minimumSize: Size(0, 38),
              side: BorderSide(color: context.palette.hairline),
              foregroundColor: context.palette.ink,
            ),
            onPressed: widget.onOpenInbox,
            child: Text(tr('Open inbox')),
          ),
        ],
      ),
    );
  }

  Widget _buildMonth(DashboardData data) {
    final current = dashboardCurrentMonth();
    final options = dashboardMonthOptions(current, [
      ..._listed,
      widget.month,
      data.month,
    ]);
    final isCurrent = data.month == current;
    return _Card(
      key: const Key('dashboard-month'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  isCurrent ? tr('This month') : monthlyMonthLabel(data.month),
                  key: Key('dashboard-month-title'),
                  style: context.deskSection,
                ),
              ),
              DropdownButton<String>(
                key: const Key('dashboard-month-picker'),
                value: options.contains(data.month) ? data.month : null,
                underline: const SizedBox.shrink(),
                items: [
                  for (final month in options)
                    DropdownMenuItem(
                      value: month,
                      child: Text(
                        month == current
                            ? tr('This month ({0})', [monthlyMonthLabel(month)])
                            : monthlyMonthLabel(month),
                      ),
                    ),
                ],
                onChanged: _pickMonth,
              ),
            ],
          ),
          Text(
            tr('Approved invoices by issue date, grouped by currency.'),
            style: context.deskMeta,
          ),
          const SizedBox(height: 14),
          if (data.approvedCount == 0)
            Text(
              isCurrent
                  ? tr('No approved invoices yet this month.')
                  : tr('No approved invoices for this month.'),
              key: Key('dashboard-month-empty'),
              style: context.deskMeta.copyWith(fontSize: 14),
            )
          else ...[
            Wrap(
              spacing: 40,
              runSpacing: 16,
              children: [
                for (final line in data.totals)
                  Column(
                    key: Key('dashboard-total-${line.currency}'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('Approved total · {0}', [line.currency]),
                        style: context.deskMeta,
                      ),
                      Text(
                        dashboardMoney(line.currency, line.total),
                        style: context.deskFigure.copyWith(fontSize: 32),
                      ),
                      Text(data.changeOf(line), style: context.deskMeta),
                      Text(
                        tr('{0} invoices', [line.count]),
                        style: context.deskMeta,
                      ),
                    ],
                  ),
              ],
            ),
            SizedBox(height: 14),
            context.palette.rule,
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Wrap(
                spacing: 40,
                runSpacing: 6,
                children: [
                  _Fact(
                    tr('Approved invoices'),
                    tr('{0} invoices', [data.approvedCount]),
                  ),
                  _Fact(
                    tr('Deductible VAT (special invoices)'),
                    dashboardMoney('CNY', data.deductibleTax),
                    key: const Key('dashboard-deductible'),
                  ),
                ],
              ),
            ),
            context.palette.rule,
            const SizedBox(height: 14),
            _buildRankings(data),
          ],
        ],
      ),
    );
  }

  Widget _buildRankings(DashboardData data) => LayoutBuilder(
    builder: (context, constraints) {
      final entities = _RankedList(
        title: tr('By company'),
        keyPrefix: 'dashboard-entity',
        items: data.byEntity,
        label: (item) => item.key.isEmpty ? tr('Unassigned') : item.name,
        onTap: (item) => widget.onOpenEntity(item.key),
      );
      final categories = _RankedList(
        title: tr('By expense category'),
        keyPrefix: 'dashboard-category',
        items: data.byCategory,
        label: (item) =>
            item.key.isEmpty ? tr('Uncategorized') : categoryLabel(item.name),
      );
      if (constraints.maxWidth < 520) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [entities, const SizedBox(height: 16), categories],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: entities),
          const SizedBox(width: 20),
          Expanded(child: categories),
        ],
      );
    },
  );

  Widget _buildTrend(DashboardData data) {
    final values = [
      for (final entry in data.trend) (entry: entry, line: entry.of('CNY')),
    ];
    final top = values.fold<int>(
      0,
      (max, item) =>
          item.line != null && item.line!.total > max ? item.line!.total : max,
    );
    final others = [
      for (final entry in data.trend)
        if (entry.totals.any((line) => line.currency != 'CNY'))
          tr('{0}: {1}', [
            dashboardShortMonth(entry.month),
            [
              for (final line in entry.totals)
                if (line.currency != 'CNY')
                  tr('{0} ({1} invoices)', [
                    dashboardMoney(line.currency, line.total),
                    line.count,
                  ]),
            ].join(tr(', ')),
          ]),
    ];
    final hasCny = values.any((item) => (item.line?.count ?? 0) > 0);
    return _Card(
      key: Key('dashboard-trend'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('Last 6 months'), style: context.deskSection),
          Text(tr('Approved CNY totals.'), style: context.deskMeta),
          SizedBox(height: 14),
          if (!hasCny)
            Text(
              tr('No approved CNY invoices in the last 6 months.'),
              style: context.deskMeta,
            )
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final item in values)
                  Expanded(
                    child: Tooltip(
                      message: tr('{0}, {1} invoices', [
                        dashboardMoney('CNY', item.line?.total ?? 0),
                        item.line?.count ?? 0,
                      ]),
                      child: Column(
                        key: Key('dashboard-bar-${item.entry.month}'),
                        children: [
                          Text(
                            (item.line?.count ?? 0) > 0
                                ? dashboardCompact(item.line!.total)
                                : '—',
                            style: context.deskMeta.copyWith(fontSize: 11),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          SizedBox(height: 4),
                          Container(
                            width: 40,
                            height: 120,
                            color: context.palette.well,
                            alignment: Alignment.bottomCenter,
                            child: FractionallySizedBox(
                              heightFactor: _barFactor(
                                item.line?.total ?? 0,
                                top,
                              ),
                              widthFactor: 1,
                              child: ColoredBox(
                                color: context.palette.actionInk,
                              ),
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            dashboardShortMonth(item.entry.month),
                            style: context.deskMeta.copyWith(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          for (final line in others)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                tr('Other currencies · {0}', [line]),
                style: context.deskMeta,
              ),
            ),
        ],
      ),
    );
  }

  static double _barFactor(int value, int top) {
    if (top <= 0 || value <= 0) return 0;
    final factor = value / top;
    return factor < 0.02 ? 0.02 : factor;
  }

  Widget _buildSources(DashboardData data) => _Card(
    key: Key('dashboard-sources'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(tr('Sources'), style: context.deskSection),
        const SizedBox(height: 6),
        for (final source in data.sources) ...[
          _SourceStatus(
            source: source,
            onOpen: () => widget.onOpenSource(source.key),
          ),
          if (source != data.sources.last) context.palette.rule,
        ],
      ],
    ),
  );
}

class _Card extends StatelessWidget {
  final Widget child;

  const _Card({super.key, required this.child});

  @override
  Widget build(BuildContext context) => context.palette.modern
      ? _ModernCard(child: child)
      : Container(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 20),
          decoration: BoxDecoration(
            color: context.palette.paper,
            border: Border(
              top: BorderSide(color: context.palette.actionInk, width: 2),
              left: BorderSide(color: context.palette.hairline),
              right: BorderSide(color: context.palette.hairline),
              bottom: BorderSide(color: context.palette.hairline),
            ),
          ),
          child: child,
        );
}

class _Fact extends StatelessWidget {
  final String label;
  final String value;

  const _Fact(this.label, this.value, {super.key});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(label, style: context.deskMeta),
      SizedBox(width: 10),
      Text(
        value,
        style: TextStyle(
          color: context.palette.ink,
          fontSize: 14,
          fontWeight: FontWeight.w700,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    ],
  );
}

class _RankedList extends StatelessWidget {
  final String title;
  final String keyPrefix;
  final List<DashboardRanked> items;
  final String Function(DashboardRanked) label;
  final ValueChanged<DashboardRanked>? onTap;

  const _RankedList({
    required this.title,
    required this.keyPrefix,
    required this.items,
    required this.label,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        title,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          color: context.palette.ink,
        ),
      ),
      const SizedBox(height: 6),
      for (var i = 0; i < items.length; i++) ...[
        InkWell(
          key: Key('$keyPrefix-$i'),
          onTap: onTap == null ? null : () => onTap!(items[i]),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label(items[i]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: context.palette.ink,
                        ),
                      ),
                      Text(
                        tr('{0} invoices', [items[i].count]),
                        style: context.deskMeta.copyWith(fontSize: 12),
                      ),
                    ],
                  ),
                ),
                Text(
                  context.palette.modern && !_knownCurrency(items[i].currency)
                      ? tr('Unknown currency')
                      : dashboardMoney(items[i].currency, items[i].total),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: context.palette.ink,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
        context.palette.rule,
      ],
    ],
  );
}

class _SourceStatus extends StatelessWidget {
  final DashboardSource source;
  final VoidCallback onOpen;

  const _SourceStatus({required this.source, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final failed = source.ok == false;
    final tone = failed
        ? context.palette.errorInk
        : context.palette.secondaryInk;
    return Padding(
      key: Key('dashboard-source-${source.key}'),
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tr(serviceLabel(source.name)),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: context.palette.ink,
                  ),
                ),
              ),
              if (source.statusLabel.isNotEmpty)
                Text(
                  source.statusLabel,
                  style: TextStyle(fontSize: 13, color: tone),
                ),
            ],
          ),
          if (source.message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                source.key == 'mail' && failed
                    ? source.message
                    : tr(serviceLabel(source.message)),
                style: TextStyle(fontSize: 13, color: tone),
              ),
            ),
          Row(
            children: [
              Expanded(child: Text(source.runLabel, style: context.deskMeta)),
              TextButton(
                key: Key('dashboard-open-source-${source.key}'),
                style: TextButton.styleFrom(
                  foregroundColor: context.palette.ink,
                  minimumSize: const Size(0, 32),
                ),
                onPressed: onOpen,
                child: Text(tr('View source →')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
