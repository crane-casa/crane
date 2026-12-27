//! Which rules of an SVG picture's style sheets hold for an element (GitHub #1766):
//! the selectors of Selectors 4 that ask for an element's name, its id, its classes,
//! whether it is the root or the first of those that stand in one, and what it stands
//! in or behind. One that asks for anything else, as an attribute, another
//! pseudo-class or a name with an escape in it, is left out: its rule holds for the
//! other selectors alone that it has.
//!
//! A selector is read once, into its parts, `.a>rect` into two. Each element of the
//! file is held against each part once, when it begins: against the words that the
//! part asks for, and against what is known by then of the part before it, namely
//! which of the open elements matched that, and of the last and the earlier ones in
//! the same element whether one did. So nothing goes back, nothing calls itself, and
//! what an element costs is known before (`steps`): the parts, however they are
//! nested.

const std = @import("std");
const sorting = @import("sorting");
const Allocator = std.mem.Allocator;

pub const white = " \t\r\n\x0c";

/// What a rule has: where its values stand, and how much its selector asks for, the
/// most of which wins (Selectors 4, 15): ids, then classes and what is like them,
/// then names, above the 32 bits of a rule's own place.
pub const Rule = struct { values: u32, specificity: u64 };

const of_id: u64 = 1 << 52;
const of_class: u64 = 1 << 42;
const of_name: u64 = 1 << 32;

/// What a selector of one class asks for.
pub const one_class = of_class;

/// So many of one kind, of which a thousand and more count as 1023.
fn times(count: u64, each: u64) u64 {
    return @as(u64, @min(count, 1023)) * each;
}

const Part = struct {
    /// Its words, in `Selectors.words` until they are in order, and in `needs` then.
    from: u32,
    to: u32,
    /// Whether it asks for the first of those that stand in an element, and for the root.
    first: bool = false,
    root: bool = false,
    /// What has to be known of the part before it, a mark of `Met`; 0 for the first part.
    asks: u8,
    /// Of the last part.
    rule: ?Rule = null,
};

/// What is known of a part at an element that is open.
const Met = struct {
    /// The element matched it.
    const itself = 1;
    /// It did, or one that it stands in.
    const around = 2;
    /// The last one that has begun in it did.
    const last = 4;
    /// One that has begun in it did.
    const earlier = 8;
};

/// A name, an id with its `#`, or a class with its `.`, as it stands in the sheet, and
/// which of `Selectors.needs` it is.
const Word = struct {
    text: []const u8,
    need: u32,

    fn before(_: void, a: Word, b: Word) bool {
        return std.mem.lessThan(u8, a.text, b.text);
    }

    /// What an element has: a name with no mark, an id, or a class.
    const Own = struct { mark: ?u8, text: []const u8 };

    fn compare(own: Own, word: Word) std.math.Order {
        const mark = own.mark orelse return std.mem.order(u8, own.text, word.text);
        const order = std.math.order(mark, word.text[0]);
        return if (order == .eq) std.mem.order(u8, own.text, word.text[1..]) else order;
    }
};

