//! lint-narrow-counts: a number of fewer than 32 bits that is counted up says what holds it, as a ratchet.
//!
//! A release build of Crane stops at an overflow as a Debug build does. What a page, a server or a client can count up has no bound but the memory, and a
//! number of 8 or of 16 bits is soon at its end: whoever counts in one says what holds it, or what happens to one too many.
//!
//! What is flagged, in src/**/*.zig through std.zig.Tokenizer, outside `test` blocks:
//!   * `name += ...`, `name[...] += ...` and `name + <number>`, where the file declares `name` - a field, a variable, a parameter - and only as an integer
//!     narrower than 32 bits;
//!   * `@intCast(...)` of a length, a count or an index - `x.len`, `x.count()`, a name of `indexes` - to such an integer: in `@as(u8, ...)`, in the declaration
//!     of one, or given to such a name.
//!
//! Not seen: a name that the same file declares with a wider type too, or as a variable with no type said, and the type of another file's field or parameter. It
//! is a net with holes, and no proof.
//!
//! Free: a use with a line `// fits: <what holds it>` directly above it, and what says by itself what happens to one too many: `+|=` and `+|`, `+%=`,
//! `std.math.cast`, `std.math.add`, `@min` in the same parentheses. Say what holds it and where: "the array has 16 places, asked above". "A page has never
//! so many" is no reason.
//!
//! Not scanned: src/webidl/codegen/, the generator, which runs at build time; src/webidl/impls_tmp/, its stubs; files of tests.
//!
//! A ratchet: tools/narrow_counts_baseline.txt records how many uses each file has, `path count`. One more fails; the baseline only goes down:
//!
//!   zig build lint-narrow-counts                  (part of `zig build test`)
//!   zig build lint-narrow-counts -- --list        every use, with its line
//!   zig build lint-narrow-counts -- --update      record fewer

const std = @import("std");
const stdout_stream = @import("stdout_stream.zig");

const Allocator = std.mem.Allocator;
const Tag = std.zig.Token.Tag;

const scanned_root = "src";
const exempt_prefixes = [_][]const u8{ "src/webidl/codegen/", "src/webidl/impls_tmp/" };

pub const baseline_path = "tools/narrow_counts_baseline.txt";
/// The marker that says what holds the use on the line below it.
pub const marker = "// fits:";

/// Names of an index or a count, as they are given to an `@intCast` by themselves.
const indexes = [_][]const u8{ "i", "j", "k", "n", "index", "at", "place", "position", "depth", "count", "number", "total" };

/// Whether `path` (from the repo root, `/`-separated) is held to the rule.
pub fn isScanned(path: []const u8) bool {
    if (!std.mem.endsWith(u8, path, ".zig") or !std.mem.startsWith(u8, path, scanned_root ++ "/")) return false;
    if (std.mem.indexOf(u8, path, ".zig-cache/") != null) return false;
    for (exempt_prefixes) |prefix| if (std.mem.startsWith(u8, path, prefix)) return false;
    const name = std.fs.path.basenamePosix(path);
    return !std.mem.endsWith(u8, name, "_test.zig") and !std.mem.startsWith(u8, name, "test_");
}

/// One use: its 1-based line, what is counted up or how long a list is cast, and whether a marker says what holds it.
pub const Use = struct {
    line: usize,
    name: []const u8,
    marked: bool,
};

/// Whether `text` is an integer type narrower than 32 bits; null where it is none at all. (`u1` counts nothing.)
fn isNarrow(text: []const u8) ?bool {
    if (std.mem.eql(u8, text, "usize") or std.mem.eql(u8, text, "isize") or std.mem.startsWith(u8, text, "c_")) return false;
    if (text.len < 2 or (text[0] != 'u' and text[0] != 'i')) return null;
    const bits = std.fmt.parseInt(u16, text[1..], 10) catch return null;
    return bits > 1 and bits < 32;
}

