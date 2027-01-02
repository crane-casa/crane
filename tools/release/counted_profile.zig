//! The counted profile of the release (GitHub #790): how often each block of
//! Crane's own code runs while pages do what pages do. The optimizer that makes
//! the release one program at its link (kit_build.zig `optimizeAtLink`) takes
//! it, inlines the calls that matter, and lays blocks and functions out by use.
//!
//! It is made in two builds of one tree. In the first the optimizer puts a
//! counter on each block: the recording program (`zig build recording-crane`).
//! The training pages run in it (tests/profile/README.md), every process of it
//! leaves its counters in a file (counted_runtime.zig), and `record` adds them
//! up. The second build is any release: `optimize` gives the counts to the
//! optimizer, at the place in its passes where the counters stood.
//!
//! A profile names functions, never addresses, and with each the shape of the
//! function that was counted (LLVM's hash of its flow graph). A function whose
//! shape is another one today is compiled as without a profile, and one that no
//! page ran is too: what the profile does not know costs speed, and where too
//! much is unknown the build takes more memory and time (GitHub #1841). It never
//! changes what a program computes, and no check goes with it. Its file and its
//! summary follow LLVM's own writer of them (Apache-2.0 with LLVM Exceptions:
//! THIRD_PARTY_NOTICES.md).
//!
//! In its file stands a second thing that the training pages say, for a program
//! of Linux: which functions run at all, and when. The last link puts those in
//! front (by_use.zig, GitHub #1704).
//!
//!   counted_profile optimize [--profile=<file> --indexed=<out> --report=<out> --least=<percent> | --record=true]
//!                            [--code=<LLVM code>... --functions=<out>] [--library=<file>...] [--beside=<object>...] [--taken=<out>]
//!                            [--format=elf|macho] -- <the linker and its arguments>
//!       the step that optimizes a program at its link. With a profile the counts are handed over,
//!       and the report says how much of the profile the program still has, and that it is to be
//!       recorded again when that is less than --least; for the recording program each block gets
//!       its counter. The names of the program's functions are written. With --taken the linker is
//!       told what those libraries take from the program (taken_symbols.zig), and that file has the
//!       names. A Mach-O program (--format=macho; else it is ELF) is one of which the linker makes
//!       the objects and nothing more (`Unread`). --beside: machine code of the program's own that
//!       is made already, and takes from the rest of the program as a library does
//!   counted_profile finish --object=<file>... --made=<out>... [--beside=<object>...] [--library=<file>...] [--format=elf|macho]
//!                          [--counted=<report> --report=<out>] [--profile=<file> --functions=<names> --arranged=<out>...]
//!       reads the machine code of such a program before its last link, and writes it again: no
//!       object may show the last link a function of the program's own under a name of a library's.
//!       With --arranged, one for each --library and in their order, the functions that the profile
//!       lists by their use are marked for the last link, in the objects and in a copy of each
//!       library. What it says of that stands in the report behind what the optimizer said
//!   counted_profile check <report> [--warn=true]
//!       says the report: exit 1 when there is no profile or it is to be
//!       recorded again, with --warn 0
//!   counted_profile record --program=<recording program> --functions=<names>
//!                          --target=<name> --commit=<sha> --out=<file> --work=<directory>
//!                          --pages=<tests/profile> --wpt=<tests/wpt> --fw-matrix=<tool>
//!                          --frameworks-dir=<directory> [--at-once=<n>]
//!       the training pages (training.zig) run in the recording program, and
//!       what they counted as a profile; on Linux with the list of what runs
//!       when
//!   counted_profile merge --program=<recording program> --functions=<names> [--made-of=<index> --names=<sums>] [--divided-by=<profile>]
//!                         --target=<name> --commit=<sha> --out=<file>
//!                         [--lists=<directory>] <directory>[:<weight>]...
//!       the profile of the counters that the recording program's processes left
//!       in those directories: each directory counts by its weight, and in it
//!       each process for as much as any other. With --lists the list too, of
//!       the names that `lists` wrote
//!   counted_profile lists --program=<program> --pages=<tests/profile> --work=<directory> [--at-once=<n>]
//!       the runs that the list is made from (training.zig), alone: the names of
//!       what ran in each, a file for each run in <work>/calls. Linux
//!   counted_profile relist --profile=<file> --functions=<names> --lists=<directory> --out=<file>
//!       the profile's counts with the list of those runs: for an engine whose
//!       functions are others, while Crane's own are as they were counted
//!   counted_profile calls --program=<program> --out=<names> [--quiet-ms=<n>] [--at-most-ms=<n>] -- <argument>...
//!       runs a program until it rests or ends, and writes the names of the
//!       functions that ran, by their first calls (first_calls.zig; Linux). Its
//!       exit code is the program's, 0 for one that was at rest
//!
//! LLVM's formats are read and written here, not by its tools: neither the
//! toolchain nor a release host has them. The ones that are used are the text
//! of the two sections that instrumentation leaves in a program
//! (llvm/include/llvm/ProfileData/InstrProfData.inc) and the indexed profile
//! that the optimizer opens (llvm/include/llvm/ProfileData/InstrProf.h
//! `IndexedInstrProf`), as LLVM 22 has them; the tests hold both to a program
//! that the pinned toolchain makes.

const std = @import("std");
const counted_bar = @import("counted_bar");
const one_processor = @import("one_processor");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const taken_symbols = @import("taken_symbols.zig");
const what_runs = @import("what_runs");
const by_use = @import("by_use.zig");
const first_calls = @import("first_calls.zig");
const training = @import("training.zig");
const BitcodeReader = std.zig.llvm.BitcodeReader;

// ----------------------------------------------------------------------------
// The names of a program's functions.

/// Every kind of name that Zig ends in a number of its own. The number changes
/// with any edit that comes before it in the program.
const numbered = [_][]const u8{ "__anon_", "__struct_", "__func_", "__enum_", "__union_", "__opaque_" };

/// `name` with each of those numbers taken out; `name` itself when it has none.
pub fn withoutNumbers(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var from: usize = 0;
    var i: usize = 0;
    while (nextNumber(name, i)) |number| {
        try out.appendSlice(arena, name[from..number.at]);
        from = number.end;
        i = number.end;
    }
    if (from == 0) return name;
    try out.appendSlice(arena, name[from..]);
    return out.items;
}

const Number = struct { at: usize, end: usize };

/// The first of Zig's numbers in `name` from `start` on: its digits' place.
fn nextNumber(name: []const u8, start: usize) ?Number {
    var i = start;
    while (std.mem.indexOfPos(u8, name, i, "__")) |at| {
        i = at + 2;
        for (numbered) |kind| {
            if (!std.mem.startsWith(u8, name[at..], kind)) continue;
            const digits = at + kind.len;
            var end = digits;
            while (end < name.len and std.ascii.isDigit(name[end])) end += 1;
            if (end > digits) return .{ .at = digits, .end = end };
            break;
        }
    }
    return null;
}

/// Whether `a` stands before `b` among the functions that have one name but for
/// their numbers: by the first number that differs. Zig numbers in the order in
/// which it meets things, so an edit elsewhere moves the numbers and keeps
/// their order.
fn numberedBefore(_: void, a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (true) {
        const x = nextNumber(a, i) orelse return false;
        const y = nextNumber(b, j) orelse return false;
        const m = std.fmt.parseInt(u64, a[x.at..x.end], 10) catch 0;
        const n = std.fmt.parseInt(u64, b[y.at..y.end], 10) catch 0;
        if (m != n) return m < n;
        i = x.end;
        j = y.end;
    }
}

/// The functions that a program defines, by their names without numbers. Those
/// that share one stand in their numbers' order.
pub const Functions = struct {
    groups: std.StringArrayHashMapUnmanaged(std.ArrayList([]const u8)) = .empty,
    exact: std.StringHashMapUnmanaged(void) = .empty,

    pub fn add(self: *Functions, arena: Allocator, name: []const u8) Allocator.Error!void {
        // A name with one of these cannot stand in the profile's lines.
        if (name.len == 0 or std.mem.indexOfAny(u8, name, "\t\r\n") != null) return;
        if ((try self.exact.getOrPut(arena, name)).found_existing) return;
        const group = try self.groups.getOrPut(arena, try withoutNumbers(arena, name));
        if (!group.found_existing) group.value_ptr.* = .empty;
        try group.value_ptr.append(arena, name);
    }

    /// Once every function is there.
    pub fn sort(self: *Functions) void {
        for (self.groups.values()) |group| std.mem.sortUnstable([]const u8, group.items, {}, numberedBefore);
    }

    pub fn count(self: *const Functions) usize {
        return self.exact.count();
    }
};

/// LLVM's numbers for the blocks and records read here
/// (llvm/include/llvm/Bitcode/LLVMBitCodes.h).
const module_block = 8;
const string_table_block = 23;
const string_table_blob = 1;
const module_function = 8;

/// What LLVM writes before its code for Mach-O: where the code begins in the
/// file, and how long it is (llvm/lib/Bitcode/Writer/BitcodeWriter.cpp
/// `emitDarwinBCHeaderAndTrailer`).
const CodeWrapper = extern struct {
    magic: u32,
    version: u32,
    offset: u32,
    size: u32,
    cpu: u32,

    const its_magic = 0x0b17c0de;
};

/// Adds the functions that one file of LLVM code defines.
pub fn addDefined(gpa: Allocator, arena: Allocator, file: *Io.Reader, functions: *Functions) !void {
    var inside_buffer: [4096]u8 = undefined;
    var inside: Io.Reader.Limited = undefined;
    var reader = file;
    if (try file.peekInt(u32, .little) == CodeWrapper.its_magic) {
        const wrapper = try file.takeStruct(CodeWrapper, .little);
        if (wrapper.offset < @sizeOf(CodeWrapper)) return error.NotAWrapper;
        try file.discardAll(wrapper.offset - @sizeOf(CodeWrapper));
        inside = .init(file, .limited(wrapper.size), &inside_buffer);
        reader = &inside.interface;
    }
    var code: BitcodeReader = .init(gpa, .{ .reader = reader });
    defer code.deinit();
    try code.checkMagic("BC\xc0\xde");
    // A module says where in the string table each function's name stands, and
    // the table comes after it.
    const Name = struct { offset: usize, len: usize };
    var defined: std.ArrayList(Name) = .empty;
    defer defined.deinit(gpa);
    var strings: ?[]const u8 = null;
    while (try code.next()) |item| switch (item) {
        .start_block => |block| switch (block.id) {
            module_block, string_table_block => {},
            else => try code.skipBlock(block),
        },
        .record => |record| {
            if (record.blob.len > 0 and record.id == string_table_blob) {
                strings = try arena.dupe(u8, record.blob);
            } else if (record.id == module_function and record.operands.len > 4 and record.operands[4] == 0) {
                // [name's offset, its length, type, calling convention, only declared, ...]
                try defined.append(gpa, .{ .offset = @intCast(record.operands[0]), .len = @intCast(record.operands[1]) });
            }
        },
        .end_block => {},
    };
    const table = strings orelse return error.NoStringTable;
    for (defined.items) |name| {
        if (name.offset > table.len or name.len > table.len - name.offset) return error.NameOutsideTheTable;
        try functions.add(arena, table[name.offset..][0..name.len]);
    }
}

// ----------------------------------------------------------------------------
// The profile.

/// What a page's run said of one function.
pub const Counted = struct {
    /// Its name as the program had it. A release's functions have numbers that are made from
    /// what they do (tools/llvm_parts/names.zig), so one of the same name is the same function.
    /// A profile from before December 2026 has the next one in its place.
    name: []const u8,
    /// Its name without Zig's numbers, and which of the functions with that
    /// name it is: the `rank`th (from 0) of `of`.
    bare: []const u8,
    rank: u32 = 0,
    of: u32 = 1,
    /// LLVM's hash of its flow graph when it was counted.
    shape: u64,
    /// How often each counter of it was passed, in LLVM's order.
    counts: []const u64,

    fn total(counted: Counted) u64 {
        var sum: u64 = 0;
        for (counted.counts) |c| sum +|= c;
        return sum;
    }

    fn before(_: void, a: Counted, b: Counted) bool {
        return switch (std.mem.order(u8, a.bare, b.bare)) {
            .lt => true,
            .gt => false,
            .eq => if (a.rank != b.rank) a.rank < b.rank else a.shape < b.shape,
        };
    }
};

pub const Profile = struct {
    /// The program that was counted: `<arch>-<os>`, and the commit of its tree.
    target: []const u8,
    commit: []const u8,
    functions: []const Counted,
    /// What runs when, of the whole program, its libraries included
    /// (by_use.zig). None in a profile that was recorded before there was such
    /// a list, and in one of another system than Linux.
    by_use: []const by_use.Listed = &.{},
    /// Which of the compiler's functions run, by their names before LLVM's first optimization, and
    /// which there were: a release is divided by that (tools/llvm_parts/what_runs.zig, GitHub
    /// #2039). The program that was counted was divided by the same, where it was divided.
    seen: what_runs.Seen = .{},
    /// What each training page did most. None in a profile from before January 2027.
    pages: []const Page = &.{},
};

/// What one process of the recording did most (`Share.least` of it, or more).
pub const Page = struct {
    /// The page's group and its own name: `own/events.html`.
    name: []const u8,
    shares: []const Share,
};

/// A function's part of what a page did.
pub const Share = struct {
    /// Which of the profile's functions.
    function: u32,
    /// In millionths of all that the page's blocks were passed.
    millionths: u32,

    /// Less than this nobody writes down.
    const least = 2000;
};

const first_line = "crane counted profile 1";

const list_line = "by use: ";
const pages_line = "pages: ";

