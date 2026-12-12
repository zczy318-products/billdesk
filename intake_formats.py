"""Parsers for supplier-invoice intake.

``parse_xml`` reads a Chinese fully-digitalized VAT e-invoice or a Peppol BIS
Billing 3.0 UBL Invoice / CreditNote. ``parse_text`` reads an English
commercial document. Application wiring belongs to other engineers; this
module only turns bytes or text into a fixed set of strings.

Money is parsed with ``decimal.Decimal`` and returned as a plain base-10
string. Values are never passed through binary float. A missing fact is an
empty string. ``document_type`` is always one of ``invoice``, ``receipt``, ``credit_note``,
``quote``, ``proforma``, or ``unsupported``.
"""

from __future__ import annotations

import base64
import re
import xml.parsers.expat as expat
from datetime import date
from decimal import Context, Decimal, InvalidOperation

__all__ = [
    "FIELD_NAMES",
    "FORMAT_CN_EINVOICE",
    "FORMAT_PEPPOL_BIS3",
    "FORMAT_UNSUPPORTED",
    "local_name",
    "parse_text",
    "parse_tree",
    "parse_xml",
]

FIELD_NAMES = (
    "currency",
    "supplier",
    "supplier_tax_id",
    "buyer",
    "buyer_tax_id",
    "date",
    "number",
    "subtotal",
    "tax",
    "total",
    "paid",
    "balance",
    "item",
    "document_type",
)

FORMAT_CN_EINVOICE = "cn_einvoice"
FORMAT_PEPPOL_BIS3 = "peppol_bis3"
FORMAT_UNSUPPORTED = "unsupported"

DOCUMENT_TYPES = ("invoice", "receipt", "credit_note", "quote", "proforma", "unsupported")

# Peppol BIS Billing 3.0 identifiers. A national CIUS may append another
# fragment after the customization id; the profile id is exact.
NS_INVOICE = "urn:oasis:names:specification:ubl:schema:xsd:Invoice-2"
NS_CREDIT_NOTE = "urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2"
NS_CBC = "urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2"
NS_CAC = "urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2"
PEPPOL_CUSTOMIZATION_ID = (
    "urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:3.0"
)
PEPPOL_PROFILE_ID = "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0"

# Bounds apply before and after one base64 unwrap. Depth and element caps stop
# nested-tag bombs; the text cap stops huge leaves. Entity expansion is not
# used as a limit because DTD and entity declarations are rejected outright.
_MAX_INPUT_BYTES = 1_048_576
_MAX_TEXT_CHARS = 1_048_576
_MAX_ELEMENTS = 20_000
_MAX_DEPTH = 48
_MAX_TEXT_INPUT = 1_048_576

_MONEY_CONTEXT = Context(prec=50, traps=[InvalidOperation])

_ISO_CODES = frozenset(
    """
    AED AFN ALL AMD ANG AOA ARS AUD AWG AZN BAM BBD BDT BGN BHD BIF BMD BND
    BOB BRL BSD BTN BWP BYN BZD CAD CDF CHF CLP CNY COP CRC CUP CVE CZK DJF
    DKK DOP DZD EGP ERN ETB EUR FJD FKP GBP GEL GHS GIP GMD GNF GTQ GYD HKD
    HNL HTG HUF IDR ILS INR IQD IRR ISK JMD JOD JPY KES KGS KHR KMF KPW KRW
    KWD KYD KZT LAK LBP LKR LRD LSL LYD MAD MDL MGA MKD MMK MNT MOP MRU MUR
    MVR MWK MXN MYR MZN NAD NGN NIO NOK NPR NZD OMR PAB PEN PGK PHP PKR PLN
    PYG QAR RON RSD RUB RWF SAR SBD SCR SDG SEK SGD SHP SLE SLL SOS SRD SSP
    STN SVC SYP SZL THB TJS TMT TND TOP TRY TTD TWD TZS UAH UGX USD UYU UZS
    VES VND VUV WST XAF XCD XOF XPF YER ZAR ZMW ZWL
    """.split()
)

# Positive VAT phrases only. A yen sign, a dollar sign, or the word for
# renminbi is not enough to call a document CNY.
_VAT_MARKERS = (
    "\u589e\u503c\u7a0e\u4e13\u7528\u53d1\u7968",
    "\u589e\u503c\u7a0e\u666e\u901a\u53d1\u7968",
    "\u589e\u503c\u7a0e\u7535\u5b50\u4e13\u7528\u53d1\u7968",
    "\u589e\u503c\u7a0e\u7535\u5b50\u666e\u901a\u53d1\u7968",
    "\u7535\u5b50\u53d1\u7968\uff08\u589e\u503c\u7a0e\u4e13\u7528\u53d1\u7968\uff09",
    "\u7535\u5b50\u53d1\u7968\uff08\u666e\u901a\u53d1\u7968\uff09",
    "\u7535\u5b50\u53d1\u7968(\u589e\u503c\u7a0e\u4e13\u7528\u53d1\u7968)",
    "\u7535\u5b50\u53d1\u7968(\u666e\u901a\u53d1\u7968)",
    "\u4ef7\u7a0e\u5408\u8ba1",
    "\u7eb3\u7a0e\u4eba\u8bc6\u522b\u53f7",
    "\u53d1\u7968\u76d1\u5236\u7ae0",
    "\u5168\u7535\u53d1\u7968",
)
_RED_MARKER = "\u7ea2\u5b57"

_CN_SIGNALS = (
    ("Header", "EIid"),
    ("Header", "IsBlueInvoice"),
    ("Header", "InherentLabel", "InIssuType"),
    ("EInvoiceData", "SellerInformation"),
    ("EInvoiceData", "BuyerInformation"),
    ("EInvoiceData", "BasicInformation"),
    ("EInvoiceData", "IssuItemInformation"),
    ("TaxSupervisionInfo", "InvoiceNumber"),
    ("TaxSupervisionInfo", "IssueTime"),
)

