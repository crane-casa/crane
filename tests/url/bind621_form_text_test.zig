//! GitHub #621 (lane bind621): what `params.toString()` is, and each change of a url's params, and a submitted form's body: the
//! application/x-www-form-urlencoded text of a list of names and values. How long it will be is known before the first byte of it is
//! written, so it is one block of the heap: it was a list for each name, one for each value and one that grew by both.
const std = @import("std");
const testing = std.testing;
const Params = @import("url").internal.url_search_params_impl.URLSearchParamsImpl;

/// The standard's steps as they are written (URL 5.2), a byte at a time.
fn byTheSteps(output: *std.ArrayListUnmanaged(u8), params: *const Params) !void {
    for (params.list.items()) |tuple| {
        if (output.items.len != 0) try output.append(testing.allocator, '&');
        for ([_][]const u8{ tuple.name, tuple.value }, 0..) |text, half| {
            if (half == 1) try output.append(testing.allocator, '=');
            for (text) |byte| switch (byte) {
                ' ' => try output.append(testing.allocator, '+'),
                'A'...'Z', 'a'...'z', '0'...'9', '*', '-', '.', '_' => try output.append(testing.allocator, byte),
                else => for ([_]u8{ '%', "0123456789ABCDEF"[byte >> 4], "0123456789ABCDEF"[byte & 15] }) |written| try output.append(testing.allocator, written),
            };
        }
    }
}

test "the text of a list is one block of the heap" {
    var params: Params = .init(testing.allocator);
    defer params.deinit();
    for (0..5) |_| {
        try params.append("q", "a word");
        try params.append("empty", "");
        try params.append("\u{e9}", "&=+%");
    }
    var counting: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const text = try params.toString(counting.allocator());
    defer counting.allocator().free(text);
    const once = "q=a+word&empty=&%C3%A9=%26%3D%2B%25";
    try testing.expectEqual(5 * (once.len + 1) - 1, text.len);
    for (0..5) |at| try testing.expectEqualStrings(once, text[at * (once.len + 1) ..][0..once.len]);
    try testing.expectEqual(1, counting.allocations);
}

test "the text is the one the standard's steps make, of every byte there is" {
    var random_state: std.Random.DefaultPrng = .init(621);
    const random = random_state.random();
    const usual = "abcXYZ019 *-._&=+/%?\xc3\xa9";
    for (0..2000) |round| {
        var params: Params = .init(testing.allocator);
        defer params.deinit();
        for (0..random.uintLessThan(usize, 8)) |_| {
            var room: [2][24]u8 = undefined;
            // Every byte, and mostly the ones a page has.
            for (&room) |*text| for (text) |*byte| {
                byte.* = if (round % 3 == 0) random.int(u8) else usual[random.uintLessThan(usize, usual.len)];
            };
            try params.append(room[0][0..random.uintLessThan(usize, 25)], room[1][0..random.uintLessThan(usize, 25)]);
        }
        var want: std.ArrayListUnmanaged(u8) = .empty;
        defer want.deinit(testing.allocator);
        try byTheSteps(&want, &params);
        const got = try params.toString(testing.allocator);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want.items, got);
    }
}
