//! The counted profile's whole way with the pinned toolchain (GitHub #790;
//! tools/release/counted_profile.zig): build.zig makes the program that counts
//! itself from counted_program.zig, runs it, makes the profile of its counters
//! and the program that is optimized with that - as it makes the release's.
//! The tool's own tests hold it to files that they write; these hold it to what
//! LLVM writes and reads.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const fixtures = @import("release_fixtures");
const symbols = @import("object_symbols.zig");

/// Paths of files that build.zig made. "": this build's target has no program
/// that is optimized as one at its link, or runs elsewhere.
const profile = fixtures.counted_profile;
const report = fixtures.counted_report;
const edited_report = fixtures.counted_edited_report;
const program = fixtures.counted_program;

/// Where a program's file has the section `name`: its first address, and the
/// first behind it. Null: it has none.
fn sectionOf(file: []const u8, name: []const u8) !?[2]u64 {
    const head = std.mem.bytesToValue(std.elf.Elf64_Ehdr, file[0..@sizeOf(std.elf.Elf64_Ehdr)]);
    const sections = std.mem.bytesAsSlice(std.elf.Elf64_Shdr, file[head.e_shoff..][0 .. @as(usize, head.e_shnum) * @sizeOf(std.elf.Elf64_Shdr)]);
    const names = file[sections[head.e_shstrndx].sh_offset..];
    for (sections) |section| {
        if (std.mem.eql(u8, std.mem.sliceTo(names[section.sh_name..], 0), name)) return .{ section.sh_addr, section.sh_addr + section.sh_size };
    }
    return null;
}

const Section = struct { name: []const u8, bytes: []const u8 };

/// What an ELF program's file has in each of its sections.
fn sectionsOf(arena: std.mem.Allocator, file: []const u8) ![]const Section {
    const head = std.mem.bytesToValue(std.elf.Elf64_Ehdr, file[0..@sizeOf(std.elf.Elf64_Ehdr)]);
    const table = std.mem.bytesAsSlice(std.elf.Elf64_Shdr, file[head.e_shoff..][0 .. @as(usize, head.e_shnum) * @sizeOf(std.elf.Elf64_Shdr)]);
    const sections = try arena.alloc(Section, table.len);
    for (table, sections) |of, *section| section.* = .{
        .name = std.mem.sliceTo(file[table[head.e_shstrndx].sh_offset + of.sh_name ..], 0),
        .bytes = if (of.sh_type == std.elf.SHT_NOBITS) "" else file[of.sh_offset..][0..of.sh_size],
    };
    return sections;
}

/// The address of the function `name` in a program's file; null: it has none.
fn functionIn(file: []const u8, name: []const u8) !?u64 {
    const head = std.mem.bytesToValue(std.elf.Elf64_Ehdr, file[0..@sizeOf(std.elf.Elf64_Ehdr)]);
    const sections = std.mem.bytesAsSlice(std.elf.Elf64_Shdr, file[head.e_shoff..][0 .. @as(usize, head.e_shnum) * @sizeOf(std.elf.Elf64_Shdr)]);
    for (sections) |section| {
        if (section.sh_type != std.elf.SHT_SYMTAB) continue;
        const names = file[sections[section.sh_link].sh_offset..];
        for (std.mem.bytesAsSlice(std.elf.Elf64_Sym, file[section.sh_offset..][0..section.sh_size])) |symbol| {
            if (symbol.st_type() == std.elf.STT_FUNC and std.mem.eql(u8, std.mem.sliceTo(names[symbol.st_name..], 0), name)) return symbol.st_value;
        }
    }
    return null;
}

/// Whether a program's file, of Linux or of macOS, has the function `name`.
fn hasFunction(file: []const u8, name: []const u8) !bool {
    const macho = std.macho;
    if (std.mem.readInt(u32, file[0..4], .little) != macho.MH_MAGIC_64) return try functionIn(file, name) != null;
    const head = std.mem.bytesToValue(macho.mach_header_64, file[0..@sizeOf(macho.mach_header_64)]);
    var at: usize = @sizeOf(macho.mach_header_64);
    for (0..head.ncmds) |_| {
        const command = std.mem.bytesToValue(macho.load_command, file[at..][0..@sizeOf(macho.load_command)]);
        if (command.cmd == .SYMTAB) {
            const table = std.mem.bytesToValue(macho.symtab_command, file[at..][0..@sizeOf(macho.symtab_command)]);
            // C's underscore stands before each.
            var names = std.mem.splitScalar(u8, file[table.stroff..][0..table.strsize], 0);
            while (names.next()) |each| if (std.mem.cutPrefix(u8, each, "_")) |own| if (std.mem.eql(u8, own, name)) return true;
        }
        at += command.cmdsize;
    }
    return false;
}

