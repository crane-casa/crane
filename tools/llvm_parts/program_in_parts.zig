//! For build.zig: an ordinary program (`std.Build.Step.Compile`) made in several
//! processes, one after the other or beside each other as the build runs its steps:
//! Zig's analysis (main.zig), LLVM once for each part, and the link (GitHub #1817,
//! #1818). The program's step stays the one that it was, for everything that asks for
//! its binary: it becomes the link.
//!
//! The analysis has the arguments that the build system would have given the compiler
//! for the program. They are written here and in program.zig, because the build system
//! writes them only for a compile of its own (Zig 0.17.1,
//! lib/compiler/Maker/Step/Compile.zig `lowerZigArgs`, `appendModuleFlags`), and it can
//! ask the compiler for no file of LLVM's before LLVM has worked on it.
//! `check-llvm-parts` compiles one program both ways and compares the two.

const std = @import("std");
const Build = std.Build;
const Module = Build.Module;
const Compile = Build.Step.Compile;
const Run = Build.Step.Run;
const LazyPath = Build.LazyPath;
const ModuleGraph = @import("../module_graph.zig").ModuleGraph;
const GivenOnce = @import("given_once.zig").GivenOnce;
const processor = @import("processor.zig");
const Allocator = std.mem.Allocator;

/// Whether LLVM makes the machine code of `program`, a Debug one.
pub fn byLlvm(program: *Compile) bool {
    return program.use_llvm orelse llvmMakesDebugFor(program.rootModuleTarget());
}

/// Whether LLVM makes the code of a Debug build for `target` when nobody says who: for
/// x86-64 the compiler has a back end of its own, and takes that for an ELF program (Zig
/// 0.17.1, src/target.zig `selfHostedBackendIsAsRobustAsLlvm`).
pub fn llvmMakesDebugFor(target: std.Target) bool {
    return !(target.cpu.arch == .x86_64 and target.ofmt == .elf);
}

/// What the compiler asks of LLVM for a release, in clang's words (Zig 0.17.1,
/// src/zig_llvm.cpp `ZigLLVMTargetMachineEmitToFile`): no loop is vectorized, and functions of the
/// same code are made one.
const release_flags = [_][]const u8{"-O3"};
const no_vectors = "-fno-vectorize";
const merges = [_][]const u8{ "-Xclang", "-fmerge-functions" };

