//! Whether a program that was linked of parts has every function of theirs, each under
//! its own name and in a place of its own (GitHub #1818).
//!
//! What is private to a program has a name in the link when the program is in parts, and
//! to a linker a name may mean more than to the compiler: `@@` ended one and began a
//! version, and two functions were one, without a word (split.zig). check.zig compares
//! what goes into LLVM. This looks at what came out of the link, whatever the reason: a
//! function that the program lacks, that has another size, or that stands where another
//! one does.
//!
//! ELF programs that keep their symbols, whose link leaves nothing out: a Debug one.

const std = @import("std");
const elf = std.elf;
const Allocator = std.mem.Allocator;

pub const Fault = struct { what: []const u8, name: []const u8, other: []const u8 = "" };

pub const Function = struct { name: []const u8, size: u64, place: u64, section: u32, weak: bool };

/// The first fault of `program`, the link of `objects`, or null. `functions`: how many
/// functions of theirs it has.
pub fn check(gpa: Allocator, program: []const u8, objects: []const []const u8, functions: *usize) !?Fault {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A name of the parts' may be a C file's own as well.
    var linked: std.StringHashMapUnmanaged(std.ArrayList(Function)) = .empty;
    for (try functionsOf(arena, program)) |f| {
        const known = try linked.getOrPut(arena, f.name);
        if (!known.found_existing) known.value_ptr.* = .empty;
        try known.value_ptr.append(arena, f);
    }
    // Who stands at each place of the program, and where that one was in its object: a
    // second name of a function is there too.
    const Was = struct { name: []const u8, object: usize, section: u32, place: u64 };
    var places: std.AutoHashMapUnmanaged(u64, Was) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (objects, 0..) |object, i| for (functionsOf(arena, object) catch |err| if (err == error.NoSymbols) continue else return err) |f| {
        if (f.size == 0) continue;
        const known = linked.get(f.name) orelse return .{ .what = "the program has no such function", .name = try gpa.dupe(u8, f.name) };
        const is = for (known.items) |k| {
            if (k.size == f.size) break k;
        } else return .{ .what = "it is another function in the program", .name = try gpa.dupe(u8, f.name) };
        const again = (try seen.getOrPut(arena, f.name)).found_existing;
        if (again and f.weak) continue;
        if (again) return .{ .what = "two parts have it", .name = try gpa.dupe(u8, f.name) };
        functions.* += 1;
        const at = try places.getOrPut(arena, is.place);
        if (!at.found_existing) {
            at.value_ptr.* = .{ .name = f.name, .object = i, .section = f.section, .place = f.place };
        } else if (at.value_ptr.object != i or at.value_ptr.section != f.section or at.value_ptr.place != f.place) {
            return .{ .what = "two functions are one in the program", .name = try gpa.dupe(u8, f.name), .other = try gpa.dupe(u8, at.value_ptr.name) };
        }
    };
    return null;
}

/// The functions with a body that the link knows by name.
pub fn functionsOf(arena: Allocator, bytes: []const u8) ![]const Function {
    var found: std.ArrayList(Function) = .empty;
    if (bytes.len < @sizeOf(elf.Elf64_Ehdr) or !std.mem.eql(u8, bytes[0..4], elf.MAGIC) or bytes[elf.EI.CLASS] != elf.ELFCLASS64) return error.NoElfProgram;
    const header = std.mem.bytesToValue(elf.Elf64_Ehdr, bytes[0..@sizeOf(elf.Elf64_Ehdr)]);
    // Many sections: their number stands in the first of them.
    const first = try section(bytes, header, 0);
    const count = if (header.e_shnum != 0) header.e_shnum else first.sh_size;
    for (0..@intCast(count)) |i| {
        const table = try section(bytes, header, i);
        if (table.sh_type != elf.SHT_SYMTAB) continue;
        const names = try contents(bytes, try section(bytes, header, table.sh_link));
        const symbols: []align(1) const elf.Elf64_Sym = @ptrCast(try contents(bytes, table));
        // Where an object has more sections than a symbol can say, a table beside it does.
        var numbers: []align(1) const u32 = &.{};
        for (0..@intCast(count)) |j| {
            const other = try section(bytes, header, j);
            if (other.sh_type == elf.SHT_SYMTAB_SHNDX and other.sh_link == i) numbers = @ptrCast(try contents(bytes, other));
        }
        for (symbols, 0..) |symbol, n| {
            const local = symbol.st_info >> 4 == elf.STB_LOCAL;
            if (symbol.st_info & 0xf != elf.STT_FUNC or symbol.st_shndx == 0 or (local and header.e_type == .REL)) continue;
            if (symbol.st_name >= names.len) return error.NoElfProgram;
            try found.append(arena, .{
                .name = std.mem.sliceTo(names[symbol.st_name..], 0),
                .size = symbol.st_size,
                .place = symbol.st_value,
                .section = if (symbol.st_shndx == 0xffff and n < numbers.len) numbers[n] else symbol.st_shndx,
                .weak = symbol.st_info >> 4 == elf.STB_WEAK,
            });
        }
    }
    if (found.items.len == 0) return error.NoSymbols;
    return found.items;
}

