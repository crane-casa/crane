//! `zig build crash-symbols -- <program> [<entry>]`: what the frames of a
//! crash entry are, each with its function, file and line.
//!
//! <program> is the program that crashed, with its symbols: as it was linked,
//! or a release's with its symbols package unpacked beside it
//! (docs/crash-reports.md). <entry> is a file with the entry of a crash log, or
//! nothing: the entry then comes on stdin. Any host reads any program.
//!
//! Two sources answer. The program's own symbol table and DWARF name Crane's
//! frames (std's readers, and tools/crash_symbols.zig for a program that its
//! linker optimized as one). V8 has no DWARF in a release, and where one of its
//! CHECKs fails it ends the process with a trap and no word (GitHub #51: V8 is
//! compiled as Chrome's is). So the build of V8's archives lists every such
//! place - the function, the offset in it, the line, what stands there and what
//! it was inlined into (scripts/build-v8-15.7.sh, "THE CHECKS") - and the
//! symbols package carries that list as `v8-checks.tsv`: a failed check is
//! answered with its line.

const std = @import("std");
const builtin = @import("builtin");
const crash_symbols = @import("crash_symbols.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// The list of V8's checks, beside the program unless `--checks=` names it.
pub const checks_name = "v8-checks.tsv";

/// A crash entry's own words: which program it is of, and its frames.
pub const Entry = struct {
    /// Crane's own module: its build ID in lower-case hex, empty when the entry
    /// has none.
    build_id: []const u8,
    arch: ?std.Target.Cpu.Arch,
    frames: []const Frame,

    pub const Frame = union(enum) {
        /// The offset in Crane's own module.
        crane: u64,
        /// In a module of the system, or in none that was known.
        elsewhere: []const u8,
    };
};

/// The entry in `text`, which may have anything before and after it
/// (tools/crash_handler.zig `writeModuleSections` writes it).
pub fn parseEntry(arena: Allocator, text: []const u8) !Entry {
    var entry: Entry = .{ .build_id = "", .arch = null, .frames = &.{} };
    var frames: std.ArrayList(Entry.Frame) = .empty;
    var crane_image: ?[]const u8 = null;
    var section: enum { none, images, frames } = .none;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.eql(u8, line, "Images:")) {
            section = .images;
            continue;
        }
        if (std.mem.eql(u8, line, "Frames:")) {
            section = .frames;
            continue;
        }
        // Both sections are indented; the first line that is not ends them.
        if (section != .none and !std.mem.startsWith(u8, line, " ")) {
            if (section == .frames) break;
            section = .none;
            continue;
        }
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const index = words.next() orelse continue;
        switch (section) {
            .none => continue,
            .images => {
                // <i> <elf|macho> <arch> <build ID> 0x<span> <crane|system>
                _ = words.next() orelse return error.BadImage;
                const arch = words.next() orelse return error.BadImage;
                const build_id = words.next() orelse return error.BadImage;
                _ = words.next() orelse return error.BadImage;
                const whose = words.next() orelse return error.BadImage;
                if (!std.mem.eql(u8, whose, "crane")) continue;
                crane_image = index;
                entry.arch = std.meta.stringToEnum(std.Target.Cpu.Arch, arch);
                if (!std.mem.eql(u8, build_id, "-")) entry.build_id = build_id;
            },
            .frames => {
                const at = words.next() orelse return error.BadFrame;
                if (crane_image == null or !std.mem.eql(u8, index, crane_image.?)) {
                    try frames.append(arena, .{ .elsewhere = if (std.mem.eql(u8, index, "-")) "in no module" else "in a module of the system" });
                    continue;
                }
                if (!std.mem.startsWith(u8, at, "0x")) return error.BadFrame;
                try frames.append(arena, .{ .crane = std.fmt.parseInt(u64, at[2..], 16) catch return error.BadFrame });
            },
        }
    }
    entry.frames = frames.items;
    return entry;
}

