//! Lane bind621 (GitHub #829): what a parse asks the heap for where nobody keeps all that it makes.
//!
//! `new URL('../x?y=z', 'https://example.test/a/b')` made a record of the base URL, a block of the heap, to read it once and free it;
//! `URL.canParse()` made one or two to answer yes; and a script's `src` made one to copy its text out of it.
const std = @import("std");
const testing = std.testing;
const url = @import("url");
const encoding = @import("encoding");
const parser = url.parser.basic_url_parser;
const URLRecord = url.internal.url_record.URLRecord;

/// An input, a base URL as the serializer writes it, and the URL.
const resolved = [_][3][]const u8{
    .{ "../x?y=z", "https://example.test/a/b", "https://example.test/x?y=z" },
    .{ "", "https://example.test/a/b?q#f", "https://example.test/a/b?q" },
    .{ "#g", "https://example.test/a/b?q#f", "https://example.test/a/b?q#g" },
    .{ "?r#g", "https://example.test/a/b?q#f", "https://example.test/a/b?r#g" },
    .{ "c/d/", "http://example.test:8080/a/b", "http://example.test:8080/a/c/d/" },
    .{ "/", "wss://a.test/x/y", "wss://a.test/" },
    .{ "..", "ftp://a.test/x/y/z", "ftp://a.test/x/" },
    .{ "//b.test/c", "https://example.test/", "https://b.test/c" },
    .{ "https://b.test/c?d#e", "https://example.test/", "https://b.test/c?d#e" },
    .{ "a b/%2E%2e/c?\u{e9}", "https://example.test/x/y", "https://example.test/x/c?%C3%A9" },
    .{ "data:text/plain,x", "https://example.test/", "data:text/plain,x" },
};

test "a URL made against a base URL that is given as text is one block of the heap, its own" {
    for (resolved) |of| {
        errdefer std.debug.print("'{s}' against '{s}'\n", .{ of[0], of[1] });
        var counting = testing.FailingAllocator.init(testing.allocator, .{});
        var record: URLRecord = undefined;
        try parser.parseAgainst(&record, counting.allocator(), of[0], of[1]);
        defer record.deinit();
        try testing.expectEqualStrings(of[2], record.text);
        try testing.expectEqual(1, counting.allocations);
        try testing.expectEqual(0, counting.deallocations);
    }
}

test "whether a text is a URL is asked of no memory" {
    var none = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    for (resolved) |of| {
        errdefer std.debug.print("'{s}' against '{s}'\n", .{ of[0], of[1] });
        try testing.expect(try parser.canParse(none.allocator(), of[0], of[1]));
        try testing.expect(try parser.canParse(none.allocator(), of[2], null));
    }
    try testing.expect(!none.has_induced_failure);
    // The others are the state machine's to say.
    for ([_][]const u8{ "https://1.2.3.4/", "https://b\u{fc}cher.test/", "https://a.test/a\tb", "foo:/a/b", "file:///x" }) |text| try testing.expect(try parser.canParse(testing.allocator, text, null));
    for ([_][]const u8{ "", "/x", "https://a b/", "https://a.test:99999/", "https://" }) |text| try testing.expect(!try parser.canParse(testing.allocator, text, null));
    // "If parsedBase is failure, then return failure", whatever the url is.
    try testing.expect(!try parser.canParse(testing.allocator, "https://a.test/", "https://a b/"));
    try testing.expect(!try parser.canParse(testing.allocator, "x", "about:blank"));
}

test "a URL that is wanted as text alone is one block, the text" {
    for (resolved) |of| {
        errdefer std.debug.print("'{s}' against '{s}'\n", .{ of[0], of[1] });
        var base = try parser.parse(testing.allocator, of[1], null);
        defer base.deinit();
        var counting = testing.FailingAllocator.init(testing.allocator, .{});
        const text = try parser.parseToText(counting.allocator(), of[0], &base, encoding.getEncoding("utf-8").?);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(of[2], text);
        // Where a byte has to be encoded a record is made of it first.
        if (std.mem.indexOfScalar(u8, of[2], '%') == null) try testing.expectEqual(1, counting.allocations);
    }
}
