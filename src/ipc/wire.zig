//! What is said between two processes of one Crane, as bytes: any Zig type of
//! plain data, written and read by its own shape at compile time.
//!
//! The two ends are the same program (the first message says so: its build id), so
//! a type is its own description, and there is no second language that says it again,
//! as Chrome's Mojo (.mojom), Firefox's IPDL (.ipdl) and WebKit's messages.in each
//! are one with a generator of its own. What the three check with it is checked here
//! too:
//! - a type that means something in one process only - a pointer to anything, a
//!   function, an allocator - does not compile (`refuse`);
//! - a page's process is not trusted: a number that its type has no room for, a tag that
//!   no enum or union has, a count that the message cannot hold, a message that ends
//!   early or late are `error.Malformed`, never a value (Mojo's validators, IPDL's
//!   ParamTraits::Read, WebKit's IPC::Decoder answer the same way, and each ends the
//!   process that sent it);
//! - what is read costs no more memory than the message is long, times what its type
//!   needs for the shortest of its items.
//!
//! A type says more of itself with a declaration of its own:
//! - `pub fn wireCheck(self: *const T) bool`: whether a value that was read can be
//!   one, for what its fields' types do not say.
//!
//! The form: little-endian numbers of 1, 2, 4, 8 or 16 bytes, one behind the other
//! with no padding; a bool and an optional's mark one byte; a slice its count (u32)
//! and its items; a tagged union its field's place (u16) and that field; an enum its number, an
//! error its place in its set.

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;

pub const Error = error{ OutOfMemory, Malformed };

/// How deep the values of a type that contains itself may stand in each other.
const max_depth = 64;

/// The most items of one slice, and the longest text.
const Count = u32;

/// Whether the last that is written of `value` is an empty text: its count, of nothing.
fn endsWithEmptyText(comptime T: type, value: *const T) bool {
    return switch (@typeInfo(T)) {
        .pointer => |pointer| if (comptime pointer.size == .slice and pointer.child == u8) value.len == 0 else false,
        .@"struct" => |info| if (comptime info.layout == .@"packed" or info.field_types.len == 0) false else endsWithEmptyText(info.field_types[info.field_types.len - 1], &@field(value.*, info.field_names[info.field_names.len - 1])),
        .@"union" => switch (value.*) {
            inline else => |*its| endsWithEmptyText(@TypeOf(its.*), its),
        },
        else => false,
    };
}