fn section(bytes: []const u8, header: elf.Elf64_Ehdr, i: usize) !elf.Elf64_Shdr {
    const at = header.e_shoff + i * @sizeOf(elf.Elf64_Shdr);
    if (at + @sizeOf(elf.Elf64_Shdr) > bytes.len) return error.NoElfProgram;
    return std.mem.bytesToValue(elf.Elf64_Shdr, bytes[@intCast(at)..][0..@sizeOf(elf.Elf64_Shdr)]);
}

fn contents(bytes: []const u8, of: elf.Elf64_Shdr) ![]const u8 {
    if (of.sh_offset > bytes.len or of.sh_size > bytes.len - of.sh_offset) return error.NoElfProgram;
    return bytes[@intCast(of.sh_offset)..][0..@intCast(of.sh_size)];
}

const testing = std.testing;

/// An ELF file with these functions in its table of names, and nothing else that is read here.
fn elfFile(arena: Allocator, kind: elf.ET, functions: []const Function) ![]const u8 {
    var names: std.ArrayList(u8) = .empty;
    try names.append(arena, 0);
    var symbols: std.ArrayList(elf.Elf64_Sym) = .empty;
    for (functions) |f| {
        try symbols.append(arena, .{
            .st_name = @intCast(names.items.len),
            .st_info = @as(u8, if (f.weak) elf.STB_WEAK else elf.STB_GLOBAL) << 4 | elf.STT_FUNC,
            .st_other = 0,
            .st_shndx = @intCast(f.section),
            .st_value = f.place,
            .st_size = f.size,
        });
        try names.appendSlice(arena, f.name);
        try names.append(arena, 0);
    }
    const table = std.mem.sliceAsBytes(symbols.items);
    var header = std.mem.zeroes(elf.Elf64_Ehdr);
    @memcpy(header.e_ident[0..4], elf.MAGIC);
    header.e_ident[elf.EI.CLASS] = elf.ELFCLASS64;
    header.e_type = kind;
    header.e_shoff = @sizeOf(elf.Elf64_Ehdr);
    header.e_shnum = 3;
    var sections = std.mem.zeroes([3]elf.Elf64_Shdr);
    sections[1].sh_type = elf.SHT_SYMTAB;
    sections[1].sh_link = 2;
    sections[1].sh_offset = @sizeOf(elf.Elf64_Ehdr) + @sizeOf(@TypeOf(sections));
    sections[1].sh_size = table.len;
    sections[2].sh_type = elf.SHT_STRTAB;
    sections[2].sh_offset = sections[1].sh_offset + table.len;
    sections[2].sh_size = names.items.len;
    return std.mem.concat(arena, u8, &.{ std.mem.asBytes(&header), std.mem.sliceAsBytes(&sections), table, names.items });
}

test "a function that the program lacks, that has another size there, or that stands at another's place is found" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const F = Function;
    const one: F = .{ .name = "one", .size = 8, .place = 0, .section = 1, .weak = false };
    const two: F = .{ .name = "two", .size = 12, .place = 8, .section = 1, .weak = false };
    const three: F = .{ .name = "three", .size = 16, .place = 0, .section = 1, .weak = false };
    // The second name of a function, and one that every part may have.
    const other_name: F = .{ .name = "other name of one", .size = 8, .place = 0, .section = 1, .weak = false };
    const shared: F = .{ .name = "shared", .size = 4, .place = 32, .section = 2, .weak = true };
    const parts = [_][]const u8{ try elfFile(arena, .REL, &.{ one, two, other_name, shared }), try elfFile(arena, .REL, &.{ three, shared }) };
    const at = struct {
        fn at(f: F, place: u64) F {
            return .{ .name = f.name, .size = f.size, .place = place, .section = 5, .weak = f.weak };
        }
    }.at;
    const whole = [_]F{ at(one, 100), at(two, 108), at(other_name, 100), at(three, 120), at(shared, 140) };
    const Case = struct { what: ?[]const u8, name: []const u8 = "", program: []const F, objects: ?[]const []const u8 = null };
    var larger = whole;
    larger[1].size += 1;
    var joined = whole;
    joined[3].place = 100;
    for ([_]Case{
        .{ .what = null, .program = &whole },
        .{ .what = "the program has no such function", .name = "three", .program = whole[0..3] ++ whole[4..5] },
        .{ .what = "it is another function in the program", .name = "two", .program = &larger },
        .{ .what = "two functions are one in the program", .name = "three", .program = &joined },
        .{ .what = "two parts have it", .name = "one", .program = &whole, .objects = &.{ parts[0], parts[1], try elfFile(arena, .REL, &.{one}) } },
    }) |case| {
        var functions: usize = 0;
        const fault = try check(arena, try elfFile(arena, .EXEC, case.program), case.objects orelse &parts, &functions);
        if (case.what) |what| {
            try testing.expectEqualStrings(what, (fault orelse return error.NothingFound).what);
            try testing.expectEqualStrings(case.name, fault.?.name);
        } else {
            try testing.expect(fault == null);
            try testing.expectEqual(@as(usize, 5), functions);
        }
    }
    try testing.expectError(error.NoElfProgram, functionsOf(arena, "no program at all"));
}
