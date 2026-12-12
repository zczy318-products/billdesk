"""Browser entry points, independent of the workspace and device APIs."""
import json
import os
from html import escape
from pathlib import Path
from string import Template

from fastapi import FastAPI
from fastapi.responses import FileResponse, HTMLResponse
from fastapi.staticfiles import StaticFiles


HANDOFF_HEADERS = {
    "Cache-Control": "no-store", "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
    "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
}


def handoff(root: Path, filename: str) -> FileResponse:
    return FileResponse(root / "resources" / filename, headers=HANDOFF_HEADERS)


def register_routes(app: FastAPI, root: Path) -> None:
    static = root / "static"
    enabled = os.environ.get("BILLDESK_LEGACY_WEB", "1") != "0"
    if not enabled or not (static / "index.html").is_file():
        resources = root / "resources"
        template = Template((resources / "invite.html").read_text(encoding="utf-8"))
        labels = json.loads((resources / "invite.zh-CN.json").read_text(encoding="utf-8"))
        page = template.substitute({key: escape(value) for key, value in labels.items()})

        @app.get("/")
        def invitation():
            return HTMLResponse(page, headers=HANDOFF_HEADERS)

        @app.get("/invite.js")
        def invite_script():
            return handoff(root, "pairing.js")

        return

    @app.get("/")
    def index():
        return FileResponse(static / "index.html")

    @app.get("/resources/service.en.json")
    def service_messages():
        return FileResponse(root / "resources/service.en.json", media_type="application/json")

    @app.get("/assets/ledger-mark.png")
    def mark():
        return FileResponse(root / "mobile/assets/brand/ledger-mark.png")

    @app.get("/assets/figures.ttf")
    def figures():
        return FileResponse(root / "mobile/assets/fonts/BarlowCondensed-ExtraBold.ttf", media_type="font/ttf")

    @app.get("/assets/font-license.txt")
    def font_license():
        return FileResponse(root / "mobile/assets/fonts/OFL.txt", media_type="text/plain")

    app.mount("/static", StaticFiles(directory=static), name="static")
