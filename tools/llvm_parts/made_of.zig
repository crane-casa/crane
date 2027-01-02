//! What the functions of a program are made of after LLVM's first optimization: each has in it
//! the functions that were copied there, and the place in the source that stands with an
//! instruction says of which function it is. From a recording of a release that says which of the
//! compiler's functions run (what_runs.zig; GitHub #2039).

const std = @import("std");
const bitstream = @import("bitstream.zig");
const split = @import("split.zig");
const cut = @import("cut.zig");
const records = @import("records.zig");
const Index = @import("what_runs.zig").Index;
const Abbreviations = bitstream.Abbreviations;
const Allocator = std.mem.Allocator;

pub const Error = cut.Error;

const place_in_source = 35;
/// The metadata that a place can be in, and a place: the numbers are a fact of LLVM's format (llvm/Bitcode/LLVMBitCodes.h).
const location = 7;
const function = 21;
const lexical_block = 22;
const lexical_block_of_file = 23;

/// The index of a file after the first optimization. `text`: that, and `bitstream.padding` zeros
/// after it.
pub fn indexOf(arena: Allocator, text: []const u8) Error!Index {
    const cutter: cut.Cutter = try .init(arena, text, 1, null, false);
    var self: Maker = .{ .arena = arena, .bytes = cutter.reader.bytes, .of_bodies = .{ .arena = arena }, .of_metadata = .{ .arena = arena }, .of_module = .{ .arena = arena }, .of_body = .init(arena) };
    var functions: std.ArrayList([]const u32) = .empty;
    // The tables stand before the bodies.
    for (cutter.pieces.items) |piece| switch (piece) {
        .block => |in| switch (in.block) {
            split.block.abbreviations => try self.learnAbbreviations(in),
            split.block.metadata => try self.learnMetadata(in),
            else => {},
        },
        .body => |body| {
            self.here.clearRetainingCapacity();
            try self.here.put(arena, try self.numberOf(cutter.values.items[body.of].name), {});
            try self.readBody(body.in);
            try functions.append(arena, try arena.dupe(u32, self.here.keys()));
        },
        else => {},
    };
    return .{ .names = self.names.keys(), .functions = functions.items };
}

