import 'package:billdesk_mobile/workspace_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const address = 'https://192.168.1.7:8877';
  const code = '89AB-CDEF-0123-0000-0142';

  test('QR and manual entry resolve to the same pinned workspace and OTP', () {
    final invite = parseDeskInvite('$address#89ABCDEF012300000142');
    expect(invite, parseDeskInvite(address, code));
    expect(invite.address.toString(), address);
    expect(invite.pin, '89abcdef0123');
    expect(invite.code, '00000142');
  });

  test(
    'ordinary URLs and malformed invitations are rejected before pairing',
    () {
      for (final raw in [
        address,
        'hello',
        'https://example.org',
        '$address#1234',
        '${address.replaceFirst("https", "http")}#$code',
        'https://user@192.168.1.7:8877#$code',
        '$address/login#$code',
        '$address?next=elsewhere#$code',
        'https://192.168.1.7:99999#$code',
        '$address#89ABCDEF0123DEAD0142',
      ]) {
        expect(() => parseDeskInvite(raw), throwsFormatException);
      }
    },
  );
}