const File = struct {
    source: [:0]const u8,
    /// Every token outside `test` blocks.
    tags: std.ArrayList(Tag) = .empty,
    locs: std.ArrayList(std.zig.Token.Loc) = .empty,
    names: std.StringHashMapUnmanaged(Name) = .empty,

    /// What the file says of a name.
    const Name = struct {
        /// Every integer type that it is given is narrow.
        narrow: bool = true,
        /// It is an integer itself somewhere, and a list of them.
        is_one: bool = false,
        is_list: bool = false,
        /// A variable has it with no type said (`const end = ...`, `|end|`): where it stands by itself nobody knows which one it is.
        untyped: bool = false,
    };

    fn init(arena: Allocator, source: [:0]const u8) Allocator.Error!File {
        var self: File = .{ .source = source };
        var tokenizer = std.zig.Tokenizer.init(source);
        var depth: usize = 0;
        // A `test` began at this depth, and ends with the brace that comes back to it.
        var in_test: ?usize = null;
        while (true) {
            const token = tokenizer.next();
            if (token.tag == .eof) break;
            switch (token.tag) {
                .keyword_test => if (in_test == null) {
                    in_test = depth;
                    continue;
                },
                .l_brace => depth += 1,
                .r_brace => {
                    depth -|= 1;
                    if (in_test) |from| if (depth == from) {
                        in_test = null;
                        continue;
                    };
                },
                else => {},
            }
            if (in_test != null) continue;
            try self.tags.append(arena, token.tag);
            try self.locs.append(arena, token.loc);
        }
        for (self.tags.items, 0..) |tag, i| {
            if (tag != .identifier) continue;
            const before = if (i == 0) .eof else self.at(i - 1);
            const is_untyped = (before == .keyword_const or before == .keyword_var) and self.at(i + 1) == .equal or before == .pipe and (self.at(i + 1) == .pipe or self.at(i + 1) == .comma) or
                before == .comma and self.at(i + 1) == .pipe;
            const narrow = if (is_untyped) null else if (self.at(i + 1) == .colon) isNarrow(self.typeAt(i + 2) orelse continue) orelse continue else continue;
            const known = try self.names.getOrPut(arena, self.text(i));
            if (!known.found_existing) known.value_ptr.* = .{};
            const name = known.value_ptr;
            if (narrow) |is_narrow| {
                name.narrow = name.narrow and is_narrow;
                const is_list = self.isListAt(i + 2);
                name.is_one = name.is_one or !is_list;
                name.is_list = name.is_list or is_list;
            } else name.untyped = true;
        }
        return self;
    }

    fn at(self: *const File, i: usize) Tag {
        return if (i < self.tags.items.len) self.tags.items[i] else .eof;
    }

    fn text(self: *const File, i: usize) []const u8 {
        return self.source[self.locs.items[i].start..self.locs.items[i].end];
    }

    /// The name of the type that begins at `i`, past `?`, `*`, `const` and the brackets of an array or a slice.
    fn typeAt(self: *const File, from: usize) ?[]const u8 {
        var i = from;
        while (true) switch (self.at(i)) {
            .question_mark, .asterisk, .keyword_const => i += 1,
            .l_bracket => i = (self.closing(i) orelse return null) + 1,
            .identifier => return self.text(i),
            else => return null,
        };
    }

    /// Whether the type that begins at `i` is an array's, a slice's or a pointer's to many.
    fn isListAt(self: *const File, from: usize) bool {
        var i = from;
        while (self.at(i) == .question_mark or self.at(i) == .asterisk or self.at(i) == .keyword_const) i += 1;
        return self.at(i) == .l_bracket;
    }

    /// The bracket that closes the one at `i`.
    fn closing(self: *const File, from: usize) ?usize {
        var depth: usize = 0;
        for (self.tags.items[from..], from..) |tag, i| switch (tag) {
            .l_paren, .l_bracket, .l_brace => depth += 1,
            .r_paren, .r_bracket, .r_brace => {
                depth -= 1;
                if (depth == 0) return i;
            },
            else => {},
        };
        return null;
    }

    /// The name of a narrow integer whose value ends before `end`: `name`, `a.name`, `name[...]`, `name.*`.
    fn narrowBefore(self: *const File, end: usize) ?usize {
        const i = self.nameBefore(end) orelse return null;
        const name = self.names.get(self.text(i)) orelse return null;
        if (!name.narrow or (name.untyped and (i == 0 or self.at(i - 1) != .period))) return null;
        const is_place = for (i + 1..end) |at_| {
            if (self.at(at_) == .l_bracket) break true;
        } else false;
        return if (if (is_place) name.is_list else name.is_one) i else null;
    }

    fn nameBefore(self: *const File, end: usize) ?usize {
        var i = end;
        while (i != 0) {
            i -= 1;
            switch (self.at(i)) {
                .period_asterisk => {},
                .r_bracket => {
                    var depth: usize = 1;
                    while (depth != 0) {
                        if (i == 0) return null;
                        i -= 1;
                        switch (self.at(i)) {
                            .r_bracket => depth += 1,
                            .l_bracket => depth -= 1,
                            else => {},
                        }
                    }
                },
                .identifier => return i,
                else => return null,
            }
        }
        return null;
    }

    /// Whether what stands before the `@intCast` at `i` is a narrow integer's: `@as(u8, `, `name: u8 = ` or `name = `.
    fn goesToNarrow(self: *const File, i: usize) bool {
        if (i < 2) return false;
        switch (self.at(i - 1)) {
            .comma => return i >= 4 and self.at(i - 4) == .builtin and std.mem.eql(u8, self.text(i - 4), "@as") and isNarrow(self.text(i - 2)) == true,
            .equal => {
                if (self.at(i - 2) == .identifier and i >= 3 and self.at(i - 3) == .colon) return isNarrow(self.text(i - 2)) == true;
                return self.narrowBefore(i - 1) != null;
            },
            else => return false,
        }
    }

    /// The length, the count or the index that is between the parentheses at `open`, unless something there bounds it.
    fn countIn(self: *const File, open: usize) ?[]const u8 {
        const end = self.closing(open) orelse return null;
        var found: ?[]const u8 = null;
        for (open + 1..end) |i| switch (self.at(i)) {
            .builtin => if (std.mem.eql(u8, self.text(i), "@min")) return null,
            .ampersand, .percent => return null,
            .identifier => {
                const own = self.text(i);
                const is_member = self.at(i - 1) == .period;
                if (is_member and std.mem.eql(u8, own, "len") or is_member and std.mem.eql(u8, own, "count") and self.at(i + 1) == .l_paren) found = own;
                if (end == open + 2) for (indexes) |name| if (std.mem.eql(u8, own, name)) {
                    found = own;
                };
            },
            else => {},
        };
        return found;
    }
};

