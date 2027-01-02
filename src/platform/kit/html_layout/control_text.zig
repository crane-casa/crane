//! The text that a text area or a field of one line shows (HTML 15.5.3, 15.5.17):
//! how far the control scrolls (CSSOM View 6, scrollWidth and scrollHeight), where
//! a caret stands in it and which character a point is nearest to (protocol 6.9
//! textPlace; GitHub #1067, #1107).
//!
//! A control is one box of the page's, as large as its rows and columns or as the
//! page says, whatever is typed into it. So no layout of the page reads its text,
//! and a page that asks for none of the above pays nothing for it: the text is laid
//! out when somebody asks, in a tree of its own with one block and one text, and the
//! lines are kept until the text, the style or the width is another. In the
//! browsers it is an element of the control's shadow tree, which is laid out with the
//! page (Blink's LayoutTextControlInnerEditor, Gecko's nsTextControlFrame around an
//! anonymous div, WebKit's RenderTextControlInnerBlock).
//!
//! There is no scroll bar that takes room from the lines, as Firefox has it on every
//! system and the others where scroll bars lie over the page.

const std = @import("std");
const dropping = @import("dropping");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const fragments = @import("fragments.zig");
const inline_layout = @import("inline.zig");
const page_text = @import("page_text.zig");
const replaced = @import("replaced.zig");
const scroll = @import("scroll.zig");
const source_mod = @import("source.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");
const Turn = @import("turn.zig").Turn;
const Letters = @import("letters.zig").Letters;
const DocumentLayout = @import("root.zig").DocumentLayout;

const Box = box_tree.Box;
const Font = text_metrics.Font;
const Text = text_metrics.Text;
const Index = box_tree.Index;
const Line = inline_layout.TextLine;
const Allocator = std.mem.Allocator;

const top = style_mod.top;
const left = style_mod.left;

/// Whether `box` is a control that shows a text of its own, which it scrolls.
pub inline fn isControl(box: *const Box) bool {
    return box.replaced == .textarea or box.replaced == .text_input;
}

/// The text of the control that was asked for its last, in lines. A document has
/// one of these: a page that asks two controls in turn has both laid out each time.
pub const Laid = struct {
    /// Of which control, and a hash of all that its lines are made of.
    node: u64 = 0,
    key: u64 = 0,
    /// At least one, or none where there were too many to keep (`most_kept`).
    lines: std.ArrayList(Line) = .empty,
    /// The same as they are seen (page_text.zig `bothWays`): of each line its parts from left to right. None where every line is one from left to right, and `goes` says
    /// whether anybody has looked.
    parts: std.ArrayList(Line) = .empty,
    goes: enum { unknown, right, both_ways } = .unknown,
    /// How far they go, from the content box's origin.
    left: f64 = 0,
    right: f64 = 0,
    height: f64 = 0,
    /// How often one was made. A test reads it.
    made: u64 = 0,

    /// Of more lines than this only how far they go is kept: no page is to pay some
    /// megabytes for having asked once how long its log is.
    const most_kept = 8192;

    pub fn deinit(self: *Laid, allocator: Allocator) void {
        self.lines.deinit(allocator);
        self.parts.deinit(allocator);
    }

    fn trim(self: *Laid, allocator: Allocator) void {
        if (self.lines.capacity <= most_kept and self.parts.capacity <= most_kept) return;
        self.lines.clearAndFree(allocator);
        self.parts.clearAndFree(allocator);
        self.goes = .unknown;
    }

    /// The parts of line `own` of `text`, which has lines, from left to right.
    fn partsOf(self: *Laid, own: usize, text: Text, style: *const platform.LayoutStyle, allocator: Allocator, scratch: Allocator) Allocator.Error![]const Line {
        const lines = self.lines.items;
        if (self.goes == .unknown) {
            dropping.all(&self.parts);
            const seen = try page_text.bothWays(text, style, lines, scratch);
            if (seen.ptr != lines.ptr) try self.parts.appendSlice(allocator, seen);
            self.goes = if (seen.ptr == lines.ptr) .right else .both_ways;
        }
        if (self.goes == .right) return lines[own..][0..1];
        // (What is on a line begins behind all that is on the lines before it.)
        const from = std.sort.partitionPoint(Line, self.parts.items, lines[own].first, isBefore);
        const to = if (own + 1 == lines.len) self.parts.items.len else std.sort.partitionPoint(Line, self.parts.items, lines[own + 1].first, isBefore);
        return self.parts.items[from..to];
    }

    fn isBefore(first: u32, part: Line) bool {
        return part.first < first;
    }
};

