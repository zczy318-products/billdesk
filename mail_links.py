"""Recover documents from explicitly trusted invoice hosts without a browser."""
import http.client
import ipaddress
import re
import socket
import ssl
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from html.parser import HTMLParser
from itertools import islice
from urllib.parse import quote, urljoin, urlsplit

MAX_BODY = 512 * 1024
MAX_URL = 4096
MAX_LINKS = 4
MAX_REQUESTS = 32
MAX_BYTES = 64 * 1024 * 1024
MAX_SECONDS = 60
LINK_SECONDS = 12
REDIRECTS = 3
BLOCKED = 'Invoice link blocked. Check the trusted HTTPS hosts and redirects.'
FAILED = 'Invoice download failed. Check the link or upload the file manually.'
LIMIT = 'Invoice download limit reached. Upload the remaining files manually.'
NO_FILE = 'No direct invoice download found. Download and upload the file manually.'
BAD_HOSTS = 'Enter up to 20 exact download hostnames without schemes, ports or paths.'
BAD_SENDERS = 'Enter up to 20 complete sender email addresses separated by commas.'
SENDER = 'Invoice link skipped because the sender is not on the mailbox list.'
HOST = re.compile(r'(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}')
ADDRESS = re.compile(r"[a-z0-9_+.%~-]{1,64}@(.+)")
LINK = re.compile(r'''https?://[^\s<>"'\u3000\u3002\uff0c\uff1b\uff09]+''', re.I)
DOWNLOAD = re.compile(r'invoice|download|fapiao|receipt|\b(?:pdf|xml|ofd|zip|png|jpe?g|webp)\b|\u4e0b\u8f7d|\u53d1\u7968', re.I)
IGNORE = re.compile(r'unsubscribe|opt[-_]?out|sign[-_]?out|logout|/track(?:[.?/]|$)|/privacy|/pixel|\u9000\u8ba2', re.I)
_IPV6_PUBLIC = ipaddress.ip_network('2000::/3')
_IPV4_RELAY = ipaddress.ip_network('192.88.99.0/24')
_DNS = ThreadPoolExecutor(max_workers=4, thread_name_prefix='invoice-dns')


class LinkError(Exception):
    pass


def normalize(value, senders=False):
    if len(value) > 5120 or not value.isascii():
        raise ValueError(BAD_SENDERS if senders else BAD_HOSTS)
    entries = dict.fromkeys(filter(None, re.split(r'[,;\s]+', value.lower())))
    for item in entries:
        if senders:
            match = ADDRESS.fullmatch(item)
            if not match or not HOST.fullmatch(match[1]) or len(item) > 254:
                raise ValueError(BAD_SENDERS)
        elif not HOST.fullmatch(item) or item.endswith(('.localhost', '.local', '.internal')):
            raise ValueError(BAD_HOSTS)
    if len(entries) > 20:
        raise ValueError(BAD_SENDERS if senders else BAD_HOSTS)
    return ', '.join(entries)


def sender_allowed(message, senders):
    if not senders:
        return True
    try:
        header, = message.get_all('from', [])
        address, = header.addresses
        return not header.defects and address.addr_spec.lower() in senders.split(', ')
    except Exception:
        return False


class Anchors(HTMLParser):
    def __init__(self):
        super().__init__()
        self.links = []
        self.current = None

    def handle_starttag(self, tag, attrs):
        if tag == 'a' and len(self.links) < 100:
            values = dict(attrs)
            url = (values.get('href') or '').strip()
            self.current = [url, 'download' if 'download' in values else '']
            self.links.append(self.current)

    def handle_data(self, data):
        if self.current:
            if len(self.current[1]) < 256:
                self.current[1] += data[:256]
        elif not self.cdata_elem:
            for url, label in plain_links(data):
                if len(self.links) >= 100:
                    break
                self.links.append([url, label])

    def handle_endtag(self, tag):
        if tag == 'a':
            self.current = None


def plain_links(text):
    for match in LINK.finditer(text):
        prefix = text[max(0, match.start() - 64):match.start()].split('\n')[-1]
        yield match.group().rstrip('.,;)]'), prefix


def is_download(url, label):
    # A provider name containing "invoice" must not turn every navigation link into a download.
    try:
        parsed = urlsplit(url)
    except ValueError:
        return False
    return bool(DOWNLOAD.search(parsed.path + '?' + parsed.query + ' ' + label))


def candidates(message):
    remaining = MAX_BODY
    # Only consider the actual message body, never text in an attached email.
    for subtype in ('plain', 'html'):
        try:
            part = message.get_body(preferencelist=(subtype,))
            if part is None or part.get_filename():
                continue
            data = (part.get_payload(decode=True) or b'')[:remaining]
            remaining -= len(data)
            text = data.decode(part.get_content_charset() or 'utf-8', 'replace')
            if subtype == 'html':
                parser = Anchors()
                parser.feed(text)
                items = parser.links
            else:
                items = list(islice(plain_links(text), 100))
            for url, label in items:
                if not LINK.match(url) or IGNORE.search(url + label):
                    continue
                # Some notifications contain only one opaque signed URL.
                if is_download(url, label) or (len(items) == 1 and not label.strip()):
                    yield url
        except (LookupError, ValueError, AssertionError, TypeError):
            continue
        if not remaining:
            break


def target(url, hosts):
    if len(url) > MAX_URL or re.search(r'[\x00-\x20\x7f\\]', url):
        raise LinkError(BLOCKED)
    try:
        parsed = urlsplit(url)
        host = parsed.hostname
    except ValueError:
        raise LinkError(BLOCKED) from None
    if (parsed.scheme != 'https' or host not in hosts or not HOST.fullmatch(host)
            or parsed.netloc.lower() not in (host, host + ':443') or parsed.path.startswith('//')):
        raise LinkError(BLOCKED)
    path = parsed.path or '/'
    if parsed.query:
        path += '?' + parsed.query
    return host, quote(path, safe="/%?&=;+,:@!$'()*~-._")


