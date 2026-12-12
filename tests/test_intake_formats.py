"""Checks for Chinese e-invoice XML, Peppol BIS 3.0, and English invoice text."""

import base64
import unittest

import intake_formats

from intake_formats import (
    FIELD_NAMES,
    FORMAT_CN_EINVOICE,
    FORMAT_PEPPOL_BIS3,
    FORMAT_UNSUPPORTED,
    parse_text,
    parse_xml,
)

CUSTOMIZATION = (
    "urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:3.0"
)
PROFILE = "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0"
NS_INVOICE = "urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"
NS_CREDIT = "urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2"
NS_CBC = "urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2"
NS_CAC = "urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2"

SPECIAL_VAT = "\u589e\u503c\u7a0e\u4e13\u7528\u53d1\u7968"
TAX_INCLUDED = "\u4ef7\u7a0e\u5408\u8ba1"
RED_LETTER = "\u7ea2\u5b57"
RENMINBI = "\u4eba\u6c11\u5e01"


def expect(**overrides: str) -> dict[str, str]:
    fields = {name: "" for name in FIELD_NAMES}
    fields["document_type"] = "unsupported"
    fields.update(overrides)
    return fields


def cn_invoice(
    *,
    eiid: str = "24317000000000000001",
    invoice_number: str | None = None,
    blue_xml: str = "<IsBlueInvoice>Y</IsBlueInvoice>",
) -> bytes:
    number = eiid if invoice_number is None else invoice_number
    xml = f"""<?xml version="1.0"?>
<EInvoice>
  <Header>
    <EIid>{eiid}</EIid>
    {blue_xml}
  </Header>
  <EInvoiceData>
    <SellerInformation>
      <SellerIdNum>91310000SELLER</SellerIdNum>
      <SellerName>A &amp; B</SellerName>
      <SellerName>A &amp; B</SellerName>
    </SellerInformation>
    <BuyerInformation>
      <BuyerIdNum>91310000BUYER</BuyerIdNum>
      <BuyerName>Buyer Co</BuyerName>
    </BuyerInformation>
    <BasicInformation>
      <TotalAmWithoutTax>100.00</TotalAmWithoutTax>
      <TotalTaxAm>13.00</TotalTaxAm>
      <TotalTaxAm>13.00</TotalTaxAm>
      <TotalTax-includedAmount>113.00</TotalTax-includedAmount>
      <RequestTime>2024-06-01T10:11:12</RequestTime>
    </BasicInformation>
    <IssuItemInformation><ItemName>Widget</ItemName></IssuItemInformation>
    <IssuItemInformation><ItemName>Widget</ItemName></IssuItemInformation>
    <IssuItemInformation><ItemName>Cable</ItemName></IssuItemInformation>
  </EInvoiceData>
  <TaxSupervisionInfo>
    <InvoiceNumber>{number}</InvoiceNumber>
    <IssueTime>2024-06-01 10:11:12</IssueTime>
  </TaxSupervisionInfo>
</EInvoice>
"""
    return xml.encode("utf-8")


