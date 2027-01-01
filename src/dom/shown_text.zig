//! What a text shows under `text-transform` (CSS Text 4 2.1) as a whole, with the way back from a letter that is shown to the text's own: for the
//! layout, which measures what is shown and speaks of the DOM's offsets (dom.layout_source `shownText`, GitHub #1512), and for the accessibility
//! tree. innerText goes over its texts in the same way (html/inner_text.zig `transformRun`). Which letter is shown is infra.letter_case's, for all.

const std = @import("std");
const Allocator = std.mem.Allocator;
const css = @import("css");
const infra = @import("infra");
const invariant = @import("invariant");
const dropping = @import("dropping");
const runtime = @import("runtime");
const character_data = @import("character_data.zig");
const element_data = @import("element_data.zig");
const style_engine = @import("style/engine.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const letter_case = infra.letter_case;
const unicode_case = infra.unicode_case;

pub const WordState = letter_case.WordState;
pub const TextTransform = css.style_values.TextTransform;

pub const Shown = struct {
    /// WTF-8, as the text it is of.
    text: std.ArrayList(u8) = .empty,
    /// For each byte of the text where in `text` that begins what it shows, and at last where that ends. Empty where the two have the same offsets,
    /// as nearly every text has: "ß" is as long as "SS".
    starts: std.ArrayList(u32) = .empty,
    points: std.ArrayList(u21) = .empty,

    pub fn deinit(self: *Shown, allocator: Allocator) void {
        self.text.deinit(allocator);
        self.starts.deinit(allocator);
        self.points.deinit(allocator);
    }

    /// Make this what `own` shows under `transform`, in `language` (HTML 3.2.6.2). `word`: what of a word stands before it.
    pub fn of(self: *Shown, allocator: Allocator, own: []const u8, transform: TextTransform, language: []const u8, word: WordState) Allocator.Error!void {
        return self.make(allocator, own, transform, false, language, word);
    }

    /// The same of a text that is combined into one upright letter: "when the combined text consists of more than one typographic character unit, then any
    /// full-width typographic character units should first be converted to their non-full-width equivalents by reversing the algorithm defined for text-transform:
    /// full-width" (CSS Writing Modes 4 9.1.3.1).
    pub fn ofCombined(self: *Shown, allocator: Allocator, own: []const u8, transform: TextTransform, language: []const u8, word: WordState) Allocator.Error!void {
        var letters: usize = 0;
        var codepoints = infra.wtf8.codePoints(std.mem.trim(u8, own, " \t\n\r\x0c"));
        while (codepoints.next()) |cp| letters += @intFromBool(unicode_case.combiningClass(cp) == 0);
        var kept = transform;
        kept.full_width = transform.full_width and letters <= 1;
        return self.make(allocator, own, kept, letters > 1, language, word);
    }

    fn make(self: *Shown, allocator: Allocator, own: []const u8, transform: TextTransform, narrows: bool, language: []const u8, word: WordState) Allocator.Error!void {
        dropping.all(&self.text);
        dropping.all(&self.starts);
        try self.text.ensureTotalCapacity(allocator, own.len);
        const simple = !narrows and !transform.full_width and !transform.full_size_kana;
        if (simple and (transform.case == .uppercase or transform.case == .lowercase)) {
            // One byte for each in either case. (Turkish has another "I" for "i".)
            const has_own_i = unicode_case.map(&.{'i'}, 0, .upper, language).points[0] != 'I';
            var plain = true;
            for (own) |byte| plain = plain and byte < 0x80 and (!has_own_i or byte | 0x20 != 'i');
            if (plain) {
                for (own) |byte| self.text.appendAssumeCapacity(if (transform.case == .uppercase) std.ascii.toUpper(byte) else std.ascii.toLower(byte));
                return;
            }
        }
        dropping.all(&self.points);
        try self.points.ensureTotalCapacity(allocator, own.len);
        var codepoints = infra.wtf8.codePoints(own);
        while (codepoints.next()) |cp| self.points.appendAssumeCapacity(cp);
        // MathML Core 4.2: "On text nodes containing a single character". (White space around it is none that is shown.)
        const is_letter = transform.math_auto and isOneLetter(self.points.items);
        var state = word;
        var from: usize = 0;
        var is_same = true;
        for (self.points.items, 0..) |cp, index| {
            // (It was decoded.)
            const length = std.unicode.utf8CodepointSequenceLength(cp) catch |err| invariant.unexpected(err, @src());
            const start = self.text.items.len;
            const mapping = letter_case.shown(self.points.items, index, transform.case, language, &state);
            for (mapping.points[0..mapping.len]) |cased| {
                // The case first, then the width, then the kana (2.1).
                var point = cased;
                if (transform.full_width and point != ' ') point = unicode_case.fullWidth(point) else if (narrows) point = unicode_case.narrow(point);
                if (transform.full_size_kana) point = css.text_transform.fullSizeKana(point);
                if (is_letter) point = css.text_transform.mathItalic(point);
                var encoded: [4]u8 = undefined;
                // (A scalar value or a surrogate.)
                try self.text.appendSlice(allocator, encoded[0 .. std.unicode.wtf8Encode(point, &encoded) catch |err| invariant.unexpected(err, @src())]);
            }
            if (is_same and self.text.items.len - start != length) {
                // The first letter that shows more or less than its own length: until here the offsets are the same.
                is_same = false;
                try self.starts.ensureTotalCapacity(allocator, own.len + 1);
                for (0..from) |offset| self.starts.appendAssumeCapacity(@intCast(offset));
            }
            if (!is_same) self.starts.appendNTimesAssumeCapacity(@intCast(start), length);
            from += length;
        }
        if (!is_same) self.starts.appendAssumeCapacity(@intCast(self.text.items.len));
    }

    fn isOneLetter(points: []const u21) bool {
        var count: usize = 0;
        for (points) |cp| switch (cp) {
            ' ', '\t', '\n', '\r', 0x0c => {},
            else => count += 1,
        };
        return count == 1;
    }

    /// `of` for the labels of a select, a line for each with a byte before it that says what it is (platform.LayoutLabel): each is a text of its own.
    pub fn ofLines(self: *Shown, allocator: Allocator, own: []const u8, transform: TextTransform, language: []const u8) Allocator.Error!void {
        var one: Shown = .{};
        defer one.deinit(allocator);
        dropping.all(&self.text);
        dropping.all(&self.starts);
        // (Nobody asks for a place in a label.)
        var lines = std.mem.splitScalar(u8, own, '\n');
        while (lines.next()) |line| {
            if (line.len == 0) continue;
            try one.of(allocator, line[1..], transform, language, .{});
            try self.text.append(allocator, line[0]);
            try self.text.appendSlice(allocator, one.text.items);
            try self.text.append(allocator, '\n');
        }
        // An offset for each byte all the same: a letter's is its line's.
        try self.starts.ensureTotalCapacity(allocator, own.len + 1);
        self.starts.appendNTimesAssumeCapacity(0, own.len);
        self.starts.appendAssumeCapacity(@intCast(self.text.items.len));
    }
};

/// What of a word stands before the Text `node`, in the texts that come before it in its line. "Out-of-flow boxes and inline box boundaries must not
/// introduce a text-transform word boundary and must be ignored when determining such word boundaries" (2.1.1). `styles` reads the style of an
/// element: `readStyleOf(element, null)`.
pub fn wordBefore(node: *NodeBase, styles: anytype) WordState {
    return wordBeforeWithin(node, styles, 8);
}

fn wordBeforeWithin(node: *NodeBase, styles: anytype, texts: u32) WordState {
    const before = textBefore(node, styles) orelse return .{};
    const data = character_data.dataOf(before.registeredInstance() orelse return .{}) orelse return .{};
    var word: WordState = .{};
    word.advance(data);
    // Nearly always its last letter says it. Where it depends on what is before that text too, on: "do<b>n</b><i>'</i>t".
    var other: WordState = .{ .last = .letter };
    other.advance(data);
    if (std.meta.eql(word, other) or texts == 0) return word;
    word = wordBeforeWithin(before, styles, texts - 1);
    word.advance(data);
    return word;
}

/// The text that comes before `node` in its line and has something in it. Null: the line begins there, or what stands there is no text. (What a slot
/// or a shadow host shows begins a word: APPROXIMATION.)
fn textBefore(node: *NodeBase, styles: anytype) ?*NodeBase {
    var at = node;
    while (true) {
        at = at.previousSibling() orelse {
            const parent = at.parent_node orelse return null;
            if (parent.node_type != NodeBase.ELEMENT_NODE or parent.is_shadow_host or standingOf(parent, styles) != .in_line) return null;
            at = parent;
            continue;
        };
        // Into it, from its end, as far as it is in the line.
        while (at.node_type == NodeBase.ELEMENT_NODE) switch (standingOf(at, styles)) {
            .apart => return null,
            .nowhere => break,
            .in_line => at = at.lastChild() orelse break,
        };
        if (at.node_type != NodeBase.TEXT_NODE and at.node_type != NodeBase.CDATA_SECTION_NODE) continue;
        const data = character_data.dataOf(at.registeredInstance() orelse continue) orelse continue;
        if (data.len != 0) return at;
    }
}

/// The words in `root` as they are read, with one space between two: what is not displayed is not there, a drawing is no text, and what stands for itself parts a word. OWNED.
pub fn wordsOf(allocator: Allocator, root: *NodeBase, styles: anytype) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var has_gap = false;
    var at = root.firstChild() orelse return out.toOwnedSlice(allocator);
    while (true) {
        var into: ?*NodeBase = null;
        switch (at.node_type) {
            NodeBase.TEXT_NODE, NodeBase.CDATA_SECTION_NODE => for (if (at.registeredInstance()) |text| character_data.dataOf(text) orelse "" else "") |byte| {
                if (std.ascii.isWhitespace(byte)) {
                    has_gap = true;
                    continue;
                }
                if (has_gap and out.items.len != 0) try out.append(allocator, ' ');
                has_gap = false;
                try out.append(allocator, byte);
            },
            NodeBase.ELEMENT_NODE => if (isDisplayed(at, styles)) {
                if (standingOf(at, styles) != .in_line) has_gap = true;
                const data = element_data.ofNode(at);
                if (data == null or !data.?.name.is(.svg, "svg")) into = at.firstChild();
            },
            else => {},
        }
        if (into) |child| {
            at = child;
            continue;
        }
        while (at.next_sibling == null) {
            at = at.parent_node orelse return out.toOwnedSlice(allocator);
            if (at == root) return out.toOwnedSlice(allocator);
            if (standingOf(at, styles) != .in_line) has_gap = true;
        }
        at = at.next_sibling.?;
    }
}

