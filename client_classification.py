"""Assign one client ledger to an invoice and apply its supplier and item rules.

The caller supplies extracted party data on import and a previously confirmed
client ID on manual review. Project tags never affect the invoice amount.
"""

from __future__ import annotations

import re
import sqlite3
import unicodedata
from datetime import datetime, timezone

__all__ = [
    "ALLOWED_CATEGORIES",
    "CATEGORY_RULES",
    "FIELD_UPDATE_KEYS",
    "INVOICE_KINDS",
    "classify",
    "create_client",
    "delete_client",
    "discover_parties",
    "init_schema",
    "list_clients",
    "move_client_rules",
    "normalize_tags",
    "party_sides",
    "remember_rule",
    "set_client_active",
    "update_client",
]

ALLOWED_CATEGORIES = ("办公采购", "物流运输", "技术服务", "差旅交通", "其他", "云服务费")

FIELD_UPDATE_KEYS = (
    "client_id",
    "client_name",
    "direction",
    "invoice_kind",
    "tags",
    "category",
)

INVOICE_KINDS = (
    "普通发票",
    "专用发票",
    "数电发票",
    "商业发票",
    "形式发票",
    "报价单",
    "红字发票",
    "贷项通知单",
    "Peppol 发票",
    "Peppol 贷项通知单",
)

_KIND_ORDINARY = "普通发票"
_KIND_SPECIAL = "专用发票"
_KIND_COMMERCIAL = "商业发票"
_KIND_PROFORMA = "形式发票"
_KIND_QUOTE = "报价单"
_KIND_RED = "红字发票"
_KIND_CREDIT = "贷项通知单"
_KIND_PEPPOL = "Peppol 发票"
_KIND_PEPPOL_CREDIT = "Peppol 贷项通知单"
_KNOWN_KINDS = frozenset(INVOICE_KINDS)

_TAG_ALIYUN = "阿里云"
_TAG_ANNUAL = "年度订阅"

# Item text is searched in this order. The cloud label is not one of these;
# it is applied first and wins even when a generic word also hits.
CATEGORY_RULES = (
    ("办公采购", ("打印纸", "复印纸", "文具", "耗材", "硒鼓", "墨盒", "办公")),
    ("物流运输", ("运费", "快递", "货运", "物流", "运输")),
    ("技术服务", ("软件", "系统维护", "咨询", "技术")),
    ("差旅交通", ("机票", "住宿", "差旅", "高铁", "铁路")),
)

_TYPE_ALIASES = {
    "invoice": "invoice",
    "credit": "credit_note",
    "creditnote": "credit_note",
    "credit_note": "credit_note",
    "quote": "quote",
    "quotation": "quote",
    "proforma": "proforma",
    "proformainvoice": "proforma",
}

_MAX_SCAN = 200_000
_MAX_NAME = 80
_MAX_KEYWORD = 80
_MAX_TAG = 40
_MAX_TAGS = 20

_TAX_STRIP = re.compile(r"[\s\-_./]+")
_TAG_SPLIT = re.compile(r"[,，;；、|\n]+")
_RE_PROFORMA = re.compile(r"形式发票|\bpro\s*-?\s*forma\b", re.IGNORECASE)
_RE_QUOTE = re.compile(r"报价单|\bquotation\b|\bquote\b|\bestimate\b", re.IGNORECASE)
_RE_CREDIT_EN = re.compile(r"\bcredit\s+(?:note|memo|invoice)\b", re.IGNORECASE)
_RE_RED = re.compile(r"红字发票|负数发票|红字电子|红字数电")
_RE_SPECIAL = re.compile(r"增值税专用发票|专用发票")
_RE_ORDINARY = re.compile(r"普通发票")
_RE_COMMERCIAL = re.compile(r"\bcommercial\s+invoice\b", re.IGNORECASE)
_RE_EN_INVOICE = re.compile(r"\binvoice\b", re.IGNORECASE)
_RE_EN_PARTY = re.compile(
    r"\bbill(?:ed)?\s+to\b|\bsold\s+to\b|\binvoice\s+(?:number|no)\b",
    re.IGNORECASE,
)
_RE_CJK = re.compile(r"[\u4e00-\u9fff]")
_RE_FAPIAO = re.compile(r"发票|增值税")
_RE_PEPPOL = re.compile(r"peppol", re.IGNORECASE)
_RE_ALIYUN = re.compile(r"阿里云|aliyun|alibaba\s*cloud", re.IGNORECASE)
_RE_ALIYUN_SELLER = re.compile(
    r"(?:销售方(?:名称)?|销方(?:名称)?|供应商(?:名称)?|supplier|vendor|seller)"
    r"[^\n]{0,80}?"
    r"(?:阿里云|aliyun|alibaba\s*cloud)",
    re.IGNORECASE,
)
_RE_ANNUAL = re.compile(r"年度订阅")


