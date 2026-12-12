"""Workbench overview: pending work, approved totals of a month, a six-month trend and intake status."""
import re
from datetime import date
from decimal import ROUND_HALF_UP, Decimal

from fastapi import Depends, HTTPException, Query, Request

MONTH_PATTERN = re.compile(r"(?:19|20)[0-9]{2}-(?:0[1-9]|1[0-2])")
MONTH_ERROR = "月份格式应为 YYYY-MM，例如 2026-11"
QUEUE_KINDS = ("attribution", "duplicate", "amount", "missing", "kind", "failed", "other")
PENDING_STATUSES = ("review", "failed", "mismatch")
TOP = 8
TREND_MONTHS = 6
CENT = Decimal("0.01")
UNCATEGORIZED = "未分类"
DROP_ORIGIN = "收票目录"
ALIYUN_ORIGIN = "阿里云发票"
MESSAGE_LIMIT = 80


def cents(value):
    return str(Decimal(value).quantize(CENT, rounding=ROUND_HALF_UP))


def shift_month(month, offset):
    year, part = int(month[:4]), int(month[5:7])
    index = year * 12 + part - 1 + offset
    return f"{index // 12:04d}-{index % 12 + 1:02d}"


def short(text):
    text = " ".join(str(text or "").split())
    return text if len(text) <= MESSAGE_LIMIT else text[:MESSAGE_LIMIT - 1] + "…"


class Dashboard:
    """Aggregates already scope-filtered ledger data. Money stays Decimal until it is rendered."""

    def __init__(self, *, docs, review_queue, mail_status, drop_ready, money, currency, currency_order,
                 entity, entity_order, invoice_month, deductible, today=date.today):
        # docs(scope) -> visible rows as dicts with status, origin, created and named fields.
        self.docs = docs
        self.review_queue = review_queue
        self.mail_status = mail_status
        self.drop_ready = drop_ready
        self.money = money
        self.currency = currency
        self.currency_order = currency_order
        self.entity = entity
        self.entity_order = entity_order
        self.invoice_month = invoice_month
        self.deductible = deductible
        self.today = today

    def build(self, scope, month=None):
        if month is None:
            month = self.today().strftime("%Y-%m")
        elif not MONTH_PATTERN.fullmatch(month):
            raise HTTPException(422, MONTH_ERROR)
        rows = self.docs(scope)
        by_month = {}
        for row in rows:
            if row["status"] == "approved":
                key = self.invoice_month(row["fields"])
                if key:
                    by_month.setdefault(key, []).append(row["fields"])
        return {
            "todo": self.todo(scope, rows),
            "month": self.month(month, by_month),
            "trend": [
                {"month": key, "totals": [
                    {k: line[k] for k in ("currency", "total", "count")}
                    for line in self.totals(by_month.get(key, []))
                ]}
                for key in (shift_month(month, offset) for offset in range(1 - TREND_MONTHS, 1))
            ],
            "sources": self.sources(rows),
        }

    def todo(self, scope, rows):
        counts = self.review_queue(scope).get("counts", {})
        return {
            "pending": sum(1 for row in rows if row["status"] in PENDING_STATUSES),
            "kinds": {kind: int(counts.get(kind, 0)) for kind in QUEUE_KINDS},
            "processing": sum(1 for row in rows if row["status"] == "processing"),
        }

    def gross(self, fields):
        return self.money(fields.get("total")) or Decimal(0)

    def totals(self, items):
        groups = {}
        for fields in items:
            entry = groups.setdefault(self.currency(fields), [Decimal(0), Decimal(0), 0])
            entry[0] += self.gross(fields)
            entry[1] += self.money(fields.get("tax")) or Decimal(0)
            entry[2] += 1
        return [
            {"currency": code, "total": cents(total), "tax": cents(tax), "count": count}
            for code, (total, tax, count) in sorted(groups.items(), key=lambda pair: self.currency_order(pair[0]))
        ]

    def ranked(self, items, key_of, order):
        groups = {}
        for fields in items:
            key = (self.currency(fields), key_of(fields))
            entry = groups.setdefault(key, [Decimal(0), 0])
            entry[0] += self.gross(fields)
            entry[1] += 1
        ordered = sorted(groups.items(), key=lambda pair: (
            self.currency_order(pair[0][0]), -pair[1][0], order(pair[0][1]),
        ))
        return [(key, total, count) for key, (total, count) in ordered[:TOP]]

    def month(self, month, by_month):
        items = by_month.get(month, [])
        tax = Decimal(0)
        for fields in items:
            if self.deductible(fields):
                tax += self.money(fields.get("tax")) or Decimal(0)
        by_entity = [
            {"client_id": ident, "name": name, "currency": code, "total": cents(total), "count": count}
            for (code, (ident, name)), total, count in self.ranked(items, self.entity, self.entity_order)
        ]
        by_category = [
            {"category": category, "name": category or UNCATEGORIZED, "currency": code,
             "total": cents(total), "count": count}
            for (code, category), total, count in self.ranked(
                items, lambda fields: str(fields.get("category") or ""), lambda category: (category == "", category),
            )
        ]
        return {
            "month": month,
            "approved_count": len(items),
            "totals": self.totals(items),
            "previous_totals": self.totals(by_month.get(shift_month(month, -1), [])),
            "deductible_tax": cents(tax),
            "by_entity": by_entity,
            "by_category": by_category,
        }

    def sources(self, rows):
        """Plain status per intake source. Times come only from invoices the caller can see."""
        latest = {}
        for row in rows:
            origin, created = row["origin"], str(row["created"] or "")
            if created > latest.get(origin, ""):
                latest[origin] = created

        status = self.mail_status()
        last = status.get("last_attempt") or status.get("last_sync") or ""
        if not status.get("configured"):
            mail = (False, None, "管理员还没有配置收票邮箱")
        elif status.get("last_error"):
            mail = (True, False, short(status["last_error"]))
        elif not last:
            mail = (True, None, "还没有收取过邮件")
        elif not status.get("enabled"):
            mail = (True, True, "上次收取正常，定时收取已暂停")
        else:
            mail = (True, True, "上次收取正常")

        drop_ok = self.drop_ready()
        drop_last = latest.get(DROP_ORIGIN, "")
        drop_message = "目录可用，可勾选导入" if drop_ok else "收票目录不可用"
        aliyun_last = latest.get(ALIYUN_ORIGIN, "")
        return [
            {"key": "mail", "name": "邮箱收票", "configured": mail[0], "last_run": last if mail[0] else "",
             "ok": mail[1], "message": mail[2]},
            {"key": "drop", "name": "收票目录", "configured": True, "last_run": drop_last,
             "ok": drop_ok, "message": drop_message},
            {"key": "aliyun", "name": "阿里云", "configured": bool(aliyun_last), "last_run": aliyun_last,
             "ok": None, "message": "按需登录后勾选导入" if aliyun_last else "还没有从阿里云导入过发票"},
        ]


def register_routes(app, member_scope, service_text, dashboard):
    @app.get("/api/dashboard")
    def overview(request: Request, month: str | None = Query(None), scope=Depends(member_scope)):
        data = dashboard.build(scope, month)
        for source in data["sources"]:
            source["name"] = service_text(request, source["name"])
            if source["ok"] is not False or source["key"] != "mail":
                source["message"] = service_text(request, source["message"])
        return data
