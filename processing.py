import io
import os
import re
import unicodedata
from datetime import date
from decimal import Decimal, InvalidOperation
from functools import lru_cache
from pathlib import Path

import pypdfium2 as pdfium
from PIL import Image, ImageOps
from client_classification import ALLOWED_CATEGORIES, CATEGORY_RULES
from invoice_layout import PdfTextLayout, printed_invoice

os.environ.setdefault("PADDLE_PDX_DISABLE_MODEL_SOURCE_CHECK", "True")
ROOT = Path(__file__).resolve().parent
MODELS_DIR = Path(os.environ.get("BILLDESK_MODELS") or (ROOT / "models"))
CATEGORIES = list(ALLOWED_CATEGORIES)
# Ledger-owner dimensions. They ride in the same string map and never split amounts.
CLASSIFICATION_FIELDS = ["client_id", "client_name", "direction", "invoice_kind", "tags"]
LEGACY_FIELDS = ["supplier", "date", "number", "item", "category", "total", "tax"]
EXTRA_FIELDS = [
    "currency", "supplier_tax_id", "buyer", "buyer_tax_id", "subtotal",
    "paid", "balance", "document_type",
]
FIELDS = LEGACY_FIELDS + EXTRA_FIELDS + CLASSIFICATION_FIELDS + ["expense_kind", "advanced_by"]
EMPTY = dict.fromkeys(FIELDS, "")
_LEGACY_EMPTY = dict.fromkeys(LEGACY_FIELDS, "")
CURRENCIES = frozenset("""
AED AFN ALL AMD ANG AOA ARS AUD AWG AZN BAM BBD BDT BGN BHD BIF BMD BND BOB
BRL BSD BTN BWP BYN BZD CAD CDF CHF CLP CNY COP CRC CUP CVE CZK DJF DKK DOP
DZD EGP ERN ETB EUR FJD FKP GBP GEL GHS GIP GMD GNF GTQ GYD HKD HNL HTG HUF
IDR ILS INR IQD IRR ISK JMD JOD JPY KES KGS KHR KMF KPW KRW KWD KYD KZT LAK
LBP LKR LRD LSL LYD MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR MWK MXN MYR MZN
NAD NGN NIO NOK NPR NZD OMR PAB PEN PGK PHP PKR PLN PYG QAR RON RSD RUB RWF
SAR SBD SCR SDG SEK SGD SHP SLE SOS SRD SSP STN SVC SYP SZL THB TJS TMT TND
TOP TRY TTD TWD TZS UAH UGX USD UYU UZS VES VND VUV WST XAF XCD XOF XPF YER
ZAR ZMW ZWL
""".split())
BLOCKED_TYPES = frozenset({"quote", "proforma", "credit_note", "unsupported"})
_CURRENCY_ALIASES = {"RMB": "CNY", "CNH": "CNY", "RENMINBI": "CNY", "YUAN": "CNY", "人民币": "CNY"}
_TYPE_ALIASES = {
    "invoice": "invoice", "receipt": "receipt", "credit": "credit_note", "creditnote": "credit_note",
    "credit_note": "credit_note", "quote": "quote", "quotation": "quote",
    "proforma": "proforma", "proformainvoice": "proforma", "unsupported": "unsupported",
}
MONEY = r"-?\d[\d,]*(?:\.\d{1,2})?"
MAX_PAGES = 25
MAX_PIXELS = 32_000_000
_DATE_TEXT = r"\d{4}\s*[-./年]\s*\d{1,2}\s*[-./月]\s*\d{1,2}\s*日?|\d{4}\s*[-./]?\d{4}"
_NUMBER_TEXT = r"[A-Z0-9][A-Z0-9-]{3,48}"
_PARTY_VALUE = r"[^\n:]{2,80}"
_ITEM_HEADERS = {"规格型号", "单位", "数量", "单价", "金额", "税率", "税额", "项目名称", "商品名称"}


