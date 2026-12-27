//! How many calls of `inline fn` a Debug program has in it.
//!
//!   inlined_calls <program>                                    report, the most first
//!   inlined_calls --budget=<file> [--name=<build>] <program>   check
//!   inlined_calls --budget=<file> --lower=<calls>              record a lower budget
//!
//! A call of an `inline fn` is no call: the compiler analyses the function's
//! body at each place that calls it, makes its code there and describes it to
//! a debugger there. In a function that is generic over an interface's
//! members one such call is thousands. Where LLVM makes the code, the time
//! that the description takes grows with the square of their number (GitHub
//! #1453): a Debug crane had 630,000, and Zig worked 20 minutes on it before
//! LLVM began. A function that is inline for its speed alone is a plain one
//! in a Debug build for that: `callconv(hot)` (src/base/invariant.zig).
//!
//! The number is read from the program's DWARF, one entry for each such call
//! (DW_TAG_inlined_subroutine), and held as so many for each 1,000 functions
//! of the program, which does not grow with Crane. Only what Zig compiled is
//! read: a C++ compiler inlines as it sees fit. `zig build
//! check-inlined-calls` asks it of a Debug crane, against
//! tools/inlined_calls_budget.txt, which only goes down. ELF programs: a Mach-O
//! program's DWARF is not in it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const DW = std.dwarf;

pub const Counted = struct {
    /// The calls, by the name of what they call.
    of: std.StringArrayHashMapUnmanaged(u64) = .empty,
    calls: u64 = 0,
    /// The functions with code of their own.
    functions: u64 = 0,

    /// The calls for each 1,000 functions.
    pub fn share(counted: Counted) u64 {
        return if (counted.functions == 0) 0 else counted.calls * 1000 / counted.functions;
    }

    /// `n` names, the most calls first.
    fn most(counted: *Counted, n: usize) []const []const u8 {
        const Order = struct {
            counts: []const u64,
            pub fn lessThan(order: @This(), a: usize, b: usize) bool {
                return order.counts[a] > order.counts[b];
            }
        };
        counted.of.sort(Order{ .counts = counted.of.values() });
        return counted.of.keys()[0..@min(n, counted.of.count())];
    }
};

/// A program's DWARF, as its sections lie in the file.
pub const Dwarf = struct {
    info: []const u8 = "",
    abbrev: []const u8 = "",
    str: []const u8 = "",
    line_str: []const u8 = "",
};

const Attribute = struct { name: u64, form: u64 };
const Shape = struct { tag: u64, attributes: []const Attribute };
const Shapes = std.AutoHashMapUnmanaged(u64, Shape);

const Unit = struct { start: usize, end: usize, wide: bool, address: u8, version: u16, shapes: Shapes };

/// What of an attribute's value is of use here.
const Value = union(enum) { nothing, reference: u64, text: []const u8 };

fn readShapes(arena: Allocator, bytes: []const u8) !Shapes {
    var shapes: Shapes = .empty;
    var r: Io.Reader = .fixed(bytes);
    while (true) {
        const code = try r.takeLeb128(u64);
        if (code == 0) return shapes;
        const tag = try r.takeLeb128(u64);
        _ = try r.takeByte(); // Whether it has children: every entry is read, one after the other.
        var attributes: std.ArrayList(Attribute) = .empty;
        while (true) {
            const name = try r.takeLeb128(u64);
            const form = try r.takeLeb128(u64);
            if (form == DW.FORM.implicit_const) _ = try r.takeLeb128(i64);
            if (name == 0 and form == 0) break;
            try attributes.append(arena, .{ .name = name, .form = form });
        }
        try shapes.put(arena, code, .{ .tag = tag, .attributes = attributes.items });
    }
}

fn textAt(section: []const u8, offset: u64) ![]const u8 {
    if (offset >= section.len) return error.BadDwarf;
    return std.mem.sliceTo(section[@intCast(offset)..], 0);
}

