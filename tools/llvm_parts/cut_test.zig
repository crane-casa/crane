//! cut.zig on small files that Zig's own writer makes: each thing is in one part and declared
//! in the others, what belongs together is together, and everything else is as it was.

const std = @import("std");
const bitstream = @import("bitstream.zig");
const split = @import("split.zig");
const cut = @import("cut.zig");
const samples = @import("parts_test.zig");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const block = split.block;
const module_code = split.module_code;
const linkage = split.linkage;

/// What a file says of its module, read with the reader of Zig's library, and the bytes of its
/// blocks, which that one does not give.
const Read = struct {
    /// Of each variable, function and second name its name, and its record without the code and
    /// the place of the name.
    values: std.ArrayList(struct { kind: u32, name: []const u8, fields: []const u64 }) = .empty,
    /// Every other record of the module's own.
    others: std.ArrayList([]const u64) = .empty,
    /// The bodies, and every other block of the module, by number.
    bodies: std.ArrayList([]const u8) = .empty,
    blocks: std.ArrayList(struct { id: u64, bytes: []const u8 }) = .empty,

    fn of(arena: Allocator, text: []const u8) !Read {
        var self: Read = .{};
        var stream: std.Io.Reader = .fixed(text);
        var theirs: std.zig.llvm.BitcodeReader = .init(arena, .{ .reader = &stream });
        try theirs.checkMagic(split.magic);
        var records: std.ArrayList(struct { u32, []const u64 }) = .empty;
        var names: []const u8 = "";
        while (try theirs.next()) |item| switch (item) {
            .start_block => |b| if (b.id != block.module and b.id != block.names) try theirs.skipBlock(b),
            .end_block => {},
            .record => |r| if (r.blob.len > 0) {
                names = try arena.dupe(u8, r.blob);
            } else try records.append(arena, .{ r.id, try arena.dupe(u64, r.operands) }),
        };
        for (records.items) |r| switch (r[0]) {
            module_code.function, module_code.variable, module_code.alias => try self.values.append(arena, .{ .kind = r[0], .name = names[@intCast(r[1][0])..][0..@intCast(r[1][1])], .fields = r[1][2..] }),
            else => try self.others.append(arena, r[1]),
        };
        // The blocks' bytes.
        var reader: bitstream.Reader = .{ .bytes = try bitstream.padded(arena, text), .at = 32 };
        while (reader.at + 64 <= reader.end()) {
            _ = reader.bits(2);
            const in = try split.enter(&reader);
            defer reader.at = in.end;
            if (in.block != block.module) continue;
            var abbreviations: bitstream.Abbreviations = .{ .arena = arena };
            while (true) switch (reader.bits(in.width)) {
                0 => break,
                1 => {
                    const inner = try split.enter(&reader);
                    const bytes = reader.slice(inner.at, inner.end);
                    if (inner.block == block.function) try self.bodies.append(arena, bytes) else try self.blocks.append(arena, .{ .id = inner.block, .bytes = bytes });
                    reader.at = inner.end;
                },
                2 => try abbreviations.define(&reader),
                else => |id| _ = try abbreviations.pass(&reader, id),
            };
        }
        return self;
    }

    fn isDefined(v: anytype) bool {
        return switch (v.kind) {
            module_code.function => v.fields[split.function_field.is_declaration - 2] == 0,
            module_code.variable => v.fields[split.variable_field.value - 2] != 0,
            else => true,
        };
    }

    fn linkageOf(v: anytype) u64 {
        const at: usize = switch (v.kind) {
            module_code.function => split.function_field.linkage,
            module_code.variable => split.variable_field.linkage,
            else => split.alias_field.linkage,
        };
        return v.fields[at - 2];
    }
};

fn partsOf(arena: Allocator, text: []const u8, count: u32) ![]const []const u8 {
    var cutter: cut.Cutter = try .init(arena, try bitstream.padded(arena, text), count, null);
    const parts = try arena.alloc([]const u8, count);
    for (parts, 0..) |*part, i| part.* = try arena.dupe(u8, try cutter.part(@intCast(i)));
    return parts;
}

