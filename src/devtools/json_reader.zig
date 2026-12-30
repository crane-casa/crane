//! A JSON text as `std.json.Value`: each message of the protocol is read so on the devtools thread and again on the page's, and each answer and
//! event by the clients that are in this process (GitHub #691).
//!
//! What std.json makes of the text, value for value and error for error, for about a twentieth of the instructions. std.json copies each string into
//! a list of its own, which grows, and a message is strings; here the text is copied once, and the strings are parts of that copy, with their
//! escapes undone in place. What is rare is left to std.json, from the beginning: a text that is no JSON, a lone surrogate, a name that an object has
//! twice, and values within more than `deepest` others.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// `text`'s value, which stands in `arena` with all that it points to.
pub fn parse(arena: Allocator, text: []const u8) !Value {
    return try quick(arena, text) orelse std.json.parseFromSliceLeaky(Value, arena, text, .{});
}

/// `parse` into an arena of the value's own, which its `deinit` frees.
pub fn parseOwned(allocator: Allocator, text: []const u8) !std.json.Parsed(Value) {
    const arena = try allocator.create(std.heap.ArenaAllocator);
    errdefer allocator.destroy(arena);
    arena.* = .init(allocator);
    errdefer arena.deinit();
    return .{ .arena = arena, .value = try parse(arena.allocator(), text) };
}

/// Null: std.json is to say.
fn quick(arena: Allocator, text: []const u8) Allocator.Error!?Value {
    var reader: Reader = .{ .arena = arena, .text = try arena.dupe(u8, text) };
    const value = reader.value(0) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    reader.space();
    return if (reader.at == reader.text.len) value else null;
}

/// A value within so many others is not read here: each takes a frame of the stack.
const deepest = 64;

const Reader = struct {
    arena: Allocator,
    text: []u8,
    at: usize = 0,

    const Error = error{ OutOfMemory, NotHere };

    fn value(self: *Reader, depth: usize) Error!Value {
        if (depth > deepest) return error.NotHere;
        self.space();
        if (self.at == self.text.len) return error.NotHere;
        switch (self.text[self.at]) {
            '"' => return .{ .string = try self.string() },
            '{' => return .{ .object = try self.object(depth) },
            '[' => return .{ .array = try self.array(depth) },
            '-', '0'...'9' => return .parseFromNumberSlice(try self.number()),
            else => {
                if (self.takesAll("true")) return .{ .bool = true };
                if (self.takesAll("false")) return .{ .bool = false };
                if (self.takesAll("null")) return .null;
                return error.NotHere;
            },
        }
    }

    fn object(self: *Reader, depth: usize) Error!std.json.ObjectMap {
        self.at += 1;
        var members: std.json.ObjectMap = .empty;
        self.space();
        if (self.takes('}')) return members;
        // A message has two to four, and so have most of their parameters.
        try members.ensureTotalCapacity(self.arena, 4);
        while (true) {
            self.space();
            if (self.at == self.text.len or self.text[self.at] != '"') return error.NotHere;
            const name = try self.string();
            self.space();
            if (!self.takes(':')) return error.NotHere;
            const its = try self.value(depth + 1);
            const place = try members.getOrPut(self.arena, name);
            if (place.found_existing) return error.NotHere;
            place.value_ptr.* = its;
            self.space();
            if (self.takes('}')) return members;
            if (!self.takes(',')) return error.NotHere;
        }
    }

    fn array(self: *Reader, depth: usize) Error!std.json.Array {
        self.at += 1;
        var items: std.json.Array = .init(self.arena);
        self.space();
        if (self.takes(']')) return items;
        while (true) {
            try items.append(try self.value(depth + 1));
            self.space();
            if (self.takes(']')) return items;
            if (!self.takes(',')) return error.NotHere;
        }
    }

    /// The number that begins here, as RFC 8259 section 6 writes one.
    fn number(self: *Reader) Error![]const u8 {
        const begin = self.at;
        _ = self.takes('-');
        if (!self.takes('0')) try self.digits();
        if (self.takes('.')) try self.digits();
        if (self.takes('e') or self.takes('E')) {
            if (!self.takes('+')) _ = self.takes('-');
            try self.digits();
        }
        return self.text[begin..self.at];
    }

    fn digits(self: *Reader) Error!void {
        const begin = self.at;
        while (self.at < self.text.len and std.ascii.isDigit(self.text[self.at])) self.at += 1;
        if (self.at == begin) return error.NotHere;
    }

    /// The string whose quote is here.
    fn string(self: *Reader) Error![]const u8 {
        const text = self.text;
        const begin = self.at + 1;
        var has_more_than_ascii = false;
        // What is read, and where it goes: the same place until there is an escape.
        var from = begin;
        var to = begin;
        while (true) {
            const end = plainEnd(text, from, &has_more_than_ascii);
            if (end == text.len) return error.NotHere;
            if (to != from) @memmove(text[to..][0 .. end - from], text[from..end]);
            to += end - from;
            switch (text[end]) {
                '"' => {
                    self.at = end + 1;
                    const its = text[begin..to];
                    if (has_more_than_ascii and !std.unicode.utf8ValidateSlice(its)) return error.NotHere;
                    return its;
                },
                '\\' => from = try self.escape(end, &to),
                else => return error.NotHere,
            }
        }
    }

    /// The escape at `at` as what it stands for, at `to`; where the text goes on. (It is never shorter
    /// than that.)
    fn escape(self: *Reader, at: usize, to: *usize) Error!usize {
        const text = self.text;
        if (at + 1 == text.len) return error.NotHere;
        const one: u8 = switch (text[at + 1]) {
            '"', '\\', '/' => |same| same,
            'b' => 0x08,
            'f' => 0x0C,
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'u' => {
                var after = at + 6;
                var point: u21 = try self.unit(at + 2);
                if (std.unicode.utf16IsHighSurrogate(@intCast(point))) {
                    if (after + 2 > text.len or text[after] != '\\' or text[after + 1] != 'u') return error.NotHere;
                    const low = try self.unit(after + 2);
                    after += 6;
                    point = std.unicode.utf16DecodeSurrogatePair(&.{ @intCast(point), low }) catch return error.NotHere;
                }
                var bytes: [4]u8 = undefined;
                const len = std.unicode.utf8Encode(point, &bytes) catch return error.NotHere;
                @memcpy(text[to.*..][0..len], bytes[0..len]);
                to.* += len;
                return after;
            },
            else => return error.NotHere,
        };
        text[to.*] = one;
        to.* += 1;
        return at + 2;
    }

    /// The four digits of an escape's code unit.
    fn unit(self: *const Reader, at: usize) Error!u16 {
        if (at + 4 > self.text.len) return error.NotHere;
        var its: u16 = 0;
        for (self.text[at..][0..4]) |digit| its = its << 4 | (std.fmt.charToDigit(digit, 16) catch return error.NotHere);
        return its;
    }

    fn space(self: *Reader) void {
        while (self.at < self.text.len) switch (self.text[self.at]) {
            ' ', '\t', '\n', '\r' => self.at += 1,
            else => return,
        };
    }

    fn takes(self: *Reader, byte: u8) bool {
        if (self.at == self.text.len or self.text[self.at] != byte) return false;
        self.at += 1;
        return true;
    }

    fn takesAll(self: *Reader, word: []const u8) bool {
        if (!std.mem.startsWith(u8, self.text[self.at..], word)) return false;
        self.at += word.len;
        return true;
    }
};

