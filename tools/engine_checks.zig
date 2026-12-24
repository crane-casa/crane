//! Which of the engine's checks ended a process. V8 says nothing where one of
//! its CHECKs fails: it is compiled as Chrome's is (GitHub #51), and the
//! process ends in a trap. The build of its archives lists every such place -
//! the function, the offset in it, the line, what stands there and what it was
//! inlined into (scripts/build-v8-15.7.sh, "THE CHECKS") - and this file finds
//! the one that an address stands at, by the program's own symbols.
//!
//! Three ask: `zig build crash-symbols` for an entry of a crash log
//! (tools/crash_lines.zig), the crash handler for the program it is in
//! (tools/crash_handler.zig, `ownCheck`), and the test runner for a test's process
//! (tests/test_runner/runner.zig, whose build copies this file beside it).

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// The list beside a program, as the symbols package of a release has it.
pub const checks_name = "v8-checks.tsv";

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

    /// The program at `path`, its symbols alone: its DWARF is not opened, which
    /// takes longer than all the rest.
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
        // A release has its symbols with its DWARF in a file beside it
        // (tools/release/main.zig `stripBinary`): std takes the DWARF alone.
        if (elf.symtab == null) beside: {
            const symbols = Io.Dir.cwd().openFile(io, try std.fmt.allocPrint(arena, "{s}.debug", .{path}), .{}) catch break :beside;
            defer symbols.close(io);
            const other = std.debug.ElfFile.load(arena, io, symbols, null, &.{ .debuginfod_client = null, .global_debug = &.{}, .exe_dir = null }) catch break :beside;
            elf.symtab = other.symtab;
            elf.strtab = other.strtab;
        }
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
    pub fn asWritten(program: *const Program, name: []const u8) []const u8 {
        return if (program.file == .macho and std.mem.startsWith(u8, name, "_")) name[1..] else name;
    }
};

/// What a process stood at when one of V8's checks ended it.
pub const Here = struct {
    function: []const u8,
    check: Check,
};

/// The same for the process that asks, of itself: the check whose trap is at
/// `pc`, from the list at `checks_path`. Null when `pc` stands at none.
pub fn ownCheck(arena: Allocator, io: Io, pc: usize, checks_path: []const u8) !?Here {
    const checks = try Io.Dir.cwd().readFileAlloc(io, checks_path, arena, .limited(1 << 28));
    var program: Program = try .load(arena, io, try std.process.executablePathAlloc(io, arena), builtin.cpu.arch);
    const address = pc -% movedBy();
    const function = program.function(address) orelse return null;
    const check = try program.check(checks, function, address - function.start) orelse return null;
    return .{ .function = try readable(arena, program.asWritten(function.name)), .check = check };
}

/// How far from the addresses in its file the loader put this program.
fn movedBy() usize {
    if (comptime builtin.os.tag.isDarwin()) return std.c._dyld_get_image_vmaddr_slide(0);
    const Program1 = struct {
        fn first(info: *std.posix.dl_phdr_info, _: usize, by: *usize) error{Found}!void {
            by.* = info.addr;
            return error.Found;
        }
    };
    var by: usize = 0;
    // The program is the first module that the loader names.
    std.posix.dl_iterate_phdr(&by, error{Found}, Program1.first) catch {};
    return by;
}
