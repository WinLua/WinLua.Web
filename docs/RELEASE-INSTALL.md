# Native Web release installation

The Xmake package can build `web_native` from source or install a verified
native module from a release archive. Both modes use the same Lua source
layout and the package-managed dependency versions. The native archive
contains only `web_native.so` on macOS/Linux or `web_native.dll` on Windows
and a release identity record. It contains no third-party libraries.

## Release archive

Configure a source build for the intended platform and architecture. The
archive path must not exist.

```sh
xmake f -m release -y
xmake web-native-release --out=/absolute/path/web-macosx-arm64.tar
```

Record the printed SHA-256 with the release version, platform and
architecture. Use an HTTPS URL for a published archive or a local path
for qualification. Obtain the expected digest independently of the
archive being installed.

```sh
xmake f -c -m release -y --web_release=/absolute/path/web-macosx-arm64.tar \
    --web_release_sha256="$RELEASE_SHA256"
xmake build web_native
xmake install -o "$PWD/.local/install" web_native
```

`--web_release` selects the matching native archive for the checked-out
Web sources. Clear the selection with a clean source configuration
`xmake f -c -m release -y`. Xmake verifies the archive digest, its regular-file members,
release identity, module digest and native header architecture before
installation. Supported architectures are `arm64` and `x86_64`. The
module must be a thin Mach-O library, ELF shared object or PE DLL matching
the requested platform. Mach-O library load commands must use `@rpath`,
`@loader_path`, `@executable_path` or system library paths. Archives with
absolute third-party library paths are rejected.

## Runtime libraries

Use the package-managed SQLite, libsodium and WinLua4 runtime libraries
required by the matching build. On macOS, build with relocatable
`@rpath` install names and configure the executable's runtime search paths
for the installed dependency library directories. On Linux use the package
runtime library search environment or appropriate relative RUNPATHs. On
Windows make the matching DLL directories available to the process loader.
The package launcher must also add the installed module directory to Lua's
`package.cpath`. Verify loading from a relocated package before publishing.
