import json
import os
import secrets
import sqlite3
import threading
import unittest
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from fastapi.testclient import TestClient

import app as service
import odoo_vendor_bills as odoo
from test_workspace_login import ADMIN_EMAIL, initialize_admin


ENV = {
    "BILLDESK_ODOO_URL": "https://odoo.example.test",
    "BILLDESK_ODOO_DB": "billdesk_test",
    "BILLDESK_ODOO_LOGIN": "billdesk-bot",
    "BILLDESK_ODOO_API_KEY": "super-secret-api-key",
    "BILLDESK_ODOO_COMPANY": "青屿科技有限公司",
    "BILLDESK_ODOO_EXPENSE_ACCOUNT": "6401",
}

BILL = {
    "supplier": "沪东文具商行",
    "number": "24317000000987654321",
    "total": "106.00",
    "tax": "6.00",
    "item": "技术服务费",
    "category": "技术服务",
    "date": "2026-03-18",
}


def blank_odoo_env():
    saved = {}
    for key in list(os.environ):
        if key.startswith("BILLDESK_ODOO_"):
            saved[key] = os.environ.pop(key)
    return saved


def restore_env(saved):
    for key in list(os.environ):
        if key.startswith("BILLDESK_ODOO_"):
            os.environ.pop(key, None)
    os.environ.update(saved)


def _leaf(record, field, op, value):
    current = record.get(field, False)
    if op == "=":
        if value is False:
            return current in (False, None)
        return current == value
    if op == ">":
        return (current or 0) > value
    if op == "in":
        if isinstance(current, (list, tuple)):
            return any(item in value for item in current)
        return current in value
    raise AssertionError(f"unexpected domain operator {op}")


def _compile(domain):
    stack = []
    for token in reversed(domain):
        if token == "!":
            stack.append(("!", stack.pop()))
        elif token in ("|", "&"):
            left = stack.pop()
            right = stack.pop()
            stack.append((token, left, right))
        else:
            stack.append(("leaf", token))
    if not stack:
        return ("true",)
    expr = stack.pop()
    while stack:
        expr = ("&", stack.pop(), expr)
    return expr


def _matches(expr, record):
    kind = expr[0]
    if kind == "true":
        return True
    if kind == "leaf":
        field, op, value = expr[1]
        return _leaf(record, field, op, value)
    if kind == "!":
        return not _matches(expr[1], record)
    if kind == "|":
        return _matches(expr[1], record) or _matches(expr[2], record)
    if kind == "&":
        return _matches(expr[1], record) and _matches(expr[2], record)
    raise AssertionError(kind)


def _money(value):
    amount = Decimal(str(value)).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
    return float(amount)


def purchase_tax(tax_id, name, amount=6, **overrides):
    """One purchase tax row. Extra keys override the standard excluded percent shape."""
    row = {
        "id": tax_id,
        "name": name,
        "amount": amount,
        "amount_type": "percent",
        "price_include": False,
        "include_base_amount": False,
        "children_tax_ids": [],
        "type_tax_use": "purchase",
        "company_id": 1,
        "active": True,
    }
    row.update(overrides)
    return row


def standard_repartition(tax_id):
    """Invoice repartition Odoo 18 accepts for one 100% base line and one 100% tax line."""
    return [
        {
            "id": tax_id * 10 + 1,
            "tax_id": tax_id,
            "repartition_type": "base",
            "factor_percent": 100,
            "document_type": "invoice",
        },
        {
            "id": tax_id * 10 + 2,
            "tax_id": tax_id,
            "repartition_type": "tax",
            "factor_percent": 100,
            "document_type": "invoice",
        },
    ]


