//! Zig's analysis of one program in a process of its own, and what LLVM gets of it in
//! several files (GitHub #1817, #1818).
//!
//!   llvm_parts [--least=<bytes>] [--runs=<profile>] [--linked=<beginning of names>] [--once] [--names=<file>] [--errors=<file>] [--stay=<directory>] --inputs=<file> (--part=<file> --sum=<file>)... [--shared=<file>
//!       [--shared-file=<file>]...] [--own=<file> [--own-file=<file>]...] -- <zig> <build-exe|test> <argument>...
//!
//! Zig compiles a program as one piece, and LLVM takes the whole of it at once: a
//! Debug crane for arm64 Linux held 8.7 GB in LLVM beside the analysis's 2.8. Here the
//! compiler runs to the file that it can write before any of LLVM's passes and ends
//! (`-fno-libllvm --verbose-llvm-bc=<file>`). split.zig cuts the file into the parts,
//! check.zig compares them with it, and the build compiles each part by itself.
//!
//! `--least=<bytes>`: how many bytes of the compiler's file make a part worth its cost;
//! the parts that a small program does not need have nothing in them.
//!
//! `--runs`: a counted profile that says which functions run (what_runs.zig). They are together
//! in the first part, and what one part alone uses is private to it (split.zig, `Choice`). A
//! profile that does not say it leaves the program in one part.
//!
//! `--once`: LLVM optimizes the release once, and not again at its link: nothing tells it then that no running
//! function calls an entrance (split.zig), and it would copy what that stands for into it. And what ran stands in
//! front of what is in the first part beside it: no link puts the functions in the order of their use.
//!
//! A release in several parts without `--runs` is one of parts that are kept: each is optimized by itself and
//! once (split.zig, `Choice.ofKept`).
//!
//! `--names`: a sum of the name of each function that a release has, for the recording of a profile
//! (what_runs.zig, `Seen.known`).
//!
//! `--errors`: the names of its errors in the order of their values (error_names.zig).
//!
//! `--as-it-is`: a release that is one part is the compiler's file, with the compiler's names. For
//! the check that LLVM is told what the compiler tells it (build.zig, `check-llvm-parts`).
//!
//! `--shared`, `--own`: the program's modules, as program.zig has them, with the root
//! files that the build makes. Their arguments go before the others.
//!
//! `--stay`: the compiler is left behind for the next build of the same program, which finds it
//! by the directory (stay.zig).
//!
//! `--sum`: a sum of the bytes of the part before it, by which the build knows it: the
//! parts of one program are 180 MB, and the build would read each of them again.
//!
//! `--inputs`: every file that the compiler read, as the prerequisites of a rule for
//! make, so that the build does this again when one of them changes and only then.
//!
//! Exit status: 1 when the program does not compile, with the compiler's own words.
//!
//!   llvm_parts --stay=<directory> --program=<file> --sum=<file> [--data=<name>:<bytes>]... [--shared=...] [--own=...] -- <zig> <build-exe|test> <argument>...
//!   llvm_parts keep --stay=<directory> --data=<name>=<file>
//!
//! The same for a target whose machine code the compiler makes itself: the one that stays links the
//! program too, and puts a change into the program that it made before; and a file of the build at the
//! place where such programs read it (patched.zig).
//!
//!   llvm_parts object [--copied=<file>] --kept=<directory> [--most=<GB>] --sum=<file> --in=<directory> --part=<name> --out=<file> -- <zig> build-obj <argument>... -cflags <argument of clang>...
//!
//! One part through LLVM. The object is kept in the directory under a name that is made
//! of the part's sum, the arguments and the compiler, and taken from there the next
//! time. The build cannot do that: to it a file in another place is another file, and
//! each analysis writes its parts in a place of their own. So a change of the source
//! that changes nothing in the program - a comment, a test, a function that this program
//! does not have - costs its analysis alone.
//!
//! Where the caches are and where the tree is says nothing of the object. So the directory may be one
//! for all trees of a machine (build.zig, -Dkept-objects), on another disk than the cache too.
//!
//!   llvm_parts optimized --copied=<file> --sum=<file> --in=<directory> --part=<name> --out=<file> -- <zig> clang <argument>...
//!
//! The first of LLVM's two optimizations of a release (kit_build.zig `optimizeAtLink` has the
//! second), in a process of its own: a file of LLVM's again. The arguments are clang's, but
//! for the two files. `--copied` is LLVM's list of the functions that it copies into each of
//! their callers (copied.zig). The analysis writes it, of those that the source declares
//! `callconv(hot)`, where it is given the same argument.
//!
//!   llvm_parts cut [--by-place] --whole=<file> (--part=<file>)...
//!
//! A release's code after the last of LLVM's optimizations, divided among so many files
//! (cut.zig): the machine code of each is made by a process of its own. `--by-place`: what stands side by side in the
//! file does so in the parts, in an ELF program too.
//!
//!   llvm_parts made-of --out=<file> --code=<file>...
//!
//! What the functions of a program are made of after LLVM's first optimization, whose files these
//! are, for the recording of a counted profile (made_of.zig, what_runs.zig).
//!
//!   llvm_parts linked --program=<file> --part=<object>...
//!
//! Whether the program that was linked of the parts has every function of theirs
//! (linked.zig).
//!
//!   llvm_parts stays --in=<directory> [--say] -- <zig> <directory of its library> <its global cache>
//!
//! Edits a small program in the directory several times, and compares what a compiler that stays
//! makes of it with what one does from nothing (stays_check.zig). It says how much of the program is
//! another one after each edit when it finds a fault, or is asked to.
//!
//!   llvm_parts reports --program=<made whole> --program=<made in parts> --part=<object>...
//!
//! Runs both, and compares what the thread checker says of them (reports.zig).

const std = @import("std");
const one_processor = @import("one_processor");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const bitstream = @import("bitstream.zig");
const split = @import("split.zig");
const check = @import("check.zig");
const linked = @import("linked.zig");
const reports = @import("reports.zig");
const copied = @import("copied.zig");
const what_runs = @import("what_runs.zig");
const lines = @import("lines.zig");
const cut = @import("cut.zig");
const program = @import("program.zig");
const stay = @import("stay.zig");
const patched = @import("patched.zig");
const settle = @import("settled.zig").settle;
const Sums = @import("sums.zig").Sums;
const Known = @import("known.zig").Known;
const Server = std.zig.Server;
const Client = std.zig.Client;

