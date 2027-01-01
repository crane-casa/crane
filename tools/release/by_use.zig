//! A program's functions in the order of their use.
//!
//! From its start until it rests, the release crane runs some 4,000 of its
//! 137,000 functions, 7 MB of 90. The linker puts each where its object stands
//! or where the calls that a profile counted ask for it, so those 7 MB lay all
//! over the program, and the system, which maps 64 KB of a file around each
//! page that is touched, held 27 MB of it for a browser that did nothing.
//!
//! So a list says what runs, and the last link puts it in front, in groups:
//! what runs until the program rests; what a first small page needs beside that,
//! a client, and the client's first page; then what the training pages run, by
//! how many of them do; and the rest behind them. A page then finds what it runs
//! side by side with what every page like it runs, and what only others run does
//! not lie between. Inside each group the linker's own order stands, by the calls
//! that were counted. No function is another one for it, and none is left out: a
//! list that is old, or is of another engine, costs memory and nothing else.
//!
//! The constants go with them: the tables and texts that the functions of a
//! group name in their code stand together as well, those of the first group in
//! front. They are 1 MB of the 29 that hold them, and a start had touched 6 for
//! them.
//!
//! Chrome orders its Android builds by such a list
//! (chromium/src/docs/orderfile.md), Firefox has one made from its profile
//! (bugzilla.mozilla.org 1839832), and WebKit's tree has had one for each of its
//! libraries (WebCore.order).
//!
//! The list is made with the counted profile and stands in its file
//! (counted_profile.zig): first_calls.zig sees which functions of the recording
//! program run at all. It names functions, never addresses.
//!
//! How the link hears of it: every function has a section of its own in the
//! objects, and `mark` writes the group into four bits of the flags of the
//! sections of the listed ones, of the byte that the format leaves to a system.
//! A linker script (by_use.ld) takes the sections by those bits, a line for each
//! group. A constant has its own section too, and the relocations of a function's
//! section say which constants it names.
//! The other ways were an order file (`--symbol-ordering-file`), for which Zig's
//! link step has no word, and which takes the counted calls out of the order;
//! and the functions' names in the script, 18,000 patterns that the linker
//! holds against each section: three minutes in place of two seconds.

const std = @import("std");
const Allocator = std.mem.Allocator;
const elf = std.elf;
const testing = std.testing;
const counted_profile = @import("counted_profile.zig");
const taken_symbols = @import("taken_symbols.zig");
const what_runs = @import("what_runs");

/// When a function runs: the earlier, the further in front.
pub const Use = enum(u4) {
    /// Between the program's start and its rest, its servers waiting for a
    /// client.
    start = 1,
    /// With a first small page, opened in a window or printed by a command.
    first,
    /// For a client that opens a page of its own, which is empty still.
    client,
    /// For the first small page that a client goes to, looks at and asks.
    visit,
    /// When it closes that page and takes its browser context back.
    leave,
    /// On three quarters of the training pages, an agent's sessions among them.
    most,
    /// On half of them,
    half,
    /// on a quarter,
    quarter,
    /// on three of them at the least,
    three,
    /// on two,
    two,
    /// on one.
    one,

    pub const count = @typeInfo(Use).@"enum".field_names.len;

    /// How many of them are what one kind of run needs beside the ones in front
    /// of it: `start` to `leave`. The others say how many pages there are.
    pub const fronts = 5;

    /// The use of a function that `n` of `pages` run.
    fn onPages(n: usize, pages: usize) Use {
        if (n * 4 >= pages * 3) return .most;
        if (n * 2 >= pages) return .half;
        if (n * 4 >= pages) return .quarter;
        return if (n >= 3) .three else if (n == 2) .two else .one;
    }

    /// What a list says for it. One that was made before there were so many says
    /// `often` for what two thirds of the pages ran, and `some` for the others.
    fn ofWord(word: []const u8) ?Use {
        if (std.mem.eql(u8, word, "often")) return .half;
        if (std.mem.eql(u8, word, "some")) return .three;
        return std.meta.stringToEnum(Use, word);
    }

    /// The bits that say so in a section's flags, of the byte that is the
    /// system's to give meaning to (`SHF_MASKOS`): those that no system has given
    /// one. GNU's took 20 (its build notes), 21 (`SHF_GNU_RETAIN`) and 24
    /// (`SHF_GNU_MBIND`). by_use.ld names them.
    const bits = [4]u6{ 22, 23, 25, 26 };
    const mask: u64 = mask: {
        var all: u64 = 0;
        for (bits) |bit| all |= 1 << bit;
        break :mask all;
    };

    fn flags(use: Use) u64 {
        var said: u64 = 0;
        for (bits, 0..) |bit, i| said |= @as(u64, @backingInt(use) >> @intCast(i) & 1) << bit;
        return said;
    }

    fn of(section_flags: u64) ?Use {
        var said: u4 = 0;
        for (bits, 0..) |bit, i| said |= @as(u4, @intCast(section_flags >> bit & 1)) << @intCast(i);
        return if (said == 0 or said > count) null else @fromBackingInt(@intCast(said));
    }
};

/// A function that ran.
pub const Listed = struct {
    use: Use,
    /// One of the program's own code: its name without Zig's numbers, and which
    /// of the functions with that name it is, the `rank`th (from 0) of `of`, as
    /// in the counted profile. Any other, a library's or one that the optimizer
    /// made: the name as it is, and `of` is 0.
    name: []const u8,
    rank: u32 = 0,
    of: u32 = 0,

    fn before(_: void, a: Listed, b: Listed) bool {
        if (a.use != b.use) return @backingInt(a.use) < @backingInt(b.use);
        return switch (std.mem.order(u8, a.name, b.name)) {
            .lt => true,
            .gt => false,
            .eq => a.rank < b.rank,
        };
    }
};

/// The names of what ran in some runs of the program.
pub const Runs = struct {
    /// Those of the runs for the first uses, `start` to `leave`, one run's
    /// behind another's.
    fronts: [Use.fronts][]const []const u8 = @splat(&.{}),
    /// Those of each training page.
    pages: []const []const []const u8 = &.{},
};