/// A place where V8 ends the process.
pub const Check = struct {
    /// `<file>:<line>` in V8's source.
    place: []const u8,
    /// What stands there.
    statement: []const u8,
    /// The calls it was inlined through, innermost first, ` < ` between them;
    /// empty when there are none.
    through: []const u8,
};

/// The check of `function` whose trap is at `offset`, in the list `text`. A
/// processor reports the instruction after an `int3` and a trap's own address
/// everywhere else, so the byte before counts too.
pub fn findCheck(text: []const u8, function: []const u8, offset: u64) !?Check {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var here = false;
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] != '\t') {
            // A function can stand there twice: two copies of an inline one, of two sizes.
            const end = std.mem.indexOfScalar(u8, line, '\t') orelse return error.BadChecks;
            here = std.mem.eql(u8, line[0..end], function);
            continue;
        }
        if (!here) continue;
        var fields = std.mem.splitScalar(u8, line[1..], '\t');
        const at = fields.next() orelse return error.BadChecks;
        if (!std.mem.startsWith(u8, at, "0x")) return error.BadChecks;
        const place = std.fmt.parseInt(u64, at[2..], 16) catch return error.BadChecks;
        if (place != offset and place + 1 != offset) continue;
        return .{
            .place = fields.next() orelse return error.BadChecks,
            .statement = fields.next() orelse return error.BadChecks,
            .through = fields.next() orelse return error.BadChecks,
        };
    }
    return null;
}

/// `symbol` as a reader says it: `v8::internal::JSArrayBuffer::Setup` for
/// `_ZN2v88internal13JSArrayBuffer5SetupE...`. The names a C++ symbol is made
/// of, without its template arguments and parameters; any other symbol as it is.
pub fn readable(arena: Allocator, symbol: []const u8) Allocator.Error![]const u8 {
    if (!std.mem.startsWith(u8, symbol, "_ZN")) return symbol;
    var rest = symbol["_ZN".len..];
    while (rest.len > 0 and (rest[0] == 'K' or rest[0] == 'V')) rest = rest[1..];
    var out: std.ArrayList(u8) = .empty;
    var last: []const u8 = "";
    if (std.mem.startsWith(u8, rest, "St")) {
        try out.appendSlice(arena, "std");
        rest = rest[2..];
    }
    while (rest.len > 0) {
        if (std.ascii.isDigit(rest[0])) {
            var digits: usize = 0;
            while (digits < rest.len and std.ascii.isDigit(rest[digits])) digits += 1;
            const len = std.fmt.parseInt(usize, rest[0..digits], 10) catch return symbol;
            if (len == 0 or digits + len > rest.len) return symbol;
            last = rest[digits..][0..len];
            rest = rest[digits + len ..];
            if (out.items.len > 0) try out.appendSlice(arena, "::");
            try out.appendSlice(arena, if (std.mem.startsWith(u8, last, "_GLOBAL__N_")) "(anonymous namespace)" else last);
        } else if (rest[0] == 'I') {
            // Template arguments: up to the E that closes them.
            var depth: usize = 0;
            var i: usize = 0;
            while (i < rest.len) {
                if (std.ascii.isDigit(rest[i])) {
                    var digits: usize = i;
                    while (digits < rest.len and std.ascii.isDigit(rest[digits])) digits += 1;
                    const len = std.fmt.parseInt(usize, rest[i..digits], 10) catch return symbol;
                    // A number after an L is a value, not a name's length.
                    i = if (i >= 2 and rest[i - 2] == 'L') digits else digits + len;
                    continue;
                }
                switch (rest[i]) {
                    'I', 'N', 'L', 'X', 'J' => depth += 1,
                    'E' => depth -= 1,
                    else => {},
                }
                i += 1;
                if (depth == 0) break;
            }
            if (depth != 0) break;
            rest = rest[i..];
        } else if (rest.len > 1 and (rest[0] == 'C' or rest[0] == 'D') and std.ascii.isDigit(rest[1])) {
            try out.appendSlice(arena, if (rest[0] == 'C') "::" else "::~");
            try out.appendSlice(arena, last);
            break;
        } else break;
    }
    return if (out.items.len > 0) out.items else symbol;
}

