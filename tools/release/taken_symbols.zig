//! What the libraries of a program take from the program's own code (GitHub
//! #790): the names that their objects use and leave to the link.
//!
//! The optimizer that makes a release one program (kit_build.zig
//! `optimizeAtLink`) makes everything private that nobody outside the code
//! names, and drops what then nobody calls. So it is told these names (`-u`),
//! and leaves each of them as a library knows it. It is the toolchain's ELF
//! linker. Of an ELF program it is given the libraries too and reads them
//! itself, and the names are enough that no library has: to ask it for one
//! that a library has brings that part of the library into the program. It
//! cannot read a Mach-O library, and of a macOS program these names are all
//! that it knows.
//!
//! A C++ function that the libraries have themselves is not among them, and the
//! program's copy of it is its own. There are some forty: functions of a header,
//! of which each object that uses one has a copy. Kept for the libraries, the
//! copy is one of several to the program's last link, which gives all of them
//! the address of one, a library's; the debug information then says of the
//! program's C++ that it reaches from its own code to that address, over
//! everything between them, and a crash's trace names lines of it for functions
//! of Zig.
//!
//! Its own has to mean that the last link never sees it. The optimizer may give
//! a function that nobody else calls its arguments in another way, and then the
//! name stands for something that a library cannot call. So `exposedBy` reads
//! the machine code that came of it, on every system (GitHub #1394).

const std = @import("std");
const Allocator = std.mem.Allocator;
const elf = std.elf;
const macho = std.macho;
const testing = std.testing;

const Names = std.StringArrayHashMapUnmanaged(void);

/// What a program and its libraries are written in.
pub const Format = enum { elf, macho };

/// What the libraries take, as far as `add` has read them. The names point into
/// the files.
pub const Taken = struct {
    /// What their objects use and leave to the link, each name once, in the
    /// order in which they were met.
    used: Names = .empty,
    /// What one of their objects has for the whole link, and which of it are
    /// functions.
    defined: Names = .empty,
    functions: Names = .empty,

    /// Reads `file`: an archive's every object, or one object.
    pub fn add(self: *Taken, arena: Allocator, file: []const u8) Error!void {
        var objects = try objectsIn(file);
        while (try objects.next()) |object| try self.addObject(arena, object);
    }

    /// The next of the names that the optimizer is told to keep for the
    /// libraries of a program of `format`, from `at` on, which it moves.
    pub fn next(self: *const Taken, at: *usize, format: Format) ?[]const u8 {
        while (at.* < self.used.count()) {
            const name = self.used.keys()[at.*];
            at.* += 1;
            if (self.asks(name, format)) return name;
        }
        return null;
    }

    /// Whether the optimizer is told to keep the program's `name` for the
    /// libraries.
    fn asks(self: *const Taken, name: []const u8, format: Format) bool {
        if (!self.used.contains(name)) return false;
        return switch (format) {
            .elf => !self.defined.contains(name),
            .macho => !(self.functions.contains(name) and isOfAHeader(name)),
        };
    }

    /// The names that `object`, one of the program's own once it is optimized,
    /// defines for the last link although a library uses or has them and the
    /// optimizer took them for the program's alone: the link could give a
    /// library that definition, and the optimizer may have changed how it takes
    /// its arguments (GitHub #1394).
    pub fn exposedBy(self: *const Taken, arena: Allocator, object: []const u8) Error![]const []const u8 {
        const format: Format = if (isElf(object)) .elf else .macho;
        var seen: std.ArrayList([]const u8) = .empty;
        for (try symbolsOf(arena, object)) |symbol| {
            // What it was told it has kept. A name that a program's source
            // hides (the kernels that a library's C code calls, say) looks in
            // an ELF object like one that the optimizer made private.
            if (symbol.what == .used or symbol.kept or self.asks(symbol.name, format)) continue;
            if (self.used.contains(symbol.name) or self.defined.contains(symbol.name)) try seen.append(arena, symbol.name);
        }
        return seen.items;
    }

    /// Whether a function that both the libraries and the program can have is a
    /// C++ header's, the same in both. A C function never is, nor are the few of
    /// C++'s that a program may have in place of the library's: `operator new`
    /// and `delete`, and what libc++ calls to end a process.
    fn isOfAHeader(name: []const u8) bool {
        if (!std.mem.startsWith(u8, name, "__Z")) return false;
        for ([_][]const u8{ "__Znw", "__Zna", "__Zdl", "__Zda", "__ZNSt4__Cr22__libcpp_verbose_abort" }) |replaced| if (std.mem.startsWith(u8, name, replaced)) return false;
        return true;
    }

    fn addObject(self: *Taken, arena: Allocator, object: []const u8) Error!void {
        for (try symbolsOf(arena, object)) |symbol| switch (symbol.what) {
            .used => try self.used.put(arena, symbol.name, {}),
            .data => try self.defined.put(arena, symbol.name, {}),
            .function => {
                try self.defined.put(arena, symbol.name, {});
                try self.functions.put(arena, symbol.name, {});
            },
        };
    }
};