const Maker = struct {
    arena: Allocator,
    bytes: []const u8,
    /// The abbreviations of the bodies' records, and of the metadata in them.
    of_bodies: Abbreviations,
    of_metadata: Abbreviations,
    /// The module's metadata: its block, the texts, whose numbers come first, and where the record
    /// of each other entry begins.
    module: ?split.Entered = null,
    of_module: Abbreviations,
    texts: std.ArrayList([]const u8) = .empty,
    nodes: std.ArrayList(usize) = .empty,
    fields: std.ArrayList(u64) = .empty,
    names: std.StringArrayHashMapUnmanaged(void) = .empty,
    /// The name's number of the function that a scope is in, by the scope; null: of none.
    scopes: std.AutoHashMapUnmanaged(u64, ?u32) = .empty,
    /// The numbers of the function that is read.
    here: std.AutoArrayHashMapUnmanaged(u32, void) = .empty,
    /// What only that function uses of the metadata stands in its body: most places of what was
    /// copied there. Their numbers come after the module's, the texts first.
    own_texts: std.ArrayList([]const u8) = .empty,
    own_nodes: std.ArrayList([]const u64) = .empty,
    own_scopes: std.AutoHashMapUnmanaged(u64, ?u32) = .empty,
    places_seen: std.AutoHashMapUnmanaged(u64, void) = .empty,
    of_body: std.heap.ArenaAllocator,

    fn numberOf(self: *Maker, name: []const u8) Error!u32 {
        return @intCast((try self.names.getOrPut(self.arena, name)).index);
    }

    /// The block of the abbreviations for the blocks inside: which block those of a definition
    /// are for is said before it.
    fn learnAbbreviations(self: *Maker, in: split.Entered) Error!void {
        var others: Abbreviations = .{ .arena = self.arena };
        var reader: bitstream.Reader = .{ .bytes = self.bytes, .at = in.at };
        var of: ?*Abbreviations = null;
        while (true) {
            if (reader.at >= in.end) return error.Malformed;
            switch (reader.bits(in.width)) {
                0 => return split.expectEnd(&reader, in),
                1 => return error.UnknownTable,
                2 => try (of orelse return error.Malformed).define(&reader),
                else => |id| {
                    try others.read(&reader, id, self.arena, &self.fields);
                    if (self.fields.items.len != 2 or self.fields.items[0] != 1) return error.UnknownTable;
                    of = switch (self.fields.items[1]) {
                        split.block.function => &self.of_bodies,
                        split.block.metadata => &self.of_metadata,
                        else => &others,
                    };
                },
            }
        }
    }

    fn learnMetadata(self: *Maker, in: split.Entered) Error!void {
        // Those for every such block would be the module's too, had they been before it.
        if (self.module != null or self.of_metadata.list.items.len > 0) return error.UnknownTable;
        self.module = in;
        const table = &self.of_module;
        const code = records.metadata_code;
        var reader: bitstream.Reader = .{ .bytes = self.bytes, .at = in.at };
        while (true) {
            if (reader.at >= in.end) return error.Malformed;
            const at = reader.at;
            switch (reader.bits(in.width)) {
                0 => return split.expectEnd(&reader, in),
                1 => return error.UnknownTable,
                2 => try table.define(&reader),
                else => |id| switch (try table.code(.{ .bytes = self.bytes, .at = at }, in.width)) {
                    code.strings => {
                        if (self.texts.items.len > 0 or self.nodes.items.len > 0) return error.UnknownTable;
                        try table.read(&reader, id, self.arena, &self.fields);
                        try self.readTexts(table.blob, self.arena, &self.texts);
                    },
                    // Where the others stand, a list with a name, and what a variable has: no entries.
                    38, 39, code.name, code.named, code.of_global => _ = try table.pass(&reader, id),
                    else => {
                        try self.nodes.append(self.arena, at);
                        _ = try table.pass(&reader, id);
                    },
                },
            }
        }
    }

    /// The texts of the record in `fields`: how many, and where they begin after their lengths.
    fn readTexts(self: *Maker, blob: @FieldType(Abbreviations, "blob"), arena: Allocator, texts: *std.ArrayList([]const u8)) Error!void {
        const fields = self.fields.items;
        if (fields.len != 3 or fields[2] > blob.to - blob.from) return error.Malformed;
        var lengths: bitstream.Reader = .{ .bytes = self.bytes, .at = blob.from * 8 };
        var at = blob.from + @as(usize, @intCast(fields[2]));
        for (0..@intCast(@min(fields[1], blob.to - blob.from))) |_| {
            const length: usize = @intCast(try lengths.vbr(6));
            if (length > blob.to - at or lengths.at > blob.to * 8) return error.Malformed;
            try texts.append(arena, self.bytes[at..][0..length]);
            at += length;
        }
    }

    fn readBody(self: *Maker, in: split.Entered) Error!void {
        self.own_texts = .empty;
        self.own_nodes = .empty;
        self.own_scopes = .empty;
        self.places_seen = .empty;
        _ = self.of_body.reset(.retain_capacity);
        var reader: bitstream.Reader = .{ .bytes = self.bytes, .at = in.at };
        while (true) {
            if (reader.at >= in.end) return error.Malformed;
            switch (reader.bits(in.width)) {
                0 => return,
                1 => {
                    const inner = try split.enter(&reader);
                    if (inner.block == split.block.metadata) try self.readMetadata(inner);
                    reader.at = inner.end;
                },
                2 => return error.UnknownTable,
                else => |id| {
                    try self.of_bodies.read(&reader, id, self.arena, &self.fields);
                    const place = self.fields.items;
                    // Its line and column, the scope, and the place where that was copied to.
                    if (place[0] != place_in_source or place.len < 5 or place[3] == 0) continue;
                    try self.addPlace(place[3] - 1, place[4]);
                },
            }
        }
    }

    fn readMetadata(self: *Maker, in: split.Entered) Error!void {
        const arena = self.of_body.allocator();
        var abbreviations: bitstream.Abbreviations = .{ .arena = arena };
        try abbreviations.list.appendSlice(arena, self.of_metadata.list.items);
        var reader: bitstream.Reader = .{ .bytes = self.bytes, .at = in.at };
        while (true) {
            if (reader.at >= in.end) return error.Malformed;
            switch (reader.bits(in.width)) {
                0 => return,
                1 => return error.UnknownTable,
                2 => try abbreviations.define(&reader),
                else => |id| {
                    try abbreviations.read(&reader, id, self.arena, &self.fields);
                    const fields = self.fields.items;
                    if (fields[0] != records.metadata_code.strings) {
                        try self.own_nodes.append(arena, try arena.dupe(u64, fields));
                        continue;
                    }
                    try self.readTexts(abbreviations.blob, arena, &self.own_texts);
                },
            }
        }
    }

    /// The function of a scope, and those that it was copied through on its way: one that is nothing
    /// but calls of others that were copied has no line of its own. `copied_to`: the number of a
    /// place and one more, or 0.
    fn addPlace(self: *Maker, scope: u64, copied_to: u64) Error!void {
        var in = scope;
        var next = copied_to;
        while (true) {
            if (try self.functionOf(in)) |number| try self.here.put(self.arena, number, {});
            if (next == 0 or (try self.places_seen.getOrPut(self.of_body.allocator(), next)).found_existing) return;
            const node = try self.nodeOf(next - 1);
            // Whether it is one of its own, its line and column, its scope, and again where that is.
            if (node[0] != location or node.len < 6) return error.Malformed;
            in = node[4];
            next = node[5];
        }
    }

    /// The number of the first that is a body's own.
    fn firstOwn(self: *const Maker) u64 {
        return self.texts.items.len + self.nodes.items.len;
    }

    /// The record of the metadata with that number. It stays until the body is read.
    fn nodeOf(self: *Maker, id: u64) Error![]const u64 {
        const shared = self.texts.items.len;
        if (id < shared) return error.Malformed;
        if (id < self.firstOwn()) {
            var reader: bitstream.Reader = .{ .bytes = self.bytes, .at = self.nodes.items[@intCast(id - shared)] };
            try self.of_module.read(&reader, reader.bits(self.module.?.width), self.arena, &self.fields);
            return self.of_body.allocator().dupe(u64, self.fields.items);
        }
        const i = id - self.firstOwn();
        const texts = self.own_texts.items.len;
        if (i < texts or i - texts >= self.own_nodes.items.len) return error.Malformed;
        return self.own_nodes.items[@intCast(i - texts)];
    }

    fn textOf(self: *Maker, id: u64) ?[]const u8 {
        if (id < self.texts.items.len) return self.texts.items[@intCast(id)];
        const first = self.firstOwn();
        return if (id >= first and id - first < self.own_texts.items.len) self.own_texts.items[@intCast(id - first)] else null;
    }

    fn functionOf(self: *Maker, scope: u64) Error!?u32 {
        const first_own = self.firstOwn();
        const known = if (scope < first_own) &self.scopes else &self.own_scopes;
        const known_in = if (scope < first_own) self.arena else self.of_body.allocator();
        if (known.get(scope)) |is| return is;
        // A scope that is in itself is in no function.
        try known.put(known_in, scope, null);
        const node = try self.nodeOf(scope);
        const is: ?u32 = switch (node[0]) {
            // After what it is in stand its name and the linker's, which one that is private in
            // its file can lack.
            function => for ([_]usize{ 4, 3 }) |i| {
                if (node.len <= i or node[i] == 0) continue;
                break try self.numberOf(self.textOf(node[i] - 1) orelse continue);
            } else null,
            lexical_block, lexical_block_of_file => if (node.len > 2 and node[2] > 0) try self.functionOf(node[2] - 1) else null,
            else => null,
        };
        try known.put(known_in, scope, is);
        return is;
    }
};