/// The list of what `runs` name. `functions` are those of the program's own
/// code.
pub fn listOf(arena: Allocator, functions: *const counted_profile.Functions, runs: Runs) Allocator.Error![]const Listed {
    var count: std.StringArrayHashMapUnmanaged(u32) = .empty;
    for (runs.pages) |names| for (names) |name| {
        const entry = try count.getOrPutValue(arena, name, 0);
        entry.value_ptr.* += 1;
    };
    var uses: std.StringArrayHashMapUnmanaged(Use) = .empty;
    for (count.keys(), count.values()) |name, n| try uses.put(arena, name, .onPages(n, runs.pages.len));
    // The first to have it keeps it.
    var front: u4 = Use.fronts;
    while (front > 0) : (front -= 1) for (runs.fronts[front - 1]) |name| try uses.put(arena, name, @fromBackingInt(@intCast(front)));

    var list: std.ArrayList(Listed) = .empty;
    for (uses.keys(), uses.values()) |name, use| {
        if (!canStandInALine(name)) continue;
        try list.append(arena, placed: {
            if (functions.exact.contains(name)) {
                const bare = try counted_profile.withoutNumbers(arena, name);
                const group = functions.groups.get(bare).?.items;
                for (group, 0..) |other, rank| if (std.mem.eql(u8, other, name)) break :placed .{ .use = use, .name = bare, .rank = @intCast(rank), .of = @intCast(group.len) };
            }
            break :placed .{ .use = use, .name = name };
        });
    }
    std.mem.sort(Listed, list.items, {}, Listed.before);
    return list.items;
}

fn canStandInALine(name: []const u8) bool {
    return name.len > 0 and std.mem.indexOfAny(u8, name, "\t\r\n") == null;
}

/// The list's lines: `<use>\t<name>`, and `\t<rank>/<of>` after the name of one
/// of the program's own code.
pub fn writeLines(out: *std.Io.Writer, list: []const Listed) std.Io.Writer.Error!void {
    for (list) |f| {
        try out.print("{t}\t{s}", .{ f.use, f.name });
        if (f.of > 0) try out.print("\t{d}/{d}", .{ f.rank + 1, f.of });
        try out.writeByte('\n');
    }
}

/// What a line of `writeLines` says; its name points into it.
pub fn parseLine(line: []const u8) error{BadLine}!Listed {
    var parts = std.mem.splitScalar(u8, line, '\t');
    const use = Use.ofWord(parts.first()) orelse return error.BadLine;
    const name = parts.next() orelse return error.BadLine;
    if (name.len == 0) return error.BadLine;
    const place = parts.next() orelse return .{ .use = use, .name = name };
    if (parts.next() != null) return error.BadLine;
    const slash = std.mem.indexOfScalar(u8, place, '/') orelse return error.BadLine;
    const rank = std.fmt.parseInt(u32, place[0..slash], 10) catch return error.BadLine;
    const of = std.fmt.parseInt(u32, place[slash + 1 ..], 10) catch return error.BadLine;
    if (rank == 0 or rank > of) return error.BadLine;
    return .{ .use = use, .name = name, .rank = rank - 1, .of = of };
}

/// A list laid over the functions of one program.
pub const Wanted = struct {
    list: []const Listed,
    /// Under each name that the program may have for a listed function, that
    /// function's place in the list.
    names: std.StringHashMapUnmanaged(u32) = .empty,
    /// Which of the list some object has.
    found: []bool,
    /// What marked functions and constants name that is not in their object,
    /// each with the first use of who names it (`markNamed`).
    elsewhere: std.StringHashMapUnmanaged(Use) = .empty,

    /// `list` under the names that `functions`, the program's own code, has
    /// today. Where as many functions share a name as did when the list was
    /// made, each is the one of its place. Where that number changed, the one
    /// of the same place is taken all the same: next to it at the most, and a
    /// function that stands in front for nothing costs its own few bytes.
    pub fn init(arena: Allocator, list: []const Listed, functions: *const counted_profile.Functions) Allocator.Error!Wanted {
        var wanted: Wanted = .{ .list = list, .found = try arena.alloc(bool, list.len) };
        @memset(wanted.found, false);
        for (list, 0..) |f, i| {
            const name = if (f.of == 0) f.name else name: {
                const group = functions.groups.get(f.name) orelse continue;
                break :name if (f.rank < group.items.len) group.items[f.rank] else continue;
            };
            try wanted.put(arena, name, @intCast(i));
        }
        return wanted;
    }

    /// A name that two of the list have stands for the one that runs first: a
    /// list is in the order of use.
    fn put(wanted: *Wanted, arena: Allocator, name: []const u8, i: u32) Allocator.Error!void {
        const entry = try wanted.names.getOrPut(arena, name);
        if (!entry.found_existing) entry.value_ptr.* = i;
    }

    /// Whether functions of the list have other names now, because the library
    /// that they are of was made anew: LLVM ends the name of a function that
    /// was private to a file in a number of that file's, which is another one
    /// then. They are looked for without it. False when there are none.
    pub fn loosen(wanted: *Wanted, arena: Allocator) Allocator.Error!bool {
        var some = false;
        for (wanted.list, wanted.found, 0..) |f, found, i| {
            if (found or f.of > 0) continue;
            const bare = withoutFile(f.name);
            if (bare.len == f.name.len) continue;
            try wanted.put(arena, try std.fmt.allocPrint(arena, "{s}{s}", .{ bare, loose }), @intCast(i));
            some = true;
        }
        return some;
    }

    fn at(wanted: *const Wanted, arena: Allocator, name: []const u8) Allocator.Error!?u32 {
        if (wanted.names.get(name)) |i| return i;
        const bare = withoutFile(name);
        if (bare.len == name.len) return null;
        return wanted.names.get(try std.fmt.allocPrint(arena, "{s}{s}", .{ bare, loose }));
    }

    pub fn foundCount(wanted: *const Wanted) usize {
        return std.mem.countScalar(bool, wanted.found, true);
    }
};

/// What ends the names in `Wanted.names` that are looked for without a file's
/// number: no name of a function's.
const loose = "\n";

/// `name` without the number of the file that it was private to
/// (llvm/lib/IR/ModuleSummaryIndex `getGlobalNameForLocal`: `.llvm.<number>`).
fn withoutFile(name: []const u8) []const u8 {
    const said = ".llvm.";
    const at = std.mem.lastIndexOf(u8, name, said) orelse return name;
    const digits = name[at + said.len ..];
    if (digits.len == 0) return name;
    for (digits) |c| if (!std.ascii.isDigit(c)) return name;
    return name[0..at];
}