class World:
    """In-memory Odoo 18 records. No socket is opened.

    Tax totals are applied locally. Odoo 18 cannot return ``account.tax.compute_all``
    over XML-RPC, and the connector does not call it.
    """

    def __init__(self):
        self.calls = []
        self.lock = threading.Lock()
        self.next_move_id = 50
        self.currencies = [{"id": 7, "name": "CNY", "active": True, "rounding": 0.01}]
        self.companies = [{
            "id": 1, "name": "青屿科技有限公司", "currency_id": 7, "active": True,
        }]
        self.partners = [{
            "id": 3, "name": "沪东文具商行", "supplier_rank": 1, "company_id": False,
            "property_account_position_id": False, "active": True,
        }]
        self.taxes = [purchase_tax(11, "进项税 6%")]
        self.repartitions = {}
        self.accounts = [{
            "id": 21, "code": "6401", "account_type": "expense", "deprecated": False,
            "company_ids": [1], "company_id": 1,
        }]
        self.journals = [{
            "id": 5, "name": "Vendor Bills", "code": "BILL", "type": "purchase",
            "company_id": 1, "active": True, "currency_id": False,
        }]
        self.moves = {}
        self.lines = {}
        self.fields = {
            "account.tax": {
                "id", "name", "amount", "amount_type", "price_include", "price_include_override",
                "include_base_amount", "children_tax_ids", "type_tax_use", "company_id", "active",
                "invoice_repartition_line_ids",
            },
            "account.account": {"company_ids", "company_id", "deprecated", "code", "account_type"},
        }
        self.names = {
            "currency_id": {7: "CNY"},
            "company_id": {1: "青屿科技有限公司"},
            "partner_id": {3: "沪东文具商行"},
            "journal_id": {5: "Vendor Bills"},
            "account_id": {21: "6401 主营业务成本"},
        }
        self.auth_error = None
        self.create_error = None
        self.persist_before_error = False
        self.corrupt_total = False
        self.block_create = False
        self.entered = threading.Event()
        self.release = threading.Event()

    def note(self, model, method, *extra):
        with self.lock:
            self.calls.append((model, method, *extra))

    def methods(self):
        with self.lock:
            return [(call[0], call[1]) for call in self.calls]

    def creates(self):
        with self.lock:
            return [call for call in self.calls if call[0] == "account.move" and call[1] == "create"]

    def repartition_rows(self):
        rows = []
        for tax in self.taxes:
            tax_id = tax["id"]
            custom = self.repartitions.get(tax_id)
            rows.extend(standard_repartition(tax_id) if custom is None else custom)
        return rows

    def search(self, model, domain, fields, limit):
        rows = {
            "res.currency": self.currencies,
            "res.company": self.companies,
            "res.partner": self.partners,
            "account.tax": self.taxes,
            "account.tax.repartition.line": self.repartition_rows(),
            "account.account": self.accounts,
            "account.journal": self.journals,
            "account.move": list(self.moves.values()),
        }[model]
        matched = [row for row in rows if _matches(_compile(domain), row)]
        return [self.project(row, fields) for row in matched[:limit]]

    def project(self, row, fields):
        projected = {}
        for field in fields:
            value = row.get(field, False)
            if field in self.names and isinstance(value, int) and not isinstance(value, bool):
                projected[field] = [value, self.names[field].get(value, "")]
            else:
                projected[field] = value
        return projected

    def excluded_totals(self, tax_id, price_unit):
        """Half-up totals for one excluded percent. Unsupported shapes do not invent a match."""
        tax = next(item for item in self.taxes if item["id"] == tax_id)
        price = Decimal(str(price_unit))
        unsupported = (
            tax.get("amount_type") != "percent"
            or tax.get("price_include")
            or tax.get("include_base_amount")
            or tax.get("children_tax_ids")
        )
        if unsupported:
            return 0.0, 0.0
        rate = Decimal(str(tax["amount"])) / Decimal(100)
        tax_amount = (price * rate).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        included = (price + tax_amount).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        return _money(included), _money(tax_amount)

    def store(self, values):
        move_id = self.next_move_id
        self.next_move_id += 1
        line_cmd = values["invoice_line_ids"][0][2]
        tax_ids = list(line_cmd["tax_ids"][0][2])
        price = line_cmd["price_unit"]
        if self.corrupt_total:
            amount_total, amount_tax = 1.0, 0.0
        elif not tax_ids:
            amount_total, amount_tax = _money(price), 0.0
        else:
            amount_total, amount_tax = self.excluded_totals(tax_ids[0], price)
        line_id = move_id * 10
        partner_id = values["partner_id"]
        self.moves[move_id] = {
            "id": move_id,
            "state": "draft",
            "name": "/",
            "ref": values["ref"],
            "invoice_date": values["invoice_date"],
            "date": values["date"],
            "invoice_origin": values["invoice_origin"],
            "amount_total": amount_total,
            "amount_tax": amount_tax,
            "partner_id": partner_id,
            "currency_id": values["currency_id"],
            "company_id": values["company_id"],
            "move_type": values["move_type"],
            "journal_id": values["journal_id"],
            "invoice_line_ids": [line_id],
        }
        self.lines[line_id] = {
            "id": line_id,
            "name": line_cmd["name"],
            "quantity": line_cmd["quantity"],
            "price_unit": price,
            "account_id": line_cmd["account_id"],
            "tax_ids": tax_ids,
            "display_type": line_cmd["display_type"],
            "move_id": move_id,
        }
        self.names["partner_id"][partner_id] = next(
            row["name"] for row in self.partners if row["id"] == partner_id
        )
        return move_id

    def public_move(self, move):
        projected = self.project(move, [
            "id", "state", "name", "ref", "invoice_date", "date", "invoice_origin",
            "amount_total", "amount_tax", "partner_id", "currency_id", "company_id",
            "move_type", "journal_id", "invoice_line_ids",
        ])
        projected["id"] = move["id"]
        projected["invoice_line_ids"] = list(move["invoice_line_ids"])
        return projected


class FakeClient:
    def __init__(self, world: World):
        self.world = world

    def authenticate(self):
        self.world.note("common", "authenticate")
        if self.world.auth_error:
            raise self.world.auth_error
        return 2

    def reset_budget(self):
        return None

    def search_read(self, model, domain, fields, limit, context):
        self.world.note(model, "search_read", domain, context)
        return self.world.search(model, domain, fields, limit)

    def fields_present(self, model, names):
        self.world.note(model, "fields_get")
        return {name for name in names if name in self.world.fields.get(model, set())}

    def create_move(self, values, context):
        self.world.note("account.move", "create", values, context)
        if self.world.block_create:
            self.world.entered.set()
            if not self.world.release.wait(8):
                raise odoo.OdooRpcError("连接 Odoo 超时或中断。", uncertain=True)
        if self.world.create_error:
            if self.world.persist_before_error:
                self.world.store(values)
            raise self.world.create_error
        return self.world.store(values)

    def read_moves(self, ids, context):
        self.world.note("account.move", "read", list(ids))
        return [self.world.public_move(self.world.moves[item]) for item in ids if item in self.world.moves]

    def read_lines(self, ids, context):
        self.world.note("account.move.line", "read", list(ids))
        return [self.world.lines[item] for item in ids if item in self.world.lines]