_MONTHS = {
    "jan": 1,
    "january": 1,
    "feb": 2,
    "february": 2,
    "mar": 3,
    "march": 3,
    "apr": 4,
    "april": 4,
    "may": 5,
    "jun": 6,
    "june": 6,
    "jul": 7,
    "july": 7,
    "aug": 8,
    "august": 8,
    "sep": 9,
    "sept": 9,
    "september": 9,
    "oct": 10,
    "october": 10,
    "nov": 11,
    "november": 11,
    "dec": 12,
    "december": 12,
}

# Currency glyphs are removed from amounts and are never mapped to ISO codes.
_CURRENCY_SYMBOLS = re.compile("[\u0024\u00a3\u00a5\u20ac\u20a9\u20b9\uffe5]")
_UNSAFE_XML = (
    b"<!doctype",
    b"<!entity",
    b"<\x00!\x00d\x00o\x00c\x00t\x00y\x00p\x00e",
    b"<\x00!\x00e\x00n\x00t\x00i\x00t\x00y",
    b"\x00<\x00!\x00d\x00o\x00c\x00t\x00y\x00p\x00e",
    b"\x00<\x00!\x00e\x00n\x00t\x00i\x00t\x00y",
)

# (field, document identity contributed by the label, body, allow whitespace
# separator). Party labels require a colon so a sentence does not become a name.
_LINE_SPECS = (
    ("number", "credit_note", r"credit\s*note\s*(?:number|no\.?|#)", True),
    ("date", "credit_note", r"credit\s*note\s*date", True),
    ("number", "proforma", r"pro\s*-?\s*forma\s*(?:number|no\.?|#)", True),
    ("date", "proforma", r"pro\s*-?\s*forma\s*date", True),
    ("number", "quote", r"(?:quotation|quote)\s*(?:number|no\.?|#)", True),
    ("date", "quote", r"(?:quotation|quote)\s*date", True),
    (
        "number",
        "invoice",
        r"(?:invoice\s*(?:number|no\.?|#)|inv(?:oice)?\s*(?:number|no\.?|#))",
        True,
    ),
    (
        "date",
        "invoice",
        r"(?:invoice\s*date|issue\s*date|date\s*of\s*issue)",
        True,
    ),
    (
        "supplier_tax_id",
        "",
        r"(?:seller|supplier|vendor)\s+(?:vat(?:\s*(?:id|no\.?|number))?|tax\s*(?:id|no\.?|number))",
        False,
    ),
    (
        "buyer_tax_id",
        "",
        r"(?:buyer|customer)\s+(?:vat(?:\s*(?:id|no\.?|number))?|tax\s*(?:id|no\.?|number))",
        False,
    ),
    ("supplier", "", r"(?:seller|supplier|vendor|sold\s+by|from)", False),
    (
        "buyer",
        "",
        r"(?:bill(?:ed)?\s+to|sold\s+to|invoice\s+to|buyer|customer)",
        False,
    ),
    ("item", "", r"(?:item(?:\s+description)?|description|goods)", False),
    ("subtotal", "", r"(?:sub[\s-]*total|net\s+amount|taxable\s+amount)", True),
    (
        "paid",
        "",
        r"(?:amount\s+paid|paid\s+amount|total\s+paid|payments?\s+received|paid)",
        True,
    ),
    (
        "balance",
        "",
        r"(?:amount\s+due|balance\s+due|total\s+due|balance\s+outstanding|amount\s+outstanding|outstanding\s+balance|balance)",
        True,
    ),
    (
        "tax",
        "",
        r"(?:sales\s+tax|total\s+tax|tax\s+amount|vat\s+amount|gst|vat|tax)",
        True,
    ),
    (
        "total",
        "",
        r"(?:invoice\s+total|grand\s+total|total\s+amount|total)",
        True,
    ),
    ("currency", "", r"currency(?:\s+code)?", False),
)

_TITLE_RULES = (
    ("credit_note", re.compile(r"\bcredit\s+(?:note|memo|invoice)\b", re.IGNORECASE)),
    ("proforma", re.compile(r"\bpro\s*-?\s*forma(?:\s+invoice)?\b", re.IGNORECASE)),
    ("quote", re.compile(r"\b(?:quotation|quote|estimate)\b", re.IGNORECASE)),
    (
        "invoice",
        re.compile(
            r"\b(?:commercial\s+invoice|tax\s+invoice|sales\s+invoice|invoice)\b",
            re.IGNORECASE,
        ),
    ),
)


def _compile_line_matchers():
    compiled = []
    for field, identity, body, loose in _LINE_SPECS:
        separator = r"\s*(?:[:#]\s*|\s+)" if loose else r"\s*:\s*"
        pattern = re.compile(
            rf"^(?:{body}){separator}(\S.*?)\s*$",
            re.IGNORECASE,
        )
        compiled.append((field, identity, pattern))
    return tuple(compiled)


_LINE_MATCHERS = _compile_line_matchers()


def _blank(document_type: str = "unsupported") -> dict[str, str]:
    fields = {name: "" for name in FIELD_NAMES}
    fields["document_type"] = document_type
    return fields


def _clean(value: str) -> str:
    return " ".join(value.replace("\x00", " ").split())


def _unique(values: list[str]) -> list[str]:
    found: list[str] = []
    for value in values:
        if value and value not in found:
            found.append(value)
    return found


def _one(values: list[str]) -> str:
    found = _unique([_clean(value) for value in values])
    if len(found) == 1:
        return found[0]
    return ""


def _money(raw: str) -> str:
    """Return a plain decimal string, or blank when the token is not exact.

    Comma grouping and a decimal comma are accepted. The original fractional
    digits are kept. The result is never rounded to fit a binary float.
    """
    text = raw.strip().replace(" ", "").replace("\u00a0", "").replace("\u202f", "")
    if not text:
        return ""
    negative = False
    if text[0] == "(" and text[-1] == ")":
        negative = True
        text = text[1:-1]
    if text.startswith("+"):
        text = text[1:]
    elif text.startswith("-"):
        negative = True
        text = text[1:]
    if not text or re.search(r"[A-Za-z]", text):
        return ""
    if not re.fullmatch(r"\d[\d.,]*", text):
        return ""
    if "," in text and "." in text:
        if text.rfind(",") > text.rfind("."):
            text = text.replace(".", "").replace(",", ".")
        else:
            text = text.replace(",", "")
    elif "," in text:
        parts = text.split(",")
        if all(len(part) == 3 for part in parts[1:]) and parts[0].isdigit():
            text = "".join(parts)
        elif (
            len(parts) == 2
            and parts[0].isdigit()
            and parts[1].isdigit()
            and len(parts[1]) in {1, 2}
        ):
            text = parts[0] + "." + parts[1]
        else:
            return ""
    if not re.fullmatch(r"\d+(?:\.\d+)?", text):
        return ""
    try:
        number = _MONEY_CONTEXT.create_decimal(text)
    except InvalidOperation:
        return ""
    if not number.is_finite():
        return ""
    if number.copy_abs() == 0:
        if "." in text:
            return "0." + ("0" * len(text.split(".", 1)[1]))
        return "0"
    if negative:
        number = number.copy_negate()
    return format(number, "f")