/// The programs of one build that are made in parts, and what they have in common.
pub const Programs = struct {
    b: *Build,
    /// What the programs are made of.
    graph: *ModuleGraph,
    /// main.zig's program.
    tool: *Compile,
    /// How many parts each is made in.
    parts: usize,
    /// The same of a release for the first of LLVM's two optimizations (`code`), where `runs` says
    /// how to divide it. Any other division would cost speed: LLVM copies a function only into one
    /// that is in the same part.
    first_parts: usize = 1,
    /// In how many parts a release is made whose objects are kept (`make`; split.zig, `Choice.ofKept`).
    kept_parts: usize = 1,
    /// Where the objects are kept for the next build, and for other trees'. Null: in this build's own cache.
    kept: ?LazyPath = null,
    /// How many GB of them that directory holds at most. Null: what main.zig says, `most_kept`.
    kept_gb: ?u16 = null,
    /// A counted profile, which says what of a release runs (what_runs.zig). Null: a release is
    /// one part.
    runs: ?LazyPath = null,
    /// What the names of the functions begin with that LLVM gets beside the first part of a release at its
    /// link (split.zig `Choice.linked`).
    linked: ?[]const u8 = null,
    /// Whether a release in one part keeps the compiler's names (main.zig, `--as-it-is`).
    as_it_is: bool = false,
    /// How many bytes of the compiler's file make a part worth its cost: main.zig's
    /// `default_least`, or this.
    least: ?usize = null,
    /// Whether the compiler is left behind for the next build (stay.zig).
    stay: bool = false,
    /// What a program's analysis and what LLVM on one part of it may hold in memory
    /// (`std.Build.Step.max_rss`); 0 says nothing.
    analysis_memory: u64 = 0,
    llvm_memory: u64 = 0,
    /// The second of a release without debug information, for the first of LLVM's optimizations.
    llvm_memory_bare: u64 = 0,
    /// The same of a part of a release that never runs.
    rest_memory: u64 = 0,
    /// The same of a part of a release, for its machine code (`machineCode`).
    machine_code_memory: u64 = 0,
    /// In how many parts the machine code is made of what runs of a release that has no second
    /// optimization (`make`), once LLVM has optimized it.
    machine_code_parts: usize = 1,
    /// The modules below one that many programs import, described once.
    shared: std.AutoHashMapUnmanaged(*Module, *const Description) = .empty,
    libraries: std.AutoHashMapUnmanaged(*Module, Libraries) = .empty,
    objects_of_c: usize = 0,
    /// What tells the steps of `patch` from each other.
    patched: GivenOnce = .{},

    /// Whether a program links the C library and that of C++: any module may ask for it,
    /// one of a library that it links too.
    const Libraries = struct { c: bool = false, cpp: bool = false };

    const Description = struct {
        text: LazyPath,
        /// The root files that the build makes, in the order of the modules.
        made: []const LazyPath,
        numbers: std.AutoHashMapUnmanaged(*Module, usize),
    };

    /// What the analysis of a program writes.
    const Analysed = struct {
        /// The compiler's file for LLVM in its parts, and a sum of each.
        files: []const LazyPath,
        sums: []const LazyPath,
        /// The functions of each part that LLVM is to copy into their callers (copied.zig).
        copied: []const LazyPath = &.{},
        /// Of a release a sum of the name of each function that it has (what_runs.zig).
        names: ?LazyPath = null,
        /// And the names of its errors, by their values (error_names.zig).
        errors: ?LazyPath = null,
    };

    /// Zig's analysis of `program`, for LLVM in `parts` parts; with `copied`, the functions that
    /// the source declares `callconv(hot)`, too; `once`: of a release that has no second optimization.
    fn analyse(self: *Programs, program: *Compile, parts: usize, copied: bool, once: bool) Analysed {
        const b = self.b;
        const analysis = b.addRunArtifact(self.tool);
        analysis.setName(b.fmt("analyse {s}", .{nameOf(program)}));
        analysis.step.max_rss = self.analysis_memory;
        if (self.least) |bytes| analysis.addArg(b.fmt("--least={d}", .{bytes}));
        if (self.stay) analysis.addDirectoryArg2(stay_at, .{ .prefix = "--stay=" });
        // What a crash says of a release are names and lines. Its types and variables would be
        // the larger part of what LLVM holds of it, and nobody reads them.
        if (copied and program.root_module.strip != true) analysis.addArg("--lines");
        if (copied) if (self.runs) |profile| analysis.addPrefixedFileArg("--runs=", profile);
        if (copied) if (self.linked) |names| analysis.addArg(b.fmt("--linked={s}", .{names}));
        if (once) analysis.addArg("--once");
        if (self.as_it_is) analysis.addArg("--as-it-is");
        _ = analysis.addDepFileOutputArg2("inputs.d", .{ .prefix = "--inputs=" });
        const files = b.allocator.alloc(LazyPath, parts) catch @panic("OOM");
        const sums = b.allocator.alloc(LazyPath, parts) catch @panic("OOM");
        const names = b.allocator.alloc(LazyPath, if (copied) parts else 0) catch @panic("OOM");
        for (files, sums, 0..) |*file, *sum, i| {
            file.* = analysis.addOutputFileArg2(b.fmt("part{d}.bc", .{i}), .{ .prefix = "--part=" });
            sum.* = analysis.addOutputFileArg2(b.fmt("part{d}.sum", .{i}), .{ .prefix = "--sum=" });
            if (copied) names[i] = analysis.addOutputFileArg2(b.fmt("part{d}.csv", .{i}), .{ .prefix = "--copied=" });
        }
        const sums_of_names = if (copied and !self.as_it_is) analysis.addOutputFileArg2("names.sums", .{ .prefix = "--names=" }) else null;
        const errors = if (copied and !self.as_it_is) analysis.addOutputFileArg2("errors.txt", .{ .prefix = "--errors=" }) else null;
        self.say(analysis, program);
        analysis.addArg("--");
        self.arguments(analysis, program);
        analysis.expectExitCode(0);
        return .{ .files = files, .sums = sums, .copied = names, .names = sums_of_names, .errors = errors };
    }

    /// A release as LLVM has worked on it before its link.
    pub const Code = struct {
        /// LLVM's code of its parts after the first of the two optimizations, what runs in the first.
        parts: []const LazyPath,
        /// The machine code of every part but that one, for a program that is not recorded. LLVM
        /// optimizes them once, in the process that makes it: the second time is for what runs, and
        /// for what the engine's adapter is copied into.
        rest: []const LazyPath,
        /// `Analysed.names` and `Analysed.errors`.
        names: LazyPath,
        errors: LazyPath,
    };

    /// What LLVM is told when it makes the machine code of `Code.rest`: the target's words
    /// (kit_build.zig `machineCodeFlags`), and whether it vectorizes loops, as it does with the rest of
    /// a program at its link.
    pub const ForRest = struct { flags: []const []const u8, vectorizes: bool };

    /// LLVM's code of `program`, a release, after the first of its two optimizations: what the one at
    /// its link takes (kit_build.zig `optimizeAtLink`). A compile step writes it too, by one process
    /// that holds the analysis and LLVM. Here the analysis is one, and LLVM gets the program in
    /// `first_parts` parts, a process for each. The functions of `callconv(hot)` are LLVM's to copy
    /// (copied.zig), and each part has its own of those that it calls.
    ///
    /// `program` is read and stays as it is. Nobody asks it for a file.
    pub fn code(self: *Programs, program: *Compile, for_rest: ForRest) Code {
        const b = self.b;
        const said = nameOf(program);
        const analysed = self.analyse(program, if (self.runs == null) 1 else self.first_parts, true, false);
        const made = b.allocator.alloc(LazyPath, analysed.files.len) catch @panic("OOM");
        const rest = b.allocator.alloc(LazyPath, made.len - 1) catch @panic("OOM");
        for (0..2) |once| for (analysed.files[once..], analysed.sums[once..], analysed.copied[once..], once..) |file, sum, copied, i| {
            const llvm, const out = self.optimize(program, .{ .file = file, .sum = sum, .copied = copied }, i, if (once == 1) "o" else "bc");
            llvm.setName(b.fmt("LLVM {s}{s}{s}", .{ said, if (once == 1) ", what never runs" else ", before its link", if (made.len == 1) "" else b.fmt(", part {d} of {d}", .{ i + 1, made.len }) }));
            if (once == 1) {
                llvm.step.max_rss = self.rest_memory;
                llvm.addArgs(&merges);
                if (!for_rest.vectorizes) llvm.addArg(no_vectors);
                llvm.addArgs(for_rest.flags);
                rest[i - 1] = out;
            } else {
                // Functions of the same code stay apart until the link has given them their counts
                // (tools/release/counted_profile.zig `runOptimize`): made one, all of them count under
                // one name, and the others look like functions that never run.
                llvm.addArgs(&.{ no_vectors, "-flto=full", "-emit-llvm" });
                made[i] = out;
            }
        };
        return .{ .parts = made, .rest = rest, .names = analysed.names.?, .errors = analysed.errors.? };
    }

    /// LLVM's work on part `i` of `program`, a release, in a process of its own, up to what it is to write for the file
    /// with the ending `ending`: that is for the caller to say.
    fn optimize(self: *Programs, program: *Compile, part: struct { file: LazyPath, sum: LazyPath, copied: LazyPath }, i: usize, ending: []const u8) struct { *Run, LazyPath } {
        const b = self.b;
        const llvm = b.addRunArtifact(self.tool);
        llvm.step.max_rss = if (program.root_module.strip == true and self.llvm_memory_bare > 0) self.llvm_memory_bare else self.llvm_memory;
        llvm.addArg("optimized");
        llvm.addFileArg2(part.copied, .{ .prefix = "--copied=" });
        llvm.addFileArg2(part.sum, .{ .prefix = "--sum=" });
        llvm.addDirectoryArg2(part.file.dirname(), .{ .prefix = "--in=" });
        llvm.addArg(b.fmt("--part=part{d}.bc", .{i}));
        const out = llvm.addOutputFileArg2(b.fmt("{s}-{d}.{s}", .{ program.name, i, ending }), .{ .prefix = "--out=" });
        llvm.addArg("--");
        llvm.addDirectoryArg2(.zig_exe, .{ .make_absolute = true });
        llvm.addArgs(&.{ "clang", "--no-default-config", "-target", std.zig.llvm.Builder.tripleForTarget(b.allocator, &program.rootModuleTarget()) catch @panic("OOM") });
        llvm.addArgs(&release_flags);
        // Clang writes an Apple target in its own words, and says so.
        llvm.addArgs(&.{ "-Wno-override-module", "-c" });
        llvm.expectExitCode(0);
        return .{ llvm, out };
    }

    /// What the functions of the program `said` are made of, whose code these files are (made_of.zig).
    pub fn madeOf(self: *Programs, said: []const u8, files: []const LazyPath) LazyPath {
        const b = self.b;
        const run = b.addRunArtifact(self.tool);
        run.setName(b.fmt("read what {s} is made of", .{said}));
        run.addArg("made-of");
        const index = run.addPrefixedOutputFileArg("--out=", b.fmt("{s}.made-of", .{said}));
        for (files) |file| run.addPrefixedFileArg("--code=", file);
        return index;
    }

    /// The machine code of a release: `whole`, the code of the program `said` after the last
    /// of LLVM's optimizations, divided among `parts` files (cut.zig), and an object of each.
    /// `told`: what LLVM is told for this target, in clang's words. What the optimizations
    /// were told of the code is in the code.
    pub fn machineCode(self: *Programs, said: []const u8, target: std.Target, whole: LazyPath, parts: usize, told: []const []const u8) []const LazyPath {
        const b = self.b;
        const objects = b.allocator.alloc(LazyPath, parts) catch @panic("OOM");
        if (parts == 1) objects[0] = whole else {
            const divide = b.addRunArtifact(self.tool);
            divide.setName(b.fmt("divide {s}", .{said}));
            divide.step.max_rss = 1 << 30;
            divide.addArg("cut");
            divide.addPrefixedFileArg("--whole=", whole);
            for (objects, 0..) |*part, i| part.* = divide.addPrefixedOutputFileArg("--part=", b.fmt("part{d}.bc", .{i}));
        }
        for (objects, 1..) |*object, number| {
            const llvm = std.Build.Step.Run.create(b, b.fmt("LLVM {s}, machine code {d} of {d}", .{ said, number, parts }));
            llvm.step.max_rss = self.machine_code_memory;
            // By its path alone (`make`). Another compiler is another analysis, and another file.
            llvm.addDirectoryArg2(.zig_exe, .{ .make_absolute = true });
            llvm.addArgs(&.{ "clang", "--no-default-config", "-target", std.zig.llvm.Builder.tripleForTarget(b.allocator, &target) catch @panic("OOM") });
            // All optimizations are done: from here on it is the machine's.
            llvm.addArgs(&.{ "-O3", "-Xclang", "-disable-llvm-passes" });
            llvm.addArgs(told);
            llvm.addArgs(&.{ "-Wno-override-module", "-c", "-x", "ir" });
            llvm.addFileArg(object.*);
            object.* = llvm.addPrefixedOutputFileArg("-o", b.fmt("{s}-{d}.o", .{ said, number }));
        }
        return objects;
    }

    /// The compiler's arguments for a file of LLVM's that is code of `program`: the compiler hands it to clang, whose
    /// arguments are the last ones.
    fn toObject(self: *Programs, llvm: *Run, program: *Compile, linked: Libraries, of_clang: []const []const u8) void {
        const b = self.b;
        // By its path alone: as an input the build would read the compiler's 180 MB once for each
        // part. Another compiler is another analysis, and `--in` says which one.
        llvm.addDirectoryArg2(.zig_exe, .{ .make_absolute = true });
        llvm.addArg("build-obj");
        var flags = std.mem.tokenizeScalar(u8, flagsOf(b.allocator, program.root_module), '\t');
        while (flags.next()) |flag| {
            llvm.addArg(flag);
            if (!std.mem.eql(u8, flag, "-mcpu")) continue;
            // By its one name (processor.zig): the object is kept under these arguments.
            _ = flags.next();
            llvm.addArg(processor.nameOf(b.allocator, &program.root_module.resolved_target.?.result) catch @panic("OOM"));
        }
        llvm.addArg("-fno-sanitize-c");
        if (linked.c) llvm.addArg("-lc");
        if (program.pie) |wanted| llvm.addArg(if (wanted) "-fPIE" else "-fno-PIE");
        if (program.link_function_sections) llvm.addArg("-ffunction-sections");
        if (program.link_data_sections) llvm.addArg("-fdata-sections");
        self.directories(llvm, program);
        // Clang adds a table to an ELF object of the functions whose address is taken, for
        // a link that folds others of the same code. The compiler's own object has none.
        llvm.addArgs(&.{ "-cflags", "-fno-addrsig" });
        llvm.addArgs(of_clang);
    }

    /// The objects of `file`, what runs of `program`, a release that LLVM optimizes once. One process optimizes it, and
    /// leaves LLVM's code; then it is divided, and the machine code of each part is made by a process of its own.
    /// One process for both held two and a half times the memory (GitHub #2671).
    fn whatRuns(self: *Programs, program: *Compile, linked: Libraries, file: LazyPath, sum: LazyPath, copied: LazyPath) []const LazyPath {
        const b = self.b;
        const said = nameOf(program);
        const llvm, const code_of_it = self.optimize(program, .{ .file = file, .sum = sum, .copied = copied }, 0, "bc");
        llvm.setName(b.fmt("LLVM {s}, what runs", .{said}));
        llvm.addArgs(&(.{no_vectors} ++ merges ++ .{"-emit-llvm"}));

        const objects = b.allocator.alloc(LazyPath, self.machine_code_parts) catch @panic("OOM");
        const divide = b.addRunArtifact(self.tool);
        divide.setName(b.fmt("divide {s}", .{said}));
        divide.step.max_rss = 1 << 30;
        divide.addArgs(&.{ "cut", "--by-place" });
        divide.addPrefixedFileArg("--whole=", code_of_it);
        for (objects, 0..) |*part, i| part.* = divide.addPrefixedOutputFileArg("--part=", b.fmt("part{d}.bc", .{i}));
        for (objects, 1..) |*object, number| {
            const make_code = Run.create(b, b.fmt("LLVM {s}, machine code {d} of {d}", .{ said, number, objects.len }));
            make_code.step.max_rss = self.machine_code_memory;
            self.toObject(make_code, program, linked, &.{ "-O3", "-Xclang", "-disable-llvm-passes", "--" });
            make_code.addFileArg(object.*);
            object.* = make_code.addPrefixedOutputFileArg("-femit-bin=", b.fmt("{s}-0-{d}.o", .{ program.name, number }));
        }
        return objects;
    }

    /// Makes `program` in parts. LLVM's object of each part. Of a release the first has what runs and is divided again for
    /// its machine code (`whatRuns`) where a profile says what that is; else it is `kept_parts`. Its functions
    /// of `callconv(hot)` are LLVM's to copy.
    pub fn make(self: *Programs, program: *Compile) []const LazyPath {
        const b = self.b;
        const root = program.root_module;
        const said = nameOf(program);
        const release = (root.optimize orelse .debug) != .debug;
        const divided = release and self.runs != null;
        const analysed = self.analyse(program, if (divided) self.first_parts else if (release) self.kept_parts else self.parts, release, divided);
        const files = analysed.files;
        const sums = analysed.sums;

        // The link has what the modules bring to it beside their Zig code, in the order in
        // which the build system would have given it, and LLVM's objects.
        const linked = self.librariesOf(root);
        const link = self.withoutCode(root);
        link.link_libc = if (linked.c) true else null;
        link.link_libcpp = if (linked.cpp) true else null;
        var objects: std.ArrayList(LazyPath) = .empty;
        if (divided) objects.appendSlice(b.allocator, self.whatRuns(program, linked, files[0], sums[0], analysed.copied[0])) catch @panic("OOM");
        for (files, sums, 1..) |file, sum, number| {
            if (divided and number == 1) continue;
            const llvm = b.addRunArtifact(self.tool);
            llvm.setName(b.fmt("LLVM {s}, part {d} of {d}", .{ said, number, files.len }));
            llvm.step.max_rss = if (divided) self.rest_memory else self.llvm_memory;
            llvm.addArg("object");
            llvm.addDirectoryArg2(self.kept orelse .{ .relative = .{ .base = .local_cache, .sub_path = "llvm-parts" } }, .{ .prefix = "--kept=" });
            if (self.kept_gb) |gb| llvm.addArg(b.fmt("--most={d}", .{gb}));
            // The build reads what is an input to know whether it is another one. The sum says it.
            llvm.addFileArg2(sum, .{ .prefix = "--sum=" });
            llvm.addDirectoryArg2(file.dirname(), .{ .prefix = "--in=" });
            llvm.addArg(b.fmt("--part=part{d}.bc", .{number - 1}));
            if (analysed.copied.len > 0) llvm.addFileArg2(analysed.copied[number - 1], .{ .prefix = "--copied=" });
            objects.append(b.allocator, llvm.addOutputFileArg2(b.fmt("{s}-{d}.o", .{ program.name, number }), .{ .prefix = "--out=" })) catch @panic("OOM");
            llvm.addArg("--");
            self.toObject(llvm, program, linked, if (release) &(release_flags ++ .{no_vectors} ++ merges) else &.{});
            llvm.expectExitCode(0);
        }
        for (objects.items) |object| link.addObjectFile(object);
        for (self.graph.of(root)) |module| {
            for (module.link_objects.items) |object| switch (object) {
                .static_path, .other_step, .system_lib => link.link_objects.append(b.allocator, object) catch @panic("OOM"),
                // C has its module's own flags: it is compiled for itself.
                .assembly_file, .c_source_file, .c_source_files, .win32_resource_file => link.addObject(self.alone(program, module, object)),
            };
            for (module.frameworks.keys(), module.frameworks.values()) |name, options| link.frameworks.put(b.allocator, name, options) catch @panic("OOM");
            // Where those are is said among the directories of headers. A build for another target
            // than this machine's own finds them only there.
            for (module.include_dirs.items) |directory| switch (directory) {
                .framework_path, .framework_path_system => link.include_dirs.append(b.allocator, directory) catch @panic("OOM"),
                else => {},
            };
            link.lib_paths.appendSlice(b.allocator, module.lib_paths.items) catch @panic("OOM");
            link.rpaths.appendSlice(b.allocator, module.rpaths.items) catch @panic("OOM");
        }
        program.root_module = link;
        // A test program is one like any other to the link.
        if (program.kind == .@"test") program.kind = .exe;
        program.test_runner = null;
        program.filters = &.{};
        return objects.items;
    }

    /// Tells the tool the modules of `program`.
    fn say(self: *Programs, run: *Run, program: *Compile) void {
        const root = program.root_module;
        const common = self.sharedBelow(root);
        if (common) |shared| {
            run.addFileArg2(shared.text, .{ .prefix = "--shared=" });
            for (shared.made) |file| run.addFileArg2(file, .{ .prefix = "--shared-file=", .make_absolute = true });
        }
        const own = self.describe(self.graph.of(root), common, program.name);
        run.addFileArg2(own.text, .{ .prefix = "--own=" });
        for (own.made) |file| run.addFileArg2(file, .{ .prefix = "--own-file=", .make_absolute = true });
    }

    /// A program that a compiler that stays has linked, and patches from then on.
    pub const Patched = struct {
        /// The directory that it is in, under `name`.
        directory: LazyPath,
        name: []const u8,
        /// Another text whenever it is another program.
        sum: LazyPath,
    };

    /// A text that says where a file is that the program reads, how long it is whatever file that
    /// is, and the object that has it in a program that is not patched.
    pub const Data = struct { name: []const u8, bytes: usize, object: *Compile };

    /// The step that puts `file` where the text `name` of the patched programs says: whoever runs
    /// one that has the text waits for it.
    pub fn keep(self: *Programs, name: []const u8, file: LazyPath) *Build.Step {
        const run = self.b.addRunArtifact(self.tool);
        run.setName("keep the file that the patched programs read");
        run.addArg("keep");
        // Another program of the build may have put another one there.
        run.has_side_effects = true;
        run.addDirectoryArg2(stay_at, .{ .prefix = "--stay=" });
        run.addFileArg2(file, .{ .prefix = self.b.fmt("--data={s}=", .{name}) });
        run.expectExitCode(0);
        return &run.step;
    }

    const stay_at: LazyPath = .{ .relative = .{ .base = .local_cache, .sub_path = "llvm-parts/stay" } };

    /// `program`, a Debug one whose machine code Zig makes itself, whole and linked from a compiler
    /// that stays (patched.zig). Its own step is left as it was. `beside`: what is linked with it
    /// too, for that compiler's linker.
    pub fn patch(self: *Programs, program: *Compile, beside: []const LazyPath, data: ?Data) Patched {
        const b = self.b;
        const run = b.addRunArtifact(self.tool);
        run.setName(b.fmt("patch {s}", .{nameOf(program)}));
        run.step.max_rss = self.analysis_memory;
        // The program is changed where it is: what the build knows of it from before is true no more.
        run.has_side_effects = true;
        run.addDirectoryArg2(stay_at, .{ .prefix = "--stay=" });
        run.addArg(b.fmt("--of={s}", .{self.patched.give(b.allocator, nameOf(program)) catch @panic("OOM")}));
        const out = run.addOutputFileArg2(program.name, .{ .prefix = "--program=" });
        const sum = run.addOutputFileArg2(b.fmt("{s}.sum", .{program.name}), .{ .prefix = "--sum=" });
        if (data) |d| run.addArg(b.fmt("--data={s}:{d}", .{ d.name, d.bytes }));
        self.say(run, program);
        run.addArg("--");
        self.arguments(run, program);
        self.linkedWith(run, program, if (data) |d| d.object else null);
        for (beside) |object| run.addFileArg2(object, .{ .make_absolute = true });
        run.expectExitCode(0);
        return .{ .directory = out.dirname(), .name = program.name, .sum = sum };
    }

    /// What `program` is linked with beside its own code, for the compiler: what its modules bring,
    /// and each library that one of those links. `without`: not this object.
    fn linkedWith(self: *Programs, run: *Run, program: *Compile, without: ?*Compile) void {
        const b = self.b;
        var programs: std.ArrayList(*Compile) = .empty;
        var seen: std.AutoHashMapUnmanaged(*Compile, void) = .empty;
        var libraries: std.array_hash_map.String(void) = .empty;
        programs.append(b.allocator, program) catch @panic("OOM");
        var next: usize = 0;
        while (next < programs.items.len) : (next += 1) for (self.graph.of(programs.items[next].root_module)) |module| {
            const own = next == 0;
            for (module.link_objects.items) |object| switch (object) {
                .static_path => |path| if (own) run.addFileArg2(path, .{ .make_absolute = true }),
                .other_step => |other| {
                    if (other == without or (seen.getOrPut(b.allocator, other) catch @panic("OOM")).found_existing) continue;
                    if (!own and other.kind != .lib) continue;
                    run.addFileArg2(other.getEmittedBin(), .{ .make_absolute = true });
                    if (other.kind == .lib) programs.append(b.allocator, other) catch @panic("OOM");
                },
                .system_lib => |library| {
                    const said = b.fmt("-{s}l{s}", .{ if (library.needed) "needed-" else if (library.weak) "weak-" else "", library.name });
                    if (!(libraries.getOrPut(b.allocator, said) catch @panic("OOM")).found_existing) run.addArg(said);
                },
                .assembly_file, .c_source_file, .c_source_files, .win32_resource_file => if (own) run.addFileArg2(self.alone(program, module, object).getEmittedBin(), .{ .make_absolute = true }),
            };
            if (!own) continue;
            for (module.lib_paths.items) |path| run.addDirectoryArg2(path, .{ .prefix = "-L", .make_absolute = true });
            for (module.rpaths.items) |path| switch (path) {
                .lazy_path => |directory| {
                    run.addArg("-rpath");
                    run.addDirectoryArg2(directory, .{ .make_absolute = true });
                },
                .special => |text| run.addArgs(&.{ "-rpath", text }),
            };
        };
    }

    /// What a module has compiled beside its Zig code, as an object of its own: it has the module's flags.
    fn alone(self: *Programs, program: *Compile, module: *Module, object: Module.LinkObject) *Compile {
        const b = self.b;
        const own = self.withoutCode(module);
        own.include_dirs.appendSlice(b.allocator, module.include_dirs.items) catch @panic("OOM");
        own.c_macros.appendSlice(b.allocator, module.c_macros.items) catch @panic("OOM");
        own.link_objects.append(b.allocator, object) catch @panic("OOM");
        self.objects_of_c += 1;
        return b.addObject(.{ .name = b.fmt("{s}-c-{d}", .{ program.name, self.objects_of_c }), .root_module = own });
    }

    /// What the steps are called by. A suite inside a source file has that file for its
    /// name, no other.
    fn nameOf(program: *Compile) []const u8 {
        if (!std.mem.eql(u8, program.name, "test")) return program.name;
        const file = program.root_module.root_source_file orelse return program.name;
        return if (file == .src_path) file.src_path.sub_path else program.name;
    }

    /// Whether a module of the program of `root` is a file that the build writes from what one of
    /// `makers` made: the program is analysed after that one ran.
    pub fn waitsFor(self: *Programs, root: *Module, makers: std.AutoHashMapUnmanaged(*Build.Step, void)) bool {
        for (self.graph.of(root)) |module| {
            const file = module.root_source_file orelse continue;
            if (file != .generated) continue;
            const writer = self.b.graph.generated_files.items[@backingInt(file.generated.index)];
            for (writer.dependencies.items) |before| if (before.cast(Run) != null and makers.contains(before)) return true;
        }
        return false;
    }

    /// The modules below the import of `root`'s that has the most of them.
    fn sharedBelow(self: *Programs, root: *Module) ?*const Description {
        var most: ?*Module = null;
        var below_most: []const *Module = &.{};
        for (root.import_table.values()) |imported| {
            // Below one that another import of the root's has below it is no more than below that.
            if (std.mem.indexOfScalar(*Module, below_most, imported) != null) continue;
            const below = self.graph.of(imported);
            if (std.mem.indexOfScalar(*Module, below, root) != null) continue; // it imports the root
            if (below.len > below_most.len) {
                most = imported;
                below_most = below;
            }
        }
        const module = most orelse return null;
        if (self.shared.get(module)) |known| return known;
        const description = self.b.allocator.create(Description) catch @panic("OOM");
        description.* = self.describe(self.graph.of(module), null, "shared");
        self.shared.put(self.b.allocator, module, description) catch @panic("OOM");
        return description;
    }

    /// The text of program.zig's kind for `modules`, but for those that `shared` has.
    fn describe(self: *Programs, modules: []const *Module, shared: ?*const Description, name: []const u8) Description {
        const b = self.b;
        const gpa = b.allocator;
        var numbers: std.AutoHashMapUnmanaged(*Module, usize) = .empty;
        for (modules) |module| {
            if (shared != null and shared.?.numbers.contains(module)) continue;
            numbers.put(gpa, module, numbers.count()) catch @panic("OOM");
        }
        var made: std.ArrayList(LazyPath) = .empty;
        // The impls import the same ninety modules each: a set is written once, and known by its
        // names and modules before it is written. A build file runs unoptimized, and there are
        // 90,000 imports.
        var flags: std.array_hash_map.String(void) = .empty;
        var imports: std.array_hash_map.String(void) = .empty;
        var text: std.Io.Writer.Allocating = .init(gpa);
        var set: std.ArrayList(u8) = .empty;
        const w = &text.writer;
        for (modules) |module| {
            if (!numbers.contains(module)) continue;
            const own_flags = flags.getOrPut(gpa, flagsOf(gpa, module)) catch @panic("OOM");
            if (!own_flags.found_existing) w.print("flags{s}\n", .{own_flags.key_ptr.*}) catch @panic("OOM");
            set.clearRetainingCapacity();
            for (module.import_table.keys(), module.import_table.values()) |import, imported| {
                set.appendSlice(gpa, import) catch @panic("OOM");
                set.append(gpa, 0) catch @panic("OOM");
                set.appendSlice(gpa, std.mem.asBytes(&@intFromPtr(imported))) catch @panic("OOM");
            }
            const own_imports = imports.getOrPut(gpa, set.items) catch @panic("OOM");
            if (!own_imports.found_existing) {
                own_imports.key_ptr.* = gpa.dupe(u8, set.items) catch @panic("OOM");
                w.writeAll("imports") catch @panic("OOM");
                for (module.import_table.keys(), module.import_table.values()) |import, imported| {
                    if (numbers.get(imported)) |number| {
                        w.print("\t{s}\t{d}", .{ import, number }) catch @panic("OOM");
                    } else w.print("\t{s}\ts{d}", .{ import, shared.?.numbers.get(imported).? }) catch @panic("OOM");
                }
                w.writeByte('\n') catch @panic("OOM");
            }
            w.print("module\t{d}\t{d}\t", .{ own_flags.index, own_imports.index }) catch @panic("OOM");
            if (module.root_source_file) |file| {
                if (file == .src_path and file.src_path.owner == b) {
                    w.writeAll(file.src_path.sub_path) catch @panic("OOM");
                } else made.append(gpa, file) catch @panic("OOM");
            } else w.writeByte('-') catch @panic("OOM");
            w.writeByte('\n') catch @panic("OOM");
        }
        return .{ .text = b.addWriteFiles().add(b.fmt("{s}.modules", .{name}), text.written()), .made = made.items, .numbers = numbers };
    }

    fn librariesOf(self: *Programs, root: *Module) Libraries {
        if (self.libraries.get(root)) |known| return known;
        // Against a library that links itself.
        self.libraries.put(self.b.allocator, root, .{}) catch @panic("OOM");
        var found: Libraries = .{};
        for (self.graph.of(root)) |module| {
            if (module.link_libc == true) found.c = true;
            if (module.link_libcpp == true) found.cpp = true;
            for (module.link_objects.items) |object| switch (object) {
                .other_step => |library| {
                    const of = self.librariesOf(library.root_module);
                    found.c = found.c or of.c;
                    found.cpp = found.cpp or of.cpp;
                },
                else => {},
            };
        }
        self.libraries.put(self.b.allocator, root, found) catch @panic("OOM");
        return found;
    }

    /// A module with `module`'s settings and nothing else of it: no code, no import and
    /// nothing that is linked. Its lists are its own.
    fn withoutCode(self: *Programs, module: *const Module) *Module {
        const copy = self.b.createModule(.{});
        copy.* = module.*;
        copy.root_source_file = null;
        copy.import_table = .empty;
        copy.link_objects = .empty;
        copy.frameworks = .empty;
        copy.include_dirs = .empty;
        copy.c_macros = .empty;
        copy.lib_paths = .empty;
        copy.rpaths = .empty;
        copy.export_symbol_names = &.{};
        copy.cached_graph = .{ .modules = &.{}, .names = &.{} };
        return copy;
    }

    /// What the compiler is told of the program for its analysis, beside its modules. What
    /// only the link asks for - archives, libraries, C files, where they are - is the link's.
    fn arguments(self: *Programs, run: *Run, program: *Compile) void {
        const b = self.b;
        run.addFileArg2(.zig_exe, .{ .make_absolute = true });
        run.addArg(switch (program.kind) {
            .exe => "build-exe",
            .@"test" => "test",
            .obj => "build-obj",
            .lib => "build-lib",
            .test_obj => std.debug.panic("build.zig: {s} is no program", .{program.name}),
        });
        const linked = self.librariesOf(program.root_module);
        if (linked.cpp) run.addArg("-lc++");
        if (linked.c) run.addArg("-lc");
        for (program.filters) |filter| run.addArgs(&.{ "--test-filter", filter });
        if (program.test_runner) |runner| {
            run.addArg("--test-runner");
            run.addFileArg2(runner.path, .{ .make_absolute = true });
        }
        run.addArgs(&.{ "--name", program.name });
        if (program.linkage) |linkage| run.addArg(switch (linkage) {
            .dynamic => "-dynamic",
            .static => "-static",
        });
        if (program.formatted_panics) |wanted| run.addArg(if (wanted) "-fformatted-panics" else "-fno-formatted-panics");
        if (program.pie) |wanted| run.addArg(if (wanted) "-fPIE" else "-fno-PIE");
        if (program.dll_export_fns) |wanted| run.addArg(if (wanted) "-fdll-export-fns" else "-fno-dll-export-fns");
        if (program.rdynamic) run.addArg("-rdynamic");
        if (program.error_limit) |limit| run.addArgs(&.{ "--error-limit", b.fmt("{d}", .{limit}) });
        switch (program.entry) {
            .default => {},
            .disabled => run.addArg("-fno-entry"),
            .enabled => run.addArg("-fentry"),
            .symbol_name => |name| run.addArg(b.fmt("-fentry={s}", .{name})),
        }
        self.directories(run, program);
    }

    fn directories(self: *Programs, run: *Run, program: *Compile) void {
        _ = self;
        for ([_]struct { []const u8, LazyPath }{
            .{ "--cache-dir", .cache_root },
            .{ "--global-cache-dir", .{ .relative = .{ .base = .global_cache } } },
            .{ "--build-root", .{ .relative = .{ .base = .build_root } } },
            .{ "--zig-lib-dir", program.zig_lib_dir orelse .zig_lib },
        }) |directory| {
            run.addArg(directory[0]);
            run.addDirectoryArg2(directory[1], .{ .make_absolute = true });
        }
    }
};

