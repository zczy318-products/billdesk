"""Shared-mailbox invoice intake over IMAP, exercised against an in-memory fake server."""
import base64
import imaplib
import io
import os
import socket
import sqlite3
import tempfile
import threading
import unittest
import zipfile
from datetime import datetime, timedelta
from email.message import EmailMessage
from email.utils import format_datetime, make_msgid
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient
from PIL import Image
from reportlab.pdfgen import canvas

import app as service
import mail_intake
from test_classification_api import A, SELLER, einvoice, tiny_image
import test_client_maintenance
from test_pre_erp import PLAIN_INVOICE, Immediate, text_pdf
from test_workspace_login import initialize_admin

PASSWORD = "imap-auth-code-for-tests"
MONTHS = {name: index + 1 for index, name in enumerate(mail_intake.MONTHS)}


class FakeMailbox:
    """A single IMAP folder. Calling the instance opens a connection, like imaplib.IMAP4_SSL."""

    def __init__(self):
        self.messages = {}
        self.sizes = {}
        self.uidvalidity = 7
        self.next_uid = 100
        self.capabilities = ("IMAP4REV1", "AUTH=PLAIN")
        self.require_id = False
        self.connect_error = None
        self.commands = []
        self.connections = []
        self.search_gate = None

    def add(self, raw, days_ago=0):
        self.next_uid += 1
        self.messages[self.next_uid] = (datetime.now().date() - timedelta(days=days_ago), raw)
        return self.next_uid

    def renumber(self, uidvalidity):
        self.uidvalidity = uidvalidity
        self.messages = {index + 1: item for index, item in enumerate(self.messages.values())}
        self.next_uid = len(self.messages)

    def fetch_queries(self):
        return [entry[3] for entry in self.commands if entry[:2] == ("UID", "FETCH")]

    def searches(self):
        return [entry[2:] for entry in self.commands if entry[:2] == ("UID", "SEARCH")]

    def __call__(self, host, port, timeout):
        self.connections.append((host, port, timeout))
        if self.connect_error is not None:
            raise self.connect_error
        return FakeConnection(self)


class FakeConnection:
    def __init__(self, box):
        self.box = box
        self.capabilities = box.capabilities
        self.identified = False

    def login(self, user, password):
        self.box.commands.append(("LOGIN", user))
        if password != PASSWORD:
            raise imaplib.IMAP4.error("b'[AUTHENTICATIONFAILED] Invalid credentials (Failure)'")
        return "OK", [b"LOGIN completed"]

    def xatom(self, name, *args):
        self.box.commands.append(("XATOM", name) + args)
        self.identified = True
        return "OK", [b"ID completed"]

    def select(self, mailbox, readonly=False):
        self.box.commands.append(("SELECT", mailbox, readonly))
        if self.box.require_id and not self.identified:
            return "NO", [b"SELECT Unsafe Login. Please contact kefu@188.com for help"]
        if mailbox != '"INBOX"':
            return "NO", [b"Mailbox does not exist"]
        return "OK", [str(len(self.box.messages)).encode()]

    def response(self, code):
        assert code == "UIDVALIDITY"
        return code, [str(self.box.uidvalidity).encode()]

    def uid(self, command, *args):
        self.box.commands.append(("UID", command) + args)
        uids = sorted(self.box.messages)
        if command == "SEARCH":
            if self.box.search_gate is not None:
                entered, release = self.box.search_gate
                entered.set()
                assert release.wait(5)
            if args[0] == "SINCE":
                day, month, year = args[1].split("-")
                since = datetime(int(year), MONTHS[month], int(day)).date()
                found = [uid for uid in uids if self.box.messages[uid][0] >= since]
            else:
                low = int(args[1].split(":")[0])
                # "n:*" always matches the newest message, even when its UID is below n.
                found = [uid for uid in uids if uid >= low] or uids[-1:]
            return "OK", [" ".join(map(str, found)).encode()]
        assert command == "FETCH"
        uidset, query = args
        if query == "(RFC822.SIZE)":
            lines = []
            for index, uid in enumerate(int(item) for item in uidset.split(",")):
                size = self.box.sizes.get(uid, len(self.box.messages[uid][1]))
                lines.append(f"{index + 1} (UID {uid} RFC822.SIZE {size})".encode())
            return "OK", lines
        assert query.startswith("(BODY.PEEK["), query
        uid = int(uidset)
        raw = self.box.messages[uid][1]
        if "HEADER.FIELDS" in query:
            raw = raw.split(b"\n\n", 1)[0] + b"\n\n"
        return "OK", [(f"1 (UID {uid} BODY[] {{{len(raw)}}}".encode(), raw), b")"]

    def logout(self):
        self.box.commands.append(("LOGOUT",))
        return "BYE", [b"logout"]


