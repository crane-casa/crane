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

/// `list` is drawn the same where it is a part of another one, behind `others`, of which nothing is seen (`Builder.insert`).
fn expectSameInAnother(list: *const dl.List, others: []const dl.Owned) !void {
    var to: dl.Builder = .init(testing.allocator);
    defer to.deinit();
    for (others) |*other| {
        try to.add(.clip_rect, .{ .shape = .{ .rect = .of(-10, -10, 0, 0) } });
        try to.insert(&other.list, &.{});
        try to.pop();
    }
    try to.insert(list, &.{});
    var made = try to.finish(list.size);
    defer made.deinit();
    const area: raster.Area = .{ .width = @intFromFloat(list.size.x), .height = @intFromFloat(list.size.y) };
    const wanted = try raster.draw(testing.allocator, list, area);
    defer testing.allocator.free(wanted);
    const got = try raster.draw(testing.allocator, &made.list, area);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, wanted, got);
}

test "a list that is put into another one is drawn as it is by itself" {
    var others: [dl.samples.all.len]dl.Owned = undefined;
    for (&others, dl.samples.all) |*other, sample| other.* = sample.make(testing.allocator) catch unreachable;
    defer for (&others) |*other| other.deinit();
    for (&others) |*own| try expectSameInAnother(&own.list, &others);
    var seeds: std.Random.DefaultPrng = .init(testing.random_seed);
    for (0..60) |_| {
        const seed = seeds.random().int(u32);
        errdefer std.debug.print("list {d}\n", .{seed});
        var own = try random_lists.make(testing.allocator, seed);
        defer own.deinit();
        try expectSameInAnother(&own.list, &others);
    }
    // Another picture in the place of one, and none.
    var b: dl.Builder = .init(testing.allocator);
    defer b.deinit();
    const red: [4]u8 = .{ 255, 0, 0, 255 };
    const green: [4]u8 = .{ 0, 128, 0, 255 };
    for (0..2) |i| try b.add(.image, .{ .image = try b.picture(.{ .width = 1, .height = 1, .pixels = &red, .is_opaque = true }), .source = .of(0, 0, 1, 1), .target = .of(@floatFromInt(4 * i), 0, 4, 4) });
    var of_two = try b.finish(.{ .x = 8, .y = 4 });
    defer of_two.deinit();
    var to: dl.Builder = .init(testing.allocator);
    defer to.deinit();
    const other = try to.picture(.{ .width = 1, .height = 1, .pixels = &green, .is_opaque = true });
    try to.insert(&of_two.list, &.{ .{ .image = 0, .by = other }, .{ .image = 1, .by = null } });
    var made = try to.finish(.{ .x = 8, .y = 4 });
    defer made.deinit();
    const picture = try raster.draw(testing.allocator, &made.list, .{ .width = 8, .height = 4 });
    defer testing.allocator.free(picture);
    try testing.expectEqualSlices(u8, &green, picture[4 * 9 ..][0..4]);
    try testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, picture[4 * 13 ..][0..4]);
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
            // (A shadow is made as far as it is seen, which is a step of grey less or more here and there.)
            for ([_]u32{ 1, 13, 64 }) |rows| try expectSameInBands(&owned.list, area, rows, 1);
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
    return faultIn(list, .{ .width = width, .height = height }, around, allowed);
}

/// `faultOf`, of a picture as `area` says.
fn faultIn(list: *const dl.List, area: raster.Area, comptime around: u32, allowed: Allowed) !?Fault {
    const allocator = testing.allocator;
    const width = area.width;
    const height = area.height;
    const mine = try raster.draw(allocator, list, area);
    defer allocator.free(mine);
    // Held to one another multiplied with alpha: what colour a pixel has that is hardly there nobody sees.
    multiply(mine);
    const wide = width + 2 * around;
    const all = try plain.draw(allocator, list, wide, height + 2 * around, .{ .x = area.x - @as(f64, around) / area.scale, .y = area.y - @as(f64, around) / area.scale, .scale = area.scale, .device_scale = area.device_scale });
    defer allocator.free(all);
    multiply(all);
    var worst: ?Fault = null;
    // (Each sheet is rounded to whole numbers before it is put down, and a mode such as `hard-light` may make twice as much of that.)
    const blends_twice = blendsTwice(list);
    for (0..height) |y| for (0..width) |x| {
        const own = mine[(y * width + x) * 4 ..][0..4].*;
        const i = ((y + around) * wide + x + around) * 4;
        const theirs = all[i..][0..4].*;
        var spread: u32 = 0;
        const row = wide * 4;
        for ([_]usize{ i - 4, i + 4, i - row, i + row, i - row - 4, i - row + 4, i + row - 4, i + row + 4 }) |j| {
            for (theirs, all[j..][0..4]) |a, b| spread = @max(spread, @max(a, b) - @min(a, b));
        }
        // (And less than one of the plain one's forty lines of a pixel that a shape has only here, and as much again that a curve is off its pieces.)
        var own_spread: u32 = 0;
        for ([_][2]usize{ .{ x -| 1, y }, .{ @min(x + 1, width - 1), y }, .{ x, y -| 1 }, .{ x, @min(y + 1, height - 1) } }) |beside| {
            for (own, mine[(beside[1] * width + beside[0]) * 4 ..][0..4]) |a, b| own_spread = @max(own_spread, @max(a, b) - @min(a, b));
        }
        const sliver: u32 = if (own_spread > allowed.level) 2 * 255 / 40 else 0;
        // (What was an edge before it was blurred is one still, a softer one.)
        const may = if (spread > allowed.level) allowed.edge else if (blends_twice or spread != 0 and list.tables.filters.len != 0) @max(sliver, 2 * allowed.level) else @max(sliver, allowed.level);
        for (own, theirs) |a, b| {
            const off: u32 = @max(a, b) - @min(a, b);
            if (off <= may or (worst != null and off <= worst.?.off)) continue;
            worst = .{ .x = x, .y = y, .mine = own, .theirs = theirs, .off = off, .around = .{ all[i - 4 ..][0..4].*, all[i + 4 ..][0..4].*, all[i - row ..][0..4].*, all[i + row ..][0..4].* } };
        }
    };
    return worst;
}

