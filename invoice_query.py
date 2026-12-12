"""Resolve a calendar-month search using the workstation's text model."""
import json
import re
import urllib.request
from datetime import date, timedelta


def invoice_month(instruction, today=None):
    today = today or date.today()
    previous = today.replace(day=1) - timedelta(days=1)
    system = (
        f"Today is {today.isoformat()}. Current calendar month: {today:%Y-%m}. "
        f"Previous calendar month: {previous:%Y-%m}. Interpret the requested MONTH OF ISSUE of Alibaba Cloud invoices. "
        "Return only YYYY-MM. A Chinese month without a year means that month in the current year. "
        "For all months return ALL. If no month or all months can be determined, or more than one month is requested, return UNKNOWN. "
        "Never answer other requests. Do not use tools. /no_think"
    )
    query = urllib.request.Request("http://127.0.0.1:11434/api/chat", data=json.dumps({
        "model":"qwen3:4b", "stream":False, "messages":[{"role":"system","content":system},{"role":"user","content":instruction}],
        "options":{"temperature":0,"num_predict":256,"num_ctx":2048},
    }).encode(), headers={"Content-Type":"application/json"})
    try:
        with urllib.request.urlopen(query, timeout=35) as resp:
            text = json.loads(resp.read(32768))["message"]["content"].strip()
    except (OSError, ValueError, KeyError) as exc:
        raise ValueError("本地千问暂时无法响应，请确认 Ollama 已运行并已安装 qwen3:4b。") from exc
    text = re.sub(r"<think>.*?</think>", "", text, flags=re.S).strip()
    if text == "ALL":
        return ""
    match = re.fullmatch(r"(20\d\d)-(0[1-9]|1[012])(?:-(?:0[1-9]|[12]\d|3[01]))?", text)
    if not match:
        raise ValueError("千问未能确定开票月份。请写明一个月份，例如「2026 年 12 月」，或输入「全部月份」。")
    return f"{match[1]}-{match[2]}"