/// How many bytes of machine code are marked for each use, in how many
/// sections, and how many of constants.
pub const Marked = struct {
    bytes: [Use.count]u64 = @splat(0),
    sections: usize = 0,
    constants: u64 = 0,

    /// Adds what is marked in `file`, an object or an archive.
    pub fn add(marked: *Marked, file: []const u8) Error!void {
        var objects = try taken_symbols.objectsIn(file);
        while (try objects.next()) |object| for (try sectionsOf(@constCast(object))) |section| {
            if (section.sh_type != elf.SHT_PROGBITS) continue;
            const use = Use.of(section.sh_flags) orelse continue;
            if (section.sh_flags & elf.SHF_EXECINSTR == 0) {
                marked.constants += section.sh_size;
                continue;
            }
            marked.bytes[@backingInt(use) - 1] += section.sh_size;
            marked.sections += 1;
        };
    }

    /// Those of the uses from `first` to `last`.
    pub fn of(marked: *const Marked, first: Use, last: Use) u64 {
        var sum: u64 = 0;
        for (marked.bytes[@backingInt(first) - 1 .. @backingInt(last)]) |bytes| sum += bytes;
        return sum;
    }
};

pub const Error = taken_symbols.Error;

/// What a symbol says for its section's number where that does not fit
/// (`SHN_XINDEX`).
const in_a_table = 0xffff;

/// Marks the sections of the listed functions in `file`, an ELF object or an
/// archive of such objects, and those of the constants beside them that they
/// name. Only the flags of sections change, and nothing moves.
pub fn mark(arena: Allocator, wanted: *Wanted, file: []u8) Error!void {
    var objects = try taken_symbols.objectsIn(file);
    // Each is a piece of `file`, which is ours to write.
    while (try objects.next()) |object| try markObject(arena, wanted, try .init(@constCast(object)));
}

/// Marks the constants in `file` that something names which was marked in
/// another object. To be asked again for all files while any of them says true:
/// what is marked may name more.
pub fn markNamed(arena: Allocator, wanted: *Wanted, file: []u8) Error!bool {
    var more = false;
    var objects = try taken_symbols.objectsIn(file);
    while (try objects.next()) |bytes| {
        const object: Object = try .init(@constCast(bytes));
        var todo: std.ArrayList(u32) = .empty;
        var symbols = object.symbolsIn(object.table);
        while (try symbols.next()) |symbol| {
            if (symbol.section == elf.SHN_UNDEF or symbol.it.st_bind() == elf.STB_LOCAL or symbol.it.st_name == 0) continue;
            const use = wanted.elsewhere.get(symbol.name) orelse continue;
            if (object.isConstant(symbol.section) and raise(&object.sections[symbol.section], use)) try todo.append(arena, symbol.section);
        }
        if (todo.items.len == 0) continue;
        more = true;
        try markConstants(arena, wanted, object, &todo);
    }
    return more;
}

/// An ELF object and where its parts are.
const Object = struct {
    bytes: []u8,
    sections: []align(1) elf.Elf64_Shdr,
    /// The names of the sections.
    names: []const u8,
    /// The section of its table of symbols; 0: it has none.
    table: u32 = 0,
    /// The numbers of the symbols' sections where they do not fit.
    numbers: []align(1) const u32 = &.{},

    fn init(bytes: []u8) Error!Object {
        const sections = try sectionsOf(bytes);
        var object: Object = .{ .bytes = bytes, .sections = sections, .names = "" };
        if (sections.len == 0) return object;
        const head = std.mem.bytesToValue(elf.Elf64_Ehdr, bytes[0..@sizeOf(elf.Elf64_Ehdr)]);
        // Where the number does not fit, the first section says it.
        const names = if (head.e_shstrndx == in_a_table) sections[0].sh_link else head.e_shstrndx;
        if (names != 0 and names < sections.len) object.names = try part(bytes, sections[names].sh_offset, sections[names].sh_size);
        for (sections, 0..) |section, i| switch (section.sh_type) {
            elf.SHT_SYMTAB => {
                if (section.sh_link >= sections.len or section.sh_size % @sizeOf(elf.Elf64_Sym) != 0) return error.NotAnObject;
                object.table = @intCast(i);
            },
            // A symbol whose section's number does not fit says it in a table of
            // its own.
            elf.SHT_SYMTAB_SHNDX => object.numbers = std.mem.bytesAsSlice(u32, try part(bytes, section.sh_offset, section.sh_size - section.sh_size % 4)),
            else => {},
        };
        return object;
    }

    const Symbol = struct { it: elf.Elf64_Sym, name: []const u8, section: u32 };

    const Symbols = struct {
        object: *const Object,
        table: []align(1) const elf.Elf64_Sym,
        strings: []const u8,
        next_one: u32 = 0,
        failed: bool,

        fn next(symbols: *Symbols) Error!?Symbol {
            if (symbols.failed) return error.NotAnObject;
            if (symbols.next_one >= symbols.table.len) return null;
            symbols.next_one += 1;
            return try symbols.at(symbols.next_one - 1);
        }

        fn at(symbols: *const Symbols, i: u32) Error!Symbol {
            if (symbols.failed or i >= symbols.table.len) return error.NotAnObject;
            const it = symbols.table[i];
            if (it.st_name >= symbols.strings.len) return error.NotAnObject;
            const numbers = symbols.object.numbers;
            const section: u32 = if (it.st_shndx != in_a_table) it.st_shndx else if (i < numbers.len) numbers[i] else return error.NotAnObject;
            // What is above names no section: an absolute value, a common one.
            return .{ .it = it, .name = std.mem.sliceTo(symbols.strings[it.st_name..], 0), .section = if (section < symbols.object.sections.len) section else elf.SHN_UNDEF };
        }
    };

    /// The symbols of the table in section `table`; none for 0.
    fn symbolsIn(object: *const Object, table: u32) Symbols {
        if (table == 0) return .{ .object = object, .table = &.{}, .strings = "", .failed = false };
        const none: Symbols = .{ .object = object, .table = &.{}, .strings = "", .failed = true };
        if (table >= object.sections.len) return none;
        const section = object.sections[table];
        if (section.sh_link >= object.sections.len or section.sh_size % @sizeOf(elf.Elf64_Sym) != 0) return none;
        const text = object.sections[section.sh_link];
        return .{
            .object = object,
            .table = std.mem.bytesAsSlice(elf.Elf64_Sym, part(object.bytes, section.sh_offset, section.sh_size) catch return none),
            .strings = part(object.bytes, text.sh_offset, text.sh_size) catch return none,
            .failed = false,
        };
    }

    /// Whether the section holds constants, and not what a program writes to at
    /// its start. Texts of which the linker keeps one of each (`SHF_MERGE`) are
    /// among them: every one has a section, and the linker keeps one of each in
    /// each group.
    fn isConstant(object: *const Object, index: u32) bool {
        const section = object.sections[index];
        const others = elf.SHF_WRITE | elf.SHF_EXECINSTR | elf.SHF_TLS;
        if (section.sh_type != elf.SHT_PROGBITS or section.sh_flags & (elf.SHF_ALLOC | others) != elf.SHF_ALLOC or section.sh_name >= object.names.len) return false;
        const name = std.mem.sliceTo(object.names[section.sh_name..], 0);
        return std.mem.eql(u8, name, ".rodata") or std.mem.startsWith(u8, name, ".rodata.");
    }
};