fn isDisplayed(node: *NodeBase, styles: anytype) bool {
    const held = (styles.readStyleOf(node.registeredInstance() orelse return false, null) catch return false) orelse return false;
    defer held.release();
    return held.style.display().box != .none;
}

/// How an element stands beside the texts around it: a box in their line, whose texts go on with them; no box there; or something for itself.
fn standingOf(node: *NodeBase, styles: anytype) enum { in_line, nowhere, apart } {
    const element = node.registeredInstance() orelse return .apart;
    const data = element_data.ofNode(node) orelse return .apart;
    inline for (.{ "br", "img", "input" }) |alone| if (data.name.is(.html, alone)) return .apart;
    const held = (styles.readStyleOf(element, null) catch return .apart) orelse return .nowhere;
    defer held.release();
    const style = held.style;
    const display = style.display();
    if (display.box == .none) return .nowhere;
    if (display.box == .contents) return .in_line;
    if (style.keyword(.position) == .absolute or style.keyword(.position) == .fixed or style.keyword(.float) != .none) return .nowhere;
    if (display.box != .normal or display.outer != .inline_ or display.inner != .flow) return .apart;
    return if (@import("layout_source.zig").skipsContents(element, node, style)) .apart else .in_line;
}

/// Reads the styles one by one, for who has no pass of a layout: `wordBefore`'s `styles`.
pub const Styles = struct {
    pub fn readStyleOf(_: Styles, element: *runtime.Instance, pseudo: ?[]const u8) style_engine.Error!?style_engine.HeldStyle {
        return style_engine.computedStyle(element, pseudo);
    }
};
