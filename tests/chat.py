"""Local chat integration tests. Run from the repository root.

Set WEB_THLUA to the built runtime or pass --lua. For a real model, pass
--gguf /path/to/model.gguf and configure the runtime's Torch-N module path.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import http.client
from http.cookies import SimpleCookie
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
import time
from urllib.parse import urlencode, urlsplit
import uuid

ROOT = Path(__file__).resolve().parents[1]
PASSWORD = "Synthetic-test-password-2026"


class Client:
    def __init__(self, port):
        self.port = port
        self.cookie = ""
        self.csrf = ""

    def headers(self, csrf=True):
        headers = {"Origin": f"http://127.0.0.1:{self.port}"}
        if self.cookie:
            headers["Cookie"] = self.cookie
        if csrf and self.csrf:
            headers["x-csrf-token"] = self.csrf
        return headers

    def request(self, method, path, fields=None, csrf=True):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=60)
        headers = self.headers(csrf)
        body = None
        if fields is not None:
            body = urlencode(fields)
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        try:
            connection.request(method, path, body, headers)
            response = connection.getresponse()
            return response.status, response.read(), dict(response.getheaders())
        finally:
            connection.close()

    def json(self, method, path, fields=None, expected=200):
        status, body, headers = self.request(method, path, fields)
        assert status == expected, (method, path, status, body)
        return json.loads(body)

    def login(self, username):
        status, body, headers = self.request("POST", "/api/login",
                                            {"username": username, "password": PASSWORD})
        assert status == 200, (status, body)
        cookie = SimpleCookie()
        cookie.load(headers.get("Set-Cookie", headers.get("set-cookie", "")))
        assert cookie, headers
        self.cookie = "; ".join(f"{key}={value.value}" for key, value in cookie.items())
        data = json.loads(body)
        assert data["username"] == username and data["csrf"]
        self.csrf = data["csrf"]
        return self

    def create(self):
        status, body, _ = self.request("POST", "/api/chats", {})
        assert status in (200, 201), (status, body)
        return json.loads(body)["id"]

    def stream(self, chat, message, key=None, barrier=None, first=None, abort=False):
        key = key or str(uuid.uuid4())
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=60)
        headers = self.headers()
        headers["Content-Type"] = "application/x-www-form-urlencoded"
        body = urlencode({"message": message, "request_id": key})
        try:
            connection.connect()
            if barrier:
                barrier.wait(timeout=10)
            start = time.monotonic()
            connection.request("POST", f"/api/chats/{chat}/message", body, headers)
            response = connection.getresponse()
            assert response.status == 200, (response.status, response.read())
            initial = response.read1(1)
            first_time = time.monotonic()
            assert initial, "empty stream"
            if first:
                first.set()
            if abort:
                raw = response.fp.raw._sock
                raw.shutdown(socket.SHUT_RDWR)
                response.close()
                return {"key": key, "first_ms": (first_time-start)*1000}
            content = initial + response.read()
            return {"text": content.decode(), "key": key, "first_ms": (first_time-start)*1000,
                    "seconds": time.monotonic()-start}
        finally:
            connection.close()


@contextmanager
def server(runtime, db, stop, gguf):
    stop.unlink(missing_ok=True)
    env = os.environ.copy()
    if gguf:
        env["WEB_GGUF"] = str(gguf.resolve())
    command = [runtime, "bootstrap.lua", "examples/chat/server.lua",
               "gguf" if gguf else "fake", str(db), "0", str(stop)]
    with tempfile.TemporaryFile(mode="w+") as errors:
        process = subprocess.Popen(command, cwd=ROOT, env=env, stdout=subprocess.PIPE,
                                   stderr=errors, text=True)
        try:
            import select
            deadline = time.monotonic() + 30
            port = None
            while process.poll() is None and time.monotonic() < deadline:
                if select.select([process.stdout], [], [], 0.2)[0]:
                    line = process.stdout.readline()
                    if "http://127.0.0.1:" in line:
                        url = line[line.index("http://127.0.0.1:"):].strip().split()[0]
                        port = urlsplit(url).port
                        break
            if not port:
                errors.seek(0)
                raise RuntimeError("Server failed to start: " + errors.read()[-5000:])
            yield port
        finally:
            if process.poll() is None:
                stop.touch()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.terminate()
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
            if process.stdout:
                process.stdout.close()


def account(runtime, db, username):
    subprocess.run([runtime, "bootstrap.lua", "examples/chat/account.lua", str(db), username],
                   cwd=ROOT, input=PASSWORD + "\n", text=True, check=True, capture_output=True)


def wait_status(client, chat, status):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        messages = client.json("GET", f"/api/chats/{chat}")["messages"]
        if messages and messages[-1]["status"] == status:
            return
        time.sleep(0.03)
    raise AssertionError(f"Expected {status} for {chat}: {messages}")


def exercise(port, real):
    fresh = Client(port)
    for resource, expected in (("/", b"login-form"), ("/chat.css", b".sidebar"), ("/chat.js", b"TextDecoderStream")):
        status, data, hdr = fresh.request("GET", resource)
        assert status == 200 and expected in data and "content-security-policy" in hdr
    assert fresh.request("GET", "/%2e%2e/store.lua")[0] == 400
    assert fresh.request("GET", "/store.lua")[0] == 404
    with ThreadPoolExecutor(max_workers=1) as pool:
        pending=pool.submit(Client(port).login,"alice")
        time.sleep(0.005)
        assert fresh.request("GET","/health")[0]==200
        a=pending.result()
    b = Client(port).login("bob")
    assert Client(port).request("GET", "/api/chats")[0] == 401
    assert a.request("POST", "/api/chats", {}, csrf=False)[0] == 403
    aid, bid = a.create(), b.create()
    assert aid != bid
    assert {c["id"] for c in a.json("GET", "/api/chats")} == {aid}
    assert {c["id"] for c in b.json("GET", "/api/chats")} == {bid}
    assert b.request("GET", f"/api/chats/{aid}")[0] == 404
    assert b.request("DELETE", f"/api/chats/{aid}")[0] == 404
    assert b.request("POST", f"/api/chats/{aid}/message",
                     {"message": "private", "request_id": str(uuid.uuid4())})[0] == 404
    assert a.request("POST", f"/api/chats/{aid}/message",
                     {"message": "🌙"*193, "request_id": "huge"})[0] == 413
    first = a.stream(aid, "Hello")
    if real:
        reply = a.stream(aid, "Give me a short greeting in French.")
        assert reply["text"]
        history = a.json("GET", f"/api/chats/{aid}")["messages"]
        assert len(history)==4 and history[3]["content"]==reply["text"]
    if not real:
        assert first["text"] == "Turn 1 · Hello", first
        second = a.stream(aid, "Again")
        assert second["text"] == "Turn 2 · Again", second
        replay = a.stream(aid, "Hello", key=first["key"])
        assert replay["text"] == first["text"]
        assert len(a.json("GET", f"/api/chats/{aid}")["messages"]) == 4
        status, _, _ = a.request("POST", f"/api/chats/{aid}/message",
                                  {"message": "different", "request_id": first["key"]})
        assert status == 409
    # Separate conversations can stream concurrently. Report observed timings.
    for count in (1, 2, 4):
        ids = [a.create() for _ in range(count)]
        barrier = threading.Barrier(count)
        start = time.monotonic()
        with ThreadPoolExecutor(max_workers=count) as pool:
            jobs = [pool.submit(a.stream, cid, f"Concurrent {i}", barrier=barrier)
                    for i, cid in enumerate(ids)]
            results = [job.result() for job in jobs]
        elapsed = time.monotonic() - start
        assert all(result["text"] for result in results)
        print(f"{count} clients: first-byte ms {[round(r['first_ms'], 1) for r in results]}, "
              f"{sum(len(r['text']) for r in results)/elapsed:.1f} characters/s")
    if not real:
        # Fill both the four decode slots and the four wait positions.
        ids = [a.create() for _ in range(9)]
        started = [threading.Event() for _ in ids[:8]]
        with ThreadPoolExecutor(max_workers=8) as pool:
            running = [pool.submit(a.stream,cid,"Slow " * 45,first=event)
                       for cid,event in zip(ids,started)]
            assert all(event.wait(5) for event in started)
            status,_,hdr = a.request("POST",f"/api/chats/{ids[-1]}/message",
                                    {"message":"Busy", "request_id":"saturated"})
            assert status==503 and hdr.get("retry-after")=="1"
            assert not a.json("GET",f"/api/chats/{ids[-1]}")["messages"]
            assert a.request("DELETE",f"/api/chats/{ids[0]}")[0]==200
            for future in running:
                future.result()
            assert a.request("GET",f"/api/chats/{ids[0]}")[0]==404
        cid = a.create()
        ready = threading.Event()
        with ThreadPoolExecutor(max_workers=1) as pool:
            running = pool.submit(a.stream, cid, "Long " * 100, first=ready)
            assert ready.wait(10)
            status, _, _ = a.request("POST", f"/api/chats/{cid}/message",
                                     {"message": "Overlap", "request_id": str(uuid.uuid4())})
            assert status == 409, status
            # Stop uses the exact request ID, supplied explicitly below instead.
            running.result()
        cid = a.create()
        key = str(uuid.uuid4())
        ready = threading.Event()
        with ThreadPoolExecutor(max_workers=1) as pool:
            running = pool.submit(a.stream, cid, "Stop " * 100, key=key, first=ready)
            assert ready.wait(10)
            status, body, _ = a.request("POST", f"/api/chats/{cid}/stop", {"request_id": key})
            assert status in (200, 204), (status, body)
            try:
                running.result()
            except (http.client.HTTPException, OSError, AssertionError):
                pass
        wait_status(a, cid, "interrupted")
        result = a.stream(cid, "After stop")
        assert result["text"] == "Turn 1 · After stop", result
    cid = a.create()
    peer = b.create()
    gate = threading.Barrier(2)
    with ThreadPoolExecutor(max_workers=2) as pool:
        survivor=pool.submit(b.stream,peer,"List the numbers from one to a hundred.",barrier=gate)
        a.stream(cid, "Disconnect " * 50, barrier=gate, abort=True)
        assert survivor.result()["text"]
    wait_status(b,peer,"complete")
    wait_status(a, cid, "interrupted")
    assert a.stream(cid, "Recovery")["text"]
    status, body, _ = b.request("DELETE", f"/api/chats/{bid}")
    assert status in (200, 204), (status, body)
    assert b.request("GET", f"/api/chats/{bid}")[0] == 404
    status, body, _ = b.request("POST", "/api/logout", {})
    assert status in (200, 204), (status, body)
    assert b.request("GET", "/api/chats")[0] == 401
    return aid, a.cookie


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--lua", default=None)
    parser.add_argument("--gguf", type=Path)
    args = parser.parse_args()
    args.lua = args.lua or (os.environ["WEB_THLUA"] if args.gguf else os.environ.get("WEB_LUA","lua"))
    with tempfile.TemporaryDirectory(prefix="winlua-chat-") as temp:
        db, stop = Path(temp) / "chat.db", Path(temp) / "stop"
        account(args.lua, db, "alice")
        account(args.lua, db, "bob")
        with server(args.lua, db, stop, args.gguf) as port:
            saved, old_cookie = exercise(port, bool(args.gguf))
        with server(args.lua, db, stop, args.gguf) as port:
            prior = Client(port)
            prior.cookie = old_cookie
            assert prior.request("GET", "/api/session")[0]==401
            alice = Client(port).login("alice")
            assert alice.json("GET", f"/api/chats/{saved}")["messages"]
            bob = Client(port).login("bob")
            assert bob.request("GET", f"/api/chats/{saved}")[0] == 404
    print("Chat integration checks passed.")


if __name__ == "__main__":
    main()
