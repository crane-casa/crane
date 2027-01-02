//! A whole program from a compiler that stays, for a target whose machine code Zig makes itself
//! (GitHub #1453).
//!
//! There the compiler does more than its analysis once and then for each change: it puts the
//! functions that changed into the program that it linked before (`-fincremental`, and the linker
//! that can do that, src/link/Elf2.zig in Zig 0.17.1). One line in a program of 190,000 functions is
//! 4 to 8 billion instructions so, from the file that was saved to the program that runs, where
//! 1,049 are needed from nothing.
//!
//! The build gets a second name of that program, no copy: with its debug information it has some
//! hundred megabytes. The next change is made in the same file, so what the build knows of it from an
//! earlier time is not true any more: it asks each time, and knows the program by a sum of the files
//! that it was made of, with their sizes and times (`Asked.sum`).
//!
//! The engine's startup data has another place each time that its bytes are others, and a compiler
//! that stays knows only one. A program finds it by a text with its path. `Asked.data` names the
//! text: the program gets one with the path of a copy that stays where it is, and `keep` makes the
//! copy, for all programs of the build. The program does not wait for it: who runs it does.
//!
//! That linker takes more of the static libraries than others do: libraries.zig.
//!
//! What such a program is not: one that a debugger or a trace can say the lines of. It has the names
//! of its functions, and the lines of a change are not in it (Zig 0.17.1).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const main = @import("main.zig");
const stay = @import("stay.zig");
const libraries = @import("libraries.zig");
const aliases = @import("aliases.zig");
const settle = @import("settled.zig").settle;

pub const Asked = struct {
    /// The compiler, its command, and its arguments with the program's modules and all that is linked.
    given: []const []const u8,
    /// Where the compilers that stay are found.
    directory: []const u8,
    /// The names of texts of the program: each is to say where a file is that `keep` has.
    data: []const []const u8,
    out: []const u8,
    sum: []const u8,
};

const asks = [_][]const u8{ "-fno-llvm", "-fno-lld", "-fnew-linker", "-fincremental", "--listen=-" };

/// The same program from nothing, by the same back end and the linker that a build without -Dstay has. That one
/// puts nothing into a program that is there already.
const by_other_linker = [_][]const u8{ "-fno-llvm", "-fno-lld", "-fno-new-linker", "--listen=-" };

/// Makes the program.
pub fn make(arena: Allocator, io: Io, by_build: Asked) !void {
    try Io.Dir.cwd().createDirPath(io, by_build.directory);
    var asked = by_build;
    asked.given = (try settle(arena, io, asked.directory, try libraries.withoutTwins(arena, io, asked.directory, by_build.given))).given;
    const given = asked.given;
    var more: std.ArrayList([]const u8) = .empty;
    for (asked.data) |one| try more.append(arena, try textAt(arena, io, given, asked.directory, one));
    // The names that this program lacks, of the build before.
    const first = try placeFor(arena, io, asked, &.{});
    const listed = try std.mem.concat(arena, u8, &.{ first.base, ".unused" });
    var names: []const []const u8 = &.{};
    if (Io.Dir.cwd().readFileAlloc(io, listed, arena, .limited(1 << 20))) |text| {
        names = try linesOf(arena, text);
    } else |err| if (err != error.FileNotFound) return err;
    const said = while (true) {
        const place = try placeFor(arena, io, asked, names);
        const beside: []const []const u8 = if (names.len > 0) &.{try objectOf(arena, io, given, try std.mem.concat(arena, u8, &.{ place.base, ".unused" }), try libraries.sourceOf(arena, names))} else &.{};
        const said = try update(arena, io, asked, place, try std.mem.concat(arena, []const u8, &.{ more.items, beside }));
        if (!said.wrong()) break said;
        const lacks = try libraries.lacking(arena, said.errors) orelse &.{};
        if (lacks.len == 0 or !try libraries.askedFor(arena, io, given, lacks)) _ = try said.orEnd(io);
        // Its libraries are what they were when it began, so one that has the names begins anew.
        stay.finish(io, place.socket);
        names = try std.mem.concat(arena, []const u8, &.{ names, lacks });
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = listed, .data = try std.mem.join(arena, "\n", names) });
        std.debug.print("llvm_parts: {s} is linked once more, with {d} names that only unused members of its libraries ask for\n", .{ main.directoryOf(given, "--name") orelse "the program", names.len });
    };
    const cache = main.directoryOf(given, "--cache-dir") orelse main.fail("the compiler was given no --cache-dir", .{});
    const made = try std.fs.path.join(arena, &.{ cache, "o", said.made orelse main.fail("the compiler did not say where its program is", .{}), main.directoryOf(given, "--name") orelse main.fail("the program has no --name", .{}) });
    if (try aliases.look(arena, io, made, try std.mem.concat(arena, u8, &.{ first.base, ".aliases" }))) |fault| {
        main.fail("{s} has a place of its own for {s}, and {s} writes to it under the name {s} too, which nobody has told it of: the platform's build file has to define both (besidePatched)", .{ std.fs.path.basename(made), fault.variable, fault.library, fault.other });
    }
    Io.Dir.cwd().deleteFile(io, asked.out) catch |err| if (err != error.FileNotFound) return err;
    try Io.Dir.cwd().hardLink(made, .cwd(), asked.out, io, .{});
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = asked.sum, .data = &try sumOfFiles(arena, io, said.inputs) });
}

