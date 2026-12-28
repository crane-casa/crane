//! The static libraries that a program is linked of, for a linker that takes every member of each
//! (GitHub #2036).
//!
//! Most linkers take a member when something asks for a symbol of it. So nobody notices when two
//! libraries have an object that defines the same: the first library that is asked answers, and the
//! other's member stays out. Zig's own linker for ELF, which puts changes into a program, takes every
//! member as it comes to it (Zig 0.17.1, src/link/Elf2.zig `loadArchive`), and says of such a symbol
//! that it has multiple definitions. V8's libraries are such a pair: the Rust one has two members that
//! the main one holds too.
//!
//! `without` writes a copy of a library without those members. A member goes when a symbol that it
//! defines for the whole program is defined for the whole program by a member of a library before it. A
//! weak symbol is no such twin: every linker takes either. A member that defines anything that none of
//! those does stays, and the linker says what it finds twice.
//!
//! The libraries are those of ELF (the index is "/" or "/SYM64/", long names in "//"), and their
//! members are objects for a 64-bit machine with the low byte first.

const std = @import("std");
const elf = std.elf;
const Allocator = std.mem.Allocator;

pub const Error = error{
    /// It does not begin as a static library does, or it only names its members' files.
    NotAnArchive,
    /// A header, a size or an offset of it leads out of it.
    DamagedArchive,
} || Allocator.Error;

/// The library `own` without the members that have a twin in one of `others`; null when it has none.
/// The caller frees it.
pub fn without(gpa: Allocator, own: *const Archive, others: []const Archive) Error!?[]u8 {
    const gone = try gpa.alloc(bool, own.members.len);
    defer gpa.free(gone);
    for (own.members, gone) |member, *goes| goes.* = try isTwin(member, others);
    return if (std.mem.indexOfScalar(bool, gone, true) != null) try own.write(gpa, gone) else null;
}

fn isTwin(member: Member, others: []const Archive) Error!bool {
    var twice = false;
    var symbols = try Symbols.of(member.content);
    while (try symbols.next()) |symbol| if (symbol.defined and symbol.strong and try defines(others, symbol.name, .strongly)) {
        twice = true;
    };
    if (!twice) return false;
    symbols = try Symbols.of(member.content);
    while (try symbols.next()) |symbol| if (symbol.defined and !try defines(others, symbol.name, .at_all)) return false;
    return true;
}

/// Whether one of `archives` defines `name` for the whole program, and as strongly as asked.
fn defines(archives: []const Archive, name: []const u8, how: enum { at_all, strongly }) Error!bool {
    for (archives) |archive| {
        const start = archive.index.get(name) orelse continue;
        if (how == .at_all) return true;
        const at = std.sort.binarySearch(Member, archive.members, start, Member.order) orelse return error.DamagedArchive;
        var symbols = try Symbols.of(archive.members[at].content);
        while (try symbols.next()) |symbol| if (symbol.defined and symbol.strong and std.mem.eql(u8, symbol.name, name)) return true;
    }
    return false;
}

const Member = struct {
    /// Where its header begins, and where the next member's does.
    start: usize,
    end: usize,
    name: []const u8,
    content: []const u8,

    fn order(start: usize, member: Member) std.math.Order {
        return std.math.order(start, member.start);
    }
};