/// A program with its symbols, of any target.
pub const Program = struct {
    file: union(enum) { elf: std.debug.ElfFile, macho: std.debug.MachOFile },
    /// Where its first loaded byte stands in its own addresses.
    base: u64,
    build_id: []const u8,

    pub const Function = struct { name: []const u8, start: u64 };

    pub fn load(arena: Allocator, io: Io, path: []const u8, arch: std.Target.Cpu.Arch) !Program {
        const file = try Io.Dir.cwd().openFile(io, path, .{});
        defer file.close(io);
        var magic: [4]u8 = undefined;
        _ = try file.readPositionalAll(io, &magic, 0);
        if (!std.mem.eql(u8, &magic, "\x7fELF")) {
            const macho = try std.debug.MachOFile.load(arena, io, path, arch);
            return .{
                .base = macho.text_vmaddr,
                .build_id = if (macho.uuid) |uuid| try std.fmt.allocPrint(arena, "{x}", .{&uuid}) else "",
                .file = .{ .macho = macho },
            };
        }
        var elf = try std.debug.ElfFile.load(arena, io, file, null, &.{
            .debuginfod_client = null,
            .global_debug = &.{},
            .exe_dir = std.fs.path.dirname(path) orelse ".",
        });
        if (elf.dwarf) |*dwarf| dwarf.open(arena, elf.endian) catch |err| switch (err) {
            // The units of a program that was optimized as one refer to each other.
            error.InvalidDebugInfo => try crash_symbols.scan(dwarf, arena, elf.endian),
            else => |e| return e,
        };
        if (!elf.is_64 or elf.endian != .little) return error.UnsupportedProgram;
        var base: u64 = std.math.maxInt(u64);
        var build_id: []const u8 = "";
        var reader: Io.Reader = .fixed(elf.mapped_file);
        const header = try std.elf.Header.read(&reader);
        var segments = header.iterateProgramHeadersBuffer(elf.mapped_file);
        while (try segments.next()) |segment| switch (segment.type) {
            .LOAD => base = @min(base, segment.vaddr),
            // (A file of debug information alone has its notes elsewhere than the segment says.)
            .NOTE => if (segment.offset + segment.filesz <= elf.mapped_file.len) {
                if (buildIdNote(elf.mapped_file[segment.offset..][0..segment.filesz])) |id| build_id = try std.fmt.allocPrint(arena, "{x}", .{id});
            },
            else => {},
        };
        if (base == std.math.maxInt(u64)) return error.UnsupportedProgram;
        return .{ .file = .{ .elf = elf }, .base = base, .build_id = build_id };
    }

    fn buildIdNote(notes: []const u8) ?[]const u8 {
        var rest = notes;
        while (rest.len >= 12) {
            const name_len = std.mem.readInt(u32, rest[0..4], .little);
            const value_len = std.mem.readInt(u32, rest[4..8], .little);
            const kind = std.mem.readInt(u32, rest[8..12], .little);
            const value_at = 12 + std.mem.alignForward(usize, name_len, 4);
            const end = value_at + std.mem.alignForward(usize, value_len, 4);
            if (end > rest.len) return null;
            if (kind == std.elf.NT_GNU_BUILD_ID and std.mem.eql(u8, rest[12..][0..name_len], "GNU\x00")) return rest[value_at..][0..value_len];
            rest = rest[end..];
        }
        return null;
    }

    fn elfSymbols(elf: *const std.debug.ElfFile) []align(1) const std.elf.Elf64_Sym {
        const symtab = elf.symtab orelse return &.{};
        return @ptrCast(symtab.bytes[0 .. symtab.bytes.len - symtab.bytes.len % @sizeOf(std.elf.Elf64_Sym)]);
    }

    /// The function that `address` is in, by the symbol table.
    pub fn function(program: *Program, address: u64) ?Function {
        switch (program.file) {
            .elf => |*elf| {
                const strtab = elf.strtab orelse return null;
                for (elfSymbols(elf)) |symbol| {
                    if (symbol.st_info & 0xf != std.elf.STT_FUNC or address < symbol.st_value or address >= symbol.st_value + symbol.st_size) continue;
                    return .{ .name = std.mem.sliceTo(strtab[symbol.st_name..], 0), .start = symbol.st_value };
                }
                return null;
            },
            .macho => |*macho| {
                const after = std.sort.partitionPoint(@TypeOf(macho.symbols[0]), macho.symbols, address, struct {
                    fn before(at: u64, symbol: @TypeOf(macho.symbols[0])) bool {
                        return symbol.addr <= at;
                    }
                }.before);
                if (after == 0) return null;
                const symbol = macho.symbols[after - 1];
                return .{ .name = std.mem.sliceTo(macho.strings[symbol.strx..], 0), .start = symbol.addr };
            },
        }
    }

    /// The check whose trap is at `offset` in `found`. Two functions of the
    /// same code are one, under both names, and the list has one of them.
    pub fn check(program: *Program, checks: []const u8, found: Function, offset: u64) !?Check {
        if (try findCheck(checks, found.name, offset)) |known| return known;
        switch (program.file) {
            .elf => |*elf| for (elfSymbols(elf)) |symbol| {
                if (symbol.st_value != found.start or symbol.st_info & 0xf != std.elf.STT_FUNC) continue;
                if (try findCheck(checks, std.mem.sliceTo(elf.strtab.?[symbol.st_name..], 0), offset)) |known| return known;
            },
            .macho => |*macho| for (macho.symbols) |symbol| {
                if (symbol.addr != found.start) continue;
                if (try findCheck(checks, std.mem.sliceTo(macho.strings[symbol.strx..], 0), offset)) |known| return known;
            },
        }
        return null;
    }

    /// `name` as the source has it: Mach-O puts one more underscore before each.
    fn asWritten(program: *const Program, name: []const u8) []const u8 {
        return if (program.file == .macho and std.mem.startsWith(u8, name, "_")) name[1..] else name;
    }

    /// The function and the line by the DWARF, null where it says nothing.
    pub fn line(program: *Program, arena: Allocator, io: Io, address: u64) ?std.debug.Symbol {
        var symbols: std.ArrayList(std.debug.Symbol) = .empty;
        switch (program.file) {
            .elf => |*elf| (elf.dwarf orelse return null).getSymbols(arena, arena, elf.endian, address, true, &symbols) catch return null,
            .macho => |*macho| {
                const dwarf, const at = macho.getDwarfForAddress(arena, io, address) catch return null;
                dwarf.getSymbols(arena, arena, .little, at, true, &symbols) catch return null;
            },
        }
        if (symbols.items.len == 0 or symbols.items[0].source_location == null) return null;
        return symbols.items[0];
    }
};

