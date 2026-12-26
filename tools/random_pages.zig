//! random_pages: small random pieces of a page, laid out by Chrome and by Crane, and each one whose boxes differ made as small as
//! it can be (GitHub #53). What the two agree on needs no test; what they do not is found here before a page finds it.
//!
//!     zig build random-pages
//!     ./zig-out/bin/random_pages --chrome=<binary> --crane=<binary> --font=<Ahem.ttf> --out=<dir> [--firefox=<binary>]
//!                                [--safari=<program>] [--seed=<n>] [--cases=<n>] [--parts=<n>] [--agree=<n>] [--shrink=<n>] [--batch=<n>]
//!
//! With `--firefox` and `--safari` a case differs only where all that were asked agree and Crane does not (GitHub #1540). Where they
//! have boxes of their own a text leaves it open, or one of them is wrong; a page on which they agree has a right answer, whether a
//! text says it or not. So it is one of the checks before a release (docs/releasing.md), and ends with 1 where a case differs. The
//! report also says of how many cases two of the three agree against the third, and with whom Crane is there: which of them is
//! right is for the text to say, and no reason to change anything by itself. With `--agree=2` a case differs where two of the three agree
//! and Crane is not with them. There the text has to be read: one of the answers may be its, or none.
//!
//! No program starts a Safari and prints a page, as Chrome does by an option. `--safari` names one that is given the path of a page,
//! shows it in the WebKit of the system (a WKWebView of 800 by 600 px), and prints the text of the page's `#said` once it is there.
//!
//! A piece ("case") is a few elements in a formatting context of its own, 320 px wide: floats, margins, `clear`, inline boxes
//! and lists, and with `--parts=2` tables, flex containers, more inline-blocks, percentages, least and largest sizes and
//! positioned boxes too; `--parts=3` adds what flex containers and grids do with their items, ratios, sizes by contents,
//! canvases, lines from right to left and spaces that are kept, `--parts=4` fieldsets and legends, and `--parts=5` columns. Its
//! lengths are whole 64ths of a pixel, in which Chrome counts, and its letters are Ahem's squares, so two layouts that are right
//! agree but for a 64th; a difference of no more is none. (Firefox counts in 60ths, and what it adds up is at times a few of them away.)
//!
//! Many cases stand on one page. The page writes the rectangles of all of their elements into itself, and the browser is started
//! with `--dump-dom`: nothing else is asked of either. A case that differs is taken apart (`smaller`): an element, a declaration or
//! a word less, as long as it still differs. What is left is put with those that need the same declarations - a kind.
//!
//! `<out>/report.txt` has the share of the cases that differ, and by kind how many, with the smallest one and each one's answer;
//! `<out>/<n>.html` has that one as a page.
//!
//! Beside another job of the host its answers are the same: it measures no time.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

// ============================================================================
// A case
// ============================================================================

const Where = packed struct { block: bool = false, inlines: bool = false, fieldset: bool = false, legend: bool = false };

/// A declaration that a case may have: the values that it is drawn with, the plainest first.
const Property = struct {
    name: []const u8,
    values: []const []const u8,
    on: Where,
    /// Drawn for one element in `of`.
    of: u8,
    /// The first `Options.parts` that has it: what a seed draws of the parts before stays what it was.
    since: u8 = 1,
    /// An attribute of that name, and no declaration.
    is_attribute: bool = false,
};

const lengths = [_][]const u8{ "10px", "5px", "15px", "30px", "2.5px" };
const margins = lengths ++ [_][]const u8{ "-5px", "-10px" };

