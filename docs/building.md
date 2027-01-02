# Building Crane from source

Targets: macOS (arm64, x86_64) and Linux (x86_64, arm64).

> [!WARNING]
> **Never run a bare `zig build`.** Name a step and pass `-j2` (`zig build crane -j2`): a bare build compiles about nineteen artifacts at once, each analysing the whole tree at 3 to 13 GB of memory.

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

2. Check the prerequisites: git, curl, tar, xz, python3, about 20 GB of free disk, and the machine's memory: step 6 needs 16 GB. With less, tell me so before you start, and in step 6 build `$ZIG build crane -j2` instead, the Debug build, which needs 8 GB; with less than that, stop and tell me to install a finished program (docs/install.md). On macOS, also the Xcode Command Line Tools (`xcode-select -p`; if missing, run `xcode-select --install` and wait for it). Ask me before installing anything that is missing.

3. Clone the repository and work inside it:
   git clone https://github.com/crane-casa/crane.git && cd crane
   Do not fetch the tests/wpt submodule; the build does not need it.

4. Install Zig 0.17.1. An older Zig does not work: build.zig refuses it by name.
   - If `zig version` prints `0.17.1` already, use that Zig: it is ZIG from here on.
   - Else download https://ziglang.org/download/0.17.1/zig-$ZIG_TARGET-0.17.1.tar.xz, and compare its SHA-256 (`shasum -a 256` on macOS, `sha256sum` on Linux) with the `shasum` that https://ziglang.org/download/index.json has under "0.17.1" and the platform's name.
   - Unpack it under ~/.local/share/crane/toolchains/. Call the binary by its absolute path, `<that dir>/zig-$ZIG_TARGET-0.17.1/zig`, for every command below; it is ZIG from here on.
   - Check that `$ZIG version` prints exactly `0.17.1`.

5. Install V8 16.0.141.32, prebuilt. A system or Homebrew V8 will not link.
   - From the GitHub release `v8-prebuilt-16.0.141.32-1`, download `v8-16.0.141.32-1-$V8_TARGET-static.tar.gz` and `SHA256SUMS`, and verify the checksum as in step 4.
   - Unpack it into jsengines/v8/ in the clone, then rename the directory to Crane's default V8 location (jsengines/v8/ is gitignored):
     mkdir -p jsengines/v8
     tar -xzf v8-16.0.141.32-1-$V8_TARGET-static.tar.gz -C jsengines/v8
     mv jsengines/v8/v8-16.0.141.32-1-$V8_TARGET-static jsengines/v8/16.0.141.32-1
   - Verify the files inside: run `shasum -a 256 -c SHA256SUMS` (macOS) or `sha256sum -c SHA256SUMS` (Linux) in jsengines/v8/16.0.141.32-1.
   - Delete the downloaded tarball.

6. Build the release CLI:
   set -o pipefail
   $ZIG build crane-release -j2 -Dstrip-programs
   - `-Dstrip-programs` leaves out the debug information: with it the build holds a GB or two more and takes longer, and a crash's trace has names. Leave the option away if you want them.
   - Never run a bare `zig build`, and always pass `-j2`. Every artifact compiles the whole tree at 3 to 13 GB of memory, and a bare build compiles about nineteen of them at once.
   - The first build takes about 15 to 45 minutes. Run it in the foreground or wait for it; do not start a second build while it runs.

7. Check the result:
   ./zig-out/bin/crane --version
   ./zig-out/bin/crane --dump-dom 'data:text/html,<body><script>document.body.textContent=6*7</script>'
   The last command must print exactly `<html><head></head><body>42</body></html>`: the page loaded and its script ran.