def _one_money(values: list[str]) -> str:
    """Collapse duplicate amounts. Never add them.

    Same numeric value with different scale keeps the longer scale (``100.00``
    wins over ``100``). Different values blank the field.
    """
    cleaned = [_clean(value) for value in values if _clean(value)]
    if not cleaned:
        return ""
    parsed: list[tuple[Decimal, str]] = []
    for value in cleaned:
        rendered = _money(value)
        if not rendered:
            return ""
        parsed.append((Decimal(rendered), rendered))
    if len({item[0] for item in parsed}) != 1:
        return ""
    return max(parsed, key=lambda item: len(item[1].partition(".")[2]))[1]


def _ymd(year: int, month: int, day: int) -> str:
    try:
        return date(year, month, day).isoformat()
    except ValueError:
        return ""


def _iso_date(raw: str) -> str:
    """Normalize one date token to ``YYYY-MM-DD``.

    Year-first dates and dates with a month name are unambiguous. A numeric
    date is accepted only when one side is greater than 12, so ``01/02/2024``
    stays blank instead of guessing a locale.
    """
    text = _clean(raw)
    text = re.sub(r"\([^)]*\)", " ", text)
    text = re.sub(r"(\d)(?:st|nd|rd|th)\b", r"\1", text, flags=re.IGNORECASE)
    text = text.replace(",", " ")
    text = _clean(text)
    if not text:
        return ""
    match = re.fullmatch(r"(\d{4})-(\d{1,2})-(\d{1,2})(?:[T\s].*)?", text)
    if match:
        return _ymd(int(match.group(1)), int(match.group(2)), int(match.group(3)))
    match = re.fullmatch(r"(\d{4})[/.](\d{1,2})[/.](\d{1,2})", text)
    if match:
        return _ymd(int(match.group(1)), int(match.group(2)), int(match.group(3)))
    match = re.fullmatch(r"(\d{4})(\d{2})(\d{2})", text)
    if match:
        return _ymd(int(match.group(1)), int(match.group(2)), int(match.group(3)))
    match = re.fullmatch(r"(\d{1,2})\s+([A-Za-z]+)\s+(\d{4})", text)
    if match and match.group(2).lower() in _MONTHS:
        return _ymd(int(match.group(3)), _MONTHS[match.group(2).lower()], int(match.group(1)))
    match = re.fullmatch(r"([A-Za-z]+)\s+(\d{1,2})\s+(\d{4})", text)
    if match and match.group(1).lower() in _MONTHS:
        return _ymd(int(match.group(3)), _MONTHS[match.group(1).lower()], int(match.group(2)))
    match = re.fullmatch(r"(\d{1,2})[\s\-/]([A-Za-z]{3,})[\s\-/](\d{4})", text)
    if match and match.group(2).lower() in _MONTHS:
        return _ymd(int(match.group(3)), _MONTHS[match.group(2).lower()], int(match.group(1)))
    match = re.fullmatch(r"(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{4})", text)
    if match:
        first = int(match.group(1))
        second = int(match.group(2))
        year = int(match.group(3))
        if first > 12 and second <= 12:
            return _ymd(year, second, first)
        if second > 12 and first <= 12:
            return _ymd(year, first, second)
        return ""
    return ""


def _one_date(values: list[str]) -> str:
    cleaned = [_clean(value) for value in values if _clean(value)]
    if not cleaned:
        return ""
    parsed = [_iso_date(value) for value in cleaned]
    # An unreadable sibling is a conflict, not a license to keep the other one.
    if any(not item for item in parsed):
        return ""
    found = _unique(parsed)
    if len(found) == 1:
        return found[0]
    return ""


def _agree_dates(primary: list[str], secondary: list[str]) -> str:
    """Use the tax-bureau date, and the request date only when it agrees."""

    def parsed_group(values: list[str]) -> str | None:
        cleaned = [_clean(value) for value in values if _clean(value)]
        if not cleaned:
            return ""
        parsed = [_iso_date(value) for value in cleaned]
        if any(not item for item in parsed):
            return None
        found = _unique(parsed)
        if len(found) != 1:
            return None
        return found[0]

    first = parsed_group(primary)
    second = parsed_group(secondary)
    if first is None or second is None:
        return ""
    if first and second and first != second:
        return ""
    return first or second


def _agree_text(primary: list[str], secondary: list[str]) -> str:
    chosen: list[str] = []
    for group in (primary, secondary):
        found = _unique([_clean(value) for value in group])
        if not found:
            continue
        if len(found) != 1:
            return ""
        chosen.append(found[0])
    if len(set(chosen)) == 1:
        return chosen[0]
    return ""


def _local(tag: object) -> str:
    if isinstance(tag, str) and tag.startswith("{") and "}" in tag:
        return tag.rsplit("}", 1)[1]
    return str(tag)


class _Node:
    """Small element tree. Expat is used directly so entity handlers stay installed.

    The accelerated ElementTree parser does not expose its expat object, so a
    private tree is the bounded parser.
    """

    __slots__ = ("tag", "attrib", "text", "children")

    def __init__(self, tag: str, attrib: dict[str, str]) -> None:
        self.tag = tag
        self.attrib = attrib
        self.text = ""
        self.children: list[_Node] = []

    def __iter__(self):
        return iter(self.children)

    def iter(self):
        yield self
        for child in self.children:
            yield from child.iter()


