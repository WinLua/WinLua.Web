"""Exercise the local streaming endpoint and OpenCode in disposable directories."""
import argparse
from collections import deque
import json
import os
from pathlib import Path
import queue
import re
import shutil
import subprocess
import tempfile
import threading
import time
import urllib.request
import uuid

ROOT = Path(__file__).resolve().parents[1]


def start_server(mode):
    env = dict(os.environ, WEB_OPENAI_MODEL="local-model",
               WEB_OPENAI_CONTEXT="8192" if mode == "tools" else "4096",
               WEB_OPENAI_MAX_TOKENS="256" if mode == "tools" else "128",
               WEB_OPENAI_TEMPLATE="qwen" if mode == "tools" else "chatml")
    if not Path(env["WEB_GGUF"]).is_file():
        raise RuntimeError("WEB_GGUF must identify an existing model")
    proc = subprocess.Popen([env.get("XM", "xmake"), "run", "inference_api", "0"],
                            cwd=ROOT, env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, bufsize=1)
    lines, tail = queue.Queue(), deque(maxlen=25)

    def drain():
        for line in proc.stdout:
            tail.append(line.rstrip())
            lines.put(line)
        lines.put(None)

    threading.Thread(target=drain, daemon=True).start()
    deadline = time.monotonic() + 180
    try:
        while time.monotonic() < deadline:
            try:
                line = lines.get(timeout=min(1, max(0.01, deadline-time.monotonic())))
            except queue.Empty:
                continue
            if line is None:
                break
            match = re.search(r"Listening on (http://127\.0\.0\.1:\d+)", line)
            if match:
                return proc, match.group(1), tail
        raise RuntimeError("Server did not start\n" + "\n".join(tail))
    except BaseException:
        stop_server(proc)
        raise


def stop_server(proc):
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def check_stream(url):
    body = json.dumps({"model": "local-model", "stream": True,
                       "messages": [{"role": "user", "content": "Reply with a short greeting."}]}).encode()
    req = urllib.request.Request(url + "/v1/chat/completions", body,
                                 {"Content-Type": "application/json"})
    started = time.monotonic()
    first, content, finish, done = None, [], False, False
    with urllib.request.urlopen(req, timeout=180) as response:
        assert response.status == 200
        assert "text/event-stream" in response.headers.get("Content-Type", "")
        for raw in response:
            line = raw.decode("utf-8").strip()
            if not line.startswith("data:"):
                continue
            data = line[5:].strip()
            if data == "[DONE]":
                done = True
                break
            event = json.loads(data)
            for choice in event.get("choices", []):
                delta = choice.get("delta", {}).get("content") or ""
                if delta:
                    if first is None:
                        first = time.monotonic()
                    content.append(delta)
                finish |= choice.get("finish_reason") is not None
    assert done and finish and "".join(content).strip(), "Incomplete streaming response"
    result = {"first_content_ms": (first-started)*1000, "elapsed_seconds": time.monotonic()-started,
              "chunks": len(content)}
    print(f"SSE passed, first content {result['first_content_ms']:.1f} ms, "
          f"total {result['elapsed_seconds']:.2f} s, {len(content)} content chunks")
    return result


