"""Read OFD (GB/T 33190) electronic invoices from untrusted bytes.

The archive is opened in memory and never extracted. Only the XML members on
the OFD.xml -> Document.xml -> pages / tags / attachments chain are read, each
with a bounded read, and every XML member goes through the same expat parser
that refuses DTDs, entities, and external access. Field meaning is decided by
the caller; this module only returns page text, semantic tag values, and an
embedded invoice XML when one is present.
"""

from __future__ import annotations

import io
import posixpath
import re
import zipfile
import zlib
from dataclasses import dataclass, field

from intake_formats import local_name, parse_tree

__all__ = ["OfdContent", "OfdError", "read_ofd", "TAG_FIELDS"]

MAX_MEMBERS = 1000
MAX_XML_BYTES = 1_048_576
MAX_READ_BYTES = 16 * 1_048_576
MAX_DECLARED_BYTES = 256 * 1_048_576
MAX_PAGES = 25
MAX_TEXT_CHARS = 200_000
MAX_ATTACHMENTS = 16
LINE_TOLERANCE = 1.5

_BROKEN = "OFD 文件已损坏，无法读取"
_UNSAFE = "OFD 压缩包包含不安全的文件路径，已拒绝"
_TOO_BIG = "OFD 文件过大或解压后体积异常，已拒绝"

# Local element names, lowercased. Vendors differ in case, prefix, and pinyin names.
TAG_FIELDS = {
    "invoiceno": "number", "invoicenumber": "number", "fphm": "number",
    "invoicecode": "code", "fpdm": "code",
    "issuedate": "date", "issuetime": "date", "invoicedate": "date", "kprq": "date",
    "buyername": "buyer", "gmfmc": "buyer",
    "buyertaxid": "buyer_tax_id", "buyertaxno": "buyer_tax_id", "buyeridnum": "buyer_tax_id",
    "gmfnsrsbh": "buyer_tax_id",
    "sellername": "supplier", "xsfmc": "supplier",
    "sellertaxid": "supplier_tax_id", "sellertaxno": "supplier_tax_id", "selleridnum": "supplier_tax_id",
    "xsfnsrsbh": "supplier_tax_id",
    "taxexclusivetotalamount": "subtotal", "totalamwithouttax": "subtotal", "hjje": "subtotal",
    "taxtotalamount": "tax", "totaltaxam": "tax", "hjse": "tax",
    "taxinclusivetotalamount": "total", "totaltax-includedamount": "total", "jshj": "total",
    "itemname": "item", "goodsname": "item", "item": "item", "xmmc": "item",
    "note": "note", "bz": "note",
}


class OfdError(ValueError):
    """A short user-facing reason. The worker stores it on the failed row."""


@dataclass
class OfdContent:
    text: str = ""
    pages: int = 0
    tags: dict[str, list[str]] = field(default_factory=dict)
    invoice_xml: list[bytes] = field(default_factory=list)


class _Archive:
    def __init__(self, data: bytes) -> None:
        try:
            self.zip = zipfile.ZipFile(io.BytesIO(data))
            infos = self.zip.infolist()
        except (zipfile.BadZipFile, zipfile.LargeZipFile, OSError, ValueError, EOFError) as exc:
            raise OfdError(_BROKEN) from exc
        if not infos or len(infos) > MAX_MEMBERS:
            raise OfdError("OFD 压缩包内文件数量异常，已拒绝")
        self.members: dict[str, zipfile.ZipInfo] = {}
        self.folded: dict[str, str] = {}
        declared = 0
        for info in infos:
            name = info.filename
            if _unsafe_name(name):
                raise OfdError(_UNSAFE)
            if name in self.members:
                raise OfdError(_UNSAFE)
            declared += max(info.file_size, 0)
            self.members[name] = info
            self.folded.setdefault(name.casefold(), name)
        if declared > MAX_DECLARED_BYTES:
            raise OfdError(_TOO_BIG)
        self.budget = MAX_READ_BYTES

    def find(self, path: str | None) -> str | None:
        if not path:
            return None
        if path in self.members:
            return path
        return self.folded.get(path.casefold())

    def read(self, name: str) -> bytes:
        info = self.members[name]
        if info.is_dir():
            raise OfdError(_BROKEN)
        if info.flag_bits & 0x1:
            raise OfdError("OFD 文件已加密，无法读取")
        if info.file_size > MAX_XML_BYTES or info.file_size > self.budget:
            raise OfdError(_TOO_BIG)
        limit = min(MAX_XML_BYTES, self.budget)
        try:
            with self.zip.open(info) as handle:
                # The header size can lie; the bounded read is the real limit.
                payload = handle.read(limit + 1)
        except (zipfile.BadZipFile, zlib.error, NotImplementedError, RuntimeError, OSError, EOFError) as exc:
            raise OfdError(_BROKEN) from exc
        if len(payload) > limit:
            raise OfdError(_TOO_BIG)
        self.budget -= len(payload)
        return payload

    def tree(self, name: str):
        try:
            return parse_tree(_as_utf8(self.read(name)))
        except OfdError:
            raise
        except ValueError as exc:
            raise OfdError("OFD 内部 XML 无法安全解析") from exc