const properties = [_]Property{
    .{ .name = "display", .values = &.{ "inline-block", "block", "flow-root", "inline", "list-item", "none" }, .on = .{ .block = true, .inlines = true }, .of = 6 },
    .{ .name = "float", .values = &.{ "left", "right" }, .on = .{ .block = true, .inlines = true }, .of = 4 },
    .{ .name = "clear", .values = &.{ "left", "both", "right" }, .on = .{ .block = true, .inlines = true }, .of = 7 },
    .{ .name = "width", .values = &.{ "100px", "40px", "200px", "50%", "25%", "auto" }, .on = .{ .block = true, .inlines = true }, .of = 3 },
    .{ .name = "height", .values = &.{ "20px", "10px", "50px", "0", "12.5px" }, .on = .{ .block = true, .inlines = true }, .of = 4 },
    .{ .name = "min-height", .values = &.{ "15px", "40px" }, .on = .{ .block = true }, .of = 14 },
    .{ .name = "max-width", .values = &.{ "60px", "50%" }, .on = .{ .block = true, .inlines = true }, .of = 16 },
    .{ .name = "margin-top", .values = &margins, .on = .{ .block = true, .inlines = true }, .of = 3 },
    .{ .name = "margin-bottom", .values = &margins, .on = .{ .block = true, .inlines = true }, .of = 3 },
    .{ .name = "margin-left", .values = &(margins ++ [_][]const u8{ "auto", "10%" }), .on = .{ .block = true, .inlines = true }, .of = 6 },
    .{ .name = "margin-right", .values = &(margins ++ [_][]const u8{ "auto", "10%" }), .on = .{ .block = true, .inlines = true }, .of = 8 },
    .{ .name = "padding-top", .values = &lengths, .on = .{ .block = true, .inlines = true }, .of = 8 },
    .{ .name = "padding-bottom", .values = &lengths, .on = .{ .block = true, .inlines = true }, .of = 8 },
    .{ .name = "padding-left", .values = &lengths, .on = .{ .block = true, .inlines = true }, .of = 7 },
    .{ .name = "border-top", .values = &.{ "1px solid", "3px solid" }, .on = .{ .block = true, .inlines = true }, .of = 10 },
    .{ .name = "border-left", .values = &.{ "1px solid", "3px solid" }, .on = .{ .block = true, .inlines = true }, .of = 12 },
    .{ .name = "overflow", .values = &.{"hidden"}, .on = .{ .block = true, .inlines = true }, .of = 12 },
    .{ .name = "text-align", .values = &.{ "right", "center" }, .on = .{ .block = true }, .of = 12 },
    .{ .name = "text-indent", .values = &.{ "20px", "-10px" }, .on = .{ .block = true }, .of = 16 },
    .{ .name = "white-space", .values = &.{ "nowrap", "pre" }, .on = .{ .block = true, .inlines = true }, .of = 14 },
    .{ .name = "line-height", .values = &.{ "30px", "10px", "0", "2" }, .on = .{ .block = true, .inlines = true }, .of = 9 },
    .{ .name = "font-size", .values = &.{ "20px", "5px" }, .on = .{ .block = true, .inlines = true }, .of = 10 },
    .{ .name = "vertical-align", .values = &.{ "top", "middle", "bottom", "5px", "-5px", "text-top", "text-bottom", "super", "sub" }, .on = .{ .inlines = true }, .of = 4 },
    .{ .name = "list-style-type", .values = &.{ "none", "decimal" }, .on = .{ .block = true }, .of = 12 },
    // The later of two is the one that counts.
    .{ .name = "display", .values = &.{ "inline-block", "flex", "inline-flex" }, .on = .{ .block = true, .inlines = true }, .of = 8, .since = 2 },
    .{ .name = "width", .values = &.{ "75%", "calc(50% - 5px)", "min-content", "max-content", "fit-content", "110%" }, .on = .{ .block = true, .inlines = true }, .of = 6, .since = 2 },
    .{ .name = "min-width", .values = &.{ "60px", "50%", "150px" }, .on = .{ .block = true, .inlines = true }, .of = 9, .since = 2 },
    .{ .name = "max-width", .values = &.{ "30px", "75%", "calc(100% - 20px)" }, .on = .{ .block = true, .inlines = true }, .of = 10, .since = 2 },
    .{ .name = "height", .values = &.{"50%"}, .on = .{ .block = true, .inlines = true }, .of = 16, .since = 2 },
    .{ .name = "min-height", .values = &.{ "50px", "25%" }, .on = .{ .block = true, .inlines = true }, .of = 10, .since = 2 },
    .{ .name = "max-height", .values = &.{ "15px", "40px" }, .on = .{ .block = true, .inlines = true }, .of = 10, .since = 2 },
    .{ .name = "margin-top", .values = &.{ "5%", "auto" }, .on = .{ .block = true, .inlines = true }, .of = 14, .since = 2 },
    .{ .name = "padding-left", .values = &.{"5%"}, .on = .{ .block = true, .inlines = true }, .of = 14, .since = 2 },
    .{ .name = "box-sizing", .values = &.{"border-box"}, .on = .{ .block = true, .inlines = true }, .of = 7, .since = 2 },
    .{ .name = "position", .values = &.{ "relative", "absolute" }, .on = .{ .block = true, .inlines = true }, .of = 12, .since = 2 },
    .{ .name = "left", .values = &.{ "10px", "-5px", "25%" }, .on = .{ .block = true, .inlines = true }, .of = 14, .since = 2 },
    .{ .name = "right", .values = &.{ "10px", "25%" }, .on = .{ .block = true, .inlines = true }, .of = 18, .since = 2 },
    .{ .name = "top", .values = &.{ "5px", "-10px" }, .on = .{ .block = true, .inlines = true }, .of = 14, .since = 2 },
    .{ .name = "display", .values = &.{ "flex", "grid", "inline-flex", "inline-grid", "contents" }, .on = .{ .block = true, .inlines = true }, .of = 5, .since = 3 },
    .{ .name = "flex-direction", .values = &.{ "column", "row-reverse", "column-reverse" }, .on = .{ .block = true }, .of = 6, .since = 3 },
    .{ .name = "flex-wrap", .values = &.{ "wrap", "wrap-reverse" }, .on = .{ .block = true }, .of = 7, .since = 3 },
    .{ .name = "justify-content", .values = &.{ "center", "flex-end", "space-between", "space-around" }, .on = .{ .block = true }, .of = 8, .since = 3 },
    .{ .name = "align-items", .values = &.{ "center", "flex-end", "baseline", "flex-start" }, .on = .{ .block = true }, .of = 7, .since = 3 },
    .{ .name = "align-content", .values = &.{ "center", "end", "space-between" }, .on = .{ .block = true }, .of = 14, .since = 3 },
    .{ .name = "gap", .values = &.{ "10px", "5px 2.5px", "10%" }, .on = .{ .block = true }, .of = 8, .since = 3 },
    .{ .name = "grid-template-columns", .values = &.{ "100px 1fr", "1fr 1fr", "auto auto", "min-content 50%", "repeat(auto-fit, minmax(60px, 1fr))" }, .on = .{ .block = true }, .of = 6, .since = 3 },
    .{ .name = "flex", .values = &.{ "1", "none", "0 1 40px", "2 1 auto" }, .on = .{ .block = true, .inlines = true }, .of = 8, .since = 3 },
    .{ .name = "align-self", .values = &.{ "center", "flex-end", "stretch", "baseline" }, .on = .{ .block = true, .inlines = true }, .of = 12, .since = 3 },
    .{ .name = "order", .values = &.{ "1", "-1" }, .on = .{ .block = true, .inlines = true }, .of = 24, .since = 3 },
    .{ .name = "aspect-ratio", .values = &.{ "1", "2 / 1", "1 / 2", "auto 3 / 2" }, .on = .{ .block = true, .inlines = true }, .of = 12, .since = 3 },
    .{ .name = "width", .values = &.{ "-webkit-fill-available", "0" }, .on = .{ .block = true, .inlines = true }, .of = 20, .since = 3 },
    .{ .name = "min-width", .values = &.{ "min-content", "max-content", "fit-content" }, .on = .{ .block = true, .inlines = true }, .of = 18, .since = 3 },
    .{ .name = "max-width", .values = &.{ "min-content", "max-content", "fit-content" }, .on = .{ .block = true, .inlines = true }, .of = 18, .since = 3 },
    .{ .name = "direction", .values = &.{"rtl"}, .on = .{ .block = true, .inlines = true }, .of = 16, .since = 3 },
    .{ .name = "white-space", .values = &.{ "pre-wrap", "pre-line", "nowrap" }, .on = .{ .block = true, .inlines = true }, .of = 14, .since = 3 },
    .{ .name = "overflow-wrap", .values = &.{"anywhere"}, .on = .{ .block = true, .inlines = true }, .of = 20, .since = 3 },
    .{ .name = "word-break", .values = &.{"break-all"}, .on = .{ .block = true, .inlines = true }, .of = 20, .since = 3 },
    .{ .name = "overflow", .values = &.{ "auto", "clip" }, .on = .{ .block = true, .inlines = true }, .of = 16, .since = 3 },
    .{ .name = "inset", .values = &.{ "0", "10px", "25%" }, .on = .{ .block = true, .inlines = true }, .of = 20, .since = 3 },
    .{ .name = "bottom", .values = &.{ "10px", "0" }, .on = .{ .block = true, .inlines = true }, .of = 20, .since = 3 },
    .{ .name = "padding-top", .values = &.{ "5%", "25%" }, .on = .{ .block = true, .inlines = true }, .of = 20, .since = 3 },
    .{ .name = "border", .values = &.{ "2px solid", "5px solid" }, .on = .{ .block = true, .inlines = true }, .of = 12, .since = 3 },
    .{ .name = "border", .values = &.{ "5px solid", "10px solid", "0" }, .on = .{ .fieldset = true, .legend = true }, .of = 4, .since = 4 },
    .{ .name = "padding", .values = &.{ "0", "10px", "5px 15px" }, .on = .{ .fieldset = true, .legend = true }, .of = 3, .since = 4 },
    .{ .name = "min-width", .values = &.{"0"}, .on = .{ .fieldset = true }, .of = 5, .since = 4 },
    .{ .name = "display", .values = &.{ "flex", "grid", "inline-block", "flow-root" }, .on = .{ .fieldset = true }, .of = 5, .since = 4 },
    .{ .name = "height", .values = &.{ "60px", "30px" }, .on = .{ .fieldset = true }, .of = 6, .since = 4 },
    .{ .name = "display", .values = &.{ "inline", "flex", "inline-block", "table" }, .on = .{ .legend = true }, .of = 8, .since = 4 },
    .{ .name = "align", .values = &.{ "center", "right", "left" }, .on = .{ .legend = true }, .of = 5, .since = 4, .is_attribute = true },
    .{ .name = "justify-self", .values = &.{ "center", "end" }, .on = .{ .legend = true }, .of = 12, .since = 4 },
    // (With a height that is filled from the first column on no browser has to look for one, in which each has a way of its own.)
    .{ .name = "columns", .values = &.{ "2;column-fill:auto;height:60px", "3;column-fill:auto;height:40px;column-gap:10px", "2", "3;column-gap:10px", "60px" }, .on = .{ .block = true }, .of = 4, .since = 5 },
    .{ .name = "break-before", .values = &.{ "column", "avoid" }, .on = .{ .block = true, .legend = true }, .of = 12, .since = 5 },
    .{ .name = "break-after", .values = &.{ "column", "avoid" }, .on = .{ .block = true, .legend = true }, .of = 16, .since = 5 },
    .{ .name = "break-inside", .values = &.{"avoid"}, .on = .{ .block = true }, .of = 10, .since = 5 },
    .{ .name = "column-span", .values = &.{"all"}, .on = .{ .block = true, .legend = true }, .of = 12, .since = 5 },
    .{ .name = "orphans", .values = &.{ "1;widows:1", "3", "1" }, .on = .{ .block = true }, .of = 10, .since = 5 },
};

