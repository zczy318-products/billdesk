import sqlite3
import unittest

import client_classification as cc


BUYER_TAX = "91310000MA0BUYER01"
SELLER_TAX = "91310000MA0SELLER1"
OTHER_TAX = "91310000MA0OTHER01"


def connect():
    conn = sqlite3.connect(":memory:")
    cc.init_schema(conn)
    return conn


def fields(**kwargs):
    base = {
        "supplier": "",
        "supplier_tax_id": "",
        "buyer": "",
        "buyer_tax_id": "",
        "item": "",
        "document_type": "",
        "category": "",
        "tags": "",
        "client_id": "",
        "direction": "",
        "invoice_kind": "",
    }
    base.update(kwargs)
    return base


class SchemaAndClientsTest(unittest.TestCase):
    def test_schema_is_idempotent_and_leaves_ledger_rows(self):
        conn = sqlite3.connect(":memory:")
        conn.execute("CREATE TABLE docs (id INTEGER PRIMARY KEY, fields TEXT)")
        conn.execute("INSERT INTO docs(fields) VALUES ('keep')")
        cc.init_schema(conn)
        cc.init_schema(conn)
        self.assertEqual(conn.execute("SELECT fields FROM docs").fetchone()[0], "keep")
        names = {row[0] for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        self.assertIn("clients", names)
        self.assertIn("client_rules", names)
        self.assertNotIn("total", cc.FIELD_UPDATE_KEYS)

    def test_create_normalizes_tax_and_lists_in_id_order(self):
        conn = connect()
        first = cc.create_client(conn, "  青屿   科技  ", "91310000-ma0buyer01")
        second = cc.create_client(conn, "North Wind", "")
        self.assertEqual(first["tax_id"], BUYER_TAX)
        self.assertEqual(first["name"], "青屿 科技")
        self.assertEqual(second["tax_id"], "")
        self.assertEqual(cc.list_clients(conn), [first, second])
        self.assertEqual(set(first), {"id", "name", "tax_id"})

    def test_duplicate_tax_and_blank_name_rejected(self):
        conn = connect()
        cc.create_client(conn, "青屿科技", "９１３１００００ＭＡ０ＢＵＹＥＲ０１")
        with self.assertRaises(ValueError):
            cc.create_client(conn, "另一家", "9131 0000 MA0BUYER01")
        with self.assertRaises(ValueError):
            cc.create_client(conn, "   ", BUYER_TAX)
        with self.assertRaises(ValueError):
            cc.create_client(conn, "短号", "ABC")
        cc.create_client(conn, "无名税甲", "")
        with self.assertRaises(ValueError):
            cc.create_client(conn, "无名税甲", "")

    def test_row_factory_matches_purchase_by_tax(self):
        conn = sqlite3.connect(":memory:")
        conn.row_factory = sqlite3.Row
        cc.init_schema(conn)
        created = cc.create_client(conn, "行工厂", "91310000ma0rowfac1")
        self.assertEqual(cc.list_clients(conn), [created])
        updates, meta = cc.classify(conn, fields(
            buyer="别人",
            buyer_tax_id="91310000MA0ROWFAC1",
            supplier="卖方",
            supplier_tax_id=OTHER_TAX,
            item="打印纸",
            document_type="invoice",
        ), raw="电子发票（普通发票）")
        self.assertEqual(updates["client_id"], str(created["id"]))
        self.assertEqual(updates["client_name"], "行工厂")
        self.assertEqual(updates["direction"], "purchase")
        self.assertEqual(updates["invoice_kind"], "普通发票")
        self.assertEqual(updates["category"], "办公采购")
        self.assertEqual(meta["status"], "matched")
        self.assertIsInstance(updates["client_id"], str)
        self.assertNotIn("hint_id", meta)
        self.assertEqual(tuple(updates), cc.FIELD_UPDATE_KEYS)


class ClassifyClientTest(unittest.TestCase):
    def setUp(self):
        self.conn = connect()
        self.buyer = cc.create_client(self.conn, "青屿科技有限公司", BUYER_TAX)
        self.seller = cc.create_client(self.conn, "沪东文具商行", SELLER_TAX)

    def test_name_and_tax_number_of_different_clients_need_confirmation(self):
        update, decision = cc.classify(self.conn, fields(
            buyer=self.seller["name"], buyer_tax_id=BUYER_TAX, item="Cloud hosting"))
        self.assertEqual(decision["status"], "conflict")
        self.assertEqual({c["id"] for c in decision["candidates"]}, {self.seller["id"], self.buyer["id"]})
        self.assertEqual(update["client_id"], "")
        self.assertEqual(update["category"], "云服务费")

    def test_buyer_tax_is_purchase_and_seller_tax_is_sale(self):
        purchase, purchase_meta = cc.classify(self.conn, fields(
            buyer="青屿科技有限公司",
            buyer_tax_id="9131 0000-MA0buyer01",
            supplier="外部供应商",
            supplier_tax_id=OTHER_TAX,
        ))
        self.assertEqual(purchase["client_id"], str(self.buyer["id"]))
        self.assertEqual(purchase["direction"], "purchase")
        self.assertEqual(purchase_meta["status"], "matched")
        self.assertIn("采购", purchase_meta["reason"])
        sale, sale_meta = cc.classify(self.conn, fields(
            buyer="外部公司",
            buyer_tax_id=OTHER_TAX,
            supplier="沪东文具商行",
            supplier_tax_id=SELLER_TAX.lower(),
        ))
        self.assertEqual(sale["client_id"], str(self.seller["id"]))
        self.assertEqual(sale["client_name"], "沪东文具商行")
        self.assertEqual(sale["direction"], "sale")
        self.assertEqual(sale_meta["status"], "matched")
        self.assertIn("销售", sale_meta["reason"])

    def test_both_sides_conflict_without_splitting_money(self):
        updates, meta = cc.classify(self.conn, fields(
            buyer="青屿科技有限公司",
            buyer_tax_id=BUYER_TAX,
            supplier="沪东文具商行",
            supplier_tax_id=SELLER_TAX,
            item="打印纸",
        ))
        self.assertEqual(meta["status"], "conflict")
        self.assertEqual(updates["client_id"], "")
        self.assertEqual(updates["client_name"], "")
        self.assertEqual(updates["direction"], "")
        self.assertEqual(
            [item["id"] for item in meta["candidates"]],
            [self.buyer["id"], self.seller["id"]],
        )
        self.assertTrue(all(set(item) == {"id", "name"} for item in meta["candidates"]))
        self.assertNotIn("total", updates)
        self.assertIn("不会拆分", meta["reason"])

    def test_hint_disagreement_does_not_switch(self):
        updates, meta = cc.classify(self.conn, fields(
            buyer_tax_id=BUYER_TAX,
            supplier="外部供应商",
            supplier_tax_id=OTHER_TAX,
        ), hint_id=str(self.seller["id"]))
        self.assertEqual(meta["status"], "conflict")
        self.assertEqual(meta["hint_id"], self.seller["id"])
        self.assertIs(type(meta["hint_id"]), int)
        self.assertEqual(updates["client_id"], "")
        self.assertEqual(updates["client_name"], "")
        self.assertEqual(
            [item["id"] for item in meta["candidates"]],
            [self.buyer["id"], self.seller["id"]],
        )
        self.assertIn("不会自动改派", meta["reason"])

    def test_matching_hint_stays_matched(self):
        updates, meta = cc.classify(
            self.conn,
            fields(buyer_tax_id=BUYER_TAX, supplier_tax_id=OTHER_TAX),
            hint_id=self.buyer["id"],
        )
        self.assertEqual(meta["status"], "matched")
        self.assertEqual(updates["client_id"], str(self.buyer["id"]))
        self.assertEqual(meta["hint_id"], self.buyer["id"])
        self.assertIn("导入提示与识别结果一致", meta["reason"])

    def test_hint_alone_or_missing_does_not_assign(self):
        alone, alone_meta = cc.classify(
            self.conn,
            fields(supplier="阿里云计算有限公司", item="云服务器"),
            hint_id=self.buyer["id"],
        )
        self.assertEqual(alone_meta["status"], "unassigned")
        self.assertEqual(alone["client_id"], "")
        self.assertEqual(alone_meta["hint_id"], self.buyer["id"])
        self.assertIn("不会自动归属", alone_meta["reason"])
        kept, kept_meta = cc.classify(
            self.conn,
            fields(buyer_tax_id=BUYER_TAX, supplier_tax_id=OTHER_TAX),
            hint_id=9999,
        )
        self.assertEqual(kept_meta["status"], "matched")
        self.assertEqual(kept["client_id"], str(self.buyer["id"]))
        self.assertIn("不存在", kept_meta["reason"])

    def test_hint_does_not_resolve_two_sides(self):
        updates, meta = cc.classify(self.conn, fields(
            buyer_tax_id=BUYER_TAX,
            supplier_tax_id=SELLER_TAX,
        ), hint_id=self.buyer["id"])
        self.assertEqual(meta["status"], "conflict")
        self.assertEqual(updates["client_id"], "")
        self.assertIn("不会据此归属", meta["reason"])

    def test_unique_name_matches_when_tax_does_not_contradict(self):
        named = cc.create_client(self.conn, "North Wind", "")
        updates, meta = cc.classify(self.conn, fields(
            supplier="north   wind",
            buyer="其他公司",
        ))
        self.assertEqual(meta["status"], "matched")
        self.assertEqual(updates["client_id"], str(named["id"]))
        self.assertEqual(updates["client_name"], "North Wind")
        self.assertEqual(updates["direction"], "sale")
        self.assertIn("完全一致", meta["reason"])
        self.assertIn("没有相反", meta["reason"])

    def test_exact_name_is_not_a_substring(self):
        updates, meta = cc.classify(self.conn, fields(
            buyer="青屿科技",
            supplier="文具",
        ))
        self.assertEqual(meta["status"], "unassigned")
        self.assertEqual(updates["client_id"], "")
        self.assertEqual(meta["candidates"], [])

    def test_contrary_tax_is_only_a_candidate(self):
        updates, meta = cc.classify(self.conn, fields(
            buyer="青屿科技有限公司",
            buyer_tax_id=OTHER_TAX,
            supplier="无关商行",
            supplier_tax_id="91310000MA0NOMATCH",
        ))
        self.assertEqual(meta["status"], "ambiguous")
        self.assertEqual(updates["client_id"], "")
        self.assertEqual(updates["direction"], "")
        self.assertEqual(meta["candidates"], [{"id": self.buyer["id"], "name": "青屿科技有限公司"}])
        self.assertIn("税号矛盾", meta["reason"])
        self.assertIn("未自动归属", meta["reason"])

    def test_duplicate_names_are_not_unique_enough(self):
        cc.create_client(self.conn, "同名门店", "91310000MA0SAME0001")
        cc.create_client(self.conn, "同名门店", "91310000MA0SAME0002")
        updates, meta = cc.classify(self.conn, fields(buyer="同名门店", supplier="其他"))
        self.assertEqual(meta["status"], "ambiguous")
        self.assertEqual(updates["client_id"], "")
        self.assertEqual(len(meta["candidates"]), 2)
        self.assertIn("不够唯一", meta["reason"])

    def test_name_on_both_sides_conflicts(self):
        left = cc.create_client(self.conn, "甲公司", "")
        right = cc.create_client(self.conn, "乙公司", "")
        updates, meta = cc.classify(self.conn, fields(buyer="甲公司", supplier="乙公司"))
        self.assertEqual(meta["status"], "conflict")
        self.assertEqual(updates["client_id"], "")
        self.assertEqual([item["id"] for item in meta["candidates"]], [left["id"], right["id"]])

    def test_no_clients_keeps_document_unassigned(self):
        empty = connect()
        updates, meta = cc.classify(empty, fields(
            supplier="阿里云计算有限公司",
            item="打印纸",
        ))
        self.assertEqual(meta["status"], "unassigned")
        self.assertEqual(updates["client_id"], "")
        self.assertEqual(updates["category"], "办公采购")
        self.assertIn("尚未配置公司", meta["reason"])

    def test_saved_client_is_manual_and_not_switched(self):
        original = fields(
            client_id=str(self.seller["id"]),
            buyer="青屿科技有限公司",
            buyer_tax_id=BUYER_TAX,
            supplier="沪东文具商行",
            supplier_tax_id=SELLER_TAX,
            direction="sale",
            category="差旅交通",
            tags="手工项目",
            invoice_kind="报价单",
            item="云服务器",
        )
        snapshot = dict(original)
        updates, meta = cc.classify(self.conn, original, raw="电子发票（普通发票）\n年度订阅")
        self.assertEqual(original, snapshot)
        self.assertEqual(meta["status"], "manual")
        self.assertEqual(updates["client_id"], str(self.seller["id"]))
        self.assertEqual(updates["client_name"], "沪东文具商行")
        self.assertEqual(updates["direction"], "sale")
        self.assertEqual(updates["category"], "差旅交通")
        self.assertEqual(updates["tags"], "手工项目")
        self.assertEqual(updates["invoice_kind"], "报价单")
        self.assertIn("沿用已保存公司", meta["reason"])
        self.assertNotIn("年度订阅", updates["tags"])

    def test_saved_client_disagrees_with_tax_without_switching(self):
        updates, meta = cc.classify(self.conn, fields(
            client_id=self.seller["id"],
            buyer_tax_id=BUYER_TAX,
            supplier="外部供应商",
            supplier_tax_id=OTHER_TAX,
            direction="sale",
        ))
        self.assertEqual(meta["status"], "manual")
        self.assertEqual(updates["client_id"], str(self.seller["id"]))
        self.assertEqual(updates["client_name"], "沪东文具商行")
        self.assertIn("不会自动改派", meta["reason"])
        self.assertEqual(
            [item["id"] for item in meta["candidates"]],
            [self.seller["id"], self.buyer["id"]],
        )

    def test_input_tax_match_beats_a_stale_saved_direction(self):
        updates, meta = cc.classify(self.conn, fields(
            client_id=str(self.buyer["id"]),
            buyer_tax_id=BUYER_TAX,
            supplier_tax_id=OTHER_TAX,
            direction="sale",
        ))
        self.assertEqual(meta["status"], "manual")
        self.assertEqual(updates["direction"], "purchase")
        self.assertEqual(updates["client_id"], str(self.buyer["id"]))


class CategoryTagAndKindTest(unittest.TestCase):
    def test_new_category_is_explicit_and_cloud_wins(self):
        self.assertIn("云服务费", cc.ALLOWED_CATEGORIES)
        conn = connect()
        updates, meta = cc.classify(conn, fields(
            supplier="Aliyun International",
            item="云服务器 ECS 软件",
        ))
        self.assertEqual(updates["category"], "云服务费")
        self.assertEqual(updates["tags"], "阿里云")
        self.assertEqual(updates["client_id"], "")
        self.assertEqual(meta["status"], "unassigned")
        self.assertIn("云服务器", meta["reason"])
        self.assertIn("阿里云", meta["reason"])
        self.assertNotIn("年度订阅", updates["tags"])

    def test_annual_tag_needs_the_phrase_and_ignores_negation(self):
        conn = connect()
        present, _meta = cc.classify(conn, fields(item="云服务器", supplier="文具店"), raw="含年度订阅")
        self.assertEqual(present["tags"], "年度订阅")
        self.assertEqual(present["category"], "云服务费")
        absent, _meta = cc.classify(conn, fields(item="云服务器"), raw="非年度订阅，不含年度订阅")
        self.assertEqual(absent["tags"], "")

    def test_aliyun_buyer_is_not_a_vendor_tag(self):
        conn = connect()
        updates, _meta = cc.classify(conn, fields(
            buyer="阿里云计算有限公司",
            supplier="沪东文具商行",
            item="打印纸",
        ), raw="购买方名称：阿里云计算有限公司")
        self.assertEqual(updates["tags"], "")
        self.assertEqual(updates["category"], "办公采购")

    def test_seller_line_tags_aliyun_when_supplier_field_is_empty(self):
        conn = connect()
        updates, _meta = cc.classify(
            conn,
            fields(item="咨询"),
            raw="销售方名称：阿里云计算有限公司",
        )
        self.assertEqual(updates["tags"], "阿里云")
        self.assertEqual(updates["category"], "技术服务")

    def test_item_category_beats_other_words_in_raw(self):
        conn = connect()
        updates, meta = cc.classify(
            conn,
            fields(item="打印纸"),
            raw="备注里提到云服务器和机票，但不是本行项目",
        )
        self.assertEqual(updates["category"], "办公采购")
        self.assertIn("打印纸", meta["reason"])

    def test_multiple_categories_stay_blank(self):
        conn = connect()
        updates, meta = cc.classify(conn, fields(item="运费和机票"))
        self.assertEqual(updates["category"], "")
        self.assertIn("多个费用类别", meta["reason"])

    def test_invoice_kind_markers(self):
        conn = connect()
        samples = (
            ("电子发票（普通发票）", "invoice", "普通发票"),
            ("电子发票（增值税专用发票）", "invoice", "专用发票"),
            ("增值税电子普通发票", "invoice", "普通发票"),
            ("COMMERCIAL INVOICE\nInvoice number: 100\nBill to: Ada", "invoice", "商业发票"),
            ("PROFORMA INVOICE", "", "形式发票"),
            ("报价单", "", "报价单"),
            ("红字发票\n增值税专用发票", "credit_note", "红字发票"),
            ("CREDIT NOTE", "", "贷项通知单"),
        )
        for raw, doc_type, kind in samples:
            updates, meta = cc.classify(conn, fields(document_type=doc_type), raw=raw)
            self.assertEqual(updates["invoice_kind"], kind, raw)
            self.assertIn(kind, meta["reason"])
        conflicting, conflict_meta = cc.classify(
            conn,
            fields(document_type="invoice"),
            raw="普通发票\n增值税专用发票",
        )
        self.assertEqual(conflicting["invoice_kind"], "")
        self.assertIn("类型留空", conflict_meta["reason"])
        parsed, _meta = cc.classify(conn, fields(document_type="quotation"))
        self.assertEqual(parsed["invoice_kind"], "报价单")
        credit, _meta = cc.classify(conn, fields(document_type="credit_note"))
        self.assertEqual(credit["invoice_kind"], "贷项通知单")

    def test_peppol_kind_follows_parsed_type(self):
        conn = connect()
        raw = (
            "<Invoice>"
            "<cbc:CustomizationID>urn:cen.eu:en16931:2017#compliant#"
            "urn:fdc:peppol.eu:2017:poacc:billing:3.0</cbc:CustomizationID>"
            "</Invoice>"
        )
        invoice, _meta = cc.classify(conn, fields(document_type="invoice"), raw=raw)
        credit, _meta = cc.classify(conn, fields(document_type="credit_note"), raw=raw)
        self.assertEqual(invoice["invoice_kind"], "Peppol 发票")
        self.assertEqual(credit["invoice_kind"], "Peppol 贷项通知单")

    def test_normalize_tags(self):
        self.assertEqual(cc.normalize_tags("  阿里云， 阿里云,年度订阅 "), "阿里云, 年度订阅")
        self.assertEqual(cc.normalize_tags("Aliyun; aliyun"), "Aliyun")
        self.assertEqual(cc.normalize_tags("云 项目、年度订阅"), "云 项目, 年度订阅")
        self.assertEqual(cc.normalize_tags(" , ， "), "")
        self.assertEqual(cc.normalize_tags(None), "")
        self.assertEqual(cc.normalize_tags("x" * 41 + ",短"), "短")


class RememberRuleTest(unittest.TestCase):
    def setUp(self):
        self.conn = connect()
        self.owner = cc.create_client(self.conn, "青屿科技有限公司", BUYER_TAX)
        self.other = cc.create_client(self.conn, "另一公司", OTHER_TAX)

    def test_rule_requires_active_client_supplier_and_keyword(self):
        payload = fields(supplier="阿里云计算有限公司", supplier_tax_id=SELLER_TAX, category="云服务费", tags="项目甲")
        with self.assertRaises(ValueError):
            cc.remember_rule(self.conn, 999, payload, "云服务器")
        with self.assertRaises(ValueError):
            cc.remember_rule(self.conn, self.owner["id"], fields(), "云服务器")
        with self.assertRaises(ValueError):
            cc.remember_rule(self.conn, self.owner["id"], payload, "  ")
        with self.assertRaises(ValueError):
            cc.remember_rule(self.conn, self.owner["id"], fields(supplier="阿里云", category="不是类别"), "云服务器")

    def test_rule_overrides_evidence_only_for_that_client(self):
        saved = cc.remember_rule(self.conn, self.owner["id"], fields(
            supplier="阿里云计算有限公司",
            supplier_tax_id="91310000-ma0seller1",
            category="办公采购",
            tags="项目甲, 年度订阅",
        ), " 云服务器 ")
        again = cc.remember_rule(self.conn, self.owner["id"], fields(
            supplier="阿里云计算有限公司",
            supplier_tax_id=SELLER_TAX,
            category="差旅交通",
            tags="项目乙",
        ), "云服务器")
        self.assertEqual(saved["id"], again["id"])
        self.assertEqual(again["category"], "差旅交通")
        self.assertEqual(again["tags"], "项目乙")
        self.assertEqual(self.conn.execute("SELECT COUNT(*) FROM client_rules").fetchone()[0], 1)
        owned, owned_meta = cc.classify(self.conn, fields(
            buyer_tax_id=BUYER_TAX,
            supplier="阿里云计算有限公司",
            supplier_tax_id=SELLER_TAX,
            item="云服务器 ECS",
        ))
        self.assertEqual(owned["client_id"], str(self.owner["id"]))
        self.assertEqual(owned["direction"], "purchase")
        self.assertEqual(owned["category"], "差旅交通")
        self.assertEqual(owned["tags"], "阿里云, 项目乙")
        self.assertIn("公司规则", owned_meta["reason"])
        self.assertIn("云服务器", owned_meta["reason"])
        other, _meta = cc.classify(self.conn, fields(
            buyer_tax_id=OTHER_TAX,
            supplier="阿里云计算有限公司",
            supplier_tax_id=SELLER_TAX,
            item="云服务器 ECS",
        ))
        self.assertEqual(other["client_id"], str(self.other["id"]))
        self.assertEqual(other["category"], "云服务费")
        self.assertNotIn("项目乙", other["tags"])

    def test_rule_misses_when_keyword_or_supplier_differs(self):
        cc.remember_rule(self.conn, self.owner["id"], fields(
            supplier="阿里云计算有限公司",
            supplier_tax_id=SELLER_TAX,
            category="差旅交通",
            tags="项目乙",
        ), "云服务器")
        wrong_item, _meta = cc.classify(self.conn, fields(
            buyer_tax_id=BUYER_TAX,
            supplier="阿里云计算有限公司",
            supplier_tax_id=SELLER_TAX,
            item="打印纸",
        ), raw="正文另有云服务器")
        self.assertEqual(wrong_item["category"], "办公采购")
        self.assertNotIn("项目乙", wrong_item["tags"])
        wrong_supplier, _meta = cc.classify(self.conn, fields(
            buyer_tax_id=BUYER_TAX,
            supplier="别的供应商",
            supplier_tax_id="91310000MA0VENDOR2",
            item="云服务器",
        ))
        self.assertEqual(wrong_supplier["category"], "云服务费")
        self.assertEqual(wrong_supplier["tags"], "")


if __name__ == "__main__":
    unittest.main()
