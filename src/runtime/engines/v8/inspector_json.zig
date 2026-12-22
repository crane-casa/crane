//! What V8's inspector says, as JSON text (GitHub #845).
//!
//! V8 makes each answer and each event in its protocol library's binary form.
//! For a session that speaks JSON it writes the text itself, with functions
//! that call themselves once a level and stop at 300 levels, and then checks,
//! in a release too, that they did not stop (V8InspectorSessionImpl::
//! serializeForFrontend, src/inspector/v8-inspector-session-impl.cc at
//! 15.7.112.43). A value read by value nests up to 1,000 levels
//! (kMaxProtocolDepth, src/inspector/value-mirror.cc), so a client that read
//! one of 299 ended the process, and a page 155 elements deep, read as
//! {tag, children: [...]}, is one.
//!
//! So a session is made to speak the binary form (`session_state`), as Blink's
//! are, and the text is written here. Blink's writer has the same limit of 300
//! and answers an error past it (third_party/blink/renderer/core/inspector/
//! devtools_session.cc, DevToolsSession::FinalizeMessage, at 160.0.8195.19).
//! This one is a loop that keeps one bit for each value it is in: it has no
//! limit, and a client gets every value that V8 makes.
//!
//! The binary form is CBOR (RFC 8949), the part of it that V8's library writes
//! (third_party/inspector_protocol/crdtp/cbor.cc):
//!
//!   - an object or an array is of no given length and ends with a stop byte,
//!     and stands in a byte string tagged 24, which says its size;
//!   - text is a text string, or, with a character past ASCII, a byte string
//!     of UTF-16, the low byte of each unit first;
//!   - bytes are a byte string tagged 22;
//!   - a number is an int32 or a double.
//!
//! The text is byte for byte what V8 wrote (crdtp/json.cc, JSONEncoder: BSD-3,
//! its rules reproduced, not its code): everything past ASCII as \u escapes,
//! a lone surrogate too, and a double as an integer where an int64 holds it,
//! else as JavaScript writes it, with a ".0" where that has neither a point nor
//! an exponent.

const std = @import("std");
const Allocator = std.mem.Allocator;
const infra = @import("infra");

/// The saved state a session starts with, for V8 to speak the binary form to it
/// (the member V8InspectorSessionImpl's constructor reads). A state that such a
/// session saved has it as well.
pub const session_state = "{\"use_binary_protocol\":true}";

/// `Malformed`: not a message in V8's binary form.
pub const Error = error{ OutOfMemory, Malformed };

/// Write `message`, one message in V8's binary form, as JSON to `out`.
pub fn write(allocator: Allocator, out: *std.ArrayList(u8), message: []const u8) Error!void {
    // Most of a message is text, and the nine bytes around an object or an array
    // make up for the quotes and commas of what is in it.
    try out.ensureUnusedCapacity(allocator, message.len);
    var in: Input = .{ .bytes = message };
    // What each open object and array stands in, but the message's own.
    var levels_buffer: [128]u8 = undefined;
    var levels: std.heap.BufferFirstAllocator = .init(&levels_buffer, allocator);
    var around: std.BitStack = .init(levels.allocator());
    defer around.deinit();
    // The innermost open one; around the message itself, nothing.
    var inside: Container = .array;
    var first = true;
    while (true) {
        if (try in.peek() == stop) {
            if (around.bit_len == 0) return error.Malformed;
            in.at += 1;
            try out.append(allocator, if (inside == .object) '}' else ']');
            inside = @fromBackingInt(around.pop());
        } else {
            if (!first) try out.append(allocator, ',');
            if (inside == .object) {
                try writeText(allocator, out, &in);
                try out.append(allocator, ':');
            }
            if (try in.container()) |container| {
                try out.append(allocator, if (container == .object) '{' else '[');
                try around.push(@backingInt(inside));
                inside = container;
                first = true;
                continue;
            }
            try writeScalar(allocator, out, &in);
        }
        first = false;
        // The message is one value.
        if (around.bit_len == 0) return if (in.at == message.len) {} else error.Malformed;
    }
}

