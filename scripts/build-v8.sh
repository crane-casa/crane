#!/bin/bash
# Build V8 16.0.141.32 - the V8 of Chrome 160, the newest patch of its branch on the day of the build
# (GitHub #1354; $V8_TAG and what stands under it name the version, and nothing else does) - as Crane's
# static monolith for THIS host (macOS arm64 or Linux x86-64), the way Chrome builds it: against
# Chromium's own libc++ (see "THE C++ LIBRARY"), with ICU (see "ICU"), with the profiles that Chromium
# publishes (see "THE PROFILES") and link-time optimization. It installs BESIDE every other
# archive and touches nothing of theirs: $CRANE_V8/$V8_TAG-$V8_BUILD/ holds include/ (+ the build's own
# v8-gn.h), out/static/obj/ (the three V8 archives, libc++_chromium.a and librust_v8.a), libcxx/ (that
# libc++'s headers and the compile flags a consumer needs, read from the build), icu/ (ICU's public
# headers and the defines a consumer compiles them with, read from the build), checks.tsv (see "THE
# CHECKS"), args.gn, PROVENANCE, SHA256SUMS, LICENSES.txt (see "LICENSES"), ninja-tail.txt, rust.txt and
# smoke.txt. Five small changes of the sources are Crane's ("THE PATCHES").
#
#   scripts/build-v8.sh [--static|--dynamic] [--profile=none|builtins|published] [--thinlto|--no-thinlto] <step>...
#                (in this order the first time; `all` runs them all)
#     --static   (default; or V8_LINK=static) static monolith under $CRANE_V8/$V8_TAG-$V8_BUILD/out/static/obj/
#     --dynamic  (or V8_LINK=dynamic) component shared libraries under $CRANE_V8/$V8_TAG-$V8_BUILD/out/dynamic/
#     --profile, --thinlto  a static build has --profile=published and --thinlto, as what ships has; a dynamic
#                one neither. --profile=none --no-thinlto is V8 without either, to compare with.
#     deps       the commands needed, the pinned Zig, free disk (needs ~25 GB: checkout ~10, out ~10)
#     checkout   V8 at the pinned commit in a gclient root of its own ($V8_ROOT, default
#                ~/v8-$V8_TAG), at that tag's DEPS: V8's clang (llvmorg-24-init-22088), gn, ninja,
#                its Rust toolchain (Temporal), cpython3, Chromium's libc++ - with --nohooks (no hook
#                is needed: no sysroot, no Xcode download, LASTCHANGE written here)
#     profile    what --profile names, fetched by name and checked by SHA-256 ("THE PROFILES"); with
#                --profile=none, nothing
#     build      gn gen + ninja v8_monolith v8_libplatform v8_libbase, Chromium's libc++ and libc++abi,
#                and the generated v8-gn.h; then regular ("fat") archives of GN's thin ones
#     verify     one C++ library only (Chromium's std::__Cr; never std::__1 or libstdc++); whether the
#                monolith carries Temporal's Rust code and Rust's std (rust.txt)
#     rust       link d8 (V8's shell) as Chrome would, read its recipe: Temporal's rlibs and Rust's std,
#                repacked as librust_v8.a, and the system libraries (system-libs.txt); d8 runs a smoke
#     smoke      Zig compiles and links a 70-line program against the archives as Crane would (the
#                archive's v8-gn.h, Chromium's libc++ headers and objects, no Zig libc++): `1+1`, a
#                Temporal call, a cppgc allocation that survives a full collection - twice: linked by
#                `zig cc` (LLD on Linux), and as a Debug Zig executable linked by Zig's own linker
#                (-fno-lld: the self-hosted ELF linker Crane's Debug x86_64 builds use), which must run
#                past main (ELF RELOCATIONS). Then one of V8's checks fails in the program, and the reader
#                of Crane's crash log must find it in checks.tsv
#     failed-check  that last test alone, for a program and a list made elsewhere: V8_SMOKE, V8_CHECKS
#     licenses   LICENSES.txt: what the archives bundle - each component's version, license and full license
#                text - from GN's graph of the archives' targets (see "LICENSES"); no compile
#     install    copy everything to $CRANE_V8/$V8_TAG-$V8_BUILD.new/, write and check SHA256SUMS, then swap it in;
#                a replaced install's SHA256SUMS is kept beside it, as ...SHA256SUMS.replaced-<UTC>
#                (a pinned artifact is never rewritten in place). In --dynamic mode, installs atomically
#                into $CRANE_V8/$V8_TAG-$V8_BUILD/out/dynamic/ without touching out/static/.
#     tarball    pack a clean relocatable tarball ($TARBALL_OUT/crane-v8-$V8_TAG-$V8_BUILD-$V8_LINK-$HOST_OS-$TARGET_CPU.tar.gz
#                and .sha256) matching -Dv8-dir=<unpacked> -Dv8-link=$V8_LINK
#     clean      delete the build directory (intermediates) after install; the checkout stays
#
# THE C++ LIBRARY. V8 refuses to build its sandbox without libc++ hardening: BUILD.gn
# `assert(!v8_enable_sandbox || use_safe_libcxx, "The sandbox requires libc++ hardening")` (5958585ab32,
# 2026-02-20), and build/config/c++/c++.gni:119 sets `use_safe_libcxx = use_custom_libcxx &&
# enable_safe_libcxx` - not an argument. So with the sandbox (Chrome's configuration, and Crane's at
# 13.1) V8 is compiled against Chromium's own libc++ (third_party/libc++, namespace std::__Cr, ABI v2,
# hardened), as Chrome is. 13.1.203's archives were compiled against the SDK's libc++ (macOS) or Zig's
# (Linux), std::__1, because Crane's v8_wrapper.cpp, compiled by Zig, passes std types across V8's API
# (std::unique_ptr<v8::BackingStore>, std::shared_ptr, NewDefaultPlatform's std::unique_ptr, the
# platform's std::unique_ptr<Task>). Since 15.7 the wrapper must therefore be compiled against the SAME
# Chromium libc++ (its headers and the defines GN gives every consumer: libcxx/flags.txt, read from a
# real compile command, never written by hand) and the binary must hold that one C++ runtime: Crane's
# V8-linking artifacts link libc++_chromium.a (libc++ + libc++abi from this build) instead of Zig's
# libc++. This is how Chrome links V8, and how rusty_v8 (Deno) does - V8, its glue and Chromium's
# libc++ in one library. The other way, v8_enable_sandbox = false, departs from Chrome.
#
# THE C++ RUNTIME ON A MAC. Below its libc++ Chromium has a libc++abi of its own too, but not on a Mac any more:
# since 16.0 it is the system's there, so that types, casts and exceptions are one with the system's frameworks. A
# program linked that way loads /usr/lib/libc++.1.dylib, and says nothing of it: the archives of 16.0.141.32-1 were
# made so, every test passed on them, and the release tool refused the programs (tools/release/linkage.zig: a release
# loads what every machine has and brings all else along; the user, 2026-11-26). So 0004 has it compiled on a Mac as
# on Linux, and libc++_chromium.a holds both on every system. `verify` counts its __cxa_throw.
#
# THE PATCHES. V8 and Chromium's build files are the pinned commits' but for scripts/v8-patches/*.patch, applied in
# the order of their names by `checkout`. Each says what it is for, which commit of V8 it is or which function it
# changes, how it is tested, and when it goes. Two are repairs of V8's own that its 16.0 branch did not have on the day
# of the build, two are repairs that V8 does not have, and one is the C++ runtime on a Mac. A patch is for a fault that
# ends the browser or lets a page keep it from ending, and that no setting of V8's takes away; the archive names each
# with its SHA-256 (PROVENANCE) and brings the files along (patches/).
#
# ELF RELOCATIONS (Linux; lane v8up b3d, 2026-11-11). Chromium compiles every object with
# `-Wa,--crel,--allow-experimental-crel` when it targets Linux with lld (build/config/compiler/BUILD.gn:673-679
# at this tag; crbug.com/357878242): relocations in SHT_CREL sections (.crel.text, .crel.data, ...), which lld
# reads since LLVM 19 and Chrome's own link consumes. Zig 0.17's self-hosted ELF linker - the one it uses for a
# Debug x86_64 executable (the snapshot generator, every test binary) - does not read SHT_CREL: it copied the
# .crel.* sections into the output as unknown sections and applied none of their relocations, so the snapshot
# generator called address 0 from __libc_start_main (a null .init_array entry) before main. No GN argument turns
# CREL off but use_lld = false, and `ld.lld -r` keeps an input's CREL. So on Linux this script runs every
# compile with CCC_OVERRIDE_OPTIONS deleting that one argument (clang's driver edits its own command line by
# this variable: clang/tools/driver/driver.cpp, "x" = remove the argument; "#" = silently): the objects carry
# RELA relocations, which every ELF linker reads - the same code, sections and symbols. V8's sources and GN
# files are not changed for it. Step `verify` fails on any .crel section left.
#
# ICU (lane icu1, 2026-11-22; the user's ruling that morning: "Rebuild with ICU"). V8's Intl, RegExp's Unicode
# property escapes (\p{...}), String.prototype.normalize and the locale-sensitive case mapping and comparison
# exist only with v8_enable_i18n_support (V8 BUILD.gn: V8_INTL_SUPPORT); Chrome, Firefox and Safari all ship
# ICU, and the 13.1.203 and first 15.7 archives had it off. Two arguments:
#  - v8_enable_i18n_support = true: Chrome's setting; V8 then builds and links Chromium's ICU
#    (//third_party/icu, ICU 78 at this tag's DEPS), whose objects the complete static monolith carries.
#  - icu_use_data_file = false (third_party/icu/config.gni): ICU's data, third_party/icu/common/icudtl.dat
#    (Chrome desktop's full data set, 10.8 MB), is assembled into the archive (third_party/icu/BUILD.gn,
#    source_set("icudata") from make_data_assembly.py) instead of read from an icudtl.dat file beside the
#    binary, which is Chrome's way (icu_use_data_file = true). Crane stays ONE self-contained binary; V8's
#    InitializeICU then has nothing to load (src/init/icu_util.cc, ICU_UTIL_DATA_STATIC: "Use bundled ICU
#    data"). Node.js embeds its ICU data the same way.
# The install keeps ICU's public headers (icu/include/unicode) and the defines GN compiles ICU's consumers
# with (icu/flags.txt, read from the compile command of V8's own src/objects/intl-objects.cc): the adapter
# sets ICU's default locale through ICU's C API, as d8 does with --icu-locale (src/d8/d8.cc) and Chrome
# with the browser's locale (base/i18n/rtl.cc SetICUDefaultLocale).
#
# THE PROFILES (GitHub #51). A profile says how often each branch and each call of a program ran while
# somebody measured it; the compiler lays out the code and inlines by it. It is an input of the build, as a
# compiler flag is, and no byte of it is in the archives or in this repository. --profile takes:
#  - none: neither. What the archives of v8-prebuilt-15.7.112.43, the first ones, were built with.
#  - builtins: V8's profile of its own builtins, which V8's release process records for every version and
#    publishes (tools/builtins-pgo/download_profiles.py; storage.googleapis.com/chromium-v8-builtins-pgo).
#    mksnapshot reads it. One file, x64.profile, serves both processors: "x64 profile can be applied to
#    arm64" (BUILD.gn). mksnapshot refuses it for a builtin whose graph is not the one that was profiled, so
#    a configuration it does not fit fails the build here, as in Chrome.
#  - published: that one, and the profile of the C++ that Chrome's own release was compiled with
#    (chrome_pgo_phase = 2). Chrome 160.0.8195.85 ships this very V8 commit, and chrome/build/<target>.pgo.txt
#    at its tag names one file for each target: `linux` for both processors (Chromium's
#    build/config/compiler/pgo/BUILD.gn goes by the system there), `mac-arm` and `mac`. The files lie in the
#    bucket that Chromium's checkout reads (tools/update_pgo_profiles.py). A function of V8 has the name it
#    has in Chrome's tree, and a file-local one carries its file's path: ../../v8/src/... there, ../../src/...
#    in a checkout of V8 alone. The step writes the names as this checkout has them, or no file-local
#    function would find its counts. A function takes its counts only when its branches are those of the
#    function that was profiled, and what a failed check does is part of them: V8 is compiled as that
#    release was, with is_official_build. Of 4,460 functions in sixteen files of V8 364 stood without
#    counts before that, LookupIterator's and Factory's among them, and 90 after it, half of them in code
#    that Chrome never ran. What the switch brings besides is in "THE CHECKS".
#    The profile is used whole. Crane calls V8 otherwise than Blink does - Chrome never ran 150 of the 549
#    functions of V8's API that Crane's adapter calls - and to leave those without counts was tried: the
#    suite ran the same instructions (0.9788 of a V8 without a profile, 0.9783 with every count).
# Static builds only: a component build is for work on Crane, not for its speed.
#
# THE CHECKS. With is_official_build V8 says nothing where one of its checks fails (V8_LOGGING_LEVEL 0; Chromium's
# libc++ too): the process ends in a trap, a place of its own for each check, and no check is gone. The place is what
# a crash report has, so the build writes down what stands at each: it compiles with line tables (symbol_level = 1),
# reads the traps out of the machine code, asks the line tables where they are from - file, line, the text there, what
# it was inlined into - and then takes the line tables out of the archives, which are as large as without them.
# checks.tsv is that list, about 60,000 places; it lies beside the archives and in the symbols package of a release, and
# `zig build crash-symbols` reads it (tools/crash_lines.zig; docs/building.md, "A crash of a release").
#
# UNWIND TABLES. Crane's own traces walk through V8's frames - a panic's, a crash's, a leak's in a test - so each
# function has its entry in the table. That switch of Chrome's leaves the tables out: not here (exclude_unwind_tables).
# And clang makes none for arm64 Macs where C++ has no exceptions, in no build of V8's: Chrome's crash reporter walks
# by the frame pointers there. Zig's Mach-O linker gives a function without an entry that of the function before it, so
# that a trace which met V8's C++ said one frame ten thousand times, or was right by luck. Hence -funwind-tables there;
# step verify counts the entries. They are data that nothing but a trace reads.
#
# HIDDEN SYMBOLS. A monolith's own objects are compiled with every symbol visible to other libraries (gni/v8.gni), so
# that each read of one of V8's variables goes through a table. Chrome's V8 is compiled with them hidden, and so is
# this one, with --profile=published: Crane is one program, and its link sees hidden symbols as well as others.
#
# LINK-TIME OPTIMIZATION (GitHub #51; --thinlto). V8's C++ is compiled to LLVM's code, as Chrome's is, and
# one link of it all inlines across its files. That link is made here, by V8's own lld, because Crane's cannot:
# Zig's LLVM is older than V8's clang and does not read its code, and Zig's Mach-O linker reads none. It is a
# link of an executable that lacks its other half - nothing of it is kept but the machine code that it makes on
# the way (--lto-obj-path, -object_path_lto), one object for each file - and because the rest of the program is
# not there to ask for V8's functions, the link is told which can be asked for (-u): all that V8's public headers
# declare, all of ICU's, and what Crane's adapter needs besides (`asked_symbols`), 18,000 of 106,000. The rest is
# V8's own, which the optimizer may inline into its only caller or drop, as it does in Chrome. Chrome's own
# options for that link, but one: a call through a class of V8 is never bound to the one subclass that the link
# sees (no -fwhole-program-vtables), because Crane has subclasses of v8::Platform, v8::Task and others.
# scripts/build-v8-official.sh found the way for V8 13.1 on macOS (lane v8opt1).
#
# GN ARGUMENTS (each a choice; the plan's section 3): out/static's 13.1.203 arguments (the same list as
# scripts/build-v8-official.sh control_args) EXCEPT use_custom_libcxx (above) and v8_enable_i18n_support
# (ICU, above), plus:
#  - use_siso = false: V8's .gn makes Siso the default since 15.7; this script runs ninja, as before.
#  - v8_enable_partition_alloc = false: a standalone V8 has it on by default since 15.7 (BUILD.gn), but
#    Chrome's own V8 never uses it (BUILD.gn asserts !build_with_chromium || !v8_enable_partition_alloc),
#    nor does Node. V8 keeps allocating through malloc and the platform, as at 13.1.
#  - v8_enable_temporal_support = true: Temporal ships (feature-flags.h, the shipped list) and is
#    in Chrome since 157; ruling R2 (the user, 2026-11-10): ship it, with V8's own Rust toolchain (DEPS
#    third_party/rust-toolchain) in this build only - no Rust in Crane's tools. With ICU its time
#    zones come from ICU's data (without ICU V8 bakes a zoneinfo64 table in: BUILD.gn).
#  - icu_use_data_file = false: ICU's data inside the archive (ICU, above).
#  - v8_generate_external_defines_header stays false: with it V8's build writes gen/include/v8-gn.h, every define that
#    V8's public headers depend on, but the GN that 16.0 comes with refuses the target that does (//:v8_config_headers
#    "has a public header generated by a private dependency"; so on V8's main branch too, December 25, 2026).
#    So this script has V8's own tool write the header (tools/gen-v8-gn.py) of what GN says V8 is compiled with
#    (`defines_header`). It is installed with include/; Crane compiles with -DV8_GN_HEADER instead of a hand-kept
#    list (lesson architecture-a-headers-abi-defines-come-from-the-archive-not-the-gn-branch-you-read).
#  - cppgc_enable_object_names = false: V8 turns it on for macOS and Linux (13.1: Chrome for Testing
#    only). It makes cppgc::Persistent keep a source location (KeepLocationPolicy,
#    cppgc/internal/pointer-policies.h:245): bigger handles, for heap-snapshot names only, nothing a
#    page can see. 13.1's behaviour kept.
#  - cppgc_enable_object_section_gcinfo = false: V8 turns it on for macOS and Linux. GCInfo records
#    then live in a linker section found through section$start$__DATA$gc_info_section /
#    __start_gc_info_section, which the FINAL link (Zig's, for Crane) must define for V8's objects and
#    v8_wrapper.cpp's together - unproven for Zig's Mach-O and ELF linkers. Off: GCInfo indices are
#    registered at run time, as at 13.1.
#  - v8_embedder_data_array_size, the slots of a context that an embedder has, is NOT set: 5, V8's own number and
#    Chrome's. Since 16.0 they stand in the context itself, where they were an array that grew with the highest one
#    set, so another number moves whatever follows them in every context. V8's profile of its builtins is of a
#    builtin's operations with their offsets, and does not fit those that read there any more: with 13 slots
#    mksnapshot refused 23 (LoadGlobalIC, KeyedLoadIC_Megamorphic, RunMicrotasks and SetProperty among them), and
#    the build stops at the first. Crane needs three, one of them for all that a realm keeps
#    (v8_wrapper.cpp, CraneContextSlot, which checks the number).
#  - v8_enable_promise_hooks = true: V8's own setting in 16.0, which is to be false from 16.4 on. The adapter has
#    V8 say which realm a promise's job is of, where two pages with one queue have two time zones.
#  - v8_use_openssl = false: V8 has a SHA-256 of its own (src/utils/sha-256.cc), and since 16.0 takes BoringSSL's in its
#    place where a checkout has BoringSSL. It is for the names of cached code, which Crane keeps none of, and no reason
#    for a second library of cryptography in the program.
#  - Linux: use_sysroot = true - Chromium's Debian Bullseye sysroot (build/linux/sysroot_scripts,
#    glibc 2.31), the one Chrome's own Linux builds compile against - for x64 as for the arm64 cross
#    build (lane rel2, 2026-11-27). Built against the HOST's glibc (use_sysroot = false, as at 13.1),
#    the objects referenced the host's newest symbol versions (Ubuntu 24.04's headers: __isoc23_strtol
#    and its kin, GLIBC_2.38), so no Crane linked with them could start on a glibc older than the
#    build machine's; against the sysroot they need at most GLIBC_$LINUX_GLIBC_FLOOR, which is the
#    glibc Crane's Linux releases link for (-Dtarget=<arch>-linux-gnu.$LINUX_GLIBC_FLOOR) and the
#    smoke links the archives at. use_glib = false (V8 uses no glib).
#
# Environment: V8_ROOT (gclient root), CRANE_V8 (install root, default ~/projects/crane/jsengines/v8),
# V8_LINK (static [default] or dynamic), TARBALL_OUT (output directory for step `tarball`, default $CRANE_V8),
# ZIG (the pinned Zig), JOBS (ninja -j; default the CPU count), STOP (a file whose existence stops the
# script between steps; default $V8_ROOT/STOP; a TERM to the pid in $V8_ROOT/build.pid stops ninja
# too), OUT (the build directory under $V8, default out/${V8_LINK}-$V8_TAG and what sets the build apart),
# DEVELOPER_DIR (macOS: an Xcode; Chromium's build/ asks xcodebuild for the SDK, which the Command Line Tools
# cannot answer).
set -euo pipefail
# Chromium's Rust build scripts refuse to run if TARGET is set in the environment
# (avoids confusing bindgen with Cargo's TARGET variable).
unset TARGET

