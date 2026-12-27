//! JSON values that a page or a client made, as the MCP server copies and writes
//! them (GitHub #841).
//!
//! Such a value nests as deep as its maker likes. A function that calls itself
//! for what is in a value lets the maker pick the depth of the stack, and
//! std.json.Stringify, which does so too, counts the values it is in, in a build
//! with safety checks, up to 256 of them, and ends the process at the next. So
//! each function here is a loop with a list of what is still to do, and has no
//! limit of its own.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const infra = @import("infra");

pub const Value = std.json.Value;

/// The largest number up to which a double has every whole number (JavaScript's Number.MAX_SAFE_INTEGER). Two of them have a sum in 64 bits.
const largest_whole = 9007199254740991;

/// `number`, a page's or a client's, as a whole number of the type `T`, without what is behind the point: as far as `T` goes, and
/// `largest_whole`.
pub fn whole(comptime T: type, number: f64) T {
    return std.math.lossyCast(T, std.math.clamp(number, -largest_whole, largest_whole));
}

/// The whole number that `value` has, or null: it is no number.
pub fn integer(value: ?Value) ?i64 {
    return switch (value orelse return null) {
        .integer => |number| std.math.clamp(number, -largest_whole, largest_whole),
        .float => |number| whole(i64, number),
        else => null,
    };
}

test "a whole number of a page's or a client's is what a double has exactly, and no more than its type" {
    try std.testing.expectEqual(3, whole(u32, 3.9));
    try std.testing.expectEqual(0, whole(u32, -1e308));
    try std.testing.expectEqual(std.math.maxInt(u32), whole(u32, 1e308));
    try std.testing.expectEqual(largest_whole, whole(usize, 1e308));
    try std.testing.expectEqual(-largest_whole, whole(i64, -1e19));
    try std.testing.expectEqual(null, integer(null));
    try std.testing.expectEqual(null, integer(.{ .string = "1" }));
    try std.testing.expectEqual(largest_whole, integer(.{ .integer = std.math.maxInt(i64) }).?);
    try std.testing.expectEqual(-2, integer(.{ .float = -2.5 }).?);
}

/// What is in an object or an array; nothing for another value.
fn inside(value: Value) []const Value {
    return switch (value) {
        .array => |array| array.items,
        .object => |object| object.values(),
        else => &.{},
    };
}

fn holds(value: Value) bool {
    return value == .array or value == .object;
}

/// `value` with all that is in it, names and texts too, in `arena`.
pub fn copy(arena: Allocator, value: Value) Allocator.Error!Value {
    const Pair = struct { from: Value, to: *Value };
    var result: Value = undefined;
    var pending: std.ArrayList(Pair) = .empty;
    try pending.append(arena, .{ .from = value, .to = &result });
    while (pending.pop()) |pair| pair.to.* = switch (pair.from) {
        .null, .bool, .integer, .float => pair.from,
        .number_string => |digits| .{ .number_string = try arena.dupe(u8, digits) },
        .string => |s| .{ .string = try arena.dupe(u8, s) },
        .array => |array| blk: {
            const items = try arena.alloc(Value, array.items.len);
            try pending.ensureUnusedCapacity(arena, items.len);
            for (array.items, items) |from, *to| pending.appendAssumeCapacity(.{ .from = from, .to = to });
            break :blk .{ .array = .fromOwnedSlice(arena, items) };
        },
        .object => |object| blk: {
            var own: std.json.ObjectMap = .empty;
            try own.ensureTotalCapacity(arena, object.count());
            for (object.keys()) |name| own.putAssumeCapacityNoClobber(try arena.dupe(u8, name), .null);
            try pending.ensureUnusedCapacity(arena, object.count());
            for (object.values(), own.values()) |from, *to| pending.appendAssumeCapacity(.{ .from = from, .to = to });
            break :blk .{ .object = own };
        },
    };
    return result;
}

/// Whether `value` is made of at most `levels` objects and arrays in one another.
pub fn nestsWithin(allocator: Allocator, value: Value, levels: usize) Allocator.Error!bool {
    var pending: std.ArrayList(struct { value: Value, level: usize }) = .empty;
    defer pending.deinit(allocator);
    if (holds(value)) try pending.append(allocator, .{ .value = value, .level = 1 });
    while (pending.pop()) |entry| {
        if (entry.level > levels) return false;
        for (inside(entry.value)) |item| if (holds(item)) try pending.append(allocator, .{ .value = item, .level = entry.level + 1 });
    }
    return true;
}

