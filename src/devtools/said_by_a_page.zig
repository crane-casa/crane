//! What a page's process says to a client goes through the browser's as the text that it is, a message of the DevTools
//! protocol (GitHub #691). The process is not trusted: a text that is no JSON would end the client's connection, and with it
//! every other page's, and one that names another session would speak for another page. So the browser reads each before it
//! goes on (`read`): the whole grammar of RFC 8259, in UTF-8, and in the outermost object the session that the process speaks
//! for, once, and which command it answers or what event it is. What of that a session takes from the process is
//! RemoteRenderer's to say (`pass`).
//!
//! Chrome's browser process writes a renderer's messages anew, from CBOR to JSON, and names the session itself
//! (content/browser/devtools/devtools_session.cc, DispatchProtocolResponseOrNotification, AppendSessionId). WebKit's UI process
//! puts a page's message as a string into one of its own (UIProcess/Inspector/InspectorTargetProxy.cpp). Firefox's parent
//! gets objects and writes the text (devtools/shared/transport/js-window-actor-transport.js).
//!
//! Text is read a vector at a time up to the next byte that means something in it: a snapshot of ten megabytes is
//! nearly all text.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const SessionLink = @import("outbound.zig").SessionLink;

/// The longest message of a session that a page's process says: with its line it has room in one of the channel's.
pub const longest = ipc.most_said - 64;

/// What it says in the place of `message`, which is longer than `longest`: to the command that this answers, that there is no
/// room for it. Null: it is an event, which nobody waits for. OWNED. (Chrome leaves out what does
/// not fit in the 256 MB that it has for a client, who waits for the answer for good: net/server/http_connection.cc,
/// QueuedWriteIOBuffer::Append, read December 27, 2026. Firefox and Safari were not asked.)
pub fn refusalOf(allocator: Allocator, message: []const u8) Allocator.Error!?[]u8 {
    const id = SessionLink.responseId(message) orelse return null;
    const end = message[message.len -| 64..];
    const session = end[std.mem.lastIndexOf(u8, end, ",\"sessionId\":\"") orelse end.len - 1 ..];
    return try std.fmt.allocPrint(allocator, "{{\"id\":{d},\"error\":{{\"code\":-32000,\"message\":\"The answer is too long: {d} MB\"}}{s}", .{ id, message.len >> 20, session });
}

/// What a message is.
pub const Said = union(enum) {
    /// The answer to the command of this number.
    answer: i64,
    /// The event of this name: a part of the text.
    event: []const u8,
    /// An error of no command's: there was no memory for one.
    failure,
};

/// `text` as one message of the session `session_id`: one JSON object and nothing beside it, with `"sessionId":"<session_id>"` in
/// it, or with no such name at all where that is empty (the session of a socket of its own). Null: it is none. OutOfMemory: it
/// stands too deep in itself to say.
pub fn read(allocator: Allocator, text: []const u8, session_id: []const u8) Allocator.Error!?Said {
    var reader: Reader = .{ .text = text, .session_id = session_id };
    defer reader.open.deinit(allocator);
    return reader.message(allocator) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        error.NoMessage => null,
    };
}

const Error = error{ NoMessage, OutOfMemory };

