//! One file of LLVM's bitcode, as Zig's compiler writes it before any of LLVM's
//! passes, in several files that LLVM can compile apart from each other (GitHub
//! #1818).
//!
//! Every part has all of the file's tables - types, constants, metadata, names, and a
//! record for each variable and function in its place - so every number in it means
//! what it meant. The body of a function goes, bit for bit, to exactly one part; the
//! others have a declaration in its record's place. So does a variable's definition.
//! What was private to the file and is defined in one part gets a hidden name that
//! the link can see: LLVM makes the same code for a call of it, and it is in no table
//! that another program reads. Such a name has a `#` for each `@`: to a linker of ELF
//! files `@@` ends the name and begins a version, so that "no @@iterator is false" and
//! "no @@iterator is false.check" were one function to it, and a test called itself.
//! And its numbers are others: the compiler counts what it makes, `eql__func_21207`,
//! some of it by the thread that made it, so that a changed comment could change a name
//! that every part has, and LLVM made every part again. Here the functions of one name
//! are counted, each name by itself. The parts have a table of the names of their own.
//!
//! What the splitter does not know it refuses: a file that it accepts and splits
//! wrongly would be a program that is wrong. check.zig compares the parts with the
//! file again, and shares nothing with this one.

const std = @import("std");
const bitstream = @import("bitstream.zig");
const Reader = bitstream.Reader;
const Writer = bitstream.Writer;
const Allocator = std.mem.Allocator;

pub const magic = "BC\xC0\xDE";

/// Block and record numbers of LLVM's bitcode (llvm/Bitcode/LLVMBitCodes.h; std/zig/llvm/ir.zig).
pub const block = struct {
    pub const module = 8;
    pub const constants = 11;
    pub const function = 12;
    /// The names, one after the other in one blob.
    pub const names = 23;
};
pub const module_code = struct {
    pub const version = 1;
    pub const triple = 2;
    pub const data_layout = 3;
    pub const assembly = 4;
    pub const variable = 7;
    pub const function = 8;
    /// COMDAT, which has a name in the table too.
    pub const sections_to_keep_one_of = 12;
    /// Where in the file a table of the functions' places begins.
    pub const function_places = 13;
    pub const alias = 14;
};
/// As Zig writes them (std/zig/llvm/Builder.zig `Linkage`): LLVM has other numbers for
/// four of them too.
pub const linkage = struct {
    pub const external = 0;
    pub const weak = 1;
    pub const internal = 3;
    pub const linkonce = 4;
    pub const extern_weak = 7;
    pub const private = 9;
    pub const weak_odr = 10;
    pub const linkonce_odr = 11;
};
pub const hidden = 1;
pub const dso_local = 1;

/// Where a value of a record stands after its code.
pub const function_field = struct {
    pub const name_length = 1;
    pub const calling_convention = 3;
    pub const is_declaration = 4;
    pub const linkage = 5;
    pub const visibility = 9;
    pub const preemption = 17;
    pub const count = 19;
};
pub const variable_field = struct {
    pub const name_length = 1;
    pub const constant = 3;
    /// The initial value's number and one more; 0 in a declaration.
    pub const value = 4;
    pub const linkage = 5;
    pub const visibility = 8;
    pub const unnamed_address = 10;
    pub const preemption = 15;
    pub const count = 16;
};
pub const alias_field = struct {
    pub const named = 4;
    pub const linkage = 5;
    pub const count = 11;
};

pub const Error = error{
    Malformed,
    /// A linkage that Zig writes for nothing that is defined in a program of Crane's.
    UnknownLinkage,
    /// What the link would have to find by a name has none.
    PrivateWithoutName,
    /// Two copies of a variable, or of a constant whose address means something.
    CopyWouldDiffer,
    /// An alias of anything but a variable or a function.
    UnknownAlias,
    /// A table that says where in the file something stands, or the names before the module.
    UnknownTable,
    /// A name with `#` for `@` is another one's.
    NameTaken,
    TooManyParts,
} || Allocator.Error;