pub fn fail(comptime text: []const u8, args: anytype) noreturn {
    std.debug.print("llvm_parts: " ++ text ++ "\n", args);
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;
    var parts: std.ArrayList([]const u8) = .empty;
    var sums: std.ArrayList([]const u8) = .empty;
    var directory: ?[]const u8 = null;
    var inputs_path: ?[]const u8 = null;
    var argv: std.ArrayList([]const u8) = .empty;
    var shared: Described = .{};
    var own: Described = .{};
    var args = try init.minimal.args.iterateAllocator(arena);
    _ = args.next();
    var object = false;
    var optimized = false;
    var lines_only = false;
    var cuts = false;
    var whole_path: ?[]const u8 = null;
    var runs_path: ?[]const u8 = null;
    var linked_names: ?[]const u8 = null;
    var optimized_once = false;
    var by_place = false;
    var names_path: ?[]const u8 = null;
    var errors_path: ?[]const u8 = null;
    var made_of = false;
    var as_it_is = false;
    var code: std.ArrayList([]const u8) = .empty;
    var lists: std.ArrayList([]const u8) = .empty;
    var keeps = false;
    var says = false;
    var question: ?enum { linked, reports, stays } = null;
    // Where the compiler that stays is found, and the socket of the one that this process is for.
    var stay_in: ?[]const u8 = null;
    var stay_at: ?[]const u8 = null;
    var programs: std.ArrayList([]const u8) = .empty;
    var data: std.ArrayList([]const u8) = .empty;
    var least: usize = default_least;
    var kept: ?[]const u8 = null;
    var most: u64 = most_kept;
    var object_path: ?[]const u8 = null;
    while (args.next()) |a| {
        if (std.mem.eql(u8, a, "--")) {
            while (args.next()) |rest| try argv.append(arena, rest);
        } else if (std.mem.eql(u8, a, "object")) {
            object = true;
        } else if (std.mem.eql(u8, a, "keep")) {
            keeps = true;
        } else if (std.mem.eql(u8, a, "stay")) {
            stay_at = args.next() orelse fail("stay where?", .{});
        } else if (std.mem.startsWith(u8, a, "--stay=")) {
            stay_in = a["--stay=".len..];
        } else if (std.mem.eql(u8, a, "optimized")) {
            optimized = true;
        } else if (std.mem.eql(u8, a, "--lines")) {
            lines_only = true;
        } else if (std.mem.eql(u8, a, "--by-place")) {
            by_place = true;
        } else if (std.mem.eql(u8, a, "cut")) {
            cuts = true;
        } else if (std.mem.startsWith(u8, a, "--runs=")) {
            runs_path = a["--runs=".len..];
        } else if (std.mem.startsWith(u8, a, "--linked=")) {
            linked_names = a["--linked=".len..];
        } else if (std.mem.eql(u8, a, "--once")) {
            optimized_once = true;
        } else if (std.mem.startsWith(u8, a, "--names=")) {
            names_path = a["--names=".len..];
        } else if (std.mem.startsWith(u8, a, "--errors=")) {
            errors_path = a["--errors=".len..];
        } else if (std.mem.eql(u8, a, "--as-it-is")) {
            as_it_is = true;
        } else if (std.mem.eql(u8, a, "made-of")) {
            made_of = true;
        } else if (std.mem.startsWith(u8, a, "--code=")) {
            try code.append(arena, a["--code=".len..]);
        } else if (std.mem.startsWith(u8, a, "--whole=")) {
            whole_path = a["--whole=".len..];
        } else if (std.mem.eql(u8, a, "linked")) {
            question = .linked;
        } else if (std.mem.eql(u8, a, "reports")) {
            question = .reports;
        } else if (std.mem.eql(u8, a, "stays")) {
            question = .stays;
        } else if (std.mem.eql(u8, a, "--say")) {
            says = true;
        } else if (std.mem.startsWith(u8, a, "--program=")) {
            try programs.append(arena, a["--program=".len..]);
        } else if (std.mem.startsWith(u8, a, "--least=")) {
            least = @max(1, std.fmt.parseInt(usize, a["--least=".len..], 10) catch fail("{s} is no number", .{a}));
        } else if (std.mem.startsWith(u8, a, "--most=")) {
            const gb = std.fmt.parseInt(u16, a["--most=".len..], 10) catch fail("{s}: no number of GB", .{a});
            most = @as(u64, gb) << 30;
        } else if (std.mem.startsWith(u8, a, "--kept=")) {
            kept = a["--kept=".len..];
        } else if (std.mem.startsWith(u8, a, "--copied=")) {
            try lists.append(arena, a["--copied=".len..]);
        } else if (std.mem.startsWith(u8, a, "--out=")) {
            object_path = a["--out=".len..];
        } else if (std.mem.startsWith(u8, a, "--part=")) {
            try parts.append(arena, a["--part=".len..]);
        } else if (std.mem.startsWith(u8, a, "--sum=")) {
            try sums.append(arena, a["--sum=".len..]);
        } else if (std.mem.startsWith(u8, a, "--in=")) {
            directory = a["--in=".len..];
        } else if (std.mem.startsWith(u8, a, "--inputs=")) {
            inputs_path = a["--inputs=".len..];
        } else if (std.mem.startsWith(u8, a, "--data=")) {
            try data.append(arena, a["--data=".len..]);
        } else if (std.mem.startsWith(u8, a, "--of=")) {
            // For the build alone: it gives this command's files a place by its words (given_once.zig).
        } else if (!try shared.take(arena, a, "--shared") and !try own.take(arena, a, "--own")) fail("what is {s}?", .{a});
    }
    if (stay_at) |socket| {
        if (argv.items.len < 3) fail("usage: llvm_parts stay <socket> -- <zig> <build-exe|test> <file of the arguments> [<flag> <directory>]...", .{});
        return stay.stay(arena, io, socket, argv.items);
    }
    if (question) |asked| {
        if (asked != .stays) return compare(arena, io, asked == .reports, programs.items, parts.items);
        if (directory == null or argv.items.len != 3) fail("usage: llvm_parts stays --in=<directory> [--say] -- <zig> <directory of its library> <its global cache>", .{});
        var said: std.ArrayList(u8) = .empty;
        const fault = try @import("stays_check.zig").run(arena, io, try std.process.executablePathAlloc(io, arena), directory.?, argv.items, &said);
        if (says or fault != null) std.debug.print("{s}", .{said.items});
        if (fault) |words| fail("{s}", .{words});
        return;
    }
    if (keeps) {
        const name, const file = std.mem.cutScalar(u8, if (data.items.len == 1) data.items[0] else "", '=') orelse fail("usage: llvm_parts keep --stay=<directory> --data=<name>=<file>", .{});
        return patched.keep(arena, io, stay_in orelse fail("keep it where?", .{}), name, file);
    }
    if (cuts) {
        const padded = try readPadded(arena, io, whole_path orelse fail("usage: llvm_parts cut [--by-place] --whole=<file> (--part=<file>)...", .{}));
        var cutter = cut.Cutter.init(arena, padded, @intCast(parts.items.len), null, by_place) catch |err| fail("the program cannot be divided: {t}", .{err});
        for (parts.items, 0..) |path, number| {
            const made = cutter.part(@intCast(number)) catch |err| fail("part {d} of the program cannot be written: {t}", .{ number, err });
            try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = made });
        }
        return;
    }
    if (made_of) {
        const out = object_path orelse fail("usage: llvm_parts made-of --out=<file> --code=<file>...", .{});
        var text: Io.Writer.Allocating = .init(arena);
        for (code.items) |path| {
            const index = @import("made_of.zig").indexOf(arena, try readPadded(arena, io, path)) catch |err| fail("{s} cannot be read: {t}", .{ path, err });
            try index.write(&text.writer);
        }
        return Io.Dir.cwd().writeFile(io, .{ .sub_path = out, .data = text.written() });
    }
    if (programs.items.len == 1 and parts.items.len == 0) {
        if (stay_in == null or sums.items.len != 1 or argv.items.len < 2) fail("usage: llvm_parts --stay=<directory> --program=<file> --sum=<file> -- <zig> <build-exe|test> <argument>...", .{});
        try addModules(arena, io, &argv, &shared, &own);
        return patched.make(arena, io, .{ .given = argv.items, .directory = stay_in.?, .data = data.items, .out = programs.items[0], .sum = sums.items[0] });
    }
    if (parts.items.len == 0 or sums.items.len != parts.items.len or (lists.items.len != 0 and lists.items.len != parts.items.len) or argv.items.len < 2) fail("usage: llvm_parts --inputs=<file> (--part=<file> --sum=<file>)... -- <zig> <build-exe|test> <argument>...", .{});

    if (object) {
        if (parts.items.len != 1 or lists.items.len > 1 or directory == null or kept == null or object_path == null) fail("usage: llvm_parts object [--copied=<file>] --kept=<directory> [--most=<GB>] --sum=<file> --in=<directory> --part=<name> --out=<file> -- <zig> build-obj <argument>... -cflags <argument of clang>...", .{});
        const sum = try Io.Dir.cwd().readFileAlloc(io, sums.items[0], arena, .limited(1024));
        return compilePart(arena, io, sum, try std.fs.path.join(arena, &.{ directory.?, parts.items[0] }), if (lists.items.len > 0) lists.items[0] else null, object_path.?, kept.?, most, argv.items);
    }
    if (optimized) {
        if (parts.items.len != 1 or lists.items.len != 1 or directory == null or object_path == null) fail("usage: llvm_parts optimized --copied=<file> --sum=<file> --in=<directory> --part=<name> --out=<file> -- <zig> clang <argument>...", .{});
        return optimize(arena, io, try std.fs.path.join(arena, &.{ directory.?, parts.items[0] }), lists.items[0], object_path.?, argv.items);
    }
    try addModules(arena, io, &argv, &shared, &own);
    const out = std.fs.path.dirname(parts.items[0]) orelse ".";
    const whole = try std.fs.path.join(arena, &.{ out, "whole.bc" });
    var again: usize = 0;
    var stayed: ?Stayed = null;
    var inputs: []const []const u8 = &.{};
    while (true) : (again += 1) {
        const since = try clock(arena, io, out);
        stayed = if (stay_in) |where| try analyseByOneThatStays(arena, io, argv.items, where) else null;
        inputs = if (stayed) |answer| answer.inputs else try analyse(arena, io, argv.items, whole);
        if (!try savedMeanwhile(io, &.{ directoryOf(argv.items, "--global-cache-dir"), stay_in }, inputs, since, again)) break;
    }
    const padded = if (stayed) |answer| answer.text else readPadded(arena, io, whole) catch |first| again: {
        // The compiler has the result of this in its cache, from a run that ended before its parts
        // were written or from a command that said something else, and then it writes no file.
        if (first != error.FileNotFound) return first;
        inputs = try analyse(arena, io, try asAnother(arena, io, argv.items, whole), whole);
        break :again readPadded(arena, io, whole) catch |err| fail("the compiler wrote no {s}: {t}", .{ whole, err });
    };
    const said = padded[0 .. padded.len - bitstream.padding];
    var functions: std.ArrayList(copied.Declared) = .empty;
    if (lists.items.len > 0) for (inputs) |input| if (std.mem.endsWith(u8, input, ".zig"))
        try copied.declared(arena, input, try Io.Dir.cwd().readFileAllocOptions(io, input, arena, .limited(64 << 20), .of(u8), 0), &functions);
    // The list changes the names in the file that LLVM's words for it have no place for.
    if (as_it_is) for (lists.items) |path| {
        const list = copied.listOf(std.heap.smp_allocator, arena, functions.items, said) catch |err| fail("the functions of the compiler's file cannot be listed: {t}", .{err});
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = list });
    };
    const text: []const u8 = if (lines_only) lines.without(arena, padded, null) catch |err| fail("what the compiler's file says of types and variables cannot be taken out: {t}", .{err}) else said;
    var runs: ?what_runs.Runs = null;
    if (runs_path) |path| {
        _, const seen = what_runs.cutSeen(arena, try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20))) catch |err| fail("what {s} says of what runs cannot be read: {t}", .{ path, err });
        if (seen.runs.len > 0) runs = try .init(arena, seen);
    }
    const worth: u32 = if (runs_path != null and runs == null) 1 else @intCast(@min(parts.items.len, @max(1, text.len / least)));
    // A release in one part goes this way too. Its functions have names that say what they are then,
    // the same in a program that is divided and after a change of something else: the profile that
    // is recorded in it says by those names what runs.
    if (worth > 1 or (lists.items.len > 0 and !as_it_is)) {
        const file = if (lines_only) try bitstream.padded(arena, text) else padded;
        var choice: split.Choice = if (lists.items.len == 0) .{} else if (runs == null and worth > 1) .ofKept(functions.items) else .ofRelease(functions.items, if (runs) |*of| of else null, linked_names);
        choice.once = optimized_once;
        var splitter = split.Splitter.init(arena, file, worth, choice) catch |err| fail(refused, .{err});
        // What it made of the file that the same compiler gave before.
        var known: ?Known = if (stayed) |answer| try .read(arena, io, answer.base, try sumOfTool(arena, io), worth) else null;
        var checker: check.Checker = .init(std.heap.smp_allocator, file, try splitter.namesOfAll(), splitter.alike);
        checker.to_copy = splitter.lent;
        if (names_path) |path| {
            var there: Io.Writer.Allocating = .init(arena);
            try what_runs.writeSums(&there.writer, try what_runs.sumsOf(arena, try splitter.namesOfBodies(arena)));
            try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = there.written() });
        }
        if (errors_path) |path| {
            var there: Io.Writer.Allocating = .init(arena);
            @import("error_names.zig").write(&splitter, &there.writer) catch |err| fail("the names of the program's errors cannot be read: {t}", .{err});
            try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = there.written() });
        }
        checker.visible = splitter.visible;
        checker.entered = splitter.entered;
        checker.copies = splitter.copies;
        if (try checker.read()) |fault| fail(no_part, .{ fault.part, fault.what, fault.at });
        // Each thread makes a part and compares it, and then the next one that nobody has.
        var makers: [most_threads]PartMaker = undefined;
        const beside = makers[0..@min(worth, @max(1, std.Thread.getCpuCount() catch 1), most_threads)];
        var next: std.atomic.Value(u32) = .init(0);
        for (beside) |*maker| maker.* = .{ .io = io, .splitter = &splitter, .checker = &checker, .known = if (known) |*k| k else null, .next = &next, .paths = parts.items[0..worth], .sums = sums.items[0..worth], .lists = lists.items[0..@min(lists.items.len, worth)] };
        for (beside[1..]) |*maker| maker.thread = try .spawn(.{}, PartMaker.run, .{maker});
        beside[0].run();
        for (beside) |*maker| {
            if (maker.thread) |thread| thread.join();
            checker.join(&maker.own);
        }
        if (checker.end()) |fault| fail(no_part, .{ fault.part, fault.what, fault.at });
        if (known) |*k| {
            try k.write(io);
            try k.forget(io, false);
        }
    } else {
        // One part is the file as it is: nothing of it is used from elsewhere, and the
        // program is the same byte for byte as the compiler's own.
        _ = try writePart(io, parts.items[0], sums.items[0], text);
    }
    if (worth < parts.items.len) {
        const nothing = try split.nothing(arena, text);
        for (parts.items[worth..], sums.items[worth..]) |path, sum| _ = try writePart(io, path, sum, nothing);
        for (lists.items[@min(lists.items.len, worth)..]) |path| try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = "" });
    }
    if (stayed == null) try Io.Dir.cwd().deleteFile(io, whole);
    if (inputs_path) |path| try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try rule(arena, inputs) });
}

