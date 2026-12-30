//! `zig build lint-foreign-comments`: no comment of Crane's has the words of a comment that stands
//! in a file which Crane may not open (GitHub #2220).
//!
//! Whoever writes with a file open takes its comments along. Of the 16 places that were found on
//! December 29, 2026, to follow a file under the LGPL or the MPL, five had whole sentences of it;
//! their functions, compared with its functions, showed two of them.
//!
//! tools/foreign_comments.index has one hash for each `gram_len` words that follow each other in a
//! comment of such a file, of about every third such run (`Winnow`), and no text and no name; the
//! projects' tests are left out. So fourteen words in their order are always found, ten to thirteen
//! often. The hashes of what stands in a standard, in a permissive file of the same projects or in
//! very many files (the heads) are not in it. Nobody reads those files for it: the program fetches
//! them, writes the hashes and deletes them (`lint_foreign_comments index <empty directory>`, on a
//! pool host, on "main"'s word). It wants specs/whatwg there, which git does not have.
//!
//! What a comment says is said anew, from what the browser does. If the words are a standard's
//! that specs/ has not, its copy comes first (specs/AGENTS.md), and the lint finds them there. The
//! lines of a notice (copyright, trademarks) are no words of a comment, and the licences in
//! THIRD_PARTY_NOTICES.md are free.
//!
//! A ratchet: what stood there before is in tools/foreign_comments_baseline.txt, by Crane's file,
//! and only goes down (`-- --update`). `-- --list` prints every place.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const trees = @import("foreign_trees.zig");

const index_path = "tools/foreign_comments.index";
const baseline_path = "tools/foreign_comments_baseline.txt";
const notices_path = "THIRD_PARTY_NOTICES.md";
const baseline_header =
    \\# Places in Crane's comments with ten words or more of a comment that stands in a file which Crane may not open, by
    \\# Crane's file (tools/lint_foreign_comments.zig, GitHub #2220). A ratchet: never edit it by hand. After saying some
    \\# anew, lower it with `zig build lint-foreign-comments -- --update`.
    \\
;

/// Crane's own source.
const scanned = [_][]const u8{ "src", "tests", "tools" };

/// How many words one hash is of.
const gram_len = 10;

// ---------------------------------------------------------------------------
// Words
// ---------------------------------------------------------------------------

/// Tells `sink` each word of the comments in `text`, a program in Zig, C++, Rust or JavaScript, with its line (`word`), and where
/// a comment does not go on with the next one (`gap`).
fn commentWords(text: []const u8, sink: anytype) !void {
    var line: usize = 1;
    var last: usize = 0;
    var i: usize = 0;
    var line_begins = true;
    while (i < text.len) {
        const c = text[i];
        if (c == '\n') {
            line += 1;
            i += 1;
            line_begins = true;
            continue;
        }
        const at_begin = line_begins;
        if (c != ' ' and c != '\t') line_begins = false;
        // A line of a Zig text.
        if (at_begin and std.mem.startsWith(u8, text[i..], "\\\\")) {
            i = std.mem.findScalarPos(u8, text, i, '\n') orelse text.len;
            continue;
        }
        if (c == '/' and i + 1 < text.len and (text[i + 1] == '/' or text[i + 1] == '*')) {
            const end = if (text[i + 1] == '/') std.mem.findScalarPos(u8, text, i, '\n') orelse text.len else if (std.mem.findPos(u8, text, i + 2, "*/")) |e| e + 2 else text.len;
            if (line > last + 1) try sink.gap();
            line = try wordsOf(text[i..end], line, sink);
            last = line;
            i = end;
            continue;
        }
        // A text or a character: up to its end, which is on its line.
        if (c == '"' or c == '\'' and i + 2 < text.len and (text[i + 1] == '\\' or text[i + 2] == '\'')) {
            i += 1;
            while (i < text.len and text[i] != c and text[i] != '\n') i += if (text[i] == '\\') 2 else 1;
            if (i < text.len and text[i] == c) i += 1;
            continue;
        }
        i += 1;
    }
    try sink.gap();
}

