"""Drive a private local agent-browser session for the Alibaba invoice workbench."""
import asyncio
import base64
import hashlib
import json
import os
import re
import secrets
import shutil
import sys
from pathlib import Path
from urllib.parse import urlsplit

from playwright.async_api import Error as BrowserError, TimeoutError as BrowserTimeout, async_playwright
from invoice_drop import download_original, official_periods
from aliyun_portal import (READ_DETAIL, READ_PDF, READ_ROWS, RECORD_HOSTS, RECORD_URL,
                          SOURCE_FIELDS, chrome_executable, issued, pdf_link, read_oss_pdf,
                          record_url)

EMPTY = {"page": 1, "next": False, "rows": []}
ERROR = "浏览器未完成操作，请回到阿里云发票页后重试。"
ROOT = Path(__file__).resolve().parent


def _semver_key(name: str) -> tuple[int, ...]:
    nums = [int(part) for part in re.findall(r"\d+", name)]
    return tuple(nums) if nums else (0,)


def _executable_file(path: Path) -> str | None:
    try:
        if path.is_file() and os.access(path, os.X_OK):
            return str(path)
    except OSError:
        pass
    return None


def _nvm_node_bins(home: Path) -> list[Path]:
    versions_dir = home / ".nvm" / "versions" / "node"
    if not versions_dir.is_dir():
        return []
    bins: list[Path] = []
    default_alias = home / ".nvm" / "alias" / "default"
    if default_alias.is_file():
        try:
            alias = default_alias.read_text(encoding="utf-8", errors="ignore").strip()
            if alias:
                prefix = alias if alias.startswith("v") else f"v{alias}"
                matched = sorted(
                    (d for d in versions_dir.iterdir() if d.is_dir() and d.name.startswith(prefix)),
                    key=lambda d: _semver_key(d.name),
                    reverse=True,
                )
                bins.extend(d / "bin" for d in matched)
        except OSError:
            pass
    all_versions = sorted(
        (d for d in versions_dir.iterdir() if d.is_dir()),
        key=lambda d: _semver_key(d.name),
        reverse=True,
    )
    for d in all_versions:
        candidate = d / "bin"
        if candidate not in bins:
            bins.append(candidate)
    return bins


def find_agent_browser(
    *,
    env: dict[str, str] | None = None,
    home: Path | None = None,
    root: Path | None = None,
    platform_name: str | None = None,
) -> tuple[str | None, list[str]]:
    """Locate agent-browser in GUI environments (e.g. macOS Finder PATH) without login shells.

    Returns (executable_path, extra_path_dirs) so Node wrappers find their adjacent `node`.
    """
    environ = os.environ if env is None else env
    plat = sys.platform if platform_name is None else platform_name
    base_root = ROOT if root is None else Path(root)
    user_home = Path(environ.get("HOME", str(Path.home()))) if home is None else Path(home)
    names = ("agent-browser.exe", "agent-browser.cmd", "agent-browser") if plat == "win32" else ("agent-browser",)

    def with_adjacent_dirs(found: str) -> tuple[str, list[str]]:
        dirs: list[str] = []
        for d in (Path(found).parent, Path(found).resolve().parent):
            s = str(d)
            if s not in dirs:
                dirs.append(s)
        return found, dirs

    # 1. Bundled binary inside packaged backend (if shipped).
    for rel_dir in ("bin", "runtime/bin"):
        for name in names:
            hit = _executable_file(base_root / rel_dir / name)
            if hit:
                return with_adjacent_dirs(hit)

    # 2. Explicit verified environment override.
    for var in ("BILLDESK_AGENT_BROWSER", "AGENT_BROWSER_BIN"):
        explicit = environ.get(var, "").strip()
        if explicit:
            hit = _executable_file(Path(explicit).expanduser())
            if hit:
                return with_adjacent_dirs(hit)

    # 3. Current PATH.
    path_value = environ.get("PATH", "")
    found = shutil.which("agent-browser", path=path_value)
    if found:
        return with_adjacent_dirs(found)

    # 4. Small set of standard user/platform install locations (no shell startup scripts).
    search_dirs: list[Path] = []
    if plat == "win32":
        appdata = environ.get("APPDATA", "")
        localappdata = environ.get("LOCALAPPDATA", "")
        nvm_symlink = environ.get("NVM_SYMLINK", "")
        if appdata:
            search_dirs.append(Path(appdata) / "npm")
        if localappdata:
            search_dirs.append(Path(localappdata) / "Programs" / "agent-browser")
        if nvm_symlink:
            search_dirs.append(Path(nvm_symlink))
        search_dirs.append(user_home / ".volta" / "bin")
    else:
        if plat == "darwin":
            search_dirs.extend([
                Path("/opt/homebrew/bin"),
                Path("/usr/local/bin"),
                user_home / "Library" / "pnpm",
            ])
        else:
            search_dirs.extend([
                Path("/usr/local/bin"),
                user_home / ".local" / "share" / "pnpm",
            ])
        search_dirs.extend([
            user_home / ".local" / "bin",
            user_home / ".volta" / "bin",
            user_home / ".npm-global" / "bin",
            user_home / ".fnm" / "current" / "bin",
            user_home / ".local" / "share" / "fnm" / "aliases" / "default" / "bin",
        ])
        search_dirs.extend(_nvm_node_bins(user_home))

    for directory in search_dirs:
        if not directory.is_dir():
            continue
        for name in names:
            hit = _executable_file(directory / name)
            if hit:
                return with_adjacent_dirs(hit)

    return None, []