@lru_cache(maxsize=1)
def engine():
    from paddleocr import PaddleOCR

    names = {k: f"PP-OCRv5_mobile_{k}" for k in ("det", "rec")}
    models_root = Path(os.environ.get("BILLDESK_MODELS") or MODELS_DIR)
    return PaddleOCR(text_detection_model_name=names["det"],
                     text_detection_model_dir=str(models_root / names["det"]),
                     text_recognition_model_name=names["rec"],
                     text_recognition_model_dir=str(models_root / names["rec"]),
                     use_doc_orientation_classify=False, use_doc_unwarping=False,
                     use_textline_orientation=False, device="cpu", enable_mkldnn=False,
                     cpu_threads=4)


def recognize(image):
    import numpy as np

    image.thumbnail((2600, 2600))
    pixels = np.ascontiguousarray(np.asarray(image.convert("RGB"))[:, :, ::-1])
    result = next(iter(engine().predict(pixels)))
    return "\n".join(result["rec_texts"])


def render_pdf_page(data: bytes, page_number: int) -> bytes:
    """Render a 1-based PDF page to PNG bytes in its original colors for desktop preview."""
    with pdfium.PdfDocument(data) as doc:
        if not 1 <= page_number <= len(doc):
            raise IndexError("PDF page out of range")
        page = doc[page_number - 1]
        try:
            scale = min(2.0, 2200 / max(page.get_size()))
            bitmap = page.render(scale=scale)
            try:
                image = bitmap.to_pil()
                buf = io.BytesIO()
                image.save(buf, format="PNG")
                return buf.getvalue()
            finally:
                bitmap.close()
        finally:
            page.close()


def canonical_currency(value):
    text = str(value or "").strip()
    text = _CURRENCY_ALIASES.get(text, _CURRENCY_ALIASES.get(text.upper(), text.upper()))
    return text if text in CURRENCIES else ""


def canonical_type(value):
    key = re.sub(r"[\s_-]+", "", str(value or "").strip().lower())
    return _TYPE_ALIASES.get(key, "")


def positive_domestic(text):
    """True when the text itself shows a Chinese invoice, not merely a currency symbol."""
    compact = re.sub(r"\s+", "", text or "")
    if "电子发票" in compact or "增值税" in compact:
        return True
    markers = ("发票号码", "价税合计", "纳税人识别号", "销售方", "购买方", "开票日期")
    return sum(marker in compact for marker in markers) >= 2


def ambiguous_symbol(text):
    return re.search(
        r"[$€£]|\b(?:USD|EUR|GBP|JPY|HKD)\b|美元|欧元|英镑|日元|港币", text or "", re.I,
    ) is not None


def ambiguous_dollar(text, currency):
    """A bare $ is not evidence of USD."""
    if currency != "USD":
        return False
    if re.search(r"\bUSD\b|US\$|美元", text or "", re.I):
        return False
    return "$" in (text or "")


def sniff_document(data):
    """Identify a file from its bytes. Filename and Content-Type are ignored."""
    if not data or not isinstance(data, (bytes, bytearray)):
        return ""
    blob = bytes(data)
    if blob.startswith(b"%PDF-"):
        return "application/pdf"
    if blob.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if blob.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if len(blob) >= 12 and blob.startswith(b"RIFF") and blob[8:12] == b"WEBP":
        return "image/webp"
    if _is_ofd(blob):
        return "application/ofd"
    if _is_xml(blob):
        return "application/xml"
    return ""


def _is_ofd(blob):
    if not blob.startswith(b"PK\x03\x04"):
        return False
    start = 0
    for _ in range(32):
        pos = blob.find(b"PK\x03\x04", start)
        if pos < 0 or pos + 30 > len(blob) or pos > 1_000_000:
            return False
        name_len = int.from_bytes(blob[pos + 26:pos + 28], "little")
        if 0 < name_len <= 180 and pos + 30 + name_len <= len(blob):
            name = blob[pos + 30:pos + 30 + name_len]
            if name == b"OFD.xml" or name.endswith(b"/OFD.xml"):
                return True
        start = pos + 4
    return False


