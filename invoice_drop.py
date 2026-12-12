"""Receive completed invoice downloads in a local workspace."""
import argparse
import csv
import hashlib
import io
import os
import re
import stat
import tempfile
import unicodedata
import zipfile
from contextlib import closing
from datetime import date
from decimal import Decimal
from functools import lru_cache
from pathlib import Path, PurePosixPath

import pypdfium2 as pdfium

from invoice_layout import invoice_transcript
from processing import extract, fields_from_parser, sniff_document

PDF_LIMIT = 20 * 1024 * 1024
ZIP_LIMIT = 80 * 1024 * 1024
MANIFEST = "账期核对清单.csv"
COLUMNS = ("消费账期", "开票日期", "开票方", "票面金额（元）", "归属本账期金额（元）", "发票PDF相对路径")


def directory(workspace):
    workspace = Path(workspace).expanduser().resolve()
    workspace.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = workspace / "待导入"
    path.mkdir(mode=0o700, exist_ok=True)
    if path.is_symlink() or not path.is_dir():
        raise ValueError("收票目录不可用")
    return path


def read_file(path):
    limit = ZIP_LIMIT if path.suffix.lower() == ".zip" else PDF_LIMIT
    fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
            raise ValueError("文件超过大小限制或无法读取")
        data = stream.read(limit + 1)
        if len(data) != info.st_size or len(data) > limit:
            raise ValueError("文件正在写入，请稍后刷新")
        return data


def publish(workspace, name, data):
    name = Path(name).name
    target = directory(workspace) / name
    kind = sniff_document(data)
    if kind == "application/ofd":
        valid = len(data) <= PDF_LIMIT
    elif kind == "application/xml":
        valid = len(data) <= PDF_LIMIT
    elif target.suffix.lower() == ".zip" or (kind == "" and data.startswith(b"PK")):
        valid = len(data) <= ZIP_LIMIT and zipfile.is_zipfile(io.BytesIO(data))
    else:
        valid = kind == "application/pdf" and len(data) <= PDF_LIMIT
    if not valid or name.startswith("."):
        raise ValueError("请选择完整的 PDF、XML、OFD 或 ZIP 文件")
    with tempfile.NamedTemporaryFile(dir=target.parent, prefix=".receiving-") as temp:
        temp.write(data)
        temp.flush()
        os.fsync(temp.fileno())
        try:
            os.link(temp.name, target)
        except FileExistsError:
            if read_file(target) != data:
                raise ValueError("目录中已有同名的其他文件，请换一个文件名")
            return False
    return True


def normalized(value):
    return "".join(unicodedata.normalize("NFKC", value or "").split())


def money(value):
    text = normalized(value).removeprefix("¥")
    if not re.fullmatch(r"-?(?:\d{1,12}|\d{1,3}(?:,\d{3})+)(?:\.\d{1,2})?", text):
        raise ValueError("金额格式无法核对")
    return Decimal(text.replace(",", ""))


def official_periods(lines, total):
    """Only publish allocations when the visible bill lines account for the entire gross."""
    amounts = {}
    try:
        for line in lines:
            bill = line["bill"]
            if re.fullmatch(r"20\d\d(?:0[1-9]|1[0-2])", bill):
                month = bill[:4] + "-" + bill[4:]
            else:
                consumed = re.fullmatch(r"(\d{4}-\d{2}-\d{2})(?:\s+\d{2}:\d{2}:\d{2})?(?:\s*[~～至]\s*(\d{4}-\d{2}-\d{2}))?", line["consumed"])
                if not consumed:
                    return {}
                start = date.fromisoformat(consumed[1])
                if consumed[2]:
                    end = date.fromisoformat(consumed[2])
                    if end < start or end.replace(day=1) != start.replace(day=1):
                        return {}
                month = start.strftime("%Y-%m")
            amounts[month] = amounts.get(month, Decimal(0)) + money(line["amount"])
        face = money(total)
    except (ValueError, KeyError):
        return {}
    if sum(amounts.values()) != face or any(value * face < 0 for value in amounts.values()):
        return {}
    return {month: format(value, ".2f") for month, value in sorted(amounts.items())}


def pack_original(name, data, row, periods):
    table = io.StringIO(newline="")
    writer = csv.writer(table)
    writer.writerow(COLUMNS)
    for month, value in sorted(periods.items()):
        writer.writerow((month, row["date"], row["seller"], row["amount"], value, name))
    stream = io.BytesIO()
    with zipfile.ZipFile(stream, "w") as archive:
        # Stable ZIP headers make re-exporting the same invoice idempotent.
        archive.writestr(zipfile.ZipInfo(name), data)
        archive.writestr(zipfile.ZipInfo(MANIFEST), table.getvalue().encode("utf-8-sig"))
    return stream.getvalue()