def public_endpoint(host, timeout):
    # Resolve an absolute name once. Reject the entire answer if any address is unsafe.
    lookup = _DNS.submit(socket.getaddrinfo, host + '.', 443, type=socket.SOCK_STREAM)
    try:
        records = lookup.result(timeout=timeout)
    finally:
        lookup.cancel()
    if not records:
        raise LinkError(FAILED)
    for family, _, _, _, address in records:
        ip = ipaddress.ip_address(address[0])
        if (not ip.is_global or ip.is_multicast or ip.is_reserved or ip.is_loopback or ip.is_link_local
                or family not in (socket.AF_INET, socket.AF_INET6) or ip in _IPV4_RELAY
                or (ip.version == 6 and (ip.ipv4_mapped or ip.sixtofour or ip.teredo or address[3]
                                        or ip not in _IPV6_PUBLIC))):
            raise LinkError(BLOCKED)
    return records[0][0], records[0][4]


def _interrupt(stream):
    try:
        stream.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass


def request(host, path, deadline, budget, limit):
    def remaining():
        seconds = deadline - time.monotonic()
        if seconds <= 0:
            raise TimeoutError
        return seconds

    family, endpoint = public_endpoint(host, remaining())
    context = ssl.create_default_context()
    with socket.socket(family, socket.SOCK_STREAM) as sock:
        sock.settimeout(remaining())
        sock.connect(endpoint)
        sock.settimeout(remaining())
        with context.wrap_socket(sock, server_hostname=host) as stream:
            # A socket inactivity timeout alone cannot bound slow headers or chunked bodies.
            timer = threading.Timer(remaining(), _interrupt, (stream,))
            timer.start()
            try:
                stream.sendall((f'GET {path} HTTP/1.1\r\nHost: {host}\r\n'
                                'Accept-Encoding: identity\r\nConnection: close\r\n\r\n').encode('ascii'))
                with http.client.HTTPResponse(stream) as response:
                    response.begin()
                    if response.status in (301, 302, 303, 307, 308):
                        location = response.getheader('Location')
                        if not location:
                            raise LinkError(FAILED)
                        return location, b'', False
                    if response.status != 200 or response.getheader('Content-Encoding', 'identity').lower() != 'identity':
                        raise LinkError(FAILED)
                    html = response.headers.get_content_type() == 'text/html'
                    cap = min(limit, budget.bytes_left, MAX_BODY if html else limit)
                    if (response.length or 0) > cap:
                        raise LinkError(LIMIT)
                    data = bytearray()
                    while chunk := response.read1(min(65536, cap + 1 - len(data))):
                        budget.bytes_left -= len(chunk)
                        data.extend(chunk)
                        if len(data) > cap:
                            raise LinkError(LIMIT)
                    remaining()
                    if response.length or not data:
                        raise LinkError(FAILED)
                    return '', bytes(data), html
            finally:
                timer.cancel()


class Downloads:
    """One mailbox sync shares a bounded request, byte and elapsed network budget."""
    def __init__(self, hosts, limit):
        self.hosts = set(hosts.split(', '))
        self.limit = limit
        self.requests_left = MAX_REQUESTS
        self.bytes_left = MAX_BYTES
        self.seconds_left = MAX_SECONDS

    @property
    def exhausted(self):
        return min(self.requests_left, self.bytes_left, self.seconds_left) <= 0

    def fetch(self, url):
        start = time.monotonic()
        deadline = start + min(self.seconds_left, LINK_SECONDS)
        landing = False
        redirects = 0
        try:
            while True:
                host, path = target(url, self.hosts)
                if self.exhausted or time.monotonic() >= deadline:
                    raise LinkError(LIMIT)
                self.requests_left -= 1
                location, data, html = request(host, path, deadline, self, self.limit)
                if location:
                    redirects += 1
                    if redirects > REDIRECTS:
                        raise LinkError(FAILED)
                    url = urljoin(url, location)
                    continue
                if not html and not re.match(br'\s*<(?:!doctype html|html|a\s|body|head|div)', data[:512], re.I):
                    return data
                if landing:
                    raise LinkError(NO_FILE)
                landing = True
                parser = Anchors()
                parser.feed(data[:MAX_BODY].decode('utf-8', 'replace'))
                blocked = False
                for href, label in parser.links:
                    if not href or href.startswith('#') or IGNORE.search(href + label):
                        continue
                    if is_download(href, label):
                        try:
                            candidate = urljoin(url, href)
                            target(candidate, self.hosts)
                        except (LinkError, ValueError):
                            blocked = True
                            continue
                        url = candidate
                        break
                else:
                    raise LinkError(BLOCKED if blocked else NO_FILE)
        except LinkError:
            raise
        except Exception:
            # Transport exceptions may echo signed URLs or HTTP response headers.
            raise LinkError(FAILED) from None
        finally:
            self.seconds_left -= time.monotonic() - start

    def recover(self, message):
        seen = set()
        blocked = False
        for url in candidates(message):
            try:
                key = target(url, self.hosts)
            except LinkError:
                blocked = True
                continue
            if key in seen:
                continue
            if len(seen) == MAX_LINKS or self.exhausted:
                yield None, LIMIT
                return
            seen.add(key)
            try:
                yield self.fetch(url), ''
            except LinkError as exc:
                yield None, str(exc)
        if blocked and not seen:
            yield None, BLOCKED
