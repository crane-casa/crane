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
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const fragments = @import("fragments.zig");
const inline_layout = @import("inline.zig");
const scroll = @import("scroll.zig");
const source_mod = @import("source.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");
const DocumentLayout = @import("root.zig").DocumentLayout;

const Box = box_tree.Box;
const Font = text_metrics.Font;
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
    }

    fn trim(self: *Laid, allocator: Allocator) void {
        if (self.lines.capacity > most_kept) self.lines.clearAndFree(allocator);
    }
};

/// Who asks: `doc`'s control `index`, whose text is read from `src`. No layout of
/// `doc` is running.
pub const Asked = struct {
    doc: *DocumentLayout,
    allocator: Allocator,
    src: platform.LayoutSource,
    index: Index,

    fn boxOf(self: Asked) *const Box {
        return self.doc.tree.get(self.index);
    }

    fn width(self: Asked) f64 {
        return fragments.contentOf(&self.doc.tree, self.index).content.width;
    }

    /// The control's text is laid out as it is now, and says how far it goes
    /// (`Tree.control`, which the scroll sizes read).
    pub fn measure(self: Asked) Allocator.Error!void {
        _ = try self.laid(.size);
    }

    /// The control's text, borrowed until the source is read again, and laid out:
    /// `doc.control` is of it, with its lines where those are asked for.
    fn laid(self: Asked, what: enum { size, lines }) Allocator.Error![]const u8 {
        const doc = self.doc;
        const box = self.boxOf();
        const text = self.src.text(self.src.context, box.node).slice();
        const key = keyOf(box, self.width(), text);
        if (doc.control.node != box.node.id or doc.control.key != key or (what == .lines and doc.control.lines.items.len == 0)) try self.lay(text, key);
        if (what == .size) doc.control.trim(self.allocator);
        doc.tree.control = .{ .index = self.index, .left = doc.control.left, .right = doc.control.right, .height = doc.control.height };
        return text;
    }

    noinline fn lay(self: Asked, text: []const u8, key: u64) Allocator.Error!void {
        const doc = self.doc;
        const out = &doc.control;
        out.node = 0;
        out.lines.clearRetainingCapacity();
        out.made += 1;
        defer _ = doc.scratch.reset(.{ .retain_with_limit = 64 * 1024 });
        const scratch = doc.scratch.allocator();
        const box = self.boxOf();
        const content_width = self.width();
        const style = styleOf(box);
        // The line that a caret is on after the last line break, and in no text at all.
        // Something without a width stands on it, so that it is one.
        const ends_open = text.len == 0 or (style.white_space_collapse != .collapse and (text[text.len - 1] == '\n' or text[text.len - 1] == '\r'));
        const shown = if (ends_open) try std.mem.concat(scratch, u8, &.{ text, no_width }) else text;
        var tree: box_tree.Tree = .{ .given_text = shown };
        const around = try tree.add(scratch, .{ .node = .none, .node_kind = .element, .kind = .block, .style = &style });
        tree.root = around;
        tree.link(around, try tree.add(scratch, .{ .node = .none, .node_kind = .text, .kind = .text, .style = &style }));
        var ctx: block.Context = .{
            .tree = &tree,
            .reader = .{ .source = self.src, .scratch = scratch },
            .allocator = scratch,
            .scratch = &doc.contexts,
            .viewport = doc.frame.viewport,
            .quirks = doc.frame.quirks,
            .lines_of_text = .{ .allocator = self.allocator, .list = &out.lines },
        };
        var margin: box_tree.Strut = .{};
        const lines = try inline_layout.layout(&ctx, around, content_width, .{ .width = content_width, .height = null }, true, &margin);
        out.left = 0;
        out.right = 0;
        for (out.lines.items) |*line| {
            line.first = @min(line.first, @as(u32, @intCast(text.len)));
            line.last = @min(line.last, @as(u32, @intCast(text.len)));
            out.left = @min(out.left, line.left);
            out.right = @max(out.right, line.right);
        }
        out.height = lines.height;
        out.node = box.node.id;
        out.key = key;
    }

    /// Protocol 6.9 textPlace, in the control: `frame` is the read's.
    pub fn place(self: Asked, frame: fragments.Frame, at: platform.TextAt) Allocator.Error!?platform.TextPlace {
        const text = try self.laid(.lines);
        defer self.doc.control.trim(self.allocator);
        const lines = self.doc.control.lines.items;
        if (lines.len == 0) return null;
        const origin = self.originIn(frame);
        const end: u32 = @intCast(text.len);
        const style = styleOf(self.boxOf());
        const Found = struct { line: usize, offset: u32 };
        const found: Found = switch (at.kind) {
            .offset, .upstream => found: {
                const offset: u32 = @intCast(@min(at.offset, end));
                const next = std.sort.partitionPoint(Line, lines, offset, beginsBy);
                const own = if (next == 0) 0 else next - 1;
                if (at.kind == .upstream and own > 0 and lines[own].first == offset and lines[own - 1].last == offset) break :found .{ .line = own - 1, .offset = offset };
                break :found .{ .line = own, .offset = offset };
            },
            // Above the first line the text begins, and below the last one it ends, as
            // in Chrome and Firefox.
            .point => found: {
                const y = at.point.y - origin.y;
                const last = lines.len - 1;
                if (y < lines[0].top) break :found .{ .line = 0, .offset = lines[0].first };
                if (y >= lines[last].top + lines[last].height) break :found .{ .line = last, .offset = lines[last].last };
                const own = std.sort.partitionPoint(Line, lines, y, isAbove);
                break :found .{ .line = own, .offset = offsetAt(&lines[own], &style, text, at.point.x - origin.x) };
            },
            _ => return null,
        };
        const on = &lines[found.line];
        const font = Font.of(&style);
        const wraps = found.line + 1 < lines.len and lines[found.line + 1].first == on.last;
        return .{
            .offset = found.offset,
            .upstream = wraps and found.offset == on.last,
            .wraps = wraps,
            .caret = .{
                .x = origin.x + edgeAt(on, &style, text, found.offset),
                .y = origin.y + on.top + on.baseline - font.ascent(),
                .height = font.ascent() + font.descent(),
            },
            .line = .{ .x = origin.x + on.left, .y = origin.y + on.top, .width = @max(0, on.right - on.left), .height = on.height },
            .first = on.first,
            .last = on.last,
        };
    }

    /// Where the text's origin is in viewport coordinates, scrolled as the control is.
    fn originIn(self: Asked, frame: fragments.Frame) platform.Point {
        const tree = &self.doc.tree;
        const box = self.boxOf();
        const x, const y = tree.absolute(self.index);
        const by = frame.scrolledBy(tree, self.index);
        const own: platform.Point = if (frame.positions) |positions| scroll.positionOf(tree, positions, self.index) else .{};
        const content = fragments.contentOf(tree, self.index).content;
        const border = box.border();
        return .{
            .x = x - by.x + border[left] + content.x - own.x,
            // The line of a field is in its middle (replaced.baseline).
            .y = y - by.y + border[top] + content.y - own.y + if (box.replaced == .text_input) (content.height - self.doc.control.height) / 2 else 0,
        };
    }
};

