//! Reads the names that an object or a program defines, ELF's and Mach-O's, for the tests beside it.

const std = @import("std");

/// The names among `wanted` that `file` - a program or an object - defines, those that it hides among them, in the order of `wanted`, each with a space behind it.
pub fn definedIn(arena: std.mem.Allocator, file: []align(8) const u8, wanted: []const []const u8) ![]const u8 {
    const found = try arena.alloc(bool, wanted.len);
    @memset(found, false);
    try look(file, wanted, found);
    var out: std.ArrayList(u8) = .empty;
    for (wanted, found) |name, is_there| if (is_there) try out.print(arena, "{s} ", .{name});
    return out.items;
}

fn note(wanted: []const []const u8, found: []bool, name: []const u8) void {
    for (wanted, found) |one, *is_there| if (std.mem.eql(u8, one, name)) {
        is_there.* = true;
    };
}

fn look(file: []align(8) const u8, wanted: []const []const u8, found: []bool) !void {
    if (std.mem.startsWith(u8, file, std.elf.MAGIC)) {
        const head = std.mem.bytesToValue(std.elf.Elf64_Ehdr, file[0..@sizeOf(std.elf.Elf64_Ehdr)]);
        const sections = std.mem.bytesAsSlice(std.elf.Elf64_Shdr, file[head.e_shoff..][0 .. @as(usize, head.e_shnum) * @sizeOf(std.elf.Elf64_Shdr)]);
        for (sections) |section| {
            if (section.sh_type != std.elf.SHT_SYMTAB) continue;
            const names = file[sections[section.sh_link].sh_offset..];
            for (std.mem.bytesAsSlice(std.elf.Elf64_Sym, file[section.sh_offset..][0..section.sh_size])) |symbol| {
                if (symbol.st_shndx != std.elf.SHN_UNDEF) note(wanted, found, std.mem.sliceTo(names[symbol.st_name..], 0));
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
                if (name.len > 1) note(wanted, found, name[1..]);
            }
        }
        at += command.cmdsize;
    }
}