/// Each word of `text`, letters and digits, in lower case. The line of its end. A number, the word "step" and an address are none: a step of a standard has one
/// number in the standard, another in somebody's copy of it, and "Step 4.2:" before it in a third's, and an address is nobody's text.
fn wordsOf(text: []const u8, first_line: usize, sink: anytype) !usize {
    var line = first_line;
    var i: usize = 0;
    var line_begins = true;
    while (i < text.len) {
        if (line_begins) {
            line_begins = false;
            const end = std.mem.findScalarPos(u8, text, i, '\n') orelse text.len;
            if (isNotice(text[i..end])) {
                try sink.gap();
                i = end;
                continue;
            }
        }
        if (!std.ascii.isAlphanumeric(text[i])) {
            if (text[i] == '\n') {
                line += 1;
                line_begins = true;
            }
            i += 1;
            continue;
        }
        const start = i;
        if (std.mem.startsWith(u8, text[i..], "https://") or std.mem.startsWith(u8, text[i..], "http://")) {
            i = std.mem.findAnyPos(u8, text, i, " \t\r\n)>\"") orelse text.len;
            continue;
        }
        var is_number = true;
        while (i < text.len and std.ascii.isAlphanumeric(text[i])) : (i += 1) is_number = is_number and std.ascii.isDigit(text[i]);
        if (is_number or std.ascii.eqlIgnoreCase(text[start..i], "step")) continue;
        try sink.word(hashOf(text[start..i]), line);
    }
    return line;
}

/// Whether a line is of a notice: whose something is, or whose name. Such a line of a permissive project stands in every file that follows it, and nobody has written
/// it for the one that Crane may not open.
fn isNotice(line: []const u8) bool {
    for ([_][]const u8{ "copyright (c)", "copyright \u{a9}", "registered trademark" }) |one| if (std.ascii.findIgnoreCase(line, one) != null) return true;
    return false;
}

fn hashOf(word: []const u8) u64 {
    var lower: [64]u8 = undefined;
    return std.hash.Wyhash.hash(0, std.ascii.lowerString(&lower, word[0..@min(word.len, lower.len)]));
}

/// The words of the standard at `path`, in Markdown, HTML or JSON: without its tags, the targets of its links and the names of its places.
fn standardWords(arena: Allocator, path: []const u8, text: []const u8, sink: anytype) !void {
    const plain = try arena.dupe(u8, text);
    defer arena.free(plain);
    // The end of a line and the like stand in a text of JSON as a letter behind a stroke.
    if (std.mem.endsWith(u8, path, ".json")) {
        var at: usize = 0;
        while (std.mem.findScalarPos(u8, plain, at, '\\')) |stroke| {
            at = @min(plain.len, stroke + 2);
            if (stroke + 1 < plain.len) switch (plain[stroke + 1]) {
                'n', 'r', 't' => plain[stroke + 1] = ' ',
                'u' => {
                    at = @min(plain.len, stroke + 6);
                    @memset(plain[stroke..at], ' ');
                },
                else => {},
            };
            plain[stroke] = ' ';
        }
    }
    var i: usize = 0;
    while (i < plain.len) : (i += 1) {
        // "[=tree/parent=]" and "{{Range/start}}" are read as "parent" and "start", and what stands behind a stroke as it is.
        if (i + 2 < plain.len and (plain[i] == '[' and plain[i + 1] == '=' or plain[i] == '{' and plain[i + 1] == '{')) {
            const end = std.mem.findAnyPos(u8, plain[0..@min(plain.len, i + 300)], i + 2, if (plain[i] == '[') "=]" else "}") orelse continue;
            const last = std.mem.findScalarLast(u8, plain[i..end], '|') orelse std.mem.findScalarLast(u8, plain[i..end], '/') orelse 0;
            @memset(plain[i..][0 .. last + 1], ' ');
            i = end;
            continue;
        }
        const closer: u8 = switch (plain[i]) {
            '<' => if (i + 1 < plain.len and (std.ascii.isAlphabetic(plain[i + 1]) or plain[i + 1] == '/' or plain[i + 1] == '!')) '>' else continue,
            ']' => if (i + 1 < plain.len) switch (plain[i + 1]) {
                '(' => ')',
                '[' => ']',
                else => continue,
            } else continue,
            // "{#a-place}", and what stands behind a link: "{x-internal="domexception"}".
            '{' => if (i + 1 < plain.len and plain[i + 1] == '#' or i > 0 and std.mem.findScalar(u8, ")]`", text[i - 1]) != null) '}' else continue,
            // "&nbsp;"
            '&' => ';',
            else => continue,
        };
        const limit = @min(plain.len, i + @as(usize, if (closer == ';') 10 else 2000));
        const end = std.mem.findScalarPos(u8, plain[0..limit], i + 2, closer) orelse continue;
        if (closer == ';') for (plain[i + 1 .. end]) |c| {
            if (!std.ascii.isAlphanumeric(c) and c != '#') break;
        } else {
            @memset(plain[i .. end + 1], ' ');
        } else @memset(plain[i .. end + 1], ' ');
        i = end;
    }
    _ = try wordsOf(plain, 1, sink);
    try sink.gap();
}

