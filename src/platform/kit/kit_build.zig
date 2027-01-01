//! THE KIT'S BUILD SIDE (docs/platform-protocol.md 10;
//! tmp/plans/build-protocol-design.md 2.4). The platform kit is not an
//! adapter, but its C libraries are the platform's, so they are built here
//! and in the build files beside the parts that link them, never in the
//! root build.zig (the user, 2026-11-12: no engine or platform code in
//! build.zig):
//!
//!   curl/curl_build.zig                  libcurl, with the BoringSSL, zlib and nghttp2 it links; mbedTLS
//!   curl/boringssl_build.zig             BoringSSL, Chrome's TLS library (the network's, queue 276)
//!   brotli/brotli_build.zig              Brotli, the RFC 7932 codec
//!   image_codecs/image_codecs_build.zig  the testing image codecs (libjpeg-turbo, libwebp, dav1d, Expat, NanoSVG)
//!   sqlite/sqlite_build.zig              SQLite, kit/sqlite's storage engine
//!
//! The root build reaches this file through the platform protocol's build
//! side (src/platform/platform_build_protocol.zig `kit`) and names no
//! library.
//!
//! Run by `zig build`'s configure step, not compiled into Crane: std and
//! build files only.
const std = @import("std");

/// The parts' build files.
pub const curl = @import("curl/curl_build.zig");
pub const boringssl = @import("curl/boringssl_build.zig");
pub const brotli = @import("brotli/brotli_build.zig");
pub const image_codecs = @import("image_codecs/image_codecs_build.zig");
pub const sqlite = @import("sqlite/sqlite_build.zig");

/// What a C compile or a C-header translation for the target needs beyond
/// what Zig finds by itself - a system root's headers, libraries and
/// frameworks - supplied by the platform that answers for the target
/// (the design's `prepareC`, 2.4); null when it needs nothing. The kit calls
/// it wherever it makes C for the target, and knows nothing of what it adds.
pub const PrepareC = struct {
    /// For a module that compiles or links C.
    module: *const fn (module: *std.Build.Module) void,
    /// For every compile reachable from a step: a library's own and the
    /// libraries it links, which are artifacts of their own.
    graph: *const fn (step: *std.Build.Step) void,
    /// For a translation of C headers to Zig (`addTranslateC`).
    translate: *const fn (translate: *std.Build.Step.TranslateC) void,
};

/// A C header set translated to Zig by the build: what a file's `@cImport`
/// was, before Zig 0.17 removed `@cImport` (roadmap zig-017; Step.TranslateC
/// is deprecated in 0.17 but present). The file
/// imports the result by name (`const c = @import("curl_c");`).
///
/// `@cImport` translated against its module's include paths and C macros; a
/// translate-c step sees only its own, so each set names them: `libs`'
/// installed headers (what linkLibrary gave the module), `macros` (what
/// addCMacro gave it), `system_libs` (linkSystemLibrary's pkg-config flags)
/// and what the target's C preparation adds (`prepare`: for aarch64-ios, the
/// SDK's usr/include - which kit/posix's time.h never had, the iOS lib-full
/// break since de4a36b9529a).
///
/// ONE module per header set per graph: two translate-c modules with the same
/// inputs have the same output file, and a file in two modules of one compile
/// is an error. So a set two importers in one graph share is made once and
/// handed to both (the root build's PlatformBinding.c_time, for tests/platform).
///
/// Translated as Debug: none of these headers tests __OPTIMIZE__ or NDEBUG
/// (curl 8.18, mbedTLS 3.6.6, Brotli, image_codecs.h and <time.h>; checked
/// 2026-10-29), so the result is the same in every mode the importers build.
pub const CImport = struct {
    includes: []const []const u8,
    libs: []const *std.Build.Step.Compile = &.{},
    macros: []const [2][]const u8 = &.{},
    system_libs: []const []const u8 = &.{},
};

/// The C++ standard library the product holds - the engine's (the engine
/// build protocol's `cxxLibrary`, which the root build hands over unnamed):
/// what any C++ the kit compiles is compiled against and links, so the
/// binary holds one C++ library (BoringSSL, curl/boringssl_build.zig, is
/// C++ throughout).
pub const CxxLibrary = struct {
    /// Every C++ source's flags for it: its -D configuration, -nostdinc++.
    flags: []const []const u8,
    /// Its headers, as -I directories before any other.
    include_dirs: []const std.Build.LazyPath,
    /// Its archives or shared libraries, by path, for an artifact that holds
    /// such C++.
    link_objects: []const std.Build.LazyPath,
    /// System libraries an artifact links for it.
    system_libraries: []const []const u8 = &.{},
};

/// The threading configuration buildStaticLibcurl compiles mbedTLS with, which
/// every translation of its headers must see too.
pub const mbedtls_threading_macros = [_][2][]const u8{ .{ "MBEDTLS_THREADING_C", "" }, .{ "MBEDTLS_THREADING_PTHREAD", "" } };

/// `spec`'s header set, translated for `target` (see CImport), as a module.
pub fn cImport(b: *std.Build, name: []const u8, target: std.Build.ResolvedTarget, prepare: ?PrepareC, spec: CImport) *std.Build.Module {
    var text: std.ArrayList(u8) = .empty;
    for (spec.includes) |include| text.print(b.allocator, "#include <{s}>\n", .{include}) catch @panic("OOM");
    const header = b.addWriteFiles().add(b.fmt("{s}.h", .{name}), text.items);
    const translate = b.addTranslateC(.{ .root_source_file = header, .target = target, .optimize = .Debug, .link_libc = true });
    for (spec.libs) |lib| translate.addIncludePath(lib.getEmittedIncludeTree());
    for (spec.macros) |macro| translate.defineCMacro(macro[0], macro[1]);
    for (spec.system_libs) |lib| translate.linkSystemLibrary(lib, .{});
    if (prepare) |p| p.translate(translate);
    return translate.createModule();
}

/// The C sanitizer a kit library keeps whatever the modes of the build that
/// links it say - what the root build's checkLinkedC holds it to: libcurl's
/// own sources', in every mode (curl_build.zig `libcurl_sanitize_c`, which
/// says why), and zlib's in a build of the kit as shipped (`as_shipped`:
/// the release builds; curl_build.zig `shipped_zlib_sanitize_c`, which says
/// why). Null for every other library and build, which takes its build's.
pub fn expectedSanitizer(library: []const u8, as_shipped: bool) ?std.zig.SanitizeC {
    if (std.mem.eql(u8, library, "curl")) return curl.libcurl_sanitize_c;
    if (as_shipped and std.mem.eql(u8, library, "z")) return curl.shipped_zlib_sanitize_c;
    return null;
}

/// How the pinned toolchain's linker can optimize a program for `target` at
/// link time - what a build that asks for it (build_mode.zig
/// `RunnerModes.linkTimeOptimization`) gets there - or null: not at all. A
/// list of the targets it works on: any other gets none until it is tried.
///
/// - Linux and macOS, x86_64 and arm64: as one program, by a step of its own
///   (`optimizeAtLink`). On arm64 the link leaves the loops as they come
///   (`vectorizesAtLink`).
pub fn linkTimeOptimization(target: std.Target) ?std.zig.LtoMode {
    switch (target.os.tag) {
        .linux, .macos => {},
        else => return null,
    }
    return switch (target.cpu.arch) {
        .x86_64, .aarch64 => .full,
        else => null,
    };
}

/// Whose C library a program for `target` is linked with, as tools/release/host_runtime.zig is told it: what that library has is not taken from Zig.
pub fn cLibraryOf(target: std.Target) []const u8 {
    return @tagName(target.os.tag);
}

/// Whether the optimizer that makes a program for `target` one at its link
/// vectorizes its loops. LLVM's first optimization of the program leaves them to it on
/// every target (tools/llvm_parts/program_in_parts.zig `release_flags`).
///
/// Not on arm64. LLVM's loop vectorizer stops the toolchain there on an
/// assertion of its own (LLVM 22, llvm/lib/Transforms/Vectorize/
/// LoopVectorize.cpp, computeBestVF: "VPlan cost model and legacy cost model
/// disagreed"): two of its cost models name different widths for one loop.
/// GitHub #746 has the reduced case. Nothing vectorizes them there, as in a
/// program that the compiler makes by itself: Zig 0.17.1 has LLVM's loop
/// vectorizer switched off (src/zig_llvm.cpp, for llvm/llvm-project#186922).
/// To look at again when the pinned toolchain changes: remove the
/// test's line, and build the release crane for arm64 Linux.
pub fn vectorizesAtLink(target: std.Target) bool {
    return target.cpu.arch != .aarch64;
}