pub const Layout = enum {
    /// JSON.stringify(value).
    compact,
    /// JSON.stringify(value, null, 2).
    indented,
};

/// `value` as JSON text. OWNED by `allocator`.
///
/// The indented layout is for a value a reader can follow. Every line starts with
/// two spaces for each value it is in, so their number grows with the square of
/// the depth: 100,000 arrays in one another are 200 KB of brackets and 20 GB of
/// spaces. A value whose spaces would come to more than `max_spaces` is written
/// compact.
pub fn text(allocator: Allocator, value: Value, layout: Layout) Allocator.Error![]u8 {
    var out: Writer.Allocating = .init(allocator);
    defer out.deinit();
    const actual: Layout = if (layout == .indented and try spacesWithin(allocator, value, max_spaces)) .indented else .compact;
    write(allocator, &out.writer, value, actual) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

/// About 2,900 arrays in one another have as many spaces.
const max_spaces = 16 * 1024 * 1024;

/// Whether the spaces that start the lines of the indented `value` are at most
/// `limit`.
fn spacesWithin(allocator: Allocator, value: Value, limit: usize) Allocator.Error!bool {
    var pending: std.ArrayList(struct { value: Value, level: usize }) = .empty;
    defer pending.deinit(allocator);
    try pending.append(allocator, .{ .value = value, .level = 1 });
    var spaces: usize = 0;
    while (pending.pop()) |entry| {
        const items = inside(entry.value);
        if (items.len == 0) continue;
        // A line for each item, and one for the bracket that closes them.
        spaces += 2 * (items.len * entry.level + entry.level - 1);
        if (spaces > limit) return false;
        for (items) |item| if (holds(item)) try pending.append(allocator, .{ .value = item, .level = entry.level + 1 });
    }
    return true;
}

/// Write `value` as JSON text.
pub fn write(allocator: Allocator, w: *Writer, value: Value, layout: Layout) (Allocator.Error || Writer.Error)!void {
    // The objects and arrays begun, and how many of what is in each is written.
    var open: std.ArrayList(struct { value: Value, written: usize = 0 }) = .empty;
    defer open.deinit(allocator);
    var next = value;
    while (true) {
        if (inside(next).len > 0) {
            try w.writeByte(if (next == .object) '{' else '[');
            try open.append(allocator, .{ .value = next });
        } else try writeScalar(w, next);
        // What comes next, the ends before it written.
        next = while (open.items.len > 0) {
            const top = &open.items[open.items.len - 1];
            const items = inside(top.value);
            if (top.written < items.len) {
                if (top.written > 0) try w.writeByte(',');
                if (layout == .indented) try newLine(w, open.items.len);
                if (top.value == .object) {
                    try writeString(w, top.value.object.keys()[top.written]);
                    try w.writeAll(if (layout == .indented) ": " else ":");
                }
                top.written += 1;
                break items[top.written - 1];
            }
            const end: u8 = if (top.value == .object) '}' else ']';
            _ = open.pop();
            if (layout == .indented) try newLine(w, open.items.len);
            try w.writeByte(end);
        } else return;
    }
}

fn newLine(w: *Writer, level: usize) Writer.Error!void {
    try w.writeByte('\n');
    try w.splatByteAll(' ', 2 * level);
}

/// A value with nothing in it: also an empty object or array.
fn writeScalar(w: *Writer, value: Value) Writer.Error!void {
    switch (value) {
        .null => try w.writeAll("null"),
        .bool => |b| try w.writeAll(if (b) "true" else "false"),
        .integer => |i| try w.print("{d}", .{i}),
        .float => |f| if (std.math.isFinite(f)) {
            var buffer: [32]u8 = undefined;
            try w.writeAll(infra.number.numberToString(&buffer, f));
        } else try w.writeAll("null"),
        .number_string => |digits| try w.writeAll(digits),
        .string => |s| try writeString(w, s),
        .array => try w.writeAll("[]"),
        .object => try w.writeAll("{}"),
    }
}

/// How many bytes one U+FFFD replaces at the start of `s`, which starts
/// no valid UTF-8 sequence: the maximal subpart of a sequence (the
/// Encoding Standard's UTF-8 decoder: the lead byte and the continuation
/// bytes that still fit its bounds), at least one byte.
fn invalidSequenceLength(s: []const u8) usize {
    // C0, C1 and F5..FF lead nothing.
    if (s[0] == 0xc0 or s[0] == 0xc1 or s[0] > 0xf4) return 1;
    const len = std.unicode.utf8ByteSequenceLength(s[0]) catch return 1;
    var lower: u8 = 0x80;
    var upper: u8 = 0xbf;
    switch (s[0]) {
        0xe0 => lower = 0xa0,
        0xed => upper = 0x9f,
        0xf0 => lower = 0x90,
        0xf4 => upper = 0x8f,
        else => {},
    }
    var n: usize = 1;
    while (n < len and n < s.len) : (n += 1) {
        if (s[n] < lower or s[n] > upper) break;
        lower = 0x80;
        upper = 0xbf;
    }
    return n;
}

/// `s` as a JSON string, sanitised (design section 3, "outputs
/// sanitized"; audit report C): whatever a tool's text holds, the message
/// is well-formed UTF-8 JSON. Valid UTF-8 goes through std.json's escaping;
/// a WTF-8 surrogate (a lone surrogate from a JavaScript string) is the
/// \uXXXX escape JSON.stringify writes for it (ECMA-262 QuoteJSONString,
/// what chrome-devtools-mcp's answers carry under Node); any other byte
/// that starts no UTF-8 sequence is U+FFFD, as a UTF-8 decoder replaces it.
pub fn writeString(w: *Writer, s: []const u8) Writer.Error!void {
    try w.writeByte('"');
    var start: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] < 0x80) {
            i += 1;
            continue;
        }
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        if (len != 0 and i + len <= s.len) {
            if (std.unicode.utf8Decode(s[i .. i + len])) |_| {
                i += len;
                continue;
            } else |_| {}
        }
        try std.json.Stringify.encodeJsonStringChars(s[start..i], .{}, w);
        if (len == 3 and i + 3 <= s.len and s[i] == 0xed and s[i + 1] >= 0xa0 and s[i + 1] <= 0xbf and s[i + 2] >= 0x80 and s[i + 2] <= 0xbf) {
            const unit: u16 = 0xd000 | (@as(u16, s[i + 1] & 0x3f) << 6) | (s[i + 2] & 0x3f);
            try w.print("\\u{x:0>4}", .{unit});
            i += 3;
        } else {
            try w.writeAll("\u{FFFD}");
            i += invalidSequenceLength(s[i..]);
        }
        start = i;
    }
    try std.json.Stringify.encodeJsonStringChars(s[start..], .{}, w);
    try w.writeByte('"');
}

