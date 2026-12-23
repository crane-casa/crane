//! Lane bind621 (GitHub #829): `new URLSearchParams('a=1&b=2')` and `url.searchParams` keep two blocks for each pair, its name and its
//! value (src/url/form_urlencoded/parser.zig). Each step of the parser made a copy of each text - "+" replaced, percent-decoded, decoded
//! from UTF-8 - and freed it again: 17,700 instructions for three pairs, where Chrome's are 11,100.
//!
//! - a list takes no more than those two;
//! - and each text is what the three steps make of it, whichever of them it needs.
const std = @import("std");
const testing = std.testing;
const url = @import("url");
const Params = url.internal.url_search_params_impl.URLSearchParamsImpl;

test "a pair is two blocks, whatever has to be decoded" {
    for ([_][]const u8{ "a=1", "a=1&b=2&c=3", "name=a+b%20c&caf%C3%A9=%F0%9F%92%A9", "q", "x=\u{e9}&y=%" }) |input| {
        errdefer std.debug.print("of '{s}'\n", .{input});
        var counting = testing.FailingAllocator.init(testing.allocator, .{});
        var params = try Params.initFromString(counting.allocator(), input);
        defer params.deinit();
        // An empty text takes none, and up to four pairs stand in the list itself.
        try testing.expect(counting.allocations <= 2 * params.size());
    }
}

/// `text` by the standard's steps, one after the other: 3.4 and 3.5.
fn bySteps(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    const spaced = try allocator.dupe(u8, text);
    defer allocator.free(spaced);
    std.mem.replaceScalar(u8, spaced, '+', ' ');
    const bytes = try url.percent_encoding.percentDecode(allocator, spaced);
    defer allocator.free(bytes);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    // Of an ill-formed sequence each maximal part of a well-formed one is one U+FFFD, which is what the standard library writes.
    try out.print(allocator, "{f}", .{std.unicode.fmtUtf8(bytes)});
    return out.toOwnedSlice(allocator);
}

test "each name and value is what replacing, percent-decoding and UTF-8 decoding make of it, over generated texts" {
    const words = [_][]const u8{ "a", "bc", "%20", "%2B", "+", "%", "%4", "%zz", "%C3%A9", "%c3", "%A9", "\u{e9}", "\u{65e5}", "%F0%9F%92%A9", "%F0%9F", "%ED%A0%80", "%00", "%EF%BB%BF", "?", "/", "%25", "%2" };
    var generator: std.Random.DefaultPrng = .init(829);
    const random = generator.random();
    var name: std.ArrayList(u8) = .empty;
    defer name.deinit(testing.allocator);
    var value: std.ArrayList(u8) = .empty;
    defer value.deinit(testing.allocator);
    for (0..3_000) |_| {
        for ([_]*std.ArrayList(u8){ &name, &value }) |text| {
            text.clearRetainingCapacity();
            for (0..random.uintLessThan(usize, 5)) |_| try text.appendSlice(testing.allocator, words[random.uintLessThan(usize, words.len)]);
        }
        const input = try std.mem.concat(testing.allocator, u8, &.{ "&&first=1&", name.items, "=", value.items, "&last" });
        defer testing.allocator.free(input);
        errdefer std.debug.print("of '{s}'\n", .{input});
        var params = try Params.initFromString(testing.allocator, input);
        defer params.deinit();
        try testing.expectEqual(@as(usize, 3), params.size());
        const pair = params.list.toSlice()[1];
        const want_name = try bySteps(testing.allocator, name.items);
        defer testing.allocator.free(want_name);
        const want_value = try bySteps(testing.allocator, value.items);
        defer testing.allocator.free(want_value);
        try testing.expectEqualStrings(want_name, pair.name);
        try testing.expectEqualStrings(want_value, pair.value);
        try testing.expectEqualStrings("last", params.list.toSlice()[2].name);
        try testing.expectEqualStrings("", params.list.toSlice()[2].value);
    }
}

fn parseAll(allocator: std.mem.Allocator, input: []const u8) !void {
    var params = try Params.initFromString(allocator, input);
    params.deinit();
}

test "memory that fails leaves nothing behind" {
    // More pairs than a list holds in itself.
    try testing.checkAllAllocationFailures(testing.allocator, parseAll, .{"a=1&b=%20&c=%FF&d+=x&e=5&f=6"});
}
