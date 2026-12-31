#!/usr/bin/env bash
# Run from the project root with the XMake environment in docs/REMOTE.md.
set -euo pipefail
umask 077
root=$(mktemp -d "${WEB_TEST_ROOT:-/tmp}/winlua-https.XXXXXXXX")
mkdir "$root/private"
private=$root/private
xm=${WEB_XMAKE:-xmake}
lua=${WEB_LUA:-lua}
caddy=${WEB_CADDY:-caddy}
db=$private/chat.db
gateway= proxy= alice= bob=
cleanup() {
    local pid
    for pid in "$alice" "$bob" "$proxy"; do
        if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
    done
    if [[ -n "$gateway" ]]; then
        touch "$private/stop"
        for _ in {1..25}; do
            if ! kill -0 "$gateway" 2>/dev/null; then break; fi
            sleep 0.2
        done
        if kill -0 "$gateway" 2>/dev/null; then
            local child
            child="$(pgrep -P "$gateway" -x thlua || true)"
            if [[ -n "$child" ]]; then kill "$child" 2>/dev/null || true; fi
            kill "$gateway" 2>/dev/null || true
        fi
        wait "$gateway" 2>/dev/null || true
    fi
}
trap cleanup EXIT
printf 'HTTPS fixture %s\n' "$root"

printf '%s\n' 'Synthetic fixture password 2026' | "$xm" run account "$db" alice > "$root/account.log"
printf '%s\n' 'Synthetic fixture password 2026' | "$xm" run account "$db" bob >> "$root/account.log"
issue() {
    local owner=$1 label=$2
    local key
    key=$("$xm" run api_keys "$db" issue "$owner" "$label")
    [[ "$key" =~ ^wl_[a-f0-9]{32}_[a-f0-9]{64}$ ]]
    printf 'Authorization: Bearer %s\n' "$key" > "$private/$label.header"
    printf '%s\n' "$key" | cut -d_ -f2 > "$private/$label.id"
}
issue alice first
issue alice second
issue bob third

tls_port=$("$lua" bootstrap.lua tests/remote_https.lua port)
chat_host=chat.winlua.test
api_host=api.winlua.test
export WEB_CHAT_ORIGIN="https://$chat_host:$tls_port" WEB_API_ORIGIN="https://$api_host:$tls_port"
export WEB_OPENAI_TEMPLATE=qwen WEB_OPENAI_MODEL=torch-n-local WEB_OPENAI_SLOTS=4 WEB_USER_GENERATIONS=1
export WEB_OPENAI_TOOL_STREAM=incremental WEB_GENERATION_WAKEUP=wake
"$xm" run remote "$db" 0 "$private/stop" > "$root/gateway.log" 2>&1 &
gateway=$!

wait_for() {
    local match=$1 source_file=$2 process=$3 tries=$4
    local attempt
    for ((attempt=0; attempt<tries; attempt++)); do
        if grep -Eq "$match" "$source_file" 2>/dev/null; then return 0; fi
        if ! kill -0 "$process" 2>/dev/null; then break; fi
        sleep 0.1
    done
    printf 'Timed out waiting for %s in %s\n' "$match" "$source_file" >&2
    return 1
}
wait_for 'HTTPS upstream listening' "$root/gateway.log" "$gateway" 600
export WINLUA_UPSTREAM_PORT="$(sed -n 's/.*HTTPS upstream listening on 127\.0\.0\.1:\([0-9]*\).*/\1/p' "$root/gateway.log" | tail -1)"
export WINLUA_CHAT_SITE=$WEB_CHAT_ORIGIN WINLUA_API_SITE=$WEB_API_ORIGIN
export XDG_DATA_HOME="$private/caddy-data" XDG_CONFIG_HOME="$private/caddy-config"
{
    printf '{\n    admin off\n    auto_https disable_redirects\n    local_certs\n    skip_install_trust\n    default_bind 127.0.0.1\n}\n\n'
    cat examples/remote/Caddyfile
} > "$private/Caddyfile"
"$caddy" run --config "$private/Caddyfile" --adapter caddyfile > "$root/caddy.log" 2>&1 &
proxy=$!
ca="$XDG_DATA_HOME/caddy/pki/authorities/local/root.crt"
for _ in {1..160}; do
    if [[ -s "$ca" ]] && curl -fsS --noproxy '*' --connect-timeout 1 \
        --cacert "$ca" --resolve "$chat_host:$tls_port:127.0.0.1" "$WEB_CHAT_ORIGIN/health" > /dev/null; then break; fi
    if ! kill -0 "$proxy" 2>/dev/null; then tail -25 "$root/caddy.log"; exit 1; fi
    sleep 0.1
done
chat=(curl -sS --noproxy '*' --max-time 150 --cacert "$ca" --resolve "$chat_host:$tls_port:127.0.0.1")
api=(curl -sS --noproxy '*' --max-time 150 --cacert "$ca" --resolve "$api_host:$tls_port:127.0.0.1")

expect_status() {
    local expected=$1 observed
    shift
    observed=$("$@" -o /dev/null -w '%{http_code}')
    if [[ "$observed" != "$expected" ]]; then
        printf 'Expected HTTP %s, got %s for %s\n' "$expected" "$observed" "${*: -1}" >&2
        return 1
    fi
}