const Declaration = struct { property: u8, value: u8 };

const Tag = enum {
    div,
    ul,
    li,
    span,
    b,
    br,
    table,
    tr,
    td,
    wbr,
    /// 20 by 10 px, and never anything in it.
    canvas,
    fieldset,
    legend,

    fn isInline(self: Tag) bool {
        return self == .span or self == .b or self == .br or self == .wbr or self == .canvas;
    }

    /// Whether nothing is in it, nor an end tag behind it but a canvas's.
    fn isEmpty(self: Tag) bool {
        return self == .br or self == .wbr or self == .canvas;
    }

    /// What alone can be in it; null where anything can.
    fn holds(self: Tag) ?Tag {
        return switch (self) {
            .ul => .li,
            .table => .tr,
            .tr => .td,
            else => null,
        };
    }

    /// Whether it says itself what it is: another `display` or `float` would make it another thing.
    fn isOfTable(self: Tag) bool {
        return self == .tr or self == .td;
    }
};

/// An element, or a text.
const Node = struct {
    tag: ?Tag = null,
    declarations: []const Declaration = &.{},
    children: []const Node = &.{},
    /// Of a text, how many letters each of its words has.
    words: []const u8 = &.{},

    fn count(self: Node) usize {
        var out: usize = 1;
        for (self.children) |child| out += child.count();
        return out;
    }

    /// What there is to take away: nodes, declarations, their values' places and letters.
    fn weight(self: Node) usize {
        var out: usize = 4;
        for (self.declarations) |d| out += 2 + @as(usize, d.value);
        for (self.words) |letters| out += letters;
        for (self.children) |child| out += child.weight();
        return out;
    }
};

const Generator = struct {
    arena: Allocator,
    random: std.Random,
    /// How many nodes the case may still have.
    left: usize,
    /// `Options.parts`.
    parts: u8 = 1,

    fn oneIn(self: *Generator, n: u32) bool {
        return self.random.uintLessThan(u32, n) == 0;
    }

    /// The nodes of a case.
    fn case(self: *Generator) Allocator.Error![]const Node {
        self.left = self.random.intRangeAtMost(usize, 2, 9);
        return self.children(.div, 0);
    }

    fn children(self: *Generator, parent: Tag, depth: usize) Allocator.Error![]const Node {
        var out: std.ArrayList(Node) = .empty;
        const wanted = @as(usize, @intFromBool(parent == .fieldset)) + if (depth == 0) self.random.intRangeAtMost(usize, 1, 4) else self.random.uintAtMost(usize, 3);
        for (0..wanted) |_| {
            if (self.left == 0) break;
            self.left -= 1;
            const tag: ?Tag = parent.holds() orelse self.tagIn(parent);
            // Two texts side by side are one.
            if (tag == null and out.items.len > 0 and out.items[out.items.len - 1].tag == null) continue;
            try out.append(self.arena, try self.node(tag, depth));
        }
        return out.items;
    }

    fn tagIn(self: *Generator, parent: Tag) ?Tag {
        if (self.parts >= 4 and !parent.isInline()) {
            if (parent == .fieldset and self.oneIn(2)) return .legend;
            if (self.oneIn(5)) return .fieldset;
            if (self.oneIn(40)) return .legend;
        }
        if (self.parts >= 2 and !parent.isInline() and self.oneIn(14)) return .table;
        if (self.parts >= 3 and self.oneIn(16)) return .canvas;
        if (self.parts >= 3 and self.oneIn(40)) return .wbr;
        const n = self.random.uintLessThan(u32, 100);
        if (parent.isInline()) return if (n < 60) null else if (n < 85) .span else if (n < 93) .b else if (n < 96) .br else .div;
        return if (n < 45) .div else if (n < 53) .ul else if (n < 78) null else if (n < 92) .span else if (n < 96) .b else .br;
    }

    fn node(self: *Generator, tag: ?Tag, depth: usize) Allocator.Error!Node {
        const t = tag orelse return .{ .words = try self.text() };
        if (t == .br or t == .wbr) return .{ .tag = t };
        var declarations: std.ArrayList(Declaration) = .empty;
        // Half of the elements are plain ones.
        if (self.random.boolean()) for (properties, 0..) |property, i| {
            const is_on = switch (t) {
                .fieldset => property.on.block or property.on.fieldset,
                .legend => property.on.block or property.on.legend,
                else => if (t.isInline()) property.on.inlines else property.on.block,
            };
            if (property.since > self.parts or !is_on or !self.oneIn(property.of)) continue;
            if (t.isOfTable()) if (std.mem.eql(u8, property.name, "display") or std.mem.eql(u8, property.name, "float") or std.mem.eql(u8, property.name, "position")) continue;
            try declarations.append(self.arena, .{ .property = @intCast(i), .value = @intCast(self.random.uintLessThan(usize, property.values.len)) });
        };
        return .{ .tag = t, .declarations = declarations.items, .children = if (depth < 4 and !t.isEmpty()) try self.children(t, depth + 1) else &.{} };
    }

    fn text(self: *Generator) Allocator.Error![]const u8 {
        const words = try self.arena.alloc(u8, self.random.intRangeAtMost(usize, 1, 5));
        for (words) |*letters| letters.* = self.random.intRangeAtMost(u8, 1, if (self.oneIn(8)) 20 else 8);
        return words;
    }
};

/// The markup of `nodes`, as a parser reads it back.
fn write(w: *Io.Writer, nodes: []const Node) Io.Writer.Error!void {
    for (nodes) |node| {
        const tag = node.tag orelse {
            for (node.words, 0..) |letters, i| {
                if (i > 0) try w.writeByte(' ');
                try w.splatByteAll('X', letters);
            }
            continue;
        };
        try w.print("<{t}", .{tag});
        if (tag == .canvas) try w.writeAll(" width=20 height=10");
        var declarations: usize = 0;
        for (node.declarations) |d| {
            const property = properties[d.property];
            if (property.is_attribute) {
                try w.print(" {s}={s}", .{ property.name, property.values[d.value] });
            } else declarations += 1;
        }
        if (declarations > 0) {
            try w.writeAll(" style=\"");
            for (node.declarations) |d| {
                const property = properties[d.property];
                if (property.is_attribute) continue;
                try w.print("{s}:{s}", .{ property.name, property.values[d.value] });
                declarations -= 1;
                if (declarations > 0) try w.writeByte(';');
            }
            try w.writeByte('"');
        }
        try w.writeByte('>');
        if (tag == .br or tag == .wbr) continue;
        try write(w, node.children);
        try w.print("</{t}>", .{tag});
    }
}

fn markup(arena: Allocator, nodes: []const Node) Allocator.Error![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    write(&out.writer, nodes) catch return error.OutOfMemory;
    return out.written();
}

// ============================================================================
// Smaller cases
// ============================================================================

/// Each case that is `nodes` with one thing less, the largest things first.
fn smaller(arena: Allocator, nodes: []const Node) Allocator.Error![]const []const Node {
    var out: std.ArrayList([]const Node) = .empty;
    try smallerAt(arena, nodes, &out);
    return out.items;
}