/// The hash of the last `gram_len` words.
const Grams = struct {
    ring: [gram_len]u64 = undefined,
    n: usize = 0,

    fn push(self: *Grams, word: u64) ?u64 {
        self.ring[self.n % gram_len] = word;
        self.n += 1;
        if (self.n < gram_len) return null;
        var all: u64 = 0;
        for (0..gram_len) |i| all = std.math.rotl(u64, all, 23) *% 0x9e3779b97f4a7c15 +% self.ring[(self.n + i) % gram_len];
        return (all ^ (all >> 31)) *% 0xd6e8feb86659fd93;
    }

    fn gap(self: *Grams) void {
        self.n = 0;
    }
};

/// Of each `len` hashes that follow each other the least: what two texts share for `len` hashes has one that is taken of both,
/// whatever stands around it.
const Winnow = struct {
    const len = 5;
    ring: [len]u64 = undefined,
    n: usize = 0,

    fn push(self: *Winnow, hash: u64) ?u64 {
        self.ring[self.n % len] = hash;
        self.n += 1;
        return if (self.n < len) null else std.mem.min(u64, &self.ring);
    }
};

// ---------------------------------------------------------------------------
// The index
// ---------------------------------------------------------------------------

/// What is kept of a hash: its first `key_bits` bits.
const key_bits = 44;

fn keyOf(hash: u64) u64 {
    return hash >> (64 - key_bits);
}

const magic = "Crane: hashes of comments, see tools/lint_foreign_comments.zig\n";

/// `about` (what it was made of, in lines), then the keys, which go up: each as what it is more than the last, its low bits as they are and the rest
/// as that many ones and a zero.
fn writeIndex(arena: Allocator, about: []const u8, keys: []const u64) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, magic);
    try out.appendSlice(arena, about);
    try out.append(arena, 0);
    const low: u6 = lowBits(keys.len);
    var number: [8]u8 = undefined;
    std.mem.writeInt(u64, &number, keys.len, .little);
    try out.appendSlice(arena, &number);
    var bits: Bits = .{};
    var last: u64 = 0;
    for (keys) |key| {
        const more = key - last;
        last = key;
        for (0..low) |i| try bits.put(arena, &out, @truncate(more >> @intCast(i)));
        for (0..more >> low) |_| try bits.put(arena, &out, 1);
        try bits.put(arena, &out, 0);
    }
    while (bits.n != 0) try bits.put(arena, &out, 0);
    return out.items;
}

/// How many low bits of a difference are written as they are: about its mean.
fn lowBits(count: usize) u6 {
    return @intCast(key_bits - @min(key_bits, std.math.log2_int(u64, @max(count, 1)) + 1));
}

const Bits = struct {
    byte: u8 = 0,
    n: u4 = 0,

    fn put(self: *Bits, arena: Allocator, out: *std.ArrayList(u8), bit: u1) !void {
        self.byte |= @as(u8, bit) << @intCast(self.n);
        self.n += 1;
        if (self.n < 8) return;
        try out.append(arena, self.byte);
        self.* = .{};
    }
};

const Index = struct {
    about: []const u8,
    keys: []const u64,
    /// Where the keys with the same first 16 bits begin.
    starts: []const u32,

    fn read(arena: Allocator, bytes: []const u8) !Index {
        if (!std.mem.startsWith(u8, bytes, magic)) return error.NotAnIndex;
        const end = std.mem.findScalarPos(u8, bytes, magic.len, 0) orelse return error.NotAnIndex;
        const body = bytes[end + 1 ..];
        if (body.len < 8) return error.NotAnIndex;
        const keys = try arena.alloc(u64, std.math.cast(usize, std.mem.readInt(u64, body[0..8], .little)) orelse return error.NotAnIndex);
        const low = lowBits(keys.len);
        const starts = try arena.alloc(u32, (1 << 16) + 1);
        const stream = body[8..];
        var at: usize = 0;
        var last: u64 = 0;
        var filled: usize = 0;
        for (keys, 0..) |*key, k| {
            var more: u64 = 0;
            if (at + low >= stream.len * 8) return error.NotAnIndex;
            for (0..low) |i| {
                more |= @as(u64, stream[at / 8] >> @intCast(at % 8) & 1) << @intCast(i);
                at += 1;
            }
            while (true) : (more += @as(u64, 1) << low) {
                if (at >= stream.len * 8) return error.NotAnIndex;
                defer at += 1;
                if (stream[at / 8] >> @intCast(at % 8) & 1 == 0) break;
            }
            last += more;
            if (last >> key_bits != 0) return error.NotAnIndex;
            key.* = last;
            const bucket: usize = @intCast(last >> (key_bits - 16));
            while (filled <= bucket) : (filled += 1) starts[filled] = @intCast(k);
        }
        while (filled < starts.len) : (filled += 1) starts[filled] = @intCast(keys.len);
        return .{ .about = bytes[magic.len..end], .keys = keys, .starts = starts };
    }

    fn has(self: *const Index, hash: u64) bool {
        const key = keyOf(hash);
        const bucket: usize = @intCast(key >> (key_bits - 16));
        for (self.keys[self.starts[bucket]..self.starts[bucket + 1]]) |one| if (one >= key) return one == key;
        return false;
    }
};