def _kids(elem: _Node, name: str) -> list[_Node]:
    return [child for child in elem if _local(child.tag) == name]


def _path(elem: _Node, steps: tuple[str, ...]) -> list[_Node]:
    nodes = [elem]
    for step in steps:
        nodes = [child for node in nodes for child in _kids(node, step)]
    return nodes


def _leaves(elem: _Node, steps: tuple[str, ...]) -> list[str]:
    return [_clean(node.text or "") for node in _path(elem, steps)]


def _clark(namespace: str, name: str) -> str:
    return f"{{{namespace}}}{name}"


def _direct_ns(elem: _Node, namespace: str, name: str) -> list[_Node]:
    wanted = _clark(namespace, name)
    return [child for child in elem if child.tag == wanted]


def _uses_namespace(elem: _Node, namespace: str) -> bool:
    prefix = "{" + namespace + "}"
    for node in elem.iter():
        if node.tag.startswith(prefix):
            return True
    return False


def _fix_xml_name(name: str) -> str:
    # Expat reports a namespace as "uri}local". Store Clark notation "{uri}local".
    if "}" in name and not name.startswith("{"):
        return "{" + name
    return name


class _Tree:
    def __init__(self) -> None:
        self.root: _Node | None = None
        self._stack: list[_Node] = []
        self._depth = 0
        self._elements = 0
        self._chars = 0

    def start(self, name: str, attrs: dict[str, str]) -> None:
        self._depth += 1
        self._elements += 1
        if self._depth > _MAX_DEPTH or self._elements > _MAX_ELEMENTS:
            raise ValueError("XML exceeds size limits")
        attrib = {_fix_xml_name(key): value for key, value in attrs.items()}
        node = _Node(_fix_xml_name(name), attrib)
        self._add_chars(len(node.tag) + sum(len(key) + len(value) for key, value in attrib.items()))
        if self._stack:
            self._stack[-1].children.append(node)
        else:
            if self.root is not None:
                raise ValueError("XML is not well formed")
            self.root = node
        self._stack.append(node)

    def end(self, _name: str) -> None:
        if not self._stack:
            raise ValueError("XML is not well formed")
        self._depth -= 1
        self._stack.pop()

    def data(self, text: str) -> None:
        self._add_chars(len(text))
        if not self._stack:
            return
        current = self._stack[-1]
        # Only the element's own text is kept. Text after a child is a tail.
        if not current.children:
            current.text += text

    def _add_chars(self, count: int) -> None:
        self._chars += count
        if self._chars > _MAX_TEXT_CHARS:
            raise ValueError("XML exceeds size limits")


def _forbid_declaration(*_args: object) -> None:
    raise ValueError("DTD and entity declarations are not allowed")


def _forbid_external(*_args: object) -> int:
    raise ValueError("External XML access is not allowed")


def _looks_like_xml(blob: bytes) -> bool:
    sample = blob.lstrip()
    if sample.startswith(b"\xef\xbb\xbf"):
        sample = sample[3:].lstrip()
    if sample.startswith((b"\xff\xfe", b"\xfe\xff", b"\x00<", b"<\x00")):
        return True
    return sample.startswith(b"<")


def _unwrap_encoded(payload: bytes) -> bytes:
    """Accept raw XML bytes, or one base64 layer around those bytes.

    The XML declaration still selects the character encoding. This function
    does not decode the document to text and does not unwrap a second layer.
    """
    stripped = payload.strip()
    if _looks_like_xml(stripped):
        return stripped
    compact = re.sub(br"\s+", b"", stripped)
    if len(compact) < 16 or len(compact) % 4 != 0:
        return stripped
    if re.fullmatch(br"[A-Za-z0-9+/]+=*", compact) is None:
        return stripped
    try:
        decoded = base64.b64decode(compact, validate=True)
    except (ValueError, TypeError):
        return stripped
    if len(decoded) > _MAX_INPUT_BYTES:
        raise ValueError("XML input exceeds size limits")
    if _looks_like_xml(decoded):
        return decoded.strip()
    return stripped


def _reject_unsafe_markup(payload: bytes) -> None:
    lowered = payload.lower()
    for marker in _UNSAFE_XML:
        if marker in lowered:
            raise ValueError("DTD and entity declarations are not allowed")


def _parse_root(payload: bytes) -> _Node:
    """Parse with expat and refuse DTD, entities, and external resolution.

    Built-in entities such as ``&amp;`` still decode. No network or filesystem
    lookup is registered.
    """
    tree = _Tree()
    parser = expat.ParserCreate(namespace_separator="}")
    parser.buffer_text = True
    parser.SetParamEntityParsing(expat.XML_PARAM_ENTITY_PARSING_NEVER)
    parser.StartElementHandler = tree.start
    parser.EndElementHandler = tree.end
    parser.CharacterDataHandler = tree.data
    parser.EntityDeclHandler = _forbid_declaration
    parser.UnparsedEntityDeclHandler = _forbid_declaration
    parser.NotationDeclHandler = _forbid_declaration
    parser.StartDoctypeDeclHandler = _forbid_declaration
    parser.ExternalEntityRefHandler = _forbid_external
    try:
        parser.UseForeignDTD(False)
    except (AttributeError, expat.error):
        pass
    try:
        parser.Parse(payload, True)
    except ValueError:
        raise
    except expat.error as exc:
        message = str(exc).lower()
        if "entity" in message or "doctype" in message or "dtd" in message:
            raise ValueError("DTD and entity declarations are not allowed") from exc
        raise ValueError("XML is not well formed") from exc
    if tree.root is None or tree._stack:
        raise ValueError("XML is not well formed")
    return tree.root


def parse_tree(data: bytes) -> _Node:
    """Parse untrusted XML bytes into a bounded tree with the same refusals as ``parse_xml``.

    Other container readers (OFD) use this so every XML member gets the same
    DTD, entity, depth, element, and text limits.
    """
    payload = bytes(data)
    if len(payload) > _MAX_INPUT_BYTES:
        raise ValueError("XML input exceeds size limits")
    _reject_unsafe_markup(payload)
    return _parse_root(payload)