const Reader = struct {
    text: []const u8,
    session_id: []const u8,
    at: usize = 0,
    /// What the value stands in, a bit for each: an object's is set.
    open: std.ArrayListUnmanaged(u64) = .empty,
    depth: usize = 0,
    is_named: bool = false,
    said: ?Said = null,
    is_failure: bool = false,

    fn message(self: *Reader, allocator: Allocator) Error!Said {
        if (self.text.len == 0 or self.text[0] != '{') return error.NoMessage;
        // A value, then what may follow it, until the outermost object has ended.
        while (true) {
            if (try self.value(allocator)) continue;
            while (self.follows()) |goes_on| {
                if (goes_on) break;
            } else |err| return err;
            if (self.depth != 0) continue;
            if (self.at != self.text.len or self.is_named != (self.session_id.len != 0)) return error.NoMessage;
            return self.said orelse if (self.is_failure) .failure else error.NoMessage;
        }
    }

    fn next(self: *Reader) Error!u8 {
        if (self.at == self.text.len) return error.NoMessage;
        defer self.at += 1;
        return self.text[self.at];
    }

    fn peek(self: *const Reader) u8 {
        return if (self.at < self.text.len) self.text[self.at] else 0;
    }

    /// Read a value, or the beginning of one that has others in it: true then, and the next value is in that.
    fn value(self: *Reader, allocator: Allocator) Error!bool {
        switch (try self.next()) {
            '{' => {
                if (self.peek() == '}') {
                    self.at += 1;
                    return false;
                }
                try self.enter(allocator, true);
                try self.name();
                return true;
            },
            '[' => {
                if (self.peek() == ']') {
                    self.at += 1;
                    return false;
                }
                try self.enter(allocator, false);
                return true;
            },
            '"' => _ = try self.string(),
            't' => try self.word("rue"),
            'f' => try self.word("alse"),
            'n' => try self.word("ull"),
            '-', '0'...'9' => try self.number(),
            else => return error.NoMessage,
        }
        return false;
    }

    /// Behind a value: true, another one comes in what this one stands in; false, that has ended, and is itself a value now.
    /// (Where the outermost has ended nobody asks.)
    fn follows(self: *Reader) Error!bool {
        if (self.depth == 0) return true;
        const in_object = self.open.items[(self.depth - 1) / 64] >> @intCast((self.depth - 1) % 64) & 1 == 1;
        switch (try self.next()) {
            ',' => {
                if (in_object) try self.name();
                return true;
            },
            '}' => if (!in_object) return error.NoMessage,
            ']' => if (in_object) return error.NoMessage,
            else => return error.NoMessage,
        }
        self.depth -= 1;
        return false;
    }

    fn enter(self: *Reader, allocator: Allocator, is_object: bool) Error!void {
        const place = self.depth / 64;
        if (place == self.open.items.len) try self.open.append(allocator, 0);
        const bit = @as(u64, 1) << @intCast(self.depth % 64);
        if (is_object) self.open.items[place] |= bit else self.open.items[place] &= ~bit;
        self.depth += 1;
    }

    /// The name of an object's member, and its colon. What the outermost says of the message is read with its value.
    fn name(self: *Reader) Error!void {
        if (try self.next() != '"') return error.NoMessage;
        const its = try self.string();
        if (try self.next() != ':') return error.NoMessage;
        if (self.depth != 1) return;
        // Whoever reads a name with an escape in it reads another one than stands there.
        if (std.mem.indexOfScalar(u8, its, '\\') != null) return error.NoMessage;
        const rest = self.text[self.at..];
        if (std.mem.eql(u8, its, "sessionId")) {
            if (self.is_named or self.session_id.len == 0) return error.NoMessage;
            if (!std.mem.eql(u8, self.session_id, try quoted(rest))) return error.NoMessage;
            self.is_named = true;
        } else if (std.mem.eql(u8, its, "method")) {
            if (self.said != null) return error.NoMessage;
            self.said = .{ .event = try quoted(rest) };
        } else if (std.mem.eql(u8, its, "id")) {
            if (self.said != null) return error.NoMessage;
            // A whole number as the client wrote it: 1.0 and 1e0 are 1 as well to whoever reads them.
            const end = std.mem.indexOfAny(u8, rest, ",}") orelse return error.NoMessage;
            for (rest[0..end], 0..) |c, i| if (!std.ascii.isDigit(c) and !(c == '-' and i == 0)) return error.NoMessage;
            self.said = .{ .answer = std.fmt.parseInt(i64, rest[0..end], 10) catch return error.NoMessage };
        } else if (std.mem.eql(u8, its, "error")) self.is_failure = true;
    }

    /// The string that `rest` begins with, which has no escape in it: another one would read it as another text.
    fn quoted(rest: []const u8) Error![]const u8 {
        if (rest.len == 0 or rest[0] != '"') return error.NoMessage;
        const end = std.mem.indexOfAny(u8, rest[1..], "\"\\") orelse return error.NoMessage;
        return if (rest[1 + end] == '"') rest[1..][0..end] else error.NoMessage;
    }

    fn word(self: *Reader, comptime rest: []const u8) Error!void {
        if (!std.mem.startsWith(u8, self.text[self.at..], rest)) return error.NoMessage;
        self.at += rest.len;
    }

    fn digits(self: *Reader) Error!void {
        if (!std.ascii.isDigit(self.peek())) return error.NoMessage;
        while (std.ascii.isDigit(self.peek())) self.at += 1;
    }

    fn number(self: *Reader) Error!void {
        self.at -= 1;
        if (self.peek() == '-') self.at += 1;
        if (self.peek() == '0') self.at += 1 else try self.digits();
        if (self.peek() == '.') {
            self.at += 1;
            try self.digits();
        }
        if (self.peek() | 0x20 == 'e') {
            self.at += 1;
            if (self.peek() == '+' or self.peek() == '-') self.at += 1;
            try self.digits();
        }
    }

    /// Behind its first quote: what stands in it, as it stands there.
    fn string(self: *Reader) Error![]const u8 {
        const from = self.at;
        while (true) {
            self.at = plainEnd(self.text, self.at);
            switch (try self.next()) {
                '"' => return self.text[from .. self.at - 1],
                '\\' => switch (try self.next()) {
                    '"', '\\', '/', 'b', 'f', 'n', 'r', 't' => {},
                    'u' => for (0..4) |_| {
                        if (!std.ascii.isHex(try self.next())) return error.NoMessage;
                    },
                    else => return error.NoMessage,
                },
                0x80...0xff => |first| {
                    const length = std.unicode.utf8ByteSequenceLength(first) catch return error.NoMessage;
                    const start = self.at - 1;
                    if (self.text.len - start < length) return error.NoMessage;
                    // utf-8: what is none is asked: half of a surrogate pair, which a page's texts may have, crosses as its escape.
                    _ = std.unicode.utf8Decode(self.text[start..][0..length]) catch return error.NoMessage;
                    self.at = start + length;
                },
                // A control character, which a string has as an escape alone.
                else => return error.NoMessage,
            }
        }
    }

    /// Where, from `from` on, the first byte is that means something in a string: its end, an escape, a control character, or
    /// the beginning of a character that is not ASCII. The text's end, where there is none.
    fn plainEnd(text: []const u8, from: usize) usize {
        const lanes = std.simd.suggestVectorLength(u8) orelse 16;
        const V = @Vector(lanes, u8);
        const Bits = @Int(.unsigned, lanes);
        var at = from;
        while (text.len - at >= lanes) : (at += lanes) {
            const its: V = text[at..][0..lanes].*;
            const means = (its == @as(V, @splat('"'))) | (its == @as(V, @splat('\\'))) | (its < @as(V, @splat(0x20))) | (its >= @as(V, @splat(0x80)));
            const bits: Bits = @bitCast(means);
            if (bits != 0) return at + @ctz(bits);
        }
        while (at < text.len) : (at += 1) switch (text[at]) {
            '"', '\\', 0...0x1f, 0x80...0xff => break,
            else => {},
        };
        return at;
    }
};