/// What an index is made of.
const Gathered = struct {
    gpa: Allocator,
    /// The hashes that were taken of closed files, and in how many files each stands.
    closed: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    files_closed: usize = 0,
    files_open: usize = 0,

    /// A hash in more files than this is a head's or a commonplace.
    const most_files = 12;

    fn deinit(self: *Gathered) void {
        self.closed.deinit(self.gpa);
    }

    fn addClosed(self: *Gathered, text: []const u8) !void {
        self.files_closed += 1;
        var sink: struct {
            to: *Gathered,
            grams: Grams = .{},
            winnow: Winnow = .{},
            seen: std.AutoHashMapUnmanaged(u64, void) = .empty,

            pub fn word(s: *@This(), hash: u64, _: usize) !void {
                const one = s.winnow.push(s.grams.push(hash) orelse return) orelse return;
                if ((try s.seen.getOrPut(s.to.gpa, one)).found_existing) return;
                const entry = try s.to.closed.getOrPutValue(s.to.gpa, one, 0);
                entry.value_ptr.* += 1;
            }
            pub fn gap(s: *@This()) !void {
                s.grams.gap();
                s.winnow = .{};
            }
        } = .{ .to = self };
        defer sink.seen.deinit(self.gpa);
        try commentWords(text, &sink);
    }

    /// What `sink`'s words stand in is no closed file's own.
    const Free = struct {
        from: *Gathered,
        grams: Grams = .{},

        pub fn word(self: *Free, hash: u64, _: usize) !void {
            _ = self.from.closed.remove(self.grams.push(hash) orelse return);
        }
        pub fn gap(self: *Free) !void {
            self.grams.gap();
        }
    };

    fn free(self: *Gathered) Free {
        return .{ .from = self };
    }

    fn keys(self: *Gathered, arena: Allocator) ![]const u64 {
        var out: std.ArrayList(u64) = .empty;
        var entries = self.closed.iterator();
        while (entries.next()) |entry| if (entry.value_ptr.* <= most_files) try out.append(arena, keyOf(entry.key_ptr.*));
        std.mem.sort(u64, out.items, {}, std.sort.asc(u64));
        return out.items;
    }
};

/// (The HTML Standard has 8 MB.)
const most_of_a_standard = 64 << 20;

const texts = [_][]const u8{ ".md", ".html", ".txt", ".bs", ".idl", ".webidl", ".json" };

/// Fetches the trees into `work`, writes the index and deletes them, also where something fails.
fn makeIndex(gpa: Allocator, arena: Allocator, io: Io, work: []const u8, w: *Io.Writer) !void {
    const cwd = Io.Dir.cwd();
    try cwd.createDir(io, work, .default_dir);
    defer cwd.deleteTree(io, work) catch {};
    var gathered: Gathered = .{ .gpa = gpa };
    defer gathered.deinit();
    var about: std.ArrayList(u8) = .empty;
    for (&trees.all) |*tree| {
        try about.print(arena, "{s} {s}\n", .{ tree.repository, try trees.fetch(arena, io, tree, work) });
        try trees.eachProgram(gpa, io, tree, work, &Closed{ .to = &gathered, .gpa = gpa, .repository = tree.repository });
        try w.print("{s}: {d} closed files so far, {d} hashes\n", .{ tree.repository, gathered.files_closed, gathered.closed.count() });
        try w.flush();
    }
    // Behind all of them: what is closed here is open there, perhaps.
    for (&trees.all) |*tree| try trees.eachProgram(gpa, io, tree, work, &Open{ .to = &gathered, .gpa = gpa, .repository = tree.repository });
    try w.print("without the words of {d} open files: {d} hashes\n", .{ gathered.files_open, gathered.closed.count() });
    var specs = try cwd.openDir(io, "specs", .{ .iterate = true });
    defer specs.close(io);
    try trees.eachFile(gpa, io, specs, most_of_a_standard, &texts, &Standard{ .to = &gathered, .gpa = gpa });
    try (Standard{ .to = &gathered, .gpa = gpa }).file(notices_path, try cwd.readFileAlloc(io, notices_path, arena, .limited(most_of_a_standard)));
    const keys = try gathered.keys(arena);
    const bytes = try writeIndex(arena, about.items, keys);
    try cwd.writeFile(io, .{ .sub_path = index_path, .data = bytes });
    try w.print("without those of the standards: {d} hashes; {d} written, {d} bytes\n", .{ gathered.closed.count(), keys.len, bytes.len });
}

