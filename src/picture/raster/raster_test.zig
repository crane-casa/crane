//! The raster held to the plain drawer: the ten lists made by hand, and random ones.

const std = @import("std");
const dl = @import("display_list");
const plain = @import("plain");
const raster = @import("root.zig");
const random_lists = @import("random_lists.zig");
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

/// The picture of `list` made `rows` at a time is that made at once: each byte, multiplied with its alpha, within so many of 255.
fn expectSameInBands(list: *const dl.List, area: raster.Area, rows: u32, within: u8) !void {
    const whole = try raster.draw(testing.allocator, list, area);
    defer testing.allocator.free(whole);
    var bands: raster.Bands = try .init(testing.allocator, list, area, rows);
    defer bands.deinit();
    const stride = area.width * 4;
    var y: usize = 0;
    while (true) {
        const some = try bands.next();
        if (some.len == 0) break;
        const its = whole[y * stride ..][0..some.len];
        if (within != 0) {
            multiply(its);
            multiply(some);
        }
        for (its, some, 0..) |w, g, at| {
            if (@max(w, g) - @min(w, g) <= within) continue;
            std.debug.print("rows {d} at scale {d}: at {d}, {d} (row {d} of its band) {any}, not {any}\n", .{ rows, area.scale, at % stride / 4, y + at / stride, at / stride, some[at / 4 * 4 ..][0..4], its[at / 4 * 4 ..][0..4] });
            return error.AnotherPicture;
        }
        y += some.len / stride;
    }
    try testing.expectEqual(area.height, y);
}

test "a picture made in bands is the picture made at once" {
    for (dl.samples.all) |sample| {
        errdefer std.debug.print("{s}\n", .{sample.name});
        var owned = try sample.make(testing.allocator);
        defer owned.deinit();
        for ([_]f64{ 1, 2, 1.5, 0.7 }) |scale| {
            const area: raster.Area = .{ .x = 3.3, .y = -7.8, .width = @intFromFloat(sample.size.x * scale), .height = @intFromFloat(sample.size.y * scale), .scale = scale };
            for ([_]u32{ 1, 13, 64 }) |rows| try expectSameInBands(&owned.list, area, rows, 0);
        }
    }
    // A shadow's bell ends at three standard deviations, so what is right outside of a band's reach gives nothing: 4 of 255 at most in 3,000 lists.
    for (0..400) |seed| {
        errdefer std.debug.print("seed {d}\n", .{seed});
        var owned = try random_lists.make(testing.allocator, seed);
        defer owned.deinit();
        try expectSameInBands(&owned.list, .{ .width = random_lists.size, .height = random_lists.size, .background = null }, @intCast(3 + seed % 40), 8);
    }
}

/// How far the raster's picture of a list may be from the plain one's.
const Allowed = struct {
    /// Where the plain one's pixel is as those around it are, and where not.
    level: u8 = 2,
    edge: u8 = 20,
};

/// Where the two pictures of a list are too far from one another.
const Fault = struct { x: usize, y: usize, mine: [4]u8, theirs: [4]u8, around: [4][4]u8, off: u32 };

/// Draws `list` both ways. The plain one is drawn with so much `around` it that what lies outside throws its blur in.
fn faultOf(list: *const dl.List, width: u32, height: u32, comptime around: u32, allowed: Allowed) !?Fault {
    const allocator = testing.allocator;
    const mine = try raster.draw(allocator, list, .{ .width = width, .height = height });
    defer allocator.free(mine);
    // Held to one another multiplied with alpha: what colour a pixel has that is hardly there nobody sees.
    multiply(mine);
    const wide = width + 2 * around;
    const all = try plain.draw(allocator, list, wide, height + 2 * around, .{ .x = -@as(f64, around), .y = -@as(f64, around) });
    defer allocator.free(all);
    multiply(all);
    var worst: ?Fault = null;
    for (0..height) |y| for (0..width) |x| {
        const own = mine[(y * width + x) * 4 ..][0..4].*;
        const i = ((y + around) * wide + x + around) * 4;
        const theirs = all[i..][0..4].*;
        var spread: u32 = 0;
        const row = wide * 4;
        for ([_]usize{ i - 4, i + 4, i - row, i + row, i - row - 4, i - row + 4, i + row - 4, i + row + 4 }) |j| {
            for (theirs, all[j..][0..4]) |a, b| spread = @max(spread, @max(a, b) - @min(a, b));
        }
        // (And less than one of the plain one's forty lines of a pixel that a shape has only here.)
        var own_spread: u32 = 0;
        for ([_][2]usize{ .{ x -| 1, y }, .{ @min(x + 1, width - 1), y }, .{ x, y -| 1 }, .{ x, @min(y + 1, height - 1) } }) |beside| {
            for (own, mine[(beside[1] * width + beside[0]) * 4 ..][0..4]) |a, b| own_spread = @max(own_spread, @max(a, b) - @min(a, b));
        }
        const sliver: u32 = if (own_spread > allowed.level) 255 / 40 else 0;
        // (What was an edge before it was blurred is one still, a softer one.)
        const may = if (spread > allowed.level) allowed.edge else if (spread != 0 and list.tables.filters.len != 0) @max(sliver, 2 * allowed.level) else @max(sliver, allowed.level);
        for (own, theirs) |a, b| {
            const off: u32 = @max(a, b) - @min(a, b);
            if (off <= may or (worst != null and off <= worst.?.off)) continue;
            worst = .{ .x = x, .y = y, .mine = own, .theirs = theirs, .off = off, .around = .{ all[i - 4 ..][0..4].*, all[i + 4 ..][0..4].*, all[i - row ..][0..4].*, all[i + row ..][0..4].* } };
        }
    };
    return worst;
}