/// The objects in `file`: an archive's, one after the other, or the one object
/// that it is.
pub fn objectsIn(file: []const u8) error{NotALibrary}!Objects {
    if (std.mem.startsWith(u8, file, archive_magic)) return .{ .file = file, .at = archive_magic.len };
    return if (isObject(file)) .{ .file = file, .alone = true } else error.NotALibrary;
}

pub const Objects = struct {
    file: []const u8,
    at: usize = 0,
    alone: bool = false,

    pub fn next(self: *Objects) error{NotALibrary}!?[]const u8 {
        const file = self.file;
        if (self.alone) {
            if (self.at == file.len) return null;
            self.at = file.len;
            return file;
        }
        while (self.at < file.len) {
            if (file.len - self.at < @sizeOf(MemberHead)) return error.NotALibrary;
            const head = std.mem.bytesToValue(MemberHead, file[self.at..][0..@sizeOf(MemberHead)]);
            if (!std.mem.eql(u8, &head.end, "`\n")) return error.NotALibrary;
            const size = std.fmt.parseInt(usize, std.mem.trim(u8, &head.size, " "), 10) catch return error.NotALibrary;
            self.at += @sizeOf(MemberHead);
            if (size > file.len - self.at) return error.NotALibrary;
            var member = file[self.at..][0..size];
            // BSD's archives write a long name before the member, and count it.
            if (std.mem.startsWith(u8, &head.name, "#1/")) {
                const len = std.fmt.parseInt(usize, std.mem.trim(u8, head.name[3..], " "), 10) catch return error.NotALibrary;
                if (len > member.len) return error.NotALibrary;
                member = member[len..];
            }
            self.at += size + size % 2;
            // The archive's own index of symbols, and what another compiler
            // wrote beside its objects, are none.
            if (isObject(member)) return member;
        }
        return null;
    }
};

/// What an object says to the whole link of one name.
const Named = struct {
    name: []const u8,
    /// Whether it uses it and leaves it to the link, or has it.
    what: enum { used, data, function },
    /// Of what it has: whether the linker that optimized it had seen a library
    /// name it, and left it as the library knows it.
    kept: bool = false,
};

/// The names of `object` that are for the whole link. They point into it.
fn symbolsOf(arena: Allocator, object: []const u8) Error![]const Named {
    var named: std.ArrayList(Named) = .empty;
    try (if (isElf(object)) elfSymbols(arena, object, &named) else machoSymbols(arena, object, &named));
    return named.items;
}

fn machoSymbols(arena: Allocator, object: []const u8, named: *std.ArrayList(Named)) Error!void {
    const head = std.mem.bytesToValue(macho.mach_header_64, object[0..@sizeOf(macho.mach_header_64)]);
    var commands = macho.LoadCommandIterator.init(&head, object[@sizeOf(macho.mach_header_64)..]) catch return error.NotAnObject;
    // Whether each section holds instructions: a symbol says its section by
    // its number, from 1.
    var code: std.ArrayList(bool) = .empty;
    while (commands.next() catch return error.NotAnObject) |command| switch (command.hdr.cmd) {
        .SEGMENT_64 => for (command.getSections()) |section| try code.append(arena, section.isCode()),
        .SYMTAB => {
            const table = command.cast(macho.symtab_command) orelse return error.NotAnObject;
            const symbols = try part(object, table.symoff, @as(u64, table.nsyms) * @sizeOf(macho.nlist_64));
            const strings = try part(object, table.stroff, table.strsize);
            for (std.mem.bytesAsSlice(macho.nlist_64, symbols)) |symbol| {
                // Named by the object for the whole link.
                if (symbol.n_type.bits.is_stab != 0 or !symbol.n_type.bits.ext) continue;
                const name = try textAt(strings, symbol.n_strx);
                if (name.len == 0) continue;
                switch (symbol.n_type.bits.type) {
                    // Defined nowhere in it. A size where a definition has
                    // its address is one: a common symbol.
                    .undf => if (symbol.n_value == 0) try named.append(arena, .{ .name = name, .what = .used }),
                    .sect => try named.append(arena, .{ .name = name, .what = if (symbol.n_sect >= 1 and symbol.n_sect <= code.items.len and code.items[symbol.n_sect - 1]) .function else .data }),
                    else => {},
                }
            }
        },
        else => {},
    };
}

