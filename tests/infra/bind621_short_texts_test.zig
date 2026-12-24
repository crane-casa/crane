//! Lane bind621 (GitHub #1042): the end of a name found sixteen bytes at a time, and the copy of a short text.
const std = @import("std");
const testing = std.testing;
const bytes = @import("infra").bytes;

fn isName(c: u8) bool {
    return switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '-', '_' => true,
        else => false,
    };
}

test "a name ends at the first byte that is none of its own, wherever that stands" {
    var text: [50]u8 = undefined;
    for (0..256) |c| for ([_]usize{ 0, 1, 15, 16, 17, 31, 32, 33, 49 }) |at| {
        for (&text, 0..) |*to, i| to.* = "abcdefghijklmnopqrstuvwxyz-ABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789"[i % 65];
        text[at] = @intCast(c);
        for ([_]usize{ 0, 1, 14, 30, 47, 50 }) |from| for ([_]usize{ 47, 48, 49, 50 }) |end| {
            if (from > end) continue;
            const whole = text[0..end];
            const expected = if (at >= from and at < end and !isName(@intCast(c))) at else end;
            try testing.expectEqual(expected, bytes.nameEnd(whole, from));
        };
    };
}

test "a short text is copied whole, and nothing beside it" {
    var from: [80]u8 = undefined;
    for (&from, 0..) |*c, i| c.* = @intCast(i + 1);
    for (0..76) |len| {
        var to: [80]u8 = @splat(0xee);
        bytes.copyShort(to[2..][0..len], from[1..][0..len]);
        try testing.expectEqualSlices(u8, from[1..][0..len], to[2..][0..len]);
        for (to[0..2]) |c| try testing.expectEqual(0xee, c);
        for (to[2 + len ..]) |c| try testing.expectEqual(0xee, c);
    }
}
