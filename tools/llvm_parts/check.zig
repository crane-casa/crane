//! Whether the parts of a file of LLVM's bitcode are that file (GitHub #1818, #1453).
//!
//! It shares no code with split.zig, which made them, but for the reader of single records
//! (bitstream.zig), whose tests compare it with the one of Zig's own library. A part has
//! tables of its own, so a number in it means another thing than in the file. With a part comes a list for each of its
//! tables that says which of the file's entries each of its own is. Nobody has to believe
//! the lists: every record of the part, with the file's numbers in the place of its own,
//! must be the record of the file that the list names, number for number. If that holds
//! for all of them, a body in the part calls what it calls in the file, and so on down.
//!
//! - Every body is in exactly one part, and is there the body of the function that it
//!   was the body of. One that LLVM copies into its callers is besides in each part that
//!   names its function, for that alone: the link has it from its own part.
//! - Every variable that the file defines is defined in one part, with the same value,
//!   or it is a constant without a name, which every part may have for itself.
//! - One that the parts have not is like another one that they have, and that one is named
//!   in its place: a constant with the same value, or a function with the same body, where
//!   the file says of both that their addresses mean nothing.
//! - Every name is the file's, but that one which was private has a `#` for each `@`
//!   and may have others of the compiler's own numbers, the same in every part, and no
//!   two are the same: a linker of ELF files ends a name at `@@`. That of a function that
//!   LLVM copies has a `;` for each comma, which ends a name in LLVM's list. A text of the program
//!   may have another number only where the file has a name with it. The types have no
//!   names.
//!
//! LLVM checks each part again when it reads it, and the link that every name is
//! there once. What neither of them can see is a call that goes to another function of
//! the same type, or a body under another function's name: that is what this is for.

const std = @import("std");
const bitstream = @import("bitstream.zig");
const split = @import("split.zig");
const Allocator = std.mem.Allocator;

/// A part, and which of the file's entries those of its tables are.
pub const Part = struct {
    text: []const u8,
    types: []const u32,
    groups: []const u32,
    lists: []const u32,
    /// The variables, functions and aliases.
    globals: []const u32,
    /// Its functions that have an entrance (split.zig, `Splitter.entered`): the records of those are after
    /// the others', and their bodies after the others'.
    entrances: []const u32 = &.{},
    constants: []const u32,
    /// The metadata: the texts among them, which have the first numbers, and the others.
    texts: []const u32,
    metadata: []const u32,
};

/// Which of the entries of the file's tables is in the parts for each: the first that says the
/// same. The values are the variables, functions and aliases, and after them the constants.
pub const Alike = struct {
    types: []const u32 = &.{},
    groups: []const u32 = &.{},
    lists: []const u32 = &.{},
    values: []const u32 = &.{},
    /// Which of the variables, functions and aliases the program uses, and the parts have; empty
    /// when it uses all of them. A compiler that stays between two changes of the source keeps
    /// what it made before.
    living: []const bool = &.{},

    pub fn lives(self: Alike, value: usize) bool {
        return self.living.len == 0 or self.living[value];
    }
};

pub const Fault = struct {
    part: usize,
    what: []const u8,
    /// Which entry of the part's tables it is about, or which of the file's functions.
    at: usize = 0,
};
/// The same without the part's number.
const Wrong = struct { []const u8, usize };

/// The first fault of `parts` as the parts of `file`; null when they are that. `names`: the
/// names in them of the file's variables, functions and aliases.
pub fn check(gpa: Allocator, file: []const u8, names: []const []const u8, alike: Alike, parts: []const Part) !?Fault {
    const padded = try bitstream.padded(gpa, file);
    defer gpa.free(padded);
    var checker: Checker = .init(gpa, padded, names, alike);
    defer checker.deinit();
    for (parts) |part| if (try checker.next(part)) |fault| return fault;
    return checker.end();
}

/// LLVM's numbers (llvm/Bitcode/LLVMBitCodes.h).
const block = struct {
    /// The abbreviations for other blocks.
    const abbreviations = 0;
    const module = 8;
    const lists = 9;
    const groups = 10;
    const constants = 11;
    const function = 12;
    const names_in_body = 14;
    const metadata = 15;
    const metadata_of_instructions = 16;
    const types = 17;
    const names = 23;
};
const code = struct {
    const assembly = 4;
    const variable = 7;
    const function = 8;
    const alias = 14;
    const source = 16;
};

/// What the operands of a record are: `t` the number of a type, `c` of a value, `v` of a value
/// by the distance back to it, `s` the same with a sign, `a` of a list of attributes or 0, `g`
/// of a set of them, `m` of one of the metadata, `n` the same or 0, `.` a number that means the
/// same in every text. What is in brackets comes again and again. After a `=` the record is an
/// instruction that makes a value.
const Form = struct {
    makes_value: bool,
    first: []const u8,
    again: []const u8,

    fn of(comptime text: []const u8) Form {
        const makes_value = std.mem.startsWith(u8, text, "=");
        const rest = text[@intFromBool(makes_value)..];
        const bracket = std.mem.indexOfScalar(u8, rest, '[') orelse rest.len;
        return .{ .makes_value = makes_value, .first = rest[0..bracket], .again = if (bracket < rest.len) rest[bracket + 1 .. rest.len - 1] else "" };
    }
};

/// The forms of a block's records, by their codes. `list` has each code with its form after it.
const Forms = [64]?Form;
fn forms(comptime list: []const u8) Forms {
    @setEvalBranchQuota(20_000);
    var out: Forms = @splat(null);
    var it = std.mem.tokenizeScalar(u8, list, ' ');
    while (it.next()) |entry| {
        const digits = for (entry, 0..) |c, i| {
            if (!std.ascii.isDigit(c)) break i;
        } else entry.len;
        out[std.fmt.parseInt(u8, entry[0..digits], 10) catch unreachable] = .of(entry[digits..]);
    }
    return out;
}

const code_of_type = struct {
    const count = 1;
    const nothing = 2;
    const array = 11;
    const metadata = 16;
    const structure_name = 19;
    const function = 21;
};
const types: Forms = forms("" ++
    // Nothing, numbers, a label, one that nothing is known of, metadata, a pointer.
    "2 3 4 5 6. 7. 10 13 14 15 16 17 22 23 24 25. " ++
    // Arrays and vectors; structures and their names; functions.
    "11.t 12.t 18.[t] 19[.] 20.[t] 21.[t]");

const lists: Forms = forms("2[g]");

const code_of_set_type = 1;
const code_of_text = 8;
const code_of_text_with_end = 9;
const constants: Forms = forms("" ++
    // The type of those that follow; no value, numbers, texts.
    "1t 2 3 4. 5[.] 6[.] 8[.] 9[.] 26 " ++
    // Several in one, an operation of two, a conversion, an address in something, one of a
    // block, a function in another way, assembly.
    "7[c] 10.cc 11.tc 12t[tc] 20t[tc] 21tc. 27tc 29tc 30t[.]");

const code_of_phi = 16;
const code_of_call = 34;
const instructions: Forms = forms("" ++
    // How many blocks there are; the place in the source, again and anew; what a call is told.
    "1. 33 35..nn. 55. " ++
    // Operations of two and of one, a conversion, a comparison, a choice.
    "2=vv.[.] 56=v.[.] 3=vt.[.] 28=vv.[.] 29=vvv[.] " ++
    // What is in a vector and in a structure.
    "6=vv 7=vvv 8=vvv 26=v[.] 27=vv[.] " ++
    // The end of a block, and the value that one brings with it.
    "10[v] 11.[.v] 12tv.[c.] 15 31tv[.] 16=t[s.] " ++
    // Memory: a place, an address, reading and writing, also at once with others.
    "19=ttc. 43=.t[v] 20=vt.. 44vv.. 41=vt.... 45vv.... 46=vvv[.] 59=vv[.] 36.. 23=tvt " ++
    // A call. One whose second word has bit 17 has a word more.
    "34a.tv[v]");
const call_with_word_more: Form = .of("a..tv[v]");

const code_of_metadata = struct {
    const tuple = 3;
    const name = 4;
    const named = 10;
    const unit = 20;
    const texts = 35;
    const of_global = 36;
};
/// Where a unit's record has the lists of its enumerations and of its variables.
const enumerations_of_unit = 9;
const variables_of_unit = 12;
const metadata: Forms = forms("" ++
    // A constant, several in one, a place in the source, a range, an enumerator.
    "2tc 3[n] 7...mn[.] 13.nnnn 14..n[.] " ++
    // Types: basic, made of another, made of several, a function's.
    "15..n[.] 17..nn.nn....n 18..nn.nn....n.nnnnnnnnn 19..n. " ++
    // A file, a unit, a function, a block in one; a variable of the program and of a function,
    // and one with what is done to it.
    "16.nn.n 20..nn.n.n.nnnnn.n....nn 21.nnnn.n.n...nnnn.nnn 22.nn.. 27.nnnn.n..nn.n 28.nnn.n...n 29[.] 37.nn " ++
    // A name and the list that has it, and what a variable has.
    "4[.] 10[m] 36c.m");

/// The blocks in a body: the names of its blocks, what its metadata are about, and which
/// metadata it has itself. Those of an instruction have its number before them.
const names_in_body: Forms = forms("2.[.]");
const metadata_in_body: Forms = forms("2tc");
const metadata_of_instructions: Forms = forms("11[.m]");
const of_one_instruction: Form = .of(".[.m]");