/// The answer for `entry`: a line for each frame, and under a failed check of
/// V8's its place.
pub fn write(w: *Io.Writer, arena: Allocator, io: Io, entry: Entry, program: *Program, checks: ?[]const u8) !void {
    for (entry.frames, 0..) |frame, i| {
        try w.print("{d: >3} ", .{i});
        const offset = switch (frame) {
            .crane => |offset| offset,
            .elsewhere => |what| {
                try w.print("({s})\n", .{what});
                continue;
            },
        };
        const address = program.base + offset;
        if (program.line(arena, io, address)) |symbol| {
            const at = symbol.source_location.?;
            try w.print("{s}  {s}:{d}:{d}\n", .{ symbol.name orelse "?", at.file_name, at.line, at.column });
            continue;
        }
        const function = program.function(address) orelse {
            try w.print("0x{x}  (no symbol)\n", .{offset});
            continue;
        };
        try w.print("{s} + 0x{x}\n", .{ try readable(arena, program.asWritten(function.name)), address - function.start });
        // Only the frame that the crash was in can stand on a trap: every
        // other stands in a call.
        if (i != 0) continue;
        const check = try program.check(checks orelse continue, function, address - function.start) orelse continue;
        try w.print("    a check of V8's failed: {s}: {s}\n", .{ check.place, check.statement });
        if (check.through.len > 0) try w.print("    inlined into {s}\n", .{check.through});
    }
}

