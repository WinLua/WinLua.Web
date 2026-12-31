# WinLua Studio model serving fixture

The Studio profile runs under WinLua4 with WinLua.Web, lua-http and cqueues-n. Its checked-in bundles exercise binary RBF SVM inference, a small CPU convolution and deterministic local and remote generation. The registry and generation history use SQLite. Job state lives in the fixture controller's memory. A client can disconnect and reconnect while the gateway stays up. Controller restart recovery belongs to Track 3.

## Start the profile

From the WinLua.Web source root, set the runtime and dependency paths in [Running WinLua.Web locally](LOCAL.md). Set `WEB_LUA` to the WinLua4 Lua 5.5 executable. Provision a disposable account and issue a key.

```sh
xmake f -m release -y
xmake build web_native
mkdir -p .local
umask 077
read -rs 'pw?Fixture password (12–256 UTF-8 bytes) '
printf '%s\n' "$pw" | xmake run account .local/studio.db alice
unset pw
export WINLUA_JOB_TOKEN="$(xmake run api_keys .local/studio.db issue alice studio-fixture 1)"
```

Run these commands in separate terminals with the same runtime configuration. Keep the model service port fixed when reusing this fixture database. Touch the specified stop files to drain the listeners.

```sh
xmake run studio_model 8081 .local/stop-model
WEB_STUDIO_FIXTURE_MODE=1 xmake run studio .local/studio.db 8080 8081 .local/stop-studio
```

Sign in at `http://127.0.0.1:8080/`. Open **Jobs**, choose a model and input file, then create, upload and submit. **Poll** resumes a job by ID. A completed job offers verified downloads and **Show prediction trace**. The browser saves model selection per chat. Coding clients use `http://127.0.0.1:8080/v1`, the API key, and `local-chat` or `remote-chat` as the request model. `GET /v1/models` lists both aliases. The fixture coding models stream text.

## Job HTTP contract

Calls are scoped by authenticated account. A bearer key uses `Authorization: Bearer <key>`. Browser writes use the session cookie and `X-CSRF-Token` from `/api/session`. The fixture listener and WinLua4 client use loopback HTTP. A remote client can use an existing authorized tunnel to the listener.

| Operation | Request | Response |
| --- | --- | --- |
| Stage | `POST /api/jobs` with `Content-Type: application/json` and `{"schema_version":1,"submission_key":"sample-1","model":"svm","operation":"predict"}` | Job ID and status. The same key in the same account returns the existing job if the requested alias and operation match. |
| Upload | `PUT /api/jobs/:id/inputs/:name` with raw bytes, artifact `Content-Type` and lowercase hex `X-Content-SHA256` | Job and verified input descriptor. Repeating an identical upload is safe. Submission freezes the job's inputs. |
| Submit | `POST /api/jobs/:id/submit` | Job and resolved model pin once accepted. A replay uses the original job ID and accepted pin after promotion. |
| Poll | `GET /api/jobs/:id` | Job, input descriptors, status and, on success, the complete output manifest. |
| Download | `GET /api/jobs/:id/outputs/:name` | Verified bytes with `Content-Type` and `X-Content-SHA256`. Verify the length and digest against the manifest at the client. |
| Trace | `GET /api/jobs/:id/trace` | Owner-facing projection of verified deployment, bundle, training and build identities for the successful job. |

Job records carry `schema_version`, `id`, `operation`, and `status`. The accepted `model` contains `model_id`, `version`, `digest`, `preprocessing_digest`, `deployment_id`, `backend`, and `adapter`. Running and completed records carry an `attempt_id`. Success also carries `outcome`, `actual_backend`, and `deployment_id`. Input and output descriptors contain `name`, `media_type`, `length` in bytes, and SHA-256 `digest`. The fixture request-body limit is 1 MiB.

Statuses are `staged`, `resolving`, `queued`, `running`, `succeeded`, and `failed`. The controller publishes success after checking the terminal attempt, deployment identity, manifest and every named output. An unknown or out-of-scope ID returns `404`. A key reused with a different model or operation, or a change to submitted input, returns `409`. An input digest mismatch returns `422`.