def _text(value) -> str:
    if value is None:
        return ""
    if isinstance(value, bytes):
        return value.decode("utf-8", "replace")
    return str(value)


def _scan_text(raw) -> str:
    return _text(raw)[:_MAX_SCAN]


def _display_name(value) -> str:
    collapsed = re.sub(r"\s+", " ", unicodedata.normalize("NFKC", _text(value))).strip()
    return collapsed


def _norm_name(value) -> str:
    return _display_name(value).casefold()


def _normalize_tax_id(value) -> str:
    token = unicodedata.normalize("NFKC", _text(value))
    return _TAX_STRIP.sub("", token).upper()


def _parse_id(value):
    if isinstance(value, bool) or value is None:
        return None
    if isinstance(value, int):
        return value if value > 0 else None
    text = _text(value).strip()
    if not re.fullmatch(r"\d+", text):
        return None
    number = int(text)
    return number if number > 0 else None


def _canonical_type(value) -> str:
    key = re.sub(r"[\s_-]+", "", _text(value).strip().lower())
    return _TYPE_ALIASES.get(key, "")


def _allowed_category(value) -> str:
    text = _text(value).strip()
    if text in ALLOWED_CATEGORIES:
        return text
    return ""


def _now() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def _unique_clients(clients):
    seen = set()
    chosen = []
    for client in clients:
        if not client or client["id"] in seen:
            continue
        seen.add(client["id"])
        chosen.append(client)
    return chosen


def _public_client(row) -> dict:
    return {"id": int(row[0]), "name": str(row[1] or ""), "tax_id": str(row[2] or "")}


def normalize_tags(value) -> str:
    """Split, trim, and de-duplicate tags. The result is comma-space separated."""
    seen = set()
    tags = []
    for part in _TAG_SPLIT.split(unicodedata.normalize("NFKC", _text(value))):
        tag = re.sub(r"\s+", " ", part).strip()
        if not tag or len(tag) > _MAX_TAG:
            continue
        key = tag.casefold()
        if key in seen:
            continue
        seen.add(key)
        tags.append(tag)
        if len(tags) >= _MAX_TAGS:
            break
    return ", ".join(tags)


def init_schema(c) -> None:
    """Create client and client-rule tables. Does not read or write documents."""
    c.execute(
        """CREATE TABLE IF NOT EXISTS clients (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            tax_id TEXT NOT NULL DEFAULT '',
            created TEXT NOT NULL
        )"""
    )
    c.execute(
        """CREATE TABLE IF NOT EXISTS client_rules (
            id INTEGER PRIMARY KEY,
            client_id INTEGER NOT NULL,
            supplier_name TEXT NOT NULL DEFAULT '',
            supplier_tax_id TEXT NOT NULL DEFAULT '',
            keyword TEXT NOT NULL,
            category TEXT NOT NULL DEFAULT '',
            tags TEXT NOT NULL DEFAULT '',
            created TEXT NOT NULL
        )"""
    )
    c.execute(
        "CREATE INDEX IF NOT EXISTS idx_client_rules_client ON client_rules(client_id)"
    )
    rule_columns = {row[1] for row in c.execute("PRAGMA table_info(client_rules)")}
    if "enabled" not in rule_columns:
        c.execute("ALTER TABLE client_rules ADD COLUMN enabled INTEGER NOT NULL DEFAULT 1")
    # Blank tax ids stay allowed: several name-only clients can coexist.
    c.execute(
        """CREATE UNIQUE INDEX IF NOT EXISTS idx_clients_tax_id
           ON clients(tax_id) WHERE tax_id <> ''"""
    )
    columns = {row[1] for row in c.execute("PRAGMA table_info(clients)")}
    if "active" not in columns:
        c.execute("ALTER TABLE clients ADD COLUMN active INTEGER NOT NULL DEFAULT 1")


def list_clients(c, include_inactive=False) -> list:
    """Active clients by default. ``include_inactive`` adds an ``active`` flag to every entry."""
    if not include_inactive:
        rows = c.execute("SELECT id, name, tax_id FROM clients WHERE active=1 ORDER BY id").fetchall()
        return [_public_client(row) for row in rows]
    rows = c.execute("SELECT id, name, tax_id, active FROM clients ORDER BY id").fetchall()
    return [{**_public_client(row), "active": bool(row[3])} for row in rows]


def _load_clients(c) -> list:
    loaded = []
    for client in list_clients(c):
        loaded.append({
            "id": client["id"],
            "name": client["name"],
            "tax_id": _normalize_tax_id(client["tax_id"]),
        })
    return loaded


