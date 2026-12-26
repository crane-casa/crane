//! A tool's answer is its text, and that is the whole of it (GitHub #1800). MCP lets a client show either part of an answer that has
//! `structuredContent` too, and Claude Code shows its model that part alone: of `get_page_markdown` it saw five figures and no Markdown, and of
//! `wait_for_event` neither that a dialog was open nor what the page had done meanwhile. So that part comes with
//! `--experimentalStructuredContent` alone, as for the tools that Crane has from chrome-devtools-mcp, or where it says the same as the text,
//! record by record: `list_page_links`, and `list_downloads` (cmds1_mcp_downloads_test.zig compares its two parts).

const std = @import("std");
const testing = std.testing;
const Harness = @import("mcp1_harness.zig").Harness;

/// Crane's own tools, and what each is asked.
const own = [_][2][]const u8{
    .{ "get_page_markdown", "{\"pageId\":1}" },
    .{ "list_page_links", "{\"pageId\":1}" },
    .{ "list_downloads", "{}" },
    .{ "wait_for_event", "{\"pageId\":1,\"events\":[{\"type\":\"console\"}],\"timeout\":1}" },
};

/// The tools whose answers have two parts that say the same.
const in_both = [_][]const u8{ "list_page_links", "list_downloads" };

fn isInBoth(name: []const u8) bool {
    for (in_both) |one| if (std.mem.eql(u8, one, name)) return true;
    return false;
}

const page = "data:text/html,<title>told</title><main><h1>Whole</h1><p>The%20text%20of%20the%20page.</p><a href='https://e.test/x'>a link</a></main>";
const markdown = "# Whole\n\nThe text of the page.\n\n[a link](https://e.test/x)\n";

