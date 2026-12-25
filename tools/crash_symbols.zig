//! A stack trace's names and lines where Zig std has none: in a program its
//! linker optimized as one (link-time optimization, GitHub #746), and of a
//! function that only the symbol table knows (GitHub #1103).
//!
//! Zig std reads the trace's symbols from the program's own DWARF
//! (std/debug/SelfInfo/Elf.zig, std/debug/Dwarf.zig). To name an inlined
//! function it follows the entry's `DW_AT_abstract_origin`, and it reads the
//! entry found there with the abbreviation table of the unit it came FROM
//! ("wrong abbrev table for different cu", Dwarf.zig `scanAllFunctions`, Zig
//! 0.17.1-dev+77c319a0f0). Without link-time optimization that is always the
//! right table, because nothing is inlined across units. With it the origin is
//! often in another unit, the read fails, and std then refuses the whole
//! program's debug information: every frame of every trace came out as
//! "???:?:?" with the symbol table's name, no file, no line and no inlined
//! function (measured on the release crane, 2026-12-22).
//!
//! `SelfInfo` is std's, asked first. Where it has refused the debug
//! information, `scan` reads the functions and the units itself, each
//! reference with the table of the unit it leads to, puts them where std
//! keeps its own, and std answers everything else as before. A program without
//! link-time optimization never gets here.
//!
//! What std answers then depends on the program: "invalid debug information"
//! where it has a symbol table, whose name std gives meanwhile, and "missing"
//! where it has none. Every program that ships is stripped, its debug
//! information in a file beside it, and std takes no symbol table from there:
//! for two days a crash of the released program for x86-64 Linux named nothing
//! at all (GitHub #1213). So `readAgain` looks at what std thinks of the
//! file, and not at the answer.
//!
//! None of the engine's functions has debug information: a trace has their
//! names from the symbol table (`functionAt`). std looks there only where the
//! program has its table itself, which leaves out every program that ships,
//! and it takes a symbol without a size for the function around it. An arm64
//! program has such symbols, `$x` and `$d`, wherever code and data meet.
//!
//! A root installs it beside its handler:
//!
//!     pub const debug = struct {
//!         pub const SelfInfo = crash_handler.SelfInfo;
//!     };
//!
//! The day std follows such a reference itself, the first test of
//! tests/cli/crash_symbols_test.zig says so, and this file goes.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Dwarf = std.debug.Dwarf;
const Reader = std.Io.Reader;
const DW = std.dwarf;
const AT = DW.AT;
const FORM = DW.FORM;

const StdSelfInfo = std.debug.TargetInfo(builtin.os.tag, builtin.cpu.arch);
const StdModule = std.meta.Elem(@FieldType(@FieldType(StdSelfInfo, "modules"), "items"));
const Symbol = std.elf.Elf64_Sym;

/// std's own reader, except where this file's comment says.
pub const SelfInfo = if (StdSelfInfo != void and builtin.object_format == .elf) Elf else StdSelfInfo;

