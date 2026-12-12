import csv
import io
import unittest

import app as service
import test_classification_api as base


class ExpenseOwnershipTest(unittest.TestCase):
    setUp = base.ClassificationApiTest.setUp
    register = base.ClassificationApiTest.register
    upload = base.ClassificationApiTest.upload
    detail = base.ClassificationApiTest.detail
    review = base.ClassificationApiTest.review
    next_number = base.ClassificationApiTest.next_number

    def test_default_is_personal_and_expires_on_deactivation(self):
        client = self.register(base.A)
        url = '/api/preferences/company'
        self.assertEqual(self.web.put(url, json={'client_id': 999}).status_code, 422)
        self.web.put(url, json={'client_id': client['id']}).raise_for_status()
        self.assertTrue(self.web.get('/api/clients?all=1').json()['clients'][0]['is_default'])
        doc = self.upload('example.xml', base.einvoice(self.next_number(), buyer=base.OTHER))
        self.assertEqual(self.detail(doc)['fields']['client_id'], '')
        self.web.patch('/api/clients/' + str(client['id']), json={'active': False}).raise_for_status()
        self.assertFalse(self.web.get('/api/clients?all=1').json()['clients'][0].get('is_default'))

    def test_pending_draft_and_advance(self):
        client = self.register(base.A)
        doc = self.upload('example.xml', base.einvoice(self.next_number(), buyer=base.OTHER))
        self.review(self.detail(doc), {'expense_kind': 'pending'}).raise_for_status()
        row = self.detail(doc)
        self.assertEqual(row['fields']['expense_kind'], 'pending')
        self.assertEqual(self.review(row, approve=True).status_code, 422)
        self.assertEqual(self.review(row, {'expense_kind':'invalid'}).status_code, 422)
        edited = {'client_id': str(client['id']), 'expense_kind':'personal_advance'}
        self.assertEqual(self.review(row, edited, approve=True, confirm_client=True).status_code, 422)
        edited['advanced_by'] = 'Example Employee'
        self.review(row, edited, approve=True, confirm_client=True).raise_for_status()
        result = self.detail(doc)['fields']
        self.assertEqual(result['advanced_by'], 'Example Employee')
        self.assertEqual(result['direction'], 'purchase')

        rows = list(csv.reader(io.StringIO(self.web.get('/api/export.csv').content.decode('utf-8-sig'))))
        self.assertEqual(rows[1][-1], 'Example Employee')
        self.assertTrue(rows[1][-2])

    def test_deductible_summary_distinguishes_title_from_payer(self):
        fields = dict(currency='CNY', direction='purchase', invoice_kind=service.KIND_SPECIAL)
        self.assertTrue(service.deductible_vat(dict(fields, expense_kind='advance')))
        self.assertFalse(service.deductible_vat(dict(fields, expense_kind='personal_advance')))
        self.assertFalse(service.deductible_vat(dict(fields, document_type='receipt')))

    def test_personal_expense_requires_owner_even_without_catalog(self):
        doc = self.upload('example.xml', base.einvoice(self.next_number()))
        self.assertEqual(self.review(self.detail(doc), {'expense_kind':'personal'}, approve=True).status_code, 422)
