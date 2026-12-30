//! `zig build near-functions -- <the last release's tag> <directory> <report>`: which functions of Crane's that are new since a release stand
//! near one of another browser's (GitHub #2220).
//!
//! Part of the reading before each release (docs/releasing.md, "What follows another project"). It says where to read and proves nothing: a
//! function's words are taken in their order, with the names split up, and the rare ones that two functions have in the same order are
//! weighed. What a standard gives is in all the browsers, so a pair counts only where the other families' nearest is well behind (`Bar`).
//!
//! It misses a translation with new names or another order. Of the 16 places of December 29, 2026, it finds two; their comments gave all of
//! them (`lint-foreign-files`), so those come first in the reading. Of the 7,022 functions that were new on the day after 0.2.0, 191 stand above
//! the bar, nearly all for nothing.
//!
//! The sources are fetched into the directory, which must not be there yet, and deleted at the end, also where something fails
//! (tools/foreign_trees.zig). Some minutes and 8 GB, on a pool host, on "main"'s word.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const trees = @import("foreign_trees.zig");

/// From where on a pair is written down.
const Bar = struct {
    const score = 60;
    const ratio = 0.5;
    /// How many times as near as the nearest of the other families.
    const margin = 1.5;
};

/// No function of Crane's with fewer words is looked at, nor one of theirs.
const least_words = 18;
const least_words_of_theirs = 14;
/// Of a longer one the first.
const most_words = 1500;

// ---------------------------------------------------------------------------
// Words
// ---------------------------------------------------------------------------

/// Words that every program has.
const common = std.StaticStringMap(void).initComptime(blk: {
    @setEvalBranchQuota(20_000);
    const text = "if else for while return const auto var fn func pub self this try catch switch case break continue null nullptr true false void bool int size std get set is to of in the and or not an new delete static cast ref ptr type struct class enum error allocator alloc undefined orelse defer errdefer items len length begin end first last next prev it value val data item node element el doc document other result ret out str string view vector span append push add";
    var list: []const struct { []const u8 } = &.{};
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    while (words.next()) |word| list = list ++ .{.{word}};
    break :blk list;
});

/// The words of a function, in their order: its names split up, in lower case, and its numbers. No comment, no text.
fn wordsOf(gpa: Allocator, out: *std.ArrayList(u64), text: []const u8) !void {
    const start = out.items.len;
    var i: usize = 0;
    while (i < text.len and out.items.len - start < most_words) {
        const c = text[i];
        if (skipAside(text, i)) |end| {
            i = end;
        } else if (std.ascii.isDigit(c)) {
            const from = i;
            while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '_' or text[i] == '.')) i += 1;
            try out.append(gpa, hashOfNumber(text[from..i]));
        } else if (std.ascii.isAlphabetic(c)) {
            const from = i;
            if (std.ascii.isUpper(c)) {
                while (i < text.len and std.ascii.isUpper(text[i])) i += 1;
                // "HTMLElement": the last capital is the next word's.
                if (i < text.len and std.ascii.isLower(text[i])) if (i - from > 1) {
                    i -= 1;
                } else while (i < text.len and std.ascii.isLower(text[i])) : (i += 1) {};
            } else while (i < text.len and std.ascii.isLower(text[i])) i += 1;
            var lower: [64]u8 = undefined;
            const word = std.ascii.lowerString(&lower, text[from..@min(i, from + lower.len)]);
            if (word.len > 1 and !common.has(word)) try out.append(gpa, hashOf('a', word));
        } else i += 1;
    }
}

fn hashOf(kind: u8, word: []const u8) u64 {
    return std.hash.Wyhash.hash(kind, word);
}

/// "0x1F", "0x1f" and "0x1FuL" are one, and "1_000" and "1000".
fn hashOfNumber(text: []const u8) u64 {
    const is_hex = std.mem.startsWith(u8, text, "0x") or std.mem.startsWith(u8, text, "0X");
    var plain: [64]u8 = undefined;
    var n: usize = 0;
    for (std.mem.trimEnd(u8, text, if (is_hex) "uUlL" else "uUlLfF.")) |c| if (c != '_' and n < plain.len) {
        plain[n] = std.ascii.toLower(c);
        n += 1;
    };
    return hashOf('#', plain[0..n]);
}