class InvoicePortal:
    def __init__(self, profile, *, session="qingzhang-aliyun", base=RECORD_URL, headed=True):
        self.profile = Path(profile).resolve()
        self.session = session
        self.base = base
        self.headed = headed
        self.lock = asyncio.Lock()
        self.page = None
        self.details = {}
        self.progress = None
        self._driver = None
        self._browser = None
        self._context = None
        self._cdp = None
        self._login = None
        self._before_login = set()
        self._work = set()
        self._detail_page = None
        self._waiting = False
        self._reauth = False

    def _billing(self, url):
        parts, base = urlsplit(url), urlsplit(self.base)
        if base.hostname in RECORD_HOSTS:
            return parts.scheme == "https" and parts.hostname in RECORD_HOSTS and not parts.username and not parts.password and parts.port in (None, 443)
        return (parts.scheme, parts.netloc) == (base.scheme, base.netloc)

    def _official(self, url, path):
        return self._billing(url) and urlsplit(url).path.rstrip("/") == path.rstrip("/")

    def _landing(self, url):
        parts = urlsplit(url)
        return self._billing(url) or (
            parts.scheme == "https" and parts.netloc in {"home.console.aliyun.com", "console.aliyun.com"})

    @staticmethod
    def _signin(url):
        return bool(re.fullmatch(r"(?:[\w-]+\.)*(?:signin|account|passport)\.(?:aliyun|alibabacloud)\.com",
                                  urlsplit(url).hostname or ""))

    async def cli(self, *args, stdin=None, launch=False):
        cmd, extra_dirs = find_agent_browser()
        if not cmd:
            raise ValueError("请先安装 agent-browser 及 Chrome，再连接阿里云。")
        flags = ["--session", self.session, "--json"]
        if launch:
            self.profile.mkdir(parents=True, exist_ok=True, mode=0o700)
            flags.extend(["--profile", str(self.profile)])
            if self.headed:
                flags.append("--headed")
            if binary := chrome_executable():
                flags.extend(["--executable-path", binary])
        env = {**os.environ, "AGENT_BROWSER_DEFAULT_TIMEOUT": "15000"}
        if extra_dirs:
            current_path = env.get("PATH", "")
            path_parts = [p for p in current_path.split(os.pathsep) if p]
            merged = list(dict.fromkeys([*extra_dirs, *path_parts]))
            env["PATH"] = os.pathsep.join(merged)
        proc = await asyncio.create_subprocess_exec(cmd, *flags, *args, stdin=asyncio.subprocess.PIPE,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
            env=env)
        try:
            output, _ = await asyncio.wait_for(proc.communicate(stdin.encode() if stdin is not None else None), 24)
        except (TimeoutError, asyncio.CancelledError):
            if proc.returncode is None:
                proc.kill()
            await proc.wait()
            raise
        try:
            reply = json.loads(output)
        except (ValueError, UnicodeError):
            raise ValueError(ERROR) from None
        if not reply.get("success"):
            raise ValueError(ERROR)
        return reply.get("data") or {}

    async def _attach(self):
        if self._browser and self._browser.is_connected():
            return
        await self.close()
        endpoint = (await self.cli("get", "cdp-url"))["cdpUrl"]
        if urlsplit(endpoint).hostname not in {"127.0.0.1", "localhost", "::1"}:
            raise ValueError("工作台只连接本机浏览器。")
        self._driver = await async_playwright().start()
        try:
            self._browser = await self._driver.chromium.connect_over_cdp(endpoint)
            self._context = self._browser.contexts[0]
            self._cdp = await self._browser.new_browser_cdp_session()
        except BaseException:
            await self.close()
            raise

    async def _target_page(self, target):
        # A CDP target identifies the exact tab even when another tab has the same URL.
        checked = set()
        for _ in range(35):
            for page in self._context.pages:
                if page in checked or page.is_closed():
                    continue
                try:
                    session = await self._context.new_cdp_session(page)
                    try:
                        info = await session.send("Target.getTargetInfo")
                    finally:
                        await session.detach()
                except BrowserError:
                    if page.is_closed():
                        continue
                    raise
                if info["targetInfo"]["targetId"] == target:
                    return page
                checked.add(page)
            await asyncio.sleep(.06)
        raise ValueError("未找到已连接的浏览器标签页。")

    def session_state(self):
        if not self._context or not self._browser.is_connected() or self._login is None:
            return "closed"
        if self._waiting or self._reauth or self._login.is_closed():
            if self._login.is_closed() or self._reauth or not self._landing(self._login.url):
                replacement = next((p for p in reversed(self._context.pages)
                                    if p not in self._before_login and p not in self._work
                                    and not p.is_closed() and self._landing(p.url)), None)
                if replacement:
                    self._login = replacement
                    self._reauth = False
            if self._login.is_closed():
                return "closed"
        if self._reauth or self._signin(self._login.url):
            self._waiting = True
            return "signin"
        if self._landing(self._login.url):
            return "ready"
        return "signin" if self._waiting else "waiting"

    async def open(self, resume=False):
        async with self.lock:
            state = self.session_state()
            if state == "ready":
                return state
            if state == "signin" and not self._reauth and not self._login.is_closed():
                # Only a user's explicit click may bring the login window forward.
                if resume:
                    await self._login.bring_to_front()
                return state
            await self._reset_work()
            sessions = (await self.cli("session", "list"))["sessions"]
            tabs = (await self.cli("tab", "list", launch=self.session not in sessions))["tabs"]
            await self._attach()
            self._before_login = set(self._context.pages)
            ordered = sorted(tabs, key=lambda tab: not tab["active"])
            primary = next((tab for tab in ordered if self._signin(tab["url"]) or
                            (not self._reauth and self._landing(tab["url"]))), None)
            if primary:
                self._login = await self._target_page(primary["targetId"])
                if self._signin(self._login.url) and not primary["active"]:
                    await self._login.bring_to_front()
            else:
                target = record_url(1, base=self.base)
                active = next((tab for tab in tabs if tab["active"]), None)
                if active and active["url"] == "about:blank":
                    await self.cli("open", target)
                    self._login = await self._target_page(active["targetId"])
                else:
                    # Leave the workbench and any unrelated user tab at its original URL.
                    created = await self.cli("tab", "new", target)
                    self._login = await self._target_page(created["targetId"])
            self._reauth = False
            self._waiting = True
            return self.session_state()

    async def new_work_page(self):
        info = await self._cdp.send("Target.createTarget", {"url": "about:blank", "background": True})
        target = info["targetId"]
        try:
            page = await self._target_page(target)
            page.set_default_timeout(12000)
            self._work.add(page)
            return page
        except BaseException:
            await self._cdp.send("Target.closeTarget", {"targetId": target})
            raise

    async def close_work_page(self, page):
        if page in self._work:
            self._work.discard(page)
            if not page.is_closed():
                await page.close()

    async def _reset_work(self):
        for page in tuple(self._work):
            await self.close_work_page(page)
        self._detail_page = None
        self.page = None
        self.details.clear()

    async def _scratch(self):
        if self._detail_page is None or self._detail_page.is_closed():
            self._detail_page = await self.new_work_page()
        return self._detail_page

    async def _list(self, tab, number):
        previous = None
        moved_from = None
        empty_since = None
        for _ in range(95):
            url = tab.url
            if self._signin(url):
                return "signin", EMPTY.copy()
            if self._official(url, urlsplit(self.base).path):
                try:
                    data = await tab.evaluate(READ_ROWS, {"url": url})
                except BrowserError:
                    if tab.is_closed() or url == tab.url:
                        raise
                    continue
                if data:
                    page = data["page"]
                    sample = [(row.get("requested"),row.get("number"),row.get("amount"),row.get("buyer")) for row in data["rows"]]
                    if (not number or page == number) and (not previous or sample != previous):
                        if sample:
                            return "records", data
                        clock = asyncio.get_running_loop().time()
                        if empty_since is not None and clock-empty_since > 2:
                            return "records", data
                        empty_since = empty_since or clock
                    elif sample and number != page and moved_from != page:
                        # Some official routes reset pageIndex on load. Use the actual pager.
                        button = await tab.evaluate("""n => {
                          const p=[...document.querySelectorAll('.next-pagination,.ant-pagination,.el-pagination,[aria-label="分页"]')].find(x=>x.getClientRects().length);
                          if (!p) return false;
                          let b=[...p.querySelectorAll('button,a,li')].find(x=>x.getClientRects().length && x.innerText.trim()===String(n.target));
                          b ||= p.querySelector(n.target>n.current ? '.next-next,.ant-pagination-next,.btn-next,[aria-label="下一页"]' : '.next-prev,.ant-pagination-prev,.btn-prev,[aria-label="上一页"]');
                          if (!b || b.matches(':disabled,[disabled],[aria-disabled="true"]')) return false;
                          b.click(); return true;
                        }""", {"target":number,"current":page})
                        if not button:
                            raise ValueError(f"阿里云第 {number} 页暂不可用。")
                        previous, moved_from = sample, page
            await asyncio.sleep(.12)
        return "waiting", EMPTY.copy()

    async def _at_list(self, tab, number, *, reset=False):
        if tab not in self._work or tab.is_closed():
            raise ValueError("请先连接阿里云发票。")
        if reset or not self._official(tab.url, urlsplit(self.base).path):
            await tab.goto(record_url(number, base=self.base), wait_until="domcontentloaded")
        state, data = await self._list(tab, number)
        if state != "records":
            raise ValueError("阿里云登录已过期，请重新登录。" if state=="signin" else f"阿里云第 {number} 页未载入。")
        return data

    async def _row_control(self, tab, row, action):
        url = tab.url
        if not self._official(url, urlsplit(self.base).path):
            raise ValueError(ERROR)
        match = row.get("listFields") or {k:row[k] for k in (*SOURCE_FIELDS, "account") if row.get(k)}
        marker = secrets.token_hex(8)
        found = await tab.evaluate(READ_ROWS, dict(url=url, match=match, slot=row["slot"], action=action, marker=marker))
        if not found:
            raise ValueError("来源行已变化，请刷新后重选。")
        return f'[data-qing-invoice="{marker}"]'

    async def _detail(self, tab, row, *, include_periods=False):
        await tab.locator(await self._row_control(tab, row, "detail")).click()
        await tab.locator(".invoice-info-form-item .form-text").first.wait_for()
        if not self._official(tab.url, "/invoice/detail"):
            raise ValueError("未打开发票详情。")
        detail = await tab.evaluate(READ_DETAIL)
        if not re.fullmatch(r"\d{8}|\d{20}",detail.get("number","")):
            raise ValueError("无法核实正式发票号码。")
        if include_periods:
            for _ in range(10):
                if detail.get("billingLines"):
                    break
                await asyncio.sleep(.15)
                detail = await tab.evaluate(READ_DETAIL)
            detail["periods"] = official_periods(detail.get("billingLines", []), row.get("amount", ""))
        detail.pop("billingLines", None)
        return detail

    async def _enrich(self, data):
        page = data["page"]
        for row in data["rows"]:
            row["sourcePage"] = page
            if not row.get("hasDetail") or not issued(row) or (row.get("number") and row.get("date")):
                continue
            fields = {k:row[k] for k in (*SOURCE_FIELDS, "account") if row.get(k)}
            key = (page,row["slot"],hashlib.sha256(json.dumps(fields,sort_keys=True).encode()).digest())
            detail = self.details.get(key)
            if not detail:
                scratch = await self._scratch()
                await self._at_list(scratch, page)
                try:
                    detail = await self._detail(scratch, row)
                except (ValueError, BrowserTimeout):
                    continue
                self.details[key] = detail
            available = bool(row.get("download") or detail.get("download"))
            row.update(detail, listFields=fields, download=available)
        return data

    async def read(self):
        state = self.session_state()
        if state != "ready":
            return state, None, EMPTY.copy()
        if self._waiting:
            await self._reset_work()
            self._waiting = False
            self._before_login = set(self._context.pages)
        if self.page is None or self.page.is_closed() or (
                self.page is self._login and not self._official(self.page.url, urlsplit(self.base).path)):
            if self._official(self._login.url, urlsplit(self.base).path):
                self.page = self._login
            else:
                self.page = await self.new_work_page()
                await self.page.goto(record_url(1, base=self.base), wait_until="domcontentloaded")
        state, data = await self._list(self.page, None)
        if state == "signin" and self.page is not self._login:
            self._reauth = True
            self._before_login = set(self._context.pages)
        return state, self.page, await self._enrich(data) if state == "records" else data

    async def navigate(self, tab, number):
        if tab is None or self.session_state() != "ready":
            raise ValueError("请先连接阿里云发票。")
        if tab is self._login:
            # Paging and manual refresh affect the workbench, not the user's source tab.
            tab = await self.new_work_page()
            try:
                data = await self._enrich(await self._at_list(tab, number, reset=True))
            except BaseException:
                await self.close_work_page(tab)
                raise
            self.page = tab
            return tab, data
        return tab, await self._enrich(await self._at_list(tab, number, reset=True))

    async def capture(self, frame, row, limit, *, record_only=False):
        scratch = await self.new_work_page()
        try:
            await self._at_list(scratch,row["sourcePage"])
            matched = await self._row_control(scratch, row, "row")
            if not record_only and row.get("hasDetail"):
                observed = await self._detail(scratch, row, include_periods=True)
                if observed["number"] != row.get("number") or (row.get("date") and row["date"] != observed.get("date")):
                    raise ValueError("详情中的票号或开票日期已变化，请刷新后重选。")
                row["periods"] = observed["periods"]
            link = row.get("pdf", "")
            if not record_only and not row.get("hasDetail") and pdf_link(link):
                return "application/pdf", await self._fetch_pdf(scratch, link, limit, row.get("number"))
            if record_only:
                image = await scratch.locator(matched).screenshot(timeout=6000)
                if len(image)>limit or not await scratch.locator(matched).count():
                    raise ValueError("开票记录截图无效。")
                return "image/png", image
            return "application/pdf", await self._download(scratch, row, limit)
        finally:
            await self.close_work_page(scratch)

    async def _fetch_pdf(self, tab, link, limit, number):
        if not pdf_link(link):
            raise ValueError("原件链接不属于阿里云开票服务。")
        if urlsplit(link).hostname in RECORD_HOSTS:
            result = await tab.evaluate(READ_PDF, {"page":tab.url,"url":link,"limit":limit})
            data = base64.b64decode(result,validate=True) if result else None
        else:
            data = await asyncio.to_thread(read_oss_pdf,link,limit,True)
        if not data or len(data)>limit:
            raise ValueError("阿里云未返回 PDF 原件，请重试。")
        return download_original(data, number)

    async def _download(self, page, row, limit):
        marker = secrets.token_hex(8)
        mark = """arg => {
          const visible = n => n.getClientRects().length && getComputedStyle(n).visibility !== 'hidden';
          const nodes=[...document.querySelectorAll('button,a,[role=button],[role=menuitem],li,label,.next-btn-helper')].filter(visible);
          const exact = n => (n.innerText||n.title||'').replace(/\\s/g,'');
          const pdf = n => /^(?:下载)?PDF(?:格式|文件|发票|版式)?(?:下载)?$/i.test(exact(n));
          if (arg.stage==='prepare') { nodes.filter(pdf).forEach(n=>n.dataset.qingSeen=arg.marker); return true; }
          const matched=nodes.filter(n=>arg.stage==='start' ? /^(下载发票|下载PDF|PDF下载)$/i.test(exact(n)) : pdf(n) && n.dataset.qingSeen!==arg.marker);
          const hits=matched.filter(n=>!matched.some(c=>c!==n && n.contains(c)));
          if (hits.length!==1) return false;
          (hits[0].closest('button,a,[role=button],[role=menuitem]')||hits[0]).dataset.qingPdf=arg.marker;
          return true;
        }"""
        args = lambda stage: {"stage":stage,"marker":marker}
        await page.evaluate(mark,args("prepare"))
        selector = f'[data-qing-pdf="{marker}"]'
        if row.get("hasDetail"):
            if not await page.evaluate(mark,args("start")):
                button = page.get_by_role("button", name=re.compile("下载发票"))
                if await button.count() != 1:
                    raise ValueError("未找到所选发票的下载按钮。")
                await button.evaluate("(node, mark) => node.dataset.qingPdf = mark", marker)
        else:
            selector = await self._row_control(page, row, "download")
        event = asyncio.get_running_loop().create_future()
        def report(kind, value):
            if not event.done():
                event.set_result((kind, value))
        page.once("popup",lambda p:report("popup",p))
        page.once("download",lambda d:report("download",d))
        await page.locator(selector).click()
        chose_format = False
        for _ in range(55):
            if event.done():
                break
            dialog = page.get_by_role("alertdialog", name="下载发票")
            if not chose_format and await dialog.is_visible():
                pdf = dialog.get_by_role("checkbox", name=re.compile("PDF", re.I))
                await pdf.check()
                for other in await dialog.get_by_role("checkbox", name=re.compile("OFD|XML", re.I)).all():
                    await other.uncheck()
                await dialog.get_by_role("button", name="下载", exact=True).click()
                chose_format = True
            elif not chose_format and await page.evaluate(mark,args("format")):
                await page.locator(f'[data-qing-pdf="{marker}"]').click()
                chose_format = True
            await asyncio.sleep(.18)
        if not event.done():
            raise ValueError("阿里云未返回 PDF 原件，请重试。")
        kind, item = event.result()
        if kind == "popup":
            try:
                await item.wait_for_url(lambda u: pdf_link(u),wait_until="commit",timeout=7500)
                return await self._fetch_pdf(page, item.url, limit, row.get("number"))
            finally:
                await item.close()
        if not (pdf_link(item.url) or item.url.startswith("blob:https://billing-cost.console.aliyun.com/")):
            raise ValueError("无法核对 PDF 的下载来源。")
        path = await item.path()
        try:
            if path and 0<path.stat().st_size<=limit:
                return download_original(path.read_bytes(), row.get("number"))
        finally:
            await item.delete()
        raise ValueError("阿里云未返回有效 PDF。")

    async def close(self):
        try:
            if self._browser and self._browser.is_connected():
                await self._reset_work()
        finally:
            if self._driver:
                await self._driver.stop()
            self._driver = self._browser = self._context = self._cdp = None
            self._login = self.page = self._detail_page = None
            self._before_login.clear()
            self._work.clear()
            self.details.clear()
            self._waiting = self._reauth = False
