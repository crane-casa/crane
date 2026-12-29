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
//! Text is read a vector at a time up to the next byte that means something in it, and most of it ends in the first: a snapshot of
//! ten megabytes is a million short names and values. Checking one takes a fifteenth of the instructions that the page needs to write it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const hot = @import("invariant").hot;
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
    /// What the value stands in, a bit for each: an object's is set.
    open: std.ArrayListUnmanaged(u64) = .empty,
    is_named: bool = false,
    said: ?Said = null,
    is_failure: bool = false,

    fn message(self: *Reader, allocator: Allocator) Error!Said {
        const text = self.text;
        if (text.len == 0 or text[0] != '{') return error.NoMessage;
        var at: usize = 0;
        // How many the next value stands in, and whether the innermost is an object.
        var depth: usize = 0;
        var in_object = false;
        const Next = enum { value, name, follows };
        next: switch (Next.value) {
            .value => switch (try byteAt(text, at)) {
                '"' => {
                    at = try stringEnd(text, at + 1) + 1;
                    continue :next .follows;
                },
                '{', '[' => |first| {
                    at += 1;
                    if (try byteAt(text, at) == first + 2) {
                        at += 1;
                        continue :next .follows;
                    }
                    in_object = first == '{';
                    try self.enter(allocator, depth, in_object);
                    depth += 1;
                    continue :next if (in_object) .name else .value;
                },
                '-', '0'...'9' => {
                    at = try numberEnd(text, at);
                    continue :next .follows;
                },
                't' => {
                    at = try wordEnd(text, at, "true");
                    continue :next .follows;
                },
                'f' => {
                    at = try wordEnd(text, at, "false");
                    continue :next .follows;
                },
                'n' => {
                    at = try wordEnd(text, at, "null");
                    continue :next .follows;
                },
                else => return error.NoMessage,
            },
            // The name of an object's member, and its colon.
            .name => {
                if (try byteAt(text, at) != '"') return error.NoMessage;
                const end = try stringEnd(text, at + 1);
                if (try byteAt(text, end + 1) != ':') return error.NoMessage;
                if (depth == 1) try self.outermost(text[at + 1 .. end], text[end + 2 ..]);
                at = end + 2;
                continue :next .value;
            },
            // Behind a value: another one, or the end of what it stands in, which is itself a value then.
            .follows => {
                if (depth == 0) break :next;
                const c = try byteAt(text, at);
                at += 1;
                if (c == ',') continue :next if (in_object) .name else .value;
                if (c != @as(u8, if (in_object) '}' else ']')) return error.NoMessage;
                depth -= 1;
                in_object = depth != 0 and self.open.items[(depth - 1) / 64] >> @intCast((depth - 1) % 64) & 1 == 1;
                continue :next .follows;
            },
        }
        if (at != text.len or self.is_named != (self.session_id.len != 0)) return error.NoMessage;
        return self.said orelse if (self.is_failure) .failure else error.NoMessage;
    }

    fn byteAt(text: []const u8, at: usize) callconv(hot) Error!u8 {
        return if (at < text.len) text[at] else error.NoMessage;
    }

    /// One more to stand in: `depth` is how many there are.
    fn enter(self: *Reader, allocator: Allocator, depth: usize, is_object: bool) Error!void {
        const place = depth / 64;
        if (place == self.open.items.len) try self.open.append(allocator, 0);
        const bit = @as(u64, 1) << @intCast(depth % 64);
        if (is_object) self.open.items[place] |= bit else self.open.items[place] &= ~bit;
    }

    /// What the outermost object says of the message: `its` is a member's name, and `rest` begins with its value.
    fn outermost(self: *Reader, its: []const u8, rest: []const u8) Error!void {
        // Whoever reads a name with an escape in it reads another one than stands there.
        if (std.mem.indexOfScalar(u8, its, '\\') != null) return error.NoMessage;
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

    fn wordEnd(text: []const u8, at: usize, comptime word: []const u8) Error!usize {
        return if (std.mem.startsWith(u8, text[at..], word)) at + word.len else error.NoMessage;
    }

    /// Behind the digits from `from` on, one at least.
    fn digitsEnd(text: []const u8, from: usize) callconv(hot) Error!usize {
        var at = from;
        while (at < text.len and std.ascii.isDigit(text[at])) at += 1;
        return if (at == from) error.NoMessage else at;
    }

    fn numberEnd(text: []const u8, from: usize) Error!usize {
        var at = from;
        if (text[at] == '-') at += 1;
        if (try byteAt(text, at) == '0') at += 1 else at = try digitsEnd(text, at);
        if (at < text.len and text[at] == '.') at = try digitsEnd(text, at + 1);
        if (at < text.len and text[at] | 0x20 == 'e') {
            at += 1;
            const sign = try byteAt(text, at);
            if (sign == '+' or sign == '-') at += 1;
            at = try digitsEnd(text, at);
        }
        return at;
    }

    const lanes = std.simd.suggestVectorLength(u8) orelse 16;
    const Bits = @Int(.unsigned, lanes);

    /// Which of `part` mean something in a string: its end, an escape, a control character, or a part of a character that is not
    /// ASCII. (As signed numbers the last two are those below the space.)
    fn meaning(part: *const [lanes]u8) callconv(hot) Bits {
        const V = @Vector(lanes, i8);
        const its: V = @bitCast(part.*);
        return @bitCast((its < @as(V, @splat(0x20))) | (its == @as(V, @splat('"'))) | (its == @as(V, @splat('\\'))));
    }

    /// Where the string ends, whose text begins at `from`: at its closing quote.
    fn stringEnd(text: []const u8, from: usize) callconv(hot) Error!usize {
        // Most are shorter than a vector, and plain.
        if (text.len - from >= lanes) {
            const bits = meaning(text[from..][0..lanes]);
            if (bits != 0) {
                const end = from + @ctz(bits);
                if (text[end] == '"') return end;
            }
        }
        return longStringEnd(text, from);
    }

    fn longStringEnd(text: []const u8, from: usize) Error!usize {
        var at = from;
        while (true) {
            while (text.len - at >= lanes) : (at += lanes) {
                const bits = meaning(text[at..][0..lanes]);
                if (bits == 0) continue;
                at += @ctz(bits);
                break;
            }
            // (The text's last bytes one by one: whatever means nothing goes on.)
            switch (try byteAt(text, at)) {
                '"' => return at,
                '\\' => switch (try byteAt(text, at + 1)) {
                    '"', '\\', '/', 'b', 'f', 'n', 'r', 't' => at += 2,
                    'u' => {
                        if (text.len - at < 6) return error.NoMessage;
                        for (text[at + 2 ..][0..4]) |c| if (!std.ascii.isHex(c)) return error.NoMessage;
                        at += 6;
                    },
                    else => return error.NoMessage,
                },
                0x80...0xff => |first| {
                    const length = std.unicode.utf8ByteSequenceLength(first) catch return error.NoMessage;
                    if (text.len - at < length) return error.NoMessage;
                    // utf-8: what is none is asked: half of a surrogate pair, which a page's texts may have, crosses as its escape.
                    _ = std.unicode.utf8Decode(text[at..][0..length]) catch return error.NoMessage;
                    at += length;
                },
                // A control character, which a string has as an escape alone.
                0...0x1f => return error.NoMessage,
                else => at += 1,
            }
        }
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

test "a string ends where it does, whatever stands at whatever place in it, near a vector's end and the text's" {
    const Part = struct { []const u8, bool };
    const longest_string = 3 * (std.simd.suggestVectorLength(u8) orelse 16) + 2;
    for ([_]Part{
        .{ "", true },
        .{ "\\\"", true },
        .{ "\\\\", true },
        .{ "\\u00e4", true },
        .{ "\u{e4}", true },
        .{ "\u{20ac}", true },
        .{ "\u{1f600}", true },
        .{ "\\", false },
        .{ "\\x", false },
        .{ "\\u00e", false },
        .{ "\x1f", false },
        .{ "\x80", false },
        .{ "\xc3", false },
        .{ "\xe2\x82", false },
        .{ "\xf0\x9f\x98", false },
        .{ "\xff", false },
    }) |case| {
        const part, const is_right = case;
        for (0..longest_string) |before| for ([_]usize{ 0, 1, 7, 15, 16, 31, 40 }) |behind| {
            var buffer: [256]u8 = undefined;
            var text: std.ArrayListUnmanaged(u8) = .initBuffer(&buffer);
            // (A backslash alone takes the character behind it with it: here that is the quote.)
            const after = if (std.mem.eql(u8, part, "\\")) 0 else behind;
            text.appendSliceAssumeCapacity("{\"error\":\"");
            for (0..before) |i| text.appendAssumeCapacity('a' + @as(u8, @intCast(i % 26)));
            text.appendSliceAssumeCapacity(part);
            for (0..after) |_| text.appendAssumeCapacity('z');
            text.appendSliceAssumeCapacity("\"}");
            try expect(is_right, text.items, "");
            // Without its end it is none.
            try expect(false, text.items[0 .. text.items.len - 1], "");
            try expect(false, text.items[0 .. text.items.len - 2], "");
        };
    }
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
