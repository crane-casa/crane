//! What the numbers in a record of LLVM's bitcode are numbers of (GitHub #1453): a type, a
//! value, a set of attributes. A part of a file has tables of its own, so each of those is
//! another number there, and every other number stays what it is.
//!
//! These are the records that Zig's compiler writes (std/zig/llvm/Builder.zig `toBitcode`,
//! ir.zig), with LLVM's own meaning (llvm/Bitcode/LLVMBitCodes.h), and those of constants that
//! LLVM writes itself (llvm/lib/Bitcode/Writer/BitcodeWriter.cpp, LLVM 22, Apache-2.0 with LLVM
//! Exceptions, THIRD_PARTY_NOTICES.md; cut.zig). A record that
//! is not here is refused: with a number left as it was, a program would be another one without a
//! word.

const std = @import("std");

pub const Error = error{
    Malformed,
    /// A record, or a form of one, that Zig writes in no program of Crane's.
    UnknownRecord,
};

/// What a number in a record is a number of.
pub const Kind = enum {
    type,
    /// A variable, a function, an alias or a constant of the module, or in a function's body
    /// a value of its own too.
    value,
    /// The same, as the distance from the next value's number back to it.
    back,
    /// The same with a sign, which is the lowest bit: a value may be one that follows.
    back_signed,
    /// One of the metadata.
    metadata,
    /// The same, one more than its number; 0 is none.
    metadata_or_none,
    /// The same, as `back`.
    metadata_back,
    /// A set of attributes for a function, one more than its number; 0 is none.
    attributes,
    /// A set of attributes for one parameter.
    group,
};

pub const type_code = struct {
    pub const count = 1;
    pub const nothing = 2;
    pub const array = 11;
    pub const vector = 12;
    pub const metadata = 16;
    pub const structure = 18;
    /// The name of the structure whose record follows.
    pub const structure_name = 19;
    pub const named_structure = 20;
    pub const function = 21;
    pub const target = 26;
};

/// Calls `visitor.one(kind, &number)` for each number in the record `values` of the table of
/// the types, its code first.
pub fn ofType(values: []u64, visitor: anytype) !void {
    const of = values[1..];
    switch (values[0]) {
        // void, float, double, label, opaque, integer, half, x86_fp80, fp128, ppc_fp128,
        // metadata, x86_mmx, token, bfloat, x86_amx, pointer
        2, 3, 4, 5, 6, 7, 10, 13, 14, 15, 16, 17, 22, 23, 24, 25 => {},
        type_code.array, type_code.vector => try visitor.one(.type, try at(of, 1)),
        type_code.structure, type_code.named_structure => {
            if (of.len == 0) return error.Malformed;
            for (of[1..]) |*t| try visitor.one(.type, t);
        },
        type_code.function => {
            if (of.len < 2) return error.Malformed;
            for (of[1..]) |*t| try visitor.one(.type, t);
        },
        type_code.target => {
            if (of.len == 0 or of[0] > of.len - 1) return error.Malformed;
            for (of[1..][0..@intCast(of[0])]) |*t| try visitor.one(.type, t);
        },
        else => return error.UnknownRecord,
    }
}

pub const constant_code = struct {
    pub const set_type = 1;
    pub const integer = 4;
    pub const aggregate = 7;
    pub const cast = 11;
    pub const block_address = 21;
};

/// Whether a constant's record with `code` is one of bytes, with or without a 0 at its end.
pub fn isText(code: u64) bool {
    return code == 8 or code == 9;
}

/// Whether a constant's record with `code` names anything beside its type: a number or a text
/// does not.
pub fn isOfOthers(code: u64) bool {
    return switch (code) {
        2, 3, 4, 5, 6, 8, 9, 22, 26 => false,
        else => true,
    };
}

