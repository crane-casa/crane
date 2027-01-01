//! What stands between the braces of a style rule, one thing after the other, found by its marks where it stands in the text (GitHub #1042).
//!
//! A sheet's text was made tokens, a declaration's tokens a list, the list a text of its value, and that text was read again by the property's
//! grammar, which takes a text: four fifths of what a page's sheet cost. A declaration is a name, a `:` and what comes up to the `;` or the `}`
//! that ends it, the strings and brackets in it stepped over: that much its bytes say, each looked at once, and its value is the text as the page
//! wrote it.
//!
//! Where only the tokens say what a text is, the answer is `unknown`, and css.rules (`Tokens`) reads it from there: a comment or an escape in a
//! value, a bracket that another's mark closes, a string that the end of its line cuts off, a {}-block in a value, a name that is not ASCII, the end
//! of the text in the middle of something.
//!
//! Blink consumes tokens as it goes and gives the property's parser its stream of them (CSSParserImpl::ConsumeBlockContents,
//! core/css/parser/css_parser_impl.cc), and cssparser, Gecko's, a parser that stops at the `;` (Parser::parse_until_before). WebKit makes the
//! tokens of a whole sheet first (CSSTokenizer) and gives ranges of them. Here the values' readers take a text, and each looks at most of them once
//! (plain_values.zig), so what they need is where it ends.
//!
//! Spec: https://drafts.csswg.org/css-syntax-3/#consume-block-contents
//! Spec: https://drafts.csswg.org/css-syntax-3/#consume-declaration

const std = @import("std");
const nameEnd = @import("infra").bytes.nameEnd;
const tokenizer = @import("tokenizer.zig");
const value_text = @import("value_text.zig");
const Says = @import("declarations.zig").Says;

pub const BlockText = struct {
    text: []const u8,
    /// Where the next thing is looked for.
    at: usize = 0,

    /// As the text has it, borrowed from there.
    pub const Declaration = struct {
        /// In any case, with no escape in it.
        name: []const u8,
        /// With no white space around it, and no `!important`.
        value: []const u8,
        important: bool,
    };

    pub const Item = union(enum) {
        declaration: Declaration,
        /// A rule begins at `at`: no declaration stands there, and a `{` comes before the `;`.
        rule,
        /// An at-rule begins at `at`, or a lone `@`.
        at_rule,
        /// The `}` that ends the block is at `at`.
        end,
        /// The tokens have to say what is at `at` (or, behind white space, right after it).
        unknown,
    };

    /// The next thing of the block: a declaration as far as its `:`, or what `next` says of any other.
    pub const Begun = union(enum) {
        /// Its name, and where its value may begin.
        declaration: struct { name: []const u8, value: usize },
        rule,
        at_rule,
        end,
        unknown,
    };

    pub fn next(self: *BlockText) Item {
        return switch (self.begin()) {
            .declaration => |begun| self.finish(begun.name, begun.value),
            .rule => .rule,
            .at_rule => .at_rule,
            .end => .end,
            .unknown => .unknown,
        };
    }

    pub inline fn begin(self: *BlockText) Begun {
        const text = self.text;
        while (true) {
            // White space and `;` between the things of a block are discarded, and comments everywhere. (In most sheets a `;` alone.)
            var start = self.at;
            while (start < text.len and (marks[text[start]] == .semicolon or marks[text[start]] == .space)) start += 1;
            if (start < text.len and text[start] == '/') start = afterSpace(text, start, true) orelse return .unknown;
            self.at = start;
            if (start == text.len) return .unknown;
            switch (marks[text[start]]) {
                .name => {
                    var at = nameEnd(text, start + 1);
                    // The name goes on with a letter that is not ASCII, and with an escape.
                    if (at < text.len and (text[at] >= 0x80 or text[at] == '\\' or text[at] == 0)) return .unknown;
                    const name = text[start..at];
                    if (tokenizer.startsPlainIdent(name)) {
                        while (at < text.len and marks[text[at]] == .space) at += 1;
                        if (at < text.len) switch (text[at]) {
                            ':' => return .{ .declaration = .{ .name = name, .value = at + 1 } },
                            '/' => return .unknown,
                            else => {},
                        };
                    }
                },
                .close_brace => return .end,
                .at => return .at_rule,
                // A name begins with an escape too, and with a letter that is not ASCII.
                .escape, .nul => return .unknown,
                else => if (text[start] >= 0x80) return .unknown,
            }
            // "Consume a qualified rule", which a `;` ends as well here: nothing then.
            const found = find(text, start, .prelude) orelse return .unknown;
            if (found.mark == .open_brace) return .rule;
            self.at = found.at;
        }
    }

    /// The value that begins at `from`, where it is one word, one number with its unit or one `#` colour and nothing else, as most are: found by the word's
    /// own end. Null, and nothing is done, for any other.
    pub inline fn oneWord(self: *BlockText, from: usize) ?[]const u8 {
        const text = self.text;
        var start = from;
        while (start < text.len and marks[text[start]] == .space) start += 1;
        if (start == text.len) return null;
        var end = nameEnd(text, start + @intFromBool(text[start] == '#' or text[start] == '+'));
        if (end < text.len and text[end] == '.') end = nameEnd(text, end + 1);
        if (end < text.len and text[end] == '%') end += 1;
        var at = end;
        while (at < text.len and marks[text[at]] == .space) at += 1;
        if (end == start or at == text.len or (text[at] != ';' and text[at] != '}')) return null;
        self.at = at;
        return text[start..end];
    }

    /// The declaration of `name` whose value may begin at `from`; a rule, `a:hover {`; or `unknown`.
    pub inline fn finish(self: *BlockText, name: []const u8, from: usize) Item {
        const found = find(self.text, from, .value) orelse return .unknown;
        var value = withoutSpace(self.text, from, found.at);
        // `a:hover {` is a rule's. A block alone is a value, and a custom property's may have one beside others.
        if (found.mark == .open_brace) return if (value.len == 0 or std.mem.startsWith(u8, name, "--")) .unknown else .rule;
        const important = found.bang and importantOf(&value);
        // (`red !ie`, and an `important` with something in it.)
        if (found.bang and !important) return .unknown;
        self.at = found.at;
        return .{ .declaration = .{ .name = name, .value = value, .important = important } };
    }
};