fn elfSymbols(arena: Allocator, object: []const u8, named: *std.ArrayList(Named)) Error!void {
    for (try elfTable(arena, object)) |entry| {
        const symbol, const name = entry;
        const binding = symbol.st_info >> 4;
        if (binding == elf.STB_LOCAL) continue;
        if (symbol.st_shndx == elf.SHN_UNDEF) {
            try named.append(arena, .{ .name = name, .what = .used });
            continue;
        }
        // What was private to the program and another of its parts uses comes
        // out hidden and strong. A header's function that a library names
        // as well stays weak, and what the program shows to all is in sight.
        const hidden = symbol.st_other & 3 == @backingInt(elf.STV.HIDDEN);
        try named.append(arena, .{ .name = name, .what = if (symbol.st_info & 15 == elf.STT_FUNC) .function else .data, .kept = !hidden or binding != elf.STB_GLOBAL });
    }
}

/// The names of the functions that `object`, an ELF one, has a body of, those that it alone knows
/// among them. They point into it.
pub fn functionsOf(arena: Allocator, object: []const u8) Error![]const []const u8 {
    if (!isElf(object)) return error.NotAnObject;
    var names: std.ArrayList([]const u8) = .empty;
    for (try elfTable(arena, object)) |entry| if (entry[0].st_info & 15 == elf.STT_FUNC and entry[0].st_shndx != elf.SHN_UNDEF) try names.append(arena, entry[1]);
    return names.items;
}

/// The symbols of an ELF object that have a name, each with that.
fn elfTable(arena: Allocator, object: []const u8) Error![]const struct { elf.Elf64_Sym, []const u8 } {
    var table: std.ArrayList(struct { elf.Elf64_Sym, []const u8 }) = .empty;
    const head = std.mem.bytesToValue(elf.Elf64_Ehdr, object[0..@sizeOf(elf.Elf64_Ehdr)]);
    if (head.e_shoff == 0) return &.{};
    const first = std.mem.bytesToValue(elf.Elf64_Shdr, (try part(object, head.e_shoff, @sizeOf(elf.Elf64_Shdr)))[0..@sizeOf(elf.Elf64_Shdr)]);
    // So many sections that their number does not fit: the first says it.
    const count: u64 = if (head.e_shnum == 0) first.sh_size else head.e_shnum;
    const sections = std.mem.bytesAsSlice(elf.Elf64_Shdr, try part(object, head.e_shoff, std.math.mul(u64, count, @sizeOf(elf.Elf64_Shdr)) catch return error.NotAnObject));
    for (sections) |section| {
        if (section.sh_type != elf.SHT_SYMTAB) continue;
        if (section.sh_link >= sections.len or section.sh_size % @sizeOf(elf.Elf64_Sym) != 0) return error.NotAnObject;
        const text = sections[section.sh_link];
        const strings = try part(object, text.sh_offset, text.sh_size);
        for (std.mem.bytesAsSlice(elf.Elf64_Sym, try part(object, section.sh_offset, section.sh_size))) |symbol| {
            const name = try textAt(strings, symbol.st_name);
            if (name.len > 0) try table.append(arena, .{ symbol, name });
        }
    }
    return table.items;
}

fn textAt(strings: []const u8, at: u32) error{NotAnObject}![]const u8 {
    if (at >= strings.len) return error.NotAnObject;
    return std.mem.sliceTo(strings[at..], 0);
}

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

fn isObject(bytes: []const u8) bool {
    return isElf(bytes) or (bytes.len >= @sizeOf(macho.mach_header_64) and std.mem.readInt(u32, bytes[0..4], .little) == macho.MH_MAGIC_64);
}

/// Of a 64-bit little-endian processor, as every one that Crane is built for.
fn isElf(bytes: []const u8) bool {
    return bytes.len >= @sizeOf(elf.Elf64_Ehdr) and std.mem.startsWith(u8, bytes, elf.MAGIC) and bytes[elf.EI.CLASS] == elf.ELFCLASS64 and bytes[elf.EI.DATA] == elf.ELFDATA2LSB;
}

