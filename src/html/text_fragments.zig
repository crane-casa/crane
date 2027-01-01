//! URL Fragment Text Directives 3.4 and 3.6 (specs/w3c/scroll-to-text-fragment.md): what the directive behind a URL's fragment names, `#:~:text=prefix-,start,end,-suffix`, and where that is in
//! a document. What a document does with it, and who may scroll it there, is dom.text_directives'.
//!
//! The text that is searched is the one that is shown (`find_in_page.Shown.ofDocument`), the blocks one behind another: the specification concatenates the `data` of the texts and says that this
//! "is not correct here". "The implementation must ensure the runtime ... does not differ based on whether a match has been successfully found" (3.5.3): the whole document is read either way,
//! which is nearly all of the work, and a page reaches it only where dom.text_directives lets it.

const std = @import("std");
const runtime = @import("runtime");
const dropping = @import("dropping");
const infra = @import("infra");
const invariant = @import("invariant");
const dom = @import("dom");
const find_in_page = @import("find_in_page.zig");
const word = @import("intl").segmenter.word;

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const Shown = find_in_page.Shown;

/// 3.4 "text directive": "start is required to be non-null. The other three items may be set to null".
pub const TextDirective = struct {
    prefix: ?[]const u8 = null,
    start: []const u8,
    end: ?[]const u8 = null,
    suffix: ?[]const u8 = null,
};

/// 3.4 "parse the fragment directive". What it returns is `arena`'s.
pub fn parse(arena: Allocator, fragment_directive: []const u8) Allocator.Error![]const TextDirective {
    var output: std.ArrayList(TextDirective) = .empty;
    // 1-3.
    var directives = std.mem.splitScalar(u8, fragment_directive, '&');
    while (directives.next()) |directive| {
        if (!std.mem.startsWith(u8, directive, "text=")) continue;
        if (try parseText(arena, directive["text=".len..])) |parsed| try output.append(arena, parsed);
    }
    return output.items;
}

/// 3.4 "parse a text directive". Null: it is none.
fn parseText(arena: Allocator, value: []const u8) Allocator.Error!?TextDirective {
    // 3-4. (Of a fifth nothing is read.)
    var buffer: [4][]const u8 = undefined;
    var count: usize = 0;
    var split = std.mem.splitScalar(u8, value, ',');
    while (split.next()) |token| {
        if (count == buffer.len) return null;
        buffer[count] = token;
        count += 1;
    }
    var tokens: []const []const u8 = buffer[0..count];
    var out: TextDirective = .{ .start = "" };
    // 5.
    if (std.mem.endsWith(u8, tokens[0], "-")) {
        out.prefix = try term(arena, tokens[0][0 .. tokens[0].len - 1]) orelse return null;
        tokens = tokens[1..];
        if (tokens.len == 0) return null;
    }
    // 6.
    const last = tokens[tokens.len - 1];
    if (std.mem.startsWith(u8, last, "-")) {
        out.suffix = try term(arena, last[1..]) orelse return null;
        tokens = tokens[0 .. tokens.len - 1];
        if (tokens.len == 0) return null;
    }
    // 7-12.
    if (tokens.len > 2) return null;
    out.start = try term(arena, tokens[0]) orelse return null;
    if (tokens.len == 2) out.end = try term(arena, tokens[1]) orelse return null;
    return out;
}

/// "If it is the empty string or contains any instances of U+002D (-), return null", else "percent-decode a text directive term".
fn term(arena: Allocator, token: []const u8) Allocator.Error!?[]const u8 {
    if (token.len == 0 or std.mem.indexOfScalar(u8, token, '-') != null) return null;
    return try dom.fragment_scroll.percentDecode(arena, token);
}

/// A part of a document: from and to where in which texts.
pub const Found = struct { start: *Instance, start_offset: u32, end: *Instance, end_offset: u32 };

/// 3.6.1 "invoke text directives": what each directive of `fragment_directive` names in `document`, as they come in it. `arena`'s.
pub fn find(arena: Allocator, document: *Instance, fragment_directive: []const u8) ![]const Found {
    const directives = try parse(arena, fragment_directive);
    if (directives.len == 0) return &.{};
    var text: Text = .{ .shown = try .ofDocument(arena, document), .bounds = undefined };
    text.bounds = try wordBounds(arena, text.shown.chars);
    var out: std.ArrayList(Found) = .empty;
    for (directives) |directive| {
        const match = try text.rangeOf(arena, directive) orelse continue;
        const first = text.shown.pos[match.start];
        const last = text.shown.pos[match.end - 1];
        // (No range has one end in a shadow tree and the other out of it.)
        if (first.node.?.getRoot() != last.node.?.getRoot()) continue;
        try out.append(arena, .{
            .start = text.shown.source(match.start).?.node,
            .start_offset = first.start,
            .end = text.shown.source(match.end - 1).?.node,
            .end_offset = last.end,
        });
    }
    return out.items;
}

const Match = struct { start: usize, end: usize };

/// Where a word begins or ends (3.6.2), for each place between two characters and the two ends.
fn wordBounds(arena: Allocator, chars: []const u21) !std.DynamicBitSetUnmanaged {
    var out: std.DynamicBitSetUnmanaged = try .initEmpty(arena, chars.len + 1);
    var bytes: std.ArrayList(u8) = .empty;
    var from: usize = 0;
    while (from <= chars.len) {
        const to = std.mem.indexOfScalarPos(u21, chars, from, find_in_page.block_boundary) orelse chars.len;
        dropping.all(&bytes);
        for (chars[from..to]) |char| {
            var encoded: [4]u8 = undefined;
            const length = std.unicode.wtf8Encode(char, &encoded) catch |err| invariant.unexpected(err, @src());
            try bytes.appendSlice(arena, encoded[0..length]);
        }
        out.set(from);
        out.set(to);
        var at = from;
        var words = word.WordIterator.init(bytes.items);
        while (words.next()) |segment| {
            for (segment) |byte| at += @intFromBool(byte & 0xC0 != 0x80);
            out.set(at);
        }
        from = to + 1;
    }
    return out;
}

