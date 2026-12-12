import hashlib
import ipaddress
import math
import os
import secrets
import socket
import subprocess
import sys
import threading
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID


def lan_address():
    explicit = os.environ.get("BILLDESK_LAN_IP")
    if explicit:
        return str(ipaddress.IPv4Address(explicit))
    networks = tuple(ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))

    def usable(value):
        try:
            addr = ipaddress.IPv4Address(value)
        except ValueError:
            return False
        return any(addr in network for network in networks)

    # A VPN can take the default route while phones still reach the Wi-Fi interface.
    if sys.platform == "darwin":
        ports = subprocess.run(["/usr/sbin/networksetup", "-listallhardwareports"],
                               capture_output=True, text=True).stdout
        physical = [line[8:] for line in ports.splitlines() if line.startswith("Device: en")]
        for interface in dict.fromkeys(["en0", *physical]):
            address = subprocess.run(["/usr/sbin/ipconfig", "getifaddr", interface],
                                     capture_output=True, text=True).stdout.strip()
            if usable(address):
                return address
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            sock.connect(("192.0.2.1", 9))
            address = sock.getsockname()[0]
            if usable(address):
                return address
    except OSError:
        pass
    return "127.0.0.1"


def certificate(folder: Path):
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    key_path, cert_path = folder / "device.key", folder / "device.pem"
    if not cert_path.exists():
        key = ec.generate_private_key(ec.SECP256R1())
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Billdesk local workspace")])
        now = datetime.now(timezone.utc)
        cert = (x509.CertificateBuilder().subject_name(subject).issuer_name(subject)
                .public_key(key.public_key()).serial_number(x509.random_serial_number())
                .not_valid_before(now - timedelta(days=1)).not_valid_after(now + timedelta(days=1825))
                .sign(key, hashes.SHA256()))
        with os.fdopen(os.open(key_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as stream:
            stream.write(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                           serialization.NoEncryption()))
        temp = cert_path.with_suffix(".tmp")
        temp.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
        temp.replace(cert_path)
    cert = x509.load_pem_x509_certificate(cert_path.read_bytes())
    return key_path, cert_path, cert.fingerprint(hashes.SHA256()).hex()


def token_hash(token):
    return hashlib.sha256(token.encode()).hexdigest()


class Invitations:
    def __init__(self):
        self.lock = threading.Lock()
        self.id = ""
        self.code = ""
        self.used = False
        self.expires = 0
        self.attempts = 0
        self.owner_user_id = None

    def _status(self):
        if not self.id:
            return "idle"
        if self.used:
            return "used"
        if self.expires <= time.monotonic() or self.attempts >= 8:
            return "expired"
        return "active"

    def status(self):
        with self.lock:
            return {"id": self.id, "status": self._status()}

    def issue(self, reuse=False, owner_user_id=None):
        with self.lock:
            if not reuse or self._status() != "active" or self.owner_user_id != owner_user_id:
                self.id = secrets.token_hex(12)
                self.code = f"{secrets.randbelow(100000000):08d}"
                self.expires = time.monotonic() + 300
                self.used = False
                self.attempts = 0
                self.owner_user_id = owner_user_id
            return self.id, self.code, max(1, math.ceil(self.expires - time.monotonic()))

    def redeem(self, code):
        with self.lock:
            if self._status() != "active":
                return False, None
            self.attempts += 1
            if not secrets.compare_digest(code, self.code):
                return False, None
            self.used = True
            return True, self.owner_user_id

    def consume(self, code):
        ok, _ = self.redeem(code)
        return ok
