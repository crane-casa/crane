//! Lane bst598 (GitHub #1228): how much of a response the scan for its meta charset reads, and that its answer is the same however it is cut.
//!
//! Where no byte order mark and no header say the encoding, the scan reads the response as windows-1252 until it has its answer: the tags of the
//! head, or 1,024 characters (html/syntax/charset/ of the web platform tests; maj4_meta_charset_scan_test.zig holds the answers). It decoded all of
//! what it was given first, one character at a time, so a page of a megabyte whose first tag names its encoding cost ten times what it takes to
//! parse. Chrome's decodes a piece as it comes and stops in it (Blink's HTMLMetaCharsetParser::CheckForMetaCharset).
//!
//! Held here: the scan decodes a few kilobytes more than what it needs at most, and gives one answer for a page in one piece, in two, cut at each
//! place that may matter, byte by byte, and in pieces of any size.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const html_core = @import("html_core");

const scan = html_core.parser.meta_charset_scan;
const sniffing = html_core.parser.encoding_sniffing;

const meta = "<meta charset=\"windows-1251\">";

/// `parts` one after another, each padded with `fill` up to where the next one begins.
const Part = struct { at: usize, text: []const u8, fill: u8 = '\n' };

fn pageOf(parts: []const Part, len: usize) ![]u8 {
    const page = try testing.allocator.alloc(u8, len);
    var end: usize = 0;
    var fill: u8 = '\n';
    for (parts) |part| {
        std.debug.assert(part.at >= end and part.at + part.text.len <= len);
        @memset(page[end..part.at], fill);
        @memcpy(page[part.at..][0..part.text.len], part.text);
        end = part.at + part.text.len;
        fill = part.fill;
    }
    @memset(page[end..], fill);
    return page;
}

fn nameOf(outcome: scan.Outcome) []const u8 {
    return switch (outcome) {
        .found => |encoding| sniffing.canonicalName(encoding),
        .none => "none",
        .need_more => "more",
    };
}

/// What a scan says of `bytes`, cut at each of `cuts`.
fn answerOf(bytes: []const u8, cuts: []const usize) ![]const u8 {
    const scanner = try scan.Scanner.create(testing.allocator);
    defer scanner.destroy();
    var from: usize = 0;
    var outcome: scan.Outcome = .need_more;
    for (cuts) |cut| {
        outcome = try scanner.feed(bytes[from..cut], false);
        from = cut;
    }
    outcome = try scanner.feed(bytes[from..], true);
    return nameOf(outcome);
}

fn expectAnswer(want: []const u8, bytes: []const u8, cuts: []const usize) !void {
    const got = try answerOf(bytes, cuts);
    if (!std.mem.eql(u8, got, want)) std.debug.print("a page of {d} bytes cut at {any}: {s}\n", .{ bytes.len, cuts, got });
    try testing.expectEqualStrings(want, got);
}

test "the scan decodes the start of a long response, not all of it" {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    for ([_]struct { start: []const u8, want: []const u8 }{
        .{ .start = "<!doctype html><head>" ++ meta ++ "<body>", .want = "windows-1251" },
        // No meta: the head has ended, and 1,024 characters are read.
        .{ .start = "<!doctype html><head></head><body><p>", .want = "none" },
        .{ .start = "<!doctype html>\n<!-- a comment -->\n<div>", .want = "none" },
    }) |case| {
        const page = try pageOf(&.{.{ .at = 0, .text = case.start, .fill = 'x' }}, 1 << 20);
        defer testing.allocator.free(page);
        const scanner = try scan.Scanner.create(testing.allocator);
        defer scanner.destroy();
        try testing.expectEqualStrings(case.want, nameOf(try scanner.feed(page, true)));
        if (scanner.decoded > 8192) std.debug.print("{d} bytes decoded for \"{s}\"\n", .{ scanner.decoded, case.start });
        try testing.expect(scanner.decoded <= 8192);
    }
}

test "the scan's answer is the same however the response is cut" {
    // What is read may end anywhere: in the tag of the meta and in a value of it, in the tag before it, in a comment, a title or a style, in a
    // character reference and between the bytes of a character; around the first 1,024 characters, and where a piece that the scan takes ends.
    const cases = [_]struct { parts: []const Part, len: usize, want: []const u8 }{
        .{ .parts = &.{.{ .at = 0, .text = "<!doctype html><head>" ++ meta ++ "<body>" }}, .len = 3000, .want = "windows-1251" },
        .{ .parts = &.{ .{ .at = 0, .text = "<!doctype html><head></head>" }, .{ .at = 1010, .text = meta } }, .len = 1300, .want = "windows-1251" },
        .{ .parts = &.{ .{ .at = 0, .text = "<!doctype html><head></head>" }, .{ .at = 1016, .text = "</b>" }, .{ .at = 1024, .text = meta } }, .len = 1300, .want = "none" },
        .{ .parts = &.{ .{ .at = 0, .text = "<head><style>", .fill = 'x' }, .{ .at = 2030, .text = "</style>" ++ meta } }, .len = 2300, .want = "windows-1251" },
        .{ .parts = &.{ .{ .at = 0, .text = "<head><style>", .fill = 'x' }, .{ .at = 4070, .text = "</style>" ++ meta } }, .len = 4400, .want = "windows-1251" },
        .{ .parts = &.{ .{ .at = 0, .text = "<head><!--", .fill = '-' }, .{ .at = 2040, .text = "><title>" ++ meta ++ "</title><meta charset=\"&#119;indows-1251\">" } }, .len = 2300, .want = "windows-1251" },
        .{ .parts = &.{ .{ .at = 0, .text = "<head><title>", .fill = 0xE9 }, .{ .at = 4090, .text = "\xC3\xA9</title><meta http-equiv=content-type content=\"text/html; charset=windows-1251\">" } }, .len = 4400, .want = "windows-1251" },
        .{ .parts = &.{ .{ .at = 0, .text = "<head><script>", .fill = '<' }, .{ .at = 2044, .text = "</script" }, .{ .at = 2060, .text = ">" }, .{ .at = 2100, .text = "<body>" ++ meta } }, .len = 2400, .want = "none" },
    };
    var prng = std.Random.DefaultPrng.init(testing.random_seed);
    const random = prng.random();
    for (cases) |case| {
        const page = try pageOf(case.parts, case.len);
        defer testing.allocator.free(page);
        try expectAnswer(case.want, page, &.{});
        for (case.parts) |part| for (part.at -| 3..@min(part.at + part.text.len + 3, page.len)) |cut| try expectAnswer(case.want, page, &.{cut});
        for ([_]usize{ 1024, 2048, 4096 }) |edge| for (edge - 3..edge + 4) |cut| if (cut < page.len) try expectAnswer(case.want, page, &.{cut});
        // Byte by byte, and in pieces of any size.
        const cuts = try testing.allocator.alloc(usize, page.len);
        defer testing.allocator.free(cuts);
        for (cuts, 0..) |*cut, i| cut.* = i;
        try expectAnswer(case.want, page, cuts);
        for (0..20) |_| {
            const count = 1 + random.uintLessThan(usize, 12);
            for (cuts[0..count]) |*cut| cut.* = random.uintLessThan(usize, page.len);
            std.mem.sortUnstable(usize, cuts[0..count], {}, std.sort.asc(usize));
            try expectAnswer(case.want, page, cuts[0..count]);
        }
    }
}
