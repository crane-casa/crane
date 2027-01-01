//! lines.zig on a small file that Zig's own writer makes: what LLVM makes machine code of is
//! the same, and so is what a crash says; types and variables are gone.
//!
//! Both files are read with the reader of Zig's library, which shares nothing with
//! lines.zig, and said in words: every number of one of the metadata as what it stands for.

const std = @import("std");
const builtin = @import("builtin");
const Builder = std.zig.llvm.Builder;
const split = @import("split.zig");
const bitstream = @import("bitstream.zig");
const lines = @import("lines.zig");
const everything = @import("parts_test.zig").everything;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const block = split.block;

/// The numbers of the kinds of records that are asked for here (llvm/Bitcode/LLVMBitCodes.h).
const Kind = enum(u32) { value = 2, tuple = 3, place = 7, subrange = 13, enumerator, basic_type, file, derived_type, composite_type, type_of_function, unit, function, block, variable = 27, local_variable, expression, strings = 35, of_global, variable_with_expression, _ };

/// A file, in words.
const Said = struct {
    arena: Allocator,
    out: std.Io.Writer.Allocating,
    words: []const u8 = "",
    texts: std.ArrayList([]const u8) = .empty,
    nodes: std.ArrayList(struct { kind: Kind, values: []const u64 }) = .empty,
    /// The types: null, or for a function's whether it takes metadata.
    types: std.ArrayList(?bool) = .empty,
    metadata_type: ?usize = null,

    fn of(arena: Allocator, text: []const u8) !Said {
        var self: Said = .{ .arena = arena, .out = .init(arena) };
        var stream: std.Io.Reader = .fixed(text);
        var reader: std.zig.llvm.BitcodeReader = .init(arena, .{ .reader = &stream });
        try reader.checkMagic(split.magic);
        var path: std.ArrayList(u32) = .empty;
        // In a body: how many instructions it had that say something to the program, and whether the
        // last one was such a one.
        var instructions: usize = 0;
        var counts = true;
        var numbers: std.ArrayList(?usize) = .empty;
        var here: []const u64 = &.{};
        const w = &self.out.writer;
        while (try reader.next()) |item| switch (item) {
            .start_block => |b| {
                // What the blocks of a body are called says nothing to anybody.
                if (b.id == block.names_in_body and path.items.len == 2) {
                    try reader.skipBlock(b);
                    continue;
                }
                try path.append(arena, b.id);
                if (b.id == block.function) {
                    instructions = 0;
                    numbers = .empty;
                    here = &.{};
                }
                if (b.id != block.metadata) try w.print("block {d}\n", .{b.id});
            },
            .end_block => _ = path.pop(),
            .record => |r| {
                const in = path.items[path.items.len - 1];
                const in_body = std.mem.indexOfScalar(u32, path.items, block.function) != null;
                if (in == block.types and r.id != 1 and r.id != 19) {
                    if (r.id == 16) self.metadata_type = self.types.items.len;
                    const takes = r.id == 21 and self.metadata_type != null and std.mem.indexOfScalar(u64, r.operands[2..], self.metadata_type.?) != null;
                    try self.types.append(arena, if (r.id == 21) takes else null);
                }
                if (in == block.metadata) {
                    if (!in_body) try self.learn(r);
                    continue;
                }
                if (in == block.metadata_of_instructions) {
                    const with_instruction = r.operands.len % 2 == 1;
                    if (with_instruction) {
                        const number = numbers.items[@intCast(r.operands[0])] orelse return error.OfNoInstruction;
                        try w.print("instruction {d}", .{number});
                    } else try w.writeAll("function");
                    var i: usize = @intFromBool(with_instruction);
                    while (i < r.operands.len) : (i += 2) try w.print(" has {d}: {s}", .{ r.operands[i], try self.node(r.operands[i + 1]) });
                    try w.writeByte('\n');
                    continue;
                }
                if (in == block.function) switch (r.id) {
                    33, 35 => {
                        if (r.id == 35) here = try arena.dupe(u64, r.operands);
                        if (counts) try w.print("  at {s}\n", .{try self.place(here[0], here[1], here[2], here[3])});
                        continue;
                    },
                    1, 55 => {},
                    else => {
                        // A call's type stands behind its attributes and its flags, which say whether
                        // others follow.
                        const for_debugger = r.id == 34 and self.types.items[@intCast(r.operands[if (r.operands[1] & 1 << 17 != 0) 3 else 2])].?;
                        counts = !for_debugger;
                        try numbers.append(arena, if (counts) instructions else null);
                        if (!counts) continue;
                        instructions += 1;
                    },
                };
                try w.print("{d}:", .{r.id});
                for (r.operands) |value| try w.print(" {d}", .{value});
                if (r.blob.len > 0) try w.print(" {s}", .{r.blob});
                try w.writeByte('\n');
            },
        };
        self.words = self.out.written();
        return self;
    }

    fn learn(self: *Said, r: std.zig.llvm.BitcodeReader.Record) !void {
        switch (r.id) {
            35 => {
                // How many, where the first begins; their lengths are numbers of six bits.
                var reader: bitstream.Reader = .{ .bytes = try bitstream.padded(self.arena, r.blob) };
                var at: usize = @intCast(r.operands[1]);
                for (0..@intCast(r.operands[0])) |_| {
                    const length: usize = @intCast(try reader.vbr(6));
                    try self.texts.append(self.arena, try self.arena.dupe(u8, r.blob[at..][0..length]));
                    at += length;
                }
                // Zig's writer counts the zeros up to a whole word too.
                try testing.expect(at <= r.blob.len and r.blob.len - at < 4);
            },
            4 => {
                try self.out.writer.writeAll("list ");
                for (r.operands) |c| try self.out.writer.writeByte(@intCast(c));
            },
            10 => {
                for (r.operands) |id| try self.out.writer.print(" {s}", .{try self.node(id)});
                try self.out.writer.writeByte('\n');
            },
            36 => {},
            else => try self.nodes.append(self.arena, .{ .kind = @fromBackingInt(r.id), .values = try self.arena.dupe(u64, r.operands) }),
        }
    }

    const Node = error{ OutOfMemory, WriteFailed, OfNoInstruction, NotInWords };

    /// One of the metadata, by its number and one more; 0 is none.
    fn orNone(self: *const Said, id: u64) Node![]const u8 {
        return if (id == 0) "none" else self.node(id - 1);
    }

    fn node(self: *const Said, id: u64) Node![]const u8 {
        if (id < self.texts.items.len) return std.fmt.allocPrint(self.arena, "\"{s}\"", .{self.texts.items[@intCast(id)]});
        const n = self.nodes.items[@intCast(id - self.texts.items.len)];
        const v = n.values;
        return switch (n.kind) {
            .value => std.fmt.allocPrint(self.arena, "value {d} of type {d}", .{ v[1], v[0] }),
            .tuple => {
                var out: std.Io.Writer.Allocating = .init(self.arena);
                try out.writer.writeByte('(');
                for (v) |member| try out.writer.print(" {s}", .{try self.orNone(member)});
                try out.writer.writeAll(" )");
                return out.written();
            },
            .place => self.place(v[1], v[2], v[3] + 1, v[4]),
            .file => std.fmt.allocPrint(self.arena, "{s} in {s}", .{ try self.orNone(v[1]), try self.orNone(v[2]) }),
            .unit => std.fmt.allocPrint(self.arena, "unit of {s} by {s}, optimized {d}", .{ try self.orNone(v[2]), try self.orNone(v[3]), v[4] }),
            // Its names, its file and line, the line of its body, its flags and its unit.
            .function => std.fmt.allocPrint(self.arena, "{s} {s} of {s}:{d}, {d}, flags {d} {d}, {s}", .{ try self.orNone(v[2]), try self.orNone(v[3]), try self.orNone(v[4]), v[5], v[7], v[9], v[11], try self.orNone(v[12]) }),
            .block => self.orNone(v[1]),
            else => error.NotInWords,
        };
    }

    fn place(self: *const Said, line: u64, column: u64, scope: u64, copied_to: u64) Node![]const u8 {
        const itself = try std.fmt.allocPrint(self.arena, "{d}:{d} in [{s}]", .{ line, column, try self.orNone(scope) });
        return if (copied_to == 0) itself else std.fmt.allocPrint(self.arena, "{s}, copied to {s}", .{ itself, try self.node(copied_to - 1) });
    }
};