pub const Archive = struct {
    bytes: []const u8,
    /// The index as the archive has it, and the long names' member, header and all.
    table: ?Table,
    long: []const u8,
    members: []const Member,
    /// Where the header of the member begins that defines a symbol; of several, the first.
    index: std.StringHashMapUnmanaged(usize),

    /// The archive's index: a count, that many places of members, the symbols' names.
    /// Its numbers have the high byte first and are of 4 bytes, or of 8.
    const Table = struct {
        header: *const elf.ar_hdr,
        width: usize,
        count: usize,
        places: []const u8,
        names: []const u8,

        fn read(header: *const elf.ar_hdr, content: []const u8, width: usize) error{DamagedArchive}!Table {
            if (content.len < width) return error.DamagedArchive;
            const count = number(content, width);
            if (count > (content.len - width) / width) return error.DamagedArchive;
            const names_at = width * (1 + count);
            return .{ .header = header, .width = width, .count = count, .places = content[width..names_at], .names = content[names_at..] };
        }

        fn number(bytes: []const u8, width: usize) usize {
            return switch (width) {
                4 => std.mem.readInt(u32, bytes[0..4], .big),
                else => std.math.cast(usize, std.mem.readInt(u64, bytes[0..8], .big)) orelse std.math.maxInt(usize),
            };
        }

        const Entries = struct {
            table: *const Table,
            at: usize = 0,
            name_at: usize = 0,

            fn next(self: *Entries) error{DamagedArchive}!?struct { name: []const u8, place: usize } {
                if (self.at == self.table.count) return null;
                const place = number(self.table.places[self.at * self.table.width ..], self.table.width);
                const end = std.mem.findScalarPos(u8, self.table.names, self.name_at, 0) orelse return error.DamagedArchive;
                defer {
                    self.at += 1;
                    self.name_at = end + 1;
                }
                return .{ .name = self.table.names[self.name_at..end], .place = place };
            }
        };
    };

    /// `bytes` stay the caller's, and there as long as this.
    pub fn read(gpa: Allocator, bytes: []const u8) Error!Archive {
        if (!std.mem.startsWith(u8, bytes, elf.ARMAG)) return error.NotAnArchive;
        var members: std.ArrayList(Member) = .empty;
        errdefer members.deinit(gpa);
        var index: std.StringHashMapUnmanaged(usize) = .empty;
        errdefer index.deinit(gpa);
        var table: ?Table = null;
        var long: []const u8 = "";
        var at: usize = elf.ARMAG.len;
        while (at < bytes.len) {
            const from = at + @sizeOf(elf.ar_hdr);
            if (from > bytes.len) return error.DamagedArchive;
            const header: *const elf.ar_hdr = @ptrCast(bytes[at..from]);
            const size = header.size() catch return error.DamagedArchive;
            if (!std.mem.eql(u8, &header.ar_fmag, elf.ARFMAG) or size > bytes.len - from) return error.DamagedArchive;
            const content = bytes[from..][0..size];
            // A member of an odd size is followed by a byte that fills up; the last one's may lack.
            const end = @min(bytes.len, from + size + size % 2);
            if (header.isSymtab() or header.isSymtab64()) {
                table = try .read(header, content, if (header.isSymtab()) 4 else 8);
            } else if (header.isStrtab()) {
                long = bytes[at..end];
            } else try members.append(gpa, .{ .start = at, .end = end, .name = try nameOf(header, long), .content = content });
            at = end;
        }
        if (table) |*known| {
            try index.ensureTotalCapacity(gpa, std.math.cast(u32, known.count) orelse return error.DamagedArchive);
            var entries: Table.Entries = .{ .table = known };
            while (try entries.next()) |entry| {
                const found = index.getOrPutAssumeCapacity(entry.name);
                if (!found.found_existing) found.value_ptr.* = entry.place;
            }
        }
        return .{ .bytes = bytes, .table = table, .long = long, .members = try members.toOwnedSlice(gpa), .index = index };
    }

    pub fn deinit(self: Archive, gpa: Allocator) void {
        gpa.free(self.members);
        var index = self.index;
        index.deinit(gpa);
    }

    fn nameOf(header: *const elf.ar_hdr, long: []const u8) error{DamagedArchive}![]const u8 {
        if (header.name()) |name| return name;
        const at = (header.nameOffset() catch return error.DamagedArchive).?;
        const names = if (long.len > 0) long[@sizeOf(elf.ar_hdr)..] else long;
        if (at >= names.len) return error.DamagedArchive;
        return std.mem.trimEnd(u8, std.mem.sliceTo(names[at..], '\n'), "/");
    }

    /// The archive's bytes without the members that are `gone`.
    fn write(self: *const Archive, gpa: Allocator, gone: []const bool) Error![]u8 {
        // Where each member begins in the new one, counted from the first.
        const places = try gpa.alloc(usize, self.members.len);
        defer gpa.free(places);
        var size: usize = 0;
        for (self.members, gone, places) |member, goes, *place| {
            place.* = size;
            if (!goes) size += member.end - member.start;
        }
        var out: std.Io.Writer.Allocating = try .initCapacity(gpa, size + self.long.len + if (self.table) |table| table.names.len + table.places.len + 128 else 64);
        defer out.deinit();
        const w = &out.writer;
        self.writeTo(gpa, w, gone, places) catch |err| switch (err) {
            error.WriteFailed => return error.OutOfMemory,
            else => |other| return other,
        };
        return out.toOwnedSlice();
    }

    fn writeTo(self: *const Archive, gpa: Allocator, w: *std.Io.Writer, gone: []const bool, places: []const usize) (Error || std.Io.Writer.Error)!void {
        try w.writeAll(elf.ARMAG);
        if (self.table) |*table| {
            var kept: std.ArrayList(usize) = .empty;
            defer kept.deinit(gpa);
            var names: std.ArrayList(u8) = .empty;
            defer names.deinit(gpa);
            var entries: Table.Entries = .{ .table = table };
            while (try entries.next()) |entry| {
                const at = std.sort.binarySearch(Member, self.members, entry.place, Member.order) orelse return error.DamagedArchive;
                if (gone[at]) continue;
                try kept.append(gpa, places[at]);
                try names.appendSlice(gpa, entry.name);
                try names.append(gpa, 0);
            }
            const size = table.width * (1 + kept.items.len) + names.items.len;
            const first = elf.ARMAG.len + @sizeOf(elf.ar_hdr) + size + size % 2 + self.long.len;
            var header = table.header.*;
            _ = std.fmt.bufPrint(&header.ar_size, "{d: <10}", .{size}) catch return error.DamagedArchive;
            try w.writeAll(std.mem.asBytes(&header));
            switch (table.width) {
                4 => {
                    try w.writeInt(u32, @intCast(kept.items.len), .big);
                    for (kept.items) |place| try w.writeInt(u32, std.math.cast(u32, first + place) orelse return error.DamagedArchive, .big);
                },
                else => {
                    try w.writeInt(u64, kept.items.len, .big);
                    for (kept.items) |place| try w.writeInt(u64, first + place, .big);
                },
            }
            try w.writeAll(names.items);
            if (size % 2 == 1) try w.writeByte(0);
        }
        try w.writeAll(self.long);
        for (self.members, gone) |member, goes| {
            if (!goes) try w.writeAll(self.bytes[member.start..member.end]);
        }
    }
};