const Elf = struct {
    std_info: StdSelfInfo,
    /// A program whose debug information this file could not read either is
    /// not read again for each frame.
    given_up: bool,

    pub const init: Elf = .{ .std_info = .init, .given_up = false };
    pub const can_unwind = StdSelfInfo.can_unwind;
    pub const UnwindContext = StdSelfInfo.UnwindContext;

    pub fn deinit(self: *Elf, io: std.Io) void {
        self.std_info.deinit(io);
    }
    pub fn unwindFrame(self: *Elf, io: std.Io, context: *UnwindContext) std.debug.SelfInfoError!usize {
        return self.std_info.unwindFrame(io, context);
    }
    pub fn getModuleName(self: *Elf, io: std.Io, address: usize) std.debug.SelfInfoError![]const u8 {
        return self.std_info.getModuleName(io, address);
    }
    pub fn getModuleSlide(self: *Elf, io: std.Io, address: usize) std.debug.SelfInfoError!usize {
        return self.std_info.getModuleSlide(io, address);
    }

    pub fn getSymbols(
        self: *Elf,
        io: std.Io,
        symbol_allocator: Allocator,
        text_arena: Allocator,
        address: usize,
        resolve_inline_callers: bool,
        symbols: *std.ArrayList(std.debug.Symbol),
    ) std.debug.SelfInfoError!void {
        const before = symbols.items.len;
        const answered = self.fromDebugInformation(io, symbol_allocator, text_arena, address, resolve_inline_callers, symbols);
        if (symbols.items.len == before) {
            const name = self.functionAt(io, address) orelse return answered;
            try symbols.append(symbol_allocator, .{ .name = name, .compile_unit_name = null, .source_location = null });
        } else if (symbols.items[before].name == null) symbols.items[before].name = self.functionAt(io, address);
        return answered;
    }

    /// std's answer, and where std has refused the debug information, its
    /// answer from what this file reads of it.
    fn fromDebugInformation(
        self: *Elf,
        io: std.Io,
        symbol_allocator: Allocator,
        text_arena: Allocator,
        address: usize,
        resolve_inline_callers: bool,
        symbols: *std.ArrayList(std.debug.Symbol),
    ) std.debug.SelfInfoError!void {
        const before = symbols.items.len;
        self.std_info.getSymbols(io, symbol_allocator, text_arena, address, resolve_inline_callers, symbols) catch |err| {
            if (!self.readAgain(io, address)) return err;
            // std may have answered from the symbol table; now it can do better.
            symbols.shrinkRetainingCapacity(before);
            return self.std_info.getSymbols(io, symbol_allocator, text_arena, address, resolve_inline_callers, symbols);
        };
    }

    /// The module that `address` is in, once std has met it; the caller holds
    /// the lock.
    fn moduleAt(self: *Elf, address: usize) ?*StdModule {
        for (self.std_info.ranges.items) |range| {
            if (address >= range.start and address < range.start + range.len) return &self.std_info.modules.items[range.module_index];
        }
        return null;
    }

    /// The function that `address` is in, by a symbol table: the smallest that
    /// has it, if one lies in another.
    fn functionAt(self: *Elf, io: std.Io, address: usize) ?[]const u8 {
        self.std_info.rwlock.lockSharedUncancelable(io);
        defer self.std_info.rwlock.unlockShared(io);
        const module = self.moduleAt(address) orelse return null;
        const loaded = if (module.loaded_elf) |*result| (if (result.*) |*elf| elf else |_| return null) else return null;
        const table = SymbolTable.of(&loaded.file) orelse return null;
        const at = address - module.load_offset;
        var found: ?*align(1) const Symbol = null;
        for (table.symbols) |*symbol| {
            if (symbol.st_info & 0xf != std.elf.STT_FUNC or at < symbol.st_value or at - symbol.st_value >= symbol.st_size) continue;
            if (found == null or symbol.st_size < found.?.st_size) found = symbol;
        }
        const name = (found orelse return null).st_name;
        return if (name < table.names.len) std.mem.sliceTo(table.names[name..], 0) else null;
    }

    /// Reads the debug information of `address`'s module, which std refused.
    /// Whether std can answer from it now.
    fn readAgain(self: *Elf, io: std.Io, address: usize) bool {
        if (self.given_up) return false;
        self.std_info.rwlock.lockUncancelable(io);
        defer self.std_info.rwlock.unlock(io);
        const module = self.moduleAt(address) orelse return false;
        const loaded = if (module.loaded_elf) |*result| (if (result.*) |*elf| elf else |_| return false) else return false;
        if (loaded.dwarf != .invalid) return false;
        const dwarf = if (loaded.file.dwarf) |*d| d else return false;
        scan(dwarf, std.debug.getDebugInfoAllocator(), builtin.target.cpu.arch.endian()) catch {
            self.given_up = true;
            return false;
        };
        loaded.dwarf = .ok;
        return true;
    }
};

