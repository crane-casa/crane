//! The names that downloads are saved under (html.downloads.file_name; GitHub #707): HTML
//! "get the suggested filename". The names are Chrome for Testing 160.0.8195.19's
//! (wpt-results/lanes/cmds1/evidence/downloads/), but for a path, which is its last
//! segment here (docs/deviations.md).

const std = @import("std");
const testing = std.testing;
const file_name = @import("html").downloads.file_name;

const Case = struct { []const u8, file_name.Saved };

fn expectNames(cases: []const Case) !void {
    for (cases) |case| {
        errdefer std.debug.print("of {any}\n", .{case[1]});
        const name = try file_name.suggested(testing.allocator, case[1]);
        defer testing.allocator.free(name);
        try testing.expectEqualStrings(case[0], name);
    }
}

const site = "https://a.test";

test "a file has the name of the header, then the hyperlink's, then the URL's" {
    try expectNames(&.{
        .{ "report.pdf", .{ .url = site ++ "/x", .content_disposition = "attachment; filename=\"report.pdf\"", .proposed = "mine.txt" } },
        .{ "mine.txt", .{ .url = site ++ "/x", .content_disposition = "attachment", .proposed = "mine.txt" } },
        .{ "mine.txt", .{ .url = site ++ "/text", .mime_type = "text/plain", .proposed = "mine.txt" } },
        .{ "text.txt", .{ .url = site ++ "/text", .mime_type = "text/plain", .proposed = "" } },
        .{ "caf\u{e9}.zip", .{ .url = site ++ "/caf%C3%A9.zip" } },
        .{ "%E9.zip", .{ .url = site ++ "/%E9.zip" } },
        // So does an `inline` one, whoever asks.
        .{ "inline.bin", .{ .url = site ++ "/x", .content_disposition = "inline; filename=inline.bin" } },
        .{ "inline.bin", .{ .url = site ++ "/x", .content_disposition = "inline; filename=inline.bin", .proposed = "mine.txt", .trusted = false } },
        // Another origin's response has not the name that the page gives it, unless it says
        // itself that it is to be saved.
        .{ "x", .{ .url = site ++ "/x", .proposed = "mine.txt", .trusted = false } },
        .{ "mine.txt", .{ .url = site ++ "/x", .content_disposition = "attachment", .proposed = "mine.txt", .trusted = false } },
        .{ "theirs.txt", .{ .url = site ++ "/x", .content_disposition = "attachment; filename=theirs.txt", .proposed = "mine.txt", .trusted = false } },
        // Nothing has a name.
        .{ "download", .{ .url = site ++ "/dir/" } },
        .{ "download", .{ .url = site ++ "/?a=/b" } },
        .{ "download.txt", .{ .url = "data:text/plain,abc/def", .mime_type = "text/plain" } },
        .{ "57c571d6-871a-44d8-bbc1-d40e3cd71f64.txt", .{ .url = "blob:https://a.test/57c571d6-871a-44d8-bbc1-d40e3cd71f64", .mime_type = "text/plain" } },
    });
}

test "a name with no extension has its type's, and so has what a program made" {
    try expectNames(&.{
        .{ "report.csv", .{ .url = site ++ "/report", .mime_type = "text/csv" } },
        .{ "gen.php", .{ .url = site ++ "/gen.php", .mime_type = "application/pdf" } },
        .{ "gen.pdf", .{ .url = site ++ "/gen.php?a=b", .mime_type = "application/pdf" } },
        .{ "gen.jpg", .{ .url = site ++ "/gen.jpg?a=b", .mime_type = "image/jpeg" } },
        .{ "x.exe", .{ .url = site ++ "/x", .mime_type = "text/plain", .proposed = "x.exe" } },
        .{ "plain.txt", .{ .url = site ++ "/x", .mime_type = "text/plain", .proposed = "plain" } },
        .{ "x", .{ .url = site ++ "/x", .mime_type = "application/octet-stream" } },
        .{ "x", .{ .url = site ++ "/x", .mime_type = "application/x-nobody-knows" } },
    });
}

test "a name cannot leave its folder, hide itself, or read as another" {
    try expectNames(&.{
        .{ "passwd", .{ .url = site ++ "/x", .content_disposition = "attachment; filename=\"../../etc/passwd\"" } },
        .{ "file.txt", .{ .url = site ++ "/x", .content_disposition = "attachment; filename=\"C:\\\\dir\\\\file.txt\"" } },
        .{ "passwd", .{ .url = site ++ "/x", .content_disposition = "attachment; filename*=UTF-8''..%2F..%2Fetc%2Fpasswd" } },
        .{ "passwd", .{ .url = site ++ "/..%2F..%2Fetc%2Fpasswd" } },
        .{ "x.txt", .{ .url = site ++ "/x", .proposed = "../up/x.txt" } },
        .{ "download", .{ .url = site ++ "/x", .content_disposition = "attachment; filename=\"..\"" } },
        .{ "download", .{ .url = site ++ "/x", .content_disposition = "attachment; filename=\"/\"" } },
        .{ "bashrc", .{ .url = site ++ "/x", .content_disposition = "attachment; filename=\".bashrc\"" } },
        .{ "trail", .{ .url = site ++ "/x", .content_disposition = "attachment; filename=\" trail. \"" } },
        .{ "a_b_c_.txt", .{ .url = site ++ "/x", .content_disposition = "attachment; filename=\"a:b*c?.txt\"" } },
        // An end of a line, a bell, and a null.
        .{ "ab.txt", .{ .url = site ++ "/x", .content_disposition = "attachment; filename*=UTF-8''a%0A%07%00b.txt" } },
        // The right-to-left override, with which this one reads "invoice-exe.pdf".
        .{ "invoice-fdp.exe", .{ .url = site ++ "/x", .content_disposition = "attachment; filename*=UTF-8''invoice-%E2%80%AEfdp.exe" } },
        .{ "abc.txt", .{ .url = site ++ "/x", .proposed = "\u{2066}a\u{200f}b\u{202c}c\u{feff}.txt" } },
        // Letters that are read from the right stay.
        .{ "\u{5d0}\u{5d1}.txt", .{ .url = site ++ "/x", .proposed = "\u{5d0}\u{5d1}.txt" } },
    });
}

test "a long name is cut before its extension, and at a character" {
    var name: [600]u8 = undefined;
    for (0..300) |i| name[2 * i ..][0..2].* = "\u{e9}".*;
    const given = try std.mem.concat(testing.allocator, u8, &.{ &name, ".tar" });
    defer testing.allocator.free(given);
    const saved = try file_name.suggested(testing.allocator, .{ .url = site ++ "/x", .proposed = given });
    defer testing.allocator.free(saved);
    try testing.expect(saved.len <= 230 and saved.len >= 228);
    try testing.expect(std.mem.endsWith(u8, saved, "\u{e9}.tar"));
    try testing.expect(std.unicode.utf8ValidateSlice(saved));
}

fn nameWith(allocator: std.mem.Allocator, saved: file_name.Saved) !void {
    allocator.free(try file_name.suggested(allocator, saved));
}

test "a name that memory runs out for" {
    for ([_]file_name.Saved{
        .{ .url = site ++ "/x", .content_disposition = "attachment; filename=\"a b\"", .mime_type = "text/csv" },
        .{ .url = site ++ "/gen.php?a=b", .mime_type = "application/pdf" },
        .{ .url = site ++ "/%E9" },
    }) |saved| try testing.checkAllAllocationFailures(testing.allocator, nameWith, .{saved});
}