/// The program's modules as the compiler's arguments, before those that it was given.
fn addModules(arena: Allocator, io: Io, argv: *std.ArrayList([]const u8), shared: *const Described, own: *const Described) !void {
    const path = own.path orelse return;
    const below = try shared.modules(arena, io, argv.items, &.{});
    const modules = try own.modules(arena, io, argv.items, below);
    if (modules.len == 0) fail("{s} has no module", .{path});
    try argv.insertSlice(arena, 2, try program.arguments(arena, modules[0]));
}

/// The time of the file system that `directory` is in.
pub fn clock(arena: Allocator, io: Io, directory: []const u8) !i96 {
    // The programs of one build are made at the same time.
    var own: [8]u8 = undefined;
    io.random(&own);
    const path = try std.fmt.allocPrint(arena, "{s}/now-{x}", .{ directory, own });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = "" });
    defer Io.Dir.cwd().deleteFile(io, path) catch {};
    return (try Io.Dir.cwd().statFile(io, path, .{})).mtime.nanoseconds;
}

/// Whether one of `files`, which a compiler has read since then, was saved since then: perhaps after
/// it was read. The build looks at them when this program ends, and would take what comes of the old
/// text for what comes of the new one, now and each time after. So the compiler looks again, and that
/// is said; `again`: how often it did.
///
/// What is in `written` nobody saved: the compiler's own cache, in which it writes each program's
/// `builtin` at its first look, and the directory in which this tool keeps what the programs share.
pub fn savedMeanwhile(io: Io, written: []const ?[]const u8, files: []const []const u8, since: i96, again: usize) !bool {
    const path = for (files) |path| {
        const ours = for (written) |directory| {
            if (std.mem.startsWith(u8, path, directory orelse continue)) break true;
        } else false;
        if (ours) continue;
        const stat = Io.Dir.cwd().statFile(io, path, .{}) catch |err| if (err == error.FileNotFound) break path else return err;
        if (stat.mtime.nanoseconds >= since) break path;
    } else return false;
    if (again == 5) fail("{s} is saved each time that the compiler reads it", .{path});
    std.debug.print("llvm_parts: {s} was saved while the compiler read the program, which it does again\n", .{path});
    return true;
}