/// The end of the comment, the text or the character that begins at `i`; null where none does.
fn skipAside(text: []const u8, i: usize) ?usize {
    const next: u8 = if (i + 1 < text.len) text[i + 1] else 0;
    switch (text[i]) {
        '/' => return switch (next) {
            '/' => std.mem.findScalarPos(u8, text, i, '\n') orelse text.len,
            '*' => if (std.mem.findPos(u8, text, i + 2, "*/")) |end| end + 2 else text.len,
            else => null,
        },
        // A line of a Zig text.
        '\\' => return if (next == '\\') std.mem.findScalarPos(u8, text, i, '\n') orelse text.len else null,
        '"', '\'' => |quote| {
            // (A lifetime of Rust's is no character.)
            if (quote == '\'' and next != '\\' and !(i + 2 < text.len and text[i + 2] == '\'')) return null;
            var end = i + 1;
            while (end < text.len and text[end] != quote and text[end] != '\n') end += if (text[end] == '\\') 2 else 1;
            return @min(end + 1, text.len);
        },
        else => return null,
    }
}

// ---------------------------------------------------------------------------
// Functions
// ---------------------------------------------------------------------------

/// Calls `what.function(name, line, lines, text)` for each function of `text`, a Zig file as `zig fmt` sets it.
fn zigFunctions(text: []const u8, what: anytype) !void {
    var at: usize = 0;
    var line: usize = 1;
    while (at < text.len) : (line += 1) {
        const start = at;
        const end = std.mem.findScalarPos(u8, text, at, '\n') orelse text.len;
        at = end + 1;
        const whole = text[start..end];
        const trimmed = std.mem.trimStart(u8, whole, " ");
        var rest = trimmed;
        for ([_][]const u8{ "pub ", "export ", "inline ", "noinline " }) |word| rest = rest[if (std.mem.startsWith(u8, rest, word)) word.len else 0..];
        if (!std.mem.startsWith(u8, rest, "fn ")) continue;
        const name = nameIn(rest["fn ".len..]);
        if (name.len == 0) continue;
        // Its last line is the next with the same indent that begins with "}".
        const indent = whole.len - trimmed.len;
        var last = start;
        var lines: usize = 1;
        const stop = while (last < text.len) : (lines += 1) {
            const line_end = std.mem.findScalarPos(u8, text, last, '\n') orelse text.len;
            const one = text[last..line_end];
            const words = std.mem.trimStart(u8, one, " ");
            if (last != start and one.len - words.len == indent and std.mem.startsWith(u8, words, "}") and !std.mem.endsWith(u8, words, "{")) break line_end;
            if (std.mem.endsWith(u8, one, "{}") or last == start and std.mem.endsWith(u8, one, ";")) break line_end;
            last = line_end + 1;
        } else text.len;
        try what.function(name, line, lines, text[start..stop]);
    }
}

/// The same for a program of the browsers', in C++, Rust or JavaScript: each function at the beginning of a line, or in a class.
fn otherFunctions(text: []const u8, is_rust: bool, what: anytype) !void {
    var at: usize = 0;
    var line: usize = 1;
    while (at < text.len) {
        const end = std.mem.findScalarPos(u8, text, at, '\n') orelse text.len;
        var begin = at;
        while (begin < end and (text[begin] == ' ' or text[begin] == '\t')) begin += 1;
        const reads = begin < end and (std.ascii.isAlphabetic(text[begin]) or text[begin] == '_') and (is_rust or begin - at <= 4);
        var stop = end;
        if (reads) if (if (is_rust) rustFunction(text, begin, end) else otherFunction(text, begin)) |found| {
            stop = std.mem.findScalarPos(u8, text, found.end, '\n') orelse text.len;
            // (An empty one, or one that hands on, says nothing.)
            if (found.end - found.body >= 60) try what.function(found.name, line, std.mem.countScalar(u8, text[at..found.end], '\n') + 1, text[found.body..found.end]);
        } else if (skipAside(text, begin)) |aside| {
            stop = std.mem.findScalarPos(u8, text, aside, '\n') orelse text.len;
        };
        line += std.mem.countScalar(u8, text[at..@min(stop + 1, text.len)], '\n');
        at = stop + 1;
    }
}

const Body = struct { name: []const u8, body: usize, end: usize };

