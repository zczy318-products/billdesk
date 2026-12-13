part of 'desktop_dashboard.dart';

class _ModernCard extends StatelessWidget {
  final Widget child;
  final bool inset;
  const _ModernCard({super.key, required this.child, this.inset = true});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Material(
      color: p.paper,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(p.compact ? 9 : 14),
        side: BorderSide(color: p.hairline),
      ),
      child: inset
          ? Padding(padding: EdgeInsets.all(p.compact ? 16 : 20), child: child)
          : child,
    );
  }
}

TextStyle _heading(BuildContext context) =>
    context.deskSection.copyWith(fontSize: 16);

Widget _line(String text, TextStyle style, {TextAlign? align, Key? key}) =>
    Text(
      text,
      key: key,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style,
      textAlign: align,
    );

bool _needsCheck(DesktopDoc doc) =>
    doc.status == 'failed' ||
    doc.mismatch ||
    doc.status == 'mismatch' ||
    doc.issues.isNotEmpty;

class _ModernDashboard extends StatelessWidget {
  final DesktopDashboardPanel panel;
  final DashboardData data;
  final List<String> months;
  final ValueChanged<String?> pickMonth;
  final Widget sources, rankings;

  const _ModernDashboard({
    required this.panel,
    required this.data,
    required this.months,
    required this.pickMonth,
    required this.sources,
    required this.rankings,
  });

  @override
  Widget build(BuildContext context) {
    final pending = panel.docs
        .where((d) => const {'review', 'failed', 'mismatch'}.contains(d.status))
        .toList();
    final checks = pending.where(_needsCheck).length;
    final approved = panel.docs.where((d) => d.isApproved).length;
    // The month count is a subset of the all-time visible documents.
    final consistent =
        approved >= data.approvedCount &&
        pending.length == data.pending &&
        panel.docs.where((d) => d.isProcessing).length == data.processing &&
        panel.docs.length == approved + pending.length + data.processing;
    final compact = context.palette.compact;
    return LayoutBuilder(
      builder: (context, size) {
        final wide = size.maxWidth >= 700;
        final gap = compact || size.maxWidth < 900 ? 14.0 : 20.0;
        final right = wide
            ? math.max(300.0, (size.maxWidth - gap) * .38)
            : size.maxWidth;
        final left = wide ? size.maxWidth - gap - right : size.maxWidth;
        final height =
            (compact ? 252.0 : 286.0) +
            math.max(0.0, MediaQuery.textScalerOf(context).scale(13) - 13) * 7;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: gap,
          children: [
            Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                SizedBox(
                  width: left,
                  height: height,
                  child: _AmountPanel(
                    data: data,
                    months: months,
                    pickMonth: pickMonth,
                    month: data.month.isEmpty ? panel.month : data.month,
                  ),
                ),
                SizedBox(
                  width: right,
                  height: height,
                  child: _ReviewProgress(
                    data: data,
                    approved: consistent ? approved : null,
                    checks: consistent ? checks : null,
                    panel: panel,
                  ),
                ),
              ],
            ),
            _PendingTable(
              panel: panel,
              data: data,
              pending: pending,
              checks: checks,
            ),
            if (data.approvedCount > 0)
              _ModernCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: [
                    Wrap(
                      spacing: 20,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          '${monthlyMonthLabel(data.month)} · ${tr('Monthly summary')}',
                          style: _heading(context),
                        ),
                        Text(
                          tr('{0} invoices', [data.approvedCount]),
                          style: context.deskMeta,
                        ),
                        if (data.totals.any((t) => t.currency == 'CNY'))
                          Text(
                            '${tr('Deductible VAT (special invoices)')}  ${dashboardMoney('CNY', data.deductibleTax)}',
                            key: const Key('dashboard-deductible'),
                            style: context.deskMeta,
                          ),
                      ],
                    ),
                    Text(
                      tr(
                        'Approved invoices by issue date, grouped by currency.',
                      ),
                      style: context.deskMeta,
                    ),
                    rankings,
                  ],
                ),
              ),
            if (data.sources.isNotEmpty) sources,
          ],
        );
      },
    );
  }
}

bool _knownCurrency(String code) =>
    code.isNotEmpty && canonicalCurrency(code) == code;