/// Where the `{` is of the rule that begins at `start`, at a sheet's top level or in another's block. Null where the tokens have to say: a `;` or a
/// `}` comes first, or its text begins as a custom property does ("consume a qualified rule", CSS Syntax 3 5.5.3).
pub fn blockOf(text: []const u8, start: usize) ?usize {
    if (start < text.len and text[start] == '\\' or std.mem.startsWith(u8, text[start..], "--") or std.mem.startsWith(u8, text[start..], "-\\")) return null;
    const found = find(text, start, .prelude) orelse return null;
    return if (found.mark == .open_brace) found.at else null;
}

/// Behind the white space and the comments at `from`, and in a block behind each `;` too. Null where a comment has no end.
pub fn afterSpace(text: []const u8, from: usize, comptime in_block: bool) ?usize {
    var at = from;
    while (at < text.len) switch (marks[text[at]]) {
        .space => at += 1,
        .semicolon => if (in_block) {
            at += 1;
        } else break,
        .slash => at = afterComment(text, at) orelse break,
        else => break,
    };
    if (at + 1 < text.len and text[at] == '/' and text[at + 1] == '*') return null;
    return at;
}

/// `text[from..to]` with no white space at either end.
inline fn withoutSpace(text: []const u8, from: usize, to: usize) []const u8 {
    var start = from;
    var end = to;
    while (start < end and marks[text[start]] == .space) start += 1;
    while (end > start and marks[text[end - 1]] == .space) end -= 1;
    return text[start..end];
}

/// The last two tokens "!" and "important" make a declaration important,
/// and leave its value.
pub fn importantOf(value: *[]const u8) bool {
    const word = "important";
    if (!std.ascii.endsWithIgnoreCase(value.*, word)) return false;
    const before = std.mem.trimEnd(u8, value.*[0 .. value.len - word.len], white_space);
    if (before.len == 0 or before[before.len - 1] != '!') return false;
    value.* = std.mem.trimEnd(u8, before[0 .. before.len - 1], white_space);
    return true;
}

pub const white_space = " \t\n\r\x0c";

const Mark = enum(u8) {
    // Nothing in a value or a selector.
    none,
    space,
    name,
    at,
    // The rest are.
    semicolon,
    open_brace,
    close_brace,
    open_paren,
    open_square,
    close_paren,
    close_square,
    quote,
    bang,
    slash,
    escape,
    /// No text that is no token's.
    nul,
};