def invoice(data):
    if not data.startswith(b"%PDF-") or b"%%EOF" not in data[-4096:]:
        raise ValueError("PDF 文件不完整")
    view = invoice_transcript(data)
    if view:
        number, gross, seller, dated = view["number"], view["total"], view["seller"]["name"], view["date"]
    else:
        with pdfium.PdfDocument(data) as doc:
            if not 1 <= len(doc) <= 25:
                raise ValueError("无法读取电子发票页数")
            with closing(doc[0]) as page, closing(page.get_textpage()) as layer:
                raw = layer.get_text_bounded()
        if "发票" not in normalized(raw):
            raise ValueError("未识别到电子发票，可在收件箱导入扫描件")
        fields = extract(raw)
        number, gross, seller, dated = (fields[key] for key in ("number", "total", "supplier", "date"))
    number = normalized(number)
    issued = re.fullmatch(r"(\d{4})[-./年](\d{1,2})[-./月](\d{1,2})日?", normalized(dated))
    if not re.fullmatch(r"\d{8}|\d{20}", number) or not issued or not seller:
        raise ValueError("未能核实票号、开票日期或开票方，可在收件箱手动导入")
    return {"number": number, "date": date(*map(int, issued.groups())).isoformat(), "seller": seller,
            "amount": format(money(gross), ".2f")}


def archive_members(archive):
    members = {}
    expanded = 0
    if len(archive.infolist()) > 500:
        raise ValueError("压缩包条目过多")
    for info in archive.infolist():
        name = info.filename
        path = PurePosixPath(name)
        if info.is_dir() or name.startswith("__MACOSX/") or path.name.startswith("."):
            continue
        if path.is_absolute() or ".." in path.parts or "\\" in name or name in members or info.flag_bits & 1:
            raise ValueError("压缩包文件路径重复、无效或已加密")
        expanded += info.file_size
        if expanded > ZIP_LIMIT or info.file_size > PDF_LIMIT:
            raise ValueError("压缩包展开后超过文件大小限制")
        members[name] = info
    return members


def download_original(data, number):
    if data.startswith(b"%PDF-"):
        return data
    if not data.startswith(b"PK") or not re.fullmatch(r"\d{8}|\d{20}", number or ""):
        raise ValueError("阿里云未返回有效 PDF")
    try:
        with zipfile.ZipFile(io.BytesIO(data), metadata_encoding="gb18030") as archive:
            members = archive_members(archive)
            pdfs = [name for name in members if name.lower().endswith(".pdf") and "说明函" not in name
                    and "附件" not in PurePosixPath(name).parts]
            matches = [name for name in pdfs if re.search(r"(?<!\d)" + number + r"(?!\d)", PurePosixPath(name).name)]
            choices = matches or pdfs
            if len(choices) == 1:
                content = archive.read(members[choices[0]])
                if content.startswith(b"%PDF-"):
                    return content
    except (zipfile.BadZipFile, UnicodeError, RuntimeError) as exc:
        raise ValueError("发票压缩包无法读取") from exc
    raise ValueError("压缩包内无法唯一匹配所选发票")


def periods_from_manifest(archive, members):
    if MANIFEST not in members:
        return None
    if members[MANIFEST].file_size > 1024 * 1024:
        raise ValueError("账期清单过大")
    with archive.open(members[MANIFEST]) as stream, io.TextIOWrapper(stream, encoding="utf-8-sig", newline="") as lines:
        table = csv.DictReader(lines)
        if not set(COLUMNS).issubset(table.fieldnames or []):
            raise ValueError("账期清单缺少列")
        rows = {}
        for row in table:
            name = row[COLUMNS[5]]
            if name not in members or not name.lower().endswith(".pdf"):
                raise ValueError("账期清单指向的 PDF 不在压缩包内")
            rows.setdefault(name, []).append(row)
        if not rows:
            raise ValueError("账期清单没有发票")
        return rows


def candidate(path, member, data, lines):
    row = invoice(data)
    periods = {}
    face = Decimal(row["amount"])
    for line in lines:
        month = re.fullmatch(r"(20\d\d)[年-](\d{1,2})月?", (line[COLUMNS[0]] or "").strip())
        if not month or not 1 <= int(month[2]) <= 12:
            raise ValueError("账期清单的月份无效")
        period = f"{month[1]}-{int(month[2]):02d}"
        allocated = money(line[COLUMNS[4]])
        if (period in periods or normalized(line[COLUMNS[2]]) != normalized(row["seller"])
                or line[COLUMNS[1]] != row["date"] or money(line[COLUMNS[3]]) != face
                or face * allocated < 0):
            raise ValueError("账期清单与票面不一致或月份重复")
        periods[period] = format(allocated, ".2f")
    if sum(abs(Decimal(a)) for a in periods.values()) > abs(face):
        raise ValueError("账期归属金额超过票面金额")
    return {**row, "digest": hashlib.sha256(data).hexdigest(), "file": str(path), "member": member,
            "periods": periods}