def make_db(directory: Path) -> Path:
    database = directory / "ledger.sqlite3"
    conn = sqlite3.connect(database)
    conn.execute("""CREATE TABLE docs (
        id INTEGER PRIMARY KEY, digest TEXT UNIQUE, name TEXT, kind TEXT, content BLOB,
        created TEXT, status TEXT, fields TEXT, raw TEXT DEFAULT '', source TEXT DEFAULT '',
        pages INTEGER DEFAULT 0, revision INTEGER DEFAULT 0, detail TEXT DEFAULT '',
        approved TEXT DEFAULT '', approved_by TEXT DEFAULT '', origin TEXT NOT NULL DEFAULT '网页导入')""")
    conn.execute("CREATE TABLE history(doc INTEGER, stamp TEXT, action TEXT, fields TEXT)")
    conn.execute("""CREATE TABLE history_actors(
        history_rowid INTEGER PRIMARY KEY,
        actor_email TEXT NOT NULL DEFAULT '',
        actor_device TEXT NOT NULL DEFAULT '')""")
    conn.commit()
    conn.close()
    return database


def insert_doc(database: Path, *, status="approved", fields=None, revision=4) -> int:
    payload = dict(BILL)
    if fields:
        payload.update(fields)
    conn = sqlite3.connect(database)
    cur = conn.execute(
        """INSERT INTO docs(digest, name, kind, created, status, fields, revision, approved, origin)
           VALUES (?,?,?,?,?,?,?,?,?)""",
        (
            secrets.token_hex(16), "bill.pdf", "application/pdf", "2026-03-18T08:00:00+08:00",
            status, json.dumps(payload, ensure_ascii=False), revision,
            "2026-03-18T09:00:00+08:00" if status == "approved" else "", "网页导入",
        ),
    )
    conn.commit()
    doc_id = cur.lastrowid
    conn.close()
    return doc_id


def history_for(database: Path, doc_id: int):
    conn = sqlite3.connect(database)
    conn.row_factory = sqlite3.Row
    rows = conn.execute(
        """SELECT h.action, h.fields, a.actor_email
           FROM history h LEFT JOIN history_actors a ON a.history_rowid = h.rowid
           WHERE h.doc=? ORDER BY h.rowid""",
        (doc_id,),
    ).fetchall()
    conn.close()
    return rows


def revision_of(database: Path, doc_id: int) -> int:
    conn = sqlite3.connect(database)
    value = conn.execute("SELECT revision FROM docs WHERE id=?", (doc_id,)).fetchone()[0]
    conn.close()
    return value


def audit_for(database: Path, doc_id: int):
    conn = sqlite3.connect(database)
    conn.row_factory = sqlite3.Row
    row = conn.execute(
        "SELECT state, remote_id, send_intent, detail FROM odoo_vendor_bill_audits WHERE doc_id=?",
        (doc_id,),
    ).fetchone()
    conn.close()
    return row


class ConfigAndTransportTest(unittest.TestCase):
    def test_address_rules_and_target_key(self):
        self.assertEqual(odoo.canonical_base("https://odoo.example.test:443/books/"), "https://odoo.example.test/books")
        self.assertEqual(odoo.canonical_base("http://127.0.0.1:8069"), "http://127.0.0.1:8069")
        self.assertEqual(odoo.canonical_base("http://localhost/odoo"), "http://localhost/odoo")
        self.assertEqual(odoo.canonical_base("http://[::1]:8069"), "http://[::1]:8069")
        for raw in (
            "http://odoo.example.test",
            "https://user:secret@odoo.example.test",
            "https://odoo.example.test/odoo?db=prod",
            "https://odoo.example.test/xmlrpc/2/object",
            "https://odoo.example.test/odoo#frag",
        ):
            with self.assertRaises(odoo.ConfigError):
                odoo.canonical_base(raw)
        first = odoo.load_config(ENV)
        renamed = odoo.load_config({**ENV, "BILLDESK_ODOO_COMPANY": "另一家公司"})
        other_db = odoo.load_config({**ENV, "BILLDESK_ODOO_DB": "other"})
        other_url = odoo.load_config({**ENV, "BILLDESK_ODOO_URL": "https://other.example.test"})
        self.assertNotEqual(first.target_key, renamed.target_key)
        self.assertNotEqual(first.target_key, other_db.target_key)
        self.assertNotEqual(first.target_key, other_url.target_key)
        self.assertEqual(first.target_key, odoo.load_config({**ENV, "BILLDESK_ODOO_EXPENSE_ACCOUNT": "6601"}).target_key)
        for raw in ("2", "31", "abc"):
            with self.assertRaises(odoo.ConfigError):
                odoo.load_config({**ENV, "BILLDESK_ODOO_TIMEOUT_SECONDS": raw})

    def test_transports_keep_a_bounded_timeout_without_connecting(self):
        plain = odoo._TimeoutTransport(7)
        secure = odoo._TimeoutHTTPSTransport(8)
        self.assertEqual(plain.make_connection("127.0.0.1:9").timeout, 7)
        self.assertEqual(secure.make_connection("127.0.0.1:9").timeout, 8)

    def test_whitelist_rejects_post_write_unlink_and_partner_create(self):
        client = odoo.XmlRpcOdooClient(odoo.load_config(ENV))
        for model, method in (
            ("account.move", "action_post"),
            ("account.move", "write"),
            ("account.move", "unlink"),
            ("res.partner", "create"),
            ("account.account", "create"),
        ):
            with self.assertRaises(odoo.OdooRpcError):
                client._execute(model, method, [[1]])
        self.assertEqual(client._calls, 0)


