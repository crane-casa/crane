//! How the WPT runner is built: the optimize mode of each part of it.
//!
//! build.zig asks `runnerModes` and `zig build test` pins its answers here
//! (std-only, so the harness tests run it).
//!
//! A compilation has ONE LLVM pipeline, its root module's: Zig optimizes every
//! module it compiles at the root's level (Debug: none; any release mode: the
//! O3 pipeline), whatever mode a module was created with. What a module's own
//! mode still decides is its Zig semantics - `builtin.mode`, which Crane's
//! diagnostics key on, and safety - and the -O level and sanitizer of C/C++
//! sources attached to it. So the runner has three parts with a mode each.

const std = @import("std");

const Mode = std.builtin.OptimizeMode;

/// The allocator the runner's process allocates from.
pub const RunnerAllocator = enum {
    /// runner_allocator.Fast / Traced (std.heap.DebugAllocator, safety on):
    /// every leak and every double free reported, which the sweeps and the
    /// gates read. Every runner but the release runner.
    debug,
    /// The allocator a release build of Crane gives its host: libc's malloc,
    /// std.heap.c_allocator - what src/lib_exports.zig's createBrowser passes,
    /// thread-safe for the runner's worker and service-worker threads. No
    /// detection at all: the release runner is for timing only.
    production,
};

pub const RunnerModes = struct {
    /// The runner's root module (tests/wpt_runner/main.zig). It decides the
    /// LLVM pipeline for all of the runner's Zig, std's mode, and the -O level
    /// of the engine adapter's C++, which the root compiles.
    root: Mode,
    /// Crane's own modules in the runner's graph: their `builtin.mode`. They
    /// keep -Doptimize's, so a default runner keeps every Debug-only check
    /// (the refcount ledger, the isolate cleanup validation) while LLVM
    /// optimizes their code at the root's level.
    crane_modules: Mode,
    /// The C libraries the runner links: the platform kit's (its network,
    /// TLS, compression and HTTP/2 libraries, its image codecs).
    c_libraries: Mode,
    /// The C sanitizer for the engine adapter's C++ and the C libraries (the network library's own
    /// sources excepted: build.zig turns it off there in every mode). `.full`
    /// in the safe modes, as in Debug: the same checks as `.trap` (ReleaseSafe's
    /// default), but a failed one names the check and the source line and
    /// panics with a stack trace instead of dying on a bare SIGTRAP. Null
    /// leaves Zig's default (off in ReleaseFast and ReleaseSmall).
    sanitize_c: ?std.zig.SanitizeC,
    allocator: RunnerAllocator = .debug,
    /// The platform kit builds its C libraries as they ship
    /// (kit_build.LibrariesRequest.as_shipped, kit_build.expectedSanitizer):
    /// a library whose shipped build has a C sanitizer of its own takes it.
    kit_as_shipped: bool = false,
    /// The executable is optimized once more at link time, as one program
    /// (`linkTimeOptimization`): the release builds, no other.
    link_time_optimized: bool = false,
    /// Whether the engine's own header code, compiled into the engine
    /// adapter's C++, carries the C sanitizer's checks like the rest of that
    /// C++ (engine_build_protocol.zig `LinkRequest.engine_headers_checked`).
    /// The release builds leave them out, and nothing else does: the user's
    /// decision of 2026-12-21 (GitHub #748), for the release crane - which the
    /// performance suite times too - and the production WPT runner, and of
    /// 2026-12-22 for the library that ships (`releaseLibrary`). It covers
    /// the engine's header code alone. Crane's own C and C++ keeps every check
    /// in every build, and any other library built without its checks is a new
    /// decision for the user, as the one C library's was (`kit_as_shipped`). In a release
    /// build an empty handle that the engine's header code reads is then a
    /// fault at address 0, not a trap; the bug-finding build still names the
    /// check.
    engine_headers_checked: bool = true,
    /// The release crane as a quick build (`quickBuild`): it carries
    /// no debug information, and its modes file calls it one.
    quick: bool = false,
    /// Whether the engine adapter keeps the counts that only a test or the
    /// memory benchmark reads (engine_build_protocol.zig
    /// `LinkRequest.for_tests`, GitHub #650). The release builds do not: they
    /// are instructions of every wrapper that nothing in Crane as it ships
    /// reads. No check goes with them.
    engine_for_tests: bool = true,
    /// The optimizer is told how often each block of Crane's own code runs
    /// while pages do what pages do: the counted profile (GitHub #790,
    /// tools/release/counted_profile.zig). What ships has it, so the release
    /// crane does, and the production WPT runner, which is the release crane's
    /// build. A comparison of two builds has none on either side
    /// (`-Dcounted-profile=none`): a function that a change touches has lost
    /// its counts, and the change would be charged for them.
    counted_profile: bool = false,

    /// Whether the runner needs C libraries of its own. The shared graph's
    /// are built in `optimize` (-Doptimize's mode) at Zig's default sanitizer
    /// for it, so a runner whose C libraries differ in EITHER - their mode or
    /// the sanitizer they compile with - needs its own: under
    /// `-Doptimize=ReleaseSafe` the bug-finding runner's are ReleaseSafe like
    /// the shared graph's, but `.full`, not the shared graph's `.trap`.
    /// A build of the kit as shipped (`kit_as_shipped`) always has its own:
    /// the shared graph's never are, whatever its mode.
    pub fn ownCLibraries(self: RunnerModes, optimize: Mode) bool {
        return self.kit_as_shipped or self.c_libraries != optimize or
            effectiveSanitizeC(self.sanitize_c, self.c_libraries) != effectiveSanitizeC(null, optimize);
    }

    /// Whether the runner needs a module graph of its own: its C libraries
    /// differ from the shared graph's (`ownCLibraries`), or its Crane modules
    /// from the shared graph's (`optimize`, -Doptimize's mode).
    pub fn ownGraph(self: RunnerModes, optimize: Mode) bool {
        return self.ownCLibraries(optimize) or self.crane_modules != optimize;
    }

    /// Whether the build needs Zig's UBSan runtime (`needsUbsanRuntime`):
    /// the bug-finding run's does, the production run's - as the release
    /// crane's - does not.
    pub fn needsUbsanRuntime(self: RunnerModes) bool {
        return needsUbsanRuntimeFor(self.root, self.sanitize_c, self.c_libraries, self.sanitize_c);
    }

    /// How the linker optimizes a build's executable (its compile step's
    /// `lto`): Crane's Zig and the engine adapter's C++ - the root compiles
    /// both - as one program, so a call between them can be inlined (GitHub
    /// #746: 4% fewer instructions over the performance suite). The static
    /// libraries it links, the engine's and the kit's, are machine code
    /// already and stay as they are.
    ///
    /// `for_target` is what the toolchain can do for the build's target
    /// (kit_build.zig `linkTimeOptimization`, which says why where it is
    /// nothing).
    ///
    /// The release crane and the production WPT runner both take their `lto`
    /// from this, and build.zig holds them to it (`checkLinkTimeOptimization`):
    /// the runner that counts and the crane that ships never differ in it. No
    /// option of the build turns it off, so a crane's commit and target say
    /// it, and `crane.modes` does not.
    pub fn linkTimeOptimization(self: RunnerModes, for_target: ?std.zig.LtoMode) ?std.zig.LtoMode {
        return if (self.link_time_optimized) for_target else null;
    }
};

/// Whether a binary needs Zig's UBSan runtime: some C or C++ in it is
/// compiled with the full sanitizer, whose failed checks call
/// `__ubsan_handle_*` - its root's own (the engine adapter's C++ takes the root's
/// sanitizer), or the C libraries it links. `.trap` traps in place and calls
/// no handler, so a binary at `.trap` or off throughout needs none: the
/// production run and the release crane link none (docs/lessons/workflow-a-
/// release-root-over-debug-c-libraries-must-link-the-full-sanitizer-
/// runtime.md: the root's sanitizer and its C libraries' are one decision).
/// build.zig bundles the runtime for C libraries at `.full` (a root at
/// `.full` links it by itself), and holds every checked build to this.
pub fn needsUbsanRuntimeFor(root: Mode, root_sanitize_c: ?std.zig.SanitizeC, c_libraries: Mode, c_sanitize_c: ?std.zig.SanitizeC) bool {
    return effectiveSanitizeC(root_sanitize_c, root) == .full or effectiveSanitizeC(c_sanitize_c, c_libraries) == .full;
}

/// The C sanitizer a module compiles its C with: its own setting, or, when it
/// has none (null), Zig's default for its mode - the full runtime in Debug,
/// `.trap` in ReleaseSafe, none in the fast modes (Zig 0.17's
/// Package.Module: `.Debug => .full, .ReleaseSafe => .trap, else => .off`).
/// Two settings that compile the same C compare equal through this.
pub fn effectiveSanitizeC(sanitize_c: ?std.zig.SanitizeC, mode: Mode) std.zig.SanitizeC {
    return sanitize_c orelse switch (mode) {
        .debug => .full,
        .safe => .trap,
        .fast, .small => .off,
    };
}

/// One C library one build links - or the build's root, which compiles its
/// own C and C++ - as build.zig finds it once every graph is configured
/// (`checkCLibraries`).
pub const LinkedCLibrary = struct {
    /// The build that links it: its binary's name ("wpt_runner").
    build: []const u8,
    /// The library artifact's name, as its build named it, or "the root".
    library: []const u8,
    /// The artifact's identity (its address in the build graph): two builds
    /// that link one artifact give the same value.
    artifact: usize,
    /// What it is compiled with: its module's mode and C sanitizer (null:
    /// Zig's default for that mode).
    optimize: Mode,
    sanitize_c: ?std.zig.SanitizeC,
    /// What the build's modes say it must be compiled with.
    want_optimize: Mode,
    want_sanitize_c: ?std.zig.SanitizeC,
    /// Whether each of its functions and constants has a section of its own, and
    /// whether each must have one (kit_build.zig `inPieces`).
    in_pieces: bool = false,
    want_in_pieces: bool = false,
};

