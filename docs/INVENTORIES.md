# Local CycloneDX inventories

W10 builds three local test archives and pairs each archive with two
[CycloneDX 1.6 JSON](https://cyclonedx.org/docs/1.6/json/) documents.
The software bill of materials (SBOM) describes the application and reviewed
dependencies. The cryptography bill of materials (CBOM) links algorithms and
protocols to the libraries that provide them. No release assets are uploaded.

## Reproduce the macOS ARM64 run

Use the [local build environment](LOCAL.md), including a built cqueues-n,
the Lua 5.5 rocks tree with luaossl, and the existing GGUF example variables.
Use the Sol-N checkout used for the cqueues-n build. The local profile pins
XMake 3.1.3+HEAD.e844abc40 and Lua 5.5.1. It uses otool to inspect macOS
libraries. Run from the root with the application sources at HEAD.

```sh
export WINLUA4=/path/to/WinLua4
export WEB_LUA="$WINLUA4/build/macosx/arm64/release/lua"
export WEB_LUA_INCLUDE="$WINLUA4/.cache/lua/src"
export WEB_SOL_ROOT=/path/to/Sol-N
export WEB_TORCH_REVISION=2cbab740a94ce2306bba07fbd47cc7eceb1beb1c
export WINLUA_BUILD_ROOT=/path/to/WinLua.Build-W10
export WINLUA_SCHEMA_DIR=/path/to/pinned/schema
export WINLUA_SCHEMA_PYTHON=/path/to/python-with-jsonschema
XM="$WINLUA4/.cache/xmake"
"$XM" build -r web_native
"$XM" run checks
"$XM" w10 --out=build/inventory-01
```

The shared paired-inventory extension currently lives in an isolated
WinLua.Build copy. The Web-specific [payload](../release/payload.lua) maps
logical input names to project-relative files. WinLua4 Lua writes the USTAR
archive. The shared XMake Lua modules check the archive, every member digest,
and the detached inventory. [Web checks](../tests/w10.lua) enforce which
components and cryptographic assets belong in each profile.

Only schema validation uses Python. The shared sbom/validate_schema.py pins the three reference
schema digests. The local check used jsonschema 4.26.0 and the offline
reference registry. A new run needs a new directory. An interrupted run
may leave a .partial directory, which is never accepted as a completed run.

## Results on Web 1a4edd0

| Profile | SBOM components¹ | Crypto assets | Input hashes | Tar entries |
| --- | ---: | ---: | ---: | ---: |
| minimal | 11 | 1 | 82 | 8 |
| password | 15 | 3 | 97 | 20 |
| torch | 22 | 3 | 148 | 20 |

¹ Counts exclude the root archive. They include external and build dependencies.
The two chat profiles package the same application files. Their runtime hashes
differ. The Torch profile records the selected thlua, module tree, llama.cpp
libraries and GGUF digest. The Torch-N reference is supplied by the operator.
The executable hash independently identifies the local binary.

Each archive includes a sorted runtime-inputs.sha256 file. Third-party
runtimes, libraries, models, local accounts, databases and sessions remain
outside the archive. The minimal profile excludes chat, authentication and
storage. The two chat profiles use Argon2id and secure random bytes from
libsodium. All profiles record linked TLS capability. The loopback example
serves plain HTTP. No TLS session, certificate or sign-in provider is implied.

The evidence directory has receipt.json, manifest.json, sbom.cdx.json,
cbom.cdx.json and validation.json. Source revisions refer to the application
payload. Separate hashes identify the local build scripts, profile, validators,
tooling and evidence. Recheck both the shared and Web-specific rules with

```sh
dir=build/inventory-01/password
"$XM" lua "$WINLUA_BUILD_ROOT/sbom/pair.lua" verify "$dir/WinLua.Web-password.tar" "$dir/evidence"
"$XM" lua tests/w10.lua build/inventory-01
```

## Before release

Syft 1.57.2 returned zero identified packages for each local tar. Most
runtime code is external and these samples lack package-manager records.
The reviewed inventory uses file digests, explicit dependencies, Git
revisions, pkg-config metadata and native links. It cannot prove the
complete build history of prebuilt libraries. SQLite is linked through
the macOS shared cache. Some Lua modules, OS libraries and statically
included dependencies still need version, license and provenance review.
Check the cqueues-n facade and upstream notices before redistribution.

Matching hashes establish consistency. The inventories are unsigned and
a malicious replacement of all evidence requires an independent trusted
anchor to detect. No vulnerability or release attestation is implied.
Run the release pipeline against actual distributable bytes and publish
their validated pairs together once qualification is complete.