pub const Writer = struct {
    allocator: Allocator,
    bytes: std.ArrayList(u8) = .empty,

    pub fn init(allocator: Allocator) Writer {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Writer) void {
        self.bytes.deinit(self.allocator);
    }

    pub fn put(self: *Writer, comptime T: type, value: T) Allocator.Error!void {
        comptime refuse(T, @typeName(T));
        try self.write(T, &value);
    }

    /// Behind `put` of `value`, which ends with an empty text: that is said to be `length` bytes long, and they follow from elsewhere.
    pub fn endWithText(self: *Writer, comptime T: type, value: *const T, length: usize) void {
        invariant.assert(endsWithEmptyText(T, value) and length <= std.math.maxInt(Count), @src());
        const items = self.bytes.items;
        std.mem.writeInt(Count, items[items.len - @sizeOf(Count) ..][0..@sizeOf(Count)], @intCast(length), .little);
    }

    fn raw(self: *Writer, bytes: []const u8) Allocator.Error!void {
        try self.bytes.appendSlice(self.allocator, bytes);
    }

    fn number(self: *Writer, comptime N: type, value: N) Allocator.Error!void {
        const little = std.mem.nativeToLittle(N, value);
        try self.raw(std.mem.asBytes(&little));
    }

    fn count(self: *Writer, items: usize) Allocator.Error!void {
        // Longer than any message may be (channel.max_frame).
        if (items > std.math.maxInt(Count)) return error.OutOfMemory;
        try self.number(Count, @intCast(items));
    }

    fn write(self: *Writer, comptime T: type, value: *const T) Allocator.Error!void {
        switch (@typeInfo(T)) {
            .void => {},
            .bool => try self.raw(&.{@intFromBool(value.*)}),
            .int => try self.number(Whole(T), value.*),
            .float => |float| try self.number(@Int(.unsigned, float.bits), @bitCast(value.*)),
            .@"enum" => |info| try self.number(Whole(info.tag_type), @backingInt(value.*)),
            .optional => |optional| if (value.*) |*its| {
                try self.raw(&.{1});
                try self.write(optional.child, its);
            } else try self.raw(&.{0}),
            .pointer => |pointer| switch (pointer.size) {
                .one => try self.write(pointer.child, value.*),
                .slice => {
                    try self.count(value.len);
                    if (pointer.child == u8) return self.raw(value.*);
                    for (value.*) |*item| try self.write(pointer.child, item);
                },
                else => comptime unreachable,
            },
            .array => |array| if (array.child == u8) try self.raw(value) else for (value) |*item| try self.write(array.child, item),
            .@"struct" => |info| if (info.layout == .@"packed") {
                try self.number(Whole(info.backing_integer.?), @bitCast(value.*));
            } else inline for (info.field_names, info.field_types) |name, Field| {
                try self.write(Field, &@field(value.*, name));
            },
            .@"union" => |info| {
                const active = std.meta.activeTag(value.*);
                inline for (info.field_names, info.field_types, 0..) |name, Field, place| {
                    if (active == @field(info.tag_type.?, name)) {
                        try self.number(u16, place);
                        return self.write(Field, &@field(value.*, name));
                    }
                }
                invariant.fail(@src(), "a union has one of its tags");
            },
            .error_set => |set| {
                inline for (comptime set.error_names.?, 0..) |name, place| {
                    if (value.* == @field(anyerror, name)) return self.number(u16, place);
                }
                invariant.fail(@src(), "an error is one of its set");
            },
            .error_union => |both| if (value.*) |*payload| {
                try self.raw(&.{1});
                try self.write(both.payload, payload);
            } else |err| {
                try self.raw(&.{0});
                try self.write(both.error_set, &err);
            },
            else => comptime unreachable,
        }
    }
};