/// Gives the section the use, if it has none that is earlier: whether it did.
fn raise(section: *align(1) elf.Elf64_Shdr, use: Use) bool {
    if (Use.of(section.sh_flags)) |already| if (@backingInt(already) <= @backingInt(use)) return false;
    section.sh_flags = section.sh_flags & ~Use.mask | use.flags();
    return true;
}

fn markObject(arena: Allocator, wanted: *Wanted, object: Object) Error!void {
    var todo: std.ArrayList(u32) = .empty;
    var symbols = object.symbolsIn(object.table);
    while (try symbols.next()) |symbol| {
        if (symbol.it.st_type() != elf.STT_FUNC or symbol.it.st_size == 0 or symbol.section == elf.SHN_UNDEF) continue;
        const its = &object.sections[symbol.section];
        // One that shares its section with others would take them along: the
        // engine's built-in functions, say, 2 MB in one.
        if (its.sh_type != elf.SHT_PROGBITS or its.sh_flags & elf.SHF_EXECINSTR == 0 or symbol.it.st_size * 2 < its.sh_size) continue;
        const own = try wanted.at(arena, symbol.name);
        if (own) |i| wanted.found[i] = true;
        // A cold part's way into a function runs when that function is called from there.
        const i = own orelse try wanted.at(arena, std.mem.cutSuffix(u8, symbol.name, what_runs.of_entrance) orelse continue) orelse continue;
        // One function may have several names.
        if (raise(its, wanted.list[i].use)) try todo.append(arena, symbol.section);
    }
    try markConstants(arena, wanted, object, &todo);
}

/// A constant of more bytes is not marked for being named by a constant: a table
/// of tables would bring all of them.
const most_named_by_constant = 4096;

/// Marks the constants that the sections `todo` name, and what those name.
fn markConstants(arena: Allocator, wanted: *Wanted, object: Object, todo: *std.ArrayList(u32)) Error!void {
    if (todo.items.len == 0) return;
    // For each section the one of its relocations.
    const relocations = try arena.alloc(u32, object.sections.len);
    @memset(relocations, 0);
    for (object.sections, 0..) |section, i| if (section.sh_type == elf.SHT_RELA and section.sh_info < relocations.len) {
        relocations[section.sh_info] = @intCast(i);
    };
    while (todo.pop()) |from| {
        if (relocations[from] == 0) continue;
        const use = Use.of(object.sections[from].sh_flags) orelse continue;
        const of_code = object.sections[from].sh_flags & elf.SHF_EXECINSTR != 0;
        const table = object.sections[relocations[from]];
        const symbols = object.symbolsIn(table.sh_link);
        for (std.mem.bytesAsSlice(elf.Elf64_Rela, try part(object.bytes, table.sh_offset, table.sh_size - table.sh_size % @sizeOf(elf.Elf64_Rela)))) |relocation| {
            const symbol = try symbols.at(relocation.r_sym());
            if (symbol.section == elf.SHN_UNDEF) {
                if (symbol.name.len == 0) continue;
                const entry = try wanted.elsewhere.getOrPut(arena, symbol.name);
                if (!entry.found_existing or @backingInt(use) < @backingInt(entry.value_ptr.*)) entry.value_ptr.* = use;
                continue;
            }
            if (!object.isConstant(symbol.section) or !of_code and object.sections[symbol.section].sh_size > most_named_by_constant) continue;
            if (raise(&object.sections[symbol.section], use)) try todo.append(arena, symbol.section);
        }
    }
}

fn sectionsOf(object: []u8) Error![]align(1) elf.Elf64_Shdr {
    const head = std.mem.bytesToValue(elf.Elf64_Ehdr, object[0..@sizeOf(elf.Elf64_Ehdr)]);
    if (head.e_shoff == 0) return &.{};
    const first = std.mem.bytesToValue(elf.Elf64_Shdr, (try part(object, head.e_shoff, @sizeOf(elf.Elf64_Shdr)))[0..@sizeOf(elf.Elf64_Shdr)]);
    // So many that their number does not fit: the first says it.
    const count: u64 = if (head.e_shnum == 0) first.sh_size else head.e_shnum;
    return std.mem.bytesAsSlice(elf.Elf64_Shdr, try part(object, head.e_shoff, std.math.mul(u64, count, @sizeOf(elf.Elf64_Shdr)) catch return error.NotAnObject));
}

fn part(object: []u8, offset: u64, len: u64) error{NotAnObject}![]u8 {
    if (offset > object.len or len > object.len - offset) return error.NotAnObject;
    return object[@intCast(offset)..][0..@intCast(len)];
}

/// A list of which a program has less than this, in percent, is to be made
/// again: with another version of the engine, or after weeks.
pub const least_percent = 75;

/// What a program has of its list, a line; a second one when it is too old.
/// `null`: the profile has none.
pub fn reportText(arena: Allocator, wanted: ?*const Wanted, marked: Marked) Allocator.Error![]const u8 {
    const w = wanted orelse return "order by use: none, the profile has no list of what runs when; its functions stand as the linker puts them, which costs memory and nothing else\n";
    var text: std.ArrayList(u8) = .empty;
    const found = w.foundCount();
    const percent = if (w.list.len == 0) 0 else 100.0 * @as(f64, @floatFromInt(found)) / @as(f64, @floatFromInt(w.list.len));
    try text.print(arena, "order by use: {d:.1} percent of the listed functions are in this program, {d} of {d}; in front stand {d:.1} MB that run until it rests, {d:.1} for a first small page and a client, {d:.1} on half of the pages and {d:.1} on fewer, and in the same order {d:.1} MB of the constants that they name\n", .{
        percent, found, w.list.len, megabytes(marked.of(.start, .start)), megabytes(marked.of(.first, .leave)), megabytes(marked.of(.most, .half)), megabytes(marked.of(.quarter, .one)), megabytes(marked.constants),
    });
    if (percent < least_percent) try text.print(arena, too_old[1..] ++ "{d} percent. The engine is another one or too much of Crane has changed since the list was made, which costs memory and nothing else: record the counted profile again, and the list with it (docs/releasing.md, \"The counted profile\")\n", .{least_percent});
    return text.items;
}

