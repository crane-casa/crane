//! What the private functions and variables of a program are called in its parts, and
//! which of them are one there (GitHub #1818, #1453, #1892).
//!
//! The compiler counts what has no name of its own: `mem.eql__func_21207` is one of the
//! copies of a generic function, `main.f__struct_7.g` a function of a structure that is
//! made in another, `__anon_812` a constant. One line more somewhere, and nearly every
//! number after it is another one, in every part, and LLVM would make them all again.
//! Here a number is made of what it stands for:
//!
//! - of a structure: of the name that it is in; where several are in one of that name, of what
//!   each has, and if need be of the code of its functions. Those of which nothing is different
//!   are told by who uses them. A function with a structure in it is one to the names of what that has;
//! - of a function: of its own code. What that names is in the sum by its name, another
//!   copy by its name and type alone, so that a change of one does not change the names of
//!   those that call it. The line and the column that `@src()` gives are not in the sum, nor those
//!   that a text says, as that of a check does: one line more in a file moves all that follow it
//!   there, and is no other code. Nor is what only
//!   a debugger reads, nor the processor that the program is for: a release that somebody makes
//!   for his own machine has the names of the one that a counted profile was recorded of;
//! - of a constant, and of the table of a `switch`: of its value, with all that is in it.
//!
//! Where two functions have the same name, the compiler ends the second with `.2`, and so on.
//! They are counted here in the order of who uses them, and only those that the program uses.
//!
//! Where two of one name have the same sum, what they name is looked at one step further,
//! twice, and then they are counted.
//!
//! Two that nothing at all tells apart, however far one looks, are one in the parts where
//! LLVM may have one for them: it says of each function and constant whether its address
//! means something. Crane asks for more: a function is one with another only where nothing
//! but calls names it, so that no test of a Debug build compares two addresses that are
//! different in the program that ships. Where a program has debug information they are never one,
//! because that says something else of each, and so in no release (`Choice.one_for_alike`): LLVM copies a
//! function into the only place that calls it, and one for two has two.
//!
//! A program has such names in its texts too: `@typeName`, `@src().fn_name`, what a check
//! says that was made while compiling. There the number is that of the function or the
//! structure as well, in as many digits as before. And its debug information has them all.
//! Only what is a name in the file is one in a text: whatever else looks like it stays as
//! it is.

const std = @import("std");
const records = @import("records.zig");
const split = @import("split.zig");
const copied = @import("copied.zig");
const plain_body = @import("plain_body.zig");
const Splitter = split.Splitter;
const Error = split.Error;
const Allocator = std.mem.Allocator;

/// One of the compiler's numbers in a name.
const Number = struct {
    /// Where its digits are.
    from: usize,
    to: usize,
    kind: Kind,

    const Kind = enum { function, structure, constant };
    /// The words before them (Zig 0.17.1, src/InternPool.zig `finishFuncInstance`, src/Sema.zig
    /// `setTypeName`, src/codegen/llvm.zig).
    const words: std.StaticStringMap(Kind) = .initComptime(.{ .{ "func", .function }, .{ "struct", .structure }, .{ "union", .structure }, .{ "enum", .structure }, .{ "opaque", .structure }, .{ "anon", .constant } });

    /// The first of them from `from` on.
    fn next(name: []const u8, from: usize) ?Number {
        var i = from;
        while (std.mem.indexOfPos(u8, name, i, "__")) |at| {
            i = at + 2;
            while (i < name.len and std.ascii.isLower(name[i])) i += 1;
            const kind = words.get(name[at + 2 .. i]) orelse continue;
            if (i + 1 >= name.len or name[i] != '_' or !std.ascii.isDigit(name[i + 1])) continue;
            i += 1;
            const first = i;
            while (i < name.len and std.ascii.isDigit(name[i])) i += 1;
            return .{ .from = first, .to = i, .kind = kind };
        }
        return null;
    }

    /// The letters and digits that end with it. It is given out once, so they are of one thing.
    fn run(self: Number, name: []const u8) []const u8 {
        var at = self.from;
        while (at > 0 and (std.ascii.isAlphanumeric(name[at - 1]) or name[at - 1] == '_')) at -= 1;
        return name[at..self.to];
    }

    /// Whether it is the number of what something else in the name stands in: of a structure, or of
    /// a function with a structure in it, `main.visit__func_12.Walk.each`. The name does not say more
    /// of that function than where it is: a compiler that stays makes it anew after a change, with
    /// another number, and keeps the structure by the name that it had.
    fn isOfPlace(self: Number, name: []const u8) bool {
        if (self.kind != .function) return self.kind == .structure;
        const rest = name[self.to..];
        return std.mem.startsWith(u8, rest, "__") or (rest.len > 1 and rest[0] == '.' and (std.ascii.isAlphabetic(rest[1]) or rest[1] == '_' or rest[1] == '@'));
    }

    /// The name that it is in, up to the digits.
    fn before(self: Number, name: []const u8) []const u8 {
        var at = self.from;
        while (at > 0 and (std.ascii.isAlphanumeric(name[at - 1]) or name[at - 1] == '_' or name[at - 1] == '.')) at -= 1;
        return name[at..self.from];
    }
};

/// The names, one after the other, and the texts that have one of the compiler's numbers in them:
/// those of the program by the constant's number, and those of its metadata by theirs.
pub const Names = struct {
    text: []const u8,
    texts: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    in_metadata: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
};

/// Makes the names of all of the splitter's `named`, each of which gets its place in them.
/// `table`: the file's names.
pub fn make(splitter: *Splitter, table: []const u8) Error!Names {
    var memory: std.heap.ArenaAllocator = .init(splitter.arena);
    defer memory.deinit();
    var namer: Namer = .{ .splitter = splitter, .memory = memory.allocator(), .table = table };
    try namer.look();
    if (try namer.findLiving()) {
        // What nothing uses has no say in the numbers of the others.
        _ = memory.reset(.retain_capacity);
        namer = .{ .splitter = splitter, .memory = memory.allocator(), .table = table };
        try namer.look();
    }
    try namer.findUsers();
    try namer.tellNamesakes();
    try namer.tellStructures();
    try namer.findOwners();
    try namer.findAlike();
    splitter.given = try splitter.arena.dupe(bool, namer.given[0..splitter.named.items.len]);
    try namer.joinOwners();
    for (0..steps + 1) |step| try namer.sumStep(step);
    try namer.count();
    return namer.spell();
}

/// How often two of the same sum are looked at again.
const steps = 3;

/// No value has that number.
const none = std.math.maxInt(u32);

