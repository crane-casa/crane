//! The build side of the linux platform (src/platform/platform_build_protocol.zig):
//! the operating system it answers for and the extra kit parts it builds
//! in. kit/sqlite, the storage engine of a Browser with a profile directory
//! (the user's ruling, 2026-11-21: SQLite on every platform with one), over
//! the kit's own SQLite, compiled in (kit/sqlite/sqlite_build.zig; the user,
//! 2026-11-26: every external library statically compiled into crane).
const std = @import("std");
const platform_build = @import("../../platform_build_protocol.zig");
const KitPart = platform_build.KitPart;
const kit_build = @import("../../kit/kit_build.zig");

/// linux answers for Linux: the platform a Linux target binds when
/// -Dplatform does not say.
pub fn ownsTarget(target: std.Target) bool {
    return target.os.tag == .linux;
}

pub fn kitParts(target: std.Target) []const KitPart {
    _ = target;
    return &.{.{ .name = "sqlite", .kit_libraries = &.{.sqlite} }};
}

pub const facts: platform_build.Facts = .{
    .words = &.{"linux"},
    .example_target = "x86_64-linux-gnu",
    // The tools that read ELF objects test against one made for Linux.
    .object_format = .{ .name = "elf", .target = "x86_64-linux-none" },
    // A distribution has binutils' addr2line at most, which took minutes for
    // each process (GitHub #1081).
    .symbolizer = "tools/symbolizer.zig",
    .checks = &.{
        // check-target for both Linux targets, one after the other.
        // -Dwpt-runner-optimize=Debug: the runner check then shares the
        // testing graph's C libraries instead of building a ReleaseSafe set of
        // its own for a binary that is never linked (build_mode.zig,
        // ownCLibraries).
        .{
            .step = "check-linux",
            .description = "check-target for aarch64-linux-gnu and x86_64-linux-gnu, -Dplatform=linux (cross-compiled; nothing runs)",
            .sub_step = "check-target",
            .targets = &.{ "aarch64-linux-gnu", "x86_64-linux-gnu" },
            .args = &.{ "-Dplatform=linux", "-Dwpt-runner-optimize=Debug" },
        },
    },
};

/// No -D options of its own.
pub const Options = struct {};
pub fn declareOptions(b: *std.Build) Options {
    _ = b;
    return .{};
}

/// Nothing to read of the machine.
pub fn resolve(b: *std.Build, target: std.Build.ResolvedTarget, options: Options, probe: *std.Build.Step.Compile) void {
    _ = .{ b, target, options, probe };
}

/// No arguments for a sub-build.
pub fn forwarded(b: *std.Build, options: Options) []const []const u8 {
    _ = .{ b, options };
    return &.{};
}

/// Zig finds what its C needs by itself.
pub fn prepareC(target: std.Build.ResolvedTarget) ?kit_build.PrepareC {
    _ = target;
    return null;
}

/// Nothing more for a finished program or library.
pub fn linkArtifact(module: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    _ = .{ module, target };
}

/// Its implementation links nothing of its own beyond its kit parts.
pub fn bind(impl: *std.Build.Module, target: std.Build.ResolvedTarget, request: platform_build.BindRequest) void {
    _ = .{ impl, target, request };
}

/// A test executable's debug information needs nothing beside it.
pub fn afterTestBuild(b: *std.Build, test_exe: *std.Build.Step.Compile, run: *std.Build.Step.Run, name: []const u8) void {
    _ = .{ b, test_exe, run, name };
}

/// Nothing: the linker writes no pointer of its own to the program's constants
/// but at the program's one address.
pub fn finished(b: *std.Build, exe: *std.Build.Step.Compile) std.Build.LazyPath {
    _ = b;
    return exe.getEmittedBin();
}

/// A program's DWARF is in its ELF file: nothing beside it. It gets a
/// build ID (NT_GNU_BUILD_ID, SHA-1 of the output: the same input gives the
/// same ID), which names its debug information everywhere it goes: the
/// release strips the DWARF into <program>.debug (tools/release/main.zig),
/// a crash report sends the ID with module-relative addresses, and Sentry
/// finds the uploaded .debug file by it (queue 268a). Without one, Sentry
/// has no stable key for a Linux binary.
pub fn installDebugInfo(b: *std.Build, exe: *std.Build.Step.Compile, install: *std.Build.Step) void {
    _ = .{ b, install };
    exe.build_id = .sha1;
}

