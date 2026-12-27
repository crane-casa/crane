//! A symbolizer for ThreadSanitizer, on Linux (GitHub #1081).
//!
//! Before its runtime can tell whether a suppression covers a report it needs
//! the names of the report's functions, and it asks another program for them:
//! `llvm-symbolizer`, or, where there is none, binutils' `addr2line`. That one
//! reads the whole debug information of the test program first, seven minutes
//! of one core for a program of a gigabyte - in every process that meets a
//! report, and since each test file has a process of its own (GitHub #1052)
//! that is every file. This program answers in `llvm-symbolizer`'s words
//! (llvm/docs/CommandGuide/llvm-symbolizer.rst; the runtime's side is
//! compiler-rt/lib/sanitizer_common/sanitizer_symbolizer_libcdep.cpp and
//! _posix_libcdep.cpp) and is built with the tests that need it, under that
//! name, because the runtime goes by the name of the file it is given.
//!
//! A command is a line, `CODE "<program>" 0x<address>`, the address as the
//! program's file has it. The answer is a line with the function and one with
//! `<file>:<line>:<column>`, `??` and `??:0` for what is not known, then an
//! empty line.
//!
//! Every process that meets a report starts one, so it reads little: a name
//! comes from the symbol table, which has every function under the name its
//! compiler gave it, demangled, and V8's own, for which there is no debug
//! information; a line comes from the line table of the one unit that has the
//! address, read where it lies (`Lines`). The functions of the debug
//! information, half a gigabyte of entries, are never read, so an inlined call
//! is not a frame of its own.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Dwarf = std.debug.Dwarf;
const LNS = std.dwarf.LNS;
const LNE = std.dwarf.LNE;
const crash_symbols = @import("crash_symbols.zig");

/// One question of the runtime's.
const Command = struct {
    kind: Kind,
    program: []const u8,
    address: u64,

    const Kind = enum { CODE, DATA, FRAME };

    /// Null: not a command.
    fn parse(line: []const u8) ?Command {
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse return null;
        const kind = std.meta.stringToEnum(Kind, line[0..space]) orelse return null;
        const rest = line[space + 1 ..];
        if (rest.len < 2 or rest[0] != '"') return null;
        const quote = std.mem.lastIndexOfScalar(u8, rest, '"') orelse return null;
        if (quote == 0) return null;
        const number = std.mem.trim(u8, rest[quote + 1 ..], " \r");
        const address = std.fmt.parseInt(u64, number, 0) catch return null;
        return .{ .kind = kind, .program = rest[1..quote], .address = address };
    }
};

