#!/usr/bin/env python3
"""Live, disposable proof of mitmdump's Threading integration seams.

Pass the official mitmdump executable with --mitmdump. This test never installs
trust, changes system proxy settings, or touches Threading's production CA.
"""

import argparse
import asyncio
import base64
import hashlib
import http.server
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import threading


ROOT = Path(__file__).resolve().parent.parent
ADDON = ROOT / "Targets/MitmproxySpike/threading_addon.py"
BODY = b"request-data-" * 24000
REPLY = b"response-data-" * 24000
PREFIX_LIMIT = 16 * 1024


def openssl(*arguments):
    subprocess.run(["openssl", *map(str, arguments)], check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def make_certificates(directory):
    root = directory / "root.pem"
    root_key = directory / "root.key"
    openssl("req", "-x509", "-newkey", "ec", "-pkeyopt",
            "ec_paramgen_curve:prime256v1", "-nodes", "-days", "1",
            "-subj", "/CN=Threading mitmproxy spike CA", "-addext",
            "basicConstraints=critical,CA:TRUE", "-addext",
            "keyUsage=critical,keyCertSign,cRLSign", "-keyout", root_key, "-out", root)
    extensions = directory / "leaf.ext"
    extensions.write_text(
        "subjectAltName=IP:127.0.0.1\n"
        "basicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\n"
    )
    for name in ("origin", "proxy"):
        key = directory / (name + ".key")
        csr = directory / (name + ".csr")
        cert = directory / (name + ".pem")
        openssl("req", "-new", "-newkey", "ec", "-pkeyopt",
                "ec_paramgen_curve:prime256v1", "-nodes",
                "-subj", "/CN=127.0.0.1", "-keyout", key, "-out", csr)
        openssl("x509", "-req", "-in", csr, "-CA", root, "-CAkey", root_key,
                "-CAcreateserial", "-days", "1", "-sha256", "-extfile",
                extensions, "-out", cert)
    proxy_identity = directory / "proxy-identity.pem"
    sec1_key = directory / "proxy-sec1.key"
    openssl("ec", "-in", directory / "proxy.key", "-out", sec1_key)
    proxy_identity.write_bytes(sec1_key.read_bytes() +
                               (directory / "proxy.pem").read_bytes())
    return root, proxy_identity


class Origin(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_POST(self):
        size = int(self.headers["Content-Length"])
        self.server.received.append(self.rfile.read(size))
        self.send_response(200)
        self.send_header("Content-Length", str(len(REPLY)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(REPLY)
        self.close_connection = True

    def log_message(self, *_):
        pass


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def read_headers(sock):
    data = bytearray()
    while not data.endswith(b"\r\n\r\n"):
        chunk = sock.recv(1)
        if not chunk or len(data) >= 8192:
            raise AssertionError("proxy did not finish CONNECT headers")
        data.extend(chunk)
    return bytes(data)


def denied_request(proxy_port, origin_port):
    try:
        with socket.create_connection(("127.0.0.1", proxy_port), timeout=6) as sock:
            sock.settimeout(6)
            sock.sendall((f"CONNECT 127.0.0.1:{origin_port} HTTP/1.1\r\n"
                          f"Host: 127.0.0.1:{origin_port}\r\n\r\n").encode())
            return sock.recv(1024)
    except (ConnectionResetError, BrokenPipeError):
        return b""


def allowed_request(proxy_port, origin_port, root):
    with socket.create_connection(("127.0.0.1", proxy_port), timeout=10) as raw:
        raw.settimeout(10)
        raw.sendall((f"CONNECT 127.0.0.1:{origin_port} HTTP/1.1\r\n"
                     f"Host: 127.0.0.1:{origin_port}\r\n\r\n").encode())
        headers = read_headers(raw)
        assert b" 200 " in headers.split(b"\r\n", 1)[0], headers
        context = ssl.create_default_context(cafile=str(root))
        with context.wrap_socket(raw, server_hostname="127.0.0.1") as tls:
            peer = tls.getpeercert(binary_form=True)
            tls.sendall((f"POST /bounded HTTP/1.1\r\nHost: 127.0.0.1:{origin_port}\r\n"
                         f"Content-Length: {len(BODY)}\r\nConnection: close\r\n\r\n").encode()
                        + BODY)
            response = bytearray()
            while True:
                chunk = tls.recv(65536)
                if not chunk:
                    break
                response.extend(chunk)
    head, body = bytes(response).split(b"\r\n\r\n", 1)
    assert b" 200 " in head.split(b"\r\n", 1)[0], head
    return peer, body


async def check(mitmdump):
    with tempfile.TemporaryDirectory(prefix="threading-mitm-spike-") as name:
        directory = Path(name)
        root, proxy_identity = make_certificates(directory)
        control_path = directory / "host.sock"
        approvals = asyncio.Queue()
        events = asyncio.Queue()

        async def host(reader, writer):
            try:
                message = json.loads(await asyncio.wait_for(reader.readline(), timeout=12))
                if message["type"] == "approval":
                    answer = asyncio.get_running_loop().create_future()
                    await approvals.put((message, answer))
                    writer.write((json.dumps({"allow": await asyncio.wait_for(answer, 12)}) + "\n").encode())
                    await writer.drain()
                else:
                    await events.put(message)
            finally:
                writer.close()
                await writer.wait_closed()

        control = await asyncio.start_unix_server(host, path=str(control_path))
        origin = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Origin)
        origin.received = []
        tls_context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls_context.load_cert_chain(str(directory / "origin.pem"),
                                    str(directory / "origin.key"))
        origin.socket = tls_context.wrap_socket(origin.socket, server_side=True)
        thread = threading.Thread(target=origin.serve_forever, daemon=True)
        thread.start()
        other_origin = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Origin)
        other_origin.received = []
        other_origin.socket = tls_context.wrap_socket(other_origin.socket, server_side=True)
        other_thread = threading.Thread(target=other_origin.serve_forever, daemon=True)
        other_thread.start()
        proxy_port = free_port()
        confdir = directory / "mitm-conf"
        confdir.mkdir(mode=0o700)
        log = directory / "mitmdump.log"
        environment = os.environ.copy()
        environment["THREADING_MITM_SPIKE_SOCKET"] = str(control_path)
        command = [str(mitmdump), "--quiet",
                   "--mode", f"regular@127.0.0.1:{proxy_port}",
                   "--set", f"confdir={confdir}",
                   "--set", f"ssl_verify_upstream_trusted_ca={root}",
                   "--set", "onboarding=false",
                   "--allow-hosts", rf"^127\.0\.0\.1:{origin.server_port}$",
                   "--certs", f"127.0.0.1={proxy_identity}",
                   "-s", str(ADDON)]
        with log.open("wb") as output:
            process = subprocess.Popen(command, env=environment, stdout=output,
                                       stderr=subprocess.STDOUT)
            try:
                await asyncio.sleep(1.5)
                assert process.poll() is None, "mitmdump exited during startup"

                denied = asyncio.create_task(asyncio.to_thread(
                    denied_request, proxy_port, origin.server_port))
                candidate, answer = await asyncio.wait_for(approvals.get(), 6)
                assert candidate["ip"] == "127.0.0.1", candidate
                await asyncio.sleep(0.3)
                assert not denied.done(), "client request completed before approval"
                assert not origin.received, "origin saw denied client traffic"
                assert events.empty(), "mitmproxy parsed CONNECT before approval"
                answer.set_result(False)
                denial = await asyncio.wait_for(denied, 6)
                assert b" 200 " not in denial, denial
                assert not origin.received, "denied client reached origin"

                allowed = asyncio.create_task(asyncio.to_thread(
                    allowed_request, proxy_port, origin.server_port, root))
                candidate, answer = await asyncio.wait_for(approvals.get(), 6)
                assert candidate["ip"] == "127.0.0.1", candidate
                answer.set_result(True)
                peer, body = await asyncio.wait_for(allowed, 12)
                assert body == REPLY, f"forwarded response changed: {len(body)} bytes"
                assert origin.received == [BODY], "forwarded request changed"
                expected = ssl.PEM_cert_to_DER_cert((directory / "proxy.pem").read_text())
                assert hashlib.sha256(peer).digest() == hashlib.sha256(expected).digest(), \
                    "mitmproxy did not present the supplied exact-host leaf"

                seen_connect = False
                flow = None
                for _ in range(3):
                    event = await asyncio.wait_for(events.get(), 6)
                    if event["type"] == "connect_seen":
                        seen_connect = True
                    elif event["type"] == "flow":
                        flow = event
                        break
                assert seen_connect and flow is not None, "missing CONNECT/flow events"
                assert flow["status"] == 200 and flow["error"] is None, flow
                for side, original in (("request", BODY), ("response", REPLY)):
                    captured = flow[side]
                    assert captured["bytes"] == len(original), captured
                    assert captured["truncated"] is True, captured
                    assert base64.b64decode(captured["prefix_base64"]) == original[:PREFIX_LIMIT]

                opaque = asyncio.create_task(asyncio.to_thread(
                    allowed_request, proxy_port, other_origin.server_port, root))
                candidate, answer = await asyncio.wait_for(approvals.get(), 6)
                assert candidate["ip"] == "127.0.0.1", candidate
                answer.set_result(True)
                other_peer, other_body = await asyncio.wait_for(opaque, 12)
                assert other_body == REPLY and other_origin.received == [BODY]
                origin_der = ssl.PEM_cert_to_DER_cert((directory / "origin.pem").read_text())
                assert other_peer == origin_der, \
                    "unselected HTTPS endpoint was intercepted instead of tunneled"
                assert (confdir / "mitmproxy-ca.pem").is_file(), \
                    "mitmproxy did not use its isolated configuration directory"
                print("PASS: client approval precedes CONNECT parsing and upstream access")
                print("PASS: exact-host supplied TLS leaf and verified upstream TLS")
                print(f"PASS: unchanged {len(BODY)}-byte request and {len(REPLY)}-byte response with 16 KiB capture prefixes")
                print("PASS: unselected HTTPS port is an opaque tunnel")
                print("PASS: mitmproxy CA files isolated to disposable configuration directory")
            except Exception:
                output.flush()
                print(log.read_text(errors="replace"))
                raise
            finally:
                process.terminate()
                try:
                    await asyncio.to_thread(process.wait, 5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    await asyncio.to_thread(process.wait)
                origin.shutdown()
                origin.server_close()
                other_origin.shutdown()
                other_origin.server_close()
                control.close()
                await control.wait_closed()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mitmdump", type=Path, required=True)
    arguments = parser.parse_args()
    if not arguments.mitmdump.is_file():
        parser.error("--mitmdump must name an installed mitmdump executable")
    asyncio.run(check(arguments.mitmdump))


if __name__ == "__main__":
    main()