test "a file without types and variables makes the same program, and says the same of a crash" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try everything(arena);
    var counts: lines.Counts = .{};
    const made = try lines.without(arena, try bitstream.padded(arena, text), &counts);
    const before: Said = try .of(arena, text);
    const after: Said = try .of(arena, made);
    try testing.expectEqualStrings(before.words, after.words);
    // Five calls in each of the two functions say something of a variable.
    try testing.expectEqual(@as(usize, 10), counts.calls);
    // A place in a block of a function, and one of a function that was copied there.
    try testing.expect(std.mem.indexOf(u8, after.words, "  at 17:11 in [\"second__func_77\" \"everything.second__func_77\" of \"everything.zig\" in \"/src\":11, 11, flags ") != null);
    try testing.expect(std.mem.indexOf(u8, after.words, "  at 91:5 in [\"copied\" \"everything.copied\" of \"everything.zig\" in \"/src\":90, 90, flags ") != null);
    try testing.expect(std.mem.indexOf(u8, after.words, ", copied to 18:13 in [\"second__func_77\" ") != null);
    // What a branch is told of how likely it is stays at the branch.
    try testing.expect(std.mem.indexOf(u8, after.words, "( \"branch_weights\" value ") != null);

    // Of the kinds that stay there is what is asked for; of the others nothing.
    var functions: usize = 0;
    for (after.nodes.items) |n| switch (n.kind) {
        .value, .tuple, .place, .file => {},
        .unit => {
            // Lines only, with the full name of a function that was copied; and no enumerations,
            // no types, no variables.
            try testing.expectEqual(@as(u64, 2), n.values[8]);
            try testing.expectEqual(@as(u64, 1), n.values[17]);
            for (n.values[9..14]) |list| try testing.expectEqual(@as(u64, 0), list);
        },
        .function => {
            functions += 1;
            // In its file, with a type that says nothing.
            try testing.expectEqual(n.values[4], n.values[1]);
            const type_of = after.nodes.items[@intCast(n.values[6] - 1 - after.texts.items.len)];
            try testing.expectEqual(Kind.type_of_function, type_of.kind);
            try testing.expectEqual(@as(u64, 0), type_of.values[2]);
        },
        .type_of_function => {},
        else => return error.StillThere,
    };
    // The two, and the two that were copied.
    try testing.expectEqual(@as(usize, 4), functions);
    for ([_][]const u8{ "i32", "left", "all" }) |gone| {
        for (before.texts.items) |one| {
            if (std.mem.eql(u8, one, gone)) break;
        } else return error.WasNeverThere;
        for (after.texts.items) |one| try testing.expect(!std.mem.eql(u8, one, gone));
    }
    try testing.expect(made.len < text.len);
    try testing.expectEqual(counts.nodes_kept, after.nodes.items.len);
    try testing.expectEqual(counts.texts_kept, after.texts.items.len);
}