fn takeOffset(r: *Io.Reader, wide: bool) !u64 {
    return if (wide) try r.takeInt(u64, .little) else try r.takeInt(u32, .little);
}

/// Reads one attribute's value.
fn value(dwarf: Dwarf, r: *Io.Reader, written_form: u64, unit: *const Unit) !Value {
    var form = written_form;
    while (form == DW.FORM.indirect) form = try r.takeLeb128(u64);
    switch (form) {
        DW.FORM.addr => try r.discardAll(unit.address),
        DW.FORM.block1 => try r.discardAll(try r.takeByte()),
        DW.FORM.block2 => try r.discardAll(try r.takeInt(u16, .little)),
        DW.FORM.block4 => try r.discardAll(try r.takeInt(u32, .little)),
        DW.FORM.block, DW.FORM.exprloc => try r.discardAll(@intCast(try r.takeLeb128(u64))),
        DW.FORM.data1, DW.FORM.flag, DW.FORM.strx1, DW.FORM.addrx1 => try r.discardAll(1),
        DW.FORM.data2, DW.FORM.strx2, DW.FORM.addrx2 => try r.discardAll(2),
        DW.FORM.strx3, DW.FORM.addrx3 => try r.discardAll(3),
        DW.FORM.data4, DW.FORM.strx4, DW.FORM.addrx4, DW.FORM.ref_sup4 => try r.discardAll(4),
        DW.FORM.data8, DW.FORM.ref_sig8, DW.FORM.ref_sup8 => try r.discardAll(8),
        DW.FORM.data16 => try r.discardAll(16),
        DW.FORM.sdata => _ = try r.takeLeb128(i64),
        DW.FORM.udata, DW.FORM.strx, DW.FORM.addrx, DW.FORM.loclistx, DW.FORM.rnglistx => _ = try r.takeLeb128(u64),
        DW.FORM.sec_offset, DW.FORM.strp_sup => _ = try takeOffset(r, unit.wide),
        DW.FORM.flag_present, DW.FORM.implicit_const => {},
        DW.FORM.string => return .{ .text = std.mem.sliceTo(try r.takeSentinel(0), 0) },
        DW.FORM.strp => return .{ .text = try textAt(dwarf.str, try takeOffset(r, unit.wide)) },
        DW.FORM.line_strp => return .{ .text = try textAt(dwarf.line_str, try takeOffset(r, unit.wide)) },
        DW.FORM.ref_addr => return .{ .reference = try takeOffset(r, if (unit.version <= 2) unit.address == 8 else unit.wide) },
        DW.FORM.ref1 => return .{ .reference = unit.start + try r.takeByte() },
        DW.FORM.ref2 => return .{ .reference = unit.start + try r.takeInt(u16, .little) },
        DW.FORM.ref4 => return .{ .reference = unit.start + try r.takeInt(u32, .little) },
        DW.FORM.ref8 => return .{ .reference = unit.start + try r.takeInt(u64, .little) },
        DW.FORM.ref_udata => return .{ .reference = unit.start + try r.takeLeb128(u64) },
        else => return error.UnknownForm,
    }
    return .nothing;
}