/// The profile's text: its head, then a line for each function that ran, then
/// one for each page with what it did most, then the list of what runs when, if there is one, and the list of what runs.
pub fn writeProfile(out: *Io.Writer, profile: Profile) Io.Writer.Error!void {
    try out.print("{s}\ntarget: {s}\ncommit: {s}\nfunctions: {d}\n", .{ first_line, profile.target, profile.commit, profile.functions.len });
    for (profile.functions) |f| {
        try out.print("{s}\t{d}/{d}\t{x}\t", .{ f.name, f.rank + 1, f.of, f.shape });
        for (f.counts, 0..) |c, i| try out.print("{s}{d}", .{ if (i == 0) "" else " ", c });
        try out.writeByte('\n');
    }
    if (profile.pages.len > 0) {
        try out.print("{s}{d}\n", .{ pages_line, profile.pages.len });
        for (profile.pages) |page| {
            try out.print("{s}\t", .{page.name});
            for (page.shares) |share| try out.print(" {d}:{d}", .{ share.function, share.millionths });
            try out.writeByte('\n');
        }
    }
    if (profile.by_use.len > 0) {
        try out.print("{s}{d}\n", .{ list_line, profile.by_use.len });
        try by_use.writeLines(out, profile.by_use);
    }
    try what_runs.writeSeen(out, profile.seen);
}

pub const ParseError = error{ NotAProfile, BadLine } || Allocator.Error;

/// `text` as a profile; its strings point into it.
pub fn parseProfile(arena: Allocator, whole: []const u8) ParseError!Profile {
    const text, const seen = what_runs.cutSeen(arena, whole) catch |err| return if (err == error.BadList) error.BadLine else error.OutOfMemory;
    var lines = std.mem.splitScalar(u8, text, '\n');
    if (!std.mem.eql(u8, lines.first(), first_line)) return error.NotAProfile;
    const target = std.mem.cutPrefix(u8, lines.next() orelse "", "target: ") orelse return error.NotAProfile;
    const commit = std.mem.cutPrefix(u8, lines.next() orelse "", "commit: ") orelse return error.NotAProfile;
    const said = std.mem.cutPrefix(u8, lines.next() orelse "", "functions: ") orelse return error.NotAProfile;
    const functions = try arena.alloc(Counted, std.fmt.parseInt(u32, said, 10) catch return error.NotAProfile);
    for (functions) |*f| {
        var parts = std.mem.splitScalar(u8, lines.next() orelse return error.BadLine, '\t');
        f.name = parts.first();
        f.bare = try withoutNumbers(arena, f.name);
        const place = parts.next() orelse return error.BadLine;
        const slash = std.mem.indexOfScalar(u8, place, '/') orelse return error.BadLine;
        const rank = std.fmt.parseInt(u32, place[0..slash], 10) catch return error.BadLine;
        f.of = std.fmt.parseInt(u32, place[slash + 1 ..], 10) catch return error.BadLine;
        if (rank == 0 or rank > f.of) return error.BadLine;
        f.rank = rank - 1;
        f.shape = std.fmt.parseInt(u64, parts.next() orelse return error.BadLine, 16) catch return error.BadLine;
        const numbers = parts.next() orelse return error.BadLine;
        if (parts.next() != null) return error.BadLine;
        const counts = try arena.alloc(u64, 1 + std.mem.countScalar(u8, numbers, ' '));
        var each = std.mem.splitScalar(u8, numbers, ' ');
        for (counts) |*c| c.* = std.fmt.parseInt(u64, each.next().?, 10) catch return error.BadLine;
        f.counts = counts;
    }
    var after = lines.next() orelse "";
    var pages: []Page = &.{};
    if (std.mem.cutPrefix(u8, after, pages_line)) |many| {
        pages = try arena.alloc(Page, std.fmt.parseInt(u32, many, 10) catch return error.BadLine);
        for (pages) |*page| page.* = try parsePage(arena, lines.next() orelse return error.BadLine, functions.len);
        after = lines.next() orelse "";
    }
    if (after.len == 0) return .{ .target = target, .commit = commit, .functions = functions, .pages = pages, .seen = seen };
    const listed = std.mem.cutPrefix(u8, after, list_line) orelse return error.BadLine;
    const list = try arena.alloc(by_use.Listed, std.fmt.parseInt(u32, listed, 10) catch return error.BadLine);
    for (list) |*f| f.* = try by_use.parseLine(lines.next() orelse return error.BadLine);
    if (lines.next()) |last| if (last.len != 0) return error.BadLine;
    return .{ .target = target, .commit = commit, .functions = functions, .pages = pages, .by_use = list, .seen = seen };
}

/// A page's line, of a profile of so many functions.
fn parsePage(arena: Allocator, line: []const u8, functions: usize) ParseError!Page {
    const tab = std.mem.findScalar(u8, line, '\t') orelse return error.BadLine;
    var shares: std.ArrayList(Share) = .empty;
    var each = std.mem.tokenizeScalar(u8, line[tab + 1 ..], ' ');
    while (each.next()) |said| {
        const colon = std.mem.findScalar(u8, said, ':') orelse return error.BadLine;
        const function = std.fmt.parseInt(u32, said[0..colon], 10) catch return error.BadLine;
        if (function >= functions) return error.BadLine;
        try shares.append(arena, .{ .function = function, .millionths = std.fmt.parseInt(u32, said[colon + 1 ..], 10) catch return error.BadLine });
    }
    return .{ .name = line[0..tab], .shares = shares.items };
}

// ----------------------------------------------------------------------------
// The profile for one program.

/// One function's counts under the name it has in the program.
pub const Record = struct { name: []const u8, shape: u64, counts: []const u64 };

/// A profile laid over a program's functions.
pub const Fitted = struct {
    /// What the optimizer is given, sorted by name.
    records: []const Record,
    /// For each function of the profile, the program's functions that got it.
    given: []const []const []const u8,
};

/// `profile` under the names that the program's functions have today. Where as
/// many functions share a name as did when it was made, each gets its own
/// counts, by its place among them. Where that number changed nobody can say
/// which is which, and each gets those of all: the optimizer takes the ones
/// whose shape it has.
pub fn fit(arena: Allocator, profile: Profile, functions: *const Functions) Allocator.Error!Fitted {
    var records: std.ArrayList(Record) = .empty;
    const given = try arena.alloc([]const []const u8, profile.functions.len);
    // Whose name is there still is itself.
    var themselves: std.StringHashMapUnmanaged(void) = .empty;
    for (profile.functions) |counted| if (functions.exact.contains(counted.name)) try themselves.put(arena, counted.name, {});
    for (profile.functions, given) |counted, *names| {
        names.* = &.{};
        const group = functions.groups.get(counted.bare) orelse continue;
        if (themselves.contains(counted.name)) {
            names.* = try arena.dupe([]const u8, &.{counted.name});
        } else {
            // One of those that are nobody's.
            var others: std.ArrayList([]const u8) = .empty;
            for (group.items) |name| if (!themselves.contains(name)) try others.append(arena, name);
            // Where nobody has kept its name and there are as many as there were, each has its place.
            const as_before = others.items.len == group.items.len and group.items.len == counted.of;
            names.* = if (as_before) others.items[counted.rank..][0..1] else others.items;
        }
        for (names.*) |name| try records.append(arena, .{ .name = name, .shape = counted.shape, .counts = counted.counts });
    }
    std.mem.sort(Record, records.items, {}, struct {
        fn before(_: void, a: Record, b: Record) bool {
            return switch (std.mem.order(u8, a.name, b.name)) {
                .lt => true,
                .gt => false,
                .eq => a.shape < b.shape,
            };
        }
    }.before);
    // Two sets of counts of one shape under one name: added up.
    var kept: usize = 0;
    for (records.items) |record| {
        if (kept > 0) {
            const last = &records.items[kept - 1];
            if (last.shape == record.shape and last.counts.len == record.counts.len and std.mem.eql(u8, last.name, record.name)) {
                const sum = try arena.alloc(u64, record.counts.len);
                for (sum, last.counts, record.counts) |*s, a, b| s.* = a +| b;
                last.counts = sum;
                continue;
            }
        }
        records.items[kept] = record;
        kept += 1;
    }
    return .{ .records = records.items[0..kept], .given = given };
}

/// How much of a profile a program still has.
pub const Fit = struct {
    functions: usize = 0,
    functions_kept: usize = 0,
    counts: u64 = 0,
    counts_kept: u64 = 0,
    /// The functions that it has no longer as they were counted, those with the
    /// most counts first, up to `named`.
    gone: []const Counted = &.{},
    /// How many training pages say what they did most, and how much of that each has lost, in
    /// percent, the least first.
    pages: []const Lost = &.{},

    pub const Lost = struct { percent: f64, page: []const u8 };

    /// How many of them a report names.
    pub const named = 10;

    pub fn percent(kept: Fit) f64 {
        if (kept.counts == 0) return 0;
        return 100.0 * @as(f64, @floatFromInt(kept.counts_kept)) / @as(f64, @floatFromInt(kept.counts));
    }
};

/// What is left of `profile` when the optimizer refused the counts of the
/// functions in `refused`, whose shape is another one today.
pub fn measure(arena: Allocator, profile: Profile, fitted: Fitted, refused: *const std.StringHashMapUnmanaged(void)) Allocator.Error!Fit {
    var all: Fit = .{ .functions = profile.functions.len };
    var gone: std.ArrayList(Counted) = .empty;
    const is_gone = try arena.alloc(bool, profile.functions.len);
    @memset(is_gone, false);
    for (profile.functions, fitted.given, is_gone) |counted, names, *is| {
        const weight = counted.total();
        all.counts +|= weight;
        for (names) |name| {
            if (refused.contains(name)) continue;
            all.functions_kept += 1;
            all.counts_kept +|= weight;
            break;
        } else {
            is.* = true;
            try gone.append(arena, counted);
        }
    }
    std.mem.sort(Counted, gone.items, {}, struct {
        fn heavier(_: void, a: Counted, b: Counted) bool {
            return a.total() > b.total();
        }
    }.heavier);
    all.gone = gone.items[0..@min(gone.items.len, Fit.named)];
    const pages = try arena.alloc(Fit.Lost, profile.pages.len);
    for (pages, profile.pages) |*lost, page| {
        var millionths: u64 = 0;
        for (page.shares) |share| {
            if (is_gone[share.function]) millionths += share.millionths;
        }
        lost.* = .{ .percent = @as(f64, @floatFromInt(millionths)) / 10_000, .page = page.name };
    }
    std.mem.sortUnstable(Fit.Lost, pages, {}, struct {
        fn less(_: void, a: Fit.Lost, b: Fit.Lost) bool {
            return a.percent < b.percent;
        }
    }.less);
    all.pages = pages;
    return all;
}

/// The function that a line of the optimizer's refuses the counts of, or null
/// (llvm/lib/Transforms/Instrumentation/PGOInstrumentation.cpp
/// `PGOUseFunc::handleInstrProfError`).
pub fn refusedIn(line: []const u8) ?[]const u8 {
    const said = "function control flow change detected (hash mismatch) ";
    const at = std.mem.indexOf(u8, line, said) orelse return null;
    const rest = line[at + said.len ..];
    return rest[0 .. std.mem.lastIndexOf(u8, rest, " Hash = ") orelse return null];
}

// ----------------------------------------------------------------------------
// LLVM's indexed profile.

const indexed = struct {
    const magic: u64 = 0x8169666f72706cff; // "\xfflprofi\x81"
    /// The version with a summary and without the parts that came after it
    /// (records of memory, of the order in time, of coverage).
    const version: u64 = 4;
    /// The counters stand where LLVM's own passes put them, not a front end.
    const by_optimizer: u64 = 1 << 56;
    const md5: u64 = 0;
    const header_words = 5;
    /// The shares of all counts, in millionths, for which the summary says how
    /// often the coldest block that makes up the share runs: LLVM's own list
    /// (llvm/lib/ProfileData/ProfileSummaryBuilder.cpp `DefaultCutoffsData`).
    const cutoffs = [_]u64{ 10_000, 100_000, 200_000, 300_000, 400_000, 500_000, 600_000, 700_000, 800_000, 900_000, 950_000, 990_000, 999_000, 999_900, 999_990, 999_999 };
    /// How many functions, counters; the most of an entry, of any counter, of
    /// one inside; all counts together.
    const summary_fields = 6;
};

/// The key of a function's name in the index: the first half of its MD5.
pub fn keyOf(name: []const u8) u64 {
    var digest: [16]u8 = undefined;
    std.crypto.hash.Md5.hash(name, &digest, .{});
    return std.mem.readInt(u64, digest[0..8], .little);
}