/// A program with what names its addresses.
const Program = struct {
    elf: std.debug.ElfFile,
    /// The symbol table's functions and data, by address.
    symbols: []const Symbol,
    /// Of the units that were asked about, by the unit's offset.
    lines: std.AutoHashMapUnmanaged(u64, Lines) = .empty,

    const Symbol = struct { address: u64, size: u64, name: [:0]const u8, function: bool };

    fn open(arena: Allocator, io: Io, path: []const u8) !Program {
        const file = try Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);
        var elf = try std.debug.ElfFile.load(arena, io, file, null, &.{
            .debuginfod_client = null,
            .global_debug = &.{},
            .exe_dir = std.fs.path.dirname(path) orelse ".",
        });
        // Without its lines a program still has its names.
        if (elf.dwarf) |*dwarf| crash_symbols.scanUnits(dwarf, arena, elf.endian) catch {
            elf.dwarf = null;
        };
        return .{ .elf = elf, .symbols = try symbolsOf(arena, &elf) };
    }

    fn symbolsOf(arena: Allocator, elf: *const std.debug.ElfFile) Allocator.Error![]const Symbol {
        const symtab = elf.symtab orelse return &.{};
        const strtab = elf.strtab orelse return &.{};
        if (!elf.is_64) return &.{};
        const table: []align(1) const std.elf.Elf64_Sym = @ptrCast(symtab.bytes[0 .. symtab.bytes.len - symtab.bytes.len % @sizeOf(std.elf.Elf64_Sym)]);
        var out: std.ArrayList(Symbol) = .empty;
        for (table) |symbol| {
            const kind = symbol.st_info & 0xf;
            if (kind != std.elf.STT_FUNC and kind != std.elf.STT_OBJECT) continue;
            if (symbol.st_shndx == 0 or symbol.st_name >= strtab.len) continue;
            const name = std.mem.sliceTo(strtab[symbol.st_name..], 0);
            if (name.len == 0 or symbol.st_name + name.len >= strtab.len) continue;
            try out.append(arena, .{ .address = symbol.st_value, .size = symbol.st_size, .name = name.ptr[0..name.len :0], .function = kind == std.elf.STT_FUNC });
        }
        std.mem.sort(Symbol, out.items, {}, struct {
            fn before(_: void, a: Symbol, b: Symbol) bool {
                return a.address < b.address;
            }
        }.before);
        return out.items;
    }

    /// The symbol that `address` is in. Two may begin at one address, and a
    /// small one may stand in a large one: the nearest that reaches it.
    fn symbolAt(program: *const Program, address: u64, function: bool) ?Symbol {
        var i = std.sort.partitionPoint(Symbol, program.symbols, address, struct {
            fn before(at: u64, symbol: Symbol) bool {
                return symbol.address <= at;
            }
        }.before);
        var looked: usize = 0;
        while (i > 0 and looked < 64) : (looked += 1) {
            i -= 1;
            const symbol = program.symbols[i];
            if (symbol.function == function and address < symbol.address + @max(symbol.size, 1)) return symbol;
        }
        return null;
    }
};