// ----------------------------------------------------------------------
// Tests
// ----------------------------------------------------------------------

const testing = std.testing;

/// An array in an array, `levels` of them, `bottom` in the innermost.
fn nested(arena: Allocator, levels: usize, bottom: Value) !Value {
    var value = bottom;
    for (0..levels) |_| {
        var array: std.json.Array = .init(arena);
        try array.append(value);
        value = .{ .array = array };
    }
    return value;
}

test "a value is written as JSON.stringify writes it, on one line and indented by two" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const source =
        \\{"text":"q\"\\\n\u00e9\ud83d\ude00","numbers":[0,-1,1.5,1e21,1e-7,12345678901234567890],"none":[],"nothing":{},"in":{"a":[{"b":null}],"c":[true,false]}}
    ;
    const value = try std.json.parseFromSliceLeaky(Value, arena, source, .{});
    const compact =
        \\{"text":"q\"\\\né😀","numbers":[0,-1,1.5,1e+21,1e-7,12345678901234567890],"none":[],"nothing":{},"in":{"a":[{"b":null}],"c":[true,false]}}
    ;
    const indented =
        \\{
        \\  "text": "q\"\\\né😀",
        \\  "numbers": [
        \\    0,
        \\    -1,
        \\    1.5,
        \\    1e+21,
        \\    1e-7,
        \\    12345678901234567890
        \\  ],
        \\  "none": [],
        \\  "nothing": {},
        \\  "in": {
        \\    "a": [
        \\      {
        \\        "b": null
        \\      }
        \\    ],
        \\    "c": [
        \\      true,
        \\      false
        \\    ]
        \\  }
        \\}
    ;
    try testing.expectEqualStrings(compact, try text(arena, value, .compact));
    try testing.expectEqualStrings(indented, try text(arena, value, .indented));
    try testing.expectEqualStrings("7", try text(arena, .{ .integer = 7 }, .indented));
    try testing.expectEqualStrings("null", try text(arena, .{ .float = std.math.nan(f64) }, .compact));
}

