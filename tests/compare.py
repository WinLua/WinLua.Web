"""Short end-to-end comparison with Torch-N's stateless HTTP reference."""
from concurrent.futures import ThreadPoolExecutor
import http.client
import os
from pathlib import Path
import re
import select
import statistics
import subprocess
import tempfile
import threading
import time
from urllib.parse import urlsplit
from chat import Client, account

ROOT = Path(__file__).resolve().parents[1]
RUNTIME, MODEL = os.environ["WEB_THLUA"], os.environ["WEB_GGUF"]
PROMPT = "List the numbers 1 through 100 in order, one per line."
env = dict(os.environ, TORCH_N_CHAT_METRICS="1", TORCH_N_CQUEUES_ROOT=os.environ["WEB_CQUEUES_ROOT"],
           TORCH_N_CQUEUES_BUILD=os.environ["WEB_CQUEUES_BUILD"], TORCH_N_HTTP_ROCKS=os.environ["WEB_HTTP_ROCKS"])
TORCH = Path(os.getenv("WEB_TORCH_ROOT", ROOT.parent / "Torch-N-090"))


def baseline(port, barrier):
    con = http.client.HTTPConnection("127.0.0.1", port, timeout=20)
    try:
        con.connect()
        barrier.wait(timeout=10)
        t = time.monotonic()
        con.request("POST", "/generate", PROMPT)
        reply = con.getresponse()
        assert reply.status == 200
        initial = reply.read1(1)
        first = time.monotonic()
        assert initial
        return dict(first_ms=(first-t)*1000, text=(initial+reply.read()).decode())
    finally:
        con.close()


def run(web, tmp):
    stop, db, log = tmp / "stop", tmp / "chat.db", tmp / "metrics"
    samples = {}
    if web:
        account(os.environ.get("WEB_LUA","lua"), db, "benchmark")
        cmd = [os.getenv("XM", "xmake"), "run", "chat", "gguf", str(db), "0", str(stop)]
    else:
        cmd = [RUNTIME, str(TORCH / "inference/chat_server.lua"), MODEL, "0", "4", "96", "2", "batched"]
    with log.open("w") as errors:
        proc = subprocess.Popen(cmd, cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=errors, text=True)
        try:
            for _ in range(50):
                if not select.select([proc.stdout], [], [], 1)[0]:
                    continue
                line = proc.stdout.readline()
                if not line:
                    raise RuntimeError(log.read_text()[-1000:])
                if "http://127.0.0.1:" in line:
                    port = urlsplit(line.split()[-1]).port
                    break
            else:
                raise RuntimeError("server startup timeout")
            client = Client(port).login("benchmark") if web else None
            with ThreadPoolExecutor(max_workers=4) as pool:
                for count in (0, 1, 2, 4):
                    n = max(1,count)
                    ids = [client.create() for _ in range(n)] if web else [None]*n
                    stamp = []
                    gate = threading.Barrier(n+1, action=lambda: stamp.append(time.monotonic()))
                    jobs = [(pool.submit(client.stream, i, PROMPT, barrier=gate) if web
                             else pool.submit(baseline, port, gate)) for i in ids]
                    gate.wait(timeout=10)
                    started = stamp[0]
                    results = [j.result() for j in jobs]
                    elapsed = time.monotonic()-started
                    if not count:
                        continue
                    metrics = re.findall(r"chat-metrics ([\d.]+) (\d+)",log.read_text())
                    assert len(metrics)==2*count, (len(metrics),count)
                    queue = statistics.median(float(q) for q,_ in metrics[-n:])
                    first = statistics.median(result["first_ms"] for result in results)
                    speed = sum(int(tokens) for _,tokens in metrics[-n:])/elapsed
                    samples[n]=(queue,first,speed)
                    print(f"{'web' if web else 'standalone'} {n} clients   "
                          f"queue {queue:.3f} ms   first byte {first:.1f} ms   {speed:.1f} tokens/s")
        finally:
            if web:
                stop.touch()
            else:
                proc.terminate()
            try:
                proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
            proc.stdout.close()
    return samples


if __name__ == "__main__":
    results = {False: [], True: []}
    for index in range(3):
        with tempfile.TemporaryDirectory() as folder:
            for web in ((False,True) if index%2==0 else (True,False)):
                results[web].append(run(web,Path(folder)))
    print("Medians of three warmed rounds, alternating server order")
    for count in (1,2,4):
        for web in (False,True):
            rows=[sample[count] for sample in results[web]]
            medians=[statistics.median(column) for column in zip(*rows)]
            print("web" if web else "standalone", count, *[round(value,3) for value in medians])
