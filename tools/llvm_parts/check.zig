//! Whether the parts of a file of LLVM's bitcode are that file (GitHub #1818).
//!
//! It reads the file and the parts with the reader of Zig's own library and shares
//! no code with split.zig, which made them. A part is walked beside the file:
//! - every table of the file is in every part, byte for byte;
//! - every function, variable and alias has its record in its place in every part,
//!   with the same name, type and attributes, so a value number means the same;
//! - every body is in exactly one part, byte for byte, and is there the body of the
//!   function that it was the body of;
//! - every variable that the file defines is defined in one part, with the same
//!   value, or it is a constant without a name, which every part may have for itself;
//! - every name is the file's, but that one which was private has a `#` for each `@`
//!   and may have others of the compiler's own numbers, the same in every part, and no
//!   two are the same: a linker of ELF files ends a name at `@@`.
//!
//! LLVM checks each part again when it reads it, and the link that every name is
//! there once. What neither of them can see is a call that goes to another function of
//! the same type, or a body under another function's name: that is what this is for.

const std = @import("std");
const BitcodeReader = std.zig.llvm.BitcodeReader;
const Allocator = std.mem.Allocator;

pub const Fault = struct {
    part: usize,
    what: []const u8,
    /// The value number, or the number of the body, that it is about.
    at: usize = 0,
};

/// LLVM's numbers (llvm/Bitcode/LLVMBitCodes.h).
const module_block = 8;
const function_block = 12;
const names_block = 23;
const Code = enum(u32) { assembly = 4, variable = 7, function = 8, alias = 14, _ };

/// The first fault of `parts` as the parts of `file`; null when they are that.
pub fn check(gpa: Allocator, file: []const u8, parts: []const []const u8) !?Fault {
    var checker: Checker = .init(gpa, file);
    defer checker.deinit();
    for (parts) |part| if (try checker.next(part)) |fault| return fault;
    return checker.end();
}

/// The parts of `file` one after the other, each compared before the next one is there.
pub const Checker = struct {
    gpa: Allocator,
    file: []const u8,
    /// How many parts were compared.
    parts: usize = 0,
    memory: std.heap.ArenaAllocator,
    defined: Defined = .{},

    pub fn init(gpa: Allocator, file: []const u8) Checker {
        return .{ .gpa = gpa, .file = file, .memory = .init(gpa) };
    }

    pub fn deinit(self: *Checker) void {
        self.memory.deinit();
    }

    /// The first fault of `part` as the next of the file's parts.
    pub fn next(self: *Checker, part: []const u8) !?Fault {
        defer self.parts += 1;
        self.defined.arena = self.memory.allocator();
        return checkPart(self.gpa, self.file, part, self.parts, &self.defined);
    }

    /// What no part has, or two have, once every part was compared.
    pub fn end(self: *const Checker) ?Fault {
        // What the file defines was counted with the first part.
        for (self.defined.bodies.items, 0..) |times, n| if (times != 1) return .{ .part = self.parts, .what = if (times == 0) "a body is in no part" else "a body is in two parts", .at = n };
        for (self.defined.values.items, 0..) |v, n| switch (v.kind) {
            .declared => {},
            .once => if (v.times != 1) return .{ .part = self.parts, .what = if (v.times == 0) "nothing defines what the file defines" else "two parts define one thing", .at = n },
            .anywhere => if (v.times == 0) return .{ .part = self.parts, .what = "a constant is in no part", .at = n },
        };
        return null;
    }
};

/// How often each thing of the file is in the parts.
const Defined = struct {
    arena: Allocator = undefined,
    bodies: std.ArrayList(u32) = .empty,
    values: std.ArrayList(Value) = .empty,
    /// The table of the names as each part must have it, once the first was read.
    names: ?[]const u8 = null,

    const Value = struct { kind: enum { declared, once, anywhere }, times: u32 = 0, was: Place, is: Place, private: bool };
    const Place = struct { offset: u64, length: u64 };
};

/// One of the two texts, and where its reader is.
const Side = struct {
    text: []const u8,
    stream: *std.Io.Reader,
    reader: *BitcodeReader,

    /// The bytes of the block that was just entered; it is left again.
    fn wholeBlock(self: Side, entered: BitcodeReader.Block) ![]const u8 {
        const start = self.stream.seek;
        const bytes = 4 * @as(usize, entered.len);
        if (start + bytes > self.text.len) return error.EndOfStream;
        try self.reader.skipBlock(entered);
        return self.text[start..][0..bytes];
    }
};

