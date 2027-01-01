//! The names of a program's errors by their values, out of the table that the compiler makes for
//! `@errorName` (Zig 0.17.1, src/codegen/llvm.zig `genErrorNames`), for tools/error_order.zig.
//!
//! The compiler numbers the names of errors in the order in which it comes to them. A new one in
//! the middle gives every one behind it another value, and with it other code to each function that
//! returns, compares or passes on one: of a release's 241,000 functions some 7,500, in all parts.

const std = @import("std");
const split = @import("split.zig");
const records = @import("records.zig");

const table = "__zig_error_name_table";

/// Writes a name on each line, that of the value 1 first. Nothing for a program without the table.
pub fn write(splitter: *split.Splitter, w: *std.Io.Writer) (split.Error || std.Io.Writer.Error)!void {
    const all = for (splitter.named.items, 0..) |n, value| {
        if (n.kind == .variable and n.of != 0 and std.mem.eql(u8, splitter.nameOf(value), table)) break try valuesOf(splitter, n.of);
    } else return;
    // An address and a length for each, and nothing for the value 0.
    for (all[@min(1, all.len)..]) |entry| {
        const pair = try valuesOf(splitter, entry);
        if (pair.len != 2 or pair[0] >= splitter.named.items.len) return error.Malformed;
        const text = try fieldsOf(splitter, splitter.named.items[@intCast(pair[0])].of);
        if (!records.isText(text[0])) return error.Malformed;
        for (text[1..]) |letter| if (letter != 0) try w.writeByte(std.math.cast(u8, letter) orelse return error.Malformed);
        try w.writeByte('\n');
    }
}

/// What a constant is made of.
fn valuesOf(splitter: *split.Splitter, value: u64) split.Error![]const u64 {
    const fields = try fieldsOf(splitter, value);
    return if (fields[0] == records.constant_code.aggregate) fields[1..] else error.Malformed;
}

fn fieldsOf(splitter: *split.Splitter, value: u64) split.Error![]const u64 {
    const first = splitter.named.items.len;
    if (value < first or value - first >= splitter.constants.at.items.len) return error.Malformed;
    return splitter.arena.dupe(u64, try splitter.again(&splitter.constants, splitter.constants.at.items[@intCast(value - first)]));
}

test "the names stand in the order of the values, and a program without errors has none" {
    const builtin = @import("builtin");
    const Builder = std.zig.llvm.Builder;
    const bitstream = @import("bitstream.zig");
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]bool{ true, false }) |has| {
        var b: Builder = try .init(.{ .allocator = arena, .name = "program", .target = &builtin.target });
        const slice = try b.structType(.normal, &.{ .ptr, .i64 });
        var entries: std.ArrayList(Builder.Constant) = .empty;
        try entries.append(arena, try b.undefConst(slice));
        for ([_][]const u8{ "OutOfMemory", "Z", "a name" }, 0..) |name, i| {
            const text = try b.addVariable(try b.strtabStringFmt("__anon_{d}", .{i}), try b.arrayType(name.len + 1, .i8), .default);
            try text.setInitializer(try b.stringConst(try b.fmt("{s}\x00", .{name})), &b);
            text.setMutability(.constant, &b);
            text.ptrConst(&b).global.setLinkage(.private, &b);
            try entries.append(arena, try b.structConst(slice, &.{ text.toConst(&b), try b.intConst(.i64, name.len) }));
        }
        const all = try b.addVariable(try b.strtabString(if (has) table else "other"), try b.arrayType(entries.items.len, slice), .default);
        try all.setInitializer(try b.arrayConst(try b.arrayType(entries.items.len, slice), entries.items), &b);
        all.setMutability(.constant, &b);
        const text = std.mem.sliceAsBytes(try b.toBitcode(arena, .{ .name = "test", .version = .{ .major = 0, .minor = 17, .patch = 1 } }));
        var splitter: split.Splitter = try .init(arena, try bitstream.padded(arena, text), 1, .{});
        var said: std.Io.Writer.Allocating = .init(arena);
        try write(&splitter, &said.writer);
        try testing.expectEqualStrings(if (has) "OutOfMemory\nZ\na name\n" else "", said.written());
    }
}