class _AmountPanel extends StatefulWidget {
  final DashboardData data;
  final List<String> months;
  final String month;
  final ValueChanged<String?> pickMonth;
  const _AmountPanel({
    required this.data,
    required this.months,
    required this.month,
    required this.pickMonth,
  });

  @override
  State<_AmountPanel> createState() => _AmountPanelState();
}

class _AmountPanelState extends State<_AmountPanel> {
  String? _currency;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final data = widget.data;
    // An unrecognized currency bucket cannot support comparisons.
    final codes = <String>{
      for (final line in data.totals) line.currency,
      for (final month in data.trend.reversed)
        for (final line in month.totals) line.currency,
    };
    codes.removeWhere((code) => !_knownCurrency(code));
    final code = codes.contains(_currency) ? _currency : codes.firstOrNull;
    final current = data.totals
        .where((line) => line.currency == code)
        .firstOrNull;

    final style = context.deskMeta.copyWith(fontWeight: FontWeight.w600);
    return _ModernCard(
      key: const Key('dashboard-month'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Tooltip(
                        message: tr('By invoice date'),
                        child: _line(tr('Approved amount'), _heading(context)),
                      ),
                    ),
                    if (code != null) ...[
                      const SizedBox(width: 8),
                      codes.length == 1
                          ? _line(code, style)
                          : PopupMenuButton<String>(
                              key: const Key('dashboard-currency'),
                              tooltip: tr('Currency'),
                              initialValue: code,
                              onSelected: (value) =>
                                  setState(() => _currency = value),
                              itemBuilder: (_) => [
                                for (final c in codes)
                                  PopupMenuItem(value: c, child: Text(c)),
                              ],
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: _line(
                                      code,
                                      style.copyWith(color: p.actionInk),
                                    ),
                                  ),
                                  Icon(
                                    Icons.expand_more,
                                    size: 15,
                                    color: p.actionInk,
                                  ),
                                ],
                              ),
                            ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              PopupMenuButton<String>(
                key: const Key('dashboard-month-picker'),
                tooltip: tr('By invoice date'),
                initialValue: widget.month,
                onSelected: widget.pickMonth,
                itemBuilder: (_) => [
                  for (final m in widget.months)
                    PopupMenuItem(value: m, child: Text(monthlyMonthLabel(m))),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    border: Border.all(color: p.hairline),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Icon(
                        Icons.calendar_today_outlined,
                        size: 14,
                        color: p.ink,
                      ),
                      Text(
                        monthlyMonthLabel(widget.month),
                        key: const Key('dashboard-month-title'),
                        style: style.copyWith(color: p.ink),
                      ),
                      Icon(Icons.expand_more, size: 15, color: p.secondaryInk),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Flexible(
                flex: 3,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    current == null
                        ? '—'
                        : dashboardMoney(current.currency, current.total),
                    key: Key(
                      current == null
                          ? 'dashboard-month-empty'
                          : 'dashboard-total-$code',
                    ),
                    style: style.copyWith(
                      color: p.ink,
                      fontSize: p.compact ? 32 : 36,
                      height: 1.12,
                      letterSpacing: -1.0,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                flex: 2,
                child: Text(
                  current == null
                      ? data.approvedCount > 0 && code == null
                            ? tr('Unknown currency')
                            : tr('No approved invoices for this month.')
                      : data.changeOf(current),
                  style: context.deskMeta.copyWith(
                    fontSize: 12,
                    color: current == null ? p.secondaryInk : p.actionInk,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Expanded(
            child: code == null && data.approvedCount > 0
                ? Center(
                    child: Text(
                      tr(
                        'Approved invoices by issue date, grouped by currency.',
                      ),
                      style: context.deskMeta,
                    ),
                  )
                : _TrendChart(trend: data.trend, code: code),
          ),
        ],
      ),
    );
  }
}

class _TrendChart extends StatelessWidget {
  final List<DashboardTrendMonth> trend;
  final String? code;
  const _TrendChart({required this.trend, required this.code});

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final lines = [
      for (final month in trend) code == null ? null : month.of(code!),
    ];
    final values = [
      for (final line in lines)
        if (line != null) line.total,
    ];
    final meta = context.deskMeta.copyWith(fontSize: 11);
    if (values.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Icon(Icons.insights_rounded, size: 32, color: p.actionInk),
            Text(
              tr('No approved invoices in this period.'),
              style: context.deskMeta,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }
    final high = math.max(0, values.reduce(math.max));
    final low = math.min(0, values.reduce(math.min));
    String tick(int n) => n.abs() < 100 && n != 0
        ? (n / 100).toStringAsFixed(2)
        : dashboardCompact(n);
    return Row(
      key: const Key('dashboard-trend'),
      children: [
        SizedBox(
          width: 48,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 21),
            child: Column(
              mainAxisAlignment: high == low
                  ? MainAxisAlignment.end
                  : MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (high != low)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(tick(high), style: meta),
                  ),
                if (high > 0 && low == 0 && high >= 200)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(tick(high ~/ 2), style: meta),
                  ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(tick(low), style: meta),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                top: 7,
                bottom: 28,
                child: CustomPaint(painter: _TrendPainter(lines, low, high, p)),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, month) in trend.indexed)
                    Expanded(
                      child: Tooltip(
                        key: Key('dashboard-point-${month.month}'),
                        message:
                            '${monthlyMonthLabel(month.month)} · ${lines[i] == null ? '—' : tr('{0}, {1} invoices', [dashboardMoney(code!, lines[i]!.total), lines[i]!.count])}',
                        child: Align(
                          alignment: Alignment.bottomCenter,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              dashboardShortMonth(month.month),
                              style: meta,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TrendPainter extends CustomPainter {
  final List<DashboardTotal?> lines;
  final int low, high;
  final DeskPalette palette;
  const _TrendPainter(this.lines, this.low, this.high, this.palette);

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = palette.hairline
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final y = size.height * i / 4;
      for (var x = 0.0; x < size.width; x += 7) {
        canvas.drawLine(Offset(x, y), Offset(x + 3, y), grid);
      }
    }
    double yOf(int value) => high == low
        ? size.height
        : size.height * ((high - value) / (high - low));
    final baseline = yOf(0);
    if (low < 0 && high > 0) {
      canvas.drawLine(Offset(0, baseline), Offset(size.width, baseline), grid);
    }
    final accent = palette.actionInk;
    final stroke = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4;
    final fill = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [accent.withValues(alpha: .16), accent.withValues(alpha: .015)],
      ).createShader(Offset.zero & size);
    Offset? previous;
    for (final (i, line) in lines.indexed) {
      if (line == null) {
        previous = null;
        continue;
      }
      final point = Offset(
        size.width * (i + .5) / lines.length,
        yOf(line.total),
      );
      if (previous != null) {
        final mid = (previous.dx + point.dx) / 2;
        final path = Path()
          ..moveTo(previous.dx, previous.dy)
          ..cubicTo(mid, previous.dy, mid, point.dy, point.dx, point.dy);
        canvas.drawPath(path, stroke);
        canvas.drawPath(
          path
            ..lineTo(point.dx, baseline)
            ..lineTo(previous.dx, baseline)
            ..close(),
          fill,
        );
      }
      previous = point;
    }
    for (final (i, line) in lines.indexed) {
      if (line == null) continue;
      final point = Offset(
        size.width * (i + .5) / lines.length,
        yOf(line.total),
      );
      final radius = i == lines.length - 1 ? 5.0 : 3.2;
      canvas.drawCircle(point, radius, Paint()..color = palette.paper);
      canvas.drawCircle(point, radius, stroke);
    }
  }

  @override
  bool shouldRepaint(_TrendPainter oldDelegate) =>
      oldDelegate.lines != lines || oldDelegate.palette != palette;
}

class _ReviewProgress extends StatelessWidget {
  final DashboardData data;
  final DesktopDashboardPanel panel;
  final int? approved, checks;
  const _ReviewProgress({
    required this.data,
    required this.panel,
    required this.approved,
    required this.checks,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final total = panel.docs.length;
    final hasRatio = approved != null && total > 0;
    final parts = [
      if (approved != null) (tr('Reviewed'), approved!, p.actionInk),
      (
        checks == null ? tr('Pending') : tr('Pending review'),
        data.pending - (checks ?? 0),
        Color.alphaBlend(p.actionInk.withValues(alpha: .36), p.paper),
      ),
      if (checks != null) (tr('To check'), checks!, p.orange),
      if (data.processing > 0)
        (tr('Recognizing'), data.processing, p.secondaryInk),
    ];
    final kinds = ReviewQueueData.kindOrder
        .where((k) => (data.kinds[k] ?? 0) > 0)
        .toList();
    final first = kinds.firstOrNull;
    String kindLabel(String kind) =>
        '${reviewQueueKindNames[kind]}  ${data.kinds[kind]}';
    return _ModernCard(
      key: const Key('dashboard-todo'),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: _line(tr('Review progress'), _heading(context))),
              Flexible(
                child: _line(
                  approved == null
                      ? tr('All months')
                      : '${tr('All months')} · $total',
                  context.deskMeta,
                ),
              ),
            ],
          ),
          Expanded(
            child: Row(
              spacing: 16,
              children: [
                Expanded(
                  flex: 4,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: p.compact ? 126 : 146,
                      ),
                      child: AspectRatio(
                        aspectRatio: 1,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _RingPainter(
                                  hasRatio ? parts : const [],
                                  p,
                                ),
                              ),
                            ),
                            FractionallySizedBox(
                              widthFactor: .7,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      hasRatio
                                          ? '${(approved! * 100 / total).toStringAsFixed(1)}%'
                                          : '${data.pending}',
                                      key: Key(
                                        hasRatio
                                            ? 'dashboard-completion'
                                            : 'dashboard-pending',
                                      ),
                                      style: context.deskFigure.copyWith(
                                        fontSize: 26,
                                        letterSpacing: -.7,
                                      ),
                                    ),
                                  ),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      hasRatio
                                          ? tr('Completion')
                                          : tr('Pending'),
                                      style: context.deskMeta.copyWith(
                                        fontSize: 12,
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
                Expanded(
                  flex: 5,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: p.compact ? 10 : 14,
                    children: [
                      for (final (name, count, color) in parts)
                        Row(
                          spacing: 8,
                          children: [
                            Container(
                              height: 9,
                              width: 9,
                              decoration: BoxDecoration(
                                color: color,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                            Expanded(child: _line(name, context.deskMeta)),
                            Text(
                              '$count',
                              style: _heading(context).copyWith(fontSize: 15),
                              key: name == tr('Recognizing')
                                  ? const Key('dashboard-processing')
                                  : null,
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          p.rule,
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: InkWell(
                  key: first == null ? null : Key('dashboard-kind-$first'),
                  onTap: first == null
                      ? panel.onOpenInbox
                      : () => panel.onOpenQueue(first),
                  child: SizedBox(
                    height: 34,
                    child: Row(
                      spacing: 8,
                      children: [
                        Icon(
                          first != null
                              ? Icons.warning_amber_rounded
                              : Icons.inbox_outlined,
                          color: first != null ? p.orange : p.actionInk,
                          size: 18,
                        ),
                        Expanded(
                          child: _line(
                            first == null
                                ? tr('Review in inbox')
                                : kindLabel(first),
                            context.deskMeta.copyWith(
                              color: p.actionInk,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.arrow_forward_rounded,
                          color: p.actionInk,
                          size: 17,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (kinds.length > 1)
                PopupMenuButton<String>(
                  tooltip: tr('Review issues'),
                  onSelected: panel.onOpenQueue,
                  itemBuilder: (_) => [
                    for (final k in kinds.skip(1))
                      PopupMenuItem(
                        key: Key('dashboard-kind-$k'),
                        value: k,
                        child: Text(kindLabel(k)),
                      ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      '+${kinds.length - 1}',
                      style: context.deskMeta,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final List<(String, int, Color)> parts;
  final DeskPalette palette;
  const _RingPainter(this.parts, this.palette);
  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width * .10;
    final rect = (Offset.zero & size).deflate(width / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..color = palette.well;
    final total = parts.fold(0, (sum, part) => sum + part.$2);
    if (total == 0) {
      canvas.drawOval(rect, paint);
      return;
    }
    var start = -math.pi / 2;
    for (final (_, count, color) in parts) {
      final sweep = 2 * math.pi * count / total;
      final gap = count == total ? 0.0 : math.min(.035, sweep / 4);
      canvas.drawArc(
        rect,
        start + gap / 2,
        sweep - gap,
        false,
        paint..color = color,
      );
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.parts != parts || oldDelegate.palette != palette;
}

enum _Tab { all, review, check }

class _PendingTable extends StatefulWidget {
  final DesktopDashboardPanel panel;
  final DashboardData data;
  final List<DesktopDoc> pending;
  final int checks;
  const _PendingTable({
    required this.panel,
    required this.data,
    required this.pending,
    required this.checks,
  });
  @override
  State<_PendingTable> createState() => _PendingTableState();
}

class _PendingTableState extends State<_PendingTable> {
  _Tab _selected = _Tab.all;
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final data = widget.data;
    final empty =
        widget.panel.docs.isEmpty &&
        data.pending == 0 &&
        data.processing == 0 &&
        data.approvedCount == 0 &&
        data.trend.every((m) => m.totals.isEmpty);
    final tabs = {
      _Tab.all: '${tr('All')} ${data.pending}',
      if (data.pending == widget.pending.length && data.pending > 0) ...{
        _Tab.review: '${tr('Pending review')} ${data.pending - widget.checks}',
        _Tab.check: '${tr('To check')} ${widget.checks}',
      },
    };
    final tab = tabs.containsKey(_selected) ? _selected : _Tab.all;
    final rows = widget.pending
        .where((d) => tab == _Tab.all || _needsCheck(d) == (tab == _Tab.check))
        .take(math.min(5, data.pending))
        .toList();
    final padding = p.compact ? 14.0 : 20.0;
    return _ModernCard(
      inset: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: padding,
              vertical: p.compact ? 10 : 15,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 16,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(tr('Pending invoices'), style: _heading(context)),
                      if (data.pending > 0)
                        Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: p.well,
                            border: Border.all(color: p.hairline),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Wrap(
                            children: [
                              for (final entry in tabs.entries)
                                InkWell(
                                  key: Key('dashboard-tab-${entry.key.name}'),
                                  onTap: () =>
                                      setState(() => _selected = entry.key),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    decoration: entry.key == tab
                                        ? BoxDecoration(
                                            color: p.paper,
                                            borderRadius: BorderRadius.circular(
                                              5,
                                            ),
                                            border: Border.all(
                                              color: p.hairline,
                                            ),
                                          )
                                        : null,
                                    child: Text(
                                      entry.value,
                                      style: context.deskMeta.copyWith(
                                        fontSize: 12,
                                        color: entry.key == tab
                                            ? p.actionInk
                                            : p.secondaryInk,
                                        fontWeight: entry.key == tab
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                TextButton(
                  key: const Key('dashboard-open-inbox'),
                  onPressed: widget.panel.onOpenInbox,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 34),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.all(4),
                  ),
                  child: Row(
                    spacing: 5,
                    children: [
                      Text(
                        tr('Open inbox'),
                        style: context.deskMeta.copyWith(
                          color: p.actionInk,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Icon(Icons.arrow_forward, size: 16, color: p.actionInk),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (rows.isEmpty) ...[
            p.rule,
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
              child: Column(
                spacing: 9,
                children: [
                  CircleAvatar(
                    radius: 25,
                    backgroundColor: p.well,
                    foregroundColor: p.actionInk,
                    child: Icon(
                      data.pending > 0 || widget.panel.docs.isEmpty
                          ? Icons.inbox_outlined
                          : Icons.task_alt,
                    ),
                  ),
                  Text(
                    empty
                        ? tr('No invoices yet')
                        : data.pending == 0
                        ? tr('No pending invoices.')
                        : tab == _Tab.all
                        ? tr('Open the inbox to see pending invoices.')
                        : tr('No pending invoices in this group.'),
                    style: _heading(context),
                    textAlign: TextAlign.center,
                  ),
                  if (data.pending == 0 && data.processing > 0)
                    Text(
                      tr('{0} still processing', [data.processing]),
                      style: context.deskMeta,
                    )
                  else if (empty)
                    Text(
                      tr('Import invoices to start your review.'),
                      style: context.deskMeta,
                    ),
                ],
              ),
            ),
          ] else ...[
            _row(context, null),
            for (final row in rows) ...[p.rule, _row(context, row)],
          ],
        ],
      ),
    );
  }

  Widget _row(BuildContext context, DesktopDoc? doc) {
    final p = context.palette;
    final header = doc == null;
    final meta = context.deskMeta.copyWith(fontSize: header ? 12 : 13);
    final title = meta.copyWith(color: p.ink, fontWeight: FontWeight.w600);
    final flagged = doc != null && _needsCheck(doc);
    final tone = flagged ? p.errorInk : p.actionInk;
    final amount = doc?.totalCents;
    final source = doc == null ? '' : serviceLabel(doc.origin);
    final date = doc?.fields['date'] ?? '';
    final status = doc?.status == 'failed'
        ? tr('Recognition failed')
        : flagged
        ? tr('To check')
        : tr('Pending review');
    final review = widget.panel.onOpenDocumentReview;
    return InkWell(
      key: header ? null : Key('dashboard-doc-${doc.id}'),
      onTap: header || review == null ? null : () => review(doc.id),
      child: Ink(
        color: header ? p.well : null,
        height: header
            ? 36
            : p.compact
            ? 46
            : 56,
        padding: EdgeInsets.symmetric(horizontal: p.compact ? 14 : 20),
        child: LayoutBuilder(
          builder: (context, size) {
            final narrow = size.maxWidth < 780;
            return Row(
              spacing: narrow ? 10 : 18,
              children: [
                Expanded(
                  flex: 32,
                  child: header
                      ? _line(tr('Supplier'), meta)
                      : Row(
                          spacing: 10,
                          children: [
                            Container(
                              width: 30,
                              height: 30,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: p.well,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Icon(
                                doc.isPdf
                                    ? Icons.picture_as_pdf_outlined
                                    : doc.isStructuredInvoice
                                    ? Icons.receipt_long_outlined
                                    : Icons.image_outlined,
                                size: 18,
                                color: p.actionInk,
                              ),
                            ),
                            Expanded(
                              child: Tooltip(
                                message: doc.displayTitle,
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    _line(doc.displayTitle, title),
                                    if (narrow)
                                      _line(
                                        [source, date]
                                            .where((s) => s.isNotEmpty)
                                            .join(' · '),
                                        meta.copyWith(fontSize: 11),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                ),
                if (!narrow) ...[
                  Expanded(
                    flex: 15,
                    child: _line(
                      header
                          ? tr('Source')
                          : source.isEmpty
                          ? '—'
                          : source,
                      meta,
                    ),
                  ),
                  SizedBox(
                    width: 98,
                    child: _line(
                      header
                          ? tr('Invoice date')
                          : date.isEmpty
                          ? '—'
                          : date,
                      meta,
                    ),
                  ),
                ],
                Expanded(
                  flex: 18,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        header
                            ? tr('Total incl. tax')
                            : amount == null
                            ? '—'
                            : dashboardMoney(doc.currencyCode, amount),
                        style: header ? meta : title,
                      ),
                    ),
                  ),
                ),
                if (size.maxWidth >= 465)
                  SizedBox(
                    width: narrow ? 115 : 132,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: header
                          ? _line(tr('Status'), meta)
                          : Tooltip(
                              message: doc.issues.isEmpty
                                  ? status
                                  : doc.issues.map(serviceLabel).join('\n'),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: tone.withValues(alpha: .09),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: _line(
                                  '• $status',
                                  meta.copyWith(
                                    fontSize: 12,
                                    color: tone,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ),
                if (review != null)
                  SizedBox(
                    width: narrow ? 28 : 76,
                    child: header
                        ? _line(
                            narrow ? '' : tr('Action'),
                            meta,
                            align: TextAlign.end,
                          )
                        : Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              if (!narrow)
                                Flexible(
                                  child: _line(
                                    tr('Review'),
                                    title.copyWith(color: p.actionInk),
                                  ),
                                ),
                              Icon(
                                Icons.chevron_right,
                                size: 17,
                                color: p.actionInk,
                              ),
                            ],
                          ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
