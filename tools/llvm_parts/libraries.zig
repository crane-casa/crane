//! What a program that is patched needs of its static libraries (GitHub #2036).
//!
//! Its linker takes every member of a library, where others take one when something asks for a symbol
//! of it. Two things come of that.
//!
//! Two libraries may have an object that defines the same. Of the later one a copy is linked that does
//! not have it (archive.zig).
//!
//! And a member that nobody needs asks for what the program may not have: the C of the picture codecs
//! calls functions that Zig code beside it makes, and a program that shows no picture has none of that
//! code. Each such name gets a weak definition, which ends the program when it is called. A definition
//! of the program's own takes its place. A name that no library asks for stays the error that it is.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const main = @import("main.zig");
const patched = @import("patched.zig");
const archive = @import("archive.zig");

fn isLibrary(argument: []const u8) bool {
    return std.mem.endsWith(u8, argument, ".a") and argument[0] != '-';
}

/// `given` with a copy in place of each library that defines again what one before it does. The copies
/// are in `directory`, and what was found is written there for the next time.
pub fn withoutTwins(arena: Allocator, io: Io, directory: []const u8, given: []const []const u8) ![]const []const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    for (given) |argument| if (isLibrary(argument)) try paths.append(arena, argument);
    const listed = try std.fmt.allocPrint(arena, "{s}/{s}.libraries", .{ directory, (try patched.sumOfFiles(arena, io, paths.items))[0..16] });
    const linked = if (Io.Dir.cwd().readFileAlloc(io, listed, arena, .limited(1 << 20))) |text|
        try patched.linesOf(arena, text)
    else |err| switch (err) {
        error.FileNotFound => found: {
            const found = try copiesOf(arena, io, directory, paths.items);
            try Io.Dir.cwd().writeFile(io, .{ .sub_path = listed, .data = try std.mem.join(arena, "\n", found) });
            break :found found;
        },
        else => |other| return other,
    };
    const out = try arena.dupe([]const u8, given);
    var next: usize = 0;
    for (out) |*argument| if (isLibrary(argument.*)) {
        argument.* = linked[next];
        next += 1;
    };
    return out;
}

/// What is linked for each of `paths`, in their order.
fn copiesOf(arena: Allocator, io: Io, directory: []const u8, paths: []const []const u8) ![]const []const u8 {
    // All of them at once have some hundred megabytes.
    var bytes: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer bytes.deinit();
    const gpa = bytes.allocator();
    var before: std.ArrayList(archive.Archive) = .empty;
    const out = try arena.dupe([]const u8, paths);
    for (out) |*path| {
        const own = archive.Archive.read(gpa, try Io.Dir.cwd().readFileAlloc(io, path.*, gpa, .unlimited)) catch |err| if (err == error.NotAnArchive) continue else return err;
        if (try archive.without(gpa, &own, before.items)) |rest| {
            const copy = try std.fmt.allocPrint(arena, "{s}/{s}-{s}", .{ directory, main.sumOf(rest)[0..16], std.fs.path.basename(path.*) });
            // Another program's may be written at the same time.
            const beside = try std.fmt.allocPrint(arena, "{s}.{x}", .{ copy, @intFromPtr(rest.ptr) });
            try Io.Dir.cwd().writeFile(io, .{ .sub_path = beside, .data = rest });
            try Io.Dir.rename(.cwd(), beside, .cwd(), copy, io);
            path.* = copy;
        }
        try before.append(gpa, own);
    }
    return out;
}

const unknown = "undefined global symbol '";

/// The names that the linker says are nowhere; null when it, or the compiler, says anything else.
pub fn lacking(arena: Allocator, errors: std.zig.ErrorBundle) !?[]const []const u8 {
    if (errors.errorMessageCount() == 0) return null;
    var names: std.ArrayList([]const u8) = .empty;
    for (errors.getMessages()) |message| {
        const text = errors.nullTerminatedString(errors.getErrorMessage(message).msg);
        if (!std.mem.startsWith(u8, text, unknown) or !std.mem.endsWith(u8, text, "'")) return null;
        try names.append(arena, text[unknown.len .. text.len - 1]);
    }
    return names.items;
}

/// Whether the libraries among `arguments` ask for every one of `names`.
pub fn askedFor(arena: Allocator, io: Io, arguments: []const []const u8, names: []const []const u8) !bool {
    var left: std.StringHashMapUnmanaged(void) = .empty;
    for (names) |name| try left.put(arena, name, {});
    // One of them has some hundred megabytes, and one is needed at a time.
    var one: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer one.deinit();
    for (arguments) |path| {
        if (left.count() == 0) return true;
        if (!isLibrary(path)) continue;
        _ = one.reset(.free_all);
        const gpa = one.allocator();
        const library = archive.Archive.read(gpa, try Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited)) catch |err| if (err == error.NotAnArchive) continue else return err;
        for (library.members) |member| {
            var symbols = try archive.Symbols.of(member.content);
            while (try symbols.next()) |symbol| if (!symbol.defined) {
                _ = left.remove(symbol.name);
            };
        }
    }
    return left.count() == 0;
}