/// The line program of one unit (DWARF 2 to 4, section 6.2), read where it
/// lies. The unit of a test program's own code has one of 77 MB: the table of
/// all its lines, which std makes for the first question, is four gigabytes and
/// takes fourteen seconds, in each process that meets a report (GitHub #1223).
/// What is kept of it here is where one can begin to read: at each sequence,
/// and once more every so many bytes of a long one.
const Lines = struct {
    code: []const u8,
    endian: std.builtin.Endian,
    /// The bytes that an address moves by.
    step: u64,
    line_base: i8,
    line_range: u8,
    opcode_base: u8,
    /// How many each opcode under `opcode_base` has.
    arguments: []const u8,
    directories: []const []const u8,
    files: []const File,
    /// By address.
    stretches: []const Stretch = &.{},

    const Error = crash_symbols.ScanError;
    const File = struct { path: []const u8, directory: usize };
    /// What a row says of its address; as a sequence begins.
    const Row = struct { address: u64 = 0, file: u64 = 1, line: i64 = 1, column: u64 = 0 };
    /// A part of the program that says where the code from `first` to `end`
    /// comes from: it begins at `from`, with `row` as it stands there.
    const Stretch = struct { first: u64, end: u64, from: usize, row: Row };

    /// As much is read for an answer, or little more.
    const stretch_bytes = 64 * 1024;

    fn of(arena: Allocator, dwarf: *Dwarf, endian: std.builtin.Endian, unit: *const Dwarf.CompileUnit) Error!Lines {
        const section = dwarf.section(.debug_line) orelse return error.InvalidDebugInfo;
        const start = for (unit.die.attrs) |attr| {
            if (attr.id == std.dwarf.AT.stmt_list) break switch (attr.value) {
                .sec_offset, .udata => |offset| offset,
                else => return error.InvalidDebugInfo,
            };
        } else return error.InvalidDebugInfo;
        if (start >= section.len) return error.InvalidDebugInfo;
        var r: Io.Reader = .fixed(section);
        r.seek = @intCast(start);
        const short = try r.takeInt(u32, endian);
        const wide = short == 0xffff_ffff;
        const length = if (wide) try r.takeInt(u64, endian) else short;
        if (length > section.len - r.seek) return error.InvalidDebugInfo;
        const end: usize = @intCast(r.seek + length);
        const version = try r.takeInt(u16, endian);
        if (version < 2 or version > 4) return error.UnsupportedDebugInfo;
        const head = if (wide) try r.takeInt(u64, endian) else try r.takeInt(u32, endian);
        if (r.seek > end or head > end - r.seek) return error.InvalidDebugInfo;
        const from: usize = @intCast(r.seek + head);

        const step = try r.takeByte();
        // How many operations an instruction has: one, on every machine but the
        // kinds that this is not for. Then whether a row begins a statement.
        _ = try r.take(if (version == 4) 2 else 1);
        const line_base = try r.takeByteSigned();
        const line_range = try r.takeByte();
        const opcode_base = try r.takeByte();
        if (line_range == 0 or opcode_base == 0) return error.InvalidDebugInfo;
        const arguments = try r.take(opcode_base - 1);

        var directories: std.ArrayList([]const u8) = .empty;
        try directories.append(arena, unit.die.getAttrString(dwarf, endian, std.dwarf.AT.comp_dir, dwarf.section(.debug_line_str), unit) catch "");
        while (true) {
            const path = try r.takeSentinel(0);
            if (path.len == 0) break;
            try directories.append(arena, path);
        }
        var files: std.ArrayList(File) = .empty;
        while (true) {
            const path = try r.takeSentinel(0);
            if (path.len == 0) break;
            const directory = try r.takeLeb128(usize);
            // When it was written, and its size.
            _ = try r.takeLeb128(u64);
            _ = try r.takeLeb128(u64);
            try files.append(arena, .{ .path = path, .directory = directory });
        }
        var lines: Lines = .{
            .code = section[from..end],
            .endian = endian,
            .step = step,
            .line_base = line_base,
            .line_range = line_range,
            .opcode_base = opcode_base,
            .arguments = arguments,
            .directories = directories.items,
            .files = files.items,
        };
        lines.stretches = try lines.findStretches(arena);
        return lines;
    }

    fn findStretches(lines: *const Lines, arena: Allocator) Error![]const Stretch {
        var out: std.ArrayList(Stretch) = .empty;
        var machine: Machine = .{ .lines = lines, .at = 0, .row = .{} };
        var open: ?Stretch = null;
        while (true) {
            const from = machine.at;
            const row = machine.row;
            const event = try machine.next() orelse break;
            const address = machine.row.address;
            if (open) |*stretch| {
                // Within a sequence the addresses go up (6.2.5): one that goes
                // back begins another.
                const back = address < stretch.end;
                if (event == .row and !back and from - stretch.from < stretch_bytes) {
                    stretch.end = address;
                    continue;
                }
                stretch.end = if (back) stretch.end + 1 else address;
                // What the link left out stands at the address 0.
                if (stretch.first != 0 and stretch.end > stretch.first) try out.append(arena, stretch.*);
                open = null;
            }
            switch (event) {
                .row => open = .{ .first = address, .end = address, .from = from, .row = row },
                .end => machine.row = .{},
            }
        }
        std.mem.sortUnstable(Stretch, out.items, {}, struct {
            fn before(_: void, a: Stretch, b: Stretch) bool {
                return a.first < b.first;
            }
        }.before);
        return out.items;
    }

    /// The row that `address` is under.
    fn at(lines: *const Lines, address: u64) Error!?Row {
        const after = std.sort.partitionPoint(Stretch, lines.stretches, address, struct {
            fn before(wanted: u64, stretch: Stretch) bool {
                return stretch.first <= wanted;
            }
        }.before);
        if (after == 0) return null;
        const stretch = lines.stretches[after - 1];
        if (address >= stretch.end) return null;
        var machine: Machine = .{ .lines = lines, .at = stretch.from, .row = stretch.row };
        var found: ?Row = null;
        while (try machine.next()) |event| {
            if (event == .end or machine.row.address > address) break;
            // Line 0 is code of no line, which counts to the one before it.
            if (machine.row.line > 0) found = machine.row;
        }
        return found;
    }

    /// The program as it runs, row by row.
    const Machine = struct {
        lines: *const Lines,
        at: usize,
        row: Row,

        /// On to the next row, or to the end of a sequence; null where the
        /// program ends.
        fn next(m: *Machine) error{ InvalidDebugInfo, UnsupportedDebugInfo }!?enum { row, end } {
            const lines = m.lines;
            while (m.at < lines.code.len) {
                const opcode = lines.code[m.at];
                m.at += 1;
                if (opcode >= lines.opcode_base) {
                    const both = opcode - lines.opcode_base;
                    m.row.address +%= lines.step * (both / lines.line_range);
                    m.row.line +%= @as(i64, lines.line_base) + both % lines.line_range;
                    return .row;
                }
                switch (opcode) {
                    LNS.extended_op => {
                        const size = try m.unsigned();
                        if (size == 0 or size > lines.code.len - m.at) return error.InvalidDebugInfo;
                        const what = lines.code[m.at..][0..@intCast(size)];
                        m.at += what.len;
                        switch (what[0]) {
                            LNE.end_sequence => return .end,
                            LNE.set_address => m.row.address = switch (what.len) {
                                9 => std.mem.readInt(u64, what[1..9], lines.endian),
                                5 => std.mem.readInt(u32, what[1..5], lines.endian),
                                else => return error.InvalidDebugInfo,
                            },
                            // A file that the head does not have, and what Zig's
                            // own linker writes.
                            LNE.define_file, LNE.ZIG_set_decl => return error.UnsupportedDebugInfo,
                            else => {},
                        }
                    },
                    LNS.copy => return .row,
                    LNS.advance_pc => m.row.address +%= lines.step *% try m.unsigned(),
                    LNS.advance_line => m.row.line +%= try m.signed(),
                    LNS.set_file => m.row.file = try m.unsigned(),
                    LNS.set_column => m.row.column = try m.unsigned(),
                    LNS.const_add_pc => m.row.address +%= lines.step * ((255 - lines.opcode_base) / lines.line_range),
                    LNS.fixed_advance_pc => {
                        if (lines.code.len - m.at < 2) return error.InvalidDebugInfo;
                        m.row.address +%= std.mem.readInt(u16, lines.code[m.at..][0..2], lines.endian);
                        m.at += 2;
                    },
                    else => for (0..lines.arguments[opcode - 1]) |_| {
                        _ = try m.unsigned();
                    },
                }
            }
            return null;
        }

        fn unsigned(m: *Machine) error{InvalidDebugInfo}!u64 {
            return @bitCast((try m.leb()).value);
        }

        fn signed(m: *Machine) error{InvalidDebugInfo}!i64 {
            const got = try m.leb();
            return if (got.negative and got.bits < 64) got.value | @as(i64, -1) << @intCast(got.bits) else got.value;
        }

        fn leb(m: *Machine) error{InvalidDebugInfo}!struct { value: i64, bits: u8, negative: bool } {
            var value: u64 = 0;
            var bits: u8 = 0;
            for (m.lines.code[m.at..]) |byte| {
                m.at += 1;
                if (bits < 64) value |= @as(u64, byte & 0x7f) << @intCast(bits);
                bits +|= 7;
                if (byte & 0x80 == 0) return .{ .value = @bitCast(value), .bits = bits, .negative = byte & 0x40 != 0 };
            }
            return error.InvalidDebugInfo;
        }
    };
};