const marks: [256]Mark = blk: {
    var out: [256]Mark = @splat(.none);
    for (0..256) |c| if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_') {
        out[c] = .name;
    };
    for (white_space) |c| out[c] = .space;
    out['@'] = .at;
    out[';'] = .semicolon;
    out['{'] = .open_brace;
    out['}'] = .close_brace;
    out['('] = .open_paren;
    out['['] = .open_square;
    out[')'] = .close_paren;
    out[']'] = .close_square;
    out['"'] = .quote;
    out['\''] = .quote;
    out['!'] = .bang;
    out['/'] = .slash;
    out['\\'] = .escape;
    out[0] = .nul;
    break :blk out;
};

/// Which of the sixteen bytes at `at` are something in a value or a selector (`Mark`), and each `|` among them.
inline fn marksAt(text: []const u8, at: usize) u16 {
    const bytes = bytesAt(text, at);
    // `[`, `\` and `]` are `{`, `|` and `}` but for one bit; `!` and `"`, and `'`, `(` and `)`, stand side by side.
    return @bitCast(((bytes | @as(Bytes, @splat(0x20))) -% @as(Bytes, @splat('{')) <= @as(Bytes, @splat(2))) |
        (bytes -% @as(Bytes, @splat('\'')) <= @as(Bytes, @splat(2))) | (bytes -% @as(Bytes, @splat('!')) <= @as(Bytes, @splat(1))) |
        (bytes == @as(Bytes, @splat(';'))) | (bytes == @as(Bytes, @splat('/'))) | (bytes == @as(Bytes, @splat(0))));
}

/// The `;`, `{` or `}` that `at` is the place of, and whether a `!` stands before it.
const Found = struct { at: usize, mark: Mark, bang: bool };

/// The first `;`, `{` or `}` behind `from` that is in no string and no bracket. Null where the tokens have to say. Sixteen bytes are looked at together,
/// and then those among them that are marks.
fn find(text: []const u8, from: usize, comptime of: enum { value, prelude }) ?Found {
    var at = from;
    var bang = false;
    // The brackets that are open, and which of them are `[`.
    var depth: usize = 0;
    var squares: u64 = 0;
    while (at < text.len) {
        var found = marksAt(text, at);
        var next = at + 16;
        while (found != 0) {
            const i = at + @ctz(found);
            found &= found - 1;
            const mark = marks[text[i]];
            // Behind what is stepped over.
            const behind = switch (mark) {
                .semicolon => if (depth == 0) return .{ .at = i, .mark = mark, .bang = bang } else continue,
                .open_brace, .close_brace => return if (depth == 0) .{ .at = i, .mark = mark, .bang = bang } else null,
                .open_paren => paren: {
                    if (depth == 64) return null;
                    switch (urlAt(text, i)) {
                        .no => {},
                        .unknown => return null,
                        // One token, to its `)`.
                        .ends => |end| break :paren end,
                    }
                    depth += 1;
                    continue;
                },
                .open_square => {
                    if (depth == 64) return null;
                    squares |= @as(u64, 1) << @intCast(depth);
                    depth += 1;
                    continue;
                },
                .close_paren, .close_square => {
                    if (depth == 0) return null;
                    depth -= 1;
                    const bit = @as(u64, 1) << @intCast(depth);
                    if ((squares & bit != 0) != (mark == .close_square)) return null;
                    squares &= ~bit;
                    continue;
                },
                .quote => afterString(text, i) orelse return null,
                .bang => {
                    bang = true;
                    continue;
                },
                .slash => comment: {
                    if (i + 1 == text.len or text[i + 1] != '*') continue;
                    // (A value is kept as it is written, or read again: the text of its tokens.)
                    if (of == .value) return null;
                    break :comment afterComment(text, i) orelse return null;
                },
                .escape => escape: {
                    if (of == .value or i + 1 == text.len or marks[text[i + 1]] == .nul or isNewline(text[i + 1])) return null;
                    break :escape i + 2;
                },
                .nul => return null,
                // (`|`)
                .none, .space, .name, .at => continue,
            };
            next = @max(at + 16, behind);
            if (behind - at >= 16) break;
            found &= @as(u16, 0xffff) << @intCast(behind - at);
        }
        at = next;
    }
    return null;
}