fn checkPart(gpa: Allocator, file: []const u8, part: []const u8, number: usize, defined: *Defined) !?Fault {
    const magic = "BC\xC0\xDE";
    if (!std.mem.startsWith(u8, part, magic)) return .{ .part = number, .what = "it is no bitcode" };
    var file_stream: std.Io.Reader = .fixed(file);
    var part_stream: std.Io.Reader = .fixed(part);
    var file_reader: BitcodeReader = .init(gpa, .{ .reader = &file_stream });
    defer file_reader.deinit();
    var part_reader: BitcodeReader = .init(gpa, .{ .reader = &part_stream });
    defer part_reader.deinit();
    try file_reader.checkMagic(magic);
    try part_reader.checkMagic(magic);
    const whole: Side = .{ .text = file, .stream = &file_stream, .reader = &file_reader };
    const own: Side = .{ .text = part, .stream = &part_stream, .reader = &part_reader };
    while (true) {
        const a = try file_reader.next() orelse break;
        const b = try part_reader.next() orelse return .{ .part = number, .what = "it ends before the file" };
        if (a != .start_block or b != .start_block or a.start_block.id != b.start_block.id) return .{ .part = number, .what = "it has other blocks than the file" };
        if (a.start_block.id == module_block) {
            if (try checkModule(gpa, whole, own, number, defined)) |fault| return fault;
        } else if (a.start_block.id == names_block) {
            if (try checkNames(whole, a.start_block, own, number, defined)) |fault| return fault;
        } else if (!std.mem.eql(u8, try whole.wholeBlock(a.start_block), try own.wholeBlock(b.start_block))) {
            return .{ .part = number, .what = "a table beside the module is another", .at = a.start_block.id };
        }
    }
    if (try part_reader.next() != null) return .{ .part = number, .what = "it goes on after the file's end" };
    return null;
}

/// The table of the names: the first part's beside the file's, name by name, and every
/// other part's beside the first's.
fn checkNames(whole: Side, entered: BitcodeReader.Block, own: Side, number: usize, defined: *Defined) !?Fault {
    const blob = try blobOf(own.reader) orelse return .{ .part = number, .what = "it has no table of its names" };
    if (defined.names) |first| {
        try whole.reader.skipBlock(entered);
        if (std.mem.indexOfDiff(u8, blob, first)) |at| return .{ .part = number, .what = "a name is another", .at = at };
    } else {
        const is = try defined.arena.dupe(u8, blob);
        const was = try blobOf(whole.reader) orelse return .{ .part = number, .what = "the file has no table of its names" };
        var each: std.StringHashMapUnmanaged(void) = .empty;
        try each.ensureTotalCapacity(defined.arena, @intCast(defined.values.items.len));
        for (defined.values.items, 0..) |v, i| {
            const name = try nameAt(is, v.is);
            if (!mayBe(try nameAt(was, v.was), name, v.private)) return .{ .part = number, .what = if (v.private) "a name is another" else "a name that others know is another", .at = i };
            if (name.len > 0 and each.getOrPutAssumeCapacity(name).found_existing) return .{ .part = number, .what = "two things have one name", .at = i };
        }
        defined.names = is;
        try leave(whole.reader);
    }
    try leave(own.reader);
    return null;
}

/// Whether a part may have `is` for the name `was`.
fn mayBe(was: []const u8, is: []const u8, private: bool) bool {
    if (!private) return std.mem.eql(u8, was, is);
    var i: usize = 0;
    var j: usize = 0;
    while (i < was.len and j < is.len) {
        if (std.ascii.isDigit(was[i]) and afterItsWord(was[0..i])) {
            if (!std.ascii.isDigit(is[j])) return false;
            while (i < was.len and std.ascii.isDigit(was[i])) i += 1;
            while (j < is.len and std.ascii.isDigit(is[j])) j += 1;
            continue;
        }
        if (was[i] != is[j] and !(was[i] == '@' and is[j] == '#')) return false;
        i += 1;
        j += 1;
    }
    return i == was.len and j == is.len;
}

/// Whether what follows `before` is a number of the compiler's own: a word stands between
/// `__` and `_`.
fn afterItsWord(before: []const u8) bool {
    if (!std.mem.endsWith(u8, before, "_")) return false;
    const word_end = before.len - 1;
    var at = word_end;
    while (at > 0 and std.ascii.isLower(before[at - 1])) at -= 1;
    return at < word_end and std.mem.endsWith(u8, before[0..at], "__");
}

fn nameAt(names: []const u8, place: Defined.Place) ![]const u8 {
    if (place.offset > names.len or place.length > names.len - place.offset) return error.EndOfStream;
    return names[@intCast(place.offset)..][0..@intCast(place.length)];
}

