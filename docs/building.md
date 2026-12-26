# Building Crane from source

Targets: macOS (arm64, x86_64) and Linux (x86_64, arm64).

> [!WARNING]
> **Never run a bare `zig build`.** Name a step and pass `-j2` (`zig build crane -j2`): a bare build compiles about nineteen artifacts at once, each analysing the whole tree at 6 to 20 GB of memory.

## Requirements

| Requirement | |
| :--- | :--- |
| **Zig `0.17.1`** | From [ziglang.org](https://ziglang.org/download/) or a package manager that has this version; `build.zig` refuses an older one by name ([`tools/zig_toolchain.zig`](../tools/zig_toolchain.zig)), 0.17.0 included (ziglang/zig#37061, #37142). |
| **V8 16.0.141.32 with ICU** | Built against Chromium's hardened `libc++`; a system or Homebrew V8 will not link. See [Getting V8](#getting-v8). |
| **Python 3** | For the WPT server and for building V8 from source. |

## Set up with an AI agent

Paste this prompt into a coding agent (Claude Code, Codex, Cursor, ...) running on the machine that will build Crane. It clones the repository, installs the pinned Zig and the prebuilt V8, builds the release CLI and checks it runs.

```text
Set up a local build of Crane (https://github.com/crane-casa/crane) on this machine. Follow these steps in order, run every command yourself, and stop at the first failure.

1. Detect the platform. Map it to two names:
   - macOS arm64: ZIG_TARGET=aarch64-macos, V8_TARGET=macos-arm64
   - macOS x86_64: ZIG_TARGET=x86_64-macos, V8_TARGET=macos-x86_64
   - Linux arm64: ZIG_TARGET=aarch64-linux, V8_TARGET=linux-arm64
   - Linux x86_64: ZIG_TARGET=x86_64-linux, V8_TARGET=linux-x86_64
   Any other platform is unsupported: stop and say so.

2. Check the prerequisites: git, curl, tar, xz, python3, about 20 GB of free disk, and the machine's memory: step 6 needs 32 GB. With less, tell me so before you start, and in step 6 build `$ZIG build crane -j1` instead, which needs 16 GB on Linux x86_64 and 24 GB elsewhere; with less than that, stop and tell me to install a finished program (docs/install.md). On macOS, also the Xcode Command Line Tools (`xcode-select -p`; if missing, run `xcode-select --install` and wait for it). Ask me before installing anything that is missing.

3. Clone the repository and work inside it:
   git clone https://github.com/crane-casa/crane.git && cd crane
   Do not fetch the tests/wpt submodule; the build does not need it.

4. Install Zig 0.17.1. An older Zig does not work: build.zig refuses it by name.
   - If `zig version` prints `0.17.1` already, use that Zig: it is ZIG from here on.
   - Else download https://ziglang.org/download/0.17.1/zig-$ZIG_TARGET-0.17.1.tar.xz, and compare its SHA-256 (`shasum -a 256` on macOS, `sha256sum` on Linux) with the `shasum` that https://ziglang.org/download/index.json has under "0.17.1" and the platform's name.
   - Unpack it under ~/.local/share/crane/toolchains/. Call the binary by its absolute path, `<that dir>/zig-$ZIG_TARGET-0.17.1/zig`, for every command below; it is ZIG from here on.
   - Check that `$ZIG version` prints exactly `0.17.1`.

5. Install V8 16.0.141.32, prebuilt. A system or Homebrew V8 will not link.
   - From the GitHub release `v8-prebuilt-16.0.141.32-2`, download `v8-16.0.141.32-2-$V8_TARGET-static.tar.gz` and `SHA256SUMS`, and verify the checksum as in step 4.
   - Unpack it into jsengines/v8/ in the clone, then rename the directory to Crane's default V8 location (jsengines/v8/ is gitignored):
     mkdir -p jsengines/v8
     tar -xzf v8-16.0.141.32-2-$V8_TARGET-static.tar.gz -C jsengines/v8
     mv jsengines/v8/v8-16.0.141.32-2-$V8_TARGET-static jsengines/v8/16.0.141.32-2
   - Verify the files inside: run `shasum -a 256 -c SHA256SUMS` (macOS) or `sha256sum -c SHA256SUMS` (Linux) in jsengines/v8/16.0.141.32-2.
   - Delete the downloaded tarball.

6. Build the release CLI:
   set -o pipefail
   $ZIG build crane-release -j2
   - Never run a bare `zig build`, and always pass `-j2`. Every artifact compiles the whole tree at 6 to 20 GB of memory, and a bare build compiles about nineteen of them at once.
   - The first build takes about 15 to 45 minutes. Run it in the foreground or wait for it; do not start a second build while it runs.

7. Check the result:
   ./zig-out/bin/crane --version
   ./zig-out/bin/crane --dump-dom 'data:text/html,<body><script>document.body.textContent=6*7</script>'
   The last command must print exactly `<html><head></head><body>42</body></html>`: the page loaded and its script ran.

8. Report back: the Zig path, the V8 directory, the `crane --version` line and the `<html><head></head><body>42</body></html>` line. On a failure, report the command and its first error line, and do not try fixes beyond these steps; the build rules are in AGENTS.md and docs/building-v8.md.
```

## How much memory a build takes

Zig compiles a program as one unit, so the whole of Crane is in memory at once, and a release is optimized a second time as a whole at its link. The largest compile of each build, the usual figure and the most that was seen of many (December 2026):

| Build | Linux x86_64 | Linux arm64 | macOS arm64 |
| :--- | :--- | :--- | :--- |
| `zig build crane` (Debug) | 7 GB, up to 9 | 18 GB, up to 20 | 9 to 15 GB, up to 17 |
| `zig build crane-release` | 19 GB, up to 29 | 19 GB, up to 35 | 25 GB, up to 28 |
| `zig build crane-release -Dcounted-profile=none` | 17 GB, up to 21 | 17 GB, up to 30 | 18 to 21 GB, up to 24 |

With `-j2` two compiles may run at the same time; `-j1` keeps it to the figures above, and takes longer. `-Dcounted-profile=none` leaves out the last whole-program step: the program does the same and is some 10 to 15 % slower. On a machine that has less memory than its build needs, install a finished program ([install.md](install.md)). That Crane can be built with 16 GB is GitHub #1453.

## Getting V8

Crane links V8 16.0.141.32 (commit `01ea1430edb0`). [`building-v8.md`](building-v8.md) has the details: Chromium's `libc++`, ICU's data, Temporal's Rust, Chromium's Linux sysroot and the glibc floor, and the ELF `SHT_CREL` relocations Zig's linker needs stripped.

**A. Prebuilt archives** - the [`v8-prebuilt-16.0.141.32-2`](https://github.com/crane-casa/crane/releases/tag/v8-prebuilt-16.0.141.32-2) pre-release has `v8-16.0.141.32-2-<target>-<static|dynamic>.tar.gz` for the four targets:

```bash
tar -xzf v8-16.0.141.32-2-<target>-static.tar.gz -C ~/v8
(cd ~/v8/v8-16.0.141.32-2-<target>-static && sha256sum -c SHA256SUMS)     # macOS: shasum -a 256 -c
zig build crane-release -j2 -Dv8-dir=$HOME/v8/v8-16.0.141.32-2-<target>-static
```

Unpacked at `jsengines/v8/16.0.141.32-2/`, `-Dv8-dir` can be left out.

**B. Statically, from source** (the default link, and the release builds'): a monolith - `libv8_monolith.a`, `libv8_libplatform_fat.a`, `libv8_libbase_fat.a`, `libc++_chromium.a`, `librust_v8.a` - with ICU's data linked in, so `crane` needs no `icudtl.dat` and no shared library. About 25 GB free while it builds; Xcode on macOS.

```bash
scripts/build-v8.sh all        # deps checkout profile build verify rust smoke licenses install
scripts/build-v8.sh clean      # optional: the ninja intermediates
zig build crane-release -j2 -Dv8-link=static
```

This is how the prebuilt static archives are made too: V8's C++ and its builtins are compiled with the profiles that Chromium publishes for this very V8, and the C++ is optimized across its files ([building-v8.md](building-v8.md#with-a-profile)). `--profile=none --no-thinlto` leaves both out.

On Linux both architectures compile against Chromium's Debian Bullseye sysroot (glibc 2.31), so a Crane linked with them for `-Dtarget=<arch>-linux-gnu.2.31` starts on every Linux with glibc 2.31 or newer.

**C. Dynamically, from source** - V8 as shared libraries (`libv8`, `libv8_libplatform`, `libv8_libbase`, Chromium's `libc++`, ICU's `libicuuc` and `libicui18n`), for faster relinks while developing. Installed beside a static install, in `out/dynamic/`:

```bash
scripts/build-v8.sh --dynamic all
zig build crane -j2 -Dv8-link=dynamic
./zig-out/bin/crane --version        # the libraries are found through the rpath the build records
```

A dynamically linked `crane` loads those libraries from the V8 directory it was built against (the build records it as the binary's rpath); move them with it, or set `DYLD_LIBRARY_PATH` (macOS) / `LD_LIBRARY_PATH` (Linux) to where they are.

## Build steps

```bash
zig build crane -j2                  # the CLI at -Doptimize (zig-out/bin/crane)
zig build crane-release -j2          # the release CLI: ReleaseSafe, debug information kept (and crane.dSYM on macOS)
zig build crane-release crane-smoke -j2  # and starts it as its users do: a page, evaluations as Puppeteer and an MCP client send them, Ctrl-C; one line, crane-smoke: PASS or FAIL
zig build crane-release -j2 -Dcounted-profile=none  # without the count of how often each block of Crane runs: either side of a comparison of two builds (docs/releasing.md, "The counted profile")
zig build crane-release -j2 -Dcounting-console  # zig-out/counting/crane, to count a change of your own with: never a release (docs/performance.md, "Counting a change of your own")
zig build check-release-linkage -j2  # the release CLI loads only the system's libraries (with -Dtarget=<arch>-linux-gnu.2.31: and needs no newer glibc)
zig build crane-release -j2 -Dstrip-programs  # without debug information, for a machine that only runs it ("A crash of a stripped program", below)
zig build crane-lib-release -j2      # libcrane.a + include/crane.h
zig build crane-webdriver -j2        # the WebDriver browser (zig-out/bin/crane-webdriver)
zig build test -j2                   # unit and integration tests, codegen-check, every boundary lint
zig build wpt-runner -j2             # the production WPT runner (the same build as crane-release)
```

### What the shipped build checks

The release crane, the production WPT runner and the embeddable library (`crane-lib-release`'s `libcrane.a`) are one configuration ([`tests/wpt_runner/build_mode.zig`](../tests/wpt_runner/build_mode.zig), `releaseRunner`; `releaseLibrary` for the library, which differs only in that no archive is optimized at link time): ReleaseSafe, so Crane's Zig keeps its safety checks, and Crane's own C++ (`v8_wrapper.cpp`) and the C libraries keep the C sanitizer's undefined-behaviour checks as traps. libcurl's own sources have none in any build (`libcurl_sanitize_c` in `src/platform/kit/curl/curl_build.zig` says why). Two things are checked in every other build and not in this one, each by a decision of the user's:

| Without checks | Where it says so | Decided |
|---|---|---|
| zlib | `src/platform/kit/curl/curl_build.zig`, `shipped_zlib_sanitize_c` | 2026-12-20 |
| V8's own header code, where `v8_wrapper.cpp` compiles its inline functions | `src/runtime/engines/v8/build/unchecked_headers.txt`, which names the headers by path | 2026-12-21, and 2026-12-22 for the library, [#748](https://github.com/crane-casa/crane/issues/748) |

Leaving the checks out of anything else, Crane's own C++ above all, is a new decision for the user. The unit tests, the bug-finding runner and the library's Debug build (`crane-lib`) check everything, V8's headers included. What that means for a crash: an empty V8 handle in the shipped build is a fault at address 0, where the bug-finding runner names the failed check.

The configure step refuses a build that differs from its configuration here, by name: `wpt_runner compiles the engine's header code with the C sanitizer's checks; its modes say without`.

V8's own `CHECK`s are all in the archives, and they are silent: one that fails ends the process in a trap (SIGTRAP), with no message, as Chrome's V8 does (`is_official_build`; the profiles fit only code of that shape). What it was is in a list instead, `checks.tsv` beside the archives. The test runner reads it when a test ends so and prints the check above the trace; the crash banner does where the list lies beside the program; and one command reads a crash log's entry, below.

### A crash of a release

A crash's entry in the [crash log](crash-reports.md#the-crash-log) has its frames as offsets in the program. Two files of the release's `crane-<tag>-<target>-symbols.tar.gz` say what they are: the program's debug information, for Crane's own code, and `v8-checks.tsv` for V8's, which lists each of about 60,000 places where a check of V8's ends the process, with its line in V8's source and what stands there. Unpack that package where the program was unpacked, and give the entry, in a file, to one command:

```bash
zig build crash-symbols -j2 -- <unpacked release>/bin/crane entry.txt
```

It names every frame, Crane's own with their lines, and a failed check with its words:

```text
  0 v8::internal::JSArrayBuffer::Setup + 0x6b0
    a check of V8's failed: src/objects/js-array-buffer.cc:107: CHECK_LE(backing_store->byte_length(), kMaxByteLength);
  1 v8::internal::Builtin_ArrayBufferConstructor + 0x1f3
```

Any host reads the programs of all four targets, and an entry of another build is refused. For a program of your own the list is `checks.tsv` in the V8 directory that it was linked from: `--checks=<v8-dir>/checks.tsv`. The V8 build makes the list, and its last step makes a check fail in a small program and has this reader find it, for each target.

### A crash of a stripped program

`-Dstrip-programs` leaves the debug information out of `crane`, `crane-release`, `wpt-runner`, `wpt-runner-bug-finding`, `gc-bench`, `crane-webdriver` and `crane-lib`. Much of the compiler's work on them is that information, and a program that is only run has no use for it: a cold `crane-release` on Linux x86_64 takes 13.3 trillion instructions without it in place of 22.5, and 19 GB of memory in place of 41. What ships keeps it: with the option, `crane-lib-release` and a crane made for a channel (`-Dchannel`) are refused by name. A build with `-Dsanitize-thread` takes no notice of it, because the thread checker names what it finds.

The trace of a stripped program has addresses and no names. Build the same commit without the option and run that: it names its frames.

A stripped release is not quite the program that ships. The compiler gives the optimizer other code to start from when nobody will debug it, and about a hundredth of the functions come out otherwise. So a stripped program is no stand-in where the instructions of the shipped one are counted, and the addresses of the one are not the addresses of the other.

A crash that does not come again can be read all the same where the two programs do have the same code, as small ones have. Give both and the trace, from its line `Program: ... loaded at 0x...` on, or the entry of the crash log, in a file. `crash-symbols` compares the code byte for byte first, and refuses a pair that differs:

```bash
zig build crash-symbols -j2 -- <the program with names> --crashed=<the stripped one> trace.txt
```

## Running the Web Platform Tests

WPT is the submodule `tests/wpt` ([crane-casa/wpt](https://github.com/crane-casa/wpt)); its upstream files are never edited, and Crane's own testharness tests are in `tests/wpt/crane/`.

```bash
git submodule update --init tests/wpt
zig build wpt -j2 -- dom/nodes/
./zig-out/bin/wpt_runner --from-file=tests/wpt_0_1_worklist.txt --wpt-root=tests/wpt --parallel=4 --output=wpt-results/my-run
```

WPT judges two builds of one tree: the **production** runner (`wpt_runner`, Crane as `crane-release` builds it), which alone gives the counts and timings, and the **bug-finding** runner (`wpt_runner_bug_finding`: a leak-checking allocator, poison-on-free, Debug checks, the C sanitizers), whose results never count and which must find no crash, leak or poisoned read. [`wpt.md`](wpt.md) has the rest.