/// Where the `}` is of the block whose content begins at `from`, if its declarations can be read some other time, by themselves (GitHub #1080): the end
/// is found sixteen bytes at a time, and what a sheet has to know of its rules at once is known of these with nothing read. Null where the block has
///
/// - a `{`, a rule's of its own, which is matched by itself (CSS Nesting 1), or an `@`;
/// - a function that takes a resource, url(), src() or an image-set(): what a sheet may load is asked when it is read, and a url is resolved then;
/// - a function and a string, which a substitution may bring together as a url;
/// - what only the tokens tell the end of: an escape outside of a string, a bracket that another's mark closes or that the `}` finds open, a string or
///   a comment with no end.
///
/// So a property's name stands in such a block as it is written, and the look at its bytes tells whether one of contain-intrinsic-*, content-visibility or
/// scroll-snap-type may be there.
pub fn laterEnd(text: []const u8, from: usize) ?struct { at: usize, updates: bool } {
    var at = from;
    var updates = false;
    // The brackets that are open, and which of them are `[`.
    var depth: usize = 0;
    var squares: u64 = 0;
    var string = false;
    var function = false;
    while (at < text.len) {
        const bytes = bytesAt(text, at);
        // `[`, `\` and `]` are `{`, `|` and `}` but for one bit; `'`, `(` and `)` stand side by side too.
        const braces = (bytes | @as(Bytes, @splat(0x20))) -% @as(Bytes, @splat('{')) <= @as(Bytes, @splat(2));
        const brackets = bytes -% @as(Bytes, @splat('\'')) <= @as(Bytes, @splat(2));
        const others = (bytes == @as(Bytes, @splat('"'))) | (bytes == @as(Bytes, @splat('/'))) | (bytes == @as(Bytes, @splat('@')));
        // (The first name has a `c-` at its end, the second a `t-v`, the third a `p-t` and the fourth an `n-t` in the middle: few other words have one of these.)
        const lower = bytes | @as(Bytes, @splat(0x20));
        const after = bytesAt(text, at + 2) | @as(Bytes, @splat(0x20));
        const names = (bytesAt(text, at + 1) == @as(Bytes, @splat('-'))) & ((lower == @as(Bytes, @splat('c'))) | (after == @as(Bytes, @splat('v'))) |
            (((lower == @as(Bytes, @splat('p'))) | (lower == @as(Bytes, @splat('n')))) & (after == @as(Bytes, @splat('t')))));
        var found: u16 = @bitCast(braces | brackets | others | names);
        var next = at + 16;
        while (found != 0) {
            const i = at + @ctz(found);
            found &= found - 1;
            switch (text[i]) {
                '}' => return if (depth == 0 and !(string and function)) .{ .at = i, .updates = updates } else null,
                '{', '\\', '@' => return null,
                'c', 'C', 't', 'T' => updates = updates or std.ascii.endsWithIgnoreCase(text[from .. i + 2], remembered_names[0]) or
                    i - from >= 6 and std.ascii.startsWithIgnoreCase(text[i - 6 ..], remembered_names[1]),
                'p', 'P' => updates = updates or i - from >= 10 and std.ascii.startsWithIgnoreCase(text[i - 10 ..], snapping_name),
                'n', 'N' => updates = updates or i - from >= 7 and std.ascii.startsWithIgnoreCase(text[i - 7 ..], trying_name),
                '(', '[' => |bracket| {
                    if (depth == 64) return null;
                    if (bracket == '[') {
                        squares |= @as(u64, 1) << @intCast(depth);
                    } else {
                        if (takesResource(text[from..i])) return null;
                        function = true;
                    }
                    depth += 1;
                },
                ')', ']' => |bracket| {
                    if (depth == 0) return null;
                    depth -= 1;
                    const bit = @as(u64, 1) << @intCast(depth);
                    if ((squares & bit != 0) != (bracket == ']')) return null;
                    squares &= ~bit;
                },
                '"', '\'', '/' => |mark| {
                    // What is in them is stepped over, in this group and in the next ones.
                    const behind = if (mark == '/') (if (i + 1 < text.len and text[i + 1] == '*') afterComment(text, i) else continue) else afterString(text, i);
                    next = @max(at + 16, behind orelse return null);
                    string = string or mark != '/';
                    const stepped = behind.? - at;
                    if (stepped >= 16) break;
                    found &= @as(u16, 0xffff) << @intCast(stepped);
                },
                // (`|`)
                else => {},
            }
        }
        at = next;
    }
    return null;
}