def _is_xml(blob):
    if blob.startswith((b"PK", b"%PDF-", b"\x89PNG", b"\xff\xd8\xff", b"RIFF")):
        return False
    sample = blob[:8000]
    if sample.startswith((b"\xff\xfe", b"\xfe\xff")):
        sample = sample.decode("utf-16", errors="replace").encode("utf-8")
    elif b"\x00" in sample[:400]:
        return False
    if sample.startswith(b"\xef\xbb\xbf"):
        sample = sample[3:]
    head = sample.lstrip()
    lowered = head[:400].lower()
    if lowered.startswith(b"<!doctype") or b"<!entity" in lowered or lowered.startswith(b"<html"):
        return False
    if head.startswith(b"<?xml"):
        return b"<html" not in lowered
    return re.match(br"<\s*[A-Za-z_][\w:.-]{0,40}", head) is not None


def fields_from_parser(parsed, raw=""):
    fields = EMPTY.copy()
    if not isinstance(parsed, dict):
        fields["document_type"] = "unsupported"
        return fields
    for key in EXTRA_FIELDS + ["supplier", "date", "number", "item", "total", "tax"]:
        if parsed.get(key) is not None and str(parsed.get(key)).strip():
            fields[key] = str(parsed.get(key)).strip()
    fields["currency"] = canonical_currency(fields["currency"])
    if ambiguous_dollar(raw, fields["currency"]):
        fields["currency"] = ""
    explicit = str(parsed.get("document_type") or "").strip()
    fields["document_type"] = canonical_type(explicit)
    if explicit and not fields["document_type"]:
        fields["document_type"] = "unsupported"
    fields["category"] = suggest_category(fields["item"])[0]
    return fields


def receipt_title(raw):
    for line in (raw or '').splitlines():
        title = ' '.join(line.split()).casefold()
        if title and not re.fullmatch(r'page \d+ of \d+|第 ?\d+ ?页.*', title):
            return title in ('receipt', 'payment receipt', '收据', '付款收据', '付款回单')
    return False


def route_text_fields(raw, legacy=None, layout=False):
    fields = _route_text_fields(raw, legacy, layout)
    if receipt_title(raw) and fields.get('document_type') not in ('quote', 'proforma', 'credit_note'):
        fields['document_type'] = 'receipt'
    return fields


def _route_text_fields(raw, legacy=None, layout=False):
    text = unicodedata.normalize("NFKC", raw or "")
    if legacy is None:
        legacy = extract(text)
    domestic = layout or positive_domestic(text)
    expense = re.search(r"(?:账单编号|单据编号)\s*:", text) and re.search(
        r"(?:含税总额|总金额|含税金额)\s*:", text)
    if domestic or expense:
        fields = dict(legacy)
        currency_tokens = re.findall(
            r"(?:币种|货币|currency)\s*:?\s*([A-Z]{3})(?![A-Za-z])|"
            r"(?<![A-Za-z0-9-])([A-Z]{3})\s*(?=\d)|"
            r"\d[\d,.]*\s+([A-Z]{3})(?![A-Za-z])", text, re.I)
        explicit = {token.upper() for group in currency_tokens for token in group
                    if token.upper() in CURRENCIES}
        if re.search(r"人民币|\bRMB\b", text, re.I):
            explicit.add("CNY")
        fields["currency"] = next(iter(explicit)) if len(explicit) == 1 else ""
        if not explicit and domestic and not ambiguous_symbol(text):
            fields["currency"] = "CNY"
        fields["document_type"] = "invoice"
        for pattern, doc_type in ((r"红字发票|负数发票|红字电子|红字数电", "credit_note"),
                                  (r"^\s*形式发票", "proforma"), (r"^\s*报价单", "quote")):
            if re.search(pattern, text, re.M):
                fields["document_type"] = doc_type
                break
        _, buyers = _parties(text)
        if len(buyers) == 1 and not fields.get("buyer"):
            fields["buyer"] = buyers[0]
        for key, party in (("supplier_tax_id", "销售方?|销方"), ("buyer_tax_id", "购买方?|购方")):
            if fields.get(key):
                continue
            ids = _labeled(text, rf"(?:{party})(?:纳税人?识别号|统一社会信用代码)", r"[A-Z0-9]{8,30}")
            if len(ids) == 1:
                fields[key] = ids[0]
        if not fields.get("subtotal"):
            nets = re.findall(r"(?m)^\s*(?:不含税金额|合计金额|金额)\s*:\s*[¥￥]?\s*(\d[\d,]*\.\d{2})\s*$", text)
            if len(nets) == 1:
                fields["subtotal"] = nets[0].replace(",", "")
        return fields
    try:
        from intake_formats import parse_text
        parsed = parse_text(raw or "")
    except Exception:
        return legacy
    if not isinstance(parsed, dict):
        return legacy
    return fields_from_parser(parsed, raw)


