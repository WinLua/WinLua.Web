# OpenCode and Torch-N

WinLua.Web can serve an OpenAI-compatible local provider backed by Torch-N's
GGUF batch scheduler. The provider owns generation. OpenCode manages the
conversation and executes tools according to its configured permissions.

## Build and run

Use the [local transport dependencies](LOCAL.md) and WinLua4's XMake.
The inference target requires a GGUF-enabled Lua 5.5.1 `thlua` with the
`GgufBatch.submit_formatted` method. The Torch-N patch for that method is
supplied separately. Apply it in an isolated 0.9 development checkout and
build it with the [Torch-N GGUF build instructions][gguf-build]. Keep
`TORCH_N_MODULES` pointed at the staged Torch-N Lua modules.

```sh
export WEB_THLUA=/path/to/thlua
export TORCH_N_MODULES=/path/to/share/torch-n
export WEB_GGUF=/path/to/SmolLM2-135M-Instruct-Q4_K_M.gguf
export WEB_OPENAI_MODEL=torch-n-local
xmake run inference_api 8081
```

The example listens on 127.0.0.1 and serves `GET /v1/models` and
`POST /v1/chat/completions`. It accepts text system, user and assistant
messages, JSON completions and SSE streams. The client can request a final
usage event. Closed connections release their generation tickets. Defaults
are 4,096 context tokens, 128 output tokens, one slot and four CPU threads.
Set `WEB_OPENAI_CONTEXT`, `WEB_OPENAI_MAX_TOKENS`, `WEB_OPENAI_SLOTS` or
`WEB_OPENAI_THREADS` to change them within the example's limits. The example
uses greedy decoding and implements a subset of Chat Completions. It has no
API-key authentication and is intended for loopback use.

For authenticated remote access, use the [HTTPS gateway](REMOTE.md).

## OpenCode 2.6.6 configuration

```json
{
  "$schema": "https://opencode.ai/config.json",
  "model": "winlua/torch-n-local",
  "providers": {
    "winlua": {
      "name": "WinLua",
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": {"baseURL": "http://127.0.0.1:8081/v1"},
      "models": {
        "torch-n-local": {
          "capabilities": {"tools": false, "input": ["text"], "output": ["text"]},
          "limit": {"context": 4096, "output": 128}
        }
      }
    }
  }
}
```

For Qwen3-4B-Instruct-2507, set `WEB_OPENAI_TEMPLATE=qwen`. The Qwen profile
formats tool definitions and results in the model's ChatML format.
For SSE responses, it emits each validated call as soon as the call
is complete. Set `WEB_OPENAI_TOOL_STREAM=buffered` to deliver calls
at the end of the response.
Update the client's model limits to match the server and enable
`capabilities.tools`. The coded profile was checked with this model family.
Other templates need their own formatting and parsing support.

## Checks

```sh
xmake run checks
xmake opencode-check --report=smollm2.json
WEB_GGUF=/path/to/Qwen3-4B-Instruct-2507-Q4_K_M.gguf \
  xmake opencode-check --tools --readme=README.md --report=qwen.json
```

The smoke task starts a disposable loopback listener and runs OpenCode in a
private client instance. The tool test allows reads of the fixture README.
Omit `--readme` to generate a unique heading that the model can obtain only
through a tool call. The test checks for a completed read and the expected
heading in the reply. The fixture and application README check use the same
path through OpenCode and the local model.

See the [shared RTX inference results](VALIDATION.md#shared-rtx-inference-results)
for latency, throughput, tool-call parity, and disconnect checks.

[gguf-build]: https://github.com/WinLua/Torch-N/blob/develop/v0.9.0/inference/GENERATION.md
