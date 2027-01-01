# Building V8 for Crane

Crane links **V8 `16.0.141.32`** (commit `01ea1430edb06e8a75d8993ff23c27b7c857453d`, the V8 shipped in Chrome 160) built with **ICU 78** (`v8_enable_i18n_support = true`), **Temporal** (`v8_enable_temporal_support = true`), and **Chromium's hardened `libc++`** (`use_custom_libcxx = true`).

System or Homebrew V8 packages cannot be linked: V8's public C++ headers inline pointer-compression, sandbox, and `cppgc` ABI details and pass `std::unique_ptr` / `std::shared_ptr` across the boundary, so Crane's C++ adapter (`src/runtime/engines/v8/v8_wrapper.cpp`) must compile against the exact `v8-gn.h`, Chromium `libc++` headers, and ICU defines produced by the V8 build it links.

Three paths are supported:

1. **[Option A: Prebuilt V8 Tarballs](#option-a--prebuilt-v8-tarballs-fastest)** (recommended for almost everyone)
2. **[Option B: Statically Compiling V8 from Source](#option-b--statically-compiling-v8-from-source-default)** (default for `crane-release`, single self-contained binary)
3. **[Option C: Dynamically Compiling V8 from Source](#option-c--dynamically-compiling-v8-from-source)** (component build for faster iterative relinks)

---

## Prerequisites

- **Pinned Zig:** `0.17.1`. Zig `0.17.0` is refused by `build.zig` ([`tools/zig_toolchain.zig`](../tools/zig_toolchain.zig)).
- **Targets:** `macos-arm64`, `macos-x86_64`, `linux-x86_64`, and `linux-arm64` (cross-compiled from Linux `x86_64` with Chromium's Debian Bullseye `arm64` sysroot because V8's `DEPS` ships Linux prebuilt clang/rustc/gn for `x64` hosts only; `linux-x86_64` builds against the Bullseye `amd64` sysroot, so both Linux archive sets need glibc 2.31 or newer).
- **When compiling V8 from source (Options B & C):**
  - `git`, `python3` (with the `lzma` module for unpacking `.tar.xz` GCS packages), `curl`, `tar`
  - **~25 GB free disk** at `$V8_ROOT` (checkout ~10 GB, Ninja build output ~10 GB)
  - **macOS:** full Xcode installation at `/Applications/Xcode.app/Contents/Developer` (or `DEVELOPER_DIR` set). Chromium's GN scripts query `xcodebuild` for the SDK, which Command Line Tools alone cannot answer.

---

## Option A — Prebuilt V8 Tarballs (Fastest)

Download the tarball matching your target (`macos-arm64`, `macos-x86_64`, `linux-x86_64`, or `linux-arm64`) and link mode (`static` or `dynamic`) from the [`v8-prebuilt-16.0.141.32-1`](https://github.com/crane-casa/crane/releases/tag/v8-prebuilt-16.0.141.32-1) GitHub pre-release, unpack it, verify its checksums, and pass `-Dv8-dir` when building Crane:

```bash
# Static example (unpack anywhere or into jsengines/v8/16.0.141.32-1)
tar -xzf v8-16.0.141.32-1-<target>-static.tar.gz -C /path/to/

# Verify archive integrity
# Linux:
(cd /path/to/v8-16.0.141.32-1-<target>-static && sha256sum -c SHA256SUMS)
# macOS:
(cd /path/to/v8-16.0.141.32-1-<target>-static && shasum -a 256 -c SHA256SUMS)

# Build Crane (omit -Dv8-dir if installed at jsengines/v8/16.0.141.32-1)
zig build crane-release -j2 -Dv8-dir=/path/to/v8-16.0.141.32-1-<target>-static
```

For prebuilt dynamic tarballs (`v8-16.0.141.32-1-<target>-dynamic.tar.gz`), verify `out/dynamic/SHA256SUMS` and pass `-Dv8-link=dynamic -Dv8-dir=/path/to/v8-16.0.141.32-1-<target>-dynamic`.

---

## Option B — Statically Compiling V8 from Source (Default)

[`scripts/build-v8.sh`](../scripts/build-v8.sh) checks out V8 `16.0.141.32` (`--nohooks`, telemetry disabled), asks that nothing in it differs from the pinned commits ([Stock V8](#stock-v8)), compiles the static monolith with V8's own pinned clang and Rust toolchains, extracts Temporal's Rust objects and system library flags from `d8`'s link recipe, smoke-tests linking with Zig's own linker, and installs atomically with `SHA256SUMS`.

### Running the Build Script

```bash
# Run every step in order: deps -> checkout -> profile -> build -> rust -> verify -> smoke -> licenses -> install
scripts/build-v8.sh all

# Optional: remove Ninja build intermediates (~10 GB) after install succeeds
scripts/build-v8.sh clean
```

Steps can also be run individually (`deps`, `checkout`, `profile`, `build`, `rust`, `verify`, `smoke`, `install`, `clean`). Useful environment overrides:

| Variable | Default | Purpose |
| :--- | :--- | :--- |
| `V8_ROOT` | `~/v8-16.0.141.32` | gclient checkout and build root |
| `CRANE_V8` | `~/projects/crane/jsengines/v8` | Install parent directory (installs into `$CRANE_V8/16.0.141.32-1/`) |
| `ZIG` | `~/crane-toolchains/zig-0.17.1/bin/zig` | Pinned Zig used for the `smoke` step |
| `JOBS` | host CPU count | Parallelism passed to `ninja -j` and to the ThinLTO link |
| `DEVELOPER_DIR` | `/Applications/Xcode.app/Contents/Developer` | macOS Xcode developer directory |

### Stock V8

What is compiled is V8's pinned commit and the commits that its `DEPS` names, with nothing changed in them. Crane has no patch of V8 and puts no file of its own in the place of one of V8's. The `checkout` and `build` steps ask this of each of those checkouts and end, with the file's name, where one differs. What V8 does not do is answered with a flag, with a build argument, in the adapter, or not at all.

### With a Profile

A static build has `--profile=published` and `--thinlto`, and so have the prebuilt archives.

`--profile=published` compiles V8 with two profiles: V8's own of its builtins, and the one of the C++ that Chrome's release of the same V8 was compiled with. `--profile=builtins` takes the first alone, `--profile=none` neither. The `profile` step fetches them by pinned names and checks their SHA-256 ([releasing.md](releasing.md#dependencies-and-their-tags) lists them); they steer the compiler, and nothing of them is in the archives. `--thinlto` compiles V8's C++ to LLVM code and optimizes it across its files in one link by V8's own lld; `--no-thinlto` does not. The script's header says how each works ("THE PROFILES", "LINK-TIME OPTIMIZATION"). `args.gn` and `PROVENANCE` beside the archives name what they were built with.

A profile's counts fit only a function with the same branches, so V8 is compiled as Chrome's release was (`is_official_build`). In that shape a failed `CHECK` is a trap and no message; no check is left out. `checks.tsv` beside the archives says what stands at each of those places ([building.md, "A crash of a release"](building.md#a-crash-of-a-release)).

**What a program can ask of the archives.** The link that optimizes V8 drops what nobody can ask for, so it is told what can be: every name that V8's and cppgc's public headers declare; every external name of the libraries in the archive beside V8 (ICU, simdutf, Abseil, Highway and the others); and the private names of V8's that `v8_wrapper.cpp` uses, which the script reads from the adapter of its own checkout. So a new use of a public name, or of such a library, links as it is. A new private name of V8's does not (`undefined symbol: _ZN2v88internal...`): build the archives again from the checkout that uses it, under the next `V8_BUILD`. No list is kept by hand.

What it gives, in instructions over V8 without any of it: the performance suite's rows whose launches agree, and rows that are JavaScript alone.

| | macOS arm64, suite | JavaScript alone |
| :--- | :--- | :--- |
| the builtins' profile alone | 0.999 | |
| link-time optimization alone | 0.995 | |
| both profiles, on code of the shape of Chrome's | 0.987 | 0.969 |
| ... and V8's symbols hidden, as Chrome's are | 0.986 | 0.965 |
| ... and link-time optimization: what ships | **0.978** | **0.949** |

On x86-64 Linux what ships stands at 0.976 and 0.959, no row of 240 above 1.003. Code that a page runs for the first time gains most, 0.83 on both. What Crane holds in memory is the same.


### Building Crane Against Static V8

```bash
zig build crane-release -j2 -Dv8-link=static -Dv8-dir=jsengines/v8/16.0.141.32-1
```

### Static GN Arguments

```gn
is_component_build = false
v8_monolithic = true
v8_use_external_startup_data = false
is_debug = false
symbol_level = 1       # only for checks.tsv: the line tables are taken out of the archives again
v8_enable_sandbox = true
v8_enable_pointer_compression = true
v8_enable_gdbjit = false
v8_enable_disassembler = false
v8_enable_object_print = false
v8_enable_verify_heap = false
v8_enable_trace_maps = false
v8_enable_test_features = false
v8_enable_v8_checks = false
v8_enable_i18n_support = true
icu_use_data_file = false
clang_use_chrome_plugins = false
treat_warnings_as_errors = false
use_custom_libcxx = true
use_siso = false
v8_enable_partition_alloc = false
v8_enable_temporal_support = true
v8_enable_promise_hooks = true
v8_use_openssl = false
cppgc_enable_object_names = false
cppgc_enable_object_section_gcinfo = false
target_cpu = "arm64"   # macOS Apple Silicon; "x64" on Linux x86_64

# With a profile (as shipped): the shape of Chrome's release, and what it brings that these archives go without
v8_enable_builtins_optimization = true
is_official_build = true
chrome_pgo_phase = 2
pgo_data_path = "//chrome/build/pgo_profiles/v8-<the target's file>"
is_cfi = false
use_thin_lto = true
exclude_unwind_tables = false

# Linux only (x64 and the arm64 cross build alike):
use_sysroot = true
use_glib = false
```

### Linux: Chromium's sysroot and the glibc floor

Every Linux build compiles against Chromium's Debian Bullseye sysroot (`build/linux/sysroot_scripts/install-sysroot.py`, glibc 2.31), the one Chrome's own Linux builds use, for `x64` as for the `arm64` cross build. Built against the build machine's own glibc instead (`use_sysroot = false`, the setting until 2026-11-27), the archives referenced that machine's newest symbol versions - Ubuntu 24.04's headers give `__isoc23_strtol` and its kin, GLIBC_2.38 - so no Crane linked with them could start on an older glibc (Ubuntu 22.04, Debian 12, RHEL 9). Against the sysroot they need at most GLIBC_2.31, and the script's `smoke` step links them with `-target <arch>-linux-gnu.2.31` to prove it: an archive that needs a newer symbol fails there.

Crane's Linux releases link for the same floor: `zig build crane-release -Dtarget=x86_64-linux-gnu.2.31 -Dcpu=baseline` (and `aarch64-linux-gnu.2.31`), and `zig build check-release-linkage` with that `-Dtarget` fails when the binary needs a GLIBC_x.y above 2.31 or loads any library but glibc's own (tools/release/linkage.zig).

---

## Option C — Dynamically Compiling V8 from Source

Component builds link V8 as shared libraries instead of a monolithic static archive, reducing link times during local Crane development.

### Running the Build Script

```bash
scripts/build-v8.sh --dynamic all
```

### Dynamic GN Arguments

Identical to the static GN arguments above, except:

```gn
is_component_build = true
v8_monolithic = false
```

All ABI-critical flags (`use_custom_libcxx = true`, `v8_enable_sandbox = true`, `v8_enable_pointer_compression = true`, `v8_enable_i18n_support = true`, `icu_use_data_file = false`, `v8_enable_temporal_support = true`) stay the same.

### Building and Running Crane Against Dynamic V8

`scripts/build-v8.sh --dynamic` installs into `jsengines/v8/16.0.141.32-1/out/dynamic/` without touching `out/static/`:

```bash
zig build crane -j2 -Dv8-link=dynamic -Dv8-dir=jsengines/v8/16.0.141.32-1
```

Because V8's shared libraries are loaded at runtime:

- **macOS:** Set `DYLD_LIBRARY_PATH` to the installed dynamic output directory (or embed an rpath):
  ```bash
  DYLD_LIBRARY_PATH=jsengines/v8/16.0.141.32-1/out/dynamic ./zig-out/bin/crane
  ```
- **Linux:** Set `LD_LIBRARY_PATH` to the installed dynamic output directory (or embed an rpath):
  ```bash
  LD_LIBRARY_PATH=jsengines/v8/16.0.141.32-1/out/dynamic ./zig-out/bin/crane
  ```

---

## Why Each Build Choice Matters

### 1. Chromium's Hardened `libc++` (`use_custom_libcxx = true`)

V8's sandbox requires `libc++` hardening (`BUILD.gn`: `assert(!v8_enable_sandbox || use_safe_libcxx)`), and Chromium's `use_safe_libcxx` requires `use_custom_libcxx = true`. That compiles V8 against Chromium's `third_party/libc++` (inline namespace `std::__Cr`, ABI v2).

Because `v8_wrapper.cpp` passes `std::unique_ptr` and `std::shared_ptr` across V8's C++ API, Crane compiles `v8_wrapper.cpp` with `-nostdinc++` against the installed `libcxx/` headers and consumer flags (`libcxx/flags.txt`, extracted directly from Ninja's compile commands) and links `libc++_chromium.a` instead of Zig's `libc++`. The `verify` step fails if any `std::__1`, `std::__cxx11`, or `__gnu_cxx` symbol appears in any archive.

Below it is Chromium's own `libc++abi`, in the same archive on Linux. On a Mac V8 takes the system's since 16.0, so that types, casts and exceptions are one with the system's frameworks. A program linked that way loads `/usr/lib/libc++.1.dylib`, and a release of Crane loads no C++ library of the system's ([`tools/release/linkage.zig`](../tools/release/linkage.zig); `zig build crane-smoke` asks the same). So Crane's own build compiles `libc++abi` for a Mac, from the sources that Zig brings, and links it where the archive names the system's ([`build/cxx_abi.zig`](../src/runtime/engines/v8/build/cxx_abi.zig); `tests/v8/cxx_runtime_test.zig` throws and casts across the two). Crane has no use for a runtime shared with the frameworks: V8 is compiled without exceptions, and Crane calls the frameworks through C.

### 2. Linked-in ICU (`v8_enable_i18n_support = true`, `icu_use_data_file = false`)

V8's `Intl`, Unicode property escapes (`\p{...}`), `String.prototype.normalize`, and locale-sensitive collation require ICU. Setting `icu_use_data_file = false` assembles Chromium's `icudtl.dat` (~10.8 MB) directly into the archive (`icudt<N>_dat`), so `crane` stays a single self-contained binary without a sidecar `icudtl.dat` file. Public ICU headers (`icu/include/unicode/*.h`) and consumer defines (`icu/flags.txt`) are installed beside V8 so the adapter can configure ICU's default locale through `uloc_setDefault`.

### 3. Temporal's Rust Objects (`v8_enable_temporal_support = true`)

V8 implements Temporal via Rust (`temporal_capi`, `temporal_rs`, and ICU4X crates), compiled with V8's own `third_party/rust-toolchain` (no Rust toolchain is required to build Crane itself). GN's `v8_monolith` does not bundle `.rlib` objects, so `step_rust` links `d8` with `-d keeprsp`, reads Chromium's exact link recipe, repacks all Rust `.rlib` and shim objects into `librust_v8.a`, and records the required system libraries and frameworks in `system-libs.txt`.

### 4. External ABI Defines (`v8-gn.h`)

The script asks GN which of the defines that V8's public headers depend on hold in this build, and V8's own `tools/gen-v8-gn.py` writes them into `include/v8-gn.h`. (V8's build would do both with `v8_generate_external_defines_header = true`, but GN refuses that target since 16.0.) Crane compiles `v8_wrapper.cpp` with `-DV8_GN_HEADER` so V8 and `cppgc` public headers always agree with the linked build's ABI instead of duplicating fragile `#define` flags by hand.

### 5. Linux ELF `SHT_CREL` Relocation Stripping

On Linux, Chromium's compiler config adds `-Wa,--crel,--allow-experimental-crel` when targeting `lld`. Zig 0.17's self-hosted ELF linker (used for Debug `x86_64` executables such as the snapshot generator and test binaries) does not apply `SHT_CREL` relocations. On Linux, `scripts/build-v8.sh` sets:

```bash
export CCC_OVERRIDE_OPTIONS='#x-Wa,--crel,--allow-experimental-crel'
```

so clang emits standard `RELA` relocations that both `lld` and Zig's self-hosted ELF linker apply identically. Both `step_verify` (checking `llvm-readelf -S` for `.crel.*` sections) and `step_smoke` (linking and running a Zig executable with `-fno-lld`) enforce this.

### 6. Thin Archives Repacked as Regular ("Fat") Archives

GN creates thin archives for `libv8_libplatform.a` and `libv8_libbase.a` whose members are relative paths into the build directory. `step_build` repacks them into regular archives (`libv8_libplatform_fat.a`, `libv8_libbase_fat.a`) so the install directory is fully relocatable and readable by Zig's linker.

---

## When V8's Version Changes

**The profiles go with the version.** They are the ones of the Chrome release that ships it: at that Chrome's tag, `chrome/build/{linux,mac-arm,mac}.pgo.txt` name the C++ files, and `chromium-v8-builtins-pgo/by-version/<V8 version>/x64.profile` is V8's own. Put the names and their SHA-256 into the script and into [releasing.md](releasing.md#dependencies-and-their-tags), and set `V8_BUILD`, the archives' own number, to 1.

**A profile says how Blink calls V8, not how Crane does.** So count the suite with the new archives over ones built with `--profile=none --no-thinlto` ([performance.md, "Counting a change of your own"](performance.md)). For a row above 1.03 in instructions, look first at *whose* instructions they are (`perf record -e instructions:u` on both programs): the archives also change how the linker optimizes Crane's own code, and that is not the profile's doing. Only a function of V8's that Crane calls in another way than Blink is a reason to leave a record out of the profile, and then the count goes beside it. At 15.7.112.43 there was none: `dom.spread-list` stood at 1.04 with more than half of the difference in Crane's own code, and without the counts of `v8::Array::New` and of the 495 public functions that Chrome never ran the suite was the same (0.9788 against 0.9783).

**Cycles of single rows move with any link.** 170 rows ran the same instructions with the old archives and with the new ones; their cycles stood apart by a standard deviation of 3.8 %, up to 20 %, with a mean of 1.004. Two links of one and the same code did the same (3.7 %, 1.004). Judge cycles by the mean over the rows, and a row by its instructions.

**What was read of one version says so.** Every place of the adapter that depends on how V8 works inside, and not on its headers, names the version it was read from in a `static_assert` (`CRANE_READ_OF_V8` in `v8_wrapper.cpp`) or a constant (`read_from` in `young_objects.zig`), so a new V8 does not compile until each has been read again. Read V8's difference between the two tags at the functions that the place names (`git diff <old> <new> -- src/...` in the checkout), and only then write the new number.

**V8's own profile of its builtins is of V8's own configuration.** `mksnapshot` stops at the first builtin whose operations are not those of the profile: "Rejected profile data ... due to function change". So a GN argument that changes the code or the layout that builtins read is an argument to do without. With `--warn-about-builtin-profile-data` in place of `--abort-on-bad-builtin-profile-data` it names them all.

Five places depend on more than V8's API. Look at them before anything else is built on the new version:

1. **The layout the binding reads.** `src/runtime/engines/v8/v8_layout.h` lists every offset, index and tag the binding reads of a call's frame, a handle's slot and the isolate. `v8_wrapper.cpp` holds each to V8's headers with a `static_assert`, so a moved one does not compile. A `static_assert` holds a number, not its meaning: read again the header functions `v8_layout_reads.zig` names beside each read.
2. **What those reads answer.** Run `tests/v8/bind621_layout_test.zig` first (`zig build test -Dspec=v8 -Dtest-file=bind621_layout_test.zig -j2`). It compares every read with the header function it repeats, for each kind of value and receiver. Every Debug build makes the same comparison at each read.
3. **The order of a collection's keys.** Run `tests/v8/bind621_collection_keys_test.zig` next, alone (`-Dtest-file=bind621_collection_keys_test.zig`). WebIDL puts an `HTMLCollection`'s names before script's own properties, and V8 asks its interceptors for names after them, so the indexed enumerator answers the indices and then the names. That leans on what `src/objects/keys.cc` does with an indexed enumerator's answer (`KeyAccumulator::CollectInterceptorKeys` and `FilterForEnumerableProperties`): a V8 that expects only numbers there ends the process with a failed check. The test reaches it through every reader of keys, each by name. If one fails, read those two functions in the new version before changing the enumerator.
4. **What an object's map says.** `MapFacts`, `placeOf` and `OwnProperty` in `v8_wrapper.cpp` read how many properties the objects of a map have, of what kind each is and where it lies: `src/objects/map.h` (`Bits3`), `descriptor-array.h`, `property-details.h` and `dictionary.h`. `readsMapFacts` tries them once an isolate on objects whose properties are known. In a Debug build a wrong one ends the process with "a map's facts, or a property, are not where MapFacts and placeOf read them", so every test that gives a dictionary an object fails together. A release says nothing: it reads each options object member by member, which is right and slower. V8 16.0 had moved both the first descriptor and the bits that say where a property lies.

5. **What a dead object's handle has until its callback.** A weak handle's record is the parameter of V8's node and in no table. V8's header says that `ClearWeak<T>()` hands it back while the handle is weak. The adapter also asks for it after a collection has found the object dead and before the callback has run, and that is V8's code, not its promise: `Node::CollectPhantomCallbackData` and `Node::ClearWeakness` in `src/handles/global-handles.cc`. Read both, then run `tests/v8/rows1_weak_arms_test.zig`; every Debug build compares V8's answer with a table of its own at each release. If V8 does another thing, revert the commit "perf(v8): a weak handle's record is where V8 has it", which brings the table back.

**Then ECMA-262's own tests**, 52,000 in some 100,000 runs, in half a minute:

```bash
zig build test262 -Dtest262 -j2
```

It runs each in a realm of its own of a page of the release crane, in sloppy and in strict code, and holds what comes to [`tools/test262/known.txt`](../tools/test262/known.txt), the runs that are known not to pass. What V8 itself gets right is V8's to test. What a page changes is Crane's: its realms, modules, `import()`, `document.all`, the queue of promise jobs, and the flags that V8 starts with. So it runs at each change of V8, of those flags (`RUNTIME_V8_FLAGS`), and of one of those hooks, and the tests are those of the revision that the linked V8 pins (`test/test262/data` in its DEPS; `build.zig.zon`). Most tests run their code once, so V8's compilers see little of it: `-Dv8-extra-flags=--jit-fuzzing` has them compile at once. `-- --out=<dir>` keeps every outcome, to compare two programs.

## Installed Directory Layout (Static)

```text
jsengines/v8/16.0.141.32-1/
├── include/                      # V8 & cppgc headers + the generated v8-gn.h and inspector/*.h
├── out/static/obj/
│   ├── libv8_monolith.a          # V8 + embedded ICU code & data
│   ├── libv8_libplatform_fat.a   # Regular archive of v8_libplatform
│   ├── libv8_libbase_fat.a       # Regular archive of v8_libbase
│   ├── libc++_chromium.a         # Chromium hardened libc++ (and, on Linux, libc++abi)
│   └── librust_v8.a              # Temporal Rust + std objects; on an arm64 Mac clang's routines for Arm's streaming mode too
├── libcxx/
│   ├── config/                   # __config_site, __assertion_handler
│   ├── include/                  # Chromium libc++ headers
│   ├── abi-include/              # Chromium libc++abi headers
│   └── flags.txt                 # Consumer -D defines and -nostdinc++
├── icu/
│   ├── include/unicode/          # Public ICU headers (uloc.h, urename.h, ...)
│   └── flags.txt                 # Consumer ICU -D defines
├── system-libs.txt               # -framework / -l flags read from d8's link
├── checks.tsv                    # Where each check of V8's ends the process (static, with a profile)
├── LICENSES.txt                  # What the archives bundle, with every license text
├── args.gn                       # Exact GN arguments used
├── PROVENANCE                    # Commit, clang/rustc/ICU/SDK versions
└── SHA256SUMS                    # Checksums for every installed file
```

---

## Troubleshooting

- **`build.zig` refuses Zig version:** Install Zig `0.17.1`. Zig `0.16.x` and `0.17.0` are explicitly rejected.
- **`no Xcode at DEVELOPER_DIR` on macOS:** Install full Xcode and run `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` (or export `DEVELOPER_DIR`).
- **`python3 has no lzma module`:** Install a Python 3 built with `liblzma` / `xz` support so `gclient` can unpack Chromium's `.tar.xz` toolchains.
- **V8 archive missing at configure time:** Verify the path passed to `-Dv8-dir` contains `libcxx/flags.txt`, `icu/flags.txt`, `system-libs.txt`, and `include/v8-gn.h`, and check `SHA256SUMS`.
- **Dynamic build fails to launch (`dyld: Library not loaded` / `cannot open shared object file`):** Ensure `DYLD_LIBRARY_PATH` (macOS) or `LD_LIBRARY_PATH` (Linux) includes the dynamic V8 output directory.