/// The same for the table of the constants.
pub fn ofConstant(values: []u64, visitor: anytype) !void {
    const of = values[1..];
    switch (values[0]) {
        // null, undef, integer, wide integer, float, string, string with its end, a list of
        // numbers, poison
        2, 3, 4, 5, 6, 8, 9, 22, 26 => {},
        constant_code.set_type => try visitor.one(.type, try at(of, 0)),
        constant_code.aggregate => for (of) |*v| try visitor.one(.value, v),
        // An operation of two.
        10 => for (1..3) |i| try visitor.one(.value, try at(of, i)),
        constant_code.cast => {
            try visitor.one(.type, try at(of, 1));
            try visitor.one(.value, try at(of, 2));
        },
        // An address in something: the type that it goes through, then a type and a value each.
        12, 20 => {
            if (of.len < 3 or of.len % 2 == 0) return error.Malformed;
            try visitor.one(.type, &of[0]);
            for (0..(of.len - 1) / 2) |i| {
                try visitor.one(.type, &of[1 + 2 * i]);
                try visitor.one(.value, &of[2 + 2 * i]);
            }
        },
        // An element of a vector, and one put into it; elements of two vectors, of the same length
        // or of another; an operation of one.
        14 => for (0..2) |i| {
            try visitor.one(.type, try at(of, 2 * i));
            try visitor.one(.value, try at(of, 2 * i + 1));
        },
        15 => {
            for ([_]usize{ 0, 1, 3 }) |i| try visitor.one(.value, try at(of, i));
            try visitor.one(.type, try at(of, 2));
        },
        16 => for (0..3) |i| try visitor.one(.value, try at(of, i)),
        19 => {
            try visitor.one(.type, try at(of, 0));
            for (1..4) |i| try visitor.one(.value, try at(of, i));
        },
        25 => try visitor.one(.value, try at(of, 1)),
        // An address in something as LLVM writes it, and one with a range that it stays in.
        31, 32 => {
            const first: usize = if (values[0] == 32) 2 else 5;
            if (of.len < first or (of.len - first) % 2 != 0) return error.Malformed;
            if (values[0] == 31 and of[2] > 64) return error.UnknownRecord;
            try visitor.one(.type, &of[0]);
            var i = first;
            while (i < of.len) : (i += 2) {
                try visitor.one(.type, &of[i]);
                try visitor.one(.value, &of[i + 1]);
            }
        },
        // The address of a block, a function that a call goes to directly, one without its check.
        constant_code.block_address, 27, 29 => {
            try visitor.one(.type, try at(of, 0));
            try visitor.one(.value, try at(of, 1));
        },
        // Assembly.
        30 => try visitor.one(.type, try at(of, 0)),
        else => return error.UnknownRecord,
    }
}

/// Of a constant that is an address in something, the number of that; null for any other.
pub fn addressIn(values: []const u64) ?u64 {
    const i: usize = switch (values[0]) {
        12, 20 => 3,
        31 => 7,
        32 => 4,
        else => return null,
    };
    return if (i < values.len) values[i] else null;
}

/// The same for a function's or a call's attributes: a set for each parameter that has any.
pub fn ofList(values: []u64, visitor: anytype) !void {
    if (values[0] != 2) return error.UnknownRecord;
    for (values[1..]) |*group| try visitor.one(.group, group);
}

/// That nothing counts what a function does. No part is counted, so to LLVM they mean nothing. The
/// compiler gives them to more functions than ask for them: `std.debug.assert` does, and whoever has
/// it worked out while compiling gets them, but only the first who asks for just that; one that stays
/// between two changes of the source works each out again, and gave them to 13,000 functions where
/// 17 had them (Zig 0.17.1, src/Sema.zig `zirDisableInstrumentation`).
const marks = [_]u64{ @backingInt(Mark.nosanitize_coverage), @backingInt(Mark.skipprofile) };
const Mark = std.zig.llvm.Builder.Attribute.Kind;