/// What the check of a report looks for (counted_profile.zig `ageOf`).
pub const too_old = "\nTHE LIST IS TOO OLD: less than ";

fn megabytes(bytes: u64) f64 {
    return @as(f64, @floatFromInt(bytes)) / 1e6;
}

// ----------------------------------------------------------------------------
// Tests.

fn functionsNamed(arena: Allocator, names: []const []const u8) !counted_profile.Functions {
    var functions: counted_profile.Functions = .{};
    for (names) |name| try functions.add(arena, name);
    functions.sort();
    return functions;
}

const Code = struct { name: []const u8, size: u64 = 16, section: u16 };

/// An ELF object of `sections` sections of code, each `room` bytes, with these
/// functions in them.
fn objectWith(arena: Allocator, sections: u16, room: u64, code: []const Code) ![]u8 {
    var strings: std.ArrayList(u8) = .empty;
    try strings.append(arena, 0);
    var symbols: std.ArrayList(elf.Elf64_Sym) = .empty;
    try symbols.append(arena, std.mem.zeroes(elf.Elf64_Sym));
    for (code) |f| {
        try symbols.append(arena, .{ .st_name = @intCast(strings.items.len), .st_info = elf.STT_FUNC, .st_other = 0, .st_shndx = f.section, .st_value = 0, .st_size = f.size });
        try strings.print(arena, "{s}\x00", .{f.name});
    }
    var object: std.ArrayList(u8) = .empty;
    try object.appendNTimes(arena, 0, @sizeOf(elf.Elf64_Ehdr));
    const text_at = object.items.len;
    try object.appendNTimes(arena, 0xc3, room * sections);
    const symbols_at = object.items.len;
    try object.appendSlice(arena, std.mem.sliceAsBytes(symbols.items));
    const strings_at = object.items.len;
    try object.appendSlice(arena, strings.items);
    const table_at = object.items.len;
    var table: std.ArrayList(elf.Elf64_Shdr) = .empty;
    try table.append(arena, std.mem.zeroes(elf.Elf64_Shdr));
    for (0..sections) |i| {
        var section = std.mem.zeroes(elf.Elf64_Shdr);
        section.sh_type = elf.SHT_PROGBITS;
        section.sh_flags = elf.SHF_ALLOC | elf.SHF_EXECINSTR;
        section.sh_offset = text_at + room * i;
        section.sh_size = room;
        try table.append(arena, section);
    }
    var its_symbols = std.mem.zeroes(elf.Elf64_Shdr);
    its_symbols.sh_type = elf.SHT_SYMTAB;
    its_symbols.sh_offset = symbols_at;
    its_symbols.sh_size = symbols.items.len * @sizeOf(elf.Elf64_Sym);
    its_symbols.sh_link = sections + 2;
    try table.append(arena, its_symbols);
    var its_strings = std.mem.zeroes(elf.Elf64_Shdr);
    its_strings.sh_type = elf.SHT_STRTAB;
    its_strings.sh_offset = strings_at;
    its_strings.sh_size = strings.items.len;
    try table.append(arena, its_strings);
    try object.appendSlice(arena, std.mem.sliceAsBytes(table.items));
    var head = std.mem.zeroes(elf.Elf64_Ehdr);
    @memcpy(head.e_ident[0..4], elf.MAGIC);
    head.e_ident[elf.EI.CLASS] = elf.ELFCLASS64;
    head.e_ident[elf.EI.DATA] = elf.ELFDATA2LSB;
    head.e_shoff = table_at;
    head.e_shnum = @intCast(table.items.len);
    @memcpy(object.items[0..@sizeOf(elf.Elf64_Ehdr)], std.mem.asBytes(&head));
    return object.items;
}

fn useOf(object: []u8, section: usize) !?Use {
    return Use.of((try sectionsOf(object))[section].sh_flags);
}

test "a list says what ran until the program rested, for whom first, and on how many pages" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const functions = try functionsNamed(arena, &.{ "main", "walk__anon_7", "walk__anon_30", "walk__anon_4", "draw", "listen", "ask" });
    const list = try listOf(arena, &functions, .{
        .fronts = .{ &.{ "main", "malloc" }, &.{ "main", "draw", "free", "draw" }, &.{ "listen", "malloc", "draw" }, &.{ "ask", "listen" }, &.{ "ask", "close" } },
        .pages = &.{
            &.{ "main", "walk__anon_30", "draw", "a\tb", "ask", "half" },
            &.{ "main", "walk__anon_30", "sqlite3_step", "half" },
            &.{ "malloc", "walk__anon_30", "half", "two_of_eight" },
            &.{ "walk__anon_30", "draw", "walk__anon_4", "draw.cold", "half" },
            &.{ "walk__anon_30", "two_of_eight" },
            &.{"walk__anon_30"},
            &.{},
            &.{},
        },
    });
    var out: std.Io.Writer.Allocating = .init(arena);
    try writeLines(&out.writer, list);
    // A name that cannot stand in a line is left out: `a\tb`.
    try testing.expectEqualStrings("start\tmain\t1/1\nstart\tmalloc\nfirst\tdraw\t1/1\nfirst\tfree\nclient\tlisten\t1/1\nvisit\task\t1/1\nleave\tclose\n" ++
        "most\twalk__anon_\t3/3\nhalf\thalf\nquarter\ttwo_of_eight\none\tdraw.cold\none\tsqlite3_step\none\twalk__anon_\t1/3\n", out.written());
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, out.written(), "\n"), '\n');
    for (list) |f| try testing.expectEqualDeep(f, try parseLine(lines.next().?));
    try testing.expectEqual(null, lines.next());
}

test "what a first small page needs, and a client, stands before what the training pages run" {
    const script = @embedFile("by_use.ld");
    var from: usize = 0;
    for ([_][]const u8{ "start", "first", "client", "visit", "leave", "most" }) |group| {
        errdefer std.debug.print("no group of functions for `{s}` behind the ones in front of it\n", .{group});
        var line: [32]u8 = undefined;
        from = std.mem.indexOfPos(u8, script, from, try std.fmt.bufPrint(&line, "  .text.{s} : ", .{group})) orelse return error.NoSuchGroup;
    }
}