def peppol_document(
    *,
    root: str = "Invoice",
    customization: str = CUSTOMIZATION,
    profile: str = PROFILE,
    include_cac: bool = True,
) -> bytes:
    if root == "CreditNote":
        namespace = NS_CREDIT
        line = "CreditNoteLine"
        type_tag = "CreditNoteTypeCode"
        type_code = "381"
    else:
        namespace = NS_INVOICE
        line = "InvoiceLine"
        type_tag = "InvoiceTypeCode"
        type_code = "380"
    body = ""
    if include_cac:
        body = f"""
  <cac:AccountingSupplierParty>
    <cac:Party>
      <cac:PartyName><cbc:Name>Supplier Trade</cbc:Name></cac:PartyName>
      <cac:PartyTaxScheme>
        <cbc:CompanyID>SE556677889901</cbc:CompanyID>
        <cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme>
      </cac:PartyTaxScheme>
      <cac:PartyLegalEntity>
        <cbc:RegistrationName>Supplier AB</cbc:RegistrationName>
      </cac:PartyLegalEntity>
    </cac:Party>
  </cac:AccountingSupplierParty>
  <cac:AccountingCustomerParty>
    <cac:Party>
      <cac:PartyName><cbc:Name>Buyer Ltd</cbc:Name></cac:PartyName>
      <cac:PartyTaxScheme>
        <cbc:CompanyID>GB123456789</cbc:CompanyID>
        <cac:TaxScheme><cbc:ID>VAT</cbc:ID></cac:TaxScheme>
      </cac:PartyTaxScheme>
    </cac:Party>
  </cac:AccountingCustomerParty>
  <cac:TaxTotal>
    <cbc:TaxAmount currencyID="EUR">20.00</cbc:TaxAmount>
  </cac:TaxTotal>
  <cac:TaxTotal>
    <cbc:TaxAmount currencyID="EUR">20.00</cbc:TaxAmount>
  </cac:TaxTotal>
  <cac:LegalMonetaryTotal>
    <cbc:LineExtensionAmount currencyID="EUR">80.00</cbc:LineExtensionAmount>
    <cbc:TaxExclusiveAmount currencyID="EUR">100.00</cbc:TaxExclusiveAmount>
    <cbc:TaxInclusiveAmount currencyID="EUR">120.00</cbc:TaxInclusiveAmount>
    <cbc:PrepaidAmount currencyID="EUR">20.00</cbc:PrepaidAmount>
    <cbc:PayableAmount currencyID="EUR">100.00</cbc:PayableAmount>
  </cac:LegalMonetaryTotal>
  <cac:{line}>
    <cbc:ID>1</cbc:ID>
    <cac:Item><cbc:Name>Widget</cbc:Name></cac:Item>
    <cac:TaxTotal><cbc:TaxAmount currencyID="EUR">9.00</cbc:TaxAmount></cac:TaxTotal>
  </cac:{line}>
  <cac:{line}>
    <cbc:ID>2</cbc:ID>
    <cac:Item><cbc:Name>Widget</cbc:Name></cac:Item>
  </cac:{line}>
  <cac:{line}>
    <cbc:ID>3</cbc:ID>
    <cac:Item><cbc:Name>Gadget</cbc:Name></cac:Item>
  </cac:{line}>
"""
    xml = f"""<{root} xmlns="{namespace}" xmlns:cac="{NS_CAC}" xmlns:cbc="{NS_CBC}">
  <cbc:CustomizationID>{customization}</cbc:CustomizationID>
  <cbc:ProfileID>{profile}</cbc:ProfileID>
  <cbc:ID>INV-100</cbc:ID>
  <cbc:IssueDate>2024-04-15</cbc:IssueDate>
  <cbc:DueDate>2024-05-15</cbc:DueDate>
  <cbc:{type_tag}>{type_code}</cbc:{type_tag}>
  <cbc:DocumentCurrencyCode>EUR</cbc:DocumentCurrencyCode>
  {body}
</{root}>"""
    return xml.encode("utf-8")