# The checkout that this script is of, and its C++ that calls V8.
CRANE="$(cd "$(dirname "$0")/.." && pwd)"
ADAPTER="$CRANE/src/runtime/engines/v8/v8_wrapper.cpp"
V8_LINK="${V8_LINK:-static}"
V8_PROFILE="${V8_PROFILE:-}"
V8_THINLTO="${V8_THINLTO:-}"
STEPS=()
for arg in "$@"; do
  case "$arg" in
    --static) V8_LINK=static ;;
    --dynamic) V8_LINK=dynamic ;;
    --profile=*) V8_PROFILE="${arg#--profile=}" ;;
    --thinlto) V8_THINLTO=1 ;;
    --no-thinlto) V8_THINLTO=0 ;;
    *) STEPS+=("$arg") ;;
  esac
done
case "$V8_LINK" in
  static|dynamic) ;;
  *) echo "build-v8: invalid V8_LINK='$V8_LINK' (expected static or dynamic)" >&2; exit 2 ;;
esac
# A static build is what ships, a dynamic one is for work on Crane.
if [ "$V8_LINK" = static ]; then : "${V8_PROFILE:=published}" "${V8_THINLTO:=1}"; else : "${V8_PROFILE:=none}" "${V8_THINLTO:=0}"; fi
case "$V8_PROFILE" in
  none) ;;
  builtins|published)
    [ "$V8_LINK" = static ] || { echo "build-v8: --profile=$V8_PROFILE is for static builds" >&2; exit 2; } ;;
  *) echo "build-v8: invalid V8_PROFILE='$V8_PROFILE' (expected none, builtins or published)" >&2; exit 2 ;;
esac

V8_TAG=16.0.141.32
# refs/tags/16.0.141.32, "Version 16.0.141.32", 2026-12-23 - the newest 16.0.141.x on December 25, 2026, 4 AM ET (git
# ls-remote). Chromium's branch-heads/8195 has it as v8_revision in its DEPS, and Chrome 160.0.8195.85 is tagged with it.
V8_COMMIT=01ea1430edb06e8a75d8993ff23c27b7c857453d
# depot_tools (gclient, gn's wrapper) at the commit that both build
# hosts' checkouts were at when the published archives were built
# (2026-11-09; read from the checkouts on 2026-12-15, V8 15.7.112.43's then).
DEPOT_TOOLS_COMMIT=c4cdaeebba9b9ed92d041997317ffdbd042158ac
V8_ROOT="${V8_ROOT:-$HOME/v8-$V8_TAG}"
V8="$V8_ROOT/v8"
CRANE_V8="${CRANE_V8:-$HOME/projects/crane/jsengines/v8}"
TARBALL_OUT="${TARBALL_OUT:-$CRANE_V8}"
# Crane's own number for these archives of that V8, which says how they are built. A published archive is never
# replaced, and a checkout names the archives that it links (src/runtime/engines/v8/build/archives.zig): another way
# to build them is the next number, in a directory and a release of its own, beside the ones that older checkouts link.
# (Of 15.7.112.43 there were four: without ICU, with it, and 2 and 3 with the profiles and link-time optimization, of
# which 2 had no unwind tables on arm64 Macs and was never published. Of 16.0.141.32, 1 has none of the patches.)
V8_BUILD=2
INSTALL_NAME="$V8_TAG-$V8_BUILD"
DEST="$CRANE_V8/$INSTALL_NAME"
ZIG="${ZIG:-$HOME/crane-toolchains/zig-0.17.1/bin/zig}"
ZIG_VERSION=0.17.1
[ "$V8_THINLTO" = 0 ] || [ "$V8_LINK" = static ] || { echo "build-v8: --thinlto is for static builds" >&2; exit 2; }
STOP="${STOP:-$V8_ROOT/STOP}"
LLVM="$V8/third_party/llvm-build/Release+Asserts"
case "$(uname -m)" in
  arm64|aarch64) HOST_CPU=arm64 ;;
  x86_64|amd64)  HOST_CPU=x64 ;;
  *) echo "build-v8: unsupported arch $(uname -m)" >&2; exit 1 ;;
esac
TARGET_CPU="${TARGET_CPU:-$HOST_CPU}"
case "$TARGET_CPU" in
  arm64|x64) ;;
  *) echo "build-v8: unsupported TARGET_CPU='$TARGET_CPU' (expected arm64 or x64)" >&2; exit 2 ;;
esac
case "$(uname -s)" in
  Darwin) HOST_OS=mac; GN_DIR=mac; SHARED_EXT=dylib; NCPU=$(sysctl -n hw.ncpu)
          export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" ;;
  Linux)  HOST_OS=linux; GN_DIR=linux64; SHARED_EXT=so; NCPU=$(nproc) ;;
  *) echo "build-v8: unsupported host $(uname -s)" >&2; exit 1 ;;
esac
variant=""
[ "$V8_PROFILE" = none ] || variant="-$V8_PROFILE"
[ "$V8_THINLTO" = 0 ] || variant="$variant-thinlto"
[ "$TARGET_CPU" = "$HOST_CPU" ] || variant="$variant-$TARGET_CPU"
OUT="${OUT:-out/$V8_LINK-$V8_TAG$variant}"
CROSS_LINUX_ARM64=0
if [ "$HOST_OS" = linux ] && [ "$HOST_CPU" = x64 ] && [ "$TARGET_CPU" = arm64 ]; then
  CROSS_LINUX_ARM64=1
fi
# The glibc of Chromium's Debian Bullseye sysroot, which every Linux build compiles against (see
# "use_sysroot" above): the oldest glibc a Crane linked with these archives runs on.
LINUX_GLIBC_FLOOR=2.31
JOBS="${JOBS:-$NCPU}"
# Linux: no CREL relocations in any object (see "ELF RELOCATIONS").
[ "$HOST_OS" != linux ] || export CCC_OVERRIDE_OPTIONS='#x-Wa,--crel,--allow-experimental-crel'
# No call bound to the subclass a link sees, and no second half of each file's code for it ("LINK-TIME OPTIMIZATION").
if [ "$V8_THINLTO" = 1 ]; then
  if [ "$HOST_OS" = linux ]; then CCC_OVERRIDE_OPTIONS="$CCC_OVERRIDE_OPTIONS x-fwhole-program-vtables x-fsplit-lto-unit"
  else export CCC_OVERRIDE_OPTIONS='#x-fwhole-program-vtables x-fsplit-lto-unit'; fi
fi

# V8's own symbols hidden, as in Chrome ("HIDDEN SYMBOLS").
[ "$V8_PROFILE" != published ] || export CCC_OVERRIDE_OPTIONS="${CCC_OVERRIDE_OPTIONS:-#} s/-fvisibility=default/-fvisibility=hidden/"

# An entry in the unwind table for each function ("UNWIND TABLES").
[ "$HOST_OS-$TARGET_CPU" != mac-arm64 ] || export CCC_OVERRIDE_OPTIONS="${CCC_OVERRIDE_OPTIONS:-#} +-funwind-tables"

# The profiles ("THE PROFILES"): what each file is called, and its SHA-256 as it is served.
BUILTINS_PROFILE_URL="https://storage.googleapis.com/chromium-v8-builtins-pgo/by-version/$V8_TAG/x64.profile"
BUILTINS_PROFILE_SHA256=a55a5804b16cb27bc7038d015d0e3dd3049553736fa6d1434ff4b171824ab8b1
CXX_PROFILE_URL=https://storage.googleapis.com/chromium-optimization-profiles/pgo_profiles
case "$HOST_OS-$TARGET_CPU" in
  linux-*)
    CXX_PROFILE_TARGET=linux
    CXX_PROFILE=chrome-linux-8195-1797356977-0981fe8ff550cb41ebfdb661e2777198ab9fbc3d-3c49b03ce95ceddb0856328ee91bb1f56570bf18.profdata
    CXX_PROFILE_SHA256=3f5bfaec1be0bd24a6d5b3066271df5e906f863f445f013e57c97a1d4821c088 ;;
  mac-arm64)
    CXX_PROFILE_TARGET=mac-arm
    CXX_PROFILE=chrome-mac-arm-8195-1797371826-be588732c5b80f2c4127d1178254a90a7ca275f2-f08fa7323631fe0c9d2ca5a0949c711da1f1debc.profdata
    CXX_PROFILE_SHA256=30830f5b7569afb46874e1c8474ba13559d2e177666ee8e9ec151054c496cc81 ;;
  mac-x64)
    CXX_PROFILE_TARGET=mac
    CXX_PROFILE=chrome-mac-8195-1797356977-88125139e4c48d79e778e8cfc27a080166109781-3c49b03ce95ceddb0856328ee91bb1f56570bf18.profdata
    CXX_PROFILE_SHA256=30fc7ed044786a90572b8b893e0ea403ea06593baa6134fffa4498b7c0aa6e1d ;;
esac
# The C++ profile under this checkout's names, where Chromium's own checkout keeps its profiles.
CXX_PROFILE_HERE="chrome/build/pgo_profiles/v8-$CXX_PROFILE"

if command -v sha256sum > /dev/null; then SHA256=sha256sum; else SHA256="shasum -a 256"; fi
PIDFILE="$V8_ROOT/build.pid"

# Crane's changes of the sources ("THE PATCHES"), in the order in which they are applied, and the files that they change.
patches() { find "$CRANE/scripts/v8-patches" -name '*.patch' | LC_ALL=C sort; }
patched_files() { patches | while IFS= read -r p; do sed -n 's#^+++ b/##p' "$p"; done | LC_ALL=C sort -u; }
patches_say() { patches | while IFS= read -r p; do echo "patch: $(basename "$p") (SHA-256 $($SHA256 "$p" | cut -c1-64))"; done; }

# Each file that a patch changes, or that the patches of an earlier build changed, is put back as its own checkout has it
# (build/ and buildtools/ are checkouts of their own), then the patches are applied. Nothing is written when the sources
# are as they should be: ninja goes by a file's time.
step_patch() {
  local done_by="$V8_ROOT/patches.applied" now f repo
  cd "$V8"
  now=$(patches_say; for f in $(patched_files); do $SHA256 "$f"; done)
  if [ -s "$done_by" ] && [ "$(cat "$done_by")" = "$now" ]; then log "patches: applied already"; return; fi
  { [ ! -s "$done_by" ] || sed -n 's/^[0-9a-f]\{64\}  *//p' "$done_by"; patched_files; } | LC_ALL=C sort -u | while IFS= read -r f; do
    repo=$(git -C "$(dirname "$f")" rev-parse --show-toplevel)
    git -C "$repo" checkout -q HEAD -- "$(cd "$(dirname "$f")" && pwd -P)/$(basename "$f")" || exit 1
  done || die "a file that a patch changes is not in the checkout"
  patches | while IFS= read -r f; do git apply "$f" || exit 1; log "patch: $(basename "$f")"; done || die "a patch does not apply to $V8_TAG"
  { patches_say; for f in $(patched_files); do $SHA256 "$f"; done; } > "$done_by"
}

log() { echo "[build-v8 $(date -u +%H:%M:%SZ)] $*"; }
die() { echo "build-v8: $*" >&2; exit 1; }
check_stop() { [ ! -e "$STOP" ] || die "STOP file $STOP exists; stopping before: $*"; }

# A long child runs in the background so a TERM reaches it between bash's foreground commands; the
# trap kills it, and ninja stops the compiles it started. The pid file names this script for a stop.
child=""
on_term() { [ -z "$child" ] || kill -TERM "$child" 2>/dev/null || true; rm -f "$PIDFILE"; die "terminated"; }
trap on_term TERM INT
run_long() {
  "$@" &
  child=$!
  local rc=0
  wait "$child" || rc=$?
  child=""
  return $rc
}

static_args() {
  cat <<ARGS
# V8 $V8_TAG for Crane ($HOST_OS $TARGET_CPU, scripts/build-v8.sh): out/static's 13.1.203 arguments
# except use_custom_libcxx (Chromium's libc++: the sandbox requires its hardening) and
# v8_enable_i18n_support (ICU, Chrome's setting: the script's header, "ICU")
is_component_build = false
v8_monolithic = true
v8_use_external_startup_data = false
is_debug = false
symbol_level = $( [ "$V8_PROFILE" = published ] && echo 1 || echo 0 )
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
clang_use_chrome_plugins = false
treat_warnings_as_errors = false
use_custom_libcxx = true
target_cpu = "$TARGET_CPU"
# + since V8 15.7 (the header of scripts/build-v8.sh says why, one by one)
use_siso = false
v8_enable_partition_alloc = false
v8_enable_temporal_support = true
cppgc_enable_object_names = false
cppgc_enable_object_section_gcinfo = false
icu_use_data_file = false
v8_enable_promise_hooks = true
v8_use_openssl = false
ARGS
  if [ "$HOST_OS" = linux ]; then
    cat <<ARGS
use_sysroot = true
use_glib = false
ARGS
  fi
  if [ "$V8_PROFILE" != none ]; then
    cat <<ARGS
# V8's profile of its own builtins ("THE PROFILES")
v8_enable_builtins_optimization = true
ARGS
  fi
  if [ "$V8_PROFILE" = published ]; then
    cat <<ARGS
# and the profile of its C++ that Chrome's release of the same V8 was compiled with, on code of that release's shape
is_official_build = true
chrome_pgo_phase = 2
pgo_data_path = "//$CXX_PROFILE_HERE"
# what that switch turns on and these archives go without: control-flow checks, link-time optimization by the final link, no unwind tables, dSYM files
is_cfi = false
use_thin_lto = $( [ "$V8_THINLTO" = 1 ] && echo true || echo false )
exclude_unwind_tables = false
ARGS
    if [ "$HOST_OS" = mac ]; then
      cat <<ARGS
enable_dsyms = false
enable_stripping = false
ARGS
    fi
  fi
  if [ "$V8_THINLTO" = 1 ]; then
    cat <<ARGS
# "LINK-TIME OPTIMIZATION"; Rust's code stays machine code, which Zig's linker reads
thin_lto_enable_cache = false
toolchain_supports_rust_thin_lto = false
ARGS
    [ "$V8_PROFILE" = published ] || echo "use_thin_lto = true"
  fi
}

dynamic_args() {
  cat <<ARGS
# V8 $V8_TAG for Crane ($HOST_OS $TARGET_CPU, scripts/build-v8.sh --dynamic):
# component build producing shared libraries (libv8, libv8_libplatform, libv8_libbase,
# Chromium's libc++, libicuuc, libicui18n) with ICU data linked in and Temporal enabled.
is_component_build = true
v8_monolithic = false
v8_use_external_startup_data = false
is_debug = false
symbol_level = 0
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
clang_use_chrome_plugins = false
treat_warnings_as_errors = false
use_custom_libcxx = true
target_cpu = "$TARGET_CPU"
# + since V8 15.7 (the header of scripts/build-v8.sh says why, one by one)
use_siso = false
v8_enable_partition_alloc = false
v8_enable_temporal_support = true
cppgc_enable_object_names = false
cppgc_enable_object_section_gcinfo = false
icu_use_data_file = false
v8_enable_promise_hooks = true
v8_use_openssl = false
ARGS
  if [ "$HOST_OS" = linux ]; then
    cat <<ARGS
use_sysroot = true
use_glib = false
ARGS
  fi
}