fn smallerAt(arena: Allocator, nodes: []const Node, out: *std.ArrayList([]const Node)) Allocator.Error!void {
    // Without one of them, and with what is in it in its place.
    for (nodes, 0..) |node, i| {
        try out.append(arena, try joined(arena, nodes[0..i], &.{}, nodes[i + 1 ..]));
        if (node.children.len > 0 and mayGoAlone(node.tag.?)) try out.append(arena, try joined(arena, nodes[0..i], node.children, nodes[i + 1 ..]));
    }
    // With a smaller one.
    for (nodes, 0..) |node, i| {
        var inner: std.ArrayList(Node) = .empty;
        if (node.tag == .ul) {
            // A list that is no list.
            var plain = node;
            plain.tag = .div;
            const items = try arena.dupe(Node, node.children);
            for (items) |*item| item.tag = .div;
            plain.children = items;
            try inner.append(arena, plain);
        }
        if (node.tag == .fieldset or node.tag == .legend) {
            // One that is none.
            var plain = node;
            plain.tag = .div;
            try inner.append(arena, plain);
        }
        if (node.tag == .table) {
            // A table that is none, with its cells as blocks.
            var plain = node;
            plain.tag = .div;
            var cells: std.ArrayList(Node) = .empty;
            for (node.children) |row| for (row.children) |cell| {
                try cells.append(arena, cell);
                cells.items[cells.items.len - 1].tag = .div;
            };
            plain.children = cells.items;
            try inner.append(arena, plain);
        }
        for (0..node.declarations.len) |d| {
            var less = node;
            less.declarations = try std.mem.concat(arena, Declaration, &.{ node.declarations[0..d], node.declarations[d + 1 ..] });
            try inner.append(arena, less);
        }
        for (node.declarations, 0..) |declaration, d| if (declaration.value > 0) {
            var plainer = node;
            const declarations = try arena.dupe(Declaration, node.declarations);
            declarations[d].value = 0;
            plainer.declarations = declarations;
            try inner.append(arena, plainer);
        };
        if (node.words.len > 1) for (0..node.words.len) |word| {
            try inner.append(arena, .{ .words = try std.mem.concat(arena, u8, &.{ node.words[0..word], node.words[word + 1 ..] }) });
        };
        for (node.words, 0..) |letters, word| if (letters > 1) for ([_]u8{ 1, letters / 2, letters - 1 }) |fewer| {
            if (fewer == 0 or fewer == letters) continue;
            const words = try arena.dupe(u8, node.words);
            words[word] = fewer;
            try inner.append(arena, .{ .words = words });
        };
        for (inner.items) |less| try out.append(arena, try std.mem.concat(arena, Node, &.{ nodes[0..i], &.{less}, nodes[i + 1 ..] }));
        if (node.children.len == 0) continue;
        var below: std.ArrayList([]const Node) = .empty;
        try smallerAt(arena, node.children, &below);
        for (below.items) |children| {
            // A list has items alone, and a table rows of cells.
            if (node.tag.?.holds()) |only| if (for (children) |child| {
                if (child.tag != only) break true;
            } else false) continue;
            var less = node;
            less.children = children;
            try out.append(arena, try std.mem.concat(arena, Node, &.{ nodes[0..i], &.{less}, nodes[i + 1 ..] }));
        }
    }
}

/// Whether what is in an element of `tag` can stand in its place.
fn mayGoAlone(tag: Tag) bool {
    return tag.holds() == null and tag != .li and !tag.isOfTable();
}

/// `before`, `middle` and `after` one after the other, two texts that come together one.
fn joined(arena: Allocator, before: []const Node, middle: []const Node, after: []const Node) Allocator.Error![]const Node {
    var out: std.ArrayList(Node) = .empty;
    for ([_][]const Node{ before, middle, after }) |part| for (part) |node| {
        if (node.tag == null and out.items.len > 0 and out.items[out.items.len - 1].tag == null) {
            const last = &out.items[out.items.len - 1];
            last.words = try std.mem.concat(arena, u8, &.{ last.words, node.words });
        } else try out.append(arena, node);
    };
    return out.items;
}

/// Which of some cases differ between the two browsers.
const Oracle = struct {
    context: *anyopaque,
    differ: *const fn (context: *anyopaque, arena: Allocator, cases: []const []const Node, out: []bool) anyerror!void,
};

/// Make each of `cases` smaller as long as it differs, all of them a step in one question, `rounds` of those at most.
fn shrink(arena: Allocator, oracle: Oracle, cases: [][]const Node, rounds: usize) !void {
    const done = try arena.alloc(bool, cases.len);
    @memset(done, false);
    for (0..rounds) |_| {
        var asked: std.ArrayList([]const Node) = .empty;
        const from = try arena.alloc(usize, cases.len + 1);
        for (cases, done, 0..) |case, is_done, i| {
            from[i] = asked.items.len;
            if (!is_done) try asked.appendSlice(arena, try smaller(arena, case));
        }
        from[cases.len] = asked.items.len;
        if (asked.items.len == 0) return;
        const differs = try arena.alloc(bool, asked.items.len);
        try oracle.differ(oracle.context, arena, asked.items, differs);
        for (cases, done, 0..) |*case, *is_done, i| {
            if (is_done.*) continue;
            is_done.* = true;
            var best = case.*;
            for (asked.items[from[i]..from[i + 1]], differs[from[i]..from[i + 1]]) |less, still| {
                if (!still or weightOf(less) >= weightOf(best)) continue;
                best = less;
                is_done.* = false;
            }
            case.* = best;
        }
    }
}

fn weightOf(nodes: []const Node) usize {
    var out: usize = 0;
    for (nodes) |node| out += node.weight();
    return out;
}

/// What a smallest case needs to differ, by which it is put with others: its declarations' names and its elements' that are no
/// plain ones, each once, in one order.
fn kindOf(arena: Allocator, nodes: []const Node) Allocator.Error![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    try namesIn(arena, nodes, &names);
    std.mem.sort([]const u8, names.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);
    var out: std.ArrayList(u8) = .empty;
    for (names.items, 0..) |name, i| {
        if (i > 0 and std.mem.eql(u8, name, names.items[i - 1])) continue;
        if (out.items.len > 0) try out.appendSlice(arena, ", ");
        try out.appendSlice(arena, name);
    }
    return if (out.items.len == 0) "nothing but text" else out.items;
}

fn namesIn(arena: Allocator, nodes: []const Node, out: *std.ArrayList([]const u8)) Allocator.Error!void {
    for (nodes) |node| {
        if (node.tag) |tag| if (tag != .div) try out.append(arena, try std.fmt.allocPrint(arena, "<{t}>", .{if (tag == .b) Tag.span else tag}));
        for (node.declarations) |d| {
            const property = properties[d.property];
            // The two sides of a margin are one thing, and what a box is by its display is another by each.
            const of_side = std.mem.lastIndexOfScalar(u8, property.name, '-') orelse 0;
            const name = if (std.mem.startsWith(u8, property.name, "margin-") or std.mem.startsWith(u8, property.name, "padding-") or std.mem.startsWith(u8, property.name, "border-")) property.name[0..of_side] else property.name;
            try out.append(arena, if (std.mem.eql(u8, name, "display") or std.mem.eql(u8, name, "clear")) try std.fmt.allocPrint(arena, "{s}: {s}", .{ name, if (name[0] == 'c') "" else property.values[d.value] }) else name);
        }
        try namesIn(arena, node.children, out);
    }
}

// ============================================================================
// The page
// ============================================================================