fn multiply(picture: []u8) void {
    var i: usize = 0;
    while (i < picture.len) : (i += 4) {
        const alpha: u32 = picture[i + 3];
        for (picture[i..][0..3]) |*part| part.* = @intCast((part.* * alpha + 127) / 255);
    }
}

fn say(name: []const u8, fault: *const Fault) void {
    std.debug.print("{s} at {d}, {d}: {any}, and the plain one {any}; around it {any}\n", .{ name, fault.x, fault.y, fault.mine, fault.theirs, fault.around });
}

test "the lists made by hand, pixel by pixel" {
    var wrong: usize = 0;
    for (dl.samples.all) |sample| {
        var owned = try sample.make(testing.allocator);
        defer owned.deinit();
        const fault = try faultOf(&owned.list, @intFromFloat(sample.size.x), @intFromFloat(sample.size.y), 40, .{}) orelse continue;
        say(sample.name, &fault);
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

// `CRANE_LISTS=<count>` draws so many, and `CRANE_LIST=<seed>` that one alone.
test "random lists" {
    const environ = testing.environ;
    const one: ?u64 = if (environ.getPosix("CRANE_LIST")) |text| try std.fmt.parseInt(u64, text, 10) else null;
    const count: u64 = if (one != null) 1 else if (environ.getPosix("CRANE_LISTS")) |text| try std.fmt.parseInt(u64, text, 10) else 60;
    var seeds: std.Random.DefaultPrng = .init(testing.random_seed);
    var wrong: usize = 0;
    for (0..count) |_| {
        const seed = one orelse seeds.random().int(u32);
        if (environ.getPosix("CRANE_SAY") != null) std.debug.print("{d}\n", .{seed});
        var owned = try random_lists.make(testing.allocator, seed);
        defer owned.deinit();
        var fault = try faultOf(&owned.list, random_lists.size, random_lists.size, 16, .{}) orelse continue;
        wrong += 1;
        if (wrong > 12) continue;
        // What is not needed for it goes, one command after the other.
        const commands = try testing.allocator.dupe(dl.Command, owned.list.tables.commands);
        defer testing.allocator.free(commands);
        var list = owned.list;
        list.tables.commands = commands;
        var i: usize = list.main.start;
        while (i < list.main.start + list.main.len) {
            if (commands[i].op == .pop) {
                i += 1;
                continue;
            }
            const before = list;
            const kept = try testing.allocator.dupe(dl.Command, commands);
            defer testing.allocator.free(kept);
            without(&list, commands, i);
            if (try faultOf(&list, random_lists.size, random_lists.size, 16, .{})) |still| {
                fault = still;
                continue;
            }
            list = before;
            @memcpy(commands, kept);
            i += 1;
        }
        var text: std.Io.Writer.Allocating = .init(testing.allocator);
        defer text.deinit();
        try dl.write(&list, &text.writer);
        var name: [32]u8 = undefined;
        say(try std.fmt.bufPrint(&name, "list {d}", .{seed}), &fault);
        std.debug.print("{s}\n", .{text.written()});
    }
    if (wrong != 0) std.debug.print("{d} of {d} lists\n", .{ wrong, count });
    try testing.expectEqual(@as(usize, 0), wrong);
}

/// Takes the command at `i` out of the picture's, and the `pop` that goes with it.
fn without(list: *dl.List, commands: []dl.Command, i: usize) void {
    var end = list.main.start + list.main.len;
    if (commands[i].op.holds()) {
        var depth: usize = 0;
        for (commands[i..end], i..) |command, j| {
            if (command.op.holds()) depth += 1;
            if (command.op == .pop) depth -= 1;
            if (depth != 0) continue;
            std.mem.copyForwards(dl.Command, commands[j .. end - 1], commands[j + 1 .. end]);
            end -= 1;
            break;
        }
    }
    std.mem.copyForwards(dl.Command, commands[i .. end - 1], commands[i + 1 .. end]);
    list.main.len = @intCast(end - 1 - list.main.start);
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