/// Whether the program at `path` is one of a project's tests, which are most of what says no licence, and not what Crane follows.
fn isTest(path: []const u8) bool {
    var names = std.mem.splitScalar(u8, path, '/');
    while (names.next()) |name| for ([_][]const u8{ "test", "tests", "testing", "gtest", "crashtests", "reftests", "mochitest", "jit-test", "jsapi-tests", "testcases" }) |one| {
        if (std.ascii.eqlIgnoreCase(name, one)) return true;
    };
    return false;
}

const Closed = struct {
    to: *Gathered,
    gpa: Allocator,
    repository: []const u8,

    pub fn file(self: *const Closed, path: []const u8, text: []const u8) !void {
        if (isTest(path)) return;
        if (!try trees.isOpen(self.gpa, self.repository, text)) try self.to.addClosed(text);
    }
};

const Open = struct {
    to: *Gathered,
    gpa: Allocator,
    repository: []const u8,

    pub fn file(self: *const Open, _: []const u8, text: []const u8) !void {
        if (!try trees.isOpen(self.gpa, self.repository, text)) return;
        self.to.files_open += 1;
        var free = self.to.free();
        try commentWords(text, &free);
    }
};

const Standard = struct {
    to: *Gathered,
    gpa: Allocator,

    pub fn file(self: *const Standard, path: []const u8, text: []const u8) !void {
        var free = self.to.free();
        try standardWords(self.gpa, path, text, &free);
    }
};

// ---------------------------------------------------------------------------
// The lint
// ---------------------------------------------------------------------------

/// Words of Crane's that stand in such a file, from the first to the last hash that was found there.
const Place = struct {
    line: usize,
    /// The hashes, for a look into the standards.
    hashes: std.ArrayList(u64) = .empty,
};

/// The places in the comments of `text`, less what `free` has.
fn placesIn(arena: Allocator, text: []const u8, index: *const Index, free: *const std.AutoHashMapUnmanaged(u64, void)) ![]const Place {
    var sink: struct {
        arena: Allocator,
        index: *const Index,
        free: *const std.AutoHashMapUnmanaged(u64, void),
        grams: Grams = .{},
        lines: [gram_len]usize = undefined,
        out: std.ArrayList(Place) = .empty,
        /// How many words ago the last hash was found.
        since: usize = std.math.maxInt(usize),

        pub fn word(s: *@This(), hash: u64, line: usize) !void {
            s.lines[s.grams.n % gram_len] = line;
            s.since +|= 1;
            const gram = s.grams.push(hash) orelse return;
            if (!s.index.has(gram) or s.free.contains(gram)) return;
            if (s.since > gram_len) try s.out.append(s.arena, .{ .line = s.lines[s.grams.n % gram_len] });
            s.since = 0;
            try s.out.items[s.out.items.len - 1].hashes.append(s.arena, gram);
        }
        pub fn gap(s: *@This()) !void {
            s.grams.gap();
            s.since = std.math.maxInt(usize);
        }
    } = .{ .arena = arena, .index = index, .free = free };
    try commentWords(text, &sink);
    return sink.out.items;
}

pub const Counts = std.StringArrayHashMapUnmanaged(usize);

fn formatBaseline(arena: Allocator, counts: *const Counts) ![]const u8 {
    const paths = try arena.dupe([]const u8, counts.keys());
    std.mem.sort([]const u8, paths, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.before);
    var out: Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll(baseline_header);
    for (paths) |path| try out.writer.print("{d} {s}\n", .{ counts.get(path).?, path });
    return out.written();
}

fn parseBaseline(arena: Allocator, text: []const u8) !Counts {
    var counts: Counts = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        const space = std.mem.findScalar(u8, line, ' ') orelse return error.Malformed;
        const count = std.fmt.parseInt(usize, line[0..space], 10) catch return error.Malformed;
        const path = line[space + 1 ..];
        if (path.len == 0 or count == 0 or counts.contains(path)) return error.Malformed;
        try counts.put(arena, path, count);
    }
    return counts;
}

const Found = struct { path: []const u8, text: []const u8, places: []const Place };