/// The units of `dwarf`, each with the shapes of its entries, and where the first
/// entry of each stands.
const Units = struct {
    arena: Allocator,
    dwarf: Dwarf,
    tables: std.AutoHashMapUnmanaged(u64, Shapes) = .empty,
    at: usize = 0,

    fn next(units: *Units) !?struct { unit: Unit, first: usize } {
        const info = units.dwarf.info;
        while (units.at + 4 < info.len) {
            const start = units.at;
            var r: Io.Reader = .fixed(info[start..]);
            var length: u64 = try r.takeInt(u32, .little);
            const wide = length == 0xffff_ffff;
            if (wide) length = try r.takeInt(u64, .little);
            const end = start + r.seek + @as(usize, @intCast(length));
            if (end > info.len) return error.BadDwarf;
            units.at = end;
            if (length == 0) continue; // Room that a linker left for a later build.
            const version = try r.takeInt(u16, .little);
            var address: u8 = undefined;
            var shapes_at: u64 = undefined;
            if (version >= 5) {
                const kind = try r.takeByte();
                address = try r.takeByte();
                shapes_at = try takeOffset(&r, wide);
                switch (kind) {
                    DW.UT.skeleton, DW.UT.split_compile => try r.discardAll(8),
                    DW.UT.type, DW.UT.split_type => try r.discardAll(if (wide) 16 else 12),
                    else => {},
                }
            } else {
                shapes_at = try takeOffset(&r, wide);
                address = try r.takeByte();
            }
            const table = try units.tables.getOrPut(units.arena, shapes_at);
            if (!table.found_existing) {
                if (shapes_at >= units.dwarf.abbrev.len) return error.BadDwarf;
                table.value_ptr.* = try readShapes(units.arena, units.dwarf.abbrev[@intCast(shapes_at)..]);
            }
            return .{
                .unit = .{ .start = start, .end = end, .wide = wide, .address = address, .version = version, .shapes = table.value_ptr.* },
                .first = start + r.seek,
            };
        }
        return null;
    }
};

/// The inlined calls of a program with this DWARF, in the units that Zig compiled.
pub fn count(arena: Allocator, dwarf: Dwarf) !Counted {
    var counted: Counted = .{};
    // The calls by what they are calls of, an entry's place; and the functions' names by theirs.
    var calls: std.AutoArrayHashMapUnmanaged(u64, u64) = .empty;
    var names: std.AutoHashMapUnmanaged(u64, []const u8) = .empty;
    // One back end names a generic function where it is declared, and not each time that it is made.
    var declarations: std.AutoHashMapUnmanaged(u64, u64) = .empty;
    var units: Units = .{ .arena = arena, .dwarf = dwarf };
    while (try units.next()) |next| {
        const unit = &next.unit;
        var r: Io.Reader = .fixed(dwarf.info[next.first..unit.end]);
        var of_zig = false;
        while (r.seek < r.end) {
            const place = next.first + r.seek;
            const code = try r.takeLeb128(u64);
            if (code == 0) continue;
            const shape = unit.shapes.get(code) orelse return error.BadDwarf;
            const inlined = shape.tag == DW.TAG.inlined_subroutine;
            const function = shape.tag == DW.TAG.subprogram;
            var name: ?[]const u8 = null;
            var origin: ?u64 = null;
            var has_code = false;
            for (shape.attributes) |attribute| {
                const read = try value(dwarf, &r, attribute.form, unit);
                switch (attribute.name) {
                    DW.AT.abstract_origin => if (read == .reference) {
                        origin = read.reference;
                    },
                    // The name that the linker knows says which module and type it is of.
                    DW.AT.linkage_name => if (read == .text) {
                        name = read.text;
                    },
                    DW.AT.name => if (read == .text and name == null) {
                        name = read.text;
                    },
                    DW.AT.low_pc, DW.AT.ranges => has_code = true,
                    DW.AT.producer => of_zig = read == .text and std.mem.startsWith(u8, read.text, "zig "),
                    else => {},
                }
            }
            // The unit's first entry is its own, and says who made it.
            if (!of_zig) break;
            if (inlined) {
                counted.calls += 1;
                const gop = try calls.getOrPut(arena, origin orelse place);
                gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + 1 else 1;
            }
            if (function) {
                counted.functions += @intFromBool(has_code);
                if (name) |text| try names.put(arena, place, text) else if (origin) |of| try declarations.put(arena, place, of);
            }
        }
    }
    for (calls.keys(), calls.values()) |place, n| {
        const gop = try counted.of.getOrPut(arena, names.get(place) orelse names.get(declarations.get(place) orelse place) orelse "(no name)");
        gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.* + n else n;
    }
    return counted;
}