fn placeFor(arena: Allocator, io: Io, asked: Asked, names: []const []const u8) !stay.Place {
    const here = try std.process.currentPathAlloc(io, arena);
    return .of(arena, asked.directory, try main.nameOf(arena, io, here, try std.mem.concat(arena, []const u8, &.{ asked.given, asked.data, names })));
}

pub fn linesOf(arena: Allocator, text: []const u8) ![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, text, '\n');
    while (it.next()) |line| try lines.append(arena, line);
    return lines.items;
}

/// What the compiler with the arguments of the build and `more` says of the files as they are now.
fn update(arena: Allocator, io: Io, asked: Asked, place: stay.Place, more: []const []const u8) !main.Said {
    const text = try main.argumentsFor(arena, asked.given, &asks, more);
    var again: usize = 0;
    while (true) : (again += 1) {
        const since = try main.clock(arena, io, asked.directory);
        // One that was there already may have come to its end by what it had kept of earlier edits:
        // another begins from nothing. One that ends there too ends by the program itself: the
        // linker that can patch has such programs (GitHub #2036). The other linker has that one, until
        // an edit that the other has no fault with.
        const first = try fromOneThatStays(arena, io, place, asked.given, text);
        const last = if (first == .ended_at_an_edit) try fromOneThatStays(arena, io, place, asked.given, text) else first;
        if (last == .ended_from_nothing) std.debug.print("llvm_parts: {s}: the compiler ends at this program, by a fault of its linker that puts changes into programs; the other linker makes it from nothing (the next edit may have it go on)\n", .{stay.rootOf(asked.given)});
        const said = if (last == .said) last.said else try main.once(arena, io, asked.given, try std.mem.concat(arena, u8, &.{ place.arguments, ".once" }), try main.argumentsFor(arena, asked.given, &by_other_linker, more));
        // Each file is what it was when the compiler began to read, so `Asked.sum` is of what it read.
        if (said.wrong() or !try main.savedMeanwhile(io, &.{ main.directoryOf(asked.given, "--global-cache-dir"), asked.directory }, said.inputs, since, again)) return said;
    }
}

/// Has what is in `file` at the place that the text `name` of the programs says.
pub fn keep(arena: Allocator, io: Io, directory: []const u8, name: []const u8, file: []const u8) !void {
    try Io.Dir.cwd().createDirPath(io, directory);
    const path = try placeOf(arena, directory, name);
    const is = try Io.Dir.cwd().readFileAlloc(io, file, arena, .limited(1 << 30));
    if (Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 30))) |was| {
        if (std.mem.eql(u8, was, is)) return;
    } else |err| if (err != error.FileNotFound) return err;
    // One that runs has the file as it was.
    const beside = try std.mem.concat(arena, u8, &.{ path, ".new" });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = beside, .data = is });
    try Io.Dir.rename(.cwd(), beside, .cwd(), path, io);
}

fn placeOf(arena: Allocator, directory: []const u8, name: []const u8) ![]const u8 {
    return std.fs.path.join(arena, &.{ directory, try std.mem.concat(arena, u8, &.{ name, ".bin" }) });
}

const FromOneThatStays = union(enum) { said: main.Said, ended_at_an_edit, ended_from_nothing, none };

/// `none`: none stays, and none can be had.
fn fromOneThatStays(arena: Allocator, io: Io, place: stay.Place, given: []const []const u8, text: []const u8) !FromOneThatStays {
    const asked = try stay.ask(arena, io, place, try std.process.executablePathAlloc(io, arena), given, text) orelse return .none;
    const stream = asked.stream;
    // Until then nobody else has the program changed.
    defer stream.close(io);
    var buffer: [1 << 16]u8 = undefined;
    var reader = stream.reader(io, &buffer);
    const said: main.Said = main.hear(arena, &reader.interface, given) catch |err| if (err == error.ReadFailed) .{} else return err;
    if (said.wrong() or (said.all and said.inputs.len > 0 and said.made != null)) return .{ .said = said };
    try stay.noteEnd(arena, io, place, given, asked);
    return if (asked.is_new) .ended_from_nothing else .ended_at_an_edit;
}

/// The object in which the text of `one`, "<name>:<bytes>", is the path of what `keep` has for that name.
fn textAt(arena: Allocator, io: Io, given: []const []const u8, stay_in: []const u8, one: []const u8) ![]const u8 {
    const name, const length = std.mem.cutScalar(u8, one, ':') orelse main.fail("--data={s}: how long the text is stands behind its name", .{one});
    const bytes = std.fmt.parseInt(usize, length, 10) catch main.fail("--data={s}: how long is the text?", .{one});
    const path = try std.fs.path.join(arena, &.{ try Io.Dir.cwd().realPathFileAlloc(io, stay_in, arena), std.fs.path.basename(try placeOf(arena, stay_in, name)) });
    if (path.len > bytes) main.fail("the programs have {d} bytes for the path of what they read, and it is longer: {s}", .{ bytes, path });
    // (An earlier build's object of that name may have it in another form.)
    const base = try std.fs.path.join(arena, &.{ stay_in, try std.fmt.allocPrint(arena, "{s}-{d}", .{ name, bytes }) });
    return objectOf(arena, io, given, base, try sourceOf(arena, name, path, bytes));
}