/// Whether a layer with a mode of its own is in another one that has one.
fn blendsTwice(list: *const dl.List) bool {
    var held: [64]bool = undefined;
    var depth: usize = 0;
    var blends: usize = 0;
    for (list.commandsOf(list.main)) |command| {
        if (command.op == .pop) {
            depth -= 1;
            blends -= @intFromBool(held[depth]);
        } else if (command.op.holds()) {
            const item = list.item(command);
            held[depth] = item == .layer and item.layer.mode != .normal;
            blends += @intFromBool(held[depth]);
            depth += 1;
            if (blends > 1) return true;
        }
    }
    return false;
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
    const count: u64 = if (environ.getPosix("CRANE_LISTS")) |text| try std.fmt.parseInt(u64, text, 10) else 60;
    var seeds: std.Random.DefaultPrng = .init(testing.random_seed);
    var wrong: usize = 0;
    // Three lines that are wider than what the curves turn around that they are along, one of these no longer than a 300th of a pixel; a picture of which the middle of a row comes right between two of its own;
    // and one sheet in another, each with `hard-light` (GitHub #2194).
    const known = [_]u32{ 282621071, 3825461243, 3158948335, 4163524638, 2223253040 };
    for (0..if (one != null) 1 else count + known.len) |turn| {
        const seed = one orelse if (turn < known.len) known[turn] else seeds.random().int(u32);
        if (environ.getPosix("CRANE_SAY") != null) std.debug.print("{d}\n", .{seed});
        var owned = try random_lists.make(testing.allocator, seed);
        defer owned.deinit();
        const layers = try testing.allocator.dupe(dl.Layer, owned.list.tables.layer);
        defer testing.allocator.free(layers);
        if (seed % 2 == 0) mixRoots(layers, seed);
        var list = owned.list;
        list.tables.layer = layers;
        var fault = try faultOf(&list, random_lists.size, random_lists.size, 16, .{}) orelse continue;
        wrong += 1;
        if (wrong > 12) continue;
        // What is not needed for it goes, one command after the other.
        const commands = try testing.allocator.dupe(dl.Command, owned.list.tables.commands);
        defer testing.allocator.free(commands);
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

/// Backdrop filters see through some of `layers`, and not beyond others, some of which are for nothing else.
fn mixRoots(layers: []dl.Layer, seed: u64) void {
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();
    for (layers) |*layer| {
        const is_plain = layer.backdrop_filters.len == 0 and random.boolean();
        if (is_plain) layer.* = .{ .bounds = layer.bounds };
        layer.root = switch (random.uintLessThan(u8, if (is_plain) 3 else 2)) {
            0 => .is,
            1 => .passes,
            else => .alone,
        };
    }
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
    // Each of the first allocations fails in turn, and of the later ones another few each time; all of them where many lists were asked for.
    const all = testing.environ.getPosix("CRANE_LISTS") != null;
    var seeds: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = seeds.random();
    for (dl.samples.all) |sample| {
        var owned = try sample.make(testing.allocator);
        defer owned.deinit();
        // (What an arena asks for to be quicker may be refused and nobody hears of it: a picture is then as good.)
        var i: usize = 0;
        while (true) : (i += if (all or i < 16) 1 else 1 + random.uintLessThan(usize, i / 4)) {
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

/// Whether what is seen of `list` goes by how large the picture is, `wide` by `high`. A pattern is a picture of one of its tiles, put down again and again, where the plane that they are on goes out of sight and
/// where there are thousands to see. And a filter may bring in what is beyond the picture, where nothing is behind anything.
fn goesBySize(list: *const dl.List, wide: usize, high: usize) bool {
    const t = &list.tables;
    var has_filter = false;
    var has_backdrop = false;
    for (t.layer) |*layer| {
        has_filter = has_filter or layer.filters.len != 0;
        has_backdrop = has_backdrop or layer.backdrop_filters.len != 0;
    }
    if (has_filter and has_backdrop) return true;
    if (t.patterns.len == 0) return false;
    // How much more of a pattern's plane there is in the picture for the transforms around it, at the most.
    var more: f64 = 1;
    var around: [64]f64 = undefined;
    var depth: usize = 0;
    var own: f64 = 1;
    for (t.commands) |command| switch (list.item(command)) {
        .projection => return true,
        .pop => if (depth != 0) {
            depth -= 1;
            own = around[depth];
        },
        else => |item| if (command.op.holds()) {
            around[depth] = own;
            depth += 1;
            if (item == .transform) {
                const m = item.transform;
                own *= @max(1, @max(@abs(m.a) + @abs(m.b), @abs(m.c) + @abs(m.d)) / @abs(@as(f64, m.a) * m.d - @as(f64, m.b) * m.c));
                more = @max(more, own);
            }
        },
    };
    const w: f64 = @floatFromInt(wide);
    const h: f64 = @floatFromInt(high);
    for (t.patterns) |*pattern| {
        const m = &pattern.matrix;
        const by = more / @abs(@as(f64, m.a) * m.d - @as(f64, m.b) * m.c);
        const columns = if (pattern.step.x > 0) @max(1, (@abs(m.d) * w + @abs(m.c) * h) * by / pattern.step.x) else 1;
        const rows = if (pattern.step.y > 0) @max(1, (@abs(m.b) * w + @abs(m.a) * h) * by / pattern.step.y) else 1;
        if (!(columns * rows < 4096)) return true;
    }
    return false;
}

/// The first number of a pixel, its place and both of them, that is another one where `list` is `left`, `top` further in a picture `wide` across.
fn movedFault(list: *const dl.List, left: u32, top: u32, wide: u32) !?[4]usize {
    const allocator = testing.allocator;
    const size = random_lists.size;
    const high = top + size + 9;
    const goes_by_size = goesBySize(list, wide, high);
    const one = try raster.draw(allocator, list, .{ .width = size, .height = size });
    defer allocator.free(one);
    const other = try raster.draw(allocator, list, .{ .x = -@as(f64, @floatFromInt(left)), .y = -@as(f64, @floatFromInt(top)), .width = wide, .height = high });
    defer allocator.free(other);
    for (0..size) |y| for (0..size) |x| {
        const pixels: [2]*const [4]u8 = .{ one[(y * size + x) * 4 ..][0..4], other[((y + top) * wide + left + x) * 4 ..][0..4] };
        for (0..4) |part| {
            // (As it is seen: a colour that is hardly there has large numbers for small ones, and the one that is next to none is 255 or nothing.)
            var seen: [2]u32 = undefined;
            for (&seen, pixels) |*to, pixel| to.* = if (part == 3) pixel[3] else (@as(u32, pixel[part]) * pixel[3] + 127) / 255;
            const may: u32 = if (goes_by_size) 96 else 4;
            if (@max(seen[0], seen[1]) - @min(seen[0], seen[1]) > may) return .{ x, y, seen[0], seen[1] };
        }
    };
    return null;
}

test "a list has the same pixels wherever in the picture it is" {
    // (A sheet is made of parts, whose edges are at other pixels of it then.)
    const allocator = testing.allocator;
    var seeds: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = seeds.random();
    const only: ?u64 = if (testing.environ.getPosix("CRANE_LIST")) |text| try std.fmt.parseInt(u64, text, 10) else null;
    for (0..200) |_| {
        const seed = only orelse random.int(u32);
        var owned = try random_lists.make(allocator, seed);
        defer owned.deinit();
        const left = random.uintLessThan(u32, 80);
        const top = random.uintLessThan(u32, 80);
        const wide = left + random_lists.size + random.uintLessThan(u32, 80);
        var where = try movedFault(&owned.list, left, top, wide) orelse continue;
        // What is not needed for it goes, one command after the other.
        const commands = try allocator.dupe(dl.Command, owned.list.tables.commands);
        defer allocator.free(commands);
        var list = owned.list;
        list.tables.commands = commands;
        var i: usize = list.main.start;
        while (i < list.main.start + list.main.len) {
            const before = list;
            const kept = try allocator.dupe(dl.Command, commands);
            defer allocator.free(kept);
            if (commands[i].op != .pop) {
                without(&list, commands, i);
                if (try movedFault(&list, left, top, wide)) |still| {
                    where = still;
                    continue;
                }
                list = before;
                @memcpy(commands, kept);
            }
            i += 1;
        }
        std.debug.print("list {d} at {d}, {d}: {d}, and {d} where it is {d}, {d} further\n", .{ seed, where[0], where[1], where[2], where[3], left, top });
        var text: std.Io.Writer.Allocating = .init(allocator);
        defer text.deinit();
        try dl.write(&list, &text.writer);
        std.debug.print("{s}\n", .{text.written()});
        return error.TestUnexpectedResult;
    }
}

test "what is drawn has the same pixels elsewhere: a turned picture by its nearest ones, a gradient that ends in the middle of pixels, and edges that meet beside the picture or cross in a sliver of a row" {
    var moves: [60][2]u32 = undefined;
    for (&moves, 0..) |*move, i| move.* = .{ @intCast(i * 7 % 61), @intCast(i * 13 % 59) };
    var board: [32 * 32][4]u8 = undefined;
    for (&board, 0..) |*pixel, i| pixel.* = .{ if ((i / 32 + i) & 1 == 0) 255 else 0, 0, 0, 255 };
    for (std.enums.values(enum { picture, gradient, plane, line, shape })) |which| {
        var b: dl.Builder = .init(testing.allocator);
        defer b.deinit();
        const black: dl.Paint = .of(.black);
        switch (which) {
            // The middle of many a pixel is right between two of the picture's.
            .picture => {
                const picture = try b.picture(.{ .width = 32, .height = 32, .pixels = std.mem.sliceAsBytes(&board), .is_opaque = true });
                try b.add(.transform, .{ .a = 1, .b = -0.75, .c = -0.5, .d = 1, .e = 6, .f = 5.25 });
                try b.add(.image, .{ .image = picture, .source = .of(0, 0, 32, 32), .target = .of(4, 1, 32, 32), .sampling = .nearest, .edges = .exact });
                try b.pop();
            },
            .gradient => {
                const stops = [_]dl.Stop{ .{ .offset = 0, .color = .hex(0x00FF00) }, .{ .offset = 1, .color = .black } };
                const paint = try b.gradient(.{ .kind = .linear, .spread = .none, .from = .{ .x = 18.0137, .y = 0.75 }, .to = .{ .x = 12.5, .y = 13.5 } }, &stops, 1);
                try b.add(.fill_rect, .{ .rect = .of(-9, 0, 33, 24), .paint = paint });
            },
            // Nearly level at the top, and its left side is outside.
            .plane => {
                try b.add(.projection, .{ .m = .{ 0.9958044, -0.012698608, 0.20273016, -0.004195571, 0.9873014, 0.20273016, -0.00034963092, -0.0010582174, 1.0168942 } });
                try b.add(.transform, .{ .e = -1.6666666, .f = 0.016980967 });
                try b.add(.fill_rect, .{ .rect = .of(-3.6407554, 19.5, 10.390173, 15.75), .paint = black, .edges = .exact });
                try b.pop();
                try b.pop();
            },
            .line, .shape => {
                try b.beginPath();
                if (which == .line) {
                    try b.moveTo(23, 19.61187);
                    try b.lineTo(9, 28.63858);
                    try b.lineTo(26, -1.5);
                    try b.quadTo(.{ .x = 19.782255, .y = 5.625066 }, .{ .x = 10.674725, .y = 8.170611 });
                    try b.lineTo(-4, 3);
                    try b.cubicTo(.{ .x = 9.418286, .y = 1.8658556 }, .{ .x = 19.418287, .y = 7.172831 }, .{ .x = 26, .y = 18.920927 });
                } else {
                    try b.moveTo(26.151974, 15.065998);
                    try b.lineTo(0.5, -4.883736);
                    try b.lineTo(-1.7219691, 15);
                    try b.moveTo(0.3071189, 22.083593);
                    try b.cubicTo(.{ .x = 8.643007, .y = -2 }, .{ .x = 4.2207556, .y = 1.5 }, .{ .x = -1.5080733, .y = 26.5 });
                    try b.cubicTo(.{ .x = -2, .y = 6 }, .{ .x = 18.105503, .y = 15.5 }, .{ .x = -4.3976145, .y = 16.25 });
                    try b.cubicTo(.{ .x = 21, .y = 28 }, .{ .x = 15.25, .y = 24.720507 }, .{ .x = 0.835763, .y = -2.5 });
                    try b.lineTo(-3.3475683, 4.75);
                    try b.lineTo(5.2194357, 18.25);
                }
                const path = try b.endPath();
                if (which == .line) try b.add(.stroke_path, .{ .path = path, .paint = black, .width = 1, .join = .bevel }) else try b.add(.fill_path, .{ .path = path, .paint = black, .rule = .evenodd });
            },
        }
        var owned = try b.finish(.{ .x = random_lists.size, .y = random_lists.size });
        defer owned.deinit();
        for (moves) |move| {
            errdefer std.debug.print("{t}, moved by {any}\n", .{ which, move });
            try testing.expectEqual(null, try movedFault(&owned.list, move[0], move[1], move[0] + random_lists.size + 9));
        }
    }
}

test "a pattern on a plane that goes out of sight is there as far as that is seen" {
    var b: dl.Builder = .init(testing.allocator);
    defer b.deinit();
    // Stripes away from who looks, on a floor whose end is at the height of 8 pixels: x' = 12 + 12 u / v and y' = 8 + 16 / v.
    try b.beginPattern();
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 0.5, 2000), .paint = .of(.black) });
    const stripes = try b.endPattern(.{ .tile = .of(0, 0, 1, 2000), .step = .{ .x = 1, .y = 2000 } }, 1);
    try b.add(.projection, .{ .m = .{ 12, 12, 0, 0, 8, 16, 0, 1, 0 } });
    try b.add(.fill_rect, .{ .rect = .of(-1000, 0.5, 2000, 1000), .paint = stripes });
    try b.pop();
    var owned = try b.finish(.{ .x = 24, .y = 24 });
    defer owned.deinit();
    const picture = try raster.draw(testing.allocator, &owned.list, .{ .width = 24, .height = 24 });
    defer testing.allocator.free(picture);
    var seen: [24]u8 = undefined;
    for (&seen, 0..) |*one, x| one.* = if (picture[(23 * 24 + x) * 4] < 64) '#' else if (picture[(23 * 24 + x) * 4] > 192) '.' else '?';
    for ([_]usize{ 2, 14 }) |x| try testing.expectEqualStrings("#", seen[x..][0..1]);
    for ([_]usize{ 8, 20 }) |x| try testing.expectEqualStrings(".", seen[x..][0..1]);
    for (picture[0 .. 7 * 24 * 4]) |byte| try testing.expectEqual(255, byte);
    // Letters in tiles: in the larger picture a corner of their box is where the plane is no more, and they were gone.
    var random_one = try random_lists.make(testing.allocator, 549495208);
    defer random_one.deinit();
    try testing.expectEqual(null, try movedFault(&random_one.list, 73, 62, 98));
}

test "a colour that is there by 1 of 255 is the same as none beside it" {
    // (In one place its blue is 1 of 255, and in the other 0: 255 and 0, divided by how much of it is there.)
    var owned = try random_lists.make(testing.allocator, 3280103071);
    defer owned.deinit();
    try testing.expectEqual(null, try movedFault(&owned.list, 26, 26, 57));
}

/// Every number in `value` becomes, now and then, one that nobody would send.
fn shake(random: std.Random, value: anytype) void {
    const T = std.meta.Child(@TypeOf(value));
    switch (@typeInfo(T)) {
        .float => if (random.uintLessThan(u8, 12) == 0) {
            const far = [_]f32{ 0, 1e-30, 1e-6, -1e-6, 1, -1, 1e3, 1e5, -1e5, 16777216, 1e9, -1e9, 1e20, -1e20, 3e38, -3e38 };
            value.* = far[random.uintLessThan(usize, far.len)];
        },
        .array => for (value) |*one| shake(random, one),
        .@"struct" => inline for (@typeInfo(T).@"struct".field_names) |name| shake(random, &@field(value, name)),
        else => {},
    }
}

// `CRANE_FAR=<count>` draws so many.
test "a good list with any numbers in it is drawn, and in good time" {
    const environ = testing.environ;
    const count: u64 = if (environ.getPosix("CRANE_FAR")) |text| try std.fmt.parseInt(u64, text, 10) else 200;
    const one: ?u64 = if (environ.getPosix("CRANE_LIST")) |text| try std.fmt.parseInt(u64, text, 10) else null;
    var seeds: std.Random.DefaultPrng = .init(testing.random_seed);
    // One had a line wider than anything along two curves (GitHub #2119), and one a blur of what is behind it that asked for more pixels than anybody has.
    const known = [_]u32{ 1113191644, 2572021838 };
    for (0..count + known.len) |i| {
        const seed = one orelse if (i < known.len) known[i] else seeds.random().int(u32);
        if (environ.getPosix("CRANE_SAY") != null) std.debug.print("{d}\n", .{seed});
        var owned = try random_lists.make(testing.allocator, seed);
        defer owned.deinit();
        var prng: std.Random.DefaultPrng = .init(seed);
        // (A very wide blur is a very large sheet, and takes its time.)
        const has_wide = prng.random().uintLessThan(u32, 50) == 0;
        inline for (@typeInfo(dl.Tables).@"struct".field_names) |name| {
            const Of = std.meta.Elem(@FieldType(dl.Tables, name));
            if (@typeInfo(Of) == .@"struct" and Of != dl.Command or Of == f32) if (has_wide or !comptime std.mem.eql(u8, name, "filters")) for (@constCast(@field(owned.list.tables, name))) |*entry| shake(prng.random(), entry);
        }
        dl.check(&owned.list) catch continue;
        testing.allocator.free(try raster.draw(testing.allocator, &owned.list, .{ .width = 24, .height = 24 }));
        if (one != null) break;
    }
}

test "a backdrop filter sees to its root and no farther, whatever is between the two; and a root that has none in it is no sheet" {
    const inverts = dl.Filter{ .kind = .color_matrix, .numbers = .{ -1, 0, 0, 0, 1, 0, -1, 0, 0, 1, 0, 0, -1, 0, 1, 0, 0, 0, 1, 0 } };
    for ([_]struct { outer: dl.Layer.BackdropRoot, inner: dl.Layer.BackdropRoot, blue: u8 }{
        .{ .outer = .passes, .inner = .passes, .blue = 255 },
        .{ .outer = .alone, .inner = .passes, .blue = 0 },
        .{ .outer = .is, .inner = .passes, .blue = 0 },
        .{ .outer = .passes, .inner = .alone, .blue = 0 },
    }) |case| {
        var b: dl.Builder = .init(testing.allocator);
        defer b.deinit();
        try b.add(.fill_rect, .{ .rect = .of(0, 0, 8, 8), .paint = .of(.hex(0xFFFF00)) });
        for ([_]dl.Layer.BackdropRoot{ case.outer, case.inner }) |root| try b.add(.layer, .{ .bounds = .of(0, 0, 8, 8), .root = root });
        try b.add(.layer, .{ .bounds = .of(0, 0, 8, 8), .behind = .{ .rect = .of(0, 0, 8, 8) }, .backdrop_filters = try b.filtersOf(&.{inverts}) });
        for (0..3) |_| try b.pop();
        var owned = try b.finish(.{ .x = 8, .y = 8 });
        defer owned.deinit();
        const picture = try raster.draw(testing.allocator, &owned.list, .{ .width = 8, .height = 8 });
        defer testing.allocator.free(picture);
        errdefer std.debug.print("{t} around {t}: {any}\n", .{ case.outer, case.inner, picture[0..4] });
        try testing.expectEqual(case.blue, picture[2]);
    }
    // One that is there for a backdrop filter elsewhere takes no memory of its own.
    var made: [2]usize = undefined;
    for (&made, [_]dl.Layer.BackdropRoot{ .passes, .alone }) |*bytes, root| {
        var b: dl.Builder = .init(testing.allocator);
        defer b.deinit();
        try b.add(.layer, .{ .bounds = .of(0, 0, 200, 200), .root = root });
        try b.add(.fill_rect, .{ .rect = .of(0, 0, 200, 200), .paint = .of(.black) });
        try b.pop();
        try b.add(.layer, .{ .bounds = .of(0, 0, 1, 1), .behind = .{ .rect = .of(0, 0, 1, 1) }, .backdrop_filters = try b.filtersOf(&.{inverts}) });
        try b.pop();
        var owned = try b.finish(.{ .x = 200, .y = 200 });
        defer owned.deinit();
        var counted: std.testing.FailingAllocator = .init(testing.allocator, .{});
        testing.allocator.free(try raster.draw(counted.allocator(), &owned.list, .{ .width = 200, .height = 200 }));
        bytes.* = counted.allocated_bytes;
    }
    try testing.expectEqual(made[0], made[1]);
}

test "a piece of a list, on nothing" {
    var b: dl.Builder = .init(testing.allocator);
    defer b.deinit();
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 8, 8), .paint = .of(.black) });
    try b.add(.layer, .{ .bounds = .of(0, 0, 8, 8), .opacity = 0.5 });
    try b.add(.fill_rect, .{ .rect = .of(2, 2, 4, 4), .paint = .of(.hex(0xFF8000)) });
    try b.pop();
    var owned = try b.finish(.{ .x = 8, .y = 8 });
    defer owned.deinit();
    var list = owned.list;
    list.main = .{ .start = 1, .len = 3 };
    const picture = try raster.draw(testing.allocator, &list, .{ .width = 8, .height = 8, .background = null });
    defer testing.allocator.free(picture);
    try testing.expectEqual([4]u8{ 0, 0, 0, 0 }, picture[0..4].*);
    try testing.expectEqual([4]u8{ 255, 128, 0, 128 }, picture[(3 * 8 + 3) * 4 ..][0..4].*);
}

