# WinLua.Web mixed-load jig

Test whether a single WinLua.Web process can route large JSON and SQLite work across independent apps while two Studio instances accept inference jobs. The listener binds to an ephemeral loopback port and uses the same host routing as a reverse-proxied deployment. Each HTTP request opens its own connection. TLS termination, storage on another host, and network latency are outside the measurement.

## Test plan

1. Seed a separate SQLite database per app with deterministic, indexed records. Generate synthetic JSON with nested records and an exact-size text field. Save one sample request and all the SQLite databases for inspection.
2. Warm each app and offer a fixed aggregate request rate across the process. Mix 25% JSON round trips, 50% indexed aggregate and page reads, and 25% transactions that journal a request and increment a counter.
3. In paired runs, mount two real Studio applications on separate hosts with their own accounts, model registries, and databases. Submit fixture CPU inference jobs through Studio and check results and provenance while ordinary traffic continues.
4. Verify response IDs, echoed data, query results, persisted write counts and bytes, SQLite integrity, and each Studio result. Report scheduled, completed, missed, and failed work, per-route latency percentiles, and sampled server RSS.
5. Use the matrix to compare app and Studio counts, payload sizes, and offered rates. Treat the results as a local regression baseline under the stated workload.

## Run

Configure the project with the managed Xmake dependencies used by the Web build. On macOS or Linux with Bash and `ps`, run from the project root.

```sh
xmake load-jig --out=/tmp/web-jig-smoke
xmake load-jig --out=/tmp/web-jig-matrix --profile=matrix
xmake load-jig --out=/tmp/web-jig-custom --profile=case \
  --apps=8 --studios=2 --rate=24 --seconds=10 --bytes=524288 --rows=2048 --row-bytes=1024
```

Choose a fresh output directory. Each case has a sample request, the fixture databases, the client measurements, the SQLite verification results, sampled RSS, and separate server and client logs. The run writes `summary.md` at the top level and returns a nonzero status if an acceptance check fails. The server and client use WinLua4, lua-http, and cqueues-n. Only the harness and RSS sampler use host utilities.

Studio uses the bundled SVM and CNN models and the fixture job controller. They exercise routing, authentication, job execution, results, and traceability. The matrix includes no LLM weights or GPU work. Case duration applies to the ordinary offered load after warm-up. Studio results use their own timings and overlap counts.

The matrix uses 2,048 seeded rows per DB app and runs up to 32 DB apps with two Studio instances. It compares 64 KiB and 512 KiB requests at 24 requests per second, plus a 48 requests per second stress case. A missed slot is a request the separate load driver could not dispatch on schedule. HTTP errors count requests that were sent and failed a transport or correctness check. The jig treats either as a failed case and saves both counts.