def _checked_identity(c, name, tax_id, own_id=None) -> tuple[str, str]:
    display = _display_name(name)
    if not display:
        raise ValueError("client name is required")
    if len(display) > _MAX_NAME:
        raise ValueError("client name is too long")
    tax = _normalize_tax_id(tax_id)
    if tax and not re.fullmatch(r"[A-Z0-9]{8,30}", tax):
        raise ValueError("tax id must be 8 to 30 letters or digits")
    folded = _norm_name(display)
    for row in c.execute("SELECT id, name, tax_id FROM clients"):
        if own_id is not None and int(row[0]) == own_id:
            continue
        existing_tax = _normalize_tax_id(row[2])
        if tax and existing_tax == tax:
            raise ValueError("client tax id already exists")
        if not tax and not existing_tax and _norm_name(row[1]) == folded:
            raise ValueError("client name already exists")
    return display, tax


def _client_row(c, client_id):
    parsed = _parse_id(client_id)
    row = None if parsed is None else c.execute(
        "SELECT id, name, tax_id, active FROM clients WHERE id=?", (parsed,),
    ).fetchone()
    if row is None:
        raise ValueError("client does not exist")
    return row


def create_client(c, name, tax_id) -> dict:
    display, tax = _checked_identity(c, name, tax_id)
    try:
        cursor = c.execute(
            "INSERT INTO clients(name, tax_id, created) VALUES (?, ?, ?)",
            (display, tax, _now()),
        )
    except sqlite3.IntegrityError as exc:
        raise ValueError("client tax id already exists") from exc
    return {"id": int(cursor.lastrowid), "name": display, "tax_id": tax}


def update_client(c, client_id, name, tax_id) -> dict:
    row = _client_row(c, client_id)
    display, tax = _checked_identity(c, name, tax_id, own_id=int(row[0]))
    try:
        c.execute("UPDATE clients SET name=?, tax_id=? WHERE id=?", (display, tax, int(row[0])))
    except sqlite3.IntegrityError as exc:
        raise ValueError("client tax id already exists") from exc
    return {"id": int(row[0]), "name": display, "tax_id": tax, "active": bool(row[3])}


def set_client_active(c, client_id, active) -> dict:
    row = _client_row(c, client_id)
    c.execute("UPDATE clients SET active=? WHERE id=?", (1 if active else 0, int(row[0])))
    return {**_public_client(row), "active": bool(active)}


def move_client_rules(c, source_id, target_id) -> None:
    c.execute("UPDATE client_rules SET client_id=? WHERE client_id=?", (int(target_id), int(source_id)))


def delete_client(c, client_id) -> None:
    """Remove the client and its rules. The caller checks that no document references it."""
    row = _client_row(c, client_id)
    c.execute("DELETE FROM client_rules WHERE client_id=?", (int(row[0]),))
    c.execute("DELETE FROM clients WHERE id=?", (int(row[0]),))


def party_sides(c, client_id, fields) -> tuple[bool, bool]:
    """Whether the client's name or tax id appears as buyer and as seller on the invoice."""
    row = _client_row(c, client_id)
    client = {"id": int(row[0]), "name": str(row[1] or ""), "tax_id": _normalize_tax_id(row[2])}
    return _side_flags(client, fields)


def _party_key(name, tax) -> str:
    if tax:
        return "tax:" + tax
    folded = _norm_name(name)
    return "name:" + folded if len(folded) >= 2 else ""


def _catalog_owner(clients, name, tax):
    """The one active client this party identifies, or None when absent or not unique."""
    hits = _party_hits(clients, tax, _norm_name(name))
    return hits["firm"]