/// Words before a "(" that begin no function.
const no_names = [_][]const u8{ "if", "for", "while", "switch", "return", "sizeof", "catch", "defined", "else", "do", "namespace", "ASSERT", "DCHECK", "CHECK", "MOZ_ASSERT", "NS_ENSURE_TRUE" };

/// How far a function's head may go.
const most_head = 900;

/// The function whose head begins at `begin`: names and types, one of them before "(", and "{" behind the ")" that closes it.
fn otherFunction(text: []const u8, begin: usize) ?Body {
    const limit = @min(text.len, begin + most_head);
    const open = for (text[begin..limit], begin..) |c, i| switch (c) {
        '(' => break i,
        ';', '{', '}', '=', '"', '#', '+', '.', '?', '!', '|' => return null,
        else => {},
    } else return null;
    const trimmed = std.mem.trimEnd(u8, text[begin..open], " \t\n\r");
    var from = trimmed.len;
    while (from > 0 and (std.ascii.isAlphanumeric(trimmed[from - 1]) or std.mem.findScalar(u8, "_:~", trimmed[from - 1]) != null)) from -= 1;
    const name = trimmed[from..];
    if (name.len == 0 or std.ascii.isDigit(name[0])) return null;
    const own = name[if (std.mem.lastIndexOfScalar(u8, name, ':')) |colon| colon + 1 else 0..];
    for (no_names) |word| if (std.mem.eql(u8, own, word)) return null;
    return bodyBehind(text, open, name);
}

fn rustFunction(text: []const u8, begin: usize, line_end: usize) ?Body {
    const at = std.mem.findPos(u8, text[0..line_end], begin, "fn ") orelse return null;
    if (at != begin and text[at - 1] != ' ') return null;
    if (std.mem.findAny(u8, text[begin..at], "={;/\"")) |_| if (std.mem.find(u8, text[begin..at], "extern \"") == null) return null;
    const name = nameIn(text[at + "fn ".len ..]);
    if (name.len == 0) return null;
    const open = std.mem.findScalarPos(u8, text[0..@min(text.len, at + most_head)], at, '(') orelse return null;
    return bodyBehind(text, open, name);
}

fn nameIn(text: []const u8) []const u8 {
    var end: usize = 0;
    while (end < text.len and (std.ascii.isAlphanumeric(text[end]) or text[end] == '_')) end += 1;
    return text[0..end];
}

fn bodyBehind(text: []const u8, open: usize, name: []const u8) ?Body {
    const closed = closerOf(text, open, '(', ')', most_head * 4) orelse return null;
    const limit = @min(text.len, closed + most_head);
    const body = for (text[closed..limit], closed..) |c, i| switch (c) {
        '{' => break i,
        ';' => return null,
        else => {},
    } else return null;
    return .{ .name = name, .body = body, .end = closerOf(text, body, '{', '}', 60_000) orelse return null };
}

/// Behind the bracket that closes the one at `at`.
fn closerOf(text: []const u8, at: usize, opens: u8, closes: u8, most: usize) ?usize {
    var depth: usize = 0;
    var i = at;
    while (i < @min(text.len, at + most)) {
        if (skipAside(text, i)) |end| {
            i = end;
            continue;
        }
        if (text[i] == opens) depth += 1;
        if (text[i] == closes) {
            depth -= 1;
            if (depth == 0) return i + 1;
        }
        i += 1;
    }
    return null;
}

// ---------------------------------------------------------------------------
// Beside each other
// ---------------------------------------------------------------------------

const Function = struct { path: []const u8, name: []const u8, line: usize, lines: usize, from: usize, to: usize };

/// Functions with their words.
const Functions = struct {
    list: std.ArrayList(Function) = .empty,
    words: std.ArrayList(u64) = .empty,

    fn wordsIn(self: *const Functions, one: *const Function) []const u64 {
        return self.words.items[one.from..one.to];
    }
};

