//! The platform's operations on a file that is read and written at any place (6.5: openFile, readFileAt, writeFileAt, resizeFile, syncFile;
//! GitHub #273). A site's own files are kept in such ones, and two sites may come to have the same place on the disk: what a file never had
//! written into it reads as zeros.

const std = @import("std");
const platform = @import("platform");
const testing = std.testing;
const Str = platform.Str;
const Bytes = platform.Bytes;

const Folder = struct {
    arena: std.heap.ArenaAllocator = .init(testing.allocator),
    root: []const u8 = "",

    fn make(self: *Folder) !void {
        var nonce: [8]u8 = undefined;
        platform.fillRandom(&nonce);
        self.root = try std.fmt.allocPrint(self.arena.allocator(), "tmp/rows1-files-{x}", .{std.mem.readInt(u64, &nonce, .little)});
        try platform.makeDirectoryPath(Str.from(self.root));
    }

    fn remove(self: *Folder) void {
        platform.deleteTree(Str.from(self.root)) catch {};
        self.arena.deinit();
    }

    fn path(self: *Folder, name: []const u8) !Str {
        return Str.from(try std.fmt.allocPrint(self.arena.allocator(), "{s}/{s}", .{ self.root, name }));
    }
};

fn expectAt(file: platform.OpenFile, offset: u64, expected: []const u8) !void {
    var buffer: [64]u8 = @splat('?');
    const got = try platform.readFileAt(file, offset, &buffer);
    try testing.expectEqualStrings(expected, buffer[0..got]);
}

test "a file is read and written at any place, and what was never written reads as zeros" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const at = try folder.path("a");
    const file = try platform.openFile(at, .new);
    try platform.writeFileAt(file, 0, Bytes.from("one two"));
    try platform.writeFileAt(file, 4, Bytes.from("TWO!"));
    try expectAt(file, 0, "one TWO!");
    try expectAt(file, 6, "O!");
    // At the end and behind it there is nothing, which is no error.
    try expectAt(file, 8, "");
    try expectAt(file, 1 << 40, "");
    // A gap.
    try platform.writeFileAt(file, 10, Bytes.from("x"));
    try expectAt(file, 0, "one TWO!\x00\x00x");
    try platform.writeFileAt(file, 3, Bytes.from(""));
    try platform.syncFile(file);
    try platform.closeFile(file);
    try testing.expectEqual(@as(u64, 11), (try platform.fileInfo(at)).size);

    const again = try platform.openFile(at, .existing);
    try expectAt(again, 8, "\x00\x00x");
    try platform.closeFile(again);
}

test "a file that was made smaller and grows again has zeros where its old end was" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const at = try folder.path("a");
    const file = try platform.openFile(at, .new);
    try platform.writeFileAt(file, 0, Bytes.from("secret text"));
    try platform.resizeFile(file, 3);
    try expectAt(file, 0, "sec");
    try platform.resizeFile(file, 11);
    try expectAt(file, 0, "sec\x00\x00\x00\x00\x00\x00\x00\x00");
    try platform.resizeFile(file, 2);
    try platform.writeFileAt(file, 6, Bytes.from("!"));
    try expectAt(file, 0, "se\x00\x00\x00\x00!");
    try platform.closeFile(file);
}

test "a file that is made has a name that nothing had, one that is opened is there, and neither is a link that somebody put there" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    try testing.expectError(error.NotFound, platform.openFile(try folder.path("a"), .existing));
    try platform.closeFile(try platform.openFile(try folder.path("a"), .new));
    try testing.expectError(error.AlreadyExists, platform.openFile(try folder.path("a"), .new));
    try testing.expectError(error.NotFound, platform.openFile(try folder.path("none/b"), .new));
    const from = try folder.arena.allocator().dupeSentinel(u8, "a", 0);
    const link = try folder.arena.allocator().dupeSentinel(u8, (try folder.path("link")).slice(), 0);
    if (std.c.symlink(from, link) != 0) return error.SymlinkFailed;
    try testing.expectError(error.AccessDenied, platform.openFile(try folder.path("link"), .existing));
    try testing.expectError(error.AlreadyExists, platform.openFile(try folder.path("link"), .new));
    const stat = try std.Io.Dir.cwd().statFile(testing.io, (try folder.path("a")).slice(), .{});
    try testing.expectEqual(0o600, stat.permissions.toMode() & 0o777);
}

test "a size or a place that no file has is an error, and the file stays as it was" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const file = try platform.openFile(try folder.path("a"), .new);
    try platform.writeFileAt(file, 0, Bytes.from("one"));
    try testing.expectError(error.NoSpace, platform.resizeFile(file, std.math.maxInt(u64)));
    try testing.expectError(error.NoSpace, platform.writeFileAt(file, std.math.maxInt(u64) - 1, Bytes.from("x")));
    try expectAt(file, std.math.maxInt(u64), "");
    try expectAt(file, 0, "one");
    try platform.closeFile(file);
}
