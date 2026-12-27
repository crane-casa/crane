//! CSSOM-parsed sheets lose raw text; typed image values retain resource interest.
//! CSS Values 4 section 4.5.4: keep URL ownership and provenance through parsing.
const std = @import("std");
const dom = @import("dom");
const css = dom.style.css;
const resources = dom.style.engine.resource_loading;

const Case = struct { text: []const u8, tag: std.meta.Tag(css.style_values.Value), urls: usize };

fn parsedInterest(a: std.mem.Allocator, input: Case) !void {
    const sheet = try dom.style.SheetRecord.create(a, input.text, .{
        .base_url = "https://sheet.example/base.css",
        .location = "https://sheet.example/base.css",
        .referrer_policy = .origin,
    });
    defer sheet.unref();
    try std.testing.expect(resources.sheetMayHaveResources(sheet));
    const rules = try sheet.rulesWith(.{ .allocator = a });
    try std.testing.expect(sheet.text == null);
    try std.testing.expectEqual(@as(usize, 1), rules.items.len);
    const value = rules.items[0].blockPlace().?.get(.background_image).?.value.value;
    try std.testing.expectEqual(input.tag, std.meta.activeTag(value));
    try std.testing.expectEqual(input.urls, value.resourceUrls().len);
    const serialized = resources.backgroundImageText(value).?;
    for (value.resourceUrls()) |url| {
        try std.testing.expect(url.range.start < url.range.end);
        try std.testing.expect(url.range.end <= serialized.len);
        try std.testing.expectEqualStrings("https://sheet.example/base.css", url.source.?.base_url);
        try std.testing.expectEqualStrings("https://sheet.example/base.css", url.source.?.referrer.?);
        try std.testing.expectEqualStrings("origin", url.source.?.referrer_policy);
    }
    // On 90714 the typed cases reach `Entry.maySay`, by the kind of the value.
    // This is interest discovery, not candidate selection or fetching.
    try std.testing.expect(resources.sheetMayHaveResources(sheet));
}

test "parsed scalar URL retains resource interest" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parsedInterest, .{Case{
        .text = "a { background-image: url(https://img.example/a.png) }",
        .tag = .text,
        .urls = 1,
    }});
}

test "parsed typed background layers retain resource interest" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parsedInterest, .{Case{
        .text = "a { background-image: url(https://img.example/a.png), url(https://img.example/b.png) }",
        .tag = .layers,
        .urls = 2,
    }});
}

test "parsed typed image-set retains resource interest" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parsedInterest, .{Case{
        .text = "a { background-image: image-set(url(https://img.example/a.png) 1x, url(https://img.example/b.png) 2x) }",
        .tag = .image,
        .urls = 2,
    }});
}

test "parsed typed light-dark retains resource interest" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parsedInterest, .{Case{
        .text = "a { background-image: light-dark(url(https://img.example/a.png), url(https://img.example/b.png)) }",
        .tag = .image,
        .urls = 2,
    }});
}

test "parsed resource-free gradients and colors do not establish resource interest" {
    for ([_][]const u8{
        "a { background-image: linear-gradient(red, blue) }",
        "a { color: red; background-image: none }",
    }) |text| try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn exercise(a: std.mem.Allocator, input: []const u8) !void {
            const sheet = try dom.style.SheetRecord.create(a, input, .{});
            defer sheet.unref();
            _ = try sheet.rulesWith(.{ .allocator = a });
            try std.testing.expect(sheet.text == null);
            try std.testing.expect(!resources.sheetMayHaveResources(sheet));
        }
    }.exercise, .{text});
}

test "a sheet's rules say what its text said: a resource is where it is written, in a custom property too, and a var() alone names none" {
    for ([_]struct { bool, []const u8 }{
        .{ true, ":root { --x: url(a.png) }" },
        .{ true, "a { --x: var(--y, url(a.png)) }" },
        .{ true, "a { --x: image-set('a.png' 1x) }" },
        .{ true, "a { background: var(--x, url(a.png)) }" },
        .{ true, "a { cursor: url(a.cur), auto }" },
        .{ true, "a { filter: url(a.svg#f) }" },
        .{ true, "a { fill: url(a.svg#f) red }" },
        .{ true, "a { clip-path: url(a.svg#f) }" },
        .{ true, "a { mask: url(a.svg#f) }" },
        .{ true, "a { offset-path: url(a.svg#f) }" },
        .{ true, "a { content: 'x' url(a.png) }" },
        .{ true, "a { color: red; & b { list-style: url(a.png) } }" },
        .{ true, "@media all { @supports (color: red) { a { --x: url(a.png) } } }" },
        .{ true, "@keyframes k { to { --x: url(a.png) } }" },
        .{ true, "@property --x { syntax: '<image>'; inherits: false; initial-value: url(https://img.example/a.png) }" },
        .{ true, "@property --x { syntax: '*'; inherits: false; initial-value: url(a.png) }" },
        .{ true, "@function --f() { result: url(a.png) }" },
        .{ true, "@function --f() { --x: url(a.png); result: var(--x) }" },
        .{ true, "@function --f(--x: url(a.png)) { result: var(--x) }" },
        .{ true, "@font-face { font-family: f; src: url(a.woff2) }" },
        .{ false, ":root { --x: red; --y: calc(1px + 2px); --z: var(--x) }" },
        .{ false, "a { background: var(--x); margin: calc(2 * var(--y)); width: var(--z, 3px) }" },
        .{ false, "a { background: linear-gradient(var(--x), rgb(1 2 3)); --t: 'url(a.png)' }" },
        .{ false, "@property --x { syntax: '<color>'; inherits: false; initial-value: rgb(1 2 3) }" },
        .{ false, "@function --f(--x: 1px) { result: calc(2 * var(--x)) }" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[1]});
        const sheet = try dom.style.SheetRecord.create(std.testing.allocator, row[1], .{ .base_url = "https://sheet.example/base.css" });
        defer sheet.unref();
        try std.testing.expectEqual(row[0], resources.sheetMayHaveResources(sheet));
        const rules = try sheet.rulesWith(.{ .allocator = std.testing.allocator });
        try std.testing.expect(sheet.text == null and rules.items.len == 1);
        try std.testing.expectEqual(row[0], resources.sheetMayHaveResources(sheet));
        try std.testing.expectEqual(row[0], sheet.mayLoad());
    }
}