/// Where the bytes of a string that stand for themselves end, from `from` on: a quote, an escape or a
/// control character, or the end of `text`. `has_more_than_ascii` is set where one of them is no ASCII.
fn plainEnd(text: []const u8, from: usize, has_more_than_ascii: *bool) usize {
    const Block = @Vector(16, u8);
    const Bits = u16;
    var i = from;
    while (i + 16 <= text.len) : (i += 16) {
        const block: Block = text[i..][0..16].*;
        const quotes: Bits = @bitCast(block == @as(Block, @splat('"')));
        const escapes: Bits = @bitCast(block == @as(Block, @splat('\\')));
        const controls: Bits = @bitCast(block < @as(Block, @splat(0x20)));
        const high: Bits = @bitCast(block >= @as(Block, @splat(0x80)));
        const ends = quotes | escapes | controls;
        if (ends == 0) {
            if (high != 0) has_more_than_ascii.* = true;
            continue;
        }
        const first: u4 = @intCast(@ctz(ends));
        if (high & ((@as(Bits, 1) << first) - 1) != 0) has_more_than_ascii.* = true;
        return i + first;
    }
    while (i < text.len) : (i += 1) switch (text[i]) {
        '"', '\\', 0...0x1F => return i,
        0x80...0xFF => has_more_than_ascii.* = true,
        else => {},
    };
    return i;
}

// ------------------------------------------------------------------------------------------- tests

const testing = std.testing;

/// `text` read here is `text` read by std.json: the same value, or the same error. Whether it was read
/// here to its end.
fn expectAsStd(text: []const u8) !bool {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const its = parse(arena, text);
    const want = std.json.parseFromSliceLeaky(Value, arena, text, .{});
    if (want) |value| try expectSame(value, try its) else |err| try testing.expectError(err, its);
    return try quick(arena, text) != null;
}

fn expectSame(want: Value, got: Value) !void {
    try testing.expectEqual(std.meta.activeTag(want), std.meta.activeTag(got));
    switch (want) {
        .null => {},
        .bool => |its| try testing.expectEqual(its, got.bool),
        .integer => |its| try testing.expectEqual(its, got.integer),
        .float => |its| try testing.expectEqual(@as(u64, @bitCast(its)), @as(u64, @bitCast(got.float))),
        .number_string => |its| try testing.expectEqualStrings(its, got.number_string),
        .string => |its| try testing.expectEqualStrings(its, got.string),
        .array => |its| {
            try testing.expectEqual(its.items.len, got.array.items.len);
            for (its.items, got.array.items) |one, other| try expectSame(one, other);
        },
        .object => |its| {
            try testing.expectEqual(its.count(), got.object.count());
            for (its.keys(), its.values(), got.object.keys(), got.object.values()) |name, one, other_name, other| {
                try testing.expectEqualStrings(name, other_name);
                try expectSame(one, other);
            }
        },
    }
}