/// More than this many beside each other wait for the memory.
const most_threads = 8;

/// One of the threads that make the parts of a file.
const PartMaker = struct {
    io: Io,
    /// What was learnt of the file, once for all of them.
    splitter: *const split.Splitter,
    checker: *const check.Checker,
    /// Each part has its own place in it.
    known: ?*Known,
    next: *std.atomic.Value(u32),
    paths: []const []const u8,
    sums: []const []const u8,
    /// Where LLVM's list of what it copies goes, for each part; empty: nobody asked for one.
    lists: []const []const u8 = &.{},
    own: check.Checker = undefined,
    thread: ?std.Thread = null,

    fn run(self: *PartMaker) void {
        self.make() catch |err| fail(refused, .{err});
    }

    fn make(self: *PartMaker) !void {
        const gpa = std.heap.smp_allocator;
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        var splitter = try self.splitter.beside(arena_state.allocator());
        // Each part takes the memory of the one before.
        splitter.out.gpa = gpa;
        try self.own.beside(self.checker, gpa);
        var sums: ?Sums = if (self.known != null) try .init(&splitter, arena_state.allocator()) else null;
        while (true) {
            const number = self.next.fetchAdd(1, .monotonic);
            if (number >= self.paths.len) return;
            const says = if (sums) |*of| try of.ofPart(number) else 0;
            if (says != 0) if (try self.known.?.give(self.io, number, says, self.paths[number])) |sum| {
                try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = self.sums[number], .data = sum });
                self.own.takeKnown(number, &splitter);
                continue;
            };
            const part = try splitter.part(number);
            if (try self.own.compare(number, part)) |fault| fail(no_part, .{ fault.part, fault.what, fault.at });
            const sum = try writePart(self.io, self.paths[number], self.sums[number], part.text);
            if (number < self.lists.len) {
                var list: Io.Writer.Allocating = .init(gpa);
                defer list.deinit();
                splitter.writeToCopy(&list.writer) catch return error.OutOfMemory;
                try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = self.lists[number], .data = list.written() });
            }
            if (says != 0) try self.known.?.take(self.io, number, says, sum, self.paths[number]);
        }
    }
};

fn writePart(io: Io, path: []const u8, sum_path: []const u8, text: []const u8) ![32]u8 {
    // It may be there from before, under a second name that stays (known.zig).
    Io.Dir.cwd().deleteFile(io, path) catch |err| if (err != error.FileNotFound) return err;
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text });
    const sum = sumOf(text);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = sum_path, .data = &sum });
    return sum;
}

/// Of this program itself, as the file system knows it.
fn sumOfTool(arena: Allocator, io: Io) ![32]u8 {
    const path = try std.process.executablePathAlloc(io, arena);
    const stat = try Io.Dir.cwd().statFile(io, path, .{});
    return sumOf(try std.fmt.allocPrint(arena, "{s} {d} {d}", .{ path, stat.size, stat.mtime.nanoseconds }));
}

/// As the build system knows its files.
pub fn sumOf(text: []const u8) [32]u8 {
    var hasher = std.Build.Cache.hasher_init;
    hasher.update(text);
    return std.Build.Cache.binToHex(hasher.finalResult());
}

const refused = "the compiler's file cannot be split: {t}";
const no_part = "part {d} is not a part of the compiler's file: {s} ({d})";

/// The file at `path` and `bitstream.padding` zeros after it.
fn readPadded(arena: Allocator, io: Io, path: []const u8) ![]u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const size: usize = @intCast((try file.stat(io)).size);
    const bytes = try arena.alloc(u8, size + bitstream.padding);
    if (try file.readPositionalAll(io, bytes[0..size], 0) != size) return error.EndOfStream;
    @memset(bytes[size..], 0);
    return bytes;
}