test "a function's use is how many of the pages run it" {
    const uses = [_]Use{ .one, .two, .three, .three, .quarter, .quarter, .quarter, .quarter, .quarter, .half, .half, .half, .half, .half, .most, .most, .most, .most, .most };
    for (uses, 1..) |use, n| try testing.expectEqual(use, Use.onPages(n, 19));
    // A quarter of eight pages is two of them.
    try testing.expectEqual(.quarter, Use.onPages(2, 8));
    try testing.expectEqual(.one, Use.onPages(1, 8));
}

test "a list from before there were so many uses is read" {
    try testing.expectEqual(Use.start, (try parseLine("start\tmain\t1/1")).use);
    try testing.expectEqual(Use.half, (try parseLine("often\tmalloc")).use);
    try testing.expectEqual(Use.three, (try parseLine("some\twalk__anon_\t1/3")).use);
}

test "a line of a list that says nothing is refused" {
    for ([_][]const u8{ "", "start", "start\t", "never\tmain", "start\tmain\t0/1", "start\tmain\t2/1", "start\tmain\t1", "start\tmain\t1/1\t" }) |line|
        try testing.expectError(error.BadLine, parseLine(line));
}

test "the listed functions are marked, and their neighbours are not" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // Zig's numbers have moved since the list was made, and in their order.
    const functions = try functionsNamed(arena, &.{ "main", "walk__anon_70", "walk__anon_300" });
    const list = [_]Listed{
        .{ .use = .start, .name = "main", .of = 1 },
        .{ .use = .start, .name = "one_of_many" },
        .{ .use = .visit, .name = "malloc" },
        .{ .use = .half, .name = "walk__anon_", .rank = 1, .of = 2 },
        .{ .use = .one, .name = "alias_of_main" },
        .{ .use = .one, .name = "gone", .rank = 4, .of = 5 },
    };
    var wanted: Wanted = try .init(arena, &list, &functions);
    const object = try objectWith(arena, 6, 16, &.{
        .{ .name = "alias_of_main", .section = 1 },
        .{ .name = "main", .section = 1 },
        .{ .name = "walk__anon_70", .section = 2 },
        .{ .name = "walk__anon_300", .section = 3 },
        .{ .name = "malloc", .section = 4 },
        .{ .name = "main.cold", .section = 5 },
        // Sixteen bytes hold sixteen of these: the section is not its own.
        .{ .name = "one_of_many", .size = 1, .section = 6 },
    });
    const before = try arena.dupe(u8, object);
    try mark(arena, &wanted, object);
    try testing.expectEqual(Use.start, (try useOf(object, 1)).?);
    try testing.expectEqual(null, try useOf(object, 2));
    try testing.expectEqual(Use.half, (try useOf(object, 3)).?);
    try testing.expectEqual(Use.visit, (try useOf(object, 4)).?);
    try testing.expectEqual(null, try useOf(object, 5));
    try testing.expectEqual(null, try useOf(object, 6));
    try testing.expectEqualSlices(bool, &.{ true, false, true, true, true, false }, wanted.found);
    var marked: Marked = .{};
    try marked.add(object);
    try testing.expectEqual(16, marked.of(.start, .start));
    try testing.expectEqual(16, marked.of(.first, .visit));
    try testing.expectEqual(16, marked.of(.most, .half));
    try testing.expectEqual(0, marked.of(.quarter, .one));
    try testing.expectEqual(3, marked.sections);
    // Not a byte beside the sections' table has changed.
    const sections = std.mem.sliceAsBytes(try sectionsOf(object));
    const at, const len = .{ @intFromPtr(sections.ptr) - @intFromPtr(object.ptr), sections.len };
    try testing.expectEqualSlices(u8, before[0..@intCast(at)], object[0..@intCast(at)]);
    try testing.expectEqual(object.len, at + len);
}

test "the way into a function from a cold part stands with that function" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const functions = try functionsNamed(arena, &.{ "main", "walk__func_70", "walk__func_300", "rest" });
    const list = [_]Listed{
        .{ .use = .start, .name = "main", .of = 1 },
        .{ .use = .half, .name = "walk__func_", .rank = 1, .of = 2 },
        .{ .use = .one, .name = "gone", .of = 1 },
    };
    var wanted: Wanted = try .init(arena, &list, &functions);
    const object = try objectWith(arena, 5, 16, &.{
        .{ .name = "main.entrance", .section = 1 },
        .{ .name = "walk__func_300.entrance", .section = 2 },
        .{ .name = "walk__func_70.entrance", .section = 3 },
        .{ .name = "rest.entrance", .section = 4 },
        .{ .name = "main", .section = 5 },
    });
    try mark(arena, &wanted, object);
    try testing.expectEqual(Use.start, (try useOf(object, 1)).?);
    try testing.expectEqual(Use.half, (try useOf(object, 2)).?);
    try testing.expectEqual(null, try useOf(object, 3));
    try testing.expectEqual(null, try useOf(object, 4));
    // The program has a listed function where it has that function, not its entrance alone.
    try testing.expectEqualSlices(bool, &.{ true, false, false }, wanted.found);
}

test "a function of a library that was made anew is known without its file's number" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const functions = try functionsNamed(arena, &.{});
    const list = [_]Listed{ .{ .use = .start, .name = "_ZL4initv.llvm.12" }, .{ .use = .client, .name = "_ZL4drawv.llvm.12" } };
    var wanted: Wanted = try .init(arena, &list, &functions);
    const object = try objectWith(arena, 3, 16, &.{ .{ .name = "_ZL4initv.llvm.99", .section = 1 }, .{ .name = "_ZL4drawv.llvm.12", .section = 2 }, .{ .name = "_ZL4drawv.llvm.13", .section = 3 } });
    try mark(arena, &wanted, object);
    try testing.expectEqualSlices(bool, &.{ false, true }, wanted.found);
    try testing.expect(try wanted.loosen(arena));
    try mark(arena, &wanted, object);
    try testing.expectEqual(Use.start, (try useOf(object, 1)).?);
    try testing.expectEqual(Use.client, (try useOf(object, 2)).?);
    // One of that name is there as it was listed: this is another one.
    try testing.expectEqual(null, try useOf(object, 3));
    try testing.expectEqualSlices(bool, &.{ true, true }, wanted.found);
    try testing.expect(!try wanted.loosen(arena));
}

/// A section for `objectOf`, 16 bytes with a symbol for all of it, and the
/// symbols that it names.
const Made = struct { name: []const u8, symbol: []const u8, flags: u64, names: []const []const u8 = &.{} };

const code_flags = elf.SHF_ALLOC | elf.SHF_EXECINSTR;