/// The source of an object with a weak definition of each of `names`.
pub fn sourceOf(arena: Allocator, names: []const []const u8) ![]const u8 {
    var text: Io.Writer.Allocating = .init(arena);
    try text.writer.writeAll("comptime {\n");
    for (names) |name| try text.writer.print("    @export(&nobodyHasIt, .{{ .name = \"{f}\", .linkage = .weak }});\n", .{std.zig.fmtString(name)});
    try text.writer.writeAll("}\n\nfn nobodyHasIt() callconv(.c) noreturn {\n    @trap();\n}\n");
    return text.written();
}

const testing = std.testing;

fn bundleOf(messages: []const []const u8) !std.zig.ErrorBundle {
    var wip: std.zig.ErrorBundle.Wip = try .init(testing.allocator);
    defer wip.deinit();
    for (messages) |message| try wip.addRootErrorMessage(.{ .msg = try wip.addString(message) });
    return wip.toOwnedBundle("");
}

test "the names that the linker lacks are read when it lacks names and nothing else" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var both = try bundleOf(&.{ "undefined global symbol 'one'", "undefined global symbol 'two'" });
    defer both.deinit(testing.allocator);
    const names = (try lacking(arena.allocator(), both)).?;
    try testing.expectEqual(@as(usize, 2), names.len);
    try testing.expectEqualStrings("one", names[0]);
    try testing.expectEqualStrings("two", names[1]);
    var other = try bundleOf(&.{ "undefined global symbol 'one'", "expected type 'u8', found 'u32'" });
    defer other.deinit(testing.allocator);
    try testing.expect(try lacking(arena.allocator(), other) == null);
    try testing.expect(try lacking(arena.allocator(), .empty) == null);
}

/// A library whose members have the first of these names each and ask for the others.
fn libraryOf(arena: Allocator, members: []const []const []const u8) ![]const u8 {
    const made = try arena.alloc(archive.Made, members.len);
    for (members, made) |names, *member| {
        const symbols = try arena.alloc(archive.Written, names.len);
        for (names, symbols, 0..) |name, *symbol, i| symbol.* = .{ .name = name, .defined = i == 0 };
        member.* = .{ .name = "member.o", .content = try archive.object(arena, symbols), .symbols = names[0..1] };
    }
    return archive.library(arena, made);
}

test "what a member of a library asks for is found, and what one only has is not" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try tmp.dir.writeFile(io, .{ .sub_path = "liba.a", .data = try libraryOf(arena, &.{ &.{ "has", "asks" }, &.{ "has_too", "asks_for_more" } }) });
    try tmp.dir.writeFile(io, .{ .sub_path = "libb.a", .data = try libraryOf(arena, &.{&.{ "another", "asks_here" }}) });
    try tmp.dir.writeFile(io, .{ .sub_path = "libtext.a", .data = "a text for the linker, and no library" });
    const here = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const arguments = [_][]const u8{ "-lc", try std.fs.path.join(arena, &.{ here, "liba.a" }), try std.fs.path.join(arena, &.{ here, "libtext.a" }), "--name", "x", try std.fs.path.join(arena, &.{ here, "libb.a" }) };
    try testing.expect(try askedFor(arena, io, &arguments, &.{ "asks", "asks_for_more", "asks_here" }));
    try testing.expect(!try askedFor(arena, io, &arguments, &.{ "asks", "has" }));
    try testing.expect(!try askedFor(arena, io, &arguments, &.{"nobody_says_it"}));
}

test "the later of two libraries that define the same is a copy without it, and the same one the next time" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try tmp.dir.createDir(io, "stay", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "liba.a", .data = try libraryOf(arena, &.{ &.{"one"}, &.{"both"} }) });
    try tmp.dir.writeFile(io, .{ .sub_path = "libb.a", .data = try libraryOf(arena, &.{ &.{"both"}, &.{"two"} }) });
    const here = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const directory = try std.fs.path.join(arena, &.{ here, "stay" });
    const given = [_][]const u8{ "zig", try std.fs.path.join(arena, &.{ here, "liba.a" }), "-lc", try std.fs.path.join(arena, &.{ here, "libb.a" }) };
    const out = try withoutTwins(arena, io, directory, &given);
    try testing.expectEqual(given.len, out.len);
    for (given[0..3], out[0..3]) |want, is| try testing.expectEqualStrings(want, is);
    try testing.expectEqualSlices(u8, try libraryOf(arena, &.{&.{"two"}}), try Io.Dir.cwd().readFileAlloc(io, out[3], arena, .unlimited));
    const first = (try Io.Dir.cwd().statFile(io, out[3], .{})).inode;
    const again = try withoutTwins(arena, io, directory, &given);
    try testing.expectEqualStrings(out[3], again[3]);
    try testing.expectEqual(first, (try Io.Dir.cwd().statFile(io, again[3], .{})).inode);
}

test "each name gets a weak definition" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings(
        \\comptime {
        \\    @export(&nobodyHasIt, .{ .name = "one", .linkage = .weak });
        \\    @export(&nobodyHasIt, .{ .name = "two", .linkage = .weak });
        \\}
        \\
        \\fn nobodyHasIt() callconv(.c) noreturn {
        \\    @trap();
        \\}
        \\
    , try sourceOf(arena.allocator(), &.{ "one", "two" }));
}