/// Under this many bytes of the file for each part the start of LLVM is work that counts.
const default_least = 1 << 20;

/// Gives `part` to LLVM as `argv` says, or takes what it made of the same bytes before. `sum`:
/// of the part's bytes. `list`: the file of the functions that LLVM copies into their callers.
fn compilePart(arena: Allocator, io: Io, sum: []const u8, part: []const u8, list: ?[]const u8, out: []const u8, kept: []const u8, most: u64, argv: []const []const u8) !void {
    // Its place is another one each time, and says nothing of what is in it.
    const of = if (list) |path| &sumOf(try std.mem.concat(arena, u8, &.{ sum, try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 30)) })) else sum;
    const known = try std.fmt.allocPrint(arena, "{s}/{s}.o", .{ kept, try nameOf(arena, io, of, try withoutPlaces(arena, argv)) });
    try Io.Dir.cwd().createDirPath(io, kept);
    // The build gives a step the same place for the same inputs, so it may be here from
    // another time. It is a kept one's second name then: it goes, and is not written to.
    Io.Dir.cwd().deleteFile(io, out) catch |err| if (err != error.FileNotFound) return err;
    if (giveAnotherName(arena, io, known, out)) |_| return else |err| if (err != error.FileNotFound) return err;
    const told: []const []const u8 = if (list) |path| &.{ "-mllvm", try std.mem.concat(arena, u8, &.{ copied.option, path }) } else &.{};
    const command = try std.mem.concat(arena, []const u8, &.{ argv, told, &.{ "--", part, try std.fmt.allocPrint(arena, "-femit-bin={s}", .{out}) } });
    var child = try std.process.spawn(io, .{ .argv = command });
    const term = try child.wait(io);
    if (term != .exited or term.exited != 0) fail("LLVM made nothing of {s}: {f}", .{ part, term });
    // One file under two names. Another build may have made it meanwhile.
    giveAnotherName(arena, io, out, known) catch |err| if (err != error.PathAlreadyExists) return err;
    try dropUnused(arena, io, kept, .now(io, .real), most);
}

/// `argv` without the directories of this tree and of its caches.
fn withoutPlaces(arena: Allocator, argv: []const []const u8) ![]const []const u8 {
    var left: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        for ([_][]const u8{ "--cache-dir", "--global-cache-dir", "--build-root", "--zig-lib-dir" }) |place| {
            if (std.mem.eql(u8, argv[i], place)) break;
        } else {
            try left.append(arena, argv[i]);
            continue;
        }
        i += 1;
    }
    return left.items;
}

/// `to` is the file `from` too, or where the two are on different disks a copy of it, which is there whole or not at all.
fn giveAnotherName(arena: Allocator, io: Io, from: []const u8, to: []const u8) !void {
    Io.Dir.cwd().hardLink(from, .cwd(), to, io, .{}) catch |err| {
        if (err != error.CrossDevice) return err;
        try copyTo(arena, io, from, to);
    };
}

fn copyTo(arena: Allocator, io: Io, from: []const u8, to: []const u8) !void {
    const text = try Io.Dir.cwd().readFileAlloc(io, from, arena, .limited(4 << 30));
    var own: [8]u8 = undefined;
    io.random(&own);
    const beside = try std.fmt.allocPrint(arena, "{s}.{x}", .{ to, own });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = beside, .data = text });
    try Io.Dir.rename(.cwd(), beside, .cwd(), to, io);
    // A second name is noted by the system (`dropUnused`), a copy is not.
    Io.Dir.cwd().setTimestampsNow(io, from, .{}) catch |err| if (err != error.FileNotFound) return err;
}

/// Has LLVM optimize `code` as `argv` says, clang's arguments. `list`: the file of the functions
/// that it copies into their callers.
fn optimize(arena: Allocator, io: Io, code: []const u8, list: []const u8, out: []const u8, argv: []const []const u8) !void {
    const command = try std.mem.concat(arena, []const u8, &.{ argv, &.{ "-mllvm", try std.mem.concat(arena, u8, &.{ copied.option, list }), "-x", "ir", code, "-o", out } });
    var started = try one_processor.spawn(io, .{ .argv = command });
    const term = try started.wait(io);
    if (term != .exited or term.exited != 0) fail("LLVM made nothing of {s}: {f}", .{ code, term });
}

/// `argument` as a file of arguments has it, for the compiler and for clang.
fn writeQuoted(w: *std.Io.Writer, argument: []const u8) !void {
    try w.writeByte('"');
    for (argument) |c| {
        if (c == '"' or c == '\\') try w.writeByte('\\');
        try w.writeByte(c);
    }
    try w.writeByte('"');
}

/// How long an object is kept that no build takes: a change makes others in its place,
/// a hundred megabytes each.
const kept_for = 7 * std.time.ns_per_day;

/// How many bytes of objects a directory holds at most, without `--most`: those of some hundred changes of a program in parts.
/// It may be that of all trees of a machine (build.zig, -Dkept-objects and -Dkept-objects-gb).
const most_kept = 16 << 30;

/// One of the objects of a directory, and when a build took it last.
const Object = struct {
    name: []const u8,
    size: u64,
    taken: Io.Timestamp,

    fn isBefore(_: void, a: Object, b: Object) bool {
        return a.taken.nanoseconds < b.taken.nanoseconds;
    }
};

/// Brings `objects` into the order in which they were taken, and returns how many of the first go: those that no build took
/// for so long (`kept_for`), and where the others are more than `most` bytes, so many that a quarter of that is free again.
fn countUnused(objects: []Object, now: Io.Timestamp, most: u64) usize {
    std.mem.sortUnstable(Object, objects, {}, Object.isBefore);
    var held: u64 = 0;
    for (objects) |o| held += o.size;
    const is_full = held > most;
    for (objects, 0..) |o, i| {
        if (now.nanoseconds - o.taken.nanoseconds < kept_for and (!is_full or held <= most * 3 / 4)) return i;
        held -= o.size;
    }
    return objects.len;
}

/// Drops them. Each time that a build takes one it gets a second name, and the system notes when a file's names change.
fn dropUnused(arena: Allocator, io: Io, directory: []const u8, now: Io.Timestamp, most: u64) !void {
    var dir = try Io.Dir.cwd().openDir(io, directory, .{ .iterate = true });
    defer dir.close(io);
    var objects: std.ArrayList(Object) = .empty;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        // And what a copy left that was ended before it had its name (`giveAnotherName`).
        if (!std.mem.endsWith(u8, entry.name, ".o") and std.mem.find(u8, entry.name, ".o.") == null) continue;
        // Another build may be at this too.
        const is = dir.statFile(io, entry.name, .{}) catch |err| if (err == error.FileNotFound) continue else return err;
        try objects.append(arena, .{ .name = try arena.dupe(u8, entry.name), .size = is.size, .taken = is.ctime });
    }
    for (objects.items[0..countUnused(objects.items, now, most)]) |o| dir.deleteFile(io, o.name) catch |err| if (err != error.FileNotFound) return err;
}