/// The addresses of the program's segments agree with their places in the file
/// modulo 2 MB, both processors' large page, as the kernel asks before it maps
/// a file's pages as one. The linker's own rule is the smallest page a system
/// may have, 4 KB on x86-64, and the release crane's code lay 0x1001000 bytes
/// from its place. ext4 has a file in memory in pieces of up to 2 MB since
/// Linux 6.16, and a processor remembers such a piece as one address, or 16 KB
/// of it: over the performance suite the first instruction TLB missed 39 % less
/// (GitHub #790). It costs not a byte of the file, which has no padding for it.
/// On the books it can cost memory: the kernel maps the whole piece at the first
/// touch of it. An idle crane whose file was read from the disk by its own start
/// held 27 MB of its code, and 88 when the file had just been written 8 MB at a
/// time; 9 and 39 since what runs until it rests stands together (GitHub
/// #1704). The pages are the file's, which the system has once for every process
/// and takes back when it wants the room.
pub fn layOut(exe: *std.Build.Step.Compile) void {
    exe.link_z_max_page_size = 2 << 20;
}

/// Whether a compile for `target` has no sysroot here to find the system
/// libraries its graph names in (`addStandIns`): a target of the
/// system the stand-ins are built for whose query names its OS or ABI. What
/// the target's query names, not what the host is: `-Dtarget` with the build
/// machine's own triple names both, and gets no search path.
pub fn needsStandIns(target: std.Build.ResolvedTarget) bool {
    const names_os_or_abi = target.query.os_tag != null or target.query.abi != null;
    return target.result.os.tag == .linux and names_os_or_abi;
}

/// The system libraries a module graph names (a kit part's, through the
/// platform's build declaration - none since kit/sqlite links the kit's own
/// SQLite) are resolved when the compiler starts, even
/// for a compile that links nothing (-fno-emit-bin). The compiler searches
/// the build machine's own library directories only for a target that leaves
/// both its OS and its ABI to the build machine; a target that names either
/// has no sysroot to find them in: "unable to find dynamic system library
/// 'sqlite3' ... searched paths: none", before any Zig is analysed. That is
/// every cross-compile, and also a target that names the build machine's own
/// triple: the x86-64 half of check-linux failed that way on an x86-64 host
/// until this function stopped asking whether the host is another OS or
/// architecture (lane build3, 2026-11-13).
///
/// So a compile-only check of such a Linux target gets empty shared
/// libraries of those names, built from an empty file into the build's own
/// output (the cache, never the source tree) and put on that check's own root
/// module, which nothing else imports. They satisfy name resolution and
/// nothing else: no artifact that links may receive them (build() asserts
/// that neither compile-only check is asked for its binary), and anything
/// linked for Linux needs the real libraries - a test executable bound to
/// such a target is compiled only, by a twin (the root build's
/// targetCheckOf). A real Linux
/// sysroot replaces them - pass its libraries instead and delete this
/// function.
pub fn addStandIns(b: *std.Build, module: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    if (!needsStandIns(target)) return;
    const empty = b.addWriteFiles().add("stub.zig", "");
    for (kitParts(target.result)) |part| for (part.system_libraries) |library| {
        const stub = b.addLibrary(.{
            .name = library,
            .linkage = .dynamic,
            .root_module = b.createModule(.{ .root_source_file = empty, .target = target }),
        });
        module.addLibraryPath(stub.getEmittedBinDirectory());
    };
}

/// The C library has several names for some of its variables, and a program reads one: `environ`,
/// which is `__environ` to the library itself. Such a variable has its place in the program, and the
/// linker tells the library of it. Zig's own (0.17.1) does that for the one name that the program
/// has: the library writes to a place of its own, and `environ` stays empty. So the program has the
/// place here, under all three.
pub fn besidePatched(b: *std.Build, target: std.Build.ResolvedTarget) ?std.Build.LazyPath {
    if (!target.result.isGnuLibC()) return null;
    const names = b.addWriteFiles().add("library_names.s",
        \\.data
        \\.balign 8
        \\.globl environ
        \\.globl __environ
        \\.globl _environ
        \\.type environ, %object
        \\.type __environ, %object
        \\.type _environ, %object
        \\.size environ, 8
        \\.size __environ, 8
        \\.size _environ, 8
        \\environ:
        \\__environ:
        \\_environ:
        \\.quad 0
        \\.section .note.GNU-stack,"",%progbits
        \\
    );
    const object = b.addObject(.{ .name = "library_names", .root_module = b.createModule(.{ .target = target, .optimize = .debug }) });
    object.root_module.addAssemblyFile(names);
    return object.getEmittedBin();
}