/// `records`, sorted by name, as the file that the optimizer opens. Each stands
/// there under two names: once the linker has made the program one module, a
/// function that nothing outside it names is `ld-temp.o;<name>` to the
/// optimizer, and any other `<name>`. Which are which is the link's to say.
pub fn writeIndexed(gpa: Allocator, records: []const Record, out: *Io.Writer) !void {
    const Entry = struct { key: u64, prefix: []const u8, records: []const Record };
    const prefixes = [_][]const u8{ "", "ld-temp.o;" };
    var entries: std.ArrayList(Entry) = .empty;
    defer entries.deinit(gpa);
    var from: usize = 0;
    while (from < records.len) {
        var to = from + 1;
        while (to < records.len and std.mem.eql(u8, records[to].name, records[from].name)) to += 1;
        for (prefixes) |prefix| {
            var md5: std.crypto.hash.Md5 = .init(.{});
            md5.update(prefix);
            md5.update(records[from].name);
            var digest: [16]u8 = undefined;
            md5.final(&digest);
            try entries.append(gpa, .{ .key = std.mem.readInt(u64, digest[0..8], .little), .prefix = prefix, .records = records[from..to] });
        }
        from = to;
    }

    const summary = try summaryOf(gpa, records);
    const buckets: u64 = if (entries.items.len <= 2) 1 else try std.math.ceilPowerOfTwo(u64, entries.items.len * 4 / 3 + 1);
    // An entry's bucket is its key's low bits: sorted by them, the buckets'
    // contents follow one another.
    const mask = buckets - 1;
    std.mem.sort(Entry, entries.items, mask, struct {
        fn before(m: u64, a: Entry, b: Entry) bool {
            return a.key & m < b.key & m;
        }
    }.before);
    const places = try gpa.alloc(u64, buckets);
    defer gpa.free(places);
    @memset(places, 0);

    var at: u64 = (indexed.header_words + summary.len) * 8;
    var i: usize = 0;
    while (i < entries.items.len) {
        const bucket = entries.items[i].key & mask;
        places[bucket] = at;
        at += 2;
        while (i < entries.items.len and entries.items[i].key & mask == bucket) : (i += 1) {
            const e = entries.items[i];
            at += 3 * 8 + e.prefix.len + e.records[0].name.len + dataLen(e.records);
        }
    }
    const table = std.mem.alignForward(u64, at, 8);

    for ([indexed.header_words]u64{ indexed.magic, indexed.version | indexed.by_optimizer, 0, indexed.md5, table }) |word| try out.writeInt(u64, word, .little);
    for (summary) |word| try out.writeInt(u64, word, .little);
    i = 0;
    while (i < entries.items.len) {
        const bucket = entries.items[i].key & mask;
        var end = i;
        while (end < entries.items.len and entries.items[end].key & mask == bucket) end += 1;
        try out.writeInt(u16, @intCast(end - i), .little);
        for (entries.items[i..end]) |e| {
            try out.writeInt(u64, e.key, .little);
            try out.writeInt(u64, e.prefix.len + e.records[0].name.len, .little);
            try out.writeInt(u64, dataLen(e.records), .little);
            try out.writeAll(e.prefix);
            try out.writeAll(e.records[0].name);
            for (e.records) |record| {
                try out.writeInt(u64, record.shape, .little);
                try out.writeInt(u64, record.counts.len, .little);
                for (record.counts) |c| try out.writeInt(u64, c, .little);
                // The values that ran through the function (what it called, how
                // much it copied): none, in the 8 bytes that say so.
                try out.writeInt(u32, 8, .little);
                try out.writeInt(u32, 0, .little);
            }
        }
        i = end;
    }
    try out.splatByteAll(0, @intCast(table - at));
    try out.writeInt(u64, buckets, .little);
    try out.writeInt(u64, entries.items.len, .little);
    for (places) |place| try out.writeInt(u64, place, .little);
}

fn dataLen(records: []const Record) u64 {
    var len: u64 = 0;
    for (records) |record| len += (3 + record.counts.len) * 8;
    return len;
}

/// The summary's words, which tell the optimizer what is hot in the whole
/// program (llvm/lib/ProfileData/ProfileSummaryBuilder.cpp
/// `computeDetailedSummary`).
fn summaryOf(gpa: Allocator, records: []const Record) Allocator.Error![2 + indexed.summary_fields + 3 * indexed.cutoffs.len]u64 {
    var counts: std.ArrayList(u64) = .empty;
    defer counts.deinit(gpa);
    var all: u64 = 0;
    var most_entry: u64 = 0;
    var most_inside: u64 = 0;
    for (records) |record| for (record.counts, 0..) |c, i| {
        try counts.append(gpa, c);
        all +|= c;
        if (i == 0) most_entry = @max(most_entry, c) else most_inside = @max(most_inside, c);
    };
    std.mem.sortUnstable(u64, counts.items, {}, std.sort.desc(u64));
    var words: [2 + indexed.summary_fields + 3 * indexed.cutoffs.len]u64 = undefined;
    words[0..2].* = .{ indexed.summary_fields, indexed.cutoffs.len };
    words[2..][0..indexed.summary_fields].* = .{ records.len, counts.items.len, most_entry, @max(most_entry, most_inside), most_inside, all };
    var seen: usize = 0;
    var sum: u64 = 0;
    var least: u64 = 0;
    for (indexed.cutoffs, 0..) |cutoff, i| {
        const wanted: u64 = @intCast(@as(u128, all) * cutoff / 1_000_000);
        while (sum < wanted and seen < counts.items.len) {
            least = counts.items[seen];
            // LLVM takes all counters of one count together.
            while (seen < counts.items.len and counts.items[seen] == least) : (seen += 1) sum +|= least;
        }
        words[2 + indexed.summary_fields + 3 * i ..][0..3].* = .{ cutoff, least, seen };
    }
    return words;
}

// ----------------------------------------------------------------------------
// The recording program.

/// Where a recording program keeps its counters, read from its file.
pub const Program = struct {
    /// How many bytes all its counters take.
    bytes: usize,
    functions: []const Function,

    pub const Function = struct {
        /// `keyOf` its name, and the hash of its flow graph.
        key: u64,
        shape: u64,
        /// Its counters: the first, and how many.
        first: usize,
        len: usize,
    };
};

/// LLVM's record of an instrumented function (`__llvm_profile_data`,
/// llvm/include/llvm/ProfileData/InstrProfData.inc `INSTR_PROF_DATA`).
const FunctionData = extern struct {
    name: u64,
    shape: u64,
    /// The counters' address, from the record's own.
    counters: i64,
    bitmap: i64,
    function: u64,
    values: u64,
    counters_len: u32,
    value_sites: [3]u16,
    bitmap_len: u32,
};

comptime {
    std.debug.assert(@sizeOf(FunctionData) == 64);
}

pub const ProgramError = error{ NotAProgram, NoCounters } || Allocator.Error;

/// Reads `file`, a recording program.
pub fn readProgram(arena: Allocator, file: []const u8) ProgramError!Program {
    const counters = try sectionOf(file, "__llvm_prf_cnts") orelse return error.NoCounters;
    const data = try sectionOf(file, "__llvm_prf_data") orelse return error.NoCounters;
    if (data.bytes.len % @sizeOf(FunctionData) != 0) return error.NotAProgram;
    var functions: std.ArrayList(Program.Function) = .empty;
    for (0..data.bytes.len / @sizeOf(FunctionData)) |i| {
        const at = i * @sizeOf(FunctionData);
        const record = std.mem.bytesToValue(FunctionData, data.bytes[at..][0..@sizeOf(FunctionData)]);
        if (record.counters_len == 0) continue;
        const address = (data.address + at) +% @as(u64, @bitCast(record.counters));
        const end = address +% @as(u64, record.counters_len) * 8;
        if (address < counters.address or end > counters.address + counters.len or (address - counters.address) % 8 != 0) return error.NotAProgram;
        try functions.append(arena, .{
            .key = record.name,
            .shape = record.shape,
            .first = @intCast((address - counters.address) / 8),
            .len = record.counters_len,
        });
    }
    return .{ .bytes = @intCast(counters.len), .functions = functions.items };
}

const Section = struct { address: u64, len: u64, bytes: []const u8 };

/// The section `name` of `file`, an ELF or a Mach-O program, or null: it has
/// none.
fn sectionOf(file: []const u8, name: []const u8) error{NotAProgram}!?Section {
    if (file.len >= 4 and std.mem.readInt(u32, file[0..4], .little) == std.macho.MH_MAGIC_64) return sectionOfMachO(file, name);
    const elf = std.elf;
    if (file.len < @sizeOf(elf.Elf64_Ehdr) or !std.mem.eql(u8, file[0..4], elf.MAGIC)) return error.NotAProgram;
    const head = std.mem.bytesToValue(elf.Elf64_Ehdr, file[0..@sizeOf(elf.Elf64_Ehdr)]);
    if (head.e_shentsize != @sizeOf(elf.Elf64_Shdr)) return error.NotAProgram;
    const names = try sectionAt(file, head, head.e_shstrndx);
    for (0..head.e_shnum) |i| {
        const section = try sectionAt(file, head, i);
        if (section.sh_name >= names.sh_size) return error.NotAProgram;
        const said = try bytesOf(file, names.sh_offset + section.sh_name, names.sh_size - section.sh_name);
        if (!std.mem.eql(u8, std.mem.sliceTo(said, 0), name)) continue;
        const empty = section.sh_type == @backingInt(elf.SHT.NOBITS);
        return .{ .address = section.sh_addr, .len = section.sh_size, .bytes = if (empty) "" else try bytesOf(file, section.sh_offset, section.sh_size) };
    }
    return null;
}

fn sectionOfMachO(file: []const u8, name: []const u8) error{NotAProgram}!?Section {
    const macho = std.macho;
    const head = std.mem.bytesToValue(macho.mach_header_64, (try bytesOf(file, 0, @sizeOf(macho.mach_header_64)))[0..@sizeOf(macho.mach_header_64)]);
    var commands = macho.LoadCommandIterator.init(&head, file[@sizeOf(macho.mach_header_64)..]) catch return error.NotAProgram;
    while (commands.next() catch return error.NotAProgram) |command| {
        if (command.hdr.cmd != .SEGMENT_64) continue;
        const segment = command.cast(macho.segment_command_64) orelse return error.NotAProgram;
        if (@as(u64, segment.nsects) * @sizeOf(macho.section_64) > command.data.len - @sizeOf(macho.segment_command_64)) return error.NotAProgram;
        for (command.getSections()) |unaligned| {
            const section = unaligned;
            if (!std.mem.eql(u8, section.sectName(), name)) continue;
            return .{ .address = section.addr, .len = section.size, .bytes = if (section.isZerofill()) "" else try bytesOf(file, section.offset, section.size) };
        }
    }
    return null;
}

fn sectionAt(file: []const u8, head: std.elf.Elf64_Ehdr, index: usize) error{NotAProgram}!std.elf.Elf64_Shdr {
    const size = @sizeOf(std.elf.Elf64_Shdr);
    return std.mem.bytesToValue(std.elf.Elf64_Shdr, (try bytesOf(file, head.e_shoff + index * size, size))[0..size]);
}

fn bytesOf(file: []const u8, offset: u64, len: u64) error{NotAProgram}![]const u8 {
    if (offset > file.len or len > file.len - offset) return error.NotAProgram;
    return file[@intCast(offset)..][0..@intCast(len)];
}

/// Where in a process's file its first counter stands, as the file's name says,
/// or null: it is no such name (counted_runtime.zig
/// `<process>-<n>-<first counter>.counters`).
fn firstCounter(name: []const u8) ?usize {
    const stem = std.mem.cutSuffix(u8, name, ".counters") orelse return null;
    return std.fmt.parseInt(usize, stem[(std.mem.lastIndexOfScalar(u8, stem, '-') orelse return null) + 1 ..], 10) catch null;
}

/// What processes of a recording program passed, added up.
pub const Tally = struct {
    sums: []f64,

    /// A process that passed fewer blocks than this did nothing for a page.
    pub const least = 1_000_000;

    pub fn init(arena: Allocator, program: Program) Allocator.Error!Tally {
        const sums = try arena.alloc(f64, program.bytes / 8);
        @memset(sums, 0);
        return .{ .sums = sums };
    }

    /// Adds one process's file, whose name is `name`. Whatever it ran, it
    /// counts for `weight`: a page that runs one loop a million times says no
    /// more than any other about what pages do. False: the file is another
    /// program's, or a process that did nothing.
    pub fn add(tally: *Tally, program: Program, name: []const u8, file: []const u8, weight: f64) bool {
        const first = firstCounter(name) orelse return false;
        if (file.len < program.bytes or first > file.len - program.bytes) return false;
        const counters = file[first..][0..program.bytes];
        var all: f64 = 0;
        for (0..tally.sums.len) |i| all += @floatFromInt(std.mem.readInt(u64, counters[i * 8 ..][0..8], .little));
        if (all < least) return false;
        const scale = weight / all;
        for (tally.sums, 0..) |*sum, i| sum.* += @as(f64, @floatFromInt(std.mem.readInt(u64, counters[i * 8 ..][0..8], .little))) * scale;
        return true;
    }

    /// The functions that ran, by the names in `functions`. A counter that was
    /// ever passed says at least 1: nought means never.
    pub fn functionsOf(tally: Tally, arena: Allocator, program: Program, functions: *const Functions) Allocator.Error![]const Counted {
        const Place = struct { name: []const u8, bare: []const u8, rank: u32, of: u32 };
        var places: std.AutoHashMapUnmanaged(u64, Place) = .empty;
        for (functions.groups.keys(), functions.groups.values()) |bare, group| for (group.items, 0..) |name, rank| {
            const place: Place = .{ .name = name, .bare = bare, .rank = @intCast(rank), .of = @intCast(group.items.len) };
            try places.put(arena, keyOf(name), place);
            try places.put(arena, keyOf(try std.fmt.allocPrint(arena, "ld-temp.o;{s}", .{name})), place);
        };
        var counted: std.ArrayList(Counted) = .empty;
        var seen: std.AutoHashMapUnmanaged([2]u64, void) = .empty;
        for (program.functions) |f| {
            const sums = tally.sums[f.first..][0..f.len];
            for (sums) |sum| {
                if (sum > 0) break;
            } else continue;
            const place = places.get(f.key) orelse continue;
            if ((try seen.getOrPut(arena, .{ f.key, f.shape })).found_existing) continue;
            const counts = try arena.alloc(u64, f.len);
            for (counts, sums) |*c, sum| c.* = if (sum == 0) 0 else @max(1, @as(u64, @intFromFloat(@round(sum))));
            try counted.append(arena, .{ .name = place.name, .bare = place.bare, .rank = place.rank, .of = place.of, .shape = f.shape, .counts = counts });
        }
        std.mem.sort(Counted, counted.items, {}, Counted.before);
        return counted.items;
    }
};

// ----------------------------------------------------------------------------
// The commands.

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print("counted_profile: " ++ fmt ++ "\n", args);
    std.process.exit(2);
}

/// `--key=value` among `args`, or null.
pub fn option(args: []const []const u8, comptime key: []const u8) ?[]const u8 {
    for (args) |arg| if (std.mem.cutPrefix(u8, arg, "--" ++ key ++ "=")) |value| return value;
    return null;
}

pub fn need(args: []const []const u8, comptime key: []const u8) []const u8 {
    return option(args, key) orelse fail("--{s}= is required", .{key});
}

pub fn read(arena: Allocator, io: Io, path: []const u8) []u8 {
    return Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(4 << 30)) catch |err| fail("{s}: {t}", .{ path, err });
}

pub fn write(io: Io, path: []const u8, bytes: []const u8) void {
    Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = bytes }) catch |err| fail("{s}: {t}", .{ path, err });
}

