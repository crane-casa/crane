//! A stack trace's names in a program its linker optimized as one
//! (tools/crash_symbols.zig; GitHub #746): the origin of an inlined function
//! is then often an entry of another unit, whose entries are read with another
//! abbreviation table.

const std = @import("std");
const builtin = @import("builtin");
const crash_handler = @import("crash_handler");
const Dwarf = std.debug.Dwarf;
const DW = std.dwarf;
const AT = DW.AT;
const FORM = DW.FORM;
const testing = std.testing;

/// Two units. The first one has `outOfUnit`, a function with no code of its
/// own; the second has `caller` (0x1000 to 0x1100) with an instance of
/// `outOfUnit` inlined at 0x1010 to 0x1020 and at 0x1040 to 0x1050, and an
/// instance of its own unit's `inUnit` at 0x1080 to 0x1090.
const Program = struct {
    abbrev: std.ArrayList(u8) = .empty,
    info: std.ArrayList(u8) = .empty,
    ranges: std.ArrayList(u8) = .empty,

    fn build() !Program {
        const a = testing.allocator;
        var p: Program = .{};
        errdefer p.deinit();
        // The first unit's table: a unit (1) and a function without code (5).
        try p.abbreviation(1, DW.TAG.compile_unit, true, &.{ .{ AT.name, FORM.string }, .{ AT.low_pc, FORM.addr } });
        try p.abbreviation(5, DW.TAG.subprogram, false, &.{.{ AT.name, FORM.string }});
        try p.abbrev.append(a, 0);
        const second_table: u32 = @intCast(p.abbrev.items.len);
        // The second's: 5 names nothing here.
        try p.abbreviation(1, DW.TAG.compile_unit, true, &.{ .{ AT.name, FORM.string }, .{ AT.low_pc, FORM.addr }, .{ AT.high_pc, FORM.data4 } });
        try p.abbreviation(2, DW.TAG.subprogram, true, &.{ .{ AT.name, FORM.string }, .{ AT.low_pc, FORM.addr }, .{ AT.high_pc, FORM.data4 } });
        try p.abbreviation(3, DW.TAG.inlined_subroutine, false, &.{ .{ AT.abstract_origin, FORM.ref_addr }, .{ AT.ranges, FORM.sec_offset } });
        try p.abbreviation(4, DW.TAG.inlined_subroutine, false, &.{ .{ AT.abstract_origin, FORM.ref4 }, .{ AT.low_pc, FORM.addr }, .{ AT.high_pc, FORM.data4 } });
        try p.abbreviation(6, DW.TAG.subprogram, false, &.{.{ AT.name, FORM.string }});
        try p.abbrev.append(a, 0);

        const first = try p.startUnit(0);
        try p.info.append(a, 1);
        try p.string("first.zig");
        try p.int(u64, 0);
        const out_of_unit: u32 = @intCast(p.info.items.len);
        try p.info.append(a, 5);
        try p.string("outOfUnit");
        try p.info.append(a, 0);
        p.endUnit(first);

        const second = try p.startUnit(second_table);
        try p.info.append(a, 1);
        try p.string("second.zig");
        try p.int(u64, 0x1000);
        try p.int(u32, 0x100);
        const in_unit: u32 = @intCast(p.info.items.len - second);
        try p.info.append(a, 6);
        try p.string("inUnit");
        try p.info.append(a, 2);
        try p.string("caller");
        try p.int(u64, 0x1000);
        try p.int(u32, 0x100);
        try p.info.append(a, 3);
        try p.int(u32, out_of_unit);
        try p.int(u32, 0);
        try p.info.append(a, 4);
        try p.int(u32, in_unit);
        try p.int(u64, 0x1080);
        try p.int(u32, 0x10);
        try p.info.appendSlice(a, &.{ 0, 0 });
        p.endUnit(second);

        // From the unit's own base, 0x1000; then from a base the list gives.
        for ([_]u64{ 0x10, 0x20, std.math.maxInt(u64), 0x1030, 0x10, 0x20, 0, 0 }) |word| {
            try p.ranges.appendSlice(a, std.mem.asBytes(&std.mem.nativeToLittle(u64, word)));
        }
        return p;
    }

    fn deinit(p: *Program) void {
        p.abbrev.deinit(testing.allocator);
        p.info.deinit(testing.allocator);
        p.ranges.deinit(testing.allocator);
    }

    fn dwarf(p: *const Program) Dwarf {
        var d: Dwarf = .{};
        d.sections[@backingInt(Dwarf.Section.Id.debug_info)] = .{ .data = p.info.items, .owned = false };
        d.sections[@backingInt(Dwarf.Section.Id.debug_abbrev)] = .{ .data = p.abbrev.items, .owned = false };
        d.sections[@backingInt(Dwarf.Section.Id.debug_ranges)] = .{ .data = p.ranges.items, .owned = false };
        return d;
    }

    /// Every number below is under 128, one byte of LEB128.
    fn abbreviation(p: *Program, code: u7, tag: u64, children: bool, attrs: []const [2]u64) !void {
        const a = testing.allocator;
        try p.abbrev.appendSlice(a, &.{ code, @as(u7, @intCast(tag)), @intFromBool(children) });
        for (attrs) |attr| try p.abbrev.appendSlice(a, &.{ @as(u7, @intCast(attr[0])), @as(u7, @intCast(attr[1])) });
        try p.abbrev.appendSlice(a, &.{ 0, 0 });
    }

    fn startUnit(p: *Program, table: u32) !usize {
        const start = p.info.items.len;
        try p.int(u32, 0);
        try p.int(u16, 4);
        try p.int(u32, table);
        try p.info.append(testing.allocator, 8);
        return start;
    }

    fn endUnit(p: *Program, start: usize) void {
        std.mem.writeInt(u32, p.info.items[start..][0..4], @intCast(p.info.items.len - start - 4), .little);
    }

    fn string(p: *Program, text: []const u8) !void {
        try p.info.appendSlice(testing.allocator, text);
        try p.info.append(testing.allocator, 0);
    }

    fn int(p: *Program, comptime T: type, value: T) !void {
        try p.info.appendSlice(testing.allocator, std.mem.asBytes(&std.mem.nativeToLittle(T, value)));
    }
};

