//! The compiler's file of a release, without what it says of types and variables (GitHub
//! #2039). What a crash tells of a program are the names of its functions, their lines, and
//! which function was copied into which. That stays.
//!
//! The compiler says everything or nothing: it has no word for this, as clang has
//! (`-gline-tables-only`). LLVM can take the rest out of a file (llvm/lib/IR/DebugInfo.cpp
//! `stripNonLineTableDebugInfo`; LLVM 22.1.8, commit ca7933e47d3a, Apache-2.0 with LLVM
//! Exceptions, THIRD_PARTY_NOTICES.md), once it holds all of it in memory. This does the
//! same to the file, before LLVM gets it.
//!
//! What becomes another one:
//!
//! - The table of the metadata keeps the unit, the files, the functions, the places that a
//!   function was copied to, and what is no word to a debugger. A function has no type, and
//!   stands in its file; a place is one of a function, not of a block in it.
//! - The calls that say where a variable is (`llvm.dbg.declare`, `llvm.dbg.value`) are gone.
//!   They make no value and no machine code. So are the names of the blocks in the bodies.
//! - The numbers of that table follow, and in a body those of the instructions behind such a
//!   call.
//!
//! Everything else is copied as it stands, bit for bit: LLVM makes the same machine code of
//! it. What this does not know it refuses, as split.zig does.

const std = @import("std");
const bitstream = @import("bitstream.zig");
const records = @import("records.zig");
const split = @import("split.zig");
const block = split.block;
const module_code = split.module_code;
const Reader = bitstream.Reader;
const Writer = bitstream.Writer;
const Allocator = std.mem.Allocator;
const Error = split.Error;

/// The kinds of metadata that are of files, functions and places (llvm/Bitcode/LLVMBitCodes.h).
const code = struct {
    const value = records.metadata_code.value;
    const tuple = records.metadata_code.tuple;
    const place = 7;
    const file = 16;
    const type_of_function = 19;
    const unit = records.metadata_code.unit;
    const function = 21;
    const block_of_function = 22;
};

/// Where a number stands in a record, its code first.
const place_field = struct {
    const scope = 4;
};
const type_of_function_field = struct {
    const types = 3;
};
const unit_field = struct {
    const kind = 9;
    /// Its enumerations, types that nothing uses, functions, variables, and what it imports.
    const lists = .{ 10, 15 };
    const macros = 16;
    /// "Line tables only" (llvm/IR/DebugInfoMetadata.h `DICompileUnit::DebugEmissionKind`).
    const lines_only = 2;
    /// "For profiling". Without it LLVM gives a function that was copied its last name alone in
    /// such a unit, `free` for `mem.Allocator.free` (llvm/lib/CodeGen/AsmPrinter/DwarfUnit.cpp
    /// `applySubprogramAttributes`), and with it the whole one too.
    const names_too = 18;
};
const function_field = struct {
    const scope = 2;
    const file = 5;
    const type_of = 7;
    /// The type that has it as a method, the types that it was made for, another record of it,
    /// its variables, what it throws, and what is noted of it.
    const others = [_]usize{ 9, 14, 15, 16, 18, 19, 20 };
};
const block_field = struct {
    const scope = 2;
};
/// The place of an instruction, in a body: its scope, and where that was copied to.
const here_field = struct {
    const scope = 3;
    const copied_to = 4;
};
const same_place = 33;
const new_place = 35;

/// The records of a body that are no instruction: how many blocks it has, places, what a call is
/// told beside its arguments.
fn isInstruction(of: u64) bool {
    return switch (of) {
        1, same_place, new_place, 55 => false,
        else => true,
    };
}

/// How much there was, and how much is left.
pub const Counts = struct {
    nodes: usize = 0,
    nodes_kept: usize = 0,
    texts: usize = 0,
    texts_kept: usize = 0,
    calls: usize = 0,
};

/// `text`: the file, with `bitstream.padding` zeros after it.
pub fn without(arena: Allocator, text: []const u8, counts: ?*Counts) Error![]const u8 {
    var self: File = .init(arena, text);
    try self.learn();
    // Nothing is said of it at all.
    if (self.metadata == null) return text[0 .. text.len - bitstream.padding];
    try self.choose();
    if (counts) |c| c.* = .{ .nodes = self.nodes.items.len, .nodes_kept = self.nodes_kept, .texts = self.texts.items.len, .texts_kept = self.texts_kept };
    const made = try self.write();
    if (counts) |c| c.calls = self.calls;
    return made;
}