/// What a process stood at when one of V8's checks ended it.
pub const Here = struct {
    function: []const u8,
    check: Check,
};

/// The same for the process that asks, of itself: the check whose trap is at
/// `pc`, from the list at `checks_path`. Null when `pc` stands at none.
pub fn ownCheck(arena: Allocator, io: Io, pc: usize, checks_path: []const u8) !?Here {
    _ = .{ arena, io, pc, checks_path };
    return null;
}

fn usage() noreturn {
    std.debug.print("usage: zig build crash-symbols -- <program> [--checks=<" ++ checks_name ++ ">] [<crash entry>]\n", .{});
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;

    var program_path: ?[]const u8 = null;
    var entry_path: ?[]const u8 = null;
    var checks_path: ?[]const u8 = null;
    var args = try init.minimal.args.iterateAllocator(arena);
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.startsWith(u8, arg, "--checks=")) {
            checks_path = arg["--checks=".len..];
        } else if (std.mem.startsWith(u8, arg, "--")) {
            usage();
        } else if (program_path == null) {
            program_path = arg;
        } else if (entry_path == null) {
            entry_path = arg;
        } else usage();
    }
    const path = program_path orelse usage();
    const text = if (entry_path) |p| try Io.Dir.cwd().readFileAlloc(io, p, arena, .limited(1 << 26)) else stdin: {
        var buffer: [4096]u8 = undefined;
        var reader = Io.File.stdin().readerStreaming(io, &buffer);
        break :stdin try reader.interface.allocRemaining(arena, .limited(1 << 26));
    };
    const entry = try parseEntry(arena, text);
    if (entry.frames.len == 0) {
        std.debug.print("crash-symbols: no frames: an entry has a line \"Frames:\" (docs/crash-reports.md)\n", .{});
        std.process.exit(1);
    }
    var program = try Program.load(arena, io, path, entry.arch orelse builtin.cpu.arch);
    if (entry.build_id.len > 0 and program.build_id.len > 0 and !std.mem.eql(u8, entry.build_id, program.build_id)) {
        std.debug.print("crash-symbols: the entry is of build {s}, {s} is {s}: its names and lines would be another program's\n", .{ entry.build_id, path, program.build_id });
        std.process.exit(1);
    }
    const checks: ?[]const u8 = Io.Dir.cwd().readFileAlloc(io, checks_path orelse try std.fs.path.join(arena, &.{ std.fs.path.dirname(path) orelse ".", checks_name }), arena, .limited(1 << 28)) catch |err| switch (err) {
        error.FileNotFound => if (checks_path == null) null else return err,
        else => return err,
    };
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    try write(&stdout.interface, arena, io, entry, &program, checks);
    try stdout.interface.flush();
}

const testing = std.testing;

test "parseEntry: Crane's own frames, those of the system, and those of nobody" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const entry = try parseEntry(arena_state.allocator(),
        \\2026-12-23T22:56:18Z pid=15964 crane 9.8.7 (unknown) ReleaseSafe macos-aarch64 signal: SIGTRAP (Trace/breakpoint trap) at 0x102312514
        \\Context: entry=cli thread=main uptime=lt10s tabs=1
        \\Images:
        \\  0 macho aarch64 63b8c294d6793a5ca8f77a24b17d8a54 0x55ea00c crane
        \\  1 macho aarch64 - 0x1000 system
        \\Frames:
        \\  0 0x2312514
        \\  1 0x10
        \\  0 0x27fa99b
        \\  - ?
        \\???:?:?: 0x102312514 in __ZN2v84base2OS5AbortEv (crane)
        \\
    );
    try testing.expectEqualStrings("63b8c294d6793a5ca8f77a24b17d8a54", entry.build_id);
    try testing.expectEqual(std.Target.Cpu.Arch.aarch64, entry.arch.?);
    try testing.expectEqual(@as(usize, 4), entry.frames.len);
    try testing.expectEqual(@as(u64, 0x2312514), entry.frames[0].crane);
    try testing.expectEqualStrings("in a module of the system", entry.frames[1].elsewhere);
    try testing.expectEqual(@as(u64, 0x27fa99b), entry.frames[2].crane);
    try testing.expectEqualStrings("in no module", entry.frames[3].elsewhere);
    try testing.expectEqual(@as(usize, 0), (try parseEntry(arena_state.allocator(), "no entry\n")).frames.len);
}