def _unsafe_name(name: str) -> bool:
    if not name or "\x00" in name or "\\" in name or len(name) > 512:
        return True
    if name.startswith("/") or re.match(r"[A-Za-z]:", name):
        return True
    return any(part == ".." for part in name.split("/"))


def _as_utf8(payload: bytes) -> bytes:
    head = payload[:200]
    declared = re.search(br"""encoding\s*=\s*['"](gb2312|gbk|gb18030)['"]""", head, re.I)
    if not declared:
        return payload
    text = payload.decode("gb18030", errors="replace")
    text = re.sub(r"""encoding\s*=\s*['"][^'"]+['"]""", 'encoding="UTF-8"', text, count=1)
    return text.encode("utf-8")


def _resolve(base: str, ref: str | None) -> str | None:
    ref = (ref or "").strip().replace("\\", "/")
    if not ref:
        return None
    if ref.startswith("/"):
        path = posixpath.normpath(ref.lstrip("/"))
    else:
        path = posixpath.normpath(posixpath.join(base, ref))
    if path in (".", "") or path.startswith("../") or path == "..":
        return None
    return path


def _attr(node, name: str) -> str:
    for key, value in node.attrib.items():
        if local_name(key) == name:
            return value
    return ""


def _children(node, name: str) -> list:
    return [child for child in node if local_name(child.tag) == name]


def _descendants(node, name: str) -> list:
    return [item for item in node.iter() if local_name(item.tag) == name]


def _first_text(node, name: str) -> str:
    for item in _descendants(node, name):
        if item.text.strip():
            return item.text.strip()
    return ""


def _numbers(raw: str, count: int) -> list[float]:
    values = []
    for token in (raw or "").replace(",", " ").split()[:count]:
        try:
            values.append(float(token))
        except ValueError:
            values.append(0.0)
    return values + [0.0] * (count - len(values))


def _page_objects(tree) -> list[tuple[str, float, float, str]]:
    """Return (object id, y, x, text) per TextCode, in page coordinates."""
    found = []
    for obj in _descendants(tree, "TextObject"):
        left, top = _numbers(_attr(obj, "Boundary"), 2)
        oid = _attr(obj, "ID").strip()
        for code in _children(obj, "TextCode"):
            text = code.text.replace("\x00", "")
            if not text.strip():
                continue
            x, y = (_numbers(_attr(code, key), 1)[0] for key in ("X", "Y"))
            found.append((oid, top + y, left + x, text.strip()))
    return found


def _lines(items: list[tuple[str, float, float, str]]) -> list[str]:
    lines: list[list[tuple[float, str]]] = []
    anchor = None
    for _oid, y, x, text in sorted(items, key=lambda item: (item[1], item[2])):
        if anchor is None or y - anchor > LINE_TOLERANCE:
            lines.append([])
            anchor = y
        lines[-1].append((x, text))
    return [" ".join(text for _x, text in sorted(line)) for line in lines]