/// Every use in `source`.
pub fn uses(arena: Allocator, source: [:0]const u8) Allocator.Error![]const Use {
    const file: File = try .init(arena, source);
    var found: std.ArrayList(Use) = .empty;
    var line: usize = 1;
    var counted: usize = 0;
    for (file.tags.items, file.locs.items, 0..) |tag, loc, i| {
        const name = switch (tag) {
            .plus_equal => file.text(file.narrowBefore(i) orelse continue),
            // (What is added in hexadecimal is added to a code point or to an address.)
            .plus => if (file.at(i + 1) != .number_literal or std.mem.startsWith(u8, file.text(i + 1), "0x")) continue else file.text(file.narrowBefore(i) orelse continue),
            .builtin => name: {
                if (!std.mem.eql(u8, file.text(i), "@intCast") or !file.goesToNarrow(i)) continue;
                break :name file.countIn(i + 1) orelse continue;
            },
            else => continue,
        };
        line += std.mem.count(u8, source[counted..loc.start], "\n");
        counted = loc.start;
        try found.append(arena, .{ .line = line, .name = name, .marked = markedAbove(source, loc.start) });
    }
    return found.items;
}

/// Whether the line above the one that `place` is in is a marker with a reason, or the last of some comment lines that begin with one.
fn markedAbove(source: []const u8, place: usize) bool {
    var start = if (std.mem.lastIndexOfScalar(u8, source[0..place], '\n')) |nl| nl + 1 else 0;
    while (start != 0) {
        const end = start - 1;
        start = if (std.mem.lastIndexOfScalar(u8, source[0..end], '\n')) |nl| nl + 1 else 0;
        const above = std.mem.trim(u8, source[start..end], " \t\r");
        if (std.mem.startsWith(u8, above, marker)) return std.mem.trim(u8, above[marker.len..], " \t").len > 0;
        if (!std.mem.startsWith(u8, above, "//")) return false;
    }
    return false;
}