/// How many parts the linker makes the machine code of a program for `target`
/// in, where it is asked for that (`optimizeAtLink`). Eight is measured on the
/// release crane (GitHub #805): four held 19.2 GB at their most where eight held
/// 17.3, took no less time, and gave a program of the same speed.
///
/// One for a Mac. (What ships is made in parts there too, by a tool that knows
/// of these two things: tools/llvm_parts/cut.zig.)
///
/// What one part has and another uses gets a name for the whole link, the
/// functions among it that were private by then, and of those LLVM may have
/// changed how they take their arguments. Some are functions of a C++
/// header that the engine's library has as well. Zig's Mach-O link gave its calls of
/// `std::vector<uint8_t>::emplace_back(const uint8_t&)` Crane's, which took the
/// byte itself where the engine passes its address: the DevTools protocol then refused
/// each array and each null (GitHub #1394). An ELF link has read the libraries
/// before it optimizes, and leaves what they use as it is.
///
/// And for x86-64 LLVM keeps a table of addresses as their distances from the
/// table (RelLookupTableConverter), and Mach-O has no distance to what another
/// object has: "symbol '___anon_1586276' can not be undefined in a subtraction
/// expression".
pub fn linkTimeParts(target: std.Target) u8 {
    return if (target.ofmt == .macho) 1 else 8;
}

/// Whether the last link of a program for `target` puts its functions in the
/// order of their use, by the list in its counted profile
/// (tools/release/by_use.zig, GitHub #1704). Zig's Mach-O linker takes no
/// script; and what macOS says that a process holds leaves out the pages that
/// it shares with a file.
pub fn arrangesByUse(target: std.Target) bool {
    return target.ofmt == .elf;
}

/// A program that is optimized as a whole (`optimizeAtLink`).
pub const LinkedCode = struct {
    name: []const u8,
    target: std.Target,
    /// tools/release/counted_profile.zig, which runs the optimizer and reads
    /// what it made.
    tool: *std.Build.Step.Compile,
    /// Its LLVM code: the engine adapter's own C++, and Crane's Zig after
    /// LLVM's first optimization (tools/llvm_parts/program_in_parts.zig `code`).
    code: []const std.Build.LazyPath,
    /// Every archive of machine code it is linked with. What they use of the
    /// code, or define as well (a function of a C++ header), stays a symbol the
    /// link can choose between; all the rest becomes private to the program, as
    /// in any link of an executable. An archive left out here fails the link:
    /// its copy of a header's function is taken, and the program's own, private
    /// by then, is thrown away under the code that calls it ("relocation refers
    /// to a symbol in a discarded section").
    archives: []const std.Build.LazyPath,
    /// The machine code of the rest of the program, which is made already: what never runs
    /// (tools/llvm_parts/program_in_parts.zig `Code.rest`). What it uses of `code` stays a symbol, as
    /// for an archive.
    beside: []const std.Build.LazyPath = &.{},
    /// What the optimizer is told of how often its blocks run.
    counts: Counts = .none,
    /// How much of a counted profile must fit, in percent: with less the report
    /// says that the profile is too old (tools/counted_bar.zig).
    least_counted_percent: u8,
    /// How many bytes its optimization may hold, when it leaves the machine code to others
    /// (`std.Build.Step.max_rss`); 0 says nothing.
    memory: u64 = 0,
};

/// How often the blocks of a program run, for the optimizer that makes it one
/// (GitHub #790). tools/release/counted_profile.zig, which runs the optimizer
/// then, says what a counted profile is and how one is made.
pub const Counts = union(enum) {
    /// Nobody says, and the optimizer guesses.
    none,
    /// This profile does.
    profile: std.Build.LazyPath,
    /// The program is the one that a profile is recorded in: its blocks count
    /// themselves.
    record,
};

/// Has the link of a program that a counted profile is recorded in
/// (`Counts.record`) keep the records that say which counters are whose. The
/// recorder reads them from the program's file, and nothing in the program
/// names them. LLVM marks them as needed wherever their function is, which
/// an ELF link heeds; Zig's Mach-O link drops them with what is not used.
pub fn keepRecords(exe: *std.Build.Step.Compile) void {
    if (exe.root_module.resolved_target.?.result.ofmt == .macho) exe.link_gc_sections = false;
}

/// What the link of `program`'s objects is called in the build. Not the
/// program's name, which its compile has: a build host learns by a name what
/// the step takes, and the two take very different amounts. A Mach-O program
/// has it all the same: the linker writes the name into the program's signature,
/// and its debug information is a bundle of that name (`<name>.dSYM`).
pub fn linkName(b: *std.Build, target: std.Target, program: []const u8) []const u8 {
    return if (target.ofmt == .macho) program else b.fmt("{s}-linked", .{program});
}

/// The name of `target` among the counted profiles: `<architecture>-<system>`.
/// The programs of two targets with one name have the same functions, but for
/// what the compiler makes of them on another processor of the kind.
pub fn countedName(b: *std.Build, target: std.Target) []const u8 {
    return b.fmt("{t}-{t}", .{ target.cpu.arch, target.os.tag });
}

/// The targets, by those names, that build.zig.zon's package `counted_profile`
/// has a profile of: `<name>.profile`, recorded on that target.
pub const counted_targets = [_][]const u8{ "x86_64-linux", "aarch64-linux", "aarch64-macos", "x86_64-macos" };

/// What `optimizeAtLink` makes, and `finish` reads.
pub const Whole = struct {
    leaves: Leaves,
    /// The names of its functions, one a line.
    functions: ?std.Build.LazyPath = null,
    /// With a profile: how much of it the program has.
    counted: ?std.Build.LazyPath = null,
};

/// What the optimization of a program leaves.
pub const Leaves = union(enum) {
    /// LLVM's own code of the program, after the last optimization, in one file. Its machine code
    /// is made of parts of that, each in a process of its own (tools/llvm_parts/program_in_parts.zig
    /// `machineCode`).
    code: std.Build.LazyPath,
    /// The machine code, in `linkTimeParts` objects.
    objects: []const std.Build.LazyPath,
};

/// What the last link gets of an optimized program.
pub const Optimized = struct {
    /// The machine code, an object for each part.
    objects: []const std.Build.LazyPath,
    /// With a profile: how much of it the program has, in a line of text.
    report: ?std.Build.LazyPath = null,
    /// Of the program that a profile is recorded in: its functions' names, one
    /// a line.
    functions: ?std.Build.LazyPath = null,
    /// `LinkedCode.archives`, in their order, for the last link: with a profile,
    /// copies in which the functions that it lists by their use are marked, as
    /// they are in `objects` (GitHub #1704). Null: the last link takes the
    /// archives themselves.
    archives: ?[]const std.Build.LazyPath = null,
    /// The linker's script that puts the marked functions in front.
    script: ?std.Build.LazyPath = null,
};

