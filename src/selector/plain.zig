//! A selector list of names and marks alone, read where it stands (GitHub #1011, #1042).
//!
//! `.card > .title:hover, #a b::before, [type="button"], .md\:w-1\/2, li:not(:last-child, .a)`: type selectors in lower case, `*`, classes, IDs,
//! attributes, the pseudo-classes and pseudo-elements that are a word, `:not()`, `:is()` and `:where()` of such a list, `:host()` and `::slotted()`
//! of such a compound, and combinators. That is what nearly every rule is, in a sheet and of a script's. The parser makes tokens of a text, lists of them in memory of its own, and then the lists that
//! stay, each a block of the heap. Here the text is gone over twice: `Counts.of` says how many of each kind it is made of, so that who keeps the
//! selectors has room for all of them in its own block, and `write` puts them there.
//!
//! What a list in another is made of has a place of its own in that room, behind what the lists around it are made of (`Counts.starts`): the parts of a
//! compound stand one after the other.
//!
//! In a rule that stands in another, `&` too (CSS Nesting 1), written or implied.
//!
//! For any other text the answer is null, and the parser's: an invalid one, an escape in any other name than a class's or an ID's or of what is not ASCII, a
//! letter that is not ASCII in a name, another function, one in another in a third, a namespace.
//! What is read is what the parser reads, and its text what the parser writes for CSSOM (`parser.parseCssomOwned`); Debug compares them.
//!
//! Spec: https://drafts.csswg.org/selectors-4/#grammar
//! Spec: https://drafts.csswg.org/cssom-1/#serialize-a-group-of-selectors

const std = @import("std");
const builtin = @import("builtin");
const bytes = @import("infra").bytes;
const parser = @import("parser.zig");
const Allocator = std.mem.Allocator;

/// How many a list has of what stands in rows: complex selectors, combinators with what is to their left, and simple selectors.
const Parts = struct {
    complexes: u32 = 0,
    pairs: u32 = 0,
    simples: u32 = 0,

    inline fn plus(self: Parts, other: Parts) Parts {
        return .{ .complexes = self.complexes + other.complexes, .pairs = self.pairs + other.pairs, .simples = self.simples + other.simples };
    }
};

/// How deep a list may be in others.
const levels = 2;

/// The most brackets that are open at once in a selector that is read here: those, and an attribute selector's.
pub const most_open = levels + 1;

/// How many of each kind a list is made of, with the lists in it.
pub const Counts = struct {
    all: Parts = .{},
    /// Where the parts of the lists in it begin, and of those in these.
    starts: [levels]Parts = @splat(.{}),
    /// The lists in it.
    lists: u32 = 0,
    attributes: u32 = 0,
    /// The pseudo-elements that are not one of the selector's own (`PseudoElementSelector.plain`).
    elements: u32 = 0,
    /// Its text, as CSSOM writes it, in bytes.
    text: u32 = 0,
    /// The names that are written with an escape, as they are, in bytes: the text has every other name as it is.
    names: u32 = 0,
    /// Where the list ends in the text that was read: at a `{`, or behind the last byte.
    end: u32 = 0,

    /// Null when the text up to its first `{` is no such list. `nested`: it is a rule's in another style rule (`Counter.nesting`).
    pub fn of(source: []const u8, nested: bool) ?Counts {
        if (source.len > std.math.maxInt(u32) / 4) return null;
        var counter: Counter = .{ .source = source };
        counter.counts.end = @intCast(walk(source, nested, &counter) orelse return null);
        if (counter.counts.lists != 0) counter.places();
        return counter.counts;
    }
};

/// Room for a list, each slice as long as its `Counts` say. BORROWED by the list: its owner's, and the owner ends it.
pub const Room = struct {
    text: []u8,
    names: []u8,
    complexes: []parser.ComplexSelector,
    pairs: []parser.CombinatorPair,
    simples: []parser.SimpleSelector,
    lists: []parser.SelectorList,
    attributes: []parser.AttributeSelector,
    elements: []parser.PseudoElementSelector,
};