test "std refuses debug information whose inlined function comes from another unit" {
    var program: Program = try .build();
    defer program.deinit();
    var dwarf = program.dwarf();
    defer dwarf.deinit(testing.allocator);
    // The day this passes, std reads the entry with its own unit's table, and
    // tools/crash_symbols.zig is not needed any more: remove it.
    try testing.expectError(error.InvalidDebugInfo, dwarf.open(testing.allocator, .little));
}

test "a function inlined from another unit has its name, and so has everything around it" {
    var program: Program = try .build();
    defer program.deinit();
    var dwarf = program.dwarf();
    defer dwarf.deinit(testing.allocator);
    // What std left behind when it stopped is dropped.
    dwarf.open(testing.allocator, .little) catch {};
    try crash_handler.symbols.scan(&dwarf, testing.allocator, .little);

    const expected = [_]struct { u64, ?[]const u8 }{
        .{ 0x0fff, null },
        .{ 0x1000, "caller" },
        .{ 0x1010, "outOfUnit" },
        .{ 0x101f, "outOfUnit" },
        .{ 0x1020, "caller" },
        .{ 0x1040, "outOfUnit" },
        .{ 0x1050, "caller" },
        .{ 0x1080, "inUnit" },
        .{ 0x10ff, "caller" },
        .{ 0x1100, null },
    };
    for (expected) |row| {
        const name = dwarf.getSymbolName(row[0]);
        if (row[1]) |wanted| try testing.expectEqualStrings(wanted, name orelse return error.NoName) else try testing.expect(name == null);
    }
    try testing.expectEqual(2, dwarf.compile_unit_list.items.len);
    const unit = try dwarf.findCompileUnit(.little, 0x1010);
    try testing.expectEqualStrings("second.zig", try unit.die.getAttrString(&dwarf, .little, AT.name, null, unit));
}

test "cut-off debug information is an error, never a read past its end" {
    var program: Program = try .build();
    defer program.deinit();
    const whole = program.info.items.len;
    for (1..whole) |length| {
        program.info.items.len = length;
        defer program.info.items.len = whole;
        var dwarf = program.dwarf();
        defer dwarf.deinit(testing.allocator);
        crash_handler.symbols.scan(&dwarf, testing.allocator, .little) catch continue;
        // Only a cut between the two units leaves something whole.
        try testing.expectEqual(1, dwarf.compile_unit_list.items.len);
    }
}

/// Where a program has its symbol table: in itself; in the debug file beside
/// it, which a stripped program has and std takes no table from; or nowhere.
const Table = enum { own, beside, none };

