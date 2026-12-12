"""Synthetic document pairs and ledger projections."""
import csv
import io
import json
import unittest

from openpyxl import load_workbook

import app as service
import processing
import test_classification_api as base
import test_entity_access as access


class LinkTest(unittest.TestCase):
    setUp = base.ClassificationApiTest.setUp
    register = base.ClassificationApiTest.register
    upload = base.ClassificationApiTest.upload
    detail = base.ClassificationApiTest.detail
    review = base.ClassificationApiTest.review
    new_member = access.EntityAccessTest.new_member
    limit = access.EntityAccessTest.limit
    pair_device = access.EntityAccessTest.pair_device
    unowned_device = access.EntityAccessTest.unowned_device

    def make(self, kind='invoice', status='approved', buyer=base.A, **updates):
        self._number += 1
        key = self.upload(f'{self._number}.xml', base.einvoice(str(self._number), buyer=buyer))
        fields = dict(self.detail(key)['fields'], document_type=kind, number='ACME-1001')
        fields.update(updates)
        with service.db() as c:
            c.execute('UPDATE docs SET fields=?,status=?,approved=? WHERE id=?',
                      (json.dumps(fields), status, '2026-12-09' if status == 'approved' else '', key))
        return key

    def items(self, ident, client=None):
        response = (client or self.web).get(f'/api/docs/{ident}/links')
        response.raise_for_status()
        return response.json()['items']

    def change(self, ident, other, action, client=None, **updates):
        payload = dict(other_id=other, action=action, revision=self.detail(ident)['revision'],
                       other_revision=self.detail(other)['revision'])
        return (client or self.web).post(f'/api/docs/{ident}/links', json={**payload, **updates})

    def ids(self):
        return {row['id'] for row in self.web.get('/api/docs').json()}

    def test_auto_and_all_projections(self):
        self.register(base.A)
        receipt = self.make('receipt')
        invoice = self.make()
        with service.db() as c:
            c.executemany('INSERT INTO invoice_periods VALUES (?,?,?)',
                          [(key, '2026-12', 10600) for key in (receipt, invoice)])
        self.assertEqual(self.items(invoice)[0]['state'], 'auto')
        self.assertEqual(self.ids(), {invoice})
        month = self.web.get('/api/dashboard?month=2026-12').json()['month']
        self.assertEqual(month['approved_count'], 1)
        self.assertEqual(month['totals'][0]['total'], '106.00')
        rows, periods, _ = service.approved_ledger()
        self.assertEqual([r['id'] for r in rows], [invoice])
        self.assertEqual([r['id'] for r in periods], [invoice])
        csv_rows = list(csv.reader(io.StringIO(self.web.get('/api/export.csv').content.decode('utf-8-sig'))))
        self.assertEqual(len(csv_rows), 2)
        book = load_workbook(io.BytesIO(self.web.get('/api/export').content))
        self.assertEqual(book.active.max_row, 2)
        self.change(receipt, invoice, 'undo').raise_for_status()
        self.assertEqual(self.ids(), {invoice, receipt})
        self.assertEqual(self.items(invoice)[0]['state'], 'ignored')
        self.change(invoice, receipt, 'undo').raise_for_status()
        self.assertEqual(self.ids(), {invoice})

    def test_merge_revisions_history_and_originals(self):
        approved = self.make()
        other = self.make(status='review', number='OTHER-1002')
        before = self.web.get(f'/api/docs/{other}/original').content
        self.assertEqual(self.items(other)[0]['actions'], ['merge', 'ignore'])
        self.assertEqual(self.change(other, approved, 'merge', other_revision=-1).status_code, 409)
        self.change(other, approved, 'ignore').raise_for_status()
        self.assertEqual(self.items(approved)[0]['state'], 'ignored')
        self.assertEqual(self.ids(), {other, approved})
        self.change(other, approved, 'undo').raise_for_status()
        result = self.change(other, approved, 'merge').json()['items'][0]
        self.assertEqual((result['state'], result['primary_id']), ('merged', approved))
        self.assertEqual(self.ids(), {approved})
        self.assertEqual(self.review(self.detail(other), approve=True).status_code, 409)
        self.assertEqual(self.web.get(f'/api/docs/{other}/original').content, before)
        for key in (other, approved):
            self.assertTrue(self.detail(key)['history'][-1]['actor_email'])
        self.change(approved, other, 'undo').raise_for_status()
        self.assertEqual(self.ids(), {approved, other})

    def test_scope_both_directions_and_cross_ledger(self):
        owner = self.register(base.A)
        self.register(base.B)
        a, b = self.make(), self.make('receipt', buyer=base.B)
        member, user_id = self.new_member('links@ledger.example.test')
        self.limit(user_id, [owner['id']])
        self.assertEqual(self.items(a, member), [])
        self.assertEqual(member.get(f'/api/docs/{b}/links').status_code, 404)
        for left, right in ((a, b), (b, a)):
            self.assertEqual(self.change(left, right, 'link', member).status_code, 404)
        self.assertEqual(self.change(a, b, 'link').status_code, 409)
        self.assertEqual(self.ids(), {a, b})

    def test_ambiguous_reference_and_conflicts(self):
        a, b, c = self.make(), self.make('receipt'), self.make('receipt')
        self.assertEqual(self.ids(), {a, b, c})
        self.change(a, b, 'link').raise_for_status()
        self.assertEqual(self.ids(), {a, c})
        self.assertEqual(self.change(a, c, 'link').status_code, 409)
        conflict = self.make('receipt', currency='USD')
        self.assertEqual(self.change(a, conflict, 'link').status_code, 409)
        self.change(a, b, 'undo').raise_for_status()
        self.assertEqual(self.change(a, conflict, 'link').status_code, 409)
        self.assertEqual(self.change(a, a, 'merge').status_code, 409)

    def test_imported_pdfs_auto_match(self):
        common = ['Supplier: Example Systems', 'Bill To: Sample Accounts',
                  'Invoice Number: TEST-2026', 'Invoice Date: 2026-12-09', 'Total: 106.00 USD']
        invoice = self.upload('invoice.pdf', base.text_pdf(['Invoice', *common]))
        receipt = self.upload('receipt.pdf', base.text_pdf(['Receipt', *common, 'Amount paid: 106.00 USD']))
        self.assertEqual(self.detail(receipt)['fields']['document_type'], 'receipt')
        self.assertEqual(self.items(invoice)[0]['state'], 'auto')
        self.assertEqual(self.ids(), {invoice})

    def test_partial_receipt_remains_in_the_ledger(self):
        invoice = self.make()
        receipt = self.make('receipt', paid='106.00', balance='6.00')
        self.assertEqual(self.items(invoice)[0]['actions'], ['ignore'])
        self.assertEqual(self.ids(), {invoice, receipt})
        self.assertEqual(self.change(receipt, invoice, 'link').status_code, 409)

    def test_member_owned_device_decisions(self):
        company = self.register(base.A)
        self.register(base.B)
        a = self.make(number='INV-0001')
        b = self.make('receipt', number='REC-0002')
        foreign = self.make(buyer=base.B)
        _, owner = self.new_member('links-device@ledger.example.test')
        self.limit(owner, [company['id']])
        owned = self.pair_device(owner)
        unowned = self.unowned_device()
        self.assertEqual(self.items(a, unowned)[0]['id'], b)
        self.assertEqual(self.change(a, b, 'link', unowned).status_code, 403)
        self.assertEqual(self.change(a, foreign, 'link', owned).status_code, 404)
        self.change(a, b, 'link', owned).raise_for_status()
        result = self.items(a, owned)[0]
        self.assertEqual((result['state'], result['primary_id']), ('linked', a))
        self.change(b, a, 'undo', owned).raise_for_status()
        self.assertEqual(self.ids(), {a, b, foreign})

    def test_updated_fields_release_secondary_and_allow_undo(self):
        a = self.make(status='review')
        b = self.make(status='review', number='OTHER-1002')
        self.change(a, b, 'merge').raise_for_status()
        self.review(self.detail(a), {'total': '120.00', 'date': '2026-12-10'}).raise_for_status()
        self.assertEqual(self.ids(), {a, b})
        item = self.items(a)[0]
        self.assertIsNone(item['primary_id'])
        self.assertEqual(item['actions'], ['undo'])
        self.change(a, b, 'undo').raise_for_status()
        self.assertEqual(self.items(a), [])

    def test_recognition_and_manual_link(self):
        raw = 'Page 1 of 2\nReceipt\nInvoice number ACME-1001\nTotal 106.00 USD'
        self.assertEqual(processing.route_text_fields(raw)['document_type'], 'receipt')
        self.assertFalse(processing.receipt_title('Invoice\nPayment receipt'))
        invoice = self.make(status='review')
        receipt = self.make('receipt', number='REC-002')
        self.assertEqual(self.items(receipt)[0]['state'], 'candidate')
        self.change(invoice, receipt, 'link').raise_for_status()
        self.assertEqual(self.ids(), {receipt})
        self.assertEqual(self.web.get('/api/review-queue').json()['items'], [])