class IntakeFormatTests(unittest.TestCase):
    def test_estimate_with_invoice_reference_is_not_an_expense(self):
        fields = parse_text("Estimate\nInvoice number: INV-777\nTotal: USD 42.00")
        self.assertEqual(fields["document_type"], "quote")

    def assert_fields(self, fields: dict[str, str], **expected: str) -> None:
        self.assertEqual(set(fields), set(FIELD_NAMES))
        for value in fields.values():
            self.assertIsInstance(value, str)
        self.assertEqual(fields, expect(**expected))

    def test_cn_einvoice_blue_dedup_and_encoded_bytes(self) -> None:
        payload = cn_invoice()
        format_id, fields = parse_xml(payload)
        self.assertEqual(format_id, FORMAT_CN_EINVOICE)
        self.assert_fields(
            fields,
            currency="CNY",
            supplier="A & B",
            supplier_tax_id="91310000SELLER",
            buyer="Buyer Co",
            buyer_tax_id="91310000BUYER",
            date="2024-06-01",
            number="24317000000000000001",
            subtotal="100.00",
            tax="13.00",
            total="113.00",
            item="Widget; Cable",
            document_type="invoice",
        )
        encoded_id, encoded_fields = parse_xml(base64.b64encode(payload))
        self.assertEqual(encoded_id, format_id)
        self.assertEqual(encoded_fields, fields)
        utf16_id, utf16_fields = parse_xml(payload.decode("utf-8").encode("utf-16"))
        self.assertEqual(utf16_id, FORMAT_CN_EINVOICE)
        self.assertEqual(utf16_fields["number"], fields["number"])
        self.assertEqual(utf16_fields["total"], "113.00")

    def test_cn_red_flag_conflict_and_number_conflict(self) -> None:
        red_xml = """
        <InherentLabel>
          <InIssuType><LabelCode>N</LabelCode><LabelName>blue flag</LabelName></InIssuType>
          <EInvoiceType><LabelCode>01</LabelCode><LabelName>type</LabelName></EInvoiceType>
        </InherentLabel>
        """
        format_id, fields = parse_xml(cn_invoice(blue_xml=red_xml))
        self.assertEqual(format_id, FORMAT_CN_EINVOICE)
        self.assertEqual(fields["document_type"], "credit_note")
        self.assertEqual(fields["currency"], "CNY")
        self.assertEqual(fields["tax"], "13.00")

        conflict_blue = """
        <IsBlueInvoice>N</IsBlueInvoice>
        <InherentLabel><InIssuType><LabelCode>Y</LabelCode></InIssuType></InherentLabel>
        """
        format_id, fields = parse_xml(cn_invoice(blue_xml=conflict_blue))
        self.assertEqual(format_id, FORMAT_CN_EINVOICE)
        self.assertEqual(fields["document_type"], "unsupported")
        self.assertEqual(fields["supplier"], "A & B")

        format_id, fields = parse_xml(cn_invoice(eiid="111", invoice_number="222"))
        self.assertEqual(format_id, FORMAT_CN_EINVOICE)
        self.assertEqual(fields["number"], "")
        self.assertEqual(fields["supplier_tax_id"], "91310000SELLER")

    def test_peppol_bis3_invoice_and_credit_note(self) -> None:
        format_id, fields = parse_xml(peppol_document())
        self.assertEqual(format_id, FORMAT_PEPPOL_BIS3)
        self.assert_fields(
            fields,
            currency="EUR",
            supplier="Supplier AB",
            supplier_tax_id="SE556677889901",
            buyer="Buyer Ltd",
            buyer_tax_id="GB123456789",
            date="2024-04-15",
            number="INV-100",
            subtotal="100.00",
            tax="20.00",
            total="120.00",
            paid="20.00",
            balance="100.00",
            item="Widget; Gadget",
            document_type="invoice",
        )
        cius = CUSTOMIZATION + "#conformant#urn:example:rules:1"
        cius_id, cius_fields = parse_xml(peppol_document(customization=cius))
        self.assertEqual(cius_id, FORMAT_PEPPOL_BIS3)
        self.assertEqual(cius_fields["number"], "INV-100")

        credit_id, credit_fields = parse_xml(peppol_document(root="CreditNote"))
        self.assertEqual(credit_id, FORMAT_PEPPOL_BIS3)
        self.assertEqual(credit_fields["document_type"], "credit_note")
        self.assertEqual(credit_fields["total"], "120.00")
        self.assertEqual(credit_fields["balance"], "100.00")
        self.assertEqual(credit_fields["item"], "Widget; Gadget")

    def test_peppol_identifier_failures_stay_blank(self) -> None:
        bad_profile, fields = parse_xml(
            peppol_document(profile="urn:fdc:peppol.eu:2017:poacc:billing:99:9.9")
        )
        self.assertEqual(bad_profile, FORMAT_UNSUPPORTED)
        self.assert_fields(fields)

        missing_cac, fields = parse_xml(peppol_document(include_cac=False))
        self.assertEqual(missing_cac, FORMAT_UNSUPPORTED)
        self.assertEqual(fields["number"], "")
        self.assertEqual(fields["total"], "")

        unknown_id, unknown_fields = parse_xml(b"<note>hello</note>")
        self.assertEqual(unknown_id, FORMAT_UNSUPPORTED)
        self.assert_fields(unknown_fields)

    def test_xml_safety_bounds(self) -> None:
        internal = b"""<?xml version="1.0"?>
<!DOCTYPE a [<!ENTITY x "boom">]><a>&x;</a>"""
        external = b"""<?xml version="1.0"?>
<!DOCTYPE a [<!ENTITY x SYSTEM "file:///etc/passwd">]><a>&x;</a>"""
        for payload in (internal, external, base64.b64encode(internal)):
            with self.assertRaises(ValueError):
                parse_xml(payload)
        with self.assertRaises(ValueError):
            parse_xml(b"x" * 2_000_000)
        with self.assertRaises(ValueError):
            parse_xml(b"<a>" * 80 + b"</a>" * 80)
        with self.assertRaises(TypeError):
            parse_xml("<EInvoice></EInvoice>")  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            parse_xml(b"this is not xml")

    def test_english_invoice_money_and_dates(self) -> None:
        raw = "\n".join(
            [
                "COMMERCIAL INVOICE",
                "Invoice Number: INV-42",
                "Invoice Date: 15 January 2024",
                "Due Date: 2024-02-15",
                "Seller: Northwind LLC",
                "Seller VAT: SE5566778899",
                "Bill To: Contoso Ltd",
                "Buyer VAT: GB123456789",
                "Item: Widget",
                "Item: Widget",
                "Description: Gadget",
                "Currency: USD",
                "Subtotal: 1,234.50",
                "Tax: 0.10",
                "Invoice Total: USD 1,234.60",
                "Amount Paid: 34.60",
                "Balance Due: 1,200.00",
                "Ship To: Warehouse",
            ]
        )
        self.assert_fields(
            parse_text(raw),
            currency="USD",
            supplier="Northwind LLC",
            supplier_tax_id="SE5566778899",
            buyer="Contoso Ltd",
            buyer_tax_id="GB123456789",
            date="2024-01-15",
            number="INV-42",
            subtotal="1234.50",
            tax="0.10",
            total="1234.60",
            paid="34.60",
            balance="1200.00",
            item="Widget; Gadget",
            document_type="invoice",
        )
        day_first = "\n".join(
            [
                "INVOICE",
                "Invoice Number: D-1",
                "Invoice Date: 13/01/2024",
                "Seller: A",
                "Buyer: B",
                "Total Due: 15.00",
            ]
        )
        parsed = parse_text(day_first)
        self.assertEqual(parsed["date"], "2024-01-13")
        self.assertEqual(parsed["total"], "")
        self.assertEqual(parsed["balance"], "15.00")
        month_first = day_first.replace("13/01/2024", "01/13/2024")
        self.assertEqual(parse_text(month_first)["date"], "2024-01-13")
        ambiguous = day_first.replace("13/01/2024", "01/02/2024")
        self.assertEqual(parse_text(ambiguous)["date"], "")
        due_only = "\n".join(
            [
                "INVOICE",
                "Invoice Number: D-2",
                "Due Date: 2024-08-01",
                "Seller: A",
                "Buyer: B",
                "Invoice Total: 10.00",
                "Currency: USD",
            ]
        )
        self.assertEqual(parse_text(due_only)["date"], "")
        self.assertEqual(parse_text(due_only)["total"], "10.00")

    def test_excluded_titles_and_unknown_text(self) -> None:
        credit = "\n".join(
            [
                "CREDIT NOTE",
                "Credit Note Number: CN-7",
                "Credit Note Date: 2 February 2024",
                "Seller: A",
                "Buyer: B",
                "Invoice Total: 10.00",
                "Currency: GBP",
            ]
        )
        parsed = parse_text(credit)
        self.assertEqual(parsed["document_type"], "credit_note")
        self.assertEqual(parsed["number"], "CN-7")
        self.assertEqual(parsed["date"], "2024-02-02")
        self.assertEqual(parsed["currency"], "GBP")

        quote = "\n".join(
            [
                "QUOTATION",
                "Quote Number: Q-9",
                "Quote Date: 3 March 2024",
                "Seller: A",
                "Buyer: B",
                "Total: 50.00",
                "Currency: EUR",
            ]
        )
        parsed = parse_text(quote)
        self.assertEqual(parsed["document_type"], "quote")
        self.assertEqual(parsed["number"], "Q-9")
        self.assertEqual(parsed["date"], "2024-03-03")
        self.assertNotEqual(parsed["document_type"], "invoice")

        proforma = "\n".join(
            [
                "PRO FORMA INVOICE",
                "Proforma Number: PF-1",
                "Proforma Date: 4 April 2024",
                "Seller: A",
                "Buyer: B",
                "Invoice Total: 10.00",
                "Currency: USD",
            ]
        )
        parsed = parse_text(proforma)
        self.assertEqual(parsed["document_type"], "proforma")
        self.assertEqual(parsed["number"], "PF-1")
        self.assertEqual(parsed["date"], "2024-04-04")

        unknown = parse_text("Weekly grocery list\nMilk\nTotal people: 4\nTotal: 4\n")
        self.assert_fields(unknown)
        self.assert_fields(parse_text("  \n"))
        with self.assertRaises(TypeError):
            parse_text(b"INVOICE")  # type: ignore[arg-type]

    def test_currency_symbols_and_chinese_vat_markers(self) -> None:
        yen = "\n".join(
            [
                "INVOICE",
                "Invoice Number: Y-1",
                "Invoice Date: 2024-01-31",
                "Seller: A",
                "Buyer: B",
                "Invoice Total: \u00a550.00",
            ]
        )
        parsed = parse_text(yen)
        self.assertEqual(parsed["currency"], "")
        self.assertEqual(parsed["total"], "50.00")
        dollar = yen.replace("\u00a550.00", "$50.00")
        self.assertEqual(parse_text(dollar)["currency"], "")
        self.assertEqual(parse_text(dollar)["total"], "50.00")

        domestic = "\n".join([SPECIAL_VAT, "\u9500\u552e\u65b9 \u6d4b\u8bd5"])
        parsed = parse_text(domestic)
        self.assertEqual(parsed["document_type"], "invoice")
        self.assertEqual(parsed["currency"], "CNY")
        self.assertEqual(parsed["supplier"], "")
        self.assertEqual(parsed["total"], "")

        red = "\n".join([RED_LETTER + "\u53d1\u7968", TAX_INCLUDED])
        parsed = parse_text(red)
        self.assertEqual(parsed["document_type"], "credit_note")
        self.assertEqual(parsed["currency"], "CNY")
        self.assertEqual(parsed["buyer"], "")

        not_vat = RENMINBI + " \u00a5100"
        self.assert_fields(parse_text(not_vat))

        mixed = "\n".join(
            [
                "INVOICE",
                "Invoice Number: M-1",
                "Invoice Date: 2024-01-15",
                "Seller: A",
                "Buyer: B",
                "Currency: USD",
                "Invoice Total: 10.00",
                SPECIAL_VAT,
            ]
        )
        parsed = parse_text(mixed)
        self.assertEqual(parsed["document_type"], "invoice")
        self.assertEqual(parsed["currency"], "")
        self.assertEqual(parsed["total"], "10.00")