/// Leaves those out of a set. One that has nothing else keeps them: none is empty.
pub fn withoutMarks(values: *std.ArrayList(u64)) error{ Malformed, UnknownRecord }!void {
    const all = values.items;
    if (all.len < 3) return error.UnknownRecord;
    var kept: usize = 3;
    var i: usize = 3;
    while (i < all.len) {
        const next = try nextInGroup(all, i);
        const is_mark = all[i] == 0 and std.mem.indexOfScalar(u64, &marks, all[i + 1]) != null;
        if (!is_mark) {
            std.mem.copyForwards(u64, all[kept..], all[i..next]);
            kept += next - i;
        }
        i = next;
    }
    if (kept > 3) values.shrinkRetainingCapacity(kept);
}

/// Where the attribute after the one at `i` of a set begins.
fn nextInGroup(values: []const u64, i: usize) error{ Malformed, UnknownRecord }!usize {
    const next = switch (values[i]) {
        0 => i + 2,
        1, 6 => i + 3,
        // Text, and text with a value: each ends with a 0.
        3, 4 => |kind| after: {
            var end = i + 1;
            for (0..@intCast(kind - 2)) |_| end = 1 + (std.mem.indexOfScalarPos(u64, values, end, 0) orelse return error.Malformed);
            break :after end;
        },
        else => return error.UnknownRecord,
    };
    return if (next > values.len) error.Malformed else next;
}

/// The same for such a set.
pub fn ofGroup(values: []u64, visitor: anytype) !void {
    if (values.len < 3 or values[0] != 3) return error.UnknownRecord;
    var i: usize = 3;
    while (i < values.len) {
        const next = try nextInGroup(values, i);
        if (values[i] == 6) try visitor.one(.type, &values[i + 2]);
        i = next;
    }
}

/// The same set without what it says of the processor that the program is for: how many numbers are left of it.
pub fn withoutProcessor(values: []u64) !usize {
    if (values.len < 3 or values[0] != 3) return error.UnknownRecord;
    var kept: usize = 3;
    var i: usize = 3;
    while (i < values.len) {
        const next = try nextInGroup(values, i);
        // `target-cpu`, `target-features` and `tune-cpu`, each with a text as its value.
        const is = values[i] == 4 and for ([_][]const u8{ "target-", "tune-cpu" }) |name| {
            if (next - i > name.len and for (name, values[i + 1 ..][0..name.len]) |c, v| {
                if (c != v) break false;
            } else true) break true;
        } else false;
        if (!is) {
            @memmove(values[kept..][0 .. next - i], values[i..next]);
            kept += next - i;
        }
        i = next;
    }
    return kept;
}

/// Which argument the set of attributes in `values`, a group's record, is of, from 0, where it says that
/// the function only reads through that address. Null: it says no such thing.
pub fn onlyRead(values: []const u64) !?u64 {
    if (values.len < 3 or values[0] != 3) return error.UnknownRecord;
    // 0 is what the function returns, and behind all arguments is the function itself.
    if (values[2] == 0 or values[2] > 64) return null;
    var i: usize = 3;
    while (i < values.len) : (i = try nextInGroup(values, i)) if (values[i] == 0 and i + 1 < values.len and values[i + 1] == @backingInt(Mark.readonly)) return values[2] - 1;
    return null;
}

pub const metadata_code = struct {
    pub const value = 2;
    pub const tuple = 3;
    /// The name of the list that follows, and that list.
    pub const name = 4;
    pub const named = 10;
    pub const attachment = 11;
    pub const unit = 20;
    pub const strings = 35;
    pub const of_global = 36;
};
/// Where the lists of its enumerations and variables stand in a unit's record, its code first.
pub const unit_field = struct {
    pub const enumerations = 10;
    pub const variables = 13;
};

