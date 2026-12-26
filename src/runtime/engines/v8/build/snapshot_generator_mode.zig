//! How the V8 snapshot generator is built: one fixed optimize mode, whatever
//! -Doptimize says, and no debug information. A helper of the V8 adapter's
//! build side (../engine_build.zig `addStartupData`, whose options are
//! -Dsnapshot-generator-optimize and -Dsnapshot-generator-strip).
//!
//! The generator (src/runtime/engines/v8/snapshot_generator.zig) is a
//! build-time tool that runs once per build and writes crane_snapshot.bin.
//! Every artifact that starts a Browser restores it - built into the WPT
//! runner, gc_bench, the console (GitHub #211) - whatever mode each of them
//! is built in: the blob is a function of the source, not of the
//! optimizer (V8 names each callback by its index in the external reference
//! table, and every registration takes the next index, repeats included -
//! docs/lessons/architecture-a-snapshot-s-external-reference-table-must-not-
//! depend-on-the-optimizer.md; its build stamp refuses a blob made against
//! another count). So the generator's own mode buys nothing but its build
//! time, and building it with -Doptimize made a ReleaseSafe build pay a
//! second optimized compile of Crane before anything could use the snapshot
//! (the user, 2026-11-04: a ReleaseSafe console "sat at compile exe
//! snapshot_generator safe native").
//!
//! Debug is the fixed mode (lane console3, chat2, 2026-11-04): its compile
//! took 3 min over a warm Debug cache against 16 min (13 GB) for a
//! ReleaseSafe one, and its run 0.20 s against 0.13 s. A default build (no
//! -Doptimize) already builds it in Debug, so the generator a warm Debug
//! cache holds is the one every mode uses, and its blob is the same whatever
//! -Doptimize says (6472fd2f..., over Debug and over ReleaseSafe modules,
//! and main's). It is also the precise one: a ReleaseSafe generator's blob
//! differs in 46,048 of its 2,645,688 bytes - same size, same 11,539-entry
//! reference table - because V8 names a callback the optimizer folded into
//! another (ICF) by the first index of their shared address
//! (external-reference-encoder.cc), where the Debug generator names every
//! callback by its own. `-Dsnapshot-generator-optimize` builds another for a
//! diagnosis.
//!
//! It has no debug information (lane nightly1, 2026-12-24). Every build that
//! makes a program or runs the tests compiles this one first, runs it once
//! and never again, and where LLVM compiles it - every Debug build but
//! x86-64 Linux's, which has Zig's own backend - most of the work was to
//! describe the program to a debugger that nobody starts. Its compile, in
//! seconds of processor time (x86-64 macOS: by the clock) and peak memory:
//!
//!                     with debug information      without
//!   arm64 Linux       861 s, 17 GB                105 s, 8.6 GB
//!   arm64 macOS       579 s, 14 GB                 82 s, 6.5 GB
//!   x86-64 macOS      395 s, 14 GB                 76 s, 6.2 GB
//!   x86-64 Linux       94 s, 4.3 GB               101 s, 2.5 GB
//!
//! The blob is the same byte for byte in both forms on each of the four:
//! V8 names a callback by its place in the table, and debug information
//! moves none. (arm64 Linux's is also the same whether arm64 builds it or
//! x86-64, which runs the generator under qemu.) What is lost is the line
//! numbers of a generator that fails; its log names the step that failed all
//! the same (../snapshot_generator_log.zig), and
//! -Dsnapshot-generator-strip=false brings the numbers back.
//!
//! A -Dsanitize-thread build runs this same generator, compiled without the
//! thread checker: what the checker would find in it, one thread that writes
//! one file, the tests find in their own programs. Its checked form took 19 GB
//! and 20 minutes there (GitHub #1751); it is compiled for
//! `check-startup-data` alone, which holds the two files to the same bytes, and
//! keeps its debug information, because a race report names lines.
//!
//! std-only, so the test step pins it (v8-build-snapshot_generator_mode:
//! the adapter's `facts.build_tests`).

const std = @import("std");

const Mode = std.builtin.OptimizeMode;

/// The generator's root module mode. `option`: -Dsnapshot-generator-optimize,
/// if given. -Doptimize does not enter into it.
pub fn snapshotGeneratorMode(option: ?Mode) Mode {
    return option orelse .Debug;
}

/// The C sanitizer the generator's root asks for: the C libraries it links
/// are -Doptimize's - Debug-built by default, with the full sanitizer - so a
/// ReleaseSafe generator over them links the full UBSan runtime they call
/// into (the WPT runner's rule, tests/wpt_runner/build_mode.zig
/// RunnerModes.sanitize_c). Null leaves Zig's default: full in Debug, which
/// keeps the default generator the one a warm cache already holds, and none
/// in the fast modes.
pub fn sanitizeC(mode: Mode) ?std.zig.SanitizeC {
    return switch (mode) {
        .ReleaseSafe => .full,
        .Debug, .ReleaseFast, .ReleaseSmall => null,
    };
}

/// Whether the generator is built without debug information. `option`:
/// -Dsnapshot-generator-strip, if given. `thread_checked`: it is the one that
/// `check-startup-data` compiles with the thread checker.
pub fn strips(option: ?bool, thread_checked: bool) bool {
    return option orelse !thread_checked;
}

const testing = std.testing;

test "the snapshot generator is a Debug build unless asked otherwise" {
    // Pins the DEFAULT: `zig build crane-release`, `zig build wpt-runner` and
    // `zig build test` all run the generator, with no option.
    try testing.expectEqual(Mode.Debug, snapshotGeneratorMode(null));
}

test "-Dsnapshot-generator-optimize builds another generator for a diagnosis" {
    try testing.expectEqual(Mode.ReleaseSafe, snapshotGeneratorMode(.ReleaseSafe));
    try testing.expectEqual(Mode.ReleaseFast, snapshotGeneratorMode(.ReleaseFast));
    try testing.expectEqual(Mode.Debug, snapshotGeneratorMode(.Debug));
}

test "a ReleaseSafe generator links the full UBSan runtime its Debug-built C libraries call; Debug keeps Zig's default" {
    // The first -Dsnapshot-generator-optimize=ReleaseSafe build missed
    // ___ubsan_handle_* from libbrotli at link time (lane console3,
    // 2026-11-04), as the first ReleaseSafe console had.
    try testing.expectEqual(@as(?std.zig.SanitizeC, .full), sanitizeC(.ReleaseSafe));
    try testing.expectEqual(@as(?std.zig.SanitizeC, null), sanitizeC(.Debug));
    try testing.expectEqual(@as(?std.zig.SanitizeC, null), sanitizeC(.ReleaseFast));
}

test "the snapshot generator is built without debug information unless asked otherwise" {
    // Pins the DEFAULT: every build that needs a snapshot compiles this
    // program first and runs it once, and nobody debugs it.
    try testing.expect(strips(null, false));
}

test "a thread-checked generator keeps its debug information: a race report names lines" {
    try testing.expect(!strips(null, true));
}

test "-Dsnapshot-generator-strip brings the debug information back, or leaves it out of a thread-checked generator too" {
    try testing.expect(!strips(false, false));
    try testing.expect(!strips(false, true));
    try testing.expect(strips(true, false));
    try testing.expect(strips(true, true));
}