/// The functions named in `text`, one a line (`--functions=`).
pub fn parseFunctions(arena: Allocator, text: []const u8) Allocator.Error!Functions {
    var functions: Functions = .{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| try functions.add(arena, line);
    functions.sort();
    return functions;
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    const args: []const []const u8 = @ptrCast(argv[@min(argv.len, 2)..]);
    const verb: []const u8 = if (argv.len > 1) argv[1] else "";
    if (std.mem.eql(u8, verb, "optimize")) return runOptimize(arena, init.io, args);
    if (std.mem.eql(u8, verb, "finish")) return runFinish(arena, init.io, args);
    if (std.mem.eql(u8, verb, "record")) return runRecord(init, args);
    if (std.mem.eql(u8, verb, "merge")) {
        var directories: std.ArrayList([]const u8) = .empty;
        for (args) |arg| if (!std.mem.startsWith(u8, arg, "--")) try directories.append(arena, arg);
        return merge(arena, init.io, args, directories.items);
    }
    if (std.mem.eql(u8, verb, "calls")) return runCalls(arena, init, args);
    if (std.mem.eql(u8, verb, "lists")) return runLists(arena, init, args);
    if (std.mem.eql(u8, verb, "relist")) return runRelist(arena, init.io, args);
    if (std.mem.eql(u8, verb, "check")) return runCheck(arena, init.io, args);
    fail("optimize, finish, record, merge, lists, relist, calls or check (tools/release/counted_profile.zig says how)", .{});
}

/// What the optimizer is told beside its own arguments, with a profile and for
/// the recording program. The passes in front of the ones that every link
/// runs ("lto<O3>") are the ones that put the counters in, and the ones that
/// read the counts at the very same places. (What the makers of the machine code are
/// told: kit_build.zig `machineCodeFlags`.)
///
/// Last of all functions of the same code are made one. The compiler has LLVM do that in its first
/// optimization, which is too early here: their counts would stand under the name of one of them
/// (tools/llvm_parts/program_in_parts.zig `code`).
const without_counts = [_][]const u8{"--lto-newpm-passes=lto<O3>,mergefunc"};
const with_counts = [_][]const u8{
    "--lto-newpm-passes=pgo-instr-use,lto<O3>,mergefunc",
    // No values were recorded (`writeIndexed`): it need not say so of each function.
    "-mllvm",
    "-disable-vp=true",
};
const for_recording = [_][]const u8{ "--lto-newpm-passes=pgo-instr-gen,instrprof,lto<O3>", "-mllvm", "-disable-vp=true" };

fn runOptimize(arena: Allocator, io: Io, all: []const []const u8) !u8 {
    const divide = for (all, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, "--")) break i;
    } else fail("optimize: name the linker after --", .{});
    const args = all[0..divide];
    var command: std.ArrayList([]const u8) = .empty;
    try command.appendSlice(arena, all[divide + 1 ..]);

    const format = if (option(args, "format")) |name| std.meta.stringToEnum(taken_symbols.Format, name) orelse fail("--format=: elf or macho, not {s}", .{name}) else .elf;
    const profile_path = option(args, "profile");
    const records = option(args, "record") != null;
    if (profile_path != null and records) fail("optimize: either --profile= or --record=", .{});
    if (records) try command.appendSlice(arena, &for_recording) else if (profile_path == null) try command.appendSlice(arena, &without_counts);
    try prepare(arena, io, args, format, &command);
    var unread: ?Unread = if (format == .macho) .{} else null;

    var started = one_processor.spawn(io, .{ .argv = command.items, .stdin = .ignore, .stderr = .pipe }) catch |err| fail("{s}: {t}", .{ command.items[0], err });
    var refused: std.StringHashMapUnmanaged(void) = .empty;
    var buffer: [64 * 1024]u8 = undefined;
    var reader = started.child.stderr.?.reader(io, &buffer);
    while (reader.interface.takeDelimiter('\n') catch null) |line| {
        if (refusedIn(line)) |name| {
            _ = try refused.getOrPut(arena, try arena.dupe(u8, name));
            continue;
        }
        if (unread) |*u| if (u.expects(line)) continue;
        std.debug.print("{s}\n", .{line});
    }
    const code: u8 = switch (try started.wait(io)) {
        .exited => |code| code,
        // It says nothing itself then: a host that ran out of memory ended it.
        else => |end| ended: {
            std.debug.print("counted_profile: the linker was {f}\n", .{end});
            break :ended 1;
        },
    };
    if (code != 0) {
        if (unread == null or !unread.?.isAll(code) or !try wroteItsObjects(arena, io, command.items)) return code;
    }
    if (profile_path) |path| {
        const least = std.fmt.parseFloat(f64, need(args, "least")) catch fail("--least=: a number", .{});
        const profile = profileIn(arena, io, path);
        const fitted = try fit(arena, profile, &definedIn(arena, io, args));
        write(io, need(args, "report"), try reportText(arena, profile, try measure(arena, profile, fitted, &refused), least));
    }
    return 0;
}

/// The files that the linker reads besides the program, and what it is told of them at the end of
/// `command`. What this reads for that, 0.4 GB for a release, goes back to the system: no process of a
/// build holds as much as the linker that comes now (GitHub #2039).
fn prepare(arena: Allocator, io: Io, args: []const []const u8, format: taken_symbols.Format, command: *std.ArrayList([]const u8)) !void {
    var own_state: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer own_state.deinit();
    const own = own_state.allocator();
    const functions = definedIn(own, io, args);
    if (option(args, "functions")) |path| {
        var names: Io.Writer.Allocating = .init(own);
        var it = functions.exact.keyIterator();
        var sorted: std.ArrayList([]const u8) = .empty;
        while (it.next()) |name| try sorted.append(own, name.*);
        std.mem.sortUnstable([]const u8, sorted.items, {}, struct {
            fn before(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.before);
        for (sorted.items) |name| try names.writer.print("{s}\n", .{name});
        write(io, path, names.written());
    }
    if (option(args, "profile")) |path| {
        const fitted = try fit(own, profileIn(own, io, path), &functions);
        const indexed_path = need(args, "indexed");
        var bytes: Io.Writer.Allocating = .init(own);
        try writeIndexed(own, fitted.records, &bytes.writer);
        write(io, indexed_path, bytes.written());
        try command.appendSlice(arena, &with_counts);
        try command.appendSlice(arena, &.{ "-mllvm", try std.fmt.allocPrint(arena, "-pgo-test-profile-file={s}", .{indexed_path}) });
    }
    var taken, _ = try librariesOf(own, io, args);
    for (args) |arg| if (std.mem.cutPrefix(u8, arg, "--beside=")) |path| {
        taken.add(own, read(own, io, path)) catch |err| fail("{s}: {t}", .{ path, err });
    };
    if (option(args, "taken")) |path| {
        var text: Io.Writer.Allocating = .init(own);
        var at: usize = 0;
        while (taken.next(&at, format)) |name| try writeKept(&text.writer, name);
        write(io, path, text.written());
        try command.append(arena, try std.fmt.allocPrint(arena, "@{s}", .{path}));
    }
}

/// Has the linker keep `name`, in a file of its arguments: a name of Zig's may have spaces and quotes.
fn writeKept(w: *Io.Writer, name: []const u8) Io.Writer.Error!void {
    try w.writeAll("-u\n\"");
    for (name) |c| {
        if (c == '"' or c == '\\') try w.writeByte('\\');
        try w.writeByte(c);
    }
    try w.writeAll("\"\n");
}

/// The functions that the program's code defines, in the files that `args` name.
fn definedIn(arena: Allocator, io: Io, args: []const []const u8) Functions {
    var functions: Functions = .{};
    const buffer = arena.alloc(u8, 1 << 20) catch @panic("OOM");
    for (args) |arg| {
        const path = std.mem.cutPrefix(u8, arg, "--code=") orelse continue;
        var file = Io.Dir.cwd().openFile(io, path, .{}) catch |err| fail("{s}: {t}", .{ path, err });
        defer file.close(io);
        var reader = file.reader(io, buffer);
        addDefined(arena, arena, &reader.interface, &functions) catch |err| fail("{s}: not LLVM code that this reads ({t})", .{ path, err });
    }
    functions.sort();
    return functions;
}

fn profileIn(arena: Allocator, io: Io, path: []const u8) Profile {
    return parseProfile(arena, read(arena, io, path)) catch |err| fail("{s}: not a counted profile ({t})", .{ path, err });
}

/// Reads the machine code of a program before its last link.
fn runFinish(arena: Allocator, io: Io, args: []const []const u8) !u8 {
    const taken, const libraries = try librariesOf(arena, io, args);
    var objects: std.ArrayList(File) = .empty;
    var made: std.ArrayList([]const u8) = .empty;
    for (args) |arg| {
        if (std.mem.cutPrefix(u8, arg, "--object=")) |path| try objects.append(arena, .{ .path = path, .bytes = read(arena, io, path) });
        if (std.mem.cutPrefix(u8, arg, "--made=")) |path| try made.append(arena, path);
    }
    if (objects.items.len == 0 or objects.items.len != made.items.len) fail("finish: {d} --made= for {d} --object=", .{ made.items.len, objects.items.len });
    for (objects.items) |object| {
        const seen = taken.exposedBy(arena, object.bytes) catch |err| fail("{s}: {t}", .{ object.path, err });
        for (seen) |name| std.debug.print("counted_profile: {s} shows {s} to the last link, and a library uses or has it too: the link could give the library this one, whose arguments the optimizer may have changed (tools/release/taken_symbols.zig; GitHub #1394)\n", .{ std.fs.path.basename(object.path), name });
        if (seen.len > 0) return 1;
    }
    var arranged: []const u8 = "";
    if (option(args, "profile")) |path| {
        const profile = parseProfile(arena, read(arena, io, path)) catch |err| fail("{s}: not a counted profile ({t})", .{ path, err });
        var functions = try parseFunctions(arena, read(arena, io, need(args, "functions")));
        // What another process has made of the program: its objects are among the others.
        for (args) |arg| if (std.mem.cutPrefix(u8, arg, "--beside=")) |beside| {
            for (taken_symbols.functionsOf(arena, read(arena, io, beside)) catch |err| fail("{s}: {t}", .{ beside, err })) |name| try functions.add(arena, name);
        };
        functions.sort();
        arranged = try arrange(arena, io, args, profile.by_use, &functions, objects.items, libraries);
    }
    for (objects.items, made.items) |object, path| write(io, path, object.bytes);
    if (option(args, "report")) |path| write(io, path, try std.mem.concat(arena, u8, &.{ read(arena, io, need(args, "counted")), arranged }));
    return 0;
}

/// The libraries that a program is linked with, and what they take from it.
fn librariesOf(arena: Allocator, io: Io, args: []const []const u8) !struct { taken_symbols.Taken, []const File } {
    var taken: taken_symbols.Taken = .{};
    var libraries: std.ArrayList(File) = .empty;
    for (args) |arg| if (std.mem.cutPrefix(u8, arg, "--library=")) |path| {
        const library: File = .{ .path = path, .bytes = read(arena, io, path) };
        taken.add(arena, library.bytes) catch |err| fail("{s}: {t}", .{ path, err });
        try libraries.append(arena, library);
    };
    return .{ taken, libraries.items };
}

const File = struct { path: []const u8, bytes: []u8 };

/// Marks what `list` names for the last link (by_use.zig): in the bytes of the
/// `objects`, and in a copy of each of the `libraries`, under the
/// names that --arranged gives. Without a list the copies are the libraries
/// themselves, and nothing is marked. What it says of it is for the report.
fn arrange(arena: Allocator, io: Io, args: []const []const u8, list: []const by_use.Listed, functions: *const Functions, objects: []const File, libraries: []const File) ![]const u8 {
    var to: std.ArrayList([]const u8) = .empty;
    for (args) |arg| if (std.mem.cutPrefix(u8, arg, "--arranged=")) |path| try to.append(arena, path);
    if (to.items.len == 0) return "";
    if (to.items.len != libraries.len) fail("finish: {d} --arranged= for {d} --library=", .{ to.items.len, libraries.len });
    defer for (to.items, libraries) |path, library| write(io, path, library.bytes);
    if (list.len == 0) return by_use.reportText(arena, null, .{});

    var wanted: by_use.Wanted = try .init(arena, list, functions);
    const files = [_][]const File{ objects, libraries };
    // A second time where a library is another one than when the list was made.
    for (0..2) |round| {
        if (round == 1 and !try wanted.loosen(arena)) break;
        for (files) |some| for (some) |file| by_use.mark(arena, &wanted, file.bytes) catch |err| fail("{s}: {t}", .{ file.path, err });
    }
    while (true) {
        var more = false;
        for (files) |some| for (some) |file| if (by_use.markNamed(arena, &wanted, file.bytes) catch |err| fail("{s}: {t}", .{ file.path, err })) {
            more = true;
        };
        if (!more) break;
    }
    var marked: by_use.Marked = .{};
    for (files) |some| for (some) |file| marked.add(file.bytes) catch |err| fail("{s}: {t}", .{ file.path, err });
    return by_use.reportText(arena, &wanted, marked);
}

/// Runs a program until it rests or ends, and writes what ran.
fn runCalls(arena: Allocator, init: std.process.Init, all: []const []const u8) !u8 {
    const divide = for (all, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, "--")) break i;
    } else all.len;
    const args = all[0..divide];
    const program = need(args, "program");
    var options: first_calls.Options = .{ .program = program, .args = all[@min(divide + 1, all.len)..], .environ = init.environ_map };
    if (option(args, "quiet-ms")) |n| options.quiet_ms = std.fmt.parseInt(u32, n, 10) catch fail("--quiet-ms=: a number", .{});
    if (option(args, "at-most-ms")) |n| options.at_most_ms = std.fmt.parseInt(u32, n, 10) catch fail("--at-most-ms=: a number", .{});
    const ran = first_calls.run(arena, init.io, options) catch |err| fail("calls: {s}: {t}", .{ program, err });
    var text: Io.Writer.Allocating = .init(arena);
    for (ran.names) |name| try text.writer.print("{s}\n", .{name});
    write(init.io, need(args, "out"), text.written());
    return ran.exit orelse 0;
}