/// What answers: each program opened once, at its first question.
const Symbolizer = struct {
    arena: Allocator,
    io: Io,
    programs: std.StringHashMapUnmanaged(?*Program) = .empty,
    /// What was answered, by question. The runtime asks once more for each report, and a
    /// process of the tests has a thousand that a suppression covers, all at the same few
    /// places (GitHub #1865).
    answers: std.StringHashMapUnmanaged([]const u8) = .empty,

    fn programOf(self: *Symbolizer, path: []const u8) Allocator.Error!?*Program {
        if (self.programs.get(path)) |known| return known;
        const opened: ?*Program = if (Program.open(self.arena, self.io, path)) |program| program: {
            const kept = try self.arena.create(Program);
            kept.* = program;
            break :program kept;
        } else |_| null;
        try self.programs.put(self.arena, try self.arena.dupe(u8, path), opened);
        return opened;
    }

    /// The answer to one line, with the empty line that ends it.
    fn answer(self: *Symbolizer, line: []const u8, w: *Io.Writer) (Allocator.Error || Io.Writer.Error)!void {
        const text = self.answers.get(line) orelse found: {
            var out: Io.Writer.Allocating = .init(self.arena);
            self.find(line, &out.writer) catch return error.OutOfMemory;
            try self.answers.put(self.arena, try self.arena.dupe(u8, line), out.written());
            break :found out.written();
        };
        try w.writeAll(text);
    }

    fn find(self: *Symbolizer, line: []const u8, w: *Io.Writer) (Allocator.Error || Io.Writer.Error)!void {
        const command = Command.parse(line) orelse return w.writeAll("\n");
        const program = try self.programOf(command.program);
        switch (command.kind) {
            .CODE => try self.code(program, command.address, w),
            .DATA => {
                const symbol = if (program) |p| p.symbolAt(command.address, false) else null;
                if (symbol) |s| {
                    try w.print("{s}\n{d} {d}\n??:0\n\n", .{ demangled(s.name), s.address, s.size });
                } else try w.writeAll("??\n0 0\n??:0\n\n");
            },
            // The variables of a stack frame, which ThreadSanitizer never asks for.
            .FRAME => try w.writeAll("\n"),
        }
    }

    fn code(self: *Symbolizer, opened: ?*Program, address: u64, w: *Io.Writer) (Allocator.Error || Io.Writer.Error)!void {
        const program = opened orelse return w.writeAll("??\n??:0:0\n\n");
        try w.print("{s}\n", .{if (program.symbolAt(address, true)) |symbol| demangled(symbol.name) else "??"});
        const at = self.lineOf(program, address) orelse return w.writeAll("??:0:0\n\n");
        try w.print("{s}:{d}:{d}\n\n", .{ at.file_name, at.line, at.column });
    }

    fn lineOf(self: *Symbolizer, program: *Program, address: u64) ?std.debug.SourceLocation {
        const dwarf = if (program.elf.dwarf) |*dwarf| dwarf else return null;
        const unit = dwarf.findCompileUnit(program.elf.endian, address) catch return null;
        const lines = self.linesOf(program, dwarf, unit) catch |err| {
            // Version 5, which nothing here is compiled to: as a table.
            if (err != error.UnsupportedDebugInfo) return null;
            const at = dwarf.getLineNumberInfo(self.arena, self.arena, program.elf.endian, unit, address) catch return null;
            return if (at.line == 0) null else at;
        };
        const row = (lines.at(address) catch return null) orelse return null;
        if (row.file == 0 or row.file > lines.files.len) return null;
        const file = lines.files[@intCast(row.file - 1)];
        if (file.directory >= lines.directories.len) return null;
        return .{
            .line = @intCast(row.line),
            .column = row.column,
            .file_name = std.fs.path.join(self.arena, &.{ lines.directories[file.directory], file.path }) catch return null,
        };
    }

    fn linesOf(self: *Symbolizer, program: *Program, dwarf: *Dwarf, unit: *const Dwarf.CompileUnit) Lines.Error!*const Lines {
        const known = try program.lines.getOrPut(self.arena, unit.offset);
        if (!known.found_existing) {
            errdefer _ = program.lines.remove(unit.offset);
            known.value_ptr.* = try .of(self.arena, dwarf, program.elf.endian, unit);
        }
        return known.value_ptr;
    }
};