/// What the numbers of a text are: the file's, and for one that is like another that one's.
const Numbers = struct {
    /// Whose text it is; null for the file's own.
    part: ?*const Part,
    alike: *const Alike,
    /// How many variables, functions and aliases the file has, how many texts in the metadata,
    /// and others there.
    named: u32 = 0,
    texts: u32 = 0,
    metadata: u32 = 0,
    /// In a body, how many values it has before this record.
    made: ?u32 = null,
    /// Where it is noted which of the variables and functions a record names, and where in a call's record what
    /// it calls stands, which is not noted.
    seen: ?[]bool = null,
    called: ?usize = null,

    /// Puts these numbers into a record. Null when one of them is of nothing that the text has,
    /// or the record has another form. `told`: which of the arguments of a call are metadata.
    fn translate(self: Numbers, form: Form, values: []u64, told: []const bool) ?void {
        if (values.len < form.first.len) return null;
        for (values, 0..) |*value, i| {
            const kind = if (i < form.first.len) form.first[i] else kind: {
                if (form.again.len == 0) return null;
                const after = i - form.first.len;
                break :kind if (after < told.len and told[after]) 'b' else form.again[after % form.again.len];
            };
            var numbers = self;
            if (i == self.called) numbers.seen = null;
            value.* = numbers.inFile(kind, value.*) orelse return null;
        }
    }

    fn inFile(self: Numbers, kind: u8, number: u64) ?u64 {
        const made = self.made orelse 0;
        // The number of the value that is made next, in the text and in the file.
        const there: i64 = @as(i64, @intCast(self.alike.values.len)) + made;
        const here: i64 = if (self.part) |part| @intCast(part.globals.len + part.entrances.len + part.constants.len + made) else there;
        switch (kind) {
            '.' => return number,
            't' => return entry(if (self.part) |part| part.types else null, self.alike.types, number),
            'g' => return entry(if (self.part) |part| part.groups else null, self.alike.groups, number),
            'a' => return if (number == 0) 0 else 1 + (entry(if (self.part) |part| part.lists else null, self.alike.lists, number - 1) orelse return null),
            'c' => return @intCast(self.ofValue(std.math.cast(i64, number) orelse return null) orelse return null),
            'm' => return @intCast(self.ofMetadata(std.math.cast(i64, number) orelse return null) orelse return null),
            'n' => return if (number == 0) 0 else 1 + (self.inFile('m', number - 1) orelse return null),
            // In 32 bits: the distance to one that follows is below zero. `b`: one of the metadata
            // as the argument of a call.
            'v', 'b' => {
                const of = here - @as(i32, @bitCast(std.math.cast(u32, number) orelse return null));
                const back = there - ((if (kind == 'v') self.ofValue(of) else self.ofMetadata(of)) orelse return null);
                return @as(u32, @bitCast(std.math.cast(i32, back) orelse return null));
            },
            's' => {
                const distance: i64 = std.math.cast(u32, number >> 1) orelse return null;
                const back = there - (self.ofValue(if (number & 1 == 0) here - distance else here + distance) orelse return null);
                return (@abs(back) << 1) | @intFromBool(back <= 0);
            },
            else => unreachable,
        }
    }

    fn ofValue(self: Numbers, number: i64) ?i64 {
        const of = self.valueOf(number);
        if (self.seen) |seen| if (of) |id| if (id >= 0 and id < seen.len) {
            seen[@intCast(id)] = true;
        };
        return of;
    }

    fn valueOf(self: Numbers, number: i64) ?i64 {
        const values = self.alike.values;
        const id = std.math.cast(usize, number) orelse return null;
        // Those that a body made are after all of the module's.
        const first, const of: usize = if (self.part) |part| of: {
            const named = part.globals.len + part.entrances.len;
            const all = named + part.constants.len;
            if (id >= all) break :of .{ all, values.len };
            // Its entrances are for other parts, and nothing in it names one.
            if (id >= part.globals.len and id < named) return null;
            break :of .{ all, if (id < named) part.globals[id] else @as(usize, self.named) + part.constants[id - named] };
        } else .{ values.len, @min(id, values.len) };
        if (id < first) return if (of < values.len) values[of] else null;
        return if (self.made != null) @intCast(id - first + values.len) else null;
    }

    fn ofMetadata(self: Numbers, number: i64) ?i64 {
        const id = std.math.cast(usize, number) orelse return null;
        const part = self.part orelse return number;
        if (id < part.texts.len) return part.texts[id];
        const after = id - part.texts.len;
        if (after < part.metadata.len) return @as(i64, self.texts) + part.metadata[after];
        // One of the body's own.
        return if (self.made != null) @as(i64, @intCast(after - part.metadata.len)) + self.texts + self.metadata else null;
    }

    fn entry(taken: ?[]const u32, alike: []const u32, number: u64) ?u64 {
        const id = if (taken) |of_part| (if (number < of_part.len) of_part[@intCast(number)] else return null) else number;
        return if (id < alike.len) alike[@intCast(id)] else null;
    }
};

/// A text of bitcode, one item after the other.
pub const Items = struct {
    arena: Allocator,
    reader: bitstream.Reader,
    /// The blocks that it is in, the file's own level first.
    levels: [4]Level,
    depth: usize = 0,
    /// The abbreviations that the module has for the blocks in it.
    given: [32]bitstream.Abbreviations,
    fields: std.ArrayList(u64) = .empty,

    const Level = struct { width: u7, end: usize, abbreviations: bitstream.Abbreviations, given: bool };
    const Block = struct { id: u64, width: u7, at: usize, end: usize };
    const Record = struct { code: u64, values: []u64, blob: []const u8 };
    /// The end of the block that it is in, a block that begins, or a record, whose values can
    /// change until the next one.
    const Item = union(enum) { end, block: Block, record: Record };

    const magic = "BC\xC0\xDE";

    /// `text`: with `bitstream.padding` zeros after it.
    pub fn init(arena: Allocator, text: []const u8) Items {
        const none: bitstream.Abbreviations = .{ .arena = arena };
        const reader: bitstream.Reader = .{ .bytes = text, .at = 8 * magic.len };
        const own: Level = .{ .width = 2, .end = reader.end(), .abbreviations = none, .given = true };
        return .{ .arena = arena, .reader = reader, .levels = @splat(own), .given = @splat(none) };
    }

    /// Whatever comes next. A block is to be entered or passed. Null at the end of the text.
    pub fn next(self: *Items) !?Item {
        const level = &self.levels[self.depth];
        if (self.depth == 0 and self.reader.at == level.end) return null;
        while (self.reader.at < level.end) {
            const number = self.reader.bits(level.width);
            if (number == 0 and self.depth > 0) {
                self.reader.at = level.end;
                self.depth -= 1;
                return .end;
            } else if (number == 1) {
                const id = try self.reader.vbr(8);
                const width = try self.reader.vbr(4);
                self.reader.alignWord();
                const words = self.reader.bits(32);
                const end = self.reader.at + 32 * @as(usize, @intCast(words));
                if (id >= self.given.len or width < 2 or width > 32 or end > level.end) return error.Malformed;
                return .{ .block = .{ .id = id, .width = @intCast(width), .at = self.reader.at, .end = end } };
            } else if (number == 2) {
                // Those that a block is given are no other block's to change.
                if (level.given) return error.Malformed;
                try level.abbreviations.define(&self.reader);
            } else if (self.depth > 0) {
                level.abbreviations.blob = .{};
                try level.abbreviations.read(&self.reader, number, self.arena, &self.fields);
                const blob = level.abbreviations.blob;
                return .{ .record = .{ .code = self.fields.items[0], .values = self.fields.items[1..], .blob = self.reader.bytes[blob.from..blob.to] } };
            } else return error.Malformed;
        }
        return error.Malformed;
    }

    pub fn enter(self: *Items, b: Block) !void {
        if (self.depth + 1 == self.levels.len) return error.Malformed;
        self.depth += 1;
        const abbreviations = self.given[@intCast(b.id)];
        self.levels[self.depth] = .{ .width = b.width, .end = b.end, .abbreviations = abbreviations, .given = abbreviations.list.items.len > 0 };
    }

    pub fn pass(self: *Items, b: Block) void {
        self.reader.at = b.end;
    }

    /// The bytes of a block, which is passed.
    fn bytesOf(self: *Items, b: Block) []const u8 {
        self.pass(b);
        return self.reader.slice(b.at, b.end);
    }

    /// Passes all that is left of the block that it is in.
    fn leave(self: *Items) void {
        self.reader.at = self.levels[self.depth].end;
        self.depth -= 1;
    }

    /// The next record of a table; null at the table's end.
    fn record(self: *Items) !?Record {
        return switch (try self.next() orelse return error.Malformed) {
            .record => |r| r,
            .end => null,
            .block => error.Malformed,
        };
    }

    /// Enters a block that it passed before, of the one that it is in.
    fn goBackTo(self: *Items, b: Block) !void {
        self.reader.at = b.at;
        try self.enter(b);
    }

    /// Learns the abbreviations for other blocks from the block that has them.
    pub fn learnGiven(self: *Items, b: Block) !void {
        var of: ?*bitstream.Abbreviations = null;
        while (self.reader.at < b.end) switch (self.reader.bits(b.width)) {
            0 => return self.pass(b),
            2 => try (of orelse return error.Malformed).define(&self.reader),
            // Which block those after it are for.
            3 => {
                if (try self.reader.vbr(6) != 1 or try self.reader.vbr(6) != 1) return error.Malformed;
                const id = try self.reader.vbr(6);
                of = if (id < self.given.len) &self.given[@intCast(id)] else return error.Malformed;
            },
            else => return error.Malformed,
        };
        return error.Malformed;
    }
};