/// Whether one build links Zig's UBSan runtime, as build.zig finds it
/// (`bundle_ubsan_rt`, else Zig's default: a root at the full sanitizer links
/// it), and whether its modes need one (`needsUbsanRuntimeFor`).
pub const LinkedUbsanRuntime = struct {
    build: []const u8,
    links: bool,
    needs: bool,
};

/// How one build's executable is optimized at link time, as build.zig finds it
/// (its compile step's `lto`; null: Zig's default, none), and what its modes
/// say (`RunnerModes.linkTimeOptimization`).
pub const LinkedExecutable = struct {
    build: []const u8,
    has: ?std.zig.LtoMode,
    want: ?std.zig.LtoMode,
    /// Its link is a build step of its own, which compiles no Zig.
    link_apart: bool,
};

/// The executables whose link-time optimization is not their modes', and those
/// that have it from the process that compiled them: one line each, naming the
/// build. Returns how many.
///
/// The second kind works and costs memory: the compiler starts the linker as
/// its child and waits for it with everything the compile holds, 14 GB for a
/// program of Crane's size, so that every such build took 32 GB of its host for
/// eight minutes and more where 18 do (GitHub #970).
pub fn checkLinkTimeOptimization(w: *std.Io.Writer, executables: []const LinkedExecutable) std.Io.Writer.Error!usize {
    var problems: usize = 0;
    for (executables) |executable| {
        const has = executable.has orelse .none;
        const want = executable.want orelse .none;
        if (has != want) {
            try w.print("{s} is linked with link-time optimization {s}; its modes say {s}\n", .{ executable.build, @tagName(has), @tagName(want) });
            problems += 1;
        }
        if (has != .none and !executable.link_apart) {
            try w.print("{s} is optimized at its link by a child of the process that compiles it, which keeps the compile's memory until the link ends; build.zig's addProgram makes the link a step of its own\n", .{executable.build});
            problems += 1;
        }
    }
    return problems;
}

/// A module that a program got after build.zig's addProgram had read the
/// program's modules.
pub const LateModule = struct {
    build: []const u8,
    /// Its import name.
    module: []const u8,
};

/// The modules that came too late: one line each. Returns how many.
///
/// Zig keeps the graph it reads first of a program's modules
/// (`std.Build.Module.getGraph`), and a program whose link is a step of its own
/// is read when it is made. A module it imports after that is compiled into it
/// and in nobody's list of what to make first, so its generated file is not
/// there: the production WPT runner's options, and its build stopped with
/// "attempt to use null value" (GitHub #970).
pub fn checkLateModules(w: *std.Io.Writer, late: []const LateModule) std.Io.Writer.Error!usize {
    for (late) |module| try w.print("{s} got the module {s} after build.zig's addProgram had read its modules, so no step would make what it needs; import it before\n", .{ module.build, module.module });
    return late.len;
}

/// One of Crane's own modules in one build, as build.zig finds it: the mode it
/// is compiled in - its own, or its program's root's where it names none - and
/// the one the build's modes say (`RunnerModes.crane_modules`).
pub const BuiltModule = struct {
    build: []const u8,
    /// Its root file, as the build names it.
    module: []const u8,
    has: Mode,
    want: Mode,
};

/// The builds whose Crane modules are not in the mode their modes say: one line
/// each, with how many modules and the first of them. `modules` holds each
/// build's together. Returns how many builds.
///
/// A module that names no mode takes its root's, and nothing says so: the
/// bug-finding runner's were ReleaseSafe from the day it was made, while it
/// printed "Crane modules Debug", and no check Crane makes in Debug alone ever
/// ran in it (GitHub #940).
pub fn checkCraneModules(w: *std.Io.Writer, modules: []const BuiltModule) std.Io.Writer.Error!usize {
    var problems: usize = 0;
    var from: usize = 0;
    while (from < modules.len) {
        var to = from;
        var wrong: usize = 0;
        var first: ?BuiltModule = null;
        while (to < modules.len and std.mem.eql(u8, modules[to].build, modules[from].build)) : (to += 1) {
            if (modules[to].has == modules[to].want) continue;
            wrong += 1;
            if (first == null) first = modules[to];
        }
        if (first) |module| {
            try w.print("{s}: {d} of its {d} Crane modules are not in the mode its modes say: {s} is compiled {s}, not {s}\n", .{
                module.build, wrong, to - from, module.module, modeName(module.has), modeName(module.want),
            });
            problems += 1;
        }
        from = to;
    }
    return problems;
}

/// Whether one build's engine header code is compiled with the C sanitizer's
/// checks, as build.zig finds it (what the build asked when it linked the
/// engine, `Engine.linkRequest`; null: it links none), and what its modes say
/// (`RunnerModes.engine_headers_checked`).
pub const LinkedEngineHeaders = struct {
    build: []const u8,
    checked: ?bool,
    want_checked: bool,
};

/// The builds whose engine header code is not checked as their modes say: one
/// line each, naming the build. Returns how many.
pub fn checkEngineHeaders(w: *std.Io.Writer, builds: []const LinkedEngineHeaders) std.Io.Writer.Error!usize {
    var problems: usize = 0;
    for (builds) |linked| {
        const checked = linked.checked orelse {
            try w.print("{s} links no engine\n", .{linked.build});
            problems += 1;
            continue;
        };
        if (checked == linked.want_checked) continue;
        try w.print("{s} compiles the engine's header code {s} the C sanitizer's checks; its modes say {s}\n", .{
            linked.build,
            if (checked) "with" else "without",
            if (linked.want_checked) "with" else "without",
        });
        problems += 1;
    }
    return problems;
}

/// The check build.zig runs at the end of every configuration (lane
/// buildfix1, 2026-11-10). Zig memoizes a dependency by its arguments, so the
/// production and bug-finding graphs - both with ReleaseSafe C libraries -
/// got ONE TLS and ONE compression artifact, and each graph wrote its own C
/// sanitizer onto them: the bug-finding graph, configured second, won. Main's
/// release console then failed to link (ten `___ubsan_handle_*` undefined, all
/// from the TLS library), and generation 214's production runner was not the
/// shipped configuration: its TLS and compression libraries carried the full sanitizer,
/// and it linked the UBSan runtime for them. Nothing said so, because nothing
/// compared what a build links with what its modes say.
///
/// So, in both directions - a production build carries no `.full` C and no
/// UBSan runtime, a bug-finding build carries `.full` everywhere, the kit's
/// every C library included - for every checked build:
/// - every C library it links (`libraries`), and its root, is compiled in
///   the mode and with the sanitizer its modes say (compared as compiled:
///   `effectiveSanitizeC`);
/// - it links no two artifacts of one name (a shared artifact that each
///   graph adds its own library to, as the network library had two HTTP/2 ones);
/// - no artifact is linked by two builds whose modes for it differ: a shared
///   dependency instance, written per graph;
/// - a library whose link is to take what it needs and no more is in pieces
///   (`LinkedCLibrary.want_in_pieces`);
/// - it links Zig's UBSan runtime exactly when its modes need one
///   (`runtimes`).
/// Writes one line per problem, naming the build and the artifact, and
/// returns how many there were (0: the configuration passes).
pub fn checkCLibraries(w: *std.Io.Writer, libraries: []const LinkedCLibrary, runtimes: []const LinkedUbsanRuntime) std.Io.Writer.Error!usize {
    var problems: usize = 0;
    for (runtimes) |runtime| {
        if (runtime.links == runtime.needs) continue;
        if (runtime.links) {
            try w.print("{s} links Zig's UBSan runtime, but its modes compile nothing with the full C sanitizer\n", .{runtime.build});
        } else {
            try w.print("{s} links no UBSan runtime, but its modes compile C with the full sanitizer, which calls one\n", .{runtime.build});
        }
        problems += 1;
    }
    for (libraries, 0..) |lib, i| {
        const has = effectiveSanitizeC(lib.sanitize_c, lib.optimize);
        const want = effectiveSanitizeC(lib.want_sanitize_c, lib.want_optimize);
        if (lib.optimize != lib.want_optimize or has != want) {
            try w.print("{s}: {s} is compiled {s} with sanitize_c {s}; its modes say {s} with sanitize_c {s}\n", .{
                lib.build,                   lib.library,    modeName(lib.optimize), @tagName(has),
                modeName(lib.want_optimize), @tagName(want),
            });
            problems += 1;
        }
        if (lib.want_in_pieces and !lib.in_pieces) {
            try w.print("{s}: the functions and constants of {s} have no sections of their own, so its link keeps those that nothing uses and puts none of them in front\n", .{ lib.build, lib.library });
            problems += 1;
        }
        for (libraries[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier.build, lib.build)) {
                if (earlier.artifact != lib.artifact and std.mem.eql(u8, earlier.library, lib.library)) {
                    try w.print("{s} links two artifacts named {s}\n", .{ lib.build, lib.library });
                    problems += 1;
                }
            } else if (earlier.artifact == lib.artifact) {
                const earlier_want = effectiveSanitizeC(earlier.want_sanitize_c, earlier.want_optimize);
                if (earlier.want_optimize != lib.want_optimize or earlier_want != want) {
                    try w.print("{s} is one artifact that {s} ({s}, sanitize_c {s}) and {s} ({s}, sanitize_c {s}) both link: a dependency instance shared by two graphs\n", .{
                        lib.library,
                        earlier.build,
                        modeName(earlier.want_optimize),
                        @tagName(earlier_want),
                        lib.build,
                        modeName(lib.want_optimize),
                        @tagName(want),
                    });
                    problems += 1;
                }
            }
        }
    }
    return problems;
}

/// Which release build of Crane: `-Dwpt-runner-release` (ReleaseSafe, the
/// build every comparison's headline times) or `-Dwpt-runner-release-fast`
/// (ReleaseFast, the column beside it).
pub const Release = enum { safe, fast };

