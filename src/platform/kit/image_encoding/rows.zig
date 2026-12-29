//! Where an encoder has its rows from: a bitmap that is there whole, or one that is made as it goes (platform.RowSource).

const std = @import("std");

pub const Error = error{ OutOfMemory, TooLarge, UnsupportedFormat };

pub const Rows = struct {
    whole: []const u8 = "",
    made: ?Made = null,

    /// platform.RowSource, which png.zig does without: the judge of the pictures (tools/picture_judge) writes its files with that alone.
    pub const Made = struct {
        context: *const anyopaque,
        from: *const fn (context: *const anyopaque, y: u32) []const u8,
        is_opaque: bool,
    };

    /// `whole` has as many bytes as the picture, or rows are made.
    pub fn check(self: *const Rows, width: u32, height: u32) Error!void {
        const len = std.math.mul(usize, std.math.mul(usize, width, 4) catch return error.TooLarge, height) catch return error.TooLarge;
        if (self.made == null and self.whole.len != len) return error.UnsupportedFormat;
    }

    /// The rows from `y` on that there are for now, one at least, `stride` bytes each.
    pub fn from(self: *const Rows, y: u32, height: u32, stride: usize) Error![]const u8 {
        const made = self.made orelse return self.whole[y * stride ..];
        const some = made.from(made.context, y);
        if (some.len == 0) return error.OutOfMemory;
        if (some.len % stride != 0 or some.len / stride > height - y) return error.UnsupportedFormat;
        return some;
    }

    /// All of them, for an encoder that needs them so. `width` and `height` are such as the format has.
    pub fn all(self: *const Rows, allocator: std.mem.Allocator, width: u32, height: u32) Error!Whole {
        try self.check(width, height);
        if (self.made == null) return .{ .bytes = self.whole };
        const stride = @as(usize, width) * 4;
        const bytes = try allocator.alloc(u8, stride * height);
        errdefer allocator.free(bytes);
        var y: u32 = 0;
        while (y < height) {
            const some = try self.from(y, height, stride);
            @memcpy(bytes[y * stride ..][0..some.len], some);
            y += @intCast(some.len / stride);
        }
        return .{ .bytes = bytes, .owned = bytes };
    }

    pub const Whole = struct {
        bytes: []const u8,
        owned: ?[]u8 = null,

        pub fn deinit(self: *const Whole, allocator: std.mem.Allocator) void {
            if (self.owned) |bytes| allocator.free(bytes);
        }
    };
};
