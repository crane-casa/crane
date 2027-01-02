//! One file of LLVM's bitcode, as Zig's compiler writes it before any of LLVM's
//! passes, in several files that LLVM can compile apart from each other (GitHub
//! #1818, #1453, #1892).
//!
//! The body of a function goes to exactly one part. A part has the tables of its own
//! bodies and variables and no more: the types, the constants, the attributes and the
//! metadata that they need, and a record for each function and variable that they name, a
//! declaration where another part defines it. So each number of an entry in a table is
//! another one in the part, in the bodies too (records.zig has which numbers those are),
//! and everything else is what it was.
//!
//! What says the same twice is there once: a type without its name, a constant whose
//! address means nothing, a function that is only called and has the code of another
//! (names.zig `findAlike`). LLVM would make its machine code twice.
//!
//! How such a file is written follows LLVM's own writer (llvm/lib/Bitcode/Writer/
//! BitcodeWriter.cpp and ValueEnumerator.cpp, Apache-2.0 with LLVM Exceptions,
//! THIRD_PARTY_NOTICES.md).
//!
//! What was private to the file and is defined in one part gets a hidden name that
//! the link can see: LLVM makes the same code for a call of it, and it is in no table
//! that another program reads. Such a name has a `#` for each `@`: to a linker of ELF
//! files `@@` ends the name and begins a version, so that "no @@iterator is false" and
//! "no @@iterator is false.check" were one function to it, and a test called itself.
//! And its numbers are others than the compiler's (names.zig).
//!
//! A part has the same bytes as the time before when nothing of its own changed, so
//! LLVM's work for it need not be done again: all numbers in it are its own, a function's
//! place follows from its name, and neither the names nor the widths of the fields say
//! anything of the rest of the program (bitstream.zig `written`).
//!
//! What the splitter does not know it refuses: a file that it accepts and splits
//! wrongly would be a program that is wrong. check.zig compares the parts with the
//! file again, and shares nothing with this one but the form in which it gets them.

const std = @import("std");
const bitstream = @import("bitstream.zig");
const records = @import("records.zig");
const naming = @import("names.zig");
const check = @import("check.zig");
const copied = @import("copied.zig");
const what_runs = @import("what_runs.zig");
const Reader = bitstream.Reader;
const Writer = bitstream.Writer;
const Allocator = std.mem.Allocator;

pub const magic = "BC\xC0\xDE";

/// Block and record numbers of LLVM's bitcode (llvm/Bitcode/LLVMBitCodes.h; std/zig/llvm/ir.zig).
pub const block = struct {
    /// Abbreviations for other blocks.
    pub const abbreviations = 0;
    pub const module = 8;
    /// The sets of attributes of functions, and those of one parameter each that they are
    /// made of.
    pub const lists = 9;
    pub const groups = 10;
    pub const constants = 11;
    pub const function = 12;
    pub const names_in_body = 14;
    pub const metadata = 15;
    pub const metadata_of_instructions = 16;
    pub const types = 17;
    /// The names of what a call can be told, of the kinds of metadata, and of the scopes of
    /// what is atomic: they name nothing of another table.
    pub const told = 21;
    pub const metadata_kinds = 22;
    /// The names, one after the other in one blob.
    pub const names = 23;
    pub const scopes = 26;
};
pub const module_code = struct {
    pub const version = 1;
    pub const triple = 2;
    pub const data_layout = 3;
    pub const assembly = 4;
    pub const section = 5;
    pub const variable = 7;
    pub const function = 8;
    /// COMDAT, which has a name in the table too.
    pub const sections_to_keep_one_of = 12;
    /// Where in the file a table of the functions' places begins.
    pub const function_places = 13;
    pub const alias = 14;
    pub const source = 16;
};
/// In the names of a body, one of a block.
const name_of_block = 2;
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
    /// Here for what it says: the link has it from elsewhere.
    pub const available_externally = 12;
};
pub const hidden = 1;
pub const dso_local = 1;

/// Where a value of a record stands after its code. The place and the length of its name are
/// the first two of each.
pub const type_field = 2;
pub const function_field = struct {
    pub const calling_convention = 3;
    pub const is_declaration = 4;
    pub const linkage = 5;
    pub const attributes = 6;
    pub const visibility = 9;
    pub const unnamed_address = 11;
    pub const values = [_]usize{ 12, 15, 16 };
    pub const preemption = 17;
    pub const count = 19;
};
pub const variable_field = struct {
    pub const constant = 3;
    /// The initial value's number and one more; 0 in a declaration.
    pub const value = 4;
    pub const linkage = 5;
    pub const visibility = 8;
    pub const thread_local = 9;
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
    /// A table that says where in the file something stands, one that is there twice, or one
    /// in another place than Zig has it.
    UnknownTable,
    /// A name with `#` for `@` is another one's.
    NameTaken,
    TooManyParts,
} || records.Error || Allocator.Error;

/// What a value number of the module's own records is: the first of all value
/// numbers, in the records' order.
const Named = struct {
    kind: enum { variable, function, alias },
    /// Where its record begins.
    at: usize,
    /// Which part defines it: `everywhere` (each that needs it), `nowhere` (a declaration in
    /// the file) or its number.
    part: u32,
    /// A variable's initial value, what an alias is another name of, and which body a function
    /// has.
    of: u64 = 0,
    calling_convention: u64 = 0,
    /// Where the record begins that says which metadata it has; 0 without one.
    attachment: usize = 0,
    /// Its name in the file's table of the names, and once that was read in the parts'.
    name: Place = .{},
    /// The file defines it, and nothing else knows it.
    private: bool = false,
    /// Its address means nothing. And it is a constant of which that is so.
    unnamed: bool = false,
    constant: bool = false,
    /// A private variable that no body writes and whose address nothing has: it is always what it is at
    /// first. LLVM sees that of a whole program. A switch that only a test turns on is one.
    unwritten: bool = false,
    /// LLVM may take its value for it: it is a constant, whatever its address means.
    fixed: bool = false,
};
/// Where some bytes are.
const Place = struct { at: u64 = 0, len: u64 = 0 };
pub const everywhere = std.math.maxInt(u32);
pub const nowhere = everywhere - 1;
/// It is like another, which is there for it.
const as_another = everywhere - 2;

/// What the parts that were made have in them.
pub const Counts = struct {
    functions: usize = 0,
    variables: usize = 0,
    aliases: usize = 0,
    /// Constants without a name: every part that needs one has its own.
    copied: usize = 0,
    /// Functions and variables that are like another, which is there for them.
    alike: usize = 0,
    /// Those that were private and are defined where the link sees them.
    made_visible: usize = 0,
    /// Bodies of functions of other parts, which LLVM copies into this one's.
    guests: usize = 0,
    /// Constants of other parts whose value a part has as well.
    guest_values: usize = 0,
    /// Functions that came to the first part for a variable that they name.
    with_variables: usize = 0,
    /// Functions of the first part that the others call by an entrance (`Splitter.entered`).
    entrances: usize = 0,
    /// Those that others have one of their own of (`Splitter.copies`), one for each.
    copies: usize = 0,
};

/// What a private name that the link sees has for an `@`.
pub const in_place_of_at = '#';

/// What the name of an entrance (`Splitter.entered`) has after that of its function.
pub const of_entrance = what_runs.of_entrance;

/// Each part, the name in them of each of the file's variables, functions and aliases, and
/// what is there for what.
pub const Parts = struct { parts: []check.Part, names: []const []const u8, alike: check.Alike, to_copy: []const bool, counts: Counts };

/// Splits `text` into `parts` parts, all at once.
pub fn split(arena: Allocator, text: []const u8, parts: u32) Error!Parts {
    return splitToCopy(arena, text, parts, &.{});
}

/// What the parts have of each other beside names.
pub const Choice = struct {
    /// The functions that the source says LLVM is to copy into each of their callers. A part has
    /// the body of each that it names.
    functions: []const copied.Declared = &.{},
    /// How many instructions any other function may have for the same. LLVM
    /// decides whether it copies those.
    small: usize = 0,
    /// Only of these of them, by their names without the compiler's numbers; null: of any.
    hot: ?*const std.StringHashMapUnmanaged(void) = null,
    /// How many words the value of a constant may take for each part that names it to have the value
    /// too. One part defines it all the same. A variable that nothing writes is a constant.
    constants: usize = 0,
    /// Whether one function is there for several that nothing tells apart (names.zig).
    one_for_alike: bool = true,
    /// Whether what one part alone uses stays private to it, as it is in the file.
    keeps_private: bool = false,
    /// Whether a part says how long an array is that another part defines. Without that it is declared as C declares one
    /// whose length another file knows, `[0 x T]`, and another length changes no part but the one that has it.
    lengths: bool = true,
    /// How many instructions a private function of the first part may have for each other part that calls
    /// it to have one of its own (`Splitter.copies`).
    copies: usize = 0,
    /// Whether a function whose users are all in one part goes there.
    follows: bool = false,
    /// How many instructions a function may have that is in the first part because one that is
    /// there names it, whoever else does, where `runs` says what is there.
    follows_what_runs: usize = std.math.maxInt(usize),
    /// The same for one that a function of the list itself calls with something of its own stack.
    follows_stack: usize = 0,
    /// The same for one that a function of the list itself names.
    follows_directly: usize = 0,
    /// What the names of the functions begin with that the file only declares and that LLVM gets beside the
    /// first part at the link: the engine adapter's own. The other parts call them by an entrance too
    /// (`Splitter.entered`). Null: there are none.
    linked: ?[]const u8 = null,
    /// Whether LLVM optimizes the release once, and no link puts its functions in the order of their use. Then it is
    /// told to make the entrances (`Splitter.entered`) small: the second time the counts say that nothing calls one.
    /// And what `runs` names stands in front of what came to the first part with it: the system reads a file in
    /// pieces of 64 KB, and keeps each that is touched.
    once: bool = false,
    /// What runs: these functions are together in the first part, and the others in the rest by
    /// what they are in. Null: all go by that.
    runs: ?*const what_runs.Runs = null,

    /// How a release goes to LLVM whose objects are kept from build to build, here and for others: LLVM optimizes each
    /// part once, by itself. It is a program for answers and not for speed (docs/building.md, "A build of kept parts"): what
    /// stands in more than one part is made again in each of them after a change, so little does. `functions`: those that the
    /// source says LLVM has to copy. Two that nothing tells apart are one, for a program that no profile is recorded of.
    pub fn ofKept(functions: []const copied.Declared) Choice {
        return .{ .functions = functions, .small = most_that_is_lent_to_kept, .constants = 512, .keeps_private = true, .lengths = false };
    }

    /// How a release goes to LLVM. In one part too, where nobody says what runs, all that is private
    /// stays so: LLVM leaves out what nothing uses, and changes how a function takes its arguments,
    /// only of what it knows to be private. `functions`: those that it copies.
    pub fn ofRelease(functions: []const copied.Declared, runs: ?*const what_runs.Runs, linked: ?[]const u8) Choice {
        const divided = runs != null;
        return .{
            .functions = functions,
            .runs = runs,
            .linked = linked,
            .one_for_alike = false,
            .keeps_private = true,
            .follows = divided,
            .follows_what_runs = most_that_follows,
            .follows_stack = most_that_gets_stack,
            .follows_directly = most_that_is_called,
            .copies = most_that_is_there_twice,
            // Every one, however large: LLVM asks a table of a hundred names for the length of one of them,
            // and a comparison with it is one of eight letters where that is known. With those of more
            // than 512 words of 32 bits the parts are a fiftieth larger.
            .constants = if (divided) std.math.maxInt(usize) else 0,
        };
    }
};

/// How many instructions a function may have for each part of such a release that calls it to have its body, and LLVM to
/// copy it there or not. Above that a call from one part to another stays a call, and a function that changes is in one
/// part alone.
const most_that_is_lent_to_kept = 12;

/// How many instructions a function may have to be with what runs because that calls it
/// (`Choice.follows_what_runs`). LLVM copies a small one into its caller, whose variables then stay
/// in registers; a large one that never runs is only in the way there. With all that nothing but
/// running code calls, however large, the first part was twice as large.
const most_that_follows = 35;

/// The same for one that only reads what it is given of the stack of a function that runs
/// (`Choice.follows_stack`). LLVM hands over the numbers themselves where it sees both sides of a call. Else
/// they are on the stack of who calls, which then has a guard to check, also when it does not call: the read
/// of an `id` took 8 % more instructions for a call that no page makes. Without a bound the first part was a
/// seventh larger, by decoders and sorts.
const most_that_gets_stack = 140;

/// The same for one that a function that ran names itself (`Choice.follows_directly`). It never ran while the
/// profile was recorded, and on another page it is the next that does. The first part is a twelfth larger
/// with them. What is larger still has work of its own beside which the call is nothing.
const most_that_is_called = 1000;

/// How many instructions a function of the first part may have for the parts that call it to have their own
/// (`Choice.copies`). Most of them LLVM copies into their callers anyhow, as it does where it sees the whole
/// program.
const most_that_is_there_twice = 45;

/// The same with the bodies of `functions` in each part that names them.
pub fn splitToCopy(arena: Allocator, text: []const u8, parts: u32, functions: []const copied.Declared) Error!Parts {
    var self: Splitter = try .init(arena, try bitstream.padded(arena, text), parts, .{ .functions = functions });
    const all = try arena.alloc(check.Part, parts);
    for (all, 0..) |*p, number| {
        const made = try self.part(@intCast(number));
        inline for (@typeInfo(check.Part).@"struct".field_names) |field| @field(p, field) = try arena.dupe(@typeInfo(@FieldType(check.Part, field)).pointer.child, @field(made, field));
    }
    return .{ .parts = all, .names = try self.namesOfAll(), .alike = self.alike, .to_copy = self.to_copy, .counts = self.counts };
}