/// The runner (and the release crane, and gc_bench) as a release build of Crane
/// runs - every part in the release mode, so Crane's modules leave Debug and
/// its Debug-only checks (the refcount ledger, the isolate cleanup
/// validation) are gone; the C code at the mode's own sanitizer default; and
/// the production allocator. The build to time and measure beside a
/// browser's official release, never one to sweep or gate with: it reports
/// no leak and no double free.
///
/// - `.safe` (the user, 2026-11-04: "recompile with ReleaseSafe then re-run
///   the comparison to Chrome"): ReleaseSafe throughout, the C code at
///   ReleaseSafe's `.trap`, not the correctness runner's `.full`.
/// - `.fast` (the user, 2026-11-05, "yes": perf round 0 also times a
///   ReleaseFast Crane, an extra column beside the ReleaseSafe build, which
///   stays the headline): only the mode differs - ReleaseFast throughout
///   (no runtime safety in Crane's modules), and no C sanitizer at all, named
///   `.off` rather than left to Zig's default so the build says what it is.
///
/// Both are optimized at link time (`RunnerModes.linkTimeOptimization`), and
/// both leave the C sanitizer's checks out of the engine's own header code,
/// and of nothing else (`RunnerModes.engine_headers_checked`), and keep no
/// count that only a test reads (`RunnerModes.engine_for_tests`).
pub fn releaseRunner(release: Release) RunnerModes {
    const mode: Mode = switch (release) {
        .safe => .ReleaseSafe,
        .fast => .ReleaseFast,
    };
    return .{
        .root = mode,
        .crane_modules = mode,
        .c_libraries = mode,
        .sanitize_c = switch (release) {
            .safe => .trap,
            .fast => .off,
        },
        .allocator = .production,
        .kit_as_shipped = true,
        .link_time_optimized = true,
        // The user's decision of 2026-12-21; no wider without a new one
        // (`RunnerModes.engine_headers_checked`).
        .engine_headers_checked = false,
        .engine_for_tests = false,
    };
}

/// `-Dwpt-runner-release`'s build.
pub const release_runner: RunnerModes = releaseRunner(.safe);

/// The library as it ships (`crane-lib-release`'s libcrane.a): the release
/// crane's modes, `shipped`, the engine's own header code among them (the
/// user, 2026-12-22) - but never optimized at link time. An archive is linked
/// by the embedder's linker, which reads objects, not what a compiler leaves
/// for a link-time optimizer of its own version.
pub fn releaseLibrary(shipped: RunnerModes) RunnerModes {
    var modes = shipped;
    modes.link_time_optimized = false;
    modes.counted_profile = false;
    return modes;
}

/// What a quick build is called in its modes file, and so in all that
/// reads one: the performance suite's pins and journals (tools/perf_bench/
/// journal.zig `quick_build`), the release tool, the merge gate.
pub const quick_build_name = "quick build";

/// The release crane, `shipped`, as a QUICK BUILD (`-Dquick-release`,
/// GitHub #805): what a lane builds twice, its base and its tip, to count the
/// instructions of its own change, many times a day. The same code in the
/// same modes, every check in place, without the two things that make the
/// release build long and a count does not need: the optimization at link
/// time and the debug information. It is never what ships, a cost pair's
/// side, a smoke or a published number, and it says so by its name.
pub fn quickBuild(shipped: RunnerModes) RunnerModes {
    var modes = shipped;
    modes.link_time_optimized = false;
    modes.counted_profile = false;
    modes.quick = true;
    return modes;
}

/// What a build is made for when nobody names a target or a processor. A
/// quick build: this system, and the processor of what ships (the oldest of
/// its kind: tools/release/targets.zig). It counts for the release, and it is
/// the same program on every machine, so that one takes the objects that
/// another made (GitHub #2201). Any other build: this machine.
pub fn defaultTarget(quick: bool) std.Target.Query {
    return if (quick) .{ .cpu_model = .baseline } else .{};
}

/// `-Dwpt-runner-release` and `-Dwpt-runner-release-fast`: the release build
/// they name, or none. Both at once name two builds, which build.zig refuses
/// rather than choosing one.
pub fn releaseOption(release: bool, release_fast: bool) error{TwoReleaseBuilds}!?Release {
    if (release and release_fast) return error.TwoReleaseBuilds;
    if (release_fast) return .fast;
    if (release) return .safe;
    return null;
}

/// The platform module graph a build links (build.zig maps it to a
/// `Platform`): `console`, the shipped one (crane's, named for the retired
/// browser console) - the adapter that answers for the target - or the testing platform's, whose
/// compiled-in test capabilities (image decoders, an in-memory clipboard,
/// fixed fonts, the replaced-element layout stopgap) only the unit tests use.
pub const PlatformGraph = enum { console, testing };

/// A build's configuration as far as the WPT question goes: its modes (with
/// its allocator) and its platform graph.
pub const Build = struct {
    modes: RunnerModes,
    platform: PlatformGraph,
};

/// Crane's production configuration: the release crane's (`zig build
/// crane-release`, tools/crane.zig) - every part in the release mode, libc's
/// malloc, and the shipped platform graph.
pub fn releaseCrane(release: Release) Build {
    var modes = releaseRunner(release);
    // It is counted in what ships, and says nothing of another mode's code.
    modes.counted_profile = release == .safe;
    return .{ .modes = modes, .platform = .console };
}

/// The WPT runner's two builds, as the browsers have them (the user,
/// 2026-11-09: "ok then we should architect ours like the way browsers do
/// it"): wpt.fyi scores the browsers' SHIPPING builds, and their own CI runs
/// the same tests on debug and sanitizer builds that never feed a score.
pub const RunnerBuild = enum {
    /// `wpt_runner` (`zig build wpt-runner`): Crane exactly as it runs in
    /// production (`releaseCrane`). Generation sweeps, the progress site,
    /// every lane A/B's pass counts, cost pairs and every timing gate.
    production,
    /// `wpt_runner_bug_finding` (`zig build wpt-runner-bug-finding`): the
    /// same product with detection added - Crane's modules in Debug, the full
    /// C sanitizer, the leak- and double-free-detecting allocator with
    /// poison-on-free. It runs the same worklist to catch crashes,
    /// use-after-free reads, leaks and assertion failures; it is never
    /// published and never timed.
    bug_finding,

    pub fn binaryName(self: RunnerBuild) []const u8 {
        return switch (self) {
            .production => "wpt_runner",
            .bug_finding => "wpt_runner_bug_finding",
        };
    }

    /// The `build` its journal records carry (journal.zig `Build`).
    pub fn journalName(self: RunnerBuild) []const u8 {
        return switch (self) {
            .production => "production",
            .bug_finding => "bug-finding",
        };
    }
};

/// One runner build's configuration. `release`: -Dwpt-runner-release or
/// -Dwpt-runner-release-fast (`releaseOption`), which choose the release
/// crane's mode - and with it production's, ReleaseSafe when neither is
/// given. `runner_option`, `optimize`, `optimize_given`: as `runnerModes`,
/// which decide the bug-finding runner alone (production follows the
/// release crane, never a runner option).
pub fn runnerBuild(build: RunnerBuild, release: ?Release, runner_option: ?Mode, optimize: Mode, optimize_given: bool) Build {
    return switch (build) {
        .production => releaseCrane(release orelse .safe),
        .bug_finding => .{ .modes = runnerModes(runner_option, optimize, optimize_given), .platform = .console },
    };
}

/// `modes` as a Crane pin's build identity names them (tools/perf_bench, the
/// journal's `engine.optimize`): "root ReleaseSafe, Crane modules
/// ReleaseSafe, C libraries ReleaseSafe, sanitize_c trap, libc malloc".
/// build.zig installs it beside the release crane, as the `optimize` line of
/// zig-out/bin/crane.modes (`writeModesFile`), so the pin is written from
/// what was built. A quick build's begin with its name, so that nothing
/// takes them for the release build's, and those of a build with a counted
/// profile end in it: what such a build runs in, no build without one does.
pub fn describe(buf: []u8, modes: RunnerModes) error{NoSpaceLeft}![]const u8 {
    return std.fmt.bufPrint(buf, "{s}root {s}, Crane modules {s}, C libraries {s}, sanitize_c {s}, {s}{s}", .{
        if (modes.quick) quick_build_name ++ ", never a release: " else "",
        modeName(modes.root),
        modeName(modes.crane_modules),
        modeName(modes.c_libraries),
        if (modes.sanitize_c) |s| @tagName(s) else "default",
        switch (modes.allocator) {
            .production => "libc malloc",
            .debug => "the leak-checking allocator",
        },
        if (modes.counted_profile) ", " ++ counted_profile_name else "",
    });
}

/// What a counted profile is called there (tools/perf_bench/journal.zig
/// `counted_profile`).
pub const counted_profile_name = "counted profile";

/// Whether a target query takes its CPU from the build host: no `-Dcpu`, and
/// no `-Dtarget` naming an architecture - Zig then detects the host's CPU
/// (std.zig.system.resolveTargetQuery: `.native`, or `.determined_by_arch_os`
/// with no architecture). `zig build` with neither option is native
/// (lane perf2b, 2026-11-06), but for a quick build (`defaultTarget`).
pub fn cpuIsNative(query: std.Target.Query) bool {
    return switch (query.cpu_model) {
        .native => true,
        .determined_by_arch_os => query.cpu_arch == null,
        .baseline, .explicit => false,
    };
}