/// An ELF object of these sections, the first of which is its section 1. A
/// symbol that none of them has is another object's.
fn objectOf(arena: Allocator, made: []const Made) ![]u8 {
    var strings: std.ArrayList(u8) = .empty;
    try strings.append(arena, 0);
    var table: std.ArrayList(elf.Elf64_Shdr) = .empty;
    try table.append(arena, std.mem.zeroes(elf.Elf64_Shdr));
    var content: std.ArrayList(u8) = .empty;
    try content.appendNTimes(arena, 0, @sizeOf(elf.Elf64_Ehdr));
    var symbols: std.ArrayList(elf.Elf64_Sym) = .empty;
    try symbols.append(arena, std.mem.zeroes(elf.Elf64_Sym));
    var known: std.StringHashMapUnmanaged(u32) = .empty;
    const add = struct {
        fn section(a: Allocator, to: *std.ArrayList(elf.Elf64_Shdr), text: *std.ArrayList(u8), bytes: *std.ArrayList(u8), name: []const u8, kind: u32, flags: u64, data: []const u8, link: u32, info: u32) !void {
            var it = std.mem.zeroes(elf.Elf64_Shdr);
            it.sh_name = @intCast(text.items.len);
            try text.print(a, "{s}\x00", .{name});
            it.sh_type = kind;
            it.sh_flags = flags;
            it.sh_offset = bytes.items.len;
            it.sh_size = data.len;
            it.sh_link = link;
            it.sh_info = info;
            try bytes.appendSlice(a, data);
            try to.append(a, it);
        }
    };
    for (made, 1..) |it, i| {
        try add.section(arena, &table, &strings, &content, it.name, elf.SHT_PROGBITS, it.flags, &@as([16]u8, @splat(0)), 0, 0);
        try known.put(arena, it.symbol, @intCast(symbols.items.len));
        try symbols.append(arena, .{ .st_name = @intCast(strings.items.len), .st_info = @as(u8, elf.STB_GLOBAL) << 4 | @as(u8, if (it.flags & elf.SHF_EXECINSTR != 0) elf.STT_FUNC else elf.STT_OBJECT), .st_other = 0, .st_shndx = @intCast(i), .st_value = 0, .st_size = 16 });
        try strings.print(arena, "{s}\x00", .{it.symbol});
    }
    for (made) |it| for (it.names) |name| if (!known.contains(name)) {
        try known.put(arena, name, @intCast(symbols.items.len));
        try symbols.append(arena, .{ .st_name = @intCast(strings.items.len), .st_info = @as(u8, elf.STB_GLOBAL) << 4, .st_other = 0, .st_shndx = 0, .st_value = 0, .st_size = 0 });
        try strings.print(arena, "{s}\x00", .{name});
    };
    const named = named: {
        var n: u32 = 0;
        for (made) |it| n += @intFromBool(it.names.len > 0);
        break :named n;
    };
    const symbols_at: u32 = @intCast(made.len + 1 + named);
    for (made, 1..) |it, i| {
        if (it.names.len == 0) continue;
        const relocations = try arena.alloc(elf.Elf64_Rela, it.names.len);
        for (relocations, it.names) |*r, name| r.* = .{ .r_offset = 0, .r_info = @as(u64, known.get(name).?) << 32 | 1, .r_addend = 0 };
        try add.section(arena, &table, &strings, &content, try std.fmt.allocPrint(arena, ".rela{s}", .{it.name}), elf.SHT_RELA, 0, std.mem.sliceAsBytes(relocations), symbols_at, @intCast(i));
    }
    try add.section(arena, &table, &strings, &content, ".symtab", elf.SHT_SYMTAB, 0, std.mem.sliceAsBytes(symbols.items), symbols_at + 1, 0);
    try strings.appendSlice(arena, ".strtab\x00");
    var its_strings = std.mem.zeroes(elf.Elf64_Shdr);
    its_strings.sh_name = @intCast(strings.items.len - ".strtab\x00".len);
    its_strings.sh_type = elf.SHT_STRTAB;
    its_strings.sh_offset = content.items.len;
    its_strings.sh_size = strings.items.len;
    try content.appendSlice(arena, strings.items);
    try table.append(arena, its_strings);
    var head = std.mem.zeroes(elf.Elf64_Ehdr);
    @memcpy(head.e_ident[0..4], elf.MAGIC);
    head.e_ident[elf.EI.CLASS] = elf.ELFCLASS64;
    head.e_ident[elf.EI.DATA] = elf.ELFDATA2LSB;
    head.e_shoff = content.items.len;
    head.e_shnum = @intCast(table.items.len);
    head.e_shstrndx = @intCast(symbols_at + 1);
    try content.appendSlice(arena, std.mem.sliceAsBytes(table.items));
    @memcpy(content.items[0..@sizeOf(elf.Elf64_Ehdr)], std.mem.asBytes(&head));
    return content.items;
}

test "the constants that a marked function names stand with it, and those that these name" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const functions = try functionsNamed(arena, &.{});
    const list = [_]Listed{ .{ .use = .start, .name = "start" }, .{ .use = .visit, .name = "draw" } };
    var wanted: Wanted = try .init(arena, &list, &functions);
    const object = try objectOf(arena, &.{
        .{ .name = ".text.start", .symbol = "start", .flags = code_flags, .names = &.{ "table", "text", "state", "idle" } },
        .{ .name = ".text.draw", .symbol = "draw", .flags = code_flags, .names = &.{ "table", "colors" } },
        .{ .name = ".text.idle", .symbol = "idle", .flags = code_flags, .names = &.{"unused"} },
        .{ .name = ".rodata.table", .symbol = "table", .flags = elf.SHF_ALLOC, .names = &.{"row"} },
        .{ .name = ".rodata.row", .symbol = "row", .flags = elf.SHF_ALLOC },
        .{ .name = ".rodata.colors", .symbol = "colors", .flags = elf.SHF_ALLOC },
        .{ .name = ".rodata.unused", .symbol = "unused", .flags = elf.SHF_ALLOC },
        .{ .name = ".rodata.str1.1.text", .symbol = "text", .flags = elf.SHF_ALLOC | elf.SHF_MERGE | elf.SHF_STRINGS },
        .{ .name = ".data.state", .symbol = "state", .flags = elf.SHF_ALLOC | elf.SHF_WRITE },
    });
    try mark(arena, &wanted, object);
    const uses = [_]?Use{ .start, .visit, null, .start, .start, .visit, null, .start, null };
    for (uses, 1..) |use, section| {
        errdefer std.debug.print("section {d}\n", .{section});
        try testing.expectEqual(use, try useOf(object, section));
    }
}