/// Who asks: `doc`'s control `index`, whose text is read from `src`. No layout of
/// `doc` is running.
pub const Asked = struct {
    doc: *DocumentLayout,
    allocator: Allocator,
    src: *const platform.LayoutSource,
    index: Index,

    fn boxOf(self: Asked) *const Box {
        return self.doc.tree.get(self.index);
    }

    /// The content box, as large as the control's own lines see it: they may go down where it stands.
    fn content(self: Asked) platform.Size {
        const own = fragments.contentBox(&self.doc.tree, self.index);
        return Turn.of(self.boxOf().style.writing_mode).size(.{ .width = own.width, .height = own.height });
    }

    /// The control's text is laid out as it is now, and says how far it goes
    /// (`Tree.control`, which the scroll sizes read).
    pub fn measure(self: Asked) Allocator.Error!void {
        _ = try self.laid(.size);
    }

    /// Whether a line of the control's text has no room in it.
    pub fn isLonger(self: Asked) Allocator.Error!bool {
        _ = try self.laid(.size);
        return self.doc.control.right - self.doc.control.left > self.content().width + 1.0 / 64.0;
    }

    /// The control's text, borrowed until the source is read again, and laid out:
    /// `doc.control` is of it, with its lines where those are asked for.
    fn laid(self: Asked, what: enum { size, lines }) Allocator.Error!Text {
        const doc = self.doc;
        const box = self.boxOf();
        const reader: source_mod.Reader = .{ .source = self.src, .scratch = self.allocator };
        const text: Text = if (box.style.text_transform == .none) .same(reader.text(box.node)) else reader.shownText(box.node, .none);
        const key = keyOf(box, self.content().width, &text);
        if (doc.control.node != box.node.id or doc.control.key != key or (what == .lines and doc.control.lines.items.len == 0)) try self.lay(&text, key, styleOf(box));
        if (what == .size) doc.control.trim(self.allocator);
        doc.tree.control = .{ .index = self.index, .left = doc.control.left, .right = doc.control.right, .height = doc.control.height };
        return text;
    }

    noinline fn lay(self: Asked, text: *const Text, key: u64, values: platform.LayoutStyle) Allocator.Error!void {
        const doc = self.doc;
        const out = &doc.control;
        out.node = 0;
        dropping.all(&out.lines);
        out.goes = .unknown;
        out.made += 1;
        defer _ = doc.scratch.reset(.{ .retain_with_limit = 64 * 1024 });
        const scratch = doc.scratch.allocator();
        const box = self.boxOf();
        out.height = try layLines(.{ .reader = .{ .source = self.src, .scratch = scratch }, .scratch = scratch, .contexts = &doc.contexts, .viewport = doc.frame.viewport, .quirks = doc.frame.quirks }, text, &values, self.content().width, .{ .allocator = self.allocator, .list = &out.lines });
        out.left = 0;
        out.right = 0;
        for (out.lines.items) |*line| {
            out.left = @min(out.left, line.left);
            out.right = @max(out.right, line.right);
        }
        out.node = box.node.id;
        out.key = key;
    }

    pub const Shown = struct { text: Text, lines: []const Line, style: *const platform.LayoutStyle };

    /// Its text as it is drawn: the lines where they stand in the viewport, in `scratch`, with the style that they are in. Null: it has none, or too much to keep.
    pub fn shown(self: Asked, frame: fragments.Frame, scratch: Allocator) Allocator.Error!?Shown {
        const text = try self.laid(.lines);
        defer self.doc.control.trim(self.allocator);
        if (text.own.len == 0) return null;
        const style = try scratch.create(platform.LayoutStyle);
        style.* = styleOf(self.boxOf());
        style.fonts = self.boxOf().style.fonts;
        return try self.drawn(frame, scratch, &text, style);
    }

    /// The same of `own`, the hint that it shows while it has no text, whose style is `values`.
    pub fn hint(self: Asked, frame: fragments.Frame, scratch: Allocator, own: []const u8, values: *const platform.LayoutStyle) Allocator.Error!Shown {
        const style = try scratch.create(platform.LayoutStyle);
        style.* = hintStyleOf(self.boxOf(), values);
        style.fonts = values.fonts;
        const text: Text = .same(own);
        const doc = self.doc;
        try self.lay(&text, 1, style.*);
        // (Whoever asks for the control's text has that laid out.)
        defer doc.control.node = 0;
        defer doc.control.trim(self.allocator);
        return self.drawn(frame, scratch, &text, style);
    }

    fn drawn(self: Asked, frame: fragments.Frame, scratch: Allocator, text: *const Text, style: *const platform.LayoutStyle) Allocator.Error!Shown {
        const origin = self.originIn(frame);
        const lines = try scratch.dupe(Line, self.doc.control.lines.items);
        for (lines) |*line| {
            line.left += origin.x;
            line.right += origin.x;
            line.top += origin.y;
        }
        // (The text is the source's until it is asked again.)
        const own = try scratch.dupe(u8, text.own);
        const is_same = text.own.ptr == text.shown.ptr;
        var kept = text.*;
        kept.own = own;
        kept.shown = if (is_same) own else try scratch.dupe(u8, text.shown);
        if (text.starts) |starts| kept.starts = (try scratch.dupe(u32, starts[0 .. text.own.len + 1])).ptr;
        return .{ .text = kept, .lines = try page_text.bothWays(kept, style, lines, scratch), .style = style };
    }

    /// Protocol 6.9 textPlace, in the control: `frame` is the read's.
    pub fn place(self: Asked, frame: fragments.Frame, at: platform.TextAt) Allocator.Error!?platform.TextPlace {
        const text = try self.laid(.lines);
        defer self.doc.control.trim(self.allocator);
        const lines = self.doc.control.lines.items;
        if (lines.len == 0) return null;
        const origin = self.originIn(frame);
        const end: u32 = @intCast(text.own.len);
        const style = styleOf(self.boxOf());
        const Found = struct { line: usize, offset: u32, part: ?*const Line = null };
        defer _ = self.doc.scratch.reset(.{ .retain_with_limit = 64 * 1024 });
        const scratch = self.doc.scratch.allocator();
        const found: Found = switch (at.kind) {
            .offset => found: {
                const offset: u32 = @intCast(@min(at.offset, end));
                const next = std.sort.partitionPoint(Line, lines, offset, beginsBy);
                const own = if (next == 0) 0 else next - 1;
                if (at.upstream and own > 0 and lines[own].first == offset and lines[own - 1].last == offset) break :found .{ .line = own - 1, .offset = offset };
                break :found .{ .line = own, .offset = offset };
            },
            // Above the first line the text begins, and below the last one it ends, as
            // in Chrome and Firefox.
            .point => found: {
                const point = origin.under(at.point);
                const y = point.y - origin.y;
                const last = lines.len - 1;
                if (y < lines[0].top) break :found .{ .line = 0, .offset = lines[0].first };
                if (y >= lines[last].top + lines[last].height) break :found .{ .line = last, .offset = lines[last].last };
                const own = std.sort.partitionPoint(Line, lines, y, isAbove);
                const parts = try self.doc.control.partsOf(own, text, &style, self.allocator, scratch);
                const x = point.x - origin.x;
                var part = &parts[0];
                for (parts[1..]) |*other| {
                    if (other.left <= x) part = other;
                }
                break :found .{ .line = own, .offset = @intCast(lettersOf(part, &style, text).nearestTo(if (page_text.isTurned(part)) page_text.turned(part, x) else x)), .part = part };
            },
            // Who asks of a control goes from line to line by the rectangle and the bytes of each.
            else => return null,
        };
        const on = &lines[found.line];
        const font = Font.of(&style);
        const wraps = found.line + 1 < lines.len and lines[found.line + 1].first == on.last;
        // Between two parts one offset is at two places: before the letter behind it, and behind the one before it, which `upstream` asks for.
        const part = found.part orelse part: {
            const parts = try self.doc.control.partsOf(found.line, text, &style, self.allocator, scratch);
            var ends: ?*const Line = null;
            var begins: ?*const Line = null;
            for (parts) |*part| {
                if (part.last == found.offset and part.first != part.last) ends = part else if (part.first <= found.offset and found.offset <= part.last) begins = part;
            }
            break :part (if (at.upstream) ends orelse begins else begins orelse ends) orelse &parts[0];
        };
        const edge = lettersOf(part, &style, text).edgeAt(found.offset);
        return .{
            .node = self.boxOf().node,
            .offset = found.offset,
            .upstream = wraps and found.offset == on.last,
            .wraps = wraps,
            .caret = origin.rect(.{ .x = if (page_text.isTurned(part)) page_text.turned(part, edge) else edge, .y = on.top + on.baseline - font.ascent(), .height = font.ascent() + font.descent() }),
            .line = origin.rect(.{ .x = on.left, .y = on.top, .width = @max(0, on.right - on.left), .height = on.height }),
            .first = on.first,
            .last = on.last,
        };
    }

    /// Where the text's places are from in viewport coordinates, scrolled as the control is.
    fn originIn(self: Asked, frame: fragments.Frame) box_tree.Origin {
        const tree = &self.doc.tree;
        const box = self.boxOf();
        const corner = tree.cornerOf(self.index).scrolled(frame.scrolledBy(tree, self.index));
        const own: platform.Point = if (frame.positions) |positions| scroll.positionOf(tree, positions, self.index) else .{};
        const inside = fragments.contentBox(tree, self.index);
        const border = box.border();
        const lines = corner.scrolled(own).at(border[left] + inside.x, border[top] + inside.y).into(.of(box.style.writing_mode), .{ .width = inside.width, .height = inside.height });
        // The line of a field is in its middle (replaced.baseline).
        return if (box.replaced == .text_input) lines.at(0, (self.content().height - self.doc.control.height) / 2) else lines;
    }
};