/// Reads values out of a message. What a value points to stands in the message
/// itself where that is what its type says (a `[]const u8`), and else in `arena`: it lives as
/// long as the shorter of the two.
pub const Reader = struct {
    bytes: []const u8,
    arena: Allocator,
    at: usize = 0,
    depth: u32 = 0,
    /// The message is the reader's own, to be written to: a `[]u8` stands in it too
    /// (`decodeIn`).
    lends: bool = false,
    /// Every text is copied (`decodeOwned`).
    copies: bool = false,

    pub fn init(bytes: []const u8, arena: Allocator) Reader {
        return .{ .bytes = bytes, .arena = arena };
    }

    pub fn take(self: *Reader, comptime T: type) Error!T {
        comptime refuse(T, @typeName(T));
        var value: T = undefined;
        try self.read(T, &value);
        return value;
    }

    /// Nothing may be left: a message says what it says and no more.
    pub fn finish(self: *const Reader) error{Malformed}!void {
        if (self.at != self.bytes.len) return error.Malformed;
    }

    fn raw(self: *Reader, length: usize) error{Malformed}![]const u8 {
        if (length > self.bytes.len - self.at) return error.Malformed;
        defer self.at += length;
        return self.bytes[self.at..][0..length];
    }

    fn number(self: *Reader, comptime N: type) error{Malformed}!N {
        const bytes = try self.raw(@sizeOf(N));
        return std.mem.readInt(N, bytes[0..@sizeOf(N)], .little);
    }

    fn mark(self: *Reader) error{Malformed}!bool {
        return switch ((try self.raw(1))[0]) {
            0 => false,
            1 => true,
            else => error.Malformed,
        };
    }

    /// How many items a slice of `Item` has: no more than the rest of the message
    /// can hold, so nothing is allocated for a count alone.
    fn count(self: *Reader, comptime Item: type) error{Malformed}!usize {
        const items = try self.number(Count);
        if (items > (self.bytes.len - self.at) / comptime shortest(Item, 0)) return error.Malformed;
        return items;
    }

    fn read(self: *Reader, comptime T: type, out: *T) Error!void {
        switch (@typeInfo(T)) {
            .void => {},
            .bool => out.* = try self.mark(),
            .int => out.* = std.math.cast(T, try self.number(Whole(T))) orelse return error.Malformed,
            .float => |float| out.* = @bitCast(try self.number(@Int(.unsigned, float.bits))),
            .@"enum" => |info| {
                const said = std.math.cast(info.tag_type, try self.number(Whole(info.tag_type))) orelse return error.Malformed;
                out.* = std.enums.fromInt(T, said) orelse return error.Malformed;
            },
            .optional => |optional| if (try self.mark()) {
                var its: optional.child = undefined;
                try self.read(optional.child, &its);
                out.* = its;
            } else {
                out.* = null;
            },
            .pointer => |pointer| {
                // A type contains itself only through a pointer.
                self.depth += 1;
                defer self.depth -= 1;
                if (self.depth > max_depth) return error.Malformed;
                switch (pointer.size) {
                    .one => {
                        const its = try self.arena.create(pointer.child);
                        try self.read(pointer.child, its);
                        out.* = its;
                    },
                    .slice => {
                        const items = try self.count(pointer.child);
                        if (pointer.child == u8) {
                            const bytes = try self.raw(items);
                            if (comptime pointer.sentinel()) |end| {
                                if (std.mem.indexOfScalar(u8, bytes, end) != null) return error.Malformed;
                                const copy = try self.arena.allocSentinel(u8, items, end);
                                @memcpy(copy, bytes);
                                out.* = copy;
                            } else {
                                // (Written through only where `decodeIn` was given bytes that may be.)
                                const stands = (pointer.attrs.@"const" or self.lends) and !self.copies;
                                out.* = if (stands) @constCast(bytes) else try self.arena.dupe(u8, bytes);
                            }
                            return;
                        }
                        const its = try self.arena.alloc(pointer.child, items);
                        for (its) |*item| try self.read(pointer.child, item);
                        out.* = its;
                    },
                    else => comptime unreachable,
                }
            },
            .array => |array| if (array.child == u8) {
                @memcpy(out, try self.raw(array.len));
            } else for (out) |*item| {
                try self.read(array.child, item);
            },
            .@"struct" => |info| if (info.layout == .@"packed") {
                const Bits = info.backing_integer.?;
                const bits = std.math.cast(Bits, try self.number(Whole(Bits))) orelse return error.Malformed;
                out.* = @bitCast(bits);
            } else inline for (info.field_names, info.field_types) |name, Field| {
                try self.read(Field, &@field(out.*, name));
            },
            .@"union" => |info| {
                const said = try self.number(u16);
                const known = known: {
                    inline for (info.field_names, info.field_types, 0..) |name, Field, place| {
                        if (said == place) {
                            var its: Field = undefined;
                            try self.read(Field, &its);
                            out.* = @unionInit(T, name, its);
                            break :known true;
                        }
                    }
                    break :known false;
                };
                if (!known) return error.Malformed;
            },
            .error_set => |set| {
                const said = try self.number(u16);
                const known = known: {
                    inline for (comptime set.error_names.?, 0..) |name, place| {
                        if (said == place) {
                            out.* = @field(anyerror, name);
                            break :known true;
                        }
                    }
                    break :known false;
                };
                if (!known) return error.Malformed;
            },
            .error_union => |both| if (try self.mark()) {
                var payload: both.payload = undefined;
                try self.read(both.payload, &payload);
                out.* = payload;
            } else {
                var err: both.error_set = undefined;
                try self.read(both.error_set, &err);
                out.* = err;
            },
            else => comptime unreachable,
        }
        if (comptime hasCheck(T)) if (!out.wireCheck()) return error.Malformed;
    }
};

/// `value` as a message of its own, OWNED by `allocator`.
pub fn encode(allocator: Allocator, comptime T: type, value: T) Allocator.Error![]u8 {
    var writer: Writer = .init(allocator);
    errdefer writer.deinit();
    try writer.put(T, value);
    return writer.bytes.toOwnedSlice(allocator);
}