/// The same for the metadata of the module, and for those that a body gives its instructions.
pub fn ofMetadata(values: []u64, visitor: anytype) !void {
    const code = metadata_code;
    const of = values[1..];
    // Those of a record that are metadata or 0.
    const those: []const u8 = switch (values[0]) {
        code.name, 29 => &.{},
        code.value => {
            try visitor.one(.type, try at(of, 0));
            return visitor.one(.value, try at(of, 1));
        },
        code.tuple => {
            for (of) |*number| try visitor.one(.metadata_or_none, number);
            return;
        },
        code.named => {
            for (of) |*number| try visitor.one(.metadata, number);
            return;
        },
        // What a variable or a function has, or an instruction of a body. The body's own has no
        // number before the pairs.
        code.of_global, code.attachment => {
            if (values[0] == code.of_global) try visitor.one(.value, try at(of, 0));
            for (0..of.len / 2) |i| try visitor.one(.metadata, &of[of.len - 1 - 2 * i]);
            return;
        },
        // A place in the source, in something.
        7 => {
            try visitor.one(.metadata, try at(of, 3));
            return visitor.one(.metadata_or_none, try at(of, 4));
        },
        // A range, an enumerator, a basic type, a file, a type made of others, one of several, a
        // function's; a unit, a function, a block; a variable of the program and of a function,
        // and one with what is done to it.
        13 => &.{ 1, 2, 3, 4 },
        14, 15, 19 => &.{2},
        16 => &.{ 1, 2, 4 },
        17 => &.{ 2, 3, 5, 6, 11 },
        18 => &.{ 2, 3, 5, 6, 11, 13, 14, 15, 16, 17, 18, 19, 20, 21 },
        code.unit => &.{ 2, 3, 5, 7, 9, 10, 11, 12, 13, 15, 20, 21 },
        21 => &.{ 1, 2, 3, 4, 6, 8, 12, 13, 14, 15, 17, 18, 19 },
        22, 37 => &.{ 1, 2 },
        27 => &.{ 1, 2, 3, 4, 6, 9, 10, 12 },
        28 => &.{ 1, 2, 3, 5, 9 },
        else => return error.UnknownRecord,
    };
    for (those) |i| try visitor.one(.metadata_or_none, try at(of, i));
}

pub const body_code = struct {
    /// How many blocks it has.
    pub const blocks = 1;
    pub const returned = 10;
    pub const on_stack = 19;
    /// A place in what an address is of.
    pub const place_in = 43;
    pub const call = 34;
    const jump = 11;
    const chooses = 12;
    const nowhere = 15;
    const jumps_by_address = 31;
    const by_block = 16;
};

/// Whether a record in a body is the last of its block.
pub fn isEnd(code: u64) bool {
    return switch (code) {
        body_code.returned, body_code.jump, body_code.chooses, body_code.nowhere, body_code.jumps_by_address => true,
        else => false,
    };
}

/// Whether a record in a body may be there only with debug information, which the rest of it says.
pub fn mayBeOfDebugger(code: u64) bool {
    return code == body_code.call or code == body_code.jump or code == body_code.by_block;
}

/// Whether a record in a body always goes to the same block.
pub fn isJump(values: []const u64) bool {
    return values[0] == body_code.jump and values.len == 2;
}

/// Where the last record of a block goes to.
pub fn goesTo(values: []const u64, gpa: std.mem.Allocator, to: *std.ArrayList(u32)) !void {
    for (values, 0..) |v, i| if (isBlock(values, i)) try to.append(gpa, std.math.cast(u32, v) orelse return error.Malformed);
}

/// Whether number `i` of a record in a body, its code first, is that of a block.
pub fn isBlock(values: []const u64, i: usize) bool {
    return switch (values[0]) {
        body_code.jump => i == 1 or i == 2,
        // After the type and what is asked comes the block for any other, and then one after each constant.
        body_code.chooses => i >= 3 and i % 2 == 1,
        body_code.jumps_by_address => i >= 3,
        body_code.by_block => i >= 3 and i % 2 == 1,
        else => false,
    };
}

