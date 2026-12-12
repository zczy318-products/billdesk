"""Batch review and scoped rule management against disposable ledgers."""
import json
import unittest

import app
import test_classification_api as base
import test_entity_access as access
from test_classification_api import A, B, einvoice
from test_workspace_login import ADMIN_EMAIL


class RuleCenterTest(unittest.TestCase):
    setUp = base.ClassificationApiTest.setUp
    next_number = base.ClassificationApiTest.next_number
    register = base.ClassificationApiTest.register
    upload = base.ClassificationApiTest.upload
    detail = base.ClassificationApiTest.detail
    review = base.ClassificationApiTest.review
    new_member = access.EntityAccessTest.new_member
    limit = access.EntityAccessTest.limit

    def invoice(self, buyer=A):
        number = self.next_number()
        return self.detail(self.upload(number + '.xml', einvoice(number, buyer=buyer)))

    def remember(self, row):
        self.review(row, {"category": "技术服务", "tags": "test"}, remember_rule=True,
                    rule_keyword="云服务器").raise_for_status()
        return self.web.get('/api/rules').json()['rules'][0]

    def change(self, row, **fields):
        return {"id": row["id"], "revision": row["revision"], "fields": fields}

    def test_preview_toggle_and_dry_run(self):
        owner = self.register(A)
        self.register(B)
        pending = self.invoice()
        rule = self.remember(self.invoice())
        self.assertEqual(rule['client_id'], owner['id'])
        self.assertTrue(rule['enabled'])
        path = f"/api/rules/{rule['id']}"
        self.invoice(B)
        preview = self.web.post('/api/batch/suggestions', json={'ids': [pending['id']]}).json()['items'][0]
        self.assertEqual(preview['suggested']['category'], rule['category'])
        self.assertIn('test', preview['suggested']['tags'])
        self.web.patch(path, json={'enabled': False}).raise_for_status()
        result = self.web.post(path + '/dry-run', json={}).json()
        self.assertEqual(result['count'], 2)
        self.assertEqual(self.detail(pending['id']), pending)
        self.assertNotIn('test', self.invoice()['fields']['tags'])
        self.remember(self.invoice())
        self.assertEqual([r['enabled'] for r in self.web.get('/api/rules').json()['rules']], [False])
        self.web.patch(path, json={'enabled': True}).raise_for_status()
        self.assertIn('test', self.invoice()['fields']['tags'])

    def test_dry_run_counts_all_and_returns_latest_invoice_values(self):
        self.register(A)
        pending = self.invoice()
        rule = self.remember(self.invoice())
        path = f"/api/rules/{rule['id']}"
        self.web.patch(path, json={'enabled': False}).raise_for_status()
        invoice = dict(pending['fields'], tags='existing')
        receipt = dict(invoice, document_type='receipt')
        with app.db() as c:
            c.executemany('INSERT INTO docs(name,status,fields) VALUES (?,?,?)', [
                *((f'current-{index}.xml', 'review', json.dumps(invoice)) for index in range(100)),
                ('receipt.xml', 'review', json.dumps(receipt)),
                ('failed.xml', 'failed', json.dumps(invoice)),
            ])
        response = self.web.post(path + '/dry-run', json={})
        response.raise_for_status()
        result = response.json()
        self.assertEqual(result['count'], 102)
        self.assertEqual(len(result['items']), 100)
        self.assertEqual(result['items'][0]['name'], 'current-99.xml')
        self.assertEqual(result['items'][-1]['name'], 'current-0.xml')
        self.assertEqual({item['tags'] for item in result['items']}, {'existing'})
        self.assertEqual(self.detail(pending['id']), pending)

    def test_suggestion_edits_and_explicit_owner_confirmation(self):
        owner_a, owner_b = self.register(A), self.register(B)
        number = self.next_number()
        conflict = self.detail(self.upload('conflict.xml', einvoice(number, buyer=B), hint=owner_a['id']))
        number = self.next_number()
        transfer = self.detail(self.upload('transfer.xml', einvoice(number, buyer=A, seller=B), hint=owner_a['id']))
        # Seed a previously reviewed buyer attribution on an invoice with two known parties.
        self.review(transfer, {'client_id': str(owner_a['id']), 'direction': 'purchase'},
                    confirm_client=True).raise_for_status()
        transfer = self.detail(transfer['id'])
        preview_url = '/api/batch/suggestions'
        review_url = '/api/batch/review'
        for ids in ([], [True], [str(conflict['id'])], [conflict['id']] * 2, list(range(1, 502))):
            self.assertEqual(self.web.post(preview_url, json={'ids': ids}).status_code, 422)
        response = self.web.post(preview_url, json={'ids': [conflict['id'], transfer['id']]})
        response.raise_for_status()
        first, second = response.json()['items']
        self.assertEqual(first['fields'], conflict['fields'])
        self.assertTrue(first['issues'])
        self.assertEqual(self.detail(conflict['id']), conflict)
        changes = [self.change(row, **{**row['suggested'], 'client_id': str(owner_b['id']),
                                      'direction': 'purchase', 'tags': 'edited'}) for row in (first, second)]
        rejected = self.web.post(review_url, json={'approve': True, 'docs': changes}).json()
        self.assertEqual(rejected['updated'], [])
        self.assertEqual(len(rejected['skipped']), 2)
        confirmed = [{**row, 'confirm_client': True} for row in changes]
        saved = self.web.post(review_url, json={'approve': True, 'docs': confirmed}).json()
        self.assertEqual(saved, {'updated': [conflict['id'], transfer['id']], 'skipped': []})
        for row in (conflict, transfer):
            result = self.detail(row['id'])
            self.assertEqual(result['status'], 'approved')
            self.assertEqual(result['fields']['client_id'], str(owner_b['id']))
            self.assertEqual(result['fields']['direction'], 'purchase')
            self.assertEqual(result['fields']['tags'], 'edited')

    def test_web_installs_both_entry_points(self):
        page = self.web.get('/')
        page.raise_for_status()
        for ident in ('batchOpen', 'rulesOpen', 'classificationDialog'):
            self.assertIn(f'id="{ident}"', page.text)
        entry = self.web.get('/static/app.js')
        entry.raise_for_status()
        self.assertIn('initRuleCenter({', entry.text)
        self.assertIn('ruleCenter.setRows(', entry.text)
        module = self.web.get('/static/rule_center.js')
        module.raise_for_status()
        for path in ('/api/batch/suggestions', '/api/batch/review', '/api/rules', '/dry-run'):
            self.assertIn(path, module.text)

    def test_batch_partial_draft_and_approval(self):
        self.register(A)
        first, second = self.invoice(), self.invoice()
        url = '/api/batch/review'
        docs = [self.change(first, tags='abc,abc'), self.change(second, total='1')]
        self.assertEqual(self.web.post(url, json={'approve': False, 'docs': docs * 2}).status_code, 422)
        result = self.web.post(url, json={'approve': False, 'docs': docs}).json()
        self.assertEqual(result['updated'], [first['id']])
        self.assertEqual(result['skipped'][0]['id'], second['id'])
        draft = self.detail(first['id'])
        self.assertEqual(draft['fields']['tags'], 'abc')
        self.assertEqual(draft['status'], 'review')
        for change in [self.change(first), self.change(draft, category='invalid'), self.change(draft, invoice_kind='报价单')]:
            self.assertEqual(self.web.post(url, json={'approve': True, 'docs': [change]}).json()['updated'], [])
        result = self.web.post(url, json={'approve': True, 'docs': [self.change(draft), self.change(second)]}).json()
        self.assertEqual(result['updated'], [first['id'], second['id']])
        saved = self.detail(first['id'])
        self.assertEqual(saved['status'], 'approved')
        self.assertEqual(saved['history'][0]['actor_email'], ADMIN_EMAIL)
        self.assertEqual(self.web.post(url, json={'approve': False, 'docs': [self.change(saved)]}).json()['updated'], [])

    def test_duplicate_in_same_batch(self):
        self.register(A)
        first, second = self.invoice(), self.invoice()
        with app.db() as c:
            c.execute('UPDATE docs SET fields=(SELECT fields FROM docs WHERE id=?) WHERE id=?', (first['id'], second['id']))
        result = self.web.post('/api/batch/review', json={'approve': True, 'docs': [self.change(first), self.change(second)]}).json()
        self.assertEqual(result['updated'], [first['id']])
        self.assertEqual(result['skipped'][0]['id'], second['id'])

    def test_limited_member(self):
        a, b = self.register(A), self.register(B)
        hidden_rule = self.remember(self.invoice(B))
        first, second = self.invoice(), self.invoice(B)
        member, user_id = self.new_member('limited@ledger.example.test')
        self.limit(user_id, [a['id']])
        self.assertEqual(member.get('/api/rules').json()['rules'], [])
        path = f"/api/rules/{hidden_rule['id']}"
        self.assertEqual(member.patch(path, json={'enabled': False}).status_code, 404)
        self.assertEqual(member.post(path + '/dry-run', json={}).status_code, 404)
        preview = member.post('/api/batch/suggestions', json={'ids': [second['id'], 9999]}).json()
        self.assertEqual(preview['items'], [])
        self.assertEqual(len(set(item['reason'] for item in preview['skipped'])), 1)
        docs = [{**self.change(first, client_id=str(b['id'])), 'confirm_client': True}, self.change(second)]
        self.assertEqual(member.post('/api/batch/review', json={'approve': True, 'docs': docs}).json()['updated'], [])
        self.assertEqual(self.detail(first['id']), first)
        self.assertEqual(self.detail(second['id']), second)