def discover_parties(c, docs) -> list:
    """Group buyers and sellers of unassigned invoices into client candidates.

    ``docs`` holds dicts with ``id``, ``revision``, ``status`` and ``fields``.
    A party already in the active catalog carries its ``client_id``. An invoice
    whose other side is a different catalog client carries a note and needs an
    explicit opt-in. An invoice whose two sides are one company is locked.
    """
    clients = _load_clients(c)
    groups = {}
    for doc in docs:
        fields = doc.get("fields") or {}
        sides = {
            "buyer": (_display_name(fields.get("buyer")), _normalize_tax_id(fields.get("buyer_tax_id"))),
            "seller": (_display_name(fields.get("supplier")), _normalize_tax_id(fields.get("supplier_tax_id"))),
        }
        keys = {role: _party_key(*party) for role, party in sides.items()}
        owners = {role: _catalog_owner(clients, *party) for role, party in sides.items()}
        for role, (name, tax) in sides.items():
            key = keys[role]
            if not key:
                continue
            other_role = "seller" if role == "buyer" else "buyer"
            owner = owners[role]
            other_owner = owners[other_role]
            note, locked = "", False
            if keys[other_role] == key or (owner and other_owner and owner["id"] == other_owner["id"]):
                note, locked = "购买方和销售方是同一家公司", True
            elif other_owner and (not owner or other_owner["id"] != owner["id"]):
                note = f"另一方也是公司「{other_owner['name']}」，勾选后归入这一方"
            group = groups.setdefault(key, {"names": {}, "tax_id": tax, "owner": owner, "docs": []})
            if name:
                group["names"][name] = group["names"].get(name, 0) + 1
            group["docs"].append({
                "id": int(doc["id"]),
                "revision": int(doc.get("revision") or 0),
                "status": str(doc.get("status") or ""),
                "role": role,
                "number": _text(fields.get("number")),
                "supplier": _text(fields.get("supplier")),
                "buyer": _text(fields.get("buyer")),
                "date": _text(fields.get("date")),
                "total": _text(fields.get("total")),
                "currency": _text(fields.get("currency")),
                "note": note,
                "locked": locked,
            })
    # A name-only party joins the single tax-id group printed with that name.
    for key in [k for k in groups if k.startswith("name:")]:
        folded = key[len("name:"):]
        homes = [k for k, g in groups.items() if k.startswith("tax:")
                 and any(_norm_name(n) == folded for n in g["names"])]
        if len(homes) == 1:
            home = groups[homes[0]]
            moved = groups.pop(key)
            home["docs"].extend(moved["docs"])
            for n, count in moved["names"].items():
                home["names"][n] = home["names"].get(n, 0) + count
            home["owner"] = home["owner"] or moved["owner"]
    candidates = []
    for key, group in groups.items():
        names = sorted(group["names"].items(), key=lambda item: (-item[1], item[0]))
        owner = group["owner"]
        docs_sorted = sorted(group["docs"], key=lambda d: (d["role"] != "buyer", -d["id"]))
        candidates.append({
            "key": key,
            "name": owner["name"] if owner else (names[0][0] if names else ""),
            "tax_id": group["tax_id"] or (owner["tax_id"] if owner else ""),
            "client_id": owner["id"] if owner else None,
            "buyer_count": sum(1 for d in docs_sorted if d["role"] == "buyer"),
            "seller_count": sum(1 for d in docs_sorted if d["role"] == "seller"),
            "docs": docs_sorted,
        })
    candidates.sort(key=lambda item: (
        item["client_id"] is None, -item["buyer_count"], -item["seller_count"], item["name"],
    ))
    return candidates


def _find_client(clients, client_id):
    for client in clients:
        if client["id"] == client_id:
            return client
    return None


def _party_hits(clients, party_tax, party_name) -> dict:
    tax_hits = [client for client in clients if party_tax and client["tax_id"] == party_tax]
    found = {
        "firm": None,
        "how": "",
        "tax_hits": tax_hits,
        "name_hits": [],
        "contrary": [],
        "duplicate_tax": len(tax_hits) > 1,
    }
    if len(tax_hits) == 1:
        other_names = [client for client in clients if client["id"] != tax_hits[0]["id"]
                       and party_name and _norm_name(client["name"]) == party_name]
        if other_names and _norm_name(tax_hits[0]["name"]) != party_name:
            found["contrary"] = other_names
            found["how"] = "tax_name_conflict"
            return found
        found["firm"] = tax_hits[0]
        found["how"] = "tax"
        return found
    if found["duplicate_tax"]:
        found["how"] = "tax"
        return found
    if len(party_name) < 2:
        return found
    for client in clients:
        if _norm_name(client["name"]) != party_name:
            continue
        if client["tax_id"] and party_tax and client["tax_id"] != party_tax:
            found["contrary"].append(client)
        else:
            found["name_hits"].append(client)
    if len(found["name_hits"]) == 1 and not found["contrary"]:
        found["firm"] = found["name_hits"][0]
        found["how"] = "name"
    elif found["name_hits"] or found["contrary"]:
        found["how"] = "name"
    return found


def _quoted_names(clients) -> str:
    return "、".join(f"「{client['name']}」" for client in clients)


