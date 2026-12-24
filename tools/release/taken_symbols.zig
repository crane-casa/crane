//! What the libraries of a Mach-O program take from the program's own code
//! (GitHub #790): the names that their objects use and leave to the link.
//!
//! The optimizer that makes a release one program (kit_build.zig
//! `optimizeAtLink`) makes everything private that nobody outside the code
//! names, and drops what then nobody calls. For an ELF program it is given the
//! libraries and reads them itself. It is the toolchain's ELF linker, though,
//! and cannot read a Mach-O library: for a macOS program it is told these
//! names instead (`-u`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const macho = std.macho;
const testing = std.testing;

/// The names, each once, in the order in which they were met.
pub const Names = std.StringArrayHashMapUnmanaged(void);

pub const Error = error{ NotALibrary, NotAnObject } || Allocator.Error;

const archive_magic = "!<arch>\n";

/// A member's head in an archive (<ar.h>), all of it text.
const MemberHead = extern struct {
    name: [16]u8,
    date: [12]u8,
    uid: [6]u8,
    gid: [6]u8,
    mode: [8]u8,
    size: [10]u8,
    end: [2]u8,
};

/// Adds what `file` takes: an archive's every object, or one object. The names
/// point into `file`.
pub fn addTaken(arena: Allocator, file: []const u8, names: *Names) Error!void {
    if (!std.mem.startsWith(u8, file, archive_magic)) return if (isObject(file)) addTakenByObject(arena, file, names) else error.NotALibrary;
    var at = archive_magic.len;
    while (at < file.len) {
        if (file.len - at < @sizeOf(MemberHead)) return error.NotALibrary;
        const head = std.mem.bytesToValue(MemberHead, file[at..][0..@sizeOf(MemberHead)]);
        if (!std.mem.eql(u8, &head.end, "`\n")) return error.NotALibrary;
        const size = std.fmt.parseInt(usize, std.mem.trim(u8, &head.size, " "), 10) catch return error.NotALibrary;
        at += @sizeOf(MemberHead);
        if (size > file.len - at) return error.NotALibrary;
        var member = file[at..][0..size];
        // BSD's archives write a long name before the member, and count it.
        if (std.mem.startsWith(u8, &head.name, "#1/")) {
            const len = std.fmt.parseInt(usize, std.mem.trim(u8, head.name[3..], " "), 10) catch return error.NotALibrary;
            if (len > member.len) return error.NotALibrary;
            member = member[len..];
        }
        // The archive's own index of symbols, and what another compiler wrote
        // beside its objects, are none.
        if (isObject(member)) try addTakenByObject(arena, member, names);
        at += size + size % 2;
    }
}

fn isObject(bytes: []const u8) bool {
    return bytes.len >= @sizeOf(macho.mach_header_64) and std.mem.readInt(u32, bytes[0..4], .little) == macho.MH_MAGIC_64;
}

fn addTakenByObject(arena: Allocator, object: []const u8, names: *Names) Error!void {
    const head = std.mem.bytesToValue(macho.mach_header_64, object[0..@sizeOf(macho.mach_header_64)]);
    var commands = macho.LoadCommandIterator.init(&head, object[@sizeOf(macho.mach_header_64)..]) catch return error.NotAnObject;
    while (commands.next() catch return error.NotAnObject) |command| {
        if (command.hdr.cmd != .SYMTAB) continue;
        const table = command.cast(macho.symtab_command) orelse return error.NotAnObject;
        const symbols = try part(object, table.symoff, @as(u64, table.nsyms) * @sizeOf(macho.nlist_64));
        const strings = try part(object, table.stroff, table.strsize);
        for (std.mem.bytesAsSlice(macho.nlist_64, symbols)) |symbol| {
            // Named by the object for the whole link, defined nowhere in it. A
            // size where a definition has its address is one: a common symbol.
            if (symbol.n_type.bits.is_stab != 0 or !symbol.n_type.bits.ext or symbol.n_type.bits.type != .undf or symbol.n_value != 0) continue;
            if (symbol.n_strx >= strings.len) return error.NotAnObject;
            const name = std.mem.sliceTo(strings[symbol.n_strx..], 0);
            if (name.len > 0) try names.put(arena, name, {});
        }
    }
}

fn part(object: []const u8, offset: u64, len: u64) error{NotAnObject}![]const u8 {
    if (offset > object.len or len > object.len - offset) return error.NotAnObject;
    return object[@intCast(offset)..][0..@intCast(len)];
}