test "bands of a picture are the picture, across shadows, blurs and letters" {
    const allocator = testing.allocator;
    var masks: @import("glyphs").Masks = .init(allocator, 1 << 20);
    defer masks.deinit();
    for (dl.samples.all) |sample| {
        var owned = try sample.make(allocator);
        defer owned.deinit();
        const whole = try raster.draw(allocator, &owned.list, .{ .width = 300, .height = 150, .scale = 1.5 });
        defer allocator.free(whole);
        var y: u32 = 0;
        while (y < 150) : (y += 30) {
            const band = try raster.draw(allocator, &owned.list, .{ .y = @as(f64, @floatFromInt(y)) / 1.5, .width = 300, .height = 30, .scale = 1.5, .masks = &masks });
            defer allocator.free(band);
            for (band, whole[y * 300 * 4 ..][0..band.len]) |a, c| {
                if (@max(a, c) - @min(a, c) > 1) {
                    std.debug.print("{s}, from {d} on\n", .{ sample.name, y });
                    return error.TestUnexpectedResult;
                }
            }
        }
    }
    try testing.expect(masks.made != 0);
}

/// A bitmap of 8 by 8 pixels with a canvas on it.
const Small = struct {
    pixels: [64]raster.Pixel = @splat(0),
    canvas: raster.Canvas = undefined,

    fn begin(self: *Small) !void {
        self.canvas = try .init(testing.allocator, .{ .pixels = &self.pixels, .width = 8, .height = 8 });
    }

    fn at(self: *const Small, x: usize, y: usize) [4]u8 {
        return @bitCast(self.pixels[y * 8 + x]);
    }
};

