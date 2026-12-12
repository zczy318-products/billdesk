"""Reversible document decisions and the shared ledger projection."""
from collections import defaultdict
from datetime import date
from decimal import Decimal
import json
import re
import unicodedata
from typing import Literal

from pydantic import BaseModel

from processing import CURRENCIES, receipt_title
from workspace_auth import doc_visible


class Decision(BaseModel):
    other_id: int
    action: Literal['link', 'merge', 'ignore', 'undo']
    revision: int
    other_revision: int


def ensure_schema(c):
    c.execute('''CREATE TABLE IF NOT EXISTS document_links (
        first_id INTEGER NOT NULL REFERENCES docs(id), second_id INTEGER NOT NULL REFERENCES docs(id),
        state TEXT NOT NULL CHECK(state IN ('linked','merged','ignored')),
        primary_id INTEGER REFERENCES docs(id), PRIMARY KEY(first_id,second_id),
        CHECK(first_id < second_id))''')


def normalized(value):
    return ' '.join(unicodedata.normalize('NFKC', value or '').casefold().split())


def amount(value):
    if re.fullmatch(r'\d{1,12}(?:\.\d{1,2})?', value):
        return Decimal(value)
    return None


def comparison(left, right):
    a, b = left['fields'], right['fields']
    if a['client_id'] != b['client_id'] or a['direction'] != b['direction']:
        return None
    keys = ('supplier', 'supplier_tax_id', 'buyer', 'buyer_tax_id', 'number', 'date', 'currency')
    matches = [key for key in keys if normalized(a[key]) and normalized(a[key]) == normalized(b[key])]
    if 'supplier' not in matches and 'supplier_tax_id' not in matches:
        return None
    if any(a[k] and b[k] and k not in matches for k in ('supplier_tax_id', 'buyer_tax_id', 'buyer')):
        return None
    total = amount(a['total'])
    if total and total == amount(b['total']):
        matches.append('total')
    money = 'total' in matches and 'currency' in matches and a['currency'] in CURRENCIES
    if 'number' not in matches and not (money and 'date' in matches):
        return None
    relation = 'receipt' if a['document_type'] != b['document_type'] else 'duplicate'
    safe = money and all(not doc['mismatch'] and doc['status'] != 'mismatch' for doc in (left, right))
    for key in ('tax', 'subtotal'):
        if a[key] and b[key] and (amount(a[key]) is None or amount(a[key]) != amount(b[key])):
            safe = False
    if relation == 'receipt':
        receipt = a if a['document_type'] == 'receipt' else b
        if receipt['paid'] and amount(receipt['paid']) != total:
            safe = False
        if receipt['balance'] and amount(receipt['balance']) != 0:
            safe = False
    return relation, matches, safe


class Projection:
    """Derive automatic pairs from current fields, including old imports and reassignments."""
    def __init__(self, c, parse, scope=None):
        if not c.in_transaction:
            c.execute('BEGIN')
        self.docs = {}
        self.active = {}
        self.secondary = set()
        self.decisions = {}
        groups = defaultdict(list)
        for row in c.execute('''SELECT id,name,status,revision,fields,mismatch,substr(raw,1,512) AS title
                                FROM docs WHERE status IN ('review','approved','mismatch')'''):
            if not doc_visible(scope, row['fields']):
                continue
            fields = parse(row['fields'])
            if fields['document_type'] == 'invoice' and receipt_title(row['title']):
                fields['document_type'] = 'receipt'
            if fields['document_type'] not in ('invoice', 'receipt'):
                continue
            doc = dict(row, fields=fields)
            self.docs[row['id']] = doc
            number = normalized(fields['number'])
            if len(number) >= 4 and normalized(fields['supplier']):
                groups[fields['client_id'], fields['direction'], normalized(fields['supplier']), number].append(doc)
        for row in c.execute('SELECT * FROM document_links ORDER BY first_id, second_id'):
            pair = row['first_id'], row['second_id']
            if not all(i in self.docs for i in pair):
                continue
            self.decisions[pair] = row['state']
            if row['state'] == 'ignored' or any(i in self.active for i in pair):
                continue
            result = comparison(*(self.docs[i] for i in pair))
            if result and result[2] and row['state'] == ('linked' if result[0] == 'receipt' else 'merged'):
                self.activate(pair, row['state'], row['primary_id'])
        for group in groups.values():
            if len(group) != 2:
                continue
            a, b = group
            pair = tuple(sorted((a['id'], b['id'])))
            if pair in self.decisions or any(i in self.active for i in pair):
                continue
            result = comparison(a, b)
            if not result or result[0] != 'receipt' or not result[2] or 'date' not in result[1]:
                continue
            try:
                date.fromisoformat(a['fields']['date'])
            except ValueError:
                continue
            if not a['fields']['client_id'] and not {'buyer', 'buyer_tax_id'}.intersection(result[1]):
                continue
            self.activate(pair, 'auto', primary(a, b))

    def activate(self, pair, state, primary_id):
        for ident in pair:
            self.active[ident] = (pair, state, primary_id)
            if ident != primary_id:
                self.secondary.add(ident)

    def items(self, ident):
        if ident not in self.docs:
            return []
        current = self.docs[ident]
        items = []
        for other, doc in self.docs.items():
            if other == ident:
                continue
            pair = tuple(sorted((ident, other)))
            result = comparison(current, doc)
            decision = self.decisions.get(pair)
            if not result and not decision:
                continue
            kind = 'duplicate' if current['fields']['document_type'] == doc['fields']['document_type'] else 'receipt'
            relation, reasons, safe = result or (kind, [], False)
            state, primary_id = 'candidate', None
            if decision == 'ignored':
                state = 'ignored'
            elif ident in self.active and self.active[ident][0] == pair:
                _, state, primary_id = self.active[ident]
            actions = ['undo'] if decision or state == 'auto' else ['ignore']
            if actions == ['ignore'] and safe and not any(i in self.active for i in pair):
                actions.insert(0, 'link' if relation == 'receipt' else 'merge')
            item = {k: doc[k] for k in ('id', 'name', 'status', 'revision', 'fields')}
            items.append(dict(item, state=state, primary_id=primary_id, relation=relation,
                              reasons=reasons, actions=actions))
        return sorted(items, key=lambda item: (item['primary_id'] is None, item['state'] == 'ignored', item['id']))


