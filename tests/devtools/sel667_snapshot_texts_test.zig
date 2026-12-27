//! The layout of DOMSnapshot.captureSnapshot against Chrome 160: a row for each text that stands on a line, with its string and a box for each of its
//! pieces (DevTools protocol, LayoutTreeSnapshot and TextBoxSnapshot; GitHub #1191). A client that reads a page by its snapshot had the boxes of the
//! paragraphs, and no line of them.
//!
//! The page is tests/devtools/fixtures/sel667-snapshot-texts.html: words that wrap, spaces that collapse and that do not, line breaks, capitals of the
//! style, generated text, hidden text, soft hyphens, a character of two units, a text in a button, one that is transformed, one that is scrolled, and
//! the page scrolled too. What Chrome for Testing 160.0.8195.19 answers is beside it (the harness, and how to record: cdp2a_trace.zig). A length is
//! compared as whole pixels: Chrome's are multiples of a 64th. The letters are 18 px large for that: they are 16.3 px high
//! above their line and 3.8 px below it, so that Chrome, which counts these two in whole pixels, 16 and 4, and Crane, which has them as they are (GitHub
//! #1664), come to the same whole pixels. At 16 px a text would be 17 px high in Chrome and 17.9 here.

const std = @import("std");
const trace = @import("cdp2a_trace.zig");

const Allocator = std.mem.Allocator;
const Value = std.json.Value;

const steps = [_]trace.Step{
    .{ .label = "size", .method = "Emulation.setDeviceMetricsOverride", .params = "{\"width\":800,\"height\":600,\"deviceScaleFactor\":1,\"mobile\":false}" },
    .{ .label = "capture", .method = "DOMSnapshot.captureSnapshot", .params = "{\"computedStyles\":[\"display\",\"font-size\"],\"includeDOMRects\":true}" },
};

fn listOf(value: ?Value) []const Value {
    const found = value orelse return &.{};
    return if (found == .array) found.array.items else &.{};
}

fn at(value: Value, name: []const u8, index: usize) ?Value {
    const list = listOf(value.object.get(name));
    return if (index < list.len) list[index] else null;
}

fn stringAt(strings: []const Value, value: ?Value) []const u8 {
    const index = value orelse return "?";
    if (index != .integer or index.integer < 0 or index.integer >= strings.len) return "-";
    return strings[@intCast(index.integer)].string;
}

fn lengths(out: *std.ArrayList(u8), arena: Allocator, name: []const u8, value: ?Value) !void {
    try out.print(arena, " | {s}", .{name});
    for (listOf(value)) |length| try out.print(arena, " {d}", .{@round(switch (length) {
        .float => |f| f,
        .integer => |n| @as(f64, @floatFromInt(n)),
        else => return error.NoLength,
    })});
}

/// The answer as a list of lines, for each document: how far it is scrolled and how large it is, then its rows, each with its text boxes under it.
fn rewrite(arena: Allocator, method: []const u8, value: *Value) anyerror!void {
    if (!std.mem.eql(u8, method, "DOMSnapshot.captureSnapshot") or value.* != .object) return;
    const strings = listOf(value.object.get("strings"));
    var out: std.json.Array = .init(arena);
    for (listOf(value.object.get("documents"))) |document| {
        var line: std.ArrayList(u8) = .empty;
        for ([_][]const u8{ "scrollOffsetX", "scrollOffsetY", "contentWidth", "contentHeight" }) |name| {
            const length = document.object.get(name) orelse .null;
            try line.print(arena, "{s} {d} ", .{ name, switch (length) {
                .float => |f| @round(f),
                .integer => |n| @as(f64, @floatFromInt(n)),
                else => std.math.nan(f64),
            } });
        }
        try out.append(.{ .string = line.items });
        const nodes = document.object.get("nodes").?;
        const layout = document.object.get("layout").?;
        const boxes = document.object.get("textBoxes").?;
        for (listOf(layout.object.get("nodeIndex")), 0..) |node, row| {
            line = .empty;
            const name = stringAt(strings, at(nodes, "nodeName", @intCast(node.integer)));
            try line.print(arena, "{s} \"{s}\"", .{ name, stringAt(strings, at(layout, "text", row)) });
            try lengths(&line, arena, "bounds", at(layout, "bounds", row));
            // (A line break has no offset in Chrome, whose layout has it as a text.)
            if (!std.mem.eql(u8, name, "BR")) try lengths(&line, arena, "offset", at(layout, "offsetRects", row));
            try lengths(&line, arena, "client", at(layout, "clientRects", row));
            try lengths(&line, arena, "scroll", at(layout, "scrollRects", row));
            try line.appendSlice(arena, " |");
            for (listOf(at(layout, "styles", row))) |style| try line.print(arena, " {s}", .{stringAt(strings, style)});
            try out.append(.{ .string = line.items });
            for (listOf(boxes.object.get("layoutIndex")), 0..) |of, box| {
                if (of.integer != row) continue;
                line = .empty;
                try line.print(arena, "    {d} {d}", .{ at(boxes, "start", box).?.integer, at(boxes, "length", box).?.integer });
                try lengths(&line, arena, "at", at(boxes, "bounds", box));
                try out.append(.{ .string = line.items });
            }
        }
    }
    value.* = .{ .array = out };
}

test "a snapshot has a row for each text of a page, and a box for each of its pieces on the lines, as in Chrome 160" {
    try trace.run(.{
        .name = "sel667-snapshot-texts",
        .html = @embedFile("fixtures/sel667-snapshot-texts.html"),
        .steps = &steps,
        .events = &.{"DOMSnapshot."},
        .fixture = "sel667-snapshot-texts-chrome160-trace.txt",
        .canon = .{ .rewrite = rewrite },
    });
}