/// All of them that are more than a class. The text of the sheets stands as long as
/// this does; what it allocates goes with the decode.
pub const Selectors = struct {
    allocator: Allocator,
    parts: std.ArrayList(Part) = .empty,
    /// Each word once, in order, when all sheets are read (`settle`), and for each
    /// need of a part which of them it is.
    words: std.ArrayList(Word) = .empty,
    needs: std.ArrayList(u32) = .empty,
    /// For each word the last element that had it, by its number.
    had: std.ArrayList(u32) = .empty,
    elements: u32 = 0,
    /// The file and each element that is open: the marks of each part, and behind them
    /// whether an element has begun in it.
    open: std.ArrayList(u8) = .empty,
    /// The rules that hold for the element that began last.
    rules: std.ArrayList(Rule) = .empty,

    pub const Read = union(enum) {
        /// It asks for this class and nothing else, and is not kept here.
        class: []const u8,
        kept,
        left_out,
        /// It is no selector, which makes its whole rule none (Selectors 4, 3.9).
        none,
    };

    /// How much there is, for `back`.
    pub const Mark = struct { parts: usize, words: usize };

    pub fn mark(self: *const Selectors) Mark {
        return .{ .parts = self.parts.items.len, .words = self.words.items.len };
    }

    /// Forgets what was read since.
    pub fn back(self: *Selectors, to: Mark) void {
        self.parts.shrinkRetainingCapacity(to.parts);
        self.words.shrinkRetainingCapacity(to.words);
    }

    /// Reads the selector that begins at `at`, whose rule has `values`. `at` is at the
    /// comma behind it then, or at the end, but where there is none.
    pub fn read(self: *Selectors, text: []const u8, at: *usize, values: u32) Allocator.Error!Read {
        const before = self.mark();
        const said = try self.readParts(text, at, values);
        if (said != .kept) self.back(before);
        if (said == .left_out) skip(text, at);
        return said;
    }

    fn readParts(self: *Selectors, text: []const u8, at: *usize, values: u32) Allocator.Error!Read {
        const parts = self.parts.items.len;
        const words = self.words.items.len;
        var ids: u64 = 0;
        var classes: u64 = 0;
        var names: u64 = 0;
        var asks: u8 = 0;
        _ = skipWhite(text, at);
        while (true) {
            var part: Part = .{ .from = @intCast(self.words.items.len), .to = 0, .asks = asks };
            const from = at.*;
            if (at.* < text.len and text[at.*] == '*') {
                at.* += 1;
            } else if (lengthOfName(text[at.*..])) |len| {
                if (len != 0) try self.word(text, at, len);
                names += @intFromBool(len != 0);
            } else return .left_out;
            while (at.* < text.len) switch (text[at.*]) {
                '.', '#' => |kind| {
                    const len = lengthOfName(text[at.* + 1 ..]) orelse return .left_out;
                    if (len == 0) return .none;
                    try self.word(text, at, 1 + len);
                    if (kind == '#') ids += 1 else classes += 1;
                },
                ':' => {
                    const len = lengthOfName(text[at.* + 1 ..]) orelse return .left_out;
                    const pseudo = text[at.* + 1 ..][0..len];
                    if (std.ascii.eqlIgnoreCase(pseudo, "first-child")) part.first = true else if (std.ascii.eqlIgnoreCase(pseudo, "root")) part.root = true else return .left_out;
                    at.* += 1 + len;
                    classes += 1;
                },
                '[', '|', '\\' => return .left_out,
                else => break,
            };
            if (at.* == from) return if (at.* < text.len and text[at.*] == '&') .left_out else .none;
            part.to = @intCast(self.words.items.len);
            try self.parts.append(self.allocator, part);
            const apart = skipWhite(text, at);
            if (at.* == text.len or text[at.*] == ',') break;
            asks = switch (text[at.*]) {
                '>' => Met.itself,
                '+' => Met.last,
                '~' => Met.earlier,
                else => Met.around,
            };
            if (asks != Met.around) {
                at.* += 1;
                _ = skipWhite(text, at);
            } else if (!apart) return .none;
        }
        const last = &self.parts.items[self.parts.items.len - 1];
        if (self.parts.items.len == parts + 1 and self.words.items.len == words + 1 and classes == 1 and !last.first and !last.root) return .{ .class = self.words.items[words].text[1..] };
        last.rule = .{ .values = values, .specificity = times(ids, of_id) + times(classes, of_class) + times(names, of_name) };
        return .kept;
    }

    fn word(self: *Selectors, text: []const u8, at: *usize, len: usize) Allocator.Error!void {
        try self.words.append(self.allocator, .{ .text = text[at.*..][0..len], .need = @intCast(self.words.items.len) });
        at.* += len;
    }

    /// After the last sheet: each word once, in order.
    pub fn settle(self: *Selectors) Allocator.Error!void {
        const words = self.words.items;
        try self.needs.resize(self.allocator, words.len);
        sorting.unstable(Word, words, {}, Word.before);
        var kept: usize = 0;
        for (words) |one| {
            if (kept == 0 or !std.mem.eql(u8, words[kept - 1].text, one.text)) {
                words[kept].text = one.text;
                kept += 1;
            }
            self.needs.items[one.need] = @intCast(kept - 1);
        }
        self.words.shrinkRetainingCapacity(kept);
        try self.had.appendNTimes(self.allocator, 0, kept);
        try self.open.appendNTimes(self.allocator, 0, self.parts.items.len + 1);
    }

    /// What `begin` takes for an element, in steps, and 0 where it has nothing to do.
    pub fn steps(self: *const Selectors, given: [*:null]const ?[*:0]const u8) f64 {
        if (self.parts.items.len == 0) return 0;
        var text: usize = 0;
        var at: usize = 0;
        while (given[at]) |name| : (at += 2) {
            const key = std.mem.span(name);
            if (std.mem.eql(u8, key, "class") or std.mem.eql(u8, key, "id")) text += std.mem.len(given[at + 1].?);
        }
        return 50 + 10 * @as(f64, @floatFromInt(self.parts.items.len)) + 2 * @as(f64, @floatFromInt(self.needs.items.len)) + 16 * @as(f64, @floatFromInt(text));
    }

    /// An element begins, whatever it is: which rules hold for it is in `rules` then.
    pub fn begin(self: *Selectors, qualified: []const u8, given: [*:null]const ?[*:0]const u8) Allocator.Error!void {
        const parts = self.parts.items;
        self.rules.clearRetainingCapacity();
        if (parts.len == 0) return;
        self.elements += 1;
        const colon = std.mem.lastIndexOfScalar(u8, qualified, 0x1f);
        self.has(null, if (colon) |i| qualified[i + 1 ..] else qualified);
        var at: usize = 0;
        while (given[at]) |name| : (at += 2) {
            const key = std.mem.span(name);
            const value = std.mem.span(given[at + 1].?);
            if (std.mem.eql(u8, key, "id")) {
                self.has('#', value);
            } else if (std.mem.eql(u8, key, "class")) {
                var classes = std.mem.tokenizeAny(u8, value, white);
                while (classes.next()) |class| self.has('.', class);
            }
        }
        const each = parts.len + 1;
        const root = self.open.items.len == each;
        try self.open.appendNTimes(self.allocator, 0, each);
        const above = self.open.items[self.open.items.len - 2 * each ..][0..each];
        const here = self.open.items[self.open.items.len - each ..];
        const first = above[parts.len] == 0;
        above[parts.len] = 1;
        // From the last part to the first: each asks what the one before it was before
        // this element, which is not known any more when that has had its turn.
        var i = parts.len;
        while (i != 0) {
            i -= 1;
            const part = &parts[i];
            const matches = (part.asks == 0 or above[i - 1] & part.asks != 0) and (first or !part.first) and (root or !part.root) and self.hasAll(part);
            here[i] = if (matches) Met.itself | Met.around else above[i] & Met.around;
            above[i] &= ~@as(u8, Met.last);
            if (!matches) continue;
            above[i] |= Met.last | Met.earlier;
            if (part.rule) |rule| try self.rules.append(self.allocator, rule);
        }
    }

    /// The element that began last of those that are open ends.
    pub fn end(self: *Selectors) void {
        // (The file itself stays. An element ends even where its beginning has stopped the reader.)
        const each = self.parts.items.len + 1;
        if (self.open.items.len >= 2 * each) self.open.shrinkRetainingCapacity(self.open.items.len - each);
    }

    fn has(self: *Selectors, kind: ?u8, text: []const u8) void {
        const own: Word.Own = .{ .mark = kind, .text = text };
        if (std.sort.binarySearch(Word, self.words.items, own, Word.compare)) |found| self.had.items[found] = self.elements;
    }

    fn hasAll(self: *const Selectors, part: *const Part) bool {
        for (self.needs.items[part.from..part.to]) |need| if (self.had.items[need] != self.elements) return false;
        return true;
    }
};