def _read_xml(data):
    from intake_formats import parse_xml

    # Keep the actual source available for comparison in the review dialog.
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        encoding = "utf-16"
    elif re.search(br"""encoding\s*=\s*['"](?:gb2312|gbk|gb18030)['"]""", data[:150], re.I):
        encoding = "gb18030"
    else:
        encoding = "utf-8-sig"
    raw = data.decode(encoding, errors="replace")
    try:
        format_id, parsed = parse_xml(data)
    except ValueError:
        return raw, "待核对 XML", 1, {**EMPTY, "document_type": "unsupported"}
    source = {"cn_einvoice": "数电发票 XML", "peppol_bis3": "Peppol BIS 3 XML"}.get(format_id, "待支持 XML")
    return raw, source, 1, fields_from_parser(parsed, raw)


_OFD_RED = re.compile(r"红字发票|负数发票|红字电子|红字数电")


def _ofd_amount(value):
    text = unicodedata.normalize("NFKC", value or "")
    text = re.sub(r"[\s,¥元]|人民币|CNY|RMB", "", text)
    match = re.fullmatch(r"(-?)(\d{1,12}(?:\.\d{1,2})?)", text)
    return match[1] + match[2] if match else ""


def _ofd_date(value):
    match = re.search(_DATE_TEXT, unicodedata.normalize("NFKC", value or ""))
    return _parse_date(match[0]) if match else ""


def _ofd_tax_id(value):
    text = re.sub(r"\s+", "", unicodedata.normalize("NFKC", value or "")).upper()
    return text if re.fullmatch(r"[0-9A-Z]{15,20}", text) else ""


def _ofd_number(value):
    text = re.sub(r"\s+", "", unicodedata.normalize("NFKC", value or "")).upper()
    return text if re.fullmatch(_NUMBER_TEXT, text) else ""


def _ofd_name(value):
    text = " ".join(unicodedata.normalize("NFKC", value or "").split())
    return text if 2 <= len(text) <= 120 else ""


_OFD_CLEANERS = {
    "number": _ofd_number, "date": _ofd_date, "supplier": _ofd_name, "buyer": _ofd_name,
    "supplier_tax_id": _ofd_tax_id, "buyer_tax_id": _ofd_tax_id,
    "subtotal": _ofd_amount, "tax": _ofd_amount, "total": _ofd_amount,
}


def _ofd_tag_fields(tags):
    """One clean value per field. Repeated tags that disagree, or an unreadable value, stay blank."""
    fields = {}
    for key, clean in _OFD_CLEANERS.items():
        cleaned = [clean(value) for value in tags.get(key, [])]
        if cleaned and all(cleaned) and len(set(cleaned)) == 1:
            fields[key] = cleaned[0]
    items = _unique(_ofd_name(value) for value in tags.get("item", []))
    if items:
        fields["item"] = "; ".join(items)[:300]
    return fields


def _read_ofd(data):
    from ofd_reader import read_ofd

    content = read_ofd(data)
    unsupported = {**EMPTY, "document_type": "unsupported"}
    if content is None:
        return "", "OFD 原件", 0, unsupported
    text = content.text
    for payload in content.invoice_xml:
        xml_raw, source, _pages, fields = _read_xml(payload)
        if source == "数电发票 XML":
            return text or xml_raw, "OFD 内嵌数电 XML", content.pages or 1, fields
    tagged = _ofd_tag_fields(content.tags)
    if tagged.get("number") and (tagged.get("total") or tagged.get("supplier")):
        fields = {**EMPTY, **(route_text_fields(text) if text else {})}
        fields.update(tagged)
        fields["currency"] = "CNY"
        red = _OFD_RED.search(re.sub(r"\s+", "", text)) or fields["total"].startswith("-")
        fields["document_type"] = "credit_note" if red else "invoice"
        fields["category"] = suggest_category(fields["item"])[0]
        return text, "OFD 解析", content.pages, fields
    if text:
        return text, "OFD 文本", content.pages, route_text_fields(text)
    return "", "OFD 原件", content.pages, unsupported