/// A program optimized as a whole (`linkTimeOptimization`). It is the optimization a compile
/// step's `lto` asks of the linker, the same passes over the same code. `--disable-verify`
/// leaves out LLVM's check of itself, that the code between its passes is well formed (half a
/// minute here): nothing in the program goes with it.
///
/// Told to leave `code`, the step ends there. Told to leave `objects`, the linker goes on to
/// the machine code, and holds the whole program beside each thread that makes some (GitHub
/// #805, #2039). A process for each part has to make the same objects of the code. It is told
/// in other words (`machineCodeFlags`), and another process divides the program; so a test
/// holds one to the other (tests/release/counted_profile_test.zig).
///
/// The step is a link of the executable that lacks its libraries: only what is asked for is kept.
///
/// For macOS it is the toolchain's ELF linker as well. The code says itself what machine it
/// is for, so the objects are Mach-O ones, and Zig's own linker links them with the rest. The
/// ELF linker reads no Mach-O library: the tool reads what they take from the code
/// (tools/release/taken_symbols.zig).
pub fn optimizeAtLink(b: *std.Build, linked: LinkedCode, leaves: std.meta.Tag(Leaves)) Whole {
    const macho = linked.target.ofmt == .macho;
    const run = b.addRunArtifact(linked.tool);
    run.setName(b.fmt("optimize {s} as one program", .{linked.name}));
    run.addArg("optimize");
    var made: Whole = .{ .leaves = undefined };
    switch (linked.counts) {
        .none => {},
        .profile => |file| {
            run.addPrefixedFileArg("--profile=", file);
            _ = run.addPrefixedOutputFileArg("--indexed=", b.fmt("{s}.profdata", .{linked.name}));
            made.counted = run.addPrefixedOutputFileArg("--report=", b.fmt("{s}.counted", .{linked.name}));
            run.addArg(b.fmt("--least={d}", .{linked.least_counted_percent}));
        },
        .record => run.addArg("--record=true"),
    }
    if (linked.counts != .none) {
        made.functions = run.addPrefixedOutputFileArg("--functions=", b.fmt("{s}.functions", .{linked.name}));
        for (linked.code) |file| run.addPrefixedFileArg("--code=", file);
    }
    if (macho) run.addArg("--format=macho");
    _ = run.addPrefixedOutputFileArg("--taken=", b.fmt("{s}.taken", .{linked.name}));
    for (linked.archives) |file| run.addPrefixedFileArg("--library=", file);
    for (linked.beside) |file| run.addPrefixedFileArg("--beside=", file);
    run.addArg("--");
    run.addFileArg(.zig_exe);
    run.addArgs(&.{ "ld.lld", "--lto-O3", "-O3", "--disable-verify" });
    // What the compiler itself tells the linker about the target.
    if (linked.target.cpu.arch == .x86_64) run.addArgs(&.{ "-mllvm", "-float-abi=hard" });
    if (!vectorizesAtLink(linked.target)) run.addArgs(&.{ "-mllvm", "-vectorize-loops=false" });
    // A Mach-O name begins with an underscore, and its code runs at any address.
    if (macho) run.addArgs(&.{ "-m", if (linked.target.cpu.arch == .aarch64) "aarch64linux" else "elf_x86_64", "-pie", "--entry=_main" }) else run.addArg("--entry=main");
    run.addArg("--unresolved-symbols=ignore-all");
    switch (leaves) {
        .code => {
            run.step.max_rss = linked.memory;
            run.addArg("--lto-emit-llvm");
            made.leaves = .{ .code = run.addPrefixedOutputFileArg("-o", b.fmt("{s}.optimized.bc", .{linked.name})) };
        },
        .objects => {
            const flags = machineCodeFlags(b, linked.target, linked.counts);
            for (flags, 0..) |flag, i| if (std.mem.eql(u8, flag, "-mllvm")) run.addArgs(flags[i..][0..2]);
            const objects = b.allocator.alloc(std.Build.LazyPath, linkTimeParts(linked.target)) catch @panic("OOM");
            run.addArgs(&.{ b.fmt("--lto-partitions={d}", .{objects.len}), "-o", "/dev/null" });
            // The linker writes one object a part: "<name>.o", "<name>.o1", "<name>.o2".
            const first = run.addPrefixedOutputFileArg("--lto-obj-path=", b.fmt("{s}.o", .{linked.name}));
            // Each under a name that says what it is.
            const named = b.addWriteFiles();
            for (objects, 0..) |*object, part| {
                const written = if (part == 0) first else first.dirname().path(b, b.fmt("{s}.o{d}", .{ linked.name, part }));
                object.* = named.addCopyFile(written, b.fmt("{s}-{d}.o", .{ linked.name, part }));
            }
            made.leaves = .{ .objects = objects };
        },
    }
    for (linked.code) |file| run.addFileArg(file);
    if (!macho) for ([_][]const std.Build.LazyPath{ linked.beside, linked.archives }) |files| for (files) |file| run.addFileArg(file);
    return made;
}

/// What LLVM is told when it makes the machine code of a program for `target` that is optimized as
/// a whole, in clang's words: what the linker would tell it.
pub fn machineCodeFlags(b: *std.Build, target: std.Target, counts: Counts) []const []const u8 {
    var flags: std.ArrayList([]const u8) = .empty;
    const add = struct {
        fn add(owner: *std.Build, list: *std.ArrayList([]const u8), more: []const []const u8) void {
            list.appendSlice(owner.allocator, more) catch @panic("OOM");
        }
    }.add;
    const macho = target.ofmt == .macho;
    // A Mach-O program runs at any address. In ELF each function and each variable is a piece
    // of its own, which the last link may put anywhere or leave out.
    add(b, &flags, if (macho) &.{"-fPIC"} else &.{ "-fno-pic", "-ffunction-sections", "-fdata-sections" });
    if (counts == .profile) {
        // Which blocks follow each other: by the calls and jumps that were counted
        // ("extended TSP", Newell and Pupyrev, 2020).
        add(b, &flags, &.{ "-mllvm", "-enable-ext-tsp-block-placement=1" });
        // And for an ELF program: what never ran of a function that did stands apart
        // from it. (LLVM has no place for that in a Mach-O program: "Cannot switch to
        // a null section!".) Without the second option it also moves what ran seldom
        // beside all the rest of the program, which is most of what a page uses that
        // is not in a loop: the parts of one short function would lie in two places.
        if (!macho) add(b, &flags, &.{ "-mllvm", "-enable-split-machine-functions", "-mllvm", "-mfs-psi-cutoff=0" });
    }
    return flags.items;
}

/// Has the finished `objects` of `linked` read before the last link gets them. The build fails
/// when one shows the last link a function that the optimizer took for the program's own
/// under a name that a library uses or has (GitHub #1394).
///
/// A profile also says what of the program runs until it rests and what while
/// pages are open. The tool marks that in copies of the objects and of the
/// archives, and the last link puts it in front (`arrangesByUse`).
pub fn finish(b: *std.Build, linked: LinkedCode, whole: Whole, optimized_objects: []const std.Build.LazyPath) Optimized {
    // What runs first, so that a link which puts functions down as the objects have them keeps it together.
    const objects = std.mem.concat(b.allocator, std.Build.LazyPath, &.{ optimized_objects, linked.beside }) catch @panic("OOM");
    const run = b.addRunArtifact(linked.tool);
    run.setName(b.fmt("read the machine code of {s}", .{linked.name}));
    run.addArg("finish");
    if (linked.target.ofmt == .macho) run.addArg("--format=macho");
    const read = b.allocator.alloc(std.Build.LazyPath, objects.len) catch @panic("OOM");
    for (objects, read, 0..) |object, *made, i| {
        run.addPrefixedFileArg("--object=", object);
        made.* = run.addPrefixedOutputFileArg("--made=", b.fmt("{s}-{d}.o", .{ linked.name, i }));
    }
    var optimized: Optimized = .{ .objects = read, .functions = whole.functions };
    for (linked.archives) |file| run.addPrefixedFileArg("--library=", file);
    if (linked.counts == .profile) {
        run.addPrefixedFileArg("--counted=", whole.counted.?);
        optimized.report = run.addPrefixedOutputFileArg("--report=", b.fmt("{s}.counted", .{linked.name}));
        if (arrangesByUse(linked.target)) {
            run.addPrefixedFileArg("--profile=", linked.counts.profile);
            run.addPrefixedFileArg("--functions=", whole.functions.?);
            for (linked.beside) |file| run.addPrefixedFileArg("--beside=", file);
            const arranged = b.allocator.alloc(std.Build.LazyPath, linked.archives.len) catch @panic("OOM");
            for (arranged, 0..) |*file, i| file.* = run.addPrefixedOutputFileArg("--arranged=", b.fmt("{s}-library-{d}.a", .{ linked.name, i }));
            optimized.archives = arranged;
            optimized.script = b.path("tools/release/by_use.ld");
        }
    }
    return optimized;
}

/// Whether an unoptimized program for `target` is compiled with a section for
/// each of its functions. A list of the targets that need it.
///
/// The compiler writes all functions of a program into one section, and LLVM's
/// assembler works on a section as a whole.
///
/// - arm64: it puts the distance into a call inside a section itself (GitHub
///   #935). A call reaches 128 MiB either way, so once the unoptimized code of
///   a program is larger than that, the compile ends with "fixup value out of
///   range" and names no place. Between two sections a call is left to the
///   linker, which puts a longer jump on the way where one is needed (LLD's
///   range extension thunks).
/// - x86-64: it takes short jumps first and makes those long that do not reach,
///   in rounds until none changes, and goes over the whole section in each
///   (GitHub #1900). The function that installs WebGL 2's 560 members has a jump
///   to its end for each, and needs 560 rounds. With the other 68,000 functions
///   of a part in its section that was more than half of LLVM's work for it.
/// - macOS: no. In Mach-O each function is a piece of its own to the linker,
///   sections or not, and every call between two of them is left to it.
pub fn sectionPerFunction(target: std.Target) bool {
    return target.ofmt == .elf;
}

/// -Dsystem-curl: the kit's system-library option, by name, and as a
/// command-line flag (the root build's check-configure-cache configures with
/// it).
const system_library_option = "system-curl";
pub const system_library_flag = "-D" ++ system_library_option;

/// The import name under which `fetch` reaches the kit's network connection
/// share (kit/curl/share.zig) until transfers move behind the platform's
/// port; the tests that reach it import it under the same name.
pub const network_share_import = "kit_curl_share";