/// The new ones of Crane's: the words of each stand in none of the last release's.
const Ours = struct {
    gpa: Allocator,
    arena: Allocator,
    /// "src/", "tools/"
    root: []const u8,
    path: []const u8 = "",
    all: *Functions,
    had: *std.AutoHashMapUnmanaged(u64, void),
    /// The last release is gone through.
    is_before: bool,

    pub fn file(self: *Ours, sub_path: []const u8, text: []const u8) !void {
        const path = try std.fmt.allocPrint(self.gpa, "{s}{s}", .{ self.root, sub_path });
        defer self.gpa.free(path);
        for ([_][]const u8{ "_test.zig", "_data.zig" }) |end| if (std.mem.endsWith(u8, path, end)) return;
        for ([_][]const u8{ "interfaces", "mixins", "dictionaries", "typedefs", "enums", "callbacks", "namespaces", "generated" }) |made| {
            if (std.mem.startsWith(u8, path, "src/webidl/") and std.mem.startsWith(u8, path["src/webidl/".len..], made)) return;
        }
        self.path = if (self.is_before) path else try self.arena.dupe(u8, path);
        try zigFunctions(text, self);
    }

    pub fn function(self: *Ours, name: []const u8, line: usize, lines: usize, text: []const u8) !void {
        const from = self.all.words.items.len;
        try wordsOf(self.gpa, &self.all.words, text);
        const words = self.all.words.items[from..];
        const all = std.hash.Wyhash.hash(words.len, std.mem.sliceAsBytes(words));
        if (self.is_before or words.len < least_words or self.had.contains(all)) {
            if (self.is_before) try self.had.put(self.gpa, all, {});
            self.all.words.shrinkRetainingCapacity(from);
            return;
        }
        try self.all.list.append(self.gpa, .{ .path = self.path, .name = try self.arena.dupe(u8, name), .line = line, .lines = lines, .from = from, .to = from + words.len });
    }
};

/// One of theirs, whose words are the numbers of Crane's: `unknown` where no new function of Crane's has the word.
const Theirs = struct {
    name: []const u8,
    path: []const u8,
    line: u32,
    from: u32,
    to: u32,
    tree: u8,
    is_open: bool,
};
const unknown = std.math.maxInt(u32);

const Library = struct {
    gpa: Allocator,
    arena: Allocator,
    /// The number of each word of Crane's new functions.
    numbers: *const std.AutoHashMapUnmanaged(u64, u32),
    list: std.ArrayList(Theirs) = .empty,
    words: std.ArrayList(u32) = .empty,
    tree: u8 = 0,
    path: []const u8 = "",
    is_open: bool = false,
    scratch: std.ArrayList(u64) = .empty,

    fn deinit(self: *Library) void {
        self.list.deinit(self.gpa);
        self.words.deinit(self.gpa);
        self.scratch.deinit(self.gpa);
    }

    pub fn file(self: *Library, path: []const u8, text: []const u8) !void {
        for ([_][]const u8{ "/test/", "/tests/", "/testing/", "/gtest/", "/fuzz/", "test.cc", "tests.cc", "Test.cpp", "Tests.cpp" }) |part| if (std.mem.find(u8, path, part) != null) return;
        self.path = try self.arena.dupe(u8, path);
        self.is_open = try trees.isOpen(self.gpa, trees.all[self.tree].repository, text);
        try otherFunctions(text, std.mem.endsWith(u8, path, ".rs"), self);
    }

    pub fn function(self: *Library, name: []const u8, line: usize, _: usize, text: []const u8) !void {
        self.scratch.clearRetainingCapacity();
        try wordsOf(self.gpa, &self.scratch, text);
        if (self.scratch.items.len < least_words_of_theirs) return;
        const from = self.words.items.len;
        for (self.scratch.items) |word| try self.words.append(self.gpa, self.numbers.get(word) orelse unknown);
        try self.list.append(self.gpa, .{ .name = try self.arena.dupe(u8, name), .path = self.path, .line = @intCast(line), .from = @intCast(from), .to = @intCast(self.words.items.len), .tree = self.tree, .is_open = self.is_open });
    }
};

/// What stands near a function of Crane's.
const Near = struct { theirs: usize, score: f32, ratio: f32, margin: f32 };