const Bytes = @Vector(16, u8);

/// The sixteen bytes at `at`, with white space behind the end of the text.
inline fn bytesAt(text: []const u8, at: usize) Bytes {
    if (at + 16 <= text.len) return text[at..][0..16].*;
    var last: [16]u8 = @splat(' ');
    const rest = text[@min(at, text.len)..];
    @memcpy(last[0..rest.len], rest);
    return last;
}

/// Whether `text`, a value's, has to be read for a resource that it names: one of its `(` stands behind the name of a function that takes one
/// (`takesResource`), or it has an escape, with which no name is seen. Of a hundred values of today's sheets with a function in them - var(), calc(),
/// rgb() - a few do.
pub fn mayNameResource(text: []const u8) bool {
    var at: usize = 0;
    while (at < text.len) : (at += 16) {
        const bytes = bytesAt(text, at);
        var found: u16 = @bitCast((bytes == @as(Bytes, @splat('('))) | (bytes == @as(Bytes, @splat('\\'))) | (bytes == @as(Bytes, @splat('@'))));
        while (found != 0) {
            const i = at + @ctz(found);
            found &= found - 1;
            if (text[i] != '(' or takesResource(text[0..i])) return true;
        }
    }
    return false;
}

/// Whether `before`, up to a `(`, ends with the name of a function that takes a resource, or with a longer one that ends as they do.
fn takesResource(before: []const u8) bool {
    if (before.len < 3) return false;
    return switch (before[before.len - 1] | 0x20) {
        'l' => std.ascii.endsWithIgnoreCase(before, "url"),
        'c' => std.ascii.endsWithIgnoreCase(before, "src"),
        't' => std.ascii.endsWithIgnoreCase(before, "image-set"),
        else => false,
    };
}

/// What of `open` a declaration in `text`, a block's or a sheet's, may say; `loads` is not asked here (`namesResource`). A name with an escape in it is not
/// seen. The first two are looked for together: a sheet that says neither is read to its end for them once.
///
/// - `animates`: one of transition-* or animation-*. It has the word "transition" or "animation" in it, in any case, or declares the shorthand of them all, `all`.
/// - `remembers`: one of contain-intrinsic-*, or of content-visibility, that says `auto`. It has the word in it, in any case, and before the next `;` or `}` that
///   keyword, or what may stand for it: a function, an escape, a comment. Or one of position-try, or of position-try-fallbacks, whatever it says.
/// - `scroll_sides`: `mayPutScrollSides`.
/// - `snaps`: one of scroll-snap-type, or of what may be it, whatever it says.
pub fn says(text: []const u8, open: Says) Says {
    const animation = "animation";
    const transition = "transition";
    var found: Says = .{ .scroll_sides = open.scroll_sides and mayPutScrollSides(text) };
    var left = open.of(.{ .animates = true, .remembers = true, .snaps = true });
    if (left.isNone()) return found;
    // "animation" has its `ni` at 1, "transition" its `ns` at 3, "contain-intrinsic-" one at 13, "content-visibility" its `-v` at 7, "scroll-snap-type" its `ll`
    // at 4 and "position-try" its `ry` at 10: few other words have these.
    var at: usize = 0;
    while (at < text.len) : (at += 16) {
        const first = bytesAt(text, at) | @as(Bytes, @splat(0x20));
        const second = bytesAt(text, at + 1) | @as(Bytes, @splat(0x20));
        var pairs: u16 = @bitCast(((first == @as(Bytes, @splat('n'))) & ((second == @as(Bytes, @splat('i'))) | (second == @as(Bytes, @splat('s'))))) |
            ((first == @as(Bytes, @splat('l'))) & (second == @as(Bytes, @splat('l')))) | ((first == @as(Bytes, @splat('-'))) & (second == @as(Bytes, @splat('v')))) |
            ((first == @as(Bytes, @splat('r'))) & (second == @as(Bytes, @splat('y')))));
        while (pairs != 0) {
            const i = at + @ctz(pairs);
            pairs &= pairs - 1;
            const here: Says = .{
                .animates = left.animates and ((i >= 1 and std.ascii.startsWithIgnoreCase(text[i - 1 ..], animation)) or
                    (i >= 3 and std.ascii.startsWithIgnoreCase(text[i - 3 ..], transition)) or (i >= 1 and declaresAll(text, i - 1))),
                .remembers = left.remembers and (isAuto(text, i, 13, remembered_names[0]) or isAuto(text, i, 7, remembered_names[1]) or
                    (i >= 10 and std.ascii.startsWithIgnoreCase(text[i - 10 ..], trying_name))),
                .snaps = left.snaps and i >= 4 and std.ascii.startsWithIgnoreCase(text[i - 4 ..], snapping_name),
            };
            if (here.isNone()) continue;
            found = found.with(here);
            left = left.without(here);
            if (left.isNone()) return found;
        }
    }
    return found;
}

