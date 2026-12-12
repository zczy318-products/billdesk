import 'package:billdesk_mobile/l10n.dart';
import 'package:billdesk_mobile/bill.dart';
import 'package:billdesk_mobile/ledger.dart';
import 'package:excel/excel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => loadTranslations());
  testWidgets(
    'recognizes bundled image and PDF and exports only reviewed rows',
    (tester) async {
      final book = await Ledger.open(
        workspace: 'billdesk-test-${DateTime.now().microsecondsSinceEpoch}',
      );
      try {
        for (final (asset, amount, pdf) in [
          ('freight.png', 86050, false),
          ('office.pdf', 128000, true),
        ]) {
          final bytes = await rootBundle.load('assets/samples/$asset');
          final original = bytes.buffer.asUint8List(
            bytes.offsetInBytes,
            bytes.lengthInBytes,
          );
          final added = await book.add(original, asset, pdf: pdf);
          expect(added.fresh, isTrue);
          expect(
            (await book.add(original, 'copy-$asset', pdf: pdf)).fresh,
            isFalse,
          );
          await book.recognize(await book.byId(added.id), (_) {});
          final read = await book.byId(added.id);
          expect(read.state, 'review', reason: read.error);
          expect(cents(read.fields['total']), amount, reason: read.raw);
          expect(read.fields['date'], '2026-12-01', reason: read.raw);
          if (!pdf) {
            expect(read.fields['supplier'], isNotEmpty);
            expect(read.fields['category'], '物流运输');
            await expectLater(book.exportReviewed(), throwsFormatException);
            await book.save(read.id, read.fields, approve: true);
          }
        }
        addTearDown(() => appLocale.value = chinese);
        appLocale.value = english;
        final file = await book.exportReviewed();
        final sheet = Excel.decodeBytes(
          await file.readAsBytes(),
        ).tables['已复核账单']!;
        // Header, one reviewed invoice and the per-currency total.
        expect(sheet.maxRows, 3);
        expect(sheet.rows[1][1]!.value, isA<DateCellValue>());
        expect(sheet.rows[1][5]!.value.toString(), 'CNY');
        expect((sheet.rows[1][6]!.value as DoubleCellValue).value, 860.5);
        expect((sheet.rows.last[6]!.value as DoubleCellValue).value, 860.5);
        final approved = (await book.all()).singleWhere((b) => b.approved);
        expect(approved.approvedAt, isNotEmpty);
      } finally {
        await book.db.close();
        await book.folder.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