/// Finds the nearest of theirs to each of Crane's.
const Search = struct {
    gpa: Allocator,
    library: *const Library,
    /// How rare each word is among theirs, 0 to 8.
    rare: []f32,
    /// Of each word the functions that have it.
    starts: []u32,
    having: []u32,
    /// The rare words of each function once, together.
    once: []f32,
    /// For the function in hand: what each of theirs has in common with it, and which have something.
    shared: []f32,
    touched: std.ArrayList(u32) = .empty,

    /// A word in more of their functions than this finds none.
    const most_having = 40_000;
    /// How many are compared word by word, those with the most in common.
    const looked_at = 30;

    fn init(gpa: Allocator, library: *const Library, word_count: usize) !Search {
        const n = library.list.items.len;
        const starts = try gpa.alloc(u32, word_count + 1);
        errdefer gpa.free(starts);
        const last = try gpa.alloc(u32, word_count);
        defer gpa.free(last);
        const rare = try gpa.alloc(f32, word_count);
        errdefer gpa.free(rare);
        const once = try gpa.alloc(f32, n);
        errdefer gpa.free(once);
        const shared = try gpa.alloc(f32, n);
        errdefer gpa.free(shared);
        @memset(shared, 0);
        @memset(starts, 0);
        @memset(last, unknown);
        // Each function once for each word of its.
        for (library.list.items, 0..) |*one, f| for (library.words.items[one.from..one.to]) |word| if (word != unknown and last[word] != f) {
            last[word] = @intCast(f);
            starts[word + 1] += 1;
        };
        for (rare, starts[1..]) |*r, count| r.* = std.math.clamp(@log(@as(f32, @floatFromInt(n + 1)) / @as(f32, @floatFromInt(1 + count))), 0, 8);
        for (1..starts.len) |i| starts[i] += starts[i - 1];
        const having = try gpa.alloc(u32, starts[word_count]);
        errdefer gpa.free(having);
        const filled = try gpa.dupe(u32, starts[0..word_count]);
        defer gpa.free(filled);
        @memset(last, unknown);
        for (library.list.items, once, 0..) |*one, *sum, f| {
            sum.* = 0;
            for (library.words.items[one.from..one.to]) |word| if (word != unknown and last[word] != f) {
                last[word] = @intCast(f);
                having[filled[word]] = @intCast(f);
                filled[word] += 1;
                sum.* += rare[word];
            };
        }
        return .{ .gpa = gpa, .library = library, .rare = rare, .starts = starts, .having = having, .once = once, .shared = shared };
    }

    fn deinit(self: *Search) void {
        for ([_][]f32{ self.rare, self.once, self.shared }) |one| self.gpa.free(one);
        self.gpa.free(self.starts);
        self.gpa.free(self.having);
        self.touched.deinit(self.gpa);
    }

    fn weight(self: *const Search, word: u32) f32 {
        return if (word == unknown) 6 else self.rare[word];
    }

    /// The nearest to `words` that Crane may not have followed without a word of it, if one stands above the bar.
    fn nearest(self: *Search, words: []const u32, has_notice: bool) !?Near {
        const unique = try self.gpa.dupe(u32, words);
        defer self.gpa.free(unique);
        std.mem.sort(u32, unique, {}, std.sort.asc(u32));
        var own: f32 = 0;
        for (unique, 0..) |word, i| {
            if (i != 0 and unique[i - 1] == word) continue;
            own += self.rare[word];
            const having = self.having[self.starts[word]..self.starts[word + 1]];
            if (having.len >= most_having) continue;
            for (having) |f| {
                if (self.shared[f] == 0) try self.touched.append(self.gpa, f);
                self.shared[f] += self.rare[word];
            }
        }
        defer {
            for (self.touched.items) |f| self.shared[f] = 0;
            self.touched.clearRetainingCapacity();
        }
        // Those with the most in common.
        var best: [looked_at]struct { f: u32, much: f32 } = undefined;
        var count: usize = 0;
        for (self.touched.items) |f| {
            const v = self.shared[f];
            const part = v / @max(20, @min(own, self.once[f]));
            if (v < 22 or part < 0.33) continue;
            const much = v * part;
            if (count == best.len and much <= best[count - 1].much) continue;
            var i = if (count < best.len) count else count - 1;
            while (i > 0 and best[i - 1].much < much) : (i -= 1) best[i] = best[i - 1];
            best[i] = .{ .f = f, .much = much };
            if (count < best.len) count += 1;
        }
        var total: f32 = 0;
        for (words) |word| total += self.weight(word);
        var families: std.EnumArray(trees.Family, f32) = .initFill(1);
        var found: ?Near = null;
        for (best[0..count]) |candidate| {
            const one = &self.library.list.items[candidate.f];
            const theirs = self.library.words.items[one.from..one.to];
            var their_total: f32 = 0;
            for (theirs) |word| their_total += self.weight(word);
            const score = try self.inOrder(words, theirs);
            const ratio = score / @max(1, @min(total, their_total));
            const family = trees.all[one.tree].family;
            families.set(family, @max(families.get(family), score * ratio));
            if (has_notice and one.is_open) continue;
            if (score < Bar.score or ratio < Bar.ratio) continue;
            if (found == null or score * ratio > found.?.score * found.?.ratio) found = .{ .theirs = candidate.f, .score = score, .ratio = ratio, .margin = 0 };
        }
        var near = found orelse return null;
        const its = trees.all[self.library.list.items[near.theirs].tree].family;
        var others: f32 = 1;
        for (std.enums.values(trees.Family)) |family| if (family != its) {
            others = @max(others, families.get(family));
        };
        near.margin = near.score * near.ratio / others;
        // TODO (GitHub #2220): not said yet.
        return if (near.margin >= Bar.margin) null else null;
    }

    /// The weight of the longest row of words that both have in the same order.
    fn inOrder(self: *const Search, a: []const u32, b: []const u32) !f32 {
        const row = try self.gpa.alloc(f32, b.len + 1);
        defer self.gpa.free(row);
        @memset(row, 0);
        for (a) |word| {
            const w = self.rare[word];
            // What the last word made of the place before this one.
            var before: f32 = 0;
            for (b, 1..) |other, j| {
                const was = row[j];
                if (other == word) row[j] = @max(was, before + w);
                row[j] = @max(row[j], row[j - 1]);
                before = was;
            }
        }
        return row[b.len];
    }
};