extern fn __cxa_demangle(mangled: [*:0]const u8, buffer: ?[*]u8, length: ?*usize, status: *c_int) ?[*:0]u8;

/// A C++ symbol as its source has it, any other as it is. Lives as long as the
/// process does, as every answer's memory: a report asks a few dozen.
fn demangled(name: [:0]const u8) []const u8 {
    if (!std.mem.startsWith(u8, name, "_Z")) return name;
    // LLVM names a copy of a function "<name>.<what it is a copy for>".
    var status: c_int = 0;
    if (__cxa_demangle(name.ptr, null, null, &status)) |readable| return std.mem.span(readable);
    return name;
}

pub fn main(init: std.process.Init) !void {
    var symbolizer: Symbolizer = .{ .arena = init.arena.allocator(), .io = init.io };
    var in_buffer: [16 * 1024]u8 = undefined;
    var in = Io.File.stdin().readerStreaming(init.io, &in_buffer);
    var out_buffer: [16 * 1024]u8 = undefined;
    var out = Io.File.stdout().writerStreaming(init.io, &out_buffer);
    while (try in.interface.takeDelimiter('\n')) |line| {
        try symbolizer.answer(line, &out.interface);
        try out.interface.flush();
    }
}

// ----------------------------------------------------------------------------
// Tests.