/// The parts of `file` one after the other, each compared before the next one is there.
pub const Checker = struct {
    gpa: Allocator,
    file: []const u8,
    names: []const []const u8,
    alike: Alike,
    /// Which of the variables, functions and aliases each part that names one has the body or the
    /// value of, beside the part that defines it; empty: none.
    to_copy: []const bool = &.{},
    /// Which variables and functions another part uses than the one that defines them; empty: any may be.
    visible: []const bool = &.{},
    /// Which functions other parts call by an entrance in the first one. One that the file defines is
    /// private there, and one that it declares is there as it was. Empty: none.
    entered: []const bool = &.{},
    /// Which functions of the first part other parts have for themselves. Empty: none.
    copies: []const bool = &.{},
    /// Which functions are one with others in the parts, those that are there and those that are
    /// not, and what their bodies say.
    several: []bool = &.{},
    said: std.AutoHashMapUnmanaged(u32, u64) = .empty,
    /// How many parts were compared, with the one that is.
    parts: usize = 0,
    memory: std.heap.ArenaAllocator,

    /// The file's tables, a hash of each record.
    types: std.ArrayList(u64) = .empty,
    groups: std.ArrayList(u64) = .empty,
    lists: std.ArrayList(u64) = .empty,
    constants: std.ArrayList(u64) = .empty,
    /// The texts of the metadata as they are, in the file's memory.
    texts: std.ArrayList([]const u8) = .empty,
    metadata: std.ArrayList(u64) = .empty,
    /// The lists of metadata that have a name, and their names, in their order.
    named_metadata: std.ArrayList(u64) = .empty,
    named: std.ArrayList(Named) = .empty,
    /// The same for all of the module that names nothing in a table, and for its assembly.
    others: std.ArrayList(u64) = .empty,
    assembly: ?u64 = null,
    /// The letters and digits that end with one of the compiler's numbers in a name of the file's,
    /// with the function whose number it is, and the texts of the program that have such a run in
    /// them, with the places of its digits.
    runs: std.StringHashMapUnmanaged(?u32) = .empty,
    texts_with_numbers: std.AutoHashMapUnmanaged(usize, TextWithNumbers) = .empty,
    /// The code of each type, and what the functions' are made of: the result and the parameters.
    codes: std.ArrayList(u8) = .empty,
    signatures: std.AutoHashMapUnmanaged(u64, []const u64) = .empty,
    /// What each array is of.
    elements: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    /// The functions with a body, in the order of the bodies, and the bodies.
    bodies: std.ArrayList(u32) = .empty,
    places_of_bodies: std.ArrayList(Items.Block) = .empty,
    /// The file, with what its module says of the blocks in it: a body is read again from here.
    whole: Items = undefined,
    /// The enumerations of the unit, the metadata that is the list of its variables, what is in
    /// it, and which variable each of these is of.
    enumerations: u64 = 0,
    variables: ?usize = null,
    all_variables: []const u64 = &.{},
    variable_of: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    /// How often each of `named` is defined in the parts, and the last part, counted from 1,
    /// that had it and that defined it.
    defined: []u32 = &.{},
    had: []usize = &.{},
    defined_by: []usize = &.{},
    /// And the last that had it to copy it, and that had an entrance of it.
    copied_by: []usize = &.{},
    entrance_by: []usize = &.{},
    /// Which of the module's values something names that does not load it, a body or what something is
    /// at first; in what each constant is a place (one more than its number, 0 for none). And which
    /// variables a part has as constants that are none in the file: nothing may write them, so nothing
    /// may name them, or a place in them, for anything but to load it.
    seen: []bool = &.{},
    places_in: []u64 = &.{},
    said_constant: []bool = &.{},

    /// Of the part: where its names are, and the functions that it has a body of.
    places: std.ArrayList(Place) = .empty,
    own_bodies: std.ArrayList(u32) = .empty,
    /// Which arguments of a call are metadata.
    told: std.ArrayList(bool) = .empty,

    /// Where the digits are, and a sum of what the numbers are of.
    const TextWithNumbers = struct { places: []const [2]usize, of: u64 };

    /// `file`: with `bitstream.padding` zeros after it.
    pub fn init(gpa: Allocator, file: []const u8, names: []const []const u8, alike: Alike) Checker {
        return .{ .gpa = gpa, .file = file, .names = names, .alike = alike, .memory = .init(gpa) };
    }

    pub fn deinit(self: *Checker) void {
        self.memory.deinit();
    }

    /// The first fault of `part` as the next of the file's parts.
    pub fn next(self: *Checker, part: Part) !?Fault {
        const number = self.parts;
        if (number == 0) if (try self.read()) |fault| return fault;
        return self.compare(number, part);
    }

    /// Learns the file. What is wrong with it, or with the names that the parts are to have.
    pub fn read(self: *Checker) !?Fault {
        const wrong = try self.readFile() orelse return null;
        return .{ .part = 0, .what = wrong[0], .at = wrong[1] };
    }

    /// The first fault of `part` as that of this number. The file was read.
    pub fn compare(self: *Checker, number: usize, part: Part) !?Fault {
        self.parts = number + 1;
        const wrong = try self.checkPart(&part) orelse return null;
        return .{ .part = number, .what = wrong[0], .at = wrong[1] };
    }

    /// Makes this one another that compares parts with the file that `first` has read, beside it in
    /// another thread. It has what it notes of a part for itself, and stays where it is.
    pub fn beside(self: *Checker, first: *const Checker, gpa: Allocator) !void {
        self.* = first.*;
        self.gpa = gpa;
        self.memory = .init(gpa);
        const arena = self.memory.allocator();
        self.places = .empty;
        self.own_bodies = .empty;
        self.told = .empty;
        self.whole.arena = arena;
        self.whole.fields = .empty;
        self.seen = try arena.dupe(bool, first.seen);
        try self.noteNothing(arena);
    }

    fn noteNothing(self: *Checker, arena: Allocator) !void {
        self.defined = try arena.alloc(u32, self.named.items.len);
        @memset(self.defined, 0);
        self.had = try arena.alloc(usize, self.named.items.len);
        @memset(self.had, 0);
        self.defined_by = try arena.alloc(usize, self.named.items.len);
        @memset(self.defined_by, 0);
        self.copied_by = try arena.alloc(usize, self.named.items.len);
        @memset(self.copied_by, 0);
        self.entrance_by = try arena.alloc(usize, self.named.items.len);
        @memset(self.entrance_by, 0);
        self.said_constant = try arena.alloc(bool, self.named.items.len);
        @memset(self.said_constant, false);
    }

    fn isToCopy(self: *const Checker, of: usize) bool {
        return self.to_copy.len > 0 and self.to_copy[of];
    }

    fn isCopied(self: *const Checker, of: usize) bool {
        return self.copies.len > 0 and self.copies[of];
    }

    fn isEntered(self: *const Checker, of: usize) bool {
        return self.entered.len > 0 and self.entered[of];
    }

    /// The body of the entrance of function `of`, which was entered: it calls that one with all that it
    /// was called with, in that order, and returns what comes back. That is every record of it.
    fn checkEntrance(self: *Checker, items: *Items, numbers: Numbers, of: u32) !?Wrong {
        const another: Wrong = .{ "an entrance does something else", of };
        const n = self.named.items[of];
        var is = try Body.init(self, items, numbers, of) orelse return another;
        const signature = self.signatures.get(n.type).?;
        const arguments = signature.len - 1;
        const wanted = try self.memory.allocator().alloc(u64, 4 + arguments);
        // The numbers of its arguments, and of what it calls, are how far back they are.
        wanted[0..4].* = .{ n.attributes, 1 << 15 | n.calling_convention << 1, n.type, self.alike.values.len + arguments - of };
        for (wanted[4..], 0..) |*back, i| back.* = arguments - i;
        const returned: []const u64 = if (self.codes.items[@intCast(signature[0])] == code_of_type.nothing) &.{} else &.{1};
        for ([_]u64{ 1, code_of_call, 10 }, [_][]const u64{ &.{1}, wanted, returned }) |record_code, values| switch (try is.next() orelse return another) {
            .record => |record| if (record.code != record_code or !std.mem.eql(u64, record.values, values)) return another,
            else => return another,
        };
        const last = try is.next() orelse return another;
        return if (last == .end) null else another;
    }

    /// Takes `number` as a part that was compared before and is the same: what it defines is said by
    /// whoever knows the part of each value. A constant without a name is in each part that names
    /// it, and may be in this one.
    pub fn takeKnown(self: *Checker, number: u32, splitter: *const split.Splitter) void {
        for (splitter.named.items, self.defined) |n, *times| times.* += @intFromBool(n.part == number or n.part == split.everywhere);
    }

    /// Takes what the parts that `other` compared define.
    pub fn join(self: *Checker, other: *const Checker) void {
        for (self.defined, other.defined) |*times, more| times.* += more;
        for ([_][]bool{ self.seen, self.said_constant }, [_][]const bool{ other.seen, other.said_constant }) |list, more| for (list, more) |*is, too| {
            is.* = is.* or too;
        };
    }

    /// What no part has, or two have, once every part was compared.
    pub fn end(self: *const Checker) ?Fault {
        // The bodies first.
        for ([_]bool{ true, false }) |body| for (self.named.items, self.defined, 0..) |n, times, i| {
            if (!self.alike.lives(i)) continue;
            if (!n.defined or (n.kind == .function) != body or times == 1 or (times > 1 and n.name.length == 0) or self.alike.values[i] != i) continue;
            const what = if (body)
                (if (times == 0) "a body is in no part" else "a body is in two parts")
            else
                (if (times == 0) "nothing defines what the file defines" else "two parts define one thing");
            return .{ .part = self.parts, .what = what, .at = i };
        };
        // What another thing is at first may be the address of a variable.
        for (self.named.items) |n| if (n.kind != .function and n.value > 0 and n.value - 1 < self.seen.len) {
            self.seen[@intCast(self.alike.values[@intCast(n.value - 1)])] = true;
        };
        // One place may be in another one.
        var more = true;
        while (more) {
            more = false;
            for (self.places_in, self.named.items.len..) |in, id| if (in != 0 and self.seen[id] and !self.seen[@intCast(in - 1)]) {
                self.seen[@intCast(in - 1)] = true;
                more = true;
            };
        }
        // Of what is in two places, or is reached by another, nothing may ask whether it is the same one.
        for (self.seen[0..self.said_constant.len], 0..) |named, i| if (named and (self.isEntered(i) or self.isCopied(i))) return .{ .part = self.parts, .what = "the address of a function that is there twice", .at = i };
        for (self.said_constant, self.seen[0..self.said_constant.len], 0..) |said, named, i| if (said and named) return .{ .part = self.parts, .what = "a variable that something may write is a constant", .at = i };
        return null;
    }

    /// Learns the file's tables, and compares the names that the parts are to have with its own.
    fn readFile(self: *Checker) !?Wrong {
        const arena = self.memory.allocator();
        // The names stand behind the module, whose texts say some of them.
        const names = try self.namesOfFile() orelse return .{ "the file has no table of its names", 0 };
        self.several = try arena.alloc(bool, self.alike.values.len);
        @memset(self.several, false);
        for (self.alike.values, 0..) |first, i| if (first != i) {
            if (first > i) return .{ "one that is like another is before it", i };
            self.several[i] = true;
            self.several[first] = true;
        };
        // (Here, for a file may have no constant.)
        self.seen = try arena.alloc(bool, self.alike.values.len);
        @memset(self.seen, false);
        var items: Items = .init(arena, self.file);
        while (try items.next()) |item| if (item.block.id == block.module) {
            try items.enter(item.block);
            if (try self.checkModule(&items, null, names)) |wrong| return wrong;
            if (self.places_of_bodies.items.len != self.bodies.items.len) return .{ "a function without a body", self.places_of_bodies.items.len };
            self.whole = items;
            try self.whole.enter(item.block);
        } else items.pass(item.block);
        if (self.names.len != self.named.items.len) return .{ "the parts have other names than the file", 0 };
        const were = [_]usize{ self.types.items.len, self.groups.items.len, self.lists.items.len, self.named.items.len + self.constants.items.len };
        for (were, [_][]const u32{ self.alike.types, self.alike.groups, self.alike.lists, self.alike.values }) |is, said| if (is != said.len) return .{ "the file has other tables than was said", said.len };
        for ([_]usize{ self.alike.living.len, self.to_copy.len }) |said| if (said != 0 and said != self.named.items.len) return .{ "the file has other tables than was said", said };
        for (self.named.items, 0..) |n, i| if (self.isToCopy(i) and !(n.private and n.kind != .alias)) return .{ "one is said to be copied that is no function or variable of the file's own", i };
        var each: std.StringHashMapUnmanaged(void) = .empty;
        try each.ensureTotalCapacity(arena, @intCast(self.names.len));
        for (self.named.items, self.names, 0..) |n, name, i| {
            if (!self.alike.lives(i)) {
                // No part names it: `checkPart` looks at each that a part has.
                if (!n.private) return .{ "what others know is said to be used by nothing", i };
                continue;
            }
            if (!mayBe(try n.name.in(names), name, n.private, self.isToCopy(i))) return .{ if (n.private) "a name is another" else "a name that others know is another", i };
            const first = self.alike.values[i];
            if (first != i) {
                if (!std.mem.eql(u8, name, self.names[first])) return .{ "one that is like another has another name", i };
                if (n.metadata != 0 or self.named.items[first].metadata != 0) return .{ "one with metadata of its own is said to be another", i };
                continue;
            }
            if (name.len > 0 and each.getOrPutAssumeCapacity(name).found_existing) return .{ "two things have one name", i };
        }
        try self.noteNothing(arena);
        return null;
    }

    fn namesOfFile(self: *Checker) !?[]const u8 {
        var items: Items = .init(self.memory.allocator(), self.file);
        while (try items.next()) |item| if (item.block.id == block.names) {
            try items.enter(item.block);
            return (try items.record() orelse return null).blob;
        } else items.pass(item.block);
        return null;
    }

    /// Notes the runs of a name of the file's. `of`: which function has it.
    fn learnRuns(self: *Checker, name: []const u8, of: ?u32) !void {
        var from: usize = 0;
        while (numberAt(name, from)) |place| : (from = place[1]) {
            const run = try self.runs.getOrPut(self.memory.allocator(), runOf(name, place));
            if (!run.found_existing) run.value_ptr.* = null;
            if (of != null and place[1] == name.len and std.mem.endsWith(u8, name[0..place[0]], "__func_")) run.value_ptr.* = of;
        }
    }

    /// Zeros for the digits of `values`, a text of the file's, that a part may have others for; or
    /// for those of a part's text in the place of it.
    fn leaveNumbersOut(self: *Checker, values: []u64, constant: usize, of_file: bool) !void {
        if (of_file) {
            const arena = self.memory.allocator();
            for (values[0..values.len -| 1], 1..) |letter, i| {
                if (letter == '_' and values[i] == '_') break;
            } else return;
            const text = try arena.alloc(u8, values.len);
            for (text, values) |*c, letter| c.* = std.math.cast(u8, letter) orelse return;
            var places: std.ArrayList([2]usize) = .empty;
            var of: u64 = 0;
            var from: usize = 0;
            while (numberAt(text, from)) |place| : (from = place[1]) {
                const run = runOf(text, place);
                const function = self.runs.get(run) orelse continue;
                try places.append(arena, place);
                of = if (function) |f| hashOf(of, std.mem.asBytes(&self.alike.values[f])) else hashOf(of +% 1, run);
            }
            if (places.items.len > 0) try self.texts_with_numbers.put(arena, constant, .{ .places = places.items, .of = of });
        }
        for ((self.texts_with_numbers.get(constant) orelse return).places) |place| {
            if (place[1] > values.len) return;
            for (values[place[0]..place[1]]) |*letter| if (letter.* >= '0' and letter.* <= '9') {
                letter.* = '0';
            };
        }
    }

    /// Whether a part may have `is` for the text `was` of the metadata: with another number where
    /// the file has a name with that one.
    fn mayBeText(self: *const Checker, was: []const u8, is: []const u8) bool {
        var i: usize = 0;
        var j: usize = 0;
        while (numberAt(was, i)) |place| {
            if (!std.mem.startsWith(u8, is[j..], was[i..place[0]])) return false;
            j += place[0] - i;
            const first = j;
            while (j < is.len and std.ascii.isDigit(is[j])) j += 1;
            if (j == first or (!self.runs.contains(runOf(was, place)) and !std.mem.eql(u8, was[place[0]..place[1]], is[first..j]))) return false;
            i = place[1];
        }
        return std.mem.eql(u8, was[i..], is[j..]);
    }

    fn checkPart(self: *Checker, part: *const Part) !?Wrong {
        if (!std.mem.startsWith(u8, part.text, Items.magic) or part.text.len % 4 != 0) return .{ "it is no bitcode", 0 };
        var memory: std.heap.ArenaAllocator = .init(self.gpa);
        defer memory.deinit();
        var file: Items = .init(memory.allocator(), self.file);
        var own: Items = .init(memory.allocator(), try bitstream.padded(memory.allocator(), part.text));
        while (try file.next()) |a| {
            const b = try own.next() orelse return .{ "it ends before the file", 0 };
            if (a.block.id != b.block.id) return .{ "it has other blocks than the file", 0 };
            switch (a.block.id) {
                block.module => {
                    file.pass(a.block);
                    try own.enter(b.block);
                    if (try self.checkModule(&own, part, "")) |wrong| return wrong;
                },
                block.names => {
                    file.pass(a.block);
                    try own.enter(b.block);
                    const names = (try own.record() orelse return .{ "it has no table of its names", 0 }).blob;
                    own.leave();
                    if (self.places.items.len != part.globals.len + part.entrances.len) return .{ "it has fewer functions and variables than it says", self.places.items.len };
                    for (part.globals, 0..) |of, i| if (!self.alike.lives(of)) return .{ "it has what is said to be used by nothing", i };
                    for (self.places.items, 0..) |place, i| {
                        const entrance = i >= part.globals.len;
                        const of = if (entrance) part.entrances[i - part.globals.len] else part.globals[i];
                        var name = try place.in(names);
                        // Where another part has it, it is its entrance that is named.
                        if (entrance or (self.isEntered(of) and self.parts != 1)) {
                            if (!std.mem.endsWith(u8, name, split.of_entrance)) return .{ "an entrance has another name", i };
                            name = name[0 .. name.len - split.of_entrance.len];
                        }
                        if (!std.mem.eql(u8, name, self.names[of])) return .{ "a name is another", i };
                    }
                    // One entrance for each that others enter.
                    var entrances: usize = 0;
                    if (self.parts == 1) for (part.globals) |of| {
                        entrances += @intFromBool(self.isEntered(of));
                    };
                    if (entrances != part.entrances.len) return .{ "it has not an entrance for each that has one", entrances };
                },
                else => if (!std.mem.eql(u8, file.bytesOf(a.block), own.bytesOf(b.block))) return .{ "a block beside the module is another", @intCast(a.block.id) },
            }
        }
        return if (try own.next() != null) .{ "it goes on after the file's end", 0 } else null;
    }

    /// Walks over a module that was entered: the file's, to know its tables, or that of `part`, to
    /// compare it with them. `names`: the file's.
    fn checkModule(self: *Checker, items: *Items, part: ?*const Part, names: []const u8) !?Wrong {
        const numbers: Numbers = if (part != null) .{
            .part = part,
            .alike = &self.alike,
            .named = @intCast(self.named.items.len),
            .texts = @intCast(self.texts.items.len),
            .metadata = @intCast(self.metadata.items.len),
        } else .{ .part = null, .alike = &self.alike };
        self.places.clearRetainingCapacity();
        self.own_bodies.clearRetainingCapacity();
        var other: usize = 0;
        var body: usize = 0;
        // How many of the file's bodies it is past. The parts have theirs in the order of the names.
        var past: usize = 0;
        var assembly: ?u64 = null;
        while (true) switch (try items.next() orelse return error.Malformed) {
            .end => break,
            .block => |entered| switch (entered.id) {
                block.types, block.groups, block.lists, block.constants, block.metadata => {
                    try items.enter(entered);
                    const wrong = switch (entered.id) {
                        block.types => try self.checkTypes(items, numbers),
                        block.constants => try self.checkConstants(items, numbers),
                        block.metadata => try self.checkMetadata(items, numbers),
                        else => try self.checkAttributes(items, entered.id, numbers),
                    };
                    if (wrong) |is| return is;
                },
                block.function => if (part != null) {
                    if (body >= self.own_bodies.items.len) {
                        const entrance = body - self.own_bodies.items.len;
                        if (entrance >= part.?.entrances.len) return .{ "a body without a function", body };
                        body += 1;
                        try items.enter(entered);
                        if (try self.checkEntrance(items, numbers, part.?.entrances[entrance])) |wrong| return wrong;
                        continue;
                    }
                    const of = self.own_bodies.items[body];
                    body += 1;
                    const at = self.named.items[of].body;
                    try self.whole.goBackTo(self.places_of_bodies.items[at]);
                    try items.enter(entered);
                    if (try self.checkBody(&self.whole, items, numbers, of)) |wrong| return wrong;
                } else {
                    if (past >= self.bodies.items.len) return .{ "a body without a function", past };
                    const of = self.bodies.items[past];
                    past += 1;
                    try self.places_of_bodies.append(self.memory.allocator(), entered);
                    if (self.several[of]) {
                        try items.enter(entered);
                        const says = try self.whatBodySays(items, numbers, of) orelse return .{ "an instruction that is not known", of };
                        try self.said.put(self.memory.allocator(), of, says);
                        if (self.said.get(self.alike.values[of]) != says) return .{ "a function is said to be one with another body", of };
                    } else items.pass(entered);
                },
                // Only how the records are written. What they say is compared as they are read.
                block.abbreviations => try items.learnGiven(entered),
                else => {
                    if (!try self.same(&self.others, if (part != null) other else null, hashOf(entered.id, items.bytesOf(entered)))) return .{ "a table is another", @intCast(entered.id) };
                    other += 1;
                },
            },
            .record => |record| switch (record.code) {
                code.variable, code.function, code.alias => {
                    if (try self.checkNamed(record, numbers)) |wrong| return wrong;
                    if (part == null) {
                        const n = self.named.items[self.named.items.len - 1];
                        if (n.private) try self.learnRuns(try n.name.in(names), @intCast(self.named.items.len - 1));
                    }
                },
                code.assembly => assembly = hashOf(record.code, std.mem.sliceAsBytes(record.values)),
                code.source => if (part != null) return .{ "it says what the file is called", 0 },
                else => {
                    if (!try self.same(&self.others, if (part != null) other else null, hashOf(record.code, std.mem.sliceAsBytes(record.values)))) return .{ "a record of the module is another", @intCast(record.code) };
                    other += 1;
                },
            },
        };
        if (part == null) {
            self.assembly = assembly;
            return null;
        }
        if (body != self.own_bodies.items.len + part.?.entrances.len) return .{ "a function without a body", body };
        if (other != self.others.items.len) return .{ "a record of the module is missing", other };
        // The program's own assembly is in the first part.
        if (assembly != (if (self.parts == 1) self.assembly else null)) return .{ "the assembly is another", 0 };
        return null;
    }

    /// Notes what the file has as the next of `list`; or whether it is what a part has, which is
    /// to be the file's at `place`.
    fn same(self: *Checker, list: *std.ArrayList(u64), place: ?usize, hash: u64) !bool {
        if (place) |i| return i < list.items.len and list.items[i] == hash;
        try list.append(self.memory.allocator(), hash);
        return true;
    }

    /// Whether the last of the file's `list` is what it is said to be like. The numbers in both are
    /// those of what is there for them.
    fn isLikeFirst(list: []const u64, alike: []const u32) bool {
        const i = list.len - 1;
        return i < alike.len and alike[i] <= i and alike[alike[i]] == alike[i] and list[alike[i]] == list[i];
    }

    fn checkTypes(self: *Checker, items: *Items, numbers: Numbers) !?Wrong {
        const arena = self.memory.allocator();
        var i: usize = 0;
        while (try items.record()) |record| {
            const values = record.values;
            if (record.code == code_of_type.count) {
                if (numbers.part) |part| if (values.len != 1 or values[0] != part.types.len) return .{ "it says that it has other types", i };
                continue;
            }
            if (record.code == code_of_type.structure_name) {
                if (numbers.part != null) return .{ "a type with a name", i };
                const name = try arena.alloc(u8, values.len);
                for (name, values) |*c, letter| c.* = std.math.cast(u8, letter) orelse return .{ "a type that is not known", i };
                try self.learnRuns(name, null);
                continue;
            }
            if (!inFile(&types, record, numbers)) return .{ "a type that is not known", i };
            // An array without a length, for one that another part has (`arrayOf`).
            if (numbers.part) |part| if (i < part.types.len and part.types[i] >= self.types.items.len) {
                if (record.code != code_of_type.array or values[0] != 0 or values[1] != part.types[i] - self.types.items.len) return .{ "a type is another", i };
                i += 1;
                continue;
            };
            // Whether it takes more, and what it returns.
            if (record.code == code_of_type.function and values.len < 2) return .{ "a type that is not known", i };
            if (!try self.same(&self.types, if (numbers.part) |part| placeOf(part.types, i) else null, hashOf(record.code, std.mem.sliceAsBytes(values)))) return .{ "a type is another", i };
            if (numbers.part == null) {
                if (!isLikeFirst(self.types.items, self.alike.types)) return .{ "a type is said to be another", i };
                try self.codes.append(arena, @intCast(record.code));
                if (record.code == code_of_type.function) try self.signatures.put(arena, i, try arena.dupe(u64, values[1..]));
                if (record.code == code_of_type.array) try self.elements.put(arena, i, values[1]);
            }
            i += 1;
        }
        return if (numbers.part != null and i != numbers.part.?.types.len) .{ "it has fewer types than it says", i } else null;
    }

    fn checkAttributes(self: *Checker, items: *Items, id: u64, numbers: Numbers) !?Wrong {
        const list = if (id == block.groups) &self.groups else &self.lists;
        const taken: ?[]const u32 = if (numbers.part) |part| (if (id == block.groups) part.groups else part.lists) else null;
        var i: usize = 0;
        while (try items.record()) |record| : (i += 1) {
            var values = record.values;
            const not_known: Wrong = .{ "attributes that are not known, or of nothing", i };
            if (id == block.lists) {
                if (!inFile(&lists, record, numbers)) return not_known;
            } else {
                // Their own number first, by which the lists have them.
                if (record.code != 3 or values.len < 2 or values[0] != i) return not_known;
                values[0] = numbers.inFile('g', values[0]) orelse return not_known;
                // That nothing counts how often a function runs, for coverage (76) or a profile (85), is in
                // no part, but for a set that says nothing else.
                var at: usize = 2;
                var kept: usize = 2;
                while (at < values.len) {
                    const from = at;
                    switch (values[at]) {
                        0 => at += 2,
                        1 => at += 3,
                        // Texts, each up to a 0.
                        3, 4 => |text| {
                            at += 1;
                            for (2..@intCast(text)) |_| at = 1 + (std.mem.indexOfScalarPos(u64, values, at, 0) orelse return not_known);
                        },
                        6 => {
                            if (at + 2 >= values.len) return not_known;
                            values[at + 2] = numbers.inFile('t', values[at + 2]) orelse return not_known;
                            at += 3;
                        },
                        else => return not_known,
                    }
                    if (at > values.len) return not_known;
                    if (values[from] == 0 and (values[from + 1] == 76 or values[from + 1] == 85)) continue;
                    std.mem.copyForwards(u64, values[kept..], values[from..at]);
                    kept += at - from;
                }
                if (kept > 2 and kept < values.len) {
                    if (taken != null) return .{ "a function is said to be counted by nothing", i };
                    values = values[0..kept];
                }
            }
            if (!try self.same(list, if (taken) |t| placeOf(t, i) else null, hashOf(id, std.mem.sliceAsBytes(values)))) return .{ "attributes are others", i };
            if (taken == null and !isLikeFirst(list.items, if (id == block.groups) self.alike.groups else self.alike.lists)) return .{ "attributes are said to be others", i };
        }
        return if (taken != null and i != taken.?.len) .{ "it has fewer attributes than it says", i } else null;
    }

    fn checkConstants(self: *Checker, items: *Items, of_text: Numbers) !?Wrong {
        var numbers = of_text;
        if (numbers.part == null) {
            // The variables and functions stand before them.
            const arena = self.memory.allocator();
            self.places_in = try arena.alloc(u64, self.alike.values.len - @min(self.alike.values.len, self.named.items.len));
            @memset(self.places_in, 0);
        }
        var of: u64 = 0;
        var i: usize = 0;
        while (try items.record()) |record| {
            const address: ?usize = addressAt(record.code);
            numbers.seen = if (numbers.part == null and address == null) self.seen else null;
            if (!inFile(&constants, record, numbers)) return .{ "a constant that is not known, or of nothing", i };
            if (numbers.part == null) if (address) |at| if (at < record.values.len and i < self.places_in.len and record.values[at] < self.seen.len) {
                self.places_in[i] = record.values[at] + 1;
            };
            if (record.code == code_of_set_type) {
                of = record.values[0];
                continue;
            }
            const place: ?usize = if (numbers.part) |part| placeOf(part.constants, i) else null;
            if (record.code == code_of_text or record.code == code_of_text_with_end) try self.leaveNumbersOut(record.values, place orelse i, place == null);
            if (!try self.same(&self.constants, place, hashOf((of << 8) | record.code, std.mem.sliceAsBytes(record.values)))) return .{ "a constant is another", i };
            if (place == null and !self.isLikeAnother(i)) return .{ "a constant is said to be another", i };
            i += 1;
        }
        return if (numbers.part != null and i != numbers.part.?.constants.len) .{ "it has fewer constants than it says", i } else null;
    }

    /// The same for the last constant. What the numbers in its text are of is not in its sum.
    fn isLikeAnother(self: *const Checker, i: usize) bool {
        const named = self.named.items.len;
        if (named + i >= self.alike.values.len) return false;
        const value = self.alike.values[named + i];
        if (value == named + i) return true;
        if (value < named or value > named + i or self.alike.values[value] != value) return false;
        const first = value - named;
        const own = if (self.texts_with_numbers.get(i)) |text| text.of else 0;
        const of_first = if (self.texts_with_numbers.get(first)) |text| text.of else 0;
        return self.constants.items[first] == self.constants.items[i] and own == of_first;
    }

    /// The record of a variable, a function or an alias.
    fn checkNamed(self: *Checker, record: Items.Record, numbers: Numbers) !?Wrong {
        const arena = self.memory.allocator();
        const i = if (numbers.part != null) self.places.items.len else self.named.items.len;
        const form = Named.form(record.code);
        const values = record.values;
        if (values.len != form.len) return .{ "a record of another length", i };
        values[Named.type_at] = numbers.inFile('t', values[Named.type_at]) orelse self.arrayOf(form, values, numbers, i) orelse return .{ "a type of nothing", i };
        if (form.attributes_at) |at| values[at] = numbers.inFile('a', values[at]) orelse return .{ "attributes of nothing", i };
        // The value of a variable is one more than its number, and 0 for none.
        if (form.value_at) |at| {
            const more = @intFromBool(form.kind == .variable);
            if (form.kind == .alias or values[at] != 0) values[at] = more + (numbers.inFile('c', values[at] - more) orelse return .{ "a value of nothing", i });
        }
        const is: Named = .of(form, values, if (numbers.part == null and form.kind == .alias) try arena.dupe(u64, values) else &.{});
        const part = numbers.part orelse {
            try self.named.append(arena, is);
            if (is.defined and is.kind == .function) {
                self.named.items[i].body = @intCast(self.bodies.items.len);
                try self.bodies.append(arena, @intCast(i));
            }
            if (i >= self.alike.values.len) return .{ "the file has other tables than was said", i };
            const first = self.alike.values[i];
            return if (first == i or (first < i and self.alike.values[first] == first and is.mayBeOneWith(self.named.items[first]))) null else .{ "one is said to be like another that it is not like", i };
        };
        if (i >= part.globals.len and i - part.globals.len < part.entrances.len) {
            const of = part.entrances[i - part.globals.len];
            if (of >= self.named.items.len or self.parts != 1 or !self.isEntered(of) or self.had[of] != self.parts) return .{ "an entrance of nothing that has one", i };
            if (self.entrance_by[of] == self.parts) return .{ "an entrance is there twice", i };
            self.entrance_by[of] = self.parts;
            const was = self.named.items[of];
            if (is.kind != .function or !is.defined or is.linkage != .external or is.visibility != 1 or is.preemption != 1 or is.type != was.type or is.rest != was.rest) return .{ "an entrance is not like its function", i };
            try self.places.append(arena, is.name);
            return null;
        }
        const of: usize = placeOf(part.globals, i);
        if (of >= self.named.items.len) return .{ "it has more functions and variables than it says", i };
        if (self.alike.values[of] != of) return .{ "one is there that another stands for", i };
        if (self.had[of] == self.parts) return .{ "one thing is there twice", i };
        self.had[of] = self.parts;
        // One that has an entrance is private where it is defined, and in no other part.
        const own = self.isEntered(of) and is.defined and is.linkage != .available_externally;
        var as_said = is;
        // The entrance of one that the file declares is of this program.
        if (self.isEntered(of) and self.parts != 1 and !self.named.items[of].defined) {
            if (is.visibility != 1 or is.preemption != 1) return .{ "an entrance that other programs can see", i };
            as_said.visibility = self.named.items[of].visibility;
            as_said.preemption = self.named.items[of].preemption;
        }
        if (self.whyNot(self.named.items[of], as_said, self.isToCopy(of), !own and (self.visible.len == 0 or self.visible[of]))) |what| return .{ what, i };
        try self.places.append(arena, is.name);
        if (is.is_constant != self.named.items[of].is_constant) self.said_constant[of] = true;
        if (is.defined) {
            if (is.linkage == .available_externally or (self.isCopied(of) and self.parts != 1)) {
                // A variable is in one place, but for one that nothing writes.
                if (is.kind == .variable and !is.is_constant) return .{ "a variable is there twice", i };
                self.copied_by[of] = self.parts;
            } else {
                self.defined[of] += 1;
                self.defined_by[of] = self.parts;
            }
            if (is.kind == .function) try self.own_bodies.append(arena, @intCast(of));
        } else if (self.isToCopy(of)) return .{ "one that is to be copied is there without its body or its value", i };
        return null;
    }

    /// The file's type of variable `i` of a part, which declares it as an array without a length: how long it is says the
    /// part that defines it (split.zig, `Choice.lengths`). Null where it is no array of that, or defined here.
    fn arrayOf(self: *const Checker, form: Named.Record, values: []const u64, numbers: Numbers, i: usize) ?u64 {
        const part = numbers.part orelse return null;
        const of = placeOf(part.globals, i);
        if (form.kind != .variable or values[form.value_at.?] != 0 or values[Named.type_at] >= part.types.len or of >= self.named.items.len) return null;
        const was = self.named.items[of];
        const element = self.elements.get(was.type) orelse return null;
        return if (was.defined and part.types[@intCast(values[Named.type_at])] == self.types.items.len + element) was.type else null;
    }

    /// Why a part's record `is` cannot stand for the file's `was`; null when it can. `visible`: another
    /// part may use it.
    fn whyNot(self: *const Checker, was: Named, is: Named, to_copy: bool, visible: bool) ?[]const u8 {
        if (was.type != is.type) return "another type";
        const as_it_was = was.linkage == is.linkage and was.visibility == is.visibility and was.preemption == is.preemption;
        if (was.kind == .alias and is.kind != .alias) {
            // Where another part has it, a declaration of what it is a name of.
            if (was.value - 1 >= self.named.items.len) return "an alias of nothing";
            const of = self.named.items[@intCast(was.value - 1)];
            const wanted = was.declared(of) orelse return "an alias of an alias";
            return if (is.kind == of.kind and !is.defined and is.linkage == .external and is.rest == wanted and is.visibility == was.visibility and is.preemption == was.preemption) null else "no declaration in an alias's place";
        }
        if (was.kind != is.kind) return "something of another kind";
        if (was.rest != is.rest) return "a field that no part may change";
        // Whether nothing writes it is known at the end.
        if (was.is_constant != is.is_constant and !(was.kind == .variable and was.private and is.is_constant)) return "a variable that others may write is a constant";
        if (is.defined and !was.defined) return "a definition of what the file only declares";
        if (is.defined and was.value != is.value) return if (was.kind == .alias) "an alias is another" else "another initial value";
        if (!was.defined or was.kind == .alias) return if (as_it_was) null else "a declaration is another";
        if (was.name.length == 0) return if (was.constant and is.defined and as_it_was) null else "a private thing without a name";
        if (was.private and !visible) return if (!is.defined) "one that another part has for itself" else if (as_it_was) null else "one that no other part uses is there for all";
        // Where others use it, it is hidden from other programs, and it stays where nobody
        // in its own part uses it.
        if (was.private and (is.visibility != 1 or is.preemption != 1)) return "a private name that other programs can see";
        if (!was.private and (is.visibility != was.visibility or is.preemption != was.preemption)) return "another visibility";
        if (to_copy and is.defined and is.linkage == .available_externally) return null;
        const linkage: Named.Linkage = if (!is.defined) .external else switch (was.linkage) {
            .internal, .private, .external => .external,
            .weak, .linkonce => .weak,
            .weak_odr, .linkonce_odr => .weak_odr,
            else => return "a linkage that is not known",
        };
        return if (is.linkage == linkage) null else "another linkage";
    }

    fn checkMetadata(self: *Checker, items: *Items, numbers: Numbers) !?Wrong {
        const of_metadata = code_of_metadata;
        const arena = self.memory.allocator();
        var i: usize = 0;
        var named: usize = 0;
        var texts: usize = 0;
        // Of how many variables and functions it says which metadata they have.
        var said: usize = 0;
        while (try items.record()) |record| {
            const values = record.values;
            if (record.code == of_metadata.texts) {
                for (try textsOf(arena, record) orelse return .{ "texts of another length", texts }) |text| {
                    if (numbers.part) |part| {
                        const place = placeOf(part.texts, texts);
                        if (place >= self.texts.items.len or !self.mayBeText(self.texts.items[place], text)) return .{ "a text is another", texts };
                    } else try self.texts.append(arena, text);
                    texts += 1;
                }
                continue;
            }
            if (!inFile(&metadata, record, numbers)) return .{ "metadata that are not known, or of nothing", i };
            switch (record.code) {
                of_metadata.name, of_metadata.named => {
                    if (!try self.same(&self.named_metadata, if (numbers.part != null) named else null, hashOf(record.code, std.mem.sliceAsBytes(values)))) return .{ "metadata with a name are others", named };
                    named += 1;
                    continue;
                },
                of_metadata.of_global => {
                    if (values[0] >= self.named.items.len) return .{ "metadata of nothing", i };
                    const of: u32 = @intCast(values[0]);
                    const hash = hashOf(record.code, std.mem.sliceAsBytes(values));
                    if (numbers.part == null) {
                        self.named.items[of].metadata = hash;
                        try self.variable_of.put(arena, values[2], of);
                    } else if (self.named.items[of].metadata != hash or !self.saysWhatItHas(of)) return .{ "a variable has other metadata", of };
                    said += 1;
                    continue;
                },
                // The unit's enumerations are in the first part, and each of its variables where it
                // is defined.
                of_metadata.unit => if (numbers.part == null) {
                    const list = values[variables_of_unit];
                    self.enumerations = values[enumerations_of_unit];
                    if (list > self.texts.items.len) self.variables = @intCast(list - 1 - self.texts.items.len);
                    if (self.variables != null and self.variables.? < i) return .{ "a unit after its variables", i };
                } else if (self.parts > 1) {
                    if (values[enumerations_of_unit] != 0) return .{ "the enumerations are there again", i };
                    values[enumerations_of_unit] = self.enumerations;
                },
                else => if (numbers.part) |part| {
                    if (self.variables != null and placeOf(part.metadata, i) == self.variables.?) {
                        if (record.code != of_metadata.tuple or !try self.isListOfItsVariables(values)) return .{ "the list of the variables is another", i };
                        i += 1;
                        continue;
                    }
                } else if (self.variables == i) {
                    self.all_variables = try arena.dupe(u64, values);
                },
            }
            if (!try self.same(&self.metadata, if (numbers.part) |part| placeOf(part.metadata, i) else null, hashOf(record.code, std.mem.sliceAsBytes(values)))) return .{ "metadata are others", i };
            i += 1;
        }
        const part = numbers.part orelse return null;
        if (i != part.metadata.len or texts != part.texts.len) return .{ "it has fewer metadata than it says", i };
        if (named != self.named_metadata.items.len) return .{ "metadata with a name are missing", named };
        for (part.globals) |of| said -%= @intFromBool(self.named.items[of].metadata != 0 and self.saysWhatItHas(of));
        return if (said != 0) .{ "a variable has no metadata, or has them twice", 0 } else null;
    }

    /// Whether the part that is compared must say which metadata variable or function `of` has:
    /// where it is defined or has its body to copy, and everywhere when the file does not define it.
    fn saysWhatItHas(self: *const Checker, of: u32) bool {
        const n = self.named.items[of];
        return self.had[of] == self.parts and (self.defined_by[of] == self.parts or (n.kind == .function and self.copied_by[of] == self.parts) or !n.defined);
    }

    /// Whether `list` has each of the unit's variables that the part defines, and in the
    /// first part those too that no part does, and nothing twice. Their order says nothing:
    /// a part has them by their names, not as the compiler came to them.
    fn isListOfItsVariables(self: *const Checker, list: []const u64) !bool {
        var listed: std.AutoHashMapUnmanaged(u64, void) = .empty;
        defer listed.deinit(self.gpa);
        for (list) |one_more| if ((try listed.getOrPut(self.gpa, one_more)).found_existing) return false;
        var its: usize = 0;
        for (self.all_variables) |one_more| {
            const of = self.variable_of.get(one_more -% 1);
            const named = of != null and self.named.items[of.?].defined and self.named.items[of.?].name.length > 0;
            if (if (named) self.defined_by[of.?] != self.parts else self.parts != 1) continue;
            if (!listed.contains(one_more)) return false;
            its += 1;
        }
        return its == list.len;
    }

    /// The body of the file's function `of`, which both have entered, record for record.
    fn checkBody(self: *Checker, file: *Items, own: *Items, numbers: Numbers, of: u32) !?Wrong {
        const another: Wrong = .{ "a function has another body", of };
        var was = try Body.init(self, file, .{ .part = null, .alike = &self.alike }, of) orelse return .{ "a function of no function's type", of };
        var is = try Body.init(self, own, numbers, of) orelse unreachable;
        while (true) {
            const a = try was.next() orelse return .{ "an instruction that is not known", of };
            const b = try is.next() orelse return another;
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return another;
            switch (a) {
                .end => if (was.known == null) return null,
                .block => if (a.block.id != b.block.id) return another,
                .record => if (a.record.code != b.record.code or !std.mem.eql(u64, a.record.values, b.record.values)) return another,
            }
        }
    }

    /// A sum of all in the body of function `of` of the file's, which was entered. Null when
    /// something in it is not known.
    fn whatBodySays(self: *Checker, items: *Items, numbers: Numbers, of: u32) !?u64 {
        var body = try Body.init(self, items, numbers, of) orelse return null;
        var sum: u64 = self.named.items[of].type;
        while (true) switch (try body.next() orelse return null) {
            .end => if (body.known == null) return sum,
            .block => |inner| sum = hashOf(sum, std.mem.asBytes(&inner.id)),
            .record => |record| sum = hashOf(hashOf(sum, std.mem.asBytes(&record.code)), std.mem.sliceAsBytes(record.values)),
        };
    }
};