/// Crane's files that have such a place.
const Scan = struct {
    arena: Allocator,
    root: []const u8,
    index: *const Index,
    out: *std.ArrayList(Found),

    pub fn file(self: *const Scan, sub_path: []const u8, text: []const u8) !void {
        const path = try std.fmt.allocPrint(self.arena, "{s}/{s}", .{ self.root, sub_path });
        std.mem.replaceScalar(u8, path, '\\', '/');
        if (std.mem.startsWith(u8, path, "tests/wpt/")) return;
        const places = try placesIn(self.arena, text, self.index, &.empty);
        if (places.len > 0) try self.out.append(self.arena, .{ .path = path, .text = try self.arena.dupe(u8, text), .places = places });
    }
};

/// The hashes of `wanted` that stand in a standard.
const InStandards = struct {
    gpa: Allocator,
    arena: Allocator,
    wanted: *const std.AutoHashMapUnmanaged(u64, void),
    found: *std.AutoHashMapUnmanaged(u64, void),
    grams: Grams = .{},

    pub fn file(self: *InStandards, path: []const u8, text: []const u8) !void {
        try standardWords(self.gpa, path, text, self);
    }
    pub fn word(self: *InStandards, hash: u64, _: usize) !void {
        const gram = self.grams.push(hash) orelse return;
        if (self.wanted.contains(gram)) try self.found.put(self.arena, gram, {});
    }
    pub fn gap(self: *InStandards) !void {
        self.grams.gap();
    }
};

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = init.io;
    const cwd = Io.Dir.cwd();
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    const w = &stdout.interface;
    defer w.flush() catch {};
    const args = try init.minimal.args.toSlice(arena);
    const update = args.len == 2 and std.mem.eql(u8, args[1], "--update");
    const show = args.len == 2 and std.mem.eql(u8, args[1], "--list");
    if (args.len == 3 and std.mem.eql(u8, args[1], "index")) {
        try makeIndex(gpa, arena, io, args[2], w);
        return 0;
    }
    if (args.len > 1 and !update and !show) {
        try w.writeAll("usage: lint_foreign_comments [--list | --update], or lint_foreign_comments index <a directory that is not there>\n");
        return 2;
    }

    const index: Index = try .read(arena, try cwd.readFileAlloc(io, index_path, arena, .limited(64 << 20)));
    const baseline_text: ?[]const u8 = cwd.readFileAlloc(io, baseline_path, arena, .limited(16 << 20)) catch |err| if (err == error.FileNotFound) null else return err;
    const had = try parseBaseline(arena, baseline_text orelse "");
    var found: std.ArrayList(Found) = .empty;
    for (scanned) |root| {
        var dir = try cwd.openDir(io, root, .{ .iterate = true });
        defer dir.close(io);
        try trees.eachFile(gpa, io, dir, trees.most_of_a_program, &.{ ".zig", ".cpp", ".cc", ".c", ".h", ".js" }, &Scan{ .arena = arena, .root = root, .index = &index, .out = &found });
    }

    // Before anything is called new, or written down, it is looked for in the standards that came since the index was made.
    var wanted: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (found.items) |one| if (update or show or one.places.len > had.get(one.path) orelse 0) {
        for (one.places) |place| for (place.hashes.items) |hash| try wanted.put(arena, hash, {});
    };
    var free: std.AutoHashMapUnmanaged(u64, void) = .empty;
    if (wanted.count() > 0) {
        var specs = try cwd.openDir(io, "specs", .{ .iterate = true });
        defer specs.close(io);
        var look: InStandards = .{ .gpa = gpa, .arena = arena, .wanted = &wanted, .found = &free };
        try trees.eachFile(gpa, io, specs, most_of_a_standard, &texts, &look);
        // And in the licences that Crane passes on.
        const notices = try cwd.readFileAlloc(io, notices_path, gpa, .limited(most_of_a_standard));
        defer gpa.free(notices);
        try look.file(notices_path, notices);
    }

    var now: Counts = .empty;
    var total: usize = 0;
    var problems: usize = 0;
    var paid: usize = 0;
    for (found.items) |*one| {
        const places = if (free.count() == 0) one.places else try placesIn(arena, one.text, &index, &free);
        const allowed = had.get(one.path) orelse 0;
        if (places.len == 0) continue;
        try now.put(arena, one.path, places.len);
        total += places.len;
        const over = places.len > allowed and !(update and baseline_text == null);
        if (over) {
            problems += 1;
            try w.print("{s}: {d} places have the words of a comment in a file that Crane may not open, and the baseline has {d}. Say it anew, from what the browser does; a standard's words are free once its copy is in specs/:\n", .{ one.path, places.len, allowed });
        }
        if (over or show) for (places) |place| try w.print("{s}:{d}: {s}\n", .{ one.path, place.line, lineOf(one.text, place.line) });
    }
    for (had.keys(), had.values()) |path, count| paid += count -| (now.get(path) orelse 0);
    if (problems > 0) {
        try w.print("lint-foreign-comments: {d} files to put right (tools/lint_foreign_comments.zig).\n", .{problems});
        return 1;
    }
    if (update) try cwd.writeFile(io, .{ .sub_path = baseline_path, .data = try formatBaseline(arena, &now) });
    try w.print("lint-foreign-comments: {d} places in {d} files have words of a file that Crane may not open, none above the baseline ({d} hashes).\n", .{ total, now.count(), index.keys.len });
    if (paid > 0 and !update) try w.print("lint-foreign-comments: {d} fewer than the baseline has: record it with `zig build lint-foreign-comments -- --update`\n", .{paid});
    return 0;
}