expect_status 401 "${api[@]}" "$WEB_API_ORIGIN/v1/models"
expect_status 404 "${api[@]}" "$WEB_API_ORIGIN/api/login"
expect_status 404 "${chat[@]}" "$WEB_CHAT_ORIGIN/v1/models"
expect_status 200 "${api[@]}" -H "@$private/first.header" "$WEB_API_ORIGIN/v1/models"
login=(--data-urlencode username=alice --data-urlencode 'password=Synthetic fixture password 2026')
expect_status 403 "${chat[@]}" -H "Origin: $WEB_API_ORIGIN" "${login[@]}" "$WEB_CHAT_ORIGIN/api/login"
"${chat[@]}" -f -c "$private/cookie" -D "$private/login.headers" -H "Origin: $WEB_CHAT_ORIGIN" \
    "${login[@]}" "$WEB_CHAT_ORIGIN/api/login" > "$private/login.json"
# Copy the cookie attributes for verification with the session value removed.
sed -E 's/(winlua_session=)[^;]+/\1[redacted]/' "$private/login.headers" > "$root/login.headers"
csrf="$("$lua" bootstrap.lua tests/remote_values.lua "$private/login.json" csrf)"
printf 'x-csrf-token: %s\n' "$csrf" > "$private/csrf.header"
chat_auth=(-b "$private/cookie" -H "Origin: $WEB_CHAT_ORIGIN" -H "@$private/csrf.header")
"${chat[@]}" -f "${chat_auth[@]}" -X POST "$WEB_CHAT_ORIGIN/api/chats" > "$root/chat.json"
chat_id="$("$lua" bootstrap.lua tests/remote_values.lua "$root/chat.json" id)"

cat > "$root/tools.json" <<'JSON'
{"model":"torch-n-local","stream":true,"stream_options":{"include_usage":true},"max_tokens":96,
"messages":[{"role":"system","content":"load-case:matched-8-0-1"},{"role":"user","content":"Read the Lua fixture, edit its return value to 7, then test for 7. Use the tools."}],
"tools":[{"type":"function","function":{"name":"read_fixture","description":"Read the Lua fixture.","parameters":{"type":"object","properties":{},"required":[],"additionalProperties":false}}},
{"type":"function","function":{"name":"edit_fixture","description":"Replace the fixture return value.","parameters":{"type":"object","properties":{"value":{"type":"integer"}},"required":["value"],"additionalProperties":false}}},
{"type":"function","function":{"name":"test_fixture","description":"Check the fixture return value.","parameters":{"type":"object","properties":{"expected":{"type":"integer"}},"required":["expected"],"additionalProperties":false}}}]}
JSON
cat > "$root/plain.json" <<'JSON'
{"model":"torch-n-local","max_tokens":12,"messages":[{"role":"user","content":"What is 3 + 4? Reply with just the number."}]}
JSON
completions=$WEB_API_ORIGIN/v1/chat/completions
expect_status 401 "${api[@]}" -H 'content-type: application/json' --data-binary "@$root/plain.json" "$completions"
"${api[@]}" -fN -H "@$private/first.header" -H 'Content-Type: application/json' \
    --data-binary "@$root/tools.json" "$completions" > "$root/alice.body" &
alice=$!
wait_for '"tool_calls"' "$root/alice.body" "$alice" 850
expect_status 429 "${api[@]}" -H "@$private/second.header" \
    -H 'Content-Type: application/json' --data-binary "@$root/plain.json" "$completions"
browser_send=(--data-urlencode 'message=What is 3 + 4? Reply with just the number.' --data-urlencode request_id=first)
expect_status 429 "${chat[@]}" "${chat_auth[@]}" "${browser_send[@]}" "$WEB_CHAT_ORIGIN/api/chats/$chat_id/message"
"${api[@]}" -fN -D "$root/bob.headers" -H "@$private/third.header" -H 'Content-Type: application/json' \
    --data-binary "@$root/tools.json" "$completions" > "$root/bob.body" &
bob=$!
wait_for '^HTTP/[0-9.]+ 200' "$root/bob.headers" "$bob" 200
kill "$alice"
wait "$alice" 2>/dev/null || true
alice=
wait "$bob"
bob=
for _ in {1..40}; do
    "$xm" run api_keys "$db" usage alice > "$root/alice-usage.json"
    if grep -q '"disconnected"' "$root/alice-usage.json"; then break; fi
    sleep 0.2
done
grep -q '"disconnected"' "$root/alice-usage.json"
"${api[@]}" -f -H "@$private/second.header" -H 'Content-Type: application/json' \
    --data-binary "@$root/plain.json" "$completions" > "$root/recovered.json"
"${chat[@]}" -fN "${chat_auth[@]}" "${browser_send[@]}" "$WEB_CHAT_ORIGIN/api/chats/$chat_id/message" > "$root/browser.body"
"$xm" run api_keys "$db" revoke "$(cat "$private/first.id")" > "$root/revoke.log"
expect_status 401 "${api[@]}" -H "@$private/first.header" "$WEB_API_ORIGIN/v1/models"
expect_status 200 "${api[@]}" -H "@$private/second.header" "$WEB_API_ORIGIN/v1/models"
"$xm" run api_keys "$db" usage alice > "$root/alice-usage.json"
"$xm" run api_keys "$db" usage bob > "$root/bob-usage.json"
"$lua" bootstrap.lua tests/remote_https.lua "$root" | tee "$root/result.json"