/// U+200B: a line that nothing else is on is a line.
const no_width = "\u{200B}";

/// All that the lines of `box`'s text are made of.
fn keyOf(box: *const Box, width: f64, text: []const u8) u64 {
    var seed = style_mod.hashStyle(box.style);
    seed = seed *% 0x9e3779b97f4a7c15 ^ @as(u64, @bitCast(width)) ^ @backingInt(box.replaced);
    const key = std.hash.Wyhash.hash(seed, text);
    // (`Laid.key` 0: none.)
    return if (key == 0) 1 else key;
}

/// The style that the text of control `box` is laid out in: the inherited values of
/// the control. A field shows one line, whatever the page says of its white space.
fn styleOf(box: *const Box) platform.LayoutStyle {
    var style = box_tree.anonymousStyle(box.style);
    if (box.replaced == .text_input) {
        style.white_space_collapse = .preserve;
        style.text_wrap_mode = .nowrap;
    }
    return style;
}

fn beginsBy(offset: u32, line: Line) bool {
    return line.first <= offset;
}

fn isAbove(y: f64, line: Line) bool {
    return line.top + line.height <= y;
}

/// The letters of a line, one after the other, with the edges between them.
const Letters = struct {
    font: Font,
    transform: platform.LayoutStyle.TextTransform,
    collapses: bool,
    text: []const u8,
    at: usize,
    end: usize,
    /// Where the next one begins.
    x: f64,
    /// Where the line has no more room: the spaces that hang there have none
    /// (inline.zig `hang`).
    most: f64,

    fn of(line: *const Line, style: *const platform.LayoutStyle, text: []const u8) Letters {
        return .{
            .font = .of(style),
            .transform = style.text_transform,
            .collapses = style.white_space_collapse == .collapse or style.white_space_collapse == .preserve_breaks,
            .text = text,
            .at = line.first,
            .end = line.last,
            .x = line.left,
            .most = line.right,
        };
    }

    const Letter = struct { from: usize, left: f64, right: f64 };

    fn next(self: *Letters) ?Letter {
        if (self.at >= self.end) return null;
        const from = self.at;
        const len = text_metrics.letterLength(self.text[from..self.end]);
        self.at += len;
        const before = self.x;
        self.x = @min(@max(self.most, before), before + self.widthOf(from, len));
        return .{ .from = from, .left = before, .right = self.x };
    }

    /// As inline.zig's `Collector.text` has it.
    fn widthOf(self: *const Letters, from: usize, len: usize) f64 {
        const letter = self.text[from..][0..len];
        const is_space = isSpace(letter[0]);
        if (is_space) {
            // Of several that collapse, the first one stands there.
            if (self.collapses and (from == 0 or isSpace(self.text[from - 1]))) return 0;
            return if (letter[0] == '\t' and !self.collapses) 8 * self.font.width(" ") else self.font.width(" ");
        }
        var changed: [1]u8 = undefined;
        if (len == 1 and self.transform != .none) {
            changed[0] = switch (self.transform) {
                .uppercase => std.ascii.toUpper(letter[0]),
                .lowercase => std.ascii.toLower(letter[0]),
                .capitalize => if (from == 0 or isSpace(self.text[from - 1])) std.ascii.toUpper(letter[0]) else letter[0],
                .none => letter[0],
            };
            return self.font.width(&changed);
        }
        return self.font.width(letter);
    }

    fn isSpace(byte: u8) bool {
        return switch (byte) {
            ' ', '\t', '\n', '\r', 0x0c => true,
            else => false,
        };
    }
};

/// Where the edge before the letter at `offset` is on `line`, from the content box's
/// left.
fn edgeAt(line: *const Line, style: *const platform.LayoutStyle, text: []const u8, offset: u32) f64 {
    var letters: Letters = .of(line, style, text);
    while (letters.next()) |letter| if (letter.from >= offset) return letter.left;
    return letters.x;
}

/// The edge of a letter on `line` that is nearest to `x`.
fn offsetAt(line: *const Line, style: *const platform.LayoutStyle, text: []const u8, x: f64) u32 {
    var letters: Letters = .of(line, style, text);
    while (letters.next()) |letter| if (x < (letter.left + letter.right) / 2) return @intCast(letter.from);
    return line.last;
}