def local_name(tag: object) -> str:
    return _local(tag)


def _is_cn_einvoice(root: _Node) -> bool:
    if _local(root.tag) != "EInvoice":
        return False
    if any(_path(root, steps) for steps in _CN_SIGNALS):
        return True
    return any(_local(node.tag) == "IsBlueInvoice" for node in root.iter())


def _is_ubl_billing_root(root: _Node) -> bool:
    return root.tag in {_clark(NS_INVOICE, "Invoice"), _clark(NS_CREDIT_NOTE, "CreditNote")}


def _customization_ok(value: str) -> bool:
    token = value.strip()
    return token == PEPPOL_CUSTOMIZATION_ID or token.startswith(PEPPOL_CUSTOMIZATION_ID + "#")


def _is_peppol_bis3(root: _Node) -> bool:
    """Require the BIS 3.0 ids plus both UBL common namespaces.

    The customization and profile elements must be in the CBC namespace and
    must be direct children of the document. A UBL invoice that fails any of
    these checks is unsupported rather than partially read.
    """
    customization = _unique(
        [_clean(node.text or "") for node in _direct_ns(root, NS_CBC, "CustomizationID")]
    )
    profile = _unique(
        [_clean(node.text or "") for node in _direct_ns(root, NS_CBC, "ProfileID")]
    )
    if len(customization) != 1 or not _customization_ok(customization[0]):
        return False
    if profile != [PEPPOL_PROFILE_ID]:
        return False
    if not _uses_namespace(root, NS_CBC) or not _uses_namespace(root, NS_CAC):
        return False
    return True


def _norm_blue(value: str) -> str:
    token = _clean(value).upper()
    if token in {"Y", "YES", "TRUE", "1", "\u662f"}:
        return "Y"
    if token in {"N", "NO", "FALSE", "0", "\u5426"}:
        return "N"
    if token:
        return "?"
    return ""


def _blue_flag(root: _Node) -> str:
    values = [_clean(node.text or "") for node in root.iter() if _local(node.tag) == "IsBlueInvoice"]
    values.extend(_leaves(root, ("Header", "InherentLabel", "InIssuType", "LabelCode")))
    normalized = [_norm_blue(value) for value in values if value]
    if any(item == "?" for item in normalized):
        return "conflict"
    found = _unique(normalized)
    if not found:
        return "absent"
    if len(found) == 1:
        return found[0]
    return "conflict"


def _parse_cn(root: _Node) -> dict[str, str]:
    """Read one fully digitalized VAT e-invoice.

    A red-letter flag (N) is a credit note. A missing flag stays an invoice,
    which is the blue-letter default. Conflicting flags keep the other facts
    and mark the type unsupported. Currency is CNY because this schema is
    itself a positive VAT marker.
    """
    flag = _blue_flag(root)
    if flag == "N":
        document_type = "credit_note"
    elif flag in {"Y", "absent"}:
        document_type = "invoice"
    else:
        document_type = "unsupported"
    fields = _blank(document_type)
    fields["currency"] = "CNY"
    fields["supplier"] = _one(_leaves(root, ("EInvoiceData", "SellerInformation", "SellerName")))
    fields["supplier_tax_id"] = _one(
        _leaves(root, ("EInvoiceData", "SellerInformation", "SellerIdNum"))
    )
    fields["buyer"] = _one(_leaves(root, ("EInvoiceData", "BuyerInformation", "BuyerName")))
    fields["buyer_tax_id"] = _one(
        _leaves(root, ("EInvoiceData", "BuyerInformation", "BuyerIdNum"))
    )
    fields["date"] = _agree_dates(
        _leaves(root, ("TaxSupervisionInfo", "IssueTime")),
        _leaves(root, ("EInvoiceData", "BasicInformation", "RequestTime")),
    )
    fields["number"] = _agree_text(
        _leaves(root, ("TaxSupervisionInfo", "InvoiceNumber")),
        _leaves(root, ("Header", "EIid")),
    )
    fields["subtotal"] = _one_money(
        _leaves(root, ("EInvoiceData", "BasicInformation", "TotalAmWithoutTax"))
    )
    fields["tax"] = _one_money(
        _leaves(root, ("EInvoiceData", "BasicInformation", "TotalTaxAm"))
    )
    fields["total"] = _one_money(
        _leaves(root, ("EInvoiceData", "BasicInformation", "TotalTax-includedAmount"))
    )
    # Paid and balance are not facts on this document. Do not copy the total.
    fields["item"] = "; ".join(
        _unique(_leaves(root, ("EInvoiceData", "IssuItemInformation", "ItemName")))
    )
    return fields


def _status(values: list[str]) -> tuple[str, str]:
    found = _unique([_clean(value) for value in values])
    if not found:
        return "absent", ""
    if len(found) == 1:
        return "one", found[0]
    return "conflict", ""


def _party(root: _Node, wrapper: str) -> _Node | None:
    wraps = _direct_ns(root, NS_CAC, wrapper)
    if len(wraps) != 1:
        return None
    parties = _direct_ns(wraps[0], NS_CAC, "Party")
    if len(parties) != 1:
        return None
    return parties[0]


def _party_name(party: _Node | None) -> str:
    # BT-27 is the legal registration name. The trade name is only a fallback.
    if party is None:
        return ""
    legal: list[str] = []
    for entity in _direct_ns(party, NS_CAC, "PartyLegalEntity"):
        legal.extend(_clean(node.text or "") for node in _direct_ns(entity, NS_CBC, "RegistrationName"))
    state, chosen = _status(legal)
    if state == "conflict":
        return ""
    if state == "one":
        return chosen
    trade: list[str] = []
    for entity in _direct_ns(party, NS_CAC, "PartyName"):
        trade.extend(_clean(node.text or "") for node in _direct_ns(entity, NS_CBC, "Name"))
    state, chosen = _status(trade)
    return chosen if state == "one" else ""