step_deps() {
  check_stop deps
  local cmd
  for cmd in git python3 curl tar; do command -v "$cmd" > /dev/null || die "missing command: $cmd"; done
  # gclient unpacks the .tar.xz GCS packages (clang, Rust) with Python's tarfile: lzma is what it
  # needs, not an xz binary (macOS hosts have none).
  python3 -c 'import lzma' 2> /dev/null || die "python3 has no lzma module (gclient cannot unpack .tar.xz)"
  [ -x "$ZIG" ] || die "no Zig at $ZIG"
  [ "$("$ZIG" version)" = "$ZIG_VERSION" ] || die "$ZIG is $("$ZIG" version), not the pinned $ZIG_VERSION"
  if [ "$HOST_OS" = mac ]; then
    [ -d "$DEVELOPER_DIR" ] || die "no Xcode at DEVELOPER_DIR=$DEVELOPER_DIR"
    log "Xcode: $(xcodebuild -version 2>/dev/null | tr '\n' ' '); macOS SDK $(xcrun --sdk macosx --show-sdk-version)"
  fi
  mkdir -p "$V8_ROOT"
  local free_kb
  free_kb=$(df -Pk "$V8_ROOT" | awk 'NR == 2 {print $4}')
  log "deps: host $HOST_OS/$TARGET_CPU, $NCPU CPUs, -j $JOBS, zig $("$ZIG" version), free $((free_kb / 1048576)) GB at $V8_ROOT"
  [ "$free_kb" -gt $((25 * 1048576)) ] || die "less than 25 GB free at $V8_ROOT"
}

step_checkout() {
  check_stop checkout
  mkdir -p "$V8_ROOT"
  cd "$V8_ROOT"
  # depot_tools at the commit that the published archives were built
  # with (DEPOT_TOOLS_COMMIT, above), never its moving HEAD: a patch
  # release rebuilds V8 from pins alone (docs/releasing.md, "Dependencies").
  if [ ! -d depot_tools ]; then
    log "depot_tools at $DEPOT_TOOLS_COMMIT"
    git clone -q https://chromium.googlesource.com/chromium/tools/depot_tools.git depot_tools
  fi
  git -C depot_tools cat-file -e "$DEPOT_TOOLS_COMMIT^{commit}" 2>/dev/null || git -C depot_tools fetch -q origin
  git -C depot_tools checkout -q --detach "$DEPOT_TOOLS_COMMIT"
  # No telemetry (the user): DEPOT_TOOLS_METRICS=0 and gclient's opt-out.
  # No self-update either (DEPOT_TOOLS_UPDATE=0), before its bootstrap runs.
  export PATH="$V8_ROOT/depot_tools:$PATH" DEPOT_TOOLS_METRICS=0 DEPOT_TOOLS_UPDATE=0
  ( cd depot_tools && ./ensure_bootstrap ) > /dev/null
  gclient metrics --opt-out > /dev/null 2>&1 || true
  cat > .gclient <<'GCLIENT'
solutions = [
  {
    "name": "v8",
    "url": "https://chromium.googlesource.com/v8/v8.git",
    "deps_file": "DEPS",
    "managed": False,
    "custom_deps": {},
  },
]
GCLIENT
  if [ ! -d v8/.git ]; then
    log "V8 $V8_TAG (one commit)"
    git init -q v8
    git -C v8 remote add origin https://chromium.googlesource.com/v8/v8.git
    git -C v8 fetch -q --depth 1 origin "refs/tags/$V8_TAG:refs/tags/$V8_TAG"
    git -C v8 checkout -q "refs/tags/$V8_TAG"
  fi
  [ "$(git -C v8 rev-parse HEAD)" = "$V8_COMMIT" ] || die "v8 is not at $V8_TAG ($V8_COMMIT)"
  if [ -x "$LLVM/bin/clang" ] && [ -x "$V8/buildtools/$GN_DIR/gn" ] && [ -x "$V8/third_party/rust-toolchain/bin/rustc" ]; then
    log "DEPS already synced (clang, gn, rustc present)"
  else
    log "gclient sync at $V8_COMMIT, no hooks, no history"
    run_long gclient sync --nohooks --no-history --shallow -D --revision "v8@$V8_COMMIT" --jobs 8
  fi
  [ "$(git -C v8 rev-parse HEAD)" = "$V8_COMMIT" ] || die "gclient moved v8 off $V8_TAG"
  ( cd v8 && python3 build/util/lastchange.py -o build/util/LASTCHANGE )
  if [ "$CROSS_LINUX_ARM64" = 1 ]; then
    log "installing Chromium Debian Bullseye sysroots (amd64 host + arm64 target)"
    ( cd v8 && python3 build/linux/sysroot_scripts/install-sysroot.py --arch=amd64 \
            && python3 build/linux/sysroot_scripts/install-sysroot.py --arch=arm64 )
  elif [ "$HOST_OS" = linux ]; then
    log "installing Chromium's Debian Bullseye sysroot (amd64)"
    ( cd v8 && python3 build/linux/sysroot_scripts/install-sysroot.py --arch=amd64 )
  fi
  local t
  for t in "$LLVM/bin/clang" "$V8/buildtools/$GN_DIR/gn" "$V8/third_party/ninja/ninja" \
    "$V8/third_party/rust-toolchain/bin/rustc" "$V8/third_party/cpython3/host/bin/python3"; do
    [ -x "$t" ] || die "the checkout has no $t"
  done
  [ -d "$V8/third_party/libc++/src/include" ] || die "the checkout has no Chromium libc++ (third_party/libc++/src)"
  grep -q "V8_PATCH_LEVEL ${V8_TAG##*.}\$" v8/include/v8-version.h || die "include/v8-version.h is not $V8_TAG"
  step_patch
  log "checkout: $("$LLVM/bin/clang" --version | head -1); $("$V8/third_party/rust-toolchain/bin/rustc" --version); $(du -sh "$V8_ROOT" | cut -f1)"
}

# <url> <SHA-256> <file>: the file, unless it is there already; never one with another sum.
fetch_pinned() {
  mkdir -p "$(dirname "$3")"
  if [ ! -s "$3" ]; then
    curl -fsS --retry 3 -o "$3.part" "$1" || die "cannot fetch $1"
    mv "$3.part" "$3"
  fi
  [ "$($SHA256 "$3" | cut -d' ' -f1)" = "$2" ] || die "$3 is not the pinned file (SHA-256 $2)"
}

# llvm-profdata of this clang: the package that DEPS names beside clang's own for a checkout with
# checkout_clang_coverage_tools, by its SHA-256 there.
profdata_tool() {
  [ ! -x "$LLVM/bin/llvm-profdata" ] || return 0
  local dir pin
  case "$HOST_OS-$HOST_CPU" in linux-x64) dir=Linux_x64 ;; mac-arm64) dir=Mac_arm64 ;; mac-x64) dir=Mac ;; *) die "no llvm-profdata for $HOST_OS-$HOST_CPU" ;; esac
  pin=$(python3 -I - "$V8/DEPS" "$dir" <<'PY'
import re, sys
m = re.search(r"'object_name': '(%s/llvm-code-coverage-[^']+)',\s*'sha256sum': '([0-9a-f]{64})'" % sys.argv[2], open(sys.argv[1]).read())
print(*m.groups()) if m else sys.exit("DEPS names no llvm-code-coverage package")
PY
) || die "DEPS names no llvm-code-coverage package for $dir"
  local package="$V8_ROOT/pgo/${pin%% *}"
  fetch_pinned "https://commondatastorage.googleapis.com/chromium-browser-clang/${pin%% *}" "${pin##* }" "$package"
  # (Python unpacks it: macOS hosts have no xz.)
  python3 -I -c 'import sys, tarfile; t = tarfile.open(sys.argv[1]); t.extract("bin/llvm-profdata", sys.argv[2])' "$package" "$LLVM" \
    || die "cannot unpack llvm-profdata"
}

step_profile() {
  check_stop profile
  [ "$V8_PROFILE" != none ] || { log "profile: none"; return; }
  fetch_pinned "$BUILTINS_PROFILE_URL" "$BUILTINS_PROFILE_SHA256" "$V8/tools/builtins-pgo/profiles/x64.profile"
  log "V8's profile of its builtins: $(grep -c '^builtin_hash,' "$V8/tools/builtins-pgo/profiles/x64.profile") builtins"
  [ "$V8_PROFILE" = published ] || return 0
  profdata_tool
  local as_served="$V8_ROOT/pgo/$CXX_PROFILE" here="$V8/$CXX_PROFILE_HERE"
  fetch_pinned "$CXX_PROFILE_URL/$CXX_PROFILE" "$CXX_PROFILE_SHA256" "$as_served"
  # An input of every compile, so written only when it is not there: a new date compiles V8 again.
  mkdir -p "$(dirname "$here")"
  if [ ! -s "$here" ]; then
    "$LLVM/bin/llvm-profdata" merge --text "$as_served" -o - \
      | LC_ALL=C sed -e 's#^\.\./\.\./v8/#../../#' -e 's#^gen/v8/#gen/#' > "$here.proftext" || die "cannot read $as_served"
    "$LLVM/bin/llvm-profdata" merge -o "$here.part" "$here.proftext"
    grep -c '^\.\./\.\./src/.*;[^:]*$' "$here.proftext" > "$here.locals" || die "no file-local function of V8 in $CXX_PROFILE"
    rm -f "$here.proftext"
    mv "$here.part" "$here"
  fi
  # pgo/BUILD.gn makes this file, which holds the profile's name, an input of every compile too.
  [ "$(cat "$V8/chrome/build/$CXX_PROFILE_TARGET.pgo.txt" 2> /dev/null)" = "$CXX_PROFILE" ] \
    || printf '%s' "$CXX_PROFILE" > "$V8/chrome/build/$CXX_PROFILE_TARGET.pgo.txt"
  log "Chrome's profile of the C++ ($CXX_PROFILE_TARGET): $(cat "$here.locals") names of V8's file-local functions rewritten"
}

# The ninja names of Chromium's libc++ and libc++abi targets (source sets GN reaches through
# //build/config:common_deps, so a static library such as the monolith does not carry them), and where their
# objects are.
libcxx_targets() {
  "$V8/third_party/ninja/ninja" -C "$V8/$OUT" -t targets all \
    | sed -n 's#^\(buildtools/third_party/libc++\(abi\)\{0,1\}:libc++\(abi\)\{0,1\}\): phony$#\1#p' | LC_ALL=C sort -u
}
libcxx_parts() { echo libc++ libc++abi; }
libcxx_objects() {
  local part
  for part in $(libcxx_parts); do find "$1/buildtools/third_party/$part" -name '*.o'; done | LC_ALL=C sort
}

archives() { echo libv8_monolith.a libv8_libplatform_fat.a libv8_libbase_fat.a libc++_chromium.a librust_v8.a; }
dynamic_libcxx_name() {
  if [ "$HOST_OS" = mac ]; then
    echo "libc++_chrome.$SHARED_EXT"
  else
    echo "libc++.$SHARED_EXT"
  fi
}
dynamic_libs() {
  echo "libv8.$SHARED_EXT" "libv8_libplatform.$SHARED_EXT" "libv8_libbase.$SHARED_EXT" "$(dynamic_libcxx_name)" "libicuuc.$SHARED_EXT" "libthird_party_icu_icui18n.$SHARED_EXT"
}

# The objects that ninja archived in "$1", by their paths under $OUT, each once.
archived_objects() {
  "$V8/third_party/ninja/ninja" -C "$V8/$OUT" -t query "$1" \
    | awk '/^  input:/ {f = 1; next} /^  outputs:/ {f = 0} f && $1 != "|" && $1 != "||" && $1 ~ /\.[ao]$/ {print $1}' \
    | while IFS= read -r f; do
        case "$f" in
          *.o) echo "$f" ;;
          *) [ "$(head -c 7 "$V8/$OUT/$f")" = '!<thin>' ] || die "$1 holds a regular archive: $f"
             "$LLVM/bin/llvm-ar" t "$V8/$OUT/$f" | sed "s#^$V8/$OUT/##" ;;
        esac
      done | awk '!seen[$0]++'
}

# What the object "$1" holds: llvm (its code, or the wrapper that Mach-O targets put around it), machine or other.
object_kind() {
  case "$(head -c 4 "$1" | od -An -tx1 | tr -d ' \n')" in
    dec0170b|4243c0de) echo llvm ;;
    cffaedfe|7f454c46) echo machine ;;
    *) echo other ;;
  esac
}

# <file of ninja's commands> <object under $OUT> <absolute file>: that object's machine code, made by its own compile command
# (the last -fno-lto wins; without the list of headers that ninja reads).
machine_code() {
  local command; command=$(grep -F -- " -o $2" "$1" | tail -1 || true)
  [ -n "$command" ] || die "no compile command for $2"
  ( cd "$V8/$OUT" && eval "$(echo "$command" | sed -e "s#-o $2#-fno-lto -o $3#" -e 's# -MMD -MF [^ ]*##')" ) || die "cannot compile $2 to machine code"
  [ "$(object_kind "$3")" = machine ] || die "$3 is no machine code"
}

# clang++ for one file that includes V8's public headers as a program does, for the target: its flags, one a line.
consumer_flags() {
  libcxx_consumer_flags
  printf '%s\n' -std=c++20 -fno-exceptions -fno-rtti -DV8_GN_HEADER -I "$V8/$OUT/gen/include" -I "$V8/include"
  if [ "$HOST_OS" = mac ]; then printf '%s\n' -arch "$( [ "$TARGET_CPU" = arm64 ] && echo arm64 || echo x86_64 )" -isysroot "$(xcrun --sdk macosx --show-sdk-path)"
  else printf '%s\n' "--target=$( [ "$TARGET_CPU" = arm64 ] && echo aarch64 || echo x86_64 )-linux-gnu" "--sysroot=$V8/build/linux/debian_bullseye_$( [ "$TARGET_CPU" = arm64 ] && echo arm64 || echo amd64 )-sysroot"; fi
}

# <scratch directory> <file with every symbol the archives could give>: those of them that a program can ask for, one a line.
# - What V8's public headers declare: clang prints the symbol of each declaration it reads. A constructor and a destructor
#   have up to three symbols each and clang prints one, so the others are taken by the name without its variant.
# - The tables of V8's public classes, which a class of the program's that inherits from one refers to.
# - Every symbol of the libraries beside V8 (ICU, whose headers the archives carry too, zlib, abseil...).
# - What Crane's adapter asks for beside these (V8's own offsets and test hooks), compiled as it stands in this checkout.
asked_symbols() {
  local w=$1 all=$2 flags=() f
  [ -s "$ADAPTER" ] || die "no $ADAPTER: --thinlto asks Crane's adapter which symbols it needs"
  while IFS= read -r f; do flags+=("$f"); done < <(consumer_flags)
  ( cd "$V8/include" && find . -name '*.h' | sed 's#^\./##' | grep -v -E '^(v8-gn|js_protocol.*|.*(win|fuchsia|etw).*)\.h$' | LC_ALL=C sort | sed 's/.*/#include "&"/' ) > "$w/headers.cc"
  "$LLVM/bin/clang++" "${flags[@]}" -fsyntax-only "$w/headers.cc" || die "V8's public headers do not compile together"
  "$LLVM/bin/clang++" "${flags[@]}" -fsyntax-only -Xclang -ast-dump=json "$w/headers.cc" | sed -n 's/.*"mangledName": "\([^"]*\)".*/\1/p' | LC_ALL=C sort -u > "$w/declared"
  [ "$(wc -l < "$w/declared")" -gt 1000 ] || die "clang names only $(wc -l < "$w/declared") symbols in V8's headers"
  while IFS= read -r f; do flags+=("$f"); done < <(icu_consumer_flags)
  "$LLVM/bin/clang++" "${flags[@]}" -O0 -DCRANE_TRACK_GLOBALS=1 -DCRANE_COUNT_LIVE_HANDLES=1 -DCRANE_FOR_TESTS=1 -I "$V8/third_party/icu/source/common" -I "$V8/third_party/icu/source/i18n" \
    -c "$ADAPTER" -o "$w/adapter.o" || die "Crane's adapter does not compile against this V8"
  "$LLVM/bin/llvm-nm" -u --format=just-symbols "$w/adapter.o" | LC_ALL=C sort -u > "$w/adapter"
  grep -v -E '^obj/(v8_|torque_|cppgc_|src/)' "$w/code" | tr '\n' '\0' | xargs -0 "$LLVM/bin/llvm-nm" --extern-only --defined-only --format=just-symbols 2> /dev/null | grep -v ':$' | grep . | LC_ALL=C sort -u > "$w/beside"
  python3 -I - "$all" "$w/declared" "$w/adapter" "$w/beside" <<'PY'
import re, sys
def lines(path): return {line.strip() for line in open(path) if line.strip()}
def one(symbol): return re.sub(r"([CD])[0-5](E)", r"\1?\2", symbol)   # a constructor's or destructor's variants under one name
every, declared, adapter, beside = map(lines, sys.argv[1:5])
wanted = {one(s) for s in declared | adapter}
tables = re.compile(r"_?_ZT[VTIS]N?(?!N?2v88internal|N?2v84base|N?12_GLOBAL__N)")
print("\n".join(sorted(s for s in every if one(s) in wanted or s in beside or tables.match(s))))
PY
}

# V8's archives from its LLVM code ("LINK-TIME OPTIMIZATION"): one link of all of it, whose machine code is
# archived with the few members that were machine code already (assembly, the embedded builtins).
thinlto_archives() {
  local out="$V8/$OUT" w="$V8/$OUT/thinlto" m lib nm="$LLVM/bin/llvm-nm" start; start=$(date +%s)
  check_stop "the ThinLTO link"
  cd "$out"
  rm -rf "$w"; mkdir -p "$w/objs"
  archived_objects obj/libv8_monolith.a > "$w/members"
  [ "$(wc -l < "$w/members")" -gt 1000 ] || die "ninja names only $(wc -l < "$w/members") objects of the monolith"
  while IFS= read -r m; do
    case "$(object_kind "$m")" in
      llvm) echo "$m" >> "$w/code" ;;
      machine) echo "$m" >> "$w/machine" ;;
      *) die "$m is neither LLVM code nor machine code" ;;
    esac
  done < "$w/members"
  # Every symbol that is not a file's own (llvm-nm heads each file's list with its name).
  tr '\n' '\0' < "$w/code" | xargs -0 "$nm" --extern-only --defined-only --format=just-symbols 2> /dev/null \
    | grep -v ':$' | grep . | LC_ALL=C sort -u > "$w/symbols"
  asked_symbols "$w" "$w/symbols" | sed 's/^/-u /' > "$w/keep.rsp"
  log "ThinLTO: one link of $(wc -l < "$w/code" | tr -d ' ') files of LLVM code beside $(wc -l < "$w/machine" | tr -d ' ') of machine code; $(wc -l < "$w/keep.rsp" | tr -d ' ') of $(wc -l < "$w/symbols" | tr -d ' ') symbols can be asked for"
  # Chrome's options for its browser (build/config/compiler/BUILD.gn: thinlto_optimize_max, import_instr_limit,
  # inlinehint-threshold; pgo/BUILD.gn: ext-tsp with a profile).
  local options=(--lto-O2 --thinlto-jobs="$JOBS" -mllvm -import-instr-limit=30 -mllvm -inlinehint-threshold=360 -mllvm -disable-auto-upgrade-debug-info)
  [ "$V8_PROFILE" != published ] || options+=(-mllvm -enable-ext-tsp-block-placement=1)
  if [ "$HOST_OS" = mac ]; then
    local arch=arm64 minimum
    [ "$TARGET_CPU" = arm64 ] || arch=x86_64
    minimum=$(sed -n 's/^ *mac_deployment_target = "\([0-9.]*\)"/\1/p' "$V8/build/config/mac/mac_sdk_overrides.gni" "$V8/build/config/mac/mac_sdk.gni" 2> /dev/null | head -1)
    [ -n "$minimum" ] || die "build/config/mac names no mac_deployment_target"
    run_long "$LLVM/bin/ld64.lld" -arch "$arch" -platform_version macos "$minimum" "$(xcrun --sdk macosx --show-sdk-version)" -syslibroot "$(xcrun --sdk macosx --show-sdk-path)" \
      -execute -e "$( grep -m1 V87Dispose "$w/keep.rsp" | sed 's/^-u //' )" -undefined dynamic_lookup -o "$w/none" "${options[@]}" -object_path_lto "$w/objs" @"$w/keep.rsp" $(cat "$w/code" "$w/machine") -lSystem \
      > "$w/link.txt" 2>&1 || { tail -40 "$w/link.txt"; die "the ThinLTO link failed"; }
  else
    # A position-independent executable: its code runs at any address, as V8's own objects do, and calls V8's
    # functions directly, not through a table that another library could change.
    local emulation=elf_x86_64
    [ "$TARGET_CPU" = x64 ] || emulation=aarch64linux
    run_long "$LLVM/bin/ld.lld" -m "$emulation" -pie --no-dynamic-linker --entry=0 --unresolved-symbols=ignore-all -z notext -o "$w/none" "${options[@]}" \
      --lto-obj-path="$w/objs/v8.o" @"$w/keep.rsp" $(cat "$w/code" "$w/machine") \
      > "$w/link.txt" 2>&1 || { tail -40 "$w/link.txt"; die "the ThinLTO link failed"; }
  fi
  rm -f "$w/none"
  # A file whose every function went into others leaves an object of nothing.
  find "$w/objs" -type f -size 0 -delete
  ( cd "$w/objs" && for m in *; do case "$m" in *.o) ;; *) mv "$m" "$m.o" ;; esac; done )
  # The machine code that was there: named by its path, or two files of one name would be one.
  while IFS= read -r m; do cp "$m" "$w/objs/$(echo "$m" | sed -e 's#^obj/##' -e 's#/#__#g')"; done < "$w/machine"
  for lib in monolith libplatform_fat libbase_fat; do rm -f "obj/libv8_$lib.a"; done
  ( cd "$w/objs" && find . -name '*.o' | LC_ALL=C sort | xargs "$LLVM/bin/llvm-ar" rcs "$out/obj/libv8_monolith.a" )
  # libplatform and libbase are in the monolith; the two archives beside it, which Crane links too, hold nothing.
  for lib in libplatform libbase; do "$LLVM/bin/llvm-ar" rcs "obj/libv8_${lib}_fat.a"; done
  # libc++ and libc++abi, which the program's own C++ links: machine code made from their LLVM code, each by itself.
  mkdir -p "$w/libcxx"
  libcxx_objects obj > "$w/libcxx.members"
  "$V8/third_party/ninja/ninja" -C "$out" -t commands $(libcxx_targets) > "$w/libcxx.commands"
  while IFS= read -r m; do
    machine_code "$w/libcxx.commands" "$m" "$w/libcxx/$(echo "$m" | sed -e 's#^obj/buildtools/third_party/##' -e 's#/#__#g')"
  done < "$w/libcxx.members"
  rm -f obj/libc++_chromium.a
  ( cd "$w/libcxx" && find . -name '*.o' | LC_ALL=C sort | xargs "$LLVM/bin/llvm-ar" rcs "$out/obj/libc++_chromium.a" )
  log "ThinLTO: the archives took $(( $(date +%s) - start )) s"
  ls -la obj/libv8_monolith.a obj/libv8_libplatform_fat.a obj/libv8_libbase_fat.a obj/libc++_chromium.a
}