def message(subject, *attachments, sender="开票方 <billing@supplier.example>", days_ago=0):
    msg = EmailMessage()
    msg["From"] = sender
    msg["To"] = "fapiao@ledger.example.test"
    msg["Subject"] = subject
    msg["Date"] = format_datetime(datetime.now().astimezone() - timedelta(days=days_ago))
    msg["Message-ID"] = make_msgid(domain="supplier.example")
    msg.set_content("请查收本月发票。")
    for name, data, maintype, subtype in attachments:
        msg.add_attachment(data, maintype=maintype, subtype=subtype, filename=name)
    return msg.as_bytes()


def rfc2047_message(filename, data):
    encoded = base64.b64encode(filename.encode()).decode()
    body = base64.encodebytes(data).decode()
    return (
        "From: =?UTF-8?B?" + base64.b64encode("示例供应商".encode()).decode() + "?= <billing@supplier.example>\n"
        "Subject: =?UTF-8?B?" + base64.b64encode("电子发票通知".encode()).decode() + "?=\n"
        "Date: " + format_datetime(datetime.now().astimezone()) + "\n"
        "Message-ID: <rfc2047@supplier.example>\n"
        "MIME-Version: 1.0\n"
        'Content-Type: multipart/mixed; boundary="b1"\n\n'
        "--b1\nContent-Type: text/plain; charset=utf-8\n\nhello\n"
        "--b1\nContent-Type: application/pdf\n"
        f'Content-Disposition: attachment; filename="=?UTF-8?B?{encoded}?="\n'
        "Content-Transfer-Encoding: base64\n\n" + body + "--b1--\n"
    ).encode()


def pdf(label):
    return b"%PDF-1.4\n% " + label.encode() + b"\n%%EOF\n"


def photo():
    buffer = io.BytesIO()
    Image.frombytes("L", (240, 320), os.urandom(240 * 320)).save(buffer, format="PNG")
    return buffer.getvalue()


def ofd():
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        archive.writestr("OFD.xml", "<ofd:OFD xmlns:ofd='http://www.ofdspec.org/2016'/>")
    return buffer.getvalue()


def bundle(entries):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, data in entries:
            archive.writestr(zipfile.ZipInfo(name), data)
    return buffer.getvalue()


