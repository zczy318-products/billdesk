"""Start the local desk, paired-device API and optional office HTTPS desk."""
import asyncio
import contextlib
import os
import signal
import socket
from urllib.parse import urlsplit

import uvicorn

from app import DATA, app, device_app
from pairing import certificate, lan_address


class Server(uvicorn.Server):
    @contextlib.contextmanager
    def capture_signals(self):
        yield


def office_web_config():
    origin = os.environ.get("BILLDESK_WEB_ORIGIN", "").strip()
    if not origin:
        return None
    url = urlsplit(origin)
    if (url.scheme != "https" or not url.hostname or url.username is not None
            or url.path not in ("", "/") or url.query or url.fragment or url.port == 0
            or any(c.isspace() for c in origin) or url.netloc.endswith(":")):
        raise ValueError("BILLDESK_WEB_ORIGIN must be an HTTPS origin such as https://ledger.example.com:8878")
    cert = os.environ.get("BILLDESK_WEB_CERT")
    key = os.environ.get("BILLDESK_WEB_KEY")
    if not cert or not key:
        raise ValueError("Set BILLDESK_WEB_CERT and BILLDESK_WEB_KEY for the office HTTPS address")
    authority = url.netloc.lower().removesuffix(":443")
    return f"https://{authority}", url.port or 443, cert, key


def listen(stack, address, port):
    sock = stack.enter_context(socket.socket())
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind((address, port))
    sock.listen(128)
    return sock


def install_signal_handlers(loop, stop):
    """Install shutdown signal handlers with a fallback when loop signals are unavailable (e.g. Windows)."""
    installed = []
    signals = [signal.SIGINT]
    for name in ("SIGTERM", "SIGBREAK"):
        sig = getattr(signal, name, None)
        if sig is not None:
            signals.append(sig)
    for sig in signals:
        try:
            loop.add_signal_handler(sig, stop)
            installed.append(("loop", sig, None))
        except (NotImplementedError, AttributeError, RuntimeError, ValueError):
            try:
                previous = signal.getsignal(sig)
                signal.signal(sig, lambda *_args: loop.call_soon_threadsafe(stop))
                installed.append(("signal", sig, previous))
            except (OSError, RuntimeError, ValueError):
                pass
    return installed


def restore_signal_handlers(loop, installed):
    for kind, sig, previous in installed:
        try:
            if kind == "loop":
                loop.remove_signal_handler(sig)
            else:
                signal.signal(sig, previous)
        except (NotImplementedError, AttributeError, OSError, RuntimeError, ValueError):
            pass


async def main():
    office = office_web_config()
    key, cert, fingerprint = certificate(DATA)
    address = lan_address()
    port = int(os.environ.get("BILLDESK_DEVICE_PORT", 8877))
    app.state.device_url = f"https://{address}:{port}"
    app.state.fingerprint = fingerprint
    app.state.web_origin = office[0] if office else None
    common = dict(access_log=False, proxy_headers=False, log_level="warning")
    desktop = Server(uvicorn.Config(app, host="127.0.0.1", port=int(os.environ.get("BILLDESK_WEB_PORT", 8876)), **common))
    mobile = Server(uvicorn.Config(device_app, lifespan="off", ssl_keyfile=str(key), ssl_certfile=str(cert), **common))
    with contextlib.ExitStack() as stack:
        phone_sockets = [listen(stack, host, port) for host in dict.fromkeys(("127.0.0.1", address))]
        services = [(mobile, phone_sockets)]
        if office:
            _, office_port, office_cert, office_key = office
            config = uvicorn.Config(app, lifespan="off", ssl_certfile=office_cert, ssl_keyfile=office_key, **common)
            config.load()
            services.append((Server(config), [listen(stack, address, office_port)]))

        def stop():
            desktop.should_exit = True
            for server, _ in services:
                server.should_exit = True

        loop = asyncio.get_running_loop()
        installed_signals = install_signal_handlers(loop, stop)
        tasks = [asyncio.create_task(desktop.serve())]
        try:
            while not desktop.started and not tasks[0].done():
                await asyncio.sleep(.05)
            if desktop.started:
                tasks.extend(asyncio.create_task(server.serve(sockets=sockets)) for server, sockets in services)
                await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        finally:
            stop()
            try:
                await asyncio.gather(*tasks)
            finally:
                restore_signal_handlers(loop, installed_signals)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