/// The list of `source` that `counts` is of, written in `room`. Null for one with a pseudo-class that is none, or that is the parser's: there
/// is nothing in the room then.
pub fn write(source: []const u8, nested: bool, counts: *const Counts, room: Room) ?parser.SelectorList {
    var writer: Writer = .{ .source = source, .room = room, .places = counts.starts };
    _ = walk(source, nested, &writer) orelse return null;
    return .{ .selectors = room.complexes[0..writer.parts.complexes], .allocator = parser.owners_memory };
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
    if (!same(list, &read.selectors)) std.debug.panic("a plain selector is not what the parser reads: {s}", .{source});
    // (The text of a rule has white space around its selector, which is no part of it.)
    if (std.mem.indexOfScalar(u8, source, '\\') == null) {
        if (!std.mem.eql(u8, std.mem.trim(u8, read.text, white_space), text)) std.debug.panic("a plain selector's text is not what the parser writes: {s}, and {s}", .{ text, read.text });
        return;
    }
    // The parser leaves an escape as it is given, and is given what the tokens are written as (css.rules.serializeComponentValues). What is written here is
    // read back as the same.
    const again = a.dupe(u8, text) catch return;
    var written = parser.parseCssomOwned(a, again, .{ .nesting = if (nested) .style else null }) catch |err| switch (err) {
        error.OutOfMemory => return,
        else => std.debug.panic("a plain selector's text is none: {s}", .{text}),
    };
    defer {
        a.free(written.text);
        written.selectors.deinit();
    }
    if (!sameWith(list, &written.selectors, .left_out)) std.debug.panic("a plain selector's text is another's: {s}, and {s}", .{ source, text });
}

/// Whether two lists select the same, part by part. (Of the pseudo-classes with an argument those alone that are read here.)
pub fn same(a: *const parser.SelectorList, b: *const parser.SelectorList) bool {
    return sameWith(a, b, .kept);
}

/// `stars`: CSSOM leaves the `*` out of a compound that has more.
fn sameWith(a: *const parser.SelectorList, b: *const parser.SelectorList, stars: enum { kept, left_out }) bool {
    if (a.selectors.len != b.selectors.len) return false;
    for (a.selectors, b.selectors) |*x, *y| {
        if (!sameCompound(&x.compound, &y.compound, stars == .kept) or x.combinators.len != y.combinators.len) return false;
        for (x.combinators, y.combinators) |*m, *n| if (m.combinator != n.combinator or !sameCompound(&m.compound, &n.compound, stars == .kept)) return false;
        if (x.is_relative != y.is_relative or x.initial_combinator != y.initial_combinator or x.has_outside_subject != y.has_outside_subject) return false;
        if (x.backtracking != y.backtracking) return false;
    }
    return true;
}

fn sameCompound(a: *const parser.CompoundSelector, b: *const parser.CompoundSelector, with_star: bool) bool {
    const left_out = !with_star and a.simple_selectors.len > 1 and a.simple_selectors[0] == .Universal;
    const its = a.simple_selectors[@intFromBool(left_out)..];
    // (`:hover` is not what `*:hover` is, Quirks 4.)
    if (its.len != b.simple_selectors.len or (a.active_hover_quirk != b.active_hover_quirk and !left_out)) return false;
    for (its, b.simple_selectors) |*x, *y| {
        if (std.meta.activeTag(x.*) != std.meta.activeTag(y.*)) return false;
        if (!switch (x.*) {
            .Nesting => true,
            .Universal => |one| one.namespace == y.Universal.namespace,
            .Type => |one| std.mem.eql(u8, one.tag_name, y.Type.tag_name) and std.mem.eql(u8, one.lower_name, y.Type.lower_name) and one.namespace == y.Type.namespace,
            .Class => |one| std.mem.eql(u8, one.class_name, y.Class.class_name),
            .Id => |one| std.mem.eql(u8, one.id, y.Id.id),
            .PseudoClass => |one| std.meta.activeTag(one.kind) == std.meta.activeTag(y.PseudoClass.kind) and switch (one.kind) {
                inline .Is, .Not, .Where, .Host => |list, tag| sameArgument(list, @field(y.PseudoClass.kind, @tagName(tag)), with_star),
                else => true,
            },
            .PseudoElement => |one| std.mem.eql(u8, one.name, y.PseudoElement.name) and sameArgument(one.argument, y.PseudoElement.argument, with_star) and
                one.part_names.len == 0 and y.PseudoElement.part_names.len == 0 and one.name_argument == null and y.PseudoElement.name_argument == null and
                one.class_arguments.len == 0 and y.PseudoElement.class_arguments.len == 0,
            .Attribute => |one| sameAttribute(one, y.Attribute),
            else => false,
        }) return false;
    }
    return true;
}

