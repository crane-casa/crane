//! The variables of shared libraries that a program has a place of its own for (GitHub #2036).
//!
//! A program that reads such a variable by its name has the place, and the linker tells the library of
//! it: a relocation of the kind COPY. A library may have several names for one variable. The C
//! library writes to `__environ`, and a program reads `environ`. Most linkers tell it of all of them;
//! the one that puts changes into a program tells it of the name that the program has, and no other
//! (Zig 0.17.1, src/link/Elf2.zig `copied_globals`). Then the library writes to a place of its own, and
//! the program reads a variable that stays empty: every test runs, and one says what is not so.
//!
//! The platform's build file has an object that defines each such variable under all of its names
//! (`besidePatched`). This looks at what the linker made, and says which one it lacks.

const std = @import("std");
const elf = std.elf;
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Fault = struct { variable: []const u8, library: []const u8, other: []const u8 };

/// The first variable of a library that the program at `path` has under one of its names and not under
/// another. `known`: where the names are kept of which that was asked before.
pub fn look(arena: Allocator, io: Io, path: []const u8, known: []const u8) !?Fault {
    const names = try copiedBy(arena, io, path);
    if (names.len == 0) return null;
    const listed = try std.mem.join(arena, "\n", names);
    if (Io.Dir.cwd().readFileAlloc(io, known, arena, .limited(1 << 20))) |before| {
        if (std.mem.eql(u8, before, listed)) return null;
    } else |err| if (err != error.FileNotFound) return err;
    // The system's loader says where it takes each library from, and runs nothing.
    const traced = try std.process.run(arena, io, .{ .argv = &.{ "/usr/bin/env", "LD_TRACE_LOADED_OBJECTS=1", path } });
    var lines = std.mem.tokenizeScalar(u8, traced.stdout, '\n');
    while (lines.next()) |line| {
        _, const found = std.mem.cut(u8, line, "=> ") orelse continue;
        const library = std.mem.sliceTo(found, ' ');
        if (library.len == 0 or library[0] != '/') continue;
        if (try otherName(arena, try variablesOf(arena, io, library), names)) |both| return .{ .variable = both[0], .library = std.fs.path.basename(library), .other = both[1] };
    }
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = known, .data = listed });
    return null;
}

const Variable = struct { name: []const u8, place: u64 };

/// The first of `names` that a library with these `variables` has under another name too.
fn otherName(arena: Allocator, variables: []const Variable, names: []const []const u8) !?[2][]const u8 {
    var places: std.StringHashMapUnmanaged(u64) = .empty;
    for (variables) |variable| try places.put(arena, variable.name, variable.place);
    for (names) |name| {
        const place = places.get(name) orelse continue;
        for (variables) |other| if (other.place == place and !std.mem.eql(u8, other.name, name)) return .{ name, other.name };
    }
    return null;
}

/// An ELF file of which only what is asked for is read: a program has some hundred megabytes.
const Reader = struct {
    arena: Allocator,
    io: Io,
    file: Io.File,
    sections: []const elf.Elf64_Shdr,

    fn open(arena: Allocator, io: Io, path: []const u8) !Reader {
        const file = try Io.Dir.cwd().openFile(io, path, .{});
        errdefer file.close(io);
        var self: Reader = .{ .arena = arena, .io = io, .file = file, .sections = &.{} };
        const header = std.mem.bytesToValue(elf.Elf64_Ehdr, (try self.piece(0, @sizeOf(elf.Elf64_Ehdr)))[0..@sizeOf(elf.Elf64_Ehdr)]);
        if (!std.mem.eql(u8, header.e_ident[0..4], elf.MAGIC) or header.e_ident[elf.EI.CLASS] != elf.ELFCLASS64) return error.NoElfFile;
        self.sections = @alignCast(std.mem.bytesAsSlice(elf.Elf64_Shdr, try self.piece(header.e_shoff, @as(u64, header.e_shnum) * @sizeOf(elf.Elf64_Shdr))));
        return self;
    }

    fn close(self: *const Reader) void {
        self.file.close(self.io);
    }

    fn piece(self: *const Reader, at: u64, size: u64) ![]align(8) u8 {
        const bytes = try self.arena.alignedAlloc(u8, .@"8", @intCast(size));
        if (try self.file.readPositionalAll(self.io, bytes, at) != bytes.len) return error.NoElfFile;
        return bytes;
    }

    fn contents(self: *const Reader, section: elf.Elf64_Shdr) ![]align(8) u8 {
        return self.piece(section.sh_offset, section.sh_size);
    }

    /// The names that the file shares with others, or has of theirs.
    fn symbols(self: *const Reader) !?struct { usize, []const elf.Elf64_Sym, []const u8 } {
        for (self.sections, 0..) |section, i| if (section.sh_type == elf.SHT_DYNSYM) {
            return .{ i, std.mem.bytesAsSlice(elf.Elf64_Sym, try self.contents(section)), try self.contents(self.sections[section.sh_link]) };
        };
        return null;
    }
};