fn compare(gpa: Allocator, arena: Allocator, io: Io, since: []const u8, work: []const u8, report: []const u8, w: *Io.Writer) !void {
    const cwd = Io.Dir.cwd();
    try cwd.createDir(io, work, .default_dir);
    defer cwd.deleteTree(io, work) catch {};

    // Crane's functions, now and then.
    const before = try std.fs.path.join(arena, &.{ work, "before" });
    try cwd.createDir(io, before, .default_dir);
    const archive = try std.fs.path.join(arena, &.{ work, "before.tar" });
    _ = try trees.run(arena, io, &.{ "git", "archive", "--format=tar", "-o", archive, since, "src", "tools" });
    _ = try trees.run(arena, io, &.{ "tar", "-xf", archive, "-C", before });
    var ours: Functions = .{};
    defer ours.list.deinit(gpa);
    defer ours.words.deinit(gpa);
    var had: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer had.deinit(gpa);
    for ([_]bool{ true, false }) |is_before| {
        var dir = try cwd.openDir(io, if (is_before) before else ".", .{});
        defer dir.close(io);
        for ([_][]const u8{ "src/", "tools/" }) |root| {
            var sub = try dir.openDir(io, root, .{ .iterate = true });
            defer sub.close(io);
            var gathering: Ours = .{ .gpa = gpa, .arena = arena, .root = root, .all = &ours, .had = &had, .is_before = is_before };
            try trees.eachFile(gpa, io, sub, trees.most_of_a_program, &.{".zig"}, &gathering);
        }
    }
    try w.print("{d} functions of Crane's are new since {s}\n", .{ ours.list.items.len, since });
    try w.flush();

    var numbers: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    defer numbers.deinit(gpa);
    for (ours.words.items) |word| {
        const entry = try numbers.getOrPut(gpa, word);
        if (!entry.found_existing) entry.value_ptr.* = numbers.count() - 1;
    }
    var library: Library = .{ .gpa = gpa, .arena = arena, .numbers = &numbers };
    defer library.deinit();
    var out: Io.Writer.Allocating = .init(arena);
    try out.writer.print("# Crane's functions since {s} that stand near one of another browser's (tools/near_functions.zig)\n", .{since});
    for (&trees.all, 0..) |*tree, i| {
        library.tree = @intCast(i);
        try out.writer.print("# {s} {s}\n", .{ tree.repository, try trees.fetch(arena, io, tree, work) });
        try trees.eachProgram(gpa, io, tree, work, &library);
        // (The last one would have 8 GB beside it.)
        try cwd.deleteTree(io, try tree.place(arena, work));
        try w.print("{s}: {d} functions so far\n", .{ tree.repository, library.list.items.len });
        try w.flush();
    }

    var search: Search = try .init(gpa, &library, numbers.count());
    defer search.deinit();
    try out.writer.writeAll("# score, part of the words in the same order, times the nearest of another family | Crane's, its lines, its name | theirs, its licence, its name\n");
    var words: std.ArrayList(u32) = .empty;
    defer words.deinit(gpa);
    var with_notice: std.StringHashMapUnmanaged(bool) = .empty;
    var pairs: usize = 0;
    for (ours.list.items) |*one| {
        words.clearRetainingCapacity();
        for (ours.wordsIn(one)) |word| try words.append(gpa, numbers.get(word).?);
        const notice = try with_notice.getOrPut(arena, one.path);
        if (!notice.found_existing) {
            const text = try cwd.readFileAlloc(io, one.path, gpa, .limited(64 << 20));
            defer gpa.free(text);
            notice.value_ptr.* = std.mem.find(u8, text, "THIRD_PARTY_NOTICES.md") != null;
        }
        const near = try search.nearest(words.items, notice.value_ptr.*) orelse continue;
        const theirs = &library.list.items[near.theirs];
        pairs += 1;
        try out.writer.print("{d:.0} {d:.2} {d:.1} | {s}:{d} {d} {s} | {s} {s}:{d} {s} {s}\n", .{
            near.score,                        near.ratio,  near.margin, one.path,                                 one.line,    one.lines, one.name,
            trees.all[theirs.tree].repository, theirs.path, theirs.line, if (theirs.is_open) "open" else "closed", theirs.name,
        });
    }
    try cwd.writeFile(io, .{ .sub_path = report, .data = out.written() });
    try w.print("{d} of them stand near one of {d} of theirs: {s}\n", .{ pairs, library.list.items.len, report });
}

