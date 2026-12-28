//! One place for each module that the build makes.
//!
//! What the build makes lies in a directory that is named by what went into it
//! (`<cache>/o/<sum>/options.zig`), so another change puts it somewhere else: the engine's own
//! tests name its startup data by its path, and each edit of the adapter makes that data anew.
//! A compiler that stays is found by its arguments (stay.zig). It would be another one each
//! time, begun from nothing, beside the last one with its 4 GB.
//!
//! So it gets such a module's directory by a link, whose own place is the same for the same
//! program, and finds there what has changed as it does in any file.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const main = @import("main.zig");

pub const Settled = struct {
    /// The compiler, its command and its arguments, with the links.
    given: []const []const u8,
    links: []const Link = &.{},

    const Link = struct { at: []const u8, to: []const u8 };

    /// `path`, which the compiler says that it read, where the build made it: that is what a
    /// build system has to look at later.
    pub fn whereMade(self: Settled, arena: Allocator, path: []const u8) ![]const u8 {
        for (self.links) |link| if (std.mem.startsWith(u8, path, link.at) and path.len > link.at.len and path[link.at.len] == '/')
            return std.mem.concat(arena, u8, &.{ link.to, path[link.at.len..] });
        return path;
    }
};

/// `given` for a compiler that stays in `directory`.
pub fn settle(arena: Allocator, io: Io, directory: []const u8, given: []const []const u8) !Settled {
    // The program is what the words say without those places.
    const words = try arena.dupe([]const u8, given);
    var links: std.ArrayList(Settled.Link) = .empty;
    for (words, given) |*word, a| if (Made.of(a)) |made| {
        word.* = try std.mem.concat(arena, u8, &.{ made.module, made.file });
        try links.append(arena, .{ .at = "", .to = made.directory });
    };
    if (links.items.len == 0) return .{ .given = given };
    const here = try std.process.currentPathAlloc(io, arena);
    const name = try main.nameOf(arena, io, here, words);
    const at = try std.fs.path.join(arena, &.{ directory, try std.mem.concat(arena, u8, &.{ name[0..16], ".made" }) });
    try Io.Dir.cwd().createDirPath(io, at);
    var n: usize = 0;
    for (words, given) |*word, a| if (Made.of(a)) |made| {
        const link = &links.items[n];
        link.at = try std.fmt.allocPrint(arena, "{s}/{d}", .{ at, n });
        link.to = try std.fs.path.resolve(arena, &.{ here, made.directory });
        try point(arena, io, link.*);
        word.* = try std.mem.concat(arena, u8, &.{ made.module, link.at, made.file });
        n += 1;
    };
    return .{ .given = words, .links = links.items };
}

/// `-M<module>=<cache>/o/<sum>/<file>`, taken apart.
const Made = struct {
    /// With the `=`.
    module: []const u8,
    directory: []const u8,
    /// With the `/` in front of it.
    file: []const u8,

    fn of(word: []const u8) ?Made {
        if (!std.mem.startsWith(u8, word, "-M")) return null;
        const path = (std.mem.indexOfScalar(u8, word, '=') orelse return null) + 1;
        // The innermost: a build may have its cache in what another one made.
        var at = word.len;
        while (std.mem.lastIndexOf(u8, word[path..at], "/o/")) |found| : (at = path + found) {
            const sum = path + found + "/o/".len;
            const end = sum + std.Build.Cache.hex_digest_len;
            if (word.len <= end or word[end] != '/') continue;
            if (std.mem.indexOfNone(u8, word[sum..end], "0123456789abcdef") != null) continue;
            return .{ .module = word[0..path], .directory = word[path..end], .file = word[end..] };
        }
        return null;
    }
};

fn point(arena: Allocator, io: Io, link: Settled.Link) !void {
    const cwd = Io.Dir.cwd();
    var room: [Io.Dir.max_path_bytes]u8 = undefined;
    if (cwd.readLink(io, link.at, &room)) |len| {
        if (std.mem.eql(u8, room[0..len], link.to)) return;
    } else |err| if (err != error.FileNotFound) return err;
    // The compiler may look while it changes: it is there all the time.
    const beside = try std.mem.concat(arena, u8, &.{ link.at, ".new" });
    cwd.deleteFile(io, beside) catch |err| if (err != error.FileNotFound) return err;
    try cwd.symLink(io, link.to, beside, .{ .is_directory = true });
    try Io.Dir.rename(cwd, beside, cwd, link.at, io);
}

test "a module that the build makes has one place, whatever is in it" {
    const io = std.testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const zig = try std.process.executablePathAlloc(io, arena);
    const sums = [_][]const u8{ "0123456789abcdef0123456789abcdef", "fedcba9876543210fedcba9876543210" };
    var were: [2]Settled = undefined;
    for (sums, &were) |sum, *was| {
        const directory = try std.fmt.allocPrint(arena, "o/{s}/cache/o/{s}/made", .{ sums[0], sum });
        try tmp.dir.createDirPath(io, directory);
        try tmp.dir.writeFile(io, .{ .sub_path = try std.fs.path.join(arena, &.{ directory, "options.zig" }), .data = sum });
        const module = try std.fmt.allocPrint(arena, "-Moptions={s}/{s}/options.zig", .{ work, directory });
        was.* = try settle(arena, io, try std.fs.path.join(arena, &.{ work, "stay" }), &.{ zig, "test", "--dep", "options", "-Mroot=/x/o/main.zig", module, "--name", "one" });
        // What is there now.
        const path = was.given[5]["-Moptions=".len..];
        try std.testing.expectEqualStrings(sum, try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(100)));
        try std.testing.expectEqualStrings(module["-Moptions=".len..], try was.whereMade(arena, path));
    }
    for (were[0].given, were[1].given) |a, b| try std.testing.expectEqualStrings(a, b);
    // No other word is touched, nor a file that the compiler read elsewhere.
    try std.testing.expectEqualStrings("-Mroot=/x/o/main.zig", were[0].given[4]);
    try std.testing.expectEqualStrings("/x/o/main.zig", try were[0].whereMade(arena, "/x/o/main.zig"));
    // Another program has places of its own.
    const module = try std.fmt.allocPrint(arena, "-Moptions={s}/o/{s}/cache/o/{s}/made/options.zig", .{ work, sums[0], sums[0] });
    const other = try settle(arena, io, try std.fs.path.join(arena, &.{ work, "stay" }), &.{ zig, "test", "--dep", "options", "-Mroot=/x/o/main.zig", module, "--name", "two" });
    try std.testing.expect(!std.mem.eql(u8, other.given[5], were[0].given[5]));
    try std.testing.expectEqualStrings(sums[1], try Io.Dir.cwd().readFileAlloc(io, were[0].given[5]["-Moptions=".len..], arena, .limited(100)));
}

test "a program without such a module is asked for as it is" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const given: []const []const u8 = &.{ "zig", "test", "-Mroot=src/o/main.zig", "-Ma=/c/o/0123/options.zig", "-I", "/c/o/0123456789abcdef0123456789abcdef/include" };
    const same = try settle(arena_state.allocator(), std.testing.io, "nowhere", given);
    try std.testing.expect(same.given.ptr == given.ptr and same.links.len == 0);
}
