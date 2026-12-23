//! A selector list of names and marks alone, read where it stands (GitHub #1011).
//!
//! `.card > .title:hover, #a b`: type selectors in lower case, `*`, classes, IDs, the pseudo-classes that are a word, and combinators. That is what
//! nearly every rule is that a script inserts, and a style library inserts them by the hundred. The parser makes tokens of a text, lists of them in
//! memory of its own, and then the lists that stay, each a block of the heap. Here the text is gone over twice: `Counts.of` says how many of each
//! kind it is made of, so that who keeps the selectors has room for all of them in its own block, and `write` puts them there.
//!
//! In a rule that stands in another, `&` too (CSS Nesting 1), written or implied.
//!
//! For any other text the answer is null, and the parser's: an invalid one, an escape, a letter that is not ASCII, a function, a string, a
//! namespace. What is read is what the parser reads, and its text what the parser writes for CSSOM (`parser.parseCssomOwned`); Debug compares them.
//!
//! Spec: https://drafts.csswg.org/selectors-4/#grammar
//! Spec: https://drafts.csswg.org/cssom-1/#serialize-a-group-of-selectors

const std = @import("std");
const builtin = @import("builtin");
const parser = @import("parser.zig");
const Allocator = std.mem.Allocator;

/// How many of each kind a list is made of.
pub const Counts = struct {
    complexes: u32 = 0,
    pairs: u32 = 0,
    simples: u32 = 0,
    /// Its text, as CSSOM writes it, in bytes.
    text: u32 = 0,
    /// Where the list ends in the text that was read: at a `{`, or behind the last byte.
    end: u32 = 0,

    /// Null when the text up to its first `{` is no such list. `nested`: it is a rule's in another style rule (`Counter.nesting`).
    pub fn of(source: []const u8, nested: bool) ?Counts {
        if (source.len > std.math.maxInt(u32) / 4) return null;
        var counter: Counter = .{};
        counter.counts.end = @intCast(walk(source, nested, &counter) orelse return null);
        return counter.counts;
    }
};

/// Room for a list, each slice as long as its `Counts` say. BORROWED by the list: its owner's, and the owner ends it.
pub const Room = struct {
    text: []u8,
    complexes: []parser.ComplexSelector,
    pairs: []parser.CombinatorPair,
    simples: []parser.SimpleSelector,
};

/// The list of `source` that `Counts.of` counted, written in `room`. Null for one with a pseudo-class that is none, or that is the parser's: there
/// is nothing in the room then.
pub fn write(source: []const u8, nested: bool, room: Room) ?parser.SelectorList {
    var writer: Writer = .{ .source = source, .room = room };
    _ = walk(source, nested, &writer) orelse return null;
    return .{ .selectors = room.complexes, .allocator = parser.owners_memory };
}

/// Debug: `list` and its text are what the parser reads in `source`. In memory of its own where that is enough, so that a page's rules cost the heap
/// the same in every build.
pub fn check(general: Allocator, source: []const u8, nested: bool, list: *const parser.SelectorList, text: []const u8) void {
    var buffer: [16 * 1024]u8 = undefined;
    var first: std.heap.BufferFirstAllocator = .init(&buffer, general);
    const a = first.allocator();
    const copy = a.dupe(u8, source) catch return;
    var read = parser.parseCssomOwned(a, copy, .{ .nesting = if (nested) .style else null }) catch |err| switch (err) {
        error.OutOfMemory => return,
        else => std.debug.panic("a plain selector is none: {s}", .{source}),
    };
    defer {
        a.free(read.text);
        read.selectors.deinit();
    }
    // (The text of a rule has white space around its selector, which is no part of it.)
    if (!std.mem.eql(u8, std.mem.trim(u8, read.text, white_space), text) or !same(list, &read.selectors))
        std.debug.panic("a plain selector is not what the parser reads: {s}, and {s}", .{ text, read.text });
}

