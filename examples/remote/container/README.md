# WinLua.Web CPU image

This Dockerfile packages the WinLua.Web gateway and an existing Linux x86-64
CPU build of Torch-N with llama.cpp. XMake builds the native code before
staging. The image runs the staged WinLua 5.5 binaries directly.

## Build context

Build from a directory containing this Dockerfile, its `.dockerignore`,
and a `runtime/` tree assembled from matching Ubuntu 24.04 artifacts.

| Path under `runtime/` | Contents |
| --- | --- |
| `bin/` | WinLua `lua` and the Torch-N `thlua` runner with CPU GGUF support |
| `lib/` | Matching `liblua55.so` and the llama.cpp and ggml shared libraries at their runtime filenames |
| `torch/` | Matching Torch-N Lua module `torch.lua` |
| `cqueues/src/lua/`, `cqueues/native/` | WinLua cqueues-n Lua modules and the compiled `cq_native.so` |
| `lua-http/http/` | WinLua lua-http modules |
| `rocks/` | Lua 5.5 runtime dependencies, including LPeg, LPeg patterns and FIFO |
| `web/` | WinLua.Web `bootstrap.lua`, `lua/`, gateway files under `examples/`, and `build/modules/web_native.so` |
| `notices/` | License and attribution files supplied with the staged dependencies |

The build uses a CPU-only runtime. Model weights, SQLite state, API keys,
and Caddy certificate state live outside the build context. Use the verified
CPU artifact set on the staging server for the first build. Rebuild and
check native artifacts before targeting another CPU baseline.

When Docker is available, run from the prepared context:

```sh
docker build --platform linux/amd64 -t winlua-web:cpu .
```

## Run on Linux

Run Caddy on the host using the
[remote gateway configuration](../../../docs/REMOTE.md). Use these same HTTPS
origins for Caddy. Linux host networking lets Caddy reach the gateway at
`127.0.0.1:8090`. Set `WINLUA_UPSTREAM_PORT=8090` for Caddy.

Set `MODEL_FILE` to an absolute path to a readable GGUF file. Set `STATE_DIR`
to an absolute path to a private, persistent directory writable by UID and
GID `10001`. SQLite creates its database and sidecar files there.

```sh
docker run --name winlua-web --network host \
  --env WEB_CHAT_ORIGIN=https://chat.example.com \
  --env WEB_API_ORIGIN=https://api.example.com \
  --mount "type=bind,src=$MODEL_FILE,dst=/models/model.gguf,readonly" \
  --mount "type=bind,src=$STATE_DIR,dst=/var/lib/winlua" \
  winlua-web:cpu
```

The account CLI reads one password line from stdin. Pipe it into
`docker exec -i winlua-web /opt/winlua/bin/lua bootstrap.lua examples/chat/account.lua /var/lib/winlua/chat.db USERNAME`.
Run the key CLI through the same Lua runner with
`examples/remote/keys.lua /var/lib/winlua/chat.db` and the arguments from
the remote gateway guide.
