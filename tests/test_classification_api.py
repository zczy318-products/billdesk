"""Synthetic API coverage for shared-ledger client classification."""
import csv
import io
import json
import sys
import tempfile
import unittest
from decimal import Decimal
from pathlib import Path
from unittest.mock import patch
from xml.sax.saxutils import escape

from fastapi.testclient import TestClient
from openpyxl import load_workbook
from PIL import Image

import app as service
import invoice_drop as drop
from pairing import Invitations
from processing import CATEGORIES, suggest_category
from test_invoice_layout import make_invoice
from test_pre_erp import Immediate, text_pdf
from test_workspace_login import initialize_admin

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
import package_desktop as pkg


A = ("客户甲", "91310000123456789A")
B = ("客户乙", "91310000987654321B")
SELLER = ("阿里云计算示例有限公司", "91330100111122223C")
OTHER = ("无关公司", "91310000MA0OTHER01")
BUYER_LAYOUT = ("示例购买方", "TESTBUYER123456789")


def einvoice(number, buyer=A, seller=SELLER, item="云服务器年度订阅"):
    return f"""<EInvoice><Header><EIid>{number}</EIid></Header><EInvoiceData>
    <SellerInformation><SellerName>{escape(seller[0])}</SellerName><SellerIdNum>{seller[1]}</SellerIdNum></SellerInformation>
    <BuyerInformation><BuyerName>{escape(buyer[0])}</BuyerName><BuyerIdNum>{buyer[1]}</BuyerIdNum></BuyerInformation>
    <BasicInformation><TotalAmWithoutTax>100.00</TotalAmWithoutTax><TotalTaxAm>6.00</TotalTaxAm>
    <TotalTax-includedAmount>106.00</TotalTax-includedAmount></BasicInformation>
    <IssuItemInformation><ItemName>{escape(item)}</ItemName></IssuItemInformation></EInvoiceData>
    <TaxSupervisionInfo><InvoiceNumber>{number}</InvoiceNumber><IssueTime>2026-12-09</IssueTime></TaxSupervisionInfo>
    </EInvoice>""".encode()


def tiny_image(fmt):
    buffer = io.BytesIO()
    Image.new("RGB", (8, 8), "white").save(buffer, format=fmt)
    return buffer.getvalue()


