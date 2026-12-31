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

## Interactive sidebar trial

Local macOS ARM64 verification used WinLua4 Lua 5.5.1, the staged lua-http
and cqueues-n dependencies, and the deterministic chat service. The
[Studio trial guide](STUDIO-SIDEBAR.md), [Lua Pages guide](LUA-PAGES.md) and
[fragment contract](HTML-FRAGMENTS.md) document the implementation.

- The untouched baseline and integrated `xmake run checks` runs passed.
  The integrated suite covered typed conversation IDs, source diagnostics,
  callback order and isolation, full-page/fragment parity, owner isolation,
  revocation and expiry during list lookup, and unchanged JSON and CSRF.
- The minimal site served health during an active stream. Its page used
  only the core server path even with the Studio opt-in flag set.
- The Chrome suite covered the default client and both trial modes. Trial
  checks covered an empty initial page, restoration without duplicate list
  requests, UTF-8 and HTML-like titles, create, select, delete, focus,
  streaming, Stop, retry, independent cancellation, failed refresh, delayed
  logout responses and fallback when the HTMX script failed to load.

Each cold observation used a fresh browser context and the same saved
conversations. Totals include the restored page and its API and asset
responses, using the browser's `transferSize`. All three modes use the
same application JavaScript file in the integrated trial. Each warm median
is from 15 sequential refreshes and includes local browser scheduling.

| Mode | Cold requests | Cold transfer | Requests per warm refresh | Warm median |
| --- | ---: | ---: | ---: | ---: |
| Default JSON | 6 | 40,697 B | 1 | 1 ms |
| Fetch HTML | 5 | 40,805 B | 1 | 1 ms |
| HTMX HTML | 6 | 93,349 B | 1 | 2 ms |

The full-page include removed the initial list GET in both HTML modes.
HTMX added a 52,182-byte script plus HTTP overhead. The shared browser
implementation grew from 361 to 464 lines for the trial. Its new code
handles session and navigation checks, focus restoration, fallback, and
HTMX swap events. The local latency measurements have millisecond
resolution and do not establish production performance or throughput.
This run qualified the deterministic local service and staging of the
optional asset. Real-model, reverse-proxy and release-package qualification
remain separate, as does reconciliation with the Track 2 Studio fixture.

Keep the Lua Pages components and shared fragment. Use Fetch HTML as the
first opt-in option and retain HTMX for further evaluation. Keep the default
client as the release baseline pending an adoption decision.

## Combined Studio and Web verification

The rebuilt Web candidate runs the fixture and durable Studio profiles with
its Lua Pages renderer and optional sidebar. The model picker follows the
opened conversation and authenticated changes. The HTML sidebar keeps its
ID and title contract. See [Studio setup](STUDIO.md) for the profile and
model import commands.

- The WinLua4 suite passed with the Pages, fragments, Studio registry,
  jobs and routing checks. The separate native bundle and durable adapter
  checks passed, including retry over a SQLite reopen and account isolation.
- The guarded schema upgrade preserved conversation history from v3 to v4.
  Model selection and turn provenance persisted across a database reopen.
- Chrome passed the default, Fetch and HTMX sidebars with the rebuilt chat
  lifecycle. In Studio it verified the model picker, Jobs link, saved history,
  stale model responses after navigation and logout, and a 390 px viewport.
- The site-only listener served health during an active stream. The Studio
  fixture passed promotion, reconnect, CPU prediction during two streams,
  CNN outbox retrieval and coding-stream provenance.
- The independent durable CPU run executed the real native SVM, recovered
  after two controller restarts, and published one completion. All six
  labels and scores matched the native baseline. The maximum score
  difference against scikit-learn was `5.843460049170801e-9`.

| Sidebar mode | Cold requests | Cold transfer | Warm median |
| --- | ---: | ---: | ---: |
| Default JSON | 6 | 43,802 B | 1 ms |
| Fetch HTML | 5 | 43,910 B | 1 ms |
| HTMX HTML | 6 | 96,454 B | 1 ms |

Each mode used one request per warm refresh over 15 samples on loopback.
Cold observations used fresh Chrome contexts and the same saved
conversations. The measurement harness used the deterministic chat profile.