@lru_cache(maxsize=128)
def xml_candidate(path, data):
    try:
        from intake_formats import parse_xml
        raw, parsed = parse_xml(data)
    except Exception as exc:
        raise ValueError("XML 无法解析") from exc
    fields = fields_from_parser(parsed if isinstance(parsed, dict) else {}, str(raw or ""))
    if fields.get("document_type") in {"quote", "proforma", "credit_note", "unsupported"}:
        raise ValueError("XML 不是可入账发票")
    number = normalized(fields.get("number", ""))
    seller = fields.get("supplier", "")
    dated = fields.get("date", "")
    if not number or not seller or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", dated or ""):
        raise ValueError("未能核实票号、开票日期或开票方")
    if not fields.get("currency"):
        raise ValueError("XML 未确认币种")
    return {
        "number": number, "date": dated, "seller": seller,
        "amount": format(money(fields.get("total", "")), ".2f"),
        "currency": fields["currency"],
        "supplier_tax_id": fields.get("supplier_tax_id", ""),
        "buyer_tax_id": fields.get("buyer_tax_id", ""),
        "tax": fields.get("tax", ""),
        "digest": hashlib.sha256(data).hexdigest(),
        "file": str(path), "member": "", "periods": {},
    }


def scanned_file(path, signature):
    data = read_file(path)
    if sniff_document(data) == "application/ofd":
        return [], []
    if path.suffix.lower() == ".xml" or sniff_document(data) == "application/xml":
        return [xml_candidate(path, data)], []
    if path.suffix.lower() == ".pdf":
        return [candidate(path, "", data, [])], []
    with zipfile.ZipFile(io.BytesIO(data), metadata_encoding="gb18030") as archive:
        members = archive_members(archive)
        manifest = periods_from_manifest(archive, members)
        if manifest is not None:
            return [candidate(path, name, archive.read(members[name]), lines) for name, lines in manifest.items()], []
        rows, warnings = [], []
        for name, info in members.items():
            if not name.lower().endswith(".pdf") or "说明函" in name or "附件" in PurePosixPath(name).parts:
                continue
            try:
                rows.append(candidate(path, name, archive.read(info), []))
            except (ValueError, RuntimeError):
                warnings.append(f"{path.name} · {name} 未识别为电子发票")
        if not rows:
            raise ValueError("压缩包中没有可核验的发票 PDF")
        return rows, warnings


def scan(workspace):
    folder = directory(workspace)
    rows, warnings, conflicts = {}, [], set()
    for path in sorted(folder.iterdir()):
        if path.name.startswith(".") or path.suffix.lower() not in (".zip", ".pdf", ".xml", ".ofd") or path.is_symlink():
            continue
        if path.suffix.lower() == ".ofd":
            continue
        try:
            info = path.stat()
            if not stat.S_ISREG(info.st_mode):
                continue
            items, notices = scanned_file(path, (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns))
            warnings.extend(notices)
            for found in items:
                key = found["number"] if len(found["number"]) == 20 else found["digest"]
                if key in conflicts:
                    continue
                previous = rows.get(key)
                if previous:
                    merged = {**previous["periods"], **found["periods"]}
                    if (previous["digest"] != found["digest"] or any(merged[m] != v for m, v in previous["periods"].items())
                            or sum(abs(Decimal(n)) for n in merged.values()) > abs(Decimal(found["amount"]))):
                        rows.pop(key)
                        conflicts.add(key)
                        warnings.append(f"{path.name} 中有票号或归属金额冲突，请核对原件")
                        continue
                    rows[key] = {**previous, "periods": merged}
                else:
                    rows[key] = found
        except (ValueError, OSError, RuntimeError, zipfile.BadZipFile, UnicodeError, csv.Error) as exc:
            reason = str(exc) if isinstance(exc, ValueError) and not isinstance(exc, UnicodeError) else "文件不完整或暂时无法读取"
            warnings.append(f"{path.name} · {reason}")
    candidates = {}
    for row in rows.values():
        version = repr((row["digest"], sorted(row["periods"].items()))).encode()
        candidates[hashlib.sha256(version).hexdigest()] = row
    return candidates, warnings


def original(row):
    data = read_file(Path(row["file"]))
    if row["member"]:
        with zipfile.ZipFile(io.BytesIO(data), metadata_encoding="gb18030") as archive:
            members = archive_members(archive)
            if row["member"] not in members:
                raise ValueError("文件已经变化，请刷新目录")
            data = archive.read(members[row["member"]])
    if hashlib.sha256(data).hexdigest() != row["digest"]:
        raise ValueError("文件已经变化，请刷新目录")
    return data


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path, default=Path(os.environ.get("BILLDESK_DATA", Path(__file__).parent / "data")))
    parser.add_argument("files", type=Path, nargs="+")
    args = parser.parse_args()
    for source in args.files:
        created = publish(args.workspace, source.name, read_file(source))
        print(("Received " if created else "Already received ") + str(directory(args.workspace) / source.name))