/// U+200B: a line that nothing else is on is a line.
const no_width = "\u{200B}";

/// All that the lines of `box`'s text are made of.
fn keyOf(box: *const Box, width: f64, text: *const Text) u64 {
    var seed = style_mod.hashStyle(box.style);
    seed = seed *% 0x9e3779b97f4a7c15 ^ @as(u64, @bitCast(width)) ^ @backingInt(box.replaced);
    // (A percentage of another height may be.)
    if (box.replaced == .text_input) seed = seed *% 0x9e3779b97f4a7c15 ^ @as(u64, @bitCast(fieldLineOf(box)));
    // (What is shown says nothing of the offsets of the text itself: "ß" and "SS" are the same in capitals.)
    const key = std.hash.Wyhash.hash(if (text.own.ptr == text.shown.ptr) seed else std.hash.Wyhash.hash(seed, text.shown), text.own);
    // (`Laid.key` 0: none.)
    return if (key == 0) 1 else key;
}

/// What a text of a control is laid out with, beside itself.
pub const Laying = struct { reader: source_mod.Reader, scratch: Allocator, contexts: *block.Scratch, viewport: platform.Size, quirks: platform.QuirksMode };

/// The lines of `text` in `values` and in a box `width` wide go to `into`; how high they are together.
pub fn layLines(with: Laying, text: *const Text, values: *const platform.LayoutStyle, width: f64, into: inline_layout.LinesOfText) Allocator.Error!f64 {
    const shared: box_tree.StyleStore.Shared = .of(values);
    // The line that a caret is on after the last line break, and in no text at all.
    // Something without a width stands on it, so that it is one.
    const own = text.own;
    const ends_open = own.len == 0 or (shared.style.white_space_collapse != .collapse and (own[own.len - 1] == '\n' or own[own.len - 1] == '\r'));
    var tree: box_tree.Tree = .{ .given_text = if (ends_open) try text.with(with.scratch, no_width) else text.* };
    const around = try tree.add(with.scratch, .{ .node = .none, .node_kind = .element, .kind = .block, .style = &shared.style });
    tree.root = around;
    tree.link(around, try tree.add(with.scratch, .{ .node = .none, .node_kind = .text, .kind = .text, .style = &shared.style }));
    var ctx: block.Context = .{ .tree = &tree, .reader = with.reader, .allocator = with.scratch, .scratch = with.contexts, .viewport = with.viewport, .quirks = with.quirks, .lines_of_text = into };
    var margin: box_tree.Strut = .{};
    var lines: inline_layout.Lines = .{};
    const before = into.list.items.len;
    try inline_layout.layout(&ctx, around, &.{ .width = width, .height = null }, true, &margin, &lines);
    for (into.list.items[before..]) |*line| {
        line.first = @min(line.first, @as(u32, @intCast(own.len)));
        line.last = @min(line.last, @as(u32, @intCast(own.len)));
    }
    return lines.height;
}