fn sameArgument(a: ?*const parser.SelectorList, b: ?*const parser.SelectorList, with_star: bool) bool {
    if (a == b) return true;
    return sameWith(a orelse return false, b orelse return false, if (with_star) .kept else .left_out);
}

fn sameAttribute(a: *const parser.AttributeSelector, b: *const parser.AttributeSelector) bool {
    if (!std.mem.eql(u8, a.name, b.name) or !std.mem.eql(u8, a.lower_name, b.lower_name) or a.namespace != b.namespace) return false;
    if (a.case != b.case or a.html_case_insensitive_value != b.html_case_insensitive_value) return false;
    if (std.meta.activeTag(a.matcher) != std.meta.activeTag(b.matcher)) return false;
    return switch (a.matcher) {
        .Presence => true,
        inline else => |one, tag| std.mem.eql(u8, one.value, @field(b.matcher, @tagName(tag)).value),
    };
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
    /// `[`
    attribute,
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
    out['['] = .attribute;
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
    const at = bytes.nameEnd(source, start);
    if (at == start) return null;
    const letter = source[start + @intFromBool(source[start] == '-' and at - start > 1)];
    return if (std.ascii.isAlphabetic(letter) or letter == '_') at - start else null;
}

/// A name with an escape in it, `.md\:w-1\/2`: a utility library's, whose classes are named after what they do.
const Escaped = struct {
    /// How long it is in the source, how long it is, and how long CSSOM writes it.
    length: usize = 0,
    count: usize = 0,
    written: usize = 0,

    /// The name at `start`. Null where none stands that is ASCII all through, or where it begins as a custom property does.
    fn at(source: []const u8, start: usize) ?Escaped {
        // "Would start an ident sequence" (CSS Syntax 3 4.3.9), of the bytes that no escape is.
        const second = start + @intFromBool(start < source.len and source[start] == '-');
        if (second >= source.len or (source[second] != '\\' and !std.ascii.isAlphabetic(source[second]) and source[second] != '_')) return null;
        var name: Escaped = .{};
        while (true) {
            const from = start + name.length;
            var end = from;
            while (kindAt(source, end) == .name) end += 1;
            name.count += end - from;
            name.written += end - from;
            name.length += end - from;
            if (end == source.len or source[end] != '\\') return if (end < source.len and source[end] >= 0x80) null else name;
            const escape = Escape.at(source, end) orelse return null;
            // (An escaped `-` at the start makes the digit behind it one that is written with an escape.)
            if (name.count == 0 and escape.byte == '-') return null;
            name.written += escape.writtenAs(source, start, name.count).len;
            name.count += 1;
            name.length += escape.length;
        }
    }

    /// Itself into `own` and what CSSOM writes into `text`, which are as long as `at` said.
    fn write(self: *const Escaped, source: []const u8, start: usize, own: []u8, text: []u8) void {
        const end = start + self.length;
        var from = start;
        var count: usize = 0;
        var written: usize = 0;
        while (from < end) {
            if (source[from] != '\\') {
                own[count] = source[from];
                text[written] = source[from];
                from += 1;
                written += 1;
            } else {
                const escape = Escape.at(source, from).?;
                own[count] = escape.byte;
                const as = escape.writtenAs(source, start, count);
                for (text[written..][0..as.len], as.bytes[0..as.len]) |*to, c| to.* = c;
                from += escape.length;
                written += as.len;
            }
            count += 1;
        }
    }

    /// "Consume an escaped code point" (CSS Syntax 3 4.3.7): the character, and how long it is in the source.
    const Escape = struct {
        byte: u8,
        length: usize,

        /// Null for one that is none, and for one of what is not a printing character of ASCII.
        fn at(source: []const u8, from: usize) ?Escape {
            var i = from + 1;
            if (i == source.len) return null;
            if (!std.ascii.isHex(source[i])) return if (std.ascii.isPrint(source[i]) and source[i] != ' ') .{ .byte = source[i], .length = 2 } else null;
            var value: u32 = 0;
            while (i < source.len and i < from + 7 and std.ascii.isHex(source[i])) : (i += 1) value = value * 16 + (std.fmt.charToDigit(source[i], 16) catch return null);
            if (i + 1 < source.len and source[i] == '\r' and source[i + 1] == '\n') i += 1;
            if (kindAt(source, i) == .space) i += 1;
            return if (value > ' ' and value < 0x7f) .{ .byte = @intCast(value), .length = i - from } else null;
        }

        /// CSSOM "serialize an identifier", of the character at `index` of the name at `start` of the source.
        fn writtenAs(self: *const Escape, source: []const u8, start: usize, index: usize) struct { bytes: [4]u8, len: usize } {
            const c = self.byte;
            // "Escaped as code point": a digit where a name cannot have one.
            if (std.ascii.isDigit(c) and (index == 0 or (index == 1 and source[start] == '-'))) return .{ .bytes = .{ '\\', '3', c, ' ' }, .len = 4 };
            return if (kinds[c] == .name) .{ .bytes = .{ c, 0, 0, 0 }, .len = 1 } else .{ .bytes = .{ '\\', c, 0, 0 }, .len = 2 };
        }
    };
};