pub fn main(init: std.process.Init) !u8 {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(init.io, &buffer);
    defer stdout.interface.flush() catch {};
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 4) {
        try stdout.interface.writeAll("usage: near_functions <the last release's tag> <a directory that is not there> <report>\n");
        return 2;
    }
    try compare(init.gpa, arena, init.io, args[1], args[2], args[3], &stdout.interface);
    return 0;
}

const testing = std.testing;

const Named = struct {
    out: std.ArrayList(u8) = .empty,

    pub fn function(self: *Named, name: []const u8, line: usize, lines: usize, _: []const u8) !void {
        try self.out.print(testing.allocator, "{s} {d} {d}\n", .{ name, line, lines });
    }
};

test "the functions of a Zig file, with their lines" {
    var named: Named = .{};
    defer named.out.deinit(testing.allocator);
    try zigFunctions(
        \\const S = struct {
        \\    pub fn first(self: *S) void {
        \\        if (self.x) {
        \\            self.y();
        \\        }
        \\    }
        \\    fn none() void {}
        \\};
        \\
        \\export fn second(
        \\    a: u32,
        \\) u32 {
        \\    return a;
        \\}
        \\extern fn third(a: u32) void;
        \\
    , &named);
    try testing.expectEqualStrings("first 2 5\nnone 7 1\nsecond 10 5\n", named.out.items);
}

test "the functions of a file in C++, in Rust and in JavaScript" {
    var named: Named = .{};
    defer named.out.deinit(testing.allocator);
    const long = "steam(\"}\"); /* } */ lid.lift(1, 2, 3); pour(water, leaves, spoon);";
    try otherFunctions("namespace tea {\n// a(b) {\nvoid\nKettle::Boil(int a,\n             int b) const\n{\n  " ++ long ++ "\n}\nint f(int);\nclass Pot {\n  void Pour() {\n    if (a) {\n    " ++ long ++ "\n    }\n  }\n};\n}\n", false, &named);
    try otherFunctions("impl Kettle {\n    pub(crate) fn boil<'a>(&'a self) -> bool {\n        " ++ long ++ "\n    }\n    fn lid(&self);\n}\n", true, &named);
    try otherFunctions("class Pot {\n  async pour(cup) {\n    " ++ long ++ "\n  }\n}\nfunction lift(lid) {\n  " ++ long ++ "\n}\n", false, &named);
    try testing.expectEqualStrings("Kettle::Boil 3 6\nPour 11 5\nboil 2 3\npour 2 3\nlift 6 3\n", named.out.items);
}