/// What a value number of the module's own records is: the first of all value
/// numbers, in the records' order.
const Named = struct {
    kind: enum { variable, function },
    /// Which part defines it: `everywhere`, `nowhere` (a declaration in the file) or its number.
    part: u32,
    calling_convention: u64 = 0,
    /// Its name in the file's table of the names, and once that was read in the parts'.
    name: Place = .{},
    /// Private to the file, which defines it.
    private: bool = false,
};
/// Where some bytes are.
const Place = struct { at: u64 = 0, len: u64 = 0 };
const everywhere = std.math.maxInt(u32);
const nowhere = everywhere - 1;

pub const Counts = struct {
    functions: usize = 0,
    variables: usize = 0,
    /// Constants without a name: every part has its own.
    copied: usize = 0,
    made_visible: usize = 0,
    /// Of those, the ones with an `@` or a number of the compiler's in their names.
    renamed: usize = 0,
    aliases: usize = 0,
};

/// What a private name that the link sees has for an `@`.
pub const in_place_of_at = '#';

/// The bytes of each part.
pub const Parts = struct { texts: [][]const u8, counts: Counts };

/// Splits `text` into `parts` parts, all at once.
pub fn split(arena: Allocator, text: []const u8, parts: u32) Error!Parts {
    var self: Splitter = try .init(arena, try bitstream.padded(arena, text), parts);
    const texts = try arena.alloc([]const u8, parts);
    for (texts, 0..) |*t, number| {
        self.out = .{ .gpa = arena };
        t.* = try self.part(@intCast(number));
    }
    return .{ .texts = texts, .counts = self.counts };
}

/// A file for the same machine as `text` with nothing in it: what a program gets in the
/// place of a part that it is too small for.
pub fn nothing(arena: Allocator, text: []const u8) Error![]const u8 {
    if (!std.mem.startsWith(u8, text, magic) or text.len % 4 != 0) return error.Malformed;
    var self: Splitter = .{ .arena = arena, .reader = .{ .bytes = try bitstream.padded(arena, text) }, .parts = 1, .out = .{ .gpa = arena } };
    const w = &self.out;
    try w.raw(magic);
    self.reader.at = 32;
    while (self.reader.at + 64 <= self.reader.end()) {
        const start = self.reader.at;
        if (self.reader.bits(2) != 1) return error.Malformed;
        const in = try self.enter();
        if (in.block != block.module) {
            if (in.block == block.names) try writeNames(w, "") else try w.raw(self.reader.slice(start, in.end));
            self.reader.at = in.end;
            continue;
        }
        const head = try enterBlock(w, block.module, in.width);
        var abbreviations: bitstream.Abbreviations = .{ .arena = arena };
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => break,
                1 => self.reader.at = (try self.enter()).end,
                2 => try abbreviations.define(&self.reader),
                else => {
                    try abbreviations.read(&self.reader, id, arena, &self.fields);
                    switch (self.fields.items[0]) {
                        module_code.version, module_code.triple, module_code.data_layout => try Splitter.record(w, in.width, self.fields.items[0], self.fields.items[1..]),
                        else => {},
                    }
                },
            }
        }
        try leaveBlock(w, in.width, head);
        self.reader.at = in.end;
    }
    return w.bytes.items;
}

const Entered = struct { block: u64, width: u7, end: usize };

/// Begins a block of the file's own level in a part. Where its length goes, once it is known.
fn enterBlock(w: *Writer, id: u64, width: u7) Allocator.Error!usize {
    try w.bits(1, 2);
    try w.vbr(id, 8);
    try w.vbr(width, 4);
    try w.alignWord();
    const head = w.bytes.items.len;
    try w.bits(0, 32);
    try w.alignWord();
    return head;
}

/// Ends such a block, whose length stands at `head`.
fn leaveBlock(w: *Writer, width: u7, head: usize) Allocator.Error!void {
    try w.bits(0, width);
    try w.alignWord();
    w.patchWord(head, @intCast((w.bytes.items.len - head - 4) / 4));
}