if __name__ == "__main__":
    unittest.main()


class StripeLayoutTest(unittest.TestCase):
    INVOICE = """IDLSAUKV-0007 · $8.00 USD due November 25, 2026 Page 1 of 1
Invoice
Invoice number IDLSAUKV-0007
Date of issue November 25, 2026
Date due November 25, 2026
Company X Corp.
Address 1 865 FM1209, Building 2
Address 2 Bastrop, TX 78602
Bill to
PENGFEI DENG
425 High Street
$8.00 USD due November 25, 2026
Description Qty Unit price Amount
X Premium (per Period)
Nov 25–Dec 25, 2026
1 $8.00 $8.00
Subtotal $8.00
Total $8.00
Amount due $8.00 USD"""

    RECEIPT = """Page 1 of 2
Receipt
Invoice number 5442206E-0036
Receipt number 2291-4410
Date paid November 12, 2026
OpenAI OpCo, LLC
1455 3rd Street
Bill to
PENGFEI DENG
Description Qty Unit price Amount
ChatGPT Pro Subscription (per seat)
Nov 12–Dec 12, 2026
1 $200.00 $200.00
Unused time on ChatGPT Pro Subscription after 12 Nov 2026
1 -$16.60
Subtotal $183.40
Sales tax $0.00
Total $183.40
Amount paid $183.40"""

    def test_invoice_reads_unlabelled_seller_buyer_item_and_zero_tax(self):
        fields = intake_formats.parse_text(self.INVOICE)
        self.assertEqual(fields["supplier"], "X Corp.")
        self.assertEqual(fields["buyer"], "PENGFEI DENG")
        self.assertEqual(fields["item"], "X Premium (per Period)")
        self.assertEqual((fields["total"], fields["tax"], fields["currency"]), ("8.00", "0.00", "USD"))

    def test_receipt_uses_paid_date_and_keeps_printed_tax(self):
        fields = intake_formats.parse_text(self.RECEIPT)
        self.assertEqual(fields["supplier"], "OpenAI OpCo, LLC")
        self.assertEqual(fields["date"], "2026-11-12")
        self.assertEqual(fields["item"], "ChatGPT Pro Subscription (per seat)")
        self.assertEqual(fields["tax"], "0.00")
        self.assertEqual(fields["currency"], "")

    def test_other_layouts_are_untouched(self):
        fields = intake_formats.parse_text("Invoice\nInvoice number A-1\nSupplier: Acme Ltd\nTotal 10.00 EUR")
        self.assertEqual(fields["supplier"], "Acme Ltd")
        self.assertEqual(fields["buyer"], "")

    def test_provider_receipts_without_an_invoice_number(self):
        from processing import route_text_fields
        for seller, item in (("Anthropic, PBC", "Claude Pro"), ("OpenAI, LLC", "ChatGPT Plus"),
                             ("X Corp.", "X Premium"), ("Amazon Web Services, Inc.", "Amazon EC2")):
            with self.subTest(seller=seller):
                raw = f"""Receipt
Receipt number
TEST-002
Date paid: 10 December 2026
{seller}
Bill to:
Demo LLC
{item} 1 $20.00 $20.00
Amount paid
$20.00 USD"""
                fields = route_text_fields(raw)
                self.assertEqual((fields["supplier"], fields["buyer"], fields["item"]), (seller, "Demo LLC", item))
                self.assertEqual((fields["number"], fields["date"]), ("TEST-002", "2026-12-10"))
                self.assertEqual((fields["document_type"], fields["currency"], fields["paid"]),
                                 ("receipt", "USD", "20.00"))

    def test_aws_invoice_summary(self):
        raw = """Amazon Web Services, Inc.
Invoice Summary
Invoice ID: TEST-111
Invoice Date: December 1, 2026
Address:
Attn: Demo LLC
Amazon Simple Storage Service $10.00
Total charges before tax USD 10.00
Tax USD 1.00
Total for this invoice USD 11.00
Total Amount Due USD 3.00"""
        fields = parse_text(raw)
        self.assertEqual((fields["supplier"], fields["buyer"]), ("Amazon Web Services, Inc.", "Demo LLC"))
        self.assertEqual((fields["date"], fields["number"]), ("2026-12-01", "TEST-111"))
        self.assertEqual((fields["subtotal"], fields["tax"], fields["total"], fields["balance"]),
                         ("10.00", "1.00", "11.00", "3.00"))
        self.assertEqual(fields["item"], "Amazon Simple Storage Service")

    def test_provider_names_alone_do_not_establish_an_invoice(self):
        self.assertEqual(parse_text("Anthropic, PBC\nClaude Pro\nTotal $30.00"), expect())
        receipt = "Receipt\nOpenAI, LLC\nInvoice number INV-1\nReceipt number R-1\nAmount paid $15.00"
        self.assertEqual(parse_text(receipt)["number"], "INV-1")
        self.assertEqual(parse_text(receipt)["currency"], "")
        self.assertEqual(parse_text("Quote\n" + receipt)["document_type"], "quote")