fn functionAt(file: []const u8, name: []const u8) !u64 {
    return try functionIn(file, name) orelse {
        std.debug.print("the program has no function {s}\n", .{name});
        return error.NoSuchFunction;
    };
}

fn read(arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    if (path.len == 0) return error.SkipZigTest;
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .limited(16 << 20));
}

/// The counts of the function `name` in a profile's text.
fn countsOf(arena: std.mem.Allocator, text: []const u8, name: []const u8) ![]const u64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var parts = std.mem.splitScalar(u8, line, '\t');
        if (!std.mem.eql(u8, parts.first(), name)) continue;
        _ = parts.next();
        _ = parts.next();
        var counts: std.ArrayList(u64) = .empty;
        var each = std.mem.splitScalar(u8, parts.next().?, ' ');
        while (each.next()) |count| try counts.append(arena, try std.fmt.parseInt(u64, count, 10));
        return counts.items;
    }
    return error.NotInTheProfile;
}

test "what the tool has read of a program and its profile is given back before the linker starts (GitHub #2039)" {
    const io = testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const here = try tmp.dir.realPathFileAlloc(io, ".", arena);
    // As a profile of a release is, and ten times as long: 20 MB of text.
    const functions = 200_000;
    var text: std.Io.Writer.Allocating = .init(arena);
    try text.writer.print("crane counted profile 1\ntarget: x86_64-linux\ncommit: 0\nfunctions: {d}\n", .{functions});
    for (0..functions) |n| try text.writer.print("module.Structure.a_function_with_a_name_like_most_{d}\t1/1\t{x}\t1 2 3 4 5 6 7 8\n", .{ n, n });
    try tmp.dir.writeFile(io, .{ .sub_path = "profile", .data = text.written() });
    // The linker of this test asks the system what the process that started it holds.
    const ran = try std.process.run(arena, io, .{ .argv = &.{
        fixtures.counted_profile_tool,                                   "optimize",
        try std.fmt.allocPrint(arena, "--profile={s}/profile", .{here}), try std.fmt.allocPrint(arena, "--indexed={s}/indexed", .{here}),
        try std.fmt.allocPrint(arena, "--report={s}/report", .{here}),   "--least=90",
        "--",                                                            "/bin/sh",
        "-c",                                                            "ps -o rss= -p $PPID > \"$0\"",
        try std.fmt.allocPrint(arena, "{s}/held", .{here}),
    } });
    errdefer std.debug.print("{s}\n", .{ran.stderr});
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, ran.term);
    const held = try std.fmt.parseInt(usize, std.mem.trim(u8, try tmp.dir.readFileAlloc(io, "held", arena, .limited(64)), " \n"), 10);
    errdefer std.debug.print("the tool holds {d} KB while the linker works\n", .{held});
    try testing.expect(held < 16 << 10);
    // And its report is of the whole profile all the same.
    try testing.expect(std.mem.indexOf(u8, try tmp.dir.readFileAlloc(io, "report", arena, .limited(1 << 20)), "0 of 200000 functions") != null);
}

/// Stands for LLVM. It writes into the directory that it is given how many processors it may run on: as it
/// begins, and when it holds a lot, as often as that is one still.
const tells_processors =
    \\nproc > "$0/processors"
    \\exec awk -v told="$0/processors" 'BEGIN {
    \\  while (length(held) < 100000000) held = held "................................" held
    \\  for (n = 1; n == 1 && asked < 5000; asked++) { "nproc" | getline n; close("nproc") }
    \\  print n >> told
    \\}'
;