/// The page's own script: once the font is there, the rectangles of each element of each case, in 64ths of a pixel from the
/// case's own corner, and the case's height. A letter of Ahem is a square: where five are not 50 px wide it says so instead.
const script =
    \\<script>(async () => {
    \\  await document.fonts.load('10px Ahem'); await document.fonts.ready;
    \\  const probe = document.body.appendChild(document.createElement('span')); probe.textContent = 'XXXXX';
    \\  const width = probe.getBoundingClientRect().width; probe.remove();
    \\  const of = v => Math.round(v * 64);
    \\  const said = width !== 50 ? 'no font: ' + width : [...document.querySelectorAll('.c')].map(c => {
    \\    const o = c.getBoundingClientRect();
    \\    return [of(o.height), ...[...c.querySelectorAll('*')].map(e => [...e.getClientRects()].map(r => [of(r.x - o.x), of(r.y - o.y), of(r.width), of(r.height)].join()).join('+'))].join(';');
    \\  }).join('|');
    \\  document.body.textContent = 'boxes ' + said + ' end';
    \\  document.body.id = 'said';
    \\  // Firefox dumps no page, but a page dumps what it has to say there, and closes the window that it is alone in.
    \\  if (self.dump) { dump('\nboxes ' + said + ' end\n'); close(); }
    \\})()</script>
;

const head = "<!doctype html><meta charset=\"utf-8\"><title>random</title><style>@font-face{font-family:Ahem;src:url(data:font/ttf;base64,";
const styles = ")}body{margin:0;font:10px/20px Ahem}.c{display:flow-root;position:relative;width:320px;margin-bottom:9px}</style><body>";

fn page(arena: Allocator, font: []const u8, cases: []const []const Node) Allocator.Error![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    (body: {
        w.writeAll(head) catch |err| break :body err;
        w.writeAll(font) catch |err| break :body err;
        w.writeAll(styles) catch |err| break :body err;
        for (cases) |case| {
            w.writeAll("\n<div class=\"c\">") catch |err| break :body err;
            write(w, case) catch |err| break :body err;
            w.writeAll("</div>") catch |err| break :body err;
        }
        w.writeAll(script) catch |err| break :body err;
        break :body;
    }) catch return error.OutOfMemory;
    return out.written();
}

/// What a browser says of each of `count` cases, out of the page that it printed.
fn answers(arena: Allocator, printed: []const u8, count: usize) ![]const []const u8 {
    const from = std.mem.indexOf(u8, printed, "boxes ") orelse return error.NoAnswer;
    const rest = printed[from + "boxes ".len ..];
    const said = rest[0 .. std.mem.indexOf(u8, rest, " end") orelse return error.NoAnswer];
    if (std.mem.startsWith(u8, said, "no font")) return error.NoFont;
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, said, '|');
    while (it.next()) |one| try out.append(arena, one);
    if (out.items.len != count) return error.OtherCases;
    return out.items;
}

/// Whether two answers about one case are the same but for a 64th of a pixel.
fn same(a: []const u8, b: []const u8) bool {
    return within(a, b, 1);
}

/// Whether a case is one that Crane has to have another answer for: as Chrome answers it or, where Firefox and Safari were asked too (`others`), as all of them do.
/// Firefox counts in 60ths of a pixel, so what it adds up is 4 64ths away at the most.
fn isDefect(chrome: []const u8, others: []const []const u8, crane: []const u8) bool {
    for (others) |other| if (!within(chrome, other, 4) or within(crane, other, 4)) return false;
    return !same(chrome, crane);
}

/// Whether two of three browsers agree on a case, and Crane has another answer: that of the third, or one of its own.
fn isAgainstTwo(chrome: []const u8, others: []const []const u8, crane: []const u8) bool {
    if (others.len != 2) return false;
    var two_agree = false;
    for ([_][2][]const u8{ .{ chrome, others[0] }, .{ chrome, others[1] }, .{ others[0], others[1] } }) |two| {
        if (!within(two[0], two[1], 4)) continue;
        if (within(two[0], crane, 4) or within(two[1], crane, 4)) return false;
        two_agree = true;
    }
    return two_agree;
}

/// Of the cases on which two of three browsers agree and the third does not: how many each one is alone in, and where Crane is with the two, with that one, or with
/// nobody.
const Alone = struct {
    chrome: Sides = .{},
    firefox: Sides = .{},
    safari: Sides = .{},

    const Sides = struct { count: usize = 0, with_two: usize = 0, with_one: usize = 0 };

    fn add(self: *Alone, chrome: []const u8, firefox: []const u8, safari: []const u8, crane: []const u8) void {
        const c_f = within(chrome, firefox, 4);
        const c_s = within(chrome, safari, 4);
        const f_s = within(firefox, safari, 4);
        const sides, const two, const one = if (f_s and !c_f and !c_s) .{ &self.chrome, safari, chrome } else if (c_s and !c_f and !f_s) .{ &self.firefox, chrome, firefox } else if (c_f and !c_s and !f_s) .{ &self.safari, chrome, safari } else return;
        sides.count += 1;
        if (within(two, crane, 4)) sides.with_two += 1 else if (within(one, crane, 4)) sides.with_one += 1;
    }
};

fn within(a: []const u8, b: []const u8, units: u64) bool {
    if (std.mem.eql(u8, a, b)) return true;
    var one = std.mem.splitAny(u8, a, ",;+");
    var other = std.mem.splitAny(u8, b, ",;+");
    while (true) {
        const x = one.next() orelse return other.next() == null and one.index == null and sameShape(a, b);
        const y = other.next() orelse return false;
        if (std.mem.eql(u8, x, y)) continue;
        const v = std.fmt.parseInt(i64, x, 10) catch return false;
        const u = std.fmt.parseInt(i64, y, 10) catch return false;
        if (@abs(v - u) > units) return false;
    }
}

/// As many elements, with as many rectangles each.
fn sameShape(a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (true) {
        while (i < a.len and a[i] != ';' and a[i] != '+') i += 1;
        while (j < b.len and b[j] != ';' and b[j] != '+') j += 1;
        if (i == a.len or j == b.len) return i == a.len and j == b.len;
        if (a[i] != b[j]) return false;
        i += 1;
        j += 1;
    }
}

// ============================================================================
// The browsers
// ============================================================================

const Options = struct {
    chrome: []const u8 = "",
    crane: []const u8 = "",
    /// Where one of these is asked too, only a case that all agree on differs.
    firefox: []const u8 = "",
    safari: []const u8 = "",
    font: []const u8 = "",
    out: []const u8 = "",
    seed: u64 = 1,
    cases: usize = 4000,
    /// What the cases are made of: 1, blocks, floats, lines and lists; 2, tables, flex containers and the rest too; 3, grids, ratios and more; 4, fieldsets.
    parts: u8 = 1,
    /// How many browsers have to agree for a case to differ: all that are asked, or with 2 two of three. Those are for somebody to look at.
    agree: u8 = 3,
    /// How many of those that differ are made smaller.
    shrink: usize = 150,
    /// How many cases a page has.
    batch: usize = 400,
};

const usage =
    \\usage: random_pages --chrome=<binary> --crane=<binary> --font=<Ahem.ttf> --out=<dir> [--firefox=<binary>]
    \\                    [--safari=<program>] [--seed=<n>] [--cases=<n>] [--parts=<n>] [--agree=<n>] [--shrink=<n>] [--batch=<n>]
    \\
;