test "a file without debug information, and one that has no types any more, stay as they are" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const once = try lines.without(arena, try bitstream.padded(arena, try everything(arena)), null);
    const twice = try lines.without(arena, try bitstream.padded(arena, once), null);
    try testing.expectEqualSlices(u8, once, twice);

    var b: Builder = try .init(.{ .allocator = arena, .name = "stripped", .target = &builtin.target, .strip = true });
    const kind = try b.fnType(.i32, &.{.i32}, .normal);
    var wip: Builder.WipFunction = try .init(&b, .{ .function = try b.addFunction(kind, try b.strtabString("stripped.f"), .default), .strip = true });
    defer wip.deinit();
    wip.cursor = .{ .block = try wip.block(0, "") };
    _ = try wip.ret(try wip.bin(.add, wip.arg(0), try b.intValue(.i32, 2039), ""));
    try wip.finish();
    const text = std.mem.sliceAsBytes(try b.toBitcode(arena, .{ .name = "test", .version = .{ .major = 0, .minor = 17, .patch = 1 } }));
    const before: Said = try .of(arena, text);
    const after: Said = try .of(arena, try lines.without(arena, try bitstream.padded(arena, text), null));
    try testing.expectEqualStrings(before.words, after.words);
}

test "a file that ends early, or has what nobody knows, is refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try everything(arena);
    for ([_]usize{ 0, 3, 4, 64, text.len / 2 / 4 * 4, text.len - 4 }) |length| {
        if (lines.without(arena, try bitstream.padded(arena, text[0..length]), null)) |_| return error.Accepted else |_| {}
    }
    // Any byte may be another one: it is refused or it is not, and nothing worse.
    const damaged = try arena.dupe(u8, text);
    var prng: std.Random.DefaultPrng = .init(2039);
    for (0..400) |_| {
        const at = prng.random().uintLessThan(usize, damaged.len);
        const was = damaged[at];
        damaged[at] = prng.random().int(u8);
        defer damaged[at] = was;
        _ = lines.without(arena, try bitstream.padded(arena, damaged), null) catch continue;
    }
}