/// The CPU a build's code is generated for - its resolved target CPU - as
/// `-Dcpu` spells it: the model's name, then `+name` for each feature the
/// build has beyond the model's own (with their dependencies) and `-name`
/// for each of the model's it lacks, in the architecture's feature order
/// ("apple_m1", "apple_m1-aes+sm4"; Zig resolves `-Dcpu=apple_m1` to
/// "apple_m1-fuse_aes", see the test). `native` (`cpuIsNative`): the build
/// took its build host's CPU, so the same command builds other code on
/// another host; the text ends " (native)".
///
/// Why it is recorded (the user, 2026-11-06: Crane's published numbers use a
/// FIXED CPU target, `-Dcpu=apple_m1`): two builds of one source are two code
/// layouts, and a sub-microsecond row can move about 15% between them; a
/// console built natively on chat2 (an M2, apple_a15 to Zig) was another
/// layout than one built on chat.local (an M4 Pro, apple_m4), and nothing
/// said which a frozen console was (docs/lessons/testing-a-frozen-console-is-
/// one-builds-layout.md).
pub fn writeCpu(w: *std.Io.Writer, cpu: std.Target.Cpu, native: bool) std.Io.Writer.Error!void {
    try w.writeAll(cpu.model.name);
    const own = cpu.model.toCpu(cpu.arch).features;
    for (cpu.arch.allFeaturesList()) |feature| {
        const has = cpu.features.isEnabled(feature.index);
        if (has == own.isEnabled(feature.index)) continue;
        try w.writeByte(if (has) '+' else '-');
        try w.writeAll(feature.name);
    }
    if (native) try w.writeAll(" (native)");
}

/// zig-out/bin/crane.modes: the release crane's build identity in its pin's
/// own `key=value` lines (tools/perf_bench/engines.zig, `parsePin`) -
/// `optimize`, its modes (`describe`), and `target_cpu`, the CPU its code
/// was generated for (`writeCpu`) - so a window script writes those lines of
/// the pin from what was built (`cat crane.modes`) and checks the target
/// there (`-Dcpu=apple_m1` records `target_cpu=apple_m1-fuse_aes`: the model,
/// then Zig's own diff, see its test).
pub fn writeModesFile(w: *std.Io.Writer, modes: RunnerModes, cpu: std.Target.Cpu, native: bool) std.Io.Writer.Error!void {
    var buf: [160]u8 = undefined;
    const text = describe(&buf, modes) catch return error.WriteFailed;
    try w.print("optimize={s}\ntarget_cpu=", .{text});
    try writeCpu(w, cpu, native);
    try w.writeByte('\n');
}

/// The crane.modes beside the crane of the step `crane` (-Doptimize), which an earlier release build's would misname: `optimize` begins with a name too.
pub fn writeDevelopmentModesFile(w: *std.Io.Writer, optimize: Mode, cpu: std.Target.Cpu, native: bool) std.Io.Writer.Error!void {
    try w.print("optimize={s}, never a release: Crane modules {s}\ntarget_cpu=", .{ development_build_name, modeName(optimize) });
    try writeCpu(w, cpu, native);
    try w.writeByte('\n');
}
pub const development_build_name = "development build";

/// What a crane is that the web tests' runner drives (GitHub #2040), as the modes file beside it says: the runner is the same program for each of them, and
/// its run is worth what the crane is. Null: the file does not say.
pub const Driven = enum { ships, quick, development };
pub fn drivenBy(modes_file: []const u8) ?Driven {
    var lines = std.mem.tokenizeScalar(u8, modes_file, '\n');
    while (lines.next()) |line| {
        const optimize = std.mem.cutPrefix(u8, line, "optimize=") orelse continue;
        if (std.mem.startsWith(u8, optimize, quick_build_name ++ ",")) return .quick;
        if (std.mem.startsWith(u8, optimize, development_build_name ++ ",")) return .development;
        // The start of `describe`. What has another name before it nobody here knows.
        return if (std.mem.startsWith(u8, optimize, "root ")) .ships else null;
    }
    return null;
}

/// `runner_option`: -Dwpt-runner-optimize, if given. `optimize`: -Doptimize's
/// value (Debug when not given). `optimize_given`: whether -Doptimize (or
/// --release) was passed.
///
/// The runner is ReleaseSafe unless asked otherwise (the user, 2026-10-11).
/// -Dwpt-runner-optimize sets the runner's mode alone; an explicit -Doptimize
/// sets it with everything else's (`-Doptimize=Debug` builds the Debug runner
/// a diagnosis may want).
pub fn runnerModes(runner_option: ?Mode, optimize: Mode, optimize_given: bool) RunnerModes {
    const root: Mode = runner_option orelse if (optimize_given) optimize else .ReleaseSafe;
    return .{
        .root = root,
        .crane_modules = optimize,
        .c_libraries = root,
        .sanitize_c = switch (root) {
            .Debug, .ReleaseSafe => .full,
            .ReleaseFast, .ReleaseSmall => null,
        },
    };
}

/// A mode's name as `-Doptimize` spells it, for the runner's banner
/// (`wpt_runner: ReleaseSafe build (Crane modules Debug, C libraries
/// ReleaseSafe)`, as AGENTS.md documents it). Zig 0.17 renamed the
/// OptimizeMode tags to debug, safe, fast and small, so @tagName no longer
/// gives these names. Takes any OptimizeMode-shaped enum: the runner's build
/// options module declares a copy of the type of its own.
pub fn displayName(comptime mode: anytype) []const u8 {
    return switch (@field(Mode, @tagName(mode))) {
        .debug => "Debug",
        .safe => "ReleaseSafe",
        .fast => "ReleaseFast",
        .small => "ReleaseSmall",
    };
}

/// `displayName` of a mode known only at run time (build.zig's).
fn modeName(mode: Mode) []const u8 {
    return switch (mode) {
        .debug => "Debug",
        .safe => "ReleaseSafe",
        .fast => "ReleaseFast",
        .small => "ReleaseSmall",
    };
}

const testing = std.testing;

test "the default runner is ReleaseSafe, its C libraries too, and Crane's modules keep Debug" {
    // Pins the DEFAULT, not just the explicit cases: `zig build wpt-runner`
    // with no options is what the gate and every lane build.
    const modes = runnerModes(null, .Debug, false);
    try testing.expectEqual(Mode.ReleaseSafe, modes.root);
    try testing.expectEqual(Mode.ReleaseSafe, modes.c_libraries);
    try testing.expectEqual(Mode.Debug, modes.crane_modules);
    try testing.expect(modes.ownCLibraries(.Debug));
}

test "the safe modes keep the full C sanitizer; the fast ones leave Zig's default" {
    try testing.expectEqual(@as(?std.zig.SanitizeC, .full), runnerModes(null, .Debug, false).sanitize_c);
    try testing.expectEqual(@as(?std.zig.SanitizeC, .full), runnerModes(.Debug, .Debug, false).sanitize_c);
    try testing.expectEqual(@as(?std.zig.SanitizeC, null), runnerModes(.ReleaseFast, .Debug, false).sanitize_c);
}

test "-Doptimize=Debug builds a Debug runner on the shared libraries" {
    const modes = runnerModes(null, .Debug, true);
    try testing.expectEqual(Mode.Debug, modes.root);
    try testing.expectEqual(Mode.Debug, modes.c_libraries);
    try testing.expect(!modes.ownCLibraries(.Debug));
}

test "-Dwpt-runner-optimize decides the runner alone, over -Doptimize" {
    const debug_runner = runnerModes(.Debug, .Debug, false);
    try testing.expectEqual(Mode.Debug, debug_runner.root);
    try testing.expect(!debug_runner.ownCLibraries(.Debug));

    const fast_runner = runnerModes(.ReleaseFast, .ReleaseSafe, true);
    try testing.expectEqual(Mode.ReleaseFast, fast_runner.root);
    try testing.expectEqual(Mode.ReleaseSafe, fast_runner.crane_modules);
    try testing.expect(fast_runner.ownCLibraries(.ReleaseSafe));
}

test "an explicit release -Doptimize builds everything in that mode" {
    const modes = runnerModes(null, .ReleaseFast, true);
    try testing.expectEqual(Mode.ReleaseFast, modes.root);
    try testing.expectEqual(Mode.ReleaseFast, modes.crane_modules);
    try testing.expect(!modes.ownCLibraries(.ReleaseFast));
}

test "the banner names each mode as -Doptimize spells it" {
    // AGENTS.md documents the runner's banner as `wpt_runner: ReleaseSafe build
    // (Crane modules Debug, C libraries ReleaseSafe)`. Zig 0.17 renamed the
    // OptimizeMode tags (debug, safe, fast, small), so @tagName no longer
    // gives these names.
    try testing.expectEqualStrings("Debug", displayName(.debug));
    try testing.expectEqualStrings("ReleaseSafe", displayName(.safe));
    try testing.expectEqualStrings("ReleaseFast", displayName(.fast));
    try testing.expectEqualStrings("ReleaseSmall", displayName(.small));
}

test "the release runner is ReleaseSafe throughout, at ReleaseSafe's own C sanitizer, with the production allocator" {
    // -Dwpt-runner-release (the user, 2026-11-04: "recompile with ReleaseSafe
    // then re-run the comparison to Chrome"): the runner as a release build of
    // Crane would run, to time and measure beside Chrome for Testing, an
    // official release build. Crane's modules leave Debug (no refcount ledger,
    // no isolate cleanup validation), the C code takes ReleaseSafe's default
    // sanitizer (.trap, not the correctness runner's .full), and the allocator
    // is the one a host's release build gets. Never for sweeps or gates: it
    // detects no leak and no double free.
    const modes = release_runner;
    try testing.expectEqual(Mode.ReleaseSafe, modes.root);
    try testing.expectEqual(Mode.ReleaseSafe, modes.crane_modules);
    try testing.expectEqual(Mode.ReleaseSafe, modes.c_libraries);
    try testing.expectEqual(@as(?std.zig.SanitizeC, .trap), modes.sanitize_c);
    try testing.expectEqual(RunnerAllocator.production, modes.allocator);
    // Its Crane modules are not the shared graph's (built in -Doptimize's mode).
    try testing.expect(modes.ownGraph(.Debug));
}