/// One module graph's C libraries, as the kit builds them for it
/// (`libraries`): each graph's own artifacts, in its mode and C sanitizer
/// (curl/curl_build.zig copyCLibrary says why they are never shared).
pub const Libraries = struct {
    brotli: ?brotli.BrotliLibraries,
    image_codecs: ?*std.Build.Step.Compile,
    /// The kit's libcurl, the BoringSSL it links and the mbedTLS beside it;
    /// null with the system library (Options.system_library) or when the
    /// lazy dependencies are not fetched yet.
    static_libcurl: ?curl.StaticLibcurl,
    /// SQLite (sqlite/sqlite_build.zig), which a platform's kit/sqlite part
    /// links (platform_build_protocol.zig KitPart.kit_libraries); null when
    /// the lazy dependency is not fetched yet.
    sqlite: ?*std.Build.Step.Compile,
    /// BoringSSL (curl/boringssl_build.zig), built wherever the kit builds
    /// libcurl; null with the system library or before the lazy dependency
    /// is fetched.
    boringssl: ?boringssl.Libraries,

    /// The mbedTLS the kit builds beside libcurl - WebCrypto's, kit/posix's
    /// TLS server's and the tests' TLS servers' (libcurl speaks BoringSSL
    /// since queue 276) - or null.
    pub fn mbedtlsLibrary(self: Libraries) ?*std.Build.Step.Compile {
        return if (self.static_libcurl) |static| static.mbedtls else null;
    }
};

/// What `libraries` is asked to build.
pub const LibrariesRequest = struct {
    options: Options,
    /// Also make the step that installs the image codecs for any target
    /// (`platform-image-codecs`): the shared graph's libraries only.
    image_codecs_step: bool = false,
    /// The C++ standard library the product holds, which the kit's C++
    /// compiles against; null when the build's engine names none (BoringSSL
    /// then fails to build, saying so).
    cxx: ?CxxLibrary = null,
    /// tools/c_units.zig, which looks at the files of the units (`inUnits`): each library adds its own.
    units: *std.Build.Step.Run,
    /// The libraries are built as they ship (build_mode.RunnerModes.
    /// kit_as_shipped: the release builds).
    as_shipped: bool = false,
};

/// A graph's C libraries for `target`, in `mode` with `sanitize_c` (null:
/// Zig's default for the mode), prepared for the target's C: Brotli, the
/// image codecs, BoringSSL, libcurl with it, zlib and nghttp2 (and mbedTLS
/// beside it), and SQLite, in that order - every call builds artifacts of
/// its own.
pub fn libraries(b: *std.Build, target: std.Build.ResolvedTarget, mode: std.builtin.OptimizeMode, sanitize_c: ?std.zig.SanitizeC, prepare: ?PrepareC, request: LibrariesRequest) Libraries {
    const brotli_libraries = brotli.buildBrotli(b, target, mode, sanitize_c, prepare);
    const codecs = image_codecs.buildImageCodecs(b, target, mode, sanitize_c, request.units, prepare);
    if (request.image_codecs_step) {
        const image_codecs_step = b.step("platform-image-codecs", "Build the testing JPEG, WebP, AV1 and SVG libraries (also for cross targets)");
        if (codecs) |library| image_codecs_step.dependOn(&b.addInstallArtifact(library, .{}).step);
    }
    const boringssl_libraries: ?boringssl.Libraries = if (request.options.system_library) null else boringssl.build(b, target, mode, sanitize_c, request.cxx, request.units, prepare);
    const static_libcurl: ?curl.StaticLibcurl = if (boringssl_libraries) |tls| curl.buildStaticLibcurl(b, target, mode, request.options.http2, sanitize_c, request.as_shipped, tls, request.units, prepare) else null;
    const sqlite_library = sqlite.buildSqlite(b, target, mode, sanitize_c, prepare);
    const made: Libraries = .{ .brotli = brotli_libraries, .image_codecs = codecs, .static_libcurl = static_libcurl, .sqlite = sqlite_library, .boringssl = boringssl_libraries };
    const tls = boringssl_libraries;
    const all = [_]?*std.Build.Step.Compile{
        codecs,
        sqlite_library,
        made.mbedtlsLibrary(),
        if (brotli_libraries) |both| both.encoder else null, // and the dictionary, which it links
        if (static_libcurl) |static| static.libcurl else null,
        if (tls) |each| each.ssl else null,
        if (tls) |each| each.crypto else null,
        if (tls) |each| each.pki else null,
        if (tls) |each| each.verifier else null,
    };
    for (all) |one| {
        const library = one orelse continue;
        if (inPieces(target.result, mode)) takeApart(library);
        if (mode != .debug) linesOnly(library);
    }
    return made;
}

/// Has the C files of `library`, and of each that it links, compiled with this to be said to a
/// debugger: the names of the functions, their lines, and which one was copied into which, and
/// nothing of types and variables (GitHub #2039). It is what a crash report says of a release.
/// Crane's own code says the same (tools/llvm_parts/lines.zig).
///
/// Not the C++ files: of a function that was copied clang would then say its last name alone,
/// `New` for `Local<Object>::New`. Told to say all of it (`-fdebug-info-for-profiling`) it
/// copies other functions than it does without the word.
fn linesOnly(library: *std.Build.Step.Compile) void {
    const b = library.step.owner;
    const lines_only = "-gline-tables-only";
    for (library.root_module.link_objects.items) |*object| switch (object.*) {
        .c_source_files => |files| {
            for (files.files) |file| {
                if (!isC(file)) break;
            } else {
                if (says(files.flags, lines_only)) continue;
                // Another list, never a change of this one (`inUnits`).
                const own = b.allocator.create(std.Build.Module.CSourceFiles) catch @panic("OOM");
                own.* = files.*;
                own.flags = std.mem.concat(b.allocator, []const u8, &.{ files.flags, &.{lines_only} }) catch @panic("OOM");
                object.* = .{ .c_source_files = own };
            }
        },
        .c_source_file => |file| {
            const path = switch (file.file) {
                .cwd_relative => |path| path,
                inline else => |of| of.sub_path,
            };
            if (!isC(path) or says(file.flags, lines_only)) continue;
            const own = b.allocator.create(std.Build.Module.CSourceFile) catch @panic("OOM");
            own.* = file.*;
            own.flags = std.mem.concat(b.allocator, []const u8, &.{ file.flags, &.{lines_only} }) catch @panic("OOM");
            object.* = .{ .c_source_file = own };
        },
        .other_step => |other| if (!other.isDynamicLibrary()) linesOnly(other),
        .static_path, .assembly_file, .win32_resource_file, .system_lib => {},
    };
}

fn isC(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".c");
}

fn says(flags: []const []const u8, flag: []const u8) bool {
    return for (flags) |one| {
        if (std.mem.eql(u8, one, flag)) break true;
    } else false;
}

/// Whether each function and each constant of a C library for `target` in `mode`
/// has a section of its own. To the linker a section is one piece: a program has
/// all of it or nothing, and it stands in one place. A file of C code is one
/// piece unless its compile is asked for more, so a program had the whole of
/// SQLite, and none of it could stand with what the program runs at the same
/// time (tools/release/by_use.zig; GitHub #1868).
///
/// - Debug: no. Nothing is left out of such a program, and its link goes through
///   every section.
/// - macOS: no word is needed. In Mach-O each function is a piece of its own.
pub fn inPieces(target: std.Target, mode: std.builtin.OptimizeMode) bool {
    return target.ofmt == .elf and mode != .debug;
}

/// Has `library`, and each that it links, built in pieces (`inPieces`).
pub fn takeApart(library: *std.Build.Step.Compile) void {
    library.link_function_sections = true;
    library.link_data_sections = true;
    for (library.root_module.link_objects.items) |object| switch (object) {
        .other_step => |other| if (!other.isDynamicLibrary()) takeApart(other),
        else => {},
    };
}

/// How many C or C++ files one library may have compiled one by one. A library
/// with more has them compiled in units (`inUnits`), or says why not (the root
/// build's check-c-files).
pub const most_one_by_one = 64;

/// The libraries with more that stay as they are.
pub const one_by_one = [_][]const u8{
    // libjpeg-turbo compiles one text three times, for samples of 8, 12 and 16
    // bits: each of its files gives the same macros and functions another meaning.
    "jpeg",
    // The assembler of the x86-64 picture decoder, a program for the machine that
    // builds. A tenth of its files have structures of one name.
    "nasm",
};