test "a message's value is what std.json makes of it" {
    for ([_][]const u8{
        "{\"id\":12,\"method\":\"Runtime.evaluate\",\"params\":{\"expression\":\"1 + 1\",\"returnByValue\":true,\"timeout\":1.5e3},\"sessionId\":\"5B1C\"}",
        " { \"a\" : [ ] , \"b\" : { } , \"c\" : [ null , true , false , [ 0 , -0 , -1 , 0.5 , 1E+2 , 1e400 , 9223372036854775807 , 9223372036854775808 ] ] }\r\n\t",
        "\"\"",
        "\"a longer text, of more bytes than are looked at together, with \\\"quotes\\\", a \\/ and \\\\, \\b\\f\\n\\r\\t and \\u0000\\u007f\\u0080\\u20AC\\ud83d\\uDE00 in it\"",
        "\"gr\u{fc}\u{df}e, \u{20AC} and \u{1F600}, of more bytes than are looked at together, and \u{1F600}\\n\u{1F600}\"",
        "\"0123456789abcde\\\"0123456789abcdef\\\\\"",
        "7",
    }) |text| try testing.expect(try expectAsStd(text));
}

test "what is no JSON, or rare in it, is as std.json has it" {
    for ([_][]const u8{
        "",                   "  ",                      "{",                        "[1,]",
        "{\"a\":1,}",         "{\"a\" 1}",               "{a:1}",                    "[1 2]",
        "01",                 "-",                       "1.",                       ".5",
        "1e",                 "+1",                      "tru",                      "nulls",
        "\"a",                "\"a\\",                   "\"a\\x\"",                 "\"a\\u12\"",
        "\"a\\u12g4\"",       "\"a\nb\"",                "\"\\ud800\"",              "\"\\ud800\\n\"",
        "\"\\ud800\\ud800\"", "\"\\udc00\"",             "\"\\ud800\\u\"",           "\"\xff\"",
        "\"\xed\xa0\x80\"",   "\"\xc3\"",                "\"0123456789abcdef\xc3\"", "{\"a\":1,\"a\":2}",
        "1 2",                "{}{}",                    "\"\\u00e9\xa9\"",          "\"\xc3\\n\xa9\"",
        "\xEF\xBB\xBF{}",     "{\"a\":1,\"\\u0061\":2}",
    }) |text| try testing.expect(!try expectAsStd(text));
}

test "values within others: std.json has the deep ones, of which a client may send any number" {
    for ([_]usize{ 1, deepest - 1, deepest, deepest + 1, 5_000 }) |depth| {
        const text = try testing.allocator.alloc(u8, 2 * depth);
        defer testing.allocator.free(text);
        @memset(text[0..depth], '[');
        @memset(text[depth..], ']');
        try testing.expectEqual(depth <= deepest + 1, try expectAsStd(text));
    }
}

test "any text at all is read as std.json reads it" {
    var random_state: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = random_state.random();
    const parts = [_][]const u8{
        "{",       "}",       "[",      "]",         ",",    ":",     "\"",      "\"a\"",              "\"b\":",           "\"a longer name than most\":", "1",
        "-",       "0",       ".",      "e5",        "true", "false", "null",    " ",                  "\\",               "\\n",                          "\\u00e9",
        "\\ud83d", "\\ude00", "\u{e9}", "\u{1F600}", "\xc3", "\x01",  "[1,2,3]", "{\"c\":\"d\\\"e\"}", "0123456789abcdef",
    };
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    for (0..5_000) |_| {
        text.clearRetainingCapacity();
        // Half of them begin as a message does, so that more than their first parts are read.
        if (random.boolean()) try text.appendSlice(testing.allocator, "{\"id\":1,\"params\":");
        for (0..random.uintLessThan(usize, 12)) |_| try text.appendSlice(testing.allocator, parts[random.uintLessThan(usize, parts.len)]);
        errdefer std.debug.print("the text: {f}\n", .{std.ascii.hexEscape(text.items, .lower)});
        _ = try expectAsStd(text.items);
    }
}

test "the strings of a message take no memory of their own" {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "{\"id\":1,\"method\":\"Input.insertText\",\"params\":[\"\"");
    for (0..200) |_| try text.appendSlice(testing.allocator, ",\"a text of the message, with an escape in it:\\n\"");
    try text.appendSlice(testing.allocator, "]}");
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var counting: testing.FailingAllocator = .init(arena_state.allocator(), .{});
    const value = try parse(counting.allocator(), text.items);
    try testing.expectEqual(201, value.object.get("params").?.array.items.len);
    // The copy of the text, the members of one object, and one list that grows.
    try testing.expect(counting.alloc_index + counting.resize_index < 24);
}
