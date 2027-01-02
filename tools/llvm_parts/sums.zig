//! What a part says, without making it (GitHub #2036).
//!
//! A compiler that stays writes its file of the whole program after each change, and one to four of the
//! 64 parts are others than before. To make a part and to compare it with the file is most of what this
//! program does then. Here each part has a sum of all that split.zig writes it from. A part with the sum
//! that it had before is the part that it was (known.zig), and nobody makes it again.
//!
//! Everything is in the sum by what it is, never by its number in the file:
//!
//! - what is the same in all parts: the records of the module that name nothing, the sections, the
//!   blocks beside the module, how wide each block writes, and the abbreviations;
//! - each body that the part has, record by record, with the abbreviation that it is written in;
//! - what a body, a constant or a variable names. A type, a set of attributes, a constant and one of
//!   the metadata is what its record says. A function, or a variable with a name, is its name in the
//!   parts and its declaration: what is in it is a matter of the part that defines it;
//! - each variable and alias that the part defines, with its first value.
//!
//! The numbers in a part follow the order in which all of that is met, and that order is said by the
//! names and by the records themselves. So two parts with one sum are the same byte for byte.
//!
//! `check-llvm-parts` holds it to that: after each edit of a small program every part of a compiler that
//! stays has to be that of one from nothing, which has nothing from before (stays_check.zig).
//!
//! What a debugger is told of a program names itself in circles, and is another thing in each part. A
//! file with it has no sums, and all of its parts are made.

const std = @import("std");
const records = @import("records.zig");
const bitstream = @import("bitstream.zig");
const split = @import("split.zig");
const Splitter = split.Splitter;
const Error = split.Error;
const Allocator = std.mem.Allocator;

