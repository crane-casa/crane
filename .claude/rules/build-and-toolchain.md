---
paths:
  - "build.zig"
  - "build.zig.zon"
  - ".claude/worktrees/*/build.zig"
  - ".claude/worktrees/*/build.zig.zon"
---

# Building Crane: caches, -j and the toolchain

Moved verbatim from AGENTS.md (2026-11-03), section "Before every commit". The core keeps each rule as one line and points here. Claude Code loads this file for the paths above; Codex and a Bash read find it through the core's index.

`zig build test` also includes the compile of crane without a link, which `crane-check` runs alone. `crane-check` compiles the runtime tier's tests as well (src/runtime and tests/runtime, against the engine's test adapter and every other adapter with no engine), where an operation of the engine protocol that an adapter lacks is an error; the integrator's merge check runs `zig build check-linux -j2` and the full `zig build crane -j2`.

**CDP is a compile flag** (`-Dcdp`, default on; the user, 2026-11-21): `zig build check-cdp-off -j2` compiles crane (src/webdriver) with `-Dcdp=false` in a sub-build and links crane into a prefix in the cache (nothing runs). A batch that touches src/devtools, the devtools_transport capability or a `build_options.cdp` site runs it before it merges, and `zig build test-launch -Dspec=devtools`, which compiles and runs src/devtools' unit tests and tests/devtools (src/devtools/README.md; with a `-Dtest-filter` it runs only those).