/// A program's symbols: its own table, or that of the debug file beside it,
/// which std has in memory and leaves alone.
const SymbolTable = struct {
    symbols: []align(1) const Symbol,
    names: []const u8,

    fn of(file: *const std.debug.ElfFile) ?SymbolTable {
        if (!file.is_64 or file.endian != builtin.target.cpu.arch.endian()) return null;
        if (file.symtab) |own| return .{ .symbols = std.mem.bytesAsSlice(Symbol, whole(own.bytes)), .names = file.strtab orelse return null };
        const beside = file.mapped_debug_file orelse return null;
        const table = section(beside, .{ .kind = std.elf.SHT_SYMTAB }) orelse return null;
        const names = section(beside, .{ .index = table.sh_link }) orelse return null;
        return .{ .symbols = std.mem.bytesAsSlice(Symbol, whole(bytes(beside, table) orelse return null)), .names = bytes(beside, names) orelse return null };
    }

    fn whole(table: []const u8) []const u8 {
        return table[0 .. table.len - table.len % @sizeOf(Symbol)];
    }

    /// The first section of a kind, or the one of a number.
    fn section(file: []const u8, wanted: union(enum) { kind: u32, index: usize }) ?std.elf.Elf64_Shdr {
        var r: Reader = .fixed(file);
        const header = std.elf.Header.read(&r) catch return null;
        var sections = header.iterateSectionHeadersBuffer(file);
        var index: usize = 0;
        while (sections.next() catch return null) |found| : (index += 1) switch (wanted) {
            .kind => |kind| if (found.sh_type == kind) return found,
            .index => |number| if (index == number) return found,
        };
        return null;
    }

    fn bytes(file: []const u8, of_section: std.elf.Elf64_Shdr) ?[]const u8 {
        const end = std.math.add(u64, of_section.sh_offset, of_section.sh_size) catch return null;
        return if (end <= file.len) file[@intCast(of_section.sh_offset)..@intCast(end)] else null;
    }
};

pub const ScanError = error{ InvalidDebugInfo, MissingDebugInfo, UnsupportedDebugInfo } || Reader.DelimiterError || Allocator.Error || error{Overflow};

/// Fills `dwarf`'s functions and compile units, as `Dwarf.open` does, for
/// units that refer to each other. What an `open` that failed left behind is
/// dropped first. DWARF 2 to 4, which the pinned toolchain writes; a version 5
/// unit is `UnsupportedDebugInfo`.
pub fn scan(dwarf: *Dwarf, gpa: Allocator, endian: std.builtin.Endian) ScanError!void {
    return scanFor(.functions, dwarf, gpa, endian);
}

/// Fills `dwarf`'s compile units alone, which is all that a line is found by
/// (`Dwarf.findCompileUnit`, `getLineNumberInfo`): it reads the first entry of
/// each unit where `scan` and `Dwarf.open` read every entry of every one, a
/// few thousand of them for some ten million. DWARF 2 to 5. For the
/// symbolizer of the thread-checked tests (tools/symbolizer.zig).
pub fn scanUnits(dwarf: *Dwarf, gpa: Allocator, endian: std.builtin.Endian) ScanError!void {
    return scanFor(.units, dwarf, gpa, endian);
}

fn scanFor(what: enum { units, functions }, dwarf: *Dwarf, gpa: Allocator, endian: std.builtin.Endian) ScanError!void {
    dwarf.func_list.clearRetainingCapacity();
    for (dwarf.compile_unit_list.items) |*unit| gpa.free(unit.die.attrs);
    dwarf.compile_unit_list.clearRetainingCapacity();

    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var scanner: Scanner = .{
        .dwarf = dwarf,
        .gpa = gpa,
        .arena = arena.allocator(),
        .endian = endian,
        .info = dwarf.section(.debug_info) orelse return error.MissingDebugInfo,
        .abbrevs = dwarf.section(.debug_abbrev) orelse return error.MissingDebugInfo,
    };
    try scanner.findUnits();
    for (scanner.units.items) |*unit| switch (what) {
        .functions => {
            if (unit.version > 4) return error.UnsupportedDebugInfo;
            try scanner.readFunctions(unit);
        },
        .units => _ = try scanner.readHead(unit),
    };
}

/// DW_UT_compile and DW_UT_partial (DWARF 5 7.5.1).
const unit_type_compile = 0x01;
const unit_type_partial = 0x03;

