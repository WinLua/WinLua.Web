# Local throughput ceiling

Run from the Web source root with the managed runtime and dependency environment
used by the load jig. Choose a fresh output directory on a volume with sufficient
free space. The server, ordinary load driver, and Studio workloads run on this
machine. Studio runs two independent fixture applications in the server process.

~~~sh
bash tests/load_jig/ceiling.sh /absolute/path/to/fresh-results
bash tests/load_jig/ceiling.sh /absolute/path/to/fresh-smoke smoke
~~~

The runner uses 16 SQLite apps, two Studio apps, 512 KiB JSON requests and the
existing mix of 25% JSON, 50% indexed reads and 25% transactional writes. It
starts at 96 requests/s, steps up to 225, and bisects a failed bracket in
integer requests/s. If 96 fails, it checks 72 and 48 for a passing bracket.
Each step runs for 60 seconds. It holds the highest passing
step for 300 uninterrupted seconds, falling back to lower passing steps if the
hold fails qualification. The selected rate is saved after a successful hold.
If all steps pass, 225 is the tested upper limit.

Qualification requires all offered ordinary work to be dispatched and verified,
no HTTP or Studio failures, verified Studio SVM and CNN work on both hosts,
and completion backlog per window no greater than the driver in-flight limit
(46). Slots may catch up within 50 ms, with older slots counted as missed.
The final drain must finish within 250 ms. Latency percentiles are reported
without imposing an HTTP latency SLO. Completion rates count responses inside
each window; verified slots count requests assigned to the window.

Each case saves per-minute ordinary and separate Studio HTTP and job rates,
latency, scheduling lag, process CPU and event-loop lag. CPU is process CPU time
divided by elapsed wall time, with 100% representing one core. The lag probe
runs on the transport's own cqueues controller at 50 ms intervals. Raw samples,
logs, write receipts and SQLite integrity results remain in the output.
The disk guard stops at 19 GiB of output usage to leave headroom under 20 GiB.
Only the named synthetic SQLite files from the fresh case are removed after
verification evidence has been saved. Failed integrity checks retain the files.

For optional SQLite stage diagnostics, set `WEB_SQLITE_TIMING=1` and use
the regular load jig with a short case. The default ceiling runner leaves this
instrumentation disabled. The timing report consumes the case directories
under the output root, for example

~~~sh
# With the same managed runtime environment as the load jig
"$WEB_LUA" -E bootstrap.lua tests/load_jig/timing_report.lua /path/to/results custom
~~~