const testing = std.testing;

fn expect(is_one: bool, text: []const u8, session_id: []const u8) !void {
    testing.expectEqual(is_one, try read(testing.allocator, text, session_id) != null) catch |err| {
        std.debug.print("{s}\n", .{text});
        return err;
    };
}

test "a message is the answer to a command, an event, or an error of no command's: one of them, said once" {
    const allocator = testing.allocator;
    try testing.expectEqual(7, (try read(allocator, "{\"id\":7,\"result\":{\"id\":8,\"method\":\"A.b\"}}", "")).?.answer);
    try testing.expectEqual(-7, (try read(allocator, "{\"sessionId\":\"S\",\"error\":{\"code\":1},\"id\":-7}", "S")).?.answer);
    try testing.expectEqualStrings("Page.loadEventFired", (try read(allocator, "{\"params\":{\"id\":1},\"method\":\"Page.loadEventFired\"}", "")).?.event);
    try testing.expect((try read(allocator, "{\"error\":{\"code\":1,\"message\":\"Out of memory\"}}", "")).? == .failure);
    for ([_][]const u8{
        "{}",
        "{\"result\":{}}",
        "{\"id\":7,\"method\":\"A.b\"}",
        "{\"id\":7,\"id\":8}",
        "{\"method\":\"A.b\",\"method\":\"C.d\"}",
        "{\"method\":\"A.b\",\"id\":7}",
        // What is no whole number, and what is one to some who read it.
        "{\"id\":\"7\"}",
        "{\"id\":7.0}",
        "{\"id\":7e0}",
        "{\"id\":null}",
        "{\"id\":-}",
        "{\"id\":99999999999999999999}",
        "{\"method\":5}",
        "{\"method\":\"\\u0041.b\"}",
    }) |text| try expect(false, text, "");
}