/// The names in a file that `runCalls` wrote.
fn namesIn(arena: Allocator, io: Io, path: []const u8) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, read(arena, io, path), '\n');
    while (lines.next()) |name| try names.append(arena, name);
    return names.items;
}

/// Writes a profile again with another list.
fn runRelist(arena: Allocator, io: Io, args: []const []const u8) !u8 {
    const path = need(args, "profile");
    var profile = parseProfile(arena, read(arena, io, path)) catch |err| fail("{s}: no counted profile ({t})", .{ path, err });
    const functions = try parseFunctions(arena, read(arena, io, need(args, "functions")));
    profile.by_use = try by_use.listOf(arena, &functions, try runsIn(arena, io, need(args, "lists")));
    var text: Io.Writer.Allocating = .init(arena);
    try writeProfile(&text.writer, profile);
    write(io, need(args, "out"), text.written());
    return 0;
}

/// The names of what ran in each run whose file is in the directory `path`.
fn runsIn(arena: Allocator, io: Io, path: []const u8) !by_use.Runs {
    var fronts: [by_use.Use.fronts]std.ArrayList([]const u8) = @splat(.empty);
    var pages: std.ArrayList([]const []const u8) = .empty;
    var dir = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| fail("{s}: {t}", .{ path, err });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const names = try namesIn(arena, io, try std.fs.path.join(arena, &.{ path, entry.name }));
        if (training.frontOf(entry.name)) |front| try fronts[front].appendSlice(arena, names) else try pages.append(arena, names);
    }
    var runs: by_use.Runs = .{ .pages = pages.items };
    for (&runs.fronts, fronts) |*to, front| to.* = front.items;
    return runs;
}

/// How the linker ends with a Mach-O program. The toolchain's ELF linker is the
/// one that optimizes at a link. It makes a Mach-O program's machine code as
/// the code itself asks for, writes the objects (--lto-obj-path), goes on to
/// link them, and cannot read them. That error is its last word when all went
/// well, and its only one.
const Unread = struct {
    said: bool = false,
    others: usize = 0,

    /// Whether `line` is that error. Any other error is counted.
    fn expects(self: *Unread, line: []const u8) bool {
        if (std.mem.endsWith(u8, line, ".lto.o: not an ELF file")) {
            self.said = true;
            return true;
        }
        if (std.mem.indexOf(u8, line, "error: ") != null) self.others += 1;
        return false;
    }

    /// Whether the exit code `code` came of it alone.
    fn isAll(self: Unread, code: u8) bool {
        return code == 1 and self.said and self.others == 0;
    }
};

/// The objects that `command`, a link, is to write.
fn objectsOf(arena: Allocator, command: []const []const u8) ![]const []const u8 {
    const first = option(command, "lto-obj-path") orelse return &.{};
    const paths = try arena.alloc([]const u8, std.fmt.parseInt(usize, option(command, "lto-partitions") orelse "1", 10) catch return &.{});
    for (paths, 0..) |*path, i| path.* = if (i == 0) first else try std.fmt.allocPrint(arena, "{s}{d}", .{ first, i });
    return paths;
}

/// Whether every object is there that `command`, a link, was to write.
fn wroteItsObjects(arena: Allocator, io: Io, command: []const []const u8) !bool {
    const paths = try objectsOf(arena, command);
    for (paths) |path| {
        const stat = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
        if (stat.size == 0) return false;
    }
    return paths.len > 0;
}

/// Runs what the list is made from, and nothing else.
fn runLists(arena: Allocator, init: std.process.Init, args: []const []const u8) !u8 {
    if (!first_calls.supported) fail("lists: Linux", .{});
    const work = need(args, "work");
    try Io.Dir.cwd().deleteTree(init.io, work);
    try Io.Dir.cwd().createDirPath(init.io, work);
    try training.runLists(init.gpa, arena, init.io, .{
        .program = need(args, "program"),
        .commit = "",
        .fw_matrix = "",
        .frameworks_dir = "",
        .pages = need(args, "pages"),
        .wpt = "",
        .work = work,
        .at_once = atOnce(args),
        .environ = init.environ_map,
        .calls = try std.process.executablePathAlloc(init.io, arena),
    });
    return 0;
}

fn atOnce(args: []const []const u8) usize {
    if (option(args, "at-once")) |n| return std.fmt.parseInt(usize, n, 10) catch fail("--at-once=: a number", .{});
    return @max(1, (std.Thread.getCpuCount() catch 4) / 2);
}

fn runRecord(init: std.process.Init, args: []const []const u8) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const work = need(args, "work");
    // What an earlier run left there would be counted again.
    try Io.Dir.cwd().deleteTree(io, work);
    try Io.Dir.cwd().createDirPath(io, work);
    try training.run(init.gpa, arena, io, .{
        .program = need(args, "program"),
        .commit = need(args, "commit"),
        .fw_matrix = need(args, "fw-matrix"),
        .frameworks_dir = need(args, "frameworks-dir"),
        .pages = need(args, "pages"),
        .wpt = need(args, "wpt"),
        .work = work,
        .at_once = atOnce(args),
        .environ = init.environ_map,
        // What runs when, where the last link can make use of it.
        .calls = if (first_calls.supported) try std.process.executablePathAlloc(io, arena) else null,
    });
    var directories: [training.groups.len][]const u8 = undefined;
    for (&directories, training.groups) |*path, group| path.* = try std.fmt.allocPrint(arena, "{s}/{s}:{d}", .{ work, group.name, group.weight });
    var said: std.ArrayList([]const u8) = .empty;
    try said.appendSlice(arena, args);
    if (first_calls.supported) try said.append(arena, try std.fmt.allocPrint(arena, "--lists={s}/{s}", .{ work, training.lists }));
    const code = try merge(arena, io, said.items, &directories);
    try Io.Dir.cwd().deleteTree(io, work);
    return code;
}

/// Writes the profile of what `directories` hold, each `<path>[:<weight>]`.
fn merge(arena: Allocator, io: Io, args: []const []const u8, directories: []const []const u8) !u8 {
    const program_path = need(args, "program");
    const program = readProgram(arena, read(arena, io, program_path)) catch |err| fail("{s}: no recording program ({t})", .{ program_path, err });
    const functions = try parseFunctions(arena, read(arena, io, need(args, "functions")));
    const runs: by_use.Runs = if (option(args, "lists")) |path| try runsIn(arena, io, path) else .{};
    const list = try by_use.listOf(arena, &functions, runs);
    var tally: Tally = try .init(arena, program);
    var ran: std.ArrayList(Ran) = .empty;
    for (directories) |arg| {
        const colon = std.mem.lastIndexOfScalar(u8, arg, ':');
        const path = arg[0 .. colon orelse arg.len];
        const weight = if (colon) |at| std.fmt.parseFloat(f64, arg[at + 1 ..]) catch fail("{s}: not a weight", .{arg}) else 1;
        const found = try addDirectory(arena, io, path, program, &tally, weight, &ran);
        std.debug.print("counted_profile: {s}: {d} processes\n", .{ path, found });
        if (found == 0) fail("{s}: no process of this program left its counters there", .{path});
    }
    const counted = try tally.functionsOf(arena, program, &functions);
    var profile: Profile = .{ .target = need(args, "target"), .commit = need(args, "commit"), .functions = counted, .pages = try pagesOf(arena, program, counted, ran.items), .by_use = list };
    // The counts are of a program that was divided by what a profile had seen, and fit one that is
    // divided the same way: that is the new profile's too. Where it was one part, it is made here.
    const divided: what_runs.Seen = if (option(args, "divided-by")) |path| (what_runs.cutSeen(arena, read(arena, io, path)) catch |err| fail("{s}: {t}", .{ path, err }))[1] else .{};
    const now: what_runs.Seen = if (option(args, "made-of")) |path| .{
        .runs = try whatRuns(arena, what_runs.Index.read(arena, read(arena, io, path)) catch |err| fail("{s}: {t}", .{ path, err }), counted, &functions),
        .known = if (option(args, "names")) |names| what_runs.readSums(arena, read(arena, io, names)) catch |err| fail("{s}: {t}", .{ names, err }) else &.{},
    } else .{};
    profile.seen = if (divided.runs.len > 0) divided else now;
    const out = need(args, "out");
    var text: Io.Writer.Allocating = .init(arena);
    try writeProfile(&text.writer, profile);
    write(io, out, text.written());
    std.debug.print("counted_profile: {d} of {d} functions ran; {d} bytes in {s}\n", .{ counted.len, functions.count(), text.written().len, out });
    if (divided.runs.len > 0 and now.runs.len > 0) {
        // Beside it one with what was seen today, for a program that is to be recorded anew.
        const known: what_runs.Runs = try .init(arena, divided);
        var missing: usize = 0;
        for (now.runs) |name| missing += @intFromBool(!try known.has(arena, name));
        profile.seen = now;
        text.clearRetainingCapacity();
        try writeProfile(&text.writer, profile);
        const next = try std.fmt.allocPrint(arena, "{s}.next", .{out});
        write(io, next, text.written());
        std.debug.print("counted_profile: the program was divided by {d} functions that ran once. Of the {d} that run today {d} were not in its first part. {s} has what was seen today, for a recording in a program that is divided by it\n", .{ divided.runs.len, now.runs.len, missing, next });
    } else if (profile.seen.runs.len > 0) std.debug.print("counted_profile: {d} of the compiler's functions run\n", .{profile.seen.runs.len});
    if (list.len > 0) std.debug.print("counted_profile: {d} functions are listed by when they run, of {d} pages\n", .{ list.len, runs.pages.len });
    return 0;
}

/// Which of the compiler's functions those are that ran, and those that were copied into them. All of
/// them, once is enough: the ones that make 99.9 % of the counts are half as many, and what a page does
/// in a loop may be among the others. A getter that had run 555,000 times was, and took 14 % more
/// instructions in a part that LLVM optimizes without the counts.
fn whatRuns(arena: Allocator, index: what_runs.Index, counted: []const Counted, functions: *const Functions) ![]const []const u8 {
    var ran: std.ArrayList([]const u8) = .empty;
    for (counted) |f| try ran.append(arena, functions.groups.get(f.bare).?.items[f.rank]);
    const names = try arena.dupe([]const u8, try index.madeOf(arena, ran.items));
    std.mem.sortUnstable([]const u8, names, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.before);
    return names;
}

/// All that the directory `path` holds of the program's processes, in it and below it, counts for
/// `weight`, each process for as much as any other. Says how many they were; `ran` gets each.
fn addDirectory(arena: Allocator, io: Io, path: []const u8, program: Program, tally: *Tally, weight: f64, ran: *std.ArrayList(Ran)) !usize {
    var dir = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| fail("{s}: {t}", .{ path, err });
    defer dir.close(io);
    var alone: Tally = try .init(arena, program);
    var found: usize = 0;
    var it = try dir.walk(arena);
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const first = firstCounter(entry.basename) orelse continue;
        const file = dir.readFileAlloc(io, entry.path, std.heap.smp_allocator, .limited(1 << 30)) catch |err| fail("{s}/{s}: {t}", .{ path, entry.path, err });
        defer std.heap.smp_allocator.free(file);
        if (!alone.add(program, entry.basename, file, 1)) continue;
        found += 1;
        // A page has a directory of its own (training.zig `countedIn`); a crane that another tool
        // started goes by the number of its process.
        const own = std.fs.path.dirname(entry.path) orelse entry.basename[0 .. std.mem.findScalar(u8, entry.basename, '-') orelse entry.basename.len];
        const page = try std.fmt.allocPrint(arena, "{s}/{s}", .{ std.fs.path.basename(path), own });
        try ran.append(arena, try .of(arena, program, page, file[first..][0..program.bytes]));
    }
    if (found == 0) return 0;
    // A whole directory's counts add up to this much.
    const scale = weight * 1e12 / @as(f64, @floatFromInt(found));
    for (tally.sums, alone.sums) |*sum, part| sum.* += part * scale;
    return found;
}

/// A process of the recording, and what it did most, by the numbers of the program's functions.
const Ran = struct {
    page: []const u8,
    shares: []const Share,

    /// `counters`: a process's file from its first counter on.
    fn of(arena: Allocator, program: Program, page: []const u8, counters: []const u8) Allocator.Error!Ran {
        const sumOf = struct {
            fn sumOf(all: []const u8, first: usize, len: usize) u64 {
                var sum: u64 = 0;
                for (first..first + len) |i| sum +|= std.mem.readInt(u64, all[i * 8 ..][0..8], .little);
                return sum;
            }
        }.sumOf;
        const all: u128 = sumOf(counters, 0, program.bytes / 8);
        var shares: std.ArrayList(Share) = .empty;
        for (program.functions, 0..) |f, i| {
            const millionths = @as(u128, sumOf(counters, f.first, f.len)) * 1_000_000 / all;
            if (millionths >= Share.least) try shares.append(arena, .{ .function = @intCast(i), .millionths = @intCast(millionths) });
        }
        return .{ .page = page, .shares = shares.items };
    }
};

/// The processes that ran as pages of the profile.
fn pagesOf(arena: Allocator, program: Program, counted: []const Counted, ran: []const Ran) Allocator.Error![]const Page {
    // Where each of the program's functions stands in the profile: by its name, which a link may have
    // put another one before, and its shape.
    var at: std.AutoHashMapUnmanaged([2]u64, u32) = .empty;
    for (counted, 0..) |f, i| for ([_][]const u8{ "", "ld-temp.o;" }) |before|
        try at.put(arena, .{ keyOf(try std.mem.concat(arena, u8, &.{ before, f.name })), f.shape }, @intCast(i));
    const pages = try arena.alloc(Page, ran.len);
    for (pages, ran) |*page, process| {
        var shares: std.ArrayList(Share) = .empty;
        for (process.shares) |share| {
            const f = program.functions[share.function];
            try shares.append(arena, .{ .function = at.get(.{ f.key, f.shape }) orelse continue, .millionths = share.millionths });
        }
        page.* = .{ .name = process.page, .shares = shares.items };
    }
    // The directory's order is the file system's: one recording is to be one text.
    std.mem.sort(Page, pages, {}, struct {
        fn before(_: void, a: Page, b: Page) bool {
            return std.mem.lessThan(u8, a.name, b.name);
        }
    }.before);
    return pages;
}