/// The picture of `list` drawn with no more memory at any moment than `most` bytes.
fn expectWithin(most: usize, list: *const dl.List, area: raster.Area) !void {
    var limited: @import("root").poisoning.DebugAllocator(.{ .enable_memory_limit = true }) = .init;
    limited.debug.requested_memory_limit = most;
    defer testing.expect(limited.deinit() == .ok) catch @panic("something of it is left");
    limited.allocator().free(try raster.draw(limited.allocator(), list, area));
}

test "a filter takes no more memory the more steps it has, or the farther it looks" {
    const wide = 1000;
    const high = 500;
    const plane = wide * high * 16;
    var b: dl.Builder = .init(testing.allocator);
    defer b.deinit();
    var steps: [40]dl.FilterStep = undefined;
    for (&steps, 0..) |*step, i| step.* = .{ .op = .offset, .in = @as(i32, @intCast(i)) - 1, .region = .of(0, 0, wide, high), .numbers = @as([2]f32, .{ 1, 0 }) ++ @as([18]f32, @splat(0)) };
    const box: dl.Rect = .of(0, 0, wide, high);
    const all: [20]f32 = @as([4]f32, .{ 0, 0, wide, high }) ++ @as([16]f32, @splat(0));
    try b.add(.layer, .{ .bounds = box, .filters = try b.filtersOf(&.{.{ .kind = .steps, .numbers = all, .steps = try b.stepsOf(&steps) }}) });
    try b.add(.fill_rect, .{ .rect = .of(10, 10, 100, 100), .paint = .of(.black) });
    try b.pop();
    // Forty filters, one after the other.
    var many: [40]dl.Filter = @splat(.{ .kind = .color_matrix, .numbers = .{ 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0 } });
    for (0..20) |i| many[2 * i] = .{ .kind = .blur, .numbers = @as([2]f32, .{ 1, 1 }) ++ @as([18]f32, @splat(0)) };
    try b.add(.layer, .{ .bounds = box, .filters = try b.filtersOf(&many) });
    try b.add(.fill_rect, .{ .rect = .of(10, 200, 100, 100), .paint = .of(.black) });
    try b.pop();
    // A tile asks for all of a rectangle that is larger than any page.
    const far = 1e6;
    const tile: dl.FilterStep = .{ .op = .tile, .region = .of(0, 0, far, far), .numbers = @as([4]f32, .{ 0, 0, 50, 50 }) ++ @as([16]f32, @splat(0)) };
    try b.add(.layer, .{ .bounds = .of(0, 0, far, far), .filters = try b.filtersOf(&.{.{ .kind = .steps, .numbers = @as([4]f32, .{ 0, 0, far, far }) ++ @as([16]f32, @splat(0)), .steps = try b.stepsOf(&.{tile}) }}) });
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 20, 20), .paint = .of(.black) });
    try b.pop();
    var owned = try b.finish(.{ .x = wide, .y = high });
    defer owned.deinit();
    // (Some five planes of the most that there is of one, 8 million pixels.)
    try expectWithin(6 * 16 << 23, &owned.list, .{ .width = wide, .height = high });
    owned.list.main.len -= 3;
    try expectWithin(8 * plane, &owned.list, .{ .width = wide, .height = high });
}