// ----------------------------------------------------------------------------
// Tests.

const Symbol = struct { name: []const u8, defined: bool = false, external: bool = true, value: u64 = 0 };

/// An object with a table of `symbols`.
fn objectWith(arena: Allocator, symbols: []const Symbol) ![]const u8 {
    var strings: std.ArrayList(u8) = .empty;
    try strings.append(arena, 0);
    var list: std.ArrayList(macho.nlist_64) = .empty;
    for (symbols) |symbol| {
        try list.append(arena, .{
            .n_strx = @intCast(strings.items.len),
            .n_type = .{ .bits = .{ .ext = symbol.external, .type = if (symbol.defined) .sect else .undf, .pext = false, .is_stab = 0 } },
            .n_sect = if (symbol.defined) 1 else 0,
            .n_desc = @bitCast(@as(u16, 0)),
            .n_value = symbol.value,
        });
        try strings.print(arena, "{s}\x00", .{symbol.name});
    }
    const commands = @sizeOf(macho.symtab_command);
    const table: u32 = @sizeOf(macho.mach_header_64) + commands;
    const strings_at: u32 = table + @as(u32, @intCast(list.items.len * @sizeOf(macho.nlist_64)));
    var object: std.ArrayList(u8) = .empty;
    try object.appendSlice(arena, std.mem.asBytes(&macho.mach_header_64{ .cputype = macho.CPU_TYPE_ARM64, .filetype = macho.MH_OBJECT, .ncmds = 1, .sizeofcmds = commands }));
    try object.appendSlice(arena, std.mem.asBytes(&macho.symtab_command{ .cmdsize = commands, .symoff = table, .nsyms = @intCast(list.items.len), .stroff = strings_at, .strsize = @intCast(strings.items.len) }));
    try object.appendSlice(arena, std.mem.sliceAsBytes(list.items));
    try object.appendSlice(arena, strings.items);
    return object.items;
}

/// An archive of `members`: the first by a short name, the rest by long ones.
fn archiveOf(arena: Allocator, members: []const []const u8) ![]const u8 {
    var archive: std.ArrayList(u8) = .empty;
    try archive.appendSlice(arena, archive_magic);
    for (members, 0..) |member, i| {
        const long = "a member with a long name\x00\x00\x00";
        const size = member.len + if (i == 0) 0 else long.len;
        try archive.print(arena, "{s: <16}{s: <12}{s: <6}{s: <6}{s: <8}{d: <10}`\n", .{ if (i == 0) "x.o" else "#1/28", "0", "0", "0", "644", size });
        if (i > 0) try archive.appendSlice(arena, long);
        try archive.appendSlice(arena, member);
        if (size % 2 == 1) try archive.append(arena, '\n');
    }
    return archive.items;
}

test "an archive takes what its objects use and none of them has to define" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const first = try objectWith(arena, &.{ .{ .name = "_crane_a" }, .{ .name = "_own", .defined = true }, .{ .name = "_malloc" } });
    // A common symbol, one of the object's own, and one more use of a name.
    const second = try objectWith(arena, &.{ .{ .name = "_common", .value = 64 }, .{ .name = "_private", .external = false }, .{ .name = "_crane_a" }, .{ .name = "_crane_b" } });
    var names: Names = .empty;
    try addTaken(arena, try archiveOf(arena, &.{ "__.SYMDEF is not an object", first, second, "nor is this" }), &names);
    try testing.expectEqual(3, names.count());
    for ([_][]const u8{ "_crane_a", "_malloc", "_crane_b" }, names.keys()) |want, name| try testing.expectEqualStrings(want, name);
    // One object by itself is a library of one.
    names = .empty;
    try addTaken(arena, second, &names);
    try testing.expectEqual(2, names.count());
}

test "what is no library, or one cut short, is refused" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var names: Names = .empty;
    try testing.expectError(error.NotALibrary, addTaken(arena, "no library", &names));
    const object = try objectWith(arena, &.{.{ .name = "_crane_a" }});
    const archive = try archiveOf(arena, &.{object});
    try testing.expectError(error.NotALibrary, addTaken(arena, archive[0 .. archive.len - 8], &names));
    try testing.expectError(error.NotALibrary, addTaken(arena, archive[0 .. archive_magic.len + 20], &names));
    try testing.expectError(error.NotAnObject, addTaken(arena, object[0 .. object.len - 9], &names));
}
