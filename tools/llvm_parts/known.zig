//! The parts that this program made the last time of what a compiler that stays gave it, by what they
//! say (sums.zig). A part that says the same is that part: it has a second name for the build, and is
//! neither made nor compared again.
//!
//! They lie beside the compiler's socket, each under its number and the sum of its bytes. The list of
//! them is written last, at one stroke: one that was not finished leaves the list of the time before,
//! and the parts that this one names.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Known = struct {
    arena: Allocator,
    /// Where they are, up to what each has for itself.
    base: []const u8,
    /// Which program made them: another one may write the same part otherwise.
    maker: [32]u8,
    parts: []Part,

    const Part = extern struct {
        /// What it says, 0 for none.
        says: u64 = 0,
        sum: [32]u8 = @splat('0'),
    };

    pub fn read(arena: Allocator, io: Io, base: []const u8, maker: [32]u8, parts: usize) !Known {
        const self: Known = .{ .arena = arena, .base = base, .maker = maker, .parts = try arena.alloc(Part, parts) };
        @memset(self.parts, .{});
        const text = Io.Dir.cwd().readFileAlloc(io, try self.list(), arena, .limited(1 << 20)) catch |err| return if (err == error.FileNotFound) self else err;
        const all = std.mem.sliceAsBytes(self.parts);
        if (text.len == maker.len + all.len and std.mem.eql(u8, text[0..maker.len], &maker)) @memcpy(all, text[maker.len..]);
        return self;
    }

    pub fn write(self: *const Known, io: Io) !void {
        const beside = try std.mem.concat(self.arena, u8, &.{ try self.list(), ".new" });
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = beside, .data = try std.mem.concat(self.arena, u8, &.{ &self.maker, std.mem.sliceAsBytes(self.parts) }) });
        try Io.Dir.rename(.cwd(), beside, .cwd(), try self.list(), io);
    }

    fn list(self: *const Known) ![]const u8 {
        return std.mem.concat(self.arena, u8, &.{ self.base, ".known" });
    }

    fn fileOf(self: *const Known, buffer: []u8, number: usize, sum: *const [32]u8) ![]const u8 {
        return std.fmt.bufPrint(buffer, "{s}-{d}-{s}.bc", .{ self.base, number, sum });
    }

    /// Gives part `number` the name `path` too, when it says `says`. Its sum; null when it has to be
    /// made.
    pub fn give(self: *const Known, io: Io, number: usize, says: u64, path: []const u8) !?*const [32]u8 {
        const part = &self.parts[number];
        if (part.says != says) return null;
        var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        // The build gives a step the same place for the same inputs.
        Io.Dir.cwd().deleteFile(io, path) catch |err| if (err != error.FileNotFound) return err;
        Io.Dir.cwd().hardLink(try self.fileOf(&buffer, number, &part.sum), .cwd(), path, io, .{}) catch |err| return if (err == error.FileNotFound) null else err;
        return &part.sum;
    }

    /// Notes part `number`, which was written at `path`. The one before it goes once the list is
    /// written (`forget`).
    pub fn take(self: *Known, io: Io, number: usize, says: u64, sum: [32]u8, path: []const u8) !void {
        self.parts[number] = .{ .says = says, .sum = sum };
        var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        Io.Dir.cwd().hardLink(path, .cwd(), try self.fileOf(&buffer, number, &sum), io, .{}) catch |err| if (err != error.PathAlreadyExists) return err;
    }

    /// Takes away what the list does not have; all of it with `everything`.
    pub fn forget(self: *const Known, io: Io, everything: bool) !void {
        const directory = std.fs.path.dirname(self.base) orelse ".";
        const name = std.fs.path.basename(self.base);
        var dir = try Io.Dir.cwd().openDir(io, directory, .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (!std.mem.startsWith(u8, entry.name, name) or !std.mem.endsWith(u8, entry.name, ".bc") or entry.name.len <= name.len or entry.name[name.len] != '-') continue;
            var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
            const kept = !everything and for (self.parts, 0..) |*part, number| {
                if (part.says != 0 and std.mem.eql(u8, std.fs.path.basename(try self.fileOf(&buffer, number, &part.sum)), entry.name)) break true;
            } else false;
            if (!kept) dir.deleteFile(io, entry.name) catch |err| if (err != error.FileNotFound) return err;
        }
        if (everything) Io.Dir.cwd().deleteFile(io, try self.list()) catch |err| if (err != error.FileNotFound) return err;
    }
};

const testing = std.testing;

test "a part is given while it says the same, and another one takes its place" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const here = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const base = try std.fs.path.join(arena, &.{ here, "abc" });
    const out = try std.fs.path.join(arena, &.{ here, "part0.bc" });
    const maker: [32]u8 = @splat('m');
    var first: Known = try .read(arena, io, base, maker, 2);
    try testing.expectEqual(null, try first.give(io, 0, 7, out));
    try tmp.dir.writeFile(io, .{ .sub_path = "part0.bc", .data = "one" });
    try first.take(io, 0, 7, @splat('1'), out);
    try first.write(io);
    try first.forget(io, false);

    var second: Known = try .read(arena, io, base, maker, 2);
    try tmp.dir.deleteFile(io, "part0.bc");
    try testing.expectEqualStrings(&@as([32]u8, @splat('1')), (try second.give(io, 0, 7, out)).?);
    try testing.expectEqualStrings("one", try tmp.dir.readFileAlloc(io, "part0.bc", arena, .limited(10)));
    // It says something else, so it is made, in a file of its own.
    try testing.expectEqual(null, try second.give(io, 0, 8, out));
    try tmp.dir.deleteFile(io, "part0.bc");
    try tmp.dir.writeFile(io, .{ .sub_path = "part0.bc", .data = "two" });
    try second.take(io, 0, 8, @splat('2'), out);
    // Whoever ends here leaves the list of the first and its part.
    const third: Known = try .read(arena, io, base, maker, 2);
    try testing.expect(try third.give(io, 0, 7, try std.fs.path.join(arena, &.{ here, "again.bc" })) != null);
    try testing.expectEqualStrings("one", try tmp.dir.readFileAlloc(io, "again.bc", arena, .limited(10)));
    try second.write(io);
    try second.forget(io, false);
    const fourth: Known = try .read(arena, io, base, maker, 2);
    try testing.expectEqual(null, try fourth.give(io, 0, 7, out));
    try testing.expect(try fourth.give(io, 0, 8, out) != null);

    // Another program's parts are none of this one's, and nor are those of a list for another number.
    try testing.expectEqual(@as(u64, 0), (try Known.read(arena, io, base, @splat('n'), 2)).parts[0].says);
    try testing.expectEqual(@as(u64, 0), (try Known.read(arena, io, base, maker, 3)).parts[0].says);
    try fourth.forget(io, true);
    var it = tmp.dir.iterate();
    while (try it.next(io)) |entry| try testing.expect(!std.mem.startsWith(u8, entry.name, "abc"));
}