/// Writes the block of the names, one record with a blob.
fn writeNames(w: *Writer, names: []const u8) Allocator.Error!void {
    const width = 3;
    const head = try enterBlock(w, block.names, width);
    // An abbreviation of two operands: the record's code, which is written nowhere else,
    // and the blob.
    try w.bits(2, width);
    try w.vbr(2, 5);
    try w.bits(1, 1);
    try w.vbr(blob_code, 8);
    try w.bits(0, 1);
    try w.bits(5, 3);
    try w.bits(4, width);
    try w.vbr(names.len, 6);
    try w.alignWord();
    try w.raw(names);
    try w.raw((&[_]u8{ 0, 0, 0 })[0 .. (4 - names.len % 4) % 4]);
    try leaveBlock(w, width, head);
}
const blob_code = 1;

/// Where the next number of the compiler's own is in `name`, from `from` on: it follows a
/// word after `__`, as in `mem.eql__func_21207` and `main.f__struct_7.g`.
fn nextNumber(name: []const u8, from: usize) ?struct { from: usize, to: usize } {
    var i = from;
    while (std.mem.indexOfPos(u8, name, i, "__")) |at| {
        i = at + 2;
        while (i < name.len and std.ascii.isLower(name[i])) i += 1;
        if (i == at + 2 or i + 1 >= name.len or name[i] != '_' or !std.ascii.isDigit(name[i + 1])) continue;
        i += 1;
        const first = i;
        while (i < name.len and std.ascii.isDigit(name[i])) i += 1;
        return .{ .from = first, .to = i };
    }
    return null;
}