fn lineOf(text: []const u8, number: usize) []const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 1;
    while (lines.next()) |line| : (n += 1) if (n == number) return std.mem.trim(u8, line[0..@min(160, line.len)], " \t");
    return "";
}

const testing = std.testing;

/// A comment of nobody's, in a file under the MPL that was made for this.
const a_closed_file =
    \\/* Mozilla Public License 2.0 */
    \\#include "Kettle.h"
    \\
    \\// The kettle is taken off the fire before the lid is lifted, since the steam
    \\// would otherwise burn whoever stands beside it and looks into the pot.
    \\void Kettle::Lift() { Say("the kettle is taken off the fire before the lid is lifted, since the steam"); }
    \\
    \\/** Three spoons of leaves go into the pot, and one more for the pot itself, before
    \\ *  the water is poured over them in a thin and steady stream. */
    \\void Kettle::Pour(char c = '"') {}
    \\
;

fn indexOf(arena: Allocator, closed: []const []const u8, open: []const []const u8, standards: []const []const u8) !Index {
    var gathered: Gathered = .{ .gpa = testing.allocator };
    defer gathered.deinit();
    for (closed) |text| try (Closed{ .to = &gathered, .gpa = testing.allocator, .repository = "some/one" }).file("", text);
    for (open) |text| try (Open{ .to = &gathered, .gpa = testing.allocator, .repository = "some/one" }).file("", text);
    for (standards) |text| try (Standard{ .to = &gathered, .gpa = testing.allocator }).file("", text);
    return .read(arena, try writeIndex(arena, "some/one 1234\n", try gathered.keys(arena)));
}

fn expectPlaces(index: *const Index, source: []const u8, lines: []const usize) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const places = try placesIn(arena_state.allocator(), source, index, &.empty);
    if (places.len != lines.len) for (places) |place| std.debug.print("found: line {d}\n", .{place.line});
    try testing.expectEqual(lines.len, places.len);
    for (lines, places) |line, place| try testing.expectEqual(line, place.line);
}

test "fourteen words of a closed file's comment are found, however they are set" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const index = try indexOf(arena_state.allocator(), &.{a_closed_file}, &.{}, &.{});
    try expectPlaces(&index,
        \\//! Blink says "the lid is lifted,
        \\//! since the steam would otherwise burn whoever stands beside it".
        \\const a = 1;
        \\const b = 2; // One more for the pot itself, before the water is poured over them in a thin one.
        \\
    , &.{ 1, 4 });
    // The number of a step and an address are no words, here and there.
    try expectPlaces(&index,
        \\// Step 3: Three spoons of leaves go into the pot,
        \\// 3.1. and one more (https://example.org/pots/for-the-pot) for the pot itself.
        \\
    , &.{1});
    // Nine words, the same thing in other ones, a text that is no comment, and a comment that ends between.
    try expectPlaces(&index,
        \\// The lid is lifted, since the steam would otherwise.
        \\const a = "the kettle is taken off the fire before the lid is lifted, since the steam";
        \\// It comes off the fire first: whoever opened it there would be burnt by the steam.
        \\
        \\// one more for the pot itself
        \\const b = '"';
        \\
        \\// before the water is poured over them
        \\
    , &.{});
}

test "the notice of a permissive project is nobody's words, though a closed file has it too" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const notice =
        \\// Copyright (c) 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries.
        \\// For terms of use and license, see the address of the Unicode Consortium's own page about the terms of use.
        \\
    ;
    const index = try indexOf(arena_state.allocator(), &.{notice ++ a_closed_file}, &.{}, &.{});
    try expectPlaces(&index, "//! Breaks lines, by the table of Unicode.\n//!\n//! Copyright (c) 2026 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of Unicode, Inc. in the U.S. and other countries.\n", &.{});
    // What stands beside such a line is looked at.
    try expectPlaces(&index, "// Copyright (c) 2026 Somebody\n// Three spoons of leaves go into the pot, and one more for the pot itself, before\n", &.{2});
}