def _party_tax_id(party: _Node | None) -> str:
    if party is None:
        return ""
    vat_ids: list[str] = []
    other_ids: list[str] = []
    for scheme in _direct_ns(party, NS_CAC, "PartyTaxScheme"):
        company_ids = [_clean(node.text or "") for node in _direct_ns(scheme, NS_CBC, "CompanyID")]
        state, company_id = _status(company_ids)
        if state == "conflict":
            return ""
        if state != "one":
            continue
        scheme_ids: list[str] = []
        for tax_scheme in _direct_ns(scheme, NS_CAC, "TaxScheme"):
            scheme_ids.extend(_clean(node.text or "") for node in _direct_ns(tax_scheme, NS_CBC, "ID"))
        scheme_state, scheme_name = _status(scheme_ids)
        if scheme_state == "one" and scheme_name.upper() == "VAT":
            vat_ids.append(company_id)
        else:
            other_ids.append(company_id)
    state, chosen = _status(vat_ids)
    if state == "one":
        return chosen
    if state == "conflict":
        return ""
    state, chosen = _status(other_ids)
    return chosen if state == "one" else ""


def _component(root: _Node, name: str) -> tuple[bool, str]:
    raw: list[str] = []
    for container in _direct_ns(root, NS_CAC, "LegalMonetaryTotal"):
        for child in _direct_ns(container, NS_CBC, name):
            text = _clean(child.text or "")
            if text:
                raw.append(text)
    if not raw:
        return False, ""
    return True, _one_money(raw)


def _tax_amount(root: _Node, currency: str) -> str:
    """Read document-level tax once. Line tax is a different fact and is not added."""
    grouped: list[tuple[str, str]] = []
    for total in _direct_ns(root, NS_CAC, "TaxTotal"):
        for amount in _direct_ns(total, NS_CBC, "TaxAmount"):
            text = _clean(amount.text or "")
            if not text:
                continue
            rendered = _money(text)
            if not rendered:
                return ""
            code = _clean(amount.attrib.get("currencyID", "")).upper()
            grouped.append((rendered, code))
    if not grouped:
        return ""
    if currency:
        matched = [money for money, code in grouped if code == currency]
        if matched:
            return _one_money(matched)
    return _one_money([money for money, _code in grouped])


def _line_items(root: _Node, line_name: str) -> str:
    names: list[str] = []
    for line in _direct_ns(root, NS_CAC, line_name):
        for item in _direct_ns(line, NS_CAC, "Item"):
            item_names = [_clean(node.text or "") for node in _direct_ns(item, NS_CBC, "Name")]
            state, chosen = _status(item_names)
            if state != "one":
                descriptions = [
                    _clean(node.text or "") for node in _direct_ns(item, NS_CBC, "Description")
                ]
                state, chosen = _status(descriptions)
            if state == "one":
                names.append(chosen)
    return "; ".join(_unique(names))


def _parse_peppol(root: _Node) -> dict[str, str]:
    """Read a BIS 3.0 invoice or credit note that already passed the id checks.

    ``TaxInclusiveAmount`` is the invoice total. ``PrepaidAmount`` is paid.
    ``PayableAmount`` is the balance still due. Those three are not substitutes
    for each other. ``DueDate`` is never the document date.
    """
    document_type = "credit_note" if root.tag == _clark(NS_CREDIT_NOTE, "CreditNote") else "invoice"
    fields = _blank(document_type)
    currency = _one(
        [_clean(node.text or "") for node in _direct_ns(root, NS_CBC, "DocumentCurrencyCode")]
    ).upper()
    fields["currency"] = currency if currency in _ISO_CODES else ""
    supplier = _party(root, "AccountingSupplierParty")
    buyer = _party(root, "AccountingCustomerParty")
    fields["supplier"] = _party_name(supplier)
    fields["supplier_tax_id"] = _party_tax_id(supplier)
    fields["buyer"] = _party_name(buyer)
    fields["buyer_tax_id"] = _party_tax_id(buyer)
    fields["date"] = _one_date(
        [_clean(node.text or "") for node in _direct_ns(root, NS_CBC, "IssueDate")]
    )
    # Direct child only: every line also has a cbc:ID.
    fields["number"] = _one(
        [_clean(node.text or "") for node in _direct_ns(root, NS_CBC, "ID")]
    )
    present, subtotal = _component(root, "TaxExclusiveAmount")
    if not present:
        _present_lines, subtotal = _component(root, "LineExtensionAmount")
    fields["subtotal"] = subtotal
    fields["tax"] = _tax_amount(root, fields["currency"])
    _present_total, total = _component(root, "TaxInclusiveAmount")
    fields["total"] = total
    _present_paid, paid = _component(root, "PrepaidAmount")
    fields["paid"] = paid
    _present_balance, balance = _component(root, "PayableAmount")
    fields["balance"] = balance
    line_name = "CreditNoteLine" if document_type == "credit_note" else "InvoiceLine"
    fields["item"] = _line_items(root, line_name)
    return fields


def parse_xml(data: bytes) -> tuple[str, dict[str, str]]:
    """Parse invoice XML into ``(format_id, fields)``.

    ``format_id`` is the structured evidence of which document was recognized:
    ``cn_einvoice``, ``peppol_bis3``, or ``unsupported``. Bytes are parsed in
    the encoding declared by the XML. One surrounding base64 layer is removed
    first. DTD declarations, entity declarations, and external access raise
    ``ValueError``. A well-formed document that is neither supported format
    returns ``unsupported`` and blank facts.
    """
    if isinstance(data, bytearray):
        payload = bytes(data)
    elif isinstance(data, bytes):
        payload = data
    else:
        raise TypeError("parse_xml expects bytes")
    if len(payload) > _MAX_INPUT_BYTES:
        raise ValueError("XML input exceeds size limits")
    payload = _unwrap_encoded(payload)
    if len(payload) > _MAX_INPUT_BYTES:
        raise ValueError("XML input exceeds size limits")
    _reject_unsafe_markup(payload)
    root = _parse_root(payload)
    if _is_cn_einvoice(root):
        return FORMAT_CN_EINVOICE, _parse_cn(root)
    if _is_ubl_billing_root(root):
        if not _is_peppol_bis3(root):
            return FORMAT_UNSUPPORTED, _blank()
        return FORMAT_PEPPOL_BIS3, _parse_peppol(root)
    return FORMAT_UNSUPPORTED, _blank()


