"""Offline transport and redirect tests for trusted invoice links."""
import io
import socket
import unittest
from email.message import EmailMessage
from unittest.mock import MagicMock, patch

import mail_links as links

HOST = 'bills.example.com'
URL = f'https://{HOST}/invoice?signature=private'
PUBLIC = (socket.AF_INET, socket.SOCK_STREAM, 6, '', ('93.184.216.34', 443))


class DownloadTest(unittest.TestCase):
    def setUp(self):
        self.downloads = links.Downloads(HOST, 2048)
        self.dns = self.enterContext(patch.object(socket, 'getaddrinfo', return_value=[PUBLIC]))
        self.socket = self.enterContext(patch.object(socket, 'socket')).return_value.__enter__.return_value
        self.context = self.enterContext(patch.object(links.ssl, 'create_default_context')).return_value
        self.stream = self.context.wrap_socket.return_value.__enter__.return_value

    def replies(self, *responses):
        self.stream.makefile.side_effect = [io.BytesIO(b'HTTP/1.1 ' + data) for data in responses]

    def test_exact_host_and_https_only_before_dns(self):
        for bad in ('http://bills.example.com', 'https://bills.example.com:444', 'https://bills.example.com.evil.com',
                    'https://other@bills.example.com', 'https://bills.example.com\\@other', 'https://[::1]',
                    'https://bills.example.com/\r\nHost: hidden', 'https://sub.bills.example.com'):
            with self.subTest(url=bad), self.assertRaises(links.LinkError):
                self.downloads.fetch(bad)
        self.dns.assert_not_called()

    def test_mixed_dns_and_special_ranges_fail_closed(self):
        for ip in ('127.0.0.1', '169.254.169.254', '192.168.0.1', '100.64.1.2', '10.0.1.2', '224.0.0.1', '192.88.99.1',
                   '::1', 'fc00::1', 'fe80::1', '::ffff:127.0.0.1', '2002:7f00:1::', '64:ff9b::7f00:1'):
            address = (ip, 443, 0, 0) if ':' in ip else (ip, 443)
            family = socket.AF_INET6 if ':' in ip else socket.AF_INET
            self.dns.return_value = [PUBLIC, (family, socket.SOCK_STREAM, 6, '', address)]
            with self.subTest(ip=ip), self.assertRaises(links.LinkError):
                self.downloads.fetch(URL)
        self.socket.connect.assert_not_called()

    def test_socket_pinned_with_tls_name_and_single_static_landing(self):
        self.replies(b'302 Found\r\nLocation: /view\r\nSet-Cookie: secret=abc\r\n\r\n',
                     b'200 OK\r\nContent-Type: text/html\r\n\r\n<script>noop()</script><a href="/ignored">Home</a>'
                     b'<a href="https://untrusted.example.com/download">Download</a>'
                     b'<a href="/file?id=1&amp;key=2"><b>Download</b></a>',
                     b'200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\n%PDF-\r\n0\r\n\r\n')
        self.assertEqual(self.downloads.fetch(URL), b'%PDF-')
        self.assertEqual(self.dns.call_count, 3)
        self.socket.connect.assert_called_with(PUBLIC[4])
        self.context.wrap_socket.assert_called_with(self.socket, server_hostname=HOST)
        raw = self.stream.sendall.call_args.args[0]
        self.assertIn(b'GET /file?id=1&key=2 HTTP/1.1', raw)
        self.assertIn(b'Host: bills.example.com', raw)
        self.assertNotIn(b'Cookie', raw)
        self.assertNotIn(b'private', raw)

    def test_redirect_rechecks_hostname_and_address(self):
        self.replies(b'301 Found\r\nLocation: //evil.example.com/invoice\r\n\r\n',
                     b'307 Found\r\nLocation: /download\r\n\r\n')
        self.dns.side_effect = [[PUBLIC], [PUBLIC], [(socket.AF_INET, 1, 6, '', ('127.0.0.1', 443))]]
        for _ in range(2):
            with self.assertRaisesRegex(links.LinkError, 'blocked'):
                self.downloads.fetch(URL)
        self.assertEqual(self.socket.connect.call_count, 2)

    def test_limit_rejects_declared_streamed_truncated_and_non_file_responses(self):
        self.replies(b'200 OK\r\nContent-Length: 2049\r\n\r\n', b'200 OK\r\n\r\n' + b'x' * 2049,
                     b'200 OK\r\nContent-Length: 20\r\n\r\nshort', b'403 Forbidden\r\n\r\n',
                     b'200 OK\r\nContent-Type: text/html\r\n\r\n<script>go()</script>')
        for _ in range(5):
            with self.assertRaises(links.LinkError):
                self.downloads.fetch(URL)
        self.downloads.seconds_left = 0
        with self.assertRaises(links.LinkError):
            self.downloads.fetch(URL)
        self.assertEqual(self.dns.call_count, 5)

    def test_count_cap_and_duplicate_targets(self):
        self.downloads.fetch = MagicMock(return_value=b'%PDF-')
        msg = EmailMessage()
        msg.set_content(' '.join([URL, URL + '#extra'] + [URL + str(i) for i in range(links.MAX_LINKS)]))
        results = list(self.downloads.recover(msg))
        self.assertEqual(self.downloads.fetch.call_count, links.MAX_LINKS)
        self.assertEqual(results[-1], (None, links.LIMIT))

    def test_visible_html_urls_but_not_scripts_navigation_or_attached_mail(self):
        msg = EmailMessage()
        msg.set_content(f'<p>{URL}</p><script>{URL}/script</script>'
                        f'<a href="https://{HOST}/account">My account</a>'
                        f'<a href="{URL}/unsubscribe">Download</a>', subtype='html')
        nested = EmailMessage()
        nested.set_content(URL + '/nested')
        msg.add_attachment(nested)
        self.assertEqual(list(links.candidates(msg)), [URL])

    def test_malformed_or_multiple_from_fields_do_not_match(self):
        from email import message_from_string, policy
        for header in ('', 'From: bills@example.com, other@example.com',
                       'From: bills@example.com\nFrom: other@example.com',
                       'From: "bills@example.com" <other@example.com>'):
            msg = message_from_string(header + '\n\n' + URL, policy=policy.default)
            self.assertFalse(links.sender_allowed(msg, 'bills@example.com'))

    def test_redirect_and_landing_depth_are_bounded(self):
        self.replies(*([b'302 Found\r\nLocation: /loop\r\n\r\n'] * (links.REDIRECTS + 1)),
                     *([b'200 OK\r\nContent-Type: text/html\r\n\r\n<a href="/invoice">Download</a>'] * 2))
        with self.assertRaises(links.LinkError):
            self.downloads.fetch(URL)
        self.assertEqual(self.dns.call_count, links.REDIRECTS + 1)
        with self.assertRaisesRegex(links.LinkError, 'No direct'):
            self.downloads.fetch(URL)
        self.assertEqual(self.dns.call_count, links.REDIRECTS + 3)