def _identify(clients, fields) -> dict:
    buyer = _party_hits(
        clients,
        _normalize_tax_id(fields.get("buyer_tax_id")),
        _norm_name(fields.get("buyer")),
    )
    seller = _party_hits(
        clients,
        _normalize_tax_id(fields.get("supplier_tax_id")),
        _norm_name(fields.get("supplier")),
    )
    decision = {
        "status": "unassigned",
        "client": None,
        "direction": "",
        "candidates": [],
        "reasons": [],
    }
    if not clients:
        decision["reasons"].append("尚未配置公司，单据保持未归属。")
        return decision
    if any(side["how"] == "tax_name_conflict" for side in (buyer, seller)):
        decision["status"] = "conflict"
        decision["candidates"] = _unique_clients([
            client for side in (buyer, seller) for key in ("tax_hits", "contrary", "name_hits")
            for client in side[key]
        ])
        decision["reasons"].append("同一方的名称和税号分别对应不同公司，请核对原件并确认归属。")
        return decision
    if buyer["duplicate_tax"] or seller["duplicate_tax"]:
        decision["status"] = "ambiguous"
        decision["candidates"] = _unique_clients(buyer["tax_hits"] + seller["tax_hits"])
        decision["reasons"].append("同一税号对应多家公司，只列出候选，未自动归属。")
        return decision
    buyer_firm = buyer["firm"]
    seller_firm = seller["firm"]
    if buyer_firm and seller_firm:
        decision["status"] = "conflict"
        decision["candidates"] = _unique_clients([buyer_firm, seller_firm])
        if buyer_firm["id"] == seller_firm["id"]:
            decision["reasons"].append(
                f"购买方和销售方都指向公司「{buyer_firm['name']}」，购销方向冲突，需要人工确认。"
            )
        else:
            decision["reasons"].append(
                "购买方和销售方对应不同公司，不会拆分或重复入账，需要人工确认。"
            )
        return decision
    firm = None
    side = ""
    how = ""
    other_contrary = []
    if buyer_firm and not seller_firm:
        firm, side, how = buyer_firm, "purchase", buyer["how"]
        other_contrary = seller["contrary"]
    elif seller_firm and not buyer_firm:
        firm, side, how = seller_firm, "sale", seller["how"]
        other_contrary = buyer["contrary"]
    if firm is not None:
        decision["status"] = "matched"
        decision["client"] = firm
        decision["direction"] = side
        decision["candidates"] = [firm]
        if how == "tax" and side == "purchase":
            decision["reasons"].append(
                f"购买方纳税人识别号与公司「{firm['name']}」一致，方向为采购。"
            )
        elif how == "tax":
            decision["reasons"].append(
                f"销售方纳税人识别号与公司「{firm['name']}」一致，方向为销售。"
            )
        elif side == "purchase":
            decision["reasons"].append(
                f"购买方名称与公司「{firm['name']}」完全一致，且没有相反的税号证据，方向为采购。"
            )
        else:
            decision["reasons"].append(
                f"销售方名称与公司「{firm['name']}」完全一致，且没有相反的税号证据，方向为销售。"
            )
        if other_contrary:
            decision["reasons"].append(
                f"另一侧名称虽与公司{_quoted_names(other_contrary)}一致，但税号矛盾，已忽略。"
            )
        return decision
    explained = _unique_clients(
        buyer["name_hits"] + buyer["contrary"] + seller["name_hits"] + seller["contrary"]
    )
    if explained:
        decision["status"] = "ambiguous"
        decision["candidates"] = explained
        contrary = _unique_clients(buyer["contrary"] + seller["contrary"])
        if contrary:
            decision["reasons"].append(
                f"名称与公司{_quoted_names(contrary)}一致，但单据税号与公司税号矛盾，只列为候选，未自动归属。"
            )
        if len(buyer["name_hits"]) > 1 or len(seller["name_hits"]) > 1:
            decision["reasons"].append("名称命中多家公司，不够唯一，只列为候选，未自动归属。")
        elif not contrary:
            decision["reasons"].append("名称不足以唯一归属，只列为候选。")
        return decision
    decision["reasons"].append("没有与已配置公司一致的税号或名称，单据保持未归属。")
    return decision


def _apply_hint(decision, clients, hint) -> None:
    if hint is None:
        return
    hint_client = _find_client(clients, hint)
    identified = decision["client"]
    if identified is not None and hint_client is None:
        decision["reasons"].append("导入提示的公司不存在，已忽略。")
        return
    if identified is not None and identified["id"] != hint:
        decision["candidates"] = _unique_clients([identified, hint_client])
        decision["client"] = None
        decision["direction"] = ""
        decision["status"] = "conflict"
        decision["reasons"].append("识别公司与导入提示不一致，需要人工确认，不会自动改派。")
        return
    if identified is not None and identified["id"] == hint:
        decision["reasons"].append("导入提示与识别结果一致。")
        return
    if hint_client is None:
        decision["reasons"].append("导入提示的公司不存在，不会据此归属。")
        return
    if decision["status"] == "conflict":
        decision["reasons"].append("导入提示不能自动化解冲突，不会据此归属。")
        return
    decision["reasons"].append("导入提示不是税号或名称证据，不会自动归属。")


def _side_flags(client, fields) -> tuple[bool, bool]:
    tax = client["tax_id"]
    name = _norm_name(client["name"])
    buyer_tax = _normalize_tax_id(fields.get("buyer_tax_id"))
    seller_tax = _normalize_tax_id(fields.get("supplier_tax_id"))
    buyer_name = _norm_name(fields.get("buyer"))
    seller_name = _norm_name(fields.get("supplier"))

    def hits(party_tax, party_name) -> bool:
        if tax and party_tax and tax == party_tax:
            return True
        if name and party_name and name == party_name:
            if tax and party_tax and tax != party_tax:
                return False
            return True
        return False

    return hits(buyer_tax, buyer_name), hits(seller_tax, seller_name)


