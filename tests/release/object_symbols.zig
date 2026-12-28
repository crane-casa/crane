//! Reads the names that an object or a program defines, ELF's and Mach-O's, for the tests beside it.

const std = @import("std");

/// The names among `wanted` that `file` - a program or an object - defines, those that it hides among them, in the order of `wanted`, each with a space behind it.
pub fn definedIn(arena: std.mem.Allocator, file: []align(8) const u8, wanted: []const []const u8) ![]const u8 {
    var names: Names = .{ .arena = arena };
    try look(file, &names);
    var out: std.ArrayList(u8) = .empty;
    for (wanted) |name| if (names.all.contains(name)) try out.print(arena, "{s} ", .{name});
    return out.items;
}

/// The names that `file` has for other files too and that no C library keeps for a compiler's own (C 7.1.3: those begin with an underscore), sorted, each with
/// a space behind it.
pub fn plainOf(arena: std.mem.Allocator, file: []align(8) const u8) ![]const u8 {
    var names: Names = .{ .arena = arena };
    try look(file, &names);
    var plain: std.ArrayList([]const u8) = .empty;
    for (names.all.keys(), names.all.values()) |name, for_others| if (for_others and name[0] != '_') try plain.append(arena, name);
    std.mem.sort([]const u8, plain.items, {}, struct {
        fn before(_: void, one: []const u8, other: []const u8) bool {
            return std.mem.lessThan(u8, one, other);
        }
    }.before);
    var out: std.ArrayList(u8) = .empty;
    for (plain.items) |name| try out.print(arena, "{s} ", .{name});
    return out.items;
}

const Names = struct {
    arena: std.mem.Allocator,
    /// Each name, and whether other files see it.
    all: std.array_hash_map.String(bool) = .empty,

    fn note(self: *Names, name: []const u8, for_others: bool) !void {
        if (name.len == 0) return;
        const entry = try self.all.getOrPut(self.arena, name);
        entry.value_ptr.* = for_others or (entry.found_existing and entry.value_ptr.*);
    }
};

fn look(file: []align(8) const u8, names: *Names) !void {
    if (std.mem.startsWith(u8, file, std.elf.MAGIC)) {
        const head = std.mem.bytesToValue(std.elf.Elf64_Ehdr, file[0..@sizeOf(std.elf.Elf64_Ehdr)]);
        const sections = std.mem.bytesAsSlice(std.elf.Elf64_Shdr, file[head.e_shoff..][0 .. @as(usize, head.e_shnum) * @sizeOf(std.elf.Elf64_Shdr)]);
        for (sections) |section| {
            if (section.sh_type != std.elf.SHT_SYMTAB) continue;
            const text = file[sections[section.sh_link].sh_offset..];
            for (std.mem.bytesAsSlice(std.elf.Elf64_Sym, file[section.sh_offset..][0..section.sh_size])) |symbol| {
                if (symbol.st_shndx != std.elf.SHN_UNDEF) try names.note(std.mem.sliceTo(text[symbol.st_name..], 0), symbol.st_bind() != std.elf.STB_LOCAL);
            }
        }
        return;
    }
    const macho = std.macho;
    const head = std.mem.bytesToValue(macho.mach_header_64, file[0..@sizeOf(macho.mach_header_64)]);
    if (head.magic != macho.MH_MAGIC_64) return error.NoSuchFormat;
    var at: usize = @sizeOf(macho.mach_header_64);
    for (0..head.ncmds) |_| {
        const command = std.mem.bytesToValue(macho.load_command, file[at..][0..@sizeOf(macho.load_command)]);
        if (command.cmd == .SYMTAB) {
            const table = std.mem.bytesToValue(macho.symtab_command, file[at..][0..@sizeOf(macho.symtab_command)]);
            for (std.mem.bytesAsSlice(macho.nlist_64, file[table.symoff..][0 .. @as(usize, table.nsyms) * @sizeOf(macho.nlist_64)])) |symbol| {
                // (N_SECT: it stands in a section of this file. A name begins with an underscore.)
                if (symbol.n_type.bits.type != .sect) continue;
                const name = std.mem.sliceTo(file[table.stroff + symbol.n_strx ..], 0);
                if (name.len > 1) try names.note(name[1..], symbol.n_type.bits.ext);
            }
        }
        at += command.cmdsize;
    }
}