fn skipWhite(text: []const u8, at: *usize) bool {
    const from = at.*;
    while (at.* < text.len and std.mem.indexOfScalar(u8, white, text[at.*]) != null) at.* += 1;
    return at.* != from;
}

/// How long the name is that `text` begins with (CSS Syntax 3, 4.3.12), 0 where there
/// is none, and null where it has an escape in it.
fn lengthOfName(text: []const u8) ?usize {
    var at: usize = 0;
    while (at < text.len) : (at += 1) switch (text[at]) {
        'a'...'z', 'A'...'Z', '_', 0x80...0xff => {},
        '-' => if (at == 0 and (text.len == 1 or std.ascii.isDigit(text[1]))) return 0,
        '0'...'9' => if (at == 0) return 0,
        '\\' => return null,
        else => break,
    };
    return if (at == 1 and text[0] == '-') 0 else at;
}

/// To the comma behind the selector that `at` is in, or to the end. What stands in
/// brackets and in quotes is one selector's.
fn skip(text: []const u8, at: *usize) void {
    var depth: usize = 0;
    var quote: u8 = 0;
    while (at.* < text.len) : (at.* += 1) switch (text[at.*]) {
        '\\' => at.* = @min(at.* + 1, text.len - 1),
        '"', '\'' => |byte| if (quote == 0) {
            quote = byte;
        } else if (quote == byte) {
            quote = 0;
        },
        '(', '[' => depth += @intFromBool(quote == 0),
        ')', ']' => depth -|= @intFromBool(quote == 0),
        ',' => if (quote == 0 and depth == 0) return,
        else => {},
    };
}
