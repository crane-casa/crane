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
        try parser.parseAgainst(&record, .{ .allocator = counting.allocator() }, of[0], of[1]);
        defer record.deinit();
        try testing.expectEqualStrings(of[2], record.text);
        try testing.expectEqual(1, counting.allocations);
        try testing.expectEqual(0, counting.deallocations);
    }
}

test "the text of a URL stands in the room that its holder has for it, if it is no longer, and what the setters make of it does not" {
    for (resolved) |of| {
        const url_text = of[2];
        errdefer std.debug.print("'{s}' against '{s}'\n", .{ of[0], of[1] });
        // Of one byte too few, just enough, and more: what is behind it stays.
        for ([_]usize{ url_text.len - 1, url_text.len, url_text.len + 7 }) |size| {
            var counting = testing.FailingAllocator.init(testing.allocator, .{});
            var bytes: [64]u8 = @splat('-');
            const room = bytes[0..size];
            var record: URLRecord = undefined;
            try parser.parseAgainst(&record, .{ .allocator = counting.allocator(), .room = room }, of[0], of[1]);
            defer record.deinit();
            try testing.expectEqualStrings(url_text, record.text);
            const fits = size >= url_text.len;
            try testing.expectEqual(@intFromBool(!fits), counting.allocations);
            try testing.expectEqual(fits, record.text.ptr == room.ptr);
            try testing.expect(std.mem.allEqual(u8, bytes[if (fits) url_text.len else 0..], '-'));
            // Its other texts are stretches of it, and a copy is made of its pieces.
            if (record.host) |host| if (host == .domain) try testing.expect(record.at.get(record.text, .hostname).ptr == host.domain.ptr);
            try record.setFragment("a fragment that is longer than the room is, whatever the URL was before");
            try testing.expect(record.owns_text and std.mem.endsWith(u8, record.text, "#a fragment that is longer than the room is, whatever the URL was before"));
            try record.setFragment(null);
            try testing.expect(record.text.ptr != room.ptr);
            try testing.expectEqual(1, counting.allocations - counting.deallocations);
        }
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

/// A URL, what its part is set to, and the URL then.
const set_parts = [_]struct { []const u8, parser.SetPart, []const u8, []const u8 }{
    .{ "https://example.test/a/b?q#f", .path, "/c/d", "https://example.test/c/d?q#f" },
    .{ "https://example.test/a/b?q#f", .path, "c/../d/", "https://example.test/d/?q#f" },
    .{ "https://example.test/a/b?q#f", .path, "", "https://example.test/?q#f" },
    .{ "http://u:p@example.test:81/a/b", .path, "/x//y", "http://u:p@example.test:81/x//y" },
    .{ "https://example.test/a/b?q#f", .query, "x=1&y=2", "https://example.test/a/b?x=1&y=2#f" },
    .{ "https://example.test/", .query, "", "https://example.test/?" },
    .{ "https://example.test/a/b?q#f", .fragment, "top", "https://example.test/a/b?q#top" },
    .{ "https://example.test/a/b", .fragment, "", "https://example.test/a/b#" },
    .{ "data:text/plain,x?y", .fragment, "top", "data:text/plain,x?y#top" },
    .{ "foo:/a/b", .fragment, "top", "foo:/a/b#top" },
};

test "a URL's path, query and fragment are set in one new block, whose URL is written once" {
    for (set_parts) |of| {
        errdefer std.debug.print("{t} of '{s}' set to '{s}'\n", .{ of[1], of[0], of[2] });
        var counting = testing.FailingAllocator.init(testing.allocator, .{});
        var record = try parser.parse(counting.allocator(), of[0], null);
        defer record.deinit();
        const before = counting.allocations;
        switch (of[1]) {
            inline else => |part| try parser.setPart(&record, part, of[2]),
        }
        try testing.expectEqualStrings(of[3], record.text);
        try testing.expectEqual(before + 1, counting.allocations);
        try testing.expectEqual(1, counting.allocations - counting.deallocations);
        var again = try parser.parse(testing.allocator, of[3], null);
        defer again.deinit();
        try testing.expect(record.same(&again));
    }
}

test "a part that memory fails for leaves the URL as it was" {
    for (set_parts) |of| for (0..8) |fail| {
        errdefer std.debug.print("{t} of '{s}' set to '{s}', allocation {d}\n", .{ of[1], of[0], of[2], fail });
        var failing = testing.FailingAllocator.init(testing.allocator, .{});
        var record = try parser.parse(failing.allocator(), of[0], null);
        defer record.deinit();
        failing.fail_index = failing.alloc_index + fail;
        const set = switch (of[1]) {
            inline else => |part| parser.setPart(&record, part, of[2]),
        };
        if (set) |_| try testing.expectEqualStrings(of[3], record.text) else |err| {
            try testing.expectEqual(error.OutOfMemory, err);
            try testing.expectEqualStrings(of[0], record.text);
        }
    };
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
