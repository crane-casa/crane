//! The raster held to the plain drawer: the ten lists made by hand, and random ones.

const std = @import("std");
const dl = @import("display_list");
const plain = @import("plain");
const raster = @import("root.zig");
const testing = std.testing;

test "the lists made by hand have the pixels that they are said to have" {
    var wrong: usize = 0;
    for (dl.samples.all) |sample| {
        var owned = try sample.make(testing.allocator);
        defer owned.deinit();
        const width: u32 = @intFromFloat(sample.size.x);
        const picture = try raster.draw(testing.allocator, &owned.list, .{ .width = width, .height = @intFromFloat(sample.size.y) });
        defer testing.allocator.free(picture);
        for (sample.pixels) |pixel| {
            const got = picture[(pixel.y * width + pixel.x) * 4 ..][0..4];
            const want = [3]u8{ @intCast(pixel.rgb >> 16), @intCast(pixel.rgb >> 8 & 0xFF), @intCast(pixel.rgb & 0xFF) };
            for (want, got[0..3]) |w, g| if (@max(w, g) - @min(w, g) > pixel.within) {
                std.debug.print("{s} at {d}, {d}: {x:0>2}{x:0>2}{x:0>2}, not {x:0>6}\n", .{ sample.name, pixel.x, pixel.y, got[0], got[1], got[2], pixel.rgb });
                wrong += 1;
                break;
            };
            try testing.expectEqual(@as(u8, 255), got[3]);
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

/// How far the raster's picture of a list may be from the plain one's.
const Allowed = struct {
    /// Where the plain one's pixel is as those around it are, and where not.
    level: u8 = 2,
    edge: u8 = 20,
};

/// Draws `list` both ways, and says where they are too far from one another. The plain one is drawn with so much around it that what lies outside throws its blur in.
fn compare(name: []const u8, list: *const dl.List, width: u32, height: u32, scale: f64, allowed: Allowed) !void {
    const allocator = testing.allocator;
    const around = 40;
    const mine = try raster.draw(allocator, list, .{ .width = width, .height = height, .scale = scale });
    defer allocator.free(mine);
    const wide = width + 2 * around;
    const all = try plain.draw(allocator, list, wide, height + 2 * around, .{ .scale = scale, .x = -around / scale, .y = -around / scale });
    defer allocator.free(all);
    var worst: u32 = 0;
    var at: [2]usize = undefined;
    for (0..height) |y| for (0..width) |x| {
        const own = mine[(y * width + x) * 4 ..][0..4];
        const i = ((y + around) * wide + x + around) * 4;
        const theirs = all[i..][0..4];
        var spread: u32 = 0;
        for ([_]usize{ i - 4, i + 4, i - wide * 4, i + wide * 4, i - wide * 4 - 4, i - wide * 4 + 4, i + wide * 4 - 4, i + wide * 4 + 4 }) |j| {
            for (theirs, all[j..][0..4]) |a, b| spread = @max(spread, @max(a, b) - @min(a, b));
        }
        const may = if (spread > allowed.level) allowed.edge else allowed.level;
        for (own, theirs) |a, b| {
            const off: u32 = @max(a, b) - @min(a, b);
            if (off > may and off > worst) {
                worst = off;
                at = .{ x, y };
            }
        }
    };
    if (worst == 0) return;
    const i = (at[1] * width + at[0]) * 4;
    const j = ((at[1] + around) * wide + at[0] + around) * 4;
    std.debug.print("{s} at {d}, {d}: {any}, and the plain one {any}; around it", .{ name, at[0], at[1], mine[i..][0..4], all[j..][0..4] });
    for ([_]usize{ j - 4, j + 4, j - wide * 4, j + wide * 4 }) |k| std.debug.print(" {any}", .{all[k..][0..4]});
    std.debug.print("\n", .{});
    return error.TestUnexpectedResult;
}

test "the lists made by hand, pixel by pixel" {
    var wrong: usize = 0;
    for (dl.samples.all) |sample| {
        var owned = try sample.make(testing.allocator);
        defer owned.deinit();
        compare(sample.name, &owned.list, @intFromFloat(sample.size.x), @intFromFloat(sample.size.y), 1, .{}) catch |err| switch (err) {
            error.TestUnexpectedResult => wrong += 1,
            else => return err,
        };
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "no memory at any moment: nothing is left of what was drawn" {
    for (dl.samples.all) |sample| {
        var owned = try sample.make(testing.allocator);
        defer owned.deinit();
        // (What an arena asks for to be quicker may be refused and nobody hears of it: a picture is then as good.)
        var i: usize = 0;
        while (true) : (i += 1) {
            var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = i });
            const picture = raster.draw(failing.allocator(), &owned.list, .{ .width = 40, .height = 20, .scale = 0.2 }) catch |err| {
                try testing.expectEqual(error.OutOfMemory, err);
                try testing.expect(failing.has_induced_failure);
                try testing.expectEqual(failing.allocated_bytes, failing.freed_bytes);
                continue;
            };
            failing.allocator().free(picture);
            if (!failing.has_induced_failure) break;
        }
        try testing.expect(i > 1);
    }
}