/// Compares the last of `programs` with the objects that it was linked of; or, with
/// `checked`, what the thread checker says of the two programs when they run.
fn compare(arena: Allocator, io: Io, checked: bool, programs: []const []const u8, parts: []const []const u8) !void {
    if (programs.len != @as(usize, if (checked) 2 else 1) or parts.len == 0) fail("usage: llvm_parts linked --program=<file> --part=<object>... | reports --program=<file> --program=<file> --part=<object>...", .{});
    const objects = try arena.alloc([]const u8, parts.len);
    for (parts, objects) |part, *bytes| bytes.* = try Io.Dir.cwd().readFileAlloc(io, part, arena, .limited(4 << 30));
    const path = programs[programs.len - 1];
    const said = if (checked) said: {
        var texts: [2][]const u8 = undefined;
        for (programs, &texts) |program_path, *text| {
            const run = try std.process.run(arena, io, .{ .argv = &.{program_path} });
            text.* = run.stderr;
            // The checker's own exit code, when it found something.
            if (run.term != .exited or run.term.exited != 66) fail("{s} ended with {f}, not as the thread checker ends it:\n{s}", .{ program_path, run.term, run.stderr });
        }
        if (try reports.check(arena, texts[0], texts[1], objects)) |fault| fail("{s}: {s}", .{ path, fault });
        break :said try std.fmt.allocPrint(arena, "llvm_parts: the thread checker says the same of {s} whole and in {d} parts\n", .{ std.fs.path.basename(path), parts.len });
    } else said: {
        const bytes = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(8 << 30));
        var functions: usize = 0;
        if (try linked.check(arena, bytes, objects, &functions)) |fault| fail("{s} is not what its parts make: {s}: {s}{s}{s}", .{ path, fault.what, fault.name, if (fault.other.len > 0) " and " else "", fault.other });
        break :said try std.fmt.allocPrint(arena, "llvm_parts: {s} has the {d} functions of its {d} parts, each in its place\n", .{ std.fs.path.basename(path), functions, parts.len });
    };
    try Io.File.stdout().writeStreamingAll(io, said);
}

/// The name of what `argv` makes of a part with that sum. The compiler is what its program
/// file is.
pub fn nameOf(arena: Allocator, io: Io, sum: []const u8, argv: []const []const u8) ![]const u8 {
    const compiler = try Io.Dir.cwd().statFile(io, argv[0], .{});
    const said = try std.fmt.allocPrint(arena, "{s} {d} {d} {d}\n", .{ sum, compiler.size, compiler.mtime.nanoseconds, argv.len });
    return arena.dupe(u8, &sumOf(try std.mem.concat(arena, u8, &.{ said, try std.mem.join(arena, "\x00", argv) })));
}

/// A file of program.zig's, and the root files that the build makes for its modules.
const Described = struct {
    path: ?[]const u8 = null,
    made: std.ArrayList([]const u8) = .empty,

    fn take(self: *Described, arena: Allocator, argument: []const u8, comptime flag: []const u8) !bool {
        if (std.mem.startsWith(u8, argument, flag ++ "=")) {
            self.path = argument[flag.len + 1 ..];
        } else if (std.mem.startsWith(u8, argument, flag ++ "-file=")) {
            try self.made.append(arena, argument[(flag ++ "-file=").len..]);
        } else return false;
        return true;
    }

    fn modules(self: *const Described, arena: Allocator, io: Io, argv: []const []const u8, shared: []const *program.Module) ![]const *program.Module {
        const path = self.path orelse return &.{};
        const text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(64 << 20));
        const found = program.parse(arena, text, self.made.items, shared) catch |err| fail("{s}: {t}", .{ path, err });
        // A file of the repository's own is named from its root.
        const root = directoryOf(argv, "--build-root") orelse ".";
        for (found) |module| if (module.file) |file| if (!std.fs.path.isAbsolute(file)) {
            module.file = try std.fs.path.join(arena, &.{ root, file });
        };
        return found;
    }
};

/// Runs the compiler to its file at `whole`. The files that it read.
fn analyse(arena: Allocator, io: Io, given: []const []const u8, whole: []const u8) ![]const []const u8 {
    const listed = try std.fmt.allocPrint(arena, "{s}.arguments", .{whole});
    const said = try once(arena, io, given, listed, try argumentsFor(arena, given, &forLlvm(try writesTo(arena, whole)), &.{}));
    return (try said.orEnd(io)).inputs;
}

/// What a compiler with the arguments `text`, which it reads at `listed`, says in one update.
pub fn once(arena: Allocator, io: Io, given: []const []const u8, listed: []const u8, text: []const u8) !Said {
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = listed, .data = text });
    defer Io.Dir.cwd().deleteFile(io, listed) catch {};
    var child = try std.process.spawn(io, .{ .argv = &.{ given[0], given[1], try std.fmt.allocPrint(arena, "@{s}", .{listed}) }, .stdin = .pipe, .stdout = .pipe });
    errdefer child.kill(io);
    {
        var writer = child.stdin.?.writer(io, &.{});
        // One update, and then the end.
        try writer.interface.writeStruct(Client.Message.Header{ .tag = .update, .bytes_len = 0 }, .little);
        try writer.interface.writeStruct(Client.Message.Header{ .tag = .exit, .bytes_len = 0 }, .little);
    }
    var buffer: [1 << 16]u8 = undefined;
    var reader = child.stdout.?.readerStreaming(io, &buffer);
    const said = try hear(arena, &reader.interface, given);
    const term = try child.wait(io);
    if (said.wrong()) return said;
    if (term != .exited or term.exited != 0) fail("the compiler ended with {f}", .{term});
    if (said.inputs.len == 0) fail("the compiler did not say what it read", .{});
    return said;
}

/// The compiler's arguments in a file, as the build system writes them: a program has 1,400
/// modules, and who watches a build reads the program's name there.
pub fn argumentsFor(arena: Allocator, given: []const []const u8, asked: []const []const u8, more: []const []const u8) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    for ([_][]const []const u8{ given[2..], asked, more }) |arguments| for (arguments) |a| {
        try writeQuoted(&text.writer, a);
        try text.writer.writeByte(' ');
    };
    return text.written();
}

/// The compiler ends before LLVM and writes its file for it where `writes` says.
fn forLlvm(writes: []const u8) [5][]const u8 {
    return .{ "-fllvm", "-fno-libllvm", "-fno-emit-bin", writes, "--listen=-" };
}

fn writesTo(arena: Allocator, whole: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "--verbose-llvm-bc={s}", .{whole});
}