/// `depth` layers in one another, each with a blur and with something on all of it. The caller's.
fn blursIn(depth: usize, sigma: f32) !dl.Owned {
    var b: dl.Builder = .init(testing.allocator);
    defer b.deinit();
    const blur = try b.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ sigma, sigma }) ++ @as([18]f32, @splat(0)) }});
    const everywhere: dl.Rect = .of(-1e6, -1e6, 2e6, 2e6);
    for (0..depth) |_| {
        try b.add(.layer, .{ .bounds = everywhere, .filters = blur });
        try b.add(.fill_rect, .{ .rect = everywhere, .paint = .of(.black) });
    }
    for (0..depth) |_| try b.pop();
    return b.finish(.{ .x = 100, .y = 100 });
}

test "layers in one another whose filters look far have no more memory together than a picture is given" {
    // Each looks 300 pixels farther than the one that it is in, which are 440 MB for the first ten and 120 for each that comes.
    var deep = try blursIn(24, 100);
    defer deep.deinit();
    try expectWithin(1100 << 20, &deep.list, .{ .width = 100, .height = 100 });
    // What is black all over is so when it is blurred, from however far.
    const picture = try raster.draw(testing.allocator, &deep.list, .{ .width = 100, .height = 100 });
    defer testing.allocator.free(picture);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255 }, picture[(50 * 100 + 50) * 4 ..][0..4]);
}