test "the two release builds differ only in their optimize mode and its C sanitizer" {
    // "Only the optimize mode differs from -Dwpt-runner-release": the same
    // allocator, a graph of its own in both, every part in one mode, and the
    // sanitizer each mode's own (.trap for ReleaseSafe, off for ReleaseFast).
    const safe = releaseRunner(.safe);
    const fast = releaseRunner(.fast);
    try testing.expectEqual(safe.allocator, fast.allocator);
    try testing.expectEqual(safe.ownGraph(.Debug), fast.ownGraph(.Debug));
    for ([_]RunnerModes{ safe, fast }) |m| {
        try testing.expectEqual(m.root, m.crane_modules);
        try testing.expectEqual(m.root, m.c_libraries);
    }
    try testing.expectEqual(Mode.ReleaseSafe, safe.root);
    try testing.expectEqual(Mode.ReleaseFast, fast.root);
    // release_runner is the ReleaseSafe one, as -Dwpt-runner-release builds it.
    try testing.expectEqual(release_runner.root, safe.root);
    try testing.expectEqual(release_runner.sanitize_c, safe.sanitize_c);
}

test "the release options name one release build, or none" {
    try testing.expectEqual(@as(?Release, null), try releaseOption(false, false));
    try testing.expectEqual(@as(?Release, .safe), try releaseOption(true, false));
    try testing.expectEqual(@as(?Release, .fast), try releaseOption(false, true));
    // Both given name two builds: build.zig refuses, never picks one.
    try testing.expectError(error.TwoReleaseBuilds, releaseOption(true, true));
}

test "a release build's modes, as a pin's build identity names them" {
    // The journal's build identity (tools/perf_bench, a Crane pin's
    // `optimize`) is written from this, so it names exactly what was built.
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings(
        "root ReleaseSafe, Crane modules ReleaseSafe, C libraries ReleaseSafe, sanitize_c trap, libc malloc",
        try describe(&buf, releaseRunner(.safe)),
    );
    try testing.expectEqualStrings(
        "root ReleaseFast, Crane modules ReleaseFast, C libraries ReleaseFast, sanitize_c off, libc malloc",
        try describe(&buf, releaseRunner(.fast)),
    );
}

test "a build with neither -Dcpu nor -Dtarget takes its build host's CPU" {
    // Pins the DEFAULT: such a build is tuned to whichever pool host built it.
    try testing.expect(cpuIsNative(defaultTarget(false)));
    try testing.expect(cpuIsNative(try std.Target.Query.parse(.{ .cpu_features = "native" })));
    // -Dcpu=apple_m1 (the published rounds' fixed target) is not native.
    try testing.expect(!cpuIsNative(try std.Target.Query.parse(.{ .arch_os_abi = "aarch64-macos", .cpu_features = "apple_m1" })));
    try testing.expect(!cpuIsNative(.{ .cpu_model = .{ .explicit = &std.Target.aarch64.cpu.apple_m1 } }));
    // A -Dtarget naming the architecture alone takes its baseline CPU, not the host's.
    try testing.expect(!cpuIsNative(try std.Target.Query.parse(.{ .arch_os_abi = "aarch64-macos" })));
    try testing.expect(!cpuIsNative(.{ .cpu_model = .baseline }));
}

test "a build's CPU target as -Dcpu spells it: the model, each feature it adds or lacks, and whether it was the host's" {
    var buf: [4096]u8 = undefined;
    const aarch64 = std.Target.aarch64;
    // -Dcpu=apple_m1: the model alone, its own features.
    var w: std.Io.Writer = .fixed(&buf);
    try writeCpu(&w, aarch64.cpu.apple_m1.toCpu(.aarch64), false);
    try testing.expectEqualStrings("apple_m1", w.buffered());
    // The model Zig detects on chat.local (an M4 Pro), taken natively.
    w = .fixed(&buf);
    try writeCpu(&w, aarch64.cpu.apple_m4.toCpu(.aarch64), true);
    try testing.expectEqualStrings("apple_m4 (native)", w.buffered());
    // A feature the model lacks, added, and one of its own, removed: in the
    // architecture's feature order (aes before sm4), as -Dcpu takes them.
    var cpu = aarch64.cpu.apple_m1.toCpu(.aarch64);
    try testing.expect(!cpu.features.isEnabled(@backingInt(aarch64.Feature.sm4)));
    cpu.features.addFeature(@backingInt(aarch64.Feature.sm4));
    cpu.features.removeFeature(@backingInt(aarch64.Feature.aes));
    w = .fixed(&buf);
    try writeCpu(&w, cpu, false);
    try testing.expectEqualStrings("apple_m1-aes+sm4", w.buffered());
    // Two models are two targets, whatever host built them.
    w = .fixed(&buf);
    try writeCpu(&w, aarch64.cpu.apple_a15.toCpu(.aarch64), true);
    try testing.expectEqualStrings("apple_a15 (native)", w.buffered());
}

test "-Dcpu=apple_m1 builds for apple_m1 without fuse_aes: the record is the resolved CPU, not the model" {
    // std.zig.system.resolveTargetQuery drops fuse_aes from every Apple
    // Silicon model (apple_m1..apple_m5; a workaround for ziglang/zig#37215),
    // so a crane built with -Dcpu=apple_m1 - and a native one on an M4 -
    // is compiled for the model minus that feature, and its crane.modes says so
    // (perf round 1's first build session, 2026-11-06). A window checks the
    // model and the absence of " (native)", never an exact "apple_m1".
    var buf: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    const query = try std.Target.Query.parse(.{ .arch_os_abi = "aarch64-macos", .cpu_features = "apple_m1" });
    const resolved = try std.zig.system.resolveTargetQuery(testing.io, query);
    try writeCpu(&w, resolved.cpu, cpuIsNative(query));
    try testing.expectEqualStrings("apple_m1-fuse_aes", w.buffered());
}

test "crane.modes: the release crane's build identity in its pin's own key=value lines" {
    // The pin is written from what was built: `optimize` (the modes) and
    // `target_cpu` (the CPU its code is for), one line each, so a window
    // script copies the lines into the pin and checks the target's model.
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeModesFile(&w, releaseRunner(.safe), std.Target.aarch64.cpu.apple_m1.toCpu(.aarch64), false);
    try testing.expectEqualStrings(
        "optimize=root ReleaseSafe, Crane modules ReleaseSafe, C libraries ReleaseSafe, sanitize_c trap, libc malloc\ntarget_cpu=apple_m1\n",
        w.buffered(),
    );
    w = .fixed(&buf);
    try writeModesFile(&w, releaseRunner(.fast), std.Target.aarch64.cpu.apple_m4.toCpu(.aarch64), true);
    try testing.expectEqualStrings(
        "optimize=root ReleaseFast, Crane modules ReleaseFast, C libraries ReleaseFast, sanitize_c off, libc malloc\ntarget_cpu=apple_m4 (native)\n",
        w.buffered(),
    );
}

test "what the runner drives is what the modes file beside it was written of (GitHub #2040)" {
    const crane = releaseCrane(.safe).modes;
    const cpu = std.Target.aarch64.cpu.apple_m1.toCpu(.aarch64);
    for ([_]RunnerModes{ crane, releaseRunner(.fast), quickBuild(crane) }, [_]Driven{ .ships, .ships, .quick }) |modes, expected| {
        var buf: [512]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try writeModesFile(&w, modes, cpu, false);
        try testing.expectEqual(expected, drivenBy(w.buffered()));
    }
    for ([_]Mode{ .Debug, .ReleaseSafe }) |mode| {
        var buf: [512]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try writeDevelopmentModesFile(&w, mode, cpu, true);
        try testing.expectEqual(.development, drivenBy(w.buffered()));
    }
    for ([_][]const u8{ "", "target_cpu=baseline\n", "optimize=\n", "optimize=counting console, never a release: root ReleaseSafe\n" }) |text| try testing.expectEqual(null, drivenBy(text));
}

test "the production runner is the release crane: its modes, allocator and platform graph, exactly" {
    // The user, 2026-11-09 (15:38 ET): "I want our WPT to only ever run Crane
    // with the exact same configuration and memory setup that Crane would
    // have running in a production environment. We should never special case
    // something." Crane's production configuration is its own browser's,
    // the release crane's (tools/crane.zig, `zig build crane-release`, the
    // build /performance/ times). The production runner takes it through
    // `production`, as build.zig's release crane does, so the two cannot
    // drift: pinned for the headline build (ReleaseSafe) and for the
    // ReleaseFast column, whatever -Dwpt-runner-optimize says.
    for ([_]?Release{ null, .safe, .fast }) |release| {
        const runner = runnerBuild(.production, release, null, .Debug, false);
        const crane = releaseCrane(release orelse .safe);
        try testing.expectEqual(crane.modes.root, runner.modes.root);
        try testing.expectEqual(crane.modes.crane_modules, runner.modes.crane_modules);
        try testing.expectEqual(crane.modes.c_libraries, runner.modes.c_libraries);
        try testing.expectEqual(crane.modes.sanitize_c, runner.modes.sanitize_c);
        try testing.expectEqual(crane.modes.allocator, runner.modes.allocator);
        try testing.expectEqual(crane.platform, runner.platform);
        // The release build exactly (`releaseRunner`), under the option.
        const release_modes = releaseRunner(release orelse .safe);
        try testing.expectEqual(release_modes.root, crane.modes.root);
        try testing.expectEqual(release_modes.sanitize_c, crane.modes.sanitize_c);
        try testing.expectEqual(RunnerAllocator.production, crane.modes.allocator);
    }
    // -Dwpt-runner-optimize decides nothing of production's.
    const asked_debug = runnerBuild(.production, null, .Debug, .Debug, true);
    try testing.expectEqual(Mode.ReleaseSafe, asked_debug.modes.root);
    try testing.expectEqual(Mode.ReleaseSafe, asked_debug.modes.crane_modules);
}

