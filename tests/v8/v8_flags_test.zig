//! V8 flags: what belongs to snapshot generation and what belongs to running.
//!
//! Until now one flag string was used for both, and it was the generation one.
//! `--predictable` and `--hash-seed=0` exist to make snapshot BUILDING
//! deterministic; applying them to every running browser had three costs, and
//! M3 in the migration plan names all of them:
//!
//!   * `--predictable` implies `single_threaded_gc` and negates
//!     `concurrent_recompilation`, `lazy_compile_dispatcher`, the parallel compile
//!     tasks, background maglev, `concurrent_sparkplug` and `memory_reducer`
//!     (this V8 checkout, `flag-definitions.h:3866-3881`). V8's own parallelism
//!     was off, so every "single-threaded Crane" measurement was against a
//!     hobbled engine.
//!   * it pins `random_seed` to 12347, making `Math.random()` repeat across runs -
//!     observable to content, and not something a page can be expected to tolerate.
//!   * `--hash-seed=0` removes hash-flooding protection.
//!
//! Loading a snapshot does not need either. V8 reports this build's snapshot as
//! rehashable (`v8_Snapshot_CanBeRehashed` prints `true` during generation), which
//! is V8 saying the blob tolerates a different hash seed at load time. And if that
//! ever stopped being true, loading fails with V8's own rehashability assertion -
//! a named, immediate failure rather than a quiet misbehaviour.
//!
//! These are string-level tests. They cannot prove V8 honours a flag, but they can
//! prove the two sets have not been silently merged back together, which is the
//! regression that would undo this without anyone noticing.

const std = @import("std");
const v8 = @import("v8");
const loader = v8.snapshot_loader;

test "the runtime flag set does not carry generation-time determinism knobs" {
    // The whole point. If either of these reappears here, every browser this
    // library starts loses V8's parallelism and gets a deterministic Math.random().
    try std.testing.expect(std.mem.indexOf(u8, loader.RUNTIME_V8_FLAGS, "--predictable") == null);
    try std.testing.expect(std.mem.indexOf(u8, loader.RUNTIME_V8_FLAGS, "--hash-seed") == null);
}

test "snapshot generation still gets both determinism flags" {
    // Dropping them from generation would be the opposite error: snapshots would
    // stop being reproducible, and the rehashability contract this relies on is
    // only meaningful because the blob was built deterministically.
    try std.testing.expect(std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, "--predictable") != null);
    try std.testing.expect(std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, "--hash-seed=0") != null);
}

test "every runtime flag is also present at generation" {
    // Generation must be a superset. A flag that changes V8's behaviour at runtime
    // but not while building the snapshot produces a blob built against different
    // semantics than the one loading it - the exact mismatch class that makes
    // snapshot bugs so hard to localise.
    var it = std.mem.tokenizeScalar(u8, loader.RUNTIME_V8_FLAGS, ' ');
    while (it.next()) |flag| {
        if (std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, flag) == null) {
            std.log.err("runtime flag '{s}' is missing from SNAPSHOT_V8_FLAGS", .{flag});
            return error.RuntimeFlagMissingFromSnapshotFlags;
        }
    }
}

test "ShadowRealm stays on in both sets" {
    // It is a language feature the interfaces depend on, not a determinism knob,
    // so it belongs to the runtime set - and therefore to both.
    try std.testing.expect(std.mem.indexOf(u8, loader.RUNTIME_V8_FLAGS, "--harmony-shadow-realm") != null);
    try std.testing.expect(std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, "--harmony-shadow-realm") != null);
}

test "jitless, when built in, appears in both sets" {
    // It must be identical across generation and loading: a snapshot built by a
    // JIT-capable V8 and loaded by a jitless one is a different engine
    // configuration, and on iOS the jitless half is not optional - the platform
    // gives third-party apps no W^X exception, so a JIT-generating V8 gets the
    // process killed.
    const runtime_has = std.mem.indexOf(u8, loader.RUNTIME_V8_FLAGS, "--jitless") != null;
    const snapshot_has = std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, "--jitless") != null;
    try std.testing.expectEqual(runtime_has, snapshot_has);
}