/// Has the C and C++ files of `library` compiled in units. A unit is a file that
/// includes up to `unit_size` of them, in their order, and is compiled as one.
///
/// What the compile of a small file does is mostly to read headers, and they are
/// the same for each file of a library: the C++ library's for BoringSSL's 318
/// files, the one of arm64's vector instructions for mbedTLS's 108. A unit reads
/// them once (GitHub #1453).
///
/// `alone` are the files that stand in no unit. A new version of the library may
/// bring one more of either kind, and the build says which:
///
/// - It gives a name of its own (a static function, a structure) to another thing than a
///   file of the library that comes before it: its compile fails.
/// - It gives a macro another meaning, or a header does that it alone reads. The files
///   after it would have the new one, so the compile of a unit fails there.
/// - It says to the headers what it wants of them, by a macro before the first one. In a
///   unit they have been read by then, and the file gets something else without a word:
///   `check` fails.
///
/// `check`: tools/c_units.zig, which is given the files. The lints have it.
pub fn inUnits(library: *std.Build.Step.Compile, check: *std.Build.Step.Run, alone: []const []const u8) void {
    const module = library.root_module;
    const b = module.owner;
    var others: std.ArrayList(std.Build.Module.AddCSourceFilesOptions) = .empty;
    var number: usize = 0;
    for (module.link_objects.items) |*object| {
        const files = switch (object.*) {
            // Not what this function has written.
            .c_source_files => |files| if (files.root == .generated) continue else files,
            else => continue,
        };
        const parted = unitsOf(b.allocator, files.files, alone, unit_size) catch @panic("OOM");
        if (parted.units.len == 0) continue;
        check.addPrefixedDirectoryArg("--root=", files.root);
        const names = b.allocator.alloc([]const u8, parted.units.len) catch @panic("OOM");
        const written = b.addWriteFiles();
        for (names, parted.units) |*name, unit| {
            name.* = b.fmt("{s}-unit-{d}{s}", .{ library.name, number, unit.extension });
            var text: std.ArrayList(u8) = .empty;
            for (unit.files) |file| text.print(b.allocator, "#include \"{s}\"\n", .{file}) catch @panic("OOM");
            _ = written.add(name.*, text.items);
            check.addArgs(unit.files);
            for (unit.files) |file| check.addFileInput(files.root.path(b, file));
            number += 1;
        }
        // Another list, never a change of this one: a library that a dependency's
        // build made has its list in common with every copy (curl_build.zig
        // copyCLibrary).
        const own = b.allocator.create(std.Build.Module.CSourceFiles) catch @panic("OOM");
        own.* = files.*;
        own.root = written.getDirectory();
        own.files = names;
        own.flags = std.mem.concat(b.allocator, []const u8, &.{ files.flags, &.{"-Werror=macro-redefined"} }) catch @panic("OOM");
        object.* = .{ .c_source_files = own };
        module.addIncludePath(files.root);
        if (parted.rest.len > 0) others.append(b.allocator, .{ .root = files.root, .files = parted.rest, .flags = files.flags, .language = files.language }) catch @panic("OOM");
    }
    for (others.items) |files| module.addCSourceFiles(files);
}

/// At sixteen files the headers are a fifth of what a unit of BoringSSL takes. Larger
/// units would save little more, are fewer compiles side by side, and have more files
/// in them whose names collide.
const unit_size = 16;

const Unit = struct { files: []const []const u8, extension: []const u8 };

/// `files` in units of up to `most`, in their order, and what stands in none:
/// `alone`, and what is neither C nor C++ (assembly). Such a file leaves its place in
/// its unit empty, so that all others stay with those that they compile with.
fn unitsOf(gpa: std.mem.Allocator, files: []const []const u8, alone: []const []const u8, most: usize) std.mem.Allocator.Error!struct { units: []const Unit, rest: []const []const u8 } {
    var units: std.ArrayList(Unit) = .empty;
    var rest: std.ArrayList([]const u8) = .empty;
    var in_unit: std.ArrayList([]const u8) = .empty;
    var place: usize = 0;
    for (files, 0..) |file, number| {
        const extension = std.fs.path.extension(file);
        const is_c = std.mem.eql(u8, extension, ".c") or std.mem.eql(u8, extension, ".cc") or std.mem.eql(u8, extension, ".cpp");
        const stands_alone = for (alone) |one| {
            if (std.mem.eql(u8, one, file)) break true;
        } else false;
        if (!is_c or stands_alone) {
            try rest.append(gpa, file);
            continue;
        }
        // One unit is in one language.
        if (in_unit.items.len > 0 and (number / most != place or !std.mem.eql(u8, extension, units.items[units.items.len - 1].extension)))
            units.items[units.items.len - 1].files = try in_unit.toOwnedSlice(gpa);
        place = number / most;
        if (in_unit.items.len == 0) try units.append(gpa, .{ .files = &.{}, .extension = extension });
        try in_unit.append(gpa, file);
    }
    if (in_unit.items.len > 0) units.items[units.items.len - 1].files = try in_unit.toOwnedSlice(gpa);
    return .{ .units = try units.toOwnedSlice(gpa), .rest = try rest.toOwnedSlice(gpa) };
}

/// The kit's own `-D` options.
pub const Options = struct {
    /// -Dsystem-curl: link the system's libcurl instead of compiling the
    /// kit's (curl/curl_build.zig).
    system_library: bool,
    /// -Dhttp2: HTTP/2 through the vendored nghttp2 (curl_build.zig
    /// buildNghttp2).
    http2: bool,
};

/// Declare the kit's options and answer them, defaults included. The root
/// build calls it once, where they stand in its option order.
pub fn declareOptions(b: *std.Build) Options {
    // Fetch network backend options
    // Use system libcurl for faster development builds (no static compilation)
    const use_system_curl = b.option(
        bool,
        system_library_option,
        "Use system libcurl instead of static compilation (faster dev builds)",
    ) orelse false;

    // HTTP/2 through the vendored nghttp2 (buildNghttp2)
    const enable_http2 = b.option(
        bool,
        "http2",
        "HTTP/2 via the vendored nghttp2 (default on)",
    ) orelse true;
    return .{ .system_library = use_system_curl, .http2 = enable_http2 };
}

/// A system libcurl may lack WebSockets. Say so when building rather than
/// leaving it to a runtime CURLE_UNSUPPORTED_PROTOCOL: a warning, asked at
/// make time by `probe` (the root build's tools/build_probe.zig,
/// curl-websockets) - the root build adds it to every top-level step. Null
/// when the kit compiles its own libcurl.
pub fn systemLibraryCheck(b: *std.Build, options: Options, probe: *std.Build.Step.Compile) ?*std.Build.Step.Run {
    if (!options.system_library) return null;
    const run = b.addRunArtifact(probe);
    run.setName("check the system libcurl for WebSockets");
    run.addArg("curl-websockets");
    // Its answer is the machine's: asked on every build, and shown as the step ends (build.zig `saysAsItEnds`).
    run.has_side_effects = true;
    run.expectExitCode(0);
    return run;
}

/// The kit's linked-versions test: the mbedTLS, zlib, SQLite and BoringSSL
/// versions the binary links, asked of the linked code
/// (tests/linked_libraries/versions_test.zig). Built against the same mbedTLS
/// artifact, headers and threading macros as libcurl and WebCrypto, the
/// same SQLite artifact kit/sqlite links, and the graph's BoringSSL. The
/// root build runs it as one of its suites, where the kit builds the library
/// (never under -Dsystem-curl: there is no mbedTLS artifact, and the versions
/// are the system's).
pub const versions_test = struct {
    /// The test directory, recorded as a suite's.
    pub const dir = "tests/linked_libraries";
    /// Its suite's name.
    pub const suite = "tests-linked_libraries";
    /// The step that runs it alone.
    pub const step_name = "test-deps";
    pub const step_description = "Check the mbedTLS and zlib versions libcurl and WebCrypto link, the SQLite kit/sqlite links, and the kit's BoringSSL";

    /// The test's root module: built against the mbedTLS the kit's libcurl
    /// builds beside libcurl (curl_build.zig StaticLibcurl.mbedtls,
    /// `Libraries.mbedtlsLibrary`),
    /// with its version header translated, importing `fetch`, whose zlib it
    /// asks, and linked against the SQLite kit/sqlite links
    /// (`Libraries.sqlite`), whose version it asks, and against the graph's
    /// BoringSSL (`Libraries.boringssl`), whose own functions and headers it
    /// asks. Null when the graph has any of them from somewhere else
    /// (-Dsystem-curl) or not yet (a lazy dependency still to fetch).
    pub fn module(b: *std.Build, target: std.Build.ResolvedTarget, prepare: ?PrepareC, built: Libraries, fetch: *std.Build.Module) ?*std.Build.Module {
        const mbedtls_library = built.mbedtlsLibrary() orelse return null;
        const sqlite_library = built.sqlite orelse return null;
        const boringssl_libraries = built.boringssl orelse return null;
        const deps_test_mod = b.createModule(.{
            .root_source_file = b.path("tests/linked_libraries/versions_test.zig"),
            .target = target,
            .imports = &.{.{ .name = "fetch", .module = fetch }},
        });
        deps_test_mod.linkLibrary(mbedtls_library);
        deps_test_mod.linkLibrary(sqlite_library);
        const sqlite_options = b.addOptions();
        sqlite_options.addOption([]const u8, "version", sqlite.version);
        deps_test_mod.addOptions("sqlite_pin", sqlite_options);
        deps_test_mod.addImport("mbedtls_version_c", cImport(b, "mbedtls_version_c", target, prepare, .{ .includes = &.{"mbedtls/version.h"}, .libs = &.{mbedtls_library}, .macros = &mbedtls_threading_macros }));
        boringssl.linkInto(deps_test_mod, boringssl_libraries);
        const boringssl_options = b.addOptions();
        boringssl_options.addOption([]const u8, "revision", boringssl.revision);
        boringssl_options.addOption(u32, "api_version", boringssl.api_version);
        deps_test_mod.addOptions("boringssl_pin", boringssl_options);
        deps_test_mod.addImport("boringssl_version_c", cImport(b, "boringssl_version_c", target, prepare, .{ .includes = &.{"openssl/base.h"}, .libs = &.{boringssl_libraries.crypto} }));
        return deps_test_mod;
    }
};

