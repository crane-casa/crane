//! What a page's process says to a client goes through the browser's as the text that it is, a message of the DevTools
//! protocol (GitHub #691). The process is not trusted: a text that is no JSON would end the client's connection, and with it
//! every other page's, and one that names another session would speak for another page. So the browser reads each before it
//! goes on (`isMessageOf`): the whole grammar of RFC 8259, in UTF-8, and at the end of the outermost object the session that the
//! process speaks for, once.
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

/// Whether `text` is one JSON object and nothing beside it, with `"sessionId":"<session_id>"` in it, or with no such name at all
/// where that is empty (the session of a socket of its own). OutOfMemory: it stands too deep in itself to say.
pub fn isMessageOf(allocator: Allocator, text: []const u8, session_id: []const u8) Allocator.Error!bool {
    var reader: Reader = .{ .text = text, .session_id = session_id };
    defer reader.open.deinit(allocator);
    return reader.message(allocator) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        error.NoMessage => false,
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

    fn message(self: *Reader, allocator: Allocator) Error!bool {
        if (self.text.len == 0 or self.text[0] != '{') return false;
        // A value, then what may follow it, until the outermost object has ended.
        while (true) {
            if (try self.value(allocator)) continue;
            while (self.follows()) |goes_on| {
                if (goes_on) break;
            } else |err| return err;
            if (self.depth == 0) return self.at == self.text.len and self.is_named == (self.session_id.len != 0);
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

    /// The name of an object's member, and its colon. The outermost's `sessionId` is read whole.
    fn name(self: *Reader) Error!void {
        if (try self.next() != '"') return error.NoMessage;
        const its = try self.string();
        if (try self.next() != ':') return error.NoMessage;
        if (self.depth != 1) return;
        // Whoever reads a name with an escape in it reads another one than stands there.
        if (std.mem.indexOfScalar(u8, its, '\\') != null) return error.NoMessage;
        if (!std.mem.eql(u8, its, "sessionId")) return;
        if (self.is_named or self.peek() != '"') return error.NoMessage;
        const rest = self.text[self.at + 1 ..];
        if (self.session_id.len == 0 or rest.len <= self.session_id.len or !std.mem.startsWith(u8, rest, self.session_id) or rest[self.session_id.len] != '"') return error.NoMessage;
        self.is_named = true;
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
    testing.expectEqual(is_one, try isMessageOf(testing.allocator, text, session_id)) catch |err| {
        std.debug.print("{s}\n", .{text});
        return err;
    };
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
    try expect(true, "{}", "");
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
        "{\"a\":\"\\x\",\"sessionId\":\"S\"}",
        "{\"a\":\"\\u12g4\",\"sessionId\":\"S\"}",
        "{\"a\":\"a\nb\",\"sessionId\":\"S\"}",
        "{\"a\":\"a\x00b\",\"sessionId\":\"S\"}",
        // Text that is no UTF-8: a byte alone, one too few, too long a form, a surrogate, more than there are.
        "{\"a\":\"\x80\",\"sessionId\":\"S\"}",
        "{\"a\":\"\xe2\x82\",\"sessionId\":\"S\"}",
        "{\"a\":\"\xc0\xaf\",\"sessionId\":\"S\"}",
        "{\"a\":\"\xed\xa0\x80\",\"sessionId\":\"S\"}",
        "{\"a\":\"\xf4\x90\x80\x80\",\"sessionId\":\"S\"}",
        "{\"a\":\"in the middle of a text that is longer than one vector \xff of it\",\"sessionId\":\"S\"}",
    }) |text| try expect(false, text, "S");
}

test "it says what the standard library says of any text, and stands in itself as deep as it likes" {
    // Changed in one byte, or cut, a message is one where std's reader says so. (But for half of a surrogate pair as an escape,
    // which JSON has, and V8 writes, and std has no text for.)
    const whole = "{\"method\":\"A.b\",\"params\":{\"c\":[1,-2.5e3,true,null,\"\\u00e4 \u{20ac}\\n\"],\"d\":{\"e\":\"f\"}},\"id\":7}";
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    var buffer: [whole.len]u8 = undefined;
    for (0..4000) |round| {
        @memcpy(&buffer, whole);
        if (round % 8 == 0) {
            const cut = buffer[0..random.uintAtMost(usize, whole.len)];
            try expect(cut.len == whole.len, cut, "");
            continue;
        }
        const at = random.uintLessThan(usize, whole.len);
        buffer[at] = if (random.boolean()) random.int(u8) else whole[random.uintLessThan(usize, whole.len)];
        // (std takes white space between two values, and an escape in a name: no message of ours has either.)
        var is_plain = true;
        var in_string = false;
        for (buffer, 0..) |c, i| {
            if (c == '"' and (i == 0 or buffer[i - 1] != '\\')) in_string = !in_string;
            if (!in_string and std.ascii.isWhitespace(c)) is_plain = false;
        }
        if (!is_plain or std.mem.count(u8, &buffer, "\\") != std.mem.count(u8, whole, "\\")) continue;
        try expect(std.unicode.utf8ValidateSlice(&buffer) and try std.json.validate(testing.allocator, &buffer), &buffer, "");
    }
    const deep = 100_000;
    var nested: std.ArrayListUnmanaged(u8) = .empty;
    defer nested.deinit(testing.allocator);
    try nested.appendSlice(testing.allocator, "{\"a\":");
    try nested.appendNTimes(testing.allocator, '[', deep);
    try nested.appendNTimes(testing.allocator, ']', deep);
    try nested.appendSlice(testing.allocator, ",\"sessionId\":\"S\"}");
    try expect(true, nested.items, "S");
    nested.items[5 + deep + 7] = '}';
    try expect(false, nested.items, "S");
}
