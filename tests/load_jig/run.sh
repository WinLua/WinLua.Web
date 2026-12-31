#!/usr/bin/env bash
set -euo pipefail
umask 077

out=$1
profile=$2
shift 2
cd "$(dirname "$0")/../.."
if [[ -n ${LOAD_JIG_DYLD_LIBRARY_PATH:-} ]]; then
    export DYLD_LIBRARY_PATH="$LOAD_JIG_DYLD_LIBRARY_PATH"
fi
runtime=${WEB_LUA:?Managed WinLua4 runtime is required}
mkdir "$out"
{
    git rev-parse HEAD
    git status --short
} > "$out/source.txt"
uname -srm > "$out/platform.txt"
"$runtime" -v >> "$out/platform.txt"
names=()
server_pid=""
monitor_pid=""
case_dir=""

cleanup() {
    if [[ -n $server_pid ]]; then
        : > "$case_dir/stop"
        wait "$server_pid" || true
    fi
    if [[ -n $monitor_pid ]]; then
        wait "$monitor_pid" || true
    fi
    if [[ -n $case_dir ]]; then
        rm -f "$case_dir/ready.json" "$case_dir/ready.json.partial"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sample_rss() {
    local rss
    while rss=$(ps -o rss= -p "$1") && [[ -n $rss ]]; do
        printf '%s\n' "$rss"
        sleep 0.1
    done
}

run_case() {
    local name=$1
    local client_status=0 server_status=0
    shift
    case_dir="$out/$name"
    mkdir "$case_dir"
    printf 'Running %s (DB apps, Studio apps, req/s, seconds, JSON bytes, rows, row bytes = %s)\n' "$name" "$*"
    "$runtime" -E bootstrap.lua tests/load_jig/server.lua "$case_dir" "$@" > "$case_dir/server.log" 2>&1 &
    server_pid=$!
    for (( attempt=0; attempt<300; attempt++ )); do
        [[ -s $case_dir/ready.json ]] && break
        kill -0 "$server_pid" 2>/dev/null || break
        sleep 0.1
    done
    if [[ ! -s $case_dir/ready.json ]]; then
        printf 'Listener failed to start. See %s/server.log\n' "$case_dir" >&2
        return 1
    fi
    sample_rss "$server_pid" > "$case_dir/rss-kib.txt" 2> "$case_dir/rss.log" &
    monitor_pid=$!
    "$runtime" -E bootstrap.lua tests/load_jig/client.lua "$case_dir" "$@" > "$case_dir/client.log" 2>&1 || client_status=$?
    : > "$case_dir/stop"
    wait "$server_pid" || server_status=$?
    server_pid=""
    wait "$monitor_pid"
    monitor_pid=""
    rm -f "$case_dir/ready.json" "$case_dir/ready.json.partial"
    if [[ $client_status -ne 0 || $server_status -ne 0 ]]; then
        printf 'Case exited with client status %d and server status %d. See %s.\n' "$client_status" "$server_status" "$case_dir" >&2
    fi
    printf '%d %d\n' "$client_status" "$server_status" > "$case_dir/exit-status.txt"
    names+=("$name")
}

case "$profile" in
    smoke) run_case smoke 1 2 12 6 65536 1024 1024 ;;
    matrix)
        run_case db01-small 1 0 24 8 65536 2048 1024
        run_case db08-small 8 0 24 8 65536 2048 1024
        run_case db08-studio-small 8 2 24 8 65536 2048 1024
        run_case db08-studio-large 8 2 24 8 524288 2048 1024
        run_case db16-studio-large 16 2 24 8 524288 2048 1024
        run_case db32-studio-large 32 2 24 8 524288 2048 1024
        run_case db16-studio-large-48 16 2 48 8 524288 2048 1024
        ;;
    case) run_case custom "$@" ;;
    *) printf 'Unknown profile %s\n' "$profile" >&2; exit 2 ;;
esac
"$runtime" -E bootstrap.lua tests/load_jig/report.lua "$out" "${names[@]}"
