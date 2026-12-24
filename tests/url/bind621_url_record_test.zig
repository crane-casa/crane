//! Lane bind621 (GitHub #829): a URL record is its serialization and where its components are in it, one block of the heap
//! (src/url/internal/url_record.zig). It was a buffer of some of them, a host of its own, a list of segments and each segment: ten
//! allocations for '../x?y=z' resolved against 'https://example.test/a/b', which every link, image and fetch of a page makes.
const std = @import("std");
const testing = std.testing;
const url = @import("url");
const parser = url.parser.basic_url_parser;
const states = url.parser.parser_state.ParserState;

const kinds = [_][]const u8{
    "https://example.test/a/b",
    "https://user:pw@example.test:8443/one/two?q=1#top",
    "https://:pw@example.test/",
    "http://192.168.0.1/",
    "http://[2001:db8::1]:8080/x/",
    "http://b\u{fc}cher.example/\u{e9}?\u{e9}#\u{e9}",
    "file:///one/two",
    "file://host/C:/x",
    "data:text/plain,hello?q#f",
    "mailto:someone@example.test",
    "foo:/.//p",
    "foo://%41:80/?#",
    "foo:///",
};

test "a URL record is one block of the heap, of every kind of URL and after each change" {
    for (kinds) |input| {
        errdefer std.debug.print("of {s}\n", .{input});
        var counting = testing.FailingAllocator.init(testing.allocator, .{});
        var record = try parser.parse(counting.allocator(), input, null);
        defer record.deinit();
        try testing.expectEqual(@as(usize, 1), counting.allocations - counting.deallocations);
        try record.setQuery("a=b");
        _ = try parser.parseWithStateOverride(counting.allocator(), "end", null, states.fragment, &record);
        try testing.expectEqual(@as(usize, 1), counting.allocations - counting.deallocations);
    }
}

test "a reference is resolved into one block too, and holds nothing of its base URL" {
    for ([_][]const u8{ "", "#f", "?q", "../x?y=z", "/p", "//other.test/", "https://other.test/", "\u{e9}", "a b" }) |input| {
        errdefer std.debug.print("of {s}\n", .{input});
        var counting = testing.FailingAllocator.init(testing.allocator, .{});
        var record = blk: {
            var base = try parser.parse(testing.allocator, "https://user:pw@example.test:8443/a/b?q=1#top", null);
            defer base.deinit();
            break :blk try parser.parse(counting.allocator(), input, &base);
        };
        defer record.deinit();
        try testing.expectEqual(@as(usize, 1), counting.allocations - counting.deallocations);
        // Its base is gone: what it says is its own.
        try testing.expectEqualStrings("https", record.scheme());
        var segments = record.segments();
        var count: usize = 0;
        while (segments.next()) |segment| : (count += 1) try testing.expect(std.mem.indexOfScalar(u8, segment, '/') == null);
        try testing.expect(count != 0);
    }
}

test "a list's segments are read off its text, and the text without the last one is the shortened list's" {
    // What a record answers its path's segments with.
    const Segments = @typeInfo(@TypeOf(url.internal.url_record.URLRecord.segments)).@"fn".return_type.?;
    for ([_]struct { []const u8, []const []const u8 }{
        .{ "", &.{} },
        .{ "/", &.{""} },
        .{ "/a", &.{"a"} },
        .{ "/a/", &.{ "a", "" } },
        .{ "//", &.{ "", "" } },
        .{ "//a//b", &.{ "", "a", "", "b" } },
    }) |row| {
        var list: Segments = .{ .rest = row[0] };
        for (row[1]) |segment| try testing.expectEqualStrings(segment, list.next().?);
        try testing.expect(list.next() == null and list.next() == null);
        var last: Segments = .{ .rest = Segments.withoutLast(row[0]) };
        for (row[1][0..row[1].len -| 1]) |segment| try testing.expectEqualStrings(segment, last.next().?);
        try testing.expect(last.next() == null);
    }
}