test "LLVM begins with one processor over a release as a whole, and has the others when it works (GitHub #2039)" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const io = testing.io;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const all = (try std.process.run(arena, io, .{ .argv = &.{"nproc"} })).stdout;
    if (std.mem.eql(u8, all, "1\n")) return error.SkipZigTest;
    for ([_][]const []const u8{
        &.{ fixtures.counted_profile_tool, "optimize" },
        &.{ fixtures.llvm_parts_tool, "optimized", "--copied=names", "--sum=sum", "--in=.", "--part=part0.bc", "--out=whole.bc" },
    }) |tool| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const here = try tmp.dir.realPathFileAlloc(io, ".", arena);
        const ran = try std.process.run(arena, io, .{ .argv = try std.mem.concat(arena, []const u8, &.{ tool, &.{ "--", "/bin/sh", "-c", tells_processors, here } }) });
        errdefer std.debug.print("{s}: {s}\n", .{ tool[1], ran.stderr });
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, ran.term);
        try testing.expectEqualStrings(try std.mem.concat(arena, u8, &.{ "1\n", all }), try tmp.dir.readFileAlloc(io, "processors", arena, .limited(64)));
    }
}

test "a profile says how often each block of a program ran" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const text = try read(arena, profile);
    try testing.expect(std.mem.startsWith(u8, text, "crane counted profile 1\n"));
    // The loop's body ran 1,000 times for each time that the function did, and
    // what is seldom twice: a profile keeps the shares, not the numbers. The
    // refused index is there with a count of nought.
    const counts = try countsOf(arena, text, "counted_program.sumOf");
    const most: f64 = @floatFromInt(std.mem.max(u64, counts));
    var least: f64 = most;
    for (counts) |count| {
        if (count > 0) least = @min(least, @as(f64, @floatFromInt(count)));
    }
    try testing.expectApproxEqRel(1000, most / least, 0.01);
    const seldom = try countsOf(arena, text, "counted_program.seldom");
    try testing.expectApproxEqRel(500, most / @as(f64, @floatFromInt(std.mem.max(u64, seldom))), 0.01);
}

test "a profile says which of the compiler's functions run, by which a release is divided (GitHub #2039)" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const text = try read(arena, profile);
    const at = std.mem.indexOf(u8, text, "\nwhat runs: ") orelse return error.NoSuchList;
    var lines = std.mem.splitScalar(u8, text[at + 1 ..], '\n');
    const said = try std.fmt.parseInt(usize, lines.first()["what runs: ".len..], 10);
    var names: std.StringHashMapUnmanaged(void) = .empty;
    for (0..said) |_| try names.put(arena, lines.next() orelse return error.TooFew, {});
    try testing.expectEqual(said, names.count());
    // And of all that the compiler had a sum of eight digits.
    const sums = std.mem.cutPrefix(u8, lines.next() orelse "", "of functions: ") orelse return error.NoSums;
    try testing.expect(sums.len % 8 == 0 and sums.len / 8 > said);
    // The loop that did nearly everything, and what was copied into one that ran. What no run asks
    // for is not there. Two of the same code are both there: with the counts of both under the name of
    // one, the other would be put with what never runs.
    for ([_][]const u8{ "counted_program.sumOf", "counted_program.mix", "counted_program.unasked", "counted_program.oneTwin", "counted_program.otherTwin" }, [_]bool{ true, true, false, true, true }) |name, runs| {
        testing.expectEqual(runs, names.contains(name)) catch |err| {
            std.debug.print("{s} in\n{s}", .{ name, text[at + 1 ..] });
            return err;
        };
    }
}

test "the program that is optimized with its own profile has all of it, and an edited one says what is gone" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // All but what is so seldom that the list of what runs lacks it, and that is optimized without.
    const own = try read(arena, report);
    testing.expect(try std.fmt.parseFloat(f64, own[0..std.mem.indexOfScalar(u8, own, ' ').?]) >= 99.5) catch |err| {
        std.debug.print("{s}", .{own});
        return err;
    };
    // The loop that did nearly everything is another one now.
    const after = try read(arena, edited_report);
    const percent = try std.fmt.parseFloat(f64, after[0..std.mem.indexOfScalar(u8, after, ' ').?]);
    // And says so by the bar that the build gives the tool (tools/counted_bar.zig; GitHub #1703).
    testing.expect(std.mem.indexOf(u8, after, "\nTOO OLD: less than 90 percent.") != null) catch |err| {
        std.debug.print("{s}", .{after});
        return err;
    };
    testing.expect(percent < 10) catch |err| {
        std.debug.print("{s}", .{after});
        return err;
    };
}