/// The blob of the block that was just entered, until the reader goes on.
fn blobOf(reader: *BitcodeReader) !?[]const u8 {
    return switch (try reader.next() orelse return null) {
        .record => |record| record.blob,
        .start_block, .end_block => null,
    };
}

/// The block that was entered has nothing more, or nothing of use.
fn leave(reader: *BitcodeReader) !void {
    while (try reader.next()) |item| switch (item) {
        .end_block => return,
        .start_block => |inner| try reader.skipBlock(inner),
        .record => {},
    };
    return error.EndOfStream;
}

fn checkModule(gpa: Allocator, whole: Side, own: Side, number: usize, defined: *Defined) !?Fault {
    // The bodies stand in the order of the functions that are defined: in a part, of
    // those that it defines.
    var here: std.ArrayList(bool) = .empty;
    defer here.deinit(gpa);
    var values: std.ArrayList(u64) = .empty;
    defer values.deinit(gpa);
    var value: usize = 0;
    var body: usize = 0;
    while (true) {
        const a = (try whole.reader.next()).?;
        switch (a) {
            .end_block => {
                const b = (try own.reader.next()).?;
                if (b != .end_block) return .{ .part = number, .what = "it has more than the file" };
                break;
            },
            .start_block => |entered| if (entered.id == function_block) {
                if (body >= here.items.len) return .{ .part = number, .what = "a body without a function", .at = body };
                const text = try whole.wholeBlock(entered);
                if (number == 0) try defined.bodies.append(defined.arena, 0);
                if (here.items[body]) {
                    const b = (try own.reader.next()).?;
                    if (b != .start_block or b.start_block.id != function_block) return .{ .part = number, .what = "a function that it defines has no body", .at = body };
                    if (!std.mem.eql(u8, text, try own.wholeBlock(b.start_block))) return .{ .part = number, .what = "a function has another body", .at = body };
                    defined.bodies.items[body] += 1;
                }
                body += 1;
            } else {
                const b = (try own.reader.next()).?;
                if (b != .start_block or b.start_block.id != entered.id) return .{ .part = number, .what = "it has other tables than the file", .at = entered.id };
                if (!std.mem.eql(u8, try whole.wholeBlock(entered), try own.wholeBlock(b.start_block))) return .{ .part = number, .what = "a table is another", .at = entered.id };
            },
            .record => |record| {
                const code: Code = @fromBackingInt(record.id);
                if (code == .assembly and number != 0) continue; // the program's own assembly is in the first part
                values.clearRetainingCapacity();
                try values.appendSlice(gpa, record.operands);
                const b = (try own.reader.next()).?;
                if (b != .record) return .{ .part = number, .what = "a record is missing", .at = value };
                const mine = b.record;
                switch (code) {
                    .variable, .function, .alias => {
                        const was = Named.of(code, values.items) orelse return .{ .part = number, .what = "a record that is too short", .at = value };
                        const is = Named.of(@fromBackingInt(mine.id), mine.operands) orelse return .{ .part = number, .what = "a record that is too short", .at = value };
                        if (number == 0) try defined.values.append(defined.arena, .{
                            .kind = if (!was.defined) .declared else if (was.name.length == 0) .anywhere else .once,
                            .was = was.name,
                            .is = is.name,
                            .private = was.defined and (was.linkage == .internal or was.linkage == .private),
                        });
                        if (!std.meta.eql(defined.values.items[value].is, is.name)) return .{ .part = number, .what = "another name", .at = value };
                        if (try sameName(was, is)) |what| return .{ .part = number, .what = what, .at = value };
                        if (is.defined) defined.values.items[value].times += 1;
                        if (code == .function and was.defined) try here.append(gpa, is.defined);
                        value += 1;
                    },
                    else => if (mine.id != record.id or !std.mem.eql(u64, values.items, mine.operands) or !std.mem.eql(u8, record.blob, mine.blob)) return .{ .part = number, .what = "a record of the module is another", .at = record.id },
                }
            },
        }
    }
    if (body != here.items.len) return .{ .part = number, .what = "a function without a body", .at = body };
    return if (sameAbbreviations(whole.reader, own.reader)) null else .{ .part = number, .what = "the abbreviations of its blocks are others" };
}

