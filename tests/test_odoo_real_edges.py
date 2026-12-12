"""Connector edges found on real Odoo 18 Community.

XML-RPC cannot call account.tax.compute_all. Write transports must not replay a
dropped create. A durable send intent blocks a second create when the marker is
missing, the lease expired, or a later read fails.
"""

import errno
import http.client
import json
import sqlite3
import tempfile
import unittest
from decimal import Decimal
from pathlib import Path
from unittest.mock import patch

import xmlrpc.client

import odoo_vendor_bills as odoo


ENV = {
    "BILLDESK_ODOO_URL": "http://127.0.0.1:8069",
    "BILLDESK_ODOO_DB": "ledger",
    "BILLDESK_ODOO_LOGIN": "bookkeeper",
    "BILLDESK_ODOO_API_KEY": "secret-key-should-not-leak",
    "BILLDESK_ODOO_COMPANY": "Acme",
    "BILLDESK_ODOO_EXPENSE_ACCOUNT": "6601",
}

SUPPLIER = "North Stationery"


def fields_of(**overrides):
    payload = {
        "supplier": SUPPLIER,
        "number": "INV-100",
        "item": "Consulting",
        "date": "2026-03-18",
        "total": "106.00",
        "tax": "6.00",
    }
    payload.update(overrides)
    return payload


def standard_tax(**overrides):
    row = {
        "id": 5,
        "name": "6%",
        "amount": 6.0,
        "amount_type": "percent",
        "price_include": False,
        "include_base_amount": False,
        "children_tax_ids": [],
        "type_tax_use": "purchase",
        "company_id": [7, "Acme"],
        "active": True,
    }
    row.update(overrides)
    return row


def standard_repartition(tax_id=5):
    return [
        {
            "id": 1,
            "tax_id": [tax_id, "6%"],
            "repartition_type": "base",
            "factor_percent": 100.0,
            "document_type": "invoice",
        },
        {
            "id": 2,
            "tax_id": [tax_id, "6%"],
            "repartition_type": "tax",
            "factor_percent": 100.0,
            "document_type": "invoice",
        },
    ]


def _eq(domain, field, operator="="):
    for item in domain:
        if isinstance(item, (list, tuple)) and len(item) == 3 and item[0] == field and item[1] == operator:
            return item[2]
    return None