def persist_fields(fields, raw=""):
    """Fill storage keys. CNY is added only when a domestic text never named a currency."""
    incoming = dict(fields or {})
    domestic = positive_domestic(raw)
    had_currency = "currency" in incoming
    had_type = "document_type" in incoming
    out = {key: str(incoming.get(key) or "").strip() for key in FIELDS}
    if had_currency:
        out["currency"] = canonical_currency(incoming.get("currency"))
        if ambiguous_dollar(raw, out["currency"]):
            out["currency"] = ""
    elif domestic and not ambiguous_symbol(raw):
        out["currency"] = "CNY"
    else:
        out["currency"] = ""
    if had_type:
        explicit = str(incoming.get("document_type") or "").strip()
        out["document_type"] = canonical_type(explicit)
        if explicit and not out["document_type"]:
            out["document_type"] = "unsupported"
    elif domestic and "发票" in re.sub(r"\s+", "", raw or ""):
        out["document_type"] = "invoice"
    else:
        out["document_type"] = canonical_type(out.get("document_type", ""))
    if not out.get("category"):
        out["category"] = suggest_category(out.get("item", ""), "" if out.get("item") else raw)[0]
    return out


def read_document(data, kind, progress):
    sniffed = sniff_document(data)
    if sniffed == "application/xml":
        return _read_xml(data)
    if sniffed == "application/ofd":
        return _read_ofd(data)
    if kind != "application/pdf":
        with Image.open(io.BytesIO(data)) as image:
            if image.width * image.height > MAX_PIXELS:
                raise ValueError("Image exceeds the 32 megapixel limit.")
            text = recognize(ImageOps.exif_transpose(image))
            return text, "PaddleOCR", 1, route_text_fields(text)
    with pdfium.PdfDocument(data) as doc:
        if not 1 <= len(doc) <= MAX_PAGES:
            raise ValueError("PDF must contain between 1 and 25 pages.")
        texts, methods = [], set()
        invoice_fields = None
        for i in range(len(doc)):
            progress(f"{i+1} / {len(doc)}")
            page = doc[i]
            try:
                layer = page.get_textpage()
                try:
                    text = layer.get_text_bounded().strip()
                    if len(doc) == 1 and "电子发票" in re.sub(r"\s+", "", text):
                        invoice_fields = extract_invoice_layout(layer)
                finally:
                    layer.close()
                if len(re.sub(r"\W", "", text)) < 12:
                    scale = min(2, 2400 / max(page.get_size()))
                    bitmap = page.render(scale=scale)
                    try:
                        text = recognize(bitmap.to_pil())
                    finally:
                        bitmap.close()
                    methods.add("PaddleOCR")
                else:
                    methods.add("PDF 文本")
                texts.append(text)
            finally:
                page.close()
        raw = "\n\n".join(texts)
        legacy = invoice_fields or extract(raw)
        return raw, " + ".join(sorted(methods)), len(doc), route_text_fields(raw, legacy, layout=invoice_fields is not None)