/// A file for the same machine as `text` with nothing in it: what a program gets in the
/// place of a part that it is too small for.
pub fn nothing(arena: Allocator, text: []const u8) Error![]const u8 {
    if (!std.mem.startsWith(u8, text, magic) or text.len % 4 != 0) return error.Malformed;
    var reader: Reader = .{ .bytes = try bitstream.padded(arena, text), .at = 32 };
    var w: Writer = .{ .gpa = arena };
    var fields: std.ArrayList(u64) = .empty;
    try w.raw(magic);
    while (reader.at + 64 <= reader.end()) {
        if (reader.bits(2) != 1) return error.Malformed;
        const in = try enter(&reader);
        if (in.block == block.names) {
            try writeNames(&w, &.{});
        } else if (in.block != block.module) {
            try copyBlock(&w, &reader, 2, in);
        } else {
            const head = try enterBlock(&w, 2, in.block, in.width);
            var abbreviations: bitstream.Abbreviations = .{ .arena = arena };
            while (true) {
                if (reader.at >= in.end) return error.Malformed;
                const id = reader.bits(in.width);
                switch (id) {
                    0 => break,
                    1 => reader.at = (try enter(&reader)).end,
                    2 => try abbreviations.define(&reader),
                    else => {
                        try abbreviations.read(&reader, id, arena, &fields);
                        switch (fields.items[0]) {
                            module_code.version, module_code.triple, module_code.data_layout => try record(&w, in.width, fields.items),
                            else => {},
                        }
                    },
                }
            }
            try leaveBlock(&w, in.width, head);
        }
        reader.at = in.end;
    }
    return w.bytes.items;
}

/// A block whose head was read: its number, how many bits the numbers in it have, and where
/// its first and the first after it are.
pub const Entered = struct { block: u64, width: u7, at: usize, end: usize };

/// Reads the head of a block, whose number (1) was read.
pub fn enter(reader: *Reader) Error!Entered {
    const id = try reader.vbr(8);
    const width = try reader.vbr(4);
    reader.alignWord();
    const words = reader.bits(32);
    const end = reader.at + @as(usize, @intCast(words)) * 32;
    if (end > reader.end() or width < 2 or width > 32) return error.Malformed;
    return .{ .block = id, .width = @intCast(width), .at = reader.at, .end = end };
}

/// Whether a block whose end (0) was read ends where its head says: who has lost his way in it does
/// not come out there.
pub fn expectEnd(reader: *Reader, in: Entered) Error!void {
    reader.alignWord();
    if (reader.at != in.end) return error.Malformed;
}

/// Begins a block in one whose numbers have `outer` bits. Where its length goes, once it is
/// known.
pub fn enterBlock(w: *Writer, outer: u7, id: u64, width: u7) Allocator.Error!usize {
    try w.bits(1, outer);
    try w.vbr(id, 8);
    try w.vbr(width, 4);
    try w.alignWord();
    const head = w.bytes.items.len;
    try w.bits(0, 32);
    try w.alignWord();
    return head;
}

/// Ends such a block, whose length stands at `head`.
pub fn leaveBlock(w: *Writer, width: u7, head: usize) Allocator.Error!void {
    try w.bits(0, width);
    try w.alignWord();
    w.patchWord(head, @intCast((w.bytes.items.len - head - 4) / 4));
}

/// Writes a block as it is.
pub fn copyBlock(w: *Writer, reader: *const Reader, outer: u7, in: Entered) Allocator.Error!void {
    const head = try enterBlock(w, outer, in.block, in.width);
    try w.raw(reader.slice(in.at, in.end));
    w.patchWord(head, @intCast((in.end - in.at) / 32));
}

/// Writes a record without an abbreviation, its code first.
pub fn record(w: *Writer, width: u7, fields: []const u64) Allocator.Error!void {
    try w.bits(3, width);
    try w.vbr(fields[0], 6);
    try w.vbr(fields.len - 1, 6);
    for (fields[1..]) |value| try w.vbr(value, 6);
}

/// Writes the block of the names, one record with a blob, which stands in `names` one piece after
/// the other.
pub fn writeNames(w: *Writer, names: []const []const u8) Allocator.Error!void {
    const width = 3;
    const head = try enterBlock(w, 2, block.names, width);
    // An abbreviation of two operands: the record's code, which is written nowhere else,
    // and the blob.
    try w.bits(2, width);
    try w.vbr(2, 5);
    try w.bits(1, 1);
    try w.vbr(blob_code, 8);
    try w.bits(0, 1);
    try w.bits(5, 3);
    try w.bits(4, width);
    var length: usize = 0;
    for (names) |piece| length += piece.len;
    try w.vbr(length, 6);
    try w.alignWord();
    for (names) |piece| try w.raw(piece);
    try w.raw((&[_]u8{ 0, 0, 0 })[0 .. (4 - length % 4) % 4]);
    try leaveBlock(w, width, head);
}
const blob_code = 1;

/// The names in the block of their table, whose head was read.
pub fn blobOf(arena: Allocator, reader: *Reader, in: Entered) Error![]const u8 {
    var abbreviations: bitstream.Abbreviations = .{ .arena = arena };
    var fields: std.ArrayList(u64) = .empty;
    var found = false;
    while (true) {
        if (reader.at >= in.end) return error.Malformed;
        const id = reader.bits(in.width);
        switch (id) {
            0 => break,
            1 => return error.Malformed,
            2 => try abbreviations.define(reader),
            else => {
                try abbreviations.read(reader, id, arena, &fields);
                if (found or fields.items[0] != blob_code) return error.Malformed;
                found = true;
            },
        }
    }
    return if (found) reader.bytes[abbreviations.blob.from..abbreviations.blob.to] else error.Malformed;
}

/// Which entries of a table the part has, and their numbers there.
const Numbers = struct {
    /// The part's number of each of the file's; `none` where the part has it not.
    of: []u32 = &.{},
    /// The file's number of each of the part's.
    taken: std.ArrayList(u32) = .empty,

    const none = std.math.maxInt(u32);

    fn init(self: *Numbers, arena: Allocator, entries: usize) Error!void {
        if (entries >= none) return error.Malformed;
        self.of = try arena.alloc(u32, entries);
        @memset(self.of, none);
    }

    fn get(self: *const Numbers, id: u64) error{Malformed}!?u32 {
        if (id >= self.of.len) return error.Malformed;
        const number = self.of[@intCast(id)];
        return if (number == none) null else number;
    }

    fn take(self: *Numbers, arena: Allocator, id: u64) Allocator.Error!void {
        self.of[@intCast(id)] = self.count();
        try self.taken.append(arena, @intCast(id));
    }

    pub fn forget(self: *Numbers) void {
        for (self.taken.items) |id| self.of[id] = none;
        self.taken.clearRetainingCapacity();
    }

    fn count(self: *const Numbers) u32 {
        return @intCast(self.taken.items.len);
    }
};

/// A block of the file with a record for each entry of a table.
pub const Table = struct {
    /// Where the record of each entry begins; of a type with a name, the name's.
    at: std.ArrayList(usize) = .empty,
    in: ?Entered = null,
    abbreviations: bitstream.Abbreviations,
};

/// What is asked of a type when something of it is called.
const Type = struct {
    kind: enum { other, nothing, metadata, function } = .other,
    /// Whether a call makes a value, how many arguments it has, and which of them are
    /// metadata; null when none is.
    makes_value: bool = false,
    arguments: u32 = 0,
    metadata: ?[]const bool = null,
    /// Whether a call may have more arguments than those.
    takes_more: bool = false,
};

/// The body of a function, whose value number it has, and the part that it is in.
/// The body of a function. `size`: how many instructions it has (`Splitter.measure`).
pub const Body = struct { in: Entered, of: u32 = 0, part: u32 = 0, size: u32 = 0 };

/// What stands in the module, in its order.
const Piece = struct {
    what: enum { record, block, abbreviations, types, groups, lists, globals, constants, metadata, bodies },
    /// Where a record or a block begins that names nothing of another table.
    at: usize = 0,
};

/// An entry of a table, by the file's number.
const Reference = struct { kind: enum { type, group, list, value, metadata }, id: u64 };