test "a function's words are its names, split up, and its numbers, without its comments and texts" {
    var words: std.ArrayList(u64) = .empty;
    defer words.deinit(testing.allocator);
    try wordsOf(testing.allocator, &words, "void HTMLKettle::boil_water(int a) { // steam\n  lidLifted = 0x1Fu + '\"' + \"tea\"; }");
    try testing.expectEqualSlices(u64, &.{ hashOf('a', "html"), hashOf('a', "kettle"), hashOf('a', "boil"), hashOf('a', "water"), hashOf('a', "lid"), hashOf('a', "lifted"), hashOf('#', "0x1f") }, words.items);
}

/// `count` words that nothing else has, as names of a program.
fn makeWords(arena: Allocator, random: std.Random, count: usize) ![]const []const u8 {
    const out = try arena.alloc([]const u8, count);
    for (out) |*word| {
        const letters = try arena.alloc(u8, 7);
        for (letters) |*c| c.* = random.intRangeAtMost(u8, 'a', 'z');
        word.* = letters;
    }
    return out;
}

test "a translation stands near its original, and what every browser has near none" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng: std.Random.DefaultPrng = .init(11);
    const random = prng.random();
    const original = try std.mem.join(arena, "(); ", try makeWords(arena, random, 40));
    const standard = try std.mem.join(arena, "(); ", try makeWords(arena, random, 40));

    var ours: Functions = .{};
    defer ours.list.deinit(testing.allocator);
    defer ours.words.deinit(testing.allocator);
    var had: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer had.deinit(testing.allocator);
    var gathering: Ours = .{ .gpa = testing.allocator, .arena = arena, .root = "src/", .all = &ours, .had = &had, .is_before = true };
    const old = try std.fmt.allocPrint(arena, "fn older() void {{\n    {s}\n}}\n", .{try std.mem.join(arena, "(); ", try makeWords(arena, random, 40))});
    try gathering.file("a.zig", old);
    gathering.is_before = false;
    try gathering.file("a.zig", try std.fmt.allocPrint(arena, "{s}\nfn translated() void {{\n    {s}\n}}\n\nfn byTheStandard() void {{\n    {s}\n}}\n", .{ old, original, standard }));
    // What was there before is none of them.
    try testing.expectEqual(@as(usize, 2), ours.list.items.len);

    var numbers: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    defer numbers.deinit(testing.allocator);
    for (ours.words.items) |word| {
        const entry = try numbers.getOrPut(testing.allocator, word);
        if (!entry.found_existing) entry.value_ptr.* = numbers.count() - 1;
    }
    var library: Library = .{ .gpa = testing.allocator, .arena = arena, .numbers = &numbers };
    defer library.deinit();
    // (Among many others: how rare a word is, is said by them.)
    for (0..400) |_| try library.file("other.cc", try std.fmt.allocPrint(arena, "// MPL 2.0\nvoid Other::One() {{\n  {s}\n}}\n", .{try std.mem.join(arena, "(); ", try makeWords(arena, random, 20))}));
    try library.file("closed.cc", try std.fmt.allocPrint(arena, "// MPL 2.0\nvoid Tea::Kettle() {{\n  {s}\n}}\n", .{original}));
    for (0..trees.all.len) |tree| {
        library.tree = @intCast(tree);
        try library.file("standard.cc", try std.fmt.allocPrint(arena, "// MPL 2.0\nvoid Standard::Step() {{\n  {s}\n}}\n", .{standard}));
    }

    var search: Search = try .init(testing.allocator, &library, numbers.count());
    defer search.deinit();
    var found: [2]?Near = undefined;
    for (ours.list.items, &found) |*one, *near| {
        const words = try arena.alloc(u32, one.to - one.from);
        for (ours.wordsIn(one), words) |word, *number| number.* = numbers.get(word).?;
        near.* = try search.nearest(words, false);
    }
    const near = found[0] orelse return error.TranslationNotFound;
    try testing.expectEqualStrings("Tea::Kettle", library.list.items[near.theirs].name);
    try testing.expect(near.ratio > 0.8);
    try testing.expectEqual(@as(?Near, null), found[1]);
}