/// The symbol table of `Program`: its `caller`, and behind it a function of
/// the engine's, which no debug information speaks of. That one is as in an
/// arm64 program: it begins with code, has a table of data in it and goes on
/// with code, and a symbol without a size marks each.
const names = "\x00caller\x00$x\x00$d\x00" ++ engine_function ++ "\x00";
const engine_function = "_ZN2v88internal7Isolate5ThrowENS0_6TaggedINS0_6ObjectEEE";
const symbols = [_]std.elf.Elf64_Sym{
    std.mem.zeroes(std.elf.Elf64_Sym),
    symbol("caller", std.elf.STT_FUNC, 0x1000, 0x100),
    symbol("$x", std.elf.STT_NOTYPE, 0x1200, 0),
    symbol("$d", std.elf.STT_NOTYPE, 0x1280, 0),
    symbol("$x", std.elf.STT_NOTYPE, 0x1290, 0),
    symbol(engine_function, std.elf.STT_FUNC, 0x1200, 0x100),
};

fn symbol(comptime name: []const u8, kind: u8, start: u64, size: u64) std.elf.Elf64_Sym {
    return .{ .st_name = comptime std.mem.indexOf(u8, names, "\x00" ++ name).? + 1, .st_info = kind, .st_other = 0, .st_shndx = 1, .st_value = start, .st_size = size };
}

/// A debug file as it stands beside a stripped program, as far as its symbol
/// table goes. Of a page's alignment, as a file is in memory.
fn debugFile(a: std.mem.Allocator) ![]align(std.heap.page_size_min) const u8 {
    const elf = std.elf;
    const table = std.mem.sliceAsBytes(&symbols);
    const names_at = @sizeOf(elf.Elf64_Ehdr);
    // One byte off its place, as nothing in the file says that it is not.
    const table_at = std.mem.alignForward(usize, names_at + names.len, 8) + 1;
    const headers_at = std.mem.alignForward(usize, table_at + table.len, 8);
    var headers: [3]elf.Elf64_Shdr = @splat(std.mem.zeroes(elf.Elf64_Shdr));
    headers[1].sh_type = elf.SHT_SYMTAB;
    headers[1].sh_offset = table_at;
    headers[1].sh_size = table.len;
    headers[1].sh_entsize = @sizeOf(elf.Elf64_Sym);
    headers[1].sh_link = 2;
    headers[2].sh_type = elf.SHT_STRTAB;
    headers[2].sh_offset = names_at;
    headers[2].sh_size = names.len;
    var header = std.mem.zeroes(elf.Elf64_Ehdr);
    header.e_ident[0..elf.MAGIC.len].* = elf.MAGIC.*;
    header.e_ident[elf.EI.CLASS] = elf.ELFCLASS64;
    header.e_ident[elf.EI.DATA] = elf.ELFDATA2LSB;
    header.e_ident[elf.EI.VERSION] = 1;
    header.e_type = .DYN;
    header.e_machine = .X86_64;
    header.e_version = 1;
    header.e_shoff = headers_at;
    header.e_ehsize = @sizeOf(elf.Elf64_Ehdr);
    header.e_shentsize = @sizeOf(elf.Elf64_Shdr);
    header.e_shnum = headers.len;
    header.e_shstrndx = 2;
    const file = try a.alignedAlloc(u8, .fromByteUnits(std.heap.page_size_min), headers_at + @sizeOf(@TypeOf(headers)));
    @memset(file, 0);
    @memcpy(file[0..@sizeOf(elf.Elf64_Ehdr)], std.mem.asBytes(&header));
    @memcpy(file[names_at..][0..names.len], names);
    @memcpy(file[table_at..][0..table.len], table);
    @memcpy(file[headers_at..], std.mem.sliceAsBytes(&headers));
    return file;
}