def extract_invoice_layout(layer):
    """Read a single electronic VAT invoice whose labels and values were drawn separately."""
    grid = PdfTextLayout(layer)
    anchors = grid.invoice_anchors()
    if not anchors:
        return None
    number, issued, small, item, spec, total = anchors
    values = {"发票号码": grid.after(number), "开票日期": grid.after(issued)}
    printed_total = re.fullmatch(r"(?:¥\s*)?(" + MONEY + ")", grid.after(small))
    if printed_total:
        values["含税总额"] = printed_total[1]
    height = item[3] - item[1]

    # Locate the seller explicitly. The buyer often appears in the filename.
    names = sorted(box for box in grid.boxes("名称") if box[1] > item[3])
    if len(names) == 2:
        seller = names[1]
        sale_marks = grid.boxes("销")
        tax_ids = [box for box in grid.boxes("识别号") if box[0] > seller[2] and item[3] < box[3] < seller[1]]
        if len(tax_ids) == 1 and any(0 < seller[0] - mark[0] < 4 * height
                                    and abs(seller[1] - mark[1]) < 2 * height for mark in sale_marks):
            values["供应商"] = grid.cell(seller[2] + 0.5, tax_ids[0][3] + height / 2,
                                      None, seller[3] + height / 2)

    subtotals = [box for box in grid.boxes("合计") if total[3] < box[1] < item[1]]
    pair = None
    if len(subtotals) == 1:
        subtotal = subtotals[0]
        values["商品名称"] = grid.cell(None, subtotal[3] + height / 2,
                                    spec[0] - height / 3, item[1] - height / 4)
        currency = r"¥\s*(" + MONEY + ")"
        pair = re.fullmatch(currency + r"\s*" + currency, grid.after(subtotal))

    fields = extract("\n".join(f"{label}：{value}" for label, value in values.items() if value))
    if pair and fields["total"]:
        net, tax = (Decimal(value.replace(",", "")) for value in pair.groups())
        if net + tax == Decimal(fields["total"]):
            fields["tax"] = format(tax, "f")
            fields["subtotal"] = format(net, "f")
    printed = printed_invoice(grid)
    if printed:
        fields.update(buyer=printed["buyer"]["name"], buyer_tax_id=printed["buyer"]["tax_id"],
                      supplier_tax_id=printed["seller"]["tax_id"])
    return fields


def suggest_category(item, text=""):
    """Pick one expense category from keywords. Ambiguous or unknown stays blank."""
    source = (item or "").strip() or (text or "").strip()
    if not source:
        return "", "未发现明确的费用类别关键词，请人工选择"
    # Cloud hosting is its own category and wins over a generic word in the same line.
    cloud = re.search(r"云计算|云服务器|云服务|云主机|对象存储", source)
    if cloud:
        return "云服务费", f"依据「{cloud[0]}」建议为云服务费"
    hits = []
    for category, words in CATEGORY_RULES:
        for word in words:
            if word in source:
                hits.append((category, word))
                break
    found = {category for category, _word in hits}
    if len(found) == 1:
        category, word = next(hit for hit in hits if hit[0] in found)
        return category, f"依据「{word}」建议为{category}"
    if len(found) > 1:
        return "", "同时匹配多个费用类别，请人工选择"
    return "", "未发现明确的费用类别关键词，请人工选择"


def _unique(values):
    found = []
    for value in values:
        value = (value or "").strip(" ：:;")
        if value and value not in found:
            found.append(value)
    return found


def _labeled(text, labels, pattern):
    expression = rf"(?:{labels})(?![\u3400-\u9fffA-Za-z])[ \t:：]*\n?[ \t:：]*({pattern})"
    return _unique(match.group(1) for match in re.finditer(expression, text, re.I))


def _parse_date(raw):
    compact = re.sub(r"\s+", "", raw or "")
    match = re.fullmatch(r"(\d{4})[-./年](\d{1,2})[-./月](\d{1,2})日?", compact)
    if match is None:
        match = re.fullmatch(r"(\d{4})[-./]?(\d{2})(\d{2})", compact)
    if match is None:
        return ""
    try:
        return date(*map(int, match.groups())).isoformat()
    except ValueError:
        return ""


def _dates(text, labels):
    found = []
    for value in _labeled(text, labels, _DATE_TEXT):
        parsed = _parse_date(value)
        if parsed and parsed not in found:
            found.append(parsed)
    return found


def _clean_party(value):
    value = re.split(r"纳税人|统一社会|识别号|地址|电话", value or "", maxsplit=1)[0]
    return value.strip(" ：:;")