/// What the names begin with of the properties whose `auto` has a document look at an element at each update: of how large it was, and of whether anybody sees it.
const remembered_names = [_][]const u8{ "contain-intrinsic-", "content-visibility" };

/// What the names begin with of the properties that say where else a box may stand, of which an update notes the one that it does.
const trying_name = "position-try";

/// The property by which a layout may scroll (`Says.snaps`).
const snapping_name = "scroll-snap-type";

/// Whether a property whose name begins with `name`, of which the byte at `i` is the one at `place`, may have the keyword `auto` in its value.
fn isAuto(text: []const u8, i: usize, place: usize, name: []const u8) bool {
    if (i < place or !std.ascii.startsWithIgnoreCase(text[i - place ..], name)) return false;
    const rest = text[i - place + name.len ..];
    const value = rest[0 .. std.mem.indexOfAny(u8, rest, ";}") orelse rest.len];
    return std.ascii.findIgnoreCase(value, "auto") != null or std.mem.indexOfAny(u8, value, "(\\/") != null;
}

/// Whether a declaration in `text`, a block's or a sheet's, may be one of scroll-margin-* or scroll-padding-*, or of the shorthand of either: it has
/// the word in it, in any case. (`all` takes keywords alone, which put none; a name with an escape in it is not seen here.)
fn mayPutScrollSides(text: []const u8) bool {
    var at: usize = 0;
    while (std.ascii.findIgnoreCasePos(text, at, "scroll-")) |found| {
        at = found + "scroll-".len;
        if (std.ascii.startsWithIgnoreCase(text[at..], "margin") or std.ascii.startsWithIgnoreCase(text[at..], "padding")) return true;
    }
    return false;
}

/// Whether a declaration of `all` begins at `start`.
fn declaresAll(text: []const u8, start: usize) bool {
    const word = "all";
    if (!std.ascii.startsWithIgnoreCase(text[start..], word)) return false;
    // (`x-all:` and `.all:hover` are other names.)
    if (start != 0) switch (marks[text[start - 1]]) {
        .name, .escape => return false,
        else => if (std.mem.indexOfScalar(u8, ".#:", text[start - 1]) != null) return false,
    };
    var at = start + word.len;
    while (at < text.len and marks[text[at]] == .space) at += 1;
    // (A comment may stand before the colon.)
    return at < text.len and (text[at] == ':' or text[at] == '/');
}