class ClassificationApiTest(unittest.TestCase):
    def setUp(self):
        self.data = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(service, "DATA", self.data))
        self.enterContext(patch.object(service, "workers", Immediate()))
        self.web = self.enterContext(TestClient(service.app, base_url="http://127.0.0.1"))
        initialize_admin(self.web, self.data)
        self._number = 26330000100000000000

    def next_number(self):
        self._number += 1
        return str(self._number)

    def register(self, party):
        response = self.web.post("/api/clients", json={"name": party[0], "tax_id": party[1]})
        self.assertEqual(response.status_code, 200, response.text)
        body = response.json()
        self.assertEqual(set(body), {"id", "name", "tax_id"})
        self.assertIsInstance(body["id"], int)
        self.assertEqual(body["tax_id"], party[1])
        return body

    def upload(self, name, data, hint=None):
        form = {} if hint is None else {"client_hint": str(hint)}
        response = self.web.post("/api/import", files={"file": (name, data, "application/octet-stream")}, data=form)
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()["id"]

    def detail(self, doc):
        response = self.web.get(f"/api/docs/{doc}/detail")
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def review(self, row, edits=None, approve=False, **extra):
        return self.web.post(f"/api/docs/{row['id']}/review", json={
            "revision": row["revision"],
            "approve": approve,
            "fields": {**row["fields"], **(edits or {})},
            **extra,
        })

    def test_category_whitelist_and_packaged_runtime_copy(self):
        self.assertIn("云服务费", CATEGORIES)
        self.assertEqual(suggest_category("云服务器年度订阅")[0], "云服务费")
        self.assertEqual(suggest_category("办公运费")[0], "")
        self.assertIn("多个", suggest_category("办公运费")[1])
        self.assertEqual(
            pkg.BACKEND_FILES[pkg.BACKEND_FILES.index("processing.py") + 1],
            "client_classification.py",
        )

    def test_clients_follow_member_admin_and_paired_device_access(self):
        stranger = TestClient(service.app, base_url="http://127.0.0.1")
        self.addCleanup(stranger.close)
        self.assertEqual(stranger.get("/api/clients").status_code, 401)
        invite = self.web.post("/api/admin/invites", json={"email": "member@ledger.example.test"})
        invite.raise_for_status()
        member = TestClient(service.app, base_url="http://127.0.0.1")
        self.addCleanup(member.close)
        member.post("/api/auth/invite/activate", json={
            "token": invite.json()["token"], "password": "member-password-ok",
        }).raise_for_status()
        self.assertEqual(member.post("/api/clients", json={"name": "成员公司", "tax_id": A[1]}).status_code, 403)
        created = self.register(A)
        listed = member.get("/api/clients")
        self.assertEqual(listed.status_code, 200)
        self.assertEqual(listed.json(), {"clients": [created]})
        self.enterContext(patch.object(service, "invitations", Invitations()))
        self.enterContext(patch.object(service.app.state, "fingerprint", "a" * 64, create=True))
        self.enterContext(patch.object(service.app.state, "device_url", "https://127.0.0.1:8877", create=True))
        device = TestClient(service.device_app)
        self.addCleanup(device.close)
        invitation = self.web.post("/api/devices/invite").json()
        paired = device.post("/api/pair", json={"code": invitation["code"], "name": "Desk phone"})
        self.assertEqual(paired.status_code, 200, paired.text)
        device.headers["Authorization"] = "Bearer " + paired.json()["token"]
        self.assertEqual(device.get("/api/clients").json(), {"clients": [created]})
        self.assertEqual(device.post("/api/clients", json={"name": "设备公司", "tax_id": B[1]}).status_code, 404)

    def test_late_client_repairs_open_rows_and_repeat_reads_stay_stable(self):
        number = self.next_number()
        doc = self.upload("early.xml", einvoice(number))
        first = self.detail(doc)
        self.assertEqual(first["fields"]["client_id"], "")
        self.assertEqual(first["classification"]["status"], "unassigned")
        self.assertEqual(first["fields"]["category"], "云服务费")
        self.assertIn("阿里云", first["fields"]["tags"])
        self.assertNotIn("classification_locked", first)
        created = self.register(A)
        repaired = self.detail(doc)
        self.assertGreater(repaired["revision"], first["revision"])
        self.assertEqual(repaired["fields"]["client_id"], str(created["id"]))
        self.assertEqual(repaired["fields"]["client_name"], A[0])
        self.assertEqual(repaired["fields"]["direction"], "purchase")
        self.assertEqual(repaired["classification"]["status"], "matched")
        again = self.detail(doc)
        self.assertEqual(again["revision"], repaired["revision"])
        self.assertEqual(again["fields"], repaired["fields"])
        self.assertEqual(again["classification"], repaired["classification"])
        listed = self.web.get("/api/docs").json()
        self.assertEqual(listed[0]["classification"]["status"], "matched")
        self.assertNotIn("client_hint", listed[0])

    def test_hint_conflict_never_switches_and_blocks_approval(self):
        owner_a = self.register(A)
        owner_b = self.register(B)
        doc = self.upload("hint.xml", einvoice(self.next_number(), buyer=B), hint=owner_a["id"])
        row = self.detail(doc)
        self.assertEqual(row["classification"]["status"], "conflict")
        self.assertEqual(row["fields"]["client_id"], "")
        self.assertEqual(row["fields"]["direction"], "")
        self.assertEqual(row["classification"]["hint_id"], owner_a["id"])
        self.assertEqual(self.review(row, approve=True).status_code, 422)
        self.assertEqual(self.review(row, {"client_id": ""}, confirm_client=True).status_code, 422)
        saved = self.review(row, {"client_id": str(owner_b["id"])}, approve=True, confirm_client=True)
        self.assertEqual(saved.status_code, 200, saved.text)
        final = self.detail(doc)
        self.assertEqual(final["fields"]["client_id"], str(owner_b["id"]))
        self.assertEqual(final["fields"]["client_name"], B[0])
        self.assertEqual(final["fields"]["direction"], "purchase")
        self.assertEqual(final["status"], "approved")

    def test_rules_are_atomic_scoped_and_do_not_cross_clients(self):
        owner_a = self.register(A)
        owner_b = self.register(B)
        doc = self.upload("rule.xml", einvoice(self.next_number()))
        row = self.detail(doc)
        self.assertEqual(row["fields"]["client_id"], str(owner_a["id"]))
        footer_only = self.review(row, remember_rule=True, rule_keyword=SELLER[0])
        self.assertEqual(footer_only.status_code, 422)
        missing = self.review(row, remember_rule=True, rule_keyword="完全无关的词")
        self.assertEqual(missing.status_code, 422)
        self.assertEqual(self.detail(doc)["revision"], row["revision"])
        rolled = self.review(
            row,
            {"supplier": "临时供应商", "supplier_tax_id": "!!!!!!!!"},
            remember_rule=True,
            rule_keyword="云服务器",
        )
        self.assertEqual(rolled.status_code, 422)
        untouched = self.detail(doc)
        self.assertEqual(untouched["revision"], row["revision"])
        self.assertEqual(untouched["fields"]["supplier"], row["fields"]["supplier"])
        self.assertEqual(untouched["fields"]["supplier_tax_id"], row["fields"]["supplier_tax_id"])
        with service.db() as conn:
            self.assertEqual(conn.execute("SELECT COUNT(*) FROM client_rules").fetchone()[0], 0)
        accepted = self.review(
            row,
            {"category": "技术服务", "tags": "项目A,项目B,项目A"},
            approve=True,
            remember_rule=True,
            rule_keyword="云服务器",
        )
        self.assertEqual(accepted.status_code, 200, accepted.text)
        saved = self.detail(doc)
        self.assertEqual(saved["fields"]["category"], "技术服务")
        self.assertEqual(saved["fields"]["tags"].count("项目A"), 1)
        self.assertIn("项目B", saved["fields"]["tags"])
        inherited = self.detail(self.upload("next.xml", einvoice(self.next_number())))
        self.assertEqual(inherited["fields"]["client_id"], str(owner_a["id"]))
        self.assertEqual(inherited["fields"]["category"], "技术服务")
        self.assertIn("项目B", inherited["fields"]["tags"])
        other = self.detail(self.upload("other.xml", einvoice(self.next_number(), buyer=B)))
        self.assertEqual(other["fields"]["client_id"], str(owner_b["id"]))
        self.assertEqual(other["fields"]["category"], "云服务费")
        self.assertNotIn("项目B", other["fields"]["tags"])

    def test_sale_conflict_duplicates_and_catalog_requirement(self):
        owner_a = self.register(A)
        owner_b = self.register(B)
        sale = self.detail(self.upload("sale.xml", einvoice(self.next_number(), buyer=SELLER, seller=A)))
        self.assertEqual((sale["fields"]["client_id"], sale["fields"]["direction"]), (str(owner_a["id"]), "sale"))
        both = self.detail(self.upload("both.xml", einvoice(self.next_number(), buyer=B, seller=A)))
        self.assertIn(both["classification"]["status"], ("conflict", "ambiguous"))
        self.assertEqual(self.review(both, approve=True).status_code, 422)
        shared = self.next_number()
        left = self.detail(self.upload("left.xml", einvoice(shared)))
        right = self.detail(self.upload("right.xml", einvoice(shared, buyer=B)))
        self.assertEqual(self.review(left, {"category": "技术服务"}, approve=True).status_code, 200)
        self.assertEqual(self.review(right, {"category": "办公采购"}, approve=True).status_code, 200)
        loose = self.detail(self.upload("loose.xml", einvoice(shared, buyer=OTHER)))
        self.assertNotIn("同一供应商已有此编号的已复核单据", loose["issues"])
        preview = self.web.post(f"/api/docs/{loose['id']}/issues", json={
            "fields": {**loose["fields"], "client_id": str(owner_a["id"])},
        })
        self.assertEqual(preview.status_code, 200, preview.text)
        self.assertIn("同一供应商已有此编号的已复核单据", preview.json()["issues"])
        unknown = self.detail(self.upload("unknown.xml", einvoice(self.next_number(), buyer=OTHER, item="打印纸")))
        self.assertEqual(unknown["fields"]["client_id"], "")
        self.assertEqual(unknown["classification"]["status"], "unassigned")
        blocked = self.review(unknown, {"category": "办公采购"}, approve=True)
        self.assertEqual(blocked.status_code, 422)
        self.assertIn("公司", blocked.text)
        chosen = self.review(
            unknown, {"category": "办公采购", "client_id": str(owner_a["id"])}, approve=True, confirm_client=True,
        )
        self.assertEqual(chosen.status_code, 200, chosen.text)

    def test_historical_rows_omitted_keys_and_manual_hold(self):
        owner_a = self.register(A)
        legacy_fields = dict(service.EMPTY)
        legacy_fields.update(
            supplier="历史供应商", number="HIST-1001", date="2026-01-15", item="打印纸",
            category="办公采购", total="12.00", tax="1.00", currency="CNY", document_type="invoice",
        )
        with service.db() as conn:
            conn.execute(
                """INSERT INTO docs(digest,name,kind,content,created,status,fields,raw,revision,classification)
                   VALUES (?,?,?,?,?,?,?,?,?,?)""",
                ("hist-digest", "legacy.pdf", "application/pdf", b"%PDF-legacy", service.now(), "review",
                 json.dumps({k: legacy_fields[k] for k in legacy_fields if k in (
                     "supplier", "number", "date", "item", "category", "total", "tax")}, ensure_ascii=False),
                 "历史原文", 4, ""),
            )
            doc = conn.execute("SELECT id FROM docs WHERE digest=?", ("hist-digest",)).fetchone()["id"]
        opened = self.detail(doc)
        self.assertEqual(opened["fields"]["supplier"], "历史供应商")
        self.assertEqual(opened["fields"]["client_id"], "")
        self.assertEqual(opened["classification"]["reason"], "历史单据未自动归类，原有字段保持不变")
        self.assertEqual(self.review(opened, approve=True).status_code, 200)
        approved = self.detail(doc)
        self.assertEqual(approved["status"], "approved")
        self.assertEqual(approved["fields"]["supplier"], "历史供应商")
        self.assertEqual(approved["fields"]["client_id"], "")
        self.assertEqual(approved["classification"]["reason"], "历史单据未自动归类，原有字段保持不变")

        current = self.detail(self.upload("kept.xml", einvoice(self.next_number())))
        self.assertEqual(current["fields"]["client_id"], str(owner_a["id"]))
        draft = self.web.post(f"/api/docs/{current['id']}/review", json={
            "revision": current["revision"],
            "approve": False,
            "fields": {"item": "云服务器年度订阅", "tax": "6.00"},
        })
        self.assertEqual(draft.status_code, 200, draft.text)
        kept = self.detail(current["id"])
        self.assertEqual(kept["fields"]["client_id"], current["fields"]["client_id"])
        self.assertEqual(kept["fields"]["direction"], current["fields"]["direction"])
        self.assertEqual(kept["fields"]["tags"], current["fields"]["tags"])
        self.assertEqual(kept["fields"]["category"], current["fields"]["category"])
        renamed = self.review(kept, {"client_name": "伪造名称"})
        self.assertEqual(renamed.status_code, 200, renamed.text)
        self.assertEqual(self.detail(current["id"])["fields"]["client_name"], A[0])
        before = self.detail(current["id"])
        rejected = self.review(before, {"client_id": "abc", "direction": "sideways"})
        self.assertEqual(rejected.status_code, 422)
        after = self.detail(current["id"])
        self.assertEqual(after["revision"], before["revision"])
        self.assertEqual(after["fields"]["client_id"], before["fields"]["client_id"])
        self.assertEqual(after["fields"]["direction"], before["fields"]["direction"])

        held_fields = dict(current["fields"])
        held_fields.update(buyer=B[0], buyer_tax_id=B[1], client_id=str(owner_a["id"]), client_name=A[0])
        with service.db() as conn:
            conn.execute(
                """INSERT INTO docs(digest,name,kind,content,created,status,fields,raw,revision,classification)
                   VALUES (?,?,?,?,?,?,?,?,?,?)""",
                ("held-digest", "held.xml", "application/xml", b"<held/>", service.now(), "review",
                 json.dumps(held_fields, ensure_ascii=False), "held", 2,
                 json.dumps({"status": "manual", "reason": "kept", "candidates": []}, ensure_ascii=False)),
            )
            held = conn.execute("SELECT id FROM docs WHERE digest=?", ("held-digest",)).fetchone()["id"]
        held_row = self.detail(held)
        self.assertEqual(held_row["fields"]["client_id"], str(owner_a["id"]))
        self.assertEqual(held_row["classification"]["status"], "manual")

    def test_locked_reprocess_keeps_owner_and_unlocked_refreshes_supplier(self):
        owner = self.register(A)
        doc = self.upload("lock.xml", einvoice(self.next_number()))
        original = self.detail(doc)
        self.assertEqual(original["fields"]["client_id"], str(owner["id"]))

        def replacement(_data, _kind, _progress):
            fields = dict(service.EMPTY)
            fields.update(
                supplier="替换供应商", supplier_tax_id=SELLER[1], buyer=A[0], buyer_tax_id=A[1],
                number=original["fields"]["number"], date="2026-12-09", item="云服务器年度订阅",
                category="云服务费", total="106.00", tax="6.00", currency="CNY", document_type="invoice",
            )
            return "replaced raw", "PDF 文本", 1, fields

        with service.db() as conn:
            conn.execute(
                "UPDATE docs SET status='processing', classification_locked=1 WHERE id=?", (doc,),
            )
        with patch.object(service, "read_document", replacement):
            service.process(doc)
        locked = self.detail(doc)
        self.assertEqual(locked["fields"]["supplier"], original["fields"]["supplier"])
        self.assertEqual(locked["fields"]["client_id"], original["fields"]["client_id"])
        self.assertEqual(locked["raw"], "replaced raw")

        other = self.upload("open.xml", einvoice(self.next_number()))
        with service.db() as conn:
            conn.execute("UPDATE docs SET status='processing', classification_locked=0 WHERE id=?", (other,))
        with patch.object(service, "read_document", replacement):
            service.process(other)
        opened = self.detail(other)
        self.assertEqual(opened["fields"]["supplier"], "替换供应商")
        self.assertEqual(opened["fields"]["client_id"], str(owner["id"]))

    def test_directory_aliyun_and_camera_share_the_classifier(self):
        buyer = self.register(BUYER_LAYOUT)
        other = self.register(B)
        pdf = make_invoice("￥6.00")
        self.assertTrue(drop.publish(str(self.data), "folder.pdf", pdf))
        preview = self.web.get("/api/intake").json()
        self.assertEqual(len(preview["rows"]), 1)
        imported = self.web.post("/api/intake/import", json={"selected": [preview["rows"][0]["id"]]}).json()[0]
        self.assertEqual(imported["result"], "imported")
        folder_doc = self.detail(imported["doc"])
        self.assertEqual(folder_doc["fields"]["client_id"], str(buyer["id"]))
        self.assertEqual(folder_doc["fields"]["direction"], "purchase")
        self.assertEqual(folder_doc["fields"]["total"], "106.00")
        again = self.web.post("/api/intake/import", json={"selected": [preview["rows"][0]["id"]]}).json()[0]
        self.assertEqual(again["result"], "duplicate")
        self.assertEqual(len(self.web.get("/api/docs").json()), 1)

        with service.db() as conn:
            digest = conn.execute("SELECT digest FROM docs WHERE id=?", (imported["doc"],)).fetchone()["digest"]
            foreign = {
                "digest": "c" * 64,
                "number": folder_doc["fields"]["number"],
                "seller": folder_doc["fields"]["supplier"],
                "supplier_tax_id": folder_doc["fields"]["supplier_tax_id"],
                "buyer": B[0],
                "buyer_tax_id": B[1],
                "amount": folder_doc["fields"]["total"],
                "date": folder_doc["fields"]["date"],
                "tax": folder_doc["fields"]["tax"],
                "currency": "CNY",
                "periods": {},
            }
            incoming = service._scan_assignment(conn, foreign)
            self.assertEqual(incoming["client_id"], str(other["id"]))
            matched, _saved = service.directory_match(conn, foreign, incoming)
            self.assertIsNone(matched)
            same_owner = dict(foreign, buyer=BUYER_LAYOUT[0], buyer_tax_id=BUYER_LAYOUT[1])
            same_incoming = service._scan_assignment(conn, same_owner)
            matched, _saved = service.directory_match(conn, same_owner, same_incoming)
            self.assertEqual(matched, imported["doc"])
            digest_row = dict(foreign, digest=digest)
            matched, _saved = service.directory_match(conn, digest_row, incoming)
            self.assertEqual(matched, imported["doc"])

        observed = {
            "number": self.next_number(),
            "date": "2026-12-09",
            "buyer": A[0],
            "seller": SELLER[0],
            "amount": "106.00",
            "tax": "6.00",
            "status": "已开票",
            "item": "云服务器",
            "ref": "cloud-list",
        }
        cloud_owner = self.register(A)
        from aliyun_portal import record_id
        stored = service.store_aliyun_record(record_id(observed), observed, "image/png", tiny_image("PNG"))
        cloud = self.detail(stored["doc"])
        self.assertEqual(cloud["fields"]["client_id"], str(cloud_owner["id"]))
        self.assertEqual(cloud["fields"]["category"], "云服务费")
        self.assertIn("阿里云", cloud["fields"]["tags"])
        self.assertEqual(cloud["fields"]["total"], "106.00")
        self.assertTrue(cloud["classification"]["status"])

        def camera(_data, _kind, _progress):
            fields = dict(service.EMPTY)
            fields.update(
                supplier=SELLER[0], supplier_tax_id=SELLER[1], buyer=A[0], buyer_tax_id=A[1],
                number=self.next_number(), date="2026-12-09", item="云服务器", total="106.00",
                tax="6.00", currency="CNY", document_type="invoice",
            )
            return "camera raw", "PaddleOCR", 1, fields

        with patch.object(service, "read_document", camera):
            photo = self.upload("camera.jpg", tiny_image("JPEG"))
        shot = self.detail(photo)
        self.assertIn("PaddleOCR", shot["source"])
        self.assertEqual(shot["fields"]["client_id"], str(cloud_owner["id"]))
        self.assertEqual(shot["fields"]["category"], "云服务费")

    def test_phone_hint_conflict_filters_and_one_amount_export(self):
        owner_a = self.register(A)
        owner_b = self.register(B)
        first = self.detail(self.upload("book.xml", einvoice(self.next_number())))
        saved = self.review(
            first,
            {"category": "技术服务", "tags": "项目A,项目B,项目A"},
            approve=True,
            remember_rule=True,
            rule_keyword="云服务器",
        )
        self.assertEqual(saved.status_code, 200, saved.text)
        approved = self.detail(first["id"])
        with service.db() as conn:
            conn.execute(
                "INSERT INTO invoice_periods(doc,month,cents) VALUES (?,?,?)",
                (approved["id"], "2026-12", 3175),
            )
        pending = self.detail(self.upload("pending.xml", einvoice(self.next_number())))
        self.assertEqual(pending["fields"]["category"], "技术服务")
        self.assertIn("项目A", pending["fields"]["tags"])
        other = self.detail(self.upload("side.xml", einvoice(self.next_number(), buyer=B, item="打印纸")))
        self.review(other, {"category": "办公采购", "total": "40.00", "tax": "2.00"}, approve=True).raise_for_status()

        kind = approved["fields"]["invoice_kind"]
        params = {
            "client_id": str(owner_a["id"]),
            "direction": "purchase",
            "tag": "项目A",
            "category": "技术服务",
            "invoice_kind": kind,
        }
        matched_docs = self.web.get("/api/docs", params=params)
        self.assertEqual(matched_docs.status_code, 200, matched_docs.text)
        self.assertEqual(len(matched_docs.json()), 2)
        self.assertEqual(self.web.get("/api/export").status_code, 200)
        wrong = self.web.get("/api/export.csv", params={**params, "client_id": str(owner_b["id"])})
        self.assertEqual(wrong.status_code, 200, wrong.text)
        self.assertEqual(list(csv.reader(io.StringIO(wrong.content.decode("utf-8-sig")))), [service.EXPORT_HEADERS])
        self.assertEqual(self.web.get("/api/docs", params={"direction": "sideways"}).status_code, 422)
        self.assertEqual(self.web.get("/api/export.csv", params={"tag": "项目A,项目B"}).status_code, 422)
        self.assertEqual(self.web.get("/api/docs", params={"client_id": "nope"}).status_code, 422)

        book = load_workbook(io.BytesIO(self.web.get("/api/export", params=params).content))
        sheet = book["已复核账单"]
        self.assertEqual([cell.value for cell in sheet[1]], service.EXPORT_HEADERS)
        self.assertEqual(sheet.max_row, 2)
        self.assertEqual(sheet["F2"].value, 106)
        self.assertEqual(sheet["K2"].value, A[0])
        self.assertEqual(sheet["L2"].value, "采购")
        self.assertIn("项目A", sheet["N2"].value)
        self.assertIn("项目B", sheet["N2"].value)
        self.assertEqual(sheet["N2"].value.count("项目A"), 1)
        self.assertEqual(sheet.column_dimensions["F"].width, 18)
        self.assertEqual(sheet.column_dimensions["N"].width, 28)
        self.assertEqual(book["消费账期"]["D2"].value, 31.75)
        self.assertEqual(book["消费账期"].max_row, 2)
        self.assertEqual(book["分币种合计"]["B2"].value, 106)
        unfiltered = load_workbook(io.BytesIO(self.web.get("/api/export").content))
        self.assertEqual(unfiltered["已复核账单"].max_row, 3)
        self.assertEqual(unfiltered["分币种合计"]["B2"].value, 146)

        table = list(csv.reader(io.StringIO(self.web.get("/api/export.csv", params=params).content.decode("utf-8-sig"))))
        self.assertEqual(len(table), 2)
        self.assertEqual(table[1][0], approved["fields"]["number"])
        self.assertEqual(table[1][5], "106.00")
        self.assertEqual(table[1][10], A[0])
        self.assertEqual(table[1][11], "采购")
        self.assertIn("项目A", table[1][13])
        self.assertIn("项目B", table[1][13])

        self.enterContext(patch.object(service, "invitations", Invitations()))
        self.enterContext(patch.object(service.app.state, "fingerprint", "b" * 64, create=True))
        self.enterContext(patch.object(service.app.state, "device_url", "https://127.0.0.1:8877", create=True))
        device = TestClient(service.device_app)
        self.addCleanup(device.close)
        invitation = self.web.post("/api/devices/invite").json()
        token = device.post("/api/pair", json={"code": invitation["code"], "name": "Camera"}).json()["token"]
        device.headers["Authorization"] = "Bearer " + token
        phone_fields = dict(approved["fields"])
        phone_fields.update(client_id=str(owner_b["id"]), number=self.next_number(), buyer=B[0], buyer_tax_id=B[1])
        received = device.post("/api/mobile/import", files={"file": ("camera.jpg", tiny_image("JPEG"), "image/jpeg")}, data={
            "fields": json.dumps(phone_fields),
            "raw": "购买方纳税人识别号：" + B[1],
            "client_hint": str(owner_a["id"]),
        })
        self.assertEqual(received.status_code, 200, received.text)
        phone = received.json()
        self.assertEqual(phone["revision"], 0)
        self.assertEqual(phone["classification"]["status"], "conflict")
        self.assertEqual(phone["fields"]["client_id"], "")
        self.assertEqual(phone["origin"], "手机采集")


if __name__ == "__main__":
    unittest.main()