# The table of V8's checks ("THE CHECKS"), from the objects of the monolith, named one a line in "$1" (paths under $OUT):
# checks.tsv, a line for each function that ends the process somewhere - its symbol and its size - and under it, each after
# a tab, those places: the offset in the function, file:line, what stands there, and the calls it was inlined through.
checks_table() {
  python3 -I - "$LLVM/bin" "$V8" "$V8/$OUT" "$1" "$JOBS" "$V8_TAG $HOST_OS $TARGET_CPU" > "$V8/$OUT/checks.tsv" <<'PY' || die "the table of V8's checks could not be made"
import concurrent.futures, functools, os, re, subprocess, sys, tempfile
llvm, v8, out, objects, jobs, build = sys.argv[1:7]
@functools.lru_cache(maxsize=None)
def source(path):
    try: return open(path, errors="replace").read().split("\n")
    except OSError: return []
def statement(path, line):   # a check may go over several lines: up to its closing bracket
    text = ""
    for part in source(path)[line - 1:line + 5]:
        text = (text + " " + part.strip()).strip()
        if text.count("(") <= text.count(")"): break
    return text.replace("\t", " ")[:200]
def tool(name, *args, text=None):
    done = subprocess.run([os.path.join(llvm, name), *args], input=text, capture_output=True, text=True, errors="replace")
    if done.returncode: raise RuntimeError(f"{name} {args[-1]}: {done.stderr[:300]}")
    return done.stdout
def place(at):
    found = re.match(r"(.*):(\d+):\d+$", at)
    if not found: return None
    path = os.path.normpath(os.path.join(out, found.group(1)))
    return os.path.relpath(path, v8), int(found.group(2)), path
def checks(name):
    path = os.path.join(out, name)
    with open(path, "rb") as f: elf = f.read(4) == b"\x7fELF"
    with tempfile.TemporaryDirectory() as scratch:
        if elf:   # a section for each function there: one for all of them, so that an address names one place
            script = os.path.join(scratch, "script")
            with open(script, "w") as f: f.write("SECTIONS { .text : { *(.text .text.*) } }")
            tool("ld.lld", "-r", "-T", script, "-o", os.path.join(scratch, "o"), path)
            path = os.path.join(scratch, "o")
        functions = []
        for line in tool("llvm-nm", "--defined-only", "--numeric-sort", path).split("\n"):
            part = line.split()
            if len(part) == 3 and part[1] in "tTwWvV" and not re.match(r"ltmp|L|\.L|l_", part[2]): functions.append((int(part[0], 16), part[2]))
        code = tool("llvm-objdump", "-d", "--no-show-raw-insn", "--no-leading-headers", "-j", ".text" if elf else "__text", path)
        # V8's own trap is `brk #0; hlt #0; brk #1` on arm64 and `int3; ud2` on x86-64, the compiler's own `brk #1` and `ud2` or `ud1`.
        # An `int3` without its `ud2` is the filling between two functions.
        steps = [(int(a, 16), i) for a, i in re.findall(r"^\s*([0-9a-f]+):\s+(\S+(?:\s+#(?:0x)?[0-9a-f]+\s*$)?)", code, re.M)] + [(0, "")]
        at = []
        for i, (a, step) in enumerate(steps[:-1]):
            step, before, after = re.sub(r"\s+#(0x)?", " ", step).strip(), steps[i - 1][1] if i else "", steps[i + 1][1]
            if step == "brk 0" or (step == "brk 1" and not before.startswith("hlt")) or (step == "int3" and after.startswith("ud2")) or (step in ("ud1", "ud2") and before != "int3"): at.append(a)
        if not at or not functions: return []
        answers = tool("llvm-symbolizer", "--obj=" + path, "--inlines", "--functions=linkage", text="".join(hex(a) + "\n" for a in at)).split("\n\n")
    rows, j = [], 0
    for a, answer in zip(at, answers):
        while j + 1 < len(functions) and functions[j + 1][0] <= a: j += 1
        lines = answer.strip("\n").split("\n")
        frames = [(name, place(where)) for name, where in zip(lines[0::2], lines[1::2])]
        frames = [f for f in frames if f[1] and f[1][1]]
        # what every check is made of is not where it stands
        while len(frames) > 1 and (frames[0][0].startswith("operator()") or re.search(r"immediate-crash|__assertion_handler", frames[0][1][0])): frames.pop(0)
        if not frames or functions[j][0] > a: continue
        here = frames[0][1]
        end = functions[j + 1][0] if j + 1 < len(functions) else 0
        rows.append((functions[j][1], max(0, end - functions[j][0]), a - functions[j][0], f"{here[0]}:{here[1]}\t{statement(here[2], here[1])}\t" + " < ".join(f"{w[0]}:{w[1]}" for _, w in frames[1:] if w != here)))
    return rows
names = [line.strip() for line in open(objects) if line.strip()]
with concurrent.futures.ThreadPoolExecutor(int(jobs)) as pool: rows = sorted({row for found in pool.map(checks, names) for row in found})
print(f"# crane-v8-checks/1 {build}: where V8 ends the process, {len(rows)} places (docs/building-v8.md)")
last = None
for name, size, offset, text in rows:
    if (name, size) != last: print(f"{name}\t{size}"); last = (name, size)
    print(f"\t{offset:#x}\t{text}")
print(f"checks: {len(rows)} places in {len(names)} objects", file=sys.stderr)
if len(rows) < 10000: sys.exit("checks: V8 has more than that")
PY
}

# The archives named, without the line tables that the checks were read from.
without_lines() {
  local a
  for a in "$@"; do "$LLVM/bin/llvm-strip" -S "$a" || die "cannot strip $a"; done
}

# gen/include/v8-gn.h: the defines that V8's public headers depend on, as V8 is compiled with them. BUILD.gn has their names
# in two lists; which of them hold, and with what value, GN says of the target that is those headers.
defines_header() {
  mkdir -p "$V8/$OUT/gen/include"
  python3 -I - "$V8" "$V8/buildtools/$GN_DIR/gn" "$V8/$OUT" <<'PY' || die "no v8-gn.h: what V8 is compiled with could not be read"
import re, subprocess, sys
v8, gn, out = sys.argv[1:4]
text, names = open(v8 + "/BUILD.gn").read(), []
for which in ("external_v8_defines", "external_cppgc_defines"):
    found = re.search(r"^%s = \[\n(.*?)^\]" % which, text, re.M | re.S)
    if not found: sys.exit(f"BUILD.gn has no list {which}")
    names += [d.split("=")[0] for d in re.findall(r'"([^"]+)"', found.group(1))]
answer = subprocess.run([gn, "desc", out, "//:v8_headers", "defines"], cwd=v8, check=True, capture_output=True, text=True).stdout
holds = [d.strip() for d in answer.split("\n") if d.strip().split("=")[0] in names]
if "V8_ENABLE_SANDBOX" not in holds or "CPPGC_CAGED_HEAP" not in holds: sys.exit(f"GN names only {holds}")
args = [part for d in holds for part in ("-p", d)] + [part for n in names if n not in {d.split("=")[0] for d in holds} for part in ("-n", n)]
subprocess.run([sys.executable, v8 + "/tools/gen-v8-gn.py", "-o", out + "/gen/include/v8-gn.h", *args], check=True)
print(f"   v8-gn.h: {len(holds)} of {len(names)} defines hold")
PY
}

step_build() {
  check_stop build
  cd "$V8"
  mkdir -p "$OUT"
  if [ "$V8_LINK" = dynamic ]; then
    dynamic_args > "$OUT/args.gn"
    log "gn gen $OUT (dynamic)"
    "buildtools/$GN_DIR/gn" gen "$OUT" > "$OUT/gn-gen.txt" 2>&1 || { cat "$OUT/gn-gen.txt"; die "gn gen failed"; }
    defines_header
    check_stop "ninja"
    log "ninja -C $OUT -j $JOBS v8 v8_libplatform v8_libbase (log: $V8/$OUT/ninja.log.txt)"
    local start; start=$(date +%s)
    run_long third_party/ninja/ninja -C "$OUT" -j "$JOBS" v8 v8_libplatform v8_libbase \
      > "$OUT/ninja.log.txt" 2>&1 || { tail -60 "$OUT/ninja.log.txt"; die "ninja failed"; }
    log "ninja took $(( $(date +%s) - start )) s"
    tail -3 "$OUT/ninja.log.txt"
    local lib
    for lib in $(dynamic_libs); do
      [ -f "$OUT/$lib" ] || die "expected shared library $OUT/$lib was not produced by component build"
    done
    ( cd "$OUT" && ls -la lib*."$SHARED_EXT" )
    return
  fi
  static_args > "$OUT/args.gn"
  log "gn gen $OUT"
  "buildtools/$GN_DIR/gn" gen "$OUT" > "$OUT/gn-gen.txt" 2>&1 || { cat "$OUT/gn-gen.txt"; die "gn gen failed"; }
  defines_header
  local cxx
  cxx=$(libcxx_targets | tr '\n' ' ')
  [ "$(echo "$cxx" | wc -w)" -eq "$(libcxx_parts | wc -w)" ] || die "expected the targets of $(libcxx_parts), found: '$cxx'"
  check_stop "ninja"
  log "ninja -C $OUT -j $JOBS v8_monolith v8_libplatform v8_libbase $cxx (log: $V8/$OUT/ninja.log.txt)"
  local start; start=$(date +%s)
  # shellcheck disable=SC2086
  run_long third_party/ninja/ninja -C "$OUT" -j "$JOBS" v8_monolith v8_libplatform v8_libbase $cxx \
    > "$OUT/ninja.log.txt" 2>&1 || { tail -60 "$OUT/ninja.log.txt"; die "ninja failed"; }
  log "ninja took $(( $(date +%s) - start )) s"
  tail -3 "$OUT/ninja.log.txt"
  if [ "$V8_THINLTO" = 1 ]; then
    thinlto_archives
    [ "$V8_PROFILE" = published ] || return 0
    ( cd "$V8/$OUT" && find thinlto/objs -name '*.o' ) > "$V8/$OUT/checked-objects"
    checks_table "$V8/$OUT/checked-objects"
    cd "$V8/$OUT/obj" && without_lines libv8_monolith.a libc++_chromium.a
    return
  fi
  # Regular archives: GN makes thin ones (members by path), which a link elsewhere cannot read.
  cd "$OUT/obj"
  local lib
  for lib in libplatform libbase; do
    rm -f "libv8_${lib}_fat.a"
    "$LLVM/bin/llvm-ar" rcs "libv8_${lib}_fat.a" $("$LLVM/bin/llvm-ar" t "libv8_${lib}.a")
  done
  if head -c 8 libv8_monolith.a | grep -q thin; then
    mv libv8_monolith.a libv8_monolith_thin.a
    "$LLVM/bin/llvm-ar" rcs libv8_monolith.a $("$LLVM/bin/llvm-ar" t libv8_monolith_thin.a)
    rm libv8_monolith_thin.a
  fi
  # Chromium's libc++ and libc++abi: one archive.
  rm -f libc++_chromium.a
  "$LLVM/bin/llvm-ar" rcs libc++_chromium.a $(libcxx_objects .)
  if [ "$V8_PROFILE" = published ]; then
    archived_objects obj/libv8_monolith.a > "$V8/$OUT/checked-objects"
    checks_table "$V8/$OUT/checked-objects"
    without_lines libv8_monolith.a libv8_libplatform_fat.a libv8_libbase_fat.a libc++_chromium.a
  fi
  ls -la libv8_monolith.a libv8_libplatform_fat.a libv8_libbase_fat.a libc++_chromium.a
}

# The flags GN gives a C++ consumer of Chromium's libc++, read from the compile command of one of
# V8's own objects (cwd = the build directory, so relative paths are made absolute): -nostdinc++,
# the libc++/libc++abi -isystem directories, buildtools/third_party/libc++ (its __config_site),
# and every -D_LIBCPP_*, -D_LIBCXXABI_*, -DCR_LIBCXX_REVISION.
libcxx_consumer_flags() {
  local cmd all
  # Into a file first: `ninja ... | grep -m1` would SIGPIPE ninja, and pipefail turns that into failure.
  all=$(mktemp)
  "$V8/third_party/ninja/ninja" -C "$V8/$OUT" -t commands v8_libbase > "$all"
  cmd=$(grep -m1 -- '-nostdinc++' "$all" || true)
  rm -f "$all"
  [ -n "$cmd" ] || die "no v8_libbase compile command with -nostdinc++"
  python3 -I - "$V8/$OUT" "$cmd" <<'PY'
import os, shlex, sys
cwd, cmd = sys.argv[1], sys.argv[2]
args = shlex.split(cmd)
out, i = [], 0
def absolute(p):
    return os.path.realpath(os.path.join(cwd, p))
while i < len(args):
    a = args[i]
    if a == "-nostdinc++":
        out.append(a)
    elif a.startswith("-isystem") and ("libc++" in a or (a == "-isystem" and i + 1 < len(args) and "libc++" in args[i + 1])):
        p = a[len("-isystem"):] or args[i + 1]
        if a == "-isystem":
            i += 1
        out += ["-isystem", absolute(p)]
    elif a.startswith("-I") and a.rstrip("/").endswith("buildtools/third_party/libc++"):
        out += ["-I", absolute(a[2:])]
    elif a.startswith(("-D_LIBCPP_", "-D_LIBCXXABI_", "-DCR_LIBCXX_REVISION")):
        out.append(a)
    i += 1
print("\n".join(out))
PY
}

# The defines GN gives a consumer of ICU's headers (//third_party/icu:icu_config, ICU's public config:
# U_USING_ICU_NAMESPACE=0, U_ENABLE_DYLOAD=0, USE_CHROMIUM_ICU=1, U_STATIC_IMPLEMENTATION,
# ICU_UTIL_DATA_IMPL, ...), read from the compile command of V8's own src/objects/intl-objects.cc, never
# written by hand: every -DU_*, -DUCONFIG_*, -DICU_* and -DUSE_CHROMIUM_ICU*.
icu_consumer_flags() {
  local cmd all
  all=$(mktemp)
  "$V8/third_party/ninja/ninja" -C "$V8/$OUT" -t commands v8_base_without_compiler > "$all"
  cmd=$(grep -m1 -- 'src/objects/intl-objects\.cc' "$all" || true)
  rm -f "$all"
  [ -n "$cmd" ] || die "no compile command for src/objects/intl-objects.cc (is v8_enable_i18n_support on?)"
  python3 -I - "$cmd" <<'PY'
import shlex, sys
out = []
for a in shlex.split(sys.argv[1]):
    if a.startswith(("-DU_", "-DUCONFIG_", "-DICU_", "-DUSE_CHROMIUM_ICU")) and a not in out:
        out.append(a)
print("\n".join(out))
PY
}