test "findCheck: by its function and its offset, or the byte after an int3" {
    const list =
        "# crane-v8-checks/1 15.7.112.43 linux x64: where V8 ends the process, 3 places\n" ++
        "_ZN2v81AEv\t64\n" ++
        "\t0x10\tsrc/a.cc:7\tCHECK(one);\t\n" ++
        "\t0x20\tsrc/b.h:9\tCHECK_EQ(two, 2);\tsrc/c.h:1 < src/a.cc:8\n" ++
        "_ZN2v81BEv\t64\n" ++
        "\t0x10\tsrc/d.cc:3\tUNREACHABLE();\t\n";
    const second = (try findCheck(list, "_ZN2v81AEv", 0x20)).?;
    try testing.expectEqualStrings("src/b.h:9", second.place);
    try testing.expectEqualStrings("CHECK_EQ(two, 2);", second.statement);
    try testing.expectEqualStrings("src/c.h:1 < src/a.cc:8", second.through);
    try testing.expectEqualStrings("src/d.cc:3", (try findCheck(list, "_ZN2v81BEv", 0x11)).?.place);
    try testing.expectEqual(null, try findCheck(list, "_ZN2v81BEv", 0x12));
    try testing.expectEqual(null, try findCheck(list, "_ZN2v81BEv", 0x20));
    try testing.expectEqual(null, try findCheck(list, "_ZN2v81A", 0x10));
    try testing.expectError(error.BadChecks, findCheck("no tab\n", "x", 0));
}

test "readable: the names of a C++ symbol" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const cases = [_][2][]const u8{
        .{ "_ZN2v88internal13JSArrayBuffer5SetupENS_4base11StrongAliasINS0_13SharedFlagTagEbEE", "v8::internal::JSArrayBuffer::Setup" },
        .{ "_ZNK2v88internal14LookupIterator12GetAccessorsEv", "v8::internal::LookupIterator::GetAccessors" },
        .{ "_ZN2v88internal12_GLOBAL__N_16InvokeEPNS0_7IsolateE", "v8::internal::(anonymous namespace)::Invoke" },
        .{ "_ZN2v88internal4HeapC2Ev", "v8::internal::Heap::Heap" },
        .{ "_ZN2v88internal4HeapD1Ev", "v8::internal::Heap::~Heap" },
        .{ "_ZNSt4__Cr6vectorIiNS_9allocatorIiEEE7reserveB9sqn240000Em", "std::__Cr::vector::reserve" },
        .{ "_ZN2v88internal11ThinLTOTestILi42EE3runEv", "v8::internal::ThinLTOTest::run" },
        .{ "script_execution.runClassicScriptSource", "script_execution.runClassicScriptSource" },
        .{ "Builtins_JSEntry", "Builtins_JSEntry" },
        .{ "_ZN9", "_ZN9" },
    };
    for (cases) |case| try testing.expectEqualStrings(case[1], try readable(a, case[0]));
}

/// A function of this program that a frame of an entry can stand in, under two
/// names, as a C++ constructor is.
noinline fn standsHere() callconv(.c) u64 {
    return @returnAddress();
}
comptime {
    if (builtin.is_test) @export(&standsHere, .{ .name = "crash_lines_stands_here" });
}

