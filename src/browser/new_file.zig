//! A file that is written as it is made, and is there under its name when all of it is (GitHub #2487): a PDF of `crane --print-to-pdf`.

const std = @import("std");
const platform = @import("platform");
const sorting = @import("sorting");

const Allocator = std.mem.Allocator;

/// Writes at the end of a file.
pub const Into = struct {
    file: platform.OpenFile,
    len: u64 = 0,
    buffer: [64 * 1024]u8 = undefined,
    writer: std.Io.Writer,

    /// (It stays where it is from now on.)
    pub fn begin(self: *Into, file: platform.OpenFile) void {
        self.* = .{ .file = file, .writer = .{ .vtable = &.{ .drain = drain }, .buffer = undefined } };
        self.writer.buffer = &self.buffer;
    }

    fn drain(writer: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const self: *Into = @alignCast(@fieldParentPtr("writer", writer));
        try self.add(writer.buffered());
        writer.end = 0;
        var count: usize = 0;
        for (data, 0..) |bytes, i| for (0..if (i + 1 == data.len) splat else 1) |_| {
            try self.add(bytes);
            count += bytes.len;
        };
        return count;
    }

    fn add(self: *Into, bytes: []const u8) std.Io.Writer.Error!void {
        platform.appendToFile(self.file, .from(bytes)) catch return error.WriteFailed;
        self.len += bytes.len;
    }
};

/// A new file beside the one that it is to become: nobody has made it before, not as a link to another one either, and it is gone if it is not kept.
pub const NewFile = struct {
    allocator: Allocator,
    name: []const u8,
    into: Into,
    is_open: bool = true,
    is_kept: bool = false,

    pub fn beside(allocator: Allocator, path: []const u8) !*NewFile {
        const self = try allocator.create(NewFile);
        errdefer allocator.destroy(self);
        var nonce: [8]u8 = undefined;
        platform.fillRandom(&nonce);
        const name = try std.fmt.allocPrint(allocator, "{s}.{x}.tmp", .{ path, std.mem.readInt(u64, &nonce, .little) });
        errdefer allocator.free(name);
        self.* = .{ .allocator = allocator, .name = name, .into = undefined };
        self.into.begin(try platform.createFile(.from(name), .others));
        return self;
    }

    /// All is written: it has the name `path` from now on, in the place of what had that.
    pub fn keep(self: *NewFile, path: []const u8) !void {
        try self.into.writer.flush();
        self.is_open = false;
        try platform.closeFile(self.into.file);
        try platform.renameFile(.from(self.name), .from(path), .replace);
        self.is_kept = true;
    }

    /// The process ends now, whatever is being written. Any thread. (A file that has its name by now is whole, and stays.)
    pub fn abandon(self: *const NewFile) void {
        platform.deleteFile(.from(self.name)) catch {};
    }

    pub fn end(self: *NewFile) void {
        if (self.is_open) platform.closeFile(self.into.file) catch {};
        if (!self.is_kept) platform.deleteFile(.from(self.name)) catch {};
        const allocator = self.allocator;
        allocator.free(self.name);
        allocator.destroy(self);
    }
};

const testing = std.testing;

/// The names in `directory`, sorted, with a space between them.
fn namesIn(allocator: Allocator, directory: []const u8) ![]const u8 {
    const entries = try platform.listDirectory(allocator, .from(directory));
    var names: std.ArrayList([]const u8) = .empty;
    for (entries) |*entry| try names.append(allocator, entry.name.slice());
    sorting.unstable([]const u8, names.items, {}, struct {
        fn isBefore(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.isBefore);
    return std.mem.join(allocator, " ", names.items);
}

test "a file that is written piece by piece has its name when it is whole, in the place of a link that stood there and not behind it, and nothing is left of one that is not kept" {
    const line = "a hundred bytes or nearly so, of which there are many more than the room of the writer has for them.\n";
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var nonce: [8]u8 = undefined;
    platform.fillRandom(&nonce);
    const directory = try std.fmt.allocPrint(arena, "{s}/crane-new-file-{x}", .{ try platform.tempDirectory(arena), &nonce });
    try platform.makePrivateDirectory(.from(directory));
    defer platform.deleteTree(.from(directory)) catch {};
    const path = try std.fmt.allocPrint(arena, "{s}/page.pdf", .{directory});
    const other = try std.fmt.allocPrint(arena, "{s}/other", .{directory});
    try platform.writeFileAtomic(.from(other), .from("another's"));
    try std.Io.Dir.cwd().symLink(testing.io, other, path, .{});
    {
        const file: *NewFile = try .beside(testing.allocator, path);
        defer file.end();
        // (More than is written at once.)
        for (0..3000) |_| try file.into.writer.writeAll(line);
        try testing.expectEqualStrings("another's", try platform.readFile(arena, .from(path), 1 << 20));
        try file.keep(path);
    }
    try testing.expectEqual(3000 * line.len, (try platform.readFile(arena, .from(path), 1 << 20)).len);
    try testing.expectEqualStrings("another's", try platform.readFile(arena, .from(other), 1 << 20));
    try testing.expectEqualStrings("other page.pdf", try namesIn(arena, directory));
    // One that nobody keeps, and one whose program ends.
    for ([_]bool{ false, true }) |ends| {
        const file: *NewFile = try .beside(testing.allocator, path);
        defer file.end();
        try file.into.writer.writeAll("half of it");
        try file.into.writer.flush();
        if (!ends) continue;
        file.abandon();
        try testing.expectEqualStrings("other page.pdf", try namesIn(arena, directory));
    }
    try testing.expectEqualStrings("other page.pdf", try namesIn(arena, directory));
}