/// One body, an item after the other, with the file's numbers in all of its records.
const Body = struct {
    checker: *Checker,
    items: *Items,
    numbers: Numbers,
    /// The forms of the records of the block that it is in; null after the end.
    known: ?*const Forms = &instructions,

    /// Null when the function has no function's type.
    fn init(checker: *Checker, items: *Items, numbers: Numbers, of: u32) !?Body {
        const signature = checker.signatures.get(checker.named.items[of].type) orelse return null;
        var its = numbers;
        its.made = @intCast(signature.len - 1);
        return .{ .checker = checker, .items = items, .numbers = its };
    }

    /// Null when something is not known, or is of nothing. A block was entered.
    fn next(self: *Body) !?Items.Item {
        const checker = self.checker;
        const item = try self.items.next() orelse return error.Malformed;
        const known = self.known orelse return null;
        switch (item) {
            .end => self.known = if (known == &instructions) null else &instructions,
            .block => |inner| {
                if (known != &instructions) return null;
                self.known = switch (inner.id) {
                    block.names_in_body => &names_in_body,
                    block.metadata => &metadata_in_body,
                    block.metadata_of_instructions => &metadata_of_instructions,
                    else => return null,
                };
                try self.items.enter(inner);
            },
            .record => |record| {
                const values = record.values;
                var form = formOf(known, record.code) orelse return null;
                var makes_value = form.makes_value;
                var length = values.len;
                checker.told.clearRetainingCapacity();
                if (known == &instructions) switch (record.code) {
                    // The type of what is called says whether something comes back, and which of the
                    // arguments are metadata.
                    code_of_call => {
                        if (values.len < 4) return null;
                        if (values[1] >> 17 & 1 != 0) form = call_with_word_more;
                        const called_type = self.numbers.inFile('t', values[form.first.len - 2]) orelse return null;
                        const called = checker.signatures.get(called_type) orelse return null;
                        makes_value = checker.codes.items[@intCast(called[0])] != code_of_type.nothing;
                        for (called[1..]) |t| try checker.told.append(checker.memory.allocator(), checker.codes.items[@intCast(t)] == code_of_type.metadata);
                    },
                    // After the pairs there may be a word about its numbers.
                    code_of_phi => length -= @intFromBool(length % 2 == 0),
                    else => {},
                } else if (known == &metadata_of_instructions and length % 2 == 1) form = of_one_instruction;
                // What it loads is not written by that.
                self.numbers.seen = if (self.numbers.part != null or (known == &instructions and isLoad(record.code))) null else checker.seen;
                self.numbers.called = if (known == &instructions and record.code == code_of_call) form.first.len - 1 else null;
                self.numbers.translate(form, values[0..length], checker.told.items) orelse return null;
                self.numbers.made.? += @intFromBool(makes_value);
            },
        }
        return item;
    }
};