/// One file, and each of its parts in turn: a file is some hundred megabytes, and only
/// one part is in memory beside it.
pub const Splitter = struct {
    arena: Allocator,
    reader: Reader,
    parts: u32,
    /// The part that is written, and its number. The next one takes its memory.
    out: Writer,
    number: u32 = 0,
    counts: Counts = .{},

    // The file.
    module: Entered = undefined,
    pieces: std.ArrayList(Piece) = .empty,
    /// The names of sections, by which the variables and functions count them.
    sections: std.ArrayList(usize) = .empty,
    types: Table,
    groups: Table,
    lists: Table,
    constants: Table,
    /// The metadata but for the texts among them, whose numbers come first.
    metadata: Table,
    texts: std.ArrayList(Place) = .empty,
    /// The abbreviation of the texts' record, and where the lists of metadata are that have a
    /// name, each after its name.
    texts_abbreviation: u64 = 0,
    named_metadata: std.ArrayList(usize) = .empty,
    /// The tuple of all variables of the unit, and for the metadata of a variable which it is.
    variables: ?u64 = null,
    variable_of: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    /// The abbreviations of the module's own records, of those of the bodies, and of the
    /// names, the metadata and what has which of them in the bodies.
    abbreviations: bitstream.Abbreviations,
    of_bodies: bitstream.Abbreviations,
    of_names: bitstream.Abbreviations,
    of_metadata: bitstream.Abbreviations,
    of_attachments: bitstream.Abbreviations,
    kinds: std.ArrayList(Type) = .empty,
    /// The type of each constant.
    typed: std.ArrayList(u32) = .empty,
    /// The module's variables, functions and aliases, by value number. The constants have
    /// the numbers after them.
    named: std.ArrayList(Named) = .empty,
    /// Their names, as the parts have them, and the texts of the program that say other numbers.
    names: ?naming.Names = null,
    /// Which entry of each table is in the parts for each: the first that says the same.
    alike: check.Alike = .{},
    /// Of each constant that the compiler gave a number, the function or variable that it was
    /// made for (names.zig, `findOwners`); any other value has none.
    owners: []const u32 = &.{},
    /// Which of the variables, functions and aliases the program uses; empty when that is all.
    living: []const bool = &.{},
    /// `Choice.one_for_alike`.
    one_for_alike: bool = true,
    /// `Choice.lengths`, and what each type is an array of, `nowhere` for any other.
    lengths: bool = true,
    arrays_of: std.ArrayList(u32) = .empty,
    /// The variables and aliases, by their names: so a part has them, and the functions, whatever
    /// the order was in which the compiler made them.
    order: []u32 = &.{},
    bodies: std.ArrayList(Body) = .empty,
    /// A constant that is, or is made of, the address of a block of a function: that
    /// function's number. Such a constant is right only where the function's body is.
    block_of: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    /// Which functions LLVM copies into each of their callers (copied.zig), by their numbers. A part
    /// has the body of each that it names, for that alone. Empty: none.
    to_copy: []bool = &.{},
    /// Of which functions each part that names them has the body: those, and the small ones
    /// (`Choice.small`). Empty: none.
    lent: []bool = &.{},
    /// In which part a private variable that changes is, where its users say it (`keepVariables`).
    homes: []u32 = &.{},
    /// These variables, and which functions name one.
    touches: []bool = &.{},
    /// Which variables and functions another part uses than the one that defines them. Empty:
    /// nobody asked, and any may be.
    visible: []bool = &.{},
    /// Which functions something has the address of, where the program does not only call them.
    given: []const bool = &.{},
    /// Which private functions of the first part other parts call, and which of those that LLVM gets beside it at
    /// the link (`Choice.linked`). Such a one is private to the first part, or to the link, so that
    /// LLVM sees every call of it: it hands over a number where the program says the address of one,
    /// and leaves out what nobody asks for. Were the link to see it, whoever calls it would have that
    /// number on its stack, and with it a guard of the stack: 1,322 of the 15,515 functions that run,
    /// and the reads of a page that take 40 instructions took 13 more (GitHub #2039). The others call
    /// its entrance, a function beside it that does nothing but call it. Empty: none.
    entered: []bool = &.{},
    /// Which private functions of the first part each other part that calls them has for itself: the small ones,
    /// that nothing has the address of. An entrance is a call of which LLVM knows nothing, not even that there is
    /// something at an address that it hands over: so a struct of four words stayed on the stack of who called
    /// (GitHub #2039). With these there is none, and the function in the first part has the callers that are there.
    /// Not one that touches a variable of the first part, nor one that calls what the first part alone does
    /// (`findCopies`). Empty: none.
    copies: []bool = &.{},
    /// Those of them that the file only declares, by their names.
    entered_at_link: []const u32 = &.{},

    // The part.
    mine: struct { types: Numbers = .{}, groups: Numbers = .{}, lists: Numbers = .{}, globals: Numbers = .{}, constants: Numbers = .{}, texts: Numbers = .{}, metadata: Numbers = .{} } = .{},
    /// Its names, and the texts of its metadata.
    text: std.ArrayList(u8) = .empty,
    together: std.ArrayList(u8) = .empty,
    /// The constants without a name that it has, whose values were not looked at yet.
    waiting: std.ArrayList(u32) = .empty,
    /// The functions of other parts that it has the bodies of, in the order of their records.
    guests: std.ArrayList(u32) = .empty,
    /// How many of these bodies were looked at for what they name.
    walked: usize = 0,
    /// Its functions that have an entrance. The records of those are after all others.
    entrances: std.ArrayList(u32) = .empty,
    /// `Choice.once`, and then which functions `Choice.runs` names.
    once: bool = false,
    in_front: []const bool = &.{},
    stack: std.ArrayList(Reference) = .empty,

    /// A record of the module or of a body, and one of a table that it names.
    fields: std.ArrayList(u64) = .empty,
    entry: std.ArrayList(u64) = .empty,

    /// `text`: the file and `bitstream.padding` zeros after it.
    pub fn init(arena: Allocator, text: []const u8, parts: u32, choice: Choice) Error!Splitter {
        if (parts == 0 or parts > 1024) return error.TooManyParts;
        const none: bitstream.Abbreviations = .{ .arena = arena };
        const table: Table = .{ .abbreviations = none };
        var self: Splitter = .{
            .arena = arena,
            .reader = .{ .bytes = text },
            .parts = parts,
            .out = .{ .gpa = arena },
            .types = table,
            .groups = table,
            .lists = table,
            .constants = table,
            .metadata = table,
            .abbreviations = none,
            .of_bodies = none,
            .of_names = none,
            .of_metadata = none,
            .of_attachments = none,
            .one_for_alike = choice.one_for_alike,
            .once = choice.once,
            .lengths = choice.lengths,
        };
        const length = text.len - bitstream.padding;
        if (!std.mem.startsWith(u8, text[0..length], magic) or length % 4 != 0) return error.Malformed;
        self.reader.at = 32;
        var met = false;
        // The file's own level: the module, and after it the table of the names.
        while (self.reader.at + 64 <= self.reader.end()) {
            if (self.reader.bits(2) != 1) return error.Malformed;
            const inner = try enter(&self.reader);
            if (inner.block == block.module) {
                if (met) return error.UnknownTable;
                met = true;
                self.module = inner;
                try self.learn();
            } else if (inner.block == block.names) {
                if (!met or self.names != null) return error.UnknownTable;
                const names = try blobOf(arena, &self.reader, inner);
                try self.pair();
                if (choice.functions.len > 0) try self.findToCopy(names, choice.functions);
                self.names = try naming.make(&self, names);
            }
            self.reader.at = inner.end;
        }
        if (self.reader.at != self.reader.end() or !met) return error.Malformed;
        if (self.names == null) return error.UnknownTable;
        try self.dealFunctions(choice.runs);
        try self.arrange();
        try self.readyForParts();
        if (choice.small > 0 or (choice.runs != null and self.parts > 1)) try self.measure();
        if (choice.follows) try self.follow(choice.runs != null, choice.follows_what_runs, choice.follows_stack, choice.follows_directly);
        if (choice.constants > 0) try self.findUnwritten();
        if (choice.runs != null and self.parts > 1) try self.keepVariables();
        try self.deal();
        try self.lend(choice);
        if (choice.runs != null and self.parts > 1) try self.bringConstants();
        if (choice.keeps_private) try self.see();
        if (choice.runs != null and self.parts > 1 and choice.copies > 0) {
            try self.findCopies(choice);
            if (choice.keeps_private) try self.see();
        }
        if (choice.keeps_private and choice.runs != null and self.parts > 1) try self.findEntered(choice.linked);
        return self;
    }

    /// Another that makes parts of the same file, beside this one in another thread: it reads what
    /// this one has learnt, and has all that a part is made with for itself.
    pub fn beside(self: *const Splitter, arena: Allocator) Error!Splitter {
        var other = self.*;
        other.arena = arena;
        other.out = .{ .gpa = arena };
        other.counts = .{};
        other.text = .empty;
        other.together = .empty;
        other.waiting = .empty;
        other.guests = .empty;
        other.entrances = .empty;
        other.stack = .empty;
        other.fields = .empty;
        other.entry = .empty;
        try other.readyForParts();
        return other;
    }

    fn readyForParts(self: *Splitter) Error!void {
        self.mine = .{};
        // The second half: an array of each, without a length (`withoutLength`).
        try self.mine.types.init(self.arena, 2 * self.types.at.items.len);
        try self.mine.groups.init(self.arena, self.groups.at.items.len);
        try self.mine.lists.init(self.arena, self.lists.at.items.len);
        try self.mine.globals.init(self.arena, self.named.items.len);
        try self.mine.constants.init(self.arena, self.constants.at.items.len);
        try self.mine.texts.init(self.arena, self.texts.items.len);
        try self.mine.metadata.init(self.arena, self.metadata.at.items.len);
    }

    /// Part `number`, until the next one is made.
    pub fn part(self: *Splitter, number: u32) Error!check.Part {
        self.number = number;
        self.forget();
        try self.gather();
        const w = &self.out;
        w.bytes.clearRetainingCapacity();
        try w.raw(magic);
        self.reader.at = 32;
        while (self.reader.at + 64 <= self.reader.end()) {
            const start = self.reader.at;
            self.reader.at += 2;
            const inner = try enter(&self.reader);
            switch (inner.block) {
                block.module => try self.writeModule(),
                block.names => try writeNames(w, &.{self.text.items}),
                else => try w.raw(self.reader.slice(start, inner.end)),
            }
            self.reader.at = inner.end;
        }
        return .{
            .text = w.bytes.items,
            .types = self.mine.types.taken.items,
            .groups = self.mine.groups.taken.items,
            .lists = self.mine.lists.taken.items,
            .globals = self.mine.globals.taken.items,
            .entrances = self.entrances.items,
            .constants = self.mine.constants.taken.items,
            .texts = self.mine.texts.taken.items,
            .metadata = self.mine.metadata.taken.items,
        };
    }

    /// Forgets the part that was made last.
    pub fn forget(self: *Splitter) void {
        inline for (@typeInfo(@TypeOf(self.mine)).@"struct".field_names) |table| @field(self.mine, table).forget();
        self.text.clearRetainingCapacity();
        self.waiting.clearRetainingCapacity();
        self.guests.clearRetainingCapacity();
        self.walked = 0;
        self.entrances.clearRetainingCapacity();
    }

    /// The names of the file's variables, functions and aliases in the parts.
    pub fn namesOfAll(self: *const Splitter) Allocator.Error![]const []const u8 {
        const all = try self.arena.alloc([]const u8, self.named.items.len);
        for (all, 0..) |*name, value| name.* = self.nameOf(value);
        return all;
    }

    /// The names of the functions that the program has bodies of.
    pub fn namesOfBodies(self: *const Splitter, arena: Allocator) Allocator.Error![]const []const u8 {
        var names: std.ArrayList([]const u8) = .empty;
        for (self.bodies.items) |b| if (self.lives(b.of)) try names.append(arena, self.nameOf(b.of));
        return names.items;
    }

    pub fn lives(self: *const Splitter, value: usize) bool {
        return self.living.len == 0 or self.living[value];
    }

    fn arrange(self: *Splitter) Error!void {
        const named = self.named.items;
        std.mem.sortUnstable(Body, self.bodies.items, self, struct {
            fn before(of: *const Splitter, a: Body, b: Body) bool {
                if (of.in_front.len > 0 and of.in_front[a.of] != of.in_front[b.of]) return of.in_front[a.of];
                return switch (std.mem.order(u8, of.nameOf(a.of), of.nameOf(b.of))) {
                    .lt => true,
                    .gt => false,
                    .eq => a.of < b.of,
                };
            }
        }.before);
        for (self.bodies.items, 0..) |b, i| named[b.of].of = i;
        var order: std.ArrayList(u32) = .empty;
        for (named, 0..) |n, value| if (n.kind != .function) try order.append(self.arena, @intCast(value));
        std.mem.sortUnstable(u32, order.items, self, struct {
            fn before(of: *const Splitter, a: u32, b: u32) bool {
                return switch (std.mem.order(u8, of.nameOf(a), of.nameOf(b))) {
                    .lt => true,
                    .gt => false,
                    .eq => a < b,
                };
            }
        }.before);
        self.order = order.items;
    }

    pub fn nameOf(self: *const Splitter, value: usize) []const u8 {
        const name = self.named.items[value].name;
        return self.names.?.text[@intCast(name.at)..][0..@intCast(name.len)];
    }

    // ---- What the file has ----

    /// The walk over the module: where the entries of its tables are. The bodies are only
    /// counted.
    fn learn(self: *Splitter) Error!void {
        const in = self.module;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const start = self.reader.at;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => return,
                1 => {
                    const inner = try enter(&self.reader);
                    // A table is read before the first body that uses it.
                    if (inner.block != block.function and self.bodies.items.len > 0) return error.UnknownTable;
                    switch (inner.block) {
                        block.types => try self.learnTypes(inner),
                        block.groups => try self.learnGroups(inner),
                        block.lists => {
                            try self.begin(&self.lists, inner, .lists);
                            while (try self.nextOf(&self.lists)) |next| try self.lists.at.append(self.arena, next[0]);
                        },
                        block.constants => try self.learnConstants(inner),
                        block.metadata => try self.learnMetadata(inner),
                        block.told, block.metadata_kinds, block.scopes => try self.pieces.append(self.arena, .{ .what = .block, .at = start }),
                        block.abbreviations => {
                            try self.learnAbbreviations(inner);
                            try self.pieces.append(self.arena, .{ .what = .abbreviations });
                        },
                        block.function => {
                            if (self.bodies.items.len == 0) try self.pieces.append(self.arena, .{ .what = .bodies });
                            try self.bodies.append(self.arena, .{ .in = inner });
                        },
                        else => return error.UnknownTable,
                    }
                    self.reader.at = inner.end;
                },
                2 => try self.abbreviations.define(&self.reader),
                else => {
                    try self.abbreviations.read(&self.reader, id, self.arena, &self.fields);
                    switch (self.fields.items[0]) {
                        module_code.function, module_code.variable, module_code.alias => try self.learnNamed(start),
                        module_code.section => try self.sections.append(self.arena, start),
                        module_code.version, module_code.triple, module_code.data_layout, module_code.assembly => {
                            try self.pieces.append(self.arena, .{ .what = .record, .at = start });
                        },
                        // What the file is called: another program has the same part.
                        module_code.source => {},
                        else => return error.UnknownTable,
                    }
                },
            }
        }
    }

    /// The record in `fields`, of a function, a variable or an alias.
    fn learnNamed(self: *Splitter, start: usize) Error!void {
        // Their numbers come before those of the constants.
        if (self.constants.in != null) return error.UnknownTable;
        if (self.named.items.len == 0) try self.pieces.append(self.arena, .{ .what = .globals });
        const values = self.fields.items[1..];
        const count: usize, const link: usize, const kind: @FieldType(Named, "kind") = switch (self.fields.items[0]) {
            module_code.function => .{ function_field.count, function_field.linkage, .function },
            module_code.variable => .{ variable_field.count, variable_field.linkage, .variable },
            else => .{ alias_field.count, alias_field.linkage, .alias },
        };
        if (values.len != count) return error.Malformed;
        // Data before a function, and who takes what it throws: they would need the part's numbers.
        if (kind == .function) for (function_field.values) |i| if (values[i] != 0) return error.UnknownRecord;
        const defined = switch (kind) {
            .function => values[function_field.is_declaration] == 0,
            .variable => values[variable_field.value] != 0,
            .alias => true,
        };
        try self.named.append(self.arena, .{
            .kind = kind,
            .at = start,
            // Which one, once all of them are known.
            .part = if (defined) everywhere else nowhere,
            .of = switch (kind) {
                .function => 0,
                .variable => values[variable_field.value] -| 1,
                .alias => values[alias_field.named],
            },
            .calling_convention = if (kind == .function) values[function_field.calling_convention] else 0,
            .name = .{ .at = values[0], .len = values[1] },
            .private = defined and kind != .alias and (values[link] == linkage.internal or values[link] == linkage.private),
            .unnamed = switch (kind) {
                .function => values[function_field.unnamed_address] != 0,
                .variable => values[variable_field.unnamed_address] != 0,
                .alias => false,
            },
            .constant = kind == .variable and values[variable_field.constant] & 1 == 1 and values[variable_field.unnamed_address] != 0,
            .fixed = kind == .variable and values[variable_field.constant] & 1 == 1,
        });
    }

    /// Begins to read the block of a table, which the file has once.
    fn begin(self: *Splitter, table: *Table, in: Entered, what: @FieldType(Piece, "what")) Error!void {
        if (table.in != null) return error.UnknownTable;
        table.in = in;
        try self.pieces.append(self.arena, .{ .what = what });
    }

    /// Passes over the next record of `table`. Where it begins, and its code; null at the end.
    fn nextOf(self: *Splitter, table: *Table) Error!?struct { usize, u64 } {
        const in = table.in.?;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const start = self.reader.at;
            const id = self.reader.bits(in.width);
            switch (id) {
                0 => return null,
                1 => return error.UnknownTable,
                2 => try table.abbreviations.define(&self.reader),
                else => return .{ start, try table.abbreviations.pass(&self.reader, id) },
            }
        }
    }

    /// The record at `at` of a table that is being learnt.
    pub fn again(self: *Splitter, table: *Table, at: usize) Error![]u64 {
        const here = self.reader.at;
        defer self.reader.at = here;
        self.reader.at = at;
        try table.abbreviations.read(&self.reader, self.reader.bits(table.in.?.width), self.arena, &self.entry);
        return self.entry.items;
    }

    fn learnTypes(self: *Splitter, in: Entered) Error!void {
        const code = records.type_code;
        try self.begin(&self.types, in, .types);
        var name: ?usize = null;
        while (try self.nextOf(&self.types)) |next| {
            const at, const of = next;
            if (of == code.count) continue;
            if (of == code.structure_name) {
                if (name != null) return error.Malformed;
                name = at;
                continue;
            }
            try self.types.at.append(self.arena, name orelse at);
            name = null;
            try self.arrays_of.append(self.arena, if (of == code.array) std.math.cast(u32, (try self.again(&self.types, at))[2]) orelse return error.Malformed else nowhere);
            try self.kinds.append(self.arena, switch (of) {
                code.nothing => .{ .kind = .nothing },
                code.metadata => .{ .kind = .metadata },
                code.function => try self.learnFunctionType(try self.again(&self.types, at)),
                else => .{},
            });
        }
        if (name != null) return error.Malformed;
    }

    fn learnFunctionType(self: *Splitter, values: []const u64) Error!Type {
        if (values.len < 3) return error.Malformed;
        const result = values[2];
        const arguments = values[3..];
        // What it is made of stands before it.
        const known = self.kinds.items;
        if (result >= known.len) return error.UnknownTable;
        var metadata: ?[]bool = null;
        for (arguments, 0..) |of, i| {
            if (of >= known.len) return error.UnknownTable;
            if (known[@intCast(of)].kind != .metadata) continue;
            if (metadata == null) {
                metadata = try self.arena.alloc(bool, arguments.len);
                @memset(metadata.?, false);
            }
            metadata.?[i] = true;
        }
        return .{ .kind = .function, .makes_value = known[@intCast(result)].kind != .nothing, .arguments = @intCast(arguments.len), .metadata = metadata, .takes_more = values[1] != 0 };
    }

    fn learnGroups(self: *Splitter, in: Entered) Error!void {
        try self.begin(&self.groups, in, .groups);
        while (try self.nextOf(&self.groups)) |next| {
            // A set is named by the number in its record: Zig counts them.
            const values = try self.again(&self.groups, next[0]);
            if (values.len < 2 or values[1] != self.groups.at.items.len) return error.UnknownTable;
            try self.groups.at.append(self.arena, next[0]);
        }
    }

    fn learnConstants(self: *Splitter, in: Entered) Error!void {
        const code = records.constant_code;
        try self.begin(&self.constants, in, .constants);
        const first = self.named.items.len;
        var type_of: ?u32 = null;
        var made: std.ArrayList(u32) = .empty;
        while (try self.nextOf(&self.constants)) |next| {
            const at, const of = next;
            const index: u32 = @intCast(self.constants.at.items.len);
            switch (of) {
                code.set_type => {
                    const values = try self.again(&self.constants, at);
                    if (values.len != 2 or values[1] >= self.kinds.items.len) return error.Malformed;
                    type_of = @intCast(values[1]);
                    continue;
                },
                code.block_address => {
                    const values = try self.again(&self.constants, at);
                    if (values.len < 3) return error.Malformed;
                    try self.block_of.put(self.arena, first + index, values[2]);
                },
                code.aggregate, code.cast => try made.append(self.arena, index),
                else => {},
            }
            try self.constants.at.append(self.arena, at);
            try self.typed.append(self.arena, type_of orelse return error.Malformed);
        }
        // What is made of such a constant names the block too, until nothing changes.
        var changed = self.block_of.count() > 0;
        while (changed) {
            changed = false;
            for (made.items) |index| {
                if (self.block_of.contains(first + index)) continue;
                try self.read(&self.constants, index);
                const values = self.entry.items;
                const names = if (values[0] == code.aggregate) values[1..] else if (values.len > 3) values[3..4] else return error.Malformed;
                for (names) |value| if (self.block_of.get(value)) |function| {
                    try self.block_of.put(self.arena, first + index, function);
                    changed = true;
                    break;
                };
            }
        }
    }

    fn learnMetadata(self: *Splitter, in: Entered) Error!void {
        const code = records.metadata_code;
        try self.begin(&self.metadata, in, .metadata);
        var unit: ?u64 = null;
        while (try self.nextOf(&self.metadata)) |next| {
            const at, const of = next;
            switch (of) {
                code.strings => {
                    if (self.texts.items.len > 0 or self.metadata.at.items.len > 0) return error.UnknownTable;
                    var reader: Reader = .{ .bytes = self.reader.bytes, .at = at };
                    self.texts_abbreviation = reader.bits(in.width);
                    try self.learnTexts(try self.again(&self.metadata, at), self.metadata.abbreviations.blob);
                },
                code.name, code.named => try self.named_metadata.append(self.arena, at),
                code.of_global => {
                    const values = try self.again(&self.metadata, at);
                    if (values.len < 2 or values[1] >= self.named.items.len) return error.Malformed;
                    self.named.items[@intCast(values[1])].attachment = at;
                    // Zig gives each one thing: what is known of it for a debugger.
                    if (values.len != 4) return error.UnknownTable;
                    try self.variable_of.put(self.arena, values[3], @intCast(values[1]));
                },
                else => {
                    if (of == code.unit) {
                        const values = try self.again(&self.metadata, at);
                        if (unit != null or values.len <= records.unit_field.variables) return error.UnknownTable;
                        unit = values[records.unit_field.variables];
                    }
                    try self.metadata.at.append(self.arena, at);
                },
            }
        }
        if (unit) |list| self.variables = std.math.sub(u64, list, 1) catch null;
    }

    /// Where each of the texts in the metadata is: in `blob` their lengths come first, in pieces
    /// of six bits.
    fn learnTexts(self: *Splitter, values: []const u64, blob: @FieldType(bitstream.Abbreviations, "blob")) Error!void {
        if (values.len != 3 or values[2] > blob.to - blob.from) return error.Malformed;
        var lengths: Reader = .{ .bytes = self.reader.bytes, .at = blob.from * 8 };
        var at = blob.from + @as(usize, @intCast(values[2]));
        while (self.texts.items.len < values[1]) {
            const length = try lengths.vbr(6);
            if (length > blob.to - at or lengths.at > blob.to * 8) return error.Malformed;
            try self.texts.append(self.arena, .{ .at = at, .len = length });
            at += @intCast(length);
        }
    }

    /// The block with the abbreviations of the blocks inside a body.
    fn learnAbbreviations(self: *Splitter, in: Entered) Error!void {
        var of: ?*bitstream.Abbreviations = null;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            switch (self.reader.bits(in.width)) {
                0 => return,
                2 => try (of orelse return error.Malformed).define(&self.reader),
                // Which block those after it are for.
                3 => {
                    if (try self.reader.vbr(6) != 1 or try self.reader.vbr(6) != 1) return error.UnknownTable;
                    const id = try self.reader.vbr(6);
                    of = for (self.inBodies()) |each| {
                        if (each[0] == id) break each[1];
                    } else return error.UnknownTable;
                },
                else => return error.UnknownTable,
            }
        }
    }

    /// The blocks whose abbreviations stand before all bodies.
    pub fn inBodies(self: *Splitter) [4]struct { u64, *bitstream.Abbreviations } {
        return .{ .{ block.function, &self.of_bodies }, .{ block.names_in_body, &self.of_names }, .{ block.metadata, &self.of_metadata }, .{ block.metadata_of_instructions, &self.of_attachments } };
    }

    /// The bodies stand in the order of the functions that are defined. And what a variable is at first, or an alias names, is
    /// a value of the file.
    fn pair(self: *Splitter) Error!void {
        const values = self.named.items.len + self.constants.at.items.len;
        for (self.named.items) |n| if (n.kind != .function and n.part != nowhere and n.of >= values) return error.Malformed;
        var body: usize = 0;
        for (self.named.items, 0..) |*n, value| if (n.kind == .function and n.part != nowhere) {
            if (body >= self.bodies.items.len) return error.Malformed;
            self.bodies.items[body].of = @intCast(value);
            n.of = body;
            body += 1;
        };
        if (body != self.bodies.items.len) return error.Malformed;
    }

    /// Which of the functions are among `functions`. `names`: the file's.
    fn findToCopy(self: *Splitter, names: []const u8, functions: []const copied.Declared) Error!void {
        const set: copied.Set = try .of(self.arena, functions);
        self.to_copy = try self.arena.alloc(bool, self.named.items.len);
        for (self.to_copy, self.named.items) |*is, n| {
            if (n.name.at > names.len or n.name.len > names.len - n.name.at) return error.Malformed;
            is.* = n.kind == .function and n.private and set.has(names[@intCast(n.name.at)..][0..@intCast(n.name.len)]);
        }
        // A table of the addresses of its blocks is there once, and it with that.
        var owners = self.block_of.valueIterator();
        while (owners.next()) |owner| {
            if (owner.* >= self.to_copy.len) return error.Malformed;
            self.to_copy[@intCast(owner.*)] = false;
        }
    }

    /// How many instructions each body has, without what is there for a debugger (plain_body.zig). In a file with debug information a
    /// half of a body is that: measured in bits, a program without it had other functions in its first part
    /// than the one that the counted profile was recorded of, and a quarter of the counts were lost.
    fn measure(self: *Splitter) Error!void {
        for (self.bodies.items) |*b| {
            self.reader.at = b.in.at;
            while (true) {
                if (self.reader.at >= b.in.end) return error.Malformed;
                const id = self.reader.bits(b.in.width);
                if (id == 0) break;
                if (id == 1) {
                    self.reader.at = (try enter(&self.reader)).end;
                    continue;
                }
                const at = self.reader.at;
                const code = try self.of_bodies.pass(&self.reader, id);
                if (records.isLocation(code) or code == records.body_code.blocks) continue;
                if (records.mayBeOfDebugger(code)) {
                    const end = self.reader.at;
                    self.reader.at = at;
                    try self.of_bodies.read(&self.reader, id, self.arena, &self.fields);
                    self.reader.at = end;
                    // What a variable of the source is; and the end of a block and a value that are there for a copied
                    // function alone (plain_body.zig).
                    if ((try self.madeBy(self.fields.items)).metadata != null or records.isJump(self.fields.items) or records.isAnother(self.fields.items)) continue;
                }
                b.size += 1;
            }
        }
    }

    /// Which functions each part that names them has the bodies of.
    fn lend(self: *Splitter, choice: Choice) Error!void {
        if (choice.small == 0 and choice.constants == 0) {
            self.lent = self.to_copy;
            return;
        }
        self.lent = try self.arena.alloc(bool, self.named.items.len);
        for (self.lent, 0..) |*is, value| is.* = self.to_copy.len > 0 and self.to_copy[value];
        const values = self.constants.at.items;
        for (self.named.items, self.lent) |n, *is| if (n.kind == .variable and (n.fixed or n.unwritten) and n.private and n.part < self.parts and !self.block_of.contains(n.of)) {
            const i = std.math.sub(u64, n.of, self.named.items.len) catch continue;
            is.* = i + 1 < values.len and values[@intCast(i + 1)] - values[@intCast(i)] <= choice.constants *| 32;
        };
        // The variables that a function names would be in both parts with it.
        if (choice.small > 0) for (self.bodies.items) |b| if (self.named.items[b.of].private and b.size <= choice.small and !(self.touches.len > 0 and self.touches[b.of])) {
            const hot = choice.hot orelse {
                self.lent[b.of] = true;
                continue;
            };
            self.lent[b.of] = self.lent[b.of] or hot.contains(try what_runs.withoutNumbers(self.arena, self.nameOf(b.of)));
        };
        var owners = self.block_of.valueIterator();
        while (owners.next()) |owner| if (owner.* < self.lent.len) {
            self.lent[@intCast(owner.*)] = false;
        };
    }

    /// Finds the variables of `Named.unwritten`: every body that names one loads it.
    fn findUnwritten(self: *Splitter) Error!void {
        const named = self.named.items;
        const firsts = self.alike.values;
        const other = try self.arena.alloc(bool, named.len);
        for (other, named) |*is, n| is.* = n.kind != .variable or !n.private or n.constant or n.name.len == 0;
        // Whose address is in a constant, or in what something is at first. One that is a place in a
        // variable is as the variable is where it is named.
        const places = try self.arena.alloc(u64, self.constants.at.items.len);
        @memset(places, Marks.no_place);
        var marks: Marks = .{ .other = other, .firsts = firsts, .places = places };
        for ([_]bool{ true, false }) |of_places| for (places, 0..) |*place, i| {
            self.reader.at = self.constants.at.items[i];
            if (!records.isOfOthers(try self.constants.abbreviations.code(self.reader, self.constants.in.?.width))) continue;
            try self.read(&self.constants, i);
            const in = records.addressIn(self.entry.items);
            if (of_places) place.* = in orelse continue else if (in == null) try records.ofConstant(self.entry.items, &marks);
        };
        for (named) |*n| if (n.kind != .function) try marks.one(.value, &n.of);
        for (self.bodies.items) |b| {
            if (!self.lives(b.of) or firsts[b.of] != b.of) continue;
            const kind = try self.typeOfFunction(b.of);
            marks.next = self.firstOfBody() + kind.arguments;
            self.reader.at = b.in.at;
            while (true) {
                if (self.reader.at >= b.in.end) return error.Malformed;
                const id = self.reader.bits(b.in.width);
                if (id == 0) break;
                if (id == 1) {
                    self.reader.at = (try enter(&self.reader)).end;
                    continue;
                }
                try self.of_bodies.read(&self.reader, id, self.arena, &self.fields);
                const here = self.reader.at;
                const values = self.fields.items;
                const made = try self.madeBy(values);
                if (!records.isLoad(values[0])) try records.ofBody(values, made.metadata, &marks);
                marks.next += @intFromBool(made.a_value);
                self.reader.at = here;
            }
        }
        for (named, other) |*n, is| if (!is) {
            try self.readAt(n.at);
            // Each thread has its own of some, and those are no constants to LLVM.
            n.unwritten = self.fields.items[1 + variable_field.thread_local] == 0;
        };
    }

    /// For records.zig: which of the module's variables something names.
    const Marks = struct {
        other: []bool,
        firsts: []const u32,
        /// In what each constant is a place.
        places: []const u64,
        next: u32 = 0,

        const no_place = std.math.maxInt(u64);

        pub fn one(self: *Marks, kind: records.Kind, number: *u64) Error!void {
            const id = switch (kind) {
                .value => number.*,
                .back => self.next -% (std.math.cast(u32, number.*) orelse return error.Malformed),
                .back_signed => if (number.* & 1 == 0) self.next -% (std.math.cast(u32, number.* >> 1) orelse return error.Malformed) else return,
                else => return,
            };
            var of: u64 = id;
            for (0..deepest) |_| {
                if (of < self.other.len) {
                    self.other[self.firsts[@intCast(of)]] = true;
                    return;
                }
                if (of - self.other.len >= self.places.len) return;
                of = self.places[@intCast(of - self.other.len)];
                if (of == no_place) return;
            }
            return error.Malformed;
        }
    };

    /// Puts each constant whose value the first part would have from another one into the first part, which the
    /// others then have it from. LLVM leaves a value that is only lent out at the end of its optimization, and some of
    /// what it does with one comes later: with the letters of a text that something is compared with, when it makes
    /// the machine code. An insertion of a node had five such loads more, and each comparison of a name one or
    /// two (GitHub #2039).
    fn bringConstants(self: *Splitter) Error!void {
        self.number = 0;
        self.forget();
        try self.gather();
        for (self.mine.globals.taken.items) |value| {
            const n = &self.named.items[value];
            if (n.kind == .variable and self.isGuest(value)) n.part = 0;
        }
        self.forget();
    }

    /// Goes through all parts once, for what each has of the others.
    fn see(self: *Splitter) Error!void {
        self.visible = try self.arena.alloc(bool, self.named.items.len);
        @memset(self.visible, false);
        for (0..self.parts) |number| {
            self.number = @intCast(number);
            self.forget();
            try self.gather();
            // What the file only declares is asked for here by the other parts alone.
            for (self.mine.globals.taken.items) |value| if (self.named.items[value].part != self.number and !(number == 0 and self.named.items[value].part == nowhere)) {
                self.visible[value] = !self.isCopied(value);
            };
        }
    }

    /// Finds the functions of `copies`, once `see` has said what the parts have of each other without them. A copy
    /// calls what its function calls, and that may be a large one that nothing else outside the first part does:
    /// with an entrance it has two callers, and LLVM no longer copies it into the one that it had in the whole
    /// program. With such ones 2,028 functions had an entrance for the copies alone, the tokenizer's of a style
    /// sheet and the dispatch of an event among them, and those rows took 6 % and 1 % more instructions
    /// (GitHub #2039). So a function that calls one has an entrance itself.
    fn findCopies(self: *Splitter, choice: Choice) Error!void {
        const named = self.named.items;
        const copies = try self.arena.alloc(bool, named.len);
        @memset(copies, false);
        for (self.bodies.items) |b| {
            if (b.part != 0 or b.size > choice.copies) continue;
            // One that is lent already is copied into whoever calls it.
            if (named[b.of].private and !self.given[b.of] and !self.lent[b.of] and !(self.touches.len > 0 and self.touches[b.of])) copies[b.of] = true;
        }
        var owners = self.block_of.valueIterator();
        while (owners.next()) |owner| if (owner.* < copies.len) {
            copies[@intCast(owner.*)] = false;
        };
        // What each of them brings with it that only the first part has so far.
        const Brings = struct { of: u32, end: usize };
        var small: std.ArrayList(Brings) = .empty;
        var brings: std.ArrayList(u32) = .empty;
        self.number = nowhere;
        for (self.bodies.items) |b| if (copies[b.of]) {
            self.forget();
            try self.walk(b, false);
            _ = try self.takeWhatIsLent();
            for (self.mine.globals.taken.items) |value| {
                const n = named[value];
                if (n.kind != .function or value == b.of or self.isVisible(value) or self.lent[value]) continue;
                const counts = if (n.part == nowhere) choice.linked != null and std.mem.startsWith(u8, self.nameOf(value), choice.linked.?) else n.private;
                if (counts) try brings.append(self.arena, value);
            }
            try small.append(self.arena, .{ .of = b.of, .end = brings.items.len });
        };
        self.forget();
        var more = true;
        while (more) {
            more = false;
            var from: usize = 0;
            for (small.items) |s| {
                for (brings.items[from..s.end]) |value| if (copies[s.of] and !copies[value]) {
                    copies[s.of] = false;
                    more = true;
                };
                from = s.end;
            }
        }
        for (copies, self.lent) |is, *lent| lent.* = lent.* or is;
        self.copies = copies;
    }

    fn isCopied(self: *const Splitter, value: usize) bool {
        return self.copies.len > 0 and self.copies[value];
    }

    /// Finds the functions of `entered`. One whose address something has is the same one for all.
    fn findEntered(self: *Splitter, linked: ?[]const u8) Error!void {
        const entered = try self.arena.alloc(bool, self.named.items.len);
        var at_link: std.ArrayList(u32) = .empty;
        for (entered, self.named.items, 0..) |*is, n, value| {
            is.* = n.kind == .function and self.visible[value] and !self.given[value] and self.lives(value) and self.alike.values[value] == value;
            if (!is.* or (n.private and n.part == 0)) continue;
            is.* = n.part == nowhere and linked != null and std.mem.startsWith(u8, self.nameOf(value), linked.?) and !(try self.typeOfFunction(value)).takes_more;
            // Only one that is known to be there: a weak one may be nowhere.
            if (is.* and self.fields.items[1 + function_field.linkage] != linkage.external) is.* = false;
            if (is.*) try at_link.append(self.arena, @intCast(value));
        }
        std.mem.sortUnstable(u32, at_link.items, self, struct {
            fn before(of: *const Splitter, a: u32, b: u32) bool {
                return std.mem.lessThan(u8, of.nameOf(a), of.nameOf(b));
            }
        }.before);
        self.entered = entered;
        self.entered_at_link = at_link.items;
    }

    fn isEntered(self: *const Splitter, value: usize) bool {
        return self.entered.len > 0 and self.entered[value];
    }

    /// What the part has after the name of a value: where it calls an entrance, that is what it names.
    fn endOfName(self: *const Splitter, value: usize) []const u8 {
        return if (self.isEntered(value) and self.number != 0) of_entrance else "";
    }

    /// How many variables, functions and aliases the part has records of.
    fn recordsOfPart(self: *const Splitter) u32 {
        return self.mine.globals.count() + @as(u32, @intCast(self.entrances.items.len));
    }

    /// Whether another part may use what is private in the file.
    pub fn isVisible(self: *const Splitter, value: usize) bool {
        return self.visible.len == 0 or self.visible[value];
    }

    /// Whether the part has the body of function `value`, or what constant `value` is, and is not the
    /// one that defines it.
    fn isGuest(self: *const Splitter, value: usize) bool {
        return self.lent.len > 0 and self.lent[value] and self.named.items[value].part != self.number;
    }

    /// Writes LLVM's list (copied.zig) of the functions that it copies in the part that was made last.
    pub fn writeToCopy(self: *const Splitter, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.once) for (self.entrances.items) |value| {
            // A comma would end the name.
            if (std.mem.indexOfScalar(u8, self.nameOf(value), ',') == null) try copied.writeSmall(w, self.nameOf(value), of_entrance);
        };
        if (self.to_copy.len > 0) for (self.mine.globals.taken.items) |value| if (self.to_copy[value]) try copied.writeLine(w, self.nameOf(value), self.endOfName(value));
    }

    /// Which part each function, variable and alias belongs to: a function by the name of what
    /// it is in, so that those which call each other are often together, a variable by its own,
    /// and a constant without one goes with what it was made for. Nothing else of the program
    /// has a say in it.
    fn dealFunctions(self: *Splitter, runs: ?*const what_runs.Runs) Error!void {
        const firsts = self.alike.values;
        // One runs when any of those runs that it stands for.
        const running = try self.arena.alloc(bool, self.named.items.len);
        @memset(running, false);
        if (runs) |of| for (self.bodies.items) |b| if (self.lives(b.of) and try of.has(self.arena, self.nameOf(b.of))) {
            running[firsts[b.of]] = true;
        };
        if (self.once) self.in_front = running;
        for (self.bodies.items) |*b| {
            b.part = if (!self.lives(b.of) or firsts[b.of] != b.of) as_another else part: {
                const of = outerOf(self.nameOf(b.of));
                if (runs == null or self.parts == 1) break :part self.partOf(of);
                break :part if (running[b.of]) 0 else 1 + @as(u32, @intCast(std.hash.Wyhash.hash(0, of) % (self.parts - 1)));
            };
            self.named.items[b.of].part = b.part;
        }
    }

    /// Moves each private function whose users are all in one part to that part. LLVM can copy it
    /// there into the one place that calls it and leave it out, as it does in the whole program.
    /// What a variable names stays where it is.
    ///
    /// With `divided`, by what runs, the first part is another matter. Nothing leaves it: one loop that
    /// takes all the time may have one caller that hardly runs. And what comes to it is every function
    /// of at most `size` instructions that one there names, whoever else does.
    fn follow(self: *Splitter, divided: bool, size: usize, of_stack: usize, directly: usize) Error!void {
        const named = self.named.items;
        const bodies = self.bodies.items;
        self.number = nowhere;
        // Which functions each body names, and which of them may move.
        const stays = try self.arena.alloc(bool, named.len);
        for (stays, named, 0..) |*is, n, value| is.* = n.kind != .function or n.part >= self.parts or !n.private or (self.to_copy.len > 0 and self.to_copy[value]);
        const of_variables = try self.arena.alloc(bool, named.len);
        @memset(of_variables, false);
        for (named) |n| if (n.kind == .variable and n.part != nowhere) {
            self.forget();
            try self.use(.{ .kind = .value, .id = n.of }, 0);
            for (self.mine.globals.taken.items) |value| of_variables[value] = true;
        };
        var names: std.ArrayList(u32) = .empty;
        const ends = try self.arena.alloc(usize, bodies.len);
        for (bodies, ends) |b, *end| {
            if (b.part < self.parts) {
                self.forget();
                try self.walk(b, false);
                for (self.mine.globals.taken.items) |value| if (!stays[value] and value != b.of) try names.append(self.arena, value);
            }
            end.* = names.items.len;
        }
        self.forget();
        const nobody = everywhere;
        const several = nowhere;
        const of = try self.arena.alloc(u32, named.len);
        const listed = try self.arena.alloc(bool, bodies.len);
        for (listed, bodies) |*is, b| is.* = divided and b.part == 0;
        const gets_stack = try self.arena.alloc(u64, named.len);
        @memset(gets_stack, 0);
        if (divided and of_stack > size) try self.findStackGiven(gets_stack);
        for (0..64) |_| {
            @memset(of, nobody);
            var from: usize = 0;
            for (bodies, ends) |b, end| {
                for (names.items[from..end]) |value| of[value] = if (of[value] == nobody or of[value] == b.part) b.part else several;
                from = end;
            }
            var moved: usize = 0;
            if (divided) {
                from = 0;
                for (bodies, ends, listed) |b, end, itself| {
                    const most = if (itself) @max(directly, size) else size;
                    if (b.part == 0) for (names.items[from..end]) |value| {
                        const called = &bodies[@intCast(named[value].of)];
                        if (called.part == 0 or called.size > (if (gets_stack[value] != 0) @max(of_stack, most) else most)) continue;
                        called.part = 0;
                        named[value].part = 0;
                        moved += 1;
                    };
                    from = end;
                }
            }
            for (bodies) |*b| if (of[b.of] < self.parts and of[b.of] != b.part and !of_variables[b.of] and !(divided and (b.part == 0 or of[b.of] == 0))) {
                b.part = of[b.of];
                named[b.of].part = b.part;
                moved += 1;
            };
            if (moved == 0) break;
        }
    }

    /// Which arguments of each function are an address of the stack of one that runs, a bit for each of the
    /// first 64: who runs calls it with one, or somebody that got one hands it on.
    fn findStackGiven(self: *Splitter, gets: []u64) Error!void {
        // With what each body was looked at; one that does not run is not looked at without anything.
        const looked = try self.arena.alloc(?u64, self.bodies.items.len);
        @memset(looked, null);
        const only_reads = try self.arena.alloc(u64, self.named.items.len);
        for (only_reads, self.named.items, 0..) |*is, n, value| is.* = if (n.kind == .function and n.part < self.parts) try self.argumentsOnlyRead(value) else 0;
        var more = true;
        while (more) {
            more = false;
            for (self.bodies.items, looked) |b, *with| {
                if (b.part >= self.parts or (b.part != 0 and gets[b.of] == 0) or with.* == gets[b.of]) continue;
                with.* = gets[b.of];
                more = true;
                try self.findStackOf(b, gets, only_reads);
            }
        }
    }

    /// Through which of its first 64 arguments a function only reads, a bit for each. LLVM hands over what is
    /// there in the place of such an address; one that is written through stays an address.
    fn argumentsOnlyRead(self: *Splitter, value: usize) Error!u64 {
        try self.readAt(self.named.items[value].at);
        const list = std.math.sub(u64, self.fields.items[1 + function_field.attributes], 1) catch return 0;
        try self.read(&self.lists, list);
        var is: u64 = 0;
        const groups = try self.arena.dupe(u64, self.entry.items[1..]);
        for (groups) |group| {
            try self.readGroup(group);
            if (try records.onlyRead(self.entry.items)) |argument| is |= @as(u64, 1) << @intCast(argument);
        }
        return is;
    }

    /// The same for whom body `b` calls.
    fn findStackOf(self: *Splitter, b: Body, gets: []u64, only_reads: []const u64) Error!void {
        const kind = try self.typeOfFunction(b.of);
        const first = self.firstOfBody();
        var own: std.DynamicBitSetUnmanaged = try .initEmpty(self.arena, @max(256, kind.arguments));
        for (0..@min(64, kind.arguments)) |i| own.setValue(i, gets[b.of] >> @intCast(i) & 1 != 0);
        // With debug information some are one that stands after them (plain_body.zig). That is known the second time.
        while (try self.lookForStack(b, first, first + kind.arguments, &own, gets, only_reads)) {}
    }

    /// Goes through the body once, whose own values are in `own` when they are such an address. Whether one turned out to be
    /// one after it was asked for.
    fn lookForStack(self: *Splitter, b: Body, first: u32, after_arguments: u32, own: *std.DynamicBitSetUnmanaged, gets: []u64, only_reads: []const u64) Error!bool {
        var next = after_arguments;
        var asked: std.ArrayList(u32) = .empty;
        const Own = struct {
            fn has(set: *const std.DynamicBitSetUnmanaged, from: u32, to: u32, back: u64) bool {
                const id = to -% @as(u32, @truncate(back));
                return id >= from and id < to and set.isSet(id - from);
            }
        };
        self.reader.at = b.in.at;
        while (true) {
            if (self.reader.at >= b.in.end) return error.Malformed;
            const id = self.reader.bits(b.in.width);
            if (id == 0) return for (asked.items) |other| {
                if (own.isSet(other - first)) break true;
            } else false;
            if (id == 1) {
                self.reader.at = (try enter(&self.reader)).end;
                continue;
            }
            try self.of_bodies.read(&self.reader, id, self.arena, &self.fields);
            const here = self.reader.at;
            const values = self.fields.items;
            const made = try self.madeBy(values);
            var is_own = values[0] == records.body_code.on_stack;
            if (values[0] == records.body_code.place_in and values.len > 3) is_own = Own.has(own, first, next, values[3]);
            if (records.isAnother(values)) {
                const other = try records.whichOther(values, next);
                if (other >= first) {
                    while (other - first >= own.bit_length) try own.resize(self.arena, own.bit_length * 2, false);
                    is_own = own.isSet(other - first);
                    if (other > next and !is_own) try asked.append(self.arena, other);
                }
            }
            if (values[0] == records.body_code.call) {
                const at = try records.calledType(values) + 1;
                if (at >= values.len) return error.Malformed;
                const of = next -% @as(u32, @truncate(values[at]));
                const arguments = values[at + 1 ..];
                if (of < self.named.items.len) for (arguments[0..@min(64, arguments.len)], 0..) |back, i| {
                    if (Own.has(own, first, next, back)) gets[self.alike.values[of]] |= only_reads[of] & @as(u64, 1) << @intCast(i);
                };
            }
            if (made.a_value) {
                if (next - first >= own.bit_length) try own.resize(self.arena, own.bit_length * 2, false);
                own.setValue(next - first, is_own);
                next += 1;
            }
            self.reader.at = here;
        }
    }

    /// Puts the private variables that change where LLVM sees all that touches them. One that a
    /// function of the first part names is there, and every function that names it comes too: so
    /// LLVM knows who writes it, as in the whole program, and that no other call does. It is little:
    /// of 1,162 such variables the running code names a third, and 564 functions of 149,000 come
    /// (GitHub #2039). Without it a few rows of the performance suite took 3 % more instructions.
    /// Any other one is in the part of its users where that is one, and private to it.
    fn keepVariables(self: *Splitter) Error!void {
        const named = self.named.items;
        const bodies = self.bodies.items;
        const firsts = self.alike.values;
        self.number = nowhere;
        const changes = try self.arena.alloc(bool, named.len);
        for (changes, named, 0..) |*does, n, value| does.* = n.kind == .variable and n.private and !n.fixed and !n.unwritten and n.name.len > 0 and firsts[value] == value and self.lives(value) and !self.block_of.contains(n.of);
        // What each body names of them, and of the functions that LLVM copies into it, whose
        // variables are its own then.
        var names: std.ArrayList(u32) = .empty;
        const ends = try self.arena.alloc(usize, bodies.len);
        for (bodies, ends) |b, *end| {
            if (b.part < self.parts) {
                self.forget();
                try self.walk(b, false);
                for (self.mine.globals.taken.items) |value| if (value != b.of and (changes[value] or (self.to_copy.len > 0 and self.to_copy[value]))) try names.append(self.arena, value);
            }
            end.* = names.items.len;
        }
        self.forget();
        self.homes = try self.arena.alloc(u32, named.len);
        @memset(self.homes, everywhere);
        self.touches = try self.arena.alloc(bool, named.len);
        @memset(self.touches, false);
        var more = true;
        while (more) {
            more = false;
            var from: usize = 0;
            for (bodies, ends) |*b, end| {
                const mine = names.items[from..end];
                from = end;
                if (b.part >= self.parts) continue;
                const touches = for (mine) |value| {
                    if (self.touches[value]) break true;
                } else false;
                if (touches and !self.touches[b.of]) {
                    self.touches[b.of] = true;
                    more = true;
                }
                if (b.part != 0) {
                    if (!touches) continue;
                    self.counts.with_variables += 1;
                    b.part = 0;
                    named[b.of].part = 0;
                    more = true;
                }
                for (mine) |value| if (!changes[value]) {
                    // Its body is in the first part too, with all that it names.
                    const of = &bodies[@intCast(named[value].of)];
                    if (of.part == 0 or of.part >= self.parts) continue;
                    of.part = 0;
                    named[value].part = 0;
                    more = true;
                } else if (!self.touches[value]) {
                    self.touches[value] = true;
                    self.homes[value] = 0;
                    more = true;
                };
            }
        }
        var from: usize = 0;
        for (bodies, ends) |b, end| {
            for (names.items[from..end]) |value| if (changes[value] and self.homes[value] != 0) {
                self.touches[b.of] = true;
                self.homes[value] = if (self.homes[value] == everywhere or self.homes[value] == b.part) b.part else nowhere;
            };
            from = end;
        }
    }

    fn deal(self: *Splitter) Error!void {
        const named = self.named.items;
        const firsts = self.alike.values;
        for (named, firsts[0..named.len], 0..) |*n, first, value| self.counts.alike += if (first != value or !self.lives(value)) alike: {
            n.part = as_another;
            break :alike 1;
        } else 0;
        for (named, 0..) |*n, value| if (n.kind == .variable and n.part != nowhere and n.part != as_another) {
            if (self.block_of.get(n.of)) |owner| {
                if (owner >= named.len or named[@intCast(owner)].kind != .function) return error.Malformed;
                n.part = named[@intCast(owner)].part;
                if (n.part == nowhere) return error.Malformed;
            } else if (n.name.len == 0) {
                // A constant, and nobody asks whether two of them are one.
                if (!n.constant) return error.CopyWouldDiffer;
            } else if (self.owners[value] >= named.len) {
                n.part = if (self.homes.len > 0 and self.homes[value] < self.parts) self.homes[value] else self.partOf(self.nameOf(value));
            }
        };
        for (named, self.owners) |*n, owner| if (owner < named.len and n.part == everywhere and n.name.len > 0) {
            n.part = named[firsts[owner]].part;
            if (n.part >= self.parts) return error.Malformed;
        };
        // An alias is where what it names is; it may name one that follows it.
        for (named) |*n| if (n.kind == .alias) {
            if (n.of >= named.len or named[@intCast(n.of)].kind == .alias) return error.UnknownAlias;
            n.of = firsts[@intCast(n.of)];
            n.part = named[@intCast(n.of)].part;
            if (n.part == everywhere or n.part == nowhere) return error.UnknownAlias;
        };
    }

    fn partOf(self: *const Splitter, name: []const u8) u32 {
        return @intCast(std.hash.Wyhash.hash(0, name) % self.parts);
    }

    /// The name of what a function is in: up to the last `.` that is not between brackets.
    pub fn outerOf(name: []const u8) []const u8 {
        var open: usize = 0;
        var i = name.len;
        while (i > 0) {
            i -= 1;
            switch (name[i]) {
                ')' => open += 1,
                '(' => open -|= 1,
                '.' => if (open == 0) return name[0..i],
                else => {},
            }
        }
        return name;
    }

    // ---- What the part needs ----

    /// Takes all that the part defines, and all that it names.
    fn gather(self: *Splitter) Error!void {
        // The functions first, in the order of the bodies.
        for (self.bodies.items) |b| if (b.part == self.number) try self.use(.{ .kind = .value, .id = b.of }, 0);
        for (self.order) |value| if (self.named.items[value].part == self.number) {
            try self.use(.{ .kind = .value, .id = value }, 0);
            try self.use(.{ .kind = .value, .id = self.named.items[value].of }, 0);
        };
        if (self.number == 0) for (self.entered_at_link) |value| try self.use(.{ .kind = .value, .id = value }, 0);
        for (self.bodies.items) |b| if (b.part == self.number) try self.walk(b, false);
        for (self.named_metadata.items) |at| {
            _ = try self.readMetadata(at);
            try records.ofMetadata(self.entry.items, self);
            try self.useAll(0, 0);
        }
        // What was taken may name more: the values of the constants without a name, the bodies
        // that it has to copy, and the metadata.
        var next: usize = 0;
        while (true) if (try self.takeWhatIsLent()) {} else if (next < self.mine.metadata.taken.items.len) {
            _ = try self.readNode(self.mine.metadata.taken.items[next]);
            try records.ofMetadata(self.entry.items, self);
            try self.useAll(0, 0);
            next += 1;
        } else break;
        if (self.number == 0) for (self.mine.globals.taken.items) |value| if (self.isEntered(value)) try self.entrances.append(self.arena, value);
    }

    /// Takes what the bodies and the values name that the part has of others, until there is no more. Whether there was any.
    fn takeWhatIsLent(self: *Splitter) Error!bool {
        const met = self.guests.items.len > self.walked or self.waiting.items.len > 0;
        while (true) if (self.walked < self.guests.items.len) {
            self.walked += 1;
            try self.walk(self.bodies.items[@intCast(self.named.items[self.guests.items[self.walked - 1]].of)], false);
        } else if (self.waiting.pop()) |value| {
            try self.use(.{ .kind = .value, .id = self.named.items[value].of }, 0);
        } else return met;
    }

    /// Takes what is in the stack from `first` on.
    fn useAll(self: *Splitter, first: usize, depth: u32) Error!void {
        const last = self.stack.items.len;
        for (first..last) |i| try self.use(self.stack.items[i], depth);
        self.stack.shrinkRetainingCapacity(first);
    }

    /// Takes an entry of a table, after all that its record names. What is in a function or
    /// a variable is not looked at here: they may name each other in a circle.
    fn use(self: *Splitter, asked: Reference, depth: u32) Error!void {
        if (asked.kind == .metadata) return self.useMetadata(asked.id);
        const r = try self.firstOf(asked);
        const numbers, const id = switch (r.kind) {
            .type => .{ &self.mine.types, r.id },
            .group => .{ &self.mine.groups, r.id },
            .list => .{ &self.mine.lists, r.id },
            .value => if (r.id < self.named.items.len) .{ &self.mine.globals, r.id } else .{ &self.mine.constants, r.id - self.named.items.len },
            .metadata => unreachable,
        };
        if (try numbers.get(id) != null) return;
        if (depth > deepest) return error.Malformed;
        const first = self.stack.items.len;
        errdefer self.stack.shrinkRetainingCapacity(first);
        switch (r.kind) {
            .type => {
                try self.readType(id);
                try records.ofType(self.entry.items, self);
            },
            .group => {
                try self.readGroup(id);
                try records.ofGroup(self.entry.items, self);
            },
            .list => {
                try self.read(&self.lists, id);
                try records.ofList(self.entry.items, self);
            },
            .value => if (numbers == &self.mine.constants) {
                try self.stack.append(self.arena, .{ .kind = .type, .id = self.typed.items[@intCast(id)] });
                self.reader.at = self.constants.at.items[@intCast(id)];
                if (records.isOfOthers(try self.constants.abbreviations.code(self.reader, self.constants.in.?.width))) {
                    try self.read(&self.constants, id);
                    try records.ofConstant(self.entry.items, self);
                }
            } else {
                const n = self.named.items[@intCast(id)];
                if (n.part == everywhere or (n.kind == .variable and self.isGuest(@intCast(id)))) try self.waiting.append(self.arena, @intCast(id));
                self.reader.at = n.at;
                try self.abbreviations.read(&self.reader, self.reader.bits(self.module.width), self.arena, &self.entry);
                const values = self.entry.items[1..];
                if (try self.withoutLength(@intCast(id), values[type_field])) |array| values[type_field] = array;
                try self.one(.type, &values[type_field]);
                if (n.kind == .function) try self.one(.attributes, &values[function_field.attributes]);
                if (self.hasAttachment(@intCast(id))) {
                    _ = try self.readMetadata(n.attachment);
                    try self.one(.metadata, &self.entry.items[3]);
                }
            },
            .metadata => unreachable,
        }
        try self.useAll(first, depth + 1);
        try numbers.take(self.arena, id);
        if (numbers == &self.mine.globals and self.named.items[@intCast(id)].kind == .function and self.isGuest(@intCast(id))) try self.guests.append(self.arena, @intCast(id));
    }

    /// The type of variable `id` in a part that only declares it, where no part says the length of another's array
    /// (`Choice.lengths`): a number past those of the file's types, by what it is an array of. Null: `of`, the file's.
    pub fn withoutLength(self: *const Splitter, id: u32, of: u64) Error!?u64 {
        const n = self.named.items[id];
        if (self.lengths or n.kind != .variable or n.part == self.number or n.part == nowhere or n.part == everywhere or self.isGuest(id)) return null;
        const element = self.arrays_of.items[@intCast((try self.firstOf(.{ .kind = .type, .id = of })).id)];
        if (element == nowhere) return null;
        return self.types.at.items.len + (try self.firstOf(.{ .kind = .type, .id = element })).id;
    }

    /// What is in the parts for an entry of a table.
    fn firstOf(self: *const Splitter, r: Reference) Error!Reference {
        const types = self.types.at.items.len;
        if (r.kind == .type and !self.lengths and r.id >= types and r.id < 2 * types) return r;
        const firsts = switch (r.kind) {
            .type => self.alike.types,
            .group => self.alike.groups,
            .list => self.alike.lists,
            .value => self.alike.values,
            .metadata => return r,
        };
        return if (r.id < firsts.len) .{ .kind = r.kind, .id = firsts[@intCast(r.id)] } else error.Malformed;
    }

    /// Takes one of the metadata. What it names is taken later: they name each other in circles.
    fn useMetadata(self: *Splitter, id: u64) Error!void {
        const texts = self.texts.items.len;
        const numbers, const index = if (id < texts) .{ &self.mine.texts, id } else .{ &self.mine.metadata, id - texts };
        if (try numbers.get(index) == null) try numbers.take(self.arena, index);
    }

    /// Whether the part says which metadata `value` has: where its body or its value is, or nowhere.
    fn hasAttachment(self: *const Splitter, value: usize) bool {
        const n = self.named.items[value];
        return n.attachment != 0 and (n.part == self.number or n.part == nowhere or n.part == everywhere or (n.kind == .function and self.isGuest(value)));
    }

    /// For records.zig, in a table: what an entry names is taken once its record was read.
    pub fn one(self: *Splitter, kind: records.Kind, number: *u64) Error!void {
        if (try reference(kind, number.*)) |r| try self.stack.append(self.arena, r);
    }

    /// Reads entry `id` of a table into `entry`.
    pub fn read(self: *Splitter, table: *Table, id: u64) Error!void {
        if (id >= table.at.items.len) return error.Malformed;
        self.reader.at = table.at.items[@intCast(id)];
        try table.abbreviations.read(&self.reader, self.reader.bits(table.in.?.width), self.arena, &self.entry);
    }

    /// The same for a set of attributes.
    pub fn readGroup(self: *Splitter, id: u64) Error!void {
        try self.read(&self.groups, id);
        try records.withoutMarks(&self.entry);
    }

    /// The same for a type. A name of its own stands before it.
    pub fn readType(self: *Splitter, id: u64) Error!void {
        const types = self.types.at.items.len;
        if (id >= types) {
            self.entry.clearRetainingCapacity();
            return self.entry.appendSlice(self.arena, &.{ records.type_code.array, 0, id - types });
        }
        try self.read(&self.types, id);
        if (self.entry.items[0] == records.type_code.structure_name) try self.types.abbreviations.read(&self.reader, self.reader.bits(self.types.in.?.width), self.arena, &self.entry);
    }

    /// Reads a record of the metadata's block into `entry`. Its abbreviation.
    pub fn readMetadata(self: *Splitter, at: usize) Error!u64 {
        self.reader.at = at;
        const abbreviation = self.reader.bits(self.metadata.in.?.width);
        try self.metadata.abbreviations.read(&self.reader, abbreviation, self.arena, &self.entry);
        return abbreviation;
    }

    /// The value that metadata `node` is, when it is one.
    pub fn valueInMetadata(self: *Splitter, node: usize) Error!?u64 {
        _ = try self.readMetadata(self.metadata.at.items[node]);
        const values = self.entry.items;
        if (values[0] != records.metadata_code.value) return null;
        return if (values.len > 2) values[2] else error.Malformed;
    }

    /// The same for one of the metadata, without what other parts say of the program: its
    /// enumerations are in the first part, and a variable where it is defined.
    fn readNode(self: *Splitter, node: u32) Error!u64 {
        const abbreviation = try self.readMetadata(self.metadata.at.items[node]);
        const values = self.entry.items;
        if (values[0] == records.metadata_code.unit and self.number != 0) values[records.unit_field.enumerations] = 0;
        if (self.variables == @as(u64, node) + self.texts.items.len) {
            if (values[0] != records.metadata_code.tuple) return error.UnknownTable;
            var kept: usize = 1;
            for (values[1..]) |one_more| {
                const part_of_it = if (self.variable_of.get(one_more -| 1)) |variable| self.named.items[variable].part else nowhere;
                // One that no part has, because nothing uses it or another is there for it, is in no list.
                if (part_of_it == as_another) continue;
                if (part_of_it != self.number and (part_of_it < self.parts or self.number != 0)) continue;
                values[kept] = one_more;
                kept += 1;
            }
            self.entry.shrinkRetainingCapacity(kept);
        }
        return abbreviation;
    }

    // ---- The bodies ----

    /// Walks over a body, to take what it names or to write it with the part's numbers.
    pub fn walk(self: *Splitter, b: Body, writes: bool) Error!void {
        const w = &self.out;
        // The body's own values have the numbers after all of the module's, its arguments first.
        const kind = try self.typeOfFunction(b.of);
        const first = self.firstOfBody();
        var visitor: InBody = .{ .splitter = self, .writes = writes, .first = first, .part_first = self.recordsOfPart() + self.mine.constants.count(), .next = first + kind.arguments };

        const head = if (writes) try enterBlock(w, self.module.width, block.function, b.in.width) else 0;
        self.reader.at = b.in.at;
        while (true) {
            if (self.reader.at >= b.in.end) return error.Malformed;
            const id = self.reader.bits(b.in.width);
            switch (id) {
                0 => break,
                1 => {
                    const inner = try enter(&self.reader);
                    switch (inner.block) {
                        block.metadata => try self.walkMetadata(b.in.width, inner, &self.of_metadata, &visitor),
                        block.metadata_of_instructions => try self.walkMetadata(b.in.width, inner, &self.of_attachments, &visitor),
                        block.names_in_body => try self.walkNames(b.in.width, inner, writes),
                        else => return error.UnknownTable,
                    }
                    self.reader.at = inner.end;
                },
                2 => return error.UnknownTable,
                else => {
                    try self.of_bodies.read(&self.reader, id, self.arena, &self.fields);
                    const here = self.reader.at;
                    const values = self.fields.items;
                    const made = try self.madeBy(values);
                    try records.ofBody(values, made.metadata, &visitor);
                    if (writes) try self.of_bodies.write(w, b.in.width, id, values);
                    visitor.next += @intFromBool(made.a_value);
                    self.reader.at = here;
                },
            }
        }
        if (writes) try leaveBlock(w, b.in.width, head);
    }

    /// The values that a body's metadata are about, or which metadata its instructions have.
    fn walkMetadata(self: *Splitter, outer: u7, in: Entered, abbreviations: *bitstream.Abbreviations, visitor: *InBody) Error!void {
        const w = &self.out;
        const head = if (visitor.writes) try enterBlock(w, outer, in.block, in.width) else 0;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const id = self.reader.bits(in.width);
            if (id == 0) break;
            if (id < 3) return error.UnknownTable;
            try abbreviations.read(&self.reader, id, self.arena, &self.fields);
            const here = self.reader.at;
            const code = self.fields.items[0];
            if (code != @as(u64, if (in.block == block.metadata) records.metadata_code.value else records.metadata_code.attachment)) return error.UnknownTable;
            try records.ofMetadata(self.fields.items, visitor);
            if (visitor.writes) try abbreviations.write(w, in.width, id, self.fields.items);
            self.reader.at = here;
        }
        if (visitor.writes) try leaveBlock(w, in.width, head);
    }

    /// The names of a body's blocks, which have the same numbers everywhere. Names of its values
    /// are refused: they would need the part's numbers.
    fn walkNames(self: *Splitter, outer: u7, in: Entered, writes: bool) Error!void {
        const w = &self.out;
        const head = if (writes) try enterBlock(w, outer, in.block, in.width) else 0;
        while (true) {
            if (self.reader.at >= in.end) return error.Malformed;
            const id = self.reader.bits(in.width);
            if (id == 0) break;
            if (id < 3) return error.UnknownTable;
            try self.of_names.read(&self.reader, id, self.arena, &self.fields);
            if (self.fields.items[0] != name_of_block) return error.UnknownTable;
            if (writes) try self.of_names.write(w, in.width, id, self.fields.items);
        }
        if (writes) try leaveBlock(w, in.width, head);
    }

    /// The number of the first value that a body has for itself.
    pub fn firstOfBody(self: *const Splitter) u32 {
        return @intCast(self.named.items.len + self.constants.at.items.len);
    }

    pub fn typeOfFunction(self: *Splitter, value: usize) Error!Type {
        try self.readAt(self.named.items[value].at);
        return self.functionType(self.fields.items[1 + type_field]);
    }

    /// Whether an instruction makes a value, and which arguments of a call are metadata.
    pub fn madeBy(self: *const Splitter, values: []const u64) Error!struct { a_value: bool, metadata: ?[]const bool = null } {
        if (values[0] != records.body_code.call) return .{ .a_value = records.makesValue(values[0]) };
        const called = try self.functionType(values[try records.calledType(values)]);
        return .{ .a_value = called.makes_value, .metadata = called.metadata };
    }

    fn functionType(self: *const Splitter, id: u64) Error!Type {
        if (id >= self.kinds.items.len or self.kinds.items[@intCast(id)].kind != .function) return error.Malformed;
        return self.kinds.items[@intCast(id)];
    }

    // ---- What is written ----

    fn writeModule(self: *Splitter) Error!void {
        const w = &self.out;
        const width = self.module.width;
        const head = try enterBlock(w, 2, block.module, width);
        for (self.pieces.items) |piece| switch (piece.what) {
            .record => {
                try self.readAt(piece.at);
                // Assembly of the file's own is in the program once.
                if (self.fields.items[0] != module_code.assembly or self.number == 0) try record(w, width, self.fields.items);
            },
            .block => {
                self.reader.at = piece.at + width;
                const inner = try enter(&self.reader);
                try copyBlock(w, &self.reader, width, inner);
            },
            .abbreviations => {
                const inner_width = 3;
                const inner_head = try enterBlock(w, width, block.abbreviations, inner_width);
                for (self.inBodies()) |each| {
                    try record(w, inner_width, &.{ 1, each[0] });
                    try each[1].writeDefinitions(w, inner_width);
                }
                try leaveBlock(w, inner_width, inner_head);
            },
            .types => try self.writeTypes(),
            .groups => {
                const in = self.groups.in.?;
                const inner_head = try enterBlock(w, width, in.block, in.width);
                for (self.mine.groups.taken.items, 0..) |id, i| {
                    try self.readGroup(id);
                    self.entry.items[1] = i;
                    try records.ofGroup(self.entry.items, InTable{ .splitter = self });
                    try record(w, in.width, self.entry.items);
                }
                try leaveBlock(w, in.width, inner_head);
            },
            .lists => {
                const in = self.lists.in.?;
                const inner_head = try enterBlock(w, width, in.block, in.width);
                for (self.mine.lists.taken.items) |id| {
                    try self.read(&self.lists, id);
                    try records.ofList(self.entry.items, InTable{ .splitter = self });
                    try record(w, in.width, self.entry.items);
                }
                try leaveBlock(w, in.width, inner_head);
            },
            .globals => {
                for (self.sections.items) |at| {
                    try self.readAt(at);
                    try record(w, width, self.fields.items);
                }
                for (self.mine.globals.taken.items) |id| try self.writeNamed(id);
                for (self.entrances.items) |id| try self.writeEntrance(id);
            },
            .constants => try self.writeConstants(),
            .metadata => try self.writeMetadata(),
            // In the order of the functions' records: its own were taken first.
            .bodies => {
                for (self.bodies.items) |b| if (b.part == self.number) try self.walk(b, true);
                for (self.guests.items) |value| try self.walk(self.bodies.items[@intCast(self.named.items[value].of)], true);
                for (self.entrances.items) |value| try self.writeBodyOfEntrance(value);
            },
        };
        try leaveBlock(w, width, head);
    }

    /// Reads a record of the module's own into `fields`.
    pub fn readAt(self: *Splitter, at: usize) Error!void {
        self.reader.at = at;
        try self.abbreviations.read(&self.reader, self.reader.bits(self.module.width), self.arena, &self.fields);
    }

    fn writeTypes(self: *Splitter) Error!void {
        const w = &self.out;
        const in = self.types.in.?;
        const head = try enterBlock(w, self.module.width, in.block, in.width);
        try record(w, in.width, &.{ records.type_code.count, self.mine.types.count() });
        for (self.mine.types.taken.items) |id| {
            // Without its name, which says nothing to LLVM and has the compiler's numbers in it.
            try self.readType(id);
            try records.ofType(self.entry.items, InTable{ .splitter = self });
            try record(w, in.width, self.entry.items);
        }
        try leaveBlock(w, in.width, head);
    }

    /// In the file's abbreviations: a program's texts are among them.
    fn writeConstants(self: *Splitter) Error!void {
        const w = &self.out;
        const in = self.constants.in.?;
        const head = try enterBlock(w, self.module.width, in.block, in.width);
        try self.constants.abbreviations.writeDefinitions(w, in.width);
        var type_of: ?u32 = null;
        for (self.mine.constants.taken.items) |id| {
            const of = self.alike.types[self.typed.items[id]];
            if (type_of != of) {
                var fields = [_]u64{ records.constant_code.set_type, of };
                try records.ofConstant(&fields, InTable{ .splitter = self });
                try record(w, in.width, &fields);
                type_of = of;
            }
            const at = self.constants.at.items[id];
            self.reader.at = at;
            const code = try self.constants.abbreviations.code(self.reader, in.width);
            const new_text = if (records.isText(code)) self.names.?.texts.get(id) else null;
            const abbreviation = self.reader.bits(in.width);
            if (records.isOfOthers(code) or new_text != null) {
                try self.constants.abbreviations.read(&self.reader, abbreviation, self.arena, &self.entry);
                if (new_text) |letters| {
                    for (self.entry.items[1..], letters) |*letter, c| letter.* = c;
                } else try records.ofConstant(self.entry.items, InTable{ .splitter = self });
                try self.constants.abbreviations.write(w, in.width, abbreviation, self.entry.items);
            } else if (try self.constants.abbreviations.sameBits(abbreviation)) {
                _ = try self.constants.abbreviations.pass(&self.reader, abbreviation);
                try w.copy(&self.reader, at, self.reader.at);
            } else {
                try self.constants.abbreviations.read(&self.reader, abbreviation, self.arena, &self.entry);
                try self.constants.abbreviations.write(w, in.width, abbreviation, self.entry.items);
            }
        }
        try leaveBlock(w, in.width, head);
    }

    fn writeMetadata(self: *Splitter) Error!void {
        const w = &self.out;
        const in = self.metadata.in.?;
        const abbreviations = &self.metadata.abbreviations;
        const to: InTable = .{ .splitter = self };
        const head = try enterBlock(w, self.module.width, in.block, in.width);
        try abbreviations.writeDefinitions(w, in.width);
        if (self.mine.texts.count() > 0) try self.writeTexts(in.width);
        for (self.mine.metadata.taken.items) |node| {
            const abbreviation = try self.readNode(node);
            try records.ofMetadata(self.entry.items, to);
            try abbreviations.write(w, in.width, abbreviation, self.entry.items);
        }
        for (self.named_metadata.items) |at| {
            const abbreviation = try self.readMetadata(at);
            try records.ofMetadata(self.entry.items, to);
            try abbreviations.write(w, in.width, abbreviation, self.entry.items);
        }
        for (self.mine.globals.taken.items) |id| if (self.hasAttachment(id)) {
            const abbreviation = try self.readMetadata(self.named.items[id].attachment);
            try records.ofMetadata(self.entry.items, to);
            try abbreviations.write(w, in.width, abbreviation, self.entry.items);
        };
        try leaveBlock(w, in.width, head);
    }

    /// A text of the metadata as the parts have it.
    pub fn textOf(self: *const Splitter, i: u32) []const u8 {
        const place = self.texts.items[i];
        return self.names.?.in_metadata.get(i) orelse self.reader.bytes[@intCast(place.at)..][0..@intCast(place.len)];
    }

    /// The texts of the metadata: how many, where the first begins, and in one piece their
    /// lengths and then they.
    fn writeTexts(self: *Splitter, width: u7) Error!void {
        var bytes: Writer = .{ .gpa = self.arena, .bytes = self.together };
        bytes.bytes.clearRetainingCapacity();
        for (self.mine.texts.taken.items) |i| try bytes.vbr(self.textOf(i).len, 6);
        try bytes.alignWord();
        const first = bytes.bytes.items.len;
        for (self.mine.texts.taken.items) |i| try bytes.raw(self.textOf(i));
        self.together = bytes.bytes;
        try self.metadata.abbreviations.writeWithBlob(&self.out, width, self.texts_abbreviation, &.{ records.metadata_code.strings, self.mine.texts.count(), first }, self.together.items);
    }

    /// The record of a function, a variable or an alias, a declaration where another part
    /// defines it.
    fn writeNamed(self: *Splitter, id: u32) Error!void {
        const n = self.named.items[id];
        const w = &self.out;
        const width = self.module.width;
        const to: InTable = .{ .splitter = self };
        try self.readAt(n.at);
        const values = self.fields.items[1..];
        const name = self.nameOf(id);
        values[0] = self.text.items.len;
        try self.text.appendSlice(self.arena, name);
        try self.text.appendSlice(self.arena, self.endOfName(id));
        values[1] = self.text.items.len - values[0];
        if (try self.withoutLength(id, values[type_field])) |array| values[type_field] = array;
        try to.one(.type, &values[type_field]);
        // What no other part uses stays as it is.
        const alone = n.private and if (n.part == self.number) !self.isVisible(id) or self.isEntered(id) else self.isCopied(id);
        if (n.part == self.number and n.private and !alone) self.counts.made_visible += 1;
        switch (n.kind) {
            .function => {
                try to.one(.attributes, &values[function_field.attributes]);
                if (n.part != nowhere and !alone) try shared(values, function_field.linkage, function_field.visibility, function_field.preemption);
                // It is the entrance that is declared here.
                if (n.part == nowhere and self.number != 0 and self.isEntered(id)) ofThisProgram(values);
                if (n.part == self.number) {
                    self.counts.functions += 1;
                } else if (self.isGuest(id)) {
                    self.counts.guests += 1;
                    if (self.isCopied(id)) self.counts.copies += 1 else values[function_field.linkage] = linkage.available_externally;
                } else if (n.part != nowhere) {
                    values[function_field.is_declaration] = 1;
                    values[function_field.linkage] = linkage.external;
                }
            },
            .variable => {
                if (n.unwritten) values[variable_field.constant] |= 1;
                if (n.part == everywhere) {
                    self.counts.copied += 1;
                } else if (n.part != nowhere and !alone) {
                    try shared(values, variable_field.linkage, variable_field.visibility, variable_field.preemption);
                }
                if (n.part == self.number or n.part == everywhere) {
                    if (n.part == self.number) self.counts.variables += 1;
                    values[variable_field.value] = 1 + try self.valueOf(n.of);
                } else if (self.isGuest(id)) {
                    self.counts.guest_values += 1;
                    values[variable_field.value] = 1 + try self.valueOf(n.of);
                    values[variable_field.linkage] = linkage.available_externally;
                } else if (n.part != nowhere) {
                    values[variable_field.value] = 0;
                    values[variable_field.linkage] = linkage.external;
                }
            },
            .alias => {
                const link = values[alias_field.linkage];
                if (link != linkage.external and link != linkage.weak and link != linkage.weak_odr) return error.UnknownLinkage;
                if (n.part == self.number) {
                    self.counts.aliases += 1;
                    try to.one(.value, &values[alias_field.named]);
                } else {
                    // Its fields: name, type, address space, the aliased, linkage, visibility,
                    // DLL storage, thread-local, unnamed address, preemption.
                    const of = self.named.items[@intCast(n.of)];
                    const declared = [_]u64{ values[0], values[1], values[2] };
                    return if (of.kind == .function) record(w, width, &([_]u64{module_code.function} ++ declared ++ .{
                        of.calling_convention, 1, linkage.external, 0, 0, 0, values[6], 0, values[9], 0, values[7], 0, 0, 0, values[10], values[3],
                    })) else record(w, width, &([_]u64{module_code.variable} ++ declared ++ .{
                        (values[3] << 2) | 2, 0, linkage.external, 0, 0, values[6], values[8], values[9], 0, values[7], 0, 0, values[10],
                    }));
                }
            },
        }
        try record(w, width, self.fields.items);
    }

    /// The record of the entrance of function `id`: what that one's says, for the link to see.
    fn writeEntrance(self: *Splitter, id: u32) Error!void {
        const to: InTable = .{ .splitter = self };
        try self.readAt(self.named.items[id].at);
        const values = self.fields.items[1..];
        values[0] = self.text.items.len;
        try self.text.appendSlice(self.arena, self.nameOf(id));
        try self.text.appendSlice(self.arena, of_entrance);
        values[1] = self.text.items.len - values[0];
        try to.one(.type, &values[type_field]);
        try to.one(.attributes, &values[function_field.attributes]);
        values[function_field.is_declaration] = 0;
        values[function_field.linkage] = linkage.external;
        ofThisProgram(values);
        self.counts.entrances += 1;
        try record(&self.out, self.module.width, self.fields.items);
    }

    /// And its body: a call of the function with what it was called with, as the last thing it does,
    /// and the return of what comes back.
    fn writeBodyOfEntrance(self: *Splitter, id: u32) Error!void {
        const width = 4;
        const w = &self.out;
        const kind = try self.typeOfFunction(id);
        const values = self.fields.items[1..];
        const to: InTable = .{ .splitter = self };
        try to.one(.type, &values[type_field]);
        try to.one(.attributes, &values[function_field.attributes]);
        const next = self.recordsOfPart() + self.mine.constants.count() + kind.arguments;
        const head = try enterBlock(w, self.module.width, block.function, width);
        try record(w, width, &.{ records.body_code.blocks, 1 });
        self.entry.clearRetainingCapacity();
        try self.entry.appendSlice(self.arena, &.{
            records.body_code.call,
            values[function_field.attributes],
            records.call_with_type | values[function_field.calling_convention] << 1,
            values[type_field],
            next - (try self.mine.globals.get(id) orelse return error.Malformed),
        });
        for (0..kind.arguments) |i| try self.entry.append(self.arena, kind.arguments - i);
        try record(w, width, self.entry.items);
        try record(w, width, if (kind.makes_value) &.{ records.body_code.returned, 1 } else &.{records.body_code.returned});
        try leaveBlock(w, width, head);
    }

    /// No other program sees it.
    fn ofThisProgram(values: []u64) void {
        values[function_field.visibility] = hidden;
        values[function_field.preemption] = dso_local;
    }

    /// The part's number of a value of the module's.
    fn valueOf(self: *const Splitter, asked: u64) Error!u64 {
        const id = (try self.firstOf(.{ .kind = .value, .id = asked })).id;
        const globals = self.named.items.len;
        if (id < globals) return try self.mine.globals.get(id) orelse return error.Malformed;
        return self.recordsOfPart() + (try self.mine.constants.get(id - globals) orelse return error.Malformed);
    }

    /// The part's number of one of the metadata. The texts are first, and after them all
    /// those of a body's own.
    fn metadataOf(self: *const Splitter, id: u64) Error!u64 {
        const texts = self.texts.items.len;
        if (id < texts) return try self.mine.texts.get(id) orelse return error.Malformed;
        const node = id - texts;
        const nodes = self.metadata.at.items.len;
        if (node >= nodes) return node - nodes + self.mine.texts.count() + self.mine.metadata.count();
        return self.mine.texts.count() + (try self.mine.metadata.get(node) orelse return error.Malformed);
    }

    /// The record of one that is defined in one part and used in others: what was
    /// private to the file is hidden, and what may be left out where nobody uses it is
    /// kept, because its users are elsewhere.
    fn shared(values: []u64, link: usize, visibility: usize, preemption: usize) Error!void {
        switch (values[link]) {
            linkage.external, linkage.weak, linkage.weak_odr => {},
            linkage.linkonce => values[link] = linkage.weak,
            linkage.linkonce_odr => values[link] = linkage.weak_odr,
            linkage.internal, linkage.private => {
                if (values[1] == 0) return error.PrivateWithoutName;
                values[link] = linkage.external;
                values[visibility] = hidden;
                values[preemption] = dso_local;
            },
            else => return error.UnknownLinkage,
        }
    }
};