/// What a trace says of `address` in `program`, once std has loaded the module
/// that it is in.
fn nameInTrace(program: *const Program, address: usize, table: Table) ![]const u8 {
    // std keeps what it reads of a module until the process ends, so nothing
    // here is freed one by one.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nothing: [0]u8 align(std.heap.page_size_min) = .{};
    var info: crash_handler.SelfInfo = .init;
    try info.std_info.modules.append(a, .{
        .load_offset = 0,
        .name = "released",
        .build_id = null,
        .gnu_eh_frame = null,
        .unwind = null,
        .loaded_elf = .{ .file = .{
            .is_64 = true,
            .endian = .little,
            .dwarf = program.dwarf(),
            .eh_frame = null,
            .debug_frame = null,
            .strtab = if (table == .own) names else null,
            .symtab = if (table == .own) .{ .entry_size = @sizeOf(std.elf.Elf64_Sym), .bytes = std.mem.sliceAsBytes(&symbols) } else null,
            .symbol_search_table = null,
            .mapped_file = &nothing,
            .mapped_debug_file = if (table == .beside) try debugFile(a) else null,
            .arena = .init,
        }, .dwarf = .not_scanned },
    });
    try info.std_info.ranges.append(a, .{ .start = 0x1000, .len = 0x400, .module_index = 0 });

    var found: std.ArrayList(std.debug.Symbol) = .empty;
    info.getSymbols(testing.io, a, a, address, false, &found) catch |err| switch (err) {
        // A trace prints what was found all the same (std's printSourceAtAddress).
        error.MissingDebugInfo => {},
        else => |e| return e,
    };
    if (found.items.len == 0) return error.NoName;
    try testing.expectEqual(1, found.items.len);
    return testing.allocator.dupe(u8, found.items[0].name orelse return error.NoName);
}

test "a trace names a function inlined from another unit, in a program with a symbol table and in a stripped one with its debug file (GitHub #1213)" {
    // The debug information of another object format is not read here.
    if (builtin.object_format != .elf) return error.SkipZigTest;
    var program: Program = try .build();
    defer program.deinit();
    for (std.enums.values(Table)) |table| {
        errdefer std.debug.print("the symbol table: {t}\n", .{table});
        const inlined = try nameInTrace(&program, 0x1010, table);
        defer testing.allocator.free(inlined);
        try testing.expectEqualStrings("outOfUnit", inlined);
        const around = try nameInTrace(&program, 0x1020, table);
        defer testing.allocator.free(around);
        try testing.expectEqualStrings("caller", around);
    }
}

test "a trace names a function that only the symbol table knows, the program's own or that of its debug file, whatever marks stand in the function (GitHub #1103)" {
    if (builtin.object_format != .elf) return error.SkipZigTest;
    var program: Program = try .build();
    defer program.deinit();
    for ([_]Table{ .own, .beside }) |table| {
        // Its first byte, before the data in it, behind that, its last byte.
        for ([_]usize{ 0x1200, 0x1210, 0x1288, 0x12ff }) |address| {
            errdefer std.debug.print("the symbol table: {t}, address 0x{x}\n", .{ table, address });
            const name = try nameInTrace(&program, address, table);
            defer testing.allocator.free(name);
            try testing.expectEqualStrings(engine_function, name);
        }
        // Between the two functions, and behind both.
        for ([_]usize{ 0x1180, 0x1300 }) |address| try testing.expectError(error.NoName, nameInTrace(&program, address, table));
    }
    try testing.expectError(error.NoName, nameInTrace(&program, 0x1210, .none));
}

test "a program without link-time optimization reads the same both ways" {
    // The debug information of another object format is not DWARF in the file.
    if (builtin.object_format != .elf) return error.SkipZigTest;
    const io = testing.io;
    const path = @import("cli_fixtures").crash_fixture;
    // Not the testing allocator: about a hundred thousand functions.
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var elf = try std.debug.ElfFile.load(gpa, io, file, null, &.native(path));
    defer elf.deinit(gpa);
    const dwarf = &elf.dwarf.?;
    try dwarf.open(gpa, elf.endian);
    const functions = try gpa.dupe(std.meta.Elem(@TypeOf(dwarf.func_list.items)), dwarf.func_list.items);
    const units = dwarf.compile_unit_list.items.len;

    try crash_handler.symbols.scan(dwarf, gpa, elf.endian);
    try testing.expectEqual(units, dwarf.compile_unit_list.items.len);
    var next: usize = 0;
    for (functions) |function| {
        // A function nothing has the address of is kept by std, and asked for by nothing.
        const range = function.pc_range orelse continue;
        if (range.start == range.end) continue;
        while (dwarf.func_list.items[next].pc_range.?.start == dwarf.func_list.items[next].pc_range.?.end) next += 1;
        const read = dwarf.func_list.items[next];
        next += 1;
        try testing.expectEqual(range.start, read.pc_range.?.start);
        try testing.expectEqual(range.end, read.pc_range.?.end);
        if (function.name) |name| try testing.expectEqualStrings(name, read.name orelse return error.NoName) else try testing.expect(read.name == null);
    }
    try testing.expect(next > 1000);
}

test "crane's traces are read this way" {
    try testing.expect(@import("crane").debug.SelfInfo == crash_handler.SelfInfo);
}