fn parseOptions(args: []const []const u8) !Options {
    var options: Options = .{};
    for (args) |arg| {
        const at = std.mem.indexOfScalar(u8, arg, '=') orelse return error.UnknownOption;
        const value = arg[at + 1 ..];
        inline for (@typeInfo(Options).@"struct".field_names) |name| {
            if (std.mem.eql(u8, arg[0..at], "--" ++ name)) {
                @field(options, name) = if (@TypeOf(@field(options, name)) == []const u8) value else try std.fmt.parseInt(@TypeOf(@field(options, name)), value, 0);
                break;
            }
        } else return error.UnknownOption;
    }
    if (options.chrome.len == 0 or options.crane.len == 0 or options.font.len == 0 or options.out.len == 0 or options.batch == 0) return error.MissingOption;
    return options;
}

const Browsers = struct {
    io: Io,
    options: Options,
    /// The font in base64.
    font: []const u8,
    pages: usize = 0,
    /// How each browser answered the cases that were asked last.
    chrome_said: []const []const u8 = &.{},
    crane_said: []const []const u8 = &.{},
    firefox_said: ?[]const []const u8 = null,
    safari_said: ?[]const []const u8 = null,

    fn oracle(self: *Browsers) Oracle {
        return .{ .context = self, .differ = &ask };
    }

    fn ask(context: *anyopaque, arena: Allocator, cases: []const []const Node, out: []bool) anyerror!void {
        const self: *Browsers = @ptrCast(@alignCast(context));
        const chrome_said = try arena.alloc([]const u8, cases.len);
        const crane_said = try arena.alloc([]const u8, cases.len);
        const firefox_said: ?[][]const u8 = if (self.options.firefox.len != 0) try arena.alloc([]const u8, cases.len) else null;
        const safari_said: ?[][]const u8 = if (self.options.safari.len != 0) try arena.alloc([]const u8, cases.len) else null;
        var at: usize = 0;
        while (at < cases.len) : (at += self.options.batch) {
            const some = cases[at..@min(cases.len, at + self.options.batch)];
            const path = try std.fmt.allocPrint(arena, "{s}/page.html", .{self.options.out});
            try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = path, .data = try page(arena, self.font, some) });
            const real = try Io.Dir.cwd().realPathFileAlloc(self.io, path, arena);
            const url = try std.fmt.allocPrint(arena, "file://{s}", .{real});
            self.pages += 1;
            const folder = std.fs.path.dirname(real).?;
            const profile = try std.fmt.allocPrint(arena, "--user-data-dir={s}/profile", .{folder});
            const by_chrome = try self.dump(arena, &.{ self.options.chrome, "--headless=new", "--no-sandbox", "--disable-gpu", "--no-first-run", "--hide-scrollbars", "--force-device-scale-factor=1", "--window-size=800,600", "--virtual-time-budget=10000", profile, "--dump-dom", url });
            const by_crane = try self.dump(arena, &.{ self.options.crane, "--viewport=800x600", "--wait-selector=#said", "--dump-dom", url });
            @memcpy(chrome_said[at..][0..some.len], try self.said("chrome", arena, by_chrome, some.len));
            @memcpy(crane_said[at..][0..some.len], try self.said("crane", arena, by_crane, some.len));
            if (firefox_said) |out_of| @memcpy(out_of[at..][0..some.len], try self.said("firefox", arena, try self.askFirefox(arena, folder, url), some.len));
            if (safari_said) |out_of| @memcpy(out_of[at..][0..some.len], try self.said("safari", arena, try self.dump(arena, &.{ self.options.safari, real }), some.len));
        }
        for (chrome_said, crane_said, out, 0..) |a, b, *differs, i| {
            var others: [2][]const u8 = undefined;
            var count: usize = 0;
            for ([_]?[][]const u8{ firefox_said, safari_said }) |its| if (its) |said_there| {
                others[count] = said_there[i];
                count += 1;
            };
            differs.* = if (self.options.agree == 2) isAgainstTwo(a, others[0..count], b) else isDefect(a, others[0..count], b);
        }
        self.chrome_said = chrome_said;
        self.crane_said = crane_said;
        self.firefox_said = firefox_said;
        self.safari_said = safari_said;
    }

    /// What Firefox prints of the page at `url`, with a profile in `folder` that lets a page print and close its window.
    fn askFirefox(self: *Browsers, arena: Allocator, folder: []const u8, url: []const u8) ![]const u8 {
        const profile = try std.fmt.allocPrint(arena, "{s}/firefox-profile", .{folder});
        try Io.Dir.cwd().createDirPath(self.io, profile);
        try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/user.js", .{profile}), .data =
            \\user_pref("browser.dom.window.dump.enabled", true);
            \\user_pref("dom.allow_scripts_to_close_windows", true);
            \\user_pref("browser.shell.checkDefaultBrowser", false);
            \\user_pref("datareporting.policy.dataSubmissionEnabled", false);
            \\user_pref("toolkit.startup.max_resumed_crashes", -1);
            \\
        });
        return self.dump(arena, &.{ self.options.firefox, "--headless", "--no-remote", "--profile", profile, url });
    }

    fn said(self: *Browsers, who: []const u8, arena: Allocator, printed: []const u8, count: usize) ![]const []const u8 {
        return answers(arena, printed, count) catch |err| {
            std.debug.print("random_pages: {s} gave no answer about page {d} ({t}); it printed {d} bytes, which begin: {s}\n", .{ who, self.pages, err, printed.len, printed[0..@min(printed.len, 300)] });
            return err;
        };
    }

    fn dump(self: *Browsers, arena: Allocator, argv: []const []const u8) ![]const u8 {
        return (try std.process.run(arena, self.io, .{ .argv = argv })).stdout;
    }
};