/// Whether what a record in a body makes is another value: where it says what comes from each block, and that is one.
pub fn isAnother(values: []const u64) bool {
    return values[0] == body_code.by_block and values.len == 4;
}

/// Which one, when the record's own has the number `next`. It may stand after it.
pub fn whichOther(values: []const u64, next: u32) !u32 {
    return signedFrom(next, values[2]);
}

/// The value that is `far` before the one that is made next; the last bit says that it is behind it.
pub fn signedFrom(next: u32, far: u64) !u32 {
    const by = std.math.cast(u32, far >> 1) orelse return error.Malformed;
    return if (far & 1 == 0) next -% by else next +% by;
}
/// The bit of a call's flags that says that the type of what is called stands in it. Before it is the
/// calling convention, after the bit of a last call.
pub const call_with_type = 1 << 15;

/// Whether a record in a body loads something, whose address is all that it names; also atomically.
pub fn isLoad(code: u64) bool {
    return code == 20 or code == 41;
}

/// Whether a record in a body only says where in the source it is.
pub fn isLocation(code: u64) bool {
    return code == 33 or code == 35;
}
/// The bit of a call's flags that says that a set of flags for its numbers follows.
const call_has_fast_math = 1 << 17;

/// Where the type of the called function stands in a call's record, its code first.
pub fn calledType(values: []const u64) !usize {
    if (values.len < 5) return error.Malformed;
    return if (values[2] & call_has_fast_math != 0) 4 else 3;
}

/// The same for a function's body. `metadata`: for a call, whether the called function takes
/// metadata, which are numbers of another kind.
pub fn ofBody(values: []u64, metadata: ?[]const bool, visitor: anytype) !void {
    const of = values[1..];
    const Form = struct { types: []const u8 = &.{}, values: []const u8 = &.{} };
    const form: Form = switch (values[0]) {
        // How many blocks it has, the place in the source again, a fence, what a call is told
        // beside its arguments ("cold": the only one, and nothing goes with it), unreachable
        1, 15, 33, 36 => .{},
        55 => if (of.len == 1) .{} else return error.UnknownRecord,
        // The place in the source.
        35 => {
            for (2..4) |i| try visitor.one(.metadata_or_none, try at(of, i));
            return;
        },
        // An operation of two, a comparison, an element of a vector, something stored, also
        // atomically, and changed atomically
        2, 6, 28, 44, 45, 59 => .{ .values = &.{ 0, 1 } },
        3, 20, 41 => .{ .types = &.{1}, .values = &.{0} },
        7, 8, 29, 46 => .{ .values = &.{ 0, 1, 2 } },
        10 => if (of.len == 0) .{} else .{ .values = &.{0} },
        11 => if (of.len == 1) .{} else .{ .values = &.{2} },
        26, 56 => .{ .values = &.{0} },
        27 => .{ .values = &.{ 0, 1 } },
        31 => .{ .types = &.{0}, .values = &.{1} },
        23 => .{ .types = &.{ 0, 2 }, .values = &.{1} },
        // A switch: a constant and a block for each case.
        12 => {
            if (of.len < 3 or of.len % 2 == 0) return error.Malformed;
            try visitor.one(.type, &of[0]);
            try visitor.one(.back, &of[1]);
            for (0..(of.len - 3) / 2) |i| try visitor.one(.value, &of[3 + 2 * i]);
            return;
        },
        // What a value is by the block that one comes from.
        16 => {
            try visitor.one(.type, try at(of, 0));
            for (0..(of.len - 1) / 2) |i| try visitor.one(.back_signed, &of[1 + 2 * i]);
            return;
        },
        19 => {
            for (0..2) |i| try visitor.one(.type, try at(of, i));
            return visitor.one(.value, try at(of, 2));
        },
        43 => {
            try visitor.one(.type, try at(of, 1));
            if (of.len < 3) return error.Malformed;
            for (of[2..]) |*v| try visitor.one(.back, v);
            return;
        },
        body_code.call => {
            const called = try calledType(values);
            try visitor.one(.attributes, &of[0]);
            try visitor.one(.type, &values[called]);
            if (called + 1 >= values.len) return error.Malformed;
            try visitor.one(.back, &values[called + 1]);
            const arguments = values[called + 2 ..];
            for (arguments, 0..) |*v, i| try visitor.one(if (metadata != null and i < metadata.?.len and metadata.?[i]) .metadata_back else .back, v);
            return;
        },
        else => return error.UnknownRecord,
    };
    for (form.types) |i| try visitor.one(.type, try at(of, i));
    for (form.values) |i| try visitor.one(.back, try at(of, i));
}