test "a picture of so many layers in one another that nobody has the memory for them is none" {
    var deep = try blursIn(200, 0.5);
    defer deep.deinit();
    testing.allocator.free(try raster.draw(testing.allocator, &deep.list, .{ .width = 100, .height = 100 }));
    try testing.expectError(error.OutOfMemory, raster.draw(testing.allocator, &deep.list, .{ .width = 100, .height = 100, .most = 1 << 20 }));
}

test "a picture with a filter in it that is larger than most windows is made in bands" {
    var b: dl.Builder = .init(testing.allocator);
    defer b.deinit();
    const high = 40_000;
    try b.add(.layer, .{ .bounds = .of(0, 0, 500, high), .filters = try b.filtersOf(&.{.{ .kind = .blur, .numbers = @as([2]f32, .{ 5, 5 }) ++ @as([18]f32, @splat(0)) }}) });
    try b.add(.fill_rect, .{ .rect = .of(100, 100, 300, high - 200), .paint = .of(.black) });
    try b.pop();
    var owned = try b.finish(.{ .x = 500, .y = high });
    defer owned.deinit();
    // The picture itself has 80 million bytes, and a plane of all of it would have 320.
    try expectWithin(500 << 20, &owned.list, .{ .width = 500, .height = high });
    const whole = try raster.draw(testing.allocator, &owned.list, .{ .width = 500, .height = high });
    defer testing.allocator.free(whole);
    // From one band to the next nothing is seen: each column is one colour between its ends.
    for ([_]usize{ 90, 100, 110, 250, 395 }) |x| {
        const middle = whole[(20_000 * 500 + x) * 4 ..][0..4];
        var y: usize = 200;
        while (y < high - 200) : (y += 1) for (whole[(y * 500 + x) * 4 ..][0..4], middle) |g, w| if (@max(g, w) - @min(g, w) > 1) return error.AnotherColour;
    }
}

test "a canvas on a bitmap that is there: clips within clips, and what ends with a restore" {
    var small: Small = .{};
    try small.begin();
    const canvas = &small.canvas;
    defer canvas.deinit();
    const red: raster.Paint = .{ .color = .hex(0xFF0000) };
    try canvas.save();
    canvas.transform(&.of(.scaling(2, 2)));
    const circle: dl.RoundRect = .{ .rect = .of(0, 0, 4, 4), .radii = @splat(.{ .x = 2, .y = 2 }) };
    try canvas.clipRect(&circle, .exact);
    // The second one on top of the first, in the same state: the left half of the circle.
    try canvas.clipPath(.{ .verbs = &.{ .move, .line, .line, .line, .close }, .points = &.{ .{ .x = 0, .y = 0 }, .{ .x = 2, .y = 0 }, .{ .x = 2, .y = 4 }, .{ .x = 0, .y = 4 } } }, .nonzero);
    try canvas.fillRect(&.of(0, 0, 4, 4), .exact, red);
    try canvas.restore();
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, small.at(2, 4));
    try testing.expectEqual([4]u8{ 0, 0, 0, 0 }, small.at(4, 4));
    try testing.expectEqual([4]u8{ 0, 0, 0, 0 }, small.at(0, 0));
    // What is half there is multiplied with it.
    const edge = small.at(0, 2);
    try testing.expect(edge[3] > 0 and edge[3] < 255 and edge[0] == edge[3] and edge[1] == 0);
    try canvas.fillRect(&.of(7, 7, 1, 1), .exact, red);
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, small.at(7, 7));
}

test "a canvas's mode is a sheet that is put down with it, on all that the clip lets through" {
    var small: Small = .{};
    try small.begin();
    const canvas = &small.canvas;
    defer canvas.deinit();
    try canvas.fillRect(&.of(0, 0, 8, 8), .exact, .{ .color = .hex(0x00FF00) });
    try canvas.save();
    try canvas.clipRect(&.{ .rect = .of(0, 0, 8, 4) }, .exact);
    try canvas.beginLayer(&.{ .bounds = .of(0, 0, 2, 2), .mode = .source_in, .opacity = 0.5 });
    try canvas.fillRect(&.of(0, 0, 2, 2), .exact, .{ .color = .hex(0xFF0000) });
    try canvas.restore();
    try canvas.restore();
    try testing.expectEqual([4]u8{ 128, 0, 0, 128 }, small.at(1, 1));
    try testing.expectEqual([4]u8{ 0, 0, 0, 0 }, small.at(5, 1));
    try testing.expectEqual([4]u8{ 0, 255, 0, 255 }, small.at(1, 5));
}