# ICU's major version at this tag's DEPS: the suffix of every ICU symbol (unicode/urename.h) and of
# its data's entry point (icudt<N>_dat).
icu_major() {
  sed -n 's/^#define U_ICU_VERSION_MAJOR_NUM \([0-9][0-9]*\)$/\1/p' "$V8/third_party/icu/source/common/unicode/uvernum.h"
}

# On a Mac each function of the monolith has its entry in the unwind table ("UNWIND TABLES"), 32 bytes in its object. The
# builtins have none: they are one piece of machine code, which its own object leaves without an entry, and a trace goes on
# by the frame pointers there.
unwind_entries() {
  local functions entries
  functions=$("$LLVM/bin/llvm-nm" --defined-only libv8_monolith.a 2> /dev/null | grep -E ' [Tt] ' | grep -v -c -E ' _?(Builtins_|ltmp)' || true)
  entries=$("$LLVM/bin/llvm-objdump" --section-headers libv8_monolith.a | awk '$2 == "__compact_unwind" {print $3}' | python3 -I -c 'import sys; print(sum(int(size, 16) for size in sys.stdin) // 32)')
  echo "   libv8_monolith.a: $functions functions, $entries entries in the unwind table"
  [ $(( entries * 100 )) -ge $(( functions * 95 )) ] || die "functions of the monolith have no entry in the unwind table (UNWIND TABLES)"
}

step_verify() {
  check_stop verify
  if [ "$V8_LINK" = dynamic ]; then
    cd "$V8/$OUT"
    local nm="$LLVM/bin/llvm-nm" a std1 cr cxx11 gnu crel bad=0 crel_bad=0
    local nm_flags=()
    [ "$HOST_OS" != linux ] || nm_flags=(-D)
    for a in lib*."$SHARED_EXT"; do
      [ -f "$a" ] || continue
      std1=$("$nm" ${nm_flags[@]+"${nm_flags[@]}"} "$a" 2>/dev/null | grep -c 'St3__1' || true)
      cr=$("$nm" ${nm_flags[@]+"${nm_flags[@]}"} "$a" 2>/dev/null | grep -c 'St4__Cr' || true)
      cxx11=$("$nm" ${nm_flags[@]+"${nm_flags[@]}"} "$a" 2>/dev/null | grep -c '_ZNSt7__cxx11\|_ZNKSt7__cxx11' || true)
      gnu=$("$nm" ${nm_flags[@]+"${nm_flags[@]}"} "$a" 2>/dev/null | grep -c '__gnu_cxx' || true)
      echo "   $a: std::__Cr $cr | std::__1 $std1 | std::__cxx11 $cxx11 | __gnu_cxx $gnu"
      [ "$std1" = 0 ] && [ "$cxx11" = 0 ] && [ "$gnu" = 0 ] || bad=1
      if [ "$HOST_OS" = linux ]; then
        crel=$("$LLVM/bin/llvm-readelf" -S -W "$a" 2> /dev/null | grep -c -E '\] \.crel\.' || true)
        echo "   $a: CREL relocation sections $crel"
        [ "$crel" = 0 ] || crel_bad=1
      fi
    done
    [ "$crel_bad" = 0 ] || die "a shared library carries CREL relocations"
    [ "$bad" = 0 ] || die "a shared library names another C++ library than Chromium's std::__Cr"
    libcxx_consumer_flags > "$V8/$OUT/libcxx-flags.txt"
    log "libc++ consumer flags ($(wc -l < "$V8/$OUT/libcxx-flags.txt" | tr -d ' ') lines):"
    sed 's/^/   /' "$V8/$OUT/libcxx-flags.txt"
    grep -q -x -- '-nostdinc++' "$V8/$OUT/libcxx-flags.txt" || die "no -nostdinc++ in the consumer flags"
    local major uloc data
    major=$(icu_major)
    [ -n "$major" ] || die "no U_ICU_VERSION_MAJOR_NUM in third_party/icu/source/common/unicode/uvernum.h"
    uloc=$("$nm" --defined-only "libicuuc.$SHARED_EXT" 2>/dev/null | grep -c -E " [TtSs] _?uloc_setDefault_$major\$" || true)
    data=$("$nm" --defined-only "libicuuc.$SHARED_EXT" 2>/dev/null | grep -c -E " [A-Za-z] _?icudt${major}_dat\$" || true)
    echo "   ICU $major in libicuuc.$SHARED_EXT: uloc_setDefault_$major defined $uloc, icudt${major}_dat defined $data"
    [ "$uloc" -ge 1 ] || die "libicuuc.$SHARED_EXT does not carry ICU's code (no uloc_setDefault_$major)"
    [ "$data" -ge 1 ] || die "libicuuc.$SHARED_EXT does not carry ICU's data (no icudt${major}_dat): is icu_use_data_file false?"
    icu_consumer_flags > "$V8/$OUT/icu-flags.txt"
    log "ICU consumer defines ($(wc -l < "$V8/$OUT/icu-flags.txt" | tr -d ' ') lines):"
    sed 's/^/   /' "$V8/$OUT/icu-flags.txt"
    grep -q -x -- '-DICU_UTIL_DATA_IMPL=ICU_UTIL_DATA_STATIC' "$V8/$OUT/icu-flags.txt" \
      || die "ICU's consumers are not compiled for linked-in data (-DICU_UTIL_DATA_IMPL=ICU_UTIL_DATA_STATIC)"
    echo "component build: Temporal Rust linked into libv8.$SHARED_EXT" > "$V8/$OUT/rust.txt"
    log "verify (dynamic): one C++ library (Chromium's std::__Cr)"
    return
  fi
  cd "$V8/$OUT/obj"
  local nm="$LLVM/bin/llvm-nm" a std1 cr cxx11 gnu crel bad=0 crel_bad=0
  for a in $(archives); do
    [ -f "$a" ] || { echo "   $a: not built yet (step rust)"; continue; }
    std1=$("$nm" "$a" 2>/dev/null | grep -c 'St3__1' || true)
    cr=$("$nm" "$a" 2>/dev/null | grep -c 'St4__Cr' || true)
    cxx11=$("$nm" "$a" 2>/dev/null | grep -c '_ZNSt7__cxx11\|_ZNKSt7__cxx11' || true)
    gnu=$("$nm" "$a" 2>/dev/null | grep -c '__gnu_cxx' || true)
    echo "   $a: std::__Cr $cr | std::__1 $std1 | std::__cxx11 $cxx11 | __gnu_cxx $gnu"
    [ "$std1" = 0 ] && [ "$cxx11" = 0 ] && [ "$gnu" = 0 ] || bad=1
    if [ "$HOST_OS" = linux ]; then
      crel=$("$LLVM/bin/llvm-readelf" -S -W "$a" 2> /dev/null | grep -c -E '\] \.crel\.' || true)
      echo "   $a: CREL relocation sections $crel"
      [ "$crel" = 0 ] || crel_bad=1
    fi
  done
  [ "$crel_bad" = 0 ] || die "an archive member carries CREL relocations, which Zig's ELF linker does not apply (ELF RELOCATIONS)"
  [ "$bad" = 0 ] || die "an archive names another C++ library than Chromium's std::__Cr"
  [ "$("$nm" --defined-only libc++_chromium.a 2>/dev/null | grep -c -E ' T _?__cxa_throw$' || true)" = 1 ] \
    || die "libc++_chromium.a has no libc++abi: a program would take it from the system (THE C++ RUNTIME ON A MAC)"
  [ "$HOST_OS" != mac ] || unwind_entries
  libcxx_consumer_flags > "$V8/$OUT/libcxx-flags.txt"
  log "libc++ consumer flags ($(wc -l < "$V8/$OUT/libcxx-flags.txt" | tr -d ' ') lines):"
  sed 's/^/   /' "$V8/$OUT/libcxx-flags.txt"
  grep -q -x -- '-nostdinc++' "$V8/$OUT/libcxx-flags.txt" || die "no -nostdinc++ in the consumer flags"
  # ICU (the header, "ICU"): its code and its data are IN the monolith - ICU's C API (uloc_setDefault, the
  # call the adapter makes) and the data's entry point icudt<N>_dat - and its consumers' defines say the
  # data is linked in (ICU_UTIL_DATA_STATIC), not a file to load.
  local major
  major=$(icu_major)
  [ -n "$major" ] || die "no U_ICU_VERSION_MAJOR_NUM in third_party/icu/source/common/unicode/uvernum.h"
  local uloc data
  uloc=$("$nm" --defined-only libv8_monolith.a 2>/dev/null | grep -c -E " [TtSs] _?uloc_setDefault_$major\$" || true)
  data=$("$nm" --defined-only libv8_monolith.a 2>/dev/null | grep -c -E " [A-Za-z] _?icudt${major}_dat\$" || true)
  echo "   ICU $major in libv8_monolith.a: uloc_setDefault_$major defined $uloc, icudt${major}_dat defined $data"
  [ "$uloc" -ge 1 ] || die "the monolith does not carry ICU's code (no uloc_setDefault_$major)"
  [ "$data" -ge 1 ] || die "the monolith does not carry ICU's data (no icudt${major}_dat): is icu_use_data_file false?"
  icu_consumer_flags > "$V8/$OUT/icu-flags.txt"
  log "ICU consumer defines ($(wc -l < "$V8/$OUT/icu-flags.txt" | tr -d ' ') lines):"
  sed 's/^/   /' "$V8/$OUT/icu-flags.txt"
  grep -q -x -- '-DICU_UTIL_DATA_IMPL=ICU_UTIL_DATA_STATIC' "$V8/$OUT/icu-flags.txt" \
    || die "ICU's consumers are not compiled for linked-in data (-DICU_UTIL_DATA_IMPL=ICU_UTIL_DATA_STATIC)"
  # Temporal's Rust code (temporal_capi, temporal_rs) and Rust's std: defined in the monolith, or
  # only referenced (then Crane's link must add them)?
  {
    echo "monolith members: $("$LLVM/bin/llvm-ar" t libv8_monolith.a | wc -l | tr -d ' ')"
    echo "members whose name looks Rust (rcgu/rlib/temporal): $("$LLVM/bin/llvm-ar" t libv8_monolith.a | grep -c -E 'rcgu|rlib|temporal' || true)"
    echo "defined temporal_rs C symbols: $("$nm" --defined-only libv8_monolith.a 2>/dev/null | grep -c -E ' [TDBRS] _?temporal_rs_' || true)"
    echo "undefined temporal_rs C symbols: $("$nm" --undefined-only libv8_monolith.a 2>/dev/null | grep -E 'temporal_rs_' | sort -u | wc -l | tr -d ' ')"
    echo "defined Rust-mangled symbols (_R / _ZN..17h): $("$nm" --defined-only libv8_monolith.a 2>/dev/null | grep -c -E ' [TDBRS] _?(_R[A-Za-z]|_ZN.*17h[0-9a-f]{16}E)' || true)"
    echo "undefined Rust core/alloc/std symbols: $("$nm" --undefined-only libv8_monolith.a 2>/dev/null | grep -E '_R[A-Za-z].*(4core|5alloc|3std)|_ZN(4core|5alloc|3std)' | sort -u | wc -l | tr -d ' ')"
    echo "rlibs the build made: $(find "$V8/$OUT" -name '*.rlib' | wc -l | tr -d ' ')"
  } | tee "$V8/$OUT/rust.txt"
  log "verify: one C++ library (Chromium's std::__Cr); Rust facts in $V8/$OUT/rust.txt"
}

# Temporal is Rust (temporal_capi, temporal_rs and their ICU4X crates), and GN's complete static
# monolith carries none of it, nor Rust's std: its objects reference 258 temporal_rs_* symbols that it
# does not define. Chrome's own answer is its final link, which lists every target rlib and the
# system libraries; d8, V8's shell, is linked the same way. So this step links d8 with the response
# file kept, reads Chrome's recipe from it - the rlibs, Rust's allocator shims, the -framework / -l
# system libraries - repacks the rlibs' objects into ONE archive (librust_v8.a: objects only, no
# rmeta members) and writes system-libs.txt; Crane's link adds both. d8 also runs V8's own smoke test.
#
# THE COMPILER'S RUNTIME. What clang calls where there is no instruction for it is in clang's own runtime library, compiler-rt, which
# d8's link names too. Zig's link adds Zig's, and that has all that V8's code calls but for one thing, on an arm64 Mac: V8 writes
# Uint8Array.prototype.toHex in the processor's streaming mode there, from 192 bytes (src/objects/simd.cc, Uint8ArrayToHexFastWithSME2),
# and the routines that such a function calls are in neither Zig's library nor macOS 27's. So clang's own come along in librust_v8.a.
runtime_members() { if [ "$HOST_OS/$TARGET_CPU" = mac/arm64 ]; then echo arm_apple_sme_abi.s.o; fi; }