test "a program that is optimized with a profile computes what it did, and its checks still end it" {
    if (program.len == 0) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const right = try std.process.run(arena, testing.io, .{ .argv = &.{program} });
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, right.term);
    // 2,000 rounds of 0 + 1 + ... + 999, and twice each even round's number.
    try testing.expectEqualStrings("1000998000\n", right.stdout);
    const refused = try std.process.run(arena, testing.io, .{ .argv = &.{ program, "refuse" } });
    try testing.expect(refused.term == .signal);
    try testing.expectEqualStrings("", refused.stdout);
    try testing.expect(std.mem.indexOf(u8, refused.stderr, "index out of bounds: index 1000, len 1000") != null);
}

test "a program that is optimized as one has the system's memcpy, and none of its own" {
    // Zig's are compiled for the target's oldest processor; the system's C library chooses for the one that it runs on (GitHub #1220).
    if (program.len == 0) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const file = try std.Io.Dir.cwd().readFileAllocOptions(testing.io, program, arena, .limited(16 << 20), .@"8", null);
    // The reader reads: the function that the program has under a name of its own.
    try testing.expectEqualStrings("counted_step ", try symbols.definedIn(arena, file, &.{ "counted_step", "no such function" }));
    try testing.expectEqualStrings("", try symbols.definedIn(arena, file, &.{ "memcpy", "memmove", "memset", "memcmp", "bcmp", "strlen" }));
}

test "of a table that is installed at the start a program has only whether it was" {
    // What reads it has the table's functions and numbers themselves, whatever stands next to them.
    if (program.len == 0) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const file = try std.Io.Dir.cwd().readFileAllocOptions(testing.io, program, arena, .limited(16 << 20), .@"8", null);
    try testing.expectEqualStrings("counted_program.weighed ", try symbols.definedIn(arena, file, &.{ "counted_program.weighed", "counted_program.steps" }));
}

test "the machine code that a process makes of each part of a program is the linker's own of the whole (GitHub #2039)" {
    // Of a Mac's program the linker makes one part, and it is divided otherwise (kit_build.zig `linkTimeParts`).
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const apart = try read(arena, fixtures.counted_apart);
    const linker = try read(arena, fixtures.counted_by_linker);
    if (std.mem.eql(u8, apart, linker)) return;
    std.debug.print("{s}, whose machine code was made in parts, is not\n{s}. They differ in", .{ fixtures.counted_apart, fixtures.counted_by_linker });
    const theirs = try sectionsOf(arena, linker);
    for (try sectionsOf(arena, apart), 0..) |section, i| {
        if (i >= theirs.len or !std.mem.eql(u8, section.name, theirs[i].name) or !std.mem.eql(u8, section.bytes, theirs[i].bytes)) std.debug.print(" {s}", .{section.name});
    }
    std.debug.print("\n", .{});
    return error.NotTheSameProgram;
}

test "a library's C code calls a function that the program hides, and hands over its arguments as it knows them" {
    if (program.len == 0) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const ran = try std.process.run(arena, testing.io, .{ .argv = &.{ program, "library" } });
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, ran.term);
    var sum: u64 = 0;
    for (0..1000) |i| sum += i * (i % 3);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{d} 999\n", .{sum}), ran.stdout);
}

test "a library for a C program is made in parts by what runs, and the program is as with the whole one (GitHub #2671)" {
    if (program.len == 0) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var said: [2][]const u8 = undefined;
    var names: [2][]const u8 = undefined;
    for ([_][]const u8{ fixtures.counted_embedder, fixtures.counted_embedder_of_parts }, &said, &names) |path, *text, *seen| {
        const ran = try std.process.run(arena, testing.io, .{ .argv = &.{path} });
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, ran.term);
        text.* = ran.stdout;
        // What the program has for others: of the library what it exports, whatever one part has of another's.
        const file = try std.Io.Dir.cwd().readFileAllocOptions(testing.io, path, arena, .limited(16 << 20), .@"8", null);
        seen.* = try symbols.plainOf(arena, file);
        try testing.expectEqualStrings("counted_asked counted_sum counted_unasked ", try symbols.definedIn(arena, file, &.{ "counted_asked", "counted_sum", "counted_unasked" }));
    }
    try testing.expectEqualStrings(said[0], said[1]);
    try testing.expect(std.mem.endsWith(u8, said[1], " 2\n"));
    try testing.expectEqualStrings(names[0], names[1]);
    // What runs in three pieces, and three parts that do not.
    try testing.expectEqual(@as(usize, 6), try objectsIn(try read(arena, fixtures.counted_embedded)));
}