/// Whether two lists select the same, part by part. (Of the pseudo-classes with an argument those alone whose argument is one list.)
pub fn same(a: *const parser.SelectorList, b: *const parser.SelectorList) bool {
    if (a.selectors.len != b.selectors.len) return false;
    for (a.selectors, b.selectors) |*x, *y| {
        if (!sameCompound(&x.compound, &y.compound) or x.combinators.len != y.combinators.len) return false;
        for (x.combinators, y.combinators) |*m, *n| if (m.combinator != n.combinator or !sameCompound(&m.compound, &n.compound)) return false;
        if (x.is_relative != y.is_relative or x.initial_combinator != y.initial_combinator or x.has_outside_subject != y.has_outside_subject) return false;
        if (!std.meta.eql(x.ancestor_hashes, y.ancestor_hashes) or !std.meta.eql(x.backtracking, y.backtracking)) return false;
    }
    return true;
}

fn sameCompound(a: *const parser.CompoundSelector, b: *const parser.CompoundSelector) bool {
    if (a.active_hover_quirk != b.active_hover_quirk or a.simple_selectors.len != b.simple_selectors.len) return false;
    for (a.simple_selectors, b.simple_selectors) |*x, *y| {
        if (std.meta.activeTag(x.*) != std.meta.activeTag(y.*)) return false;
        if (!switch (x.*) {
            .Nesting => true,
            .Universal => |one| one.namespace == y.Universal.namespace,
            .Type => |one| std.mem.eql(u8, one.tag_name, y.Type.tag_name) and std.mem.eql(u8, one.lower_name, y.Type.lower_name) and one.namespace == y.Type.namespace,
            .Class => |one| std.mem.eql(u8, one.class_name, y.Class.class_name),
            .Id => |one| std.mem.eql(u8, one.id, y.Id.id),
            .PseudoClass => |one| std.meta.activeTag(one.kind) == std.meta.activeTag(y.PseudoClass.kind) and (one.kind != .Is or one.kind.Is == y.PseudoClass.kind.Is),
            else => false,
        }) return false;
    }
    return true;
}

// ============================================================================
// The text
// ============================================================================

const white_space = " \t\n\r\x0c";

const Kind = enum(u8) {
    other,
    /// A letter, a digit, `-`, `_`: a byte of a name.
    name,
    /// `.`, `#`, `:`, each of which is followed by a name.
    mark,
    star,
    ampersand,
    combinator,
    comma,
    space,
    /// `{`, and what stands behind the text.
    end,
};

const kinds: [256]Kind = blk: {
    var out: [256]Kind = @splat(.other);
    for (0..256) |c| if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_') {
        out[c] = .name;
    };
    for (".#:") |c| out[c] = .mark;
    for (">+~") |c| out[c] = .combinator;
    for (white_space) |c| out[c] = .space;
    out['*'] = .star;
    out['&'] = .ampersand;
    out[','] = .comma;
    out['{'] = .end;
    break :blk out;
};

inline fn kindAt(source: []const u8, at: usize) Kind {
    return if (at < source.len) kinds[source[at]] else .end;
}

inline fn afterSpace(source: []const u8, from: usize) usize {
    var at = from;
    while (kindAt(source, at) == .space) at += 1;
    return at;
}

/// The length of the name at `start`, or null where none stands: "would start an ident sequence" (CSS Syntax 3 4.3.9). A `--name`, which is a
/// custom property's in a rule, is the parser's.
inline fn nameLength(source: []const u8, start: usize) ?usize {
    var at = start;
    while (kindAt(source, at) == .name) at += 1;
    if (at == start) return null;
    const letter = source[start + @intFromBool(source[start] == '-' and at - start > 1)];
    return if (std.ascii.isAlphabetic(letter) or letter == '_') at - start else null;
}