test "what a project's tests say is not in the index" {
    var gathered: Gathered = .{ .gpa = testing.allocator };
    defer gathered.deinit();
    const closed: Closed = .{ .to = &gathered, .gpa = testing.allocator, .repository = "some/one" };
    try closed.file("dom/kettle/tests/reftests/a.js", a_closed_file);
    try testing.expectEqual(@as(usize, 0), gathered.closed.count());
    try closed.file("dom/kettle/Kettle.cpp", a_closed_file);
    try testing.expect(gathered.closed.count() > 0);
}

test "what a permissive file or a standard says too is nobody's own" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const index = try indexOf(arena_state.allocator(), &.{a_closed_file}, &.{
        \\// Copyright. Use of this source code is governed by a BSD-style license that can be found in LICENSE.
        \\// The kettle is taken off the fire before the lid is lifted, since the steam would otherwise burn whoever
        \\// stands beside it and looks into the pot.
        \\
    }, &.{
        \\<p>Three <a href="#spoon">spoons</a> of leaves go into the [pot](https://example.org/a-pot "of leaves"), and one&nbsp;more for
        \\the pot itself, before the water is poured over them in a thin and {#steady}steady stream.
    });
    try testing.expectEqual(@as(usize, 0), index.keys.len);
}

/// What `sink` is told of the standard `text`, its words in a row.
fn expectWords(path: []const u8, text: []const u8, words: []const []const u8) !void {
    var sink: struct {
        words: []const []const u8,
        n: usize = 0,
        pub fn word(s: *@This(), hash: u64, _: usize) !void {
            if (s.n >= s.words.len or hash != hashOf(s.words[s.n])) std.debug.print("word {d} is not \"{s}\"\n", .{ s.n, if (s.n < s.words.len) s.words[s.n] else "" });
            try testing.expect(s.n < s.words.len);
            try testing.expectEqual(hashOf(s.words[s.n]), hash);
            s.n += 1;
        }
        pub fn gap(_: *@This()) !void {}
    } = .{ .words = words };
    try standardWords(testing.allocator, path, text, &sink);
    try testing.expectEqual(words.len, sink.n);
}

test "a standard is read as it is shown, in each way that specs/ has one written" {
    try expectWords("a.md",
        \\3. If the \[=range/start node=\] of the {{Pot/lid|lid}} is a [kettle](#k "a kettle"){x-internal="kettle"}, set {{Pot/height}} to `null`{.idl}.
    , &.{ "if", "the", "start", "node", "of", "the", "lid", "is", "a", "kettle", "set", "height", "to", "null" });
    try expectWords("a.json", "{\"html\": \"<p>If the lid\\u2019s\\nplace is <a href=\\\"#p\\\">hot</a>,\\n\\tthen wait.\"}", &.{ "html", "if", "the", "lid", "s", "place", "is", "hot", "then", "wait" });
}

test "an index is read as it was written, and a damaged one is refused" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var random: std.Random.DefaultPrng = .init(7);
    const keys = try arena.alloc(u64, 5000);
    for (keys) |*key| key.* = keyOf(random.random().int(u64));
    keys[0] = 0;
    keys[1] = (1 << key_bits) - 1;
    std.mem.sort(u64, keys, {}, std.sort.asc(u64));
    const bytes = try writeIndex(arena, "one\ntwo\n", keys);
    // (Two bits a key more than the least there can be.)
    try testing.expect(bytes.len < 5000 * 5);
    const index: Index = try .read(arena, bytes);
    try testing.expectEqualStrings("one\ntwo\n", index.about);
    try testing.expectEqualSlices(u64, keys, index.keys);
    for (keys) |key| try testing.expect(index.has(key << (64 - key_bits)));
    try testing.expect(!index.has((keys[2500] + 1) << (64 - key_bits)));
    try testing.expectError(error.NotAnIndex, Index.read(arena, bytes[0 .. bytes.len - 40]));
    try testing.expectError(error.NotAnIndex, Index.read(arena, "something else"));
}

test "the baseline is written in the paths' order and read back" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var counts: Counts = .empty;
    try counts.put(arena, "src/b.zig", 2);
    try counts.put(arena, "src/a.zig", 3);
    const text = try formatBaseline(arena, &counts);
    try testing.expect(std.mem.endsWith(u8, text, "\n3 src/a.zig\n2 src/b.zig\n"));
    const back = try parseBaseline(arena, text);
    try testing.expectEqual(@as(usize, 2), back.get("src/b.zig").?);
    try testing.expectError(error.Malformed, parseBaseline(arena, "two src/a.zig\n"));
}