/// The symbols of an object that the whole program sees: what it defines, and what it asks for.
pub const Symbols = struct {
    table: []const u8 = "",
    names: []const u8 = "",
    at: usize = 0,

    const Symbol = struct { name: []const u8, strong: bool, defined: bool };

    /// Of a member that is no object, such as a library's own notes: none.
    pub fn of(content: []const u8) error{DamagedArchive}!Symbols {
        if (!std.mem.startsWith(u8, content, elf.MAGIC)) return .{};
        const header = try read(elf.Elf64.Ehdr, content, 0);
        // One with more sections than its header can say has their number in the first of them.
        const sections: u64 = if (header.shnum > 0 or header.shoff == 0) header.shnum else (try read(elf.Elf64.Shdr, content, header.shoff)).size;
        for (0..@intCast(sections)) |i| {
            const section = try read(elf.Elf64.Shdr, content, header.shoff + i * @sizeOf(elf.Elf64.Shdr));
            if (section.type != .SYMTAB) continue;
            const names = try read(elf.Elf64.Shdr, content, header.shoff + @as(u64, section.link) * @sizeOf(elf.Elf64.Shdr));
            return .{ .table = try piece(content, section.offset, section.size), .names = try piece(content, names.offset, names.size) };
        }
        return .{};
    }

    pub fn next(self: *Symbols) error{DamagedArchive}!?Symbol {
        while (self.at < self.table.len) {
            const symbol = try read(elf.Elf64.Sym, self.table, self.at);
            self.at += @sizeOf(elf.Elf64.Sym);
            if (symbol.info.bind == .LOCAL) continue;
            if (symbol.name >= self.names.len) return error.DamagedArchive;
            return .{ .name = std.mem.sliceTo(self.names[symbol.name..], 0), .strong = symbol.info.bind != .WEAK, .defined = symbol.shndx != elf.SHN_UNDEF };
        }
        return null;
    }

    fn piece(content: []const u8, at: u64, size: u64) error{DamagedArchive}![]const u8 {
        if (at > content.len or size > content.len - at) return error.DamagedArchive;
        return content[@intCast(at)..][0..@intCast(size)];
    }

    /// A member lies on an even byte and no better.
    fn read(comptime T: type, bytes: []const u8, at: u64) error{DamagedArchive}!T {
        return std.mem.bytesToValue(T, try piece(bytes, at, @sizeOf(T)));
    }
};

const testing = std.testing;

pub const Written = struct { name: []const u8, bind: elf.STB = .GLOBAL, defined: bool = true };