/// What the kit's modules are made with for one platform binding (the
/// platform protocol's `binding`).
pub const ModulesRequest = struct {
    /// The binding's facade (`platform`), its options (`platform_options`)
    /// and its bound implementation, which imports each part as
    /// `kit_<name>`.
    facade: *std.Build.Module,
    options: *std.Build.Module,
    impl: *std.Build.Module,
    /// -Dplatform-without: a codec compiled out links nothing.
    without: []const []const u8,
    /// The C libraries this binding's graph built (`libraries`). The
    /// BoringSSL libcurl links: kit/curl's trust store parses certificates
    /// with it and hands curl's TLS configuration the anchors; null with a
    /// system libcurl, whose TLS library is its own.
    libraries: Libraries,
    /// Today's bridges, which kit/posix wraps, and MIME Sniffing's parser,
    /// which kit/media_decoding parses a type with.
    clock: *std.Build.Module,
    host: *std.Build.Module,
    memory: *std.Build.Module,
    mimesniff: *std.Build.Module,
};

/// The modules of the kit a binding hands on to what imports it.
pub const Modules = struct {
    /// kit/curl's connection share (src/platform/kit/curl/share.zig), which
    /// `fetch` imports for a Browser's network context until transfers move
    /// behind the platform's port: a module of its own that imports nothing.
    kit_curl_share: *std.Build.Module,
    /// kit/sfnt, kit/inflate and kit/media_decoding, whose own test blocks
    /// the platform tests run.
    kit_sfnt: *std.Build.Module,
    kit_inflate: *std.Build.Module,
    kit_media_decoding: *std.Build.Module,
    /// The kit parts whose own test blocks the platform tests run, each the
    /// root of a test executable of its own (lane core1: posix and
    /// image_encoding had tests no step collected).
    tested: [tested_parts.len + 2]Tested,
    /// <time.h> translated (`cImport`), which kit/posix imports as `c_time`;
    /// tests/platform takes the same module (one per header set per graph).
    c_time: *std.Build.Module,
};

/// The kit's modules for one binding: one module per part, imported by the
/// bound implementation, each linked against and given the C headers of the
/// libraries this binding's graph built, prepared for the target's C
/// (`prepare`). Moved whole from the root build's platformBinding (build
/// migration batch P3).
/// A kit part a test executable roots at: its name and its module.
pub const Tested = struct { name: []const u8, module: *std.Build.Module };

/// The kit parts with test blocks of their own (`Modules.tested`).
const tested_parts = [_][]const u8{ "image_colors", "sfnt", "inflate", "media_decoding", "posix", "image_encoding", "html_layout", "image_codecs", "font_files", "image_decoding" };