def _apply_saved(decision, clients, fields) -> None:
    saved_id = _parse_id(fields.get("client_id"))
    if saved_id is None:
        if _text(fields.get("client_id")).strip():
            decision["reasons"].append("单据上的公司编号无法识别，已按自动识别处理。")
        return
    saved = _find_client(clients, saved_id)
    if saved is None:
        decision["reasons"].append("单据上的公司编号不存在，已按自动识别处理。")
        return
    evidence = decision["client"]
    decision["client"] = saved
    decision["status"] = "manual"
    if evidence is not None and evidence["id"] != saved["id"]:
        decision["candidates"] = _unique_clients([saved, evidence])
        decision["reasons"].append(
            f"保留已保存公司「{saved['name']}」，识别到的「{evidence['name']}」不会自动改派。"
        )
    else:
        rest = [client for client in decision["candidates"] if client["id"] != saved["id"]]
        decision["candidates"] = _unique_clients([saved, *rest])
        decision["reasons"].append(f"沿用已保存公司「{saved['name']}」。")
    as_buyer, as_seller = _side_flags(saved, fields)
    if as_buyer and not as_seller:
        decision["direction"] = "purchase"
    elif as_seller and not as_buyer:
        decision["direction"] = "sale"
    else:
        incoming = _text(fields.get("direction")).strip()
        decision["direction"] = incoming if incoming in {"purchase", "sale"} else ""


def _chinese_fapiao(text: str) -> bool:
    return _RE_FAPIAO.search(text) is not None


def _english_commercial(text: str) -> bool:
    if _RE_CJK.search(text) or _chinese_fapiao(text):
        return False
    return _RE_EN_INVOICE.search(text) is not None and _RE_EN_PARTY.search(text) is not None


def _invoice_kind(fields, raw) -> tuple[str, str]:
    text = _scan_text(raw)
    source = " ".join((
        _text(fields.get("source")),
        _text(fields.get("format")),
        _text(fields.get("format_id")),
        text,
    ))
    doc_type = _canonical_type(fields.get("document_type"))
    special = _RE_SPECIAL.search(text) is not None
    ordinary = _RE_ORDINARY.search(text) is not None
    if special and ordinary:
        return "", "票据类型同时出现专用发票和普通发票标记，类型留空。"
    if doc_type == "proforma" or _RE_PROFORMA.search(text):
        return _KIND_PROFORMA, "票据类型为形式发票。"
    if doc_type == "quote" or _RE_QUOTE.search(text):
        return _KIND_QUOTE, "票据类型为报价单。"
    peppol = _RE_PEPPOL.search(source) is not None
    red = _RE_RED.search(text) is not None
    credit_en = _RE_CREDIT_EN.search(text) is not None
    if peppol and not _chinese_fapiao(text):
        if doc_type == "credit_note" or red or credit_en:
            return _KIND_PEPPOL_CREDIT, "票据类型为 Peppol 贷项通知单。"
        return _KIND_PEPPOL, "票据类型为 Peppol 发票。"
    if red:
        return _KIND_RED, "票据类型为红字发票。"
    cn_xml = bool(re.search(r"<(?:[\w.-]+:)?EInvoice(?:\s|>)", text) and "EInvoiceData" in text)
    if cn_xml and doc_type == "credit_note":
        return _KIND_RED, "数电发票原件标记为红字。"
    if credit_en or doc_type == "credit_note":
        return _KIND_CREDIT, "票据类型为贷项通知单。"
    if special:
        return _KIND_SPECIAL, "票据类型为专用发票。"
    if ordinary:
        return _KIND_ORDINARY, "票据类型为普通发票。"
    if cn_xml and doc_type == "invoice":
        return "数电发票", "根据数电发票 XML 识别，票面未注明专用或普通。"
    if _RE_COMMERCIAL.search(text) and not _chinese_fapiao(text):
        return _KIND_COMMERCIAL, "票据类型为商业发票。"
    if doc_type == "invoice" and _english_commercial(text):
        return _KIND_COMMERCIAL, "票据类型为商业发票。"
    incoming = _text(fields.get("invoice_kind")).strip()
    if incoming in _KNOWN_KINDS:
        return incoming, ""
    return "", ""


def _category_source(fields, raw) -> str:
    item = _text(fields.get("item")).strip()
    if item:
        return item
    return _scan_text(raw)


def _category_evidence(fields, raw) -> tuple[str, str]:
    """Cloud evidence wins. Generic rules match one category or stay blank."""
    source = _category_source(fields, raw)
    if not source.strip():
        return "", ""
    cloud = re.search(r"云服务器|云计算服务|\b(?:cloud hosting|cloud computing|cloud servers?|elastic compute service)\b",
                      source, re.IGNORECASE)
    if cloud:
        return "云服务费", f"依据「{cloud[0]}」归类为云服务费。"
    hits = []
    for category, words in CATEGORY_RULES:
        for word in words:
            if word in source:
                hits.append((category, word))
                break
    found = {category for category, _word in hits}
    if len(found) == 1:
        category, word = next(hit for hit in hits if hit[0] in found)
        return category, f"依据「{word}」归类为{category}。"
    if len(found) > 1:
        return "", "同时匹配多个费用类别，类别留空。"
    return "", ""