test "V8 starts with its compilation cache, at generation and at run time" {
    // It ran without from the user's ruling of 2026-11-11 until 16.0, whose cache goes by the function that asks for a text to be
    // compiled as well (snapshot_loader.zig RUNTIME_V8_FLAGS; tests/v8/page_realm_operations_test.zig holds what the flag was for).
    if (std.mem.indexOf(u8, loader.measurement_v8_flags, "compilation-cache") != null) return error.SkipZigTest;
    try std.testing.expect(std.mem.indexOf(u8, loader.RUNTIME_V8_FLAGS, "compilation-cache") == null);
    try std.testing.expect(std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, "compilation-cache") == null);
}

test "V8 holds WeakRef and FinalizationRegistry targets strongly in a young-generation collection, at generation and at run time" {
    // The integrator's ruling, 2026-11-13 (lane wr1 b11; snapshot_loader.zig
    // RUNTIME_V8_FLAGS has the evidence): V8 15.7 drops an unmodified API
    // object that is only a FinalizationRegistry target in a scavenge, so the
    // registry's callback ran for a node still in its document. Firefox,
    // WebKit and ECMA-262's liveness rule keep it; Chrome 157 does not. The
    // behaviour itself is pinned by tests/v8/wr8_young_generation_test.zig.
    try std.testing.expect(std.mem.indexOf(u8, loader.RUNTIME_V8_FLAGS, "--no-handle-weak-ref-weakly-in-minor-gc") != null);
    try std.testing.expect(std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, "--no-handle-weak-ref-weakly-in-minor-gc") != null);
}

test "V8 lets go of the wrappers a young collection drops on the agent's thread alone, at generation and at run time" {
    // [ruling node650-59] (GitHub #650; snapshot_loader.zig RUNTIME_V8_FLAGS has the figures): V8's workers would ask
    // Crane's handler for each, which must answer no, and the agent's thread would go through them again. That the question
    // is not asked: tests/v8/wr10_young_drop_thread_test.zig.
    try std.testing.expect(std.mem.indexOf(u8, loader.RUNTIME_V8_FLAGS, "--no-parallel-reclaim-unmodified-wrappers") != null);
    try std.testing.expect(std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, "--no-parallel-reclaim-unmodified-wrappers") != null);
}

test "V8 makes the objects of compiled code on the agent's thread alone, at generation and at run time" {
    // GitHub #1231 (snapshot_loader.zig RUNTIME_V8_FLAGS has the reasons): from a thread of its compilers, V8 calls the callback of
    // an agent's memory limit, or ends the process. That it does not: tests/v8/oom418_memory_limit_test.zig.
    for ([_][]const u8{ "--no-maglev-build-code-on-background", "--no-maglev-deopt-data-on-background", "--no-concurrent-sparkplug" }) |flag| {
        try std.testing.expect(std.mem.indexOf(u8, loader.RUNTIME_V8_FLAGS, flag) != null);
        try std.testing.expect(std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, flag) != null);
    }
}

test "V8 posts the task of a young collection at the start of each round, at generation and at run time" {
    // GitHub #1382 (snapshot_loader.zig RUNTIME_V8_FLAGS has the reasons): the adapter keeps the task and says when it runs. That it does:
    // tests/v8/node650_young_rounds_test.zig.
    try std.testing.expect(std.mem.indexOf(u8, loader.RUNTIME_V8_FLAGS, "--minor-gc-task-trigger=0") != null);
    try std.testing.expect(std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, "--minor-gc-task-trigger=0") != null);
}