const Container = enum(u1) { array, object };

/// The three high bits of a value's first byte are its major type (RFC 8949, 3).
const major_mask = 0xe0;
const major_positive = 0x00;
const major_negative = 0x20;
const major_bytes = 0x40;
const major_text = 0x60;
const start_array = 0x9f;
const start_object = 0xbf;
const stop = 0xff;
const false_byte = 0xf4;
const true_byte = 0xf5;
const null_byte = 0xf6;
const start_double = 0xfb;
/// Tag 22, "expected conversion to base64": the bytes after it are bytes.
const tag_bytes = 0xd6;
/// A tag in the byte after this one: 24, "encoded CBOR data item".
const tag_envelope = 0xd8;

const Input = struct {
    bytes: []const u8,
    at: usize = 0,

    fn peek(self: *const Input) error{Malformed}!u8 {
        return if (self.at < self.bytes.len) self.bytes[self.at] else error.Malformed;
    }

    /// The next `count` bytes, passed.
    fn take(self: *Input, count: u64) error{Malformed}![]const u8 {
        if (count > self.bytes.len - self.at) return error.Malformed;
        defer self.at += @intCast(count);
        return self.bytes[self.at..][0..@intCast(count)];
    }

    /// The number a value starts with - itself, or its size - passed with the
    /// value's first byte: in that byte's low bits, or in the 1, 2, 4 or 8 bytes
    /// after it.
    fn number(self: *Input) error{Malformed}!u64 {
        const low = try self.peek() & ~@as(u8, major_mask);
        self.at += 1;
        if (low < 24) return low;
        if (low > 27) return error.Malformed;
        var value: u64 = 0;
        for (try self.take(@as(u64, 1) << @intCast(low - 24))) |byte| value = value << 8 | byte;
        return value;
    }

    /// The bytes of a text string or a byte string, passed.
    fn string(self: *Input) error{Malformed}![]const u8 {
        return self.take(try self.number());
    }

    /// If an object or an array starts here, which of them: its start passed,
    /// with the size of the byte string it stands in, which no reader of all of
    /// it needs.
    fn container(self: *Input) error{Malformed}!?Container {
        switch (try self.peek()) {
            start_object, start_array => {},
            tag_envelope => {
                self.at += 1;
                // V8 takes the tag's second byte for left out, as it once was.
                if (try self.peek() == 24) self.at += 1;
                if (try self.peek() & major_mask != major_bytes) return error.Malformed;
                if (try self.number() > self.bytes.len - self.at) return error.Malformed;
            },
            else => return null,
        }
        defer self.at += 1;
        return switch (try self.peek()) {
            start_object => .object,
            start_array => .array,
            else => error.Malformed,
        };
    }
};

/// The next value, no object and no array.
fn writeScalar(allocator: Allocator, out: *std.ArrayList(u8), in: *Input) Error!void {
    const byte = try in.peek();
    switch (byte) {
        true_byte, false_byte, null_byte => {
            in.at += 1;
            try out.appendSlice(allocator, if (byte == true_byte) "true" else if (byte == false_byte) "false" else "null");
        },
        start_double => {
            in.at += 1;
            try writeDouble(allocator, out, @bitCast(std.mem.readInt(u64, (try in.take(8))[0..8], .big)));
        },
        tag_bytes => {
            in.at += 1;
            if (try in.peek() & major_mask != major_bytes) return error.Malformed;
            try writeBase64(allocator, out, try in.string());
        },
        else => switch (byte & major_mask) {
            major_positive, major_negative => try writeInteger(allocator, out, in),
            major_bytes, major_text => try writeText(allocator, out, in),
            else => return error.Malformed,
        },
    }
}