/// Tell `to` what `source` is made of, in its order; where it ends, or null for a text that is no such list. The two that hear it hear the same.
inline fn walk(source: []const u8, nested: bool, to: anytype) ?usize {
    var at = afterSpace(source, 0);
    while (true) {
        // <complex-selector>; of a nested rule a <relative-selector>, with `&` before it where it begins with a combinator, or has none in it
        // (CSS Nesting 1 3.1).
        if (nested) {
            const written = kindAt(source, at) == .combinator;
            if (written or !names(source, at)) to.nesting(if (written) source[at] else null);
            if (written) at = afterSpace(source, at + 1);
        }
        while (true) {
            // <compound-selector> = [ <type-selector>? <subclass-selector>* ]!, and no space in it.
            const start = at;
            // CSSOM "serialize a simple selector": `*` is left out where the compound has more.
            const starred = kindAt(source, at) == .star;
            to.begins(start + @intFromBool(starred and (kindAt(source, at + 1) == .mark or kindAt(source, at + 1) == .ampersand)));
            if (starred) {
                at += 1;
                to.universal();
            } else if (kindAt(source, at) == .name) {
                const length = nameLength(source, at) orelse return null;
                // (The lower-case name of an element is a text of its own.)
                for (source[at..][0..length]) |c| if (std.ascii.isUpper(c)) return null;
                to.element(at, length);
                at += length;
            }
            while (true) switch (kindAt(source, at)) {
                .mark => {
                    const length = nameLength(source, at + 1) orelse return null;
                    if (!to.marked(source[at], at + 1, length)) return null;
                    at += 1 + length;
                },
                .ampersand => {
                    // (Outside of any rule it is :scope, and the parser's.)
                    if (!nested) return null;
                    to.parent();
                    at += 1;
                },
                else => break,
            };
            if (at == start) return null;
            const end = at;
            to.ends(end);
            at = afterSpace(source, at);
            switch (kindAt(source, at)) {
                .end => {
                    to.complexEnds(false);
                    return at;
                },
                .comma => {
                    to.complexEnds(true);
                    at = afterSpace(source, at + 1);
                    break;
                },
                .combinator => {
                    to.combinator(source[at]);
                    at = afterSpace(source, at + 1);
                },
                else => {
                    if (at == end) return null;
                    to.combinator(' ');
                },
            }
        }
    }
}

/// Whether the complex selector at `start` has an `&`.
fn names(source: []const u8, start: usize) bool {
    var at = start;
    while (true) : (at += 1) switch (kindAt(source, at)) {
        .ampersand => return true,
        .comma, .end => return false,
        else => {},
    };
}

/// A combinator as CSSOM writes it, a space on either side.
inline fn between(combinator: u8) []const u8 {
    return switch (combinator) {
        '>' => " > ",
        '+' => " + ",
        '~' => " ~ ",
        else => " ",
    };
}

const Counter = struct {
    counts: Counts = .{},
    from: usize = 0,

    /// The implicit `&` of a nested rule's selector, and the combinator that it was written with.
    inline fn nesting(self: *Counter, written: ?u8) void {
        self.counts.simples += 1;
        self.counts.pairs += 1;
        self.counts.text += if (written == null) 2 else 4;
    }

    inline fn begins(self: *Counter, from: usize) void {
        self.from = from;
    }

    inline fn universal(self: *Counter) void {
        self.counts.simples += 1;
    }

    inline fn element(self: *Counter, _: usize, _: usize) void {
        self.counts.simples += 1;
    }

    inline fn marked(self: *Counter, _: u8, _: usize, _: usize) bool {
        self.counts.simples += 1;
        return true;
    }

    inline fn parent(self: *Counter) void {
        self.counts.simples += 1;
    }

    inline fn ends(self: *Counter, end: usize) void {
        self.counts.text += @intCast(end - self.from);
    }

    inline fn combinator(self: *Counter, written: u8) void {
        self.counts.pairs += 1;
        self.counts.text += @intCast(between(written).len);
    }

    inline fn complexEnds(self: *Counter, more: bool) void {
        self.counts.complexes += 1;
        if (more) self.counts.text += 2;
    }
};