/// An object as a compiler writes one, as far as a linker looks for its symbols: a header,
/// a symbol table and its names.
pub fn object(arena: Allocator, symbols: []const Written) ![]const u8 {
    var names: std.ArrayList(u8) = .empty;
    try names.append(arena, 0);
    var table: std.ArrayList(elf.Elf64.Sym) = .empty;
    try table.append(arena, std.mem.zeroes(elf.Elf64.Sym));
    for (symbols) |symbol| {
        try table.append(arena, .{
            .name = @intCast(names.items.len),
            .info = .{ .type = .FUNC, .bind = symbol.bind },
            .other = @fromBackingInt(@as(u8, 0)),
            .shndx = if (symbol.defined) 1 else 0,
            .value = 0,
            .size = 0,
        });
        try names.appendSlice(arena, symbol.name);
        try names.append(arena, 0);
    }
    const symbols_at = @sizeOf(elf.Elf64.Ehdr);
    const names_at = symbols_at + table.items.len * @sizeOf(elf.Elf64.Sym);
    const sections_at = std.mem.alignForward(usize, names_at + names.items.len, 8);
    var header = std.mem.zeroes(elf.Elf64.Ehdr);
    @memcpy(std.mem.asBytes(&header)[0..6], elf.MAGIC ++ [_]u8{ 2, 1 });
    header.shoff = sections_at;
    header.shentsize = @sizeOf(elf.Elf64.Shdr);
    header.shnum = 4;
    var sections = std.mem.zeroes([4]elf.Elf64.Shdr);
    sections[1].type = .PROGBITS;
    sections[2].type = .SYMTAB;
    sections[2].offset = symbols_at;
    sections[2].size = table.items.len * @sizeOf(elf.Elf64.Sym);
    sections[2].entsize = @sizeOf(elf.Elf64.Sym);
    sections[2].link = 3;
    sections[3].type = .STRTAB;
    sections[3].offset = names_at;
    sections[3].size = names.items.len;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, std.mem.asBytes(&header));
    try out.appendSlice(arena, std.mem.sliceAsBytes(table.items));
    try out.appendSlice(arena, names.items);
    try out.appendNTimes(arena, 0, sections_at - out.items.len);
    try out.appendSlice(arena, std.mem.asBytes(&sections));
    return out.items;
}

pub const Made = struct { name: []const u8, content: []const u8, symbols: []const []const u8 };

/// A static library as ar writes it, with its index and its long names.
pub fn library(arena: Allocator, members: []const Made) ![]const u8 {
    var long: std.ArrayList(u8) = .empty;
    var index: std.ArrayList(u8) = .empty;
    var names: std.ArrayList(u8) = .empty;
    var count: u32 = 0;
    for (members) |member| {
        if (member.name.len > 15) try long.appendSlice(arena, try std.fmt.allocPrint(arena, "{s}/\n", .{member.name}));
        for (member.symbols) |symbol| {
            count += 1;
            try names.appendSlice(arena, try std.fmt.allocPrint(arena, "{s}\x00", .{symbol}));
        }
    }
    const index_size = 4 + 4 * count + names.items.len;
    var at: usize = elf.ARMAG.len + 60 + std.mem.alignForward(usize, index_size, 2);
    if (long.items.len > 0) at += 60 + std.mem.alignForward(usize, long.items.len, 2);
    try index.appendSlice(arena, std.mem.asBytes(&std.mem.nativeToBig(u32, count)));
    for (members) |member| {
        for (member.symbols) |_| try index.appendSlice(arena, std.mem.asBytes(&std.mem.nativeToBig(u32, @intCast(at))));
        at += 60 + std.mem.alignForward(usize, member.content.len, 2);
    }
    try index.appendSlice(arena, names.items);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, elf.ARMAG);
    try put(arena, &out, "/", index.items);
    if (long.items.len > 0) try put(arena, &out, "//", long.items);
    var long_at: usize = 0;
    for (members) |member| {
        if (member.name.len > 15) {
            try put(arena, &out, try std.fmt.allocPrint(arena, "/{d}", .{long_at}), member.content);
            long_at += member.name.len + 2;
        } else try put(arena, &out, try std.fmt.allocPrint(arena, "{s}/", .{member.name}), member.content);
    }
    return out.items;
}

fn put(arena: Allocator, out: *std.ArrayList(u8), name: []const u8, content: []const u8) !void {
    try out.appendSlice(arena, try std.fmt.allocPrint(arena, "{s: <16}{d: <12}{d: <6}{d: <6}{s: <8}{d: <10}`\n", .{ name, 0, 0, 0, "644", content.len }));
    try out.appendSlice(arena, content);
    if (content.len % 2 == 1) try out.append(arena, '\n');
}