pub fn modules(b: *std.Build, target: std.Build.ResolvedTarget, prepare: ?PrepareC, request: ModulesRequest) Modules {
    // The kit: one module per part, each importing the facade for its types;
    // any platform, built-in or third-party, may import any of them.
    const brotli_enabled = for (request.without) |name| {
        if (std.mem.eql(u8, name, "brotli")) break false;
    } else true;
    const font_decoding_enabled = for (request.without) |name| {
        if (std.mem.eql(u8, name, "font_decoding")) break false;
    } else true;
    // html_layout: the HTML headless renderer's layout (tmp/plans/geo-design.md
    // section 1) - like every part, a module only the bound implementation
    // imports; build.zig's check-impls-boundary proves nothing else can.
    const kit_parts = [_][]const u8{ "posix", "headless", "memory_store", "curl", "crypto", "memory_clipboard", "browser_state", "brotli", "image_codecs", "inflate", "sfnt", "image_decoding", "media_decoding", "image_encoding", "html_layout", "font_files", "image_colors" };
    var kit_modules: [kit_parts.len]*std.Build.Module = undefined;
    for (kit_parts, 0..) |part, i| {
        kit_modules[i] = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/platform/kit/{s}/root.zig", .{part})),
            .target = target,
            .link_libc = true,
        });
        kit_modules[i].addImport("platform", request.facade);
        kit_modules[i].addImport("platform_options", request.options);
        // A disabled codec does not import its C headers or link its libraries,
        // even when the conformance test compiles every adapter operation.
        request.impl.addImport(b.fmt("kit_{s}", .{part}), if (i == 7 and !brotli_enabled) kit_modules[1] else kit_modules[i]);
    }
    // font_decoding brings the Brotli decoder WOFF2 needs whether or not the
    // `brotli` capability is compiled in (decision 20, Q3): kit/sfnt reaches
    // kit/brotli by its own import, which only a font decode calls.
    if (brotli_enabled or font_decoding_enabled) if (request.libraries.brotli) |codec| {
        kit_modules[7].linkLibrary(codec.encoder);
        kit_modules[7].addImport("brotli_c", cImport(b, "brotli_c", target, prepare, .{ .includes = &.{"brotli/encode.h"}, .libs = &.{codec.encoder} }));
    };
    // The decoder, Crane's own, which kit/curl's TLS has too; the library
    // gives it the dictionary's words.
    const kit_brotli_decode = b.createModule(.{
        .root_source_file = b.path("src/platform/kit/brotli/decode.zig"),
        .target = target,
        .link_libc = true,
    });
    if (request.libraries.brotli) |codec| kit_brotli_decode.linkLibrary(codec.common);
    kit_modules[7].addImport("kit_brotli_decode", kit_brotli_decode);
    // The library's decoder is what a test holds it to, and in no program.
    const kit_brotli_compare = b.createModule(.{
        .root_source_file = b.path("src/platform/kit/brotli/compare_test.zig"),
        .target = target,
        .link_libc = true,
    });
    kit_brotli_compare.addImport("kit_brotli_decode", kit_brotli_decode);
    if (request.libraries.brotli) |codec| if (brotli.buildDecoder(b, target, codec, prepare)) |decoder| {
        kit_brotli_compare.linkLibrary(decoder);
        kit_brotli_compare.linkLibrary(codec.encoder);
        kit_brotli_compare.addImport("brotli_c", cImport(b, "brotli_compare_c", target, prepare, .{ .includes = &.{ "brotli/decode.h", "brotli/encode.h" }, .libs = &.{ decoder, codec.encoder } }));
    };
    // kit/sfnt (decision 20): WOFF through kit/inflate, WOFF2 through
    // kit/brotli - headless's NotSupported when no Brotli library is built.
    kit_modules[10].addImport("kit_inflate", kit_modules[9]);
    kit_modules[10].addImport("kit_brotli", if (request.libraries.brotli != null) kit_modules[7] else kit_modules[1]);
    // kit/image_decoding (D1, the user 2026-11-09): every built-in platform's
    // image decoders - PNG through kit/inflate, JPEG, WebP, AVIF and SVG through
    // kit/image_codecs. Found by name, so a part appended after it keeps it.
    const image_decoding_part = comptime for (kit_parts, 0..) |part, i| {
        if (std.mem.eql(u8, part, "image_decoding")) break i;
    } else unreachable;
    const kit_image_decoding = kit_modules[image_decoding_part];
    kit_image_decoding.addImport("kit_inflate", kit_modules[9]);
    kit_image_decoding.addImport("kit_image_codecs", kit_modules[8]);
    kit_image_decoding.addImport("kit_image_colors", kit_modules[kit_parts.len - 1]);
    // kit/image_encoding: PNG of its own, JPEG and WebP through the same part.
    const image_encoding_part = comptime for (kit_parts, 0..) |part, i| {
        if (std.mem.eql(u8, part, "image_encoding")) break i;
    } else unreachable;
    kit_modules[image_encoding_part].addImport("kit_image_codecs", kit_modules[8]);
    kit_modules[image_encoding_part].addImport("kit_image_colors", kit_modules[kit_parts.len - 1]);
    // kit/media_decoding (lane wptcfg D4, the user 2026-11-09): the media
    // decoders darwin, linux and testing build in - WAV linear PCM - its
    // canPlayType parsing with MIME Sniffing's parser. Found by name too.
    const media_decoding_part = comptime for (kit_parts, 0..) |part, i| {
        if (std.mem.eql(u8, part, "media_decoding")) break i;
    } else unreachable;
    const kit_media_decoding = kit_modules[media_decoding_part];
    kit_media_decoding.addImport("mimesniff", request.mimesniff);
    if (request.libraries.image_codecs) |codecs| {
        kit_modules[8].linkLibrary(codecs);
        kit_modules[8].addImport("image_codecs_c", cImport(b, "image_codecs_c", target, prepare, .{ .includes = &.{"image_codecs.h"}, .libs = &.{codecs} }));
    }
    if (prepare) |p| {
        p.module(kit_modules[7]);
        p.module(kit_modules[8]);
    }
    // kit/font_files: the machine's own, for what no other font has (GitHub #2048).
    const font_files_part = comptime for (kit_parts, 0..) |part, i| {
        if (std.mem.eql(u8, part, "font_files")) break i;
    } else unreachable;
    kit_modules[font_files_part].addImport("host", request.host);
    // kit/posix wraps today's clock, process Io and resident-memory bridges.
    kit_modules[0].addImport("clock", request.clock);
    kit_modules[0].addImport("host", request.host);
    kit_modules[0].addImport("memory", request.memory);
    // and reads the local time zone through <time.h> (localtime_r, tzset).
    const c_time = cImport(b, "c_time", target, prepare, .{ .includes = &.{"time.h"} });
    kit_modules[0].addImport("c_time", c_time);
    // kit/posix's TLS server (tls_server.zig, devtools_transport capability)
    // shares the kit's bundled mbedTLS when libcurl is the bundled one.
    const kit_posix_options = b.addOptions();
    kit_posix_options.addOption(bool, "mbedtls_tls_server", request.libraries.mbedtlsLibrary() != null);
    kit_modules[0].addOptions("kit_posix_options", kit_posix_options);
    if (request.libraries.mbedtlsLibrary()) |mbedtls| {
        kit_modules[0].linkLibrary(mbedtls);
        kit_modules[0].addImport("mbedtls_c", cImport(b, "mbedtls_posix_tls_c", target, prepare, .{
            .includes = &.{
                "psa/crypto.h",
                "mbedtls/ssl.h",
                "mbedtls/x509_crt.h",
                "mbedtls/x509.h",
                "mbedtls/pk.h",
                "mbedtls/ecp.h",
                "mbedtls/oid.h",
                "mbedtls/md.h",
                "mbedtls/net_sockets.h",
                "mbedtls/error.h",
            },
            .libs = &.{mbedtls},
            .macros = &mbedtls_threading_macros,
        }));
        if (prepare) |p| p.module(kit_modules[0]);
    }
    // kit/browser_state keeps a Browser's stores in kit/memory_store.
    kit_modules[6].addImport("kit_memory_store", kit_modules[2]);
    // kit/curl's connection share, its own module (see Modules).
    const kit_curl_share = b.createModule(.{
        .root_source_file = b.path("src/platform/kit/curl/share.zig"),
        .target = target,
        .link_libc = true,
    });
    kit_modules[3].addImport("kit_curl_share", kit_curl_share);
    // Its trust store (trust.zig) and TLS session queries (tls_session.zig)
    // speak libcurl's own BoringSSL, when libcurl is the bundled one; a
    // system libcurl keeps its own CA loading.
    const kit_curl_options = b.addOptions();
    kit_curl_options.addOption(bool, "bundled_tls", request.libraries.static_libcurl != null);
    // Brotli certificate decompression (RFC 8879) for every TLS connection,
    // as Chrome's (chrome_tls.zig): the kit's Brotli decoder, whatever the
    // `brotli` capability says about Compression Streams.
    const cert_compression = request.libraries.static_libcurl != null and request.libraries.brotli != null;
    kit_curl_options.addOption(bool, "cert_compression", cert_compression);
    if (cert_compression) kit_curl_share.addImport("kit_brotli_decode", kit_brotli_decode);
    kit_curl_share.addOptions("kit_curl_options", kit_curl_options);
    if (request.libraries.static_libcurl) |static| {
        kit_curl_share.linkLibrary(static.tls.verifier);
        kit_curl_share.linkLibrary(static.tls.pki);
        kit_curl_share.linkLibrary(static.tls.ssl);
        kit_curl_share.linkLibrary(static.tls.crypto);
        boringssl.linkRuntime(kit_curl_share, static.tls);
        kit_curl_share.addImport("boringssl_c", cImport(b, "boringssl_trust_c", target, prepare, .{
            .includes = &.{ "openssl/ssl.h", "openssl/x509.h", "openssl/pem.h", "openssl/err.h" },
            .libs = &.{static.tls.crypto},
        }));
        // mbedTLS too, which the tests' TLS servers speak through this
        // module (trust.zig `mbedtls`): no longer the network's.
        kit_curl_share.linkLibrary(static.mbedtls);
        kit_curl_share.addImport("mbedtls_c", cImport(b, "mbedtls_trust_c", target, prepare, .{
            .includes = &.{ "mbedtls/x509_crt.h", "mbedtls/ssl.h", "psa/crypto.h" },
            .libs = &.{static.mbedtls},
            .macros = &mbedtls_threading_macros,
        }));
        if (prepare) |p| p.module(kit_curl_share);
    }
    // kit/curl/websocket.zig's header set (curl.h, websockets.h, header.h) is
    // its own module: fetch's curl_ffi translates curl.h alone, as the two
    // @cImports did.
    const kit_curl_includes: []const []const u8 = &.{ "curl/curl.h", "curl/websockets.h", "curl/header.h" };
    if (request.libraries.static_libcurl) |static| {
        const libcurl = static.libcurl;
        curl.linkStaticLibcurl(kit_modules[3], target, static, prepare);
        kit_modules[3].addImport("curl_c", cImport(b, "curl_c", target, prepare, .{ .includes = kit_curl_includes, .libs = &.{libcurl}, .macros = &.{.{ "CURL_STATICLIB", "1" }} }));
    } else {
        kit_modules[3].linkSystemLibrary("curl", .{});
        kit_modules[3].addImport("curl_c", cImport(b, "curl_c", target, prepare, .{ .includes = kit_curl_includes, .system_libs = &.{"curl"} }));
    }
    var tested: [tested_parts.len + 2]Tested = undefined;
    tested[tested_parts.len..].* = .{ .{ .name = "brotli_decode", .module = kit_brotli_decode }, .{ .name = "brotli_compare", .module = kit_brotli_compare } };
    inline for (tested_parts, 0..) |name, t| {
        const at = comptime for (kit_parts, 0..) |part, i| {
            if (std.mem.eql(u8, part, name)) break i;
        } else unreachable;
        tested[t] = .{ .name = name, .module = kit_modules[at] };
    }
    return .{ .kit_curl_share = kit_curl_share, .kit_sfnt = kit_modules[10], .kit_inflate = kit_modules[9], .kit_media_decoding = kit_media_decoding, .tested = tested, .c_time = c_time };
}

/// TRANSITIONAL (design question 7): what two Crane modules outside the
/// platform still link of the kit's libraries directly, because their code
/// has not moved behind the platform protocol yet. Each entry names the step
/// of docs/platform-protocol-recipes.md that retires it:
///   * fetch's libcurl (system or static) and its `curl_c` header module,
///     and its `curl_options` - recipes step 2a, "Move libcurl behind the
///     protocol";
///   * WebCrypto's mbedTLS and its `mbedtls_c` header module, and its
///     `options` - recipes step 5, the crypto primitives (decision 11).
pub const TransitionalLinks = struct {
    fetch: *std.Build.Module,
    webcrypto: *std.Build.Module,
    /// The kit's options (-Dsystem-curl, -Dhttp2).
    options: Options,
    /// The C libraries the kit built for this graph.
    libraries: Libraries,
};

/// fetch's own options module for its network layer (TRANSITIONAL, see
/// TransitionalLinks): the network layer tests that HTTP/2 is live when the
/// build asked for it (what ALPN chose it asks kit/curl's tls_session.zig).
/// Its own options module: one options file imported as a module by two
/// others in the same compilation is an error ("file exists in modules"),
/// and build_options already is, by the engine adapter's module. Made where
/// the root build adds fetch's imports, in their order.
pub fn addFetchOptions(b: *std.Build, links: TransitionalLinks) void {
    const curl_options = b.addOptions();
    curl_options.addOption(bool, "http2", links.options.http2 and !links.options.system_library);
    links.fetch.addOptions("curl_options", curl_options);
}