fn call(h: *Harness, name: []const u8, arguments: []const u8) !std.json.ObjectMap {
    const answer = try h.send("tools/call", try std.fmt.allocPrint(h.arena.allocator(), "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ name, arguments }));
    errdefer std.debug.print("{s} {s}\n", .{ name, arguments });
    return (answer.object.get("result") orelse return error.NoResult).object;
}

fn textOf(result: std.json.ObjectMap) []const u8 {
    return result.get("content").?.array.items[0].object.get("text").?.string;
}

/// The object `name` of `result`.
fn member(result: std.json.ObjectMap, name: []const u8) !std.json.ObjectMap {
    return (result.get(name) orelse {
        std.debug.print("the answer has no {s}\n", .{name});
        return error.NoSuchMember;
    }).object;
}

/// Something of each required kind, so that a tool that is new one day is asked as well: what it makes of it is its own.
fn anyArguments(h: *Harness, definition: std.json.ObjectMap) ![]const u8 {
    const a = h.arena.allocator();
    const schema = definition.get("inputSchema").?.object;
    const properties = if (schema.get("properties")) |its| its.object else return "{}";
    var arguments: std.json.ObjectMap = .empty;
    if (properties.get("timeout") != null) try arguments.put(a, "timeout", .{ .integer = 1 });
    if (schema.get("required")) |required| for (required.array.items) |name| {
        const property = properties.get(name.string).?.object;
        const kind = if (property.get("type")) |its| its.string else "string";
        try arguments.put(a, name.string, if (property.get("enum")) |values|
            values.array.items[0]
        else if (std.mem.eql(u8, kind, "integer") or std.mem.eql(u8, kind, "number"))
            .{ .integer = 1 }
        else if (std.mem.eql(u8, kind, "boolean"))
            .{ .bool = false }
        else if (std.mem.eql(u8, kind, "array"))
            .{ .array = .init(a) }
        else if (std.mem.eql(u8, kind, "object"))
            .{ .object = .empty }
        else
            .{ .string = "x" });
    };
    return std.json.Stringify.valueAlloc(a, std.json.Value{ .object = arguments }, .{});
}

test "no tool sends a second part, or says that it will, where nobody asked for it, but those of which it is compared" {
    for ([_]bool{ false, true }) |slim| {
        var h: Harness = .{ .options = .{
            .slim = slim,
            .memory_debugging = true,
            .category_network_mocks = true,
            .category_experimental_third_party = true,
            .experimental_vision = true,
            .category_webauthn = true,
        } };
        try h.start();
        defer h.stop();
        var asked: usize = 0;
        for (try h.listed()) |definition| {
            const name = definition.object.get("name").?.string;
            errdefer std.debug.print("{s}\n", .{name});
            try testing.expectEqual(isInBoth(name), definition.object.get("outputSchema") != null);
            const arguments = for (own) |one| {
                if (std.mem.eql(u8, one[0], name)) break one[1];
            } else try anyArguments(&h, definition.object);
            const result = try call(&h, name, arguments);
            try testing.expectEqual(isInBoth(name), result.get("structuredContent") != null);
            try testing.expect(result.get("content").?.array.items.len != 0);
            asked += 1;
        }
        const fewest: usize = if (slim) 3 else 40;
        errdefer std.debug.print("{d} tools\n", .{asked});
        try testing.expect(asked >= fewest);
    }
}

test "the two parts of list_page_links say the same, record by record, of a page that is cut short too" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    const a = h.arena.allocator();
    _ = try h.tool("navigate_page", "{\"pageId\":1,\"url\":\"data:text/html,<html lang=de><link rel=canonical href=https://e.test/whole><meta name=robots content=noindex><nav><a href=https://e.test/1>one</a></nav><a href=https://e.test/2 rel=nofollow hreflang=fr>two</a><a href=https://e.test/3 hidden>three</a>\"}");
    // The page's record and the first link's, and not the second one's.
    const whole = textOf(try call(&h, "list_page_links", "{\"pageId\":1}"));
    const second = std.mem.indexOfScalarPos(u8, whole, std.mem.indexOfScalar(u8, whole, '\n').? + 1, '\n').? + 1;
    for ([_][]const u8{ "{\"pageId\":1}", try std.fmt.allocPrint(a, "{{\"pageId\":1,\"maxBytes\":{d}}}", .{second + 5}) }, [_]bool{ false, true }) |arguments, cut| {
        const result = try call(&h, "list_page_links", arguments);
        errdefer std.debug.print("{s}\n", .{textOf(result)});
        const structured = try member(result, "structuredContent");
        const links = structured.get("links").?.array.items;
        var told: usize = 0;
        var is_cut = false;
        var lines = std.mem.tokenizeScalar(u8, textOf(result), '\n');
        while (lines.next()) |line| {
            if (std.mem.eql(u8, line, "[truncated]")) {
                is_cut = true;
                continue;
            }
            const record = (try std.json.parseFromSliceLeaky(std.json.Value, a, line, .{})).object;
            const same = if (std.mem.eql(u8, record.get("kind").?.string, "page")) structured else links[told].object;
            if (record.get("kind").?.string[0] == 'l') told += 1;
            for (record.keys(), record.values()) |name, value| if (!std.mem.eql(u8, name, "kind")) {
                errdefer std.debug.print("{s}\n", .{name});
                try testing.expectEqualStrings(try std.json.Stringify.valueAlloc(a, value, .{}), try std.json.Stringify.valueAlloc(a, same.get(name).?, .{}));
            };
        }
        try testing.expectEqual(told, links.len);
        try testing.expectEqual(if (cut) @as(usize, 1) else 4, told);
        try testing.expectEqual(cut, is_cut);
        try testing.expectEqual(cut, structured.get("truncated").?.bool);
    }
}

test "the figures of a page's Markdown are in the answer's _meta" {
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    _ = try h.tool("navigate_page", "{\"pageId\":1,\"url\":\"" ++ page ++ "\"}");
    const result = try call(&h, "get_page_markdown", "{\"pageId\":1}");
    try testing.expectEqualStrings(markdown, textOf(result));
    const figures = try member(try member(result, "_meta"), "io.github.crane-casa/page");
    try testing.expectEqualStrings(page, figures.get("url").?.string);
    try testing.expectEqualStrings("told", figures.get("title").?.string);
    try testing.expectEqual(markdown.len, @as(usize, @intCast(figures.get("bytes").?.integer)));
    try testing.expect(!figures.get("truncated").?.bool);
    try testing.expectEqualStrings("content", figures.get("mode").?.string);
}

test "with --experimentalStructuredContent an answer has there too what its text says, and what the tool's outputSchema promises" {
    var h: Harness = .{ .options = .{ .experimental_structured_content = true } };
    try h.start();
    defer h.stop();
    _ = try h.tool("navigate_page", "{\"pageId\":1,\"url\":\"" ++ page ++ "\"}");
    _ = try h.tool("emulate", "{\"pageId\":1,\"userAgent\":\"Told/1\"}");
    for (own) |one| {
        errdefer std.debug.print("{s}\n", .{one[0]});
        const promised = try member((try h.definition(one[0])).?.object, "outputSchema");
        const structured = try member(try call(&h, one[0], one[1]), "structuredContent");
        for (promised.get("required").?.array.items) |name| {
            errdefer std.debug.print("has no {s}\n", .{name.string});
            try testing.expect(structured.get(name.string) != null);
        }
    }
    const read = try member(try call(&h, own[0][0], own[0][1]), "structuredContent");
    try testing.expectEqualStrings(markdown, (read.get("message") orelse return error.NoMarkdown).string);
    try testing.expectEqualStrings("content", read.get("mode").?.string);
    const waited = try member(try call(&h, own[3][0], own[3][1]), "structuredContent");
    try testing.expect(waited.get("event").? == .null);
    try testing.expect(std.mem.indexOf(u8, waited.get("message").?.string, "The page did") != null);
    try testing.expectEqualStrings("Told/1", waited.get("userAgent").?.string);
    // A failure is no such answer: a client may hold the promise against it.
    const failed = try call(&h, own[0][0], "{\"pageId\":1,\"selector\":\"#none\"}");
    try testing.expect(failed.get("isError").?.bool);
    try testing.expect(failed.get("structuredContent") == null);
}