/// Where a constant that is a place in something names that.
fn addressAt(record_code: u64) ?usize {
    return switch (record_code) {
        12, 20 => 2,
        31 => 6,
        32 => 3,
        else => null,
    };
}

/// Whether it loads something; also atomically. The address is all that it names.
fn isLoad(record_code: u64) bool {
    return record_code == 20 or record_code == 41;
}

/// The form of a record of `code`; null when it is not known.
fn formOf(of: *const Forms, record_code: u64) ?Form {
    return if (record_code < of.len) of[@intCast(record_code)] else null;
}

/// Puts the file's numbers into a record. False when it is not known, or has the number of
/// nothing.
fn inFile(of: *const Forms, record: Items.Record, numbers: Numbers) bool {
    const form = formOf(of, record.code) orelse return false;
    numbers.translate(form, record.values, &.{}) orelse return false;
    return true;
}

/// Which entry of the file's a part's entry `i` is to be. Past all of them when the part says
/// nothing of it.
fn placeOf(taken: []const u32, i: usize) usize {
    return if (i < taken.len) taken[i] else std.math.maxInt(usize);
}

fn hashOf(seed: u64, bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(seed, bytes);
}

/// The texts of the metadata. The record says how many there are, and where in its bytes the first
/// begins. Before that are their lengths, in pieces of six bits of which the highest says that
/// another follows. Null when the bytes are not that.
fn textsOf(arena: Allocator, record: Items.Record) !?[]const []const u8 {
    const values = record.values;
    if (values.len != 2 or values[1] > record.blob.len or values[0] > record.blob.len * 8) return null;
    const lengths = record.blob[0..@intCast(values[1])];
    var rest: []const u8 = record.blob[lengths.len..];
    const texts = try arena.alloc([]const u8, @intCast(values[0]));
    var bit: usize = 0;
    for (texts) |*text| {
        var length: usize = 0;
        var shift: u6 = 0;
        while (true) : (shift += 5) {
            if (bit + 6 > lengths.len * 8 or shift > 30) return null;
            const piece = std.mem.readPackedInt(u6, lengths, bit, .little);
            bit += 6;
            length |= @as(usize, piece & 31) << shift;
            if (piece < 32) break;
        }
        if (length > rest.len) return null;
        text.* = rest[0..length];
        rest = rest[length..];
    }
    // The end is filled up to a word.
    return if (rest.len < 4 and std.mem.allEqual(u8, rest, 0)) texts else null;
}