/// The one value that `bytes` are, all of them (`Reader` says where it stands).
pub fn decode(bytes: []const u8, arena: Allocator, comptime T: type) Error!T {
    var reader: Reader = .init(bytes, arena);
    const value = try reader.take(T);
    try reader.finish();
    return value;
}

/// `decode` of bytes that the value may have for its own: every text of it stands in them, a
/// `[]u8` too, and nothing long is copied.
pub fn decodeIn(bytes: []u8, arena: Allocator, comptime T: type) Error!T {
    var reader: Reader = .init(bytes, arena);
    reader.lends = true;
    const value = try reader.take(T);
    try reader.finish();
    return value;
}

/// `decode` for whoever frees a `T` field by field, as one that this process made: each text and
/// each list of it is an allocation of its own. Where this fails it leaves none.
pub fn decodeOwned(bytes: []const u8, allocator: Allocator, comptime T: type) Error!T {
    var made: Made = .{ .child = allocator };
    defer made.list.deinit(allocator);
    errdefer for (made.list.items) |its| allocator.rawFree(its.memory, its.alignment, @returnAddress());
    var reader: Reader = .init(bytes, made.interface());
    reader.copies = true;
    const value = try reader.take(T);
    try reader.finish();
    return value;
}

/// The allocations of one `decodeOwned`.
const Made = struct {
    child: Allocator,
    list: std.ArrayList(struct { memory: []u8, alignment: std.mem.Alignment }) = .empty,

    fn interface(self: *Made) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = Allocator.noResize, .remap = Allocator.noRemap, .free = Allocator.noFree } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *Made = @ptrCast(@alignCast(context));
        self.list.ensureUnusedCapacity(self.child, 1) catch return null;
        const memory = self.child.rawAlloc(len, alignment, return_address) orelse return null;
        self.list.appendAssumeCapacity(.{ .memory = memory[0..len], .alignment = alignment });
        return memory;
    }
};

/// Which field of the union `T` a message has: the first two bytes of it.
pub fn tagOf(comptime T: type, bytes: []const u8) error{Malformed}!std.meta.Tag(T) {
    if (bytes.len < 2) return error.Malformed;
    const place = std.mem.readInt(u16, bytes[0..2], .little);
    inline for (@typeInfo(T).@"union".field_names, 0..) |name, i| if (place == i) return @field(std.meta.Tag(T), name);
    return error.Malformed;
}

/// The tagged union `Union` without the fields `left_out`, which mean something in one process alone:
/// `partOf` and `wholeOf` go from the one to the other.
pub fn Part(comptime Union: type, comptime left_out: []const []const u8) type {
    const info = @typeInfo(Union).@"union";
    var names: [info.field_names.len][]const u8 = undefined;
    var types: [info.field_names.len]type = undefined;
    var kept = 0;
    for (info.field_names, info.field_types) |name, Field| {
        for (left_out) |out| {
            if (std.mem.eql(u8, name, out)) break;
        } else {
            names[kept] = name;
            types[kept] = Field;
            kept += 1;
        }
    }
    if (kept != names.len - left_out.len) @compileError(@typeName(Union) ++ " has not all of the fields that are left out of it");
    const Tag = @Enum(u16, .exhaustive, names[0..kept], &std.simd.iota(u16, kept));
    return @Union(.auto, Tag, names[0..kept], types[0..kept], &@splat(.{}));
}

/// `whole` as a `P` (`Part`), its payload as it is; null: it is one that was left out.
pub fn partOf(comptime P: type, whole: anytype) ?P {
    return switch (whole) {
        inline else => |its, tag| if (comptime @hasField(P, @tagName(tag))) @unionInit(P, @tagName(tag), its) else null,
    };
}

pub fn wholeOf(comptime Union: type, part: anytype) Union {
    return switch (part) {
        inline else => |its, tag| @unionInit(Union, @tagName(tag), its),
    };
}

