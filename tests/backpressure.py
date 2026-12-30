"""Compare a bounded slow reader with the loopback health request on macOS/Linux."""
import http.client
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time

with tempfile.TemporaryDirectory() as tmp:
    stop = Path(tmp)/"stop"
    p = subprocess.Popen([os.getenv("WEB_LUA","lua"),"bootstrap.lua","tests/backpressure.lua",str(stop)],
                         stdout=subprocess.PIPE,text=True)
    def rss():
        return int(subprocess.check_output(["ps","-o","rss=","-p",str(p.pid)]))
    try:
        port=int(p.stdout.readline())
        start=rss()
        samples=[start]
        delays=[]
        with socket.socket() as slow:
            slow.setsockopt(socket.SOL_SOCKET,socket.SO_RCVBUF,4096)
            slow.connect(("127.0.0.1",port))
            slow.sendall(f"GET /pressure HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n\r\n".encode())
            for _ in range(10):
                time.sleep(0.06)
                c=http.client.HTTPConnection("127.0.0.1",port,timeout=2)
                t=time.monotonic()
                c.request("GET","/health")
                response=c.getresponse()
                assert response.status==200
                sent=json.loads(response.read())["bytes"]
                delays.append(1000*(time.monotonic()-t))
                c.close()
                samples.append(rss())
        assert 0 < sent < 128*1024*1024
        assert max(samples)-start < 32*1024
        assert max(delays)<350
        print(f"Slow reader accepted {sent} bytes, RSS {start} to {max(samples)} KiB, max health {max(delays):.2f} ms")
    finally:
        stop.touch()
        try:
            p.wait(timeout=5)
        except subprocess.TimeoutExpired:
            p.terminate()
            p.wait()
        assert p.returncode==0