def primary(current, other):
    # Never remove an approved posting in favor of an unreviewed document.
    if (current['status'] == 'approved') != (other['status'] == 'approved'):
        return current['id'] if current['status'] == 'approved' else other['id']
    if current['fields']['document_type'] == 'receipt' and other['fields']['document_type'] == 'invoice':
        return other['id']
    return current['id']


def decide(c, projection, ident, body):
    other = body.other_id
    item = next((i for i in projection.items(ident) if i['id'] == other), None)
    if not item or body.action not in item['actions']:
        return False
    current = projection.docs[ident]
    if current['revision'] != body.revision or item['revision'] != body.other_revision:
        return False
    pair = sorted((ident, other))
    c.execute('DELETE FROM document_links WHERE first_id=? AND second_id=?', pair)
    if body.action != 'undo' or item['state'] == 'auto':
        state = {'link': 'linked', 'merge': 'merged'}.get(body.action, 'ignored')
        target = primary(current, item) if state != 'ignored' else None
        c.execute('INSERT INTO document_links VALUES (?,?,?,?)', (*pair, state, target))
    c.execute('UPDATE docs SET revision=revision+1 WHERE id IN (?,?)', pair)
    return True


def register(app, auth, db, require, parse, named_fields, client_index, record_history, now):
    from fastapi import Depends, HTTPException
    from workspace_auth import actor_scope

    def response(c, row_id, scope):
        index = client_index(c)
        links = Projection(c, lambda f: named_fields(f, index), scope)
        return {'items': links.items(row_id)}

    @app.get('/api/docs/{row_id}/links')
    def relations(row_id: int, actor: dict = Depends(auth.require_member_or_device)):
        with db() as c:
            c.execute('BEGIN')
            scope = actor_scope(c, actor)
            require(c, row_id, 'id', scope)
            return response(c, row_id, scope)

    @app.post('/api/docs/{row_id}/links')
    def change(row_id: int, body: Decision, actor: dict = Depends(auth.require_member_or_device)):
        if not actor.get('email'):
            raise HTTPException(403, '请先将设备绑定到工作区成员')
        with db() as c:
            c.execute('BEGIN IMMEDIATE')
            scope = actor_scope(c, actor)
            for ident in (row_id, body.other_id):
                require(c, ident, 'id', scope)
            if not decide(c, Projection(c, parse, scope), row_id, body):
                raise HTTPException(409, '单据或关联状态已更新，请重新打开并核对')
            labels = {'link': '关联收据', 'merge': '合并重复单据', 'ignore': '忽略匹配', 'undo': '撤销匹配操作'}
            for ident, other in ((row_id, body.other_id), (body.other_id, row_id)):
                record_history(c, ident, now(), labels[body.action], json.dumps({'other_id': other}),
                               actor['email'], actor.get('device_name') or '')
            return response(c, row_id, scope)
