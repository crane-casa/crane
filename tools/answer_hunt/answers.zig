//! The answers of the answer hunt as data: answers.txt says where a server can say something, and `values` what. Each line with a place for a value is as many answers as there are values. An answer is written when it is
//! asked for, for some are megabytes.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

/// What a number, a name or a list may be. Texts as in answers.txt.
pub const values = [_][]const u8{
    "0",                "-1",               "1",          "65535",      "65536",               "2147483647",          "2147483648",           "4294967295",           "4294967296",           "9007199254740993",
    "9223372036854775", "9223372036854776", "9223372036", "9223372037", "9223372036854775807", "9223372036854775808", "18446744073709551615", "18446744073709551616", "-9223372036854775808", "-9223372036854775809",
    "1{400*0}",         "-1{400*0}",        "1e308",      "1e999",      "-1e999",              "1e-999",              "0.5",                  "+5",                   "0x10",                 "NaN",
    "Infinity",         "",                 " ",          "1\\02",      "\\xed\\xa0\\x80",     "\\xff\\xfe",          "\\\"",                 ";;;;",                 ",,,,",                 "{60000*9}",
    "{60000*a}",        "{30000*%ff}",      "{400000*9}",
};

/// What the text of a line is.
pub const Kind = enum { head, script, status, raw, body, coded, socket };

/// How a page meets an answer: hunt.js has a function of each name.
pub const Way = enum { fetch, others, bodies, frame, script, style, links, picture, font, sound, track, coded, xml, events, socket };

pub const Answer = struct {
    kind: Kind,
    ways: []const Way,
    text: []const u8,
    /// Of `values`; null for a text that has no place for one.
    value: ?u8,

    /// What a report calls it.
    pub fn name(self: *const Answer, w: *Io.Writer) Io.Writer.Error!void {
        try w.print("{t} {s}", .{ self.kind, self.text[0..@min(self.text.len, 160)] });
        if (self.value) |value| try w.print(" | {s}", .{values[value]});
    }
};

/// All of `source`, answers.txt. On an error `line` is the number of the line that is wrong.
pub fn read(arena: Allocator, source: []const u8, line: *usize) ![]const Answer {
    var out: std.ArrayList(Answer) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |text| {
        line.* += 1;
        if (text.len == 0 or text[0] == '#') continue;
        var parts = std.mem.splitScalar(u8, text, '\t');
        const kind = std.meta.stringToEnum(Kind, parts.first()) orelse return error.UnknownKind;
        var names = std.mem.splitScalar(u8, parts.next() orelse return error.NoWay, ',');
        var ways: std.ArrayList(Way) = .empty;
        while (names.next()) |one| try ways.append(arena, std.meta.stringToEnum(Way, one) orelse return error.UnknownWay);
        const rest = parts.rest();
        if (rest.len == 0) return error.NoText;
        var void_writer: Io.Writer.Discarding = .init(&.{});
        const has_place = write(&void_writer.writer, rest, "0") catch |err| return if (err == error.BadText) err else error.BadText;
        for (0..if (has_place) values.len else 1) |value| try out.append(arena, .{ .kind = kind, .ways = ways.items, .text = rest, .value = if (has_place) @intCast(value) else null });
    }
    return out.items;
}