fn writeInteger(allocator: Allocator, out: *std.ArrayList(u8), in: *Input) Error!void {
    const negative = try in.peek() & major_mask == major_negative;
    const value = std.math.cast(i32, try in.number()) orelse return error.Malformed;
    var buffer: [11]u8 = undefined;
    // -1 - n, which is ~n.
    const len = std.fmt.printInt(&buffer, if (negative) ~value else value, 10, .lower, .{});
    try out.appendSlice(allocator, buffer[0..len]);
}

fn writeDouble(allocator: Allocator, out: *std.ArrayList(u8), value: f64) Error!void {
    // JSON has no number for these.
    if (!std.math.isFinite(value)) return out.appendSlice(allocator, "null");
    if (value >= -0x1p63 and value < 0x1p63 and @floor(value) == value) {
        var buffer: [20]u8 = undefined;
        const len = std.fmt.printInt(&buffer, @as(i64, @intFromFloat(value)), 10, .lower, .{});
        return out.appendSlice(allocator, buffer[0..len]);
    }
    var buffer: [32]u8 = undefined;
    const text = infra.number.numberToString(&buffer, value);
    try out.appendSlice(allocator, text);
    // So that a reader takes it for a real number, not an integer.
    if (std.mem.findAny(u8, text, ".e") == null) try out.appendSlice(allocator, ".0");
}

fn writeBase64(allocator: Allocator, out: *std.ArrayList(u8), bytes: []const u8) Error!void {
    const encoder = std.base64.standard.Encoder;
    const size = encoder.calcSize(bytes.len);
    try out.ensureUnusedCapacity(allocator, size + 2);
    out.appendAssumeCapacity('"');
    _ = encoder.encode(out.addManyAsSliceAssumeCapacity(size), bytes);
    out.appendAssumeCapacity('"');
}

/// The next value, a string of either kind.
fn writeText(allocator: Allocator, out: *std.ArrayList(u8), in: *Input) Error!void {
    switch (try in.peek() & major_mask) {
        major_text => try writeUtf8(allocator, out, try in.string()),
        major_bytes => {
            const units = try in.string();
            if (units.len % 2 != 0) return error.Malformed;
            try writeUtf16(allocator, out, units);
        },
        else => return error.Malformed,
    }
}

/// A text string: ASCII but for what V8 hands over in UTF-8, its bytes copied in
/// runs between the ones it escapes, which are looked for 16 at a time.
fn writeUtf8(allocator: Allocator, out: *std.ArrayList(u8), text: []const u8) Error!void {
    try out.ensureUnusedCapacity(allocator, text.len + 2);
    out.appendAssumeCapacity('"');
    var start: usize = 0;
    var at: usize = 0;
    while (at < text.len) {
        if (at + 16 <= text.len) {
            const Chunk = @Vector(16, u8);
            const chunk: Chunk = text[at..][0..16].*;
            // As signed bytes, one past ASCII is below a space too.
            const low = @as(@Vector(16, i8), @bitCast(chunk)) < @as(@Vector(16, i8), @splat(' '));
            const quote = chunk == @as(Chunk, @splat('"'));
            const backslash = chunk == @as(Chunk, @splat('\\'));
            if (!@reduce(.Or, low) and !@reduce(.Or, quote) and !@reduce(.Or, backslash)) {
                at += 16;
                continue;
            }
        }
        const byte = text[at];
        if (byte >= ' ' and byte < 0x80 and byte != '"' and byte != '\\') {
            at += 1;
            continue;
        }
        try out.appendSlice(allocator, text[start..at]);
        if (byte < 0x80) {
            try out.appendSlice(allocator, escapeOf(byte));
            at += 1;
        } else at += try writeSequence(allocator, out, text[at..]);
        start = at;
    }
    try out.appendSlice(allocator, text[start..]);
    try out.append(allocator, '"');
}

