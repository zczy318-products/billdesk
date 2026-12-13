import 'package:flutter/material.dart';

import '../desk_style.dart';
import '../l10n.dart';
import 'desktop_models.dart';

class DeskSidebarItem extends StatelessWidget {
  final String label;
  final IconData icon;
  final int count;
  final bool active, narrow;
  final VoidCallback onTap;
  const DeskSidebarItem({
    super.key,
    required this.label,
    required this.icon,
    required this.active,
    required this.narrow,
    required this.onTap,
    this.count = 0,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final color = active ? p.sideAccent : p.sideInk;
    final row = Material(
      color: active ? p.sideSelection : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        hoverColor: p.sideSelection,
        child: Container(
          height: p.compact ? 37 : 44,
          padding: EdgeInsets.symmetric(horizontal: narrow ? 0 : 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: color, size: 20),
              if (!narrow) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      fontSize: 14,
                      color: color,
                    ),
                  ),
                ),
                if (count > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: p.sideSelection,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '$count',
                      style: TextStyle(
                        fontSize: 12,
                        color: p.sideAccent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
    return Semantics(
      selected: active,
      button: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: narrow ? Tooltip(message: label, child: row) : row,
      ),
    );
  }
}

class DeskSidebarBrand extends StatelessWidget {
  final bool narrow;
  const DeskSidebarBrand({super.key, required this.narrow});
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return SizedBox(
      height: p.compact ? 58 : 68,
      child: Row(
        mainAxisAlignment: narrow
            ? MainAxisAlignment.center
            : MainAxisAlignment.start,
        children: [
          if (!narrow) const SizedBox(width: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: Image.asset(
              'assets/brand/ledger-mark.png',
              width: 30,
              height: 30,
            ),
          ),
          if (!narrow) ...[
            const SizedBox(width: 10),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  tr('Billdesk'),
                  style: TextStyle(
                    color: p.sideAccent,
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            if (appLocale.value == chinese) ...[
              const SizedBox(width: 7),
              Text(
                'Billdesk',
                style: TextStyle(color: p.sideInk, fontSize: 13),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class DeskSidebarFooter extends StatelessWidget {
  final bool local;
  const DeskSidebarFooter({super.key, required this.local});
  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (MediaQuery.sizeOf(context).height >= 740)
          CustomPaint(
            painter: _Hills(p),
            size: const Size(double.infinity, 112),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
          child: Row(
            children: [
              Icon(
                local ? Icons.shield_outlined : Icons.lan_outlined,
                size: 17,
                color: p.sideAccent,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  local ? tr('Local ledger') : tr('Office workspace'),
                  style: TextStyle(fontSize: 13, color: p.sideInk),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Hills extends CustomPainter {
  final DeskPalette p;
  const _Hills(this.p);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    canvas.scale(size.width / 200, size.height / 112);
    canvas.drawCircle(
      const Offset(129, 26),
      11,
      Paint()..color = p.orange.withValues(alpha: .78),
    );
    for (final (i, path) in [
      Path()
        ..moveTo(0, 60)
        ..cubicTo(65, 84, 92, 6, 140, 30)
        ..quadraticBezierTo(175, 40, 200, 18),
      Path()
        ..moveTo(0, 65)
        ..cubicTo(64, 100, 84, 36, 200, 43),
      Path()
        ..moveTo(0, 43)
        ..cubicTo(75, 45, 64, 99, 200, 60),
      Path()
        ..moveTo(0, 78)
        ..cubicTo(46, 50, 111, 118, 200, 83),
    ].indexed) {
      final area = Path.from(path)
        ..lineTo(200, 112)
        ..lineTo(0, 112)
        ..close();
      canvas.drawPath(
        area,
        Paint()
          ..color = Color.alphaBlend(
            p.sideAccent.withValues(alpha: .12 + i * .14),
            p.side,
          ),
      );
      final lines = Paint()
        ..color = p.side.withValues(alpha: .38)
        ..style = PaintingStyle.stroke
        ..strokeWidth = .55;
      for (int n = 1; n <= 12; n++) {
        canvas.drawPath(path.shift(Offset(0, n * 2)), lines);
      }
    }
    canvas.drawPath(
      Path()
        ..moveTo(122, 68)
        ..cubicTo(202, 76, 54, 74, 55, 112)
        ..lineTo(89, 112)
        ..cubicTo(65, 88, 213, 74, 122, 68),
      Paint()..color = p.side.withValues(alpha: .9),
    );
  }

  @override
  bool shouldRepaint(_Hills oldDelegate) => p != oldDelegate.p;
}

class DeskHeader extends StatelessWidget {
  final String identity, workspace;
  final VoidCallback search, appearance, settings, logout;
  const DeskHeader({
    super.key,
    required this.identity,
    required this.workspace,
    required this.search,
    required this.appearance,
    required this.settings,
    required this.logout,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final small = MediaQuery.sizeOf(context).width < 960;
    return Container(
      height: p.compact ? 58 : 68,
      padding: EdgeInsets.symmetric(horizontal: small ? 12 : 28),
      decoration: BoxDecoration(
        color: p.paper,
        border: Border(bottom: BorderSide(color: p.hairline)),
      ),
      child: Row(
        children: [
          Icon(Icons.business_outlined, size: 21, color: p.actionInk),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              workspace,
              style: TextStyle(fontWeight: FontWeight.w600, color: p.ink),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (small)
            IconButton(
              onPressed: search,
              tooltip: tr('Find invoices'),
              icon: const Icon(Icons.search),
            )
          else
            Material(
              color: p.well,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                onTap: search,
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  width: 212,
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Icon(Icons.search, size: 18, color: p.secondaryInk),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          tr('Find invoices'),
                          style: context.deskMeta,
                        ),
                      ),
                      Text(
                        Theme.of(context).platform == TargetPlatform.macOS
                            ? '⌘ K'
                            : 'Ctrl K',
                        style: context.deskMeta,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const SizedBox(width: 12),
          TextButton.icon(
            key: const Key('appearance-button'),
            onPressed: appearance,
            icon: Icon(Icons.palette_outlined, color: p.actionInk, size: 19),
            label: Text(tr(p.tone.label), style: const TextStyle(fontSize: 14)),
          ),
          const SizedBox(width: 10),
          if (!small) ...[
            SizedBox(height: 24, child: VerticalDivider(color: p.hairline)),
            const SizedBox(width: 12),
            Tooltip(
              message: identity,
              child: CircleAvatar(
                radius: 16,
                backgroundColor: p.well,
                foregroundColor: p.actionInk,
                child: Text(
                  identity.isEmpty
                      ? '?'
                      : identity.characters.first.toUpperCase(),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 5),
          ],
          IconButton(
            key: const Key('settings-button'),
            tooltip: tr('Settings'),
            onPressed: settings,
            icon: const Icon(Icons.settings_outlined, size: 20),
          ),
          IconButton(
            key: const Key('logout-button'),
            tooltip: tr('Sign out'),
            onPressed: logout,
            icon: const Icon(Icons.logout, size: 19),
          ),
        ],
      ),
    );
  }
}

Future<int?> searchDeskInvoices(BuildContext context, List<DesktopDoc> docs) {
  String query = '';
  return showDialog<int>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) {
        final matches = docs
            .where(
              (doc) =>
                  !doc.isProcessing &&
                  [
                    doc.displayTitle,
                    doc.displaySubtitle,
                    doc.name,
                    doc.fields['client_name'] ?? '',
                  ].any((v) => v.toLowerCase().contains(query)),
            )
            .toList();
        return Dialog(
          backgroundColor: context.palette.paper,
          child: SizedBox(
            width: 580,
            height: 435,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: TextField(
                    autofocus: true,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: tr('Search all invoices'),
                      suffixIcon: IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ),
                    onChanged: (s) =>
                        update(() => query = s.trim().toLowerCase()),
                    onSubmitted: (_) {
                      if (matches.isNotEmpty) {
                        Navigator.pop(context, matches.first.id);
                      }
                    },
                  ),
                ),
                Expanded(
                  child: matches.isEmpty
                      ? Center(child: Text(tr('No matching invoices')))
                      : ListView.builder(
                          itemCount: matches.length,
                          itemBuilder: (context, i) {
                            final doc = matches[i];
                            return ListTile(
                              title: Text(doc.displayTitle),
                              subtitle: Text(doc.displaySubtitle),
                              trailing: Text(doc.fields['date'] ?? ''),
                              onTap: () => Navigator.pop(context, doc.id),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