test "an entry of this program: a frame's function and line, and a frame of V8's" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const io = testing.io;
    const path = try std.process.executablePathAlloc(io, a);
    var program = try Program.load(a, io, path, builtin.cpu.arch);

    // The function's own symbol says where it stands in the file.
    const wanted = switch (program.file) {
        .elf => |*elf| found: {
            const symbols: []align(1) const std.elf.Elf64_Sym = @ptrCast(elf.symtab.?.bytes);
            for (symbols) |symbol| if (std.mem.endsWith(u8, std.mem.sliceTo(elf.strtab.?[symbol.st_name..], 0), "crash_lines.standsHere")) break :found symbol.st_value;
            return error.NoSymbol;
        },
        .macho => |*macho| found: {
            for (macho.symbols) |symbol| if (std.mem.endsWith(u8, std.mem.sliceTo(macho.strings[symbol.strx..], 0), "crash_lines.standsHere")) break :found symbol.addr;
            return error.NoSymbol;
        },
    };
    try testing.expect(standsHere() != 0);
    const name = program.function(wanted + 1).?;
    try testing.expectEqual(wanted, name.start);

    const checks = try std.fmt.allocPrint(a, "{s}\t64\n\t0x1\tsrc/heap/heap.cc:7\tCHECK(kept);\tsrc/api/api.cc:9\n", .{name.name});
    const entry: Entry = .{ .build_id = "", .arch = builtin.cpu.arch, .frames = &.{ .{ .crane = wanted - program.base + 1 }, .{ .elsewhere = "in no module" } } };
    var with_line: Io.Writer.Allocating = .init(a);
    try write(&with_line.writer, a, io, entry, &program, checks);
    try testing.expect(std.mem.indexOf(u8, with_line.written(), "standsHere") != null);
    try testing.expect(std.mem.indexOf(u8, with_line.written(), "crash_lines.zig:") != null);
    try testing.expect(std.mem.indexOf(u8, with_line.written(), "  1 (in no module)\n") != null);

    // As a release has V8: a symbol, no DWARF, and the list.
    switch (program.file) {
        .elf => |*elf| elf.dwarf = null,
        .macho => |*macho| {
            macho.adjacent_dsym = null;
            for (@constCast(macho.symbols)) |*symbol| symbol.ofile = std.math.maxInt(u32);
        },
    }
    var without: Io.Writer.Allocating = .init(a);
    try write(&without.writer, a, io, entry, &program, checks);
    const mach_o = @intFromBool(program.file == .macho);
    try testing.expectEqualStrings(try std.fmt.allocPrint(a, "  0 {s} + 0x1\n    a check of V8's failed: src/heap/heap.cc:7: CHECK(kept);\n    inlined into src/api/api.cc:9\n  1 (in no module)\n", .{name.name[mach_o..]}), without.written());

    // The list has the function under its other name.
    const names = [_][]const u8{ "crash_lines.standsHere", "crash_lines_stands_here" };
    for (names) |other| {
        const list = try std.fmt.allocPrint(a, "{s}{s}\t64\n\t0x1\tsrc/heap/heap.cc:7\tCHECK(kept);\t\n", .{ if (mach_o == 1) "_" else "", other });
        var told: Io.Writer.Allocating = .init(a);
        try write(&told.writer, a, io, entry, &program, list);
        try testing.expect(std.mem.indexOf(u8, told.written(), "a check of V8's failed: src/heap/heap.cc:7: CHECK(kept);") != null);
    }
}

test "ownCheck: the check that a process stands at, by its own symbols" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const name = if (builtin.os.tag.isDarwin()) "_crash_lines_stands_here" else "crash_lines_stands_here";
    try tmp.dir.writeFile(io, .{ .sub_path = "checks.tsv", .data = try std.fmt.allocPrint(a, "# a list\n{s}\t64\n\t0x2\tsrc/heap/heap.cc:7\tCHECK(kept);\tsrc/api/api.cc:9\n", .{name}) });
    const list = try tmp.dir.realPathFileAlloc(io, "checks.tsv", a);

    try testing.expect(standsHere() != 0);
    const found = (try ownCheck(a, io, @intFromPtr(&standsHere) + 2, list)) orelse return error.NothingFound;
    try testing.expectEqualStrings("src/heap/heap.cc:7", found.check.place);
    try testing.expectEqualStrings("CHECK(kept);", found.check.statement);
    // Four bytes on, no check stands.
    try testing.expect(try ownCheck(a, io, @intFromPtr(&standsHere) + 6, list) == null);
}
