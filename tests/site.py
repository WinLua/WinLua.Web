"""Loopback smoke tests for the XMake site target. Uses only the Python standard library."""
import http.client
import os
import pathlib
import queue
import re
import subprocess
import tempfile
import threading
import time
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parents[1]


def main():
    xmake = os.environ.get("XM", "xmake")
    with tempfile.TemporaryDirectory(prefix="winlua-site-") as tmp:
        stop = pathlib.Path(tmp) / "stop"
        process = subprocess.Popen(
            [xmake, "run", "site", "0", str(stop)],
            cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )
        lines = queue.Queue()
        output = []

        def read_output():
            for line in process.stdout:
                output.append(line.rstrip())
                lines.put(line)

        threading.Thread(target=read_output, daemon=True).start()
        try:
            deadline = time.monotonic() + 30
            port = None
            while time.monotonic() < deadline:
                try:
                    line = lines.get(timeout=0.2)
                except queue.Empty:
                    if process.poll() is not None:
                        break
                    continue
                match = re.search(r"Listening on http://127\.0\.0\.1:(\d+)", line)
                if match:
                    port = int(match.group(1))
                    break
            assert port, "server did not start: " + "\n".join(output)

            def fetch(method, path, body=None, headers=None):
                conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
                try:
                    conn.request(method, path, body=body, headers=headers or {})
                    response = conn.getresponse()
                    return response.status, dict(response.getheaders()), response.read()
                finally:
                    conn.close()

            status, headers, body = fetch("GET", "/")
            assert status == 200 and b"Hello, world!" in body, (status, body)
            assert headers.get("content-security-policy") and headers.get("cache-control") == "no-store", headers
            name = "<script>alert('x')</script>"
            status, _, body = fetch("GET", "/?" + urllib.parse.urlencode({"name": name}))
            assert status == 200 and b"&lt;script&gt;" in body and b"<script>" not in body, (status, body)
            assert fetch("GET", "/?name=%zz")[0] == 400
            assert fetch("PUT", "/")[0] == 405
            assert fetch("POST", "/", b"x" * 4097)[0] == 413
            assert fetch("GET", "/", headers={"Origin": "http://example.invalid"})[0] == 403
            assert fetch("GET", "/", headers={"Host": "example.invalid"})[0] == 403

            stream = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            stream.request("GET", "/stream")
            response = stream.getresponse()
            assert response.status == 200 and response.read(1) == b"c"
            started = time.monotonic()
            assert fetch("GET", "/health")[0] == 200
            assert time.monotonic() - started < 0.45, "health blocked behind stream"
            assert b"chunk 6" in response.read()
            stream.close()

            interrupted = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
            interrupted.request("GET", "/stream")
            response = interrupted.getresponse()
            assert response.read(1) == b"c"
            response.close()
            interrupted.close()
            assert fetch("GET", "/health")[0] == 200
            stop.touch()
            assert process.wait(timeout=10) == 0, "\n".join(output)
            try:
                socket_check = http.client.HTTPConnection("127.0.0.1", port, timeout=1)
                socket_check.request("GET", "/health")
            except OSError:
                pass
            else:
                raise AssertionError("listener remained open after shutdown")
            finally:
                socket_check.close()
            print("site smoke tests passed")
        finally:
            if process.poll() is None:
                stop.touch()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.terminate()
                    process.wait(timeout=5)
            if process.stdout:
                process.stdout.close()


if __name__ == "__main__":
    main()