step_rust() {
  check_stop rust
  cd "$V8"
  log "ninja d8 (kept response file: Chrome's link recipe for V8 + Temporal's Rust)"
  run_long third_party/ninja/ninja -d keeprsp -C "$OUT" -j "$JOBS" d8 > "$OUT/ninja-d8.log.txt" 2>&1 \
    || { tail -40 "$OUT/ninja-d8.log.txt"; die "ninja d8 failed"; }
  third_party/ninja/ninja -C "$OUT" -t commands d8 > "$OUT/d8-commands.txt"
  local link rsp
  link=$(grep -F 'd8.rsp' "$OUT/d8-commands.txt" | tail -1 || true)
  rsp=$(ls "$OUT"/d8.rsp "$OUT"/./d8.rsp 2> /dev/null | head -1 || true)
  [ -n "$link" ] && [ -s "$rsp" ] || die "no d8 link command or response file (rsp: '$rsp')"
  python3 -I - "$V8/$OUT" "$rsp" "$link" > "$OUT/d8-link-inputs.txt" <<'PYIN'
import os, shlex, sys
cwd, rsp, link = sys.argv[1], sys.argv[2], sys.argv[3]
tokens = shlex.split(open(rsp).read()) + shlex.split(link)
seen = set()
def emit(kind, value):
    if (kind, value) not in seen:
        seen.add((kind, value))
        print(kind, value)
i = 0
while i < len(tokens):
    t = tokens[i]
    if t == "-framework" and i + 1 < len(tokens):
        emit("framework", tokens[i + 1]); i += 2; continue
    if t.startswith("-Wl,-framework,"):
        emit("framework", t.split(",")[2])
    elif t.startswith("-l") and len(t) > 2:
        emit("lib", t[2:])
    elif t.endswith(".rlib"):
        emit("rlib", os.path.realpath(os.path.join(cwd, t)))
    elif t.endswith((".a", ".o")) and "/rust/" in t:
        emit("rustobj", os.path.realpath(os.path.join(cwd, t)))
    elif t.endswith((".a", ".o")):
        emit("other", t)
    i += 1
PYIN
  log "d8's link: $(grep -c '^rlib ' "$OUT/d8-link-inputs.txt") rlibs, $(grep -c '^rustobj ' "$OUT/d8-link-inputs.txt" || true) Rust objects/archives, frameworks: $(grep '^framework ' "$OUT/d8-link-inputs.txt" | cut -d' ' -f2 | tr '\n' ' '), libs: $(grep '^lib ' "$OUT/d8-link-inputs.txt" | cut -d' ' -f2 | tr '\n' ' ')"
  # (Everything else d8 links is V8 itself as objects - the monolith's content - and d8's own files.)
  log "d8's other inputs (V8's and d8's own objects): $(grep -c '^other ' "$OUT/d8-link-inputs.txt" || true)"
  if [ "$V8_LINK" = static ]; then
  # One archive of the rlibs' and shims' objects (an rlib is an ar archive: its objects plus lib.rmeta).
  local w="$OUT/rust-objs" n=0 f m
  rm -rf "$w"; mkdir -p "$w"
  while read -r kind f; do
    case "$kind" in
      rlib|rustobj)
        n=$((n + 1)); mkdir -p "$w/$n"
        case "$f" in
          *.o) cp "$f" "$w/$n/" ;;
          *)
            if [ "$(head -c 7 "$f")" = '!<thin>' ]; then
              # A thin archive names its members by path, relative to the archive's directory.
              # With --thinlto the C++ ones (the error handler of Rust's allocator) are LLVM code: compiled again.
              local d; d=$(dirname "$f")
              "$LLVM/bin/llvm-ar" t "$f" | while IFS= read -r m; do
                case "$m" in /*) ;; *) m="$d/$m" ;; esac
                if [ "$(object_kind "$m")" = llvm ]; then
                  machine_code "$OUT/d8-commands.txt" "${m#"$V8/$OUT/"}" "$V8/$w/$n/$(basename "$m")"
                else cp "$m" "$w/$n/"; fi
              done
            else
              ( cd "$w/$n" && "$LLVM/bin/llvm-ar" x "$f" )
            fi ;;
        esac ;;
    esac
  done < "$OUT/d8-link-inputs.txt"
  find "$w" -type f ! -name '*.o' -delete
  if [ -n "$(runtime_members)" ]; then
    f=$(sed -n 's/^other \(.*libclang_rt\.[a-z0-9_]*\.a\)$/\1/p' "$OUT/d8-link-inputs.txt")
    [ -n "$f" ] || die "d8's link names no runtime library of clang's"
    mkdir "$w/runtime"; ( cd "$OUT" && lipo -thin "$TARGET_CPU" "$f" -output "$V8/$w/runtime.a" ) || die "no $TARGET_CPU in $f"
    # shellcheck disable=SC2046
    ( cd "$w/runtime" && "$LLVM/bin/llvm-ar" x ../runtime.a $(runtime_members) ) || die "$f has no $(runtime_members)"
    rm "$w/runtime.a"
    for m in $(runtime_members); do [ -s "$w/runtime/$m" ] || die "$f has no $m"; echo "runtime $f $m"; done >> "$OUT/d8-link-inputs.txt"
  fi
  while IFS= read -r f; do
    [ "$(object_kind "$f")" = machine ] || die "librust_v8.a: $(basename "$f") is no machine code, and Zig's linker reads no other"
  done < <(find "$w" -type f -name '*.o')
  rm -f "$OUT/obj/librust_v8.a"
  ( cd "$w" && find . -name '*.o' | LC_ALL=C sort | xargs "$LLVM/bin/llvm-ar" rcs "$V8/$OUT/obj/librust_v8.a" )
  without_lines "$V8/$OUT/obj/librust_v8.a"
  rm -rf "$w"
  fi
  # The system libraries and frameworks, as link flags.
  # (grep finding nothing is no failure here: Linux names no framework.)
  { { grep '^framework ' "$OUT/d8-link-inputs.txt" || true; } | while read -r _ f; do echo "-framework $f"; done
    { grep '^lib ' "$OUT/d8-link-inputs.txt" || true; } | while read -r _ f; do echo "-l$f"; done
    # Linux: the unwinder. Chromium's libc++abi and Rust's std call _Unwind_*; d8's clang++ link
    # gets libgcc_s from the clang driver itself (Linux toolchain AddRunTimeLibs: -lgcc_s, which
    # -nostdlib++ leaves in; use_custom_libunwind is off on Linux), so the response file does not
    # name it. Zig's link adds no unwinder unless it links its own libc++, which this one must not.
    [ "$HOST_OS" != linux ] || echo "-lgcc_s"; } > "$OUT/system-libs.txt"
  ! grep -q -- '^-lc++' "$OUT/system-libs.txt" || die "d8 links a C++ library of the system's ($(grep -- '^-lc++' "$OUT/system-libs.txt" | tr '\n' ' ')): THE C++ RUNTIME ON A MAC"
  if [ "$V8_LINK" = static ]; then
    log "librust_v8.a: $(ls -la "$OUT/obj/librust_v8.a" | awk '{print $5}') bytes, $("$LLVM/bin/llvm-ar" t "$OUT/obj/librust_v8.a" | wc -l | tr -d ' ') objects; system libs: $(tr '\n' ' ' < "$OUT/system-libs.txt")"
  else
    log "dynamic mode: Temporal Rust linked in libv8.$SHARED_EXT; system libs: $(tr '\n' ' ' < "$OUT/system-libs.txt")"
  fi
  if [ "$CROSS_LINUX_ARM64" = 1 ]; then
    echo "cross-compiled linux/arm64: d8 linked cleanly; native execution verified on arm64 hardware" > "$OUT/d8-smoke.txt"
    log "d8: $(cat "$OUT/d8-smoke.txt")"
    return
  fi
  local rc=0
  "$OUT/d8" -e "print(1 + 1, Temporal.PlainDate.from('2026-11-10').add({ days: 1 }).toString())" > "$OUT/d8-smoke.txt" 2>&1 || rc=$?
  log "d8: $(cat "$OUT/d8-smoke.txt") (rc $rc)"
  [ "$rc" = 0 ] && grep -q -x '2 2026-11-11' "$OUT/d8-smoke.txt" || die "d8's smoke test failed"
  # ICU, with no icudtl.dat beside d8 (the data is linked in): a Unicode property escape, NFD splitting
  # U+00E9, German collation (a, U+00E4, z) and a Tokyo wall time.
  rc=0
  "$OUT/d8" -e 'print(/\p{L}/u.test("é"), "é".normalize("NFD").length, ["z", "ä", "a"].sort(new Intl.Collator("de").compare).map((c) => c.codePointAt(0)).join(","), new Intl.DateTimeFormat("en-US", { timeZone: "Asia/Tokyo", hour: "numeric", hourCycle: "h23" }).format(0))' \
    > "$OUT/d8-icu-smoke.txt" 2>&1 || rc=$?
  log "d8 ICU: $(cat "$OUT/d8-icu-smoke.txt") (rc $rc)"
  [ "$rc" = 0 ] && grep -q -x 'true 2 97,228,122 09' "$OUT/d8-icu-smoke.txt" || die "d8's ICU smoke test failed"
  cat "$OUT/d8-icu-smoke.txt" >> "$OUT/d8-smoke.txt"
}

smoke_source() {
  cat <<'CC'
// scripts/build-v8.sh smoke: the archives as Crane links them (Zig, -DV8_GN_HEADER, Chromium's
// libc++ headers and objects, no Zig libc++).
#include <csignal>
#include <cstdint>
#include <cstdio>
#include <memory>
#include <string>
#include <unistd.h>
#if defined(__APPLE__)
#include <mach-o/ldsyms.h>
#else
extern "C" const char __ehdr_start[];
#endif
#include "cppgc/allocation.h"
#include "cppgc/garbage-collected.h"
#include "cppgc/persistent.h"
#include "cppgc/visitor.h"
#include "libplatform/libplatform.h"
#include "unicode/uloc.h"
#include "v8-cppgc.h"
#include "v8.h"
struct Leaf final : cppgc::GarbageCollected<Leaf> {
  int value = 41;
  void Trace(cppgc::Visitor*) const {}
};
// Where a failed check ended the process, as Crane's crash log has it (tools/crash_handler.zig): counted from the program's first byte.
void at_trap(int, siginfo_t*, void* context) {
  auto& machine = static_cast<ucontext_t*>(context)->uc_mcontext;
#if defined(__APPLE__) && defined(__aarch64__)
  auto at = machine->__ss.__pc;
#elif defined(__APPLE__)
  auto at = machine->__ss.__rip;
#elif defined(__aarch64__)
  auto at = machine.pc;
#else
  auto at = machine.gregs[REG_RIP];
#endif
#if defined(__APPLE__)
  const void* first = &_mh_execute_header;
#else
  const void* first = __ehdr_start;
#endif
#if defined(__aarch64__)
  const char* processor = "aarch64";
#else
  const char* processor = "x86_64";
#endif
  std::printf("Images:\n  0 program %s - 0x0 crane\nFrames:\n  0 0x%llx\n", processor, static_cast<unsigned long long>(at) - reinterpret_cast<uintptr_t>(first));
  std::fflush(stdout);
  _exit(0);
}
// Linked from a Zig main (step smoke, Zig's own linker): main renamed, with C linkage.
#ifdef CRANE_V8_SMOKE_ZIG_MAIN
extern "C" int crane_v8_smoke_main(int, char**);
#define main crane_v8_smoke_main
#endif
int main(int argc, char**) {
  if (argc > 1) {  // Step failed-check: V8 wants a platform, and has none.
    struct sigaction action = {};
    action.sa_sigaction = at_trap;
    action.sa_flags = SA_SIGINFO;
    for (int signal : {SIGTRAP, SIGILL}) sigaction(signal, &action, nullptr);
    v8::V8::InitializePlatform(nullptr);
  }
  v8::V8::SetFlagsFromString("--expose-gc");
  // ICU as Crane's adapter starts it: V8's InitializeICU (the data is linked in, so it loads nothing),
  // then ICU's default locale through ICU's own C API, from a BCP 47 tag.
  bool icu = v8::V8::InitializeICU();
  char locale_id[ULOC_FULLNAME_CAPACITY] = {0};
  UErrorCode status = U_ZERO_ERROR;
  uloc_forLanguageTag("de-CH", locale_id, sizeof(locale_id), nullptr, &status);
  if (U_SUCCESS(status)) uloc_setDefault(locale_id, &status);
  icu = icu && U_SUCCESS(status);
  std::unique_ptr<v8::Platform> platform = v8::platform::NewDefaultPlatform();
  v8::V8::InitializePlatform(platform.get());
  v8::V8::Initialize();
  v8::Isolate::CreateParams params;
  params.array_buffer_allocator = v8::ArrayBuffer::Allocator::NewDefaultAllocator();
  // V8 >= 13.4 owns and deletes a CppHeap given here (heap.cc Heap::TearDown).
  params.cpp_heap = v8::CppHeap::Create(platform.get(), v8::CppHeapCreateParams({})).release();
  v8::Isolate* isolate = v8::Isolate::New(params);
  int sum = -1, cpp = -1;
  std::string temporal = "?", intl = "?";
  {
    v8::Isolate::Scope isolate_scope(isolate);
    v8::HandleScope handle_scope(isolate);
    v8::Local<v8::Context> context = v8::Context::New(isolate);
    v8::Context::Scope context_scope(context);
    auto run = [&](const char* code) {
      v8::Local<v8::String> source = v8::String::NewFromUtf8(isolate, code).ToLocalChecked();
      return v8::Script::Compile(context, source).ToLocalChecked()->Run(context).ToLocalChecked();
    };
    sum = run("1 + 1")->Int32Value(context).FromJust();
    v8::String::Utf8Value date(isolate, run("Temporal.PlainDate.from('2026-11-10').add({ days: 1 }).toString()"));
    temporal = *date;
    // V8's Intl answers from ICU, in the default locale set above.
    v8::String::Utf8Value icu_answer(isolate, run("[/\\p{L}/u.test('\\u00e9'), new Intl.DateTimeFormat().resolvedOptions().locale].join(' ')"));
    intl = *icu_answer;
    cppgc::Persistent<Leaf> leaf(cppgc::MakeGarbageCollected<Leaf>(isolate->GetCppHeap()->GetAllocationHandle()));
    isolate->RequestGarbageCollectionForTesting(v8::Isolate::kFullGarbageCollection);
    cpp = leaf->value + 1;
  }
  isolate->Dispose();
  v8::V8::Dispose();
  v8::V8::DisposePlatform();
  delete params.array_buffer_allocator;
  std::printf("smoke: 1+1 = %d; Temporal 2026-11-10 + 1 day = %s; cppgc value after a full GC = %d; ICU %s, Intl: %s\n", sum, temporal.c_str(), cpp, icu ? "started" : "FAILED", intl.c_str());
  return sum == 2 && temporal == "2026-11-11" && cpp == 42 && icu && intl == "true de-CH" ? 0 : 1;
}
CC
}

# ICU's public headers - source/common/unicode and source/i18n/unicode at this tag's DEPS, the two
# directories GN's icu_config puts on a consumer's include path - into "$1"/unicode, one directory, so a
# consumer's #include "unicode/uloc.h" finds them under -I "$1".
install_icu_headers() {
  local to="$1/unicode" icu="$V8/third_party/icu/source"
  mkdir -p "$to"
  cp "$icu"/common/unicode/*.h "$icu"/i18n/unicode/*.h "$to/"
  [ -s "$to/uloc.h" ] && [ -s "$to/urename.h" ] && [ -s "$to/ucol.h" ] || die "ICU's public headers are incomplete in $to"
}

# <the smoke program> <the list of the checks>: one of V8's checks fails in the program, and the reader of Crane's crash log finds what
# stands there, by the program's symbols and the list ("THE CHECKS").
failed_check() {
  local t rc=0; t=$(mktemp -d)
  "$1" a-check-fails > "$t/entry" || rc=$?
  [ "$rc" = 0 ] && grep -q '^  0 0x' "$t/entry" || { cat "$t/entry"; rm -rf "$t"; die "no failed check in $1 (rc $rc)"; }
  ZIG_GLOBAL_CACHE_DIR="$t/gc" "$ZIG" run --cache-dir "$t/c" "$CRANE/tools/crash_lines.zig" -- "$1" --checks="$2" "$t/entry" > "$t/told" 2>&1 || rc=$?
  cat "$t/told"
  [ "$rc" = 0 ] && grep -q "a check of V8's failed: src/init/v8.cc:[0-9]*: CHECK_NOT_NULL(platform)" "$t/told" || { rm -rf "$t"; die "the list of V8's checks does not have the one that failed"; }
  rm -rf "$t"
}

# The same for a program made elsewhere: V8_SMOKE and V8_CHECKS name it and the list.
step_failed_check() {
  failed_check "${V8_SMOKE:?the smoke program}" "${V8_CHECKS:?the checks.tsv beside its archives}"
}

step_smoke() {
  check_stop smoke
  local o="$V8/$OUT/obj" t inc
  t=$(mktemp -d)
  inc="$t/include"
  cp -R "$V8/include" "$inc"
  cp "$V8/$OUT/gen/include/v8-gn.h" "$inc/v8-gn.h"
  # ICU's public headers as the install lays them out (icu/include/unicode) and its consumer defines.
  install_icu_headers "$t/icu-include"
  local icu_flags=()
  while IFS= read -r f; do icu_flags+=("$f"); done < "$V8/$OUT/icu-flags.txt"
  smoke_source > "$t/smoke.cc"
  # Zig's form of GN's consumer flags: Zig puts its own -isystem directories (clang's builtins, the
  # SDK's usr/include) BEFORE any the command line adds (`zig cc -###`), so libc++'s two directories
  # given as -isystem come after the C library's and <cstdio> finds the SDK's <stdio.h> instead of
  # libc++'s ("tried including <stdio.h> but didn't find libc++'s"). As -I they are searched before
  # every -isystem directory, which is the order GN's driver gets from -isystem + -isysroot.
  local flags=()
  while IFS= read -r f; do
    if [ "$f" = -isystem ]; then flags+=(-I); else flags+=("$f"); fi
  done < "$V8/$OUT/libcxx-flags.txt"
  local zig_cc_target=()
  local zig_exe_target=()
  local zig_linker_flags=()
  # Linux: linked for the sysroot's glibc, the floor Crane's releases state - an archive that needs a
  # newer GLIBC_x.y symbol than the floor fails this link, here, instead of a user's start.
  if [ "$CROSS_LINUX_ARM64" = 1 ]; then
    zig_cc_target=(-target "aarch64-linux-gnu.$LINUX_GLIBC_FLOOR")
    zig_exe_target=(-target "aarch64-linux-gnu.$LINUX_GLIBC_FLOOR")
  elif [ "$HOST_OS" = linux ] && [ "$TARGET_CPU" = x64 ]; then
    zig_cc_target=(-target "x86_64-linux-gnu.$LINUX_GLIBC_FLOOR")
    zig_exe_target=(-target "x86_64-linux-gnu.$LINUX_GLIBC_FLOOR")
    zig_linker_flags=(-fno-lld)
  elif [ "$HOST_OS" = mac ] && [ "$TARGET_CPU" != "$HOST_CPU" ]; then
    # Rosetta runs the programs. With a target named, Zig looks for nothing of the system's by itself.
    zig_cc_target=(-target x86_64-macos --sysroot "$(xcrun --sdk macosx --show-sdk-path)" -F/System/Library/Frameworks -L/usr/lib)
    zig_exe_target=("${zig_cc_target[@]}")
  fi
  local rc=0
  # Compile as Crane compiles v8_wrapper.cpp (C++20, no exceptions, no RTTI), but against Chromium's
  # libc++ (the consumer flags) and with the archive's own V8/cppgc defines (v8-gn.h).
  ZIG_GLOBAL_CACHE_DIR="$t/gc" "$ZIG" cc ${zig_cc_target[@]+"${zig_cc_target[@]}"} -x c++ -std=c++20 -fno-exceptions -fno-rtti "${flags[@]}" -DV8_GN_HEADER \
    ${icu_flags[@]+"${icu_flags[@]}"} -I "$inc" -I "$t/icu-include" -c "$t/smoke.cc" -o "$t/smoke.o" > "$t/compile.txt" 2>&1 || rc=$?
  if [ "$rc" != 0 ]; then
    head -60 "$t/compile.txt" | tee "$V8/$OUT/smoke.txt"
    cp "$t/compile.txt" "$V8/$OUT/smoke-compile.txt"
    rm -rf "$t"
    die "the smoke compile (Zig's clang against Chromium's libc++ headers) failed; see $V8/$OUT/smoke-compile.txt"
  fi
  # The system libraries d8's link names (step_rust: system-libs.txt), word-split on purpose.
  local extra=()
  # shellcheck disable=SC2207
  extra=($(cat "$V8/$OUT/system-libs.txt"))
  local link_inputs=()
  local zig_link_extra=()
  if [ "$V8_LINK" = dynamic ]; then
    local l
    for l in $(dynamic_libs); do link_inputs+=("$V8/$OUT/$l"); done
    extra=("-L$V8/$OUT" "-Wl,-rpath,$V8/$OUT" ${extra[@]+"${extra[@]}"})
    zig_link_extra=("-L$V8/$OUT" "-rpath" "$V8/$OUT")
  else
    link_inputs=("$o/libv8_monolith.a" "$o/libv8_libplatform_fat.a" "$o/libv8_libbase_fat.a" "$o/libc++_chromium.a" "$o/librust_v8.a")
  fi
  # `zig cc` links no C++ library of its own: Chromium's is the only one.
  ZIG_GLOBAL_CACHE_DIR="$t/gc" "$ZIG" cc ${zig_cc_target[@]+"${zig_cc_target[@]}"} "$t/smoke.o" "${link_inputs[@]}" ${extra[@]+"${extra[@]}"} -o "$t/smoke" > "$t/link.txt" 2>&1 || rc=$?
  if [ "$rc" != 0 ]; then
    {
      echo "LINK FAILED (rc $rc); $(wc -l < "$t/link.txt" | tr -d ' ') lines, $(grep -c -i 'undefined' "$t/link.txt" || true) of them name an undefined symbol (Rust std/temporal ones mean Crane's link must add Rust). The first:"
      head -60 "$t/link.txt" | cut -c1-400
    } | tee "$V8/$OUT/smoke.txt"
    cp "$t/link.txt" "$V8/$OUT/smoke-link.txt"
    rm -rf "$t"
    die "the smoke link failed; see $V8/$OUT/smoke-link.txt"
  fi
  # ONE C++ runtime: the linked program names Chromium's std::__Cr and no other C++ library's.
  local nm="$LLVM/bin/llvm-nm" cr other
  cr=$("$nm" "$t/smoke" 2>/dev/null | grep -c 'St4__Cr' || true)
  other=$("$nm" "$t/smoke" 2>/dev/null | grep -c -E 'St3__1|_ZNSt7__cxx11|__gnu_cxx' || true)
  if [ "$CROSS_LINUX_ARM64" = 1 ]; then
    echo "cross-compiled linux/arm64: zig cc link passed; native execution verified on arm64 hardware" > "$V8/$OUT/smoke.txt"
    echo "smoke binary: std::__Cr symbols $cr, std::__1/libstdc++ symbols $other" >> "$V8/$OUT/smoke.txt"
    cat "$V8/$OUT/smoke.txt"
    [ "$other" = 0 ] && [ "$cr" -gt 0 ] || die "the smoke binary holds another C++ library than Chromium's"
  else
    rc=0
    "$t/smoke" > "$V8/$OUT/smoke.txt" 2>&1 || rc=$?
    echo "smoke binary: std::__Cr symbols $cr, std::__1/libstdc++ symbols $other" >> "$V8/$OUT/smoke.txt"
    cat "$V8/$OUT/smoke.txt"
    [ "$other" = 0 ] && [ "$cr" -gt 0 ] || die "the smoke binary holds another C++ library than Chromium's"
    [ "$rc" = 0 ] || { rm -rf "$t"; die "the smoke test failed (rc $rc)"; }
    [ "$V8_PROFILE" != published ] || failed_check "$t/smoke" "$V8/$OUT/checks.tsv" | tee -a "$V8/$OUT/smoke.txt"
  fi
  # The same program as a Debug Zig executable linked by Zig's OWN linker (-fno-lld on x86_64 Linux):
  # on x86_64 Linux the one Crane's Debug builds use (the snapshot generator, the test binaries), which
  # applies only the relocations it reads (ELF RELOCATIONS: an archive with CREL linked there called
  # address 0 before main). The C++ main is renamed (CRANE_V8_SMOKE_ZIG_MAIN); a Zig main calls it.
  ZIG_GLOBAL_CACHE_DIR="$t/gc" "$ZIG" cc ${zig_cc_target[@]+"${zig_cc_target[@]}"} -x c++ -std=c++20 -fno-exceptions -fno-rtti "${flags[@]}" -DV8_GN_HEADER \
    ${icu_flags[@]+"${icu_flags[@]}"} -DCRANE_V8_SMOKE_ZIG_MAIN -I "$inc" -I "$t/icu-include" -c "$t/smoke.cc" -o "$t/smoke-zig.o" > "$t/compile-zig.txt" 2>&1 \
    || { cat "$t/compile-zig.txt"; rm -rf "$t"; die "the Zig-linker smoke compile failed"; }
  printf '%s\n' 'extern fn crane_v8_smoke_main(c_int, ?*anyopaque) c_int;' \
    'pub fn main() u8 {' '    return @intCast(crane_v8_smoke_main(1, null));' '}' > "$t/smoke_main.zig"
  rc=0
  local zig_sys=()
  # shellcheck disable=SC2207
  zig_sys=($(cat "$V8/$OUT/system-libs.txt"))
  ( cd "$t" && ZIG_GLOBAL_CACHE_DIR="$t/gc" "$ZIG" build-exe ${zig_exe_target[@]+"${zig_exe_target[@]}"} smoke_main.zig smoke-zig.o "${link_inputs[@]}" \
      ${zig_link_extra[@]+"${zig_link_extra[@]}"} ${zig_sys[@]+"${zig_sys[@]}"} -lc -O Debug ${zig_linker_flags[@]+"${zig_linker_flags[@]}"} --name smoke-zig ) > "$t/link-zig.txt" 2>&1 || rc=$?
  [ "$rc" = 0 ] || { head -40 "$t/link-zig.txt"; rm -rf "$t"; die "the Zig-linker smoke link failed (rc $rc)"; }
  if [ "$CROSS_LINUX_ARM64" = 1 ]; then
    echo "cross-compiled linux/arm64: zig build-exe link passed; native execution verified on arm64 hardware" > "$V8/$OUT/smoke-zig.txt"
    cat "$V8/$OUT/smoke-zig.txt"
    cat "$V8/$OUT/smoke-zig.txt" >> "$V8/$OUT/smoke.txt"
    rm -rf "$t"
    log "smoke: cross-link passed (zig cc, and zig build-exe)"
  else
    rc=0
    "$t/smoke-zig" > "$V8/$OUT/smoke-zig.txt" 2>&1 || rc=$?
    echo "linked by Zig's own linker (-fno-lld, Debug): rc $rc" >> "$V8/$OUT/smoke-zig.txt"
    cat "$V8/$OUT/smoke-zig.txt"
    cat "$V8/$OUT/smoke-zig.txt" >> "$V8/$OUT/smoke.txt"
    rm -rf "$t"
    [ "$rc" = 0 ] || die "the smoke program linked by Zig's own linker did not run (rc $rc; a signal before main means relocations it did not apply: ELF RELOCATIONS)"
    log "smoke: passed (zig cc, and Zig's own linker)"
  fi
}

# LICENSES (GitHub #493). Every release ships THIRD_PARTY_NOTICES.md, which must carry the notice and the
# full license text of everything these archives bundle; a V8 update can add a component or change one's
# version or license. Step `licenses` writes that list, LICENSES.txt (install keeps it beside the archives,
# the tarball carries it), and Crane commits a copy as tools/release/engine_licenses.txt, which
# tests/release/notices_test.zig holds THIRD_PARTY_NOTICES.md to. What it lists, and how it knows:
#  - what the link takes (license_linked): d8-link-inputs.txt, which step rust reads from d8's link (Chrome's
#    recipe: V8's objects and Temporal's Rust with the standard library) - each obj/third_party/<dir> object,
#    each Rust crate's rlib, the standard library's crates, Chromium's Rust allocator shim, and what step rust
#    took of the compiler's runtime;
#  - what GN puts in the archives' targets - v8_monolith, v8_libbase, v8_libplatform, Chromium's libc++ and
#    libc++abi - besides (license_graph): the directory of each third_party label they depend on, header-only
#    ones included, and of each third_party file they list among their sources or inputs;
#  - V8 itself.
# For each: its name, version and license from its README.chromium or README.v8 - else its LICENSE file
# and, for a checkout of its own, its commit; a Rust standard library crate's from the toolchain's
# library/Cargo.lock and its Cargo.toml - and the full text of each license file, kept once per distinct
# text (by sha256). GN's graph needs the build's arguments only, never a compile: each graph is described
# in a `gn gen` directory of its own, out/licenses-<n>, from $OUT/args.gn (or the install's) and the
# args.gn files LICENSE_ARGS names (the published targets' archives each carry theirs; GN describes a Mac's
# only on a Mac, and its archives' own LICENSES.txt says whether that adds a component), with the link inputs
# LICENSE_LINK_INPUTS names (default $OUT's or the install's d8-link-inputs.txt), and the list is their union.
# LICENSES_OUT names the file it writes (default $OUT/LICENSES.txt).
license_roots() {
  local part
  echo //:v8_monolith //:v8_libbase //:v8_libplatform
  for part in $(libcxx_parts); do echo "//buildtools/third_party/$part:$part"; done
}

# One "<component> <how>" line per component GN's graph in out dir $1 puts in the archives' targets, Rust aside
# (Rust comes from the link: license_linked): "gn-dep" for the directory of a label they depend on (header-only
# ones included: FP16, fast_float, Dragonbox, LLVM libc's math), "gn-source" for the directory of a third_party/
# file a target lists among its sources (rapidhash, SipHash, the UTF-8 decoder, Valgrind's header on x64, V8's
# own third_party/v8, the Torque of Array.prototype.sort among it; never an action's inputs, which are the
# build's tools: clang, rustc, libclang). The Rust standard library's sources are the toolchain's, and the link
# says which of its crates ship. GN evaluates every condition for the build's arguments, and V8's CI holds each
# include to a dep (`gn check`), so no source needs reading.
license_graph() {
  local out="$1" gn="$V8/buildtools/$GN_DIR/gn" labels root
  labels=$(for root in $(license_roots); do echo "$root"; "$gn" desc "$out" "$root" deps --all; done | sed 's/(.*//' | sort -u)
  printf '%s\n' "$labels" | awk -F/ '
    $3 == "third_party" && $4 == "rust" { next }
    $3 == "third_party" && $4 == "v8" && NF >= 5 { d = $5; sub(/:.*/, "", d); print "third_party/v8/" d " gn-dep"; next }
    $3 == "third_party" { d = $4; sub(/:.*/, "", d); print "third_party/" d " gn-dep"; next }
    $3 == "buildtools" && $4 == "third_party" { d = $5; sub(/:.*/, "", d); print "third_party/" d " gn-dep"; next }
  '
  "$gn" desc "$out" "//*" sources --format=json | awk -v want="$(printf '%s\n' "$labels" | tr '\n' ' ')" '
    BEGIN { n = split(want, w, " "); for (i = 1; i <= n; i++) keep[w[i]] = 1 }
    /^   "\/\/[^"]*": \{/ { match($0, /"[^"]*"/); label = substr($0, RSTART + 1, RLENGTH - 2); sub(/\(.*/, "", label); next }
    /"sources": \[/ && (label in keep) {
      line = substr($0, index($0, "\"sources\": [") + 12)
      while (match(line, /"\/\/third_party\/[^"]*"/)) { print substr(line, RSTART + 3, RLENGTH - 4); line = substr(line, RSTART + RLENGTH) }
    }' | awk -F/ '
    $2 == "rust" || $2 == "rust-toolchain" { next }
    $2 == "v8" && NF >= 4 { print "third_party/v8/" $3 " gn-source"; next }
    NF >= 3 { print "third_party/" $2 " gn-source" }'
}

# One "<component> linked" line per component the link inputs $@ name (d8-link-inputs.txt, which step rust
# reads from d8's link, Chrome's recipe: V8's objects - the monolith's content - and Temporal's Rust with the
# standard library, which librust_v8.a repacks): each obj/third_party/<dir> object or archive, each Rust crate's
# rlib (its directory is <crate>/<epoch>, v2; Chromium's own, icu4x_data, has no epoch), the standard library's
# crates (lib<crate>_<crate>.rlib in the toolchain's sysroot), the allocator shim, and a member of the compiler's
# runtime ("THE COMPILER'S RUNTIME").
license_linked() {
  awk '
    $1 == "runtime" { print "llvm/compiler-rt linked"; next }
    $1 == "other" && $2 ~ /^obj\/third_party\// { split($2, p, "/"); print (p[3] == "v8" ? "third_party/v8/" p[4] : "third_party/" p[3]) " linked"; next }
    ($1 == "rlib" || $1 == "rustobj") && $2 ~ /\/obj\/third_party\/rust\// { s = $2; sub(/.*\/obj\/third_party\/rust\//, "", s); split(s, p, "/"); print "third_party/rust/" p[1] (p[2] ~ /^v[0-9]/ ? "/" p[2] : "") " linked"; next }
    ($1 == "rlib" || $1 == "rustobj") && $2 ~ /\/obj\/build\/rust\/allocator\// { print "build/rust/allocator linked"; next }
    $1 == "rlib" && $2 ~ /\/rustlib\/[^\/]+\/lib\/lib[^\/]+\.rlib$/ {
      f = $2; sub(/.*\/lib\/lib/, "", f); sub(/\.rlib$/, "", f)
      n = (length(f) - 1) / 2; if (n == int(n) && substr(f, 1, n) == substr(f, n + 2)) f = substr(f, 1, n)
      print "rust-std/" f " linked"; next
    }' "$@"
}

# A README.chromium / README.v8 field of $1 ("" when absent).
license_field() { [ -n "$1" ] && awk -v k="$2" 'index($0, k ": ") == 1 { print substr($0, length(k) + 3); exit }' "$1" || true; }

# The commit of the checkout $1 (its src/ first) is in when that is not V8's own (a DEPS checkout:
# third_party/libc++/src, build/), else "".
license_checkout_commit() {
  local d top
  for d in "$1/src" "$1"; do
    [ -d "$d" ] || continue
    top=$(git -C "$d" rev-parse --show-toplevel 2> /dev/null || true)
    if [ -n "$top" ] && [ "$top" != "$V8" ]; then git -C "$d" rev-parse HEAD; return 0; fi
  done
  return 0
}

# A Cargo.toml's `<key> = "<value>"` (or '<value>') in its [<section>] ($1 file, $2 section, $3 key).
cargo_toml_field() {
  awk -v sec="[$2]" -v key="$3" -v q="'" '
    /^\[/ { p = ($0 == sec); next }
    p && index($0, key " = ") == 1 { v = substr($0, length(key) + 4); gsub("^[\"" q "]|[\"" q "][[:space:]]*$", "", v); print v; exit }' "$1"
}

# The license expression's SPDX ids, one per line.
license_ids() { printf '%s\n' "$1" | tr '()' '  ' | tr ' ' '\n' | grep -vE '^(AND|OR|WITH)?$' || true; }

# The "component" record of $1 ($2 how it is reached: linked, gn-source, gn-dep), on stdout, and its license
# files appended to $3.
license_record() {
  local dir="$1" how="$2" files_list="$3" readme="" r name version revision license files f lock crate cargo src id
  case "$dir" in
    .)
      name=V8; version="$V8_TAG $(git rev-parse HEAD)"; license="BSD-3-Clause"
      files="LICENSE LICENSE.v8 LICENSE.strongtalk LICENSE.fdlibm" ;;
    llvm/compiler-rt)
      # It comes with clang, which brings no text of it: the LLVM project's, from another of its libraries here.
      name=compiler-rt; version=$(cat third_party/llvm-build/Release+Asserts/cr_build_revision); license="Apache-2.0 WITH LLVM-exception"
      files="third_party/llvm-libc/src/LICENSE.TXT" ;;
    rust-std/*)
      # A crate of the Rust standard library the toolchain builds (//build/rust/std): its library/Cargo.lock
      # entry, its vendored source (a registry crate) or its in-tree one, its Cargo.toml's license.
      crate="${dir#rust-std/}"; lock="third_party/rust-toolchain/lib/rustlib/src/rust/library/Cargo.lock"
      cargo=$(awk -v c="$crate" '/^\[\[package\]\]/ { n = ""; v = ""; s = "" } /^name = / { n = $3; gsub(/"/, "", n) } /^version = / { v = $3; gsub(/"/, "", v) } /^source = / { s = "registry" } /^$/ { m = n; gsub(/-/, "_", m); if (m == c) { print n, v, (s == "" ? "path" : s); found = 1; exit } } END { if (!found) { m = n; gsub(/-/, "_", m); if (m == c) print n, v, (s == "" ? "path" : s) } }' "$lock")
      [ -n "$cargo" ] || die "licenses: $crate is not in $lock"
      name="${cargo%% *}"; version=$(echo "$cargo" | cut -d' ' -f2)
      if [ "${cargo##* }" = registry ]; then
        src="third_party/rust-toolchain/lib/rustlib/src/rust/library/vendor/$name-$version"
      else
        # In the toolchain's own library: its version is the toolchain's commit (its Cargo.toml says 0.0.0).
        version=$(awk '{ print $3; exit }' third_party/rust-toolchain/VERSION)
        src=""
        for f in $(find third_party/rust-toolchain/lib/rustlib/src/rust/library -name Cargo.toml -not -path '*/vendor/*' | sort); do
          if [ "$(cargo_toml_field "$f" package name)" = "$name" ]; then src="${f%/Cargo.toml}"; break; fi
        done
      fi
      [ -d "$src" ] || die "licenses: no source directory for the Rust standard library crate $name $version"
      license=$(cargo_toml_field "$src/Cargo.toml" package license)
      # `license.workspace = true`: the workspace's; an in-tree crate that states none (profiler_builtins) is
      # the standard library's, under std's license.
      [ -n "$license" ] || license=$(cargo_toml_field third_party/rust-toolchain/lib/rustlib/src/rust/library/Cargo.toml workspace.package license)
      [ -n "$license" ] || [ "${cargo##* }" = registry ] || license=$(cargo_toml_field third_party/rust-toolchain/lib/rustlib/src/rust/library/std/Cargo.toml package license)
      [ -n "$license" ] || die "licenses: no license in $src/Cargo.toml"
      files=""
      for f in "$src"/LICENSE* "$src"/COPYING* "$src"/UNLICENSE* "$src"/COPYRIGHT*; do [ -f "$f" ] && files="$files $f"; done
      if [ -z "$files" ]; then
        # An in-tree crate ships no license file of its own: the toolchain's texts of its license's ids.
        for id in $(license_ids "$license" | sort -u); do
          f="third_party/rust-toolchain/share/doc/rustc/licenses/$id.txt"
          [ -f "$f" ] || die "licenses: no text $f for $name's license $license"
          files="$files $f"
        done
      fi ;;
    *)
      for r in README.chromium README.v8; do [ -f "$dir/$r" ] && { readme="$dir/$r"; break; }; done
      name=$(license_field "$readme" Name); version=$(license_field "$readme" Version); revision=$(license_field "$readme" Revision)
      license=$(license_field "$readme" License); files=$(license_field "$readme" "License File" | tr ',' ' ')
      [ -n "$name" ] || name="$dir"
      case "$version" in ''|N/A|0) version="" ;; esac
      case "$revision" in ''|N/A|DEPS) revision="" ;; esac
      [ -n "$version" ] || version="$revision"
      [ -n "$version" ] || version=$(license_checkout_commit "$dir")
      [ -n "$version" ] || version="-"
      if [ -z "$files" ]; then
        for f in LICENSE LICENSE.TXT LICENSE.txt src/LICENSE.TXT src/LICENSE COPYING; do [ -f "$dir/$f" ] && { files="$dir/$f"; break; }; done
      else
        # (Patterns in both parentheses: macOS's own bash, 3.2, ends $( at the first single one.)
        files=$(for f in $files; do case "$f" in (//*) echo "${f#//}" ;; (*) echo "$dir/$f" ;; esac; done | tr '\n' ' ')
      fi
      [ -n "$license" ] || license="-" ;;
  esac
  printf 'component %s\nname %s\nversion %s\nlicense %s\nhow %s\n' "$dir" "$name" "$version" "$license" "$how"
  [ -n "${files// /}" ] || printf 'license-file -\n'
  for f in $files; do
    [ -f "$f" ] || die "licenses: $dir's license file $f does not exist"
    printf 'license-file %s %s\n' "$f" "$($SHA256 "$f" | cut -c1-64)"
    printf '%s\n' "$f" >> "$files_list"
  done
  echo
}

step_licenses() {
  check_stop licenses
  cd "$V8"
  local out_file="${LICENSES_OUT:-$V8/$OUT/LICENSES.txt}" work n=0 graphs="" made=() args=() a d how
  work=$(mktemp -d)
  : > "$work/graphs"
  if [ -f "$OUT/build.ninja" ]; then
    # This build's own graph.
    graphs="$OUT"
    printf 'graph %s %s\n' "$($SHA256 "$OUT/args.gn" | cut -c1-12)" "$(grep -E '^(target_os|target_cpu) ' "$OUT/args.gn" | tr '\n' ' ' | sed 's/ *$//')" >> "$work/graphs"
  elif [ -z "${LICENSE_ARGS:-}" ]; then
    for a in "$OUT/args.gn" "$DEST/args.gn"; do [ -s "$a" ] && { args+=("$a"); break; }; done
  fi
  for a in ${LICENSE_ARGS:-}; do args+=("$a"); done
  for a in ${args[@]+"${args[@]}"}; do
    [ -s "$a" ] || die "licenses: no arguments file $a"
    n=$((n + 1)); d="out/licenses-$n"; rm -rf "$d"; mkdir -p "$d"; made+=("$d")
    # The sysroot picks the headers a compile reads, not a target's deps, and a host describing another
    # CPU's graph may not hold that CPU's sysroot (GN asserts it exists): none for the description.
    { grep -v -e '^#' -e '^use_sysroot' "$a"; [ "$HOST_OS" != linux ] || echo "use_sysroot = false"; } > "$d/args.gn"
    "buildtools/$GN_DIR/gn" gen "$d" > "$work/gn-gen-$n.txt" 2>&1 || { cat "$work/gn-gen-$n.txt"; die "licenses: gn gen $d (from $a) failed"; }
    graphs="$graphs $d"
    printf 'graph %s %s\n' "$($SHA256 "$a" | cut -c1-12)" "$(grep -E '^(target_os|target_cpu) ' "$a" | tr '\n' ' ' | sed 's/ *$//')" >> "$work/graphs"
  done
  [ -n "${graphs// /}" ] || die "licenses: no GN graph: no $OUT/build.ninja, no args.gn in $OUT or $DEST, no LICENSE_ARGS"
  local links="${LICENSE_LINK_INPUTS:-}"
  if [ -z "$links" ]; then
    for a in "$OUT/d8-link-inputs.txt" "$DEST/d8-link-inputs.txt"; do [ -s "$a" ] && { links="$a"; break; }; done
  fi
  [ -n "$links" ] || die "licenses: no d8-link-inputs.txt (step rust writes it) in $OUT or $DEST, and no LICENSE_LINK_INPUTS"
  for a in $links; do [ -s "$a" ] || die "licenses: no link inputs $a"; printf 'link %s %s\n' "$($SHA256 "$a" | cut -c1-12)" "$(grep -c '' "$a") inputs" >> "$work/graphs"; done
  { for d in $graphs; do license_graph "$d"; done; license_linked $links; } | sort -u > "$work/found"
  # Each component once: reached by the link first, then as a GN source, then as a GN dep.
  awk '{ r = ($2 == "linked" ? 3 : $2 == "gn-source" ? 2 : 1); if (r > rank[$1]) { rank[$1] = r; how[$1] = $2 } } END { for (c in how) print c, how[c] }' "$work/found" | sort > "$work/components"
  {
    echo "# V8's license manifest: what the static archives Crane links bundle - each component, its version, its"
    echo "# license and the full text of its license files. Written by scripts/build-v8.sh licenses (GitHub #493;"
    echo "# that step's header says how it knows); tests/release/notices_test.zig holds THIRD_PARTY_NOTICES.md to it."
    echo "# A V8 update writes it again and copies it to tools/release/engine_licenses.txt."
    echo "v8 $V8_TAG $(git rev-parse HEAD)"
    sort -u "$work/graphs"
    echo
    license_record . linked "$work/files"
    while read -r d how; do license_record "$d" "$how" "$work/files"; done < "$work/components"
    sort -u "$work/files" | while read -r f; do printf '%s %s\n' "$($SHA256 "$f" | cut -c1-64)" "$f"; done | sort -k1,1 -u | while read -r sum f; do
      printf 'text %s %s\n' "$sum" "$f"
      # Each line "| <line>" ("|" for an empty one), trailing white space off; a file whose last line has no
      # newline still ends its own line.
      awk '{ sub(/[[:space:]]+$/, ""); print ($0 == "" ? "|" : "| " $0) }' "$f"
      printf 'end\n\n'
    done
  } > "$work/LICENSES.txt"
  mkdir -p "$(dirname "$out_file")"
  mv "$work/LICENSES.txt" "$out_file"
  for d in ${made[@]+"${made[@]}"}; do rm -rf "$d"; done
  rm -rf "$work"
  log "licenses: $(grep -c '^component ' "$out_file") components, $(grep -c '^text ' "$out_file") license texts -> $out_file"
}

# V8's public headers, in the new directory $1, with those that the build makes: the defines it was built with (v8-gn.h), and the
# DevTools protocol's types that v8-inspector-protocol.h names (inspector/{Debugger,Runtime,Schema}.h), of which
# V8InspectorSession::wrapObject returns one.
install_headers() {
  cp -R include "$1"
  cp -R "$OUT/gen/include/." "$1/"
  local f
  for f in v8-gn.h inspector/Debugger.h inspector/Runtime.h inspector/Schema.h; do [ -s "$1/$f" ] || die "the install lacks include/$f"; done
}

# An archive says the same whichever machine made it, and nothing of that machine: a published one is for everybody. A path
# in it begins at its own root or, in d8-link-inputs.txt, at V8's checkout.
installed_flags() {
  sed -e "s#^$V8/third_party/libc++/src/include\$#libcxx/include#" \
      -e "s#^$V8/third_party/libc++abi/src/include\$#libcxx/abi-include#" \
      -e "s#^$V8/buildtools/third_party/libc++\$#libcxx/config#" "$OUT/libcxx-flags.txt"
}
names_no_machine() {
  local named; named=$(grep -rlF -e "$V8_ROOT/" -e "$HOME/" "$1" || true)
  [ -z "$named" ] || die "install: these files name a path of this machine: $(echo "$named" | tr '\n' ' ')"
}

step_install() {
  check_stop install
  if [ "$V8_LINK" = dynamic ]; then
    # Dynamic build installs atomically into $DEST/out/dynamic/ without touching out/static/.
    local DYN_FINAL="$DEST/out/dynamic" DYN_NEW="$DEST/out/dynamic.new"
    rm -rf "$DYN_NEW"
    mkdir -p "$DEST/out" "$DYN_NEW/libcxx"
    cd "$V8"
    # Copy all component shared libraries produced in $OUT (direct and transitive).
    local f
    for f in "$OUT"/lib*."$SHARED_EXT" "$OUT"/lib*."$SHARED_EXT".*; do
      [ -e "$f" ] || continue
      cp -P "$f" "$DYN_NEW/"
    done
    local lib
    for lib in $(dynamic_libs); do
      [ -f "$DYN_NEW/$lib" ] || die "dynamic install missing $lib"
    done
    install_headers "$DYN_NEW/include"
    cp -R third_party/libc++/src/include "$DYN_NEW/libcxx/include"
    cp -R third_party/libc++abi/src/include "$DYN_NEW/libcxx/abi-include"
    mkdir -p "$DYN_NEW/libcxx/config"
    cp buildtools/third_party/libc++/__config_site buildtools/third_party/libc++/__assertion_handler "$DYN_NEW/libcxx/config/"
    installed_flags > "$DYN_NEW/libcxx/flags.txt"
    install_icu_headers "$DYN_NEW/icu/include"
    cp "$OUT/icu-flags.txt" "$DYN_NEW/icu/flags.txt"
    cp "$OUT/args.gn" "$DYN_NEW/args.gn"
    tail -40 "$OUT/ninja.log.txt" > "$DYN_NEW/ninja-tail.txt"
    cp "$OUT/rust.txt" "$OUT/smoke.txt" "$OUT/system-libs.txt" "$OUT/d8-smoke.txt" "$DYN_NEW/"
    sed "s# $V8/# #" "$OUT/d8-link-inputs.txt" > "$DYN_NEW/d8-link-inputs.txt"
    {
      echo "V8 $V8_TAG ($(git rev-parse HEAD)) dynamic component build for $HOST_OS $TARGET_CPU, built $(date -u +%FT%TZ) on $(uname -s) $(uname -m) by scripts/build-v8.sh --dynamic"
      echo "ICU: $(icu_major) (third_party/icu at this tag's DEPS, $(git -C third_party/icu rev-parse --short=12 HEAD 2> /dev/null || echo '?')); data linked in (icu_use_data_file = false)"
      echo "clang: $("$LLVM/bin/clang" --version | head -1)"
      echo "rustc: $("$V8/third_party/rust-toolchain/bin/rustc" --version)"
      echo "libc++: Chromium's (third_party/libc++ at this tag's DEPS, std::__Cr, hardened); $(dynamic_libcxx_name)"
      patches_say
      [ "$HOST_OS" != mac ] || echo "SDK: macOS $(xcrun --sdk macosx --show-sdk-version)"
      [ -z "${PROVENANCE_NOTE:-}" ] || echo "$PROVENANCE_NOTE"
    } > "$DYN_NEW/PROVENANCE"
    names_no_machine "$DYN_NEW"
    ( cd "$DYN_NEW" && find . -type f ! -name SHA256SUMS | LC_ALL=C sort | xargs $SHA256 > SHA256SUMS && $SHA256 -c SHA256SUMS > /dev/null ) \
      || die "the new dynamic install's SHA256SUMS does not check"
    if [ -e "$DYN_FINAL" ]; then
      local kept
      kept="$DYN_FINAL.SHA256SUMS.replaced-$(date -u +%Y%m%dT%H%M%SZ)"
      [ ! -s "$DYN_FINAL/SHA256SUMS" ] || cp -p "$DYN_FINAL/SHA256SUMS" "$kept"
      log "install (dynamic): replacing $DYN_FINAL (its SHA256SUMS kept as $kept)"
      rm -rf "$DYN_FINAL"
    fi
    mv "$DYN_NEW" "$DYN_FINAL"
    log "installed dynamic V8 to $DYN_FINAL ($(du -sh "$DYN_FINAL" | cut -f1)); SHA256SUMS sha256 $($SHA256 "$DYN_FINAL/SHA256SUMS" | cut -c1-64)"
    return
  fi
  # Built beside the installed one, checked, then swapped in: a pinned artifact is never rewritten in place.
  local FINAL="$DEST" DEST="$DEST.new"
  rm -rf "$DEST"
  mkdir -p "$DEST/out/static/obj" "$DEST/libcxx"
  cd "$V8"
  cp $(for a in $(archives); do echo "$OUT/obj/$a"; done) "$DEST/out/static/obj/"
  [ ! -s "$OUT/checks.tsv" ] || cp "$OUT/checks.tsv" "$DEST/checks.tsv"
  install_headers "$DEST/include"
  # Chromium's libc++ for consumers: its headers and the flags, their paths from the archive's own root.
  cp -R third_party/libc++/src/include "$DEST/libcxx/include"
  cp -R third_party/libc++abi/src/include "$DEST/libcxx/abi-include"
  mkdir -p "$DEST/libcxx/config"
  cp buildtools/third_party/libc++/__config_site buildtools/third_party/libc++/__assertion_handler "$DEST/libcxx/config/"
  installed_flags > "$DEST/libcxx/flags.txt"
  # ICU for consumers: its public headers and the defines GN compiles them with (the header, "ICU").
  install_icu_headers "$DEST/icu/include"
  cp "$OUT/icu-flags.txt" "$DEST/icu/flags.txt"
  cp "$OUT/args.gn" "$DEST/args.gn"
  tail -40 "$OUT/ninja.log.txt" > "$DEST/ninja-tail.txt"
  cp "$OUT/rust.txt" "$OUT/smoke.txt" "$OUT/system-libs.txt" "$OUT/d8-smoke.txt" "$DEST/"
  sed "s# $V8/# #" "$OUT/d8-link-inputs.txt" > "$DEST/d8-link-inputs.txt"
  [ -s "$OUT/LICENSES.txt" ] || die "install: no $OUT/LICENSES.txt: run step licenses first (THIRD_PARTY_NOTICES.md is held to it)"
  cp "$OUT/LICENSES.txt" "$DEST/"
  mkdir "$DEST/patches"; patches | while IFS= read -r f; do cp "$f" "$DEST/patches/"; done
  {
    echo "V8 $V8_TAG ($(git rev-parse HEAD)) for $HOST_OS $TARGET_CPU, built $(date -u +%FT%TZ) on $(uname -s) $(uname -m) by scripts/build-v8.sh"
    echo "ICU: $(icu_major) (third_party/icu at this tag's DEPS, $(git -C third_party/icu rev-parse --short=12 HEAD 2> /dev/null || echo '?')); data linked in (icu_use_data_file = false, $(wc -c < third_party/icu/common/icudtl.dat | tr -d ' ') bytes of common/icudtl.dat)"
    echo "clang: $("$LLVM/bin/clang" --version | head -1)"
    echo "rustc: $("$V8/third_party/rust-toolchain/bin/rustc" --version)"
    echo "libc++: Chromium's (third_party/libc++ at this tag's DEPS, std::__Cr, hardened); libc++_chromium.a"
    if [ "$V8_PROFILE" = none ]; then echo "profiles: none"
    else echo "profile of V8's builtins: $BUILTINS_PROFILE_URL (SHA-256 $BUILTINS_PROFILE_SHA256)"; fi
    [ "$V8_PROFILE" != published ] || echo "profile of the C++: $CXX_PROFILE_URL/$CXX_PROFILE (SHA-256 $CXX_PROFILE_SHA256), its names as a checkout of V8 alone has them"
    [ "$V8_THINLTO" = 0 ] || echo "link-time optimization: ThinLTO, in a link of V8 alone"
    patches_say
    [ "$HOST_OS" != mac ] || echo "SDK: macOS $(xcrun --sdk macosx --show-sdk-version)"
    if [ "$HOST_OS" = linux ]; then
      echo "sysroot: Chromium's Debian Bullseye ($(sed -n 's/^use_sysroot = //p' "$OUT/args.gn" | head -1)); glibc floor $LINUX_GLIBC_FLOOR, the smoke linked at -target <arch>-linux-gnu.$LINUX_GLIBC_FLOOR"
      echo "relocations: RELA - every compile ran with CCC_OVERRIDE_OPTIONS='$CCC_OVERRIDE_OPTIONS', deleting the"
      echo "  -Wa,--crel,--allow-experimental-crel Chromium adds for Linux+lld (build/config/compiler/BUILD.gn:673-679):"
      echo "  Zig 0.17's self-hosted ELF linker does not apply SHT_CREL relocations (scripts/build-v8.sh ELF RELOCATIONS)"
    fi
    [ -z "${PROVENANCE_NOTE:-}" ] || echo "$PROVENANCE_NOTE"
    [ ! -e "$FINAL/PROVENANCE" ] || echo "replaces: $(head -1 "$FINAL/PROVENANCE") (its SHA256SUMS kept beside: $(basename "$FINAL").SHA256SUMS.replaced-<UTC>)"
  } > "$DEST/PROVENANCE"
  names_no_machine "$DEST"
  ( cd "$DEST" && find . -type f ! -name SHA256SUMS | LC_ALL=C sort | xargs $SHA256 > SHA256SUMS && $SHA256 -c SHA256SUMS > /dev/null ) \
    || die "the new install's SHA256SUMS does not check"
  if [ -e "$FINAL" ]; then
    local kept
    kept="$FINAL.SHA256SUMS.replaced-$(date -u +%Y%m%dT%H%M%SZ)"
    [ ! -s "$FINAL/SHA256SUMS" ] || cp -p "$FINAL/SHA256SUMS" "$kept"
    log "install: replacing $FINAL (its SHA256SUMS kept as $kept)"
    rm -rf "$FINAL"
  fi
  mv "$DEST" "$FINAL"
  DEST=$FINAL
  log "installed to $DEST ($(du -sh "$DEST" | cut -f1)); SHA256SUMS sha256 $($SHA256 "$DEST/SHA256SUMS" | cut -c1-64); archives: $(cd "$DEST/out/static/obj" && ls -la $(archives) | awk '{printf "%s %s; ", $NF, $5}')"
}

step_tarball() {
  check_stop tarball
  mkdir -p "$TARBALL_OUT"
  local archive="$TARBALL_OUT/crane-v8-$INSTALL_NAME-$V8_LINK-$HOST_OS-$TARGET_CPU.tar.gz"
  # A tarball says who owned each file, by name: nobody ("names_no_machine").
  local nobody=(--owner=0 --group=0 --numeric-owner)
  [ "$HOST_OS" != mac ] || { export COPYFILE_DISABLE=1; nobody=(--no-mac-metadata --no-xattrs --uid 0 --gid 0 --uname '' --gname ''); }
  if [ "$V8_LINK" = dynamic ]; then
    [ -s "$DEST/out/dynamic/SHA256SUMS" ] || die "dynamic build not installed at $DEST/out/dynamic; run 'install' first"
    tar "${nobody[@]}" -C "$DEST" -czf "$archive" out/dynamic
  else
    [ -s "$DEST/SHA256SUMS" ] || die "static build not installed at $DEST; run 'install' first"
    local items=() f
    for f in out/static include libcxx icu patches system-libs.txt args.gn checks.tsv LICENSES.txt PROVENANCE SHA256SUMS; do
      [ -e "$DEST/$f" ] && items+=("$f")
    done
    tar "${nobody[@]}" -C "$DEST" -czf "$archive" "${items[@]}"
  fi
  ( cd "$TARBALL_OUT" && $SHA256 "$(basename "$archive")" > "$(basename "$archive").sha256" )
  log "tarball: $archive ($(du -sh "$archive" | cut -f1)); sha256 $(cat "$archive.sha256")"
}

step_clean() {
  check_stop clean
  if [ "$V8_LINK" = dynamic ]; then
    [ -s "$DEST/out/dynamic/SHA256SUMS" ] || die "dynamic build not installed yet; refusing to delete the build directory"
  else
    [ -s "$DEST/SHA256SUMS" ] || die "not installed yet; refusing to delete the build directory"
  fi
  log "clean: $V8/$OUT ($(du -sh "$V8/$OUT" | cut -f1)); the checkout stays ($(du -sh "$V8_ROOT" | cut -f1) before)"
  rm -rf "${V8:?}/${OUT:?}"
  log "clean: checkout now $(du -sh "$V8_ROOT" | cut -f1); free $(df -Ph "$V8_ROOT" | awk 'NR == 2 {print $4}')"
}

[ "${#STEPS[@]}" -gt 0 ] || { sed -n '2,49p' "$0"; exit 2; }
mkdir -p "$V8_ROOT"
echo "$$ $0 $*" > "$PIDFILE"
for step in "${STEPS[@]}"; do
  case "$step" in
    all) for s in deps checkout profile build rust verify smoke licenses install; do "step_$s"; done ;;
    deps|checkout|profile|build|verify|rust|smoke|licenses|install|tarball|clean) "step_$step" ;;
    failed-check) step_failed_check ;;
    *) die "unknown step: $step" ;;
  esac
done
rm -f "$PIDFILE"
log "done: $*"