test "a copy is the value, and nothing of it is the value's own" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const source = "{\"a\":[1,\"text\",{\"b\":[[],{}]},12345678901234567890],\"c\":true}";
    const parsed = try std.json.parseFromSlice(Value, testing.allocator, source, .{});
    const own = copied: {
        // What it was copied from is gone when it is read.
        defer parsed.deinit();
        break :copied try copy(arena, parsed.value);
    };
    try testing.expectEqualStrings(source, try text(arena, own, .compact));
    // It is a value like any other: more can be put into it.
    var changed = own;
    try changed.object.put(arena, "d", .null);
    try changed.object.getPtr("a").?.array.append(.{ .integer = 2 });
    try testing.expectEqualStrings("{\"a\":[1,\"text\",{\"b\":[[],{}]},12345678901234567890,2],\"c\":true,\"d\":null}", try text(arena, changed, .compact));
}

test "no depth ends anything: 100,000 arrays in one another are copied, measured and written, on one line where the spaces of an indented text would be 20 GB" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const levels = 100_000;
    const value = try copy(arena, try nested(arena, levels, .{ .integer = 7 }));
    try testing.expect(try nestsWithin(arena, value, levels));
    try testing.expect(!try nestsWithin(arena, value, levels - 1));
    for ([_]Layout{ .compact, .indented }) |layout| {
        const written = try text(arena, value, layout);
        try testing.expectEqual(2 * levels + 1, written.len);
        try testing.expect(std.mem.allEqual(u8, written[0..levels], '['));
        try testing.expectEqual('7', written[levels]);
        try testing.expect(std.mem.allEqual(u8, written[levels + 1 ..], ']'));
    }
    // 2,000 of them are indented still, as the reference would.
    const shorter = try text(arena, try nested(arena, 2000, .{ .integer = 7 }), .indented);
    try testing.expect(std.mem.startsWith(u8, shorter, "[\n  [\n    [\n"));
    try testing.expectEqual(4001, std.mem.count(u8, shorter, "\n") + 1);
}

test "nestsWithin counts objects and arrays, not what is in the innermost" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_]struct { []const u8, usize }{ .{ "7", 0 }, .{ "[]", 1 }, .{ "{\"a\":1}", 1 }, .{ "[1,{\"a\":[]},[2]]", 3 } };
    for (cases) |case| {
        const value = try std.json.parseFromSliceLeaky(Value, arena, case[0], .{});
        try testing.expect(try nestsWithin(arena, value, case[1]));
        if (case[1] > 0) try testing.expect(!try nestsWithin(arena, value, case[1] - 1));
    }
}

test "outputs sanitised: a tool's text is well-formed JSON - a lone surrogate escaped as JSON.stringify writes it, bytes that are no UTF-8 as U+FFFD (design section 3; audit report C)" {
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    // WTF-8 U+D800 (a lone surrogate a page's string can hold), a stray
    // 0xFF, a truncated sequence, then UTF-8 that is kept as it is.
    try writeString(&out.writer, "a\xed\xa0\x80b\xffc\xe2\x82d\u{1F600}\u{e9}\"\n");
    try std.testing.expectEqualStrings("\"a\\ud800b\u{FFFD}c\u{FFFD}d\u{1F600}\u{e9}\\\"\\n\"", out.written());
    // Whatever the tool's text held, the message is UTF-8 (RFC 8259 8.1).
    try std.testing.expect(std.unicode.utf8ValidateSlice(out.written()));
}