class FakeOdoo:
    def __init__(self):
        self.creates = []
        self.writes = []
        self.models = []
        self.create_error = None
        self.move = None
        self.marker_visible = True
        self.taxes = [standard_tax()]
        self.repartition = standard_repartition()
        self.rounding = 0.01
        self.omit_rounding = False
        self.fail_search = {}
        self.totals = (6.0, 106.0)
        self.database = None
        self.intent_at_create = None

    def authenticate(self):
        return 1

    def reset_budget(self):
        return None

    def fields_present(self, model, names):
        if model == "account.account":
            return {"company_ids", "deprecated", "code", "account_type"}
        return set(names)

    def search_read(self, model, domain, fields, limit, context):
        self.models.append(model)
        if self.fail_search.get(model, 0):
            self.fail_search[model] -= 1
            raise odoo.OdooRpcError("temporary read failed", uncertain=False)
        if model == "res.currency":
            row = {"id": 1, "name": "CNY", "active": True}
            if not self.omit_rounding:
                row["rounding"] = self.rounding
            return [row]
        if model == "res.company":
            return [{"id": 7, "name": "Acme", "currency_id": [1, "CNY"], "active": True}]
        if model == "account.account":
            return [{"id": 40, "code": "6601", "account_type": "expense", "deprecated": False}]
        if model == "account.journal":
            return [{
                "id": 3, "name": "Bills", "code": "BILL", "type": "purchase",
                "company_id": [7, "Acme"], "active": True, "currency_id": False,
            }]
        if model == "res.partner":
            if _eq(domain, "supplier_rank", ">") is None and not any(
                isinstance(item, (list, tuple)) and item and item[0] == "supplier_rank" for item in domain
            ):
                return []
            return [{
                "id": 9, "name": _eq(domain, "name") or SUPPLIER, "supplier_rank": 1,
                "company_id": False, "property_account_position_id": False, "active": True,
            }]
        if model == "account.tax":
            rows = list(self.taxes)
            name = _eq(domain, "name")
            if name is not None:
                rows = [row for row in rows if row.get("name") == name]
            return rows[:limit]
        if model == "account.tax.repartition.line":
            wanted = _eq(domain, "tax_id", "in")
            rows = []
            for row in self.repartition:
                tax_id = row["tax_id"][0] if isinstance(row["tax_id"], (list, tuple)) else row["tax_id"]
                if wanted is None or tax_id in wanted:
                    rows.append(row)
            return rows
        if model == "account.move":
            origin = _eq(domain, "invoice_origin")
            if origin is not None:
                if self.marker_visible and self.move and self.move.get("invoice_origin") == origin:
                    return [{"id": self.move["id"]}]
                return []
            return []
        raise AssertionError(f"unexpected search {model}")

    def create_move(self, values, context):
        self.creates.append(values)
        if self.database is not None:
            conn = sqlite3.connect(self.database)
            conn.row_factory = sqlite3.Row
            row = conn.execute("SELECT send_intent FROM odoo_vendor_bill_audits").fetchone()
            conn.close()
            self.intent_at_create = None if row is None else row["send_intent"]
        if self.create_error is not None:
            raise self.create_error
        self._remember(values)
        return self.move["id"]

    def _remember(self, values):
        line = values["invoice_line_ids"][0][2]
        tax_ids = line["tax_ids"][0][2]
        if tax_ids:
            tax, total = self.totals
        else:
            tax, total = 0.0, line["price_unit"]
        self.move = {
            "id": 501,
            "state": "draft",
            "name": "/",
            "ref": values["ref"],
            "invoice_date": values["invoice_date"],
            "date": values["date"],
            "invoice_origin": values["invoice_origin"],
            "amount_total": total,
            "amount_tax": tax,
            "partner_id": [values["partner_id"], SUPPLIER],
            "currency_id": [1, "CNY"],
            "company_id": [7, "Acme"],
            "move_type": "in_invoice",
            "journal_id": [3, "Bills"],
            "invoice_line_ids": [900],
            "line_name": line["name"],
            "price_unit": line["price_unit"],
            "tax_ids": list(tax_ids),
            "account_id": line["account_id"],
        }
        self.marker_visible = True

    def plant(self, marker, *, tax=6.0, total=106.0, price=100.0, tax_ids=None):
        self.move = {
            "id": 501,
            "state": "draft",
            "name": "/",
            "ref": "INV-100",
            "invoice_date": "2026-03-18",
            "date": "2026-03-18",
            "invoice_origin": marker,
            "amount_total": total,
            "amount_tax": tax,
            "partner_id": [9, SUPPLIER],
            "currency_id": [1, "CNY"],
            "company_id": [7, "Acme"],
            "move_type": "in_invoice",
            "journal_id": [3, "Bills"],
            "invoice_line_ids": [900],
            "line_name": "Consulting",
            "price_unit": price,
            "tax_ids": [5] if tax_ids is None else tax_ids,
            "account_id": 40,
        }
        self.marker_visible = True

    def read_moves(self, ids, context):
        if self.move and self.move["id"] in ids:
            return [self.move]
        return []

    def read_lines(self, ids, context):
        if not self.move:
            return []
        return [{
            "id": 900,
            "name": self.move["line_name"],
            "quantity": 1,
            "price_unit": self.move["price_unit"],
            "account_id": [self.move["account_id"], "6601"],
            "tax_ids": self.move["tax_ids"],
            "display_type": "product",
            "move_id": [self.move["id"], "/"],
        }]

    def __getattr__(self, name):
        if name in {"write", "unlink", "action_post", "compute_all"}:
            def forbidden(*_args, **_kwargs):
                self.writes.append(name)
                raise AssertionError(name)
            return forbidden
        raise AttributeError(name)