The `svm` fixture accepts `input.csv` with the exact feature header `x` and one row per observation, or `input.json` with a `rows` array. The `cnn` fixture accepts `input.json` with three numbers per row. Both return `output.json` with `predictions` and `scores`.

## Response limits

The Studio HTTP client defaults to a 1 MiB response body limit. Set
`max_bytes` before opening a response to select a different limit, up to
64 MiB. Declared lengths are checked before body reads. Chunked responses
have a 1 MiB ceiling per HTTP chunk, and fixed-length and close-delimited
bodies are read in blocks of at most 16 KiB. The same request deadline
covers headers and body. The job client checks the output descriptor
against a 16 MiB download limit before contacting the output endpoint.
Set `max_output_bytes` to enforce a smaller limit.

For a remote model, separate limits apply to the HTTP body, decoded text,
NDJSON frames and pending output. Studio accepts up to 1 MiB of body data,
256 KiB of decoded text and 8192 frames per generation. Each frame can
contain up to 64 KiB of encoded data. The consumer queue holds up to
128 items and 64 KiB of text. A generation completes after one completion
frame and the end of the response. Cancelling closes the provider connection
and releases queued output.

## WinLua4 client commands

Set `WINLUA_JOB_TOKEN` in the client terminal. Copy the `id` from `create` into `job`. Each command starts a fresh process and uses a new connection.

```sh
printf 'x\n-0.5\n0.5\n' > .local/svm-input.csv
xmake run studio_client create 8080 sample-1 svm predict
job='<id from create>'
xmake run studio_client upload 8080 "$job" input.csv .local/svm-input.csv text/csv
xmake run studio_client submit 8080 "$job"
xmake run studio_client poll 8080 "$job"
xmake run studio_client download 8080 "$job" output.json .local/svm-output.json
xmake run studio_client trace 8080 "$job"
```

For CNN, use `cnn` as the model, a fresh submission key, and `input.json` with media type `application/json`. The held-out input is `{"rows":[[1,0,0],[-1,0,0]]}`.

The fixture promotion command verifies the candidate via CPU reference replay and atomically publishes its deployment receipt and alias. Accepted jobs retain their original pin.

```sh
xmake run studio promote .local/studio.db svm svm-b
```

## Track 3 integration points

`studio.jobs.mount` takes an authenticated request-to-account function and a controller with `create`, `upload`, `submit`, `get`, `output`, and `trace` methods. See [the fixture controller](../lua/studio/test_controller.lua) for argument and response shapes. Track 3 retains the accepted Studio pin and immutable input descriptors before dispatch. It owns durable submission-key deduplication, state transitions, worker claims, attempt identity and acceptance of a single verified terminal result. Studio resolves model aliases, verifies deployments and exposes the scoped trace. Pass the recognized attempt, actual deployment and actual backend into result publication.

## Local checks

Run `xmake run checks` for the gateway regression suite and the Studio registry, job contract and routing checks. The jobs suite checks incomplete output, stale completion, incorrect execution identity and tampered output.

The [end-to-end check](../tests/studio_e2e.lua) uses a fresh fixture database with an `owner` account (password `local-fixture-password`) and another account. Set `WINLUA_JOB_TOKEN` for the owner and `WINLUA_OTHER_JOB_TOKEN` for the other account. Start the model service as above. In the Studio terminal only, set `WEB_STUDIO_FIXTURE_RUN_GATE=.local/release-jobs`, where that file is absent at startup. Run the following in the client terminal. The test creates the gate only after both chat streams have delivered a chunk.

```sh
mkdir -p .local/evidence
"$WEB_LUA" bootstrap.lua tests/studio_e2e.lua queue 8080 .local/first-id
xmake run studio promote .local/studio.db svm svm-b
"$WEB_LUA" bootstrap.lua tests/studio_e2e.lua verify 8080 "$(cat .local/first-id)" \
    .local/evidence .local/release-jobs .local/studio.db
```

The evidence pairs each prediction with the output descriptor, job pin, deployment, training run and build receipt. The SVM A result labels are `[-1, 1]` and the SVM B labels are `[1, -1]` for the same held-out rows. The CNN labels are `[1, 0]`. `acceptance.json` records the two chat deployments, the coding request pin and the overlapping SVM completion.

## Native CPU SVM with the durable controller