const Text = struct {
    shown: Shown,
    bounds: std.DynamicBitSetUnmanaged,

    /// "Find a range from a text directive".
    fn rangeOf(self: *const Text, arena: Allocator, directive: TextDirective) !?Match {
        const start = try folded(arena, directive.start);
        const prefix = if (directive.prefix) |given| try folded(arena, given) else null;
        const end = if (directive.end) |given| try folded(arena, given) else null;
        const suffix = if (directive.suffix) |given| try folded(arena, given) else null;
        const must_end_at_bound = end != null or suffix == null;
        // 1-2.
        var from: usize = 0;
        while (from < self.shown.chars.len) {
            var match: Match = undefined;
            if (prefix) |before| {
                // 2.2. (Steps 9 to 11 look for the next one of `start` and go on where that is not right behind the prefix.)
                const found = self.next(before, from, true, false) orelse return null;
                from = found.start + 1;
                match = self.at(start, self.nextNonSpace(found.end), false, must_end_at_bound) orelse continue;
            } else {
                // 2.3.
                match = self.next(start, from, true, must_end_at_bound) orelse return null;
                from = match.start + 1;
            }
            // 2.4-2.5.
            while (true) {
                if (end) |last| match.end = (self.next(last, match.end, true, suffix == null) orelse return null).end;
                const behind = suffix orelse return match;
                if (self.at(behind, self.nextNonSpace(match.end), false, true) != null) return match;
                // 9: "if this is an exact match and the suffix doesn't match, start searching for the next range start".
                if (end == null) break;
            }
        }
        // 3.
        return null;
    }

    /// "Find a string in range": the first `query` from `from` on.
    fn next(self: *const Text, query: []const u21, from: usize, starts_word: bool, ends_word: bool) ?Match {
        var index = from;
        while (index + query.len <= self.shown.chars.len) : (index += 1) {
            index = std.mem.indexOfScalarPos(u21, self.shown.chars, index, query[0]) orelse return null;
            if (self.at(query, index, starts_word, ends_word)) |found| return found;
        }
        return null;
    }

    /// `query`, if it is at `index`.
    fn at(self: *const Text, query: []const u21, index: usize, starts_word: bool, ends_word: bool) ?Match {
        const end = index + query.len;
        if (end > self.shown.chars.len or !std.mem.eql(u21, self.shown.chars[index..end], query)) return null;
        if (starts_word and !self.bounds.isSet(index)) return null;
        if (ends_word and !self.bounds.isSet(end)) return null;
        // (A line break of the page is no text.)
        if (self.shown.pos[index].node == null or self.shown.pos[end - 1].node == null) return null;
        return .{ .start = index, .end = end };
    }

    /// "Advance a range's start to the next non-whitespace position".
    fn nextNonSpace(self: *const Text, from: usize) usize {
        var index = from;
        while (index < self.shown.chars.len and (self.shown.chars[index] == find_in_page.block_boundary or self.shown.chars[index] == ' ')) index += 1;
        return index;
    }
};

/// A term as the text has its characters.
fn folded(arena: Allocator, text: []const u8) Allocator.Error![]const u21 {
    var out: std.ArrayList(u21) = .empty;
    var points = infra.wtf8.codePoints(text);
    while (points.next()) |cp| if (find_in_page.primaryOf(cp)) |char| try out.append(arena, char);
    // (Of one that is all marks nothing is to be found: a character that no text has.)
    if (out.items.len == 0) try out.append(arena, 0xFFFF);
    return out.items;
}

test "a directive has its terms in their places, and one that is not written so is none (Refs #2060)" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const four = try parse(arena, "text=a%20b-,c,d,-e&unknown&text=%E3%83%8D&text=-,,");
    try std.testing.expectEqual(2, four.len);
    try std.testing.expectEqualStrings("a b", four[0].prefix.?);
    try std.testing.expectEqualStrings("c", four[0].start);
    try std.testing.expectEqualStrings("d", four[0].end.?);
    try std.testing.expectEqualStrings("e", four[0].suffix.?);
    try std.testing.expectEqualStrings("\u{30CD}", four[1].start);
    for ([_][]const u8{ "", "text=", "TEXT=a", "text=a-", "text=-a", "text=a,b,c", "text=a,b,c,d,e", "text=a-b", "text=,a", "text=a,", "text=--,a", "text=,,,,," }) |none| {
        errdefer std.debug.print("{s}\n", .{none});
        try std.testing.expectEqual(0, (try parse(arena, none)).len);
    }
}

test "words are bounded as UAX 29 says, in each block by itself" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const chars = [_]u21{ 'i', 't', '\'', 's', ' ', '3', '.', '5', find_in_page.block_boundary, 'a' };
    const bounds = try wordBounds(arena, &chars);
    for (0..chars.len + 1) |i| {
        errdefer std.debug.print("at {d}\n", .{i});
        try std.testing.expectEqual(i != 1 and i != 2 and i != 3 and i != 6 and i != 7, bounds.isSet(i));
    }
}