class _Reader:
    def __init__(self, data: bytes) -> None:
        self.archive = _Archive(data)
        self.objects: dict[tuple[str, str], str] = {}
        self.by_id: dict[str, str] = {}
        self.owner: dict[str, str] = {}

    def run(self) -> OfdContent | None:
        root_name = self.archive.find("OFD.xml")
        if root_name is None:
            raise OfdError(_BROKEN)
        ofd = self.archive.tree(root_name)
        doc_root = ""
        for body in _descendants(ofd, "DocBody"):
            doc_root = _first_text(body, "DocRoot")
            if doc_root:
                break
        document_name = self.archive.find(_resolve("", doc_root))
        if document_name is None:
            return None
        document = self.archive.tree(document_name)
        base = posixpath.dirname(document_name)
        content = OfdContent()
        content.invoice_xml = self._attachments(document, base)
        content.text, content.pages = self._pages(document, base)
        content.tags = self._tags(document, base)
        if not (content.text or content.tags or content.invoice_xml):
            return None
        return content

    def _templates(self, document, base: str) -> dict[str, list]:
        templates = {}
        for node in _descendants(document, "TemplatePage"):
            name = self.archive.find(_resolve(base, _attr(node, "BaseLoc")))
            tid = _attr(node, "ID").strip()
            if name and tid and tid not in templates and len(templates) < MAX_PAGES:
                templates[tid] = _page_objects(self.archive.tree(name))
                self._index(tid, templates[tid])
        return templates

    def _index(self, page_id: str, items) -> None:
        for oid, _y, _x, text in items:
            if not oid:
                continue
            key = (page_id, oid)
            self.objects[key] = self.objects.get(key, "") + text
            # IDs are document-wide in OFD; a repeated ID on another page is not merged.
            if self.owner.setdefault(oid, page_id) == page_id:
                self.by_id[oid] = self.objects[key]

    def _pages(self, document, base: str) -> tuple[str, int]:
        pages = [node for wrapper in _descendants(document, "Pages") for node in _children(wrapper, "Page")]
        if len(pages) > MAX_PAGES:
            raise OfdError("OFD 页数超过 25 页，请拆分后导入")
        templates = self._templates(document, base)
        texts = []
        for page in pages:
            name = self.archive.find(_resolve(base, _attr(page, "BaseLoc")))
            if name is None:
                continue
            tree = self.archive.tree(name)
            page_id = _attr(page, "ID").strip()
            items = _page_objects(tree)
            self._index(page_id, items)
            for ref in _descendants(tree, "Template"):
                items = templates.get(_attr(ref, "TemplateID").strip(), []) + items
            texts.append("\n".join(_lines(items)))
        text = "\n\n".join(texts).strip()
        return text[:MAX_TEXT_CHARS], len(pages)

    def _tags(self, document, base: str) -> dict[str, list[str]]:
        index_name = self.archive.find(_resolve(base, _first_text(document, "CustomTags")))
        if index_name is None:
            return {}
        index = self.archive.tree(index_name)
        tag_base = posixpath.dirname(index_name)
        values: dict[str, list[str]] = {}
        for entry in _descendants(index, "CustomTag")[:MAX_ATTACHMENTS]:
            loc = _first_text(entry, "FileLoc") or _attr(entry, "FileLoc")
            name = self.archive.find(_resolve(tag_base, loc))
            if name is None:
                continue
            for node in self.archive.tree(name).iter():
                key = TAG_FIELDS.get(local_name(node.tag).casefold())
                if not key:
                    continue
                refs = _children(node, "ObjectRef")
                if refs:
                    value = "".join(self._lookup(_attr(ref, "PageRef").strip(), ref.text.strip()) for ref in refs)
                elif not node.children:
                    value = node.text
                else:
                    continue
                value = " ".join(value.split())
                if value:
                    values.setdefault(key, []).append(value[:500])
        return values

    def _lookup(self, page_id: str, oid: str) -> str:
        return self.objects.get((page_id, oid)) or self.by_id.get(oid, "")

    def _attachments(self, document, base: str) -> list[bytes]:
        candidates: list[str] = []
        listing = self.archive.find(_resolve(base, _first_text(document, "Attachments")))
        if listing is not None:
            attach_base = posixpath.dirname(listing)
            for entry in _descendants(self.archive.tree(listing), "Attachment"):
                loc = _first_text(entry, "FileLoc") or _attr(entry, "FileLoc")
                name = self.archive.find(_resolve(attach_base, loc))
                fmt = _attr(entry, "Format").casefold()
                if name and (name.casefold().endswith(".xml") or fmt == "xml") and name not in candidates:
                    candidates.append(name)
        for name in self.archive.members:
            folded = name.casefold()
            if "/attachs/" in "/" + folded and folded.endswith(".xml") and name not in candidates:
                if not folded.endswith("/attachments.xml"):
                    candidates.append(name)
        found = []
        for name in candidates[:MAX_ATTACHMENTS]:
            payload = self.archive.read(name)
            if re.search(rb"<(?:[\w.-]+:)?EInvoice[\s>]", payload[:4096]):
                found.append(payload)
        return found


def read_ofd(data: bytes) -> OfdContent | None:
    """Return the readable content of an OFD, or None when it has no document body.

    Raises ``OfdError`` (a ``ValueError``) with a short Chinese reason when the
    archive is malformed, unsafe, or over a limit.
    """
    try:
        return _Reader(bytes(data)).run()
    except OfdError:
        raise
    except (zipfile.BadZipFile, zlib.error, NotImplementedError, RuntimeError, EOFError, OSError) as exc:
        raise OfdError(_BROKEN) from exc