test "an answer that no message has room for is an error to its command, in its session" {
    const allocator = testing.allocator;
    for ([_]struct { []const u8, []const u8 }{ .{ "S", ",\"sessionId\":\"S\"}" }, .{ "0123456789ABCDEF0123456789ABCDEF", ",\"sessionId\":\"0123456789ABCDEF0123456789ABCDEF\"}" }, .{ "", "}" } }) |one| {
        const session, const end = one;
        const answer = try std.fmt.allocPrint(allocator, "{{\"id\":12,\"result\":{{\"value\":\"{s}\"}}{s}", .{ &@as([400]u8, @splat('x')), end });
        defer allocator.free(answer);
        const refusal = (try refusalOf(allocator, answer)).?;
        defer allocator.free(refusal);
        try testing.expectEqual(12, (try read(allocator, refusal, session)).?.answer);
        try testing.expect(std.mem.indexOf(u8, refusal, "\"error\":{\"code\":-32000") != null);
        const event = try std.fmt.allocPrint(allocator, "{{\"method\":\"A.b\",\"params\":{{\"id\":12}}{s}", .{end});
        defer allocator.free(event);
        try testing.expectEqual(null, try refusalOf(allocator, event));
    }
}

test "a message of a session is one object that names it once, at its outermost" {
    for ([_][]const u8{
        "{\"id\":1,\"result\":{},\"sessionId\":\"S\"}",
        "{\"method\":\"Runtime.consoleAPICalled\",\"params\":{\"args\":[{\"type\":\"string\",\"value\":\"a \\u0000 \\\" \u{e4}\u{20ac}\u{1f600} and so on, for longer than any vector is\"}],\"n\":[-0.5e+3,0,12]},\"sessionId\":\"S\"}",
        "{\"id\":2,\"sessionId\":\"S\",\"error\":{\"code\":-32000,\"message\":\"no\"}}",
        // Half of a pair, as an escape.
        "{\"method\":\"A.b\",\"params\":{\"text\":\"\\ud83d\"},\"sessionId\":\"S\"}",
        // Deeper inside it is a parameter like any other (Target.attachedToTarget).
        "{\"method\":\"Target.attachedToTarget\",\"params\":{\"sessionId\":\"T\",\"list\":[[],{},[[true,false,null]]]},\"sessionId\":\"S\"}",
    }) |text| {
        try expect(true, text, "S");
        try expect(false, text, "SS");
        try expect(false, text, "");
    }
    try expect(true, "{\"id\":1,\"result\":{}}", "");
}