const Namer = struct {
    splitter: *Splitter,
    /// For as long as the names are made.
    memory: Allocator,
    table: []const u8,
    /// Each structure by its run, those of them that have the same name up to the digits, and
    /// which types, functions and variables have the number of one in their names.
    structures: std.StringHashMapUnmanaged(Structure) = .empty,
    families: std.StringHashMapUnmanaged(std.ArrayList([]const u8)) = .empty,
    of_structures: std.ArrayList(OfStructure) = .empty,
    /// Which function has a number of its own, by its run.
    functions: std.StringHashMapUnmanaged(u32) = .empty,
    /// The number that each function and constant gets that had one; 0 without one.
    numbers: []u64 = &.{},
    /// Of each function the sum of its type, and of its code where that is asked for: of what it does, and of all that
    /// is written in it.
    kinds: []u64 = &.{},
    code: []u64 = &.{},
    written: []u64 = &.{},
    /// The sums of the entries of the tables.
    types: []u64 = &.{},
    groups: []u64 = &.{},
    lists: []u64 = &.{},
    /// Of those lists without the processor that the program is for: a release that somebody makes for his own has the names
    /// of the one that a counted profile was recorded of.
    lists_in_code: []u64 = &.{},
    /// Of each value of the module the sum of its record or its body without what it names, and
    /// which values that is, as places in `others`.
    own: []u64 = &.{},
    names: []Span = &.{},
    /// The same of what a function names in what it does, where its code is asked for.
    names_in_code: []Span = &.{},
    plain: ?plain_body.Body = null,
    others: std.ArrayList(u32) = .empty,
    /// Of each value whether something has its address, and does not only call it; and whether
    /// another one may be there for it.
    given: []bool = &.{},
    free: []bool = &.{},
    /// What each function and variable is called without the compiler's numbers, who names each value first by those names,
    /// and the sum of where that is (`placeOfUse`); 0 where it is not known yet.
    named_as: []u64 = &.{},
    users: []u32 = &.{},
    used_at: []u64 = &.{},
    /// Of each value the first function or variable with a name that names it itself, or `none`.
    owners: []u32 = &.{},
    /// The functions and the variables with a name, first the one that is given what several name.
    owning: std.ArrayList(u32) = .empty,
    /// Which of them each is.
    turns: []u32 = &.{},
    /// The type of what `@src()` gives (Zig 0.17.1, lib/std/lang.zig), and the constants of that
    /// type, each with its line and column.
    place: ?usize = null,
    places: std.AutoHashMapUnmanaged(u32, u64) = .empty,
    /// Of each text that says such a place the sum with it: `own` is without.
    exacts: std.AutoHashMapUnmanaged(u32, u64) = .empty,
    /// Which constants are numbers.
    integers: std.DynamicBitSetUnmanaged = .{},
    /// The sum of each variable and function at each step, with what it names as that was at the
    /// step before; 0 where it is not known yet. And those of the constants at this step.
    sums: [steps + 1][]u64 = @splat(&.{}),
    constants: []u64 = &.{},
    /// The texts with a number in them.
    texts: std.ArrayList(u32) = .empty,

    /// Functions and variables that would have one name, by that name, and the names that they get.
    namesakes: std.StringHashMapUnmanaged(Namesakes) = .empty,
    renamed: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,

    const Namesakes = struct {
        /// Whether something has the name itself, or had it. Without that the digits are its own.
        first: bool = false,
        values: std.ArrayList(u32) = .empty,
    };
    const Span = struct { from: u32 = 0, to: u32 = 0 };
    const Structure = struct {
        /// A sum of the name that it is in, and one of all that is its, in whatever order.
        in: u64,
        all: u64 = 0,
        number: u64,
        /// Whether no other has the number.
        told: bool = true,
    };
    /// Something with the number of a structure in its name.
    const OfStructure = struct { id: u32, a_type: bool, name: []const u8 };

    fn look(self: *Namer) Error!void {
        try self.learnNamesakes();
        try self.learnRuns();
        try self.sumTables();
        try self.sumConstants();
        try self.sumNamed();
    }

    // ---- What the program uses ----

    /// A compiler that stays between two changes of the source keeps what it made for what was
    /// there before. Finds what nothing uses that the program begins with; false when that is
    /// nothing.
    fn findLiving(self: *Namer) Error!bool {
        const named = self.splitter.named.items;
        const living = try self.splitter.arena.alloc(bool, named.len);
        @memset(living, false);
        const seen = try self.memory.alloc(bool, self.own.len);
        @memset(seen, false);
        var next: std.ArrayList(u32) = .empty;
        for (named, 0..) |n, value| if (!n.private) {
            seen[value] = true;
            try next.append(self.memory, @intCast(value));
        };
        // What a debugger is told names some too, and they are in the part of who tells it.
        for (0..self.splitter.metadata.at.items.len) |node| if (try self.splitter.valueInMetadata(node)) |value| {
            if (value >= seen.len) return error.Malformed;
            try self.reach(seen, &next, @intCast(value));
        };
        while (next.pop()) |value| {
            if (value < named.len) {
                living[value] = true;
            }
            for (self.namedBy(value)) |other| try self.reach(seen, &next, other);
        }
        if (std.mem.indexOfScalar(bool, living, false) == null) return false;
        self.splitter.living = living;
        return true;
    }

    fn reach(self: *Namer, seen: []bool, next: *std.ArrayList(u32), value: u32) Error!void {
        if (value >= seen.len) return error.Malformed;
        if (seen[value]) return;
        seen[value] = true;
        try next.append(self.memory, value);
    }

    fn nameOf(self: *const Namer, value: usize) Error![]const u8 {
        if (self.renamed.count() > 0) if (self.renamed.get(@intCast(value))) |name| return name;
        const place = self.splitter.named.items[value].name;
        if (place.at > self.table.len or place.len > self.table.len - place.at) return error.Malformed;
        return self.table[@intCast(place.at)..][0..@intCast(place.len)];
    }

    /// So a table of the places that a `switch` jumps to is called, and then the number of the
    /// instruction in its function, and `.2` where another function's has the same.
    const jumps = "__jmptab_";

    /// What a value is to the names.
    const Class = enum { named, copy, constant };
    fn classOf(self: *const Namer, value: usize) Error!Class {
        const n = self.splitter.named.items[value];
        const name = try self.nameOf(value);
        if (n.kind == .variable and n.part != split.nowhere and (name.len == 0 or (n.private and (std.mem.startsWith(u8, name, "__anon_") or std.mem.startsWith(u8, name, jumps))))) return .constant;
        return if (n.private and n.kind == .function and ownNumber(name) != null) .copy else .named;
    }

    /// The number at the end of a function's name, which is one of several copies then.
    fn ownNumber(name: []const u8) ?Number {
        var last: ?Number = null;
        var from: usize = 0;
        while (Number.next(name, from)) |number| : (from = number.to) last = number;
        const number = last orelse return null;
        return if (number.kind == .function and number.to == name.len) number else null;
    }

    // ---- The numbers of structures ----

    // ---- Where something is used ----

    /// Finds who names each function and variable first, by their names without the compiler's numbers. That tells two
    /// apart that have one name, and it stays when their code is another or there is one more of them.
    fn findUsers(self: *Namer) Error!void {
        const named = self.splitter.named.items;
        self.named_as = try self.zeros(named.len);
        self.used_at = try self.zeros(named.len);
        self.users = try self.memory.alloc(u32, self.own.len);
        @memset(self.users, none);
        const keys = try self.memory.alloc([2]u64, named.len);
        for (keys, named, 0..) |*key, n, value| {
            if (!try self.canOwn(value)) continue;
            const name = try self.nameOf(value);
            self.named_as[value] = @max(1, std.hash.Wyhash.hash(9, if (n.private) try self.withNumbers(name, false) else name));
            key.* = .{ self.named_as[value], self.own[value] };
        }
        var namesakes = self.namesakes.iterator();
        while (namesakes.next()) |entry| if (entry.value_ptr.first) for (entry.value_ptr.values.items) |value| {
            self.named_as[value] = @max(1, std.hash.Wyhash.hash(8, entry.key_ptr.*));
            keys[value][0] = self.named_as[value];
        };
        _ = try self.giveOwners(self.users, keys);
    }

    /// Of a function or a variable: its name, where that is its alone, and else who names it first, and which of those with
    /// its name it is there. Where two name each other it is the name.
    fn placeOfUse(self: *Namer, value: u32, depth: u32) Error!u64 {
        const is = &self.used_at[value];
        if (is.* != 0) return is.*;
        const name = self.named_as[value];
        is.* = name;
        const user = self.users[value];
        if (user == none or user == value or depth == split.deepest or name == std.hash.Wyhash.hash(9, try self.nameOf(value))) return name;
        var turn: u64 = 0;
        for (self.namedBy(user), 0..) |other, i| {
            if (other == value) break;
            if (other < self.named_as.len and self.named_as[other] == name and self.users[other] == user) turn += @intFromBool(std.mem.findScalar(u32, self.namedBy(user)[0..i], other) == null);
        }
        is.* = sum(name, &.{ try self.placeOfUse(user, depth + 1), turn });
        return is.*;
    }

    // ---- Those of one name ----

    fn learnNamesakes(self: *Namer) Error!void {
        const s = self.splitter;
        for (s.named.items, 0..) |n, value| if (n.private and s.lives(value)) {
            const name = try self.nameOf(value);
            const digits = digitsOf(name);
            if (std.mem.startsWith(u8, name, jumps)) continue;
            if (digits.len == 0 or digits.len + 1 >= name.len or name[name.len - digits.len - 1] != '.') continue;
            const others = try self.namesakes.getOrPutValue(self.memory, name[0 .. name.len - digits.len - 1], .{});
            try others.value_ptr.values.append(self.memory, @intCast(value));
        };
        if (self.namesakes.count() == 0) return;
        for (s.named.items, 0..) |n, value| if (self.namesakes.getPtr(try self.nameOf(value))) |others| {
            others.first = true;
            if (n.private and s.lives(value)) try others.values.append(self.memory, @intCast(value));
        };
    }

    /// Gives each its name, once the code is known.
    fn tellNamesakes(self: *Namer) Error!void {
        var it = self.namesakes.iterator();
        while (it.next()) |entry| if (entry.value_ptr.first) {
            const values = entry.value_ptr.values.items;
            for (values) |value| _ = try self.placeOfUse(value, 0);
            std.mem.sortUnstable(u32, values, self, struct {
                fn before(namer: *const Namer, a: u32, b: u32) bool {
                    if (namer.used_at[a] != namer.used_at[b]) return namer.used_at[a] < namer.used_at[b];
                    const x = namer.sumOfCode(a);
                    const y = namer.sumOfCode(b);
                    return if (x != y) x < y else a < b;
                }
            }.before);
            for (values, 0..) |value, i| {
                const name = if (i == 0) entry.key_ptr.* else try std.fmt.allocPrint(self.memory, "{s}.{d}", .{ entry.key_ptr.*, i + 1 });
                try self.renamed.put(self.memory, value, name);
            }
        };
        it = self.namesakes.iterator();
        while (it.next()) |entry| if (entry.value_ptr.first) for (entry.value_ptr.values.items) |value| try self.sumOfName(value);
    }

    fn learnRuns(self: *Namer) Error!void {
        const s = self.splitter;
        for (s.named.items, 0..) |n, value| if (n.private and s.lives(value)) {
            const name = try self.nameOf(value);
            if (try self.classOf(value) == .copy) try self.functions.put(self.memory, ownNumber(name).?.run(name), @intCast(value));
            try self.learnStructures(.{ .id = @intCast(value), .a_type = false, .name = name });
        };
        for (s.types.at.items, 0..) |at, id| {
            const fields = try s.again(&s.types, at);
            if (fields[0] != records.type_code.structure_name) continue;
            const name = try self.textOf(fields[1..]);
            if (std.mem.eql(u8, name, "lang.SourceLocation")) self.place = id;
            try self.learnStructures(.{ .id = @intCast(id), .a_type = true, .name = name });
        }
    }

    fn learnStructures(self: *Namer, of: OfStructure) Error!void {
        var from: usize = 0;
        var has = false;
        while (Number.next(of.name, from)) |number| : (from = number.to) {
            if (!number.isOfPlace(of.name)) continue;
            has = true;
            const run = number.run(of.name);
            const known = try self.structures.getOrPut(self.memory, run);
            if (known.found_existing) continue;
            const before = try self.withNumbers(number.before(of.name), false);
            const in = std.hash.Wyhash.hash(0, before);
            const family = try self.families.getOrPutValue(self.memory, before, .empty);
            try family.value_ptr.append(self.memory, run);
            known.value_ptr.* = .{ .in = in, .number = in, .told = family.value_ptr.items.len == 1 };
            if (family.value_ptr.items.len == 2) self.structures.getPtr(family.value_ptr.items[0]).?.told = false;
        }
        if (has) try self.of_structures.append(self.memory, of);
    }

    /// What more is asked of structures that nothing told apart yet: what they have and what type
    /// it is of, then the code, then the code with the numbers that the others got.
    const looks = 3;

    /// Tells the structures apart that have the same name up to the digits, by as little of what
    /// they are as it takes. The compiler counts them in the order in which it comes to them.
    fn tellStructures(self: *Namer) Error!void {
        var open: std.ArrayList([]const u8) = .empty;
        var families = self.families.valueIterator();
        while (families.next()) |family| if (family.items.len > 1) try open.appendSlice(self.memory, family.items);
        if (open.items.len == 0) return;
        var met: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        try met.ensureTotalCapacity(self.memory, @intCast(open.items.len));
        for (0..looks) |round| {
            for (open.items) |run| self.structures.getPtr(run).?.all = 0;
            for (self.of_structures.items) |of| {
                var is: u64 = 0;
                var from: usize = 0;
                while (Number.next(of.name, from)) |number| : (from = number.to) if (number.isOfPlace(of.name)) {
                    const structure = self.structures.getPtr(number.run(of.name)).?;
                    if (structure.told) continue;
                    if (is == 0) is = try self.sumOfWhatItHas(of, round > 0);
                    structure.all +%= is;
                };
            }
            met.clearRetainingCapacity();
            for (open.items) |run| {
                const structure = self.structures.getPtr(run).?;
                structure.number = sum(structure.in, &.{ round, structure.all });
                const times = met.getOrPutAssumeCapacity(structure.number);
                times.value_ptr.* = if (times.found_existing) times.value_ptr.* + 1 else 1;
            }
            var left: usize = 0;
            for (open.items) |run| {
                const structure = self.structures.getPtr(run).?;
                structure.told = met.get(structure.number).? == 1;
                if (structure.told) continue;
                open.items[left] = run;
                left += 1;
            }
            open.shrinkRetainingCapacity(left);
            if (left == 0) break;
            try self.nameStructures();
        }
        // Those that nothing else tells apart have the number of where what they have is used, and where that is one place they
        // are counted.
        for (open.items) |run| self.structures.getPtr(run).?.all = std.math.maxInt(u64);
        for (self.of_structures.items) |of| {
            var from: usize = 0;
            while (Number.next(of.name, from)) |number| : (from = number.to) if (!of.a_type and number.isOfPlace(of.name)) {
                const structure = self.structures.getPtr(number.run(of.name)).?;
                if (!structure.told) structure.all = @min(structure.all, try self.placeOfUse(of.id, 0));
            };
        }
        std.mem.sortUnstable([]const u8, open.items, {}, isBefore);
        met.clearRetainingCapacity();
        for (open.items) |run| {
            const structure = self.structures.getPtr(run).?;
            structure.number = sum(structure.number, &.{structure.all});
            const times = met.getOrPutAssumeCapacity(structure.number);
            times.value_ptr.* = if (times.found_existing) times.value_ptr.* + 1 else 0;
            structure.number = sum(structure.number, &.{times.value_ptr.*});
        }
        try self.nameStructures();
    }

    fn sumOfWhatItHas(self: *Namer, of: OfStructure, code: bool) Error!u64 {
        const is = @max(1, std.hash.Wyhash.hash(5, try self.withNumbers(of.name, false)));
        if (of.a_type) return sum(is, &.{self.types[of.id]});
        return sum(is, &.{ self.kinds[of.id], if (code) self.sumOfCode(of.id) else 0 });
    }

    /// Of a function's type and code, with all that the code names.
    fn sumOfCode(self: *const Namer, value: u32) u64 {
        var is = sum(self.kinds[value], &.{self.code[value]});
        const names = self.namedInCode(value);
        for (names, 0..) |other, i| if (!self.isLength(names, i)) {
            is = sum(is, &.{self.own[other]});
        };
        return is;
    }

    /// What has the number of a structure in its name or in its text, with the number that it has
    /// now.
    fn nameStructures(self: *Namer) Error!void {
        const s = self.splitter;
        for (self.of_structures.items) |of| if (!of.a_type) try self.sumOfName(of.id);
        for (self.texts.items) |constant| {
            const fields = try s.again(&s.constants, s.constants.at.items[constant]);
            _ = try self.nameInText(fields[1..], false);
            try self.sumConstant(@intCast(s.named.items.len + constant), fields);
        }
    }

    /// Of a function or a variable with a name.
    fn sumOfName(self: *Namer, value: u32) Error!void {
        const name = try self.nameOf(value);
        const is = @max(1, std.hash.Wyhash.hash(2, if (self.splitter.named.items[value].private) try self.withNumbers(name, true) else name));
        if (try self.classOf(value) == .copy) {
            // Its name and its type at first, and then its code.
            self.sums[0][value] = sum(is, &.{self.kinds[value]});
            self.own[value] = sum(self.sums[0][value], &.{self.code[value]});
        } else {
            self.own[value] = is;
            for (self.sums) |of_step| of_step[value] = is;
        }
    }

    /// `name` with those numbers in it that the structures have now, when they are known, and a 0
    /// for each other one.
    fn withNumbers(self: *Namer, name: []const u8, known: bool) Error![]u8 {
        var text: std.ArrayList(u8) = .empty;
        var from: usize = 0;
        while (Number.next(name, from)) |number| : (from = number.to) {
            try text.appendSlice(self.memory, name[from..number.from]);
            const is = if (known and number.isOfPlace(name)) self.structures.get(number.run(name)) else null;
            if (is) |of| writeDigits(try text.addManyAsSlice(self.memory, digits_of_number), of.number) else try text.append(self.memory, '0');
        }
        try text.appendSlice(self.memory, name[from..]);
        return text.items;
    }

    fn digitsOf(run: []const u8) []const u8 {
        var at = run.len;
        while (at > 0 and std.ascii.isDigit(run[at - 1])) at -= 1;
        return run[at..];
    }

    fn isBefore(_: void, a: []const u8, b: []const u8) bool {
        const x = digitsOf(a);
        const y = digitsOf(b);
        return if (x.len != y.len) x.len < y.len else std.mem.lessThan(u8, x, y);
    }

    /// The last digits of `number`, as many as there is room for.
    fn writeDigits(digits: []u8, number: u64) void {
        var rest = number;
        var i = digits.len;
        while (i > 0) {
            i -= 1;
            digits[i] = '0' + @as(u8, @intCast(rest % 10));
            rest /= 10;
        }
    }

    fn textOf(self: *Namer, letters: []const u64) Error![]u8 {
        const text = try self.memory.alloc(u8, letters.len);
        for (text, letters) |*c, letter| c.* = std.math.cast(u8, letter) orelse return error.Malformed;
        return text;
    }

    // ---- The sums ----

    /// Never 0, which stands for none.
    fn sum(seed: u64, fields: []const u64) u64 {
        return @max(1, std.hash.Wyhash.hash(seed, std.mem.sliceAsBytes(fields)));
    }

    fn zeros(self: *Namer, n: usize) Error![]u64 {
        const all = try self.memory.alloc(u64, n);
        @memset(all, 0);
        return all;
    }

    fn sumTables(self: *Namer) Error!void {
        const s = self.splitter;
        self.types = try self.zeros(s.types.at.items.len);
        for (0..self.types.len) |i| _ = try self.sumOfType(i, 0);
        self.groups = try self.zeros(s.groups.at.items.len);
        const in_code = try self.zeros(s.groups.at.items.len);
        for (self.groups, in_code, 0..) |*is, *without, id| {
            try s.readGroup(id);
            const fields = s.entry.items;
            fields[1] = 0;
            try records.ofGroup(fields, InTable{ .namer = self });
            is.* = sum(0, fields);
            without.* = sum(0, fields[0..try records.withoutProcessor(fields)]);
        }
        self.lists = try self.zeros(s.lists.at.items.len);
        self.lists_in_code = try self.zeros(s.lists.at.items.len);
        for ([_][]u64{ self.lists, self.lists_in_code }, [_][]const u64{ self.groups, in_code }) |lists, groups| for (lists, s.lists.at.items) |*is, at| {
            const fields = try s.again(&s.lists, at);
            try records.ofList(fields, InTable{ .namer = self, .groups = groups });
            is.* = sum(0, fields);
        };
    }

    /// Without its name. It may have one in it that follows it.
    fn sumOfType(self: *Namer, id: u64, depth: u32) Error!u64 {
        if (id >= self.types.len or depth > split.deepest) return error.Malformed;
        const is = &self.types[@intCast(id)];
        if (is.* == 0) {
            try self.splitter.readType(id);
            const fields = try self.memory.dupe(u64, self.splitter.entry.items);
            try records.ofType(fields, InType{ .namer = self, .depth = depth + 1 });
            is.* = sum(0, fields);
        }
        return is.*;
    }

    fn sumConstants(self: *Namer) Error!void {
        const s = self.splitter;
        const first = s.named.items.len;
        const all = first + s.constants.at.items.len;
        self.own = try self.zeros(all);
        self.names = try self.memory.alloc(Span, all);
        @memset(self.names, .{});
        self.given = try self.memory.alloc(bool, all);
        @memset(self.given, false);
        self.free = try self.memory.alloc(bool, all);
        @memset(self.free[0..first], false);
        // A constant is its value.
        @memset(self.free[first..], true);
        self.owners = try self.memory.alloc(u32, all);
        @memset(self.owners, none);
        self.constants = try self.zeros(s.constants.at.items.len);
        self.integers = try .initEmpty(self.memory, s.constants.at.items.len);
        for (s.constants.at.items, s.typed.items, first..) |at, of_type, value| {
            const fields = try s.again(&s.constants, at);
            const from: u32 = @intCast(self.others.items.len);
            const is_place = of_type == self.place and fields[0] == records.constant_code.aggregate and fields.len > 2;
            if (fields[0] == records.constant_code.integer) self.integers.set(value - first);
            if (records.isText(fields[0])) {
                if (try self.nameInText(fields[1..], true)) try self.texts.append(self.memory, @intCast(value - first));
            } else {
                try records.ofConstant(fields, InTable{ .namer = self });
                for (self.others.items[from..]) |other| self.given[other] = true;
            }
            try self.sumConstant(@intCast(value), fields);
            self.names[value] = .{ .from = from, .to = @intCast(self.others.items.len) };
            // The line and the column are the last two that it names.
            if (is_place) try self.places.put(self.memory, @intCast(value), try self.numberOf(self.others.items[self.others.items.len - 2]) << 32 | try self.numberOf(self.others.items[self.others.items.len - 1]));
        }
    }

    /// Of a constant with what its record says, `fields`.
    fn sumConstant(self: *Namer, value: u32, fields: []u64) Error!void {
        const exactly = sum(try self.sumOfType(self.splitter.typed.items[value - self.splitter.named.items.len], 0), fields);
        self.own[value] = exactly;
        if (!records.isText(fields[0])) return;
        const rest = withoutPlaces(fields) orelse return;
        try self.exacts.put(self.memory, value, exactly);
        // Nor is its type, which says how long it is.
        self.own[value] = sum(4, rest);
    }

    /// A text that says where something stands in the source, `dom:tree.zig:98:13 in remove`, without the line and the
    /// column: they are others with each line above them. Null for any other. Its letters move up in `fields`.
    fn withoutPlaces(fields: []u64) ?[]const u64 {
        var to: usize = 0;
        var i: usize = 0;
        while (i < fields.len) {
            fields[to] = fields[i];
            to += 1;
            i += 1;
            if (!isSource(fields[0..to])) continue;
            const line = digitsAt(fields, i);
            const column = digitsAt(fields, i + line);
            if (line > 0 and column > 0) i += line + column;
        }
        return if (to < fields.len) fields[0..to] else null;
    }

    fn isSource(letters: []const u64) bool {
        const ending = ".zig";
        if (letters.len < ending.len) return false;
        for (letters[letters.len - ending.len ..], ending) |letter, c| if (letter != c) return false;
        return true;
    }

    /// How many letters a `:` and the digits after it are at `from`; 0 where there are none.
    fn digitsAt(letters: []const u64, from: usize) usize {
        if (from >= letters.len or letters[from] != ':') return 0;
        var to = from + 1;
        while (to < letters.len and letters[to] >= '0' and letters[to] <= '9') to += 1;
        return if (to > from + 1) to - from else 0;
    }

    /// The bits of a small number among the constants.
    fn numberOf(self: *Namer, value: u32) Error!u64 {
        const s = self.splitter;
        const id = value -% s.named.items.len;
        if (id >= s.constants.at.items.len) return error.Malformed;
        const fields = try s.again(&s.constants, s.constants.at.items[id]);
        return if (fields.len == 2) fields[1] & std.math.maxInt(u32) else 0;
    }

    /// The structure, or the function with one in it, that this number is of; null for any other.
    fn placeIn(self: *const Namer, number: Number, name: []const u8) ?Structure {
        return if (number.isOfPlace(name)) self.structures.get(number.run(name)) else null;
    }

    /// Leaves the number of a function out of a text and names the function, if `names`; that of a
    /// structure is the new one. False when it has none.
    fn nameInText(self: *Namer, letters: []u64, names: bool) Error!bool {
        // Most have no `__`, and some are no text.
        var found = false;
        for (letters[0..letters.len -| 1], 1..) |letter, i| {
            if (letter == '_' and letters[i] == '_') found = true;
            if (letter > 255) return false;
        }
        if (!found or letters[letters.len - 1] > 255) return false;
        const text = try self.textOf(letters);
        found = false;
        var from: usize = 0;
        while (Number.next(text, from)) |number| : (from = number.to) {
            const of = letters[number.from..number.to];
            const run = number.run(text);
            if (self.placeIn(number, text)) |is| {
                const digits = try self.memory.alloc(u8, of.len);
                writeDigits(digits, is.number);
                for (of, digits) |*letter, digit| letter.* = digit;
            } else if (self.functions.get(run)) |function| {
                if (names) try self.others.append(self.memory, function);
                @memset(of, '0');
            } else continue;
            found = true;
        }
        return found;
    }

    /// What is named is what its name says. A copy is its name and its type at first, and then its
    /// code; a constant without a name its record and its value.
    fn sumNamed(self: *Namer) Error!void {
        const s = self.splitter;
        for (&self.sums) |*of_step| of_step.* = try self.zeros(s.named.items.len);
        self.kinds = try self.zeros(s.named.items.len);
        self.code = try self.zeros(s.named.items.len);
        self.written = try self.zeros(s.named.items.len);
        self.names_in_code = try self.memory.alloc(Span, s.named.items.len);
        @memset(self.names_in_code, .{});
        // A structure is told by the code of its functions too.
        const asked = try self.memory.alloc(bool, s.named.items.len);
        @memset(asked, false);
        for (self.of_structures.items) |of| if (!of.a_type) {
            asked[of.id] = true;
        };
        // And so are those of one name.
        var namesakes = self.namesakes.valueIterator();
        while (namesakes.next()) |others| for (others.values.items) |value| {
            asked[value] = true;
        };
        for (s.named.items, 0..) |n, value| {
            if (!s.lives(value)) continue;
            const class = try self.classOf(value);
            const from: u32 = @intCast(self.others.items.len);
            if (class == .constant) {
                try s.readAt(n.at);
                const fields = s.fields.items;
                fields[1] = 0;
                // Whether it has a name: each part has its own of those without one.
                fields[2] = @intFromBool(fields[2] != 0);
                fields[1 + split.variable_field.value] = 0;
                fields[1 + split.type_field] = try self.sumOfType(fields[1 + split.type_field], 0);
                self.written[value] = sum(0, fields);
                if (self.exacts.contains(@intCast(n.of))) fields[1 + split.type_field] = 0;
                fields[1 + split.variable_field.linkage] = ofItsFile(fields[1 + split.variable_field.linkage]);
                self.own[value] = sum(1, fields);
                try self.others.append(self.memory, @intCast(n.of));
                self.free[value] = n.constant and n.attachment == 0;
            } else {
                if (n.kind == .function and n.part != split.nowhere and (class == .copy or asked[value])) {
                    try s.readAt(n.at);
                    const fields = s.fields.items;
                    self.kinds[value] = try self.sumOfType(fields[1 + split.type_field], 0);
                    // All that the record says, but for the name's place.
                    @memset(fields[1..3], 0);
                    fields[1 + split.type_field] = 0;
                    const attributes = &fields[1 + split.function_field.attributes];
                    var without = attributes.*;
                    try (InTable{ .namer = self, .lists = self.lists_in_code }).one(.attributes, &without);
                    try (InTable{ .namer = self }).one(.attributes, attributes);
                    self.free[value] = s.one_for_alike and class == .copy and n.unnamed and n.attachment == 0;
                    self.written[value] = sum(0, fields);
                    fields[1 + split.function_field.linkage] = ofItsFile(fields[1 + split.function_field.linkage]);
                    attributes.* = without;
                    self.code[value] = sum(0, fields);
                    try self.walk(value, &self.written[value]);
                }
                try self.sumOfName(@intCast(value));
            }
            switch (n.kind) {
                .function => if (class != .copy and n.part != split.nowhere and !asked[value]) try self.learnGiven(value),
                .variable, .alias => if (n.of < self.given.len) {
                    self.given[@intCast(n.of)] = true;
                    if (class == .named) try self.others.append(self.memory, @intCast(n.of));
                },
            }
            self.names[value] = .{ .from = from, .to = @intCast(self.others.items.len) };
            if (self.code[value] == 0) continue;
            try self.sumWhatItDoes(value, &self.code[value]);
            self.names_in_code[value] = .{ .from = self.names[value].to, .to = @intCast(self.others.items.len) };
            // Its sum was made before that of its code.
            try self.sumOfName(@intCast(value));
        }
    }

    /// What only its file knows has a name in the program that ships with debug information, and none without.
    fn ofItsFile(linkage: u64) u64 {
        return if (linkage == split.linkage.private) split.linkage.internal else linkage;
    }

    /// Adds what a function does to `total`, whatever a debugger is told of it: a release without debug information has the
    /// same names as the one that a counted profile was recorded of.
    fn sumWhatItDoes(self: *Namer, value: usize, total: *u64) Error!void {
        const s = self.splitter;
        if (self.plain == null) self.plain = .{ .memory = self.memory };
        const plain = &self.plain.?;
        try plain.learn(s, value);
        const width = s.bodies.items[@intCast(s.named.items[value].of)].in.width;
        for (plain.order.items) |here| {
            const block = plain.blocks.items[here];
            var visitor: InPlain = .{ .namer = self, .plain = plain, .next = block.next };
            s.reader.at = block.at;
            while (true) {
                const id = s.reader.bits(width);
                if (id == 1) {
                    s.reader.at = (try split.enter(&s.reader)).end;
                    continue;
                }
                try s.of_bodies.read(&s.reader, id, s.arena, &s.fields);
                const fields = s.fields.items;
                if (records.isLocation(fields[0])) continue;
                const is_last = records.isEnd(fields[0]);
                const made = try s.madeBy(fields);
                const is_nothing = made.metadata != null or records.isAnother(fields) or (records.isJump(fields) and plain.isPiece(@intCast(fields[1])));
                if (!is_nothing) {
                    for (0..fields.len) |i| if (records.isBlock(fields, i)) {
                        fields[i] = try plain.numberOfBlock(fields[i]);
                    };
                    try records.ofBody(fields, null, &visitor);
                    total.* = sum(total.*, fields);
                }
                visitor.next += @intFromBool(made.a_value);
                if (is_last) break;
            }
        }
    }

    /// Whose addresses a function has.
    fn learnGiven(self: *Namer, value: usize) Error!void {
        return self.walk(value, null);
    }

    /// All that is written in a function, but for where it is in the source.
    fn walk(self: *Namer, value: usize, total: ?*u64) Error!void {
        const s = self.splitter;
        const body = s.bodies.items[@intCast(s.named.items[value].of)];
        const first = s.firstOfBody();
        var visitor: InBody = .{ .namer = self, .function = @intCast(value), .sums = total != null, .first = first, .next = first + (try s.typeOfFunction(value)).arguments };
        s.reader.at = body.in.at;
        while (true) {
            if (s.reader.at >= body.in.end) return error.Malformed;
            const id = s.reader.bits(body.in.width);
            switch (id) {
                0 => return,
                1 => {
                    const inner = try split.enter(&s.reader);
                    if (inner.block == split.block.names_in_body) {
                        if (total) |is| try self.sumOfNames(inner.width, is);
                    } else if (s.reader.bits(inner.width) != 0) self.free[value] = false; // Its metadata are in no sum.
                    s.reader.at = inner.end;
                },
                2 => return error.UnknownTable,
                else => {
                    try s.of_bodies.read(&s.reader, id, s.arena, &s.fields);
                    const fields = s.fields.items;
                    if (records.isLocation(fields[0])) continue;
                    const made = try s.madeBy(fields);
                    visitor.called = if (fields[0] == records.body_code.call) @intFromPtr(fields.ptr + 1 + try records.calledType(fields)) else 0;
                    try records.ofBody(fields, made.metadata, &visitor);
                    if (total) |is| is.* = sum(is.*, fields);
                    visitor.next += @intFromBool(made.a_value);
                },
            }
        }
    }

    /// The names of a body's blocks, whose block was entered.
    fn sumOfNames(self: *Namer, width: u7, total: *u64) Error!void {
        const s = self.splitter;
        while (true) {
            const id = s.reader.bits(width);
            if (id == 0) return;
            if (id < 3) return error.UnknownTable;
            try s.of_names.read(&s.reader, id, s.arena, &s.fields);
            total.* = sum(total.*, s.fields.items);
        }
    }

    // ---- Whose a constant is ----

    /// Gives each constant that the compiler made to who names it first: a function, or a
    /// variable with a name. So it is in one part with the code that it was made for, and where
    /// that changes no other part does. A constant that only others name goes with them.
    fn findOwners(self: *Namer) Error!void {
        const named = self.splitter.named.items;
        // Who is first is said by the names, and by the code of those that have the same one: the
        // order in the file is that in which the compiler came to them.
        const keys = try self.memory.alloc([2]u64, named.len);
        for (keys, named, 0..) |*key, n, value| {
            if (!try self.canOwn(value)) continue;
            const name = try self.nameOf(value);
            key.* = .{ std.hash.Wyhash.hash(4, if (n.private) try self.withNumbers(name, true) else name), self.own[value] };
        }
        self.owning = try self.giveOwners(self.owners, keys);
    }

    fn canOwn(self: *const Namer, value: usize) Error!bool {
        const n = self.splitter.named.items[value];
        return self.splitter.lives(value) and n.kind != .alias and n.part != split.nowhere and try self.classOf(value) != .constant;
    }

    /// Gives each value to the first that names it, in the order of `keys`, which is returned.
    fn giveOwners(self: *Namer, owners: []u32, keys: []const [2]u64) Error!std.ArrayList(u32) {
        const named = self.splitter.named.items;
        var owning: std.ArrayList(u32) = .empty;
        for (named, 0..) |n, value| if (try self.canOwn(value)) {
            try owning.append(self.memory, @intCast(value));
            if (n.kind == .variable and n.of >= owners.len) return error.Malformed;
        };
        std.mem.sortUnstable(u32, owning.items, keys, struct {
            fn before(of: []const [2]u64, a: u32, b: u32) bool {
                for (of[a], of[b]) |x, y| if (x != y) return x < y;
                return a < b;
            }
        }.before);
        for (owning.items) |owner| for (self.namedBy(owner)) |value| {
            if (owners[value] == none) owners[value] = owner;
        };
        // What was given to somebody gives him all that it names and that nobody has.
        var next: std.ArrayList(u32) = .empty;
        for (owning.items) |owner| {
            for (self.namedBy(owner)) |value| if (owners[value] == owner) try next.append(self.memory, value);
            while (next.pop()) |value| {
                if (value < named.len and try self.classOf(value) != .constant) continue;
                for (self.namedBy(value)) |other| if (owners[other] == none) {
                    owners[other] = owner;
                    try next.append(self.memory, other);
                };
            }
        }
        return owning;
    }

    /// The same in what a function does; of any other value all.
    fn namedInCode(self: *const Namer, value: usize) []const u32 {
        const span = self.spanInCode(value);
        return self.others.items[span.from..span.to];
    }

    fn spanInCode(self: *const Namer, value: usize) Span {
        return if (value < self.code.len and self.code[value] != 0) self.names_in_code[value] else self.names[value];
    }

    /// The values that `value` names, each as often as it does.
    fn namedBy(self: *const Namer, value: usize) []const u32 {
        const span = self.names[value];
        return self.others.items[span.from..span.to];
    }

    /// Of several constants that are one in the parts, the first owner of any has it.
    fn joinOwners(self: *Namer) Error!void {
        const named = self.splitter.named.items.len;
        self.turns = try self.memory.alloc(u32, named);
        @memset(self.turns, none);
        for (self.owning.items, 0..) |owner, turn| self.turns[owner] = @intCast(turn);
        const owners = try self.splitter.arena.alloc(u32, named);
        for (owners, 0..) |*is, value| is.* = if (self.splitter.lives(value) and try self.classOf(value) == .constant) self.owners[value] else none;
        for (owners, self.splitter.alike.values[0..named]) |owner, first| {
            if (owner != none and (owners[first] == none or self.turns[owner] < self.turns[owners[first]])) owners[first] = owner;
        }
        self.splitter.owners = owners;
    }

    // ---- What is the same ----

    /// Finds for each entry of the tables the first that says the same: that one is in the parts
    /// for all of them. The compiler makes one copy of a generic function for each type, and
    /// many of them are the same code, as the types are the same to LLVM.
    fn findAlike(self: *Namer) Error!void {
        const values = try self.sumsOfValues();
        self.splitter.alike = .{ .types = try self.firsts(self.types), .groups = try self.firsts(self.groups), .lists = try self.firsts(self.lists), .values = try self.firsts(values), .living = self.splitter.living };
    }

    fn firsts(self: *Namer, sums: []const u64) Error![]const u32 {
        const all = try self.splitter.arena.alloc(u32, sums.len);
        var met: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        try met.ensureTotalCapacity(self.memory, @intCast(sums.len));
        for (sums, all, 0..) |is, *first, i| {
            const known = met.getOrPutAssumeCapacity(is);
            if (!known.found_existing) known.value_ptr.* = @intCast(i);
            first.* = known.value_ptr.*;
        }
        return all;
    }

    /// A sum of each value of the module that only those have for which one can be there. Two are
    /// the same until something tells them apart: at first what they are, then what those are
    /// that they name, and so on until a round tells nothing more apart. So two that call
    /// themselves, or each other, are the same when all else is.
    fn sumsOfValues(self: *Namer) Error![]u64 {
        const all = try self.memory.alloc(u64, self.own.len);
        // Those of which there is another like it.
        var open: std.ArrayList(u32) = .empty;
        for (all, 0..) |*is, value| {
            if (self.free[value] and !(self.given[value] and self.isFunction(value))) {
                is.* = self.exact(@intCast(value));
                try open.append(self.memory, @intCast(value));
            } else is.* = sum(3, &.{value});
        }
        var met: std.AutoHashMapUnmanaged(u64, bool) = .empty;
        try met.ensureTotalCapacity(self.memory, @intCast(open.items.len));
        const of_round = try self.memory.alloc(u64, open.items.len);
        // How many of those that are open were different, and how many are no more.
        var different: usize = 0;
        while (true) {
            met.clearRetainingCapacity();
            for (open.items) |value| {
                const known = met.getOrPutAssumeCapacity(all[value]);
                known.value_ptr.* = known.found_existing;
            }
            if (met.count() == different) return all;
            different = 0;
            var it = met.valueIterator();
            while (it.next()) |several| different += @intFromBool(several.*);
            var left: usize = 0;
            for (open.items) |value| if (met.get(all[value]).?) {
                open.items[left] = value;
                left += 1;
            };
            open.shrinkRetainingCapacity(left);
            for (open.items, of_round[0..left]) |value, *is| {
                is.* = self.exact(value);
                const span = self.names[value];
                for (span.from..span.to) |i| is.* = sum(is.*, &.{all[self.others.items[i]]});
            }
            for (open.items, of_round[0..left]) |value, is| all[value] = is;
        }
    }

    /// Of all that is written in it: one is there for another only where that is the same.
    fn exact(self: *const Namer, value: u32) u64 {
        return if (value < self.written.len) sum(self.own[value], &.{self.written[value]}) else self.exacts.get(value) orelse self.own[value];
    }

    fn isFunction(self: *const Namer, value: usize) bool {
        const named = self.splitter.named.items;
        return value < named.len and named[value].kind == .function;
    }

    /// The sums of the copies at the next step, and of the constants at this one.
    fn sumStep(self: *Namer, step: usize) Error!void {
        const named = self.splitter.named.items.len;
        @memset(self.constants, 0);
        for (0..named) |value| _ = try self.sumOf(@intCast(value), step, 0);
        if (step == steps) return;
        for (self.sums[step + 1], 0..) |*is, value| if (is.* == 0 and try self.classOf(value) == .copy) {
            is.* = try self.withOthers(value, step, 0);
        };
    }

    fn sumOf(self: *Namer, value: u32, step: usize, depth: u32) Error!u64 {
        const named = self.splitter.named.items.len;
        const is = if (value < named) &self.sums[step][value] else if (value < self.own.len) &self.constants[value - named] else return error.Malformed;
        if (is.* != 0) return is.*;
        // One that is in itself is what it is without that.
        is.* = self.own[value];
        // As deep as nothing is that somebody wrote.
        if (depth < split.deepest) is.* = try self.withOthers(value, step, depth);
        return is.*;
    }

    fn withOthers(self: *Namer, value: usize, step: usize, depth: u32) Error!u64 {
        var is = self.own[value];
        const span = self.spanInCode(value);
        const to = if (self.places.contains(@intCast(value))) span.to - 2 else span.to;
        for (span.from..to) |i| if (!self.isLength(self.others.items[span.from..span.to], i - span.from)) {
            is = sum(is, &.{try self.sumOf(self.others.items[i], step, depth + 1)});
        };
        return is;
    }

    /// Whether the number at `i` of what a value names says how long the text before it is, and that one says a line: it is
    /// another where the line has a digit more.
    fn isLength(self: *const Namer, names: []const u32, i: usize) bool {
        const named = self.splitter.named.items;
        if (i == 0 or names[i] < named.len or names[i - 1] >= named.len) return false;
        const text = named[names[i - 1]];
        return text.kind == .variable and self.exacts.contains(@intCast(@min(text.of, none))) and self.integers.isSet(names[i] - named.len);
    }

    // ---- The names ----

    /// Gives each copy and each constant its number.
    fn count(self: *Namer) Error!void {
        const named = self.splitter.named.items.len;
        const alike = self.splitter.alike.values;
        self.numbers = try self.zeros(named);
        defer for (self.numbers, alike[0..named]) |*number, first| {
            number.* = self.numbers[first];
        };
        var open: std.ArrayList(u32) = .empty;
        for (0..named) |value| if (alike[value] == value and self.splitter.lives(value) and try self.classOf(value) != .named) try open.append(self.memory, @intCast(value));
        var met: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        // Those that nothing tells apart have one sum at the last step. They get their numbers at the first step at which no
        // other has theirs.
        const Several = struct { value: u32, is: u64 };
        var several: std.ArrayList(Several) = .empty;
        var alike_at_last: std.AutoHashMapUnmanaged(u64, u32) = .empty;
        for (open.items) |value| {
            const times = try alike_at_last.getOrPutValue(self.memory, try self.sumAt(value, steps - 1), 0);
            times.value_ptr.* += 1;
        }
        for (0..steps) |step| {
            met.clearRetainingCapacity();
            for (open.items) |value| {
                const times = try met.getOrPut(self.memory, try self.sumAt(value, step));
                times.value_ptr.* = if (times.found_existing) times.value_ptr.* + 1 else 1;
            }
            var left: usize = 0;
            for (open.items) |value| {
                const is = try self.sumAt(value, step);
                const times = met.get(is).?;
                if (times == 1) {
                    self.numbers[value] = is;
                } else if (times == alike_at_last.get(try self.sumAt(value, steps - 1)).?) {
                    try several.append(self.memory, .{ .value = value, .is = is });
                } else {
                    open.items[left] = value;
                    left += 1;
                }
            }
            open.shrinkRetainingCapacity(left);
        }
        met.clearRetainingCapacity();
        // The places of one function are counted from its beginning, whatever stands before it.
        std.mem.sort(Several, several.items, self, struct {
            fn before(namer: *const Namer, a: Several, b: Several) bool {
                const x = namer.placeOf(a.value);
                const y = namer.placeOf(b.value);
                return if (x != y) x < y else namer.turnOf(a.value) < namer.turnOf(b.value);
            }
        }.before);
        // Each has a number of who names it first. Were they counted, one more of them gave all behind it another name, and
        // with it another code to whoever calls one of those: of 2,900 functions that were others after a landing 2,300
        // were so (GitHub #2201).
        var left: Left = .empty;
        for (several.items) |one| {
            if (self.placeOf(one.value) != 0 or self.owners[one.value] == none) {
                const times = try met.getOrPutValue(self.memory, one.is, 0);
                self.numbers[one.value] = if (times.value_ptr.* == 0) one.is else sum(one.is, &.{times.value_ptr.*});
                times.value_ptr.* += 1;
            } else try left.put(self.memory, one.value, one.is);
        }
        for (several.items) |one| try self.countByOwner(&left, one.value, 0);
        met.clearRetainingCapacity();
        for (several.items) |one| {
            const number = &self.numbers[one.value];
            while ((try met.getOrPut(self.memory, number.*)).found_existing) number.* = sum(number.*, &.{1});
        }
    }

    /// What nothing tells apart and has no number yet, and the sum that all like it have.
    const Left = std.AutoHashMapUnmanaged(u32, u64);

    /// Gives `value` the number of its first owner, and of which of the owner's own of its kind it is.
    fn countByOwner(self: *Namer, left: *const Left, value: u32, depth: u32) Error!void {
        const is = left.get(value) orelse return;
        if (self.numbers[value] != 0) return;
        const owner = self.owners[value];
        // Where two name each other, or the way is too long, the owner says its name and its type alone.
        self.numbers[value] = sum(is, &.{self.sums[0][owner]});
        if (depth < split.deepest) try self.countByOwner(left, owner, depth + 1);
        var turn: u64 = 0;
        for (self.namedBy(owner), 0..) |other, i| {
            if (other == value) break;
            if (self.owners[other] != owner or left.get(other) != is) continue;
            turn += @intFromBool(std.mem.indexOfScalar(u32, self.namedBy(owner)[0..i], other) == null);
        }
        self.numbers[value] = sum(is, &.{ self.sums[0][owner], self.numbers[owner], turn });
    }

    /// The line and column that a variable says, in the order of the source; 0 for any other.
    fn placeOf(self: *const Namer, value: u32) u64 {
        const n = self.splitter.named.items[value];
        return if (n.kind == .variable) self.places.get(@intCast(@min(n.of, none))) orelse 0 else 0;
    }

    /// The turn of the first that names `value`.
    fn turnOf(self: *const Namer, value: u32) u32 {
        const owner = self.owners[value];
        return if (owner == none) none else self.turns[owner];
    }

    /// A copy's code is known a step later than the name of what it calls.
    fn sumAt(self: *const Namer, value: u32, step: usize) Error!u64 {
        return self.sums[if (try self.classOf(value) == .copy) step + 1 else step][value];
    }

    fn spell(self: *Namer) Error!Names {
        const s = self.splitter;
        const arena = s.arena;
        var text: std.ArrayList(u8) = .empty;
        try text.ensureTotalCapacity(arena, self.table.len + self.table.len / 4);
        // One that another is there for is copied when that one is.
        for (s.to_copy, 0..) |is, value| if (is) {
            s.to_copy[s.alike.values[value]] = true;
        };
        for (s.named.items, 0..) |*n, value| {
            const was = try self.nameOf(value);
            const start = text.items.len;
            var from: usize = 0;
            if (n.private and std.mem.startsWith(u8, was, jumps)) {
                try text.appendSlice(arena, jumps);
                writeDigits(try text.addManyAsSlice(arena, digits_of_number), self.numbers[value]);
                from = was.len;
            } else if (n.private) while (Number.next(was, from)) |number| {
                try text.appendSlice(arena, was[from..number.from]);
                const run = number.run(was);
                const own = number.kind != .structure and number.to == was.len and self.numbers[value] != 0;
                const is = if (own) self.numbers[value] else if (self.placeIn(number, was)) |place| place.number else if (self.functions.get(run)) |function| self.numbers[function] else 0;
                writeDigits(try text.addManyAsSlice(arena, digits_of_number), is);
                from = number.to;
            };
            try text.appendSlice(arena, was[from..]);
            // To a linker of ELF files `@@` ends a name.
            if (n.private) std.mem.replaceScalar(u8, text.items[start..], '@', split.in_place_of_at);
            // To LLVM's list of what it copies a comma does.
            if (s.to_copy.len > 0 and s.to_copy[value]) std.mem.replaceScalar(u8, text.items[start..], ',', copied.in_place_of_comma);
            n.name = .{ .at = start, .len = text.items.len - start };
        }
        var taken: std.StringHashMapUnmanaged(void) = .empty;
        try taken.ensureTotalCapacity(self.memory, @intCast(s.named.items.len));
        for (s.named.items, 0..) |*n, value| if (!s.lives(value)) {} else if (s.alike.values[value] != value) {
            n.name = s.named.items[s.alike.values[value]].name;
        } else if (n.name.len > 0) {
            if (taken.getOrPutAssumeCapacity(text.items[@intCast(n.name.at)..][0..@intCast(n.name.len)]).found_existing) return error.NameTaken;
        };
        var names: Names = .{ .text = text.items };
        for (self.texts.items) |constant| {
            const fields = try s.again(&s.constants, s.constants.at.items[constant]);
            const is = try arena.alloc(u8, fields.len - 1);
            for (is, fields[1..]) |*c, letter| c.* = @intCast(letter);
            const was = try self.memory.dupe(u8, is);
            var from: usize = 0;
            while (Number.next(was, from)) |number| : (from = number.to) {
                const run = number.run(was);
                const digits = is[number.from..number.to];
                if (self.placeIn(number, was)) |place| writeDigits(digits, place.number) else if (self.functions.get(run)) |function| writeDigits(digits, self.numbers[function]);
            }
            try names.texts.put(arena, constant, is);
        }
        for (s.texts.items, 0..) |place, i| {
            const was = s.reader.bytes[@intCast(place.at)..][0..@intCast(place.len)];
            if (Number.next(was, 0) == null) continue;
            var is: std.ArrayList(u8) = .empty;
            var from: usize = 0;
            while (Number.next(was, from)) |number| : (from = number.to) {
                const run = number.run(was);
                try is.appendSlice(arena, was[from..number.from]);
                if (self.placeIn(number, was)) |in| {
                    writeDigits(try is.addManyAsSlice(arena, digits_of_number), in.number);
                } else if (self.functions.get(run)) |function| {
                    writeDigits(try is.addManyAsSlice(arena, digits_of_number), self.numbers[function]);
                } else try is.appendSlice(arena, was[number.from..number.to]);
            }
            try is.appendSlice(arena, was[from..]);
            try names.in_metadata.put(arena, @intCast(i), is.items);
        }
        return names;
    }

    /// So many that two of a hundred thousand are the same with a chance of one in a billion.
    const digits_of_number = 19;
};