/// `<base>.o`, of that Zig source, which is always the same for one base.
fn objectOf(arena: Allocator, io: Io, given: []const []const u8, base: []const u8, text: []const u8) ![]const u8 {
    const object = try std.mem.concat(arena, u8, &.{ base, ".o" });
    if (Io.Dir.cwd().access(io, object, .{})) |_| return object else |err| if (err != error.FileNotFound) return err;
    const source = try std.mem.concat(arena, u8, &.{ base, ".zig" });
    // Another program's may be making it.
    const beside = try std.fmt.allocPrint(arena, "{s}.{x}", .{ object, std.mem.readInt(u64, main.sumOf(try std.mem.join(arena, "\x00", given))[0..8], .little) });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = source, .data = text });
    var command: std.ArrayList([]const u8) = .empty;
    try command.appendSlice(arena, &.{ given[0], "build-obj", "-fstrip", "-Osmall", source, try std.fmt.allocPrint(arena, "-femit-bin={s}", .{beside}) });
    for ([_][]const u8{ "--cache-dir", "--global-cache-dir", "--zig-lib-dir" }) |flag| if (main.directoryOf(given, flag)) |directory| try command.appendSlice(arena, &.{ flag, directory });
    var child = try std.process.spawn(io, .{ .argv = command.items });
    const term = try child.wait(io);
    if (term != .exited or term.exited != 0) main.fail("the compiler made nothing of {s}: {f}", .{ source, term });
    try Io.Dir.rename(.cwd(), beside, .cwd(), object, io);
    return object;
}

/// The text `name`, `bytes` long: a shorter path has "/" in front, which are one to the system.
fn sourceOf(arena: Allocator, name: []const u8, path: []const u8, bytes: usize) ![]const u8 {
    const text = try arena.alloc(u8, bytes);
    @memset(text, '/');
    @memcpy(text[bytes - path.len ..], path);
    return std.fmt.allocPrint(arena, "export const {f}: [{d}]u8 = \"{f}\".*;\n", .{ std.zig.fmtId(name), bytes, std.zig.fmtString(text) });
}

/// Of the files' names, sizes and times: another one whenever the program may be another one.
pub fn sumOfFiles(arena: Allocator, io: Io, files: []const []const u8) ![32]u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    for (files) |path| {
        const stat = Io.Dir.cwd().statFile(io, path, .{}) catch |err| {
            try text.writer.print("{s} {t}\n", .{ path, err });
            continue;
        };
        try text.writer.print("{s} {d} {d}\n", .{ path, stat.size, stat.mtime.nanoseconds });
    }
    return main.sumOf(text.written());
}

const testing = std.testing;

test "a text with a path is a constant of its name" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings("export const where_it_is: [15]u8 = \"////a \\\"b\\\"/c.bin\".*;\n", try sourceOf(arena.allocator(), "where_it_is", "/a \"b\"/c.bin", 15));
}

test "what is kept for a program is where its text says, and is written anew only when it is another" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const here = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const file = try std.fs.path.join(arena, &.{ here, "data" });
    try tmp.dir.writeFile(io, .{ .sub_path = "data", .data = "one" });
    try keep(arena, io, here, "where_it_is", file);
    try testing.expectEqualStrings("one", try tmp.dir.readFileAlloc(io, "where_it_is.bin", arena, .limited(100)));
    const first = (try tmp.dir.statFile(io, "where_it_is.bin", .{})).inode;
    try keep(arena, io, here, "where_it_is", file);
    try testing.expectEqual(first, (try tmp.dir.statFile(io, "where_it_is.bin", .{})).inode);
    try tmp.dir.writeFile(io, .{ .sub_path = "data", .data = "two" });
    try keep(arena, io, here, "where_it_is", file);
    try testing.expectEqualStrings("two", try tmp.dir.readFileAlloc(io, "where_it_is.bin", arena, .limited(100)));
}

test "a program is known by its files: another size or time of one is another program" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.zig", .data = "x" });
    const files = [_][]const u8{ try std.fs.path.join(arena.allocator(), &.{ try tmp.dir.realPathFileAlloc(io, ".", arena.allocator()), "a.zig" }), "/no/such/file" };
    const first = try sumOfFiles(arena.allocator(), io, &files);
    try testing.expectEqualStrings(&first, &try sumOfFiles(arena.allocator(), io, &files));
    try tmp.dir.writeFile(io, .{ .sub_path = "a.zig", .data = "xy" });
    try testing.expect(!std.mem.eql(u8, &first, &try sumOfFiles(arena.allocator(), io, &files)));
}