fn hasCheck(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        // hasdecl: a message's own type, which declares `wireCheck` pub when its
        // fields' types do not say all that a value has to be.
        .@"struct", .@"union" => @hasDecl(T, "wireCheck"),
        else => false,
    };
}

/// The whole-byte integer that an integer of any width crosses as; a `usize` is of
/// 64 bits, whatever the program's is.
fn Whole(comptime N: type) type {
    if (N == usize) return u64;
    if (N == isize) return i64;
    const info = @typeInfo(N).int;
    const bits = std.math.ceilPowerOfTwo(u16, @max(info.bits, 8)) catch @compileError("no integer of " ++ @typeName(N) ++ "'s width crosses");
    return @Int(info.signedness, bits);
}

/// The fewest bytes that a `T` is, at least one: what a count is held against.
fn shortest(comptime T: type, comptime depth: usize) usize {
    if (depth > 8) return 1;
    const own: usize = switch (@typeInfo(T)) {
        .bool, .optional => 1,
        .int => @sizeOf(Whole(T)),
        .float => |float| float.bits / 8,
        .@"enum" => |info| @sizeOf(Whole(info.tag_type)),
        .pointer => |pointer| if (pointer.size == .slice) @sizeOf(Count) else shortest(pointer.child, depth + 1),
        .array => |array| array.len * shortest(array.child, depth + 1),
        .@"struct" => |info| if (info.layout == .@"packed") @sizeOf(Whole(info.backing_integer.?)) else sum: {
            var bytes: usize = 0;
            for (info.field_types) |Field| bytes += if (Field == void) 0 else shortest(Field, depth + 1);
            break :sum bytes;
        },
        .@"union", .error_set => 2,
        .error_union => 1,
        else => 0,
    };
    return @max(own, 1);
}

/// A type that means nothing in another process does not compile; `path` says
/// where in the message it stands.
fn refuse(comptime T: type, comptime path: []const u8) void {
    refuseWithin(T, path, &.{});
}

fn refuseWithin(comptime T: type, comptime path: []const u8, comptime seen: []const type) void {
    @setEvalBranchQuota(100_000);
    for (seen) |Known| if (Known == T) return;
    const within = seen ++ &[_]type{T};
    switch (@typeInfo(T)) {
        .void, .bool, .@"enum" => {},
        .int => |info| if (info.bits > 128) @compileError(path ++ " is a number that no message has room for"),
        .float => |float| if (float.bits != 32 and float.bits != 64) @compileError(path ++ " is neither an f32 nor an f64"),
        .optional => |optional| refuseWithin(optional.child, path ++ ".?", within),
        .pointer => |pointer| {
            if (pointer.size == .many or pointer.size == .c) @compileError(path ++ " is a pointer with no length: it means nothing in another process");
            if (pointer.size == .one and !pointer.attrs.@"const") @compileError(path ++ " is a pointer that somebody writes through: it means nothing in another process");
            if (pointer.child == anyopaque or @typeInfo(pointer.child) == .@"fn" or @typeInfo(pointer.child) == .@"opaque") @compileError(path ++ " is a pointer into this process: it means nothing in another one");
            if (pointer.size == .slice and pointer.sentinel_ptr != null and pointer.child != u8) @compileError(path ++ " has a sentinel, which only a text may have");
            refuseWithin(pointer.child, path ++ "[]", within);
        },
        .array => |array| refuseWithin(array.child, path ++ "[]", within),
        .@"struct" => |info| for (info.field_names, info.field_types, info.field_attrs) |name, Field, attrs| {
            if (attrs.@"comptime") @compileError(path ++ "." ++ name ++ " is a comptime field");
            // It crosses as its bits, and every one of them has to mean something.
            if (info.layout == .@"packed" and !everyBitsMean(Field)) @compileError(path ++ "." ++ name ++ " is a " ++ @typeName(Field) ++ ", which has bits that are no value of it: say it in a struct that is not packed");
            refuseWithin(Field, path ++ "." ++ name, within);
        },
        .@"union" => |info| {
            if (info.tag_type == null) @compileError(path ++ " is a union with no tag: nobody could say which field it has");
            for (info.field_names, info.field_types) |name, Field| refuseWithin(Field, path ++ "." ++ name, within);
        },
        .error_set => |set| if (set.error_names == null) @compileError(path ++ " may be any error: name the ones that cross"),
        .error_union => |both| {
            refuseWithin(both.error_set, path ++ " (its error)", within);
            refuseWithin(both.payload, path, within);
        },
        else => @compileError(path ++ " is a " ++ @typeName(T) ++ ", which means nothing in another process"),
    }
}