/// One file, and each of its parts in turn: a file is some hundred megabytes, and only
/// one part is in memory beside it.
pub const Splitter = struct {
    arena: Allocator,
    reader: Reader,
    parts: u32,
    /// The part that is written, and its number. The next one takes its memory.
    out: Writer,
    number: u32 = 0,
    fields: std.ArrayList(u64) = .empty,
    /// The module's variables, functions and aliases, by value number.
    named: std.ArrayList(Named) = .empty,
    /// Their names, as every part has them.
    names: ?[]const u8 = null,
    renamed: usize = 0,
    /// For each function that the file defines, in order, the part of its body.
    bodies: std.ArrayList(u32) = .empty,
    /// How many bits each body has.
    sizes: std.ArrayList(usize) = .empty,
    /// A constant that is, or is made of, the address of a block of a function: that
    /// function's number. Such a constant is right only where the function's body is.
    block_of: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    counts: Counts = .{},

    /// `text`: the file and `bitstream.padding` zeros after it.
    pub fn init(arena: Allocator, text: []const u8, parts: u32) Error!Splitter {
        if (parts == 0 or parts > 64) return error.TooManyParts;
        var self: Splitter = .{ .arena = arena, .reader = .{ .bytes = text }, .parts = parts, .out = .{ .gpa = arena } };
        const length = text.len - bitstream.padding;
        if (!std.mem.startsWith(u8, text[0..length], magic) or length % 4 != 0) return error.Malformed;
        self.reader.at = 32;
        var met = false;
        // The file's own level: the module, and after it the table of the names.
        while (self.reader.at + 64 <= self.reader.end()) {
            if (self.reader.bits(2) != 1) return error.Malformed;
            const inner = try self.enter();
            if (inner.block == block.module) {
                if (met) return error.UnknownTable;
                met = true;
                try self.learn(inner);
            } else if (inner.block == block.names) {
                if (!met or self.names != null) return error.UnknownTable;
                const blob = try self.tableOfNames(inner);
                try self.rename(text[blob.from..blob.to]);
            }
            self.reader.at = inner.end;
        }
        if (self.reader.at != self.reader.end()) return error.Malformed;
        if (met and self.names == null) return error.UnknownTable;
        return self;
    }

    /// The bytes of part `number`, until the next one is made. They are made in their order.
    pub fn part(self: *Splitter, number: u32) Error![]const u8 {
        const w = &self.out;
        self.number = number;
        self.counts = .{ .renamed = self.renamed };
        w.bytes.clearRetainingCapacity();
        // The file without the bodies of the others. The records grow a little.
        const most = (self.reader.end() - self.others(number)) / 8;
        try w.bytes.ensureTotalCapacityPrecise(w.gpa, most + most / 16);
        try w.raw(magic);
        self.reader.at = 32;
        while (self.reader.at + 64 <= self.reader.end()) {
            const start = self.reader.at;
            self.reader.at += 2;
            const inner = try self.enter();
            switch (inner.block) {
                block.module => try self.moduleAgain(inner),
                block.names => try writeNames(w, self.names.?),
                else => try w.raw(self.reader.slice(start, inner.end)),
            }
            self.reader.at = inner.end;
        }
        return w.bytes.items;
    }

    /// Reads the head of a block, whose number (1) was read.
    fn enter(self: *Splitter) Error!Entered {
        const id = try self.reader.vbr(8);
        const width = try self.reader.vbr(4);
        self.reader.alignWord();
        const words = self.reader.bits(32);
        const end = self.reader.at + @as(usize, @intCast(words)) * 32;
        if (end > self.reader.end() or width < 2 or width > 32) return error.Malformed;
        return .{ .block = id, .width = @intCast(width), .end = end };
    }

    /// How many bits the bodies have that part `number` has not.
    fn others(self: *const Splitter, number: u32) usize {
        var sum: usize = 0;
        for (self.bodies.items, self.sizes.items) |of, size| if (of != number) {
            sum += size;
        };
        return sum;
    }

    /// The first walk over the module: which part each function, variable and alias
    /// belongs to. The bodies are dealt out by their size, in the file's order: each
    /// part gets as many bits as the next.
    fn learn(self: *Splitter, in: Entered) Error!void {
        const Kind = enum { variable, function, alias };
        const Seen = struct { kind: Kind, defined: bool, of: u64 = 0, name: Place, link: u64, calling_convention: u64 = 0 };
        var records: std.ArrayList(Seen) = .empty;
        var abbreviations: bitstream.Abbreviations = .{ .arena = self.arena };
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => break,
                1 => {
                    const inner = try self.enter();
                    if (inner.block == block.function) try self.sizes.append(self.arena, inner.end - self.reader.at);
                    if (inner.block == block.constants) try self.constants(inner, records.items.len);
                    self.reader.at = inner.end;
                },
                2 => try abbreviations.define(&self.reader),
                else => {
                    try abbreviations.read(&self.reader, id, self.arena, &self.fields);
                    const values = self.fields.items[1..];
                    switch (self.fields.items[0]) {
                        module_code.function => {
                            if (values.len != function_field.count) return error.Malformed;
                            try records.append(self.arena, .{
                                .kind = .function,
                                .defined = values[function_field.is_declaration] == 0,
                                .name = .{ .at = values[0], .len = values[1] },
                                .link = values[function_field.linkage],
                                .calling_convention = values[function_field.calling_convention],
                            });
                        },
                        module_code.variable => {
                            if (values.len != variable_field.count) return error.Malformed;
                            const value = values[variable_field.value];
                            try records.append(self.arena, .{
                                .kind = .variable,
                                .defined = value != 0,
                                .of = value -| 1,
                                .name = .{ .at = values[0], .len = values[1] },
                                .link = values[variable_field.linkage],
                            });
                        },
                        module_code.alias => {
                            if (values.len != alias_field.count) return error.Malformed;
                            try records.append(self.arena, .{
                                .kind = .alias,
                                .defined = true,
                                .of = values[alias_field.named],
                                .name = .{ .at = values[0], .len = values[1] },
                                .link = values[alias_field.linkage],
                            });
                        },
                        module_code.function_places, module_code.sections_to_keep_one_of => return error.UnknownTable,
                        else => {},
                    }
                },
            }
        }

        var all: u64 = 0;
        for (self.sizes.items) |size| all += size;
        try self.bodies.ensureTotalCapacityPrecise(self.arena, self.sizes.items.len);
        var before: u64 = 0;
        for (self.sizes.items) |size| {
            self.bodies.appendAssumeCapacity(@intCast(@min(self.parts - 1, @as(u128, before) * self.parts / @max(1, all))));
            before += size;
        }
        try self.named.ensureTotalCapacityPrecise(self.arena, records.items.len);
        var function: usize = 0;
        for (records.items) |r| {
            const private = r.defined and r.kind != .alias and (r.link == linkage.internal or r.link == linkage.private);
            if (r.kind != .function) {
                self.named.appendAssumeCapacity(.{ .kind = .variable, .part = nowhere, .name = r.name, .private = private });
                continue;
            }
            self.named.appendAssumeCapacity(.{ .kind = .function, .part = nowhere, .calling_convention = r.calling_convention, .name = r.name, .private = private });
            if (!r.defined) continue;
            if (function >= self.bodies.items.len) return error.Malformed;
            self.named.items[self.named.items.len - 1].part = self.bodies.items[function];
            function += 1;
        }
        if (function != self.bodies.items.len) return error.Malformed;
        // The variables, now that a function's part is known.
        var next: u32 = 0;
        for (records.items, self.named.items) |r, *n| if (r.kind == .variable and r.defined) {
            if (self.block_of.get(r.of)) |owner| {
                if (owner >= self.named.items.len or self.named.items[@intCast(owner)].kind != .function) return error.Malformed;
                n.part = self.named.items[@intCast(owner)].part;
                if (n.part == nowhere) return error.Malformed;
            } else if (r.name.len == 0) {
                n.part = everywhere;
            } else {
                n.part = next;
                next = (next + 1) % self.parts;
            }
        };
        // An alias is where what it names is; it may name one that follows it.
        for (records.items, self.named.items) |r, *n| if (r.kind == .alias) {
            if (r.of >= records.items.len or records.items[@intCast(r.of)].kind == .alias) return error.UnknownAlias;
            n.* = self.named.items[@intCast(r.of)];
            n.name = r.name;
            n.private = false;
            if (n.part == everywhere or n.part == nowhere) return error.UnknownAlias;
        };
    }

    /// Finds the constants that name a block of a function. `first`: the value number
    /// of the first of them.
    fn constants(self: *Splitter, in: Entered, first: usize) Error!void {
        const code = struct {
            const set_type = 1;
            const aggregate = 7;
            const cast = 11;
            const block_address = 21;
        };
        const Made = struct { value: u64, of: []const u64 };
        var made: std.ArrayList(Made) = .empty;
        var abbreviations: bitstream.Abbreviations = .{ .arena = self.arena };
        var value: u64 = first;
        const known = self.block_of.count();
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => break,
                1 => return error.Malformed,
                2 => try abbreviations.define(&self.reader),
                else => {
                    try abbreviations.read(&self.reader, id, self.arena, &self.fields);
                    const values = self.fields.items[1..];
                    switch (self.fields.items[0]) {
                        code.set_type => continue,
                        code.block_address => {
                            if (values.len < 2) return error.Malformed;
                            try self.block_of.put(self.arena, value, values[1]);
                        },
                        code.aggregate => try made.append(self.arena, .{ .value = value, .of = try self.arena.dupe(u64, values) }),
                        code.cast => if (values.len >= 3) try made.append(self.arena, .{ .value = value, .of = try self.arena.dupe(u64, values[2..3]) }),
                        else => {},
                    }
                    value += 1;
                },
            }
        }
        if (self.block_of.count() == known) return;
        // What is made of such a constant names the block too, until nothing changes.
        var changed = true;
        while (changed) {
            changed = false;
            for (made.items) |m| {
                if (self.block_of.contains(m.value)) continue;
                for (m.of) |of| if (self.block_of.get(of)) |function| {
                    try self.block_of.put(self.arena, m.value, function);
                    changed = true;
                    break;
                };
            }
        }
    }

    /// The second walk: the module again, into the part.
    fn moduleAgain(self: *Splitter, in: Entered) Error!void {
        const w = &self.out;
        const head = try enterBlock(w, block.module, in.width);
        var abbreviations: bitstream.Abbreviations = .{ .arena = self.arena };
        var body: usize = 0;
        var value: usize = 0;
        while (true) {
            const start = self.reader.at;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => break,
                1 => {
                    const inner = try self.enter();
                    // The bits of the block's head may stand elsewhere in a word, its
                    // body is on one.
                    const words = (inner.end - self.reader.at) / 32;
                    const text = self.reader.slice(self.reader.at, inner.end);
                    if (inner.block != block.function or self.bodies.items[body] == self.number) try enterCopy(w, in.width, inner, words, text);
                    if (inner.block == block.function) body += 1;
                    self.reader.at = inner.end;
                },
                2 => {
                    try abbreviations.define(&self.reader);
                    try w.copy(&self.reader, start, self.reader.at);
                },
                else => {
                    try abbreviations.read(&self.reader, id, self.arena, &self.fields);
                    const code = self.fields.items[0];
                    const values = self.fields.items[1..];
                    switch (code) {
                        module_code.function, module_code.variable, module_code.alias => {
                            const named = self.named.items[value];
                            value += 1;
                            values[0] = named.name.at;
                            values[1] = named.name.len;
                            switch (code) {
                                module_code.function => try self.functionRecord(in.width, values, named),
                                module_code.variable => try self.variableRecord(in.width, values, named),
                                else => try self.aliasRecord(in.width, values, named),
                            }
                        },
                        // Assembly of the file's own is in the program once.
                        module_code.assembly => if (self.number == 0) try w.copy(&self.reader, start, self.reader.at),
                        else => try w.copy(&self.reader, start, self.reader.at),
                    }
                },
            }
        }
        try leaveBlock(w, in.width, head);
    }

    fn enterCopy(w: *Writer, width: u7, inner: Entered, words: usize, text: []const u8) !void {
        try w.bits(1, width);
        try w.vbr(inner.block, 8);
        try w.vbr(inner.width, 4);
        try w.alignWord();
        try w.bits(words, 32);
        try w.alignWord();
        try w.raw(text);
    }

    fn functionRecord(self: *Splitter, width: u7, values: []u64, named: Named) Error!void {
        if (named.part != nowhere) {
            self.counts.functions += 1;
            try self.shared(values, function_field.name_length, function_field.linkage, function_field.visibility, function_field.preemption);
        }
        if (named.part != self.number and named.part != nowhere) {
            values[function_field.is_declaration] = 1;
            values[function_field.linkage] = linkage.external;
        }
        try record(&self.out, width, module_code.function, values);
    }

    fn variableRecord(self: *Splitter, width: u7, values: []u64, named: Named) Error!void {
        if (named.part == everywhere) {
            // A constant, and nobody asks whether two of them are one.
            if (values[variable_field.constant] & 1 == 0 or values[variable_field.unnamed_address] == 0) return error.CopyWouldDiffer;
            self.counts.copied += 1;
        } else if (named.part != nowhere) {
            self.counts.variables += 1;
            try self.shared(values, variable_field.name_length, variable_field.linkage, variable_field.visibility, variable_field.preemption);
        }
        if (named.part != self.number and named.part != nowhere and named.part != everywhere) {
            values[variable_field.value] = 0;
            values[variable_field.linkage] = linkage.external;
        }
        try record(&self.out, width, module_code.variable, values);
    }

    /// The record of one that is defined in one part and used in others: what was
    /// private to the file is hidden, and what may be left out where nobody uses it is
    /// kept, because its users are elsewhere.
    fn shared(self: *Splitter, values: []u64, name: usize, link: usize, visibility: usize, preemption: usize) Error!void {
        switch (values[link]) {
            linkage.external, linkage.weak, linkage.weak_odr => {},
            linkage.linkonce => values[link] = linkage.weak,
            linkage.linkonce_odr => values[link] = linkage.weak_odr,
            linkage.internal, linkage.private => {
                if (values[name] == 0) return error.PrivateWithoutName;
                values[link] = linkage.external;
                values[visibility] = hidden;
                values[preemption] = dso_local;
                self.counts.made_visible += 1;
            },
            else => return error.UnknownLinkage,
        }
    }

    /// Where the names stand in the block of their table, whose head was read.
    fn tableOfNames(self: *Splitter, in: Entered) Error!@FieldType(bitstream.Abbreviations, "blob") {
        var abbreviations: bitstream.Abbreviations = .{ .arena = self.arena };
        var found = false;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => break,
                1 => return error.Malformed,
                2 => try abbreviations.define(&self.reader),
                else => {
                    try abbreviations.read(&self.reader, id, self.arena, &self.fields);
                    if (found or self.fields.items[0] != blob_code) return error.Malformed;
                    found = true;
                },
            }
        }
        return if (found) abbreviations.blob else error.Malformed;
    }

    /// Makes the parts' table of the names from the file's: in the order of the values, and
    /// what was private under a name that does not change with what else is in the program.
    /// No two names may be one after it.
    fn rename(self: *Splitter, table: []const u8) Error!void {
        // How many names there were that are the same but for their numbers, by a hash:
        // two of one hash have the count together, and still no number twice.
        var met: std.AutoHashMapUnmanaged(u64, usize) = .empty;
        var out: std.ArrayList(u8) = .empty;
        try out.ensureTotalCapacity(self.arena, table.len + 4);
        for (self.named.items) |*n| {
            if (n.name.at > table.len or n.name.len > table.len - n.name.at) return error.Malformed;
            const was = table[@intCast(n.name.at)..][0..@intCast(n.name.len)];
            const start = out.items.len;
            const first = if (n.private) nextNumber(was, 0) else null;
            if (first == null) {
                try out.appendSlice(self.arena, was);
            } else {
                var hash: std.hash.Wyhash = .init(0);
                var from: usize = 0;
                while (nextNumber(was, from)) |number| : (from = number.to) hash.update(was[from..number.from]);
                hash.update(was[from..]);
                const count = try met.getOrPut(self.arena, hash.final());
                if (!count.found_existing) count.value_ptr.* = 0;
                from = 0;
                while (nextNumber(was, from)) |number| : (from = number.to) try out.print(self.arena, "{s}{d}", .{ was[from..number.from], count.value_ptr.* });
                try out.appendSlice(self.arena, was[from..]);
                count.value_ptr.* += 1;
            }
            n.name = .{ .at = start, .len = out.items.len - start };
            const is = out.items[start..];
            const at_sign = n.private and std.mem.indexOfScalar(u8, is, '@') != null;
            if (at_sign) std.mem.replaceScalar(u8, is, '@', in_place_of_at);
            if (at_sign or first != null) self.renamed += 1;
        }
        self.names = out.items;
        var taken: std.StringHashMapUnmanaged(void) = .empty;
        try taken.ensureTotalCapacity(self.arena, @intCast(self.named.items.len));
        for (self.named.items) |n| if (n.name.len > 0) {
            if (taken.getOrPutAssumeCapacity(out.items[@intCast(n.name.at)..][0..@intCast(n.name.len)]).found_existing) return error.NameTaken;
        };
    }

    /// An alias is where what it names is defined; elsewhere a declaration of the same
    /// kind has its place among the value numbers.
    fn aliasRecord(self: *Splitter, width: u7, values: []const u64, named: Named) Error!void {
        self.counts.aliases += 1;
        const link = values[alias_field.linkage];
        if (link != linkage.external and link != linkage.weak and link != linkage.weak_odr) return error.UnknownLinkage;
        const w = &self.out;
        if (named.part == self.number) return record(w, width, module_code.alias, values);
        // The alias's fields: name, type, address space, the aliased, linkage,
        // visibility, DLL storage, thread-local, unnamed address, preemption.
        switch (named.kind) {
            .function => try record(w, width, module_code.function, &.{
                values[0], values[1], values[2], named.calling_convention, 1, linkage.external, 0, 0,          0,         values[6],
                0,         values[9], 0,         values[7],                0, 0,                0, values[10], values[3],
            }),
            .variable => try record(w, width, module_code.variable, &.{
                values[0], values[1], values[2], (values[3] << 2) | 2, 0, linkage.external, 0, 0, values[6], values[8],
                values[9], 0,         values[7], 0,                    0, values[10],
            }),
        }
    }

    fn record(w: *Writer, width: u7, code: u64, values: []const u64) !void {
        try w.bits(3, width);
        try w.vbr(code, 6);
        try w.vbr(values.len, 6);
        for (values) |v| try w.vbr(v, 6);
    }
};