/// For records.zig: puts the sum of what a number is of in its place.
const InType = struct {
    namer: *Namer,
    depth: u32,

    pub fn one(self: InType, kind: records.Kind, number: *u64) Error!void {
        if (kind != .type) return error.UnknownRecord;
        number.* = try self.namer.sumOfType(number.*, self.depth);
    }
};

/// The same in the other tables. What value is named is noted, and is not in the sum.
const InTable = struct {
    namer: *Namer,
    /// Instead of the namer's own.
    groups: ?[]const u64 = null,
    lists: ?[]const u64 = null,

    pub fn one(self: InTable, kind: records.Kind, number: *u64) Error!void {
        const namer = self.namer;
        const sums = switch (kind) {
            .type => return (InType{ .namer = namer, .depth = 0 }).one(kind, number),
            .group => self.groups orelse namer.groups,
            .value => {
                if (number.* >= namer.own.len) return error.Malformed;
                try namer.others.append(namer.memory, @intCast(number.*));
                number.* = 0;
                return;
            },
            .attributes => {
                const lists = self.lists orelse namer.lists;
                if (number.* > lists.len) return error.Malformed;
                if (number.* != 0) number.* = lists[@intCast(number.* - 1)];
                return;
            },
            .metadata, .metadata_or_none => {
                number.* = 0;
                return;
            },
            .back, .back_signed, .metadata_back => return error.UnknownRecord,
        };
        if (number.* >= sums.len) return error.Malformed;
        number.* = sums[@intCast(number.*)];
    }
};