const Type = struct {
    kind: enum { other, nothing, metadata, function } = .other,
    /// Of a function's: whether a call makes a value, whether an argument is metadata, and how
    /// many it has.
    makes_value: bool = false,
    takes_metadata: bool = false,
    arguments: u32 = 0,
};

/// A variable, a function or an alias, by the number of its value.
const Named = struct {
    /// The type of a function.
    type_of: ?u64 = null,
    has_body: bool = false,
    name_at: u64,
    name_len: u64,
    /// A call of it says something to a debugger, and does nothing.
    for_debugger: bool = false,
};

const none = std.math.maxInt(u32);

const File = struct {
    arena: Allocator,
    reader: Reader,
    out: Writer,
    module: split.Entered = undefined,

    of_module: bitstream.Abbreviations,
    of_types: bitstream.Abbreviations,
    of_constants: bitstream.Abbreviations,
    of_metadata: bitstream.Abbreviations,
    of_bodies: bitstream.Abbreviations,
    of_attachments: bitstream.Abbreviations,

    types: std.ArrayList(Type) = .empty,
    named: std.ArrayList(Named) = .empty,
    /// How many constants the module has: a body's own values come after them.
    constants: usize = 0,
    /// The functions that have a body, in the order of the bodies.
    bodies: std.ArrayList(u32) = .empty,

    metadata: ?split.Entered = null,
    texts: std.ArrayList([]const u8) = .empty,
    /// Where the record of each of the metadata begins that is no text, and its kind.
    nodes: std.ArrayList(usize) = .empty,
    kinds: std.ArrayList(u8) = .empty,
    /// The lists with a name, each after its name.
    lists: std.ArrayList(usize) = .empty,
    /// The new number of each text and each of the others; `none` of one that goes.
    text_numbers: []u32 = &.{},
    node_numbers: []u32 = &.{},
    texts_kept: usize = 0,
    nodes_kept: usize = 0,
    /// The one type that every function has.
    type_of_all: ?u32 = null,
    calls: usize = 0,

    fields: std.ArrayList(u64) = .empty,
    /// The record of the last place in a body, and the instructions of it that are gone.
    place: std.ArrayList(u64) = .empty,
    gone: std.ArrayList(u32) = .empty,

    fn init(arena: Allocator, text: []const u8) File {
        const empty: bitstream.Abbreviations = .{ .arena = arena };
        return .{
            .arena = arena,
            .reader = .{ .bytes = text },
            .out = .{ .gpa = arena },
            .of_module = empty,
            .of_types = empty,
            .of_constants = empty,
            .of_metadata = empty,
            .of_bodies = empty,
            .of_attachments = empty,
        };
    }

    // ---- What the file has ----

    fn learn(self: *File) Error!void {
        const length = self.reader.bytes.len - bitstream.padding;
        if (!std.mem.startsWith(u8, self.reader.bytes[0..length], split.magic) or length % 4 != 0) return error.Malformed;
        self.reader.at = 32;
        var met = false;
        var names: ?[]const u8 = null;
        while (self.reader.at + 64 <= self.reader.end()) {
            if (self.reader.bits(2) != 1) return error.Malformed;
            const in = try split.enter(&self.reader);
            if (in.block == block.module) {
                if (met) return error.UnknownTable;
                met = true;
                self.module = in;
                try self.learnModule();
            } else if (in.block == block.names) {
                if (names != null) return error.UnknownTable;
                names = try split.blobOf(self.arena, &self.reader, in);
            }
            self.reader.at = in.end;
        }
        if (self.reader.at != self.reader.end() or !met) return error.Malformed;
        const all = names orelse return error.UnknownTable;
        for (self.named.items) |*n| {
            if (n.name_at > all.len or n.name_len > all.len - n.name_at) return error.Malformed;
            n.for_debugger = n.type_of != null and std.mem.startsWith(u8, all[@intCast(n.name_at)..][0..@intCast(n.name_len)], "llvm.dbg.");
            if (n.for_debugger and (n.has_body or try self.makesValue(n.type_of.?))) return error.UnknownRecord;
        }
    }

    fn learnModule(self: *File) Error!void {
        const in = self.module;
        var met_body = false;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => return split.expectEnd(&self.reader, in),
                1 => {
                    const inner = try split.enter(&self.reader);
                    switch (inner.block) {
                        // Every table stands before the first body.
                        block.types, block.constants, block.metadata, block.abbreviations => if (met_body) return error.UnknownTable,
                        else => {},
                    }
                    switch (inner.block) {
                        block.types => try self.learnTypes(inner),
                        block.constants => try self.learnConstants(inner),
                        block.metadata => try self.learnMetadata(inner),
                        block.abbreviations => try self.learnAbbreviations(inner),
                        block.function => met_body = true,
                        block.groups, block.lists, block.told, block.metadata_kinds, block.scopes => {},
                        else => return error.UnknownTable,
                    }
                    self.reader.at = inner.end;
                },
                2 => try self.of_module.define(&self.reader),
                else => {
                    try self.of_module.read(&self.reader, id, self.arena, &self.fields);
                    const values = self.fields.items[1..];
                    switch (self.fields.items[0]) {
                        module_code.function => {
                            if (values.len != split.function_field.count) return error.Malformed;
                            const has_body = values[split.function_field.is_declaration] == 0;
                            if (has_body) try self.bodies.append(self.arena, @intCast(self.named.items.len));
                            try self.named.append(self.arena, .{ .type_of = values[split.type_field], .has_body = has_body, .name_at = values[0], .name_len = values[1] });
                        },
                        module_code.variable, module_code.alias => {
                            if (values.len < 2) return error.Malformed;
                            try self.named.append(self.arena, .{ .name_at = values[0], .name_len = values[1] });
                        },
                        module_code.version, module_code.triple, module_code.data_layout, module_code.assembly, module_code.section, module_code.source => {},
                        // One that says where in the file something stands would be wrong.
                        else => return error.UnknownTable,
                    }
                },
            }
        }
    }

    /// Passes over the next record of a table. Where it begins, and its code; null at the end.
    fn nextOf(self: *File, in: split.Entered, abbreviations: *bitstream.Abbreviations) Error!?struct { usize, u64 } {
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const start = self.reader.at;
            switch (self.reader.bits(in.width)) {
                0 => {
                    try split.expectEnd(&self.reader, in);
                    return null;
                },
                1 => return error.UnknownTable,
                2 => try abbreviations.define(&self.reader),
                else => |id| return .{ start, try abbreviations.pass(&self.reader, id) },
            }
        }
    }

    /// Reads the record at `at` of a table into `fields`, and stays where it is.
    fn readAt(self: *File, in: split.Entered, abbreviations: *bitstream.Abbreviations, at: usize) Error![]u64 {
        var reader: Reader = .{ .bytes = self.reader.bytes, .at = at };
        try abbreviations.read(&reader, reader.bits(in.width), self.arena, &self.fields);
        return self.fields.items;
    }

    fn learnTypes(self: *File, in: split.Entered) Error!void {
        const of = records.type_code;
        while (try self.nextOf(in, &self.of_types)) |next| {
            const at, const kind = next;
            if (kind == of.count or kind == of.structure_name) continue;
            try self.types.append(self.arena, switch (kind) {
                of.nothing => .{ .kind = .nothing },
                of.metadata => .{ .kind = .metadata },
                of.function => function: {
                    const values = try self.readAt(in, &self.of_types, at);
                    if (values.len < 3) return error.Malformed;
                    for (values[2..]) |t| if (t >= self.types.items.len) return error.UnknownTable;
                    var made: Type = .{ .kind = .function, .makes_value = self.types.items[@intCast(values[2])].kind != .nothing, .arguments = @intCast(values.len - 3) };
                    for (values[3..]) |t| made.takes_metadata = made.takes_metadata or self.types.items[@intCast(t)].kind == .metadata;
                    break :function made;
                },
                else => .{},
            });
        }
    }

    fn learnConstants(self: *File, in: split.Entered) Error!void {
        if (self.constants > 0) return error.UnknownTable;
        while (try self.nextOf(in, &self.of_constants)) |next| self.constants += @intFromBool(next[1] != records.constant_code.set_type);
    }

    fn learnMetadata(self: *File, in: split.Entered) Error!void {
        const of = records.metadata_code;
        if (self.metadata != null) return error.UnknownTable;
        self.metadata = in;
        while (try self.nextOf(in, &self.of_metadata)) |next| {
            const at, const kind = next;
            switch (kind) {
                of.strings => {
                    if (self.texts.items.len > 0 or self.nodes.items.len > 0) return error.UnknownTable;
                    const values = try self.readAt(in, &self.of_metadata, at);
                    const blob = self.of_metadata.blob;
                    if (values.len != 3 or values[2] > blob.to - blob.from) return error.Malformed;
                    var lengths: Reader = .{ .bytes = self.reader.bytes, .at = blob.from * 8 };
                    var from = blob.from + @as(usize, @intCast(values[2]));
                    while (self.texts.items.len < values[1]) {
                        const length = try lengths.vbr(6);
                        if (length > blob.to - from or lengths.at > blob.to * 8) return error.Malformed;
                        try self.texts.append(self.arena, self.reader.bytes[from..][0..@intCast(length)]);
                        from += @intCast(length);
                    }
                },
                of.name, of.named => try self.lists.append(self.arena, at),
                // What a debugger is told of a variable of the program.
                of.of_global => {},
                else => {
                    try self.nodes.append(self.arena, at);
                    try self.kinds.append(self.arena, std.math.cast(u8, kind) orelse return error.UnknownRecord);
                },
            }
        }
    }

    /// The abbreviations of the blocks inside a body.
    fn learnAbbreviations(self: *File, in: split.Entered) Error!void {
        var ignored: bitstream.Abbreviations = .{ .arena = self.arena };
        var of: ?*bitstream.Abbreviations = null;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            switch (self.reader.bits(in.width)) {
                0 => return,
                2 => try (of orelse return error.Malformed).define(&self.reader),
                3 => {
                    if (try self.reader.vbr(6) != 1 or try self.reader.vbr(6) != 1) return error.UnknownTable;
                    of = switch (try self.reader.vbr(6)) {
                        block.function => &self.of_bodies,
                        block.metadata_of_instructions => &self.of_attachments,
                        block.metadata, block.names_in_body => &ignored,
                        else => return error.UnknownTable,
                    };
                },
                else => return error.UnknownTable,
            }
        }
    }

    // ---- What stays ----

    fn choose(self: *File) Error!void {
        const in = self.metadata.?;
        self.text_numbers = try self.arena.alloc(u32, self.texts.items.len);
        self.node_numbers = try self.arena.alloc(u32, self.nodes.items.len);
        @memset(self.text_numbers, none);
        @memset(self.node_numbers, none);
        for (self.kinds.items, 0..) |kind, i| if (kind == code.type_of_function) {
            self.type_of_all = @intCast(i);
            break;
        };
        const state = try self.arena.alloc(State, self.nodes.items.len);
        @memset(state, .unknown);
        for (0..state.len) |i| if (try self.stays(state, i, 0)) {
            self.node_numbers[i] = @intCast(self.nodes_kept);
            self.nodes_kept += 1;
        };
        // The texts that those have which stay, in their order.
        for (0..state.len) |i| if (state[i] == .yes) {
            _ = try self.readAt(in, &self.of_metadata, self.nodes.items[i]);
            try self.shorten();
            try records.ofMetadata(self.fields.items, Used{ .file = self });
        };
        for (self.text_numbers) |*number| if (number.* != none) {
            number.* = @intCast(self.texts_kept);
            self.texts_kept += 1;
        };
    }

    const State = enum { unknown, looked_at, yes, no };

    /// Whether one of the metadata stays. A list does when all that is in it does: those of a
    /// type's fields go with them, and what an instruction is told stays.
    fn stays(self: *File, state: []State, i: usize, depth: u32) Error!bool {
        switch (state[i]) {
            .yes => return true,
            .no, .looked_at => return false,
            .unknown => {},
        }
        state[i] = .looked_at;
        const answer = switch (self.kinds.items[i]) {
            code.place, code.file, code.unit, code.function, code.value => true,
            code.type_of_function => self.type_of_all.? == i,
            code.tuple => tuple: {
                if (depth > split.deepest) return error.Malformed;
                const texts = self.texts.items.len;
                const members = try self.arena.dupe(u64, (try self.readAt(self.metadata.?, &self.of_metadata, self.nodes.items[i]))[1..]);
                defer self.arena.free(members);
                for (members) |member| if (member > texts) {
                    if (member - 1 - texts >= state.len) return error.Malformed;
                    if (!try self.stays(state, @intCast(member - 1 - texts), depth + 1)) break :tuple false;
                };
                break :tuple true;
            },
            else => false,
        };
        state[i] = if (answer) .yes else .no;
        return answer;
    }

    /// The record in `fields`, with nothing in it that goes.
    fn shorten(self: *File) Error!void {
        const values = self.fields.items;
        switch (values[0]) {
            code.place => {
                if (values.len <= place_field.scope) return error.Malformed;
                values[place_field.scope] = try self.functionOf(values[place_field.scope]);
            },
            code.type_of_function => {
                if (values.len <= type_of_function_field.types) return error.Malformed;
                values[type_of_function_field.types] = 0;
            },
            code.unit => {
                if (values.len <= unit_field.names_too) return error.Malformed;
                values[unit_field.kind] = unit_field.lines_only;
                values[unit_field.names_too] = 1;
                for (values[unit_field.lists[0]..unit_field.lists[1]]) |*list| list.* = 0;
                values[unit_field.macros] = 0;
            },
            code.function => {
                if (values.len <= function_field.type_of) return error.Malformed;
                values[function_field.scope] = values[function_field.file];
                values[function_field.type_of] = if (self.type_of_all) |one| 1 + self.texts.items.len + one else 0;
                for (function_field.others) |field| {
                    if (field < values.len) values[field] = 0;
                }
            },
            else => {},
        }
    }

    /// The function that a scope is one of, or in: by their numbers among all metadata.
    fn functionOf(self: *File, scope: u64) Error!u64 {
        const texts = self.texts.items.len;
        var id = scope;
        for (0..split.deepest) |_| {
            if (id < texts or id - texts >= self.nodes.items.len) return error.Malformed;
            const node: usize = @intCast(id - texts);
            switch (self.kinds.items[node]) {
                code.function => return id,
                code.block_of_function => {
                    var reader: Reader = .{ .bytes = self.reader.bytes, .at = self.nodes.items[node] };
                    var values: std.ArrayList(u64) = .empty;
                    defer values.deinit(self.arena);
                    try self.of_metadata.read(&reader, reader.bits(self.metadata.?.width), self.arena, &values);
                    if (values.items.len <= block_field.scope or values.items[block_field.scope] == 0) return error.Malformed;
                    id = values.items[block_field.scope] - 1;
                },
                else => return error.UnknownRecord,
            }
        }
        return error.Malformed;
    }

    /// For records.zig: marks the texts that a record names.
    const Used = struct {
        file: *File,

        pub fn one(self: Used, kind: records.Kind, number: *u64) Error!void {
            const id = switch (kind) {
                .metadata => number.*,
                .metadata_or_none => if (number.* == 0) return else number.* - 1,
                // A constant that is one of the metadata has the numbers that it had.
                .type, .value => return,
                else => return error.UnknownRecord,
            };
            const texts = self.file.texts.items.len;
            if (id < texts) self.file.text_numbers[@intCast(id)] = 0 else if (id - texts >= self.file.nodes.items.len) return error.Malformed;
        }
    };

    /// For records.zig: puts the new numbers in the place of the old ones.
    const Renumbered = struct {
        file: *const File,

        pub fn one(self: Renumbered, kind: records.Kind, number: *u64) Error!void {
            switch (kind) {
                .metadata => number.* = try self.file.numberOf(number.*),
                .metadata_or_none => if (number.* > 0) {
                    number.* = 1 + try self.file.numberOf(number.* - 1);
                },
                .type, .value => {},
                else => return error.UnknownRecord,
            }
        }
    };

    fn numberOf(self: *const File, id: u64) Error!u64 {
        const texts = self.texts.items.len;
        const number = if (id < texts) self.text_numbers[@intCast(id)] else if (id - texts < self.node_numbers.len) self.node_numbers[@intCast(id - texts)] else return error.Malformed;
        // What stays names nothing that goes.
        if (number == none) return error.UnknownRecord;
        return if (id < texts) number else self.texts_kept + number;
    }

    // ---- What is written ----

    fn write(self: *File) Error![]const u8 {
        const w = &self.out;
        try w.bytes.ensureTotalCapacity(self.arena, self.reader.bytes.len);
        try w.raw(split.magic);
        self.reader.at = 32;
        while (self.reader.at + 64 <= self.reader.end()) {
            _ = self.reader.bits(2);
            const in = try split.enter(&self.reader);
            if (in.block == block.module) try self.writeModule() else try split.copyBlock(w, &self.reader, 2, in);
            self.reader.at = in.end;
        }
        return w.bytes.items;
    }

    fn writeModule(self: *File) Error!void {
        const w = &self.out;
        const in = self.module;
        const head = try split.enterBlock(w, 2, in.block, in.width);
        var body: usize = 0;
        while (true) {
            const start = self.reader.at;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => break,
                1 => {
                    const inner = try split.enter(&self.reader);
                    switch (inner.block) {
                        block.metadata => try self.writeMetadata(),
                        block.function => {
                            if (body >= self.bodies.items.len) return error.Malformed;
                            try self.writeBody(inner, self.bodies.items[body]);
                            body += 1;
                        },
                        else => try split.copyBlock(w, &self.reader, in.width, inner),
                    }
                    self.reader.at = inner.end;
                    continue;
                },
                2 => {
                    var ignored: bitstream.Abbreviations = .{ .arena = self.arena };
                    try ignored.define(&self.reader);
                },
                else => _ = try self.of_module.pass(&self.reader, id),
            }
            try w.copy(&self.reader, start, self.reader.at);
        }
        if (body != self.bodies.items.len) return error.Malformed;
        try split.leaveBlock(w, in.width, head);
    }

    fn writeMetadata(self: *File) Error!void {
        const w = &self.out;
        const in = self.metadata.?;
        const head = try split.enterBlock(w, self.module.width, in.block, in.width);
        if (self.texts_kept > 0) try self.writeTexts(in.width);
        for (self.nodes.items, self.node_numbers) |at, number| if (number != none) {
            _ = try self.readAt(in, &self.of_metadata, at);
            try self.shorten();
            try records.ofMetadata(self.fields.items, Renumbered{ .file = self });
            try split.record(w, in.width, self.fields.items);
        };
        for (self.lists.items) |at| {
            _ = try self.readAt(in, &self.of_metadata, at);
            try records.ofMetadata(self.fields.items, Renumbered{ .file = self });
            try split.record(w, in.width, self.fields.items);
        }
        try split.leaveBlock(w, in.width, head);
    }

    /// How many there are, where the first begins, and in one blob their lengths and then they.
    fn writeTexts(self: *File, width: u7) Error!void {
        const w = &self.out;
        // The abbreviation: the record's code, two numbers and a blob.
        try w.bits(2, width);
        try w.vbr(4, 5);
        try w.bits(1, 1);
        try w.vbr(records.metadata_code.strings, 8);
        for (0..2) |_| {
            try w.bits(0, 1);
            try w.bits(2, 3);
            try w.vbr(6, 5);
        }
        try w.bits(0, 1);
        try w.bits(5, 3);

        var bytes: Writer = .{ .gpa = self.arena };
        for (self.texts.items, self.text_numbers) |text, number| if (number != none) try bytes.vbr(text.len, 6);
        try bytes.alignWord();
        const first = bytes.bytes.items.len;
        for (self.texts.items, self.text_numbers) |text, number| if (number != none) try bytes.raw(text);
        try w.bits(4, width);
        try w.vbr(self.texts_kept, 6);
        try w.vbr(first, 6);
        try w.vbr(bytes.bytes.items.len, 6);
        try w.alignWord();
        try w.raw(bytes.bytes.items);
        try w.raw((&[_]u8{ 0, 0, 0 })[0 .. (4 - bytes.bytes.items.len % 4) % 4]);
    }

    fn makesValue(self: *const File, type_of: u64) Error!bool {
        return (try self.functionType(type_of)).makes_value;
    }

    fn functionType(self: *const File, id: u64) Error!Type {
        if (id >= self.types.items.len or self.types.items[@intCast(id)].kind != .function) return error.Malformed;
        return self.types.items[@intCast(id)];
    }

    fn writeBody(self: *File, in: split.Entered, of: u32) Error!void {
        const w = &self.out;
        const head = try split.enterBlock(w, self.module.width, block.function, in.width);
        // Its own values have the numbers after all of the module's, its arguments first.
        var next: u32 = @intCast(self.named.items.len + self.constants + (try self.functionType(self.named.items[of].type_of.?)).arguments);
        self.gone.clearRetainingCapacity();
        self.place.clearRetainingCapacity();
        var place_is_written = false;
        var last_is_gone = false;
        var instructions: u32 = 0;
        // What is copied goes in one piece, up to what is not.
        var from = self.reader.at;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const start = self.reader.at;
            const id = self.reader.bits(in.width);
            if (id == 2) return error.UnknownTable;
            if (id < 2) {
                try w.copy(&self.reader, from, start);
                if (id == 0) {
                    try split.expectEnd(&self.reader, in);
                    break;
                }
                const inner = try split.enter(&self.reader);
                switch (inner.block) {
                    // The values that the calls for a debugger are about: no other instruction has any.
                    block.metadata => {},
                    block.metadata_of_instructions => try self.writeAttachments(in.width, inner),
                    // What the compiler calls its blocks ("Then", "BlockErr"). LLVM would carry each on
                    // into every copy of the function, and name what it makes after it.
                    block.names_in_body => {},
                    else => return error.UnknownTable,
                }
                self.reader.at = inner.end;
                from = self.reader.at;
                continue;
            }
            const kind = try self.of_bodies.code(.{ .bytes = self.reader.bytes, .at = start }, in.width);
            switch (kind) {
                new_place, same_place => {
                    try w.copy(&self.reader, from, start);
                    if (kind == new_place) {
                        try self.of_bodies.read(&self.reader, id, self.arena, &self.place);
                        try self.placeOfFunction();
                        place_is_written = false;
                    } else {
                        _ = try self.of_bodies.pass(&self.reader, id);
                        if (self.place.items.len == 0) return error.Malformed;
                    }
                    if (!last_is_gone) {
                        // "The same as before" is what was written before.
                        try split.record(w, in.width, if (kind == same_place and place_is_written) &.{same_place} else self.place.items);
                        place_is_written = true;
                    }
                    from = self.reader.at;
                },
                records.body_code.call => {
                    try self.of_bodies.read(&self.reader, id, self.arena, &self.fields);
                    const values = self.fields.items;
                    const type_at = try records.calledType(values);
                    if (type_at + 1 >= values.len) return error.Malformed;
                    const called = try self.functionType(values[type_at]);
                    const callee = next -% (std.math.cast(u32, values[type_at + 1]) orelse return error.Malformed);
                    last_is_gone = callee < self.named.items.len and self.named.items[callee].for_debugger;
                    if (last_is_gone) {
                        try w.copy(&self.reader, from, start);
                        from = self.reader.at;
                        try self.gone.append(self.arena, instructions);
                        self.calls += 1;
                    } else if (called.takes_metadata) return error.UnknownRecord;
                    next += @intFromBool(called.makes_value);
                    instructions += 1;
                },
                else => {
                    _ = try self.of_bodies.pass(&self.reader, id);
                    if (isInstruction(kind)) {
                        last_is_gone = false;
                        next += @intFromBool(records.makesValue(kind));
                        instructions += 1;
                    }
                },
            }
        }
        try split.leaveBlock(w, in.width, head);
    }

    /// The place in `place`, as one of a function, in new numbers.
    fn placeOfFunction(self: *File) Error!void {
        const values = self.place.items;
        if (values.len <= here_field.copied_to) return error.Malformed;
        if (values[here_field.scope] > 0) values[here_field.scope] = 1 + try self.functionOf(values[here_field.scope] - 1);
        try records.ofBody(values, null, Renumbered{ .file = self });
    }

    /// Which metadata a function and its instructions have.
    fn writeAttachments(self: *File, outer: u7, in: split.Entered) Error!void {
        const w = &self.out;
        const head = try split.enterBlock(w, outer, in.block, in.width);
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const id = self.reader.bits(in.width);
            if (id == 0) {
                try split.expectEnd(&self.reader, in);
                break;
            }
            if (id < 3) return error.UnknownTable;
            try self.of_attachments.read(&self.reader, id, self.arena, &self.fields);
            const values = self.fields.items;
            if (values[0] != records.metadata_code.attachment) return error.UnknownTable;
            // With the number of an instruction before the pairs, or without one for the function.
            if (values.len % 2 == 0) {
                const before = std.sort.lowerBound(u32, self.gone.items, std.math.cast(u32, values[1]) orelse return error.Malformed, order);
                if (before < self.gone.items.len and self.gone.items[before] == values[1]) continue;
                values[1] -= before;
            }
            try records.ofMetadata(values, Renumbered{ .file = self });
            try split.record(w, in.width, values);
        }
        try split.leaveBlock(w, in.width, head);
    }

    fn order(asked: u32, one: u32) std.math.Order {
        return std.math.order(asked, one);
    }
};