/// How deep the entries of the tables may be in each other. A program's are not a tenth of
/// that; those of a damaged file may be in themselves.
pub const deepest = 1000;

/// What a number in a record is a number of, when it is not none.
fn reference(kind: records.Kind, number: u64) Error!?Reference {
    return switch (kind) {
        .type => .{ .kind = .type, .id = number },
        .group => .{ .kind = .group, .id = number },
        .value => .{ .kind = .value, .id = number },
        .attributes => if (number == 0) null else .{ .kind = .list, .id = number - 1 },
        .metadata => .{ .kind = .metadata, .id = number },
        .metadata_or_none => if (number == 0) null else .{ .kind = .metadata, .id = number - 1 },
        .back, .back_signed, .metadata_back => error.UnknownRecord,
    };
}

/// For records.zig, in a table: puts the part's numbers in the place of the file's.
const InTable = struct {
    splitter: *const Splitter,

    pub fn one(self: InTable, kind: records.Kind, number: *u64) Error!void {
        const r = try self.splitter.firstOf(try reference(kind, number.*) orelse return);
        const mine = &self.splitter.mine;
        number.* = switch (r.kind) {
            .type => try mine.types.get(r.id) orelse return error.Malformed,
            .group => try mine.groups.get(r.id) orelse return error.Malformed,
            .list => 1 + (try mine.lists.get(r.id) orelse return error.Malformed),
            .value => try self.splitter.valueOf(r.id),
            .metadata => try self.splitter.metadataOf(r.id) + @intFromBool(kind == .metadata_or_none),
        };
    }
};

