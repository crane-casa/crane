//! A release's code after the last of LLVM's optimizations, in several files, so that the
//! machine code of each is made by a process of its own (GitHub #2039).
//!
//! The linker can do that in one process (`--lto-partitions`): it writes a copy of its share
//! for each thread, and holds the whole program beside them all, and what each thread needs.
//! That was more than twice the memory of the optimization itself. Here the optimization ends
//! first and leaves its file (`--lto-emit-llvm`), and this divides it as the linker does
//! (llvm/lib/Transforms/Utils/SplitModule.cpp):
//!
//! - The body of a function and the value of a variable are in one part. Every other part has
//!   a declaration of it.
//! - What only the file knew is hidden, and known to the link.
//! - Things that LLVM keeps together stay together: a group of which the linker takes one
//!   (COMDAT), a second name with what it is a name of, and a variable that has the address
//!   of a block of a function with that function.
//!
//! All tables of the module are in each part as they were, and a body is copied bit for bit:
//! no number in it changes. split.zig gives each part tables of its own, so that a part stays
//! the same when another one changes. It has to know every record of a body for that; this
//! one reads the records of the module alone, and what it does not know there it refuses.

const std = @import("std");
const bitstream = @import("bitstream.zig");
const split = @import("split.zig");
const block = split.block;
const module_code = split.module_code;
const linkage = split.linkage;
const Reader = bitstream.Reader;
const Writer = bitstream.Writer;
const Allocator = std.mem.Allocator;

pub const Error = split.Error || error{
    /// A part that `asked` names is none, or a name in it is no name of the file.
    UnknownPart,
};

/// Blocks that split.zig never meets: LLVM's own (llvm/Bitcode/LLVMBitCodes.h).
const identification = 13;
/// Where each body stands, by the number of its function. Without it a reader finds them in the order
/// of their functions, as in the compiler's own file.
const places_of_bodies = 14;
/// What a link needs to know of the file before it reads it: it makes that anew.
const table_for_the_link = 25;

/// Fields that split.zig has no need of.
const function_field = struct {
    const comdat = 14;
};
const variable_field = struct {
    const comdat = 13;
};

/// A variable, a function or a second name, in the order of the values' numbers.
pub const Value = struct {
    /// Its record, the code first.
    fields: []u64,
    defined: bool,
    /// Only the file knows it.
    local: bool,
    comdat: u64 = 0,
    name: []const u8,
    part: u32 = 0,

    fn kind(self: Value) u64 {
        return self.fields[0];
    }
};

/// What stands in the module, in its order.
const Piece = union(enum) {
    /// Bits that are in every part as they are.
    copied: struct { from: usize, to: usize },
    /// A block that is.
    block: split.Entered,
    /// Assembly of the file's own, which the program has once.
    assembly: struct { from: usize, to: usize },
    value: u32,
    /// The body of the function with that number.
    body: struct { of: u32, in: split.Entered },
};