/// The same in a body. Its own values are how far back they are.
/// For records.zig, in what a function does: the numbers of its own values there, and which of the module's it names.
const InPlain = struct {
    namer: *Namer,
    plain: *const plain_body.Body,
    /// The number in the file of the value that is made next.
    next: u32,

    pub fn one(self: *InPlain, kind: records.Kind, number: *u64) Error!void {
        const id = switch (kind) {
            .value => std.math.cast(u32, number.*) orelse return error.Malformed,
            .back => self.next -% (std.math.cast(u32, number.*) orelse return error.Malformed),
            .back_signed => try records.signedFrom(self.next, number.*),
            else => return (InTable{ .namer = self.namer, .lists = self.namer.lists_in_code }).one(kind, number),
        };
        const is = if (id < self.plain.first) id else try self.plain.valueOf(id);
        if (is >= self.plain.first) {
            number.* = @as(u64, is - self.plain.first) + InBody.of_module + 1;
            return;
        }
        if (is >= self.namer.own.len) return error.Malformed;
        try self.namer.others.append(self.namer.memory, is);
        number.* = InBody.of_module;
    }
};

/// The same in all that is written in a body.
const InBody = struct {
    namer: *Namer,
    /// Whose body it is.
    function: u32,
    /// Whether it is for a sum. Without that it only notes whose addresses the body has.
    sums: bool,
    /// The number of the body's first value, and of the one that is made next.
    first: u32,
    next: u32,
    /// Where the number stands of what a call's record calls.
    called: usize = 0,

    pub fn one(self: *InBody, kind: records.Kind, number: *u64) Error!void {
        const table: InTable = .{ .namer = self.namer };
        switch (kind) {
            .value => if (number.* >= self.first) {
                number.* = number.* - self.first + of_module + 1;
            } else try self.named(@intCast(number.*), number),
            .back => {
                const id = self.next -% (std.math.cast(u32, number.*) orelse return error.Malformed);
                if (id < self.first) try self.named(id, number);
            },
            .back_signed => {
                if (number.* & 1 != 0) return;
                const id = self.next -% (std.math.cast(u32, number.* >> 1) orelse return error.Malformed);
                if (id < self.first) try self.named(id, number);
            },
            .metadata_back => number.* = 0,
            else => if (self.sums) try table.one(kind, number),
        }
    }

    /// No distance is that long.
    const of_module = 1 << 40;

    fn named(self: *InBody, value: u32, number: *u64) Error!void {
        const namer = self.namer;
        if (value >= namer.own.len) return error.Malformed;
        if (@intFromPtr(number) != self.called) namer.given[value] = true;
        try namer.others.append(namer.memory, value);
        number.* = of_module;
    }
};