const Kind = struct { name: []const u8, count: usize, smallest: usize };

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    const options = parseOptions(argv[1..]) catch |err| {
        std.debug.print("random_pages: {t}\n{s}", .{ err, usage });
        std.process.exit(2);
    };
    try Io.Dir.cwd().createDirPath(io, options.out);
    const font = try Io.Dir.cwd().readFileAlloc(io, options.font, arena, .limited(1 << 20));
    const encoder = std.base64.standard.Encoder;
    const encoded = try arena.alloc(u8, encoder.calcSize(font.len));
    var browsers: Browsers = .{ .io = io, .options = options, .font = encoder.encode(encoded, font) };

    var prng = std.Random.DefaultPrng.init(options.seed);
    const cases = try arena.alloc([]const Node, options.cases);
    for (cases) |*case| {
        var generator: Generator = .{ .arena = arena, .random = prng.random(), .left = 0, .parts = options.parts };
        case.* = try generator.case();
    }
    const differs = try arena.alloc(bool, cases.len);
    try Browsers.ask(&browsers, arena, cases, differs);
    var found: std.ArrayList([]const Node) = .empty;
    for (cases, differs) |case, yes| if (yes) try found.append(arena, case);
    const all = found.items.len;
    std.debug.print("random_pages: {d} of {d} cases differ, seed {d}\n", .{ all, cases.len, options.seed });
    var alone: Alone = .{};
    if (browsers.firefox_said) |by_firefox| if (browsers.safari_said) |by_safari| {
        for (browsers.chrome_said, by_firefox, by_safari, browsers.crane_said) |a, b, c, own| alone.add(a, b, c, own);
    };

    const some = found.items[0..@min(all, options.shrink)];
    try shrink(arena, browsers.oracle(), some, 60);
    const still = try arena.alloc(bool, some.len);
    if (some.len > 0) try Browsers.ask(&browsers, arena, some, still);

    var kinds: std.ArrayList(Kind) = .empty;
    for (some, 0..) |case, i| {
        const name = try kindOf(arena, case);
        const kind = for (kinds.items) |*kind| {
            if (std.mem.eql(u8, kind.name, name)) break kind;
        } else added: {
            try kinds.append(arena, .{ .name = name, .count = 0, .smallest = i });
            break :added &kinds.items[kinds.items.len - 1];
        };
        kind.count += 1;
        if (weightOf(case) < weightOf(some[kind.smallest])) kind.smallest = i;
    }
    std.mem.sort(Kind, kinds.items, {}, struct {
        fn less(_: void, a: Kind, b: Kind) bool {
            return a.count > b.count or a.count == b.count and std.mem.order(u8, a.name, b.name) == .lt;
        }
    }.less);

    var report: Io.Writer.Allocating = .init(arena);
    const w = &report.writer;
    try w.print("seed {d}, parts {d}: {d} of {d} cases differ ({d:.2}%), {d} of them made smaller, on {d} pages\n", .{ options.seed, options.parts, all, cases.len, 100 * @as(f64, @floatFromInt(all)) / @as(f64, @floatFromInt(@max(1, cases.len))), some.len, browsers.pages });
    if (options.firefox.len != 0 and options.safari.len != 0) inline for (.{ "chrome", "firefox", "safari" }, .{ "Chrome", "Firefox", "Safari" }) |field, name| {
        const sides = @field(alone, field);
        try w.print("{s} alone against the other two: {d}. Crane is with the two in {d} of them, with {s} in {d}, with nobody in {d}\n", .{ name, sides.count, sides.with_two, name, sides.with_one, sides.count - sides.with_two - sides.with_one });
    };
    for (kinds.items, 1..) |kind, n| {
        const text = try markup(arena, some[kind.smallest]);
        try w.print("\n{d}. {s}: {d} of {d}\n   {s}\n   Chrome  {s}\n", .{ n, kind.name, kind.count, some.len, text, try inPixels(arena, browsers.chrome_said[kind.smallest]) });
        if (browsers.firefox_said) |said| try w.print("   Firefox {s}\n", .{try inPixels(arena, said[kind.smallest])});
        if (browsers.safari_said) |said| try w.print("   Safari  {s}\n", .{try inPixels(arena, said[kind.smallest])});
        try w.print("   Crane   {s}\n", .{try inPixels(arena, browsers.crane_said[kind.smallest])});
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/{d}.html", .{ options.out, n }), .data = try page(arena, browsers.font, &.{some[kind.smallest]}) });
    }
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/report.txt", .{options.out}), .data = report.written() });
    std.debug.print("{s}", .{report.written()});
    if ((options.firefox.len != 0 or options.safari.len != 0) and all != 0) std.process.exit(1);
}

/// An answer for a person: pixels, an element's rectangles between bars.
fn inPixels(arena: Allocator, said: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var elements = std.mem.splitScalar(u8, said, ';');
    var first = true;
    while (elements.next()) |element| {
        try out.appendSlice(arena, if (first) "high " else " | ");
        first = false;
        if (element.len == 0) try out.appendSlice(arena, "none");
        var numbers = std.mem.tokenizeAny(u8, element, ",+");
        var i: usize = 0;
        while (numbers.next()) |number| : (i += 1) {
            if (i > 0) try out.appendSlice(arena, if (i % 4 == 0) " + " else ",");
            const v = std.fmt.parseInt(i64, number, 10) catch 0;
            try out.appendSlice(arena, try std.fmt.allocPrint(arena, "{d}", .{@as(f64, @floatFromInt(v)) / 64}));
        }
    }
    return out.items;
}

// ============================================================================
// Tests
// ============================================================================

fn drawn(arena: Allocator, seed: u64, parts: u8) ![]const Node {
    var prng = std.Random.DefaultPrng.init(seed);
    var generator: Generator = .{ .arena = arena, .random = prng.random(), .left = 0, .parts = parts };
    return generator.case();
}

test "a seed is one page, and what is drawn is what a parser reads: a list has items alone and a table rows of cells, which are nowhere else" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const holds = struct {
        fn check(nodes: []const Node, parent: ?Tag) !void {
            var last_is_text = false;
            for (nodes) |node| {
                try testing.expectEqual(if (node.tag) |tag| (tag == .li or tag.isOfTable()) else false, parent.?.holds() != null);
                if (parent.?.holds()) |only| try testing.expectEqual(only, node.tag.?);
                try testing.expect(!(node.tag == null and last_is_text));
                last_is_text = node.tag == null;
                try testing.expect(node.tag == null or node.words.len == 0);
                try testing.expect(node.tag != null or (node.words.len > 0 and node.children.len == 0));
                try check(node.children, node.tag);
            }
        }
    }.check;
    var tables: usize = 0;
    var canvases: usize = 0;
    var legends: usize = 0;
    var columns: usize = 0;
    for ([_]u8{ 1, 2, 3, 4, 5 }) |parts| for (0..500) |seed| {
        const case = try drawn(arena, seed, parts);
        const text = try markup(arena, case);
        try testing.expectEqualStrings(text, try markup(arena, try drawn(arena, seed, parts)));
        try holds(case, .div);
        for (try smaller(arena, case)) |less| try holds(less, .div);
        const has_table = std.mem.indexOf(u8, text, "<td") != null;
        try testing.expect(parts >= 2 or !has_table);
        tables += @intFromBool(has_table);
        const has_canvas = std.mem.indexOf(u8, text, "<canvas width=20 height=10") != null;
        try testing.expect(parts >= 3 or !has_canvas);
        canvases += @intFromBool(has_canvas);
        // What the first parts have of a property stays as it was: no value of a later one.
        try testing.expect(parts >= 2 or std.mem.indexOf(u8, text, "flex") == null and std.mem.indexOf(u8, text, "position") == null);
        try testing.expect(parts >= 3 or std.mem.indexOf(u8, text, "grid") == null and std.mem.indexOf(u8, text, "aspect-ratio") == null);
        const has_legend = std.mem.indexOf(u8, text, "<fieldset") != null and std.mem.indexOf(u8, text, "<legend") != null;
        try testing.expect(parts >= 4 or !has_legend and std.mem.indexOf(u8, text, "align=") == null);
        legends += @intFromBool(has_legend);
        const has_columns = std.mem.indexOf(u8, text, "\"columns:") != null or std.mem.indexOf(u8, text, ";columns:") != null;
        try testing.expect(parts >= 5 or !has_columns and std.mem.indexOf(u8, text, "break-before") == null and std.mem.indexOf(u8, text, "column-span") == null);
        columns += @intFromBool(has_columns);
    };
    try testing.expect(tables > 40 and canvases > 40);
    try testing.expect(legends > 200 and columns > 100);
}

test "a table that differs is made a block with its cells' contents where that is enough" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const cell: Node = .{ .tag = .td, .children = &.{.{ .words = &.{3} }} };
    const case = [_]Node{.{ .tag = .table, .children = &.{ .{ .tag = .tr, .children = &.{ cell, cell } }, .{ .tag = .tr } } }};
    try testing.expectEqualStrings("<table><tr><td>XXX</td><td>XXX</td></tr><tr></tr></table>", try markup(arena, &case));
    try testing.expectEqualStrings("<table>, <td>, <tr>", try kindOf(arena, &case));
    var as_blocks = false;
    for (try smaller(arena, &case)) |less| as_blocks = as_blocks or std.mem.eql(u8, try markup(arena, less), "<div><div>XXX</div><div>XXX</div></div>");
    try testing.expect(as_blocks);
}