const testing = std.testing;
const samples = @import("parts_test.zig");

test "what a function is made of is the functions whose lines stand in it" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const index = try indexOf(arena, try bitstream.padded(arena, try samples.everything(arena)));
    // Each of the two has a line of a function that is no more, and that came by way of another one.
    try testing.expectEqual(@as(usize, 2), index.functions.len);
    for (index.functions, [_][]const u8{ "first", "everything.second__func_77" }) |numbers, name| {
        try testing.expectEqual(@as(usize, 3), numbers.len);
        for (numbers, [_][]const u8{ name, "everything.copied", "everything.between" }) |number, wanted| try testing.expectEqualStrings(wanted, index.names[number]);
    }
    // Without lines a function is made of itself, as far as anybody can say.
    const plain = try indexOf(arena, try bitstream.padded(arena, try (samples.Sample{}).text(arena)));
    try testing.expectEqual(@as(usize, 8), plain.functions.len);
    for (plain.functions) |numbers| try testing.expectEqual(@as(usize, 1), numbers.len);
}

test "a file that ends early or has another byte is refused, or it is not, and nothing worse" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const text = try samples.everything(state.allocator());
    const damaged = try bitstream.padded(state.allocator(), text);
    var prng: std.Random.DefaultPrng = .init(2039);
    for (0..300) |_| {
        const at = prng.random().uintLessThan(usize, text.len);
        const was = damaged[at];
        damaged[at] = prng.random().int(u8);
        defer damaged[at] = was;
        var round: std.heap.ArenaAllocator = .init(testing.allocator);
        defer round.deinit();
        _ = indexOf(round.allocator(), damaged) catch continue;
    }
}