/// For records.zig, in a body: takes what the numbers are of, or puts the part's in their
/// place.
const InBody = struct {
    splitter: *Splitter,
    writes: bool,
    /// The number of the body's first value, in the file and in the part.
    first: u32,
    part_first: u32,
    /// The number in the file that the next value has.
    next: u32,

    pub fn one(self: *InBody, kind: records.Kind, number: *u64) Error!void {
        switch (kind) {
            .value => if (number.* >= self.first) {
                number.* = number.* - self.first + self.part_first;
            } else {
                number.* = try self.ofModule(number.*);
            },
            // Numbers of 32 bits: the distance to a value that follows goes through zero.
            .back => {
                const id = self.next -% (std.math.cast(u32, number.*) orelse return error.Malformed);
                if (id < self.first) number.* = self.here() - try self.ofModule(id);
            },
            .back_signed => {
                // With the lowest bit it is one that follows, or the value itself.
                if (number.* & 1 != 0) return;
                const id = self.next -% (std.math.cast(u32, number.* >> 1) orelse return error.Malformed);
                if (id < self.first) number.* = (self.here() - try self.ofModule(id)) << 1;
            },
            .metadata_back => {
                const id = self.next -% (std.math.cast(u32, number.*) orelse return error.Malformed);
                if (self.writes) {
                    number.* = self.here() -% (std.math.cast(u32, try self.splitter.metadataOf(id)) orelse return error.Malformed);
                } else if (id < self.splitter.texts.items.len + self.splitter.metadata.at.items.len) try self.splitter.useMetadata(id);
            },
            .type, .group, .attributes, .metadata, .metadata_or_none => if (self.writes) {
                try (InTable{ .splitter = self.splitter }).one(kind, number);
            } else if (try reference(kind, number.*)) |r| try self.splitter.use(r, 0),
        }
    }

    /// The number in the part of the value that has `next` in the file.
    fn here(self: *const InBody) u32 {
        return self.next - self.first + self.part_first;
    }

    fn ofModule(self: *InBody, id: u64) Error!u64 {
        if (self.writes) return self.splitter.valueOf(id);
        try self.splitter.use(.{ .kind = .value, .id = id }, 0);
        // Nothing is written of it.
        return 0;
    }
};