/// Whether the instruction of record `code` makes a value, which takes the next number. For a
/// call the called function says it.
pub fn makesValue(code: u64) bool {
    return switch (code) {
        2, 3, 6, 7, 8, 16, 19, 20, 23, 26, 27, 28, 29, 41, 43, 46, 56, 59 => true,
        else => false,
    };
}

fn at(values: []u64, i: usize) error{Malformed}!*u64 {
    return if (i < values.len) &values[i] else error.Malformed;
}

const testing = std.testing;

/// Writes down what it is shown.
const Seen = struct {
    of: []const u64,
    text: std.ArrayList(u8) = .empty,

    pub fn one(self: *Seen, kind: Kind, number: *u64) !void {
        const i = (@intFromPtr(number) - @intFromPtr(self.of.ptr)) / @sizeOf(u64);
        try self.text.print(testing.allocator, "{s}{t} {d}", .{ if (self.text.items.len > 0) ", " else "", kind, i });
    }
};

fn expectSeen(expected: []const u8, comptime of: enum { type, constant, group, list, metadata, body }, values: []const u64, metadata: ?[]const bool) !void {
    const record = try testing.allocator.dupe(u64, values);
    defer testing.allocator.free(record);
    var seen: Seen = .{ .of = record };
    defer seen.text.deinit(testing.allocator);
    switch (of) {
        .type => try ofType(record, &seen),
        .constant => try ofConstant(record, &seen),
        .group => try ofGroup(record, &seen),
        .list => try ofList(record, &seen),
        .metadata => try ofMetadata(record, &seen),
        .body => try ofBody(record, metadata, &seen),
    }
    try testing.expectEqualStrings(expected, seen.text.items);
}

test "what is said of counting is in no set of attributes, unless it is all that the set has" {
    var values: std.ArrayList(u64) = .empty;
    defer values.deinit(testing.allocator);
    const no_coverage = 76;
    const no_profile = 85;
    // `nounwind`, one with a value whose value is the number of a mark, and a text.
    try values.appendSlice(testing.allocator, &.{ 3, 7, 0, 0, no_coverage, 0, 18, 1, 81, no_coverage, 0, no_profile, 3, 'a', 0 });
    try withoutMarks(&values);
    try testing.expectEqualSlices(u64, &.{ 3, 7, 0, 0, 18, 1, 81, no_coverage, 3, 'a', 0 }, values.items);
    values.clearRetainingCapacity();
    try values.appendSlice(testing.allocator, &.{ 3, 7, 0, 0, no_profile });
    try withoutMarks(&values);
    try testing.expectEqualSlices(u64, &.{ 3, 7, 0, 0, no_profile }, values.items);
    values.clearRetainingCapacity();
    try values.appendSlice(testing.allocator, &.{ 3, 7, 0, 1, 81 });
    try testing.expectError(error.Malformed, withoutMarks(&values));
}