/// What a program has of its profile. Less than `least` percent of the counts
/// is too little (`too_old`), and so is a page that has lost what it does most.
fn reportText(arena: Allocator, profile: Profile, kept: Fit, least: f64) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    try text.print(arena, "{d:.1} percent of the counts are of functions that this program has as they were counted: {d} of {d} functions, counted on {s} at {s}\n", .{ kept.percent(), kept.functions_kept, kept.functions, profile.target, profile.commit });
    if (kept.pages.len > 0) {
        const most = kept.pages[kept.pages.len - 1];
        text.items.len -= 1;
        try text.print(arena, counted_bar.lost_line ++ "{d:.1} percent of what it does, {s}; the middle one of {d}: {d:.1} percent\n", .{ most.percent, most.page, kept.pages.len, kept.pages[kept.pages.len / 2].percent });
    }
    const page_lost = if (kept.pages.len > 0) kept.pages[kept.pages.len - 1].percent >= counted_bar.most_of_a_page else false;
    if (page_lost and kept.percent() >= least) try text.print(arena, "TOO OLD: less than {d} percent of what a training page does is as it was counted. Pages like it are slower for it. Record it again (docs/releasing.md, \"The counted profile\").\n", .{100 - counted_bar.most_of_a_page});
    if (kept.percent() < least) try text.print(arena, "TOO OLD: less than {d} percent. Too much of Crane has changed since the profile was recorded. The program is slower for it, and its build can take more: with 78 percent one took 42 GB of memory and 13 minutes at the link in place of 28 GB and 8 (GitHub #1841). Record it again (docs/releasing.md, \"The counted profile\").\n", .{least});
    if (kept.gone.len > 0) try text.print(arena, "the most of the others, in percent of all counts:\n", .{});
    for (kept.gone) |counted| try text.print(arena, "{d:>6.2}  {s}\n", .{ 100.0 * @as(f64, @floatFromInt(counted.total())) / @as(f64, @floatFromInt(kept.counts)), counted.bare[0..@min(counted.bare.len, 150)] });
    return text.items;
}

/// What a report says of the profile's age. Without a profile the build writes
/// why there is none (build.zig).
const Age = enum { fits, too_old, no_profile };

fn ageOf(report: []const u8) Age {
    if (counted_bar.percentOf(report) == null) return .no_profile;
    return if (std.mem.indexOf(u8, report, too_old) == null and std.mem.indexOf(u8, report, by_use.too_old) == null) .fits else .too_old;
}

/// What each reader of a report looks for: the check, the daily performance
/// report, and the nightly's notes (tools/release/notes.zig `countedText`).
const too_old = "\nTOO OLD: less than ";

fn runCheck(arena: Allocator, io: Io, args: []const []const u8) !u8 {
    if (args.len == 0) fail("check: name the report", .{});
    const report = read(arena, io, args[0]);
    std.debug.print("counted_profile: {s}", .{report});
    return if (ageOf(report) == .fits or option(args, "warn") != null) 0 else 1;
}

// ----------------------------------------------------------------------------
// Tests.

/// `names` as a program's functions.
fn functionsNamed(arena: Allocator, names: []const []const u8) !Functions {
    var functions: Functions = .{};
    for (names) |name| try functions.add(arena, name);
    functions.sort();
    return functions;
}

test "a function's name without the numbers that Zig gave it" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    try testing.expectEqualStrings("dom.node.append", try withoutNumbers(arena, "dom.node.append"));
    try testing.expectEqualStrings("walk__func_.step__anon_", try withoutNumbers(arena, "walk__func_123.step__anon_45"));
    try testing.expectEqualStrings("map.Map(u8,__struct_).get", try withoutNumbers(arena, "map.Map(u8,__struct_9065).get"));
    // No number of Zig's: a name of its own, and one that ends there.
    try testing.expectEqualStrings("a__other_12", try withoutNumbers(arena, "a__other_12"));
    try testing.expectEqualStrings("a__anon_", try withoutNumbers(arena, "a__anon_"));
}

test "functions that share a name stand in the order of their numbers" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const functions = try functionsNamed(state.allocator(), &.{ "end__struct_1000", "end__struct_99", "end__struct_100", "alone", "end__struct_99" });
    try testing.expectEqual(4, functions.count());
    const group = functions.groups.get("end__struct_").?.items;
    try testing.expectEqual(3, group.len);
    try testing.expectEqualStrings("end__struct_99", group[0]);
    try testing.expectEqualStrings("end__struct_100", group[1]);
    try testing.expectEqualStrings("end__struct_1000", group[2]);
}

const small: Profile = .{ .target = "x86_64-linux", .commit = "0123456789abcdef0123456789abcdef01234567", .functions = &.{
    .{ .name = "end__struct_", .bare = "end__struct_", .rank = 0, .of = 2, .shape = 0xabc, .counts = &.{ 10, 0 } },
    .{ .name = "end__struct_", .bare = "end__struct_", .rank = 1, .of = 2, .shape = 0xabc, .counts = &.{ 1, 7 } },
    .{ .name = "gone", .bare = "gone", .shape = 5, .counts = &.{100} },
    .{ .name = "same", .bare = "same", .shape = 0xffffffffffffffff, .counts = &.{ 1000, 900, 100 } },
} };

test "a profile's text says what the profile says" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var out: Io.Writer.Allocating = .init(arena);
    try writeProfile(&out.writer, small);
    try testing.expectEqualStrings("crane counted profile 1\n" ++
        "target: x86_64-linux\n" ++
        "commit: 0123456789abcdef0123456789abcdef01234567\n" ++
        "functions: 4\n" ++
        "end__struct_\t1/2\tabc\t10 0\n" ++
        "end__struct_\t2/2\tabc\t1 7\n" ++
        "gone\t1/1\t5\t100\n" ++
        "same\t1/1\tffffffffffffffff\t1000 900 100\n", out.written());
    try testing.expectEqualDeep(small, try parseProfile(arena, out.written()));
}

test "a text that is no profile, or a profile cut short, is refused" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const head = "crane counted profile 1\ntarget: t\ncommit: c\nfunctions: 1\n";
    try testing.expectError(error.NotAProfile, parseProfile(arena, "main:1:2\n 1: 3\n"));
    try testing.expectError(error.NotAProfile, parseProfile(arena, "crane counted profile 2\ntarget: t\ncommit: c\nfunctions: 0\n"));
    try testing.expectError(error.BadLine, parseProfile(arena, head));
    try testing.expectError(error.BadLine, parseProfile(arena, head ++ "f\t1/1\tzz\t1\n"));
    try testing.expectError(error.BadLine, parseProfile(arena, head ++ "f\t2/1\ta\t1\n"));
    try testing.expectError(error.BadLine, parseProfile(arena, head ++ "f\t1/1\ta\t\n"));
    try testing.expectError(error.BadLine, parseProfile(arena, head ++ "f\t1/1\ta\t1 2\ng\t1/1\ta\t1\n"));
    try testing.expectEqual(1, (try parseProfile(arena, head ++ "f\t1/1\ta\t1 2\n")).functions.len);
}

test "a profile's list of what runs when stands behind its counts, and one without a list has none" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var with = small;
    with.by_use = &.{ .{ .use = .start, .name = "same", .of = 1 }, .{ .use = .three, .name = "malloc" } };
    var out: Io.Writer.Allocating = .init(arena);
    try writeProfile(&out.writer, with);
    try testing.expect(std.mem.endsWith(u8, out.written(), "\nby use: 2\nstart\tsame\t1/1\nthree\tmalloc\n"));
    try testing.expectEqualDeep(with, try parseProfile(arena, out.written()));
    try testing.expectEqual(0, (try parseProfile(arena, out.written()[0..std.mem.indexOf(u8, out.written(), "by use: ").?])).by_use.len);
    // Cut short, and more than it says.
    try testing.expectError(error.BadLine, parseProfile(arena, out.written()[0 .. out.written().len - "some\tmalloc\n".len]));
    try testing.expectError(error.BadLine, parseProfile(arena, try std.mem.concat(arena, u8, &.{ out.written(), "some\tfree\n" })));
}

test "a profile says what each page did most, and one from before says nothing of it" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    for ([_][]const by_use.Listed{ &.{}, &.{.{ .use = .start, .name = "same", .rank = 0, .of = 1 }} }) |list| {
        var with = small;
        with.by_use = list;
        with.pages = &.{ .{ .name = "own/events.html", .shares = &.{ .{ .function = 3, .millionths = 110_000 }, .{ .function = 0, .millionths = 2000 } } }, .{ .name = "wpt/dom/a b.html", .shares = &.{} } };
        var out: Io.Writer.Allocating = .init(arena);
        try writeProfile(&out.writer, with);
        try testing.expectEqualDeep(with, try parseProfile(arena, out.written()));
        // A function that the profile does not have, a number too few, and a page too few.
        for ([_][2][]const u8{ .{ " 3:110000", " 4:110000" }, .{ " 3:110000", " 3" }, .{ "pages: 2\n", "pages: 3\n" } }) |wrong|
            try testing.expectError(error.BadLine, parseProfile(arena, try std.mem.replaceOwned(u8, arena, out.written(), wrong[0], wrong[1])));
    }
}

test "a profile's list of the functions that run stands at its end, with another list before it and without" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    for ([_][]const by_use.Listed{ &.{}, &.{.{ .use = .start, .name = "same", .rank = 0, .of = 1 }} }) |list| {
        var with = small;
        with.by_use = list;
        with.seen = .{ .runs = &.{ "end__struct_321", "of.what(.{ .it = 1 })" }, .known = &.{ 1, 0xfe } };
        var out: Io.Writer.Allocating = .init(arena);
        try writeProfile(&out.writer, with);
        try testing.expect(std.mem.endsWith(u8, out.written(), "\nwhat runs: 2\nend__struct_321\nof.what(.{ .it = 1 })\nof functions: 00000001000000fe\n"));
        try testing.expectEqualDeep(with, try parseProfile(arena, out.written()));
        try testing.expectError(error.BadLine, parseProfile(arena, out.written()[0 .. out.written().len - "of.what(.{ .it = 1 })\nof functions: 00000001000000fe\n".len]));
    }
}

test "what runs is every function that ran, and what they are made of" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const functions = try functionsNamed(arena, &.{ "loop__func_7", "loop__func_12", "seldom", "v8_Object_Get" });
    const index: what_runs.Index = .{
        .names = &.{ "loop__func_12", "add", "loop__func_7", "seldom", "of_seldom", "never", "of_never" },
        .functions = &.{ &.{ 0, 1 }, &.{2}, &.{ 3, 4 }, &.{ 5, 6 } },
    };
    // One of them ran once.
    const counted = [_]Counted{
        .{ .name = "loop__func_7", .bare = "loop__func_", .rank = 0, .of = 2, .shape = 1, .counts = &.{ 4000, 500 } },
        .{ .name = "loop__func_12", .bare = "loop__func_", .rank = 1, .of = 2, .shape = 1, .counts = &.{ 40000, 1 } },
        .{ .name = "seldom", .bare = "seldom", .shape = 2, .counts = &.{1} },
        .{ .name = "v8_Object_Get", .bare = "v8_Object_Get", .shape = 3, .counts = &.{9000} },
    };
    const names = try whatRuns(arena, index, &counted, &functions);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "add", "loop__func_12", "loop__func_7", "of_seldom", "seldom" }), names);
    try testing.expectEqual(@as(usize, 0), (try whatRuns(arena, index, &.{}, &functions)).len);
}

test "each function gets its own counts under the number that it has today" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const fitted = try fit(arena, small, &try functionsNamed(arena, &.{ "same", "new", "end__struct_4001", "end__struct_321" }));
    try testing.expectEqual(3, fitted.records.len);
    try testing.expectEqualStrings("end__struct_321", fitted.records[0].name);
    try testing.expectEqualSlices(u64, &.{ 10, 0 }, fitted.records[0].counts);
    try testing.expectEqualStrings("end__struct_4001", fitted.records[1].name);
    try testing.expectEqualSlices(u64, &.{ 1, 7 }, fitted.records[1].counts);
    try testing.expectEqualStrings("same", fitted.records[2].name);
    try testing.expectEqual(0, fitted.given[2].len);
}

test "a function that has its name still gets its own counts, whatever came beside it, and one that changed is among the others" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // The names of a release say what the functions do.
    const before: Profile = .{ .target = "x", .commit = "y", .functions = &.{
        .{ .name = "loop__func_500", .bare = "loop__func_", .rank = 0, .of = 3, .shape = 1, .counts = &.{5} },
        .{ .name = "loop__func_900", .bare = "loop__func_", .rank = 2, .of = 3, .shape = 1, .counts = &.{9} },
    } };
    // One came in front of them: neither gets another one's counts, and it gets none.
    const more = try fit(arena, before, &try functionsNamed(arena, &.{ "loop__func_100", "loop__func_500", "loop__func_700", "loop__func_900" }));
    try testing.expectEqual(2, more.records.len);
    for (more.records, [_][]const u8{ "loop__func_500", "loop__func_900" }, [_]u64{ 5, 9 }) |record, name, count| {
        try testing.expectEqualStrings(name, record.name);
        try testing.expectEqualSlices(u64, &.{count}, record.counts);
    }
    // The second one has changed. Its counts are for those that nobody knows, and the optimizer
    // takes them where the shape is right.
    const changed = try fit(arena, before, &try functionsNamed(arena, &.{ "loop__func_500", "loop__func_700", "loop__func_800" }));
    try testing.expectEqual(1, changed.given[0].len);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "loop__func_700", "loop__func_800" }), changed.given[1]);
    // Its text has the names, and they are read back with the names without numbers.
    var out: Io.Writer.Allocating = .init(arena);
    try writeProfile(&out.writer, before);
    try testing.expectEqualDeep(before, try parseProfile(arena, out.written()));
}