/// The DWARF of the ELF file at `path`; `error.NoDebugInformation` where it has none.
pub fn load(arena: Allocator, io: Io, path: []const u8) !Dwarf {
    const file = try Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const header = try std.elf.Header.read(&reader.interface);
    var sections: std.ArrayList(std.elf.Elf64_Shdr) = .empty;
    var all = header.iterateSectionHeaders(&reader);
    while (try all.next()) |section| try sections.append(arena, section);
    if (header.shstrndx >= sections.items.len) return error.BadElf;
    const names = try bytesOf(arena, io, file, sections.items[header.shstrndx]);
    var dwarf: Dwarf = .{};
    for (sections.items) |section| {
        const name = std.mem.sliceTo(names[section.sh_name..], 0);
        const wanted = inline for (.{ .{ ".debug_info", &dwarf.info }, .{ ".debug_abbrev", &dwarf.abbrev }, .{ ".debug_str", &dwarf.str }, .{ ".debug_line_str", &dwarf.line_str } }) |known| {
            if (std.mem.eql(u8, name, known[0])) break known[1];
        } else continue;
        if (section.sh_flags & std.elf.SHF_COMPRESSED != 0) return error.CompressedDwarf;
        wanted.* = try bytesOf(arena, io, file, section);
    }
    if (dwarf.info.len == 0 or dwarf.abbrev.len == 0) return error.NoDebugInformation;
    return dwarf;
}

fn bytesOf(arena: Allocator, io: Io, file: Io.File, section: std.elf.Elf64_Shdr) ![]const u8 {
    const bytes = try arena.alloc(u8, @intCast(section.sh_size));
    if (try file.readPositionalAll(io, bytes, section.sh_offset) != bytes.len) return error.BadElf;
    return bytes;
}

// ============================================================================
// The budget
// ============================================================================

const budget_key = "inlined_calls_per_1000_functions";
const budget_header =
    \\# The budget of inlined calls (tools/inlined_calls.zig, GitHub #1453).
    \\#
    \\# The most calls of `inline fn` that a Debug program with the engine in it may
    \\# have for each 1,000 of its functions, read from its debug information. Each
    \\# is compiled and described to a debugger anew, and where LLVM makes the code
    \\# the time for that grows with the square of their number.
    \\#
    \\# It only goes down. Never edit it by hand: after making functions plain,
    \\#   zig build inlined-calls -- --budget=tools/inlined_calls_budget.txt --lower=<calls>
    \\# records the lower number and refuses a higher one. A program over the budget
    \\# is mended where the check says that the most are: `callconv(hot)`
    \\# (src/base/invariant.zig) for a function that is inline for its speed alone.
    \\
;

/// The number that a budget file's text sets, or null when it sets none.
fn parseBudget(text: []const u8) ?u64 {
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        if (!std.mem.eql(u8, words.next() orelse continue, budget_key)) continue;
        return std.fmt.parseInt(u64, words.next() orelse return null, 10) catch null;
    }
    return null;
}

fn lowered(current: ?u64, wanted: u64) error{WouldRise}!u64 {
    return if (current != null and wanted > current.?) error.WouldRise else wanted;
}