def check_opencode(url, mode, tmp, readme=None):
    executable = shutil.which(os.environ.get("OPENCODE", "opencode"))
    if not executable:
        raise RuntimeError("OpenCode executable not found")
    fixture = tmp / "project"
    fixture.mkdir()
    home = tmp / "home"
    home.mkdir()
    # Isolate OpenCode's configuration, cache, database, and background service.
    env = {k: os.environ[k] for k in ("PATH", "LANG", "LC_ALL", "SYSTEMROOT") if k in os.environ}
    env.update(HOME=str(home), XDG_CONFIG_HOME=str(tmp / "config"),
               XDG_DATA_HOME=str(tmp / "data"), XDG_CACHE_HOME=str(tmp / "cache"),
               XDG_STATE_HOME=str(tmp / "state"), TMPDIR=str(tmp),
               OPENCODE_DISABLE_MODELS_FETCH="true", OPENCODE_DISABLE_DEFAULT_PLUGINS="true")
    permissions = [{"action": "*", "resource": "*", "effect": "deny"}]
    if mode == "tools":
        permissions.extend({"action": "read", "resource": resource, "effect": "allow"}
                           for resource in ("README.md", str(fixture / "README.md")))
    config = {"providers": {"luna": {"name": "Luna", "package": "@opencode/ai/providers/openai-compatible",
              "settings": {"baseURL": url + "/v1"}, "models": {"local-model": {
                  "name": "Local model", "capabilities": {"tools": mode == "tools", "input": ["text"],
                                                          "output": ["text"]},
                  "limit": {"context": 8192 if mode == "tools" else 4096,
                                                  "output": 256 if mode == "tools" else 128}}}}},
              "permissions": permissions}
    (fixture / "opencode.json").write_text(json.dumps(config), encoding="utf-8")
    title = "Luna smoke " + uuid.uuid4().hex
    if mode == "tools":
        if readme:
            contents = readme.read_text(encoding="utf-8")
            title = re.search(r"^# (.+)$", contents, re.MULTILINE).group(1)
        else:
            contents = "# " + title + "\n\nLocal test fixture.\n"
        (fixture / "README.md").write_text(contents, encoding="utf-8")
        prompt = "Use the read tool to read README.md. Reply with its exact H1 title."
    else:
        prompt = "Reply with a short greeting. Do not use tools."
    command = [executable, "run", "--standalone", "--format", "json", "--model", "luna/local-model", prompt]
    started = time.monotonic()
    result = subprocess.run(command, cwd=fixture, env=env, capture_output=True, text=True, timeout=240)
    if result.returncode:
        raise RuntimeError(f"OpenCode exited {result.returncode}\n{result.stderr[-3000:]}\n{result.stdout[-3000:]}")
    events = []
    for line in result.stdout.splitlines():
        try:
            events.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    texts, reads = [], []
    for event in events:
        part = event.get("part", {})
        print("OpenCode event " + json.dumps(event, ensure_ascii=False))
        if event.get("type") == "text":
            texts.append(part.get("text", ""))
        if part.get("tool") == "read" and part.get("state", {}).get("status") == "completed":
            reads.append(part["state"])
    text = "".join(texts)
    if not text.strip():
        raise RuntimeError(f"No OpenCode text event\n{result.stdout[-3000:]}\n{result.stderr[-1000:]}")
    if mode == "tools":
        assert any("README.md" in json.dumps(read) for read in reads), "No completed README read event"
        assert title in text, f"README title missing from answer: {text[:500]}"
    elapsed = time.monotonic()-started
    print(f"OpenCode {mode} passed in {elapsed:.2f} s, "
          f"{len(events)} events, {len(reads)} completed reads")
    print(text[:1000])
    return {"elapsed_seconds": elapsed, "event_count": len(events), "completed_reads": len(reads),
            "reply": text, "expected_title": title if mode == "tools" else None}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("streaming", "tools"), nargs="?", default="streaming")
    parser.add_argument("--report", type=Path)
    parser.add_argument("--readme", type=Path, help="Copy this README into the read-only tool fixture")
    args = parser.parse_args()
    if args.readme and args.mode != "tools":
        parser.error("--readme requires tools mode")
    proc, url, tail = start_server(args.mode)
    try:
        sse = check_stream(url)
        with tempfile.TemporaryDirectory(prefix="luna-opencode-") as folder:
            opencode = check_opencode(url, args.mode, Path(folder), args.readme)
        if args.report:
            with args.report.open("x", encoding="utf-8") as out:
                json.dump({"mode": args.mode, "sse": sse, "opencode": opencode}, out, indent=2)
                out.write("\n")
    except BaseException:
        print("Server log tail:\n" + "\n".join(tail))
        raise
    finally:
        stop_server(proc)


if __name__ == "__main__":
    main()