def _match_line(line: str) -> tuple[str, str, str] | None:
    for field, identity, pattern in _LINE_MATCHERS:
        match = pattern.match(line)
        if match:
            return field, identity, match.group(1).strip()
    return None


def _title_type(lines: list[str]) -> str:
    # Titles are checked before invoice so a proforma or credit note is not
    # pulled into the invoice bucket by the word "invoice" on the same line.
    for line in lines[:30]:
        if len(line) > 80 or len(line.split()) > 8:
            continue
        if _match_line(line) is not None:
            continue
        for name, pattern in _TITLE_RULES:
            if pattern.search(line):
                return name
    return ""


def _identity_type(identity: set[str]) -> str:
    for name in ("credit_note", "proforma", "quote", "invoice"):
        if name in identity:
            return name
    return ""


def _has_vat_marker(text: str) -> bool:
    return any(marker in text for marker in _VAT_MARKERS)


def _iso_codes(value: str) -> list[str]:
    return [
        match.group(0)
        for match in re.finditer(r"\b[A-Z]{3}\b", value.upper())
        if match.group(0) in _ISO_CODES
    ]


def _split_money(value: str) -> tuple[str, list[str]]:
    codes = _iso_codes(value)
    stripped = value
    for code in _unique(codes):
        stripped = re.sub(rf"\b{code}\b", " ", stripped, flags=re.IGNORECASE)
    stripped = _CURRENCY_SYMBOLS.sub(" ", stripped)
    stripped = re.sub(r"\d+(?:[.,]\d+)?\s*%", " ", stripped)
    european = re.findall(r"\d{1,3}(?:\.\d{3})+(?:,\d+)", stripped)
    tokens = european or re.findall(r"\(?-?\d[\d,]*(?:\.\d+)?\)?", stripped)
    amount = ""
    for token in tokens:
        rendered = _money(token)
        if rendered:
            amount = rendered
    return amount, codes


def _collect_text(lines: list[str]) -> tuple[dict[str, list[str]], set[str], list[str]]:
    buckets: dict[str, list[str]] = {}
    identity: set[str] = set()
    currencies: list[str] = []
    money_fields = {"subtotal", "tax", "total", "paid", "balance"}
    for line in lines:
        matched = _match_line(line)
        if matched is None:
            continue
        field, ident, value = matched
        if ident:
            identity.add(ident)
        if field == "currency":
            currencies.extend(_iso_codes(value))
            continue
        if field in money_fields:
            amount, codes = _split_money(value)
            currencies.extend(codes)
            if amount:
                buckets.setdefault(field, []).append(amount)
            continue
        buckets.setdefault(field, []).append(_clean(value))
    return buckets, identity, currencies


_PROVIDER = re.compile(
    r"^(?:company\s*:?\s+|sold by:\s*|receipt from\s+)?"
    r"(X Corp\.?|OpenAI(?: OpCo| Ireland| Business Data)?(?:,? (?:LLC|Ltd\.?|Limited|Inc\.?))?|"
    r"Anthropic(?:,? (?:PBC|Ireland,? (?:Ltd\.?|Limited)))?|AWS|"
    r"Amazon Web Services(?:,? (?:Inc\.?|EMEA SARL|Australia Pty Ltd|Singapore Private Limited))?)$", re.I)
_PROVIDER_LABEL = re.compile(
    r"^(?:invoice (?:number|id|date)|receipt (?:number|date)|date (?:of issue|paid)|payment date|"
    r"subtotal|total|tax|sales tax|amount (?:due|paid)|total amount due|total charges|balance due):?$", re.I)
_PROVIDER_ITEM = re.compile(
    r"^(?:X Premium|ChatGPT|OpenAI API|Claude|Anthropic API|Amazon (?:EC2|S3|Elastic Compute Cloud|"
    r"Simple Storage Service)|AWS (?:Support|Lambda|Cloud|Services))\b", re.I)


def _provider_lines(lines):
    """Join split PDF labels and normalize provider-specific labels before collection."""
    result = []
    for line in lines:
        if result and _PROVIDER_LABEL.fullmatch(result[-1]) and not _PROVIDER_LABEL.fullmatch(line):
            line = result.pop() + " " + line
        line = re.sub(r"^invoice id\b", "Invoice number", line, flags=re.I)
        line = re.sub(r"^(?:total amount due|total due on this invoice)\b", "Amount due", line, flags=re.I)
        line = re.sub(r"^(?:total before tax|total excluding tax|total charges before tax)\b", "Subtotal", line, flags=re.I)
        line = re.sub(r"^(?:total charges|total for this invoice)\b", "Total", line, flags=re.I)
        result.append(line)
    return result


def _fill_provider(lines, fields, seller, buckets):
    if not fields["supplier"] and not buckets.get("supplier"):
        fields["supplier"] = seller
    if not fields["buyer"] and not buckets.get("buyer"):
        buyers = []
        for i, line in enumerate(lines[:-1]):
            if re.fullmatch(r"(?:bill(?:ed)? to|sold to|account name|address):?", line, re.I):
                value = re.sub(r"^attn:\s*", "", lines[i + 1], flags=re.I)
                if not _match_line(value) and not _PROVIDER.fullmatch(value) and not re.match(r"^\d", value):
                    buyers.append(value)
            elif match := re.match(r"^(?:attn|account name):\s*(.+)$", line, re.I):
                buyers.append(match[1])
        fields["buyer"] = _one(buyers)
    if not buckets.get("number"):
        fields["number"] = _one([m[1] for line in lines if (m := re.fullmatch(
            r"receipt\s*(?:number|no\.?|#)[: ]+([\w-]+)", line, re.I))])
    if not buckets.get("date"):
        fields["date"] = _one_date([m[1] for line in lines if (m := re.fullmatch(
            r"(?:date paid|payment date|receipt date)[: ]+(.+)", line, re.I))])
    if not fields["item"]:
        fields["item"] = "; ".join(_unique([_item_name(line) for line in lines if _PROVIDER_ITEM.match(line)]))
    if not buckets.get("total") and fields["paid"] and not fields["balance"] and fields["document_type"] == "receipt":
        fields["total"] = fields["paid"]