def _has_annual(text: str) -> bool:
    for match in _RE_ANNUAL.finditer(text):
        prefix = text[max(0, match.start() - 2):match.start()]
        if "非" in prefix or "不" in prefix:
            continue
        return True
    return False


def _evidence_tags(fields, raw) -> tuple[list[str], list[str]]:
    tags = []
    reasons = []
    supplier = _text(fields.get("supplier"))
    if _RE_ALIYUN.search(supplier) or _RE_ALIYUN_SELLER.search(_scan_text(raw)):
        tags.append(_TAG_ALIYUN)
        reasons.append("供应商名称含阿里云，记入标签「阿里云」。")
    if _has_annual(_text(fields.get("item")) + "\n" + _scan_text(raw)):
        tags.append(_TAG_ANNUAL)
        reasons.append("正文含「年度订阅」，记入标签。")
    return tags, reasons


def _rules_for(c, client_id, *, include_disabled=False) -> list:
    rows = c.execute(
        """SELECT id, client_id, supplier_name, supplier_tax_id, keyword, category, tags
           FROM client_rules WHERE client_id=? AND (enabled=1 OR ?) ORDER BY id""",
        (int(client_id), include_disabled),
    ).fetchall()
    found = []
    for row in rows:
        found.append({
            "id": int(row[0]),
            "client_id": int(row[1]),
            "supplier_name": str(row[2] or ""),
            "supplier_tax_id": _normalize_tax_id(row[3]),
            "keyword": str(row[4] or ""),
            "category": str(row[5] or ""),
            "tags": str(row[6] or ""),
        })
    return found


def rule_matches(rule, fields) -> bool:
    if rule["supplier_tax_id"]:
        if _normalize_tax_id(fields.get("supplier_tax_id")) != rule["supplier_tax_id"]:
            return False
    elif rule["supplier_name"]:
        if _norm_name(fields.get("supplier")) != _norm_name(rule["supplier_name"]):
            return False
    else:
        return False
    needle = unicodedata.normalize("NFKC", rule["keyword"]).strip().casefold()
    haystack = unicodedata.normalize("NFKC", _text(fields.get("item"))).casefold()
    return bool(needle) and needle in haystack


def _apply_rules(c, client_id, fields) -> tuple[str, str, str]:
    if not client_id:
        return "", "", ""
    matched = [rule for rule in _rules_for(c, client_id) if rule_matches(rule, fields)]
    if not matched:
        return "", "", ""
    longest = max(len(rule["keyword"]) for rule in matched)
    top = [rule for rule in matched if len(rule["keyword"]) == longest]
    categories = {rule["category"] for rule in top if rule["category"]}
    if len(categories) > 1:
        return "", "", "同一关键词长度的公司规则类别冲突，未采用规则。"
    category = next(iter(categories)) if categories else ""
    tags = normalize_tags(",".join(rule["tags"] for rule in top))
    sample = top[-1]
    who = sample["supplier_name"] or sample["supplier_tax_id"]
    detail = f"命中公司规则：供应商「{who}」，关键词「{sample['keyword']}」。"
    if category:
        detail += f"类别采用「{category}」。"
    if tags:
        detail += f"标签采用「{tags}」。"
    if not category and not tags:
        return "", "", ""
    return category, tags, detail


def _resolve_category(status, fields, raw, rule_category, rule_reason, evidence_category, evidence_reason):
    if status == "manual":
        kept = _allowed_category(fields.get("category"))
        if kept:
            return kept, "沿用已保存类别。"
    if rule_category:
        return rule_category, rule_reason
    if evidence_category:
        return evidence_category, evidence_reason
    if rule_reason and not rule_category:
        return "", rule_reason
    kept = _allowed_category(fields.get("category"))
    if kept:
        return kept, ""
    return "", evidence_reason


def _resolve_tags(status, fields, evidence, rule_tags) -> tuple[str, bool]:
    incoming = normalize_tags(fields.get("tags"))
    if status == "manual" and incoming:
        return incoming, True
    return normalize_tags(",".join([*evidence, rule_tags, incoming])), False


def _resolve_kind(status, fields, raw) -> tuple[str, str]:
    detected, reason = _invoice_kind(fields, raw)
    if status == "manual":
        kept = _text(fields.get("invoice_kind")).strip()
        if kept in _KNOWN_KINDS:
            return kept, "沿用已保存票据类型。"
    return detected, reason


