import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'bill.dart';
import 'l10n.dart';

const desk = Color(0xFFE6E6E4);
const paper = Color(0xFFFFFFFF);
const well = Color(0xFFF3F3F1);
const ink = Color(0xFF141414);
const actionInk = Color(0xFF33352F);
const onActionInk = Color(0xFFFAF9F4);
const secondaryInk = Color(0xFF595955);
const hairline = Color(0xFFD4D4D0);
const orange = Color(0xFFE8590C);
const controlShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(2)),
);

const titleStyle = TextStyle(
  color: ink,
  fontSize: 34,
  height: 1.16,
  fontWeight: FontWeight.w900,
);
const sectionStyle = TextStyle(
  color: ink,
  fontSize: 21,
  height: 1.25,
  fontWeight: FontWeight.w700,
);
const metaStyle = TextStyle(
  color: secondaryInk,
  fontSize: 13,
  height: 1.35,
  fontFeatures: [FontFeature.tabularFigures()],
);
const figureStyle = TextStyle(
  fontFamily: 'Barlow Condensed',
  fontWeight: FontWeight.w800,
  fontFeatures: [FontFeature.tabularFigures()],
  height: 1.05,
  color: ink,
);
const rule = Divider(height: 1, thickness: 0.65, color: hairline);

const _light = (
  desk: desk,
  paper: paper,
  well: well,
  ink: ink,
  actionInk: actionInk,
  onActionInk: onActionInk,
  secondaryInk: secondaryInk,
  hairline: hairline,
  orange: orange,
);

class DeskPalette {
  final bool dark;
  const DeskPalette(this.dark);

  Color get desk => dark ? const Color(0xFF171917) : _light.desk;
  Color get paper => dark ? const Color(0xFF232623) : _light.paper;
  Color get well => dark ? const Color(0xFF303430) : _light.well;
  Color get ink => dark ? const Color(0xFFF1F2ED) : _light.ink;
  Color get secondaryInk =>
      dark ? const Color(0xFFB8BDB5) : _light.secondaryInk;
  Color get actionInk => dark ? const Color(0xFFE0E5D7) : _light.actionInk;
  Color get onActionInk => dark ? const Color(0xFF20241E) : _light.onActionInk;
  Color get hairline => dark ? const Color(0xFF4D534B) : _light.hairline;
  Color get orange => dark ? const Color(0xFFFF935C) : _light.orange;
  Color get errorInk =>
      dark ? const Color(0xFFFFADA1) : const Color(0xFF963A2D);
  Color get errorSurface =>
      dark ? const Color(0xFF432925) : const Color(0xFFFDF3F2);
  Color get warningSurface =>
      dark ? const Color(0xFF43301C) : const Color(0xFFFFF8ED);
  Color get approvedSurface =>
      dark ? const Color(0xFF243D2B) : const Color(0xFFECEFE9);
  Divider get rule => Divider(height: 1, thickness: 0.65, color: hairline);
}

extension DeskAppearance on BuildContext {
  DeskPalette get palette => Theme.of(this).brightness == Brightness.dark
      ? const DeskPalette(true)
      : const DeskPalette(false);
  TextStyle get deskTitle => titleStyle.copyWith(color: palette.ink);
  TextStyle get deskSection => sectionStyle.copyWith(color: palette.ink);
  TextStyle get deskMeta => metaStyle.copyWith(color: palette.secondaryInk);
  TextStyle get deskFigure => figureStyle.copyWith(color: palette.ink);
}

ThemeData deskTheme({bool dark = false}) {
  final c = DeskPalette(dark);
  final scheme = (dark ? const ColorScheme.dark() : const ColorScheme.light())
      .copyWith(
        primary: c.ink,
        onPrimary: c.paper,
        secondary: c.ink,
        surface: c.paper,
        onSurface: c.ink,
        onSurfaceVariant: c.secondaryInk,
        outline: c.secondaryInk,
        outlineVariant: c.hairline,
        surfaceContainerHighest: c.well,
        error: c.errorInk,
      );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: c.desk,
    dividerColor: c.hairline,
    appBarTheme: AppBarTheme(
      backgroundColor: c.desk,
      foregroundColor: c.ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      toolbarHeight: 54,
      centerTitle: false,
      titleSpacing: 16,
      systemOverlayStyle: dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      titleTextStyle: TextStyle(
        color: c.ink,
        fontSize: 22,
        fontWeight: FontWeight.w800,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: controlShape,
        backgroundColor: c.actionInk,
        foregroundColor: c.onActionInk,
        minimumSize: const Size(48, 50),
        tapTargetSize: MaterialTapTargetSize.padded,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: controlShape,
        foregroundColor: c.ink,
        minimumSize: const Size(48, 48),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: c.ink,
        minimumSize: const Size(48, 48),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? c.actionInk : c.paper,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? c.onActionInk : c.ink,
        ),
        side: WidgetStatePropertyAll(BorderSide(color: c.secondaryInk)),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(color: c.paper, shape: controlShape),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.ink,
      linearTrackColor: c.hairline,
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.ink,
      selectionColor: c.actionInk.withValues(alpha: 0.20),
      selectionHandleColor: c.ink,
    ),
  );
}