test "where another number of functions share a name today, each gets the counts of all" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const fitted = try fit(arena, small, &try functionsNamed(arena, &.{ "end__struct_1", "end__struct_2", "end__struct_3" }));
    try testing.expectEqual(3, fitted.records.len);
    for (fitted.records) |record| try testing.expectEqualSlices(u64, &.{ 11, 7 }, record.counts);
    // Of two shapes, both: the optimizer takes the one that the function has.
    const two: Profile = .{ .target = "", .commit = "", .functions = &.{
        .{ .name = "f__anon_", .bare = "f__anon_", .rank = 0, .of = 2, .shape = 1, .counts = &.{3} },
        .{ .name = "f__anon_", .bare = "f__anon_", .rank = 1, .of = 2, .shape = 2, .counts = &.{ 4, 5 } },
    } };
    const both = try fit(arena, two, &try functionsNamed(arena, &.{"f__anon_7"}));
    try testing.expectEqual(2, both.records.len);
    try testing.expectEqual(1, both.records[0].shape);
    try testing.expectEqual(2, both.records[1].shape);
}

test "what is left of a profile: neither the functions that are gone nor those of another shape" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const fitted = try fit(arena, small, &try functionsNamed(arena, &.{ "same", "end__struct_1", "end__struct_2" }));
    var refused: std.StringHashMapUnmanaged(void) = .empty;
    const whole = try measure(arena, small, fitted, &refused);
    try testing.expectEqual(4, whole.functions);
    try testing.expectEqual(3, whole.functions_kept);
    try testing.expectEqual(10 + 8 + 100 + 2000, whole.counts);
    try testing.expectEqual(10 + 8 + 2000, whole.counts_kept);
    try testing.expectEqual(1, whole.gone.len);
    try testing.expectEqualStrings("gone", whole.gone[0].bare);
    try refused.put(arena, "same", {});
    const less = try measure(arena, small, fitted, &refused);
    try testing.expectEqual(2, less.functions_kept);
    // The heavier one first.
    try testing.expectEqual(2, less.gone.len);
    try testing.expectEqualStrings("same", less.gone[0].bare);
    try testing.expectEqualStrings("gone", less.gone[1].bare);
    try testing.expectApproxEqAbs(100.0 * 18.0 / 2118.0, less.percent(), 0.0001);
    try testing.expectEqual(0, (Fit{}).percent());
}

test "what each page has lost is the functions that are gone, and the one that lost the most says when to record again" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var with = small;
    const gone: u32 = for (small.functions, 0..) |f, i| (if (std.mem.eql(u8, f.bare, "gone")) break @intCast(i)) else unreachable;
    const same: u32 = for (small.functions, 0..) |f, i| (if (std.mem.eql(u8, f.bare, "same")) break @intCast(i)) else unreachable;
    with.pages = &.{
        .{ .name = "own/events.html", .shares = &.{ .{ .function = gone, .millionths = 110_000 }, .{ .function = same, .millionths = 500_000 }, .{ .function = gone, .millionths = 31_000 } } },
        .{ .name = "own/forms.html", .shares = &.{.{ .function = same, .millionths = 900_000 }} },
        .{ .name = "wpt/dom/a.html", .shares = &.{.{ .function = gone, .millionths = 23_000 }} },
    };
    const fitted = try fit(arena, with, &try functionsNamed(arena, &.{ "same", "end__struct_1", "end__struct_2" }));
    const refused: std.StringHashMapUnmanaged(void) = .empty;
    const kept = try measure(arena, with, fitted, &refused);
    try testing.expectEqual(3, kept.pages.len);
    try testing.expectEqualStrings("own/events.html", kept.pages[2].page);
    try testing.expectApproxEqAbs(14.1, kept.pages[2].percent, 0.0001);
    try testing.expectApproxEqAbs(2.3, kept.pages[1].percent, 0.0001);

    // Nearly all of the counts are there, and one page has lost what it did most.
    for ([_]struct { f64, bool }{ .{ 14.1, true }, .{ 10, true }, .{ 9.9, false } }) |most| {
        const fits: Fit = .{ .functions = 4, .functions_kept = 4, .counts = 1000, .counts_kept = 980, .pages = &.{ .{ .percent = 0, .page = "own/forms.html" }, .{ .percent = 2.3, .page = "wpt/dom/a.html" }, .{ .percent = most[0], .page = "own/events.html" } } };
        const text = try reportText(arena, with, fits, counted_bar.least_percent);
        try testing.expect(std.mem.find(u8, text, try std.fmt.allocPrint(arena, "\nthe training page that has lost the most: {d:.1} percent of what it does, own/events.html; the middle one of 3: 2.3 percent\n", .{most[0]})) != null);
        try testing.expectEqual(most[0], counted_bar.pageOf(text).?);
        try testing.expectEqual(most[1], counted_bar.isDue(text));
        try testing.expectEqual(@as(Age, if (most[1]) .too_old else .fits), ageOf(text));
        try testing.expectEqual(98, counted_bar.percentOf(text).?);
    }
    // A profile that says nothing of pages is asked for its counts alone.
    const old = try reportText(arena, small, .{ .functions = 4, .functions_kept = 4, .counts = 1000, .counts_kept = 970 }, counted_bar.least_percent);
    try testing.expectEqual(null, counted_bar.pageOf(old));
    try testing.expect(!counted_bar.isDue(old));
    try testing.expect(counted_bar.isDue(try reportText(arena, small, .{ .functions = 4, .functions_kept = 4, .counts = 1000, .counts_kept = 969 }, counted_bar.least_percent)));
    try testing.expect(!counted_bar.isDue("no counted profile: none has been recorded for x86_64-macos yet (GitHub #790)\n"));
}

test "the optimizer names the functions whose counts it refuses" {
    try testing.expectEqualStrings("direct.Fast(Event,\"a b\"[0..3]).call", refusedIn("ld.lld: warning: ld-temp.o: function control flow change detected (hash mismatch) direct.Fast(Event,\"a b\"[0..3]).call Hash = 742261418966908927 up to 12 count discarded").?);
    try testing.expectEqual(null, refusedIn("ld.lld: error: undefined symbol: x"));
    try testing.expectEqual(null, refusedIn(""));
}

/// The counts that an indexed profile has for `name` and `shape`, as the
/// optimizer looks them up (llvm/include/llvm/Support/OnDiskHashTable.h
/// `find`).
fn lookUp(file: []const u8, name: []const u8, shape: u64, counts: []u64) ?[]u64 {
    const word = struct {
        fn at(bytes: []const u8, offset: u64) u64 {
            return std.mem.readInt(u64, bytes[@intCast(offset)..][0..8], .little);
        }
    }.at;
    const table = word(file, 4 * 8);
    const key = keyOf(name);
    var place = word(file, table + 16 + (key & (word(file, table) - 1)) * 8);
    if (place == 0) return null;
    const items = std.mem.readInt(u16, file[@intCast(place)..][0..2], .little);
    place += 2;
    for (0..items) |_| {
        const hash, const name_len, const data_len = .{ word(file, place), word(file, place + 8), word(file, place + 16) };
        place += 24;
        const said = file[@intCast(place)..][0..@intCast(name_len)];
        var at = place + name_len;
        const end = at + data_len;
        place = end;
        if (hash != key or !std.mem.eql(u8, said, name)) continue;
        while (at < end) {
            const this, const len = .{ word(file, at), word(file, at + 8) };
            at += 16;
            if (this == shape) {
                for (counts[0..@intCast(len)], 0..) |*c, i| c.* = word(file, at + i * 8);
                return counts[0..@intCast(len)];
            }
            at += len * 8 + 8;
        }
    }
    return null;
}

test "the indexed profile answers for every function, under both names that a link gives it" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // Enough of them that buckets hold several.
    const records = try arena.alloc(Record, 700);
    for (records, 0..) |*record, i| record.* = .{ .name = try std.fmt.allocPrint(arena, "function.{d:0>4}", .{i / 2}), .shape = i, .counts = try arena.dupe(u64, &.{ i, i * i, 7 }) };
    var out: Io.Writer.Allocating = .init(arena);
    try writeIndexed(testing.allocator, records, &out.writer);
    const file = out.written();
    try testing.expectEqualStrings("\xfflprofi\x81", file[0..8]);
    try testing.expectEqual(0, std.mem.readInt(u64, file[4 * 8 ..][0..8], .little) % 8);
    var counts: [3]u64 = undefined;
    for (records) |record| {
        try testing.expectEqualSlices(u64, record.counts, lookUp(file, record.name, record.shape, &counts).?);
        try testing.expectEqualSlices(u64, record.counts, lookUp(file, try std.fmt.allocPrint(arena, "ld-temp.o;{s}", .{record.name}), record.shape, &counts).?);
        try testing.expectEqual(null, lookUp(file, record.name, 9999, &counts));
    }
    try testing.expectEqual(null, lookUp(file, "function.0350", 700, &counts));
}

test "the summary says how often the coldest block of each share of the counts runs" {
    const words = try summaryOf(testing.allocator, &.{
        .{ .name = "a", .shape = 1, .counts = &.{ 10, 900, 80 } },
        .{ .name = "b", .shape = 1, .counts = &.{ 10, 0 } },
    });
    try testing.expectEqualSlices(u64, &.{ 6, 16, 2, 5, 10, 900, 900, 1000 }, words[0..8]);
    // 1 % of the counts: one block that ran 900 times is enough.
    try testing.expectEqualSlices(u64, &.{ 10_000, 900, 1 }, words[8..11]);
    // 95 %: the one of 80 as well. 99 %: both of 10, which count as one step.
    try testing.expectEqualSlices(u64, &.{ 950_000, 80, 2 }, words[8 + 10 * 3 ..][0..3]);
    try testing.expectEqualSlices(u64, &.{ 990_000, 10, 4 }, words[8 + 11 * 3 ..][0..3]);
    try testing.expectEqualSlices(u64, &.{ 999_999, 10, 4 }, words[8 + 15 * 3 ..][0..3]);
}

const Format = enum { elf, macho };

/// A program of `format` with the two sections of a recording program:
/// counters from `address` on, and `records` behind them.
fn programFile(arena: Allocator, format: Format, address: u64, counters: usize, records: []const FunctionData) ![]const u8 {
    if (format == .macho) return machOFile(arena, address, counters, records);
    const elf = std.elf;
    const names = "\x00.shstrtab\x00__llvm_prf_cnts\x00__llvm_prf_data\x00";
    const data = std.mem.sliceAsBytes(records);
    var out: Io.Writer.Allocating = .init(arena);
    var head = std.mem.zeroes(elf.Elf64_Ehdr);
    head.e_ident[0..4].* = elf.MAGIC.*;
    head.e_shentsize = @sizeOf(elf.Elf64_Shdr);
    head.e_shnum = 4;
    head.e_shstrndx = 1;
    head.e_shoff = @sizeOf(elf.Elf64_Ehdr) + names.len + data.len;
    var sections = std.mem.zeroes([4]elf.Elf64_Shdr);
    sections[1] = std.mem.zeroInit(elf.Elf64_Shdr, .{ .sh_name = 1, .sh_offset = @sizeOf(elf.Elf64_Ehdr), .sh_size = names.len });
    sections[2] = std.mem.zeroInit(elf.Elf64_Shdr, .{ .sh_name = 11, .sh_type = @backingInt(elf.SHT.NOBITS), .sh_addr = address, .sh_size = counters * 8 });
    sections[3] = std.mem.zeroInit(elf.Elf64_Shdr, .{ .sh_name = 27, .sh_addr = address + counters * 8, .sh_offset = @sizeOf(elf.Elf64_Ehdr) + names.len, .sh_size = data.len });
    try out.writer.writeAll(std.mem.asBytes(&head));
    try out.writer.writeAll(names);
    try out.writer.writeAll(data);
    try out.writer.writeAll(std.mem.sliceAsBytes(&sections));
    return out.written();
}

fn machOFile(arena: Allocator, address: u64, counters: usize, records: []const FunctionData) ![]const u8 {
    const macho = std.macho;
    const data = std.mem.sliceAsBytes(records);
    const commands = @sizeOf(macho.uuid_command) + @sizeOf(macho.segment_command_64) + 2 * @sizeOf(macho.section_64);
    const at = @sizeOf(macho.mach_header_64) + commands;
    const segment: [16]u8 = "__DATA".* ++ @as([10]u8, @splat(0));
    var sections: [2]macho.section_64 = @splat(std.mem.zeroes(macho.section_64));
    for (&sections, [_][15]u8{ "__llvm_prf_cnts".*, "__llvm_prf_data".* }) |*section, name| {
        section.segname = segment;
        section.sectname = name ++ [_]u8{0};
    }
    sections[0].addr = address;
    sections[0].size = counters * 8;
    sections[0].flags = macho.S_ZEROFILL;
    sections[1].addr = address + counters * 8;
    sections[1].size = data.len;
    sections[1].offset = at;
    var out: Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll(std.mem.asBytes(&macho.mach_header_64{ .cputype = macho.CPU_TYPE_ARM64, .filetype = macho.MH_EXECUTE, .ncmds = 2, .sizeofcmds = commands }));
    try out.writer.writeAll(std.mem.asBytes(&std.mem.zeroInit(macho.uuid_command, .{ .cmd = .UUID, .cmdsize = @sizeOf(macho.uuid_command) })));
    try out.writer.writeAll(std.mem.asBytes(&std.mem.zeroInit(macho.segment_command_64, .{ .cmd = .SEGMENT_64, .cmdsize = commands - @sizeOf(macho.uuid_command), .segname = segment, .nsects = 2 })));
    try out.writer.writeAll(std.mem.sliceAsBytes(&sections));
    try out.writer.writeAll(data);
    return out.written();
}