8. Report back: the Zig path, the V8 directory, the `crane --version` line and the `<html><head></head><body>42</body></html>` line. On a failure, report the command and its first error line, and do not try fixes beyond these steps; the build rules are in AGENTS.md and docs/building-v8.md.
```

## How much memory a build takes

Zig compiles a program as one unit, so the whole of Crane is in memory at once. LLVM gets a release in parts, and optimizes what runs a second time at the link. Each of these steps has processes of its own, and the one at the link holds the most: 7 GB on Linux and 4.6 on macOS ([below](#a-release-in-five-steps)). What all processes of a build with `-j2` from an empty cache hold together at most, in GB of 1,000,000,000 bytes, measured on machines with 14 to 32 cores (December 2026):

| Build | Linux x86_64 | Linux arm64 | macOS arm64 |
| :--- | :--- | :--- | :--- |
| `zig build crane` (Debug) | 4.9 GB | 5.0 GB | 2.7 GB |
| `zig build crane -Dstrip-programs=false` | the same: it is the default there | 9.6 GB | 6.5 GB |
| `zig build crane-release -Dstrip-programs` | 5.8 GB | 5.7 GB | 3.9 GB |
| `zig build crane-release` | 7.1 GB | 7.1 GB | 4.7 GB |
| `zig build crane-lib-release` (January 2, 2027) | 7.2 GB | 6.8 GB | 4.5 GB |

The nightly makes its program for arm64 Linux on an x86_64 host. Until December 2026 LLVM optimized all of a release at the link ([GitHub #2039](https://github.com/crane-casa/crane/issues/2039)): the last such one held 9.8 GB on Linux x86_64, 10.1 on Linux arm64 and 6.2 on macOS. `-Drelease-parts=1` makes one in that way still. It held 10.7 GB on Linux arm64, and 92.6 percent of the counts of the profile fitted it where 97.1 fitted the release in parts, because the profile was recorded of one in parts.

`-Dstrip-programs` leaves out the debug information: the program does the same, and the trace of a crash has addresses in place of names ([below](#a-crash-of-a-stripped-program)). On a machine that has less memory than its build needs, install a finished program ([install.md](install.md)). None of them holds more than 12 GB, which is the aim ([docs/research/compile-redesign.md](research/compile-redesign.md)). What a release holds grows with what runs, and not with all of Crane.

A release holds more as its counted profile ages: LLVM copies more functions into others where it knows less (GitHub #1841). The last row is of profiles that fit 97 % of the counts and more. LLVM's first optimization has no counts, and stays as it is.

### What a step may hold, and what a build held

Each heavy step of the build says how much memory it may hold (`claimMemory` in `build.zig`). `zig build` runs two of them beside each other only when the machine's memory has room for both; `--maxrss 16G` gives it less than the whole machine. When a step held more than it says, the build prints an error with both figures and goes on. One that says more than the machine has does not start, and nothing else does: `--maxrss <bytes>` starts it all the same.

What a build as a whole held at one moment, and the work it took, says

```bash
zig build build-cost -j2 -- --build=crane --against=docs/research/compile-figures.jsonl -- zig build crane -j2
```

It fails at 12 GB (`--limit=<bytes>` for another limit), and when the build holds a tenth more than in the last record of the same build, system and `-j` in the file. It looks ten times a second and says how much of the build's CPU time it saw. Under 90 percent the build may have held more than it says: that is no failure (GitHub #2325), it is said, and the record has it as `seen`. `--history=<file> --commit=<sha>` adds its own record. [`docs/research/compile-figures.jsonl`](research/compile-figures.jsonl) has the builds of commit `2b527ac0d`, from before the work on [#1453](https://github.com/crane-casa/crane/issues/1453), and those since.

Tests that run while a build goes on are no part of that figure, and the limit is not for them (GitHub #2160). How much they hold depends on how many run beside each other, one for each core, and on which of the large ones meet. The tool says it in lines of its own: what the tests held at the build's worst moment, and at their own.

### The C libraries, sixteen files at a time

What the compiler does for a small C file is mostly to read the headers. So the files of BoringSSL, mbedTLS, curl, libwebp and dav1d are compiled in units: a file that includes sixteen of them is compiled as one (`inUnits` in [`src/platform/kit/kit_build.zig`](../src/platform/kit/kit_build.zig)). In a release the functions of a unit are copied into each other as well, which file by file they are not. Some files stand alone, in a list beside each library: a file that gives a name of its own to another thing than a file before it, and one that says to the system's headers what it wants of them, by a macro before the first one.

A new version of a library may bring one more of either. The first kind does not compile, and the error names it; nor does a file that gives a macro another meaning, which the files behind it would get. The second kind compiles and gets other functions than it asks for, without a word, so `zig build check-c-files`, one of the lints, looks for it.

V8's wrapper, one large C++ file, is compiled once for all programs of a Debug build.

### A Debug build in parts

Where LLVM makes the code of a Debug build, the build does not have the compiler make the whole program in one process. Zig's own work on it is one process, which ends with a file of the whole program for LLVM. `tools/llvm_parts` cuts the file into 64 parts and compares them with it. LLVM then makes an object of each part, a process each, and one more links them. A part has nothing in it that another part changes, so after a change LLVM gets only the parts that the change is in, one or two of them, and the build takes the objects of all others from the time before. So is every Debug `crane` and `crane-lib` made, and every test program with the browser in it.

LLVM makes it on every target but x86-64 Linux, where the compiler has a back end of its own for a Debug program. There only a program without debug information (`-Dstrip-programs`, `-Dstrip-tests`) and one with the thread checker go through LLVM: without debug information that back end can take the wrong branch after a comparison of two floats ([#1861](https://github.com/crane-casa/crane/issues/1861)).

On arm64 Linux and on macOS a Debug build has no debug information by default. With it the compiler describes every type and every line to a debugger, which is half as much work again, and three to four times the work after one changed line. A cold `zig build crane -j2`, and the same after one changed line:

| | Linux arm64 | macOS arm64 |
| :--- | :--- | :--- |
| the default | 3.1 minutes, 5.0 GB; then 79 seconds, 2.7 GB | 1.6 minutes, 2.7 GB; then 49 seconds, 2.6 GB |
| `-Dstrip-programs=false`, with debug information | 6.2 minutes, 9.6 GB; then 3.8 minutes, 9.5 GB | 3.2 minutes, 6.5 GB; then 2.4 minutes, 6.5 GB |

What a crash or a failed test says then has no names, and a line of it says which option gives them: `-Dstrip-programs=false` for a program, `-Dstrip-tests=false` for a test file. `-Dllvm-parts=<n>` sets the number of the parts; with 0 the compiler makes the program in one process as it does everywhere else.

### A compiler that stays

Whoever changes a line and wants to know whether the tests still pass gets the answer in seconds with `-Dstay`. The build leaves the compiler of each test program behind when it ends, and the next build asks it:

```bash
zig build test-launch -j4 -Dspec=dom -Dstay                                       # once: as long as ever
zig build test-launch -j4 -Dspec=dom -Dstay -- --filter='remove_child_test*'      # after each edit
```

What stands after `--` is given to the test launcher. `-Dtest-filter='remove_child_test*'` does the same and more: where the names of the files say that a program has no such test, it is not made, and the directory `tests/html` has nine programs. But another pattern is another configuration of the build, which takes a few seconds the first time.

The compiler takes a change up where it was, in a second or two. The tests of `src/dom`, from the save to the linked programs, in the middle of sixty commits of one week in December 2026 that were taken back and put again one after the other, on machines that had other work too:

| | without `-Dstay` | with it | a mistake is told |
| :--- | :--- | :--- | :--- |
| Linux x86_64 | 1,049 billion instructions | 5 billion, 1.4 seconds | after 1.6 seconds |
| Linux arm64 | 1,099 billion instructions | 93 billion, 10 seconds | after 3 seconds |
| macOS arm64 | 1,177 billion instructions | 169 billion, 8 seconds | after 4 seconds |

A change of the build itself begins the programs from nothing, and on x86_64 one of a C or C++ file too.

- **On Linux x86_64** the compiler makes the machine code itself, and puts the changed functions into the program that it linked before (`tools/llvm_parts/patched.zig`). The program has the names of its functions, and a trace may say wrong lines: the launcher says so when a test fails.
- **On arm64 and on macOS** LLVM makes the code. It gets the parts of the program that are others, one to four of 64, and the program is linked anew.
- **It holds memory:** about 3 GB for the tests of `dom`, 6 for those of `html`. A compiler ends when nobody has asked it for 20 minutes, when the machine has less than 4 GB left, or when more than sixteen stay in one cache: then the one that nobody asked for the longest time.
- **It is right:** `zig build check-llvm-parts`, one of the lints, changes a small program twenty times and compares what the compiler that stays makes of it with what one from nothing does, part for part, and on x86_64 by what the two programs say. The test launcher reads the files too: it runs no test that was taken out of its file, and nothing of a program that lacks a test which its files have.
- **An edit that may give a type another layout begins from nothing,** and the build says the place. A compiler that stays keeps constants of the old layout, and nothing that it says tells of them, so the tool reads the sources itself: the types of all members, and what they name ([`tools/llvm_parts/layouts.zig`](../tools/llvm_parts/layouts.zig)). A type with a member more or less that no other one holds is the exception: it is a new type to the compiler, which goes on. It takes 20 thousandths of a second. After a file was saved in the middle of a build the next one begins from nothing too, because nobody knows which text the compiler read. Of 330 commits of the last days of 2026, one in four has such an edit in it.
- **It may end by itself,** by a fault of its own in the middle of an edit. Another takes its place, and who asked has the answer all the same. One that ends from nothing too has met a program at which the linker that puts changes into programs ends, as there are in Zig 0.17.1 for x86_64. The linker of a build without `-Dstay` makes that one from nothing, and a line says so. Each end stands in `llvm-parts/stay/ended` of the cache.
- **It is not for everything.** A program with the thread checker is made from nothing all the same: one that was patched keeps marks of functions that the checker would leave out. The check before a merge is made without it.

### A release in five steps

LLVM works three times on a release, each time in processes of its own, so that none holds more than one of them:

1. **The analysis.** Zig's compiler works through Crane's code and writes a file of it for LLVM. The build divides that into sixteen parts: everything that runs while pages do what pages do is in the first, by the list of the counted profile ([releasing.md](releasing.md), "The counted profile"), with what that calls. The rest is spread over the others, the cold parts.
2. **LLVM's first optimization** of each part in a process of its own (`tools/llvm_parts`, `optimized`). That of a cold part ends with its machine code. A part that is the same as in the last build is not made anew, but one changed line still changes all sixteen ([GitHub #2201](https://github.com/crane-casa/crane/issues/2201)). It copies the functions of `callconv(hot)` into each of their callers. The compiler can do that as well, and takes four times as long: it analyses each of 310,000 copies, and looks for the record of a new one among those of all others ([`tools/llvm_parts/copied.zig`](../tools/llvm_parts/copied.zig)).
3. **The second one, of the first part** with the engine adapter's C++ and the counted profile ([releasing.md](releasing.md), "The counted profile"). It ends with one file of LLVM's own code.
4. **The machine code** of that file, in eight parts, each by a process of its own, as many beside each other as the memory has room for.
5. **The link,** which puts what runs together side by side.

**What a division takes from LLVM it has to be given back,** or a release is slower. LLVM works out much from seeing every caller of a function and every place that touches a variable. So ([`tools/llvm_parts/split.zig`](../tools/llvm_parts/split.zig)):

- A function of the first part that a cold part calls stays private to the first part, and the cold part calls a small function beside it that passes the call on, an *entrance*. Else LLVM hands over its arguments by the address, and who calls it has a guard of the stack to check even when it does not call. The same goes for the engine adapter's functions.
- A small one the cold part has once more for itself, as private as the first, unless that would give another function of the first part a caller it does not have so far: LLVM copies a function that is called in one place into that place, and one that is called in two it often does not.
- What a running function gives an address of its own stack to read comes to the first part, and so does what it calls itself, unless it is very large.
- A variable that running code touches is in the first part with everything that names it.
- Each part has the value of every constant that it names, whoever defines it.
- A hook that hot code reads keeps one pointer to a constant table (`Known`, [`src/process/hook.zig`](../src/process/hook.zig)).
- Functions of the same code are made one at the very end, when each has its own counts.

A release without debug information is divided in the same way, and its functions have the same names: the profile was recorded of a program that has it. Without it the compiler writes the same code in fewer blocks, so a name comes from what a function does ([`plain_body.zig`](../tools/llvm_parts/plain_body.zig)) and a size is a number of instructions.

LLVM works in one thread in the second and the third step. On Linux it begins with one processor and gets the others when it works ([`tools/one_processor.zig`](../tools/one_processor.zig)). The memory allocator of Zig's published compiler has a room for each processor that a process may run on, and one thread alone would go round all of them and leave behind what it gave back: 0.9 GB of 9.5 in the second step on arm64, 0.6 of 8.6 in the third. The files that LLVM writes are the same.

The linker can do the third and the fourth as one step, and did: it held the whole program beside what its eight threads needed. The parts are those that it would make ([`tools/llvm_parts/cut.zig`](../tools/llvm_parts/cut.zig)), and LLVM is told the same of each, so nothing about the program changes. A test makes a small program both ways and compares the two files (`tests/release/counted_profile_test.zig`): it fails when a new version of LLVM divides a program in another way or has a new word for something. A program for macOS is divided by the places of its functions, so that they stand in the program as before; the linker made it in one part, because Mach-O objects cannot say all that the parts have to know of each other, and the tool says it for them.

The library (`crane-lib-release`) has no second optimization: an archive goes to the embedder's own linker. It is divided in the same way all the same, and the code of what runs is cut in eight after its one optimization, each of which gets its machine code in a process of its own ([GitHub #2671](https://github.com/crane-casa/crane/issues/2671)). Until January 2027 one process did both for the whole library, and held 22.8 GB on arm64 Linux. Nothing counts there, so LLVM is told to keep the entrances small: it does not know that no running function calls them. `check-llvm-parts` fails when a step of what ships may hold more than 8 GB and a fifth. A quick build (below) has no second optimization either, and other parts.

In billion instructions and GB for each process, with a counted profile that fits 97 percent of the counts, December 31, 2026. A release in one part is main's of that day, whose profile fitted 87 percent, so it is a little larger than it had to be:

| | Linux x86_64 | Linux arm64 | macOS arm64 |
| :--- | :--- | :--- | :--- |
| the analysis | 1,724, 4.3 GB | 1,523, 4.3 GB | 1,050, 4.2 GB |
| LLVM's first optimization of the first part | 1,736, 6.0 GB | 1,632, 6.0 GB | 1,652, 3.8 GB |
| the same of the fifteen others, with their machine code | 1,905, up to 0.8 GB each | 1,781, up to 1.5 GB each | 1,787, up to 1.0 GB each |
| LLVM's second optimization, of the first part | 1,088, 7.1 GB | 1,021, 7.1 GB | 1,038, 4.6 GB |
| the machine code of that, in eight processes | 2,122, up to 2.0 GB each | 1,928, up to 2.4 GB each | 1,915, up to 1.6 GB each |
| in one part: the first optimization | 3,170, 9.3 GB | 2,941, 9.3 GB | 2,994, 6.1 GB |
| in one part: the second | 1,880, 10.0 GB | 1,785, 10.1 GB | 1,773, 6.2 GB |
| in one part: the machine code, in eight processes | 3,255, up to 2.6 GB each | 3,026, up to 3.4 GB each | 2,924, up to 2.2 GB each |

`crane-webdriver` has no browser in it (GitHub #2610): it starts a `crane` for each session, the one beside it or that of `--crane=<path>`, and drives it over its DevTools pipe ([docs/devtools.md](devtools.md)), as chromedriver, geckodriver and safaridriver drive theirs. From an empty cache it is built in two minutes, with 0.8 GB in the largest process, and is a program of 1 MB. So whoever needs both builds `crane-release crane-webdriver-release`, and the browser that WebDriver drives is the one that ships. Until January 1, 2027 it was a browser of its own, which took as long as the release.

**Where no program may start another one** (`-Dplatform-without=page_processes`, and iOS) `crane-webdriver` has the browser in it, with every session in the one process, by the same code of a session (`src/webdriver/in_process.zig`). A program that has Crane built in takes that module for a WebDriver server of its own. Such a build of it is as large as the browser and is made in one compile.

### A quick build

A release after a change of one line is all of the work above once more: what runs is optimized as one program, so a change anywhere in it is a change of all of it. `-Dquick-release` makes a program for an answer and not to ship: does the web test pass, does the change cost instructions.

```bash
zig build crane-release -j2 -Dquick-release          # zig-out/quick/crane, and crane.modes beside it
zig build wpt-runner -j2 -Dquick-release             # the same, and zig-out/quick/wpt_runner, which drives it
zig build crane-webdriver-release -j2 -Dquick-release  # zig-out/quick/crane-webdriver, which starts the crane beside it
```

It is the release's source in the release's modes: every assertion and every check is in it, its C libraries and V8 are the same. Three things are not: LLVM's second optimization of what runs as one program together with the engine adapter, the counted profile, and debug information. In their place LLVM gets the program in 128 parts (`-Dquick-parts`), and each part once, by itself. The object of a part is kept under the sum of what the part is, so the next build makes only the parts that are others than before.

How much that is, is how little a change reaches ([`split.zig`](../tools/llvm_parts/split.zig), `Choice.ofKept`):

- A function is in the part of the file that it is in, whoever calls it. A call from one part to another stays a call, except that each part has a body of its own of a function of 12 instructions or less. That is the trade: with more of them the program is faster, and a change of one reaches more parts.
- The number in the name of a generic function's copy does not say where in the source its checks stand, nor how many others there are like it ([`names.zig`](../tools/llvm_parts/names.zig)). One line more in a file changes the part that has the texts of its checks, and none of those that call it.
- The values of errors come from a list ([`src/base/error_order.zig`](../src/base/error_order.zig)), and no part says how long an array of another part is.

What no name can hide is a field more in a large structure: what reads the fields behind it is other code.

In billion instructions of all processes together, January 1, 2027, with `-j4`:

| | macOS arm64 | Linux x86_64 |
| :--- | ---: | ---: |
| crane from nothing, with the C libraries | 6,331 | 6,611 |
| after one changed line in `src/dom/mutation.zig` | 980 | 929 |
| after one changed function | 848 | 806 |

The web tests' runner drives that crane and has no browser in it: a small program, in one piece and with no parts of its own.

After a change it holds 3.2 GB at most, in the one process of the analysis, which is most of what is left of the work.

`-Dkept-objects=<directory>` keeps the objects in one place for all trees of a machine, those of the Debug programs that are made in parts too ("A Debug build in parts", above): a part that one tree has made is there for the others. On an arm64 Mac a second tree of the same source took all 128 objects of a quick crane, and all 64 of a Debug one. What no build took for a week is deleted there, and what was taken the longest ago where the directory has more than 16 GB (`-Dkept-objects-gb`). A quick build is made for the processor of what ships, `-Dcpu` says otherwise, so the objects of one machine are right on every other one of its system and can be copied there.

**It is for the answers of a change, and for nothing else.** It runs about a quarter more instructions than the release, and not evenly: read a count of it beside another quick build ([performance.md](performance.md), "Counting a change of your own"). It says what it is in `crane.modes` (`quick build, never a release`), in the web tests' journal (`"build":"quick"`: the runner, one program for both, reads it there, and runs nothing where no `crane.modes` lies beside the `crane` or it names a development build) and in a freeze's BUILD_INFO (`kind=quick build`), and what publishes, times or proves takes the release's builds alone: the results page, `perf_bench`'s windows and reports, the release tool, the merge gate. `wpt_ab` takes its runner only with `--quick`, and runs what it lost again with main's quick build (`--quick-base`) before anybody believes it.

**What its web tests are worth.** On January 1, 2027, on Linux x86_64, every script test that Crane runs was asked with both runners of one tree, 30,428 files, when those still had the browser in them. Six subtests in three files differed, each by chance: they passed in three more runs on both sides. A tree that had two past losses in it again, beside one without them, lost the same four subtests with both, and no other. The runner does not see the reference tests, in which two pages are drawn and their pictures compared: those are the web tests' own runner's, which drives `zig-out/quick/crane-webdriver` and the `crane` beside it. All 29,416 of them ended with the quick programs as with the release's, test by test.

## Getting V8

Crane links V8 16.0.141.32 (commit `01ea1430edb0`). [`building-v8.md`](building-v8.md) has the details: Chromium's `libc++`, ICU's data, Temporal's Rust, Chromium's Linux sysroot and the glibc floor, and the ELF `SHT_CREL` relocations Zig's linker needs stripped.

**A. Prebuilt archives** - the [`v8-prebuilt-16.0.141.32-1`](https://github.com/crane-casa/crane/releases/tag/v8-prebuilt-16.0.141.32-1) pre-release has `v8-16.0.141.32-1-<target>-<static|dynamic>.tar.gz` for the four targets:

```bash
tar -xzf v8-16.0.141.32-1-<target>-static.tar.gz -C ~/v8
(cd ~/v8/v8-16.0.141.32-1-<target>-static && sha256sum -c SHA256SUMS)     # macOS: shasum -a 256 -c
zig build crane-release -j2 -Dv8-dir=$HOME/v8/v8-16.0.141.32-1-<target>-static
```

Unpacked at `jsengines/v8/16.0.141.32-1/`, `-Dv8-dir` can be left out.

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
zig build check-crane-whole -j2      # that program's compile alone, as one piece and without LLVM: with -Doptimize=ReleaseSafe the errors that a build from source meets, in minutes
zig build crane-release -j2          # the release CLI: ReleaseSafe, debug information kept (and crane.dSYM on macOS)
zig build crane-release crane-smoke -j2  # and starts it as its users do: a page, evaluations as Puppeteer and an MCP client send them, Ctrl-C; one line, crane-smoke: PASS or FAIL
zig build crane-release -j2 -Dcounted-profile=none  # without the count of how often each block of Crane runs: either side of a comparison of two builds (docs/releasing.md, "The counted profile")
zig build crane-release -j2 -Dquick-release  # zig-out/quick/crane, for an answer and never to ship: a tenth of the work after a change ("A quick build", above)
zig build build-cost -j2 -- --build=crane -- zig build crane -j2  # what a build held in memory at one moment, and the work it took ("What a step may hold", above)
zig build check-release-linkage -j2  # the release CLI loads only the system's libraries (with -Dtarget=<arch>-linux-gnu.2.31: and needs no newer glibc)
zig build crane-release -j2 -Dstrip-programs  # without debug information, for a machine that only runs it ("A crash of a stripped program", below)
zig build crane-lib-release -j2      # libcrane.a + include/crane.h
zig build crane-webdriver -j2        # the WebDriver server (zig-out/bin/crane-webdriver), which starts the crane beside it: build that too
zig build crane-webdriver-release -j2 # the same, optimized, beside the crane of crane-release
zig build test -j2                   # unit and integration tests, codegen-check, every boundary lint
zig build wpt-runner -j2             # the production WPT runner, and the crane of crane-release, which it drives: both in zig-out/bin, with the crane.modes that says what it is
```

