//! Fetch's Content-Type list splitting must preserve the MIME quoted strings.
const std = @import("std");
const fetch = @import("fetch");

fn expectMime(allocator: std.mem.Allocator, values: []const []const u8, essence: []const u8, parameters: []const [2][]const u8) !void {
    var headers = fetch.internal.HeaderList.init(allocator);
    defer headers.deinit();
    for (values) |value| try headers.append("Content-Type", value);
    var mime = (try fetch.internal.mime.extractMimeType(allocator, &headers)) orelse return error.MimeMissing;
    defer mime.deinit();
    const actual_essence = try fetch.internal.mime.essenceBytes(allocator, mime);
    defer allocator.free(actual_essence);
    try std.testing.expectEqualStrings(essence, actual_essence);
    const entries = mime.parameters.entries.items();
    try std.testing.expectEqual(parameters.len, entries.len);
    for (parameters, entries) |expected, actual| {
        const key = try std.unicode.utf16LeToUtf8Alloc(allocator, actual.key);
        defer allocator.free(key);
        const value = try std.unicode.utf16LeToUtf8Alloc(allocator, actual.value);
        defer allocator.free(value);
        try std.testing.expectEqualStrings(expected[0], key);
        try std.testing.expectEqualStrings(expected[1], value);
    }
}

test "extract MIME: quoted commas and semicolons belong to parameter values" {
    try expectMime(std.testing.allocator, &.{"x/x;a=\"a,b;c\";z=x"}, "x/x", &.{ .{ "a", "a,b;c" }, .{ "z", "x" } });
    try expectMime(std.testing.allocator, &.{"x/x;a=\"a\\\"b\\\\c\";z=x"}, "x/x", &.{ .{ "a", "a\"b\\c" }, .{ "z", "x" } });
    try expectMime(std.testing.allocator, &.{"x/x;a=\"abc\\"}, "x/x", &.{.{ "a", "abc\\" }});
}

test "extract MIME: first charset carries only while essence stays the same" {
    try expectMime(std.testing.allocator, &.{"text/html;charset=gbk, text/html;charset=utf-8, text/html;x=y"}, "text/html", &.{ .{ "x", "y" }, .{ "charset", "gbk" } });
    try expectMime(std.testing.allocator, &.{ "text/html;charset=gbk", "x/x", "text/html;x=y" }, "text/html", &.{.{ "x", "y" }});
}

fn allocationTrial(allocator: std.mem.Allocator) !void {
    try expectMime(allocator, &.{"text/html;charset=gbk, text/html;x=y"}, "text/html", &.{ .{ "x", "y" }, .{ "charset", "gbk" } });
}

test "extract MIME releases allocations on every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationTrial, .{});
}

test "get decode split preserves quoted X-Content-Type-Options" {
    var headers = fetch.internal.HeaderList.init(std.testing.allocator);
    defer headers.deinit();
    try headers.append("X-Content-Type-Options", "\"nosniff\"");
    const values = (try headers.getDecodeSplit(std.testing.allocator, "X-Content-Type-Options")).?;
    defer {
        for (values) |value| std.testing.allocator.free(value);
        std.testing.allocator.free(values);
    }
    try std.testing.expectEqual(@as(usize, 1), values.len);
    try std.testing.expectEqualStrings("\"nosniff\"", values[0]);
}

test "the essence that is read off a plain Content-Type is the one that the algorithm extracts" {
    const allocator = std.testing.allocator;
    const mimesniff = @import("mimesniff");
    const Case = struct { values: []const []const u8, plain: bool };
    const cases = [_]Case{
        .{ .values = &.{"text/html"}, .plain = true },
        .{ .values = &.{"text/html; charset=utf-8"}, .plain = true },
        .{ .values = &.{"application/vnd.api+json;charset"}, .plain = true },
        .{ .values = &.{"image/svg+xml;"}, .plain = true },
        .{ .values = &.{"text/x-javascript; a=b; ;"}, .plain = true },
        .{ .values = &.{"Text/HTML"}, .plain = false },
        .{ .values = &.{"text/html ;charset=utf-8"}, .plain = false },
        .{ .values = &.{"text/html;a=\"b;c\""}, .plain = false },
        .{ .values = &.{"text/html, text/css"}, .plain = false },
        .{ .values = &.{ "text/html", "text/css" }, .plain = false },
        .{ .values = &.{"text/html/x"}, .plain = false },
        .{ .values = &.{"*/*"}, .plain = false },
        .{ .values = &.{"/html"}, .plain = false },
        .{ .values = &.{"text/"}, .plain = false },
        .{ .values = &.{"text"}, .plain = false },
        .{ .values = &.{""}, .plain = false },
        .{ .values = &.{}, .plain = false },
    };
    for (cases) |case| {
        errdefer if (case.values.len != 0) std.debug.print("{s}\n", .{case.values[0]});
        var headers = fetch.internal.HeaderList.init(allocator);
        defer headers.deinit();
        try headers.append("X-Other", "a/b");
        for (case.values) |value| try headers.append("Content-Type", value);
        const plain = fetch.internal.mime.plainEssence(&headers);
        try std.testing.expectEqual(case.plain, plain != null);
        const extracted = try fetch.internal.mime.extractMimeEssence(allocator, &headers);
        defer if (extracted) |essence| allocator.free(essence);
        if (plain) |essence| try std.testing.expectEqualStrings(extracted.?, essence);
        var whole = (try fetch.internal.mime.extractMimeType(allocator, &headers)) orelse continue;
        defer whole.deinit();
        const minimized = try mimesniff.minimizeSupportedMimeType(allocator, &whole);
        defer allocator.free(minimized);
        try std.testing.expectEqualStrings(minimized, mimesniff.minimizeEssence(extracted.?));
    }
}