def classify(c, fields, raw="", hint_id=None):
    """Return ``(field updates, classification)``.

    Field updates always contain ``client_id``, ``client_name``, ``direction``,
    ``invoice_kind``, ``tags``, and ``category``. ``client_id`` is a decimal
    string or ``''``. Classification status is ``matched``, ``unassigned``,
    ``ambiguous``, ``conflict``, or ``manual``. ``hint_id`` is included only
    when the caller passed a positive id. A hint never replaces an identified
    client.
    """
    if not isinstance(fields, dict):
        raise TypeError("fields must be a dict")
    clients = _load_clients(c)
    hint = _parse_id(hint_id)
    decision = _identify(clients, fields)
    _apply_hint(decision, clients, hint)
    _apply_saved(decision, clients, fields)
    status = decision["status"]
    client = decision["client"]
    rule_category, rule_tags, rule_reason = ("", "", "")
    if client is not None and status in {"matched", "manual"}:
        rule_category, rule_tags, rule_reason = _apply_rules(c, client["id"], fields)
    evidence_category, evidence_reason = _category_evidence(fields, raw)
    category, category_reason = _resolve_category(
        status, fields, raw, rule_category, rule_reason, evidence_category, evidence_reason,
    )
    evidence_tag_list, tag_reasons = _evidence_tags(fields, raw)
    tags, kept_tags = _resolve_tags(status, fields, evidence_tag_list, rule_tags)
    kind, kind_reason = _resolve_kind(status, fields, raw)
    reasons = list(decision["reasons"])
    if category_reason:
        reasons.append(category_reason)
    if kept_tags:
        reasons.append("沿用已保存标签。")
    else:
        reasons.extend(tag_reasons)
        if rule_reason and rule_reason not in reasons and (rule_tags or rule_category):
            if rule_reason != category_reason:
                reasons.append(rule_reason)
    if kind_reason:
        reasons.append(kind_reason)
    updates = {
        "client_id": str(client["id"]) if client is not None else "",
        "client_name": client["name"] if client is not None else "",
        "direction": decision["direction"] if decision["direction"] in {"purchase", "sale"} else "",
        "invoice_kind": kind,
        "tags": tags,
        "category": category,
    }
    meta = {
        "status": status,
        "reason": "；".join(part for part in reasons if part) or "未归属。",
        "candidates": [{"id": item["id"], "name": item["name"]} for item in decision["candidates"]],
    }
    if hint is not None:
        meta["hint_id"] = hint
    return updates, meta


def _same_rule(rule, client_id, tax, supplier_name, keyword) -> bool:
    if rule["client_id"] != client_id:
        return False
    if rule["keyword"].casefold() != keyword.casefold():
        return False
    if tax or rule["supplier_tax_id"]:
        return rule["supplier_tax_id"] == tax
    return _norm_name(rule["supplier_name"]) == _norm_name(supplier_name)


def remember_rule(c, client_id, fields, keyword) -> dict:
    """Store one opted-in supplier + item-keyword rule for an existing client.

    The caller must already have checked the reviewer opt-in. Category and tags
    are whatever the reviewer corrected; both may be empty.
    """
    if isinstance(client_id, bool):
        raise ValueError("client does not exist")
    parsed = _parse_id(client_id)
    if parsed is None or _find_client(_load_clients(c), parsed) is None:
        raise ValueError("client does not exist")
    if not isinstance(fields, dict):
        raise TypeError("fields must be a dict")
    cleaned_keyword = _display_name(keyword)
    if not cleaned_keyword:
        raise ValueError("item keyword is required")
    if len(cleaned_keyword) > _MAX_KEYWORD:
        raise ValueError("item keyword is too long")
    supplier_name = _display_name(fields.get("supplier"))
    supplier_tax = _normalize_tax_id(fields.get("supplier_tax_id"))
    if supplier_tax and not re.fullmatch(r"[A-Z0-9]{8,30}", supplier_tax):
        raise ValueError("supplier tax id must be 8 to 30 letters or digits")
    if not supplier_tax and not supplier_name:
        raise ValueError("supplier identity is required")
    category_text = _text(fields.get("category")).strip()
    if category_text and category_text not in ALLOWED_CATEGORIES:
        raise ValueError("unknown expense category")
    tags = normalize_tags(fields.get("tags"))
    existing = next(
        (
            rule for rule in _rules_for(c, parsed, include_disabled=True)
            if _same_rule(rule, parsed, supplier_tax, supplier_name, cleaned_keyword)
        ),
        None,
    )
    if existing is None:
        cursor = c.execute(
            """INSERT INTO client_rules(
                client_id, supplier_name, supplier_tax_id, keyword, category, tags, created
            ) VALUES (?, ?, ?, ?, ?, ?, ?)""",
            (parsed, supplier_name, supplier_tax, cleaned_keyword, category_text, tags, _now()),
        )
        rule_id = int(cursor.lastrowid)
    else:
        rule_id = existing["id"]
        c.execute(
            """UPDATE client_rules
               SET supplier_name=?, supplier_tax_id=?, keyword=?, category=?, tags=?, created=?
               WHERE id=?""",
            (supplier_name, supplier_tax, cleaned_keyword, category_text, tags, _now(), rule_id),
        )
    return {
        "id": rule_id,
        "client_id": parsed,
        "supplier_name": supplier_name,
        "supplier_tax_id": supplier_tax,
        "keyword": cleaned_keyword,
        "category": category_text,
        "tags": tags,
    }