class MailIntakeTest(unittest.TestCase):
    member_client = test_client_maintenance.ClientMaintenanceTest.member_client

    def setUp(self):
        self.data = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.data.chmod(0o700)
        self.box = FakeMailbox()
        self.enterContext(patch.object(service, "DATA", self.data))
        self.enterContext(patch.object(service, "workers", Immediate()))
        self.enterContext(patch.object(service.mail, "connect", self.box))
        self.enterContext(patch.object(service.mail, "tick_seconds", 3600))
        # Placeholder PDFs cannot be recognized; the invoice check has its own tests below.
        self.enterContext(patch.object(service.mail, "check", None))
        self.web = self.enterContext(TestClient(service.app, base_url="http://127.0.0.1"))
        initialize_admin(self.web, self.data)
        self._number = 26440000100000000000

    def next_number(self):
        self._number += 1
        return str(self._number)

    def configure(self, **overrides):
        body = {
            "host": "imap.exmail.qq.com", "port": 993, "username": "fapiao@ledger.example.test",
            "password": PASSWORD, "folder": "INBOX", "enabled": True, "interval_minutes": 10,
            "lookback_days": 30, **overrides,
        }
        response = self.web.put("/api/mail/settings", json=body)
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def sync(self, client=None):
        response = (client or self.web).post("/api/mail/sync")
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def log(self):
        return self.web.get("/api/mail/status").json()["log"]

    def recorder(self):
        stored = []

        def store(name, kind, data):
            stored.append((name, kind, data))
            return {"id": len(stored), "result": "imported"}

        self.enterContext(patch.object(service.mail, "store", store))
        return stored

    def test_settings_are_admin_only_and_the_secret_never_leaves_the_server(self):
        member = self.member_client()
        for method, path in (("get", "/api/mail/settings"), ("put", "/api/mail/settings"), ("post", "/api/mail/test")):
            with self.subTest(path=path, method=method):
                self.assertEqual(member.request(method.upper(), path, json={}).status_code, 403)
        self.assertEqual(self.web.get("/api/mail/settings").json()["has_password"], False)
        saved = self.configure()
        self.assertTrue(saved["has_password"])
        self.assertNotIn("password", saved)
        secret = self.data / mail_intake.SECRET_FILE
        self.assertEqual(secret.read_text(), PASSWORD)
        self.assertEqual(secret.stat().st_mode & 0o777, 0o600)
        for client in (self.web, member):
            status = client.get("/api/mail/status")
            self.assertEqual(status.status_code, 200)
            self.assertNotIn(PASSWORD, status.text)
        self.assertNotIn(PASSWORD, self.web.get("/api/mail/settings").text)
        for name in ("ledger.sqlite3", "ledger.sqlite3-wal"):
            path = self.data / name
            if path.exists():
                self.assertNotIn(PASSWORD.encode(), path.read_bytes())

        kept = self.configure(password=None, folder="INBOX", interval_minutes=15)
        self.assertTrue(kept["has_password"])
        self.assertEqual(kept["interval_minutes"], 15)
        self.configure(password="")
        self.assertEqual(secret.read_text(), PASSWORD)
        self.assertEqual(self.web.get("/api/mail/settings").json()["interval_minutes"], 10)

        moved = self.web.put("/api/mail/settings", json={**saved, "host": "imap.qq.com"})
        self.assertEqual(moved.status_code, 400)
        self.assertIn("重新填写授权码", moved.json()["detail"])
        self.assertEqual(self.web.get("/api/mail/settings").json()["host"], "imap.exmail.qq.com")
        too_fast = self.web.put("/api/mail/settings", json={**saved, "interval_minutes": 4})
        self.assertEqual(too_fast.status_code, 400)
        self.assertIn("5", too_fast.json()["detail"])
        outlook = self.web.put("/api/mail/settings", json={**saved, "host": "outlook.office365.com"})
        self.assertEqual(outlook.status_code, 400)
        self.assertIn("OAuth", outlook.json()["detail"])
        self.assertEqual(self.web.put("/api/mail/settings", json={**saved, "host": "bad host"}).status_code, 400)
        gmail = self.web.put("/api/mail/settings", json={
            **saved, "host": "imap.gmail.com", "username": "fapiao@gmail.example.test", "password": "{{SECRET_ooldrerg}}",
        })
        self.assertEqual(gmail.status_code, 200, gmail.text)
        self.assertEqual(self.web.get("/api/mail/settings").json()["host"], "imap.gmail.com")

    def test_connection_test_reports_count_and_plain_failures(self):
        self.box.add(message("一", ("a.pdf", pdf("a"), "application", "pdf")))
        self.configure(enabled=False)
        ok = self.web.post("/api/mail/test")
        self.assertEqual(ok.status_code, 200, ok.text)
        self.assertEqual(ok.json()["messages"], 1)
        same = {"host": "imap.exmail.qq.com", "port": 993, "username": "FAPIAO@ledger.example.test", "folder": "INBOX"}
        self.assertEqual(self.web.post("/api/mail/test", json=same).json()["messages"], 1)
        draft = {"host": "imap.qq.com", "port": 993, "username": "other@ledger.example.test", "folder": "INBOX"}
        connections = len(self.box.connections)
        elsewhere = self.web.post("/api/mail/test", json=draft)
        self.assertEqual(elsewhere.status_code, 400)
        self.assertIn("授权码", elsewhere.json()["detail"])
        self.assertEqual(len(self.box.connections), connections)
        draft["password"] = PASSWORD
        self.assertEqual(self.web.post("/api/mail/test", json=draft).json()["messages"], 1)
        self.assertEqual(self.box.connections[-1][0], "imap.qq.com")
        self.assertEqual(self.web.get("/api/mail/settings").json()["host"], "imap.exmail.qq.com")

        wrong = self.web.post("/api/mail/test", json={**draft, "password": "wrong-code"})
        self.assertEqual(wrong.status_code, 502)
        self.assertIn("授权码不正确", wrong.json()["detail"])
        self.assertNotIn("wrong-code", wrong.text)
        missing = self.web.post("/api/mail/test", json={**draft, "folder": "发票"})
        self.assertIn("找不到邮箱文件夹", missing.json()["detail"])
        self.assertIn(("SELECT", '"&U9F5aA-"', True), self.box.commands)
        self.box.connect_error = socket.timeout("timed out")
        self.assertIn("超时", self.web.post("/api/mail/test").json()["detail"])
        self.box.connect_error = socket.gaierror(8, "nodename nor servname provided")
        self.assertIn("找不到邮箱服务器", self.web.post("/api/mail/test").json()["detail"])

    def test_login_failure_is_recorded_in_status_and_the_service_keeps_running(self):
        self.configure()
        (self.data / mail_intake.SECRET_FILE).write_text("expired-code")
        failed = self.web.post("/api/mail/sync")
        self.assertEqual(failed.status_code, 502)
        self.assertIn("授权码不正确", failed.json()["detail"])
        status = self.web.get("/api/mail/status").json()
        self.assertIn("授权码不正确", status["last_error"])
        self.assertEqual(status["last_sync"], "")
        self.assertTrue(status["last_attempt"])
        self.assertNotIn("expired-code", str(status))
        self.box.connect_error = ConnectionResetError("reset")
        with sqlite3.connect(self.data / "ledger.sqlite3") as conn:
            conn.execute("UPDATE mail_status SET last_attempt=0")
        self.assertTrue(service.mail.poll_once())
        self.assertIn("无法连接邮箱服务器", self.web.get("/api/mail/status").json()["last_error"])
        self.assertEqual(self.web.get("/api/auth/status").status_code, 200)

    def test_first_sync_uses_lookback_then_tracks_uids_without_marking_mail_read(self):
        old = self.box.add(message("旧邮件", ("old.pdf", pdf("old"), "application", "pdf"), days_ago=40), days_ago=40)
        recent = self.box.add(message("本月发票", ("recent.pdf", pdf("recent"), "application", "pdf"), days_ago=3), days_ago=3)
        self.configure(lookback_days=30)
        first = self.sync()
        self.assertEqual((first["messages"], first["imported"]), (1, 1))
        since = datetime.now().date() - timedelta(days=30)
        self.assertEqual(self.box.searches()[0], ("SINCE", mail_intake.imap_date(since)))
        self.assertEqual([row["uid"] for row in self.log()], [recent])
        self.assertNotIn(old, [row["uid"] for row in self.log()])

        second = self.sync()
        self.assertEqual((second["messages"], second["imported"]), (0, 0))
        self.assertEqual(self.box.searches()[-1], ("UID", f"{recent + 1}:*"))

        newest = self.box.add(message("新发票", ("new.pdf", pdf("new"), "application", "pdf")))
        third = self.sync()
        self.assertEqual((third["messages"], third["imported"]), (1, 1))
        self.assertEqual(self.log()[0]["uid"], newest)

        queries = self.box.fetch_queries()
        self.assertTrue(queries)
        for query in queries:
            self.assertTrue(query == "(RFC822.SIZE)" or query.startswith("(BODY.PEEK["), query)
        self.assertTrue(all(entry[2] for entry in self.box.commands if entry[0] == "SELECT"))
        self.assertIn(("LOGOUT",), self.box.commands)
        status = self.web.get("/api/mail/status").json()
        self.assertEqual(status["last_result"]["imported"], 1)
        self.assertTrue(status["last_sync"])
        self.assertEqual(status["last_error"], "")

    def test_uidvalidity_change_rescans_window_and_records_duplicates(self):
        self.box.add(message("发票", ("a.xml", einvoice(self.next_number()), "application", "xml")))
        self.configure()
        self.assertEqual(self.sync()["imported"], 1)
        self.box.renumber(uidvalidity=8)
        again = self.sync()
        self.assertEqual((again["messages"], again["imported"], again["duplicate"]), (1, 0, 1))
        self.assertEqual(self.box.searches()[-1][0], "SINCE")
        self.assertEqual(len(self.web.get("/api/docs").json()), 1)
        self.assertEqual(self.log()[0]["result"], "duplicate")
        self.assertEqual(self.log()[0]["doc"], self.log()[1]["doc"])

    def test_attachment_filtering(self):
        stored = self.recorder()
        big = pdf("x" * 120_000)
        self.box.add(message(
            "混合附件",
            ("invoice.pdf", pdf("one"), "application", "pdf"),
            ("invoice.xml", einvoice("1"), "application", "xml"),
            ("invoice.ofd", ofd(), "application", "octet-stream"),
            ("scan.png", photo(), "image", "png"),
            ("logo.png", tiny_image("PNG"), "image", "png"),
            ("huge.pdf", big, "application", "pdf"),
            ("contract.docx", b"not an invoice at all", "application", "octet-stream"),
            ("batch.zip", bundle([
                ("发票/two.pdf", pdf("two")),
                ("three.xml", einvoice("3")),
                ("../escape.pdf", pdf("escape")),
                ("inner.zip", bundle([("four.pdf", pdf("four"))])),
                ("readme.txt", b"hello"),
                ("__MACOSX/._two.pdf", b"resource fork"),
            ]), "application", "zip"),
        ))
        self.box.add(message("只有正文的通知"))
        self.configure()
        with patch.object(service.mail, "limit", 100_000):
            result = self.sync()
        self.assertEqual([item[0] for item in stored], ["invoice.pdf", "invoice.xml", "invoice.ofd", "scan.png", "two.pdf", "three.xml"])
        self.assertEqual([item[1] for item in stored], [
            "application/pdf", "application/xml", "application/ofd", "image/png", "application/pdf", "application/xml",
        ])
        self.assertEqual(stored[4][2], pdf("two"))
        self.assertEqual((result["messages"], result["imported"], result["skipped"]), (2, 6, 7))
        reasons = {row["filename"]: row["reason"] for row in self.log() if row["result"] == "skipped"}
        self.assertIn("过小", reasons["logo.png"])
        self.assertIn("20 MB", reasons["huge.pdf"])
        self.assertIn("不是发票文件", reasons["contract.docx"])
        self.assertIn("不安全", reasons["batch.zip/../escape.pdf"])
        self.assertIn("压缩包内的压缩包", reasons["batch.zip/inner.zip"])
        self.assertIn("不是发票文件", reasons["batch.zip/readme.txt"])
        self.assertEqual(reasons[""], "邮件中没有附件")
        row = next(row for row in self.log() if row["filename"] == "batch.zip/发票/two.pdf")
        self.assertEqual((row["result"], row["sender"], row["subject"]), ("imported", "开票方 <billing@supplier.example>", "混合附件"))
        self.assertTrue(row["message_id"].endswith("@supplier.example>"))

    def test_mail_without_a_file_part_is_judged_from_headers_only(self):
        stored = self.recorder()
        plain = self.box.add(message("只有正文"))
        rich = EmailMessage()
        rich["From"] = "营销 <news@shop.example>"
        rich["Subject"] = "双十二大促"
        rich["Date"] = format_datetime(datetime.now().astimezone())
        rich["Message-ID"] = make_msgid(domain="shop.example")
        rich.set_content("纯文本版本")
        rich.add_alternative("<p>网页版本</p>", subtype="html")
        styled = self.box.add(rich.as_bytes())
        invoice = self.box.add(message("发票", ("a.pdf", pdf("a"), "application", "pdf")))
        self.configure()
        result = self.sync()
        self.assertEqual((result["messages"], result["imported"], result["skipped"]), (3, 1, 2))
        self.assertEqual([item[0] for item in stored], ["a.pdf"])
        full = [entry[2] for entry in self.box.commands if entry[:2] == ("UID", "FETCH") and entry[3] == "(BODY.PEEK[])"]
        self.assertEqual(full, [str(invoice)])
        skipped = {row["uid"]: row for row in self.log() if row["result"] == "skipped"}
        self.assertEqual({skipped[plain]["reason"], skipped[styled]["reason"]}, {"邮件中没有附件"})
        self.assertEqual(skipped[styled]["subject"], "双十二大促")
        self.assertTrue(mail_intake.may_carry_attachment("application/pdf"))
        self.assertTrue(mail_intake.may_carry_attachment("multipart/signed"))
        self.assertFalse(mail_intake.may_carry_attachment("multipart/related"))
        self.assertFalse(mail_intake.may_carry_attachment(""))

    def test_only_attachments_recognized_as_invoices_are_imported(self):
        self.enterContext(patch.object(service.mail, "check", service.mail_invoice_reason))
        buffer = io.BytesIO()
        locked = canvas.Canvas(buffer, encrypt="statement-password")
        locked.drawString(48, 760, "Combined Daily Statement")
        locked.save()
        statement = text_pdf(["Combined Daily Statement", "Account M27606121", "Cash balance HKD 12,345.00",
                              "Trade date 2026-11-11", "This is not a tax invoice."])
        self.box.add(message(
            "混合附件",
            ("invoice.pdf", text_pdf(PLAIN_INVOICE.splitlines()), "application", "pdf"),
            ("invoice.xml", einvoice(self.next_number()), "application", "xml"),
            ("statement.pdf", statement, "application", "pdf"),
            ("locked.pdf", buffer.getvalue(), "application", "pdf"),
            ("note.xml", b"<?xml version='1.0'?><note><to>finance</to></note>", "application", "xml"),
            ("broken.pdf", pdf("broken"), "application", "pdf"),
            ("Receipt-2673.pdf", text_pdf(["Page 1 of 2", "Receipt", "Invoice number IDLSAUKV-0007",
                                           "Receipt number 2673-9967-0335", "Amount paid $8.00"]), "application", "pdf"),
            ("收据.pdf", text_pdf(["收据", "收款单位：示例物业有限公司", "金额：¥320.00"]), "application", "pdf"),
        ))
        self.configure()
        result = self.sync()
        self.assertEqual((result["imported"], result["skipped"]), (4, 4), self.log())
        docs = self.web.get("/api/docs").json()
        self.assertEqual(sorted(doc["name"] for doc in docs), ["Receipt-2673.pdf", "invoice.pdf", "invoice.xml", "收据.pdf"])
        reasons = {row["filename"]: row["reason"] for row in self.log() if row["result"] == "skipped"}
        self.assertEqual(reasons["statement.pdf"], "识别后不是发票")
        self.assertEqual(reasons["note.xml"], "识别后不是发票")
        self.assertIn("密码", reasons["locked.pdf"])
        self.assertIn("无法识别", reasons["broken.pdf"])

    def test_oversized_message_is_skipped_without_download(self):
        stored = self.recorder()
        uid = self.box.add(message("超大邮件", ("a.pdf", pdf("a"), "application", "pdf")))
        self.box.sizes[uid] = mail_intake.MAX_MESSAGE_BYTES + 1
        self.configure()
        self.assertEqual(self.sync()["skipped"], 1)
        self.assertEqual(stored, [])
        self.assertNotIn("(BODY.PEEK[])", self.box.fetch_queries())
        entry = self.log()[0]
        self.assertEqual(entry["subject"], "超大邮件")
        self.assertIn("未下载", entry["reason"])

    def test_rfc2047_filename_and_headers_are_decoded(self):
        stored = self.recorder()
        self.box.add(rfc2047_message("电子发票-2026.pdf", pdf("named")))
        self.configure()
        self.sync()
        self.assertEqual(stored[0][0], "电子发票-2026.pdf")
        entry = self.log()[0]
        self.assertEqual((entry["filename"], entry["subject"]), ("电子发票-2026.pdf", "电子发票通知"))
        self.assertIn("示例供应商", entry["sender"])

    def test_netease_mailbox_gets_id_before_select(self):
        self.recorder()
        self.box.require_id = True
        self.box.add(message("发票", ("a.pdf", pdf("a"), "application", "pdf")))
        self.configure(host="imap.163.com")
        refused = self.web.post("/api/mail/sync")
        self.assertEqual(refused.status_code, 502)
        self.assertIn("Unsafe Login", refused.json()["detail"])
        self.box.capabilities = ("IMAP4REV1", "ID")
        self.assertEqual(self.sync()["imported"], 1)
        names = [entry[0] for entry in self.box.commands]
        last_select = len(names) - 1 - names[::-1].index("SELECT")
        self.assertEqual(names[last_select - 1], "XATOM")
        self.assertIn(("XATOM", "ID", '("name" "billdesk" "version" "1.0")'), self.box.commands)

    def test_imported_docs_are_processed_classified_and_deduplicated(self):
        client = self.web.post("/api/clients", json={"name": A[0], "tax_id": A[1]}).json()
        xml = einvoice(self.next_number(), buyer=A, seller=SELLER)
        self.box.add(message("发票一", ("invoice.xml", xml, "application", "xml")))
        self.box.add(message("重复转发", ("copy.xml", xml, "application", "xml")))
        self.configure()
        member = self.member_client()
        result = self.sync(member)
        self.assertEqual((result["imported"], result["duplicate"]), (1, 1))
        docs = self.web.get("/api/docs").json()
        self.assertEqual(len(docs), 1)
        doc = self.web.get(f"/api/docs/{docs[0]['id']}/detail").json()
        self.assertEqual(doc["origin"], "邮箱收票")
        self.assertEqual(doc["status"], "review")
        self.assertEqual(doc["fields"]["total"], "106.00")
        self.assertEqual(doc["fields"]["client_id"], str(client["id"]))
        self.assertEqual(doc["classification"]["status"], "matched")
        log = self.log()
        self.assertEqual([row["result"] for row in log], ["duplicate", "imported"])
        self.assertEqual(log[0]["doc"], doc["id"])

    def test_background_poller_respects_interval_maintenance_and_manual_sync_lock(self):
        self.recorder()
        self.box.add(message("发票", ("a.pdf", pdf("a"), "application", "pdf")))
        self.configure(enabled=False)
        self.assertFalse(service.mail.poll_once())
        self.configure(enabled=True)
        (self.data / ".maintenance-readonly").write_text("")
        self.assertFalse(service.mail.poll_once())
        (self.data / ".maintenance-readonly").unlink()
        self.assertTrue(service.mail.poll_once())
        self.assertFalse(service.mail.poll_once())
        self.assertEqual(len(self.box.connections), 1)

        entered, release = threading.Event(), threading.Event()
        self.box.search_gate = (entered, release)
        with sqlite3.connect(self.data / "ledger.sqlite3") as conn:
            conn.execute("UPDATE mail_status SET last_attempt=0")
        manual = threading.Thread(target=lambda: self.web.post("/api/mail/sync"))
        manual.start()
        try:
            self.assertTrue(entered.wait(5))
            self.assertTrue(self.web.get("/api/mail/status").json()["running"])
            self.assertFalse(service.mail.poll_once())
            busy = self.web.post("/api/mail/sync")
            self.assertEqual(busy.status_code, 409)
            self.assertIn("正在收取", busy.json()["detail"])
            self.assertEqual(len(self.box.connections), 2)
        finally:
            release.set()
            manual.join(5)
        self.assertFalse(self.web.get("/api/mail/status").json()["running"])

    def test_poller_thread_stops_with_the_service(self):
        thread = service.mail._thread
        self.assertTrue(thread.is_alive())
        with TestClient(service.app, base_url="http://127.0.0.1"):
            self.assertIs(service.mail._thread, thread)
        self.assertFalse(thread.is_alive())
        self.assertIsNone(service.mail._thread)

    def test_mailbox_name_encoding(self):
        self.assertEqual(mail_intake.imap_utf7("~peter/mail/台北/日本語"), "~peter/mail/&U,BTFw-/&ZeVnLIqe-")
        self.assertEqual(mail_intake.quote_mailbox('A&"B'), '"A&-\\"B"')


if __name__ == "__main__":
    unittest.main()