/// A pseudo-class whose argument is a list of selectors, or, as `::slotted()`'s, the pseudo-element's, one compound selector.
const Function = enum {
    not,
    is,
    where,
    host,
    slotted,

    /// `element`: two colons stand before it.
    inline fn of(name: []const u8, element: bool) ?Function {
        if (element) return if (std.mem.eql(u8, name, "slotted")) .slotted else null;
        return switch (name[0]) {
            'n' => if (std.mem.eql(u8, name, "not")) .not else null,
            'i' => if (std.mem.eql(u8, name, "is")) .is else null,
            'w' => if (std.mem.eql(u8, name, "where")) .where else null,
            'h' => if (std.mem.eql(u8, name, "host")) .host else null,
            else => null,
        };
    }
};

/// Tell `to` what `source` is made of, in its order; where it ends, or null for a text that is no such list. The two that hear it hear the same.
inline fn walk(source: []const u8, nested: bool, to: anytype) ?usize {
    return listAt(.rule, source, 0, nested, to);
}

/// `walk` of `function`'s argument, which begins at `from`: to its `)`.
fn argument(function: Function, source: []const u8, from: usize, to: anytype) ?usize {
    return switch (function) {
        .not, .is, .where => listAt(.argument, source, from, false, to),
        .host, .slotted => listAt(.compound, source, from, false, to),
    };
}