/// The style that the hint of control `box` is laid out in, whose own is `values`.
pub fn hintStyleOf(box: *const Box, values: *const platform.LayoutStyle) platform.LayoutStyle {
    var style = box_tree.anonymousStyle(values);
    if (box.replaced == .text_input) {
        style.white_space_collapse = .preserve;
        style.text_wrap_mode = .nowrap;
        // (In a font as large as the field's own it is where the field's text would be.)
        if (values.font_size == box.style.font_size) style.line_height = .{ .kind = .length, .value = fieldLineOf(box) };
    }
    return style;
}

/// The style that the text of control `box` is laid out in: the inherited values of
/// the control. A field shows one line, whatever the page says of its white space,
/// as high as its baseline is made of (replaced.zig).
pub fn styleOf(box: *const Box) platform.LayoutStyle {
    var style = box_tree.anonymousStyle(box.style);
    // (`dir=auto` has each paragraph of a text area run as its own first letter says, HTML 15.3.6.)
    if (box.style.unicode_bidi == .plaintext) style.unicode_bidi = .plaintext;
    if (box.replaced == .text_input) {
        style.white_space_collapse = .preserve;
        style.text_wrap_mode = .nowrap;
        style.line_height = .{ .kind = .length, .value = fieldLineOf(box) };
    } else if (style.white_space_collapse != .break_spaces) {
        // (`white-space: nowrap` is said so that the lines of a text area are as long as they are, and not for one line of all: Chrome 160 and Firefox 162; in Safari it is one.)
        style.white_space_collapse = .preserve;
    }
    return style;
}

/// How high the one line of field `box` is, as large as the box is now.
fn fieldLineOf(box: *const Box) f64 {
    const border = box.border();
    const font = Font.of(box.style);
    if (Turn.of(box.style.writing_mode).crosses) return replaced.textLine(box.style, &box.style.width, box.width - border[left] - box.padding[left] - box.padding[style_mod.right] - border[style_mod.right], font);
    return replaced.textLine(box.style, &box.style.height, box.height - border[top] - box.padding[top] - box.padding[style_mod.bottom] - border[style_mod.bottom], font);
}

fn beginsBy(offset: u32, line: Line) bool {
    return line.first <= offset;
}

fn isAbove(y: f64, line: Line) bool {
    return line.top + line.height <= y;
}

/// The letters of `line`, or of a part of one, from the content box's left: as if they ran to the right.
fn lettersOf(line: *const Line, style: *const platform.LayoutStyle, text: Text) Letters {
    var letters: Letters = .of(style, text, line.first, line.last, line.left);
    letters.line = line.first;
    letters.most = line.right;
    letters.hyphen = line.hyphen;
    letters.tab = .{ .stops = .{ .from = 0, .tabs = Font.of(style).tabsOf(style) } };
    return letters;
}