def _parties(text):
    """Collect seller and buyer names without treating one as the other."""
    sellers, buyers = [], []
    pending = None
    seller_direct = re.compile(
        r"(?:供应商(?:名称)?|销售方?名称|销方名称|收款单位|supplier|vendor)[ \t:：]*(" + _PARTY_VALUE + ")",
        re.I,
    )
    buyer_direct = re.compile(
        r"(?:购买方?名称|购方名称|买方名称|受票方名称|buyer(?:\s+name)?)[ \t:：]*(" + _PARTY_VALUE + ")",
        re.I,
    )
    short_seller = re.compile(r"(?<![售买])销名称[ \t:：]*(" + _PARTY_VALUE + ")")
    short_buyer = re.compile(r"(?<![售买])购名称[ \t:：]*(" + _PARTY_VALUE + ")")
    bare_name = re.compile(r"(?:^|\s)名称[ \t:：]+(" + _PARTY_VALUE + ")")
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if re.search(r"项目名称|商品名称|货物或应税劳务", line):
            pending = None
            continue
        seller = seller_direct.search(line)
        buyer = buyer_direct.search(line)
        if seller and not buyer:
            sellers.append(_clean_party(seller.group(1)))
            pending = "seller"
            continue
        if buyer and not seller:
            buyers.append(_clean_party(buyer.group(1)))
            pending = "buyer"
            continue
        short_hits = list(short_seller.finditer(line)) + list(short_buyer.finditer(line))
        if short_hits:
            for match in short_seller.finditer(line):
                sellers.append(_clean_party(match.group(1)))
            for match in short_buyer.finditer(line):
                buyers.append(_clean_party(match.group(1)))
            continue
        if re.search(r"销售方|销方|卖方", line) and not re.search(r"购买方|购方|买方|受票方", line):
            pending = "seller"
        elif re.search(r"购买方|购方|买方|受票方", line) and not re.search(r"销售方|销方|卖方", line):
            pending = "buyer"
        name = bare_name.search(line)
        if name and pending:
            (sellers if pending == "seller" else buyers).append(_clean_party(name.group(1)))
    return _unique(sellers), _unique(buyers)


def _first_amount(snippet):
    for amount in re.finditer(r"(?:人民币|CNY|RMB|[¥￥])?\s*(" + MONEY + ")", snippet):
        value = amount.group(1).replace(",", "")
        if re.fullmatch(r"\d{9,}", value):
            continue
        return value
    return ""


# Known fields end the current amount. A following line counts even when OCR dropped the colon.
_FIELD_LABEL = (
    r"价税合计|含税总额|含税金额|应付金额|应付合计|总金额|实付金额|合计税额|税额合计|税额|金额|税率|数量|单价|"
    r"发票号码|发票代码|发票号|单据编号|账单编号|纳税人识别号|统一社会信用代码|识别号|"
    r"(?:开票|打印|账单|认证|到期)?日期|商品名称|项目名称|服务内容|规格型号|摘要|"
    r"(?:购买方|销售方|销方|购方|供应商)(?:名称)?|"
    r"invoice\s*(?:no\.?|number)|tax\s*amount|grand\s*total|amount\s*due|date"
)
_NEXT_FIELD = re.compile(
    r"(?<![\u3400-\u9fffA-Za-z])(?:" + _FIELD_LABEL + r")"
    r"(?:[ \t]*[（(][^）)\n]{0,16}[)）])?[ \t]*[:：]"
    r"|\n[ \t]*(?:" + _FIELD_LABEL + r")(?![\u3400-\u9fffA-Za-z])",
    re.I,
)


def _amounts(text, labels):
    """Read the amount that belongs to a label. A later 小写 is used only when this label has none."""
    found = []
    for match in re.finditer(rf"(?:{labels})", text, re.I):
        window = text[match.end():match.end() + 96]
        boundary = _NEXT_FIELD.search(window)
        if boundary:
            window = window[:boundary.start()]
        small = re.search(r"[（(]\s*小写\s*[)）]|小写", window)
        head = window[:small.start()] if small and small.start() <= 48 else window[:32]
        value = _first_amount(head)
        if not value and small and small.start() <= 48:
            value = _first_amount(window[small.end():small.end() + 32])
        if value and value not in found:
            found.append(value)
    return found


