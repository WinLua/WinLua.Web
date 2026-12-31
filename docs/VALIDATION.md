# Local validation of W1–W9

[Run guide](LOCAL.md) · [Roadmap](../ROADMAP.md)

Local changes on WinLua.Web base `b76482c` and Torch-N `develop/v0.9.0`
base `cfe9456` (chat tree `2cbab74`). Apple M4 Max, macOS 26.6.2 ARM64, Lua 5.5.1, XMake
3.1.3 and LPeg 1.1.0. See [dependency notes](TRANSPORT.md). Both projects
include local source changes beyond the base revisions.

## Checks

Run from WinLua.Web with the dependencies in the run guide. Set `XM` to
the absolute XMake executable if it is outside PATH. The Python harnesses
use the standard library. The optional browser test needs an existing
Playwright installation and Chrome.

| Check | Evidence |
| --- | --- |
| W1 · `python3 tests/clean.py` | Copied sources into an empty directory. XMake served HTML and health during a slow stream, closed its listener, then built the optional native module and passed the Lua suite. Used prebuilt dependencies. |
| W2–W3 · `xmake run checks` | Literal precedence, ambiguous routes, malformed input, cleanup, independent coroutines, escaped text, layouts, include cycles and JSON. Clean build also checked a linked asset is rejected. |
| W4 · `python3 tests/backpressure.py` | A non-reading loopback client stalled after 442,368 bytes of a 128 MiB workload. Sampled server RSS rose from 9,168 to 10,688 KiB. Slowest of ten concurrent health calls was 2.98 ms. |
| W5–W7 · `xmake run checks` | Independent providers, invalid configurations, SQLite WAL, second-connection contention, rollback on coroutine close, v1 to v2 upgrade, account isolation, Argon2id, throttling, CSRF, expiry, logout and revoke-all. |
| W8 · `python3 tests/chat.py` | Two accounts, retry deduplication, overlapping sends, Stop, cancellation, delete during generation, saturation with eight active requests, 503 with Retry-After and restart. History pages return at most 50 pairs. |
| W8 · `node tests/browser.cjs` | Disposable Chrome profile with deterministic service. Light, Dark and System, saved theme, login, starter prompts, Enter and Shift+Enter, escaped UTF-8, streaming, reload, Stop, 390 px layout, history drawer and logout. |
| W9 · `python3 tests/chat.py --gguf "$WEB_GGUF"` | Real model, multi-turn replies, 1/2/4 clients, disconnect with another user's stream running, slot recovery, history and restart. |

In Torch-N the GGUF-enabled runtime passed `tests/generation_messages.lua`
with the staged model, including exact single-turn parity, prompt inspection,
role order, whole-turn trimming, overflow and cancellation. The original
`tests/chat_server.py` passed its stateless regression checks. Browser
automation used the deterministic provider. The real-model tests used HTTP.

## Stateful versus stateless HTTP

Run `python3 tests/compare.py`. Set `WEB_TORCH_ROOT` to the Torch-N checkout.
The benchmark starts each server separately and alternates which goes
first across three rounds. Each round starts with a warm-up. Both servers
use identical hardware, runtime, scheduler, prompt, four slots, two CPU
threads, batched generation and up to 96 generated tokens.
SmolLM2-135M-Instruct-Q4_K_M.gguf SHA-256
`2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d`.

| Clients | Server | Native queue ms | First byte ms | Aggregate tokens/s |
| ---: | --- | ---: | ---: | ---: |
| 1 | Torch-N | 0.639 | 39.95 | 343.9 |
| 1 | WinLua.Web + Torch-N | 0.639 | 40.12 | 351.9 |
| 2 | Torch-N | 0.565 | 36.68 | 402.1 |
| 2 | WinLua.Web + Torch-N | 0.564 | 36.29 | 402.6 |
| 4 | Torch-N | 0.105 | 52.56 | 468.7 |
| 4 | WinLua.Web + Torch-N | 0.103 | 52.76 | 466.8 |

Each latency is the median of three round medians. First byte measures
client POST to first visible response byte, a proxy for first-token latency.
The native queue timer starts at scheduler submission, after application
work. Throughput divides the generated token count by wall time from barrier
release to the last HTTP completion. Login and chat creation occur before
measurement. Each measured request starts a fresh conversation.

An early single round took 94.5 ms to first byte at four clients. SQLite
waits staggered submissions. The implementation now signals waiting
coroutines, briefly polls short native operations and gives already
overlapping preparations up to 8 ms to enter one decode batch. A lone
request has no grouping delay. The matched results above show small
differences within the observed run variation. They do not establish a
speed advantage or predict longer histories or sustained load.

## Limits

Local HTTP/1.1, one active server per SQLite database, four CPU generation
slots. No multi-process coordination, encrypted transcript storage or
external authentication. Dependency redistribution review, Xrepo packaging,
CycloneDX evidence and other platforms are still open. No release or
hosted deployment is implied by these checks.

## Shared RTX inference results

The private results index links the RTX 4000 Ada comparison of buffered
and incremental Qwen tool streaming at 8 and 16 slots with a 4K context.
It includes first-call latency, throughput, tool-call parity, disconnect
checks, raw traces, and replay scripts. The earlier context-capacity and
CPU/GPU wake-up sweeps are linked there too.

From a worker with benchmark-storage credentials, read the index with

```sh
aws --endpoint-url https://nyc3.digitaloceanspaces.com s3 cp \
  s3://winlua-torch-n-test-data/torch-n/0.9.0-rc1/openai-serving/qwen-tool-streaming-index-4efa9f38a7941e8a9ce31c28e08515f0f056e81894c9fb3f0d8e2a8d560bebb1.md -
```