test "what is no JSON, or more than one, or another session's, goes to nobody" {
    for ([_][]const u8{
        "",
        "{}",
        "[]",
        "\"S\"",
        // Another session's, or two at once, however that is written.
        "{\"id\":1,\"result\":{}}",
        "{\"id\":1,\"result\":{},\"sessionId\":\"T\"}",
        "{\"id\":1,\"result\":{},\"sessionId\":\"\"}",
        "{\"id\":1,\"result\":{},\"sessionId\":\"S\",\"sessionId\":\"T\"}",
        "{\"id\":1,\"result\":{},\"sessionId\":\"T\",\"sessionId\":\"S\"}",
        "{\"id\":1,\"result\":{},\"sessionId\":\"S\",\"\\u0073essionId\":\"T\"}",
        "{\"id\":1,\"result\":{},\"sessionId\":5}",
        "{\"id\":1,\"result\":{},\"sessionId\":[\"S\"]}",
        "{\"id\":1,\"result\":{\"sessionId\":\"S\"}}",
        // Two, or something beside it.
        "{\"id\":1,\"sessionId\":\"S\"}{\"id\":2,\"sessionId\":\"S\"}",
        "{\"id\":1,\"sessionId\":\"S\"} ",
        "{\"id\":1,\"sessionId\":\"S\"}}",
        // No JSON.
        "{\"id\":1,\"sessionId\":\"S\"",
        "{\"id\":1,\"sessionId\":\"S\"]",
        "{\"id\":1,\"a\":[1,2},\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":[1,],\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":{\"b\"},\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":{\"b\":},\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":{b:1},\"sessionId\":\"S\"}",
        "{\"id\":1,,\"sessionId\":\"S\"}",
        "{,\"id\":1,\"sessionId\":\"S\"}",
        "{\"id\":01,\"sessionId\":\"S\"}",
        "{\"id\":1.,\"sessionId\":\"S\"}",
        "{\"id\":-,\"sessionId\":\"S\"}",
        "{\"id\":1e,\"sessionId\":\"S\"}",
        "{\"id\":.5,\"sessionId\":\"S\"}",
        "{\"id\":NaN,\"sessionId\":\"S\"}",
        "{\"id\":tru,\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":\"\\x\",\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":\"\\u12g4\",\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":\"a\nb\",\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":\"a\x00b\",\"sessionId\":\"S\"}",
        // Text that is no UTF-8: a byte alone, one too few, too long a form, a surrogate, more than there are.
        "{\"id\":1,\"a\":\"\x80\",\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":\"\xe2\x82\",\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":\"\xc0\xaf\",\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":\"\xed\xa0\x80\",\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":\"\xf4\x90\x80\x80\",\"sessionId\":\"S\"}",
        "{\"id\":1,\"a\":\"in the middle of a text that is longer than one vector \xff of it\",\"sessionId\":\"S\"}",
    }) |text| try expect(false, text, "S");
}

/// Whether the standard library's reader finds a message in `text`.
fn isOneByStd(text: []const u8) bool {
    if (!std.unicode.utf8ValidateSlice(text)) return false;
    const parsed = std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{ .duplicate_field_behavior = .use_last }) catch return false;
    defer parsed.deinit();
    if (parsed.value != .object) return false;
    const id = parsed.value.object.get("id");
    const method = parsed.value.object.get("method");
    if (id != null and method != null) return false;
    if (id) |its| return its == .integer;
    return if (method) |its| its == .string else parsed.value.object.contains("error");
}

test "it says what the standard library says of any text, and stands in itself as deep as it likes" {
    // Changed in one byte, or cut, a message is one where std's reader says so. (But for half of a surrogate pair as an escape,
    // which JSON has, and V8 writes, and std has no text for.)
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for ([_][]const u8{
        "{\"method\":\"A.b\",\"params\":{\"c\":[1,-2.5e3,true,null,\"\\u00e4 \u{20ac}\\n\"],\"d\":{\"e\":\"f\"}}}",
        "{\"id\":7,\"result\":{\"c\":[1,-2.5e3,true,null,\"\\u00e4 \u{20ac}\\n\"],\"d\":{\"e\":\"f\"}}}",
    }) |whole| for (0..2000) |round| {
        var buffer: [128]u8 = undefined;
        const text = buffer[0..whole.len];
        @memcpy(text, whole);
        if (round % 8 == 0) {
            const cut = text[0..random.uintAtMost(usize, whole.len)];
            try expect(cut.len == whole.len, cut, "");
            continue;
        }
        const at = random.uintLessThan(usize, whole.len);
        text[at] = if (random.boolean()) random.int(u8) else whole[random.uintLessThan(usize, whole.len)];
        // (std takes white space between two values, and an escape in a name: no message of ours has either.)
        var is_plain = true;
        var in_string = false;
        for (text, 0..) |c, i| {
            if (c == '"' and (i == 0 or text[i - 1] != '\\')) in_string = !in_string;
            if (!in_string and std.ascii.isWhitespace(c)) is_plain = false;
        }
        if (!is_plain or std.mem.count(u8, text, "\\") != std.mem.count(u8, whole, "\\")) continue;
        try expect(isOneByStd(text), text, "");
    };
    const deep = 100_000;
    var nested: std.ArrayListUnmanaged(u8) = .empty;
    defer nested.deinit(testing.allocator);
    try nested.appendSlice(testing.allocator, "{\"id\":1,\"a\":");
    try nested.appendNTimes(testing.allocator, '[', deep);
    try nested.appendNTimes(testing.allocator, ']', deep);
    try nested.appendSlice(testing.allocator, ",\"sessionId\":\"S\"}");
    try expect(true, nested.items, "S");
    nested.items[12 + deep + 7] = '}';
    try expect(false, nested.items, "S");
}
