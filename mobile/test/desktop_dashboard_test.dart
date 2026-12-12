import 'package:billdesk_mobile/desktop/desktop_dashboard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'month picker includes empty months across years and older invoices',
    () {
      expect(
        dashboardMonthOptions('2026-01', ['2024-12', '2025-10', 'invalid']),
        [
          '2026-01',
          '2025-12',
          '2025-11',
          '2025-10',
          '2025-09',
          '2025-08',
          '2024-12',
        ],
      );
    },
  );
}
