#!/usr/bin/env bash
set -euo pipefail
umask 077
out=${1:?fresh output directory required}
cd "$(dirname "$0")/../.."
runtime=${WEB_LUA:?managed WinLua4 runtime required}
unset WEB_SQLITE_TIMING
if [[ -n ${LOAD_JIG_DYLD_LIBRARY_PATH:-} ]]; then
    export DYLD_LIBRARY_PATH="$LOAD_JIG_DYLD_LIBRARY_PATH"
fi
mkdir "$out"
out=$(cd "$out" && pwd)
git rev-parse HEAD > "$out/source.txt"
git status --short >> "$out/source.txt"
uname -srm > "$out/platform.txt"
"$runtime" -v >> "$out/platform.txt"
server_pid="" monitor_pid="" case_dir=""
cleanup() {
    if [[ -n $server_pid ]]; then
        : > "$case_dir/stop"
        wait "$server_pid" || true
    fi
    if [[ -n $monitor_pid ]]; then wait "$monitor_pid" || true; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
monitor() {
    local n=0 rss used rest
    while rss=$(ps -o rss= -p "$1") && [[ -n $rss ]]; do
        printf '%s\n' "$rss" >> "$case_dir/rss-kib.txt"
        if (( n % 10 == 0 )); then
            if ! read -r used rest < <(du -sk "$out") || [[ ! $used =~ ^[0-9]+$ ]]; then
                printf 'Disk sampling failed\n' > "$case_dir/disk-stop"
                : > "$case_dir/stop"
                return
            fi
            printf '%s\n' "$used" >> "$case_dir/disk-kib.txt"
            if (( used >= 19 * 1024 * 1024 )); then
                printf 'Disk guard at %s KiB\n' "$used" > "$case_dir/disk-stop"
                : > "$case_dir/stop"
                return
            fi
        fi
        n=$((n+1))
        sleep 0.1
    done
}
run_case() {
    local name=$1 rate=$2 seconds=$3 client_status=0 server_status=0
    case_dir="$out/$name"
    mkdir "$case_dir"
    printf 'Running %s at %s requests/s for %s seconds\n' "$name" "$rate" "$seconds"
    "$runtime" -E bootstrap.lua tests/load_jig/sustained_server.lua "$case_dir" 16 2 "$rate" "$seconds" 524288 2048 1024 > "$case_dir/server.log" 2>&1 &
    server_pid=$!
    for (( attempt=0; attempt<600; attempt++ )); do
        [[ -s $case_dir/ready.json ]] && break
        kill -0 "$server_pid" 2>/dev/null || break
        sleep 0.1
    done
    if [[ ! -s $case_dir/ready.json ]]; then
        printf 'Listener failed to start: %s\n' "$case_dir" >&2
        return 1
    fi
    monitor "$server_pid" &
    monitor_pid=$!
    "$runtime" -E bootstrap.lua tests/load_jig/sustained_client.lua "$case_dir" 16 2 "$rate" "$seconds" 524288 2048 1024 > "$case_dir/client.log" 2>&1 || client_status=$?
    : > "$case_dir/stop"
    wait "$server_pid" || server_status=$?
    server_pid=""
    wait "$monitor_pid" || true
    monitor_pid=""
    printf '%d %d\n' "$client_status" "$server_status" > "$case_dir/exit-status.txt"
    rm -f "$case_dir/ready.json" "$case_dir/ready.json.partial" "$case_dir/measure-start" "$case_dir/measure-start.partial"
    if (( client_status || server_status )) || [[ -e $case_dir/disk-stop ]]; then
        printf 'Case failed or disk guard fired; retaining databases: %s\n' "$case_dir" >&2
        return 1
    fi
    local status=0
    "$runtime" -E bootstrap.lua tests/load_jig/ceiling_report.lua "$case_dir" || status=$?
    if (( status != 0 && status != 3 )); then
        printf 'Evidence verification failed; retaining databases: %s\n' "$case_dir" >&2
        return 1
    fi
    # Only known synthetic databases from this freshly created case.
    local i db
    for (( i=1; i<=16; i++ )); do
        printf -v db '%s/db-%03d.sqlite' "$case_dir" "$i"
        rm -f "$db" "$db-wal" "$db-shm"
    done
    for (( i=1; i<=2; i++ )); do
        printf -v db '%s/studio-%02d.sqlite' "$case_dir" "$i"
        rm -f "$db" "$db-wal" "$db-shm"
    done
    return "$status"
}
if [[ ${2:-} == smoke ]]; then
    run_case smoke 12 6
    exit
fi
clean_rates=()
failed_rate=0
for rate in 96 120 150 180 205 220 225; do
    status=0
    run_case "step-$rate" "$rate" 60 || status=$?
    if (( status == 0 )); then clean_rates+=("$rate")
    elif (( status == 3 )); then failed_rate=$rate; break
    else exit "$status"; fi
done
if (( ${#clean_rates[@]} == 0 && failed_rate == 96 )); then
    for rate in 72 48; do
        status=0
        run_case "step-$rate" "$rate" 60 || status=$?
        if (( status == 0 )); then clean_rates+=("$rate"); break
        elif (( status == 3 )); then failed_rate=$rate
        else exit "$status"; fi
    done
fi
if (( ${#clean_rates[@]} == 0 )); then
    printf 'No clean step. Evidence: %s\n' "$out" >&2
    exit 3
fi
if (( failed_rate )); then
    lower=${clean_rates[${#clean_rates[@]}-1]}
    while (( failed_rate - lower > 1 )); do
        rate=$(( (lower + failed_rate) / 2 ))
        status=0
        run_case "step-$rate" "$rate" 60 || status=$?
        if (( status == 0 )); then clean_rates+=("$rate"); lower=$rate
        elif (( status == 3 )); then failed_rate=$rate
        else exit "$status"; fi
    done
fi
for (( index=${#clean_rates[@]}-1; index>=0; index-- )); do
    best=${clean_rates[index]}
    status=0
    run_case "hold-$best" "$best" 300 || status=$?
    if (( status == 0 )); then
        printf '%s\n' "$best" > "$out/selected-rate.txt"
        printf 'Five-minute hold passed at %s requests/s. Evidence: %s\n' "$best" "$out"
        exit 0
    elif (( status == 3 )); then
        printf 'Five-minute hold failed qualification at %s requests/s; trying next clean step.\n' "$best"
    else exit "$status"; fi
done
printf 'No five-minute hold qualified. Evidence: %s\n' "$out" >&2
exit 3
