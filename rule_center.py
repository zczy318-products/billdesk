"""Scoped rule management and batch classification requests."""
from typing import Annotated

from fastapi import HTTPException
from pydantic import BaseModel, ConfigDict, Field

import client_classification
from workspace_auth import client_allowed, doc_visible


class Request(BaseModel):
    model_config = ConfigDict(strict=True, extra="forbid")


Id = Annotated[int, Field(gt=0, le=2**63 - 1)]
DIMENSIONS = ("client_id", "direction", "invoice_kind", "category", "tags")


class Suggestions(Request):
    ids: list[Id] = Field(min_length=1, max_length=500)


class BatchItem(Request):
    id: Id
    revision: int = Field(ge=0)
    fields: dict[str, str]
    confirm_client: bool = False


class BatchReview(Request):
    approve: bool
    docs: list[BatchItem] = Field(min_length=1, max_length=500)


class Toggle(Request):
    enabled: bool


def check_unique(ids):
    if len(set(ids)) != len(ids):
        raise HTTPException(422, "请勿重复选择同一单据")


_RULES = """SELECT r.*, c.name AS client_name FROM client_rules r
            JOIN clients c ON c.id=r.client_id"""


def list_rules(c, scope):
    return [{**row, "enabled": bool(row["enabled"])}
            for row in c.execute(_RULES + " ORDER BY r.id DESC")
            if client_allowed(scope, row["client_id"])]


def require_rule(c, rule_id, scope):
    row = c.execute(_RULES + " WHERE r.id=?", (rule_id,)).fetchone()
    if row is None or not client_allowed(scope, row["client_id"]):
        raise HTTPException(404, "未找到规则")
    return dict(row)


def dry_run(c, rule, scope, present_fields):
    """Evaluate a single condition even when disabled, independent of rule precedence."""
    items = []
    count = 0
    rows = c.execute("""SELECT id, name, status, fields FROM docs
                        WHERE status IN ('review','approved') ORDER BY id DESC""")
    for row in rows:
        fields = present_fields(row["fields"])
        if (fields["document_type"] != "invoice" or fields["client_id"] != str(rule["client_id"])
                or not doc_visible(scope, fields)):
            continue
        if client_classification.rule_matches(rule, fields):
            count += 1
            if len(items) < 100:
                items.append({"id": row["id"], "name": row["name"], "status": row["status"],
                              "item": fields["item"], "category": fields["category"], "tags": fields["tags"]})
    return {"count": count, "items": items}