fn usage() noreturn {
    std.debug.print(
        \\usage: zig build inlined-calls -- <program>
        \\       zig build inlined-calls -- --budget=<file> [--name=<build>] <program>
        \\       zig build inlined-calls -- --budget=<file> --lower=<calls>
        \\
    , .{});
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    var budget_path: ?[]const u8 = null;
    var lower: ?u64 = null;
    var name: ?[]const u8 = null;
    var path: ?[]const u8 = null;
    var args = try init.minimal.args.iterateAllocator(arena);
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.startsWith(u8, arg, "--budget=")) {
            budget_path = arg["--budget=".len..];
        } else if (std.mem.startsWith(u8, arg, "--lower=")) {
            lower = std.fmt.parseInt(u64, arg["--lower=".len..], 10) catch usage();
        } else if (std.mem.startsWith(u8, arg, "--name=")) {
            name = arg["--name=".len..];
        } else if (std.mem.startsWith(u8, arg, "--") or path != null) {
            usage();
        } else path = arg;
    }
    const budget: ?u64 = if (budget_path) |file| parseBudget(Io.Dir.cwd().readFileAlloc(io, file, arena, .limited(1 << 16)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    }) else null;
    var out_buffer: [4096]u8 = undefined;
    var out_file = Io.File.stdout().writer(io, &out_buffer);
    const out = &out_file.interface;
    if (lower) |wanted| {
        if (path != null) usage();
        const file = budget_path orelse usage();
        const recorded = lowered(budget, wanted) catch {
            std.debug.print("inlined_calls: the budget is {d} and only goes down: {d} is a rise\n", .{ budget.?, wanted });
            std.process.exit(1);
        };
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = file, .data = try std.fmt.allocPrint(arena, "{s}{s} {d}\n", .{ budget_header, budget_key, recorded }) });
        try out.print("inlined_calls: {s}: {d}\n", .{ file, recorded });
        return out.flush();
    }
    const program = path orelse usage();
    var counted = try count(arena, try load(arena, io, program));
    const label = name orelse program;
    if (budget_path) |file| if (counted.share() > budget orelse 0) {
        std.debug.print("inlined_calls: {s} has {d} calls of `inline fn` for each 1,000 of its functions, {d} in {d}; the budget is {d} ({s}), and it only goes down. The most are of:\n", .{ label, counted.share(), counted.calls, counted.functions, budget orelse 0, file });
        for (counted.most(12)) |function| std.debug.print("  {d: >7}  {s}\n", .{ counted.of.get(function).?, function });
        std.debug.print("A function that is inline for its speed alone is `fn f(...) callconv(hot) T` (src/base/invariant.zig): plain in a Debug build, inline in a release.\n", .{});
        std.process.exit(1);
    };
    try out.print("inlined_calls: {s}: {d} calls of `inline fn` in {d} functions, {d} for each 1,000\n", .{ label, counted.calls, counted.functions, counted.share() });
    if (budget_path == null) for (counted.most(60)) |function| try out.print("  {d: >7}  {s}\n", .{ counted.of.get(function).?, function });
    return out.flush();
}

const testing = std.testing;

test "count: the calls of an inline fn by its name, in a program of each back end that Zig has" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const fixtures = @import("inlined_calls_fixtures");
    for ([_][]const u8{ fixtures.self_hosted, fixtures.llvm }) |path| {
        const counted = try count(a, try load(a, testing.io, path));
        errdefer std.debug.print("{s}\n", .{path});
        // Two in each of two functions, and one in the inline function that the third call is of.
        var added: u64 = 0;
        var doubled: u64 = 0;
        for (counted.of.keys(), counted.of.values()) |name, n| {
            if (std.mem.endsWith(u8, name, "addsUp")) added += n;
            if (std.mem.endsWith(u8, name, "doubles")) doubled += n;
            try testing.expect(!std.mem.endsWith(u8, name, "standsAlone"));
            try testing.expect(!std.mem.endsWith(u8, name, "inlinedByClang"));
        }
        try testing.expectEqual(@as(u64, 4), added);
        try testing.expectEqual(@as(u64, 4), doubled);
        try testing.expect(counted.of.get("(no name)") == null);
        try testing.expect(counted.functions >= 3);
        try testing.expect(counted.calls >= 8);
    }
    try testing.expectError(error.NoDebugInformation, load(a, testing.io, fixtures.stripped));
}

test "the budget is read from its file and only goes down" {
    try testing.expectEqual(@as(?u64, 312), parseBudget("# a word\n" ++ budget_key ++ " 312\n"));
    try testing.expectEqual(@as(?u64, null), parseBudget("# " ++ budget_key ++ " 312\n"));
    try testing.expectEqual(@as(u64, 5), try lowered(null, 5));
    try testing.expectEqual(@as(u64, 5), try lowered(5, 5));
    try testing.expectError(error.WouldRise, lowered(5, 6));
    try testing.expectEqual(@as(u64, 0), (Counted{}).share());
    try testing.expectEqual(@as(u64, 1500), (Counted{ .calls = 3, .functions = 2 }).share());
}