test "the counters of two processes are added up, each counting for as much as the other" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const address = 0x212340;
    var records: [3]FunctionData = undefined;
    // Five counters: two of `hot`, two of a function behind a number, one of a function that never runs.
    for (&records, [_][]const u8{ "hot", "ld-temp.o;step__anon_12", "never" }, [_]u32{ 2, 2, 1 }, [_]u64{ 0, 2, 4 }, 0..) |*record, name, len, first, i| {
        record.* = std.mem.zeroes(FunctionData);
        record.name = keyOf(name);
        record.shape = 100 + i;
        record.counters_len = len;
        record.counters = @as(i64, @intCast(address + first * 8)) - @as(i64, @intCast(address + 5 * 8 + i * @sizeOf(FunctionData)));
    }
    const program = try readProgram(arena, try programFile(arena, .elf, address, 5, &records));
    try testing.expectEqual(5 * 8, program.bytes);
    try testing.expectEqual(3, program.functions.len);
    // A Mach-O program says the same.
    try testing.expectEqualDeep(program, try readProgram(arena, try programFile(arena, .macho, address, 5, &records)));

    var tally: Tally = try .init(arena, program);
    // The pages of a process say themselves where in them the counters stand:
    // an arm64 Mac has pages four times as large as those of an Intel Mac's
    // program that runs on it.
    const pages = try arena.alloc(u8, 16 * 1024);
    for ([_][5]u64{ .{ 3_000_000, 0, 1_000_000, 0, 0 }, .{ 0, 0, 0, 500_000_000, 0 } }, [_]usize{ 0x2340, 0x340 }, [_][]const u8{ "81-0-9024.counters", "82-0-832.counters" }) |counters, first, name| {
        @memset(pages, 0xaa);
        for (counters, 0..) |c, i| std.mem.writeInt(u64, pages[first + i * 8 ..][0..8], c, .little);
        try testing.expect(tally.add(program, name, pages, 1000));
    }
    // One that did nothing, a file of another program, and what is no such file.
    @memset(pages, 0);
    try testing.expect(!tally.add(program, "83-0-832.counters", pages, 1000));
    try testing.expect(!tally.add(program, "84-0-832.counters", pages[0..840], 1000));
    try testing.expect(!tally.add(program, "84-0-90000.counters", pages, 1000));
    for ([_][]const u8{ "crane.functions", "85.counters", "85-0-x.counters", "85-0-8" }) |name| try testing.expectEqual(null, firstCounter(name));

    const functions = try functionsNamed(arena, &.{ "hot", "never", "step__anon_12", "step__anon_9" });
    const counted = try tally.functionsOf(arena, program, &functions);
    try testing.expectEqual(2, counted.len);
    try testing.expectEqualStrings("hot", counted[0].bare);
    try testing.expectEqualSlices(u64, &.{ 750, 0 }, counted[0].counts);
    try testing.expectEqualStrings("step__anon_", counted[1].bare);
    try testing.expectEqual(1, counted[1].rank);
    try testing.expectEqual(2, counted[1].of);
    try testing.expectEqual(101, counted[1].shape);
    try testing.expectEqualSlices(u64, &.{ 250, 1000 }, counted[1].counts);
}

test "each process below a group's directory is a page by its folder's name, with what it did most" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const io = testing.io;
    const address = 0x212340;
    var records: [3]FunctionData = undefined;
    for (&records, [_][]const u8{ "hot", "ld-temp.o;step__anon_12", "of_the_engine" }, 0..) |*record, name, i| {
        record.* = std.mem.zeroes(FunctionData);
        record.name = keyOf(name);
        record.shape = 100 + i;
        record.counters_len = 1;
        record.counters = @as(i64, @intCast(address + i * 8)) - @as(i64, @intCast(address + 3 * 8 + i * @sizeOf(FunctionData)));
    }
    const program = try readProgram(arena, try programFile(arena, .elf, address, 3, &records));
    var dir = testing.tmpDir(.{ .iterate = true });
    defer dir.cleanup();
    const file = try arena.alloc(u8, 4096);
    for ([_][]const u8{ "todomvc/81-0-64.counters", "wpt/dom/a.html/82-0-64.counters", "wpt/dom/a.html/83-0-64.counters", "wpt/dom/b.html/84-0-64.counters" }, [_][3]u64{ .{ 900_000, 99_000, 1000 }, .{ 0, 4_000_000, 1_000_000 }, .{ 7, 0, 0 }, .{ 5_000_000, 9999, 0 } }) |name, counters| {
        @memset(file, 0);
        for (counters, 0..) |c, i| std.mem.writeInt(u64, file[64 + i * 8 ..][0..8], c, .little);
        try dir.dir.createDirPath(io, std.fs.path.dirname(name).?);
        try dir.dir.writeFile(io, .{ .sub_path = name, .data = file });
    }
    const path = try dir.dir.realPathFileAlloc(io, ".", arena);
    var tally: Tally = try .init(arena, program);
    var ran: std.ArrayList(Ran) = .empty;
    // The one that did nothing is no page.
    try testing.expectEqual(1, try addDirectory(arena, io, try std.fs.path.join(arena, &.{ path, "todomvc" }), program, &tally, 1, &ran));
    try testing.expectEqual(2, try addDirectory(arena, io, try std.fs.path.join(arena, &.{ path, "wpt" }), program, &tally, 1, &ran));
    const functions = try functionsNamed(arena, &.{ "hot", "step__anon_12" });
    const counted = try tally.functionsOf(arena, program, &functions);
    const pages = try pagesOf(arena, program, counted, ran.items);
    try testing.expectEqualDeep(@as([]const Page, &.{
        .{ .name = "todomvc/81", .shares = &.{ .{ .function = 0, .millionths = 900_000 }, .{ .function = 1, .millionths = 99_000 } } },
        // What the engine's adapter did is none of the compiler's functions.
        .{ .name = "wpt/dom/a.html", .shares = &.{.{ .function = 1, .millionths = 800_000 }} },
        // A five hundredth is the least that is written down.
        .{ .name = "wpt/dom/b.html", .shares = &.{.{ .function = 0, .millionths = 998_004 }} },
    }), pages);
}

test "a file that is no recording program is refused" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    try testing.expectError(error.NotAProgram, readProgram(arena, "#!/bin/sh\n"));
    try testing.expectError(error.NotAProgram, readProgram(arena, "\x7fELF"));
    // A record whose counters lie outside the counters.
    var record = std.mem.zeroes(FunctionData);
    record.counters_len = 9;
    record.counters = -8;
    for ([_]Format{ .elf, .macho }) |format| try testing.expectError(error.NotAProgram, readProgram(arena, try programFile(arena, format, 0x1000, 1, &.{record})));
    const whole = try programFile(arena, .macho, 0x1000, 1, &.{std.mem.zeroes(FunctionData)});
    try testing.expectError(error.NotAProgram, readProgram(arena, whole[0 .. whole.len - 1]));
    try testing.expectError(error.NotAProgram, readProgram(arena, whole[0..100]));
}

test "a link that wrote Mach-O objects ends with one error of its own, and any other is a failure" {
    const last = "ld.lld: error: /dev/null.lto.o: not an ELF file";
    var alone: Unread = .{};
    try testing.expect(!alone.isAll(1));
    try testing.expect(!alone.expects("ld.lld: warning: something else"));
    try testing.expect(alone.expects(last));
    try testing.expect(alone.isAll(1));
    try testing.expect(!alone.isAll(139));
    var beside: Unread = .{};
    try testing.expect(!beside.expects("ld.lld: error: undefined symbol: x"));
    try testing.expect(beside.expects(last));
    try testing.expect(!beside.isAll(1));
}

test "a build says that its profile is too old when three in a hundred of its counts are gone (GitHub #1703, #2680)" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    for ([_]struct { u64, Age }{ .{ 805, .too_old }, .{ 969, .too_old }, .{ 970, .fits }, .{ 1000, .fits } }) |c| {
        const kept: Fit = .{ .functions = 4, .functions_kept = 3, .counts = 1000, .counts_kept = c[0], .gone = &.{} };
        const text = try reportText(state.allocator(), small, kept, counted_bar.least_percent);
        try testing.expectEqual(c[1], ageOf(text));
        // And who else reads the report reads the same share.
        try testing.expectEqual(@as(f64, @floatFromInt(c[0])) / 10, counted_bar.percentOf(text).?);
    }
    try testing.expectEqual(null, counted_bar.percentOf("no counted profile: -Dcounted-profile=none\n"));
}

test "the warning of an old profile says what it can cost the build as well, and one that fits says nothing of it (GitHub #1703)" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const old = try reportText(state.allocator(), small, .{ .functions = 4, .functions_kept = 3, .counts = 1000, .counts_kept = 780, .gone = &.{} }, counted_bar.least_percent);
    // A measured case, and named as one: it was not every old profile's.
    for ([_][]const u8{ "The program is slower for it", "its build can take more", "42 GB of memory and 13 minutes at the link in place of 28 GB and 8", "GitHub #1841", "record it again" }) |said|
        try testing.expect(std.ascii.findIgnoreCase(old, said) != null);
    const new = try reportText(state.allocator(), small, .{ .functions = 4, .functions_kept = 4, .counts = 1000, .counts_kept = 1000, .gone = &.{} }, counted_bar.least_percent);
    try testing.expectEqual(null, std.mem.indexOf(u8, new, "slower"));
    try testing.expectEqual(null, std.mem.indexOf(u8, new, "GB"));
}

test "a profile keeps its counts under another list" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var dir = testing.tmpDir(.{ .iterate = true });
    defer dir.cleanup();
    const io = testing.io;
    try dir.dir.createDirPath(io, "calls");
    for ([_][2][]const u8{ .{ "calls/at-rest", "_ZN2v83New\nmain\n" }, .{ "calls/shop.html", "walk__anon_9\n" }, .{ "functions", "main\nwalk__anon_4\nwalk__anon_9\n" } }) |file|
        try dir.dir.writeFile(io, .{ .sub_path = file[0], .data = file[1] });
    const path = try dir.dir.realPathFileAlloc(io, ".", arena);
    const had: Profile = .{ .target = "aarch64-linux", .commit = "abc", .functions = &.{.{ .name = "main", .bare = "main", .shape = 7, .counts = &.{ 3, 4 } }}, .by_use = &.{.{ .use = .start, .name = "_ZN2v83Old" }} };
    var text: Io.Writer.Allocating = .init(arena);
    try writeProfile(&text.writer, had);
    try dir.dir.writeFile(io, .{ .sub_path = "old", .data = text.written() });
    var args: [4][]const u8 = undefined;
    for (&args, [_][2][]const u8{ .{ "profile", "old" }, .{ "functions", "functions" }, .{ "lists", "calls" }, .{ "out", "new" } }) |*arg, said| arg.* = try std.fmt.allocPrint(arena, "--{s}={s}/{s}", .{ said[0], path, said[1] });
    try testing.expectEqual(0, try runRelist(arena, io, &args));
    const now = try parseProfile(arena, try dir.dir.readFileAlloc(io, "new", arena, .limited(1 << 20)));
    try testing.expectEqualDeep(had.functions, now.functions);
    try testing.expectEqualDeep(@as([]const by_use.Listed, &.{ .{ .use = .start, .name = "_ZN2v83New" }, .{ .use = .start, .name = "main", .of = 1 }, .{ .use = .most, .name = "walk__anon_", .rank = 1, .of = 2 } }), now.by_use);
}

test "a run is for one of the first uses or a training page's, by its file's name" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var dir = testing.tmpDir(.{});
    defer dir.cleanup();
    for ([_][2][]const u8{ .{ "at-rest", "main\nmalloc\n" }, .{ "first-open", "main\ndraw\n" }, .{ "first-markdown", "write\n" }, .{ "leave-first", "free\n" }, .{ "net.html", "main\nfetch\n" }, .{ "session-shop.html", "ask\n" } }) |file|
        try dir.dir.writeFile(testing.io, .{ .sub_path = file[0], .data = file[1] });
    const runs = try runsIn(arena, testing.io, try dir.dir.realPathFileAlloc(testing.io, ".", arena));
    try testing.expectEqual(2, runs.fronts[0].len);
    try testing.expectEqual(3, runs.fronts[1].len);
    try testing.expectEqual(0, runs.fronts[2].len + runs.fronts[3].len);
    try testing.expectEqualStrings("free", runs.fronts[4][0]);
    try testing.expectEqual(2, runs.pages.len);
    try testing.expectEqual(3, runs.pages[0].len + runs.pages[1].len);
}

test "the linker is told a name of Zig's as one argument" {
    var buffer: [64]u8 = undefined;
    var w: Io.Writer = .fixed(&buffer);
    try writeKept(&w, "a.Of(.{ .x = \"y\\\" }).run");
    try testing.expectEqualStrings("-u\n\"a.Of(.{ .x = \\\"y\\\\\\\" }).run\"\n", w.buffered());
}

test "a report says its share, and another text says none" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const kept: Fit = .{ .functions = 4, .functions_kept = 3, .counts = 1000, .counts_kept = 987, .gone = &.{.{ .name = "gone", .bare = "gone", .shape = 7, .counts = &.{ 9, 4 } }} };
    const text = try reportText(state.allocator(), small, kept, 98.7);
    try testing.expectEqual(98.7, counted_bar.percentOf(text).?);
    try testing.expect(std.mem.endsWith(u8, text, "\nthe most of the others, in percent of all counts:\n  1.30  gone\n"));
    try testing.expectEqual(null, counted_bar.percentOf("no such report\n"));
    // What is asked for is enough; less than that is said, and nothing else changes.
    try testing.expectEqual(.fits, ageOf(text));
    const old = try reportText(state.allocator(), small, kept, 99);
    try testing.expectEqual(.too_old, ageOf(old));
    try testing.expectEqual(98.7, counted_bar.percentOf(old).?);
    try testing.expectEqual(.no_profile, ageOf("no counted profile: -Dcounted-profile=none\n"));
    const arena = state.allocator();
    // The counts may be today's and the list of what runs when of last month.
    try testing.expectEqual(.fits, ageOf(try std.mem.concat(arena, u8, &.{ text, try by_use.reportText(arena, null, .{}) })));
    const functions = try functionsNamed(arena, &.{});
    const gone: by_use.Wanted = try .init(arena, &.{.{ .use = .start, .name = "gone" }}, &functions);
    try testing.expectEqual(.too_old, ageOf(try std.mem.concat(arena, u8, &.{ text, try by_use.reportText(arena, &gone, .{}) })));
}