test "a default build starts V8 with the product's flags only; -Dv8-extra-flags is the measurement route" {
    // Lane v8up b5: measuring V8's collector (young-generation size,
    // --trace-gc cadence) needs V8 flags in a console and a gc_bench, and V8
    // freezes its flags when it starts. The route is a BUILD option, as
    // Chromium's is a command-line switch a developer passes (--js-flags,
    // gin/v8_initializer.cc): -Dv8-extra-flags="<flags>" appends them to both
    // sets. It is never an environment variable the product reads, and a
    // default build - this test's - carries nothing from it.
    try std.testing.expect(@hasDecl(loader, "measurement_v8_flags"));
    const extra: []const u8 = if (@hasDecl(loader, "measurement_v8_flags")) loader.measurement_v8_flags else "";
    if (extra.len != 0) {
        // A measurement build: its flags are last in both sets, verbatim.
        try std.testing.expect(std.mem.endsWith(u8, loader.RUNTIME_V8_FLAGS, extra));
        try std.testing.expect(std.mem.endsWith(u8, loader.SNAPSHOT_V8_FLAGS, extra));
        return error.SkipZigTest; // the default is pinned by the default build
    }
    // A build given -Dv8-memory-pool-timeout-s carries that option's one flag
    // (v8up_memory_pool_option_test.zig holds it to exactly that); it is not
    // the default build this allowlist pins.
    if (v8.memory_pool.flag.len != 0) return error.SkipZigTest;
    // Nor is one that is given another ceiling for its heaps than the default's (node650_heap_growth_option_test.zig).
    if (v8.heap_growth.requested_ceiling != null) return error.SkipZigTest;
    // An allowlist: a flag that reaches the product's set from anywhere else
    // fails here by name.
    var it = std.mem.tokenizeScalar(u8, loader.RUNTIME_V8_FLAGS, ' ');
    while (it.next()) |flag| {
        const known = for ([_][]const u8{ "--harmony-shadow-realm", "--no-handle-weak-ref-weakly-in-minor-gc", "--no-parallel-reclaim-unmodified-wrappers", "--max-valid-polymorphic-map-count=10", "--no-maglev-build-code-on-background", "--no-maglev-deopt-data-on-background", "--no-concurrent-sparkplug", "--sqrt-allocation-limits-max-growing-factor=2.00", "--scavenger-fast-growth", "--minor-gc-task-trigger=0", "--jitless" }) |product| {
            if (std.mem.eql(u8, flag, product)) break true;
        } else false;
        if (!known) {
            std.log.err("a default build starts V8 with '{s}', which is not one of the product's flags", .{flag});
            return error.UnexpectedRuntimeFlag;
        }
    }
}

test "a default build collects where there is no room, and nowhere else" {
    // -Dv8-collect-young and -Dv8-collect-full build an adapter that collects
    // at one in so many of the places where it asks V8 for memory
    // (src/runtime/engines/v8/collects.h, GitHub #1645). It finds bugs and is
    // slower by far: nothing that ships, is timed or passes a gate has it. A
    // run of the suites with one of the options fails this test alone.
    try std.testing.expect(!loader.collects_where_it_allocates);
}

test "neither set is empty or ends in a stray separator" {
    // `SNAPSHOT_V8_FLAGS` is built by concatenating two strings with a space. A
    // trailing or doubled separator is the kind of thing V8 accepts silently while
    // a reader assumes it parsed something.
    try std.testing.expect(loader.RUNTIME_V8_FLAGS.len > 0);
    try std.testing.expect(loader.SNAPSHOT_V8_FLAGS.len > 0);
    try std.testing.expect(!std.mem.endsWith(u8, loader.SNAPSHOT_V8_FLAGS, " "));
    try std.testing.expect(!std.mem.startsWith(u8, loader.SNAPSHOT_V8_FLAGS, " "));
    try std.testing.expect(std.mem.indexOf(u8, loader.SNAPSHOT_V8_FLAGS, "  ") == null);
}

test "no flag V8 15.7 retired is set: SetFlagsFromString stops at the first flag it does not know" {
    // V8 15.7.112.43 shipped Float16Array, Wasm memory64, exnref and JSPI and
    // deleted their flags (src/flags/feature-flags.h, wasm-feature-flags.h at
    // the tag). An unknown flag makes FlagList::SetFlagsFromCommandLine print
    // "Error: unrecognized flag" and `break` (flags.cc:771): every flag after
    // it is dropped without a sign (lesson debugging-v8-stops-parsing-a-flag-
    // string-at-the-first-unknown-flag). The features themselves are on by
    // default now; the effect tests are in v8up_flag_effects_test.zig.
    for ([_][]const u8{ "--js-float16array", "--experimental-wasm-memory64", "--experimental-wasm-exnref", "--experimental-wasm-jspi" }) |retired| {
        if (std.mem.indexOf(u8, loader.RUNTIME_V8_FLAGS, retired) != null) {
            std.log.err("RUNTIME_V8_FLAGS still sets {s}, which V8 15.7 does not know", .{retired});
            return error.RetiredFlagSet;
        }
    }
}