/// fetch's and WebCrypto's links to the kit's libraries (TRANSITIONAL, see
/// TransitionalLinks), prepared for the target's C (`prepare`).
pub fn linkTransitional(b: *std.Build, target: std.Build.ResolvedTarget, prepare: ?PrepareC, links: TransitionalLinks) void {
    const fetch_mod = links.fetch;
    const webcrypto_mod = links.webcrypto;
    // Configure libcurl for network requests
    if (links.options.system_library) {
        // Development: Use system libcurl for faster builds
        fetch_mod.linkSystemLibrary("curl", .{});
        fetch_mod.addImport("curl_c", cImport(b, "curl_c", target, prepare, .{ .includes = &.{"curl/curl.h"}, .system_libs = &.{"curl"} }));
    } else if (links.libraries.static_libcurl) |static| {
        // Production: the statically compiled libcurl with BoringSSL
        curl.linkStaticLibcurl(fetch_mod, target, static, prepare);
        fetch_mod.addImport("curl_c", cImport(b, "curl_c", target, prepare, .{ .includes = &.{"curl/curl.h"}, .libs = &.{static.libcurl}, .macros = &.{.{ "CURL_STATICLIB", "1" }} }));
    }
    const linked_mbedtls = links.libraries.mbedtlsLibrary();

    // WebCrypto links the kit's one mbedTLS artifact - build.zig.zon's
    // `.mbedtls`, which buildStaticLibcurl builds beside libcurl - including
    // its installed headers, translated with the library's threading macros.
    if (linked_mbedtls) |library| {
        webcrypto_mod.linkLibrary(library);
        webcrypto_mod.addImport("mbedtls_c", cImport(b, "mbedtls_c", target, prepare, .{
            .includes = &.{ "psa/crypto.h", "mbedtls/nist_kw.h", "mbedtls/rsa.h", "mbedtls/pk.h" },
            .libs = &.{library},
            .macros = &mbedtls_threading_macros,
        }));
    }
    const webcrypto_options = b.addOptions();
    webcrypto_options.addOption(bool, "mbedtls", linked_mbedtls != null);
    webcrypto_mod.addOptions("options", webcrypto_options);
    if (prepare) |p| p.module(webcrypto_mod);
}

/// Every part's words, comma-separated: the library keys of `zig build
/// lint-build`, from the parts themselves - so the root build.zig spells no
/// library to look for one.
pub const lint_words: []const u8 = words: {
    var text: []const u8 = "";
    for ([_][]const []const u8{ &curl.words, &boringssl.words, &brotli.words, &image_codecs.words, &sqlite.words }) |part| {
        for (part) |word| text = text ++ (if (text.len == 0) "" else ",") ++ word;
    }
    break :words text;
};

const testing = std.testing;

test {
    // The parts' build files hold tests of their own.
    _ = sqlite;
}

test "the lint's library keys are the kit parts' words, in the parts' order" {
    try testing.expectEqualStrings("curl,mbedtls,nghttp2,zlib,boringssl,brotli,jpeg,webp,dav1d,nasm,expat,nanosvg,sqlite", lint_words);
}

test "libcurl keeps its own C sanitizer, off in every mode; zlib none as shipped; every other kit library takes its build's" {
    for ([_]bool{ false, true }) |as_shipped| {
        try testing.expectEqual(@as(?std.zig.SanitizeC, .off), expectedSanitizer("curl", as_shipped));
        for ([_][]const u8{ "mbedtls", "nghttp2", boringssl.crypto_name, boringssl.ssl_name, boringssl.pki_name, boringssl.verifier_name, "brotlicommon", "brotlidec", "brotlienc", "jpeg", "webp", "webp_sse41", "webp_avx2", "dav1d", "dav1d_8", "dav1d_16", "expat", "crane_image_codecs", "sqlite3" }) |name| {
            try testing.expectEqual(@as(?std.zig.SanitizeC, null), expectedSanitizer(name, as_shipped));
        }
    }
    // The user's ruling (2026-12-20): the shipped zlib has no C sanitizer;
    // every build that detects bugs keeps its build's.
    try testing.expectEqual(@as(?std.zig.SanitizeC, .off), expectedSanitizer("z", true));
    try testing.expectEqual(@as(?std.zig.SanitizeC, null), expectedSanitizer("z", false));
}

test "the targets that are optimized at link time: all that the release is built for, on arm64 but for their loops" {
    const Expected = struct { target: []const u8, lto: ?std.zig.LtoMode = .full, vectorizes: bool = true, parts: u8 = 8 };
    for ([_]Expected{
        .{ .target = "x86_64-linux-gnu.2.31" },
        .{ .target = "aarch64-linux-gnu.2.31", .vectorizes = false },
        .{ .target = "aarch64-macos.13.0", .vectorizes = false, .parts = 1 },
        .{ .target = "x86_64-macos.13.0", .parts = 1 },
        .{ .target = "aarch64-ios.17.0", .lto = null, .vectorizes = false, .parts = 1 },
    }) |expected| {
        const target = try std.zig.system.resolveTargetQuery(testing.io, try std.Target.Query.parse(.{ .arch_os_abi = expected.target }));
        try testing.expectEqual(expected.lto, linkTimeOptimization(target));
        try testing.expectEqual(expected.vectorizes, vectorizesAtLink(target));
        try testing.expectEqual(expected.parts, linkTimeParts(target));
    }
}

test "the targets whose unoptimized programs get a section for each function: ELF (GitHub #935, #1900)" {
    const Expected = struct { target: []const u8, sections: bool };
    for ([_]Expected{
        .{ .target = "aarch64-linux-gnu.2.31", .sections = true },
        .{ .target = "x86_64-linux-gnu.2.31", .sections = true },
        .{ .target = "aarch64-macos.13.0", .sections = false },
        .{ .target = "x86_64-macos.13.0", .sections = false },
    }) |expected| {
        const target = try std.zig.system.resolveTargetQuery(testing.io, try std.Target.Query.parse(.{ .arch_os_abi = expected.target }));
        try testing.expectEqual(expected.sections, sectionPerFunction(target));
    }
}

test "the C libraries whose functions are pieces of their own to a link: an optimized build's for ELF" {
    const Expected = struct { target: []const u8, mode: std.builtin.OptimizeMode = .ReleaseSafe, pieces: bool };
    for ([_]Expected{
        .{ .target = "x86_64-linux-gnu.2.31", .pieces = true },
        .{ .target = "aarch64-linux-gnu.2.31", .pieces = true },
        .{ .target = "x86_64-linux-gnu.2.31", .mode = .Debug, .pieces = false },
        .{ .target = "aarch64-macos.13.0", .pieces = false },
        .{ .target = "aarch64-ios.17.0", .pieces = false },
    }) |expected| {
        const target = try std.zig.system.resolveTargetQuery(testing.io, try std.Target.Query.parse(.{ .arch_os_abi = expected.target }));
        try testing.expectEqual(expected.pieces, inPieces(target, expected.mode));
    }
}

fn expectFiles(expected: []const []const u8, files: []const []const u8) !void {
    try testing.expectEqual(expected.len, files.len);
    for (expected, files) |want, file| try testing.expectEqualStrings(want, file);
}

test "a library's C files are compiled in units, in their order, and those that cannot stand with others by themselves" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const files = [_][]const u8{ "a.c", "b.c", "c.c", "d.cc", "e.cc", "asm/x.S", "f.cc", "g.cc", "h.cc", "i.c", "j.cc" };
    const parted = try unitsOf(arena.allocator(), &files, &.{ "b.c", "f.cc" }, 3);
    try testing.expectEqual(5, parted.units.len);
    // The place of b.c stays empty, and d.cc stands with those that it stood with.
    try expectFiles(&.{ "a.c", "c.c" }, parted.units[0].files);
    try testing.expectEqualStrings(".c", parted.units[0].extension);
    try expectFiles(&.{ "d.cc", "e.cc" }, parted.units[1].files);
    try testing.expectEqualStrings(".cc", parted.units[1].extension);
    try expectFiles(&.{ "g.cc", "h.cc" }, parted.units[2].files);
    // A unit is in one language.
    try expectFiles(&.{"i.c"}, parted.units[3].files);
    try expectFiles(&.{"j.cc"}, parted.units[4].files);
    try expectFiles(&.{ "b.c", "asm/x.S", "f.cc" }, parted.rest);

    const none = try unitsOf(arena.allocator(), &.{"asm/x.S"}, &.{}, 2);
    try testing.expectEqual(0, none.units.len);
    try testing.expectEqual(1, none.rest.len);
}

test "the linked-versions test is its directory's suite, named as the launcher names every tests/ directory's" {
    try testing.expect(std.mem.startsWith(u8, versions_test.dir, "tests/"));
    try testing.expectEqualStrings("tests-" ++ versions_test.dir["tests/".len..], versions_test.suite);
}

test "every translation of mbedTLS's headers sees the threading configuration curl_build compiles it with" {
    try testing.expectEqual(@as(usize, 2), mbedtls_threading_macros.len);
    try testing.expectEqualStrings("MBEDTLS_THREADING_C", mbedtls_threading_macros[0][0]);
    try testing.expectEqualStrings("MBEDTLS_THREADING_PTHREAD", mbedtls_threading_macros[1][0]);
}
