//! Ranges of a media timeline, in seconds (HTML 4.8.11.14): what a TimeRanges object says, and what was played of a resource.

const std = @import("std");

const Allocator = std.mem.Allocator;

pub const Range = struct { start: f64, end: f64 };

/// "The ranges in such an object are ordered, don't overlap, and don't touch (adjacent ranges are folded into one bigger range)": a
/// "normalized TimeRanges object".
pub const Ranges = struct {
    list: std.ArrayList(Range) = .empty,

    pub fn deinit(self: *Ranges, allocator: Allocator) void {
        self.list.deinit(allocator);
        self.* = .{};
    }

    /// Puts `range` among them, as one with those that it touches.
    pub fn add(self: *Ranges, allocator: Allocator, range: Range) Allocator.Error!void {
        const items = self.list.items;
        var first: usize = 0;
        while (first < items.len and items[first].end < range.start) first += 1;
        var whole = range;
        var past = first;
        while (past < items.len and items[past].start <= range.end) : (past += 1) {
            whole = .{ .start = @min(whole.start, items[past].start), .end = @max(whole.end, items[past].end) };
        }
        try self.list.replaceRange(allocator, first, past - first, &.{whole});
    }
};