/// The compiler's messages of one update, up to its end or that of the stream. `made`: the name of the
/// directory that its program is in, below that of its cache.
pub const Said = struct {
    inputs: []const []const u8 = &.{},
    made: ?[]const u8 = null,
    errors: std.zig.ErrorBundle = .empty,
    all: bool = false,

    pub fn wrong(self: Said) bool {
        return self.errors.errorMessageCount() > 0;
    }

    /// Ends this process with the compiler's words when it found an error.
    pub fn orEnd(self: Said, io: Io) !Said {
        if (!self.wrong()) return self;
        try self.errors.renderToStderr(io, .{}, .auto);
        std.process.exit(1);
    }
};

pub fn hear(arena: Allocator, reader: *Io.Reader, given: []const []const u8) !Said {
    var said: Said = .{};
    while (!said.all) {
        const header = reader.takeStruct(Server.Message.Header, .little) catch |err| switch (err) {
            error.EndOfStream => break,
            else => |e| return e,
        };
        const body = reader.readAlloc(arena, header.bytes_len) catch |err| switch (err) {
            error.EndOfStream => break,
            else => |e| return e,
        };
        if (header.tag == stay.begins_anew) {
            std.debug.print("llvm_parts: {s}\n", .{body});
            continue;
        }
        switch (header.tag) {
            // The last of an update's, empty or not.
            .error_bundle => {
                said.all = true;
                said.errors = try Server.allocErrorBundle(arena, body);
            },
            .file_system_inputs => said.inputs = try pathsOf(arena, body, given),
            .emit_digest => {
                const digest = body[@min(body.len, @sizeOf(Server.Message.EmitDigest))..];
                if (digest.len != std.Build.Cache.bin_digest_len) fail("the compiler names its program by {d} bytes", .{digest.len});
                said.made = try arena.dupe(u8, &std.Build.Cache.binToHex(digest[0..std.Build.Cache.bin_digest_len].*));
            },
            else => {},
        }
    }
    return said;
}

/// `base`: where this program keeps what it knows of that compiler's file.
const Stayed = struct { inputs: []const []const u8, text: []u8, base: []const u8 };

/// The same from the compiler that stays in `directory` for just these arguments; null when there
/// is none and none can be had, or when it ended on the way.
fn analyseByOneThatStays(arena: Allocator, io: Io, by_build: []const []const u8, directory: []const u8) !?Stayed {
    const settled = try settle(arena, io, directory, by_build);
    const given = settled.given;
    const here = try std.process.currentPathAlloc(io, arena);
    const place: stay.Place = try .of(arena, directory, try nameOf(arena, io, here, given));
    const tool = try std.process.executablePathAlloc(io, arena);
    const asked = try stay.ask(arena, io, place, tool, given, try argumentsFor(arena, given, &forLlvm(try writesTo(arena, place.whole)), &.{"-fincremental"})) orelse return null;
    const stream = asked.stream;
    // Until then the file is this process's.
    defer stream.close(io);
    var buffer: [1 << 16]u8 = undefined;
    var reader = stream.reader(io, &buffer);
    const said = try (hear(arena, &reader.interface, given) catch |err| if (err == error.ReadFailed) return null else return err).orEnd(io);
    if (!said.all or said.inputs.len == 0) {
        try stay.noteEnd(arena, io, place, given, asked);
        return null;
    }
    const inputs = try arena.dupe([]const u8, said.inputs);
    for (inputs) |*path| path.* = try settled.whereMade(arena, path.*);
    return .{ .inputs = inputs, .text = try readPadded(arena, io, place.whole), .base = place.base };
}

/// `argv` of a program that the compiler does not have in its cache, though its file for LLVM is the
/// same byte for byte: where a program looks for its libraries is a part of what the compiler knows
/// it by (Compilation.zig `addNonIncrementalStuffToCacheManifest`), and nothing but a link reads
/// that, of which this has none. A cache of its own does not do: the paths in the debug information
/// begin where the cache is.
fn asAnother(arena: Allocator, io: Io, argv: []const []const u8, whole: []const u8) ![]const []const u8 {
    const now = Io.Clock.real.now(io);
    return std.mem.concat(arena, []const u8, &.{ argv, &.{ "-rpath", try std.fmt.allocPrint(arena, "{s} at {d}", .{ whole, now.nanoseconds }) } });
}

/// The paths of the compiler's message: each begins with a byte that says which
/// directory it is relative to, and the compiler was told where each of them is.
pub fn pathsOf(arena: Allocator, body: []const u8, argv: []const []const u8) ![]const []const u8 {
    // Looked for once: a program has a hundred thousand arguments and thousands of files.
    const zig_lib = directoryOf(argv, "--zig-lib-dir");
    const local_cache = directoryOf(argv, "--cache-dir");
    const global_cache = directoryOf(argv, "--global-cache-dir");
    const build_root = directoryOf(argv, "--build-root");
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, body, 0);
    while (it.next()) |prefixed| {
        if (prefixed.len == 0) continue;
        const root: ?[]const u8 = switch (@as(Server.Message.PathPrefix, @fromBackingInt(@intCast(prefixed[0] - 1)))) {
            .cwd => "",
            .zig_lib => zig_lib,
            .local_cache => local_cache,
            .global_cache => global_cache,
            .build_root => build_root,
        };
        const path = prefixed[1..];
        try out.append(arena, if (root) |dir| if (dir.len == 0) path else try std.fs.path.join(arena, &.{ dir, path }) else fail("the compiler read a file in a directory that it was not given: {s}", .{path}));
    }
    return out.items;
}

pub fn directoryOf(argv: []const []const u8, flag: []const u8) ?[]const u8 {
    for (argv[0 .. argv.len - 1], argv[1..]) |a, value| if (std.mem.eql(u8, a, flag)) return value;
    return null;
}

/// `parts: "<path>" "<path>"`, as the build reads it (std.Build.Cache.DepTokenizer).
fn rule(arena: Allocator, inputs: []const []const u8) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    try text.writer.writeAll("parts:");
    for (inputs) |path| {
        if (std.mem.indexOfAny(u8, path, "\"\n") != null) fail("a file that the compiler read has a name that no rule can hold: {s}", .{path});
        try text.writer.print(" \\\n \"{s}\"", .{path});
    }
    try text.writer.writeByte('\n');
    return text.written();
}

test "an object is known by what LLVM was told, wherever the tree and its caches are" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    const zig = try std.process.executablePathAlloc(io, arena);
    const told = [_][]const u8{ zig, "build-obj", "-fstrip", "--cache-dir", "/a/cache", "--global-cache-dir", "/g", "--build-root", "/a", "--zig-lib-dir", "/z", "-cflags", "-O3" };
    var there = told;
    there[4] = "/b/cache";
    there[8] = "/b";
    try std.testing.expectEqualStrings(try nameOf(arena, io, "sum", try withoutPlaces(arena, &told)), try nameOf(arena, io, "sum", try withoutPlaces(arena, &there)));
    there[12] = "-O2";
    try std.testing.expect(!std.mem.eql(u8, try nameOf(arena, io, "sum", try withoutPlaces(arena, &told)), try nameOf(arena, io, "sum", try withoutPlaces(arena, &there))));
}