String ledgerAmount(int value) {
  final parts = money(value).split('.');
  final whole = parts.first.replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );
  return '$whole.${parts.last}';
}

/// CNY keeps the yuan mark. Other codes keep their ISO code. Blank stays blank.
String formatOriginalAmount(String code, int amountCents) {
  final amount = ledgerAmount(amountCents);
  if (code.isEmpty) return amount;
  if (code == 'CNY') return '¥ $amount';
  return '$code $amount';
}

String errorText(Object e) => e is FormatException
    ? serviceLabel(e.message)
    : tr('Could not complete the operation. Please try again.');

class SheetHeading extends StatelessWidget {
  final String title, detail;
  const SheetHeading(this.title, this.detail, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 24, 0, 12),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(title, style: context.deskSection),
          ),
        ),
        Flexible(
          child: Text(
            detail,
            style: context.deskMeta,
            textAlign: TextAlign.end,
          ),
        ),
      ],
    ),
  );
}

class DeskAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  const DeskAction({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: FilledButton(
      onPressed: onPressed,
      child: Row(
        children: [
          Icon(icon, size: 22),
          const SizedBox(width: 11),
          Expanded(child: Text(label)),
          const Icon(Icons.arrow_forward, size: 20),
        ],
      ),
    ),
  );
}

/// A folded receipt on a carbon copy, with one offset spot-color plate.
class ReceiptPlate extends CustomPainter {
  const ReceiptPlate();

  @override
  void paint(Canvas canvas, Size size) {
    const bounds = Size(144, 118);
    final transform = applyBoxFit(BoxFit.contain, bounds, size).destination;
    canvas.save();
    canvas.translate(
      (size.width - transform.width) / 2,
      (size.height - transform.height) / 2,
    );
    canvas.scale(
      transform.width / bounds.width,
      transform.height / bounds.height,
    );
    final fill = Paint();
    final stroke = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.45
      ..strokeCap = StrokeCap.square
      ..strokeJoin = StrokeJoin.miter;
    void line(double x1, double y1, double x2, double y2) =>
        canvas.drawLine(Offset(x1, y1), Offset(x2, y2), stroke);
    void sheet(Path p, Color color) {
      fill.color = color;
      canvas.drawPath(p, fill);
      canvas.drawPath(p, stroke);
    }

    canvas.drawRect(const Rect.fromLTWH(49, 10, 80, 73), fill..color = orange);
    sheet(
      Path()
        ..moveTo(39, 31)
        ..lineTo(105, 24)
        ..lineTo(114, 98)
        ..lineTo(53, 107)
        ..close(),
      well,
    );
    final receipt = Path()
      ..moveTo(25, 18)
      ..lineTo(90, 18)
      ..lineTo(99, 27)
      ..lineTo(99, 101);
    for (int x = 99; x > 27; x -= 12) {
      receipt.lineTo(x - 6.0, 96);
      receipt.lineTo(x - 12.0, 101);
    }
    receipt.lineTo(25, 99);
    receipt.close();
    sheet(receipt, paper);
    line(90, 18, 90, 27);
    line(90, 27, 99, 27);
    line(36, 32, 62, 32);
    line(36, 37, 54, 37);
    line(35, 45, 88, 45);
    for (final y in [53.0, 61.0, 69.0]) {
      line(36, y, 61, y);
      line(74, y, 87, y);
    }
    line(35, 77, 88, 77);
    line(65, 85, 87, 85);
    line(12, 108, 132, 108);
    canvas.restore();
  }

  @override
  bool shouldRepaint(ReceiptPlate oldDelegate) => false;
}