/// How many objects a library's archive has in it.
fn objectsIn(archive: []const u8) !usize {
    var at: usize = "!<arch>\n".len;
    var count: usize = 0;
    while (at + 60 <= archive.len) {
        const size = try std.fmt.parseInt(usize, std.mem.trim(u8, archive[at + 48 ..][0..10], " "), 10);
        var member = archive[at + 60 ..][0..size];
        // A longer name stands before the member, and says its own length.
        if (std.mem.cutPrefix(u8, archive[at..][0..16], "#1/")) |length| member = member[try std.fmt.parseInt(usize, std.mem.trim(u8, length, " "), 10)..];
        for ([_][]const u8{ std.elf.MAGIC, "\xcf\xfa\xed\xfe" }) |magic| count += @intFromBool(std.mem.startsWith(u8, member, magic));
        at += 60 + size + (size & 1);
    }
    return count;
}

test "what a program runs until it rests stands in front, then what it runs with a page (GitHub #1704)" {
    // A Mac's program is laid out by another linker.
    if (program.len == 0 or @import("builtin").os.tag != .linux) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, program, state.allocator(), .limited(64 << 20));
    const start = try sectionOf(file, ".text.start") orelse return error.NothingStandsInFront;
    // The one page of this program is all of them.
    const most = try sectionOf(file, ".text.most") orelse return error.NoPageStandsBehindIt;
    const rest = (try sectionOf(file, ".text")).?;
    try testing.expect(start[1] <= most[0] and most[1] <= rest[0]);
    // It sums until it rests, and calls its library with a page alone.
    const sum = try functionAt(file, "counted_program.sumOf");
    try testing.expect(start[0] <= sum and sum < start[1]);
    const step = try functionAt(file, "counted_step");
    try testing.expect(most[0] <= step and step < most[1]);
    // The C function that it calls there is a library's, and goes with it,
    // without the others of its file.
    const library = try functionAt(file, "counted_library");
    try testing.expect(most[0] <= library and library < most[1]);
    const other = try functionAt(file, "counted_library_unasked");
    try testing.expect(rest[0] <= other and other < rest[1]);
    // What the compiler brings itself, and where the program begins.
    for ([_][]const u8{ "__udivti3", "_start" }) |name| {
        errdefer std.debug.print("{s} does not stand in front\n", .{name});
        const at = try functionAt(file, name);
        try testing.expect(start[0] <= at and at < start[1]);
    }
    // What no run called stays where the linker puts it.
    const unasked = try functionAt(file, "counted_program.unasked");
    try testing.expect(rest[0] <= unasked and unasked < rest[1]);
}

test "what nothing in a program calls of a C library is not in the program" {
    // In a Mac's program every function is a piece of its own without a word.
    if (program.len == 0 or @import("builtin").os.tag != .linux) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, program, state.allocator(), .limited(64 << 20));
    try testing.expect(try functionIn(file, "counted_library_unasked") != null);
    try testing.expectEqual(null, try functionIn(file, "counted_library_uncalled"));
}

test "a function that is inline for its speed alone is in each of its callers, where the optimizer would leave it out" {
    if (program.len == 0) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, program, state.allocator(), .limited(64 << 20));
    try testing.expect(try hasFunction(file, "counted_program.unasked"));
    try testing.expect(!try hasFunction(file, "counted_program.mix"));
}

test "a check that fails in such a copy names its own line" {
    if (program.len == 0) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const refused = try std.process.run(arena, testing.io, .{ .argv = &.{ program, "mix" } });
    try testing.expect(refused.term == .signal);
    try testing.expect(std.mem.indexOf(u8, refused.stderr, "index out of bounds: index 1000, len 1000") != null);
    const source = @embedFile("counted_program.zig");
    const line = 1 + std.mem.countScalar(u8, source[0..std.mem.indexOf(u8, source, "// the check that `mix` fails").?], '\n');
    testing.expect(std.mem.indexOf(u8, refused.stderr, try std.fmt.allocPrint(arena, "counted_program.zig:{d}:", .{line})) != null) catch |err| {
        std.debug.print("line {d} is not in\n{s}\n", .{ line, refused.stderr });
        return err;
    };
}