test "a line along a circle: one wider than that is round goes over what it turns around, and no farther; and a square end is straight" {
    const allocator = testing.allocator;
    const quarter = 4.0 / 3.0 * @tan(std.math.pi / 8.0);
    var bytes: [100 * 50][4]u8 = undefined;
    for ([_]struct { x: f32, y: f32, radius: f32, quarters: usize, line: raster.Line, covered: []const [2]usize, free: []const [2]usize }{
        // Around the lower left corner, three quarters of it: the fourth is all that there is of the picture.
        .{ .x = 0, .y = 50, .radius = 50, .quarters = 3, .line = .{ .width = 100 }, .covered = &.{}, .free = &.{ .{ 0, 48 }, .{ 1, 48 }, .{ 50, 25 }, .{ 0, 0 }, .{ 99, 48 } } },
        // One that is three times as wide as the circle: a quarter, and the quarter across from it.
        .{ .x = 50, .y = 25, .radius = 10, .quarters = 1, .line = .{ .width = 60 }, .covered = &.{ .{ 51, 26 }, .{ 70, 40 }, .{ 48, 23 }, .{ 40, 20 } }, .free = &.{ .{ 48, 26 }, .{ 51, 23 }, .{ 40, 40 }, .{ 20, 5 } } },
        .{ .x = 50, .y = 25, .radius = 20, .quarters = 4, .line = .{ .width = 20, .cap = .square }, .covered = &.{ .{ 79, 23 }, .{ 79, 16 }, .{ 79, 33 } }, .free = &.{ .{ 80, 24 }, .{ 50, 25 } } },
    }) |case| {
        for (&bytes) |*pixel| pixel.* = @splat(0);
        var canvas: raster.Canvas = try .init(allocator, .{ .pixels = std.mem.bytesAsSlice(raster.Pixel, std.mem.asBytes(&bytes)), .width = 100, .height = 50 });
        defer canvas.deinit();
        var points: [13]dl.Point = undefined;
        points[0] = .{ .x = case.x + case.radius, .y = case.y };
        for (0..case.quarters) |i| {
            // A quarter is the last one, turned.
            const sides = [4][2]f32{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } };
            const from = sides[i];
            const to = sides[(i + 1) % 4];
            for ([3][2]f32{ .{ from[0] + quarter * to[0], from[1] + quarter * to[1] }, .{ to[0] + quarter * from[0], to[1] + quarter * from[1] }, to }, points[1 + 3 * i ..][0..3]) |p, *point|
                point.* = .{ .x = case.x + case.radius * p[0], .y = case.y + case.radius * p[1] };
        }
        const verbs = [5]dl.Verb{ .move, .cubic, .cubic, .cubic, .cubic };
        try canvas.strokePath(.{ .verbs = verbs[0 .. 1 + case.quarters], .points = points[0 .. 1 + 3 * case.quarters] }, &case.line, .{ .color = .hex(0xFFFFFF) });
        for (case.covered) |at| try testing.expectEqual([4]u8{ 255, 255, 255, 255 }, bytes[at[1] * 100 + at[0]]);
        for (case.free) |at| try testing.expectEqual([4]u8{ 0, 0, 0, 0 }, bytes[at[1] * 100 + at[0]]);
    }
}

test "a rectangle whose sides are between pixels is what its path is, in one colour" {
    var seeds: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = seeds.random();
    for (0..2000) |i| {
        var pictures: [2]Small = .{ .{}, .{} };
        var sides: [4]f32 = undefined;
        for (&sides) |*side| side.* = if (i & 1 == 0) @as(f32, @floatFromInt(random.intRangeAtMost(i32, -16, 80))) / 8 else random.float(f32) * 12 - 2;
        const rect: dl.Rect = .of(sides[0], sides[1], sides[2] - sides[0], sides[3] - sides[1]);
        const verbs: [5]dl.Verb = .{ .move, .line, .line, .line, .close };
        const points: [4]dl.Point = .{ .{ .x = sides[0], .y = sides[1] }, .{ .x = sides[2], .y = sides[1] }, .{ .x = sides[2], .y = sides[3] }, .{ .x = sides[0], .y = sides[3] } };
        const paint: raster.Paint = .{ .color = if (i % 3 == 0) .hex(0x3366CC) else .{ .red = 0.9, .green = 0.2, .blue = 0.4, .alpha = 0.6 } };
        const turned: raster.Matrix = .{ .m = .{ 0, -1, 8, 0.5, 0, 1, 0, 0, 1 } };
        for (&pictures, 0..) |*picture, which| {
            try picture.begin();
            const canvas = &picture.canvas;
            defer canvas.deinit();
            try canvas.fillRect(&.of(0, 0, 8, 8), .exact, .{ .color = .{ .red = 0.1, .green = 0.7, .blue = 0.3, .alpha = 0.5 } });
            if (i % 5 == 0) try canvas.clipRect(&.{ .rect = .of(1, 1, 5.5, 5), .radii = @splat(.{ .x = 2, .y = 2 }) }, .exact);
            if (i % 7 == 0) try canvas.clipRect(&.{ .rect = .of(2, 1, 4, 5) }, .exact);
            if (i % 4 == 1) canvas.setMatrix(&turned);
            if (which == 0) try canvas.fillRect(&rect, .exact, paint) else try canvas.fillPath(.{ .verbs = &verbs, .points = &points }, .nonzero, paint);
        }
        for (std.mem.asBytes(&pictures[0].pixels), std.mem.asBytes(&pictures[1].pixels), 0..) |a, b, at| {
            // (A run and a mask of one amount are rounded each in its own way.)
            if (@max(a, b) - @min(a, b) <= 1) continue;
            std.debug.print("{d}: rectangle {any}, byte {d}: {d} for {d}\n", .{ i, sides, at, a, b });
            return error.TestUnexpectedResult;
        }
    }
}

test "a canvas's rectangle is cleared: whole pixels, a part of some, and what a clip lets be" {
    const allocator = testing.allocator;
    var bytes: [4][4]u8 = @splat(.{ 100, 0, 0, 200 });
    var canvas: raster.Canvas = try .init(allocator, .{ .pixels = std.mem.bytesAsSlice(raster.Pixel, std.mem.asBytes(&bytes)), .width = 4, .height = 1 });
    defer canvas.deinit();
    try canvas.clearRect(&.of(0, 0, 1, 1));
    // (By so little beside a pixel's side that it is on it.)
    canvas.setMatrix(&.{ .m = .{ 1.0 + 1e-12, 0, 1, 0, 1, 0, 0, 0, 1 } });
    try canvas.clearRect(&.of(0, 0, 1, 1));
    canvas.setMatrix(&.identity);
    try canvas.clearRect(&.of(2.5, 0, 0.5, 1));
    try testing.expectEqual([4][4]u8{ @splat(0), @splat(0), .{ 50, 0, 0, 100 }, .{ 100, 0, 0, 200 } }, bytes);
    try canvas.clipRect(&.{ .rect = .of(3.5, 0, 5, 1) }, .exact);
    try canvas.clearRect(&.of(0, 0, 4, 1));
    try testing.expectEqual([4]u8{ 50, 0, 0, 100 }, bytes[3]);
}