### What the shipped build checks

The release crane, which the production WPT runner drives, and the embeddable library (`crane-lib-release`'s `libcrane.a`) are one configuration ([`tests/wpt_runner/build_mode.zig`](../tests/wpt_runner/build_mode.zig), `releaseRunner`; `releaseLibrary` for the library, which differs only in that no archive is optimized at link time): ReleaseSafe, so Crane's Zig keeps its safety checks, and Crane's own C++ (`v8_wrapper.cpp`) and the C libraries keep the C sanitizer's undefined-behaviour checks as traps. libcurl's own sources have none in any build (`libcurl_sanitize_c` in `src/platform/kit/curl/curl_build.zig` says why). Two things are checked in every other build and not in this one, each by a decision of the user's:

| Without checks | Where it says so | Decided |
|---|---|---|
| zlib | `src/platform/kit/curl/curl_build.zig`, `shipped_zlib_sanitize_c` | 2026-12-20 |
| V8's own header code, where `v8_wrapper.cpp` compiles its inline functions | `src/runtime/engines/v8/build/unchecked_headers.txt`, which names the headers by path | 2026-12-21, and 2026-12-22 for the library, [#748](https://github.com/crane-casa/crane/issues/748) |

Leaving the checks out of anything else, Crane's own C++ above all, is a new decision for the user. The unit tests, the bug-finding runner and the library's Debug build (`crane-lib`) check everything, V8's headers included. What that means for a crash: an empty V8 handle in the shipped build is a fault at address 0, where the bug-finding runner names the failed check.

The configure step refuses a build that differs from its configuration here, by name: `crane compiles the engine's header code with the C sanitizer's checks; its modes say without`.

V8's own `CHECK`s are all in the archives, and they are silent: one that fails ends the process in a trap (SIGTRAP), with no message, as Chrome's V8 does (`is_official_build`; the profiles fit only code of that shape). What it was is in a list instead, `checks.tsv` beside the archives. The test runner reads it when a test ends so and prints the check above the trace; the crash banner does where the list lies beside the program; and one command reads a crash log's entry, below.

### A crash of a release

A crash's entry in the [crash log](crash-reports.md#the-crash-log) has its frames as offsets in the program. Two files of the release's `crane-<tag>-<target>-symbols.tar.gz` say what they are: the program's debug information, for Crane's own code (functions and lines, [no variables](releasing.md#what-a-releases-symbols-say-and-what-not)), and `v8-checks.tsv` for V8's, which lists each of about 60,000 places where a check of V8's ends the process, with its line in V8's source and what stands there. Unpack that package where the program was unpacked, and give the entry, in a file, to one command:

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

`-Dstrip-programs` leaves the debug information out of `crane`, `crane-release`, `wpt-runner`, `wpt-runner-bug-finding`, `gc-bench`, `crane-webdriver`, `crane-webdriver-release` and `crane-lib`. A Debug build has none by default where LLVM makes its code ([above](#a-debug-build-in-parts)); `-Dstrip-programs=false` keeps it. Much of the compiler's work on them is that information, and a program that is only run has no use for it: a cold `crane-release` on Linux x86_64 takes 13.3 trillion instructions without it in place of 22.5, and 20 GB of memory in place of 44. What ships keeps it: with the option, `crane-lib-release` and a crane made for a channel (`-Dchannel`) are refused by name. A build with `-Dsanitize-thread` takes no notice of it, because the thread checker names what it finds.

The trace of a stripped program has addresses and no names. Build the same commit with `-Dstrip-programs=false` and run that: it names its frames.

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

WPT judges two builds of one tree: the **production** runner (`wpt_runner`, which drives the `crane` of `crane-release` beside it), which alone gives the counts and timings, and the **bug-finding** runner (`wpt_runner_bug_finding`: a leak-checking allocator, poison-on-free, Debug checks, the C sanitizers), whose results never count and which must find no crash, leak or poisoned read. [`wpt.md`](wpt.md) has the rest.