class DraftServiceTest(unittest.TestCase):
    def setUp(self):
        self.saved_env = blank_odoo_env()
        self.tmp = TemporaryDirectory()
        self.database = make_db(Path(self.tmp.name))
        self.world = World()
        self.connected = patch.object(odoo, "connect_odoo", side_effect=self._connect)
        self.connected.start()

    def tearDown(self):
        self.world.release.set()
        self.connected.stop()
        self.tmp.cleanup()
        restore_env(self.saved_env)

    def _connect(self, config):
        self.world.note("common", "connect")
        return FakeClient(self.world)

    def send(self, doc_ids, environ=None, actor="owner@ledger.example.test"):
        return odoo.submit_vendor_bills(
            self.database, doc_ids, actor, environ=ENV if environ is None else environ,
        )

    def test_classified_bill_only_goes_to_its_own_purchase_ledger(self):
        for direction, name in (("sale", ENV["BILLDESK_ODOO_COMPANY"]),
                                ("", ENV["BILLDESK_ODOO_COMPANY"]), ("purchase", "客户乙")):
            with self.subTest(direction=direction, name=name):
                doc = insert_doc(self.database, fields={"client_id": "1", "client_name": name,
                                                        "direction": direction})
                self.assertEqual(self.send([doc])[0]["state"], "failed")
        self.assertFalse(self.world.calls)
        owned = insert_doc(self.database, fields={"client_id": "1", "client_name": ENV["BILLDESK_ODOO_COMPANY"],
                                                  "direction": "purchase"})
        self.assertEqual(self.send([owned])[0]["state"], "created")

    def test_exclusive_106_creates_one_draft_and_a_second_submit_does_not(self):
        doc_id = insert_doc(self.database)
        first = self.send([doc_id])[0]
        self.assertTrue(first["ok"])
        self.assertEqual(first["state"], "created")
        self.assertEqual(first["remote_id"], 50)
        self.assertFalse(first["retry"])
        self.assertIn("已创建 Odoo 供应商账单草稿 #50", first["detail"])
        created = self.world.creates()
        self.assertEqual(len(created), 1)
        values, context = created[0][2], created[0][3]
        self.assertNotIn("state", values)
        self.assertEqual(values["move_type"], "in_invoice")
        self.assertEqual(values["auto_post"], "no")
        self.assertEqual(values["partner_id"], 3)
        self.assertEqual(values["company_id"], 1)
        self.assertEqual(values["currency_id"], 7)
        self.assertEqual(values["journal_id"], 5)
        self.assertEqual(values["ref"], BILL["number"])
        self.assertEqual(values["invoice_date"], "2026-03-18")
        self.assertEqual(values["date"], "2026-03-18")
        self.assertTrue(values["invoice_origin"].startswith("billdesk:"))
        line = values["invoice_line_ids"][0][2]
        self.assertEqual(line["name"], "技术服务费")
        self.assertEqual(line["account_id"], 21)
        self.assertEqual(line["tax_ids"], [(6, 0, [11])])
        self.assertEqual(line["display_type"], "product")
        self.assertEqual(line["quantity"], 1)
        self.assertEqual(Decimal(str(line["price_unit"])).quantize(Decimal("0.01")), Decimal("100.00"))
        self.assertEqual(context["allowed_company_ids"], [1])
        self.assertEqual(self.world.moves[50]["amount_tax"], 6.0)
        self.assertEqual(self.world.moves[50]["amount_total"], 106.0)
        self.assertNotIn("compute_all", {call[1] for call in self.world.calls})
        self.assertIn(("account.tax", "search_read"), self.world.methods())
        self.assertIn(("account.tax.repartition.line", "search_read"), self.world.methods())
        self.assertNotIn(("account.move", "action_post"), self.world.methods())
        self.assertNotIn(("account.move", "write"), self.world.methods())
        self.assertNotIn(("res.partner", "create"), self.world.methods())
        second = self.send([doc_id])[0]
        self.assertEqual(second["state"], "created")
        self.assertEqual(second["remote_id"], 50)
        self.assertEqual(second["detail"], first["detail"])
        self.assertEqual(len(self.world.creates()), 1)
        self.assertEqual(revision_of(self.database, doc_id), 4)
        rows = history_for(self.database, doc_id)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["action"], "发送到 Odoo")
        self.assertEqual(json.loads(rows[0]["fields"])["detail"], first["detail"])
        self.assertEqual(rows[0]["actor_email"], "owner@ledger.example.test")
        before = len(self.world.calls)
        status = odoo.vendor_bill_status(self.database, [doc_id], environ=ENV)[0]
        self.assertEqual(status["remote_id"], 50)
        self.assertEqual(len(self.world.calls), before)

    def test_unsupported_taxes_are_rejected_and_named_tax_must_match(self):
        self.world.taxes[0]["price_include"] = True
        included = insert_doc(self.database)
        rejected = self.send([included])[0]
        self.assertEqual(rejected["state"], "failed")
        self.assertTrue(rejected["retry"])
        self.assertIn("没有唯一的采购税", rejected["detail"])
        self.assertEqual(self.world.creates(), [])
        self.assertEqual(audit_for(self.database, included)["send_intent"], 0)
        self.assertNotIn("compute_all", {call[1] for call in self.world.calls})

        named_included = self.send(
            [included], environ={**ENV, "BILLDESK_ODOO_PURCHASE_TAX": "进项税 6%"},
        )[0]
        self.assertIn("不是价外的单一百分比税率", named_included["detail"])
        self.assertEqual(self.world.creates(), [])
        self.assertEqual(audit_for(self.database, included)["send_intent"], 0)

        self.world.taxes[0]["price_include"] = False
        self.world.taxes[0]["children_tax_ids"] = [99]
        grouped = self.send(
            [included], environ={**ENV, "BILLDESK_ODOO_PURCHASE_TAX": "进项税 6%"},
        )[0]
        self.assertIn("不是价外的单一百分比税率", grouped["detail"])
        self.world.taxes[0]["children_tax_ids"] = []
        self.world.taxes[0]["include_base_amount"] = True
        compound = self.send(
            [included], environ={**ENV, "BILLDESK_ODOO_PURCHASE_TAX": "进项税 6%"},
        )[0]
        self.assertIn("不是价外的单一百分比税率", compound["detail"])
        self.world.taxes[0]["include_base_amount"] = False
        self.world.repartitions[11] = [
            {"id": 111, "tax_id": 11, "repartition_type": "base", "factor_percent": 100, "document_type": "invoice"},
            {"id": 112, "tax_id": 11, "repartition_type": "tax", "factor_percent": 50, "document_type": "invoice"},
            {"id": 113, "tax_id": 11, "repartition_type": "tax", "factor_percent": 50, "document_type": "invoice"},
        ]
        split = self.send(
            [included], environ={**ENV, "BILLDESK_ODOO_PURCHASE_TAX": "进项税 6%"},
        )[0]
        self.assertIn("复合或拆分税目", split["detail"])
        self.assertEqual(self.world.creates(), [])
        self.assertEqual(audit_for(self.database, included)["send_intent"], 0)
        self.assertNotIn(("account.move", "write"), self.world.methods())
        self.assertNotIn(("account.move", "action_post"), self.world.methods())

        self.world.repartitions.pop(11, None)
        self.world.taxes.append(purchase_tax(12, "Purchase 6% copy"))
        other = insert_doc(self.database, fields={"number": "24317000000987654322"})
        ambiguous = self.send([other])[0]
        self.assertEqual(ambiguous["state"], "failed")
        self.assertTrue(ambiguous["retry"])
        self.assertIn("没有唯一的采购税", ambiguous["detail"])
        self.assertEqual(self.world.creates(), [])
        self.assertEqual(audit_for(self.database, other)["send_intent"], 0)

        named = self.send([other], environ={**ENV, "BILLDESK_ODOO_PURCHASE_TAX": "进项税 6%"})[0]
        self.assertEqual(named["state"], "created")
        self.assertEqual(named["remote_id"], 50)
        named_line = self.world.creates()[0][2]["invoice_line_ids"][0][2]
        self.assertEqual(named_line["tax_ids"], [(6, 0, [11])])
        self.assertEqual(Decimal(str(named_line["price_unit"])).quantize(Decimal("0.01")), Decimal("100.00"))
        self.assertEqual(len(self.world.creates()), 1)

        mismatch = insert_doc(self.database, fields={"number": "24317000000987654323"})
        failed = self.send([mismatch], environ={**ENV, "BILLDESK_ODOO_PURCHASE_TAX": "Missing tax"})[0]
        self.assertIn("没有找到唯一的采购税", failed["detail"])
        self.assertEqual(len(self.world.creates()), 1)
        self.world.taxes.append(purchase_tax(13, "进项税 13%", 13))
        wrong = self.send([mismatch], environ={**ENV, "BILLDESK_ODOO_PURCHASE_TAX": "进项税 13%"})[0]
        self.assertIn("算不出税额", wrong["detail"])
        self.assertEqual(len(self.world.creates()), 1)
        self.assertEqual(audit_for(self.database, mismatch)["send_intent"], 0)

    def test_cents_zero_tax_and_too_many_taxes(self):
        cents_doc = insert_doc(self.database, fields={"total": "106.11", "tax": "6.01", "number": "CENTS-1"})
        created = self.send([cents_doc])[0]
        self.assertEqual(created["state"], "created")
        price = self.world.creates()[-1][2]["invoice_line_ids"][0][2]["price_unit"]
        self.assertEqual(Decimal(str(price)).quantize(Decimal("0.01")), Decimal("100.10"))
        self.assertEqual(self.world.moves[created["remote_id"]]["amount_tax"], 6.01)
        self.assertEqual(self.world.moves[created["remote_id"]]["amount_total"], 106.11)

        blank = insert_doc(self.database, fields={"tax": "", "number": "BLANK-1"})
        before_blank = len(self.world.calls)
        blank_result = self.send([blank])[0]
        self.assertEqual(blank_result["state"], "failed")
        self.assertTrue(blank_result["retry"])
        self.assertIn("税额未填写", blank_result["detail"])
        self.assertIn("0.00", blank_result["detail"])
        self.assertEqual(len(self.world.calls), before_blank)
        self.assertEqual(len(self.world.creates()), 1)
        self.assertEqual(audit_for(self.database, blank)["send_intent"], 0)

        zero = insert_doc(self.database, fields={"tax": "0.00", "number": "ZERO-1"})
        before_zero = len(self.world.calls)
        zero_result = self.send([zero])[0]
        self.assertEqual(zero_result["state"], "created")
        zero_line = self.world.creates()[-1][2]["invoice_line_ids"][0][2]
        self.assertEqual(zero_line["tax_ids"], [(6, 0, [])])
        self.assertEqual(Decimal(str(zero_line["price_unit"])).quantize(Decimal("0.01")), Decimal("106.00"))
        self.assertFalse(any(call[0] == "account.tax" for call in self.world.calls[before_zero:]))
        self.assertEqual(self.world.moves[zero_result["remote_id"]]["amount_tax"], 0.0)
        self.assertEqual(self.world.moves[zero_result["remote_id"]]["amount_total"], 106.0)

        self.world.taxes = [
            purchase_tax(30 + index, f"Tax {index}", 1 + index)
            for index in range(9)
        ]
        crowded = insert_doc(self.database, fields={"number": "MANY-1"})
        crowded_result = self.send([crowded])[0]
        self.assertEqual(crowded_result["state"], "failed")
        self.assertIn("采购税超过 8 个", crowded_result["detail"])
        self.assertEqual(audit_for(self.database, crowded)["send_intent"], 0)
        self.world.fields["account.tax"] = set()
        missing_flag = insert_doc(self.database, fields={"number": "FLAG-1"})
        missing_shape = self.send([missing_flag])[0]
        self.assertEqual(missing_shape["state"], "failed")
        self.assertIn("无法确认采购税是否为价外单税率", missing_shape["detail"])
        self.assertEqual(len(self.world.creates()), 2)
        self.assertEqual(audit_for(self.database, missing_flag)["send_intent"], 0)
        self.assertNotIn("compute_all", {call[1] for call in self.world.calls})

    def test_vendor_company_journal_and_account_failures_do_not_create(self):
        doc_id = insert_doc(self.database)
        self.world.partners.append({
            "id": 4, "name": "沪东文具商行", "supplier_rank": 1, "company_id": False,
            "property_account_position_id": False, "active": True,
        })
        many = self.send([doc_id])[0]
        self.assertIn("找到多个同名供应商", many["detail"])
        self.world.partners = [{
            "id": 8, "name": "沪东文具商行", "supplier_rank": 0, "company_id": False,
            "property_account_position_id": False, "active": True,
        }]
        contact = self.send([doc_id])[0]
        self.assertIn("不是供应商", contact["detail"])
        self.world.partners = []
        missing = self.send([doc_id])[0]
        self.assertIn("没有找到同名供应商", missing["detail"])
        self.world.partners = [{
            "id": 3, "name": "沪东文具商行", "supplier_rank": 1, "company_id": False,
            "property_account_position_id": [9, "国内"], "active": True,
        }]
        fiscal = self.send([doc_id])[0]
        self.assertIn("财务状况", fiscal["detail"])

        self.world.partners[0]["property_account_position_id"] = False
        self.world.companies[0]["currency_id"] = 8
        self.assertIn("本位币不是人民币", self.send([doc_id])[0]["detail"])
        self.world.companies[0]["currency_id"] = 7
        self.world.companies[0]["active"] = False
        self.assertIn("没有找到唯一的已启用公司", self.send([doc_id])[0]["detail"])
        self.world.companies[0]["active"] = True
        self.world.companies.append({
            "id": 2, "name": "青屿科技有限公司", "currency_id": 7, "active": True,
        })
        self.assertIn("多家同名公司", self.send([doc_id])[0]["detail"])
        self.world.companies.pop()

        self.world.journals.append({
            "id": 6, "name": "Bills 2", "code": "BIL2", "type": "purchase",
            "company_id": 1, "active": True, "currency_id": False,
        })
        self.assertIn("采购日记账不唯一", self.send([doc_id])[0]["detail"])
        chosen = self.send([doc_id], environ={**ENV, "BILLDESK_ODOO_PURCHASE_JOURNAL": "BILL"})[0]
        self.assertEqual(chosen["state"], "created")
        self.world.journals[0]["currency_id"] = 99
        foreign_currency = insert_doc(self.database, fields={"number": "JRN-2"})
        self.assertIn("日记账币种不是人民币", self.send(
            [foreign_currency], environ={**ENV, "BILLDESK_ODOO_PURCHASE_JOURNAL": "BILL"},
        )[0]["detail"])
        self.world.journals = self.world.journals[:1]
        self.world.journals[0]["currency_id"] = False

        self.world.accounts[0]["account_type"] = "asset_current"
        self.assertIn("不是费用科目", self.send([insert_doc(self.database, fields={"number": "ACC-1"})])[0]["detail"])
        self.world.accounts[0]["account_type"] = "expense"
        self.world.accounts.append(dict(self.world.accounts[0], id=22))
        self.assertIn("不唯一", self.send([insert_doc(self.database, fields={"number": "ACC-2"})])[0]["detail"])
        self.assertEqual(len(self.world.creates()), 1)
        self.assertNotIn(("account.move", "action_post"), self.world.methods())

    def test_local_field_errors_skip_odoo(self):
        blank_number = insert_doc(self.database, fields={"number": ""})
        over_tax = insert_doc(self.database, fields={"tax": "107.00", "number": "TAX-OVER"})
        missing_tax = insert_doc(self.database, fields={"tax": None, "number": "TAX-MISSING"})
        review = insert_doc(self.database, status="review")
        results = {item["doc_id"]: item for item in self.send([blank_number, over_tax, missing_tax, review, 999])}
        self.assertIn("缺少发票号码", results[blank_number]["detail"])
        self.assertIn("税额超过", results[over_tax]["detail"])
        self.assertIn("税额未填写", results[missing_tax]["detail"])
        self.assertTrue(results[missing_tax]["retry"])
        self.assertIn("仅已复核", results[review]["detail"])
        self.assertFalse(results[review]["retry"])
        self.assertEqual(results[999]["detail"], "未找到单据。")
        self.assertEqual(self.world.calls, [])

    def test_lost_create_is_found_by_marker_and_remote_edits_are_kept(self):
        doc_id = insert_doc(self.database)
        self.world.create_error = odoo.OdooRpcError("连接 Odoo 超时或中断。", uncertain=True)
        self.world.persist_before_error = True
        lost = self.send([doc_id])[0]
        self.assertEqual(lost["state"], "uncertain")
        self.assertTrue(lost["retry"])
        self.assertIn("未确认草稿是否已创建", lost["detail"])
        self.assertEqual(len(self.world.creates()), 1)
        self.world.create_error = None
        found = self.send([doc_id])[0]
        self.assertEqual(found["state"], "created")
        self.assertEqual(found["remote_id"], 50)
        self.assertIn("未重复创建", found["detail"])
        self.assertEqual(len(self.world.creates()), 1)

        self.world.moves[50]["ref"] = "人手改过"
        diverged = self.send([doc_id])[0]
        self.assertEqual(diverged["state"], "diverged")
        self.assertFalse(diverged["retry"])
        self.assertIn("未覆盖", diverged["detail"])
        self.assertEqual(self.world.moves[50]["ref"], "人手改过")
        self.assertNotIn(("account.move", "write"), self.world.methods())

        self.world.moves[50]["ref"] = BILL["number"]
        self.world.moves[50]["state"] = "posted"
        posted = self.send([doc_id])[0]
        self.assertEqual(posted["state"], "posted")
        self.assertIn("已过账", posted["detail"])
        self.world.moves[50]["state"] = "cancel"
        cancelled = self.send([doc_id])[0]
        self.assertEqual(cancelled["state"], "cancelled")
        self.assertEqual(len(self.world.creates()), 1)

    def test_foreign_bill_is_not_replaced_and_our_draft_is_not_recreated(self):
        doc_id = insert_doc(self.database)
        self.world.moves[77] = {
            "id": 77, "state": "draft", "ref": BILL["number"], "invoice_date": BILL["date"],
            "invoice_origin": "manual", "amount_total": 106.0, "amount_tax": 6.0,
            "partner_id": 3, "currency_id": 7, "company_id": 1, "move_type": "in_invoice",
            "journal_id": 5, "invoice_line_ids": [],
        }
        blocked = self.send([doc_id])[0]
        self.assertEqual(blocked["state"], "blocked")
        self.assertFalse(blocked["retry"])
        self.assertEqual(self.world.creates(), [])
        self.assertEqual(blocked["remote_id"], 77)
        self.assertEqual(audit_for(self.database, doc_id)["send_intent"], 0)
        del self.world.moves[77]
        held = self.send([doc_id])[0]
        self.assertEqual(held["state"], "uncertain")
        self.assertTrue(held["retry"])
        self.assertEqual(held["remote_id"], 77)
        self.assertIn("未再次创建", held["detail"])
        self.assertEqual(self.world.creates(), [])
        self.assertEqual(audit_for(self.database, doc_id)["send_intent"], 0)

        fresh = insert_doc(self.database, fields={"number": "24317000000987654399"})
        created = self.send([fresh])[0]
        self.assertEqual(created["state"], "created")
        self.assertEqual(len(self.world.creates()), 1)

        remote_id = created["remote_id"]
        del self.world.moves[remote_id]
        missing = self.send([fresh])[0]
        self.assertEqual(missing["state"], "missing")
        self.assertFalse(missing["retry"])
        self.assertIn("未重新创建", missing["detail"])
        self.assertEqual(len(self.world.creates()), 1)
        again = self.send([fresh])[0]
        self.assertEqual(again["state"], "missing")
        self.assertEqual(len(self.world.creates()), 1)

    def test_read_back_mismatch_is_diverged_without_a_second_write(self):
        doc_id = insert_doc(self.database)
        self.world.corrupt_total = True
        result = self.send([doc_id])[0]
        self.assertEqual(result["state"], "diverged")
        self.assertEqual(result["remote_id"], 50)
        self.assertFalse(result["retry"])
        self.assertEqual(len(self.world.creates()), 1)
        again = self.send([doc_id])[0]
        self.assertEqual(again["state"], "diverged")
        self.assertEqual(len(self.world.creates()), 1)
        self.assertNotIn(("account.move", "write"), self.world.methods())

    def test_concurrent_submit_allows_one_create(self):
        doc_id = insert_doc(self.database)
        self.world.block_create = True
        outcomes = {}

        def run(slot):
            outcomes[slot] = self.send([doc_id])[0]

        first = threading.Thread(target=run, args=("first",))
        first.start()
        self.assertTrue(self.world.entered.wait(8))
        second = threading.Thread(target=run, args=("second",))
        second.start()
        second.join(8)
        self.world.release.set()
        first.join(8)
        self.assertFalse(first.is_alive())
        self.assertFalse(second.is_alive())
        self.assertEqual(outcomes["second"]["state"], "claimed")
        self.assertTrue(outcomes["second"]["retry"])
        self.assertEqual(outcomes["first"]["state"], "created")
        self.assertEqual(len(self.world.creates()), 1)

    def test_auth_failure_is_retryable_and_redacted(self):
        doc_id = insert_doc(self.database)
        self.world.auth_error = RuntimeError(
            "login failed for super-secret-api-key user billdesk-bot db billdesk_test"
        )
        result = self.send([doc_id])[0]
        self.assertEqual(result["state"], "failed")
        self.assertTrue(result["retry"])
        blob = json.dumps(result, ensure_ascii=False)
        self.assertNotIn("super-secret-api-key", blob)
        self.assertNotIn("billdesk-bot", blob)
        self.assertNotIn("billdesk_test", blob)
        self.assertNotIn("odoo.example.test", blob)
        self.assertEqual(self.world.creates(), [])
        conn = sqlite3.connect(self.database)
        self.assertEqual(conn.execute("SELECT COUNT(*) FROM odoo_vendor_bill_audits").fetchone()[0], 0)
        conn.close()
        status = odoo.vendor_bill_status(self.database, [doc_id], environ=ENV)[0]
        self.assertEqual(status["detail"], "尚未发送到 Odoo。")

    def test_unconfigured_input_does_not_echo_secrets_or_call_odoo(self):
        doc_id = insert_doc(self.database)
        partial = dict(ENV)
        partial.pop("BILLDESK_ODOO_COMPANY")
        result = self.send([doc_id], environ=partial)[0]
        self.assertIn("未配置", result["detail"])
        blob = json.dumps(result, ensure_ascii=False)
        self.assertNotIn(ENV["BILLDESK_ODOO_API_KEY"], blob)
        self.assertNotIn(ENV["BILLDESK_ODOO_LOGIN"], blob)
        self.assertEqual(self.world.calls, [])
        http_env = dict(ENV)
        http_env["BILLDESK_ODOO_URL"] = "http://odoo.example.test"
        rejected = self.send([doc_id], environ=http_env)[0]
        self.assertIn("HTTPS", rejected["detail"])
        self.assertEqual(self.world.calls, [])

    def test_company_ids_fallback_and_new_target_do_not_reuse_another_draft(self):
        self.world.fields["account.account"] = {"company_id", "deprecated", "code", "account_type"}
        doc_id = insert_doc(self.database)
        self.assertEqual(self.send([doc_id])[0]["state"], "created")
        self.world.companies[0]["name"] = "青屿分公司"
        renamed = self.send([doc_id], environ={**ENV, "BILLDESK_ODOO_COMPANY": "青屿分公司"})[0]
        self.assertEqual(renamed["state"], "blocked")
        self.assertEqual(len(self.world.creates()), 1)
        self.assertNotEqual(
            odoo.load_config(ENV).target_key,
            odoo.load_config({**ENV, "BILLDESK_ODOO_COMPANY": "青屿分公司"}).target_key,
        )
        status = odoo.vendor_bill_status(self.database, [doc_id], environ=ENV)[0]
        self.assertEqual(status["remote_id"], 50)