class ReplayTransportTest(unittest.TestCase):
    def test_write_transports_do_not_replay_dropped_responses(self):
        for base in (odoo._WriteTimeoutTransport, odoo._WriteTimeoutHTTPSTransport):
            for error in (
                http.client.RemoteDisconnected("dropped"),
                OSError(errno.ECONNRESET, "reset"),
            ):
                with self.subTest(base=base.__name__, error=type(error).__name__):
                    class Once(base):
                        def __init__(self):
                            super().__init__(3)
                            self.calls = 0

                        def single_request(self, host, handler, request_body, verbose=False):
                            self.calls += 1
                            raise error

                    transport = Once()
                    with self.assertRaises(type(error)):
                        transport.request("127.0.0.1:8069", "/xmlrpc/2/object", b"<methodCall/>")
                    self.assertEqual(transport.calls, 1)

    def test_read_transport_still_replays_one_cold_disconnect(self):
        class Twice(odoo._TimeoutTransport):
            def __init__(self):
                super().__init__(3)
                self.calls = 0

            def single_request(self, host, handler, request_body, verbose=False):
                self.calls += 1
                if self.calls == 1:
                    raise http.client.RemoteDisconnected("cold")
                return b"ok"

        transport = Twice()
        self.assertEqual(transport.request("127.0.0.1:8069", "/xmlrpc/2/object", b"<methodCall/>"), b"ok")
        self.assertEqual(transport.calls, 2)

    def test_create_uses_the_no_replay_proxy(self):
        cases = (
            ("http://127.0.0.1:8069", odoo._WriteTimeoutTransport),
            ("https://127.0.0.1:8069", odoo._WriteTimeoutHTTPSTransport),
        )
        for url, kind in cases:
            with self.subTest(url=url):
                config = odoo.load_config({**ENV, "BILLDESK_ODOO_URL": url})
                client = odoo.XmlRpcOdooClient(config)
                self.assertIsInstance(client._write_transport, kind)
                client._uid = 2
                client.reset_budget()
                client._models_write.execute_kw = lambda *args, **kwargs: 8
                client._models.execute_kw = lambda *args, **kwargs: (_ for _ in ()).throw(
                    AssertionError("create used the read transport")
                )
                self.assertEqual(client.create_move({"move_type": "in_invoice"}, {}), 8)


class RealEdgeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.db = Path(self.tmp.name) / "ledger.sqlite3"
        self._prepare(fields_of())

    def tearDown(self):
        self.tmp.cleanup()

    def _prepare(self, payload):
        conn = sqlite3.connect(self.db)
        conn.execute("CREATE TABLE IF NOT EXISTS docs (id INTEGER PRIMARY KEY, status TEXT, fields TEXT)")
        conn.execute("CREATE TABLE IF NOT EXISTS history(doc INTEGER, stamp TEXT, action TEXT, fields TEXT)")
        conn.execute(
            """CREATE TABLE IF NOT EXISTS history_actors (
                history_rowid INTEGER PRIMARY KEY,
                actor_email TEXT NOT NULL DEFAULT '',
                actor_device TEXT NOT NULL DEFAULT '')"""
        )
        conn.execute(
            "INSERT OR REPLACE INTO docs(id, status, fields) VALUES (1, 'approved', ?)",
            (json.dumps(payload),),
        )
        conn.commit()
        conn.close()

    def _clear_audits(self):
        conn = sqlite3.connect(self.db)
        try:
            conn.execute("DELETE FROM odoo_vendor_bill_audits")
            conn.commit()
        except sqlite3.OperationalError:
            pass
        conn.close()

    def audit(self):
        conn = sqlite3.connect(self.db)
        conn.row_factory = sqlite3.Row
        try:
            row = conn.execute("SELECT * FROM odoo_vendor_bill_audits WHERE doc_id=1").fetchone()
        except sqlite3.OperationalError:
            row = None
        conn.close()
        return None if row is None else dict(row)

    def send(self, fake):
        with patch.object(odoo, "connect_odoo", return_value=fake):
            return odoo.submit_vendor_bills(self.db, [1], "accountant@example.com", environ=ENV)

    def test_compute_all_is_not_callable(self):
        self.assertNotIn(("account.tax", "compute_all"), odoo.READ_CALLS)
        with self.assertRaises(odoo.OdooRpcError):
            odoo.ensure_allowed("account.tax", "compute_all")
        with self.assertRaises(odoo.OdooRpcError):
            odoo.ensure_allowed("account.move", "action_post")
        with self.assertRaises(odoo.OdooRpcError):
            odoo.ensure_allowed("account.move", "write")

    def test_six_percent_is_checked_locally_then_read_back(self):
        self.assertEqual(odoo.percent_tax_amounts(10000, Decimal("6")), (600, 10600))
        self.assertEqual(odoo.percent_tax_amounts(3333, Decimal("6")), (200, 3533))
        self.assertEqual(odoo.percent_tax_amounts(1005, Decimal("10")), (101, 1106))
        fake = FakeOdoo()
        result = self.send(fake)
        self.assertEqual(result[0]["state"], "created")
        self.assertEqual(result[0]["remote_id"], 501)
        self.assertEqual(fake.writes, [])
        self.assertEqual(len(fake.creates), 1)
        values = fake.creates[0]
        line = values["invoice_line_ids"][0][2]
        self.assertEqual(values["auto_post"], "no")
        self.assertEqual(values["move_type"], "in_invoice")
        self.assertEqual(line["price_unit"], 100.0)
        self.assertEqual(line["tax_ids"], [(6, 0, [5])])
        self.assertNotIn("compute_all", fake.writes)
        again = self.send(fake)
        self.assertEqual(again[0]["state"], "created")
        self.assertEqual(len(fake.creates), 1)
        self.assertEqual(self.audit()["send_intent"], 1)

    def test_rounded_percent_matches_read_back(self):
        self._prepare(fields_of(total="35.33", tax="2.00"))
        fake = FakeOdoo()
        fake.totals = (2.0, 35.33)
        result = self.send(fake)
        self.assertEqual(result[0]["state"], "created")
        self.assertEqual(fake.creates[0]["invoice_line_ids"][0][2]["price_unit"], odoo.cents_to_price(3333))

    def test_read_back_mismatch_does_not_post_or_rewrite(self):
        fake = FakeOdoo()
        fake.totals = (6.0, 107.0)
        result = self.send(fake)
        self.assertEqual(result[0]["state"], "diverged")
        self.assertEqual(fake.writes, [])
        self.assertEqual(len(fake.creates), 1)
        fake.move["amount_total"] = 200.0
        fake.move["line_name"] = "edited remotely"
        edited = self.send(fake)
        self.assertEqual(edited[0]["state"], "diverged")
        self.assertEqual(len(fake.creates), 1)
        self.assertEqual(fake.writes, [])
        fake.move["state"] = "posted"
        fake.move["amount_total"] = 106.0
        fake.move["amount_tax"] = 6.0
        fake.move["line_name"] = "Consulting"
        posted = self.send(fake)
        self.assertEqual(posted[0]["state"], "posted")
        self.assertEqual(len(fake.creates), 1)
        self.assertEqual(fake.writes, [])

    def test_blank_tax_is_unknown_and_explicit_zero_is_allowed(self):
        self._prepare(fields_of(tax=""))
        with patch.object(odoo, "connect_odoo", side_effect=AssertionError("blank tax must not connect")):
            blank = odoo.submit_vendor_bills(self.db, [1], "accountant@example.com", environ=ENV)
        self.assertEqual(blank[0]["state"], "failed")
        self.assertIn("0.00", blank[0]["detail"])
        self.assertEqual((self.audit() or {}).get("send_intent", 0), 0)

        self._prepare(fields_of(total="100.00", tax="0.00"))
        self._clear_audits()
        fake = FakeOdoo()
        result = self.send(fake)
        self.assertEqual(result[0]["state"], "created")
        self.assertNotIn("account.tax", fake.models)
        line = fake.creates[0]["invoice_line_ids"][0][2]
        self.assertEqual(line["tax_ids"], [(6, 0, [])])
        self.assertEqual(line["price_unit"], 100.0)
        self.assertEqual(fake.writes, [])

    def test_complex_or_nonmatching_taxes_never_create(self):
        cases = [
            ("included", standard_tax(price_include=True), None),
            ("group", standard_tax(amount_type="group", children_tax_ids=[8, 9]), None),
            ("compound", standard_tax(include_base_amount=True), None),
            ("fixed", standard_tax(amount_type="fixed"), None),
            ("division", standard_tax(amount_type="division"), None),
            ("wrong-rate", standard_tax(amount=13.0, name="13%"), None),
        ]
        for name, tax, lines in cases:
            with self.subTest(tax=name):
                self._clear_audits()
                fake = FakeOdoo()
                fake.taxes = [tax]
                if lines is not None:
                    fake.repartition = lines
                result = self.send(fake)
                self.assertEqual(result[0]["state"], "failed")
                self.assertEqual(fake.creates, [])
                self.assertEqual(fake.writes, [])
                self.assertEqual(self.audit()["send_intent"], 0)

        self._clear_audits()
        fake = FakeOdoo()
        fake.repartition = [
            {"id": 1, "tax_id": [5, "6%"], "repartition_type": "base", "factor_percent": 100.0, "document_type": "invoice"},
            {"id": 2, "tax_id": [5, "6%"], "repartition_type": "tax", "factor_percent": 50.0, "document_type": "invoice"},
            {"id": 3, "tax_id": [5, "6%"], "repartition_type": "tax", "factor_percent": 50.0, "document_type": "invoice"},
        ]
        split = self.send(fake)
        self.assertEqual(split[0]["state"], "failed")
        self.assertEqual(fake.creates, [])
        self.assertEqual(self.audit()["send_intent"], 0)

        self._clear_audits()
        fake = FakeOdoo()
        fake.taxes = [standard_tax(id=5, name="A"), standard_tax(id=6, name="B")]
        fake.repartition = standard_repartition(5) + standard_repartition(6)
        many = self.send(fake)
        self.assertEqual(many[0]["state"], "failed")
        self.assertEqual(fake.creates, [])

    def test_non_cent_currency_rounding_is_rejected(self):
        fake = FakeOdoo()
        fake.rounding = 0.1
        result = self.send(fake)
        self.assertEqual(result[0]["state"], "failed")
        self.assertEqual(fake.creates, [])
        self.assertEqual(self.audit()["send_intent"], 0)
        self._clear_audits()
        fake = FakeOdoo()
        fake.omit_rounding = True
        missing = self.send(fake)
        self.assertEqual(missing[0]["state"], "failed")
        self.assertEqual(fake.creates, [])

    def test_lost_create_is_reconciled_and_never_sent_twice(self):
        first = FakeOdoo()
        first.database = self.db
        first.create_error = odoo.OdooRpcError("连接 Odoo 超时或中断。", uncertain=True)
        lost = self.send(first)
        self.assertEqual(lost[0]["state"], "uncertain")
        self.assertEqual(first.intent_at_create, 1)
        self.assertEqual(len(first.creates), 1)
        self.assertEqual(self.audit()["send_intent"], 1)
        marker = self.audit()["marker"]

        hidden = FakeOdoo()
        hidden.marker_visible = False
        absent = self.send(hidden)
        self.assertEqual(hidden.creates, [])
        self.assertEqual(absent[0]["state"], "uncertain")
        self.assertEqual(self.audit()["send_intent"], 1)

        conn = sqlite3.connect(self.db)
        conn.execute(
            "UPDATE odoo_vendor_bill_audits SET state='pending', lease_until='2000-01-01T00:00:00+08:00', remote_id=NULL"
        )
        conn.commit()
        conn.close()
        expired = FakeOdoo()
        expired.marker_visible = False
        after_expiry = self.send(expired)
        self.assertEqual(expired.creates, [])
        self.assertEqual(after_expiry[0]["state"], "uncertain")
        self.assertEqual(self.audit()["send_intent"], 1)

        failed_read = FakeOdoo()
        failed_read.fail_search["account.move"] = 1
        read_failed = self.send(failed_read)
        self.assertEqual(failed_read.creates, [])
        self.assertEqual(read_failed[0]["state"], "uncertain")
        self.assertEqual(self.audit()["send_intent"], 1)
        self.assertNotIn("Traceback", read_failed[0]["detail"])

        found = FakeOdoo()
        found.plant(marker)
        reconciled = self.send(found)
        self.assertEqual(found.creates, [])
        self.assertEqual(found.writes, [])
        self.assertEqual(reconciled[0]["state"], "created")
        self.assertEqual(reconciled[0]["remote_id"], 501)
        self.assertEqual(self.audit()["send_intent"], 1)

    def test_failed_lease_cannot_open_a_second_create(self):
        first = FakeOdoo()
        first.create_error = odoo.OdooRpcError("连接 Odoo 超时或中断。", uncertain=True)
        self.send(first)
        self.assertEqual(self.audit()["send_intent"], 1)
        fresh = FakeOdoo()
        with patch.object(odoo, "connect_odoo", return_value=fresh), patch.object(
            odoo, "_take_lease", side_effect=sqlite3.OperationalError("database is locked")
        ):
            locked = odoo.submit_vendor_bills(self.db, [1], "accountant@example.com", environ=ENV)
        self.assertEqual(fresh.creates, [])
        self.assertEqual(locked[0]["state"], "uncertain")
        self.assertEqual(self.audit()["send_intent"], 1)
        hidden = FakeOdoo()
        hidden.marker_visible = False
        again = self.send(hidden)
        self.assertEqual(hidden.creates, [])
        self.assertEqual(again[0]["state"], "uncertain")

    def test_only_one_arm_grants_the_create(self):
        target = odoo.load_config(ENV).target_key
        odoo._take_lease(self.db, 1, target, "accountant@example.com", 30)
        self.assertTrue(odoo._arm_send_intent(self.db, 1, target, "accountant@example.com"))
        self.assertFalse(odoo._arm_send_intent(self.db, 1, target, "accountant@example.com"))
        conn = sqlite3.connect(self.db)
        conn.execute("UPDATE odoo_vendor_bill_audits SET lease_until=''")
        conn.commit()
        conn.close()
        hidden = FakeOdoo()
        hidden.marker_visible = False
        result = self.send(hidden)
        self.assertEqual(hidden.creates, [])
        self.assertEqual(result[0]["state"], "uncertain")
        self.assertEqual(self.audit()["send_intent"], 1)

    def test_definite_create_fault_is_concise_and_can_be_retried(self):
        secret = ENV["BILLDESK_ODOO_API_KEY"]
        raw = (
            "Traceback (most recent call last):\n"
            "  File \"/usr/lib/python3/dist-packages/odoo/addons/base/controllers/rpc.py\", line 161, in xmlrpc_2\n"
            "    response = self._xmlrpc(service)\n"
            f"odoo.exceptions.UserError: Set the payable account {secret}\n"
        )
        config = odoo.load_config(ENV)
        client = odoo.XmlRpcOdooClient(config)

        def boom(*_args, **_kwargs):
            raise xmlrpc.client.Fault(1, raw)

        with self.assertRaises(odoo.OdooRpcError) as caught:
            client._rpc(boom)
        self.assertNotIn("Traceback", caught.exception.detail)
        self.assertNotIn(secret, caught.exception.detail)
        self.assertNotIn("site-packages", caught.exception.detail)
        self.assertNotIn("rpc.py", caught.exception.detail)
        self.assertIn("Set the payable account", caught.exception.detail)

        fake = FakeOdoo()
        fake.create_error = odoo.OdooRpcError(raw, uncertain=False)
        refused = self.send(fake)
        self.assertEqual(refused[0]["state"], "failed")
        self.assertNotIn("Traceback", refused[0]["detail"])
        self.assertNotIn(secret, refused[0]["detail"])
        self.assertNotIn("Traceback", self.audit()["detail"])
        self.assertNotIn(secret, self.audit()["detail"])
        self.assertIn("Set the payable account", refused[0]["detail"])
        self.assertEqual(self.audit()["send_intent"], 0)
        self.assertEqual(len(fake.creates), 1)

        retry = FakeOdoo()
        created = self.send(retry)
        self.assertEqual(created[0]["state"], "created")
        self.assertEqual(len(retry.creates), 1)
        self.assertEqual(retry.writes, [])


if __name__ == "__main__":
    unittest.main()