/// A module's own arguments, each after a tab, as `appendModuleFlags` has them; without
/// what only its C files ask for.
fn flagsOf(gpa: Allocator, m: *const Module) []const u8 {
    var text: std.Io.Writer.Allocating = .init(gpa);
    const w = &text.writer;
    writeFlags(gpa, w, m) catch @panic("OOM");
    return text.written();
}

fn writeFlags(gpa: Allocator, w: *std.Io.Writer, m: *const Module) !void {
    inline for (.{
        .{ "strip", m.strip },                           .{ "single-threaded", m.single_threaded },
        .{ "stack-check", m.stack_check },               .{ "stack-protector", m.stack_protector },
        .{ "omit-frame-pointer", m.omit_frame_pointer }, .{ "error-tracing", m.error_tracing },
        .{ "sanitize-thread", m.sanitize_thread },       .{ "fuzz", m.fuzz },
        .{ "valgrind", m.valgrind },                     .{ "PIC", m.pic },
        .{ "no-builtin", m.no_builtin },
    }) |flag| if (flag[1]) |wanted| try w.print("\t-f{s}{s}", .{ if (wanted) "" else "no-", flag[0] });
    if (m.red_zone) |wanted| try w.writeAll(if (wanted) "\t-mred-zone" else "\t-mno-red-zone");
    if (m.sanitize_c) |checks| try w.writeAll(switch (checks) {
        .off => "\t-fno-sanitize-c",
        .trap => "\t-fsanitize-c=trap",
        .full => "\t-fsanitize-c=full",
    });
    if (m.dwarf_format) |format| try w.writeAll(switch (format) {
        .@"32" => "\t-gdwarf32",
        .@"64" => "\t-gdwarf64",
    });
    if (m.unwind_tables) |tables| try w.writeAll(switch (tables) {
        .none => "\t-fno-unwind-tables",
        .sync => "\t-funwind-tables",
        .async => "\t-fasync-unwind-tables",
    });
    if (m.optimize) |mode| try w.print("\t-O{t}", .{mode});
    if (m.code_model != .default) try w.print("\t-mcmodel\t{t}", .{m.code_model});
    if (m.patchable_function_entry > 0) try w.print("\t-fpatchable-function-entry={d}", .{m.patchable_function_entry});
    if (m.resolved_target) |target| if (!target.query.isNative()) {
        var query = target.query;
        query.cpu_arch = query.cpu_arch orelse target.result.cpu.arch;
        try w.print("\t-target\t{s}\t-mcpu\t{s}", .{ try query.zigTriple(gpa), try query.serializeCpuAlloc(gpa) });
        if (query.dynamic_linker) |*linker| if (linker.get()) |path| {
            try w.print("\t--dynamic-linker\t{s}", .{path});
        } else try w.writeAll("\t--no-dynamic-linker");
    };
}