def extract(text):
    """Fallback reader for a plain Chinese expense invoice. Ambiguous values stay blank."""
    normalized = unicodedata.normalize("NFKC", text or "").replace("\r", "")
    normalized = re.sub(r"(?<=[\u3400-\u9fff])[ \t]+(?=[\u3400-\u9fff])", "", normalized)
    fields = _LEGACY_EMPTY.copy()
    sellers, _buyers = _parties(normalized)
    if len(sellers) == 1:
        fields["supplier"] = sellers[0]
    tax_ids = {value.upper() for value in _labeled(
        normalized, r"纳税人识别号|统一社会信用代码|识别号", r"[0-9A-Z]{8,30}")}
    numbers = [value for value in _labeled(
        normalized, r"发票号码|发票号|单据编号|账单编号|invoice\s*(?:no\.?|number)", _NUMBER_TEXT)
        if value.upper() not in tax_ids]
    if len(numbers) == 1:
        fields["number"] = numbers[0]
    issued = _dates(normalized, r"开票日期")
    if len(issued) == 1:
        fields["date"] = issued[0]
    elif not issued:
        other = _dates(normalized, r"账单日期|(?<!开票)(?<!打印)(?<!认证)(?<!到期)日期|date")
        if len(other) == 1:
            fields["date"] = other[0]
    items = [value for value in _labeled(
        normalized, r"商品名称|项目名称|服务内容|摘要|description", r"[^\n:]{2,120}")
        if value not in _ITEM_HEADERS]
    if len(items) == 1:
        fields["item"] = items[0]
    totals = _amounts(normalized, r"价税合计")
    if not totals:
        totals = _amounts(normalized, r"含税总额|应付金额|应付合计|总金额|实付金额|grand total|amount due")
    if len(totals) == 1:
        fields["total"] = totals[0]
    taxes = _amounts(normalized, r"税额合计|合计税额")
    if not taxes:
        taxes = _amounts(normalized, r"税额|tax amount")
    if len(taxes) == 1:
        fields["tax"] = taxes[0]
    fields["category"] = suggest_category(fields["item"])[0]
    return fields


def review_issues(f):
    issues = []
    if not f["supplier"].strip():
        issues.append("缺少供应商")
    try:
        date.fromisoformat(f["date"])
    except ValueError:
        issues.append("日期缺失或无效")
    if not f["category"] or f["category"] not in CATEGORIES:
        issues.append("请选择类别")
    values = {}
    for key, label in (("total","含税金额"), ("tax","税额")):
        if key == "tax" and not f[key]:
            continue
        try:
            if not re.fullmatch(r"\d{1,12}(?:\.\d{1,2})?", f[key]):
                raise InvalidOperation
            values[key] = Decimal(f[key])
        except InvalidOperation:
            issues.append(f"{label}缺失或格式无效")
    if "tax" in values and "total" in values and values["tax"] > values["total"]:
        issues.append("税额超过含税金额")
    if canonical_currency(f.get("currency")) not in CURRENCIES:
        issues.append("币种缺失或不是已识别的货币代码")
    if canonical_type(f.get("document_type")) in BLOCKED_TYPES:
        issues.append("报价、形式发票、贷项或无法识别的单据不能入账")
    seller_tax = re.sub(r"\s+", "", str(f.get("supplier_tax_id") or "")).upper()
    buyer_tax = re.sub(r"\s+", "", str(f.get("buyer_tax_id") or "")).upper()
    if seller_tax and seller_tax == buyer_tax:
        issues.append("购销双方纳税人识别号冲突")
    return issues


def approval_issues(fields, raw="", duplicate=False, identity_conflict=False):
    """Field, document, and duplicate reasons that block approval."""
    issues = list(review_issues(fields))
    if problem := document_problem(raw or ""):
        issues.append(problem)
    if duplicate:
        issues.append("同一供应商已有此编号的已复核单据")
    if identity_conflict:
        issues.append("纳税人识别号与其他已复核供应商冲突")
    return issues


def document_problem(raw):
    numbers = re.findall(r"(?:单据编号|账单编号|发票号码|发票号)[\s:：]*([A-Z0-9][A-Z0-9-]{3,48})", raw, re.I)
    if len({n.upper() for n in numbers}) > 1:
        return "识别到多个单据编号，请拆成一单一文件再导入"
    return None