const Scanner = struct {
    dwarf: *Dwarf,
    gpa: Allocator,
    /// The units and their abbreviation tables, for the scan only.
    arena: Allocator,
    endian: std.builtin.Endian,
    info: []const u8,
    abbrevs: []const u8,
    /// In the section's order, so by offset.
    units: std.ArrayList(Unit) = .empty,
    tables: std.AutoHashMapUnmanaged(u64, []const Abbrev) = .empty,
    attrs: std.ArrayList(Attr) = .empty,

    const Unit = struct {
        start: u64,
        first_entry: u64,
        end: u64,
        version: u16,
        format: DW.Format,
        address_size: u8,
        abbrev_offset: u64,
        table: []const Abbrev,
    };
    const Abbrev = struct {
        tag: u64,
        has_children: bool,
        attrs: []const struct { id: u64, form: u64, implicit: i64 },
        used: bool,
    };
    const Attr = std.meta.Elem(@FieldType(Dwarf.Die, "attrs"));
    const Value = Dwarf.FormValue;
    /// An entry's attributes, valid until the next entry is read.
    const Entry = struct {
        tag: u64,
        has_children: bool,
        attrs: []const Attr,

        fn get(entry: Entry, id: u64) ?Value {
            for (entry.attrs) |attr| if (attr.id == id) return attr.value;
            return null;
        }
    };

    fn findUnits(self: *Scanner) ScanError!void {
        var r: Reader = .fixed(self.info);
        while (r.seek < self.info.len) {
            const start = r.seek;
            const length32 = try r.takeInt(u32, self.endian);
            if (length32 == 0) return;
            const format: DW.Format = if (length32 == 0xffff_ffff) .@"64" else .@"32";
            const length: u64 = if (format == .@"64") try r.takeInt(u64, self.endian) else length32;
            const end = r.seek + length;
            if (end > self.info.len) return error.InvalidDebugInfo;
            const version = try r.takeInt(u16, self.endian);
            if (version < 2 or version > 5) return error.UnsupportedDebugInfo;
            // DWARF 5 7.5.1: the kind of unit stands before the size now, and
            // the size before the table.
            if (version == 5) switch (try r.takeByte()) {
                unit_type_compile, unit_type_partial => {},
                else => {
                    r.seek = @intCast(end);
                    continue;
                },
            };
            const address_size_first: ?u8 = if (version == 5) try r.takeByte() else null;
            const abbrev_offset = try self.takeOffset(&r, format);
            const address_size = address_size_first orelse try r.takeByte();
            try self.units.append(self.arena, .{
                .start = start,
                .first_entry = r.seek,
                .end = end,
                .version = version,
                .format = format,
                .address_size = address_size,
                .abbrev_offset = abbrev_offset,
                .table = try self.tableAt(abbrev_offset),
            });
            r.seek = @intCast(end);
        }
    }

    /// The unit `offset` of the section is in.
    fn unitAt(self: *const Scanner, offset: u64) ?*const Unit {
        const after = std.sort.upperBound(Unit, self.units.items, offset, struct {
            fn order(wanted: u64, unit: Unit) std.math.Order {
                return std.math.order(wanted, unit.start);
            }
        }.order);
        if (after == 0) return null;
        const unit = &self.units.items[after - 1];
        return if (offset >= unit.first_entry and offset < unit.end) unit else null;
    }

    /// The abbreviation table at `offset`, indexed by code: a compiler numbers
    /// them from 1 without gaps, or nearly.
    fn tableAt(self: *Scanner, offset: u64) ScanError![]const Abbrev {
        const found = try self.tables.getOrPut(self.arena, offset);
        if (found.found_existing) return found.value_ptr.*;
        found.value_ptr.* = &.{};
        if (offset > self.abbrevs.len) return error.InvalidDebugInfo;
        var table: std.ArrayList(Abbrev) = .empty;
        var r: Reader = .fixed(self.abbrevs);
        r.seek = @intCast(offset);
        while (true) {
            const code = try r.takeLeb128(u64);
            if (code == 0) break;
            if (code > 1 << 20) return error.InvalidDebugInfo;
            const tag = try r.takeLeb128(u64);
            const has_children = try r.takeByte() == DW.CHILDREN.yes;
            var attrs: std.ArrayList(std.meta.Elem(@FieldType(Abbrev, "attrs"))) = .empty;
            while (true) {
                const id = try r.takeLeb128(u64);
                const form = try r.takeLeb128(u64);
                if (id == 0 and form == 0) break;
                try attrs.append(self.arena, .{ .id = id, .form = form, .implicit = if (form == FORM.implicit_const) try r.takeLeb128(i64) else 0 });
            }
            while (table.items.len <= code) try table.append(self.arena, .{ .tag = 0, .has_children = false, .attrs = &.{}, .used = false });
            table.items[@intCast(code)] = .{ .tag = tag, .has_children = has_children, .attrs = attrs.items, .used = true };
        }
        // Not found.value_ptr: the reads above may have moved it.
        try self.tables.put(self.arena, offset, table.items);
        return table.items;
    }

    /// The unit's first entry, put where std keeps its units, and the reader
    /// that stands behind it.
    fn readHead(self: *Scanner, unit: *const Unit) ScanError!struct { low_pc: ?u64, after: usize } {
        var r: Reader = .fixed(self.info);
        r.seek = @intCast(unit.first_entry);
        const head = try self.takeEntry(&r, unit) orelse return error.InvalidDebugInfo;
        if (head.tag != DW.TAG.compile_unit and !(unit.version == 5 and head.tag == DW.TAG.partial_unit)) return error.InvalidDebugInfo;
        const addr_base = try baseOf(head, AT.addr_base);
        const low_pc = try self.addressIn(unit, addr_base, head.get(AT.low_pc));
        try self.dwarf.compile_unit_list.ensureUnusedCapacity(self.gpa, 1);
        const compile_unit = self.dwarf.compile_unit_list.addOneAssumeCapacity();
        errdefer self.dwarf.compile_unit_list.items.len -= 1;
        compile_unit.* = .{
            .offset = unit.start,
            .size = unit.end - unit.start,
            .version = unit.version,
            .format = unit.format,
            .addr_size_bytes = unit.address_size,
            .abbrev_offset = unit.abbrev_offset,
            .die = .{ .tag_id = head.tag, .has_children = head.has_children, .attrs = try self.gpa.dupe(Attr, head.attrs) },
            .pc_range = if (low_pc != null and head.get(AT.high_pc) != null) .{ .start = low_pc.?, .end = try endOf(low_pc.?, head.get(AT.high_pc).?) } else null,
            // Version 5's.
            .str_offsets_base = try baseOf(head, AT.str_offsets_base),
            .addr_base = addr_base,
            .rnglists_base = try baseOf(head, AT.rnglists_base),
            .loclists_base = try baseOf(head, AT.loclists_base),
            .frame_base = null,
            .src_loc_cache = null,
        };
        return .{ .low_pc = low_pc, .after = r.seek };
    }

    /// Where version 5 has the unit's part of another section; 0: it has none.
    fn baseOf(head: Entry, id: u64) ScanError!usize {
        return if (head.get(id)) |value| std.math.cast(usize, try offsetOf(value)) orelse error.InvalidDebugInfo else 0;
    }

    /// An address, or one of the unit's list of them (version 5).
    fn addressIn(self: *const Scanner, unit: *const Unit, addr_base: usize, value: ?Value) ScanError!?u64 {
        const index = switch (value orelse return null) {
            .addr => |address| return address,
            .addrx => |index| index,
            else => return null,
        };
        const section = self.dwarf.section(.debug_addr) orelse return error.MissingDebugInfo;
        const at = std.math.add(u64, addr_base, std.math.mul(u64, index, unit.address_size) catch return error.InvalidDebugInfo) catch return error.InvalidDebugInfo;
        if (at >= section.len) return error.InvalidDebugInfo;
        var r: Reader = .fixed(section);
        r.seek = @intCast(at);
        return try self.takeAddress(&r, unit);
    }

    fn readFunctions(self: *Scanner, unit: *const Unit) ScanError!void {
        const head = try self.readHead(unit);
        const low_pc = head.low_pc;
        var r: Reader = .fixed(self.info);
        r.seek = head.after;
        while (r.seek < unit.end) {
            const entry = try self.takeEntry(&r, unit) orelse continue;
            switch (entry.tag) {
                DW.TAG.subprogram, DW.TAG.inlined_subroutine, DW.TAG.subroutine, DW.TAG.entry_point => {},
                else => continue,
            }
            const start = addressOf(entry.get(AT.low_pc));
            const end = entry.get(AT.high_pc);
            const ranges = entry.get(AT.ranges);
            if (ranges == null and (start == null or end == null)) continue;
            // Reads other entries over this one's attributes, so last.
            const name = try self.nameOf(unit, entry);
            if (ranges) |value| {
                try self.addRanges(unit, low_pc orelse 0, try offsetOf(value), name);
            } else {
                try self.addFunction(name, start.?, try endOf(start.?, end.?));
            }
        }
    }

    fn addFunction(self: *Scanner, name: ?[]const u8, start: u64, end: u64) Allocator.Error!void {
        try self.dwarf.func_list.append(self.gpa, .{ .name = name, .pc_range = .{ .start = start, .end = end } });
    }

    /// DWARF 4 2.17.3: pairs of addresses from the unit's base, a pair of
    /// zeros last; the largest address first in a pair gives a new base.
    fn addRanges(self: *Scanner, unit: *const Unit, unit_base: u64, offset: u64, name: ?[]const u8) ScanError!void {
        const section = self.dwarf.section(.debug_ranges) orelse return error.MissingDebugInfo;
        if (offset > section.len) return error.InvalidDebugInfo;
        var r: Reader = .fixed(section);
        r.seek = @intCast(offset);
        var base = unit_base;
        const largest: u64 = if (unit.address_size == 4) std.math.maxInt(u32) else std.math.maxInt(u64);
        while (true) {
            const start = try self.takeAddress(&r, unit);
            const end = try self.takeAddress(&r, unit);
            if (start == 0 and end == 0) return;
            if (start == largest) {
                base = end;
            } else if (start != end) {
                try self.addFunction(name, base +% start, base +% end);
            }
        }
    }

    /// The function's name: its own, or the one of the entry it is an instance
    /// of (`DW_AT_abstract_origin`) or completes (`DW_AT_specification`), in
    /// whichever unit that is. A few steps at most: an instance, its abstract
    /// function, that one's declaration.
    fn nameOf(self: *Scanner, first_unit: *const Unit, first: Entry) ScanError!?[]const u8 {
        var unit = first_unit;
        var entry = first;
        for (0..4) |_| {
            if (entry.get(AT.name)) |name| return try self.stringOf(name);
            const reference = entry.get(AT.abstract_origin) orelse entry.get(AT.specification) orelse return null;
            const offset = switch (reference) {
                .ref => |in_unit| unit.start + in_unit,
                .ref_addr => |in_section| in_section,
                else => return error.InvalidDebugInfo,
            };
            unit = self.unitAt(offset) orelse return error.InvalidDebugInfo;
            var r: Reader = .fixed(self.info);
            r.seek = @intCast(offset);
            entry = try self.takeEntry(&r, unit) orelse return error.InvalidDebugInfo;
        }
        return null;
    }

    fn stringOf(self: *const Scanner, value: Value) ScanError![]const u8 {
        switch (value) {
            .string => |text| return text,
            .strp => |offset| {
                const section = self.dwarf.section(.debug_str) orelse return error.MissingDebugInfo;
                if (offset >= section.len) return error.InvalidDebugInfo;
                const rest = section[@intCast(offset)..];
                return rest[0 .. std.mem.indexOfScalar(u8, rest, 0) orelse return error.InvalidDebugInfo];
            },
            else => return error.UnsupportedDebugInfo,
        }
    }

    fn addressOf(value: ?Value) ?u64 {
        return switch (value orelse return null) {
            .addr => |address| address,
            else => null,
        };
    }

    /// `DW_AT_high_pc` is an address, or a length from the start (DWARF 4).
    fn endOf(start: u64, value: Value) ScanError!u64 {
        return switch (value) {
            .addr => |address| address,
            .udata => |length| start +% length,
            else => error.InvalidDebugInfo,
        };
    }

    fn offsetOf(value: Value) ScanError!u64 {
        return switch (value) {
            .sec_offset, .udata => |offset| offset,
            else => error.InvalidDebugInfo,
        };
    }

    /// The entry at the reader, whose attributes stay valid until the next
    /// call; null for the end of a list of children.
    fn takeEntry(self: *Scanner, r: *Reader, unit: *const Unit) ScanError!?Entry {
        const code = try r.takeLeb128(u64);
        if (code == 0) return null;
        if (code >= unit.table.len or !unit.table[@intCast(code)].used) return error.InvalidDebugInfo;
        const abbrev = unit.table[@intCast(code)];
        self.attrs.clearRetainingCapacity();
        try self.attrs.ensureTotalCapacity(self.arena, abbrev.attrs.len);
        for (abbrev.attrs) |attr| {
            self.attrs.appendAssumeCapacity(.{ .id = attr.id, .value = try self.takeValue(r, unit, attr.form, attr.implicit) });
        }
        return .{ .tag = abbrev.tag, .has_children = abbrev.has_children, .attrs = self.attrs.items };
    }

    /// One attribute's value (DWARF 4 7.5.4), as std keeps it.
    fn takeValue(self: *const Scanner, r: *Reader, unit: *const Unit, form: u64, implicit: i64) ScanError!Value {
        return switch (form) {
            FORM.addr => .{ .addr = try self.takeAddress(r, unit) },
            FORM.block1 => .{ .block = try r.take(try r.takeByte()) },
            FORM.block2 => .{ .block = try r.take(try r.takeInt(u16, self.endian)) },
            FORM.block4 => .{ .block = try r.take(try r.takeInt(u32, self.endian)) },
            FORM.block => .{ .block = try r.take(try r.takeLeb128(usize)) },
            FORM.data1 => .{ .udata = try r.takeByte() },
            FORM.data2 => .{ .udata = try r.takeInt(u16, self.endian) },
            FORM.data4 => .{ .udata = try r.takeInt(u32, self.endian) },
            FORM.data8 => .{ .udata = try r.takeInt(u64, self.endian) },
            FORM.udata => .{ .udata = try r.takeLeb128(u64) },
            FORM.sdata => .{ .sdata = try r.takeLeb128(i64) },
            FORM.implicit_const => .{ .sdata = implicit },
            FORM.exprloc => .{ .exprloc = try r.take(try r.takeLeb128(usize)) },
            FORM.flag => .{ .flag = try r.takeByte() != 0 },
            FORM.flag_present => .{ .flag = true },
            FORM.sec_offset => .{ .sec_offset = try self.takeOffset(r, unit.format) },
            FORM.ref1 => .{ .ref = try r.takeByte() },
            FORM.ref2 => .{ .ref = try r.takeInt(u16, self.endian) },
            FORM.ref4 => .{ .ref = try r.takeInt(u32, self.endian) },
            FORM.ref8, FORM.ref_sig8 => .{ .ref = try r.takeInt(u64, self.endian) },
            FORM.ref_udata => .{ .ref = try r.takeLeb128(u64) },
            // Version 2 gave it the size of an address.
            FORM.ref_addr => .{ .ref_addr = if (unit.version == 2) try self.takeAddress(r, unit) else try self.takeOffset(r, unit.format) },
            FORM.string => .{ .string = try r.takeSentinel(0) },
            FORM.strp => .{ .strp = try self.takeOffset(r, unit.format) },
            // Version 5's (7.5.6).
            FORM.strx => .{ .strx = try r.takeLeb128(u64) },
            FORM.strx1 => .{ .strx = try r.takeByte() },
            FORM.strx2 => .{ .strx = try r.takeInt(u16, self.endian) },
            FORM.strx3 => .{ .strx = try r.takeInt(u24, self.endian) },
            FORM.strx4 => .{ .strx = try r.takeInt(u32, self.endian) },
            FORM.addrx => .{ .addrx = try r.takeLeb128(u64) },
            FORM.addrx1 => .{ .addrx = try r.takeByte() },
            FORM.addrx2 => .{ .addrx = try r.takeInt(u16, self.endian) },
            FORM.addrx3 => .{ .addrx = try r.takeInt(u24, self.endian) },
            FORM.addrx4 => .{ .addrx = try r.takeInt(u32, self.endian) },
            FORM.line_strp => .{ .line_strp = try self.takeOffset(r, unit.format) },
            FORM.loclistx => .{ .loclistx = try r.takeLeb128(u64) },
            FORM.rnglistx => .{ .rnglistx = try r.takeLeb128(u64) },
            FORM.data16 => .{ .data16 = try r.takeArray(16) },
            else => error.UnsupportedDebugInfo,
        };
    }

    fn takeOffset(self: *const Scanner, r: *Reader, format: DW.Format) ScanError!u64 {
        return switch (format) {
            .@"32" => try r.takeInt(u32, self.endian),
            .@"64" => try r.takeInt(u64, self.endian),
        };
    }

    fn takeAddress(self: *const Scanner, r: *Reader, unit: *const Unit) ScanError!u64 {
        return switch (unit.address_size) {
            4 => try r.takeInt(u32, self.endian),
            8 => try r.takeInt(u64, self.endian),
            else => error.UnsupportedDebugInfo,
        };
    }
};