The native profile preserves the Track 1 bundle bytes and runs predictions
through the Track 3 controller. Keep the existing Studio runtime environment
and make the Build checkout, its pinned lua-http/cqueues-n adapter, and
`dkjson` available through `LUA_PATH` and `WEB_HTTP_ROOT` as appropriate.
The controller and Studio use the same private Build artifact directory.

Run `xmake svm-predict` in the configured Track 1 tree with the bundle's
`reference-input.json` and a fresh output path to create `REPLAY_JSON`.
Import this replay and the seven original files into the Studio registry.
`SOLVER_BINARY` is the `torch-n-svm-solver` binary used for replay. The
import checks the held-out output and records the actual solver digest in
its deployment receipt.

```sh
xmake run studio import-svm "$STUDIO_DB" svm-native "$BUNDLE_DIR" \
    "$REPLAY_JSON" "$SOLVER_BINARY" macosx-arm64
```

Set `WEB_STUDIO_DURABLE_CONFIG` to the absolute path of a trusted local Lua
file. The controller's token identities must match each configured scope.
The Studio account ID is an internal account ID represented as a string.
The existing API keys and browser sessions authenticate callers to Studio.
Set the controller tokens in the Studio process environment.

```lua
return {
    controller_port = 8090,
    artifact_root = "/absolute/private/artifacts",
    scratch_root = "/absolute/private/studio-scratch",
    accounts = {
        ["1"] = {scope = "studio-owner", token = assert(os.getenv("STUDIO_OWNER_CONTROLLER_TOKEN"))},
        ["2"] = {scope = "studio-other", token = assert(os.getenv("STUDIO_OTHER_CONTROLLER_TOKEN"))},
    },
}
```

Start Studio with `WEB_STUDIO_DURABLE_CONFIG` set and
`WEB_STUDIO_FIXTURE_MODE` unset. Studio requires exactly one of the durable
configuration or explicit `WEB_STUDIO_FIXTURE_MODE=1`. Startup fails if
neither or both are set. The fixture mode command above enables the fixture
controller and automatic fixture promotion.

Use the `svm-native` alias and the exact Track 1 request JSON. The accepted
job record includes `durable_job_id` for controller history inspection.
Use the Studio `id` for all Studio job commands.

```sh
xmake run studio_client create 8080 sample-native svm-native predict
xmake run studio_client upload 8080 "$job" input.json "$SVM_REQUEST" application/json
xmake run studio_client submit 8080 "$job"
xmake run studio_client poll 8080 "$job"
xmake run studio_client download 8080 "$job" output.json "$SVM_RESULT"
xmake run studio_client trace 8080 "$job"
```

The upload and the frozen submission survive a gateway restart. The same
submission key and account replay the original Studio ID. Track 3 records
attempts and publishes the accepted manifest. Studio verifies the outbox
bytes before download and reports the deployment, exact native bundle,
training run, and recorded build through the trace endpoint. The trace also
includes the durable job and attempt IDs, observed execution backend and
runtime, and the separately verified serving build receipt.

Run the Studio adapter checks from the source root with the same WinLua4
environment. The durable controller check uses a fresh scratch directory.

```sh
xmake run checks
"$WEB_LUA" bootstrap.lua tests/studio_track1_svm.lua "$BUNDLE_DIR"
mkdir -p .local
scratch=$(mktemp -d "$PWD/.local/durable-controller.XXXXXX")
"$WEB_LUA" bootstrap.lua tests/studio_durable_controller.lua "$scratch"
"$WEB_LUA" bootstrap.lua tests/studio_trace.lua
```

### Rebuilt Web sidebar

Set `WEB_CHAT_SIDEBAR_TRIAL=1` before starting Studio to enable the Fetch
and HTMX sidebar links. The JSON sidebar is the default. The model picker
uses the opened conversation and the authenticated model-change response
as its sources of truth. The HTML fragment carries only IDs and titles.
The picker and Jobs link are available in all three sidebar modes. On a
narrow screen they occupy a second header row below the theme controls.

The rebuilt Web candidate carries the Studio fixture from `22915a3` and the
native durable adapter. See [combined verification](VALIDATION.md#combined-studio-and-web-verification)
for the browser, migration, fixture, and real CPU SVM checks.
