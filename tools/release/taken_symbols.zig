//! What the libraries of a Mach-O program take from the program's own code
//! (GitHub #790): the names that their objects use and leave to the link.
//!
//! The optimizer that makes a release one program (kit_build.zig
//! `optimizeAtLink`) makes everything private that nobody outside the code
//! names, and drops what then nobody calls. For an ELF program it is given the
//! libraries and reads them itself. It is the toolchain's ELF linker, though,
//! and cannot read a Mach-O library: for a macOS program it is told these
//! names instead (`-u`).
//!
//! A C++ function that the libraries have themselves is not among them, and the
//! program's copy of it is its own. There are a dozen: functions of a header,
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
//! the machine code that came of it (GitHub #1394).

const std = @import("std");
const Allocator = std.mem.Allocator;
const macho = std.macho;
const testing = std.testing;

const Names = std.StringArrayHashMapUnmanaged(void);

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
        if (!std.mem.startsWith(u8, file, archive_magic)) return if (isObject(file)) self.addObject(arena, file) else error.NotALibrary;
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
            // The archive's own index of symbols, and what another compiler
            // wrote beside its objects, are none.
            if (isObject(member)) try self.addObject(arena, member);
            at += size + size % 2;
        }
    }

    /// The next of the names that the program has to have for the libraries,
    /// from `at` on, which it moves.
    pub fn next(self: *const Taken, at: *usize) ?[]const u8 {
        while (at.* < self.used.count()) {
            const name = self.used.keys()[at.*];
            at.* += 1;
            if (self.asks(name)) return name;
        }
        return null;
    }

    /// Whether the program has to have `name` for the libraries.
    fn asks(self: *const Taken, name: []const u8) bool {
        return self.used.contains(name) and !(self.functions.contains(name) and isOfAHeader(name));
    }

    /// The names that `object`, one of the program's own once it is optimized,
    /// defines for the last link although a library uses or has them and the
    /// optimizer was not told: the link could give a library that definition,
    /// and the optimizer may have changed how it takes its arguments (GitHub
    /// #1394).
    pub fn exposedBy(self: *const Taken, arena: Allocator, object: []const u8) Error![]const []const u8 {
        var own: Taken = .{};
        try own.addObject(arena, object);
        var seen: std.ArrayList([]const u8) = .empty;
        for (own.defined.keys()) |name| {
            if ((self.used.contains(name) or self.defined.contains(name)) and !self.asks(name)) try seen.append(arena, name);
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
                    if (symbol.n_strx >= strings.len) return error.NotAnObject;
                    const name = std.mem.sliceTo(strings[symbol.n_strx..], 0);
                    if (name.len == 0) continue;
                    switch (symbol.n_type.bits.type) {
                        // Defined nowhere in it. A size where a definition has
                        // its address is one: a common symbol.
                        .undf => if (symbol.n_value == 0) try self.used.put(arena, name, {}),
                        .sect => {
                            try self.defined.put(arena, name, {});
                            if (symbol.n_sect >= 1 and symbol.n_sect <= code.items.len and code.items[symbol.n_sect - 1]) try self.functions.put(arena, name, {});
                        },
                        else => {},
                    }
                }
            },
            else => {},
        };
    }
};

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
    return bytes.len >= @sizeOf(macho.mach_header_64) and std.mem.readInt(u32, bytes[0..4], .little) == macho.MH_MAGIC_64;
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
    for (names) |name| try testing.expectEqualStrings(name, taken.next(&at) orelse "none");
    try testing.expectEqual(null, taken.next(&at));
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
    // What the optimizer made for all to see, with one change or another of its own: a dozen megabytes further on V8 calls it by the name.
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