fn part(object: []const u8, offset: u64, len: u64) error{NotAnObject}![]const u8 {
    if (offset > object.len or len > object.len - offset) return error.NotAnObject;
    return object[@intCast(offset)..][0..@intCast(len)];
}

// ----------------------------------------------------------------------------
// Tests.

const Symbol = struct { name: []const u8, section: enum(u8) { none = 0, code = 1, data = 2 } = .none, external: bool = true, value: u64 = 0 };

/// An object with a section of code, one of data and a table of `symbols`.
fn objectWith(arena: Allocator, symbols: []const Symbol) ![]const u8 {
    var strings: std.ArrayList(u8) = .empty;
    try strings.append(arena, 0);
    var list: std.ArrayList(macho.nlist_64) = .empty;
    for (symbols) |symbol| {
        try list.append(arena, .{
            .n_strx = @intCast(strings.items.len),
            .n_type = .{ .bits = .{ .ext = symbol.external, .type = if (symbol.section == .none) .undf else .sect, .pext = false, .is_stab = 0 } },
            .n_sect = @backingInt(symbol.section),
            .n_desc = @bitCast(@as(u16, 0)),
            .n_value = symbol.value,
        });
        try strings.print(arena, "{s}\x00", .{symbol.name});
    }
    const segment = @sizeOf(macho.segment_command_64) + 2 * @sizeOf(macho.section_64);
    const commands = segment + @sizeOf(macho.symtab_command);
    const table: u32 = @sizeOf(macho.mach_header_64) + commands;
    const strings_at: u32 = table + @as(u32, @intCast(list.items.len * @sizeOf(macho.nlist_64)));
    var object: std.ArrayList(u8) = .empty;
    try object.appendSlice(arena, std.mem.asBytes(&macho.mach_header_64{ .cputype = macho.CPU_TYPE_ARM64, .filetype = macho.MH_OBJECT, .ncmds = 2, .sizeofcmds = commands }));
    try object.appendSlice(arena, std.mem.asBytes(&macho.segment_command_64{ .cmdsize = segment, .segname = @splat(0), .nsects = 2 }));
    for ([_]u32{ macho.S_ATTR_PURE_INSTRUCTIONS, 0 }) |flags| try object.appendSlice(arena, std.mem.asBytes(&macho.section_64{ .sectname = @splat(0), .segname = @splat(0), .flags = flags }));
    try object.appendSlice(arena, std.mem.asBytes(&macho.symtab_command{ .cmdsize = @sizeOf(macho.symtab_command), .symoff = table, .nsyms = @intCast(list.items.len), .stroff = strings_at, .strsize = @intCast(strings.items.len) }));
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
    const first = try objectWith(arena, &.{ .{ .name = "_crane_a" }, .{ .name = "_own", .section = .code }, .{ .name = "_malloc" } });
    // A common symbol, one of the object's own, and one more use of a name.
    const second = try objectWith(arena, &.{ .{ .name = "_common", .value = 64 }, .{ .name = "_private", .external = false }, .{ .name = "_crane_a" }, .{ .name = "_crane_b" } });
    var taken: Taken = .{};
    try taken.add(arena, try archiveOf(arena, &.{ "__.SYMDEF is not an object", first, second, "nor is this" }));
    try expectTaken(&.{ "_crane_a", "_malloc", "_crane_b" }, &taken);
    // One object by itself is a library of one.
    taken = .{};
    try taken.add(arena, second);
    try expectTaken(&.{ "_crane_a", "_crane_b" }, &taken);
}

fn expectTaken(names: []const []const u8, taken: *const Taken) !void {
    var at: usize = 0;
    for (names) |name| try testing.expectEqualStrings(name, taken.next(&at, .macho) orelse "none");
    try testing.expectEqual(null, taken.next(&at, .macho));
}