const testing = std.testing;

test "Command.parse: the runtime's words, and nothing else" {
    const code = Command.parse("CODE \"/a dir/pro\"gram\" 0x1a2B").?;
    try testing.expectEqual(Command.Kind.CODE, code.kind);
    try testing.expectEqualStrings("/a dir/pro\"gram", code.program);
    try testing.expectEqual(0x1a2b, code.address);
    try testing.expectEqual(Command.Kind.DATA, Command.parse("DATA \"p\" 0x10").?.kind);
    for ([_][]const u8{ "", "CODE", "CODE p 0x1", "CODE \"p\"", "CODE \"p\" x", "CODE \"p 0x1", "WHAT \"p\" 0x1" }) |line| {
        try testing.expect(Command.parse(line) == null);
    }
}

/// Where `asked` is asked about: its own first line is found by the address
/// of the call to it.
noinline fn asked() usize {
    return @returnAddress();
}

test "an address of this very program: its function, this file, the line of the call" {
    // It reads ELF files, as the programs of the hosts that build it are.
    if (comptime builtin.object_format != .elf) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var symbolizer: Symbolizer = .{ .arena = arena.allocator(), .io = testing.io };
    const program = try std.process.executablePathAlloc(testing.io, arena.allocator());
    const here = @src();
    const address = asked() - 1;
    // The file's own addresses: a program that the loader moved counts from
    // where it lies.
    const moved = movedBy();
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try symbolizer.answer(try std.fmt.allocPrint(arena.allocator(), "CODE \"{s}\" 0x{x}", .{ program, address - moved }), &out.writer);
    var lines = std.mem.splitScalar(u8, out.written(), '\n');
    try testing.expect(std.mem.indexOf(u8, lines.next().?, "test.an address of this very program") != null);
    const place = lines.next().?;
    try testing.expect(std.mem.indexOf(u8, place, try std.fmt.allocPrint(arena.allocator(), "tools/symbolizer.zig:{d}:", .{here.line + 1})) != null);
    // One frame, and the empty line that ends the answer.
    try testing.expectEqualStrings("", lines.next().?);
    try testing.expectEqualStrings("", lines.next().?);
    try testing.expect(lines.next() == null);
}

fn movedBy() usize {
    const first = struct {
        fn first(info: *std.posix.dl_phdr_info, _: usize, by: *usize) error{Found}!void {
            by.* = info.addr;
            return error.Found;
        }
    }.first;
    var by: usize = 0;
    std.posix.dl_iterate_phdr(&by, error{Found}, first) catch {};
    return by;
}

test "a line of a unit is read from its table where that lies, and no table of all its lines is made (GitHub #1223)" {
    if (comptime builtin.object_format != .elf) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var symbolizer: Symbolizer = .{ .arena = arena.allocator(), .io = testing.io };
    const program = (try symbolizer.programOf(try std.process.executablePathAlloc(testing.io, arena.allocator()))).?;
    const table = program.elf.dwarf.?.section(.debug_line).?;
    const before = arena.queryCapacity();
    try testing.expect(symbolizer.lineOf(program, asked() - 1 - movedBy()) != null);
    // As rows it takes several times what it takes as a program.
    try testing.expect(arena.queryCapacity() - before < table.len);
}

