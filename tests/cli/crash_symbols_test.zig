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

/// What a trace says of `address` in `program`, once std has loaded the module
/// that it is in: with a symbol table, or without one, as a stripped program
/// whose debug information stands in a file beside it. std takes no symbol
/// table from that file.
fn nameInTrace(program: *const Program, address: usize, symbol_table: bool) ![]const u8 {
    // std keeps what it reads of a module until the process ends, so nothing
    // here is freed one by one.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nothing: [0]u8 align(std.heap.page_size_min) = .{};
    const symbols = [_]std.elf.Elf64_Sym{.{ .st_name = 1, .st_info = 0, .st_other = 0, .st_shndx = 1, .st_value = 0x1000, .st_size = 0x100 }};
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
            .strtab = if (symbol_table) "\x00caller\x00" else null,
            .symtab = if (symbol_table) .{ .entry_size = @sizeOf(std.elf.Elf64_Sym), .bytes = std.mem.sliceAsBytes(&symbols) } else null,
            .symbol_search_table = null,
            .mapped_file = &nothing,
            .mapped_debug_file = null,
            .arena = .init,
        }, .dwarf = .not_scanned },
    });
    try info.std_info.ranges.append(a, .{ .start = 0x1000, .len = 0x100, .module_index = 0 });

    var found: std.ArrayList(std.debug.Symbol) = .empty;
    try info.getSymbols(testing.io, a, a, address, false, &found);
    try testing.expectEqual(1, found.items.len);
    return testing.allocator.dupe(u8, found.items[0].name orelse return error.NoName);
}

test "a trace names a function inlined from another unit, in a program with a symbol table and in a stripped one with its debug file (GitHub #1213)" {
    // The debug information of another object format is not read here.
    if (builtin.object_format != .elf) return error.SkipZigTest;
    var program: Program = try .build();
    defer program.deinit();
    for ([_]bool{ true, false }) |symbol_table| {
        errdefer std.debug.print("with a symbol table: {}\n", .{symbol_table});
        const inlined = try nameInTrace(&program, 0x1010, symbol_table);
        defer testing.allocator.free(inlined);
        try testing.expectEqualStrings("outOfUnit", inlined);
        const around = try nameInTrace(&program, 0x1020, symbol_table);
        defer testing.allocator.free(around);
        try testing.expectEqualStrings("caller", around);
    }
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