pub const Sums = struct {
    splitter: *Splitter,
    memory: Allocator,
    /// Of what all parts have.
    common: u64 = 0,
    /// Of the entries of the tables, 0 for one that was not asked for yet.
    types: []u64,
    groups: []u64,
    lists: []u64,
    /// Of the variables, functions and aliases as another part knows them, and of the constants.
    named: []u64,
    constants: []u64,
    metadata: []u64,
    /// The record of a body that is read.
    fields: std.ArrayList(u64) = .empty,

    /// Null for a file that tells a debugger of the program.
    pub fn init(splitter: *Splitter, memory: Allocator) Error!?Sums {
        if (splitter.variables != null) return null;
        var self: Sums = .{
            .splitter = splitter,
            .memory = memory,
            .types = try zeros(memory, splitter.types.at.items.len),
            .groups = try zeros(memory, splitter.groups.at.items.len),
            .lists = try zeros(memory, splitter.lists.at.items.len),
            .named = try zeros(memory, splitter.named.items.len),
            .constants = try zeros(memory, splitter.constants.at.items.len),
            .metadata = try zeros(memory, splitter.metadata.at.items.len),
        };
        try self.learnCommon();
        return self;
    }

    fn zeros(memory: Allocator, n: usize) Allocator.Error![]u64 {
        const all = try memory.alloc(u64, n);
        @memset(all, 0);
        return all;
    }

    /// Never 0, which stands for none.
    fn sum(seed: u64, fields: []const u64) u64 {
        return @max(1, std.hash.Wyhash.hash(seed, std.mem.sliceAsBytes(fields)));
    }

    fn sumOfText(seed: u64, text: []const u8) u64 {
        return @max(1, std.hash.Wyhash.hash(seed, text));
    }

    /// Of part `number`.
    pub fn ofPart(self: *Sums, number: u32) Error!u64 {
        const s = self.splitter;
        // The first part has the program's own assembly.
        var is = sum(self.common, &.{ s.parts, @intFromBool(number == 0) });
        for (s.bodies.items) |b| if (b.part == number) {
            is = sum(is, &.{ try self.ofValue(b.of, 0), try self.ofBody(b) });
        };
        for (s.order) |value| if (s.named.items[value].part == number) {
            const n = s.named.items[value];
            is = sum(is, &.{ try self.ofValue(value, 0), if (n.kind == .variable) try self.ofValue(n.of, 0) else 0 });
        };
        return is;
    }

    fn learnCommon(self: *Sums) Error!void {
        const s = self.splitter;
        var is: u64 = 1;
        s.reader.at = 32;
        while (s.reader.at + 64 <= s.reader.end()) {
            const start = s.reader.at;
            s.reader.at += 2;
            const inner = try split.enter(&s.reader);
            is = if (inner.block == split.block.module or inner.block == split.block.names)
                sum(is, &.{ inner.block, inner.width })
            else
                sumOfText(is, s.reader.slice(start, inner.end));
            s.reader.at = inner.end;
        }
        for (s.pieces.items) |piece| {
            is = sum(is, &.{@backingInt(piece.what)});
            switch (piece.what) {
                .record => {
                    try s.readAt(piece.at);
                    is = sum(is, s.fields.items);
                },
                .block => {
                    s.reader.at = piece.at + s.module.width;
                    const inner = try split.enter(&s.reader);
                    is = sumOfText(sum(is, &.{ inner.block, inner.width }), s.reader.slice(inner.at, inner.end));
                },
                .abbreviations => {
                    var written: bitstream.Writer = .{ .gpa = self.memory };
                    for (s.inBodies()) |each| {
                        is = sum(is, &.{each[0]});
                        try each[1].writeDefinitions(&written, 3);
                    }
                    try written.alignWord();
                    is = sumOfText(is, written.bytes.items);
                },
                else => {},
            }
        }
        for (s.sections.items) |at| {
            try s.readAt(at);
            is = sum(is, s.fields.items);
        }
        for ([_]*split.Table{ &s.types, &s.groups, &s.lists, &s.constants, &s.metadata }, 0..) |table, i| {
            const in = table.in orelse continue;
            is = sum(is, &.{ i, in.width });
            // The other tables are written without.
            if (i < 3) continue;
            var written: bitstream.Writer = .{ .gpa = self.memory };
            try table.abbreviations.writeDefinitions(&written, in.width);
            try written.alignWord();
            is = sumOfText(is, written.bytes.items);
        }
        for (s.named_metadata.items) |at| is = sum(is, &.{try self.ofMetadataAt(at, 0)});
        self.common = is;
    }

    // ---- The tables ----

    /// The record in the splitter's `entry`, for itself: what it names is read into the same place.
    fn own(self: *Sums) Allocator.Error![]u64 {
        return self.memory.dupe(u64, self.splitter.entry.items);
    }

    fn ofType(self: *Sums, asked: u64, depth: u32) Error!u64 {
        const id = try firstOf(self.splitter.alike.types, asked);
        if (depth > split.deepest) return error.Malformed;
        if (self.types[id] == 0) {
            try self.splitter.readType(id);
            const fields = try self.own();
            try records.ofType(fields, InTable{ .sums = self, .depth = depth + 1 });
            self.types[id] = sum(2, fields);
        }
        return self.types[id];
    }

    fn ofGroup(self: *Sums, asked: u64) Error!u64 {
        const id = try firstOf(self.splitter.alike.groups, asked);
        if (self.groups[id] == 0) {
            try self.splitter.readGroup(id);
            const fields = try self.own();
            // Its own number.
            fields[1] = 0;
            try records.ofGroup(fields, InTable{ .sums = self, .depth = 1 });
            self.groups[id] = sum(3, fields);
        }
        return self.groups[id];
    }

    fn ofList(self: *Sums, asked: u64) Error!u64 {
        const id = try firstOf(self.splitter.alike.lists, asked);
        if (self.lists[id] == 0) {
            try self.splitter.read(&self.splitter.lists, id);
            const fields = try self.own();
            try records.ofList(fields, InTable{ .sums = self, .depth = 1 });
            self.lists[id] = sum(4, fields);
        }
        return self.lists[id];
    }

    fn firstOf(alike: []const u32, asked: u64) Error!usize {
        return if (asked < alike.len) alike[@intCast(asked)] else error.Malformed;
    }

    /// Of a value of the module as who names it knows it.
    fn ofValue(self: *Sums, asked: u64, depth: u32) Error!u64 {
        const s = self.splitter;
        const id = try firstOf(s.alike.values, asked);
        const named = s.named.items.len;
        if (id >= named) return self.ofConstant(id - named, depth);
        if (self.named[id] != 0) return self.named[id];
        if (depth > split.deepest) return error.Malformed;
        const n = s.named.items[id];
        const next: InTable = .{ .sums = self, .depth = depth + 1 };
        try s.readAt(n.at);
        const fields = try self.memory.dupe(u64, s.fields.items);
        const values = fields[1..];
        values[0] = sumOfText(5, s.nameOf(id));
        values[1] = 0;
        // Where no part says the length of another's array (split.zig, `Choice.lengths`), what it has in it says that.
        const element = if (s.lengths or n.kind != .variable or n.part == split.everywhere or n.part == split.nowhere) split.nowhere else s.arrays_of.items[try firstOf(s.alike.types, values[split.type_field])];
        if (element != split.nowhere) {
            values[split.type_field] = sum(2, &.{ records.type_code.array, 0, try self.ofType(element, depth + 1) });
        } else try next.one(.type, &values[split.type_field]);
        switch (n.kind) {
            .function => try next.one(.attributes, &values[split.function_field.attributes]),
            // One without a name is in each part that names it, with its value.
            .variable => values[split.variable_field.value] = if (n.part == split.everywhere) try self.ofValue(n.of, depth + 1) else @intFromBool(values[split.variable_field.value] != 0),
            .alias => try next.one(.value, &values[split.alias_field.named]),
        }
        // What it has says whose it is.
        self.named[id] = 1;
        self.named[id] = sum(if (n.attachment != 0) try self.ofMetadataAt(n.attachment, depth + 1) else 6, fields);
        return self.named[id];
    }

    fn ofConstant(self: *Sums, index: usize, depth: u32) Error!u64 {
        if (self.constants[index] != 0) return self.constants[index];
        if (depth > split.deepest) return error.Malformed;
        const s = self.splitter;
        const table = &s.constants;
        s.reader.at = table.at.items[index];
        const abbreviation = s.reader.bits(table.in.?.width);
        try table.abbreviations.read(&s.reader, abbreviation, s.arena, &s.entry);
        const new_text = if (records.isText(s.entry.items[0])) s.names.?.texts.get(@intCast(index)) else null;
        const seed = sum(7, &.{ abbreviation, s.entry.items[0] });
        const is = if (new_text) |text| sumOfText(seed, text) else if (!records.isOfOthers(s.entry.items[0])) sum(seed, s.entry.items) else others: {
            const fields = try self.own();
            try records.ofConstant(fields, InTable{ .sums = self, .depth = depth + 1 });
            break :others sum(seed, fields);
        };
        self.constants[index] = sum(is, &.{try self.ofType(s.typed.items[index], depth + 1)});
        return self.constants[index];
    }

    fn ofMetadata(self: *Sums, id: u64, depth: u32) Error!u64 {
        const s = self.splitter;
        const texts = s.texts.items.len;
        if (id < texts) return sumOfText(8, s.textOf(@intCast(id)));
        const node = id - texts;
        if (node >= self.metadata.len) return error.Malformed;
        const is = &self.metadata[@intCast(node)];
        if (is.* == 0) is.* = try self.ofMetadataAt(s.metadata.at.items[@intCast(node)], depth);
        return is.*;
    }

    fn ofMetadataAt(self: *Sums, at: usize, depth: u32) Error!u64 {
        // Those that name themselves are what a debugger is told, or a damaged file's.
        if (depth > split.deepest) return error.Malformed;
        const abbreviation = try self.splitter.readMetadata(at);
        const fields = try self.own();
        try records.ofMetadata(fields, InTable{ .sums = self, .depth = depth + 1 });
        return sum(sum(9, &.{abbreviation}), fields);
    }

    // ---- The bodies ----

    fn ofBody(self: *Sums, b: split.Body) Error!u64 {
        const s = self.splitter;
        const first = s.firstOfBody();
        var visitor: InBody = .{ .sums = self, .first = first, .next = first + (try s.typeOfFunction(b.of)).arguments };
        var is = sum(10, &.{b.in.width});
        s.reader.at = b.in.at;
        while (true) {
            if (s.reader.at >= b.in.end) return error.Malformed;
            const id = s.reader.bits(b.in.width);
            switch (id) {
                0 => return is,
                1 => {
                    const inner = try split.enter(&s.reader);
                    is = sum(is, &.{ inner.block, inner.width, try self.ofBlock(inner, &visitor) });
                    s.reader.at = inner.end;
                },
                2 => return error.UnknownTable,
                else => {
                    try s.of_bodies.read(&s.reader, id, self.memory, &self.fields);
                    const here = s.reader.at;
                    const values = self.fields.items;
                    const made = try s.madeBy(values);
                    try records.ofBody(values, made.metadata, &visitor);
                    is = sum(sum(is, &.{id}), values);
                    visitor.next += @intFromBool(made.a_value);
                    s.reader.at = here;
                },
            }
        }
    }

    /// Of a block in a body: its metadata, which of them its instructions have, or the names of its
    /// blocks.
    fn ofBlock(self: *Sums, in: split.Entered, visitor: *InBody) Error!u64 {
        const s = self.splitter;
        const abbreviations = for (s.inBodies()) |each| {
            if (each[0] == in.block) break each[1];
        } else return error.UnknownTable;
        var is: u64 = 11;
        while (true) {
            if (s.reader.at >= in.end) return error.Malformed;
            const id = s.reader.bits(in.width);
            if (id == 0) return is;
            if (id < 3) return error.UnknownTable;
            try abbreviations.read(&s.reader, id, self.memory, &self.fields);
            const here = s.reader.at;
            if (in.block != split.block.names_in_body) try records.ofMetadata(self.fields.items, visitor);
            is = sum(sum(is, &.{id}), self.fields.items);
            s.reader.at = here;
        }
    }
};

