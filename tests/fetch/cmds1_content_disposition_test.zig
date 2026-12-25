//! RFC 6266's Content-Disposition (fetch.algorithms.content_disposition; GitHub #707). The
//! names are what Chrome for Testing 160.0.8195.19 gives the files, but for what a file
//! system does not take, which is not the field's to say
//! (wpt-results/lanes/cmds1/evidence/downloads/).

const std = @import("std");
const testing = std.testing;
const content_disposition = @import("fetch").algorithms.content_disposition;

const Case = struct { []const u8, bool, ?[]const u8 };

fn expectCases(cases: []const Case) !void {
    for (cases) |case| {
        errdefer std.debug.print("of {s}\n", .{case[0]});
        var parsed = try content_disposition.parse(testing.allocator, case[0]);
        defer parsed.deinit(testing.allocator);
        try testing.expectEqual(case[1], parsed.attachment);
        if (case[2]) |name| try testing.expectEqualStrings(name, parsed.filename orelse return error.NoName) else try testing.expectEqual(null, parsed.filename);
    }
}

test "the plain name of a file" {
    try expectCases(&.{
        .{ "attachment; filename=\"report.pdf\"", true, "report.pdf" },
        .{ "attachment; filename=report.pdf", true, "report.pdf" },
        .{ "attachment;filename=\"a;b=c.txt\";size=3", true, "a;b=c.txt" },
        .{ "attachment ; filename = \"sp.txt\"", true, "sp.txt" },
        .{ "ATTACHMENT; FILENAME=\"case.txt\"", true, "case.txt" },
        .{ "attachment; filename=\"a \\\"b\\\" c.txt\"", true, "a \"b\" c.txt" },
        .{ "attachment; filename=\"one.txt\"; filename=\"two.txt\"", true, "one.txt" },
        .{ "attachment; x-filename=no.txt; filename=yes.txt", true, "yes.txt" },
        .{ "attachment", true, null },
        .{ "attachment; filename=\"\"", true, null },
        // In UTF-8, and in what came before it.
        .{ "attachment; filename=\"caf\u{e9}.txt\"", true, "caf\u{e9}.txt" },
        .{ "attachment; filename=\"caf\xe9.txt\"", true, "caf\u{e9}.txt" },
        // Percent-encoded, which no server says that it does, and as a mail program would.
        .{ "attachment; filename=\"my%20report.pdf\"", true, "my report.pdf" },
        .{ "attachment; filename=\"100%.txt\"", true, "100%.txt" },
        .{ "attachment; filename=\"%ff.txt\"", true, "%ff.txt" },
        .{ "attachment; filename=\"=?UTF-8?B?w6kudHh0?=\"", true, "\u{e9}.txt" },
        .{ "attachment; filename=\"=?iso-8859-1?Q?=E9_100%.txt?=\"", true, "\u{e9} 100%.txt" },
        .{ "attachment; filename=\"=?UTF-8?X?a?=\"", true, "=?UTF-8?X?a?=" },
    });
}

test "the name with its charset, which comes before the plain one" {
    try expectCases(&.{
        .{ "attachment; filename*=UTF-8''my%20report.pdf", true, "my report.pdf" },
        .{ "attachment; filename=\"plain.pdf\"; filename*=UTF-8''%e2%82%ac%20rates.pdf", true, "\u{20ac} rates.pdf" },
        .{ "attachment; filename*=UTF-8''second.pdf; filename=first.pdf", true, "second.pdf" },
        .{ "attachment; filename*=utf-8'en'a.txt", true, "a.txt" },
        .{ "attachment; filename*=ISO-8859-1''na%EFve.txt", true, "na\u{ef}ve.txt" },
    });
}

test "a name with a charset that is malformed gives way to the plain one" {
    try expectCases(&.{
        .{ "attachment; filename*=UTF-8''my%2; filename=fallback.txt", true, "fallback.txt" },
        .{ "attachment; filename*=UTF-8''my%2", true, "my%2" },
        .{ "attachment; filename*=UTF-8''%ff.txt; filename=fallback.txt", true, "fallback.txt" },
        .{ "attachment; filename*=foo''x.txt; filename=fallback.txt", true, "fallback.txt" },
        .{ "attachment; filename*=UTF-8report.txt; filename=fallback.txt", true, "fallback.txt" },
        .{ "attachment; filename*=UTF-8''; filename=fallback.txt", true, "fallback.txt" },
        .{ "attachment; filename*=\"UTF-8''quoted.txt\"; filename=fallback.txt", true, "fallback.txt" },
        .{ "attachment; filename*=UTF-8''\xe9.txt", true, null },
    });
}

test "a field's type, and a field that is none" {
    try expectCases(&.{
        .{ "inline; filename=\"inline.bin\"", false, "inline.bin" },
        .{ "Inline", false, null },
        .{ "foo; filename=\"foo.txt\"", true, "foo.txt" },
        .{ "filename=\"notype.txt\"", false, "notype.txt" },
        .{ "", false, null },
        .{ ";;", false, null },
        .{ "a b; filename=c.txt", false, "c.txt" },
        .{ "attachment; filename=\"unterminated.txt", true, "unterminated.txt" },
        .{ "attachment; filename=\"ends in an escape\\", true, "ends in an escape\\" },
        .{ "attachment; filename", true, null },
        .{ "attachment; filename=", true, null },
        .{ "attachment; ; =x; filename=after.txt", true, "after.txt" },
        .{ "attachment; filename=\"a.txt\" junk; x=y", true, "a.txt" },
    });
}

fn parseWith(allocator: std.mem.Allocator, field: []const u8) !void {
    var parsed = try content_disposition.parse(allocator, field);
    parsed.deinit(allocator);
}

test "a field that memory runs out for" {
    for ([_][]const u8{
        "attachment; filename=\"my%20report.pdf\"; filename*=UTF-8''my%2; x=y",
        "attachment; filename*=UTF-8''%e2%82%ac.pdf; filename=\"=?UTF-8?B?w6kudHh0?=\"",
    }) |field| try testing.checkAllAllocationFailures(testing.allocator, parseWith, .{field});
}