// ============================================================================
// The baseline
// ============================================================================

/// How many unmarked uses each file has.
pub const Counts = std.StringHashMapUnmanaged(u64);

pub fn parseBaseline(arena: Allocator, text: []const u8) !Counts {
    var counts: Counts = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        const last_space = std.mem.lastIndexOfScalar(u8, line, ' ') orelse return error.BadBaseline;
        try counts.put(arena, try arena.dupe(u8, line[0..last_space]), std.fmt.parseInt(u64, line[last_space + 1 ..], 10) catch return error.BadBaseline);
    }
    return counts;
}

const header =
    \\# Numbers of fewer than 32 bits that are counted up in src/ with no word of what holds them, by file: path count
    \\# (tools/lint_narrow_counts.zig). A release build stops at an overflow, and what a page can count up has no bound.
    \\# A ratchet: `zig build lint-narrow-counts`, part of `zig build test`, fails on one more in a file. Say `// fits: <what
    \\# holds it>` above it, or count wider, or with `+|=` or std.math.cast. After taking some away: `zig build
    \\# lint-narrow-counts -- --update`. Never raise it by hand.
    \\
;

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

pub fn formatBaseline(arena: Allocator, counts: *const Counts) ![]u8 {
    var keys: std.ArrayList([]const u8) = .empty;
    var it = counts.keyIterator();
    while (it.next()) |key| try keys.append(arena, key.*);
    std.mem.sort([]const u8, keys.items, {}, lessThan);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, header);
    for (keys.items) |key| try out.print(arena, "{s} {d}\n", .{ key, counts.get(key).? });
    return out.items;
}

/// The files of `current` that `baseline` lacks or records fewer uses of.
pub fn regressions(arena: Allocator, baseline: *const Counts, current: *const Counts) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = current.iterator();
    while (it.next()) |entry| if (entry.value_ptr.* > (baseline.get(entry.key_ptr.*) orelse 0)) try out.append(arena, entry.key_ptr.*);
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

fn total(counts: *const Counts) u64 {
    var sum: u64 = 0;
    var it = counts.valueIterator();
    while (it.next()) |count| sum += count.*;
    return sum;
}

// ============================================================================
// The tool
// ============================================================================

const Site = struct { path: []const u8, use: Use };

fn scan(arena: Allocator, io: std.Io, dir: std.Io.Dir, current: *Counts, sites: *std.ArrayList(Site)) !usize {
    var marked: usize = 0;
    var root = try dir.openDir(io, scanned_root, .{ .iterate = true });
    defer root.close(io);
    var walker = try root.walk(arena);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ scanned_root, entry.path });
        std.mem.replaceScalar(u8, path, '\\', '/');
        if (!isScanned(path)) continue;
        const source = try dir.readFileAllocOptions(io, path, arena, .limited(64 << 20), .of(u8), 0);
        for (try uses(arena, source)) |use| {
            if (use.marked) {
                marked += 1;
                continue;
            }
            const count = try current.getOrPut(arena, path);
            count.value_ptr.* = if (count.found_existing) count.value_ptr.* + 1 else 1;
            try sites.append(arena, .{ .path = path, .use = use });
        }
    }
    return marked;
}