/// Whether the parts may have `name_in_parts` for `name`.
fn mayBe(name: []const u8, name_in_parts: []const u8, private: bool, to_copy: bool) bool {
    if (!private) return std.mem.eql(u8, name, name_in_parts);
    // Where several have one name, the compiler counts them: `.2` is at the end of the second.
    const was = withoutCount(name);
    const is = withoutCount(name_in_parts);
    var i: usize = 0;
    var j: usize = 0;
    while (i < was.len and j < is.len) {
        if (std.ascii.isDigit(was[i]) and afterItsWord(was[0..i])) {
            if (!std.ascii.isDigit(is[j])) return false;
            while (i < was.len and std.ascii.isDigit(was[i])) i += 1;
            while (j < is.len and std.ascii.isDigit(is[j])) j += 1;
            continue;
        }
        if (was[i] != is[j] and !(was[i] == '@' and is[j] == '#') and !(to_copy and was[i] == ',' and is[j] == ';')) return false;
        i += 1;
        j += 1;
    }
    return i == was.len and j == is.len;
}

fn withoutCount(name: []const u8) []const u8 {
    var end = name.len;
    while (end > 0 and std.ascii.isDigit(name[end - 1])) end -= 1;
    return if (end > 0 and end < name.len and name[end - 1] == '.') name[0 .. end - 1] else name;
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

/// Where the digits of the next such number are, from `from` on.
fn numberAt(name: []const u8, from: usize) ?[2]usize {
    var i = from;
    while (i < name.len) : (i += 1) {
        if (!std.ascii.isDigit(name[i]) or !afterItsWord(name[0..i])) continue;
        const first = i;
        while (i < name.len and std.ascii.isDigit(name[i])) i += 1;
        return .{ first, i };
    }
    return null;
}

/// The letters and digits that end with it.
fn runOf(name: []const u8, place: [2]usize) []const u8 {
    var at = place[0];
    while (at > 0 and (std.ascii.isAlphanumeric(name[at - 1]) or name[at - 1] == '_')) at -= 1;
    return name[at..place[1]];
}

/// Where a name is in the table of the names.
const Place = struct {
    offset: u64,
    length: u64,

    fn in(place: Place, names: []const u8) ![]const u8 {
        if (place.offset > names.len or place.length > names.len - place.offset) return error.Malformed;
        return names[@intCast(place.offset)..][0..@intCast(place.length)];
    }
};

/// What a record says of a function, a variable or an alias, with the file's numbers.
const Named = struct {
    kind: Kind,
    defined: bool,
    name: Place,
    type: u64,
    linkage: Linkage,
    visibility: u64,
    preemption: u64,
    /// The initial value of a variable, or what an alias is a name of, one more than its
    /// number; 0 for none.
    value: u64,
    /// Private to the file, which defines it.
    private: bool,
    /// Its address means nothing. And it is a constant of which that is so.
    unnamed: bool,
    constant: bool,
    /// It says of itself that nothing writes it.
    is_constant: bool,
    calling_convention: u64,
    /// The number of a function's attributes and one more; 0 for none.
    attributes: u64,
    /// A hash of all that no part may change, and one of the metadata that it has.
    rest: u64,
    metadata: u64 = 0,
    /// Which of the bodies is a function's.
    body: u32 = 0,
    /// All the fields of an alias.
    fields: []const u64,

    const Kind = enum { function, variable, alias };
    const Linkage = enum(u64) { external = 0, weak = 1, internal = 3, linkonce = 4, extern_weak = 7, private = 9, weak_odr = 10, linkonce_odr = 11, available_externally = 12, _ };
    const type_at = 2;
    const linkage_at = 5;

    /// Where in the record what stands. The name is first, and then the type.
    const Record = struct { kind: Kind, len: usize, value_at: ?usize = null, declared_at: ?usize = null, attributes_at: ?usize = null, visibility_at: usize, preemption_at: usize };

    fn form(record_code: u64) Record {
        return switch (record_code) {
            code.function => .{ .kind = .function, .len = 19, .declared_at = 4, .attributes_at = 6, .visibility_at = 9, .preemption_at = 17 },
            code.variable => .{ .kind = .variable, .len = 16, .value_at = 4, .visibility_at = 8, .preemption_at = 15 },
            else => .{ .kind = .alias, .len = 11, .value_at = 4, .visibility_at = 6, .preemption_at = 10 },
        };
    }

    fn of(f: Record, v: []u64, fields: []const u64) Named {
        const linkage: Linkage = @fromBackingInt(v[linkage_at]);
        const defined = if (f.declared_at) |at| v[at] == 0 else f.kind == .alias or v[f.value_at.?] != 0;
        var out: Named = .{
            .kind = f.kind,
            .defined = defined,
            .name = .{ .offset = v[0], .length = v[1] },
            .type = v[type_at],
            .linkage = linkage,
            .visibility = v[f.visibility_at],
            .preemption = v[f.preemption_at],
            .value = if (f.value_at) |at| v[at] + @intFromBool(f.kind == .alias) else 0,
            .private = defined and f.kind != .alias and (linkage == .internal or linkage == .private),
            .unnamed = f.kind != .alias and v[if (f.kind == .function) 11 else 10] != 0,
            .constant = f.kind == .variable and v[3] & 1 == 1 and v[10] != 0,
            .is_constant = f.kind == .variable and v[3] & 1 == 1,
            .calling_convention = if (f.kind == .function) v[3] else 0,
            .attributes = if (f.attributes_at) |at| v[at] else 0,
            .rest = undefined,
            .fields = fields,
        };
        for ([_]?usize{ 0, 1, linkage_at, f.visibility_at, f.preemption_at, f.value_at, f.declared_at }) |at| if (at) |i| {
            v[i] = 0;
        };
        if (f.kind == .variable) v[3] &= ~@as(u64, 1);
        out.rest = hashOf(v.len, std.mem.sliceAsBytes(v));
        return out;
    }

    /// Whether LLVM may have one for the two, when their bodies say the same.
    fn mayBeOneWith(self: Named, other: Named) bool {
        return self.kind == other.kind and self.private and other.private and self.unnamed and other.unnamed and (self.kind == .function or (self.constant and other.constant)) and
            self.is_constant == other.is_constant and self.type == other.type and self.value == other.value and self.linkage == other.linkage and self.visibility == other.visibility and self.preemption == other.preemption and self.rest == other.rest;
    }

    /// `rest` of the declaration that stands for this alias of `target` where another part has
    /// it: the address space, the storage, whether each thread has its own, and whether the address
    /// means something are the alias's, and there is nothing else.
    fn declared(self: Named, target: Named) ?u64 {
        const v = self.fields;
        return switch (target.kind) {
            .function => hashOf(19, std.mem.sliceAsBytes(&[19]u64{ 0, 0, self.type, target.calling_convention, 0, 0, 0, 0, 0, 0, 0, v[9], 0, v[7], 0, 0, 0, 0, v[3] })),
            .variable => hashOf(16, std.mem.sliceAsBytes(&[16]u64{ 0, 0, self.type, (v[3] << 2) | 2, 0, 0, 0, 0, 0, v[8], v[9], 0, v[7], 0, 0, 0 })),
            .alias => null,
        };
    }
};