test "a canvas's pattern: a picture again and again, or once" {
    const bytes = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 255 };
    const source: raster.Source = .{ .bytes = &bytes, .width = 2, .height = 1, .is_opaque = true, .part = .of(0, 0, 2, 1) };
    var small: Small = .{};
    try small.begin();
    const canvas = &small.canvas;
    defer canvas.deinit();
    try canvas.fillRect(&.of(0, 0, 8, 2), .exact, .{ .picture = .{ .of = source, .repeats = .{ true, true }, .sampling = .nearest } });
    try canvas.fillRect(&.of(0, 4, 8, 2), .exact, .{ .picture = .{ .of = source, .matrix = .translation(3, 4), .repeats = .{ false, true }, .sampling = .nearest } });
    for (0..8) |x| {
        const color: [4]u8 = if (x % 2 == 0) .{ 255, 0, 0, 255 } else .{ 0, 0, 255, 255 };
        try testing.expectEqual(color, small.at(x, 1));
        try testing.expectEqual(if (x == 3) .{ 255, 0, 0, 255 } else if (x == 4) .{ 0, 0, 255, 255 } else [4]u8{ 0, 0, 0, 0 }, small.at(x, 5));
    }
}

/// A picture as `area` has it, by both, without what is outside: where they are too far from one another.
fn expectAlike(name: []const u8, list: *const dl.List, area: raster.Area) !void {
    const allocator = testing.allocator;
    const mine = try raster.draw(allocator, list, area);
    defer allocator.free(mine);
    const theirs = try plain.draw(allocator, list, area.width, area.height, .{ .scale = area.scale, .device_scale = area.device_scale, .x = area.x, .y = area.y });
    defer allocator.free(theirs);
    for (mine, theirs, 0..) |a, b, i| {
        const off = @max(a, b) - @min(a, b);
        errdefer std.debug.print("{s} at {d}, {d}, scale {d}: {d} and {d}\n", .{ name, i / 4 % area.width, i / 4 / area.width, area.scale, a, b });
        // (The plain one asks forty lines of a pixel: a side between two of them is off by one of them, and by two where a clip is there too.)
        try testing.expect(off <= 2 * 255 / 40 + 2);
    }
}

/// 24 lines of one pixel across and 24 down, each a little further from the last than a whole number.
fn hairlines(allocator: std.mem.Allocator) !dl.Owned {
    var b: dl.Builder = .init(allocator);
    errdefer b.deinit();
    for (0..24) |i| {
        const at = 7 + @as(f32, @floatFromInt(i)) * 11.3;
        try b.add(.fill_rect, .{ .rect = .of(0, at, 300, 1), .paint = .of(.black) });
        try b.add(.fill_rect, .{ .rect = .of(400 + at, 0, 1, 300), .paint = .of(.black) });
    }
    return b.finish(.{ .x = 700, .y = 300 });
}

test "a line of one pixel is as much of one in a picture that is smaller than the device's, wherever it falls" {
    const allocator = testing.allocator;
    var owned = try hairlines(allocator);
    defer owned.deinit();
    for ([_]f64{ 320.0 / 980.0, 0.5, 0.75 }) |scale| {
        const width: u32 = @intFromFloat(@round(700 * scale));
        const height: u32 = @intFromFloat(@round(300 * scale));
        const area: raster.Area = .{ .width = width, .height = height, .scale = scale, .device_scale = 1 };
        const picture = try raster.draw(allocator, &owned.list, area);
        defer allocator.free(picture);
        for (0..24) |i| {
            const at = @round(7 + @as(f64, @floatFromInt(i)) * 11.3) * scale;
            // Down the middle of those that go across, and across the middle of the others.
            for ([_]bool{ true, false }) |goes_across| {
                var ink: f64 = 0;
                const first: usize = @intFromFloat(@floor(at + if (goes_across) 0 else 400 * scale) - 1);
                for (first..first + 4) |place| {
                    const x, const y = if (goes_across) .{ width / 5, place } else .{ place, height / 2 };
                    const dark = 1 - @as(f64, @floatFromInt(picture[(y * width + x) * 4])) / 255;
                    // Never all of a pixel.
                    errdefer std.debug.print("line {d}, across: {}, scale {d}: {d} at {d}\n", .{ i, goes_across, scale, dark, place });
                    try testing.expect(dark < @max(scale, 0.5) + 0.01);
                    ink += dark;
                }
                errdefer std.debug.print("line {d} at scale {d}: {d}\n", .{ i, scale, ink });
                try testing.expectApproxEqAbs(scale, ink, 0.02);
            }
        }
        try expectAlike("lines", &owned.list, area);
    }
}

test "a picture that is smaller than the device's is as the plain drawer has it, and one that is not is as it was" {
    const allocator = testing.allocator;
    for (dl.samples.all) |sample| {
        var owned = try sample.make(allocator);
        defer owned.deinit();
        // (So much around it that one of the device's pixels begins there: 40, 32 and 40 pixels.)
        inline for (.{ .{ 0.5, 1, 40 }, .{ 320.0 / 980.0, 1, 32 }, .{ 0.75, 1.5, 40 } }) |row| {
            const scale: f64, const device_scale: f64, const around = row;
            const area: raster.Area = .{ .width = @intFromFloat(sample.size.x * scale), .height = @intFromFloat(sample.size.y * scale), .scale = scale, .device_scale = device_scale };
            // (Where a gradient goes from one colour to the next at once, through the middle of a pixel, the two may differ at any scale but 1.)
            const on_its_own: raster.Area = .{ .width = area.width, .height = area.height, .scale = scale };
            const differs = try faultIn(&owned.list, on_its_own, around, .{ .edge = 40 }) != null;
            if (if (differs) null else try faultIn(&owned.list, area, around, .{ .edge = 40 })) |fault| {
                std.debug.print("scale {d}: ", .{scale});
                say(sample.name, &fault);
                return error.AnotherPicture;
            }
            for ([_]u32{ 1, 13 }) |rows| try expectSameInBands(&owned.list, area, rows, 1);
        }
        for ([_]f64{ 1, 1.5, 2 }) |scale| {
            const width: u32 = @intFromFloat(@round(sample.size.x * scale));
            const height: u32 = @intFromFloat(@round(sample.size.y * scale));
            const plainly = try raster.draw(allocator, &owned.list, .{ .width = width, .height = height, .scale = scale });
            defer allocator.free(plainly);
            for ([_]f64{ 1, scale }) |device_scale| {
                const known = try raster.draw(allocator, &owned.list, .{ .width = width, .height = height, .scale = scale, .device_scale = device_scale });
                defer allocator.free(known);
                try testing.expectEqualSlices(u8, plainly, known);
            }
        }
    }
}