test "the numbers of other tables in each kind of record" {
    try expectSeen("", .type, &.{ 7, 32 }, null);
    try expectSeen("type 2", .type, &.{ 11, 8, 3 }, null);
    try expectSeen("type 2, type 3", .type, &.{ 20, 1, 3, 4 }, null);
    try expectSeen("type 2, type 3, type 4", .type, &.{ 21, 0, 1, 2, 3 }, null);
    try expectSeen("type 2", .type, &.{ 26, 1, 5, 9, 9 }, null);

    try expectSeen("", .constant, &.{ 4, 18 }, null);
    try expectSeen("value 1, value 2", .constant, &.{ 7, 5, 6 }, null);
    try expectSeen("type 2, value 3", .constant, &.{ 11, 10, 3, 77 }, null);
    try expectSeen("type 1, type 2, value 3, type 4, value 5", .constant, &.{ 20, 1, 2, 3, 4, 5 }, null);

    // One with a value, one with a type, a text, and a text with a value.
    try expectSeen("type 8", .group, &.{ 3, 7, 0, 1, 81, 16, 6, 69, 12, 3, 'a', 0, 4, 'b', 0, 'c', 0 }, null);

    try expectSeen("group 1, group 2", .list, &.{ 2, 0, 5 }, null);

    try expectSeen("type 1, value 2", .metadata, &.{ 2, 3, 4 }, null);
    try expectSeen("metadata_or_none 1, metadata_or_none 2", .metadata, &.{ 3, 0, 9 }, null);
    try expectSeen("metadata 4, metadata_or_none 5", .metadata, &.{ 7, 0, 12, 3, 8, 0, 0 }, null);
    try expectSeen("metadata 2", .metadata, &.{ 11, 0, 5 }, null);
    try expectSeen("metadata 5, metadata 3", .metadata, &.{ 11, 77, 0, 5, 2, 6 }, null);
    try expectSeen("value 1, metadata 3", .metadata, &.{ 36, 4, 0, 5 }, null);
    try expectSeen("metadata_or_none 2, metadata_or_none 3", .metadata, &.{ 37, 0, 5, 6 }, null);

    try expectSeen("back 1, back 2", .body, &.{ 2, 5, 6, 0 }, null);
    try expectSeen("metadata_or_none 3, metadata_or_none 4", .body, &.{ 35, 9, 1, 5, 0, 0 }, null);
    try expectSeen("type 1, back 2, value 4, value 6", .body, &.{ 12, 3, 1, 0, 90, 1, 91, 2 }, null);
    try expectSeen("type 1, back_signed 2, back_signed 4", .body, &.{ 16, 3, 4, 0, 7, 1 }, null);
    try expectSeen("type 1, type 2, value 3", .body, &.{ 19, 3, 4, 90, 64 }, null);
    try expectSeen("attributes 1, type 3, back 4, back 5, back 6", .body, &.{ 34, 2, 1 << 15, 9, 100, 1, 2 }, null);
    try expectSeen("attributes 1, type 4, back 5, back 6", .body, &.{ 34, 2, 1 << 17, 127, 9, 100, 1 }, null);
    try expectSeen("attributes 1, type 3, back 4, metadata_back 5, back 6", .body, &.{ 34, 2, 1 << 15, 9, 100, 1, 2 }, &.{ true, false });
    try expectSeen("", .body, &.{10}, null);
}

test "a record that is not known, or too short, is refused" {
    var none: Seen = .{ .of = &.{} };
    for ([_][]const u64{ &.{ 13, 1, 2 }, &.{ 9, 1 }, &.{ 55, 1, 2 } }) |known_to_llvm| {
        const record = try testing.allocator.dupe(u64, known_to_llvm);
        defer testing.allocator.free(record);
        try testing.expectError(error.UnknownRecord, ofBody(record, null, &none));
    }
    var short = [_]u64{ 34, 1, 0, 3 };
    try testing.expectError(error.Malformed, ofBody(&short, null, &none));
    var pointer = [_]u64{ 8, 1, 0 };
    try testing.expectError(error.UnknownRecord, ofType(&pointer, &none));
}