/// The names of the variables that the program has a copy of.
fn copiedBy(arena: Allocator, io: Io, path: []const u8) ![]const []const u8 {
    const program: Reader = try .open(arena, io, path);
    defer program.close();
    var names: std.ArrayList([]const u8) = .empty;
    const at, const symbols, const words = try program.symbols() orelse return &.{};
    for (program.sections) |section| {
        if (section.sh_type != elf.SHT_RELA or section.sh_link != at) continue;
        for (std.mem.bytesAsSlice(elf.Elf64_Rela, try program.contents(section))) |relocation| {
            const copy = switch (relocation.r_type()) {
                @backingInt(elf.R_X86_64.COPY), @backingInt(elf.R_AARCH64.COPY) => true,
                else => false,
            };
            if (copy) try names.append(arena, std.mem.sliceTo(words[symbols[relocation.r_sym()].st_name..], 0));
        }
    }
    return names.items;
}

fn variablesOf(arena: Allocator, io: Io, path: []const u8) ![]const Variable {
    const library: Reader = try .open(arena, io, path);
    defer library.close();
    _, const symbols, const words = try library.symbols() orelse return &.{};
    var variables: std.ArrayList(Variable) = .empty;
    for (symbols) |symbol| if (symbol.st_shndx != elf.SHN_UNDEF and symbol.st_info & 0xf == elf.STT_OBJECT) {
        try variables.append(arena, .{ .name = std.mem.sliceTo(words[symbol.st_name..], 0), .place = symbol.st_value });
    };
    return variables.items;
}

const testing = std.testing;

/// A file that shares `variables`, and has a copy of those that are at no place.
fn elfFile(arena: Allocator, variables: []const Variable) ![]const u8 {
    var names: std.ArrayList(u8) = .empty;
    try names.append(arena, 0);
    var symbols: std.ArrayList(elf.Elf64_Sym) = .empty;
    try symbols.append(arena, std.mem.zeroes(elf.Elf64_Sym));
    var copies: std.ArrayList(elf.Elf64_Rela) = .empty;
    for (variables) |variable| {
        if (variable.place == 0) try copies.append(arena, .{ .r_offset = 0, .r_info = @as(u64, symbols.items.len) << 32 | @backingInt(elf.R_X86_64.COPY), .r_addend = 0 });
        try symbols.append(arena, .{ .st_name = @intCast(names.items.len), .st_info = @as(u8, elf.STB_GLOBAL) << 4 | elf.STT_OBJECT, .st_other = 0, .st_shndx = 1, .st_value = variable.place, .st_size = 8 });
        try names.appendSlice(arena, variable.name);
        try names.append(arena, 0);
    }
    try copies.append(arena, .{ .r_offset = 0, .r_info = @as(u64, 1) << 32 | @backingInt(elf.R_X86_64.GLOB_DAT), .r_addend = 0 });
    var header = std.mem.zeroes(elf.Elf64_Ehdr);
    @memcpy(header.e_ident[0..4], elf.MAGIC);
    header.e_ident[elf.EI.CLASS] = elf.ELFCLASS64;
    header.e_shoff = @sizeOf(elf.Elf64_Ehdr);
    header.e_shnum = 4;
    var sections = std.mem.zeroes([4]elf.Elf64_Shdr);
    const pieces = [_][]const u8{ std.mem.sliceAsBytes(symbols.items), std.mem.sliceAsBytes(copies.items), names.items };
    var at: u64 = @sizeOf(elf.Elf64_Ehdr) + @sizeOf(@TypeOf(sections));
    for (sections[1..], pieces, [_]struct { u32, u32 }{ .{ elf.SHT_DYNSYM, 3 }, .{ elf.SHT_RELA, 1 }, .{ elf.SHT_STRTAB, 0 } }) |*section, bytes, kind| {
        section.sh_type, section.sh_link = kind;
        section.sh_offset = at;
        section.sh_size = bytes.len;
        at += bytes.len;
    }
    return std.mem.concat(arena, u8, &.{ std.mem.asBytes(&header), std.mem.sliceAsBytes(&sections), pieces[0], pieces[1], pieces[2] });
}

test "a variable that the library has under another name too is found, and one with a single name is not" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const here = try tmp.dir.realPathFileAlloc(io, ".", arena);
    try tmp.dir.writeFile(io, .{ .sub_path = "program", .data = try elfFile(arena, &.{ .{ .name = "its_own", .place = 16 }, .{ .name = "stdout", .place = 0 }, .{ .name = "environ", .place = 0 } }) });
    try tmp.dir.writeFile(io, .{ .sub_path = "library", .data = try elfFile(arena, &.{ .{ .name = "stdout", .place = 64 }, .{ .name = "__environ", .place = 72 }, .{ .name = "environ", .place = 72 } }) });
    const copied = try copiedBy(arena, io, try std.fs.path.join(arena, &.{ here, "program" }));
    try testing.expectEqual(@as(usize, 2), copied.len);
    try testing.expectEqualStrings("stdout", copied[0]);
    try testing.expectEqualStrings("environ", copied[1]);
    const variables = try variablesOf(arena, io, try std.fs.path.join(arena, &.{ here, "library" }));
    const both = (try otherName(arena, variables, copied)).?;
    try testing.expectEqualStrings("environ", both[0]);
    try testing.expectEqualStrings("__environ", both[1]);
    try testing.expectEqual(null, try otherName(arena, variables, copied[0..1]));
}