/// What is left of `own` beside `others`; null when it has no twin. The caller frees it.
fn rest(own: []const u8, others: []const []const u8) !?[]u8 {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const read = try arena.alloc(Archive, others.len);
    for (others, read) |bytes, *other| other.* = try .read(arena, bytes);
    return without(testing.allocator, &try .read(arena, own), read);
}

test "a member goes when another library defines its symbol, and the index says where the others are now" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const first: Made = .{ .name = "first.o", .content = try object(arena, &.{.{ .name = "one" }}), .symbols = &.{"one"} };
    const twin: Made = .{ .name = "a_twin_with_a_long_name.o", .content = try object(arena, &.{ .{ .name = "both" }, .{ .name = "one", .defined = false } }), .symbols = &.{"both"} };
    const last: Made = .{ .name = "another_with_a_long_name.o", .content = try object(arena, &.{ .{ .name = "two" }, .{ .name = "three" } }), .symbols = &.{ "two", "three" } };
    const other = try library(arena, &.{
        .{ .name = "x.o", .content = try object(arena, &.{.{ .name = "far" }}), .symbols = &.{"far"} },
        .{ .name = "y.o", .content = try object(arena, &.{.{ .name = "both" }}), .symbols = &.{"both"} },
    });
    const out = (try rest(try library(arena, &.{ first, twin, last }), &.{other})).?;
    defer testing.allocator.free(out);
    // What is left is the library that ar would have made of the other two, but for the
    // long names: those keep their places.
    const both = try library(arena, &.{ first, last });
    try testing.expectEqual(both.len + twin.name.len + 2 + (twin.name.len % 2), out.len);
    try testing.expect(std.mem.indexOf(u8, out, "both\x00two") == null);
    const read = try Archive.read(testing.allocator, out);
    defer read.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), read.members.len);
    try testing.expectEqualStrings("first.o", read.members[0].name);
    try testing.expectEqualStrings("another_with_a_long_name.o", read.members[1].name);
    try testing.expectEqualSlices(u8, last.content, read.members[1].content);
    for ([_]struct { []const u8, usize }{ .{ "one", 0 }, .{ "two", 1 }, .{ "three", 1 } }) |want| {
        try testing.expectEqual(read.members[want[1]].start, read.index.get(want[0]).?);
    }
    try testing.expectEqual(@as(u32, 3), read.index.count());
}

test "a weak symbol, or one that is only asked for, is no twin" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const own = try library(arena, &.{
        .{ .name = "weak.o", .content = try object(arena, &.{.{ .name = "a", .bind = .WEAK }}), .symbols = &.{"a"} },
        .{ .name = "asks.o", .content = try object(arena, &.{ .{ .name = "b", .defined = false }, .{ .name = "c" } }), .symbols = &.{"c"} },
        .{ .name = "strong.o", .content = try object(arena, &.{.{ .name = "d" }}), .symbols = &.{"d"} },
    });
    const other = try library(arena, &.{
        .{ .name = "x.o", .content = try object(arena, &.{ .{ .name = "a" }, .{ .name = "b" }, .{ .name = "d", .bind = .WEAK } }), .symbols = &.{ "a", "b", "d" } },
    });
    try testing.expectEqual(null, try rest(own, &.{other}));
}

test "a member with a twin and something of its own stays" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const own = try library(arena, &.{
        .{ .name = "twin.o", .content = try object(arena, &.{ .{ .name = "both" }, .{ .name = "its_own", .bind = .WEAK } }), .symbols = &.{ "both", "its_own" } },
    });
    const other = try library(arena, &.{
        .{ .name = "x.o", .content = try object(arena, &.{.{ .name = "both" }}), .symbols = &.{"both"} },
    });
    try testing.expectEqual(null, try rest(own, &.{other}));
}

test "what is no archive, and one that ends early, is refused" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const own = try library(arena, &.{
        .{ .name = "x.o", .content = try object(arena, &.{.{ .name = "a" }}), .symbols = &.{"a"} },
    });
    try testing.expectError(error.NotAnArchive, rest("not an archive at all", &.{own}));
    try testing.expectError(error.NotAnArchive, rest("!<thin>\n", &.{own}));
    try testing.expectError(error.DamagedArchive, rest(own[0 .. own.len - 10], &.{own}));
    try testing.expectError(error.DamagedArchive, rest(own, &.{own[0 .. own.len - 10]}));
    // Two of V8's five libraries for Linux are nothing but the first line.
    try testing.expectEqual(null, try rest(elf.ARMAG, &.{elf.ARMAG}));
}