/// Whether both texts have the same block of abbreviations for other blocks, which the
/// reader takes for itself.
fn sameAbbreviations(a: *const BitcodeReader, b: *const BitcodeReader) bool {
    if (a.block_info.count() != b.block_info.count()) return false;
    var it = a.block_info.iterator();
    while (it.next()) |entry| {
        const theirs = (b.block_info.get(entry.key_ptr.*) orelse return false).abbrevs.abbrevs.items;
        const ours = entry.value_ptr.abbrevs.abbrevs.items;
        if (ours.len != theirs.len) return false;
        for (ours, theirs) |x, y| {
            if (x.operands.len != y.operands.len) return false;
            for (x.operands, y.operands) |p, q| if (!std.meta.eql(p, q)) return false;
        }
    }
    return true;
}

/// What a record says of a function, a variable or an alias.
const Named = struct {
    kind: enum { function, variable },
    is_alias: bool,
    defined: bool,
    name: Defined.Place,
    type: u64,
    linkage: Linkage,
    visibility: u64,
    preemption: u64,
    /// All the fields but the name, which no part may change, or those that an alias's
    /// declaration must have from it.
    rest: []const u64,
    /// The initial value of a variable, one more than its number.
    value: u64 = 0,
    calling_convention: u64 = 0,

    const Linkage = enum(u64) { external = 0, weak = 1, internal = 3, linkonce = 4, extern_weak = 7, private = 9, weak_odr = 10, linkonce_odr = 11, _ };

    fn of(code: Code, v: []const u64) ?Named {
        return switch (code) {
            .function => if (v.len < 19) null else .{
                .kind = .function,
                .is_alias = false,
                .name = .{ .offset = v[0], .length = v[1] },
                .type = v[2],
                .calling_convention = v[3],
                .defined = v[4] == 0,
                .linkage = @fromBackingInt(v[5]),
                .rest = v[2..],
                .visibility = v[9],
                .preemption = v[17],
            },
            .variable => if (v.len < 16) null else .{
                .kind = .variable,
                .is_alias = false,
                .name = .{ .offset = v[0], .length = v[1] },
                .type = v[2],
                .defined = v[4] != 0,
                .value = v[4],
                .linkage = @fromBackingInt(v[5]),
                .rest = v[2..],
                .visibility = v[8],
                .preemption = v[15],
            },
            .alias => if (v.len < 11) null else .{
                .kind = .variable,
                .is_alias = true,
                .name = .{ .offset = v[0], .length = v[1] },
                .type = v[2],
                .defined = true,
                .linkage = @fromBackingInt(v[5]),
                .rest = v[2..],
                .visibility = v[6],
                .preemption = v[10],
            },
            else => null,
        };
    }
};

/// Why the part's record `is` cannot stand for the file's `was`; null when it can.
fn sameName(was: Named, is: Named) !?[]const u8 {
    if (was.type != is.type) return "another type";
    if (!was.defined) return if (std.mem.eql(u64, was.rest, is.rest)) null else "a declaration is another";
    if (was.is_alias) {
        if (is.is_alias) return if (std.mem.eql(u64, was.rest, is.rest)) null else "an alias is another";
        return if (is.defined) "a definition in an alias's place" else if (is.linkage != .external) "a declaration that is not external" else null;
    }
    if (is.is_alias or was.kind != is.kind) return "something of another kind";
    // The fields that a part may change, each on its own; the others not at all.
    const free: []const usize = switch (was.kind) {
        .function => &.{ 2, 3, 7, 15 },
        .variable => &.{ 2, 3, 6, 13 },
    };
    if (was.rest.len != is.rest.len) return "a record of another length";
    for (was.rest, is.rest, 0..) |x, y, i| {
        if (x != y and std.mem.indexOfScalar(usize, free, i) == null) return "a field that no part may change";
    }
    if (is.defined and was.value != is.value) return "another initial value";
    const private = was.linkage == .internal or was.linkage == .private;
    if (was.name.length == 0) {
        const constant = was.kind == .variable and was.rest[1] & 1 == 1 and was.rest[8] != 0;
        return if (constant and is.defined and is.linkage == was.linkage) null else "a private thing without a name";
    }
    // Where others use it, it is hidden from other programs, and it stays where nobody
    // in its own part uses it.
    if (private and (is.visibility != 1 or is.preemption != 1)) return "a private name that other programs can see";
    if (!private and (is.visibility != was.visibility or is.preemption != was.preemption)) return "another visibility";
    const link: Named.Linkage = if (!is.defined) .external else switch (was.linkage) {
        .internal, .private, .external => .external,
        .weak, .linkonce => .weak,
        .weak_odr, .linkonce_odr => .weak_odr,
        else => return "a linkage that is not known",
    };
    return if (is.linkage == link) null else "another linkage";
}