test "a constant of another object is marked by its name, and what it names" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const functions = try functionsNamed(arena, &.{});
    const list = [_]Listed{ .{ .use = .first, .name = "ask" }, .{ .use = .start, .name = "start" } };
    var wanted: Wanted = try .init(arena, &list, &functions);
    const files = [_][]u8{
        try objectOf(arena, &.{
            .{ .name = ".rodata.last", .symbol = "last", .flags = elf.SHF_ALLOC },
            .{ .name = ".rodata.words", .symbol = "words", .flags = elf.SHF_ALLOC, .names = &.{"colors"} },
            .{ .name = ".rodata.other", .symbol = "other", .flags = elf.SHF_ALLOC },
        }),
        try objectOf(arena, &.{
            .{ .name = ".text.ask", .symbol = "ask", .flags = code_flags, .names = &.{"words"} },
            .{ .name = ".text.start", .symbol = "start", .flags = code_flags, .names = &.{ "words", "ask" } },
            .{ .name = ".rodata.colors", .symbol = "colors", .flags = elf.SHF_ALLOC, .names = &.{"last"} },
        }),
    };
    for (files) |file| try mark(arena, &wanted, file);
    try testing.expectEqual(null, try useOf(files[0], 2));
    var rounds: usize = 0;
    while (true) : (rounds += 1) {
        var more = false;
        for (files) |file| if (try markNamed(arena, &wanted, file)) {
            more = true;
        };
        if (!more) break;
    }
    try testing.expectEqual(2, rounds);
    try testing.expectEqual(Use.start, try useOf(files[0], 1));
    try testing.expectEqual(Use.start, try useOf(files[0], 2));
    try testing.expectEqual(null, try useOf(files[0], 3));
    try testing.expectEqual(Use.first, try useOf(files[1], 1));
    try testing.expectEqual(Use.start, try useOf(files[1], 3));
    var marked: Marked = .{};
    for (files) |file| try marked.add(file);
    try testing.expectEqual(48, marked.constants);
    try testing.expectEqual(2, marked.sections);
}

test "an archive's objects are marked where they stand" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const functions = try functionsNamed(arena, &.{});
    var archive: std.ArrayList(u8) = .empty;
    try archive.appendSlice(arena, "!<arch>\n");
    for ([_][]const u8{ "first", "second" }) |name| {
        const object = try objectWith(arena, 1, 16, &.{.{ .name = name, .section = 1 }});
        try archive.print(arena, "{s: <16}{s: <12}{s: <6}{s: <6}{s: <8}{d: <10}`\n", .{ "x.o/", "0", "0", "0", "644", object.len });
        try archive.appendSlice(arena, object);
        if (object.len % 2 == 1) try archive.append(arena, '\n');
    }
    const list = [_]Listed{.{ .use = .three, .name = "second" }};
    var wanted: Wanted = try .init(arena, &list, &functions);
    const size = archive.items.len;
    try mark(arena, &wanted, archive.items);
    try testing.expectEqual(size, archive.items.len);
    var marked: Marked = .{};
    try marked.add(archive.items);
    try testing.expectEqual(1, marked.sections);
    try testing.expectEqual(16, marked.of(.three, .three));
    try testing.expectError(error.NotALibrary, mark(arena, &wanted, @constCast("!<thin>\nx")));
}

test "the linker's script names the bits that a mark sets" {
    const script = @embedFile("by_use.ld");
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    for ([_][]const u8{ "text", "rodata" }) |kind| {
        var lines: std.ArrayList(u8) = .empty;
        try lines.appendSlice(arena, "SECTIONS {\n");
        for (std.enums.values(Use)) |use| {
            try lines.print(arena, "  .{s}.{t} : {{ INPUT_SECTION_FLAGS(", .{ kind, use });
            for (Use.bits, 0..) |bit, i| try lines.print(arena, "{s}{s}0x{x}", .{ if (i == 0) "" else " & ", if (use.flags() >> bit & 1 == 1) "" else "!", @as(u64, 1) << bit });
            // What the compiler and the C library add to a program at its link
            // runs in every one, and no file of it is marked.
            const added = if (use == .start and std.mem.eql(u8, kind, "text")) " *compiler_rt*(.text .text.*) *crt?.o(.text)" else "";
            try lines.print(arena, ") *(.{0s} .{0s}.*){1s} }}\n", .{ kind, added });
            try testing.expectEqual(use, Use.of(use.flags() | elf.SHF_ALLOC | elf.SHF_EXECINSTR).?);
        }
        try lines.print(arena, "}}\nINSERT BEFORE .{s};\n", .{kind});
        const from = std.mem.indexOf(u8, script, lines.items[0..std.mem.indexOf(u8, lines.items, " : ").?]) orelse return error.NoSuchGroup;
        try testing.expectEqualStrings(lines.items, script[from..@min(script.len, from + lines.items.len)]);
    }
    // Not a bit of the format's own, nor of one that has a meaning on a system.
    try testing.expectEqual(null, Use.of(~Use.mask));
    try testing.expectEqual(elf.SHF_MASKOS, elf.SHF_MASKOS | Use.mask);
}

test "a program says how much of its list it has, and that a list is too old" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    try testing.expect(std.mem.startsWith(u8, try reportText(arena, null, .{}), "order by use: none, "));
    const functions = try functionsNamed(arena, &.{});
    const list = [_]Listed{ .{ .use = .start, .name = "a" }, .{ .use = .first, .name = "b" }, .{ .use = .most, .name = "c" }, .{ .use = .one, .name = "d" } };
    var wanted: Wanted = try .init(arena, &list, &functions);
    const marked: Marked = .{ .bytes = .{ 3_170_000, 2_900_000, 1_000_000, 1_700_000, 200_000, 5_900_000, 800_000, 1_400_000, 1_300_000, 1_400_000, 4_500_000 }, .constants = 3_140_000 };
    @memcpy(wanted.found, &[_]bool{ true, true, true, false });
    try testing.expectEqualStrings("order by use: 75.0 percent of the listed functions are in this program, 3 of 4; in front stand 3.2 MB that run until it rests, 5.8 for a first small page and a client, 6.7 on half of the pages and 8.6 on fewer, and in the same order 3.1 MB of the constants that they name\n", try reportText(arena, &wanted, marked));
    wanted.found[0] = false;
    try testing.expect(std.mem.indexOf(u8, try reportText(arena, &wanted, marked), too_old ++ "75 percent. ") != null);
}