test {
    _ = @import("parts_test.zig");
    _ = @import("names_test.zig");
    _ = @import("error_names.zig");
    _ = @import("lines_test.zig");
    _ = @import("cut_test.zig");
    _ = @import("runs_test.zig");
    _ = @import("made_of.zig");
    _ = program;
    _ = bitstream;
    _ = @import("records.zig");
    _ = split;
    _ = check;
    _ = linked;
    _ = reports;
    _ = stay;
    _ = @import("layouts.zig");
    _ = patched;
    _ = @import("given_once.zig");
    _ = @import("settled.zig");
    _ = @import("libraries.zig");
    _ = @import("archive.zig");
    _ = @import("aliases.zig");
    _ = @import("sums.zig");
    _ = @import("processor.zig");
    _ = @import("known.zig");
    _ = copied;
    _ = what_runs;
}

const testing = std.testing;

test "the rule of the inputs is read back as make reads it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const paths = [_][]const u8{ "src/dom/root.zig", "/a b/c.zig", "/x$y/#1.zig" };
    var it: std.Build.Cache.DepTokenizer = .{ .bytes = try rule(arena, &paths) };
    var got: std.ArrayList([]const u8) = .empty;
    while (it.next()) |token| switch (token) {
        .prereq => |p| try got.append(arena, p),
        .prereq_must_resolve => {
            var resolved: std.ArrayList(u8) = .empty;
            try token.resolve(arena, &resolved);
            try got.append(arena, resolved.items);
        },
        .target, .target_must_resolve => {},
        else => return error.NoRule,
    };
    try testing.expectEqual(paths.len, got.items.len);
    for (paths, got.items) |want, is| try testing.expectEqualStrings(want, is);
}

test "a path of the compiler's message is below the directory that it was told" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const paths = try pathsOf(arena_state.allocator(), "\x01src/a.zig\x00\x02std/std.zig\x00\x03o/1/options.zig", &.{ "zig", "build-exe", "--cache-dir", "/cache", "--zig-lib-dir", "/zig/lib" });
    try testing.expectEqual(@as(usize, 3), paths.len);
    try testing.expectEqualStrings("src/a.zig", paths[0]);
    try testing.expectEqualStrings("/zig/lib/std/std.zig", paths[1]);
    try testing.expectEqualStrings("/cache/o/1/options.zig", paths[2]);
}

test "a file that is saved while the compiler reads it is read again" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const here = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const files = [_][]const u8{try std.fs.path.join(arena, &.{ here, "a.zig" })};
    try tmp.dir.writeFile(io, .{ .sub_path = "a.zig", .data = "one" });
    const saved = (try tmp.dir.statFile(io, "a.zig", .{})).mtime.nanoseconds;
    try testing.expect(!try savedMeanwhile(io, &.{"/no/such/cache"}, &files, saved + 1, 0));
    try testing.expect(try savedMeanwhile(io, &.{ null, "/no/such/cache" }, &files, saved, 0));
    try testing.expect(!try savedMeanwhile(io, &.{ null, here }, &files, saved, 0));
    try tmp.dir.deleteFile(io, "a.zig");
    try testing.expect(try savedMeanwhile(io, &.{}, &files, saved + 1, 0));
    try testing.expect(try clock(arena, io, here) >= saved);
}

test "the clock of a directory is asked by several programs at once" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const here = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(here);
    const Asker = struct {
        fn ask(directory: []const u8, failed: *std.atomic.Value(u32)) void {
            var arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
            defer arena.deinit();
            for (0..200) |_| _ = clock(arena.allocator(), testing.io, directory) catch {
                _ = failed.fetchAdd(1, .monotonic);
            };
        }
    };
    var failed: std.atomic.Value(u32) = .init(0);
    var threads: [4]std.Thread = undefined;
    for (&threads) |*thread| thread.* = try std.Thread.spawn(.{}, Asker.ask, .{ here, &failed });
    for (threads) |thread| thread.join();
    try testing.expectEqual(0, failed.raw);
}

test "an object goes that no build took for a week, and nothing else" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    for ([_][]const u8{ "a.o", "b.o", "b.o.0f3a", "notes" }) |name| try tmp.dir.writeFile(io, .{ .sub_path = name, .data = "x" });
    const path = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(path);
    const now: Io.Timestamp = .now(io, .real);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try dropUnused(arena.allocator(), io, path, .{ .nanoseconds = now.nanoseconds + kept_for - std.time.ns_per_hour }, most_kept);
    try tmp.dir.access(io, "a.o", .{});
    try tmp.dir.access(io, "b.o", .{});
    try dropUnused(arena.allocator(), io, path, .{ .nanoseconds = now.nanoseconds + kept_for + std.time.ns_per_hour }, most_kept);
    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "a.o", .{}));
    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "b.o", .{}));
    try testing.expectError(error.FileNotFound, tmp.dir.access(io, "b.o.0f3a", .{}));
    try tmp.dir.access(io, "notes", .{});
}

test "an object that is copied to another disk was taken then, and its directory knows it" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const here = try tmp.dir.realPathFileAlloc(io, ".", arena);
    try tmp.dir.writeFile(io, .{ .sub_path = "kept.o", .data = "x" });
    const long_ago: Io.Timestamp = .{ .nanoseconds = 1000 * std.time.ns_per_s };
    try tmp.dir.setTimestamps(io, "kept.o", .{ .modify_timestamp = .{ .new = long_ago } });
    try copyTo(arena, io, try std.fs.path.join(arena, &.{ here, "kept.o" }), try std.fs.path.join(arena, &.{ here, "own.o" }));
    try testing.expect((try tmp.dir.statFile(io, "kept.o", .{})).mtime.nanoseconds > long_ago.nanoseconds);
    try testing.expectEqualStrings("x", try tmp.dir.readFileAlloc(io, "own.o", arena, .limited(16)));
}

test "where a directory has more objects than it may hold, those go that were taken the longest ago" {
    const now: Io.Timestamp = .{ .nanoseconds = 100 * kept_for };
    const ago = struct {
        fn ago(of: Io.Timestamp, hours: i96) Io.Timestamp {
            return .{ .nanoseconds = of.nanoseconds - hours * std.time.ns_per_hour };
        }
    }.ago;
    var objects = [_]Object{
        .{ .name = "of today", .size = 30, .taken = ago(now, 1) },
        .{ .name = "of yesterday", .size = 40, .taken = ago(now, 25) },
        .{ .name = "of last month", .size = 5, .taken = ago(now, 700) },
        .{ .name = "of the day before", .size = 20, .taken = ago(now, 49) },
    };
    // None is too many, and one is too old.
    try testing.expectEqual(1, countUnused(&objects, now, 95));
    try testing.expectEqualStrings("of last month", objects[0].name);
    // A byte too many: a quarter of the room is free after it.
    try testing.expectEqual(2, countUnused(&objects, now, 94));
    try testing.expectEqualStrings("of the day before", objects[1].name);
    try testing.expectEqual(3, countUnused(&objects, now, 50));
    try testing.expectEqual(4, countUnused(&objects, now, 20));
    try testing.expectEqual(0, countUnused(&.{}, now, 0));
}