test "a header's function that the libraries have too is the program's own, and nothing else that they have is" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const names = [_][]const u8{
        // std::string::__throw_length_error(), and the counter in a function of
        // a header, one for all who call it.
        "__ZNSt4__Cr12basic_stringIcE20__throw_length_errorEv", "__ZZN5cppgc8internal5IndexEvE16registered_index",
        // What a program may have in place of the library's: operator new(),
        // operator delete[](), std::__libcpp_verbose_abort() and C's own.
        "__Znwm",                                               "__ZdaPv",
        "__ZNSt4__Cr22__libcpp_verbose_abortEPKcz",             "_malloc",
    };
    var uses: [names.len]Symbol = undefined;
    var has: [names.len]Symbol = undefined;
    for (names, &uses, &has, 0..) |name, *use, *own, i| {
        use.* = .{ .name = name };
        own.* = .{ .name = name, .section = if (i == 1) .data else .code };
    }
    // Whichever of the two comes first.
    for ([_][2][]const Symbol{ .{ &uses, &has }, .{ &has, &uses } }) |order| {
        var taken: Taken = .{};
        for (order) |symbols| try taken.add(arena, try archiveOf(arena, &.{try objectWith(arena, symbols)}));
        try expectTaken(names[1..], &taken);
    }
    // One that no library has is taken.
    var taken: Taken = .{};
    try taken.add(arena, try objectWith(arena, &uses));
    try expectTaken(&names, &taken);
}

test "a definition that the last link could give a library is named, unless the library asked for it or the program keeps it to itself" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // std::vector<unsigned char>::emplace_back<unsigned char const &>(), which one object of a library uses and another has.
    const append = "__ZNSt4__Cr6vectorIhNS_9allocatorIhEEE12emplace_backIJRKhEEERhDpOT_";
    var taken: Taken = .{};
    try taken.add(arena, try archiveOf(arena, &.{
        try objectWith(arena, &.{ .{ .name = append }, .{ .name = "_crane_a" }, .{ .name = "_malloc" } }),
        try objectWith(arena, &.{ .{ .name = append, .section = .code }, .{ .name = "_table", .section = .data }, .{ .name = "_a_step", .section = .code } }),
    }));
    // What the optimizer took for the program's own, and shows.
    const seen = try taken.exposedBy(arena, try objectWith(arena, &.{
        .{ .name = append, .section = .code },     .{ .name = "_table", .section = .data }, .{ .name = "_a_step", .section = .code },
        // Asked for by the library, no library's, and used by the program itself.
        .{ .name = "_crane_a", .section = .code }, .{ .name = "_main", .section = .code },  .{ .name = "_free" },
    }));
    try testing.expectEqual(3, seen.len);
    for ([_][]const u8{ append, "_table", "_a_step" }, seen) |want, name| try testing.expectEqualStrings(want, name);
    // Its own, and nobody's else.
    const kept = try taken.exposedBy(arena, try objectWith(arena, &.{ .{ .name = append, .section = .code, .external = false }, .{ .name = "_crane_a", .section = .code } }));
    try testing.expectEqual(0, kept.len);
}

/// A name of an ELF object.
const ElfName = struct { name: []const u8, binding: u8 = elf.STB_GLOBAL, visibility: elf.STV = .DEFAULT, type: u8 = elf.STT_FUNC, section: u16 = 1 };

/// An ELF object with a table of `names`, and its number of sections where one
/// of 100,000 has it when `many`.
fn elfWith(arena: Allocator, names: []const ElfName, many: bool) ![]const u8 {
    var strings: std.ArrayList(u8) = .empty;
    try strings.append(arena, 0);
    var symbols: std.ArrayList(elf.Elf64_Sym) = .empty;
    try symbols.append(arena, std.mem.zeroes(elf.Elf64_Sym));
    for (names) |name| {
        try symbols.append(arena, .{ .st_name = @intCast(strings.items.len), .st_info = name.binding << 4 | name.type, .st_other = @backingInt(name.visibility), .st_shndx = name.section, .st_value = 0, .st_size = 0 });
        try strings.print(arena, "{s}\x00", .{name.name});
    }
    const table = std.mem.sliceAsBytes(symbols.items);
    var head = std.mem.zeroes(elf.Elf64_Ehdr);
    @memcpy(head.e_ident[0..4], elf.MAGIC);
    head.e_ident[elf.EI.CLASS] = elf.ELFCLASS64;
    head.e_ident[elf.EI.DATA] = elf.ELFDATA2LSB;
    head.e_shoff = @sizeOf(elf.Elf64_Ehdr);
    head.e_shnum = if (many) 0 else 3;
    var sections: [3]elf.Elf64_Shdr = @splat(std.mem.zeroes(elf.Elf64_Shdr));
    if (many) sections[0].sh_size = 3;
    const after = @sizeOf(elf.Elf64_Ehdr) + @sizeOf(@TypeOf(sections));
    sections[1].sh_type = elf.SHT_SYMTAB;
    sections[1].sh_offset = after;
    sections[1].sh_size = table.len;
    sections[1].sh_link = 2;
    sections[2].sh_type = elf.SHT_STRTAB;
    sections[2].sh_offset = after + table.len;
    sections[2].sh_size = strings.items.len;
    return std.mem.concat(arena, u8, &.{ std.mem.asBytes(&head), std.mem.asBytes(&sections), table, strings.items });
}