class HttpRouteTest(unittest.TestCase):
    def setUp(self):
        self.saved_env = blank_odoo_env()
        os.environ.update(ENV)
        self.tmp = TemporaryDirectory()
        self.data = Path(self.tmp.name)
        self.world = World()
        self.patches = [
            patch.object(service, "DATA", self.data),
            patch.object(service, "workers", __import__("concurrent.futures", fromlist=["ThreadPoolExecutor"]).ThreadPoolExecutor(max_workers=1)),
            patch.object(odoo, "connect_odoo", side_effect=lambda config: FakeClient(self.world)),
        ]
        for item in self.patches:
            item.start()
        self.web = TestClient(service.app, base_url="http://127.0.0.1")
        self.web.__enter__()
        initialize_admin(self.web, self.data)

    def tearDown(self):
        self.web.__exit__(None, None, None)
        for item in reversed(self.patches):
            item.stop()
        self.tmp.cleanup()
        restore_env(self.saved_env)

    def test_member_can_send_and_guests_devices_and_bad_batches_cannot(self):
        anonymous = TestClient(service.app, base_url="http://127.0.0.1")
        self.addCleanup(anonymous.close)
        self.assertEqual(anonymous.post("/api/odoo/vendor-bills", json={"doc_ids": [1]}).status_code, 401)
        self.assertEqual(anonymous.get("/api/odoo/vendor-bills").status_code, 401)
        guest = TestClient(service.app, base_url="http://127.0.0.1")
        self.addCleanup(guest.close)
        self.assertEqual(
            guest.post(
                "/api/odoo/vendor-bills",
                json={"doc_ids": [1]},
                headers={"Authorization": "Bearer phone-token"},
            ).status_code,
            401,
        )
        device = TestClient(service.device_app, base_url="https://127.0.0.1")
        self.addCleanup(device.close)
        self.assertEqual(device.post("/api/odoo/vendor-bills", json={"doc_ids": [1]}).status_code, 404)

        self.assertEqual(self.web.post("/api/odoo/vendor-bills", json={"doc_ids": []}).status_code, 422)
        self.assertEqual(self.web.post("/api/odoo/vendor-bills", json={"doc_ids": list(range(1, 12))}).status_code, 422)
        self.assertEqual(self.web.post("/api/odoo/vendor-bills", json={"doc_ids": [0]}).status_code, 422)

        database = self.data / "ledger.sqlite3"
        approved = insert_doc(database)
        pending = insert_doc(database, status="review", fields={"number": "REVIEW-1"})
        email, password = "finance@ledger.example.test", "invited-user-password"
        member = TestClient(service.app, base_url="http://127.0.0.1")
        self.addCleanup(member.close)
        invite = self.web.post("/api/admin/invites", json={"email": email})
        invite.raise_for_status()
        member.post("/api/auth/invite/activate", json={"token": invite.json()["token"], "password": password}).raise_for_status()
        sent = member.post("/api/odoo/vendor-bills", json={"doc_ids": [approved, approved, pending]})
        self.assertEqual(sent.status_code, 200, sent.text)
        body = sent.json()["results"]
        self.assertEqual(len(body), 2)
        self.assertEqual(body[0]["remote_id"], 50)
        self.assertTrue(body[0]["ok"])
        self.assertIn("仅已复核", body[1]["detail"])
        blob = sent.text
        self.assertNotIn(ENV["BILLDESK_ODOO_API_KEY"], blob)
        self.assertNotIn(ENV["BILLDESK_ODOO_LOGIN"], blob)
        self.assertNotIn(ENV["BILLDESK_ODOO_URL"], blob)
        self.assertEqual(len(self.world.creates()), 1)

        listed = member.get("/api/odoo/vendor-bills", params=[("doc_id", approved), ("doc_id", pending)])
        self.assertEqual(listed.status_code, 200)
        listed_body = {item["doc_id"]: item for item in listed.json()["results"]}
        self.assertEqual(listed_body[approved]["remote_id"], 50)
        self.assertIn("仅已复核", listed_body[pending]["detail"])
        self.assertEqual(len(self.world.creates()), 1)

        os.environ.pop("BILLDESK_ODOO_COMPANY")
        os.environ["BILLDESK_ODOO_API_KEY"] = "super-secret-api-key"
        hidden = member.post("/api/odoo/vendor-bills", json={"doc_ids": [approved]})
        self.assertEqual(hidden.status_code, 200)
        self.assertNotIn("super-secret-api-key", hidden.text)
        self.assertIn("未配置", hidden.text)
