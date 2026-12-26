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
//! it was inlined into (scripts/build-v8.sh, "THE CHECKS") - and the
//! symbols package carries that list as `v8-checks.tsv`: a failed check is
//! answered with its line.
//!
//! A program built with -Dstrip-programs has no names to ask for. The same commit
//! built without that option has the same machine code, and answers for it:
//! `-- <that build> --crashed=<the program that crashed> [<entry>]`. The two are
//! compared first, byte for byte of their code (`sameCode`).

const std = @import("std");
const builtin = @import("builtin");
const crash_symbols = @import("crash_symbols.zig");
const engine_checks = @import("engine_checks.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const checks_name = engine_checks.checks_name;
const Program = engine_checks.Program;
const findCheck = engine_checks.findCheck;
const readable = engine_checks.readable;
const ownCheck = engine_checks.ownCheck;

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
/// (tools/crash_handler.zig `writeModuleSections` writes it). Or the trace of a
/// program that keeps std's, as the WPT runners and gc_bench do: its frames are
/// addresses in memory, and a line before them says where the program was loaded
/// (`writeLoadedAt`).
pub fn parseEntry(arena: Allocator, text: []const u8) !Entry {
    var entry: Entry = .{ .build_id = "", .arch = null, .frames = &.{} };
    var frames: std.ArrayList(Entry.Frame) = .empty;
    var crane_image: ?[]const u8 = null;
    var loaded_at: ?u64 = null;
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
            .none => {
                // Program: <elf|macho> <arch> <build ID> loaded at 0x<start>
                if (std.mem.eql(u8, index, "Program:") and std.mem.indexOf(u8, line, " loaded at 0x") != null) {
                    if (loaded_at != null) break; // Another crash.
                    _ = words.next();
                    entry.arch = std.meta.stringToEnum(std.Target.Cpu.Arch, words.next() orelse return error.BadImage);
                    const build_id = words.next() orelse return error.BadImage;
                    if (!std.mem.eql(u8, build_id, "-")) entry.build_id = build_id;
                    loaded_at = std.fmt.parseInt(u64, line[std.mem.lastIndexOf(u8, line, "0x").? + 2 ..], 16) catch return error.BadImage;
                    continue;
                }
                // <file>:<line>:<column>: 0x<address> in <function> (<unit>)
                const start = loaded_at orelse continue;
                const at = std.mem.indexOf(u8, line, ": 0x") orelse continue;
                const end = std.mem.indexOfPos(u8, line, at, " in ") orelse continue;
                const address = std.fmt.parseInt(u64, line[at + 4 .. end], 16) catch continue;
                try frames.append(arena, if (address < start) .{ .elsewhere = "in no module" } else .{ .crane = address - start });
            },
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

/// `program` with its DWARF open, for `lineOf`.
fn openLines(program: *Program, arena: Allocator) !void {
    const elf = switch (program.file) {
        .elf => |*elf| elf,
        .macho => return,
    };
    const dwarf = if (elf.dwarf) |*dwarf| dwarf else return;
    dwarf.open(arena, elf.endian) catch |err| switch (err) {
        // The units of a program that was optimized as one refer to each other.
        error.InvalidDebugInfo => try crash_symbols.scan(dwarf, arena, elf.endian),
        else => |e| return e,
    };
}

/// The function and the line by the DWARF, null where it says nothing.
fn lineOf(program: *Program, arena: Allocator, io: Io, address: u64) ?std.debug.Symbol {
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
        if (lineOf(program, arena, io, address)) |symbol| {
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

/// The code of a program: where it is loaded and its bytes, the segments (ELF) or the
/// section (Mach-O) that a processor may run.
const Code = struct { address: u64, bytes: []const u8 };

fn codeOf(arena: Allocator, program: *const Program) ![]const Code {
    var code: std.ArrayList(Code) = .empty;
    switch (program.file) {
        .elf => |*elf| {
            var reader: Io.Reader = .fixed(elf.mapped_file);
            const header = try std.elf.Header.read(&reader);
            var segments = header.iterateProgramHeadersBuffer(elf.mapped_file);
            while (try segments.next()) |segment| {
                if (segment.type != .LOAD or !segment.flags.X) continue;
                if (segment.offset + segment.filesz > elf.mapped_file.len) return error.UnsupportedProgram;
                try code.append(arena, .{ .address = segment.vaddr, .bytes = elf.mapped_file[segment.offset..][0..segment.filesz] });
            }
        },
        .macho => |*macho| {
            const file = macho.mapped_memory;
            const header = std.mem.bytesAsValue(std.macho.mach_header_64, file[0..@sizeOf(std.macho.mach_header_64)]).*;
            if (header.magic != std.macho.MH_MAGIC_64) return error.UnsupportedProgram;
            var commands: std.macho.LoadCommandIterator = try .init(&header, file[@sizeOf(std.macho.mach_header_64)..]);
            while (try commands.next()) |command| {
                if (command.hdr.cmd != .SEGMENT_64) continue;
                for (command.getSections()) |section| {
                    if (!std.mem.eql(u8, section.segName(), "__TEXT") or !std.mem.eql(u8, section.sectName(), "__text")) continue;
                    if (section.offset + section.size > file.len) return error.UnsupportedProgram;
                    try code.append(arena, .{ .address = section.addr, .bytes = file[section.offset..][0..section.size] });
                }
            }
        },
    }
    return code.items;
}

/// Whether two programs have the same machine code at the same addresses: then the
/// names and the lines of one are the other's.
pub fn sameCode(arena: Allocator, a: *const Program, b: *const Program) !bool {
    const of_a = try codeOf(arena, a);
    const of_b = try codeOf(arena, b);
    if (of_a.len == 0 or of_a.len != of_b.len) return false;
    for (of_a, of_b) |x, y| if (x.address != y.address or !std.mem.eql(u8, x.bytes, y.bytes)) return false;
    return true;
}

fn usage() noreturn {
    std.debug.print("usage: zig build crash-symbols -- <program> [--checks=<" ++ checks_name ++ ">] [--crashed=<the program that crashed, built with -Dstrip-programs>] [<crash entry>]\n", .{});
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
    var crashed_path: ?[]const u8 = null;
    var args = try init.minimal.args.iterateAllocator(arena);
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.startsWith(u8, arg, "--checks=")) {
            checks_path = arg["--checks=".len..];
        } else if (std.mem.startsWith(u8, arg, "--crashed=")) {
            crashed_path = arg["--crashed=".len..];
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
    try openLines(&program, arena);
    // The program that the entry is of: one without names has them from `program`,
    // whose code is the same.
    const crashed = if (crashed_path) |stripped| try Program.load(arena, io, stripped, entry.arch orelse builtin.cpu.arch) else program;
    if (entry.build_id.len > 0 and crashed.build_id.len > 0 and !std.mem.eql(u8, entry.build_id, crashed.build_id)) {
        std.debug.print("crash-symbols: the entry is of build {s}, {s} is {s}: its names and lines would be another program's\n", .{ entry.build_id, crashed_path orelse path, crashed.build_id });
        if (crashed_path == null) std.debug.print("crash-symbols: for a program made with -Dstrip-programs, name it too: --crashed=<it>\n", .{});
        std.process.exit(1);
    }
    if (crashed_path) |stripped| if (!try sameCode(arena, &program, &crashed)) {
        std.debug.print("crash-symbols: the machine code of {s} is not that of {s}: build the commit that crashed, for the same target and with the same options, only without -Dstrip-programs\n", .{ path, stripped });
        std.process.exit(1);
    };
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

test "parseEntry: a trace of std's, with the line that says where the program was loaded" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const entry = try parseEntry(arena_state.allocator(),
        \\TEST-START | /dom/nodes/a.html
        \\Program: macho aarch64 63b8c294d6793a5ca8f77a24b17d8a54 loaded at 0x102310000
        \\thread 9223 panic: index out of bounds: index 3, len 3
        \\???:?:?: 0x102312514 in ??? (wpt_runner)
        \\???:?:?: 0x1026fa99b in ??? (wpt_runner)
        \\???:?:?: 0x18f2b1d54 in _pthread_start (libsystem_pthread.dylib)
        \\???:?:?: 0x10 in ??? (???)
        \\TEST-END | 0x1 in all
        \\Program: macho aarch64 - loaded at 0x100000000
        \\???:?:?: 0x100000010 in ??? (wpt_runner)
        \\
    );
    try testing.expectEqualStrings("63b8c294d6793a5ca8f77a24b17d8a54", entry.build_id);
    try testing.expectEqual(std.Target.Cpu.Arch.aarch64, entry.arch.?);
    try testing.expectEqual(@as(usize, 4), entry.frames.len);
    try testing.expectEqual(@as(u64, 0x2514), entry.frames[0].crane);
    try testing.expectEqual(@as(u64, 0x3ea99b), entry.frames[1].crane);
    try testing.expectEqual(@as(u64, 0x8cfa1d54), entry.frames[2].crane);
    try testing.expectEqualStrings("in no module", entry.frames[3].elsewhere);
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
    try openLines(&program, a);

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

test "sameCode: a program and a copy of it, and one with another byte in its code" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.process.executablePathAlloc(io, a);
    const program: Program = try .load(a, io, path, builtin.cpu.arch);
    try testing.expect(try sameCode(a, &program, &program));

    // The copy differs behind its code, as a stripped program does, and is the same.
    const whole = try Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 30));
    try tmp.dir.writeFile(io, .{ .sub_path = "longer", .data = try std.mem.concat(a, u8, &.{ whole, "no code" }) });
    const longer: Program = try .load(a, io, try tmp.dir.realPathFileAlloc(io, "longer", a), builtin.cpu.arch);
    try testing.expect(try sameCode(a, &program, &longer));

    // One byte in the middle of its code.
    const code = (try codeOf(a, &program))[0].bytes;
    const mapped: []const u8 = switch (program.file) {
        .elf => |elf| elf.mapped_file,
        .macho => |macho| macho.mapped_memory,
    };
    whole[@intFromPtr(code.ptr) - @intFromPtr(mapped.ptr) + code.len / 2] ^= 1;
    try tmp.dir.writeFile(io, .{ .sub_path = "other", .data = whole });
    const other: Program = try .load(a, io, try tmp.dir.realPathFileAlloc(io, "other", a), builtin.cpu.arch);
    try testing.expect(!try sameCode(a, &program, &other));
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

test "a program whose symbols lie in a file beside it, as a release's do" {
    // Mach-O programs of a release keep theirs (tools/release/main.zig `stripBinary`).
    if (builtin.object_format != .elf) return error.SkipZigTest;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const whole = try Io.Dir.cwd().readFileAlloc(io, try std.process.executablePathAlloc(io, a), a, .limited(1 << 30));
    try tmp.dir.writeFile(io, .{ .sub_path = "program.debug", .data = whole });
    // The same program without its symbol table: that section holds nothing any more.
    const header = std.mem.bytesAsValue(std.elf.Elf64_Ehdr, whole[0..@sizeOf(std.elf.Elf64_Ehdr)]).*;
    const sections: []align(1) std.elf.Elf64_Shdr = @ptrCast(whole[header.e_shoff..][0 .. header.e_shnum * @sizeOf(std.elf.Elf64_Shdr)]);
    for (sections) |*section| if (section.sh_type == std.elf.SHT_SYMTAB) {
        section.sh_type = std.elf.SHT_NOBITS;
    };
    try tmp.dir.writeFile(io, .{ .sub_path = "program", .data = whole });

    var program: Program = try .load(a, io, try tmp.dir.realPathFileAlloc(io, "program", a), builtin.cpu.arch);
    var symbols: Program = try .load(a, io, try std.process.executablePathAlloc(io, a), builtin.cpu.arch);
    const wanted = for (@as([]align(1) const std.elf.Elf64_Sym, @ptrCast(symbols.file.elf.symtab.?.bytes))) |symbol| {
        if (std.mem.endsWith(u8, std.mem.sliceTo(symbols.file.elf.strtab.?[symbol.st_name..], 0), "crash_lines_stands_here")) break symbol.st_value;
    } else return error.NoSymbol;
    const found = program.function(wanted + 1) orelse return error.NothingFound;
    try testing.expectEqual(wanted, found.start);
}