/// Whether the tokens of `text`, a sheet's, have a function that names a resource - url(), src(), an image-set() - or an @font-face; with `given`, also
/// one that may be given a resource, being replaced at computed-value time, var(). Found sixteen bytes at a time, what is in strings and comments stepped
/// over. Null where the tokens have to say: an escape in such a name, a letter that is not ASCII or a `!` before it, a string or a comment with no end.
pub fn namesResource(text: []const u8, given: bool) ?bool {
    var at: usize = 0;
    // As far as the last escape reaches: six digits, and a space.
    var escaped: usize = 0;
    while (at < text.len) {
        const bytes = bytesAt(text, at);
        // (`'` and `(` stand side by side.)
        var found: u16 = @bitCast((bytes -% @as(Bytes, @splat('\'')) <= @as(Bytes, @splat(1))) | (bytes == @as(Bytes, @splat('"'))) | (bytes == @as(Bytes, @splat('/'))) |
            (bytes == @as(Bytes, @splat('@'))) | (bytes == @as(Bytes, @splat('\\'))));
        var next = at + 16;
        while (found != 0) {
            const i = at + @ctz(found);
            found &= found - 1;
            const behind = switch (text[i]) {
                '(' => {
                    const start = nameBefore(text, i);
                    if (start != 0) {
                        // (`<!--url(`)
                        if (start <= escaped or text[start - 1] >= 0x80 or text[start - 1] == 0 or text[start - 1] == '!') return null;
                        // `#var(` is a hash and a bracket, `@var(` an at-rule's name and one.
                        if (text[start - 1] == '#' or text[start - 1] == '@') continue;
                    }
                    const name = text[start..i];
                    if (name.len == 0 or !tokenizer.startsPlainIdent(name) or !value_text.mayNameResource(name, given)) continue;
                    // (`url(a b)` is no url, and takes what comes up to its `)` with it.)
                    return if (std.ascii.eqlIgnoreCase(name, "url") and urlAt(text, i) == .unknown) null else true;
                },
                '@' => {
                    const word = "font-face";
                    if (!std.ascii.startsWithIgnoreCase(text[i + 1 ..], word)) continue;
                    const end = i + 1 + word.len;
                    if (end == text.len) return true;
                    if (text[end] >= 0x80 or text[end] == 0) return null;
                    switch (marks[text[end]]) {
                        .name => continue,
                        .escape => return null,
                        else => return true,
                    }
                },
                '\\' => behind: {
                    const start = nameBefore(text, i);
                    if (start != 0 and text[start - 1] == '@') return null;
                    escaped = i + 8;
                    break :behind i + 2;
                },
                '/' => if (i + 1 < text.len and text[i + 1] == '*') afterComment(text, i) orelse return null else continue,
                else => afterString(text, i) orelse return null,
            };
            next = @max(at + 16, behind);
            if (behind - at >= 16) break;
            found &= @as(u16, 0xffff) << @intCast(behind - at);
        }
        at = next;
    }
    return false;
}

/// Where the letters, digits, `-` and `_` begin that stand right before `end`.
fn nameBefore(text: []const u8, end: usize) usize {
    var start = end;
    while (start > 0 and marks[text[start - 1]] == .name) start -= 1;
    return start;
}

/// Whether the `(` at `paren` opens a url that is one token ("consume a url token"), and where that ends. (`url("a")` is a function with a string.)
fn urlAt(text: []const u8, paren: usize) union(enum) { no, unknown, ends: usize } {
    if (paren < 3 or !std.ascii.eqlIgnoreCase(text[paren - 3 .. paren], "url")) return .no;
    if (paren > 3) {
        // `myurl(` is another function; `é`, an escape, `#` and `@` begin names too.
        const before = text[paren - 4];
        if (marks[before] == .name) return .no;
        if (before >= 0x80 or before == '#' or before == '@' or marks[before] == .escape) return .unknown;
    }
    var at = paren + 1;
    while (at < text.len and marks[text[at]] == .space) at += 1;
    if (at < text.len and marks[text[at]] == .quote) return .no;
    while (at < text.len) : (at += 1) switch (text[at]) {
        ')' => return .{ .ends = at + 1 },
        ' ', '\t', '\n', '\r', 0x0c => {
            while (at < text.len and marks[text[at]] == .space) at += 1;
            return if (at < text.len and text[at] == ')') .{ .ends = at + 1 } else .unknown;
        },
        // A bad one, or one with an escape.
        '"', '\'', '(', '\\', 0...8, 0x0b, 0x0e...0x1f, 0x7f => return .unknown,
        else => {},
    };
    return .unknown;
}

/// Behind the string that the quote at `start` opens; null for one that is cut off.
fn afterString(text: []const u8, start: usize) ?usize {
    const quote = text[start];
    var at = start + 1;
    while (at < text.len) : (at += 1) {
        const c = text[at];
        if (c == quote) return at + 1;
        if (c == '\\') at += 1 else if (isNewline(c) or c == 0) return null;
    }
    return null;
}

/// Behind the comment at `start`; null where none begins, and for one with no end.
fn afterComment(text: []const u8, start: usize) ?usize {
    if (start + 1 >= text.len or text[start + 1] != '*') return null;
    return (std.mem.indexOfPos(u8, text, start + 2, "*/") orelse return null) + 2;
}

inline fn isNewline(c: u8) bool {
    return c == '\n' or c == '\r' or c == 0x0c;
}