fn usage() noreturn {
    std.debug.print("usage: lint_narrow_counts [--update | --list]\n", .{});
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    var arena_state = std.heap.ArenaAllocator.init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;

    var update = false;
    var list = false;
    var args = try init.minimal.args.iterateAllocator(arena);
    defer args.deinit();
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--update")) update = true else if (std.mem.eql(u8, arg, "--list")) list = true else usage();
    }

    const cwd = std.Io.Dir.cwd();
    var current: Counts = .empty;
    var sites: std.ArrayList(Site) = .empty;
    const marked = try scan(arena, io, cwd, &current, &sites);

    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = stdout_stream.writer(io, &stdout_buf);
    const out = &stdout_writer.interface;
    defer out.flush() catch {};

    if (list) {
        for (sites.items) |site| try out.print("{s}:{d}: {s}\n", .{ site.path, site.use.line, site.use.name });
        return;
    }

    const baseline_text: ?[]const u8 = cwd.readFileAlloc(io, baseline_path, arena, .limited(16 << 20)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    var baseline = if (baseline_text) |text| try parseBaseline(arena, text) else Counts.empty;
    const worse = try regressions(arena, &baseline, &current);

    if (update) {
        // The first record takes what there is; after it, only fewer.
        if (baseline_text != null and worse.len > 0) {
            for (worse) |path| try out.print("lint-narrow-counts: refusing to record {s} ({d} uses, {d} before)\n", .{ path, current.get(path).?, baseline.get(path) orelse 0 });
            try out.flush();
            std.process.exit(1);
        }
        try cwd.writeFile(io, .{ .sub_path = baseline_path, .data = try formatBaseline(arena, &current) });
        try out.print("lint-narrow-counts: recorded {d} use(s) in {d} file(s) in {s}\n", .{ total(&current), current.count(), baseline_path });
        return;
    }

    if (worse.len > 0) {
        for (worse) |path| for (sites.items) |site| if (std.mem.eql(u8, site.path, path)) {
            try out.print("{s}:{d}: error: '{s}' is counted in fewer than 32 bits, and a release build stops at one too many: say what holds it in a line `{s} <what, and where>` above, or count wider, or with `+|=` or std.math.cast\n", .{ site.path, site.use.line, site.use.name, marker });
        };
        for (worse) |path| try out.print("\nlint-narrow-counts: {s} has {d}, and {s} records {d}", .{ path, current.get(path).?, baseline_path, baseline.get(path) orelse 0 });
        try out.writeByte('\n');
        try out.flush();
        std.process.exit(1);
    }
    try out.print("lint-narrow-counts: {d} narrow count(s) in {d} file(s) of src/, none above the baseline ({d}); {d} with what holds it.\n", .{ total(&current), current.count(), total(&baseline), marked });
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

fn expectUses(source: [:0]const u8, expected: []const Use) !void {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const found = try uses(arena_state.allocator(), source);
    errdefer for (found) |use| std.debug.print("{d}: {s}\n", .{ use.line, use.name });
    try testing.expectEqual(expected.len, found.len);
    for (expected, found) |want, got| {
        try testing.expectEqual(want.line, got.line);
        try testing.expectEqualStrings(want.name, got.name);
        try testing.expectEqual(want.marked, got.marked);
    }
}

test "what is counted up in a narrow integer is found: a variable, a field, a place of an array, one that a pointer is to" {
    try expectUses(
        \\const S = struct { depth: u8 = 0, used: [4]u16, wide: u32 = 0 };
        \\fn f(s: *S, room: *u16) void {
        \\    var behind: u8 = 0;
        \\    behind += @intFromBool(g());
        \\    s.depth += 1;
        \\    s.used[h(1, 2)] += 2;
        \\    room.* += 1;
        \\    s.wide += 1;
        \\    call(s.depth + 1);
        \\}
    , &.{
        .{ .line = 4, .name = "behind", .marked = false },
        .{ .line = 5, .name = "depth", .marked = false },
        .{ .line = 6, .name = "used", .marked = false },
        .{ .line = 7, .name = "room", .marked = false },
        .{ .line = 9, .name = "depth", .marked = false },
    });
}

test "a length, a count or an index that is cast to a narrow integer is found" {
    try expectUses(
        \\const S = struct { rank: u16, size: u32 };
        \\fn f(list: []const u8, map: Map) S {
        \\    const a: u8 = @intCast(list.len);
        \\    const b = @as(u16, @intCast(map.count() - 1));
        \\    for (list, 0..) |_, i| use(.{ .rank = @intCast(i) });
        \\    const c: u32 = @intCast(list.len);
        \\    const d: u8 = @intCast(c >> 24);
        \\    const room = alloc(u8, @intCast(list.len));
        \\    return .{ .rank = b, .size = @intCast(list.len) };
        \\}
    , &.{
        .{ .line = 3, .name = "len", .marked = false },
        .{ .line = 4, .name = "count", .marked = false },
        .{ .line = 5, .name = "i", .marked = false },
    });
}

test "what says by itself what happens to one too many is free, and so is a name that the file has in two widths" {
    try expectUses(
        \\fn f(list: []const u8) void {
        \\    var narrow: u8 = 0;
        \\    narrow +|= 1;
        \\    narrow +%= 1;
        \\    narrow = std.math.cast(u8, list.len) orelse 255;
        \\    narrow = @intCast(@min(list.len, 255));
        \\    narrow = @intCast(list.len % 8);
        \\    narrow -= 1;
        \\}
        \\fn g() void {
        \\    var both: u8 = 0;
        \\    both += 1;
        \\}
        \\fn h(both: usize) void {}
    , &.{});
}

test "a pointer to many is no number, a name with no type said is not known, and a code point is not counted" {
    try expectUses(
        \\const S = struct { end: u16, c: u8 };
        \\fn f(to: [*]u8, cp: u21, s: *S) void {
        \\    to += 1;
        \\    to[2] += 1;
        \\    const end = find();
        \\    use(end + 1, cp + 0x20, s.end + 1);
        \\    if (at()) |c| use(c + 1);
        \\}
    , &.{
        .{ .line = 4, .name = "to", .marked = false },
        .{ .line = 6, .name = "end", .marked = false },
    });
}

test "a line above that says what holds it marks a use; an empty one does not, nor one further up" {
    try expectUses(
        \\fn f() void {
        \\    var a: u8 = 0;
        \\    // fits: the array has 16 places, asked above.
        \\    a += 1;
        \\    // fits:
        \\    a += 1;
        \\    // fits: no more than sixteen of them,
        \\    // for the loop ends there.
        \\    a += 1;
        \\    // fits: too far
        \\
        \\    a += 1;
        \\}
    , &.{
        .{ .line = 4, .name = "a", .marked = true },
        .{ .line = 6, .name = "a", .marked = false },
        .{ .line = 9, .name = "a", .marked = true },
        .{ .line = 12, .name = "a", .marked = false },
    });
}

test "a test block, a comment and a text are no code, and what is behind a test block is" {
    try expectUses(
        \\// behind: u8, and behind += 1
        \\const text = "x: u8 = 0; x += 1";
        \\test "t" {
        \\    var x: u8 = 0;
        \\    if (true) {
        \\        x += 1;
        \\    }
        \\}
        \\fn f(y: u8) u8 {
        \\    return y + 1;
        \\}
    , &.{.{ .line = 10, .name = "y", .marked = false }});
}

test "the baseline: one more use in a file regresses, fewer or the same do not" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var baseline = try parseBaseline(arena, "# header\nsrc/a.zig 2\nsrc/b.zig 3\nsrc/gone.zig 1\n");
    var current: Counts = .empty;
    try current.put(arena, "src/a.zig", 3);
    try current.put(arena, "src/b.zig", 1);
    try current.put(arena, "src/new.zig", 1);
    const worse = try regressions(arena, &baseline, &current);
    try testing.expectEqual(@as(usize, 2), worse.len);
    try testing.expectEqualStrings("src/a.zig", worse[0]);
    try testing.expectEqualStrings("src/new.zig", worse[1]);
    var again = try parseBaseline(arena, try formatBaseline(arena, &current));
    try testing.expectEqual(@as(u64, 5), total(&again));
    try testing.expectError(error.BadBaseline, parseBaseline(arena, "src/a.zig\n"));
}

test "src/ is scanned, but for the generator, its stubs, files of tests and caches" {
    try testing.expect(isScanned("src/dom/style/layout_fonts.zig"));
    try testing.expect(isScanned("src/platform/kit/sfnt/pairs.zig"));
    try testing.expect(!isScanned("src/webidl/codegen/generator.zig"));
    try testing.expect(!isScanned("src/webidl/impls_tmp/Node.zig"));
    try testing.expect(!isScanned("src/platform/kit/html_layout/depth_test.zig"));
    try testing.expect(!isScanned("src/platform/kit/html_layout/test_tree.zig"));
    try testing.expect(!isScanned("tests/html/x_test.zig"));
    try testing.expect(!isScanned("src/.zig-cache/o/x.zig"));
}