test "the production runner, spelled out: ReleaseSafe throughout, ReleaseSafe's own C sanitizer, libc malloc, the shipped platform" {
    const p = runnerBuild(.production, null, null, .Debug, false);
    try testing.expectEqual(Mode.ReleaseSafe, p.modes.root);
    try testing.expectEqual(Mode.ReleaseSafe, p.modes.crane_modules);
    try testing.expectEqual(Mode.ReleaseSafe, p.modes.c_libraries);
    try testing.expectEqual(@as(?std.zig.SanitizeC, .trap), p.modes.sanitize_c);
    try testing.expectEqual(RunnerAllocator.production, p.modes.allocator);
    // The shipped graph: the target's own platform adapter (linux, darwin),
    // never the testing platform's compiled-in test capabilities.
    try testing.expectEqual(PlatformGraph.console, p.platform);
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings(
        "root ReleaseSafe, Crane modules ReleaseSafe, C libraries ReleaseSafe, sanitize_c trap, libc malloc, counted profile",
        try describe(&buf, p.modes),
    );
}

test "the release crane and the production runner are optimized at link time, as one setting, where the toolchain's linker can; no other build is" {
    // One setting (`releaseRunner`), read for both executables, so the runner
    // that counts and the crane that ships cannot differ in it.
    for ([_]?Release{ null, .safe, .fast }) |release| {
        const runner = runnerBuild(.production, release, null, .Debug, false).modes;
        const crane = releaseCrane(release orelse .safe).modes;
        try testing.expectEqual(@as(?std.zig.LtoMode, .full), crane.linkTimeOptimization(.full));
        try testing.expectEqual(@as(?std.zig.LtoMode, .full), runner.linkTimeOptimization(.full));
        // A target the toolchain cannot do it for.
        try testing.expectEqual(@as(?std.zig.LtoMode, null), crane.linkTimeOptimization(null));
        try testing.expectEqual(@as(?std.zig.LtoMode, null), runner.linkTimeOptimization(null));
    }
    // The bug-finding runner is never timed, so it does not pay for the link.
    for ([_]?Release{ null, .safe, .fast }) |release| {
        try testing.expectEqual(@as(?std.zig.LtoMode, null), runnerBuild(.bug_finding, release, null, .Debug, false).modes.linkTimeOptimization(.full));
    }
    try testing.expectEqual(@as(?std.zig.LtoMode, null), runnerModes(.ReleaseFast, .ReleaseFast, true).linkTimeOptimization(.full));
}

test "a quick build is the release crane's code, not optimized at link time, and its modes begin with its name (#805)" {
    for ([_]Release{ .safe, .fast }) |release| {
        const crane = releaseCrane(release).modes;
        const made = quickBuild(crane);
        try testing.expect(made.quick);
        try testing.expectEqual(@as(?std.zig.LtoMode, null), made.linkTimeOptimization(.full));
        // Every check the release crane has, and its allocator.
        var same = made;
        same.quick = false;
        same.link_time_optimized = crane.link_time_optimized;
        same.counted_profile = crane.counted_profile;
        try testing.expectEqual(crane, same);
    }
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings(
        "quick build, never a release: root ReleaseSafe, Crane modules ReleaseSafe, C libraries ReleaseSafe, sanitize_c trap, libc malloc",
        try describe(&buf, quickBuild(releaseRunner(.safe))),
    );
    // No build is one unless asked: neither the release crane, the runners
    // nor the library.
    try testing.expect(!releaseCrane(.safe).modes.quick);
    try testing.expect(!runnerBuild(.production, null, null, .Debug, false).modes.quick);
    try testing.expect(!runnerBuild(.bug_finding, null, null, .Debug, false).modes.quick);
    try testing.expect(!releaseLibrary(releaseCrane(.safe).modes).quick);
}

test "a quick build is made for the processor that ships, wherever it is built, and -Dcpu and -Dtarget say otherwise (#2201)" {
    // What tools/release/targets.zig ships, system by system.
    const ships = [_][2][]const u8{ .{ "aarch64-macos", "apple_m1" }, .{ "x86_64-macos", "baseline" }, .{ "x86_64-linux", "baseline" }, .{ "aarch64-linux", "baseline" } };
    for (ships) |shipped| {
        const named = try std.zig.system.resolveTargetQuery(testing.io, try std.Target.Query.parse(.{ .arch_os_abi = shipped[0], .cpu_features = shipped[1] }));
        // The default on a machine of that system: nothing named but the system.
        var query = defaultTarget(true);
        query.cpu_arch = named.cpu.arch;
        query.os_tag = named.os.tag;
        const made = try std.zig.system.resolveTargetQuery(testing.io, query);
        try testing.expectEqualStrings(named.cpu.model.name, made.cpu.model.name);
        try testing.expect(named.cpu.features.eql(made.cpu.features));
    }
    // So its modes do not say that the processor was the machine's.
    try testing.expect(!cpuIsNative(defaultTarget(true)));
    // Every other build is made for the machine, as it always was.
    try testing.expect(cpuIsNative(defaultTarget(false)));
}

test "what ships is optimized with a counted profile, and nothing that is measured beside it or tests it is (#790)" {
    const crane = releaseCrane(.safe).modes;
    try testing.expect(crane.counted_profile);
    try testing.expect(runnerBuild(.production, null, null, .Debug, false).modes.counted_profile);
    // The counts are of ReleaseSafe's code.
    try testing.expect(!releaseCrane(.fast).modes.counted_profile);
    try testing.expect(!runnerBuild(.bug_finding, null, null, .Debug, false).modes.counted_profile);
    // And it says so.
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings("root ReleaseSafe, Crane modules ReleaseSafe, C libraries ReleaseSafe, sanitize_c trap, libc malloc, counted profile", try describe(&buf, crane));
    // gc_bench's, the quick build's and the library's.
    try testing.expect(!releaseRunner(.safe).counted_profile);
    try testing.expect(!quickBuild(crane).counted_profile);
    try testing.expect(!releaseLibrary(crane).counted_profile);
}

test "a build whose Crane modules are not in the mode its modes say is named, with how many and the first (GitHub #940)" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const modules = [_]BuiltModule{
        .{ .build = "wpt_runner", .module = "src/dom/root.zig", .has = .safe, .want = .safe },
        .{ .build = "wpt_runner_bug_finding", .module = "src/webcrypto/root.zig", .has = .debug, .want = .debug },
        .{ .build = "wpt_runner_bug_finding", .module = "src/dom/root.zig", .has = .safe, .want = .debug },
        .{ .build = "wpt_runner_bug_finding", .module = "src/webidl/impls/Node.zig", .has = .safe, .want = .debug },
    };
    try testing.expectEqual(@as(usize, 1), try checkCraneModules(&out.writer, &modules));
    try testing.expectEqualStrings("wpt_runner_bug_finding: 2 of its 3 Crane modules are not in the mode its modes say: src/dom/root.zig is compiled ReleaseSafe, not Debug\n", out.written());
    // A Debug check in the program that ships is as wrong.
    out.clearRetainingCapacity();
    try testing.expectEqual(@as(usize, 1), try checkCraneModules(&out.writer, &.{.{ .build = "crane", .module = "src/dom/root.zig", .has = .debug, .want = .safe }}));
    try testing.expectEqual(@as(usize, 0), try checkCraneModules(&out.writer, modules[0..2]));
}

test "the link-time check names each executable that is not linked as its modes say, in both directions, and each that its own compiler links" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try testing.expectEqual(@as(usize, 0), try checkLinkTimeOptimization(&out.writer, &.{
        .{ .build = "crane", .has = .full, .want = .full, .link_apart = true },
        .{ .build = "wpt_runner_bug_finding", .has = null, .want = null, .link_apart = false },
        // Zig's default, none, said and not said.
        .{ .build = "gc_bench", .has = .none, .want = null, .link_apart = false },
    }));
    try testing.expectEqualStrings("", out.written());
    try testing.expectEqual(@as(usize, 3), try checkLinkTimeOptimization(&out.writer, &.{
        .{ .build = "crane", .has = .full, .want = .full, .link_apart = false },
        .{ .build = "wpt_runner", .has = null, .want = .full, .link_apart = false },
        .{ .build = "wpt_runner_bug_finding", .has = .thin, .want = null, .link_apart = true },
    }));
    try testing.expectEqualStrings(
        \\crane is optimized at its link by a child of the process that compiles it, which keeps the compile's memory until the link ends; build.zig's addProgram makes the link a step of its own
        \\wpt_runner is linked with link-time optimization none; its modes say full
        \\wpt_runner_bug_finding is linked with link-time optimization thin; its modes say none
        \\
    , out.written());
}

test "a module that a program got too late is named, with its build" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try testing.expectEqual(@as(usize, 0), try checkLateModules(&out.writer, &.{}));
    try testing.expectEqualStrings("", out.written());
    try testing.expectEqual(@as(usize, 1), try checkLateModules(&out.writer, &.{.{ .build = "wpt_runner", .module = "wpt_options" }}));
    try testing.expectEqualStrings(
        \\wpt_runner got the module wpt_options after build.zig's addProgram had read its modules, so no step would make what it needs; import it before
        \\
    , out.written());
}

test "the release crane and the production runner compile the engine's header code without the C sanitizer's checks, as one setting; no other build does" {
    // The user's decision of 2026-12-21 (GitHub #748), one setting
    // (`releaseRunner`) read for both executables.
    for ([_]?Release{ null, .safe, .fast }) |release| {
        try testing.expect(!releaseCrane(release orelse .safe).modes.engine_headers_checked);
        try testing.expect(!runnerBuild(.production, release, null, .Debug, false).modes.engine_headers_checked);
        try testing.expect(runnerBuild(.bug_finding, release, null, .Debug, false).modes.engine_headers_checked);
    }
    for ([_]Mode{ .Debug, .ReleaseSafe, .ReleaseFast, .ReleaseSmall }) |mode| {
        try testing.expect(runnerModes(null, mode, true).engine_headers_checked);
        try testing.expect(runnerModes(mode, .Debug, false).engine_headers_checked);
    }
    // What the setting is NOT: Crane's own C++ and the C libraries keep the
    // sanitizer their mode has.
    try testing.expectEqual(@as(?std.zig.SanitizeC, .trap), releaseCrane(.safe).modes.sanitize_c);
}