/// For records.zig: puts the sum of what a number is of in its place.
const InTable = struct {
    sums: *Sums,
    depth: u32,

    pub fn one(self: InTable, kind: records.Kind, number: *u64) Error!void {
        const sums = self.sums;
        number.* = switch (kind) {
            .type => try sums.ofType(number.*, self.depth),
            .group => try sums.ofGroup(number.*),
            .value => try sums.ofValue(number.*, self.depth),
            .attributes => if (number.* == 0) 0 else try sums.ofList(number.* - 1),
            .metadata => try sums.ofMetadata(number.*, self.depth),
            .metadata_or_none => if (number.* == 0) 0 else try sums.ofMetadata(number.* - 1, self.depth),
            .back, .back_signed, .metadata_back => return error.UnknownRecord,
        };
    }
};

/// The same in a body, whose own values are how far back they are.
const InBody = struct {
    sums: *Sums,
    /// The number of the body's first value, and of the one that is made next.
    first: u32,
    next: u32,

    /// No distance and no number of a body's own is that large.
    const of_the_body = 1 << 40;

    pub fn one(self: *InBody, kind: records.Kind, number: *u64) Error!void {
        const table: InTable = .{ .sums = self.sums, .depth = 0 };
        switch (kind) {
            .value => if (number.* >= self.first) {
                number.* = number.* - self.first + of_the_body;
            } else try table.one(.value, number),
            .back => {
                const id = self.next -% (std.math.cast(u32, number.*) orelse return error.Malformed);
                if (id < self.first) number.* = try self.sums.ofValue(id, 0);
            },
            .back_signed => {
                if (number.* & 1 != 0) return;
                const id = self.next -% (std.math.cast(u32, number.* >> 1) orelse return error.Malformed);
                if (id < self.first) number.* = try self.sums.ofValue(id, 0);
            },
            .metadata_back => {
                const id = self.next -% (std.math.cast(u32, number.*) orelse return error.Malformed);
                try self.ofMetadata(id, number);
            },
            .metadata => try self.ofMetadata(number.*, number),
            .metadata_or_none => if (number.* != 0) try self.ofMetadata(number.* - 1, number),
            .type, .group, .attributes => try table.one(kind, number),
        }
    }

    /// Those of a body's own have the numbers after all of the module's.
    fn ofMetadata(self: *InBody, id: u64, number: *u64) Error!void {
        const of_module = self.sums.splitter.texts.items.len + self.sums.metadata.len;
        number.* = if (id < of_module) try self.sums.ofMetadata(id, 0) else id - of_module + of_the_body;
    }
};