const Writer = struct {
    source: []const u8,
    room: Room,
    /// How much of each of the room's slices is written.
    text: usize = 0,
    complexes: usize = 0,
    pairs: usize = 0,
    simples: usize = 0,
    /// Of the compound that is written: where its text begins in the source, and its first simple selector.
    from: usize = 0,
    first_simple: usize = 0,
    /// Every simple selector of it is :hover or :active (CompoundSelector.active_hover_quirk).
    pointed: bool = true,
    compound: parser.CompoundSelector = undefined,
    /// The first pair of the complex selector.
    first_pair: usize = 0,

    inline fn put(self: *Writer, simple: parser.SimpleSelector) void {
        self.room.simples[self.simples] = simple;
        self.simples += 1;
    }

    /// The name at `start` of the source, in the text.
    inline fn placed(self: *Writer, start: usize, length: usize) []const u8 {
        return self.room.text[self.text + (start - self.from) ..][0..length];
    }

    inline fn say(self: *Writer, words: []const u8) void {
        for (self.room.text[self.text..][0..words.len], words) |*to, c| to.* = c;
        self.text += words.len;
    }

    fn nesting(self: *Writer, written: ?u8) void {
        self.put(.Nesting);
        self.room.pairs[self.pairs] = .{ .combinator = combinatorOf(written orelse ' '), .compound = .{ .simple_selectors = self.room.simples[self.simples - 1 ..][0..1], .allocator = parser.owners_memory } };
        self.pairs += 1;
        self.say("&");
        self.say(between(written orelse ' '));
    }

    inline fn begins(self: *Writer, from: usize) void {
        self.from = from;
        self.first_simple = self.simples;
        self.pointed = true;
    }

    inline fn universal(self: *Writer) void {
        self.pointed = false;
        self.put(.{ .Universal = .{} });
    }

    inline fn element(self: *Writer, start: usize, length: usize) void {
        self.pointed = false;
        const name = self.placed(start, length);
        self.put(.{ .Type = .{ .tag_name = name, .lower_name = name } });
    }

    inline fn parent(self: *Writer) void {
        self.pointed = false;
        self.put(.Nesting);
    }

    inline fn marked(self: *Writer, mark: u8, start: usize, length: usize) bool {
        const name = self.placed(start, length);
        switch (mark) {
            '.' => self.put(.{ .Class = .{ .class_name = name } }),
            '#' => self.put(.{ .Id = .{ .id = name } }),
            else => {
                const kind = parser.Parser.simplePseudoClass(self.source[start..][0..length]) orelse return false;
                // A UA sheet's alone, and none of these texts is one.
                if (kind == .InternalListBox) return false;
                if (kind != .Hover and kind != .Active) self.pointed = false;
                self.put(.{ .PseudoClass = .{ .kind = kind } });
                return true;
            },
        }
        self.pointed = false;
        return true;
    }

    inline fn ends(self: *Writer, end: usize) void {
        self.say(self.source[self.from..end]);
        self.compound = .{ .simple_selectors = self.room.simples[self.first_simple..self.simples], .allocator = parser.owners_memory, .active_hover_quirk = self.pointed };
    }

    inline fn combinator(self: *Writer, written: u8) void {
        self.room.pairs[self.pairs] = .{ .combinator = combinatorOf(written), .compound = self.compound };
        self.pairs += 1;
        self.say(between(written));
    }

    inline fn combinatorOf(written: u8) parser.Combinator {
        return switch (written) {
            '>' => .Child,
            '+' => .NextSibling,
            '~' => .SubsequentSibling,
            else => .Descendant,
        };
    }

    inline fn complexEnds(self: *Writer, more: bool) void {
        const pairs = self.room.pairs[self.first_pair..self.pairs];
        self.first_pair = self.pairs;
        const complex = &self.room.complexes[self.complexes];
        self.complexes += 1;
        complex.* = .{ .compound = self.compound, .combinators = pairs, .allocator = parser.owners_memory };
        if (pairs.len != 0) {
            // They are kept from the subject on, to its left.
            std.mem.reverse(parser.CombinatorPair, pairs);
            complex.computeAncestorHashes();
            complex.computeBacktrackingInfo();
        }
        if (more) self.say(", ");
    }
};
