"""Read printed invoice cells from the embedded PDF text layer."""
import re
import unicodedata
from contextlib import closing

import pypdfium2 as pdfium


def joined(text):
    text = re.sub(r"(?<=[\u3400-\u9fff])\s+(?=[\u3400-\u9fff])", "", text)
    return " ".join(text.split())


class PdfTextLayout:
    def __init__(self, layer):
        self.layer = layer

    def boxes(self, label):
        matches = []
        with closing(self.layer.search(label)) as search:
            while hit := search.get_next():
                start, length = hit
                first = self.layer.get_charbox(start)
                last = self.layer.get_charbox(start + length - 1)
                matches.append((first[0], min(first[1], last[1]), last[2], max(first[3], last[3])))
        return matches

    def cell(self, left, bottom, right, top):
        text = self.layer.get_text_bounded(left, bottom, right, top)
        return joined(unicodedata.normalize("NFKC", text)).lstrip(":) ")

    def after(self, box, end=None):
        _, bottom, right, top = box
        padding = (top - bottom) / 2
        return self.cell(right + 0.5, bottom - padding, end, top + padding)

    def invoice_anchors(self):
        labels = ("发票号码", "开票日期", "小写", "项目名称", "规格型号", "价税合计")
        found = [self.boxes(label) for label in labels]
        if any(len(boxes) != 1 for boxes in found):
            return None
        number, issued, small, item, spec, total = (boxes[0] for boxes in found)
        if issued[1] > item[3] > total[3] and item[2] < spec[0]:
            return number, issued, small, item, spec, total
        return None


def line_items(grid, headers, bottom, top, height):
    layer = grid.layer
    runs = []
    for i in range(layer.count_rects()):
        left, low, right, high = layer.get_rect(i)
        middle = (low + high) / 2
        if bottom < middle < top and left < right and low < high:
            value = joined(layer.get_text_bounded(left, low, right, high))
            if value:
                runs.append((middle, left, right, value))
    lines = []
    for middle, left, right, value in sorted(runs, reverse=True):
        if not lines or lines[-1][0] - middle > height * 0.55:
            lines.append((middle, []))
        lines[-1][1].append((left, right, value))

    rows = []
    for _, runs in lines:
        row = {}
        for left, right, value in sorted(runs):
            center = (left + right) / 2
            key = "item" if left < headers["item"] else min(headers, key=lambda k: abs(headers[k] - center))
            row[key] = joined(row.get(key, "") + " " + value)
        if rows and row.keys() <= {"item", "spec"} and not row.get("item", "").startswith("*"):
            for key, value in row.items():
                rows[-1][key] = joined(rows[-1].get(key, "") + " " + value)
        else:
            rows.append(row)
    return rows


def invoice_transcript(data):
    with pdfium.PdfDocument(data) as doc:
        if len(doc) != 1:
            return None
        with closing(doc[0]) as page, closing(page.get_textpage()) as layer:
            return printed_invoice(PdfTextLayout(layer))


def printed_invoice(grid):
    anchors = grid.invoice_anchors()
    if not anchors:
        return None
    number, issued, small, item, spec, total = anchors
    height = item[3] - item[1]
    subtotals = [b for b in grid.boxes("合计") if total[3] < b[1] < item[1]]
    names = sorted(b for b in grid.boxes("名称") if item[3] < b[1] < issued[1])
    if len(names) != 2 or len(subtotals) != 1:
        return None
    subtotal = subtotals[0]
    party_marks = []
    for name, label in zip(names, ("购", "销")):
        marks = [b for b in grid.boxes(label) if 0 < name[0] - b[0] < 4 * height
                 and abs(name[1] - b[1]) < 2 * height]
        if len(marks) != 1:
            return None
        party_marks.append(marks[0])
    parties = []
    for name, end in zip(names, (party_marks[1][0] - height / 2, None)):
        ids = [b for b in grid.boxes("识别号") if name[2] < b[0] < (end or float("inf"))
               and item[3] < b[3] < name[1]]
        if len(ids) != 1:
            return None
        parties.append({
            "name": grid.cell(name[2] + 0.5, ids[0][3] + height / 2, end, name[3] + height / 2),
            "tax_id": grid.after(ids[0], end),
        })

    headers = {"item": (item[0] + item[2]) / 2, "spec": (spec[0] + spec[2]) / 2}
    for key, label in (("unit", "单位"), ("quantity", "数量"), ("price", "单价"),
                       ("net", "金额"), ("rate", "税率"), ("tax", "税额")):
        found = [b for b in grid.boxes(label) if abs(b[1] - item[1]) < height]
        if len(found) != 1:
            return None
        headers[key] = (found[0][0] + found[0][2]) / 2
    if list(headers.values()) != sorted(headers.values()):
        return None
    title = grid.boxes("电子发票")
    uppercase = grid.boxes("大写")
    issuer = grid.boxes("开票人")
    notes = grid.boxes("备注")
    split = (headers["net"] + headers["tax"]) / 2
    return {
        "title": grid.cell(None, title[0][1] - 1, number[0] - 2, title[0][3] + 1) if len(title) == 1 else "电子发票",
        "number": grid.after(number), "date": grid.after(issued),
        "buyer": parties[0], "seller": parties[1],
        "items": line_items(grid, headers, subtotal[3] + height / 2, item[1] - 0.5, height),
        "net": grid.after(subtotal, split),
        "tax": grid.cell(split, subtotal[1] - height / 2, None, subtotal[3] + height / 2),
        "total": grid.after(small),
        "uppercase": grid.after(uppercase[0], small[0] - height) if len(uppercase) == 1 else "",
        "issuer": grid.after(issuer[0]) if len(issuer) == 1 else "",
        "notes": grid.cell(notes[0][2] + height, issuer[0][3] + height, None, total[1] - height)
        if len(notes) == len(issuer) == 1 and issuer[0][3] < notes[0][1] < total[1] else "",
    }