test "each thing is in one part and declared in the others, and nothing else is another" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{ try samples.everything(arena), try (samples.Sample{}).text(arena) }) |text| {
        const whole: Read = try .of(arena, text);
        for ([_]u32{ 1, 2, 3, 8 }) |count| {
            const parts = try arena.alloc(Read, count);
            for (parts, try partsOf(arena, text, count)) |*read, part| read.* = try .of(arena, part);
            var bodies: usize = 0;
            for (parts, 0..) |part, number| {
                try testing.expectEqual(whole.values.items.len, part.values.items.len);
                // The tables stand as they stood. Assembly of the file's own is in the program once.
                try testing.expectEqual(whole.blocks.items.len, part.blocks.items.len);
                for (whole.blocks.items, part.blocks.items) |a, b| {
                    try testing.expectEqual(a.id, b.id);
                    try testing.expectEqualSlices(u8, a.bytes, b.bytes);
                }
                const assembly = whole.others.items.len - part.others.items.len;
                try testing.expect(assembly == 0 or number > 0 and assembly == 1);
                bodies += part.bodies.items.len;
            }
            try testing.expectEqual(whole.bodies.items.len, bodies);

            var body: usize = 0;
            var next = try arena.alloc(usize, count);
            @memset(next, 0);
            for (whole.values.items, 0..) |v, i| {
                var here: usize = 0;
                for (parts, 0..) |part, number| {
                    const p = part.values.items[i];
                    // What had no name has one.
                    if (v.name.len > 0) try testing.expectEqualStrings(v.name, p.name) else try testing.expect(std.mem.startsWith(u8, p.name, "__llvmsplit_unnamed"));
                    // Its type.
                    try testing.expectEqual(v.fields[0], p.fields[0]);
                    if (!Read.isDefined(v)) {
                        try testing.expectEqualSlices(u64, v.fields, p.fields);
                        continue;
                    }
                    const local = Read.linkageOf(v) == linkage.internal or Read.linkageOf(v) == linkage.private;
                    const defined = p.kind == v.kind and Read.isDefined(p);
                    here += @intFromBool(defined);
                    if (local or !defined) try testing.expectEqual(@as(u64, linkage.external), Read.linkageOf(p)) else try testing.expectEqual(Read.linkageOf(v), Read.linkageOf(p));
                    const visibility: usize = if (p.kind == module_code.function) split.function_field.visibility else split.variable_field.visibility;
                    if (local) try testing.expectEqual(@as(u64, split.hidden), p.fields[visibility - 2]);
                    if (defined and v.kind == module_code.function) {
                        try testing.expectEqualSlices(u8, whole.bodies.items[body], part.bodies.items[next[number]]);
                        next[number] += 1;
                    }
                }
                try testing.expectEqual(@as(usize, @intFromBool(Read.isDefined(v))), here);
                if (v.kind == module_code.function and Read.isDefined(v)) body += 1;
            }
        }
    }
}

test "a variable with the address of a block stands with its function, and a second name with what it is a name of" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]usize{ 2, 5, 7 }) |second| {
        const cutter: cut.Cutter = try .init(arena, try bitstream.padded(arena, try (samples.Sample{ .second_name_of = second }).text(arena)), 8, null);
        var jump: ?u32 = null;
        var of_jump: ?u32 = null;
        var name: ?cut.Value = null;
        for (cutter.values.items) |v| {
            if (std.mem.eql(u8, v.name, "sample.jump")) jump = v.part;
            // The function whose block it is.
            if (std.mem.eql(u8, v.name, "sample__struct_7.f__func_21207")) of_jump = v.part;
            if (std.mem.eql(u8, v.name, "second@name")) name = v;
        }
        try testing.expectEqual(of_jump.?, jump.?);
        try testing.expectEqual(cutter.values.items[@intCast(name.?.fields[1 + split.alias_field.named])].part, name.?.part);
    }
}

test "a file that ends early is refused, and so are more parts than anybody asks for" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try samples.everything(arena);
    for ([_]usize{ 0, 3, 4, 64, text.len / 2 / 4 * 4, text.len - 4 }) |length| {
        if (partsOf(arena, text[0..length], 2)) |_| return error.Accepted else |_| {}
    }
    try testing.expectError(error.TooManyParts, partsOf(arena, text, 0));
    try testing.expectError(error.TooManyParts, partsOf(arena, text, 1025));
    // Any byte may be another one: it is refused or it is not, and nothing worse.
    const damaged = try arena.dupe(u8, text);
    var prng: std.Random.DefaultPrng = .init(2039);
    for (0..400) |_| {
        const at = prng.random().uintLessThan(usize, damaged.len);
        const was = damaged[at];
        damaged[at] = prng.random().int(u8);
        defer damaged[at] = was;
        _ = partsOf(arena, damaged, 3) catch continue;
    }
}