test "Crane as it ships - the release crane, the production runner, the library - keeps no count that only a test reads; every other build does" {
    for ([_]?Release{ null, .safe, .fast }) |release| {
        const crane = releaseCrane(release orelse .safe).modes;
        try testing.expect(!crane.engine_for_tests);
        try testing.expect(!releaseLibrary(crane).engine_for_tests);
        try testing.expect(!runnerBuild(.production, release, null, .Debug, false).modes.engine_for_tests);
        try testing.expect(runnerBuild(.bug_finding, release, null, .Debug, false).modes.engine_for_tests);
    }
    for ([_]Mode{ .Debug, .ReleaseSafe, .ReleaseFast, .ReleaseSmall }) |mode| {
        try testing.expect(runnerModes(null, mode, true).engine_for_tests);
        try testing.expect(runnerModes(mode, .Debug, false).engine_for_tests);
    }
}

test "the library ships as the release crane does, the engine's header code without the C sanitizer's checks, but is never optimized at link time" {
    // The user's decision of 2026-12-22 (GitHub #748): the embeddable library
    // follows the release crane's one setting.
    for ([_]Release{ .safe, .fast }) |release| {
        const crane = releaseCrane(release).modes;
        const library = releaseLibrary(crane);
        try testing.expect(!library.engine_headers_checked);
        try testing.expectEqual(crane.root, library.root);
        try testing.expectEqual(crane.c_libraries, library.c_libraries);
        try testing.expectEqual(crane.sanitize_c, library.sanitize_c);
        // An archive is linked by the embedder's linker, which reads objects,
        // not what the compiler leaves for a link-time optimizer.
        try testing.expectEqual(@as(?std.zig.LtoMode, null), library.linkTimeOptimization(.full));
    }
    // A build that detects bugs keeps every check, the library's too.
    try testing.expect(releaseLibrary(runnerBuild(.bug_finding, null, null, .Debug, false).modes).engine_headers_checked);
}

test "the engine-header check names each build whose engine header code is not checked as its modes say, in both directions" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try testing.expectEqual(@as(usize, 0), try checkEngineHeaders(&out.writer, &.{
        .{ .build = "crane", .checked = false, .want_checked = false },
        .{ .build = "wpt_runner_bug_finding", .checked = true, .want_checked = true },
    }));
    try testing.expectEqualStrings("", out.written());
    try testing.expectEqual(@as(usize, 3), try checkEngineHeaders(&out.writer, &.{
        .{ .build = "crane", .checked = false, .want_checked = false },
        .{ .build = "wpt_runner", .checked = true, .want_checked = false },
        .{ .build = "wpt_runner_bug_finding", .checked = false, .want_checked = true },
        .{ .build = "gc_bench", .checked = null, .want_checked = true },
    }));
    try testing.expectEqualStrings(
        \\wpt_runner compiles the engine's header code with the C sanitizer's checks; its modes say without
        \\wpt_runner_bug_finding compiles the engine's header code without the C sanitizer's checks; its modes say with
        \\gc_bench links no engine
        \\
    , out.written());
}

test "the bug-finding runner differs from production only in detection: same platform graph, debug allocator, Debug checks, the full C sanitizer" {
    // The browsers' model (the user, 2026-11-09, 15:40 ET: "ok then we should
    // architect ours like the way browsers do it"): wpt.fyi scores shipping
    // builds; Chromium's and Firefox's own CI also run WPT on debug and
    // sanitizer builds of the SAME product, which never feed a score. So the
    // bug-finding build keeps the production platform graph - a subtest that
    // differs between the two runs is then a bug, never a configuration -
    // and adds only detection: Crane's modules in Debug (the refcount ledger,
    // the isolate cleanup validation, the teardown-hold checks), the full C
    // sanitizer, and the leak- and double-free-detecting allocator.
    const b = runnerBuild(.bug_finding, null, null, .Debug, false);
    const p = runnerBuild(.production, null, null, .Debug, false);
    try testing.expectEqual(p.platform, b.platform);
    try testing.expectEqual(RunnerAllocator.debug, b.modes.allocator);
    try testing.expectEqual(Mode.ReleaseSafe, b.modes.root);
    try testing.expectEqual(Mode.Debug, b.modes.crane_modules);
    try testing.expectEqual(Mode.ReleaseSafe, b.modes.c_libraries);
    try testing.expectEqual(@as(?std.zig.SanitizeC, .full), b.modes.sanitize_c);
    // -Dwpt-runner-optimize=Debug: the Debug bug-finding runner a diagnosis
    // wants; the release options name the release crane's build, never this one.
    try testing.expectEqual(Mode.Debug, runnerBuild(.bug_finding, null, .Debug, .Debug, false).modes.root);
    try testing.expectEqual(RunnerAllocator.debug, runnerBuild(.bug_finding, .safe, null, .Debug, false).modes.allocator);
    try testing.expectEqual(Mode.Debug, runnerBuild(.bug_finding, .fast, null, .Debug, false).modes.crane_modules);
}

test "the release builds build the kit's C libraries as they ship, over C libraries of their own; the bug-finding and every other runner do not" {
    // The user's ruling (2026-12-20): the shipped zlib compiles with no C
    // sanitizer (kit_build.expectedSanitizer); every build that detects bugs
    // keeps it. The release crane, the production runner and the perf
    // consoles are one graph (releaseRunner).
    try testing.expect(releaseCrane(.safe).modes.kit_as_shipped);
    try testing.expect(releaseCrane(.fast).modes.kit_as_shipped);
    try testing.expect(runnerBuild(.production, null, null, .Debug, false).modes.kit_as_shipped);
    try testing.expect(!runnerBuild(.bug_finding, null, null, .Debug, false).modes.kit_as_shipped);
    try testing.expect(!runnerBuild(.bug_finding, null, null, .ReleaseSafe, true).modes.kit_as_shipped);
    try testing.expect(!runnerModes(.Debug, .Debug, false).kit_as_shipped);
    // Under -Doptimize=ReleaseSafe the shared graph's C libraries are the
    // release mode's at its default sanitizer, but not as shipped: the
    // release build keeps C libraries of its own, never the shared graph's.
    try testing.expect(releaseCrane(.safe).modes.ownCLibraries(.ReleaseSafe));
    // ... and the bug-finding runner's decision is unchanged.
    try testing.expect(runnerBuild(.bug_finding, null, null, .ReleaseSafe, true).modes.ownCLibraries(.ReleaseSafe));
    try testing.expect(!runnerModes(.Debug, .Debug, false).ownCLibraries(.Debug));
}

test "the C-library check holds a shipped zlib to no sanitizer and the bug-finding runner's zlib to the full one" {
    const production = releaseCrane(.safe).modes;
    const bug = runnerBuild(.bug_finding, null, null, .Debug, false).modes;
    // What build.zig's checkLinkedC asks for a shipped zlib
    // (kit_build.expectedSanitizer("z", true)).
    var shipped_z = linkedForTest("wpt_runner", "z", 2, .ReleaseSafe, .off, production);
    shipped_z.want_sanitize_c = .off;
    const libraries = [_]LinkedCLibrary{
        shipped_z,
        linkedForTest("wpt_runner", "mbedtls", 1, .ReleaseSafe, .trap, production),
        linkedForTest("wpt_runner_bug_finding", "z", 12, .ReleaseSafe, .off, bug),
    };
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try testing.expectEqual(@as(usize, 1), try checkCLibraries(&w, &libraries, &.{}));
    try testing.expectEqualStrings("wpt_runner_bug_finding: z is compiled ReleaseSafe with sanitize_c off; its modes say ReleaseSafe with sanitize_c full\n", w.buffered());
}

test "the two runners' binaries and journal names" {
    try testing.expectEqualStrings("wpt_runner", RunnerBuild.production.binaryName());
    try testing.expectEqualStrings("wpt_runner_bug_finding", RunnerBuild.bug_finding.binaryName());
    try testing.expectEqualStrings("production", RunnerBuild.production.journalName());
    try testing.expectEqualStrings("bug-finding", RunnerBuild.bug_finding.journalName());
}

test "every other runner keeps the leak- and double-free-detecting allocator" {
    // Pins the DEFAULT: the sweeps and the gates read "leaked:" and "Double
    // free detected", which only the debug allocator reports.
    try testing.expectEqual(RunnerAllocator.debug, runnerModes(null, .Debug, false).allocator);
    try testing.expectEqual(RunnerAllocator.debug, runnerModes(.Debug, .Debug, false).allocator);
    try testing.expectEqual(RunnerAllocator.debug, runnerModes(.ReleaseFast, .Debug, false).allocator);
    try testing.expectEqual(RunnerAllocator.debug, runnerModes(null, .ReleaseFast, true).allocator);
}

test "a runner has a module graph of its own when its Crane modules or C libraries differ from the shared graph" {
    // The default: Debug Crane modules, ReleaseSafe C libraries.
    try testing.expect(runnerModes(null, .Debug, false).ownGraph(.Debug));
    // -Doptimize=Debug and an explicit release -Doptimize share the graph built in that mode.
    try testing.expect(!runnerModes(null, .Debug, true).ownGraph(.Debug));
    try testing.expect(!runnerModes(null, .ReleaseFast, true).ownGraph(.ReleaseFast));
}

test "a runner whose C sanitizer differs from the shared graph's has C libraries of its own" {
    // -Doptimize=ReleaseSafe: the shared graph's C libraries are ReleaseSafe
    // at Zig's default for it, `.trap`. The bug-finding runner's modes say
    // ReleaseSafe at `.full`, so it builds its own; sharing would have given
    // it `.trap` C under a banner that says `.full`.
    const bug = runnerBuild(.bug_finding, null, null, .ReleaseSafe, true).modes;
    try testing.expectEqual(Mode.ReleaseSafe, bug.c_libraries);
    try testing.expectEqual(Mode.ReleaseSafe, bug.crane_modules);
    try testing.expect(bug.ownCLibraries(.ReleaseSafe));
    try testing.expect(bug.ownGraph(.ReleaseSafe));
    // The production run is ReleaseSafe throughout there, `.trap` being
    // ReleaseSafe's own default, but it builds the kit as shipped - its
    // zlib has no C sanitizer (the user's ruling, 2026-12-20) - so its C
    // libraries, and with them its graph, are its own, never the shared
    // graph's.
    const production = runnerBuild(.production, null, null, .ReleaseSafe, true).modes;
    try testing.expect(production.ownCLibraries(.ReleaseSafe));
    try testing.expect(production.ownGraph(.ReleaseSafe));
}