**A build with every page in one process is Crane too** (`-Dplatform-without=page_processes`; the user, 2026-12-28; GitHub #2149): on iOS, and inside another program that wants it so, there is no second process. `zig build check-one-process -j2` compiles crane, and crane-webdriver with the browser in it, so in a sub-build and links crane into a prefix in the cache (nothing runs), and `zig build test -Dplatform-without=page_processes` runs every test so. A batch that touches src/ipc, or gives a type something that speaks with another process, runs the first before it merges: such a field is an `ipc.Only(...)`, a type without a value in that build, so none of what works with it is compiled into it, and nothing of it needs a guard (src/ipc/root.zig).

**A change to the build graph runs `zig build check-cross-links` for every release target** (lane infra1, queue 244, [ruling infra1-2]). It applies to a lane whose diff touches any of: build.zig or a file it imports, build.zig.zon, any `*_build.zig` or `*_build_protocol.zig`, an engine's `build/` directory, or `tools/release/`. Such a lane adds two lines to each OS's gate job, with the nightly's flags (tools/release/targets.zig `checkArgs`):
- macOS: `zig build check-cross-links -Dtarget=aarch64-macos.13.0 -Dcpu=apple_m1 -Dchannel=nightly -j2 --summary line` and `zig build check-cross-links -Dtarget=x86_64-macos.13.0 -Dcpu=baseline -Dchannel=nightly -frosetta -j2 --summary line`;
- Linux: the same with `-Dtarget=x86_64-linux-gnu.2.31 -Dcpu=baseline`, and with `-Dtarget=aarch64-linux-gnu.2.31 -Dcpu=baseline -fqemu`.

Each line is a configure, seconds long, and compiles nothing. It fails when a program the release steps reach links an artifact built for another CPU architecture or OS. A host tool linked with the target's libraries cannot link in a cross build, and only the nightly cross-builds: the macos-x86_64 nightly broke at 64576a980 and nobody saw it for three days ([lesson](../../docs/lessons/architecture-a-host-tool-linked-like-the-targets-programs-cannot-exist-in-a-cross-build.md)). merge_gate requires the rows, and prints the exact commands when they are missing.

**`zig build check-tests -j2` compiles every test executable and runs none** (lane cdpr, the integrator 2026-11-21): every tests/ directory's executable and every src in-file test root - whatever the launcher would run (build.zig `addSuiteRunWith` adds each). `crane-check` compiles the runtime tier's tests and no other, so a test file is otherwise compiled only by `zig build test`; run `check-tests` on the pool before handing over a batch that adds or changes tests while test runs are paused. It is heavy (each directory is a root compile): `-j2`, through crane-remote.

**What ships is built with a counted profile, a cost pair is not** (GitHub #790, [ruling rel805-11]). The release crane and the production WPT runner are optimized with a count of how often each block of Crane runs, a pinned package of build.zig.zon ([docs/releasing.md](../../docs/releasing.md), "The counted profile"). `-Dcounted-profile=none` leaves it out, and both sides of a comparison of two builds take that: a function that a change touches has lost its counts, and `perf_bench window` refuses a side that has a profile. Each release build says how much of the profile its program still has.

**Pool builds on macOS are `-Dcpu=apple_m1` by default** (lane infra1, queue 255, [ruling infra1-5]). The pool's zig shim adds it on macOS to any Crane `zig build` that names neither -Dcpu nor -Dtarget, as the published consoles are built. The pool moves binaries between its Macs, and a native build on macos-2's M5 Pro holds instructions macos-1.local's M4 Pro lacks: on 2026-12-05 keepdrop1's gc_bench died of SIGILL there, then spun 3 h 28 min in its fault handler. Pass `-Dcpu=native` to build for one host on purpose. Linux builds are unchanged ([lesson](../../docs/lessons/workflow-a-native-cpu-default-binds-every-pool-binary-to-the-mac-that-built-it.md)).

**Local builds use `--cache-dir ~/Library/Caches/crane-z16-cache`, never a cache in `/tmp`.** macOS
deletes `/tmp` files untouched for three days (`com.apple.tmp_cleaner`, nightly at 00:00), and Zig trusts a
cache hit without re-checking its output, so a half-pruned cache entry stays a "hit" with files missing: on
2026-10-02 it made the iOS build fail with `'mbedtls/version.h' file not found` and looked like a build.zig
regression ([lesson](../../docs/lessons/workflow-a-zig-cache-in-tmp-is-pruned-by-macos-and-zig-still-trusts-it.md)).
**Codegen is the exception: `zig build codegen` and `codegen-check` run with a cache of your own**
(`--cache-dir ~/Library/Caches/crane-<lane>-codegen`, deleted when you are done). The shared cache serves
whichever worktree last built the codegen binary, so a regeneration can silently use another lane's
generator: on 2026-10-17 lane leaks4's regeneration picked up lane worklets' unmerged generator hunk.

**Never run a bare `zig build`, and always pass `-j2`.** In a pool job the hosts' zig shim replaces
the `-j` you pass with that host's fair share of root compiles, which it sizes from free memory and the
builds sharing the host. So `-j2` is the Mac's hard cap, and on macos-1/macos-4 it is only a request (the user,
2026-11-01: a fixed `-j2` left a quiet 64 GB host idle). `build.zig` installs
19 artifacts, and every one that embeds the tree is a separate root-module
analysis of ~1M lines at ~3 GB of RAM each, and a release's link takes 20 to 56 GB. One
bare build with several of them beside each other, plus two agents doing the same on a
32 GB machine, is swap, which is what a load average of 68 looked like on 2026-09-22.
`wpt-runner` builds the single executable the WPT loop uses; `-j2` caps the
concurrent root compiles for `test`, which has many. The `wpt` step
(`zig build wpt -j2 -- <path>`) builds `wpt_runner` and runs it - it used to
depend on the whole install step (all 19 artifacts) AND `kill -9` every process
on the WPT ports first, which took the shared server down under three agents
mid-run. Both are gone; but on a shared machine prefer the binary directly:

```bash
./zig-out/bin/wpt_runner --from-file=<list> --parallel=1 --wpt-root=tests/wpt --output=<dir>
```

**The toolchain is Zig 0.17, pinned** (the user, 2026-10-28 and 2026-12-24):
0.17.1, the archive that ziglang.org publishes, unchanged. 0.17.0 cannot build
aarch64-ios (ziglang/zig#37061), so until 0.17.1 shipped the pin was a build of
the 0.17.x branch at 77c319a0f00a, 13 commits before it. It lives
at `~/crane-toolchains/zig-0.17.1/` (`bin/zig` and `lib/zig`) on the Mac and every
pool host, and the pool's zig shim (`~/crane-bin/zig`) runs it for every command.
What v0.1.0 and the nightlies up to December 2026 were built with stays published
(`toolchain-zig-0.17.1-dev.77c319a0f0`), since they build from it.

- **Zig 0.16 is retired** (lane z17f, 2026-11-21): no host or script runs it.
  `build.zig.zon`'s `minimum_zig_version` (0.17.0) is not enforced, so
  `build.zig` refuses any other Zig at configure time, by name
  (`tools/zig_toolchain.zig`, pinned by `zig build test`): anything older than
  0.17, and 0.17.0 itself (#37061; #37142, checkAllAllocationFailures lets
  resizes through). Its message names the pinned build; the errors printed
  beside it are the old Zig failing on 0.17 code.
- **`zig build` takes no `--global-cache-dir`.** The global cache is set only
  through `ZIG_GLOBAL_CACHE_DIR` (the pool's shim exports `~/.cache/zig-017`);
  `--cache-dir` works as before.
- **The configuration is cached, and stays cacheable** (lane cfg1, 2026-11-17).
  `build.zig` runs in a configure process whose result Zig 0.17 caches, keyed
  by build.zig and what it imports, the command line, and the paths the
  configure declared it read: cached it takes 0.03 s on Linux and 0.085 s on
  macOS, redone 1.1 s and 1.6 s. So nothing it reads goes undeclared:
  - **a read of the checkout is a tracked input** - `b.dependOnFileContents`
    for a file, `b.dependOnDirectoryContents` for a listing (its entries'
    names and kinds, NOT recursive: a walk declares every directory it lists;
    build.zig's `ConfigureInputs`). A missing path cannot be one (Zig fails
    the build on it): declare the listing of its nearest existing directory,
    which the path's arrival changes - and where the way to it passes a
    symbolic link whose target is missing, the link's directory by its
    metadata and the directory on
    the TARGET's way, since the link's own directory does not change when
    the target appears (tools/configure_absence.zig `watches`, which
    build.zig's `ConfigureInputs.absent` and the V8 adapter's
    `dependOnAbsence` call; GitHub #79);
  - **a program's answer** (`xcrun`, `curl-config`, `git`) **is asked at make
    time** by a Run step of tools/build_probe.zig, and handed on as a path or
    a sub-build's command line - never asked by the configure;
  - **no Run step sets an environment variable**: `Run.setEnvironmentVariable`
    copies the whole configure-time environment into the configuration, and
    the cache does not key on the environment, so a cached configuration
    replays an old one. Pass the variable as an argument (the test
    launcher's `--child-env=NAME=VALUE`; for a program run directly,
    `env NAME=VALUE <program>`);
  - `b.graph.poisonCache()` only for a file that is there and cannot be
    read (the V8 adapter's `readTracked`). `zig build check-configure-cache`
    (part of `zig build test`) configures every gate's flag set with
    `--cache-poison=disallowed` and fails on a poisoning call or an
    environment copy; and it configures with the engine's configure-time
    files missing (a missing directory, a link whose target is missing),
    then there, and fails unless the configuration is made again with the
    engine ready, then comes from the cache
    (tools/configure_absence_check.zig).
- **The macOS SDK is the default one.** Zig 0.17's libc++ builds against the
  macOS 27 SDK, so the 0.16 workaround that built against a 26.x SDK through a
  libc file (`useBuildableMacosSdk`, the `INFINITY` break) is gone. Do not put
  an `xcrun` shim on PATH: Zig asks `xcrun --sdk macosx --show-sdk-path`, and
  `/tmp/sdkshim` broke the build twice by answering it with the wrong SDK.

### A lane's tests run where there is room, without debug information

The hosts' own `zig` builds every test program without debug information
(`-Dstrip-tests`, since 2026-12-24). Such a program goes through LLVM on every
system, in four parts, each in a process of its own (docs/building.md, "A Debug
build in parts"). The compiler has a faster back end of its own for x86-64 Linux,
and only a program that keeps its debug information gets it: without it that back
end can take a wrong branch (GitHub #1861).

`check-tests -Dspec=html` after one changed function, all processes of the build
together (December 26 and 27, 2026):

| Where | Time | Memory |
|---|---|---|
| x86-64 Linux, `-j4` | 2.8 minutes | 10.8 GB |
| a Mac, `-j2` | 71 seconds | 3.4 GB |
| arm64 Linux, `-j2` | 2.6 minutes | 6.4 GB |

- `crane-remote.sh` sends a lane's test job to x86-64 Linux where a slot is free
  and the load allows it, then to arm64 Linux, then to a Mac. What counts for a
  hand-in is still one run on x86-64 Linux, or the batch's own whole run.
- A failing test still says its name, its seed and its message. For its line
  numbers build its one file with them, on any system: `zig build test-launch
  -Dtest-file=<file> -Dstrip-tests=false` (2 to 3 minutes, 6 to 9 GB).
  `CRANE_OWN_OS=1` before a command holds it on the system that it names: its own
  code changed, or a failure was seen there.
- A batch runs everything on macOS, and under the thread checks, once for all
  its members. A lane needs neither for its hand-in.
- Release programs, thread-checked builds and measurements cost LLVM's price
  everywhere and go to whichever host has room; an arm64 Linux host makes the
  x86-64 release programs byte for byte.

### The release crane runs before every merge

(Moved here from AGENTS.md on 2026-11-27 so that file stays under the 24 KB cap some agent harnesses put on rules files; AGENTS.md keeps the one-line rule. Until 2026-12-16 this was "The release console runs before every merge", a smoke of the browser console.)

**The release crane runs before every merge** (the user, 2026-11-24 7:01 AM ET: "do it"; 2026-12-16 10:08 AM ET, retiring the browser console: "There should be another way to confirm the build with the crane bin"; lane norepl1, [ruling norepl1-1]): the branch's own release crane - the binary that ships, built as the published macOS binaries are: `zig build crane-release -j2 -Dcpu=apple_m1` (a native-CPU build did NOT inline the 2026-11-23 break and passed; `-Dwpt-runner-release` names the same build and may be given; `-Dwpt-runner-release-fast` is the ReleaseFast column and does not count) - dumps the smoke page, `./zig-out/bin/crane --dump-dom 'data:text/html,<body><script>document.body.textContent=6*7</script>'`, and prints exactly `<html><head></head><body>42</body></html>` after the build, on the tree that merges, whatever cost exemption the lane claims; the merge report quotes the line. The page's script writes 6*7 as the body's text, so `42` is printed only when the page loaded and its script ran, and the number is nowhere in the command. A crane that says it started without its snapshot fails, as in the release tool's smoke. The dump opens no listener and reads no input, so the smoke runs beside other jobs on a pool Mac with no port to collide on. One macOS job, the dump its last command (merge_gate reads what follows the last Build Summary):

```
crane-remote.sh --os macos <mirror> "zig build crane-release crane-smoke -j2 -Dcpu=apple_m1 --summary line && ./zig-out/bin/crane --dump-dom 'data:text/html,<body><script>document.body.textContent=6*7</script>'"
```

A pool Mac keeps each release crane it built that way for a clean tree in its store (tmp/remote/console-store.sh, `~/crane-consoles/<tree40>/crane/`), and a smoke at exactly that tree may run the store's copy instead of a rebuild: one macOS crane-remote job whose whole command is `bash $HOME/crane-console-store.sh smoke <tree40>` (the 40 hex digits of `git rev-parse <rev>^{tree}`, written out: the host has no git), which checks the entry (BUILD_INFO's tree= and zig=, SHA256SUMS, crane.modes ReleaseSafe + apple_m1), runs the clone's dump of the smoke page and prints `the crane exited <rc>`; merge_gate counts it only when the entry's BUILD_INFO tree= is the git tree that merges and its SHA256SUMS hold (lane gate3, [rulings gate3-1, gate3-2]). Debug tests and the WPT runner (its own entry point) cannot see a release-only break: on 2026-11-23 a 1 MiB stack buffer inlined into the console's start made every script throw for ~11 hours (lesson in docs/lessons/).