inline fn listAt(comptime of: enum { rule, argument, compound }, source: []const u8, begin: usize, nested: bool, to: anytype) ?usize {
    var at = afterSpace(source, begin);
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
            to.begins(start + @intFromBool(starred and switch (kindAt(source, at + 1)) {
                .mark, .ampersand, .attribute => true,
                else => false,
            }));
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
            // Nothing comes behind a pseudo-element here: few things may.
            const element = while (true) switch (kindAt(source, at)) {
                .mark => {
                    const doubled = source[at] == ':' and at + 1 < source.len and source[at + 1] == ':';
                    const from = at + 1 + @intFromBool(doubled);
                    const length = nameLength(source, from) orelse 0;
                    if (from + length < source.len) switch (source[from + length]) {
                        '\\' => {
                            if (source[at] == ':') return null;
                            const name = Escaped.at(source, from) orelse return null;
                            to.escaped(source[at], from, &name);
                            at = from + name.length;
                            continue;
                        },
                        '(' => {
                            // (A list in a compound's compound may have compounds alone, which the parser sees to.)
                            if (source[at] != ':' or length == 0 or of == .compound) return null;
                            const function = Function.of(source[from..][0..length], doubled) orelse return null;
                            if (of == .argument and function == .slotted) return null;
                            // (The `)` is the compound's, as the name is.)
                            at = 1 + (to.function(function, from + length + 1) orelse return null);
                            if (function == .slotted) break true;
                            continue;
                        },
                        else => {},
                    };
                    if (length == 0) return null;
                    // (The parser writes the name of a pseudo-class or of a pseudo-element in lower case.)
                    if (source[at] == ':') for (source[from..][0..length]) |c| if (std.ascii.isUpper(c)) return null;
                    // "Pseudo-elements cannot be represented by the matches-any pseudo-class", nor by the others (Selectors 4 4.2).
                    if (of != .rule and (doubled or isOldElement(source[from..][0..length]))) return null;
                    if (doubled or (source[at] == ':' and isOldElement(source[from..][0..length]))) {
                        if (!to.pseudoElement(at, from, length)) return null;
                        at = from + length;
                        break true;
                    }
                    if (!to.marked(source[at], from, length)) return null;
                    at = from + length;
                },
                .attribute => {
                    const read = Attribute.at(source, at) orelse return null;
                    to.attribute(at, &read);
                    at = read.end;
                },
                .ampersand => {
                    // (Outside of any rule it is :scope, and the parser's.)
                    if (!nested) return null;
                    to.parent();
                    at += 1;
                },
                else => break false,
            };
            if (at == start) return null;
            const end = at;
            to.ends(end);
            at = afterSpace(source, at);
            // "A combinator after a pseudo-element is invalid" (Selectors 4 3.6.5).
            if (element and kindAt(source, at) != .end and kindAt(source, at) != .comma) return null;
            if (of != .rule and at < source.len and source[at] == ')') {
                to.complexEnds(false);
                return at;
            }
            if (of == .compound) return null;
            switch (kindAt(source, at)) {
                .end => {
                    if (of == .argument) return null;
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

/// Whether `name` is a pseudo-element with one colon too (Selectors 4 16, <legacy-pseudo-element-selector>).
inline fn isOldElement(name: []const u8) bool {
    return switch (name[0]) {
        'a' => std.mem.eql(u8, name, "after"),
        'b' => std.mem.eql(u8, name, "before"),
        'f' => std.mem.eql(u8, name, "first-line") or std.mem.eql(u8, name, "first-letter"),
        else => false,
    };
}

/// Whether `name` begins with "-webkit-", has more, and is in lower case, as CSSOM writes it.
fn isPrefixed(name: []const u8) bool {
    if (name.len <= "-webkit-".len or !std.mem.startsWith(u8, name, "-webkit-")) return false;
    for (name) |c| if (std.ascii.isUpper(c)) return false;
    return true;
}

/// An attribute selector of names in lower case and a value with no escape in it.
const Attribute = struct {
    name: []const u8,
    /// `=`, `~=` ...; none for `[name]`.
    operator: []const u8 = "",
    value: []const u8 = "",
    case: parser.AttributeCase = .default,
    /// Behind its `]`.
    end: usize = 0,

    fn at(source: []const u8, open: usize) ?Attribute {
        var i = afterSpace(source, open + 1);
        const length = nameLength(source, i) orelse return null;
        var read: Attribute = .{ .name = source[i..][0..length] };
        for (read.name) |c| if (std.ascii.isUpper(c)) return null;
        i = afterSpace(source, i + length);
        if (byteAt(source, i) != ']') {
            // <attr-matcher> = [ '~' | '|' | '^' | '$' | '*' ]? '='
            const operator = i;
            switch (byteAt(source, i)) {
                '=' => i += 1,
                '~', '|', '^', '$', '*' => {
                    if (byteAt(source, i + 1) != '=') return null;
                    i += 2;
                },
                else => return null,
            }
            read.operator = source[operator..i];
            i = afterSpace(source, i);
            const quote = byteAt(source, i);
            if (quote == '"' or quote == '\'') {
                i += 1;
                const start = i;
                while (byteAt(source, i) != quote) : (i += 1) switch (byteAt(source, i)) {
                    // One that CSSOM writes with an escape, has one, or has no end.
                    0...0x1f, '"', '\\', 0x7f => return null,
                    else => {},
                };
                read.value = source[start..i];
                i += 1;
            } else {
                const word = nameLength(source, i) orelse return null;
                read.value = source[i..][0..word];
                i += word;
            }
            i = afterSpace(source, i);
            // <attr-modifier> = i | s
            read.case = switch (byteAt(source, i)) {
                'i', 'I' => .insensitive,
                's', 'S' => .sensitive,
                else => .default,
            };
            if (read.case != .default) i = afterSpace(source, i + 1);
            if (byteAt(source, i) != ']') return null;
        }
        read.end = i + 1;
        return read;
    }

    /// 0 behind the text.
    inline fn byteAt(source: []const u8, i: usize) u8 {
        return if (i < source.len) source[i] else 0;
    }

    /// How long CSSOM writes it ("serialize a simple selector").
    fn textLength(self: *const Attribute) usize {
        const matcher = if (self.operator.len == 0) 0 else self.operator.len + 2 + self.value.len;
        return 2 + self.name.len + matcher + @as(usize, if (self.case == .default) 0 else 2);
    }
};

/// Whether the complex selector at `start` has an `&`.
fn names(source: []const u8, start: usize) bool {
    var at = start;
    var inside: usize = 0;
    while (true) : (at += 1) switch (kindAt(source, at)) {
        .ampersand => return true,
        .comma => if (inside == 0) return false,
        .end => return false,
        // (There may be one in its value. For one that is not read here the rest is of no use.)
        .attribute => at = (Attribute.at(source, at) orelse return false).end - 1,
        .other => switch (source[at]) {
            '\\' => at += 1,
            '(' => inside += 1,
            ')' => inside -|= 1,
            else => {},
        },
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
    source: []const u8,
    counts: Counts = .{},
    from: usize = 0,
    /// How deep the list is that is read; `counts.all` is what those of its level are made of, and `counts.starts` those of the others.
    level: u32 = 0,

    /// Which list begins where, once all are counted: those of a level behind the ones around them.
    fn places(self: *Counter) void {
        const counts = &self.counts;
        for (&counts.starts) |*start| {
            const its = start.*;
            start.* = counts.all;
            counts.all = counts.all.plus(its);
        }
    }

    /// The `:not(` or another, whose argument begins at `inside`: to its `)`.
    fn function(self: *Counter, which: Function, inside: usize) ?usize {
        if (self.level == levels) return null;
        self.counts.all.simples += 1;
        self.counts.lists += 1;
        self.counts.elements += @intFromBool(which == .slotted);
        self.ends(inside);
        const around = self.counts.all;
        const others = &self.counts.starts[self.level];
        self.counts.all = others.*;
        self.level += 1;
        const close = argument(which, self.source, inside, self) orelse return null;
        self.level -= 1;
        others.* = self.counts.all;
        self.counts.all = around;
        self.from = close;
        return close;
    }

    /// The implicit `&` of a nested rule's selector, and the combinator that it was written with.
    inline fn nesting(self: *Counter, written: ?u8) void {
        self.counts.all.simples += 1;
        self.counts.all.pairs += 1;
        self.counts.text += if (written == null) 2 else 4;
    }

    inline fn begins(self: *Counter, from: usize) void {
        self.from = from;
    }

    inline fn universal(self: *Counter) void {
        self.counts.all.simples += 1;
    }

    inline fn element(self: *Counter, _: usize, _: usize) void {
        self.counts.all.simples += 1;
    }

    inline fn marked(self: *Counter, _: u8, _: usize, _: usize) bool {
        self.counts.all.simples += 1;
        return true;
    }

    fn escaped(self: *Counter, _: u8, start: usize, name: *const Escaped) void {
        self.counts.all.simples += 1;
        self.ends(start);
        self.counts.text += @intCast(name.written);
        self.counts.names += @intCast(name.count);
        self.from = start + name.length;
    }

    /// The pseudo-element whose colon is at `colon`: CSSOM writes two.
    inline fn pseudoElement(self: *Counter, colon: usize, start: usize, length: usize) bool {
        self.counts.all.simples += 1;
        // (Whether it is one at all shows when it is written.)
        self.counts.elements += @intFromBool(isPrefixed(self.source[start..][0..length]));
        self.counts.text += @intFromBool(start == colon + 1);
        return true;
    }

    inline fn attribute(self: *Counter, open: usize, read: *const Attribute) void {
        self.counts.all.simples += 1;
        self.counts.attributes += 1;
        self.ends(open);
        self.counts.text += @intCast(read.textLength());
        self.from = read.end;
    }

    inline fn parent(self: *Counter) void {
        self.counts.all.simples += 1;
    }

    inline fn ends(self: *Counter, end: usize) void {
        self.counts.text += @intCast(end - self.from);
    }

    inline fn combinator(self: *Counter, written: u8) void {
        self.counts.all.pairs += 1;
        self.counts.text += @intCast(between(written).len);
    }

    inline fn complexEnds(self: *Counter, more: bool) void {
        self.counts.all.complexes += 1;
        if (more) self.counts.text += 2;
    }
};

const Writer = struct {
    source: []const u8,
    room: Room,
    /// How much of each of the room's slices is written: of what stands in rows, by the lists of the level that is read, and by those of the others.
    text: usize = 0,
    names: usize = 0,
    parts: Parts = .{},
    places: [levels]Parts,
    level: u32 = 0,
    lists: usize = 0,
    attributes: usize = 0,
    elements: usize = 0,
    /// Of the compound that is written: from where on its text is the source's, and is not written yet, and its first simple selector.
    from: usize = 0,
    first_simple: usize = 0,
    /// Every simple selector of it is :hover or :active (CompoundSelector.active_hover_quirk).
    pointed: bool = true,
    compound: parser.CompoundSelector = undefined,
    /// The first pair of the complex selector.
    first_pair: usize = 0,

    inline fn put(self: *Writer, simple: parser.SimpleSelector) void {
        self.room.simples[self.parts.simples] = simple;
        self.parts.simples += 1;
    }

    /// `Counter.function`, with the list that is its argument.
    fn function(self: *Writer, which: Function, inside: usize) ?usize {
        self.say(self.source[self.from..inside]);
        const around = .{ self.parts, self.first_simple, self.first_pair };
        const place = &self.places[self.level];
        self.parts = place.*;
        self.first_pair = self.parts.pairs;
        self.level += 1;
        const close = argument(which, self.source, inside, self) orelse return null;
        self.level -= 1;
        const list = &self.room.lists[self.lists];
        self.lists += 1;
        list.* = .{ .selectors = self.room.complexes[place.complexes..self.parts.complexes], .allocator = parser.owners_memory };
        place.* = self.parts;
        self.parts, self.first_simple, self.first_pair = around;
        self.from = close;
        self.pointed = false;
        self.put(.{ .PseudoClass = .{ .kind = switch (which) {
            .not => .{ .Not = list },
            .is => .{ .Is = list },
            .where => .{ .Where = list },
            .host => .{ .Host = list },
            .slotted => {
                const own = &self.room.elements[self.elements];
                self.elements += 1;
                own.* = .{ .name = "slotted", .argument = list };
                self.put(.{ .PseudoElement = own });
                return close;
            },
        } } });
        return close;
    }

    /// The name at `start` of the source, in the text.
    inline fn placed(self: *Writer, start: usize, length: usize) []const u8 {
        return self.room.text[self.text + (start - self.from) ..][0..length];
    }

    inline fn say(self: *Writer, words: []const u8) void {
        bytes.copyShort(self.room.text[self.text..][0..words.len], words);
        self.text += words.len;
    }

    fn nesting(self: *Writer, written: ?u8) void {
        self.put(.Nesting);
        self.room.pairs[self.parts.pairs] = .{ .combinator = combinatorOf(written orelse ' '), .compound = .{ .simple_selectors = self.room.simples[self.parts.simples - 1 ..][0..1] } };
        self.parts.pairs += 1;
        self.say("&");
        self.say(between(written orelse ' '));
    }

    inline fn begins(self: *Writer, from: usize) void {
        self.from = from;
        self.first_simple = self.parts.simples;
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
                if (kind != .Hover and kind != .Active) self.pointed = false;
                self.put(.{ .PseudoClass = .{ .kind = kind } });
                return true;
            },
        }
        self.pointed = false;
        return true;
    }

    fn escaped(self: *Writer, mark: u8, start: usize, name: *const Escaped) void {
        self.pointed = false;
        self.say(self.source[self.from..start]);
        self.from = start + name.length;
        const own = self.room.names[self.names..][0..name.count];
        self.names += name.count;
        name.write(self.source, start, own, self.room.text[self.text..][0..name.written]);
        self.text += name.written;
        self.put(if (mark == '.') .{ .Class = .{ .class_name = own } } else .{ .Id = .{ .id = own } });
    }

    inline fn pseudoElement(self: *Writer, colon: usize, start: usize, length: usize) bool {
        const word = self.source[start..][0..length];
        // "All other pseudo-elements whose names begin with "-webkit-" ... must be treated as valid at parse time" (Selectors 4 appendix B).
        const one = parser.PseudoElementSelector.plain(word) orelse prefixed: {
            if (!isPrefixed(word)) return false;
            const own = &self.room.elements[self.elements];
            self.elements += 1;
            const placed_name = self.placed(start, length);
            own.* = .{ .name = if (std.mem.eql(u8, word, parser.old_placeholder)) "placeholder" else if (std.mem.eql(u8, word, parser.old_file_button)) "file-selector-button" else placed_name };
            break :prefixed own;
        };
        if (start == colon + 1) {
            self.say(self.source[self.from..colon]);
            self.say(":");
            self.from = colon;
        }
        self.pointed = false;
        self.put(.{ .PseudoElement = one });
        return true;
    }

    fn attribute(self: *Writer, open: usize, read: *const Attribute) void {
        self.pointed = false;
        self.say(self.source[self.from..open]);
        self.from = read.end;
        self.say("[");
        const name = self.said(read.name);
        self.say(read.operator);
        const value = if (read.operator.len == 0) "" else value: {
            self.say("\"");
            const value = self.said(read.value);
            self.say("\"");
            break :value value;
        };
        self.say(switch (read.case) {
            .default => "]",
            .insensitive => " i]",
            .sensitive => " s]",
        });
        const own = &self.room.attributes[self.attributes];
        self.attributes += 1;
        own.* = .{
            .name = name,
            .lower_name = name,
            .matcher = if (read.operator.len == 0) .Presence else switch (read.operator[0]) {
                '=' => .{ .Exact = .{ .value = value } },
                '~' => .{ .Includes = .{ .value = value } },
                '|' => .{ .DashMatch = .{ .value = value } },
                '^' => .{ .Prefix = .{ .value = value } },
                '$' => .{ .Suffix = .{ .value = value } },
                else => .{ .Substring = .{ .value = value } },
            },
            .case = read.case,
            .html_case_insensitive_value = parser.isHtmlCaseInsensitiveValueAttribute(name),
        };
        self.put(.{ .Attribute = own });
    }

    /// `say`, and where it stands.
    inline fn said(self: *Writer, words: []const u8) []const u8 {
        const from = self.text;
        self.say(words);
        return self.room.text[from..self.text];
    }

    inline fn ends(self: *Writer, end: usize) void {
        self.say(self.source[self.from..end]);
        self.compound = .{ .simple_selectors = self.room.simples[self.first_simple..self.parts.simples], .active_hover_quirk = self.pointed and self.level == 0 };
    }

    inline fn combinator(self: *Writer, written: u8) void {
        self.room.pairs[self.parts.pairs] = .{ .combinator = combinatorOf(written), .compound = self.compound };
        self.parts.pairs += 1;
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
        const pairs = self.room.pairs[self.first_pair..self.parts.pairs];
        self.first_pair = self.parts.pairs;
        const complex = &self.room.complexes[self.parts.complexes];
        self.parts.complexes += 1;
        complex.* = .{ .compound = self.compound, .combinators = pairs };
        if (pairs.len != 0) {
            // They are kept from the subject on, to its left.
            std.mem.reverse(parser.CombinatorPair, pairs);
            complex.computeBacktrackingInfo();
        }
        if (more) self.say(", ");
    }
};