/// Whether any bits of its width are a value of `T`, a field of a packed struct.
fn everyBitsMean(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int, .bool, .void, .float => true,
        .@"enum" => |info| info.mode == .nonexhaustive or info.field_names.len == 1 << @typeInfo(info.tag_type).int.bits,
        .@"struct" => |info| info.layout == .@"packed" and for (info.field_types) |Field| {
            if (!everyBitsMean(Field)) break false;
        } else true,
        else => false,
    };
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

const Colour = enum(u8) { red = 1, green = 2, blue = 7 };
const Open = enum(u16) { a = 1, _ };
const Flags = packed struct(u8) { one: bool = false, two: bool = false, rest: u6 = 0 };
const Refusal = error{ TooLate, TooLong };
const Node = struct { name: []const u8, inner: ?*const Node = null };
const Word = union(enum) {
    nothing,
    number: i32,
    text: []const u8,
    both: struct { a: u16, b: ?[]const u8 },
};
const Everything = struct {
    yes: bool,
    small: u3,
    long: i64,
    size: usize,
    wide: u128,
    half: f32,
    whole: f64,
    colour: Colour,
    open: Open,
    flags: Flags,
    text: []const u8,
    own: []u8,
    ended: [:0]const u8,
    words: []const Word,
    token: [4]u8,
    numbers: [3]u16,
    maybe: ?u32,
    none: ?[]const u8,
    refused: Refusal,
    answer: Refusal!u8,
    failed: Refusal!u8,
    node: Node,
    nothing: void = {},
};

fn everything(own: []u8, inner: *const Node) Everything {
    return .{
        .yes = true,
        .small = 5,
        .long = -9_000_000_000,
        .size = 77,
        .wide = 1 << 100,
        .half = -0.5,
        .whole = std.math.inf(f64),
        .colour = .blue,
        .open = @fromBackingInt(900),
        .flags = .{ .two = true, .rest = 33 },
        .text = "caf\u{e9}",
        .own = own,
        .ended = "a\x01b",
        .words = &.{ .nothing, .{ .number = -1 }, .{ .text = "" }, .{ .both = .{ .a = 9, .b = "x" } } },
        .token = .{ 1, 2, 3, 4 },
        .numbers = .{ 10, 20, 65535 },
        .maybe = 0,
        .none = null,
        .refused = error.TooLong,
        .answer = 4,
        .failed = error.TooLate,
        .node = .{ .name = "outer", .inner = inner },
    };
}

test "every kind of plain value is read as it was written" {
    var own = "mine".*;
    const inner: Node = .{ .name = "inner" };
    const said = everything(&own, &inner);
    const bytes = try encode(testing.allocator, Everything, said);
    defer testing.allocator.free(bytes);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const heard = try decode(bytes, arena_state.allocator(), Everything);
    try testing.expectEqualDeep(said, heard);
    // A constant text stands in the message; one that may be written to is the
    // reader's own.
    try testing.expect(@intFromPtr(heard.text.ptr) >= @intFromPtr(bytes.ptr) and @intFromPtr(heard.text.ptr) < @intFromPtr(bytes.ptr) + bytes.len);
    try testing.expect(@intFromPtr(heard.own.ptr) < @intFromPtr(bytes.ptr) or @intFromPtr(heard.own.ptr) >= @intFromPtr(bytes.ptr) + bytes.len);
}