/// The character past ASCII at the start of `text`, as V8 reads UTF-8: a
/// sequence it does not take writes nothing. How many bytes it passed.
fn writeSequence(allocator: Allocator, out: *std.ArrayList(u8), text: []const u8) Error!usize {
    const lead = text[0];
    const more: usize = if (lead & 0xe0 == 0xc0) 1 else if (lead & 0xf0 == 0xe0) 2 else if (lead & 0xf8 == 0xf0) 3 else return 1;
    if (more >= text.len) return 1;
    var value: u32 = lead & (@as(u8, 0x3f) >> @intCast(more));
    var whole = true;
    for (text[1..][0..more]) |byte| {
        if (byte & 0xc0 != 0x80) whole = false;
        value = value << 6 | (byte & 0x3f);
    }
    if (whole and value > 0x7f and value <= 0x10ffff) {
        if (value > 0xffff) {
            const rest = value - 0x10000;
            try writeEscape(allocator, out, @intCast(0xd800 + (rest >> 10)));
            try writeEscape(allocator, out, @intCast(0xdc00 + (rest & 0x3ff)));
        } else try writeEscape(allocator, out, @intCast(value));
    }
    return more + 1;
}

/// A byte string of UTF-16: each unit on its own, so a surrogate is written as it
/// is, in its pair or alone; ASCII, which most of such a text is, eight units at
/// a time.
fn writeUtf16(allocator: Allocator, out: *std.ArrayList(u8), units: []const u8) Error!void {
    try out.append(allocator, '"');
    var rest = units;
    while (rest.len > 0) {
        // Room for the longest text of a part at a time, six bytes a unit: a
        // script with one character past ASCII is all UTF-16.
        const part = rest[0..@min(rest.len, 4096)];
        rest = rest[part.len..];
        try out.ensureUnusedCapacity(allocator, part.len * 3);
        var at: usize = 0;
        while (at < part.len) {
            if (at + 16 <= part.len) {
                const Units = @Vector(8, u16);
                const chunk = std.mem.littleToNative(Units, @bitCast(part[at..][0..16].*));
                const plain = chunk -% @as(Units, @splat(' ')) < @as(Units, @splat(0x80 - ' '));
                const quote = chunk == @as(Units, @splat('"'));
                const backslash = chunk == @as(Units, @splat('\\'));
                if (@reduce(.And, plain) and !@reduce(.Or, quote) and !@reduce(.Or, backslash)) {
                    out.addManyAsArrayAssumeCapacity(8).* = @as(@Vector(8, u8), @truncate(chunk));
                    at += 16;
                    continue;
                }
            }
            const unit = std.mem.readInt(u16, part[at..][0..2], .little);
            at += 2;
            if (unit >= 0x80) {
                writeEscapeAssumeCapacity(out, unit);
            } else if (unit >= ' ' and unit != '"' and unit != '\\') {
                out.appendAssumeCapacity(@intCast(unit));
            } else out.appendSliceAssumeCapacity(escapeOf(@intCast(unit)));
        }
    }
    try out.append(allocator, '"');
}

fn writeEscape(allocator: Allocator, out: *std.ArrayList(u8), unit: u16) Error!void {
    try out.ensureUnusedCapacity(allocator, 6);
    writeEscapeAssumeCapacity(out, unit);
}

fn writeEscapeAssumeCapacity(out: *std.ArrayList(u8), unit: u16) void {
    const hex = "0123456789abcdef";
    out.appendSliceAssumeCapacity(&.{ '\\', 'u', hex[unit >> 12], hex[unit >> 8 & 0xf], hex[unit >> 4 & 0xf], hex[unit & 0xf] });
}

/// The escape of an ASCII character that JSON takes no other way.
fn escapeOf(byte: u8) []const u8 {
    return switch (byte) {
        '"' => "\\\"",
        '\\' => "\\\\",
        '\n' => "\\n",
        '\r' => "\\r",
        '\t' => "\\t",
        0x08 => "\\b",
        0x0c => "\\f",
        else => control_escapes[byte],
    };
}

const control_escapes = blk: {
    const hex = "0123456789abcdef";
    var table: [0x20][]const u8 = undefined;
    for (&table, 0..) |*escape, byte| escape.* = "\\u00" ++ [_]u8{ hex[byte >> 4], hex[byte & 0xf] };
    break :blk table;
};