pub const Cutter = struct {
    arena: Allocator,
    reader: Reader,
    parts: u32,
    out: Writer,
    before: ?split.Entered = null,
    module: split.Entered = undefined,
    of_module: bitstream.Abbreviations,
    pieces: std.ArrayList(Piece) = .empty,
    values: std.ArrayList(Value) = .empty,
    names: []const u8 = "",
    /// Names for those that had none, behind the file's own.
    more_names: std.ArrayList(u8) = .empty,
    /// The abbreviations that the table of the constants has from the block of those for all.
    of_constants: bitstream.Abbreviations,
    /// Of a constant that is the address of a block, or is made of one: its function.
    block_of: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    fields: std.ArrayList(u64) = .empty,

    /// `text`: the file, with `bitstream.padding` zeros after it. `asked`: which part a name is
    /// asked to be in; what is not in it goes by its name.
    pub fn init(arena: Allocator, text: []const u8, parts: u32, asked: ?*const std.StringHashMapUnmanaged(u32)) Error!Cutter {
        if (parts == 0 or parts > 1024) return error.TooManyParts;
        var self: Cutter = .{ .arena = arena, .reader = .{ .bytes = text }, .parts = parts, .out = .{ .gpa = arena }, .of_module = .{ .arena = arena }, .of_constants = .{ .arena = arena } };
        try self.learn();
        try self.deal(asked);
        return self;
    }

    // ---- What the file has ----

    fn learn(self: *Cutter) Error!void {
        const length = self.reader.bytes.len - bitstream.padding;
        if (!std.mem.startsWith(u8, self.reader.bytes[0..length], split.magic) or length % 4 != 0) return error.Malformed;
        self.reader.at = 32;
        var met = false;
        var named = false;
        while (self.reader.at + 64 <= self.reader.end()) {
            if (self.reader.bits(2) != 1) return error.Malformed;
            const in = try split.enter(&self.reader);
            switch (in.block) {
                identification => {
                    if (met or self.before != null) return error.UnknownTable;
                    self.before = in;
                },
                block.module => {
                    if (met) return error.UnknownTable;
                    met = true;
                    self.module = in;
                    try self.learnModule();
                },
                block.names => {
                    if (named) return error.UnknownTable;
                    named = true;
                    self.names = try split.blobOf(self.arena, &self.reader, in);
                },
                table_for_the_link => {},
                else => return error.UnknownTable,
            }
            self.reader.at = in.end;
        }
        if (self.reader.at != self.reader.end() or !met or !named) return error.Malformed;
        var unnamed: usize = 0;
        for (self.values.items) |*v| {
            const at, const len = .{ v.fields[1], v.fields[2] };
            if (at > self.names.len or len > self.names.len - at) return error.Malformed;
            v.name = self.names[@intCast(at)..][0..@intCast(len)];
            if (len > 0 or !v.defined) continue;
            // As LLVM names them, when it divides a program.
            v.name = if (unnamed == 0) "__llvmsplit_unnamed" else try std.fmt.allocPrint(self.arena, "__llvmsplit_unnamed.{d}", .{unnamed});
            unnamed += 1;
            v.fields[1] = self.names.len + self.more_names.items.len;
            v.fields[2] = v.name.len;
            try self.more_names.appendSlice(self.arena, v.name);
        }
    }

    fn learnModule(self: *Cutter) Error!void {
        const in = self.module;
        var of_bodies: u32 = 0;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const start = self.reader.at;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => break,
                1 => {
                    const inner = try split.enter(&self.reader);
                    switch (inner.block) {
                        block.abbreviations => {
                            try self.learnAbbreviations(inner);
                            try self.pieces.append(self.arena, .{ .block = inner });
                        },
                        block.groups, block.lists, block.metadata, block.types, block.told, block.metadata_kinds, block.scopes => try self.pieces.append(self.arena, .{ .block = inner }),
                        block.constants => {
                            try self.learnConstants(inner);
                            try self.pieces.append(self.arena, .{ .block = inner });
                        },
                        // The bodies stand in the order of their functions.
                        block.function => {
                            while (of_bodies < self.values.items.len) : (of_bodies += 1) {
                                const v = self.values.items[of_bodies];
                                if (v.kind() == module_code.function and v.defined) break;
                            } else return error.Malformed;
                            try self.pieces.append(self.arena, .{ .body = .{ .of = of_bodies, .in = inner } });
                            of_bodies += 1;
                        },
                        places_of_bodies => {},
                        else => return error.UnknownTable,
                    }
                    self.reader.at = inner.end;
                },
                2 => {
                    try self.of_module.define(&self.reader);
                    try self.pieces.append(self.arena, .{ .copied = .{ .from = start, .to = self.reader.at } });
                },
                else => {
                    try self.of_module.read(&self.reader, id, self.arena, &self.fields);
                    const here = .{ .from = start, .to = self.reader.at };
                    switch (self.fields.items[0]) {
                        module_code.function, module_code.variable, module_code.alias => {
                            try self.pieces.append(self.arena, .{ .value = @intCast(self.values.items.len) });
                            try self.learnValue();
                        },
                        module_code.version, module_code.triple, module_code.data_layout, module_code.section, module_code.source, module_code.sections_to_keep_one_of => try self.pieces.append(self.arena, .{ .copied = .{ .from = here.from, .to = here.to } }),
                        module_code.assembly => try self.pieces.append(self.arena, .{ .assembly = .{ .from = here.from, .to = here.to } }),
                        module_code.function_places => {},
                        else => return error.UnknownTable,
                    }
                },
            }
        }
        try split.expectEnd(&self.reader, in);
        while (of_bodies < self.values.items.len) : (of_bodies += 1) {
            const v = self.values.items[of_bodies];
            if (v.kind() == module_code.function and v.defined) return error.Malformed;
        }
    }

    fn learnValue(self: *Cutter) Error!void {
        const count: usize, const link: usize = switch (self.fields.items[0]) {
            module_code.function => .{ split.function_field.preemption + 1, split.function_field.linkage },
            module_code.variable => .{ split.variable_field.preemption + 1, split.variable_field.linkage },
            else => .{ split.alias_field.count, split.alias_field.linkage },
        };
        // Of a variable of which there is no more to say the record ends after its section: the rest is 0.
        if (self.fields.items[0] == module_code.variable and self.fields.items.len > split.variable_field.linkage + 3) {
            while (self.fields.items.len < 1 + count) try self.fields.append(self.arena, 0);
        }
        const fields = try self.arena.dupe(u64, self.fields.items);
        const values = fields[1..];
        if (values.len < count) return error.Malformed;
        const defined = switch (fields[0]) {
            module_code.function => values[split.function_field.is_declaration] == 0,
            module_code.variable => values[split.variable_field.value] != 0,
            else => true,
        };
        try self.values.append(self.arena, .{
            .fields = fields,
            .defined = defined,
            .local = values[link] == linkage.internal or values[link] == linkage.private,
            .comdat = switch (fields[0]) {
                module_code.function => values[function_field.comdat],
                module_code.variable => values[variable_field.comdat],
                else => 0,
            },
            .name = "",
        });
    }

    /// Of the constants only which are, or are made of, the address of a block.
    fn learnConstants(self: *Cutter, in: split.Entered) Error!void {
        var next: u64 = self.values.items.len;
        // Those that are made of others: a constant may stand before what it is made of.
        var made: std.ArrayList(struct { id: u64, of: []const u64 }) = .empty;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const start = self.reader.at;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => break,
                1 => return error.UnknownTable,
                2 => try self.of_constants.define(&self.reader),
                else => {
                    const of = try self.of_constants.code(.{ .bytes = self.reader.bytes, .at = start }, in.width);
                    switch (of) {
                        // A type for those that follow. Then none, undefined, numbers, texts and lists of numbers.
                        1, 2, 3, 4, 5, 6, 8, 9, 22, 26 => _ = try self.of_constants.pass(&self.reader, id),
                        else => {
                            try self.of_constants.read(&self.reader, id, self.arena, &self.fields);
                            const values = self.fields.items[1..];
                            if (of == address_of_block) {
                                if (values.len != 3 or values[1] >= self.values.items.len) return error.Malformed;
                                try self.block_of.put(self.arena, next, @intCast(values[1]));
                            } else try made.append(self.arena, .{ .id = next, .of = try self.arena.dupe(u64, values) });
                        },
                    }
                    next += @intFromBool(of != 1);
                },
            }
        }
        try split.expectEnd(&self.reader, in);
        // Whatever number of such a constant's record is that of an address of a block, or of what is
        // made of one: a type with the same number keeps two things together that need not be.
        var more = self.block_of.count() > 0;
        while (more) {
            more = false;
            for (made.items) |m| for (m.of) |v| if (self.block_of.get(v)) |function| {
                const known = try self.block_of.getOrPut(self.arena, m.id);
                if (known.found_existing) {
                    if (known.value_ptr.* != function) return error.UnknownRecord;
                } else {
                    known.value_ptr.* = function;
                    more = true;
                }
            };
        }
    }
    const address_of_block = 21;

    /// The block of the abbreviations for other blocks: those of the constants.
    fn learnAbbreviations(self: *Cutter, in: split.Entered) Error!void {
        var others: bitstream.Abbreviations = .{ .arena = self.arena };
        var of: ?*bitstream.Abbreviations = null;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => break,
                1 => return error.UnknownTable,
                2 => try (of orelse return error.Malformed).define(&self.reader),
                else => {
                    var ignored: bitstream.Abbreviations = .{ .arena = self.arena };
                    try ignored.read(&self.reader, id, self.arena, &self.fields);
                    // Which block those after it are for. The other records are names.
                    if (self.fields.items[0] != 1) continue;
                    if (self.fields.items.len != 2) return error.Malformed;
                    of = if (self.fields.items[1] == block.constants) &self.of_constants else &others;
                },
            }
        }
        try split.expectEnd(&self.reader, in);
    }

    // ---- Which part has what ----

    fn deal(self: *Cutter, asked: ?*const std.StringHashMapUnmanaged(u32)) Error!void {
        const values = self.values.items;
        var groups: Groups = .{ .arena = self.arena, .first = try self.arena.alloc(u32, values.len) };
        for (groups.first, 0..) |*w, i| w.* = @intCast(i);
        var of_comdat: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        // The variables with an address of a function's block in them.
        var tables: std.ArrayList(struct { of: u32, table: u32 }) = .empty;
        for (values, 0..) |v, i| if (v.defined and v.kind() == module_code.variable) {
            if (self.block_of.get(v.fields[1 + split.variable_field.value] - 1)) |function| try tables.append(self.arena, .{ .of = function, .table = @intCast(i) });
        };
        // The functions, then the variables, then the second names.
        for ([_]u64{ module_code.function, module_code.variable, module_code.alias }) |kind| for (values, 0..) |v, n| {
            if (!v.defined or v.kind() != kind) continue;
            const i: u32 = @intCast(n);
            if (v.comdat != 0) {
                const known = try of_comdat.getOrPut(self.arena, v.comdat);
                if (known.found_existing) try groups.join(known.value_ptr.*, i) else known.value_ptr.* = i;
            }
            switch (kind) {
                module_code.function => for (tables.items) |t| if (t.of == i) try groups.join(i, t.table),
                module_code.alias => {
                    const of = v.fields[1 + split.alias_field.named];
                    // Of a variable or a function: one of something in it says so by a constant.
                    if (of >= values.len or values[@intCast(of)].kind() == module_code.alias) return error.UnknownAlias;
                    try groups.join(i, @intCast(of));
                },
                else => {},
            }
        };
        // Each group goes to the part that has the fewest things of the groups before it.
        const in_part = try self.arena.alloc(u32, self.parts);
        @memset(in_part, 0);
        const part_of = try self.arena.alloc(?u32, values.len);
        @memset(part_of, null);
        for (groups.joined.items) |i| if (groups.first[i] == i and part_of[i] == null) {
            const least: u32 = @intCast(std.mem.indexOfMin(u32, in_part));
            for (groups.joined.items) |j| if (part_of[j] == null and groups.of(j) == i) {
                part_of[j] = least;
                in_part[least] += 1;
            };
        };
        for (values, part_of, 0..) |*v, of_group, i| if (v.defined) {
            v.part = of_group orelse self.byName(v.name);
            if (asked) |list| v.part = list.get(values[groups.of(@intCast(i))].name) orelse v.part;
            if (v.part >= self.parts) return error.UnknownPart;
        };
    }

    /// Which things stay together, as LLVM finds it (llvm/ADT/EquivalenceClasses.h): the first of
    /// two joined ones, or the one that stands for it, stands for both.
    const Groups = struct {
        arena: Allocator,
        first: []u32,
        joined: std.ArrayList(u32) = .empty,

        fn of(self: *const Groups, one: u32) u32 {
            var i = one;
            while (self.first[i] != i) i = self.first[i];
            return i;
        }

        fn join(self: *Groups, a: u32, b: u32) Allocator.Error!void {
            for ([_]u32{ a, b }) |i| {
                if (std.mem.indexOfScalar(u32, self.joined.items, i) == null) try self.joined.append(self.arena, i);
            }
            self.first[self.of(b)] = self.of(a);
        }
    };

    /// As LLVM does (SplitModule.cpp `isInPartition`): so a function stays in its part when others change.
    fn byName(self: *const Cutter, name: []const u8) u32 {
        var sum: [std.crypto.hash.Md5.digest_length]u8 = undefined;
        std.crypto.hash.Md5.hash(name, &sum, .{});
        return std.mem.readInt(u16, sum[0..2], .little) % self.parts;
    }

    // ---- What is written ----

    /// The part with that number. It stays until the next one is asked for.
    pub fn part(self: *Cutter, number: u32) Error![]const u8 {
        const w = &self.out;
        w.bytes.clearRetainingCapacity();
        try w.raw(split.magic);
        if (self.before) |in| try split.copyBlock(w, &self.reader, 2, in);
        const in = self.module;
        const head = try split.enterBlock(w, 2, in.block, in.width);
        for (self.pieces.items) |piece| switch (piece) {
            .copied => |bits| try w.copy(&self.reader, bits.from, bits.to),
            .assembly => |bits| if (number == 0) try w.copy(&self.reader, bits.from, bits.to),
            .block => |inner| try split.copyBlock(w, &self.reader, in.width, inner),
            .body => |b| if (self.values.items[b.of].part == number) try split.copyBlock(w, &self.reader, in.width, b.in),
            .value => |i| try self.writeValue(self.values.items[i], number),
        };
        try split.leaveBlock(w, in.width, head);
        try split.writeNames(w, &.{ self.names, self.more_names.items });
        return w.bytes.items;
    }

    fn writeValue(self: *Cutter, v: Value, number: u32) Error!void {
        self.fields.clearRetainingCapacity();
        try self.fields.appendSlice(self.arena, v.fields);
        const values = self.fields.items[1..];
        const here = v.defined and v.part == number;
        switch (v.kind()) {
            module_code.function => {
                const f = split.function_field;
                if (v.local) seen(values, f.linkage, f.visibility, f.preemption);
                if (v.defined and !here) {
                    values[f.is_declaration] = 1;
                    values[f.linkage] = linkage.external;
                    values[function_field.comdat] = 0;
                    for (f.values) |field| values[field] = 0;
                }
            },
            module_code.variable => {
                const f = split.variable_field;
                if (v.local) seen(values, f.linkage, f.visibility, f.preemption);
                if (v.defined and !here) {
                    values[f.value] = 0;
                    values[f.linkage] = linkage.external;
                    values[variable_field.comdat] = 0;
                }
            },
            else => {
                const f = split.alias_field;
                // Its fields: name, type, address space, the aliased, linkage, visibility, storage of a
                // DLL, thread-local, unnamed address, preemption.
                if (v.local) seen(values, f.linkage, f.linkage + 1, 10);
                if (!here) {
                    const of = self.values.items[@intCast(values[f.named])];
                    const declared = [_]u64{ values[0], values[1], values[2] };
                    return if (of.kind() == module_code.function) split.record(&self.out, self.module.width, &([_]u64{module_code.function} ++ declared ++ .{
                        of.fields[1 + split.function_field.calling_convention], 1, linkage.external, 0, 0, 0, values[6], 0, values[9], 0, values[7], 0, 0, 0, values[10], values[3],
                    })) else split.record(&self.out, self.module.width, &([_]u64{module_code.variable} ++ declared ++ .{
                        (values[3] << 2) | 2, 0, linkage.external, 0, 0, values[6], values[8], values[9], 0, values[7], 0, 0, values[10],
                    }));
                }
            },
        }
        try split.record(&self.out, self.module.width, self.fields.items);
    }

    /// What only the file knew is hidden, and the link finds it.
    fn seen(values: []u64, link: usize, visibility: usize, preemption: usize) void {
        values[link] = linkage.external;
        values[visibility] = split.hidden;
        values[preemption] = split.dso_local;
    }
};