def _item_name(line):
    return re.split(r"\s+(?:\d+\s+)?(?:[A-Z]{3}\s+)?-?[$\u00a3\u20ac]\s*\d", line, maxsplit=1)[0]


def parse_text(raw: str) -> dict[str, str]:
    """Parse English invoice text into the shared field dict.

    Credit-note, quote, and proforma titles are excluded from ``invoice``.
    A document with none of the known titles is ``unsupported`` and its other
    fields stay blank. Due date is not a fallback for the document date.
    Domestic Chinese OCR is not field-parsed; a positive VAT marker only sets
    CNY (and the document class) so the caller can use its own Chinese parser.
    """
    if not isinstance(raw, str):
        raise TypeError("parse_text expects str")
    if len(raw) > _MAX_TEXT_INPUT:
        raise ValueError("Text input exceeds size limits")
    text = raw.lstrip("\ufeff").replace("\u00a0", " ").replace("\u202f", " ")
    lines = [line.strip() for line in text.replace("\r\n", "\n").replace("\r", "\n").split("\n")]
    lines = [line for line in lines if line]
    seller = _one([m[1] for line in lines if (m := _PROVIDER.fullmatch(line))])
    if seller:
        lines = _provider_lines(lines)
    buckets, identity, currencies = _collect_text(lines)
    title = _title_type(lines)
    if seller and title in ("", "invoice") and (buckets.get("paid") or buckets.get("total")) and any(
            re.fullmatch(r"(?:payment )?receipt(?: from .+)?", line, re.I) for line in lines[:10]):
        title = "receipt"
    ident = _identity_type(identity)
    vat = _has_vat_marker(text)
    if not title and not ident:
        if vat:
            kind = "credit_note" if _RED_MARKER in text else "invoice"
            fields = _blank(kind)
            fields["currency"] = "CNY"
            return fields
        return _blank()
    fields = _blank(title or ident)
    fields["supplier"] = _one(buckets.get("supplier", []))
    fields["supplier_tax_id"] = _one(buckets.get("supplier_tax_id", []))
    fields["buyer"] = _one(buckets.get("buyer", []))
    fields["buyer_tax_id"] = _one(buckets.get("buyer_tax_id", []))
    fields["date"] = _one_date(buckets.get("date", []))
    fields["number"] = _one(buckets.get("number", []))
    for name in ("subtotal", "tax", "total", "paid", "balance"):
        fields[name] = _one_money(buckets.get(name, []))
    fields["item"] = "; ".join(_unique(buckets.get("item", [])))
    codes = list(currencies)
    if vat:
        codes.append("CNY")
    found = _unique([code for code in codes if code in _ISO_CODES])
    fields["currency"] = found[0] if len(found) == 1 else ""
    if seller:
        _fill_provider(lines, fields, seller, buckets)
    _fill_stripe_layout(lines, fields)
    return fields


_STRIPE_TABLE = re.compile(r"^description\s+(?:qty|quantity)\s+unit\s+price\s+(?:tax\s+)?amount$", re.IGNORECASE)
_STRIPE_HEADER = re.compile(
    r"^(?:invoice|receipt)\s+number\b|^date\s+(?:of\s+issue|due|paid)\b|\bpage\s+\d+\s+of\s+\d+$"
    r"|^(?:invoice|receipt)$|\u00b7.*\b(?:due|paid)\b",
    re.IGNORECASE,
)
_STRIPE_ADDRESS = re.compile(r"^address\s+\d+\s+", re.IGNORECASE)
_STRIPE_MONEY_LINE = re.compile(r"^(?:\d+\s+)?-?[$\u00a3\u20ac]")
_STRIPE_PERIOD = re.compile(r"^[A-Z][a-z]{2}\s+\d{1,2}\s*[\u2013-]\s*(?:[A-Z][a-z]{2}\s+)?\d{1,2},\s*\d{4}$")


def _fill_stripe_layout(lines: list[str], fields: dict[str, str]) -> None:
    """Fill blanks on invoices and receipts generated by Stripe.

    The seller block sits between the header lines and "Bill to" with no label, so
    the generic label rules miss it. Only blank fields are filled.
    """
    lower = [line.lower() for line in lines]
    if "bill to" not in lower or not any(_STRIPE_TABLE.match(line) for line in lines):
        return
    bill = lower.index("bill to")
    seller = [line for line in lines[:bill] if not _STRIPE_HEADER.search(line)]
    if seller and not fields["supplier"]:
        name = seller[0]
        name = re.sub(r"^company\s+", "", name, flags=re.IGNORECASE) if len(seller) > 1 and _STRIPE_ADDRESS.match(seller[1]) else name
        fields["supplier"] = _clean(name)
    if bill + 1 < len(lines) and not fields["buyer"]:
        fields["buyer"] = _clean(lines[bill + 1])
    if not fields["date"]:
        for line in lines[:bill]:
            match = re.match(r"^date\s+paid\s+(.+)$", line, re.IGNORECASE)
            if match and _iso_date(match.group(1)):
                fields["date"] = _iso_date(match.group(1))
                break
    table = next(i for i, line in enumerate(lines) if _STRIPE_TABLE.match(line))
    items = []
    for line in lines[table + 1:]:
        if re.match(r"^(?:subtotal|total|sales tax|tax|vat|gst|amount\s+(?:due|paid))\b", line, re.IGNORECASE):
            break
        if _STRIPE_MONEY_LINE.match(line) or _STRIPE_PERIOD.match(line) or line.lower().startswith("unused time"):
            continue
        items.append(_item_name(_clean(line)))
    if items and not fields["item"]:
        fields["item"] = "; ".join(_unique(items))
    tax_lines = [line for line in lines[table:] if re.match(r"^(?:sales\s+)?tax\b|^vat\b|^gst\b", line, re.IGNORECASE)]
    if not fields["tax"] and not tax_lines and fields["total"] and fields["subtotal"] == fields["total"]:
        fields["tax"] = "0.00"
    if not fields["currency"]:
        codes = _unique(re.findall(r"\b([A-Z]{3})\b", "\n".join(lines)))
        codes = [code for code in codes if code in _ISO_CODES]
        if len(codes) == 1:
            fields["currency"] = codes[0]