/// The bytes of `answer`, as they go over the connection; `key` is the Sec-WebSocket-Key of who asks. With `is_plain` a body is not said to be in a coding, for a page that decodes it itself.
pub fn assemble(arena: Allocator, answer: *const Answer, key: []const u8, is_plain: bool) ![]const u8 {
    const value = if (answer.value) |value| values[value] else "";
    var text: Io.Writer.Allocating = .init(arena);
    _ = try write(&text.writer, answer.text, value);
    const bytes = text.written();
    const page = "<!doctype html><meta charset=utf-8><title>answer</title><p id=a>some text</p>";
    const program = "document.title = 'answer';";
    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    switch (answer.kind) {
        .raw => return bytes,
        .head, .script => |kind| {
            const type_, const body = if (kind == .head) .{ "text/html", page } else .{ "text/javascript", program };
            try w.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\n{s}\r\nConnection: close\r\n\r\n{s}", .{ type_, body.len, bytes, body });
        },
        .status => try w.print("HTTP/1.1 {s}\r\nContent-Type: text/html\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ bytes, page.len, page }),
        .body, .coded => |kind| {
            const space = std.mem.indexOfScalar(u8, bytes, ' ') orelse return error.BadText;
            const body = bytes[space + 1 ..];
            try w.print("HTTP/1.1 200 OK\r\n{s}: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{ if (kind == .body or is_plain) "Content-Type" else "Content-Encoding", bytes[0..space], body.len });
            try w.writeAll(body);
        },
        .socket => {
            var hash: [std.crypto.hash.Sha1.digest_length]u8 = undefined;
            var sha: std.crypto.hash.Sha1 = .init(.{});
            sha.update(key);
            sha.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
            sha.final(&hash);
            try w.print("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {b64}\r\n\r\n", .{&hash});
            try w.writeAll(bytes);
        },
    }
    return out.written();
}

const Error = error{BadText} || Io.Writer.Error;

/// `text` with `value` at its places, by the rules that answers.txt begins with. Whether it has a place for one.
fn write(w: *Io.Writer, text: []const u8, value: []const u8) Error!bool {
    var has_place = false;
    var at: usize = 0;
    while (at < text.len) {
        const rest = text[at..];
        if (std.mem.startsWith(u8, rest, "{N}")) {
            has_place = true;
            // (A value has none itself.)
            _ = try write(w, value, "");
            at += "{N}".len;
        } else if (rest.len >= 4 and rest[0] == '{' and rest[1] == 'n' and rest[3] == '}' and std.mem.indexOfScalar(u8, "248", rest[2]) != null) {
            has_place = true;
            const number = std.fmt.parseInt(i128, value, 10) catch 0x7fff_ffff_ffff_ffff;
            const all: [16]u8 = @bitCast(std.mem.nativeToBig(i128, number));
            try w.writeAll(all[all.len - (rest[2] - '0') ..]);
            at += "{n0}".len;
        } else if (repeated(rest)) |one| {
            var some: [512]u8 = undefined;
            var unit: Io.Writer = .fixed(&some);
            for (0..one.count) |i| {
                if (i == 0 or one.is_numbered) {
                    unit.end = 0;
                    writeBytes(&unit, one.text, if (one.is_numbered) i else null) catch |err| return if (err == error.WriteFailed) error.BadText else err;
                }
                try w.writeAll(unit.buffered());
            }
            at += one.len;
        } else at += try writeByte(w, rest);
    }
    return has_place;
}

const Repeated = struct { count: usize, is_numbered: bool, text: []const u8, len: usize };

/// What stands at the beginning of `text`, where that is `{1000*a}` or `{1000#a#}`.
fn repeated(text: []const u8) ?Repeated {
    if (text[0] != '{') return null;
    const sign = std.mem.indexOfNonePos(u8, text, 1, "0123456789") orelse return null;
    if (sign == 1 or (text[sign] != '*' and text[sign] != '#')) return null;
    var end = sign + 1;
    while (end < text.len and text[end] != '}') end += if (text[end] == '\\') 2 else 1;
    if (end >= text.len) return null;
    return .{ .count = std.fmt.parseInt(usize, text[1..sign], 10) catch return null, .is_numbered = text[sign] == '#', .text = text[sign + 1 .. end], .len = end + 1 };
}

fn writeBytes(w: *Io.Writer, text: []const u8, number: ?usize) Error!void {
    var at: usize = 0;
    while (at < text.len) {
        if (number != null and text[at] == '#') {
            try w.print("{d}", .{number.?});
            at += 1;
        } else at += try writeByte(w, text[at..]);
    }
}

/// The byte that `text` begins with. How long it is there.
fn writeByte(w: *Io.Writer, text: []const u8) Error!usize {
    if (text[0] != '\\') {
        try w.writeByte(text[0]);
        return 1;
    }
    if (text.len < 2) return error.BadText;
    try w.writeByte(switch (text[1]) {
        'r' => '\r',
        'n' => '\n',
        't' => '\t',
        '0' => 0,
        '\\', '}', '"' => |own| own,
        'x' => {
            if (text.len < 4) return error.BadText;
            try w.writeByte(std.fmt.parseInt(u8, text[2..4], 16) catch return error.BadText);
            return 4;
        },
        else => return error.BadText,
    });
    return 2;
}

fn expectWritten(expected: []const u8, text: []const u8, value: []const u8) !void {
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    _ = try write(&out.writer, text, value);
    try testing.expectEqualStrings(expected, out.written());
}

test "a text and its places" {
    try expectWritten("max-age=5, 5", "max-age={N}, {N}", "5");
    try expectWritten("max-age=1000", "max-age={N}", "1{3*0}");
    try expectWritten("a{width:1}", "a{width:{N}}", "1");
    try expectWritten("\r\n\\A\x00{x}", "\\r\\n\\\\\\x41\\0{x}", "");
    try expectWritten("ababab.a0 a1 a2 ", "{3*ab}.{3#a# }", "");
    try expectWritten("{\"a\"},{\"a\"},", "{2*{\"a\"\\},}", "");
    try expectWritten("\x01\x00:\x00\x01\x01\x00", "{n2}:{n4}", "65792");
    try expectWritten("\xff\xff", "{n2}", "-1");
    try testing.expectError(error.BadText, expectWritten("", "\\q", ""));
}

test "every line of the answers can be read and every answer written" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var line: usize = 0;
    const all = read(arena.allocator(), @embedFile("answers.txt"), &line) catch |err| {
        std.debug.print("answers.txt:{d}: {t}\n", .{ line, err });
        return err;
    };
    try testing.expect(all.len > 3000);
    for (all) |*answer| {
        var own: std.heap.ArenaAllocator = .init(testing.allocator);
        defer own.deinit();
        try testing.expect((try assemble(own.allocator(), answer, "dGhlIHNhbXBsZSBub25jZQ==", false)).len != 0);
    }
}

test "a socket is opened with the key of who asks" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const answer: Answer = .{ .kind = .socket, .ways = &.{.socket}, .text = "\\x81\\0", .value = null };
    // (The key and the answer of RFC 6455 1.3.)
    const bytes = try assemble(arena.allocator(), &answer, "dGhlIHNhbXBsZSBub25jZQ==", false);
    try testing.expect(std.mem.indexOf(u8, bytes, "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n") != null);
    try testing.expect(std.mem.endsWith(u8, bytes, "\r\n\r\n\x81\x00"));
}
