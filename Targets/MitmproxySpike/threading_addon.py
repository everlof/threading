"""Disposable mitmdump adapter for the Threading proxy replacement spike.

The host socket is private to this process. It approves a client before mitmproxy
reads its request and receives bounded flow summaries after forwarding completes.
This is deliberately not a shipping plugin or an agent-facing control endpoint.
"""

import asyncio
import base64
import json
import os


CONTROL = os.environ["THREADING_MITM_SPIKE_SOCKET"]
BODY_LIMIT = 16 * 1024
MAX_ACTIVE = 64
MAX_QUEUED = 64


class BodyPrefix:
    def __init__(self):
        self.prefix = bytearray()
        self.total = 0

    def forward(self, chunk):
        self.total += len(chunk)
        remaining = BODY_LIMIT - len(self.prefix)
        if remaining > 0:
            self.prefix.extend(chunk[:remaining])
        return chunk

    def summary(self):
        return {
            "bytes": self.total,
            "prefix_base64": base64.b64encode(self.prefix).decode("ascii"),
            "truncated": self.total > len(self.prefix),
        }


class ThreadingSpike:
    def __init__(self):
        self.active = {}
        self.events = asyncio.Queue(maxsize=MAX_QUEUED)
        self.sender = None
        self.dropped = 0

    async def running(self):
        self.sender = asyncio.create_task(self.send_events())

    def done(self):
        if self.sender is not None:
            self.sender.cancel()

    async def client_connected(self, client):
        # Awaiting this hook holds the connection before protocol processing.
        # A real host would supply a bounded, generation-scoped approval broker.
        try:
            reader, writer = await asyncio.wait_for(
                asyncio.open_unix_connection(CONTROL), timeout=2
            )
            writer.write(
                (json.dumps({"type": "approval", "ip": client.peername[0]}) + "\n").encode()
            )
            await writer.drain()
            answer = await asyncio.wait_for(reader.readline(), timeout=10)
            writer.close()
            await writer.wait_closed()
            if json.loads(answer).get("allow") is True:
                return
        except (OSError, ValueError, asyncio.TimeoutError):
            pass
        client.error = "Threading client approval denied or unavailable"

    def requestheaders(self, flow):
        if len(self.active) >= MAX_ACTIVE:
            flow.request.stream = True
            self.dropped += 1
            return
        request = BodyPrefix()
        self.active[flow.id] = [request, None]
        flow.request.stream = request.forward

    def responseheaders(self, flow):
        capture = self.active.get(flow.id)
        if capture is None:
            flow.response.stream = True
            return
        response = BodyPrefix()
        capture[1] = response
        flow.response.stream = response.forward

    def http_connect(self, flow):
        try:
            self.events.put_nowait({"type": "connect_seen", "host": flow.request.host})
        except asyncio.QueueFull:
            self.dropped += 1

    def response(self, flow):
        self.finish(flow)

    def error(self, flow):
        self.finish(flow)

    def finish(self, flow):
        capture = self.active.pop(flow.id, None)
        if capture is None:
            return
        request, response = capture
        event = {
            "type": "flow",
            "id": flow.id,
            "method": flow.request.method,
            "url": flow.request.pretty_url,
            "status": flow.response.status_code if flow.response else None,
            "error": str(flow.error) if flow.error else None,
            "request": request.summary(),
            "response": response.summary() if response else None,
        }
        try:
            self.events.put_nowait(event)
        except asyncio.QueueFull:
            self.dropped += 1

    async def send_events(self):
        while True:
            event = await self.events.get()
            try:
                _, writer = await asyncio.wait_for(
                    asyncio.open_unix_connection(CONTROL), timeout=2
                )
                writer.write((json.dumps(event, separators=(",", ":")) + "\n").encode())
                await asyncio.wait_for(writer.drain(), timeout=2)
                writer.close()
                await writer.wait_closed()
            except (OSError, asyncio.TimeoutError):
                self.dropped += 1


addons = [ThreadingSpike()]
