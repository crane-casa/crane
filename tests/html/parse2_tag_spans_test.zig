//! parse2 round 3 (GitHub #651): a tag the tokenizer takes whole lends its name and its
//! attributes from where they already are - the input, or for a tag name every engine knows
//! the interned name - with no copy, and copies them once when they cannot stay there: a
//! script-created parser's input moves when document.write() inserts, and an upper-case name
//! is lowered (HTML 13.2.5.8 "tag name state", 13.2.5.33 "attribute name state").
//!
//! What the token says is held to the per-character state machine by
//! parse2_tokenizer_bulk_test.zig, on html5lib's inputs, block boundaries and a fuzzer.

const std = @import("std");
const testing = std.testing;

const html = @import("html");
const parser = html.parser;
const Tokenizer = parser.Tokenizer;
const InputStreamManager = parser.document_write.InputStreamManager;

fn within(outer: []const u8, inner: []const u8) bool {
    const start = @intFromPtr(outer.ptr);
    const at = @intFromPtr(inner.ptr);
    return at >= start and at + inner.len <= start + outer.len;
}

fn expectTag(tag: *const parser.TagToken, name: []const u8, attributes: []const [2][]const u8) !void {
    try testing.expectEqualStrings(name, tag.getTagName());
    try testing.expectEqual(attributes.len, tag.attributes.len);
    for (attributes, tag.attributes.toSlice()) |expected, attribute| {
        try testing.expectEqualStrings(expected[0], attribute.getName());
        try testing.expectEqualStrings(expected[1], attribute.getValue());
    }
}

test "parse2: a whole tag of a fixed input lends its attributes and an unknown name from the input" {
    const input = "<div class=\"post one\" id='p1' data-n=3 hidden><x-card title=\"\u{2014} t\"/></x-card></div >";
    var tokenizer = Tokenizer.init(testing.allocator, input);
    defer tokenizer.deinit();

    const div = (try tokenizer.nextToken()).?.start_tag;
    try expectTag(div, "div", &.{ .{ "class", "post one" }, .{ "id", "p1" }, .{ "data-n", "3" }, .{ "hidden", "" } });
    for (div.attributes.toSlice()) |attribute| {
        try testing.expect(within(input, attribute.getName()));
        try testing.expect(attribute.getValue().len == 0 or within(input, attribute.getValue()));
    }
    const card = (try tokenizer.nextToken()).?.start_tag;
    try expectTag(card, "x-card", &.{.{ "title", "\u{2014} t" }});
    try testing.expect(card.self_closing);
    try testing.expect(within(input, card.getTagName()));
    try testing.expect(within(input, card.attributes.toSlice()[0].getValue()));
    const card_end = (try tokenizer.nextToken()).?.end_tag;
    try expectTag(card_end, "x-card", &.{});
    try testing.expect(!card_end.self_closing);
    try expectTag((try tokenizer.nextToken()).?.end_tag, "div", &.{});
    try testing.expect(try tokenizer.nextToken() == null);
}

test "parse2: a whole tag of a script-created parser owns its attributes when the input moves" {
    const allocator = testing.allocator;
    var stream = try InputStreamManager.init(allocator, "");
    defer stream.deinit();
    stream.complete = false;
    stream.insertion_point = 0;
    var tokenizer = Tokenizer.initWithStreamManager(allocator, &stream);
    defer tokenizer.deinit();
    stream.attach(&tokenizer);
    try stream.insert("<x-a id=\"first\" class='two words'>");
    const tag = (try tokenizer.nextToken()).?.start_tag;
    try expectTag(tag, "x-a", &.{ .{ "id", "first" }, .{ "class", "two words" } });
    for (tag.attributes.toSlice()) |attribute| {
        try testing.expect(!within(tokenizer.input.data, attribute.getName()));
        try testing.expect(!within(tokenizer.input.data, attribute.getValue()));
    }
    try testing.expect(!within(tokenizer.input.data, tag.getTagName()));
    // document.write() while the tree builder still holds the tag: the stream's buffer grows
    // (and moves), and the token still says what it said.
    const more: [4096]u8 = @splat('x');
    try stream.insert(&more);
    try expectTag(tag, "x-a", &.{ .{ "id", "first" }, .{ "class", "two words" } });
}

test "parse2: upper-case names are lowered, duplicates dropped, and a long attribute list kept in order" {
    const allocator = testing.allocator;
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(allocator);
    try input.appendSlice(allocator, "<DIV Class=A id=b CLASS=c><X-Card viewBox='0 0 1 1'></X-CARD><BlockQuote><p");
    for (0..40) |i| try input.print(allocator, " a{d}=\"v{d}\"", .{ i, i });
    try input.appendSlice(allocator, " a3=dup>");
    const original = try allocator.dupe(u8, input.items);
    defer allocator.free(original);
    var tokenizer = Tokenizer.init(allocator, input.items);
    defer tokenizer.deinit();

    const div = (try tokenizer.nextToken()).?.start_tag;
    try expectTag(div, "div", &.{ .{ "class", "A" }, .{ "id", "b" } });
    try testing.expect(div.had_duplicate_attribute);
    try expectTag((try tokenizer.nextToken()).?.start_tag, "x-card", &.{.{ "viewbox", "0 0 1 1" }});
    try expectTag((try tokenizer.nextToken()).?.end_tag, "x-card", &.{});
    try expectTag((try tokenizer.nextToken()).?.start_tag, "blockquote", &.{});
    const p = (try tokenizer.nextToken()).?.start_tag;
    try testing.expectEqual(@as(usize, 40), p.attributes.len);
    try testing.expect(p.had_duplicate_attribute);
    for (p.attributes.toSlice(), 0..) |attribute, i| {
        var buffer: [8]u8 = undefined;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&buffer, "a{d}", .{i}), attribute.getName());
        try testing.expectEqualStrings(try std.fmt.bufPrint(&buffer, "v{d}", .{i}), attribute.getValue());
    }
    // The input is the caller's: lowering a name never writes into it.
    try testing.expectEqualStrings(original, input.items);
}

test "parse2: a copy of a lent tag owns its bytes" {
    const allocator = testing.allocator;
    const input = try allocator.dupe(u8, "<a href=\"/post/1\" title='A &amp; B'><x-y data-k=v>");
    var first: parser.TagToken = undefined;
    var second: parser.TagToken = undefined;
    {
        defer allocator.free(input);
        var tokenizer = Tokenizer.init(allocator, input);
        defer tokenizer.deinit();
        first = try (try tokenizer.nextToken()).?.start_tag.clone(allocator);
        errdefer first.deinit();
        second = try (try tokenizer.nextToken()).?.start_tag.clone(allocator);
        // The input's bytes gone, as when its parse ends before the copy's owner does.
        @memset(input, 0xAA);
    }
    defer first.deinit();
    defer second.deinit();
    try expectTag(&first, "a", &.{ .{ "href", "/post/1" }, .{ "title", "A & B" } });
    try expectTag(&second, "x-y", &.{.{ "data-k", "v" }});
}