test "the markup of a case" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const float: Declaration = .{ .property = 1, .value = 1 };
    const case = [_]Node{ .{ .words = &.{ 2, 1 } }, .{ .tag = .div, .declarations = &.{ float, .{ .property = 4, .value = 0 } }, .children = &.{ .{ .tag = .br }, .{ .tag = .span } } } };
    try testing.expectEqualStrings("XX X<div style=\"float:right;height:20px\"><br><span></span></div>", try markup(arena, &case));
    try testing.expectEqualStrings("<br>, <span>, float, height", try kindOf(arena, &case));
}

test "two answers are the same but for a 64th of a pixel, and are not where one has another rectangle" {
    try testing.expect(same("1280;0,0,640,1280;", "1280;0,1,640,1279;"));
    try testing.expect(!same("1280;0,0,640,1280;", "1280;0,2,640,1280;"));
    try testing.expect(!same("1280;0,0,640,1280;", "1280;0,0,640,1280"));
    try testing.expect(!same("1;0,0,1,1+2,2,2,2", "1;0,0,1,1;2,2,2,2"));
    try testing.expect(!same("1;", "1;0,0,0,0"));
    try testing.expect(same("1;;", "1;;"));
}

test "with a second and a third browser a case differs only where they agree and Crane does not" {
    const chrome = "1280;0,0,640,1280;";
    // Nobody else is asked.
    try testing.expect(isDefect(chrome, &.{}, "1280;0,2,640,1280;"));
    try testing.expect(!isDefect(chrome, &.{}, "1280;0,1,640,1280;"));
    // Firefox counts in 60ths.
    try testing.expect(isDefect(chrome, &.{"1280;0,3,640,1281;"}, "1280;0,64,640,1280;"));
    try testing.expect(isDefect(chrome, &.{ "1280;0,3,640,1281;", chrome }, "1280;0,64,640,1280;"));
    // They have boxes of their own, and Crane those of one of them, or others.
    try testing.expect(!isDefect(chrome, &.{"1280;0,64,640,1280;"}, "1280;0,64,640,1280;"));
    try testing.expect(!isDefect(chrome, &.{"1280;0,64,640,1280;"}, "1280;0,32,640,1280;"));
    try testing.expect(!isDefect(chrome, &.{ chrome, "1280;0,64,640,1280;" }, "1280;0,32,640,1280;"));
    // Between the two, where they count in other units.
    try testing.expect(!isDefect(chrome, &.{"1280;0,3,640,1280;"}, "1280;0,2,640,1280;"));
}

test "with `--agree=2` a case differs where two of three browsers agree and Crane is not with them" {
    const a = "1280;0,1,640,1280;";
    const b = "1280;0,64,640,1280;";
    const c = "1280;0,128,640,1280;";
    const crane = "1280;0,32,640,1280;";
    try testing.expect(isAgainstTwo(a, &.{ a, b }, crane) and isAgainstTwo(a, &.{ b, a }, crane) and isAgainstTwo(b, &.{ a, a }, crane) and isAgainstTwo(a, &.{ a, a }, crane));
    // It is with the third.
    try testing.expect(isAgainstTwo(a, &.{ a, b }, b) and isAgainstTwo(b, &.{ a, a }, b));
    // Each has its own, or Crane is with the two.
    try testing.expect(!isAgainstTwo(a, &.{ b, c }, crane) and !isAgainstTwo(a, &.{ b, c }, a));
    try testing.expect(!isAgainstTwo(a, &.{ a, b }, a) and !isAgainstTwo(b, &.{ a, a }, a) and !isAgainstTwo(a, &.{ a, a }, a));
    // (Two alone say nothing of a third.)
    try testing.expect(!isAgainstTwo(a, &.{a}, crane) and !isAgainstTwo(a, &.{}, crane));
}

test "a case on which one of three browsers is alone counts for that one, and for who Crane is with" {
    const a = "1280;0,0,640,1280;";
    const b = "1280;0,64,640,1280;";
    const c = "1280;0,32,640,1280;";
    var alone: Alone = .{};
    // The three agree, or each has boxes of its own: nobody is alone.
    alone.add(a, a, a, b);
    alone.add(a, b, c, a);
    alone.add(a, b, b, b);
    alone.add(a, b, a, b);
    alone.add(a, a, b, c);
    alone.add(a, a, b, a);
    try testing.expectEqual(Alone{
        .chrome = .{ .count = 1, .with_two = 1 },
        .firefox = .{ .count = 1, .with_one = 1 },
        .safari = .{ .count = 2, .with_two = 1 },
    }, alone);
}

test "a browser's answer is found in the page that it printed" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const said = try answers(arena, "<html><head></head><body>boxes 64;0,0,1,1|0; end</body></html>", 2);
    try testing.expectEqualStrings("64;0,0,1,1", said[0]);
    try testing.expectEqualStrings("0;", said[1]);
    try testing.expectError(error.OtherCases, answers(arena, "boxes 1|2|3 end", 2));
    try testing.expectError(error.NoFont, answers(arena, "boxes no font: 31 end", 1));
    try testing.expectError(error.NoAnswer, answers(arena, "<html></html>", 1));
    try testing.expectEqualStrings("high 1 | 0,0,1.5,20 + 2,2,2,2 | none", try inPixels(arena, "64;0,0,96,1280+128,128,128,128;"));
}

test "a case that differs is made as small as it can be, and stays one that does" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // It differs where a float comes before a text of three letters or more.
    const Fake = struct {
        asked: usize = 0,

        fn has(nodes: []const Node, float_seen: *bool) bool {
            for (nodes) |node| {
                for (node.declarations) |d| if (d.property == 1) {
                    float_seen.* = true;
                };
                if (float_seen.*) for (node.words) |letters| if (letters >= 3) return true;
                if (has(node.children, float_seen)) return true;
            }
            return false;
        }

        fn differ(context: *anyopaque, _: Allocator, cases: []const []const Node, out: []bool) anyerror!void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.asked += 1;
            for (cases, out) |case, *differs| {
                var seen = false;
                differs.* = has(case, &seen);
            }
        }
    };
    var fake: Fake = .{};
    var found: std.ArrayList([]const Node) = .empty;
    for (0..300) |seed| {
        const case = try drawn(arena, seed, 1);
        var seen = false;
        if (Fake.has(case, &seen)) try found.append(arena, case);
    }
    try testing.expect(found.items.len > 10);
    try shrink(arena, .{ .context = &fake, .differ = &Fake.differ }, found.items, 60);
    for (found.items) |case| {
        const text = try markup(arena, case);
        const kind = try kindOf(arena, case);
        try testing.expect(std.mem.eql(u8, kind, "float") or std.mem.eql(u8, kind, "<span>, float") or std.mem.eql(u8, kind, "<ul>, float") or std.mem.eql(u8, kind, "<li>, <ul>, float"));
        try testing.expect(std.mem.indexOf(u8, text, "XXX") != null and std.mem.indexOf(u8, text, "XXXX") == null);
    }
    try testing.expect(fake.asked < 60);
}

test "options" {
    const options = try parseOptions(&.{ "--chrome=c", "--crane=d", "--font=f", "--out=o", "--seed=0x10", "--cases=5", "--agree=2" });
    try testing.expectEqual(@as(u64, 16), options.seed);
    try testing.expectEqual(@as(usize, 5), options.cases);
    try testing.expectEqual(@as(u8, 2), options.agree);
    try testing.expectError(error.UnknownOption, parseOptions(&.{"--sede=1"}));
    try testing.expectError(error.MissingOption, parseOptions(&.{"--chrome=c"}));
}