test "a message that is cut off anywhere, or goes on behind its end, is refused" {
    var own = "mine".*;
    const inner: Node = .{ .name = "inner" };
    const bytes = try encode(testing.allocator, Everything, everything(&own, &inner));
    defer testing.allocator.free(bytes);
    for (0..bytes.len) |length| {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        try testing.expectError(error.Malformed, decode(bytes[0..length], arena_state.allocator(), Everything));
    }
    const longer = try std.mem.concat(testing.allocator, u8, &.{ bytes, "\x00" });
    defer testing.allocator.free(longer);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectError(error.Malformed, decode(longer, arena_state.allocator(), Everything));
}

test "no message of any bytes makes a value that its type does not have, or more memory than it is long" {
    // Every byte of a good message changed in each of its bits, and noise: each is
    // read or refused, and what is read can be written again.
    var own = "mine".*;
    const inner: Node = .{ .name = "inner" };
    const good = try encode(testing.allocator, Everything, everything(&own, &inner));
    defer testing.allocator.free(good);
    const changed = try testing.allocator.dupe(u8, good);
    defer testing.allocator.free(changed);
    var prng: std.Random.DefaultPrng = .init(691);
    const random = prng.random();
    for (0..good.len * 8 + 2000) |i| {
        if (i < good.len * 8) {
            @memcpy(changed, good);
            changed[i / 8] ^= @as(u8, 1) << @intCast(i % 8);
        } else random.bytes(changed);
        var counted: std.testing.FailingAllocator = .init(testing.allocator, .{});
        var arena_state: std.heap.ArenaAllocator = .init(counted.allocator());
        defer arena_state.deinit();
        const heard = decode(changed, arena_state.allocator(), Everything) catch |err| {
            try testing.expectEqual(error.Malformed, err);
            try testing.expect(counted.allocated_bytes < 64 * 1024);
            continue;
        };
        const again = try encode(testing.allocator, Everything, heard);
        testing.allocator.free(again);
    }
}

test "a packed struct crosses only where any bits of it are a value" {
    const Two = enum(u2) { a, b, c, d };
    const Three = enum(u2) { a, b, c };
    try testing.expect(comptime everyBitsMean(packed struct(u8) { one: Two, more: packed struct(u4) { x: bool, y: u3 }, rest: enum(u2) { z, _ } }));
    try testing.expect(comptime !everyBitsMean(packed struct(u8) { one: Three, rest: u6 }));
}

test "a count is held against what is left of the message" {
    // Four thousand million numbers, said in four bytes.
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    for ([_][]const u8{ &.{ 0xff, 0xff, 0xff, 0xff }, &.{ 2, 0, 0, 0, 1, 0, 0, 0 } }) |bytes| {
        try testing.expectError(error.Malformed, decode(bytes, arena_state.allocator(), []const u32));
    }
    try testing.expectEqualSlices(u32, &.{1}, try decode(&.{ 1, 0, 0, 0, 1, 0, 0, 0 }, arena_state.allocator(), []const u32));
}

test "a number that its type has no room for, and a tag that nobody has, are refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(7, try decode(&.{7}, arena, u3));
    try testing.expectError(error.Malformed, decode(&.{8}, arena, u3));
    try testing.expectError(error.Malformed, decode(&.{2}, arena, bool));
    try testing.expectError(error.Malformed, decode(&.{3}, arena, Colour));
    try testing.expectError(error.Malformed, decode(&.{ 4, 0 }, arena, Word));
    try testing.expectError(error.Malformed, decode(&.{ 2, 0 }, arena, struct { refused: Refusal }));
    try testing.expectError(error.Malformed, decode(&.{ 2, 0, 0, 0, 'a', 0 }, arena, [:0]const u8));
}

test "a value that contains itself stands no deeper than a reader's stack bears" {
    const allocator = testing.allocator;
    var nodes: [100]Node = undefined;
    for (&nodes, 0..) |*node, i| node.* = .{ .name = "n", .inner = if (i == 0) null else &nodes[i - 1] };
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    for ([_]usize{ 10, 99 }) |depth| {
        const bytes = try encode(allocator, Node, nodes[depth]);
        defer allocator.free(bytes);
        const heard = decode(bytes, arena_state.allocator(), Node);
        if (depth == 10) try testing.expectEqualStrings("n", (try heard).inner.?.name) else try testing.expectError(error.Malformed, heard);
    }
}