test "of an ELF program what was private and comes out for the whole link has no library's name, and what a library names stays weak or in sight" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const append = "_ZNSt4__Cr6vectorIhNS_9allocatorIhEEE12emplace_backIJRKhEEERhDpOT_";
    for ([_]bool{ false, true }) |many| {
        var taken: Taken = .{};
        try taken.add(arena, try archiveOf(arena, &.{
            try elfWith(arena, &.{ .{ .name = append, .section = elf.SHN_UNDEF }, .{ .name = "malloc", .section = elf.SHN_UNDEF }, .{ .name = "step", .binding = elf.STB_LOCAL } }, many),
            try elfWith(arena, &.{ .{ .name = append, .binding = elf.STB_WEAK }, .{ .name = "table", .type = elf.STT_OBJECT } }, false),
        }));
        const seen = try taken.exposedBy(arena, try elfWith(arena, &.{
            .{ .name = append, .visibility = .HIDDEN },
            .{ .name = "table", .visibility = .HIDDEN, .type = elf.STT_OBJECT },
            // A library's own is no name for the link, and this one nobody has.
            .{ .name = "step", .visibility = .HIDDEN },
            .{ .name = "crane.start", .visibility = .HIDDEN },
        }, many));
        try testing.expectEqual(2, seen.len);
        for ([_][]const u8{ append, "table" }, seen) |want, name| try testing.expectEqualStrings(want, name);
        const kept = try taken.exposedBy(arena, try elfWith(arena, &.{
            .{ .name = append, .binding = elf.STB_WEAK, .visibility = .HIDDEN },
            .{ .name = "malloc" },
            .{ .name = "table", .section = elf.SHN_UNDEF },
        }, many));
        try testing.expectEqual(0, kept.len);
    }
    const cut = try elfWith(arena, &.{.{ .name = "malloc" }}, false);
    var taken: Taken = .{};
    try testing.expectError(error.NotAnObject, taken.add(arena, cut[0 .. cut.len - 1]));
}

test "of an ELF program what its source hides and a library calls by its name is the library's to call" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // A kernel of the JPEG decoder's (kit/image_codecs/jpeg_kernels.zig), which the program has and C code of a library names.
    var taken: Taken = .{};
    try taken.add(arena, try archiveOf(arena, &.{
        try elfWith(arena, &.{ .{ .name = "crane_jpeg_colors", .section = elf.SHN_UNDEF }, .{ .name = "jpeg_colors", .section = elf.SHN_UNDEF } }, false),
        try elfWith(arena, &.{.{ .name = "jpeg_colors" }}, false),
    }));
    const seen = try taken.exposedBy(arena, try elfWith(arena, &.{
        .{ .name = "crane_jpeg_colors", .visibility = .HIDDEN },
        // The library has this one itself: the program's is not for it.
        .{ .name = "jpeg_colors", .visibility = .HIDDEN },
    }, false));
    try testing.expectEqual(1, seen.len);
    try testing.expectEqualStrings("jpeg_colors", seen[0]);
    // And the optimizer is told of the first alone.
    var at: usize = 0;
    try testing.expectEqualStrings("crane_jpeg_colors", taken.next(&at, .elf).?);
    try testing.expectEqual(null, taken.next(&at, .elf));
}

test "what is no library, or one cut short, is refused" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var taken: Taken = .{};
    try testing.expectError(error.NotALibrary, taken.add(arena, "no library"));
    const object = try objectWith(arena, &.{.{ .name = "_crane_a" }});
    const archive = try archiveOf(arena, &.{object});
    try testing.expectError(error.NotALibrary, taken.add(arena, archive[0 .. archive.len - 8]));
    try testing.expectError(error.NotALibrary, taken.add(arena, archive[0 .. archive_magic.len + 20]));
    try testing.expectError(error.NotAnObject, taken.add(arena, object[0 .. object.len - 9]));
}
