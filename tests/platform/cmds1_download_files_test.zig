//! The platform's operations on a file that is written a piece at a time, which downloads
//! are (6.5: createFile, appendToFile, closeFile, renameFile, makePrivateDirectory; GitHub
//! #707). The names come from a page, and the folder may be one that others write in: a
//! new file is new, and no link that somebody put there leads anywhere.

const std = @import("std");
const platform = @import("platform");
const testing = std.testing;
const Str = platform.Str;
const Bytes = platform.Bytes;

/// A folder of a test's own, and paths in it.
const Folder = struct {
    arena: std.heap.ArenaAllocator = .init(testing.allocator),
    root: []const u8 = "",

    fn make(self: *Folder) !void {
        var nonce: [8]u8 = undefined;
        platform.fillRandom(&nonce);
        self.root = try std.fmt.allocPrint(self.arena.allocator(), "tmp/cmds1-files-{x}", .{std.mem.readInt(u64, &nonce, .little)});
        try platform.makeDirectoryPath(Str.from(self.root));
    }

    fn remove(self: *Folder) void {
        platform.deleteTree(Str.from(self.root)) catch {};
        self.arena.deinit();
    }

    fn path(self: *Folder, name: []const u8) !Str {
        return Str.from(try std.fmt.allocPrint(self.arena.allocator(), "{s}/{s}", .{ self.root, name }));
    }

    fn write(self: *Folder, name: []const u8, bytes: []const u8) !void {
        const file = try platform.createFile(try self.path(name), .owner);
        try platform.appendToFile(file, Bytes.from(bytes));
        try platform.closeFile(file);
    }

    fn expect(self: *Folder, bytes: []const u8, name: []const u8) !void {
        try testing.expectEqualStrings(bytes, try platform.readFile(self.arena.allocator(), try self.path(name), 1 << 20));
    }

    /// A symbolic link `name`, to `target` in the folder.
    fn link(self: *Folder, name: []const u8, target: []const u8) !void {
        const allocator = self.arena.allocator();
        const from = try allocator.dupeSentinel(u8, target, 0);
        const at = try allocator.dupeSentinel(u8, (try self.path(name)).slice(), 0);
        if (std.c.symlink(from, at) != 0) return error.SymlinkFailed;
    }

    fn mode(self: *Folder, name: []const u8) !u32 {
        const stat = try std.Io.Dir.cwd().statFile(testing.io, (try self.path(name)).slice(), .{});
        return @intCast(stat.permissions.toMode() & 0o777);
    }
};

test "a file is written a piece at a time, and is its owner's or everybody's to read" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    const file = try platform.createFile(try folder.path("a"), .owner);
    try platform.appendToFile(file, Bytes.from("one "));
    try platform.appendToFile(file, Bytes.from(""));
    try platform.appendToFile(file, Bytes.from("two"));
    try folder.expect("one two", "a");
    try platform.closeFile(file);
    try folder.expect("one two", "a");
    try testing.expectEqual(0o600, try folder.mode("a"));
    const shared = try platform.createFile(try folder.path("b"), .others);
    try platform.closeFile(shared);
    // What the process's umask leaves of it.
    try testing.expectEqual(0o600, try folder.mode("b") & 0o600);
    try testing.expectEqual(0, try folder.mode("b") & 0o111);
    try testing.expectError(error.NotFound, platform.createFile(try folder.path("none/c"), .owner));
}

test "a new file is new: not over one that is there, and not where a link leads" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    try folder.write("there", "mine");
    try testing.expectError(error.AlreadyExists, platform.createFile(try folder.path("there"), .owner));
    try folder.expect("mine", "there");
    try folder.link("link", "there");
    try testing.expectError(error.AlreadyExists, platform.createFile(try folder.path("link"), .owner));
    try folder.expect("mine", "there");
    // Nor one that leads nowhere yet.
    try folder.link("dangling", "planted");
    try testing.expectError(error.AlreadyExists, platform.createFile(try folder.path("dangling"), .owner));
    try testing.expectError(error.NotFound, platform.fileInfo(try folder.path("planted")));
}

test "a file takes the name of another, or leaves it alone, and never what a link leads to" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    try folder.write("partial", "new");
    try folder.write("target", "old");
    try testing.expectError(error.AlreadyExists, platform.renameFile(try folder.path("partial"), try folder.path("target"), .keep));
    try folder.expect("old", "target");
    try folder.expect("new", "partial");
    try platform.renameFile(try folder.path("partial"), try folder.path("target"), .replace);
    try folder.expect("new", "target");
    try testing.expectError(error.NotFound, platform.fileInfo(try folder.path("partial")));
    try platform.renameFile(try folder.path("target"), try folder.path("free"), .keep);
    try folder.expect("new", "free");
    // The link is replaced, and what it named is as it was.
    try folder.write("elsewhere", "not mine");
    try folder.link("name", "elsewhere");
    try testing.expectError(error.AlreadyExists, platform.renameFile(try folder.path("free"), try folder.path("name"), .keep));
    try platform.renameFile(try folder.path("free"), try folder.path("name"), .replace);
    try folder.expect("new", "name");
    try folder.expect("not mine", "elsewhere");
    try testing.expectError(error.NotFound, platform.renameFile(try folder.path("nothing"), try folder.path("free"), .keep));
    try testing.expectError(error.NotFound, platform.fileInfo(try folder.path("free")));
}

test "a private directory is new and its owner's alone" {
    var folder: Folder = .{};
    try folder.make();
    defer folder.remove();
    try platform.makePrivateDirectory(try folder.path("own"));
    try testing.expectEqual(0o700, try folder.mode("own"));
    try testing.expectError(error.AlreadyExists, platform.makePrivateDirectory(try folder.path("own")));
    try folder.link("link", "elsewhere");
    try testing.expectError(error.AlreadyExists, platform.makePrivateDirectory(try folder.path("link")));
    try testing.expectError(error.NotFound, platform.fileInfo(try folder.path("elsewhere")));
}