test "the lines are those of a table of them all" {
    if (comptime builtin.object_format != .elf) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var symbolizer: Symbolizer = .{ .arena = arena.allocator(), .io = testing.io };
    const program = (try symbolizer.programOf(try std.process.executablePathAlloc(testing.io, arena.allocator()))).?;
    const dwarf = &program.elf.dwarf.?;
    var known: usize = 0;
    var asked_for: usize = 0;
    // The middle of every seventh function that has a unit.
    var i: usize = 0;
    while (i < program.symbols.len) : (i += 7) {
        const symbol = program.symbols[i];
        if (!symbol.function or symbol.size < 16) continue;
        const address = symbol.address + symbol.size / 2;
        const unit = dwarf.findCompileUnit(program.elf.endian, address) catch continue;
        const wanted = dwarf.getLineNumberInfo(arena.allocator(), arena.allocator(), program.elf.endian, unit, address) catch continue;
        asked_for += 1;
        const got = symbolizer.lineOf(program, address) orelse continue;
        known += 1;
        try testing.expectEqual(wanted.line, got.line);
        try testing.expectEqual(wanted.column, got.column);
        try testing.expectEqualStrings(wanted.file_name, got.file_name);
    }
    try testing.expect(asked_for > 100);
    // The table of all lines has one for the address after a function's end, too.
    try testing.expect(known * 20 > asked_for * 19);
}

test "what is not known has two question marks, and every answer its empty line" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var symbolizer: Symbolizer = .{ .arena = arena.allocator(), .io = testing.io };
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try symbolizer.answer("CODE \"/no/such/program\" 0x10", &out.writer);
    try testing.expectEqualStrings("??\n??:0:0\n\n", out.written());
    out.clearRetainingCapacity();
    const program = try std.process.executablePathAlloc(testing.io, arena.allocator());
    try symbolizer.answer(try std.fmt.allocPrint(arena.allocator(), "CODE \"{s}\" 0x1", .{program}), &out.writer);
    try testing.expectEqualStrings("??\n??:0:0\n\n", out.written());
    out.clearRetainingCapacity();
    try symbolizer.answer("not a command", &out.writer);
    try testing.expectEqualStrings("\n", out.written());
}

test "a question that was asked before is answered from memory (GitHub #1865)" {
    if (comptime builtin.object_format != .elf) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // What is taken for an answer lives as long as the process, so it says whether the
    // answer was found once more.
    var counting: testing.FailingAllocator = .init(arena.allocator(), .{});
    var symbolizer: Symbolizer = .{ .arena = counting.allocator(), .io = testing.io };
    const question = try std.fmt.allocPrint(testing.allocator, "CODE \"{s}\" 0x{x}", .{ try std.process.executablePathAlloc(testing.io, arena.allocator()), asked() - 1 - movedBy() });
    defer testing.allocator.free(question);
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try symbolizer.answer(question, &out.writer);
    const first = try testing.allocator.dupe(u8, out.written());
    defer testing.allocator.free(first);
    try testing.expect(std.mem.indexOf(u8, first, "tools/symbolizer.zig:") != null);
    const before = counting.allocations;
    for (0..100) |_| {
        out.clearRetainingCapacity();
        try symbolizer.answer(question, &out.writer);
        try testing.expectEqualStrings(first, out.written());
    }
    try testing.expectEqual(before, counting.allocations);
}

test "demangled: a C++ name as the suppressions have it, a name of Zig's as it is" {
    try testing.expectEqualStrings("v8::internal::(anonymous namespace)::ParallelClearingJob::~ParallelClearingJob()", demangled("_ZN2v88internal12_GLOBAL__N_119ParallelClearingJobD2Ev"));
    try testing.expectEqualStrings("array_list.Aligned(u8,null).append", demangled("array_list.Aligned(u8,null).append"));
}