test "a type's own check has the last word" {
    const Range = struct {
        from: u8,
        to: u8,
        pub fn wireCheck(self: *const @This()) bool {
            return self.from <= self.to;
        }
    };
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqual(Range{ .from = 1, .to = 2 }, try decode(&.{ 1, 2 }, arena_state.allocator(), Range));
    try testing.expectError(error.Malformed, decode(&.{ 2, 1 }, arena_state.allocator(), Range));
    try testing.expectError(error.Malformed, decode(&.{ 2, 0, 0, 0, 1, 2, 2, 1 }, arena_state.allocator(), []const Range));
}

test "writing fails cleanly wherever memory runs out" {
    const Try = struct {
        fn run(allocator: Allocator) !void {
            var own = "mine".*;
            const inner: Node = .{ .name = "inner" };
            const bytes = try encode(allocator, Everything, everything(&own, &inner));
            defer allocator.free(bytes);
            var arena_state: std.heap.ArenaAllocator = .init(allocator);
            defer arena_state.deinit();
            _ = try decode(bytes, arena_state.allocator(), Everything);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Try.run, .{});
}

test "a value may stand in its message whole" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const Text = struct { one: []u8, many: [][]u8 };
    var one = "one".*;
    var two = "two".*;
    var many = [_][]u8{ &one, &two };
    const bytes = try encode(testing.allocator, Text, .{ .one = &two, .many = &many });
    defer testing.allocator.free(bytes);
    const said = try decodeIn(bytes, arena.allocator(), Text);
    try testing.expectEqualStrings("two", said.one);
    try testing.expectEqualStrings("one", said.many[0]);
    for ([_][]u8{ said.one, said.many[0], said.many[1] }) |text| {
        try testing.expect(@intFromPtr(text.ptr) >= @intFromPtr(bytes.ptr) and @intFromPtr(text.ptr) + text.len <= @intFromPtr(bytes.ptr) + bytes.len);
        text[0] = 'x';
    }
}

test "what is decoded to be owned is freed text by text, and nothing is left where it fails" {
    const Its = struct {
        name: []const u8,
        origins: [][]u8,
        empty: []u8,
        maybe: ?struct { text: []u8 },

        fn deinit(self: @This(), allocator: Allocator) void {
            allocator.free(self.name);
            for (self.origins) |origin| allocator.free(origin);
            allocator.free(self.origins);
            allocator.free(self.empty);
            if (self.maybe) |its| allocator.free(its.text);
        }
    };
    var one = "https://a.test".*;
    var other = "https://b.test".*;
    var origins = [_][]u8{ &one, &other };
    const bytes = try encode(testing.allocator, Its, .{ .name = "n", .origins = &origins, .empty = &.{}, .maybe = .{ .text = &one } });
    defer testing.allocator.free(bytes);
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator, said: []const u8) !void {
            const its = try decodeOwned(said, allocator, Its);
            defer its.deinit(allocator);
            try testing.expectEqualStrings("n", its.name);
            try testing.expectEqualStrings("https://b.test", its.origins[1]);
            try testing.expectEqualStrings("https://a.test", its.maybe.?.text);
        }
    }.run, .{bytes});
    // Every shorter message is none.
    for (0..bytes.len) |end| try testing.expectError(error.Malformed, decodeOwned(bytes[0..end], testing.allocator, Its));
}

test "a part of a union is the union but for what was left out" {
    const All = union(enum) { nothing, number: u32, here: *anyopaque, text: []const u8 };
    const Said = Part(All, &.{"here"});
    var place: u8 = 0;
    try testing.expect(partOf(Said, All{ .here = &place }) == null);
    const said = partOf(Said, All{ .text = "x" }).?;
    try testing.expectEqualStrings("x", wholeOf(All, said).text);
    const bytes = try encode(testing.allocator, Said, partOf(Said, All{ .number = 7 }).?);
    defer testing.allocator.free(bytes);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqual(7, (try decode(bytes, arena.allocator(), Said)).number);
}