test "Zig's default C sanitizer per mode, and an explicit one, compare as compiled" {
    try testing.expectEqual(std.zig.SanitizeC.full, effectiveSanitizeC(null, .Debug));
    try testing.expectEqual(std.zig.SanitizeC.trap, effectiveSanitizeC(null, .ReleaseSafe));
    try testing.expectEqual(std.zig.SanitizeC.off, effectiveSanitizeC(null, .ReleaseFast));
    try testing.expectEqual(std.zig.SanitizeC.off, effectiveSanitizeC(null, .ReleaseSmall));
    try testing.expectEqual(std.zig.SanitizeC.full, effectiveSanitizeC(.full, .ReleaseSafe));
    try testing.expectEqual(std.zig.SanitizeC.off, effectiveSanitizeC(.off, .Debug));
}

test "only a build with C at the full sanitizer needs the UBSan runtime: production needs none, as the release crane" {
    try testing.expect(!runnerBuild(.production, null, null, .Debug, false).modes.needsUbsanRuntime());
    try testing.expect(!releaseCrane(.safe).modes.needsUbsanRuntime());
    try testing.expect(!releaseCrane(.fast).modes.needsUbsanRuntime());
    try testing.expect(runnerBuild(.bug_finding, null, null, .Debug, false).modes.needsUbsanRuntime());
    // A Debug bug-finding runner's C is Debug, full by default.
    try testing.expect(runnerBuild(.bug_finding, null, .Debug, .Debug, false).modes.needsUbsanRuntime());
    try testing.expect(!runnerBuild(.bug_finding, null, .ReleaseFast, .Debug, false).modes.needsUbsanRuntime());
    // A root at .full needs it for its own C++ (v8_wrapper.cpp), whatever its
    // C libraries are: a crane without -Dwpt-runner-release over the
    // shared graph's .trap C under -Doptimize=ReleaseSafe.
    try testing.expect(needsUbsanRuntimeFor(.ReleaseSafe, .full, .ReleaseSafe, null));
    // C libraries at .full need it under a .trap root: the bug-finding run
    // the production run must never be.
    try testing.expect(needsUbsanRuntimeFor(.ReleaseSafe, .trap, .ReleaseSafe, .full));
    try testing.expect(!needsUbsanRuntimeFor(.ReleaseSafe, .trap, .ReleaseSafe, null));
}

/// A C library `build` links, compiled with `has_*`, which its build's
/// `modes` say must be compiled with theirs.
fn linkedForTest(build: []const u8, library: []const u8, artifact: usize, has_optimize: Mode, has_sanitize_c: ?std.zig.SanitizeC, modes: RunnerModes) LinkedCLibrary {
    return .{
        .build = build,
        .library = library,
        .artifact = artifact,
        .optimize = has_optimize,
        .sanitize_c = has_sanitize_c,
        .want_optimize = modes.c_libraries,
        .want_sanitize_c = modes.sanitize_c,
    };
}

test "the C-library check passes when every graph links C libraries of its own in its modes" {
    const production = runnerBuild(.production, null, null, .Debug, false).modes;
    const bug = runnerBuild(.bug_finding, null, null, .Debug, false).modes;
    // The shared graph: -Doptimize's mode at Zig's default sanitizer.
    const shared: RunnerModes = .{ .root = .Debug, .crane_modules = .Debug, .c_libraries = .Debug, .sanitize_c = null };
    const libraries = [_]LinkedCLibrary{
        linkedForTest("wpt_runner", "mbedtls", 1, .ReleaseSafe, .trap, production),
        linkedForTest("wpt_runner", "z", 2, .ReleaseSafe, .trap, production),
        linkedForTest("wpt_runner", "nghttp2", 3, .ReleaseSafe, .trap, production),
        // The release crane links the production graph: the same artifacts, the same modes.
        linkedForTest("crane", "mbedtls", 1, .ReleaseSafe, .trap, releaseCrane(.safe).modes),
        linkedForTest("wpt_runner_bug_finding", "mbedtls", 11, .ReleaseSafe, .full, bug),
        linkedForTest("wpt_runner_bug_finding", "z", 12, .ReleaseSafe, .full, bug),
        linkedForTest("wpt_runner_bug_finding", "nghttp2", 13, .ReleaseSafe, .full, bug),
        // Null and the mode's default are one sanitizer: gc_bench on the shared graph.
        linkedForTest("gc_bench", "mbedtls", 21, .Debug, null, shared),
        linkedForTest("wpt_runner_bug_finding_debug", "mbedtls", 21, .Debug, null, runnerModes(.Debug, .Debug, false)),
    };
    const runtimes = [_]LinkedUbsanRuntime{
        .{ .build = "wpt_runner", .links = false, .needs = production.needsUbsanRuntime() },
        .{ .build = "wpt_runner_bug_finding", .links = true, .needs = bug.needsUbsanRuntime() },
    };
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try testing.expectEqual(@as(usize, 0), try checkCLibraries(&w, &libraries, &runtimes));
    try testing.expectEqualStrings("", w.buffered());
}

test "the C-library check names generation 214's build: one mbedTLS and zlib for both runner graphs, and two nghttp2s in one libcurl" {
    // What main c4bec82dfe configured (lane buildfix1, 2026-11-10): the
    // production and bug-finding graphs got one memoized mbedTLS and one zlib
    // artifact, and the bug-finding graph's `.full` was the last written; the
    // one libcurl both linked carried each graph's nghttp2.
    const production = runnerBuild(.production, null, null, .Debug, false).modes;
    const bug = runnerBuild(.bug_finding, null, null, .Debug, false).modes;
    const libraries = [_]LinkedCLibrary{
        linkedForTest("wpt_runner", "mbedtls", 1, .ReleaseSafe, .full, production),
        linkedForTest("wpt_runner", "nghttp2", 3, .ReleaseSafe, .trap, production),
        linkedForTest("wpt_runner", "nghttp2", 13, .ReleaseSafe, .full, production),
        linkedForTest("wpt_runner_bug_finding", "mbedtls", 1, .ReleaseSafe, .full, bug),
    };
    // And every runner bundled the runtime: the production one too.
    const runtimes = [_]LinkedUbsanRuntime{
        .{ .build = "wpt_runner", .links = true, .needs = production.needsUbsanRuntime() },
    };
    var buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try testing.expectEqual(@as(usize, 5), try checkCLibraries(&w, &libraries, &runtimes));
    try testing.expectEqualStrings(
        "wpt_runner links Zig's UBSan runtime, but its modes compile nothing with the full C sanitizer\n" ++
            "wpt_runner: mbedtls is compiled ReleaseSafe with sanitize_c full; its modes say ReleaseSafe with sanitize_c trap\n" ++
            "wpt_runner: nghttp2 is compiled ReleaseSafe with sanitize_c full; its modes say ReleaseSafe with sanitize_c trap\n" ++
            "wpt_runner links two artifacts named nghttp2\n" ++
            "mbedtls is one artifact that wpt_runner (ReleaseSafe, sanitize_c trap) and wpt_runner_bug_finding (ReleaseSafe, sanitize_c full) both link: a dependency instance shared by two graphs\n",
        w.buffered(),
    );
}

test "the C-library check names a library that a link can only take whole where it has to be in pieces" {
    const release = releaseCrane(.safe).modes;
    var whole = linkedForTest("crane", "sqlite3", 1, .ReleaseSafe, .trap, release);
    whole.want_in_pieces = true;
    var in_pieces = linkedForTest("crane", "mbedtls", 2, .ReleaseSafe, .trap, release);
    in_pieces.want_in_pieces = true;
    in_pieces.in_pieces = true;
    // Nobody asks it of this one.
    const unasked = linkedForTest("crane", "brotlidec", 3, .ReleaseSafe, .trap, release);
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try testing.expectEqual(@as(usize, 1), try checkCLibraries(&w, &.{ whole, in_pieces, unasked }, &.{}));
    try testing.expectEqualStrings("crane: the functions and constants of sqlite3 have no sections of their own, so its link keeps those that nothing uses and puts none of them in front\n", w.buffered());
}

test "the C-library check names a mode mismatch, and a runner that claims .full over the shared graph's .trap" {
    // -Doptimize=ReleaseSafe had the bug-finding runner on the shared graph:
    // ReleaseSafe C at Zig's default, `.trap`, under modes that say `.full`.
    const bug = runnerBuild(.bug_finding, null, null, .ReleaseSafe, true).modes;
    const release_fast = releaseCrane(.fast).modes;
    const libraries = [_]LinkedCLibrary{
        linkedForTest("wpt_runner_bug_finding", "brotlienc", 5, .ReleaseSafe, null, bug),
        linkedForTest("crane", "z", 6, .ReleaseSafe, .off, release_fast),
    };
    // The other direction of the runtime: a bug-finding build that lost it.
    const runtimes = [_]LinkedUbsanRuntime{
        .{ .build = "wpt_runner_bug_finding", .links = false, .needs = bug.needsUbsanRuntime() },
    };
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try testing.expectEqual(@as(usize, 3), try checkCLibraries(&w, &libraries, &runtimes));
    try testing.expectEqualStrings(
        "wpt_runner_bug_finding links no UBSan runtime, but its modes compile C with the full sanitizer, which calls one\n" ++
            "wpt_runner_bug_finding: brotlienc is compiled ReleaseSafe with sanitize_c trap; its modes say ReleaseSafe with sanitize_c full\n" ++
            "crane: z is compiled ReleaseSafe with sanitize_c off; its modes say ReleaseFast with sanitize_c off\n",
        w.buffered(),
    );
}
