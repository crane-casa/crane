//! What there is to be seen of a layout, written as a display list (protocol 6.9 `displayList`; GitHub #717).
//!
//! In the order that a click is answered in (hit_test.zig `paintOrder`), each box where it is, seen through what is around it: that is all that a layout knows of a picture. What is seen of the
//! box itself - its colours, backgrounds, borders, the picture in it - the source writes, which has the styles (LayoutSource.paint), as an SVG drawing's shapes are the source's too. The letters are
//! written here: which one stands where is the layout's to know, and nobody kept it, so each text is gone over once more (page_text.zig).
//!
//! WHAT HOLDS WHAT. A list has a stack of transforms, clips and layers, and a box is painted under those of the boxes around it. The order of painting is not the tree's, so for each box in it is
//! worked out what it is to be under (`under`), and what is open is closed as far as the two are different (`open`). What is seen through one opacity or one filter comes without a break in the
//! order, for it is a stacking context's and the outlines in it are painted with it (`outlinesBefore`), and so nothing of the kind is closed and opened again.
//!
//! Nothing of this is kept: a picture is made when somebody asks for one.

const std = @import("std");
const platform = @import("platform");
const invariant = @import("invariant");
const sorting = @import("sorting");
const box_tree = @import("box_tree.zig");
const control_text = @import("control_text.zig");
const fragments = @import("fragments.zig");
const gaps = @import("gaps.zig");
const hit_test = @import("hit_test.zig");
const inline_layout = @import("inline.zig");
const moved = @import("moved.zig");
const page_text = @import("page_text.zig");
const replaced = @import("replaced.zig");
const scroll_mod = @import("scroll.zig");
const style_mod = @import("style.zig");
const table_borders = @import("table_borders.zig");
const text_metrics = @import("text_metrics.zig");
const text_writer = @import("text_writer.zig");
const Corners = @import("corners.zig").Corners;
const DocumentLayout = @import("root.zig").DocumentLayout;
const Reader = @import("source.zig").Reader;

const dl = platform.display_list;
const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Index = box_tree.Index;
const Rect = platform.Rect;
const Tree = box_tree.Tree;
const Error = error{ OutOfMemory, TooLarge };

pub const Painter = struct {
    tree: *Tree,
    frame: fragments.Frame,
    reader: Reader,
    to: *dl.Builder,
    /// All of the page that the picture may show, in the viewport's coordinates.
    canvas: Rect,
    corners: Corners,
    /// What the commands that come are under now, the outermost first.
    held: std.ArrayList(Held) = .empty,
    /// Those that are to be painted yet (`outlinesBefore`), the ones of the innermost layer last.
    /// The blocks whose contents are not painted yet (`replacedBefore`).
    replaced_blocks: std.ArrayList(Outlined) = .empty,
    outlines: std.ArrayList(Outlined) = .empty,
    /// Writes the letters, on the same list.
    text: text_writer.Writer,
    cuts: page_text.Cuts,
    /// The document's layout, for the text of a control, and who has the memory of that.
    doc: *DocumentLayout,
    doc_allocator: Allocator,

    /// A box with an outline, and the one whose layer it is painted in.
    const Outlined = struct { box: Index, layer: Index };

    const Held = struct {
        kind: Kind,
        box: Index,
        /// How many commands it opened.
        opened: u32 = 1,

        const Kind = enum {
            /// The box's own transform, with those of the boxes around it that it is in one space with, and the perspective that it is seen in: up to the plane that all of that is drawn
            /// flat on.
            transform,
            /// An opacity, a filter, a clip path.
            group,
            /// Its overflow.
            clip,
        };

        fn is(a: *const Held, b: *const Held) bool {
            return a.kind == b.kind and a.box == b.box;
        }
    };

    fn scratch(self: *const Painter) Allocator {
        return self.reader.scratch;
    }

    /// The page, whose boxes are painted in `order`.
    pub fn page(self: *Painter, order: []const Index) Error!void {
        if (self.tree.root == box_tree.none) return;
        const root = self.tree.root;
        _ = try self.ask(root, .canvas, self.canvas, .{ .whole = try self.placeOf(root) });
        const last = try self.lastCells(order);
        for (order, 0..) |index, at| {
            try self.replacedBefore(index);
            try self.outlinesBefore(index);
            try self.one(index);
            // The borders that two cells share are over the backgrounds of both, and under what is in them.
            if (last.get(at)) |table| try self.tableEdges(table);
        }
        try self.replacedBefore(null);
        try self.outlinesBefore(null);
        try self.close(0);
    }

    /// What is in a block that is a replaced element - a picture, a frame - is painted with the texts, and over the backgrounds of the blocks behind it (CSS 2.2 E.2 step 7): before `next`, the first
    /// of those in the same layer, or what is behind all of the layer.
    fn replacedBefore(self: *Painter, next: ?Index) Error!void {
        while (self.replaced_blocks.getLastOrNull()) |last| {
            if (next) |index| if (self.isBefore(index, last.layer) and !self.isInFront(index, last.layer)) return;
            var from = self.replaced_blocks.items.len;
            while (from > 0 and self.replaced_blocks.items[from - 1].layer == last.layer) from -= 1;
            for (self.replaced_blocks.items[from..]) |block| {
                try self.open(try self.under(block.box));
                try self.replacedContents(block.box);
            }
            self.replaced_blocks.items.len = from;
        }
    }

    /// Whether `index` is a text of `layer`, or something else on a line of it, and in no float.
    fn isInFront(self: *const Painter, index: Index, layer: Index) bool {
        const tree = self.tree;
        const box = tree.get(index);
        if (box.kind != .text and box.kind != .inline_box and box.kind != .atomic_inline) return false;
        var at = index;
        while (at != layer and at != box_tree.none) : (at = tree.get(at).parent) {
            if (tree.get(at).out_of_flow.isFloat() or hit_test.layerOf(tree, at) != null) return false;
        }
        return true;
    }

    fn replacedContents(self: *Painter, index: Index) Error!void {
        // CSS Contain 2 4: "the element skips its contents", a picture's and a frame's too.
        if (self.tree.get(index).style.content_visibility_hidden) return;
        try self.decorate(index, .contents);
        if (self.tree.get(index).replaced.isControl()) try self.controlText(index);
    }

    /// The outlines of what is painted in one layer (hit_test.zig `layerOf`) are over all of that, and under the layers in it whose `z-index` is not less than 0, as in Chrome, Firefox and WebKit:
    /// what a page puts over the rest is over its outlines too. (CSS 2.2 E.2 step 10 has them over those layers.) So they are painted before `next`, a box of such a layer or behind all of this one;
    /// null is the end of the page. The group that they are in is open still: opened once more, it would be seen through its filters twice.
    fn outlinesBefore(self: *Painter, next: ?Index) Error!void {
        while (self.outlines.getLastOrNull()) |last| {
            if (next) |index| if (self.isBefore(index, last.layer)) return;
            // (Layers are in one another, so those of one are together at the end.)
            var from = self.outlines.items.len;
            while (from > 0 and self.outlines.items[from - 1].layer == last.layer) from -= 1;
            for (self.outlines.items[from..]) |outlined| {
                try self.open(try self.under(outlined.box));
                try self.decorate(outlined.box, .outline);
            }
            self.outlines.items.len = from;
        }
    }

    /// Whether box `index` is of `layer` itself, or of one in it that is painted before what is in its flow.
    fn isBefore(self: *const Painter, index: Index, layer: Index) bool {
        var z: ?i32 = null;
        var at = index;
        while (at != layer) : (at = self.tree.get(at).parent) {
            if (at == box_tree.none) return false;
            if (hit_test.layerOf(self.tree, at)) |own| z = own;
        }
        return if (z) |own| own < 0 else true;
    }

    fn layerAround(self: *const Painter, index: Index) Index {
        var at = index;
        while (self.tree.get(at).parent != box_tree.none and !self.tree.get(at).style.top_layer and hit_test.layerOf(self.tree, at) == null) at = self.tree.get(at).parent;
        return at;
    }

    /// The tables whose borders collapse (table_borders.zig), each by the place in `order` of the last of its cells.
    fn lastCells(self: *Painter, order: []const Index) Allocator.Error!std.AutoHashMapUnmanaged(usize, Index) {
        var out: std.AutoHashMapUnmanaged(usize, Index) = .empty;
        const tree = self.tree;
        if (tree.collapsing.count() == 0) return out;
        var last: std.AutoHashMapUnmanaged(Index, usize) = .empty;
        for (order, 0..) |index, at| if (tree.get(index).part() == .cell) {
            const table = tree.tableOf(index) orelse continue;
            if (tree.collapsing.contains(table)) try last.put(self.scratch(), table, at);
        };
        var it = last.iterator();
        while (it.next()) |entry| try out.put(self.scratch(), entry.value_ptr.*, entry.key_ptr.*);
        return out;
    }

    fn tableEdges(self: *Painter, table: Index) Error!void {
        const Places = struct {
            painter: *const Painter,

            pub fn of(places: @This(), index: Index) Allocator.Error!Rect {
                return places.painter.placeOf(index);
            }
        };
        for (try table_borders.strips(self.tree, self.doc_allocator, self.scratch(), table, Places{ .painter = self })) |*strip| {
            const node = self.tree.get(strip.box).node;
            if (node.id == 0) continue;
            _ = try self.askOf(node, .{ .part = .edge, .box = strip.rect, .whole = strip.rect, .viewport = self.window(), .side = strip.side });
        }
    }

    /// Whether the borders of box `index` are drawn with its table's (`tableEdges`).
    fn hasEdges(self: *const Painter, index: Index) bool {
        if (self.tree.collapsing.count() == 0) return false;
        if (self.tree.collapsing.contains(index)) return true;
        return self.tree.get(index).part() == .cell and self.tree.collapsing.contains(self.tree.tableOf(index) orelse return false);
    }

    fn one(self: *Painter, index: Index) Error!void {
        const box = self.tree.get(index);
        if (self.tree.isSuppressed(index)) return;
        // (What is not seen itself may have something in it that is, which is another box.)
        const is_group = box.kind != .text and box.style.stacks;
        if (box.style.visibility != .visible and !is_group) return;
        if (self.tree.any_moved and self.isTurnedAway(index)) return;
        try self.open(try self.under(index));
        if (box.style.visibility != .visible) return;
        if (box.kind == .text) return self.letters(index);
        // (An anonymous box is no element: nothing is seen of it, but for a picture in what is generated, and the sign for one that is not there.)
        if (box.node.id == 0) return if (box.replaced == .image) self.generatedPicture(index) else if (box.out_of_flow.isFloat()) self.sign(index);
        try self.decorate(index, .box);
        if (box.style.display.list_item) {
            // (It is in the item, whose clip leaves nothing of one that stands beside it.)
            if (scroll_mod.shows(self.tree, index, self.tree.sizeOf(index)) != null and box.parent != box_tree.none) {
                const held = try self.under(index);
                const all = try self.scratch().alloc(Held, held.len + 1);
                @memcpy(all[0..held.len], held);
                all[held.len] = .{ .kind = .clip, .box = index };
                try self.open(all);
            }
            try self.marker(index);
        }
        if (box.style.has_rules or self.tree.has_columns and self.tree.columns.contains(index)) try self.rules(index);
        if (box.replaced != .no) {
            const waits = box.out_of_flow == .no and box.isBlockLevel() and hit_test.layerOf(self.tree, index) == null and box.parent != box_tree.none and !self.tree.get(box.parent).isItemContainer();
            if (waits) try self.replaced_blocks.append(self.scratch(), .{ .box = index, .layer = self.layerAround(index) }) else try self.replacedContents(index);
        }
        const nowhere: Rect = .{};
        if (try self.ask(index, .has_outline, nowhere, .{ .whole = nowhere }) != 0) try self.outlines.append(self.scratch(), .{ .box = index, .layer = self.layerAround(index) });
    }

    /// The lines in the gaps of a grid, a flex or a multi-column container: "just above the border of the container", and scrolled with what is in it (CSS Gap Decorations 1 3).
    fn rules(self: *Painter, index: Index) Error!void {
        const box = self.tree.get(index);
        const place = try self.placeOf(index);
        const border = box.border();
        var at: Rect = .{
            .x = place.x + border[3] + box.padding[3],
            .y = place.y + border[0] + box.padding[0],
            .width = @max(0, place.width - border[3] - border[1] - box.padding[3] - box.padding[1]),
            .height = @max(0, place.height - border[0] - border[2] - box.padding[0] - box.padding[2]),
        };
        if (fragments.isScrollContainer(self.tree, index)) {
            const by: platform.Point = if (self.frame.positions) |positions| scroll_mod.positionOf(self.tree, positions, index) else .{};
            at.x -= by.x;
            at.y -= by.y;
        }
        var finder: gaps.Finder = .{ .allocator = self.scratch(), .tree = self.tree, .origin = .{ at.x, at.y } };
        const found = try finder.of(index) orelse return;
        if (scroll_mod.shows(self.tree, index, self.tree.sizeOf(index)) != null) {
            const held = try self.under(index);
            const all = try self.scratch().alloc(Held, held.len + 1);
            @memcpy(all[0..held.len], held);
            all[held.len] = .{ .kind = .clip, .box = index };
            try self.open(all);
        }
        _ = try self.askOf(box.node, .{ .part = .rules, .box = at, .whole = at, .viewport = self.window(), .gaps = &found });
    }

    /// Whether the box, or one that it is in, shows its back and says that nothing is seen there.
    fn isTurnedAway(self: *const Painter, index: Index) bool {
        const all = self.matrices();
        var at = index;
        while (at != box_tree.none) : (at = self.tree.get(at).parent) if (self.tree.get(at).kind != .text and all.isTurnedAway(at)) return true;
        return false;
    }

    // Where it is.

    fn matrices(self: *const Painter) moved.Matrices {
        return .{ .tree = self.tree, .frame = self.frame };
    }

    /// The border box of `index`, without the captions of a table.
    fn placeOf(self: *const Painter, index: Index) Allocator.Error!Rect {
        const x, const y = self.tree.absolute(index);
        const by = self.frame.scrolledBy(self.tree, index);
        const size = self.tree.sizeOf(index);
        const above, const below = self.tree.captionsOf(index);
        return .{ .x = x - by.x, .y = y - by.y + above, .width = size.width, .height = size.height - above - below };
    }

    // What the source writes.

    /// `part` of box `index`, piece after piece.
    fn decorate(self: *Painter, index: Index, part: platform.BoxToPaint.Part) Error!void {
        const box = self.tree.get(index);
        if (box.kind != .inline_box and self.tree.piecesOf(index) == null) {
            var place = try self.placeOf(index);
            var gap: Rect = .{};
            const legend = self.tree.legendOf(index);
            if (legend != box_tree.none) {
                // HTML 15.3.12: the border begins in the middle of the legend, and none of it is seen behind that.
                gap = try self.placeOf(legend);
                const down = @max(0, gap.y + gap.height / 2 - place.y - box.border()[0] / 2);
                place.y += down;
                place.height = @max(0, place.height - down);
            }
            return self.cutOut(index, try self.ask(index, part, place, .{ .whole = place, .gap = gap }));
        }
        const on_lines = box.kind == .inline_box;
        var pieces = try fragments.placesOf(self.tree, self.frame, index, self.scratch());
        var shown = if (on_lines) self.tree.shownFragments(index).len else pieces.len;
        if (on_lines and self.tree.line_areas.count() != 0 and self.tree.line_areas.contains(index)) pieces = try self.withoutBlocks(index, pieces, &shown);
        var length: f64 = 0;
        for (pieces) |piece| length += if (on_lines) piece.width else piece.height;
        // (From right to left the first line's piece is the row's right end: CSS Fragmentation 3 5.4, "in the direction of the containing block".)
        const is_turned = on_lines and box.style.direction == .rtl;
        const sides = if (on_lines) sidesOf(pieces, is_turned) else [2]usize{ 0, pieces.len -| 1 };
        var before: f64 = 0;
        for (pieces, 0..) |piece, i| {
            // All of them in one row, of which this piece is where it stands.
            if (is_turned) before = length - before - piece.width;
            const whole: Rect = if (on_lines) .{ .x = piece.x - before, .y = piece.y, .width = length, .height = piece.height } else .{ .x = piece.x, .y = piece.y - before, .width = piece.width, .height = length };
            before = if (is_turned) length - before else before + if (on_lines) piece.width else piece.height;
            if (i >= shown) continue;
            const has_left = i == sides[0];
            const has_right = i == sides[1];
            try self.cutOut(index, try self.ask(index, part, piece, .{ .whole = whole, .begins = has_left, .ends = has_right, .on_lines = on_lines }));
        }
    }

    /// Which of an inline box's pieces has its left side, and which its right one: "the left edge of the leftmost box on the first line" that it is on, and the right one of the rightmost on its last line, or the
    /// other way round where its text goes to the left (CSS 2 8.6). Text that goes both ways parts a box on one line.
    fn sidesOf(pieces: []const Rect, is_turned: bool) [2]usize {
        if (pieces.len == 0) return .{ 0, 0 };
        const last = pieces.len - 1;
        var out = [2]usize{ if (is_turned) last else 0, if (is_turned) 0 else last };
        const begin = pieces[out[0]];
        const end = pieces[out[1]];
        for (pieces, 0..) |piece, i| {
            if (@abs(piece.y - begin.y) < 0.5 and piece.x < pieces[out[0]].x) out[0] = i;
            if (@abs(piece.y - end.y) < 0.5 and piece.x + piece.width > pieces[out[1]].x + pieces[out[1]].width) out[1] = i;
        }
        return out;
    }

    /// `pieces` of inline box `index` without those that are around the blocks in it: "the line boxes before the break and after the break are enclosed in anonymous block boxes, and the
    /// block-level box becomes a sibling of those anonymous boxes" (CSS 2 9.2.1.1), so nothing of the inline box is seen there, though a script is told of them. `shown` counts what is left too.
    noinline fn withoutBlocks(self: *Painter, index: Index, pieces: []Rect, shown: *usize) Error![]Rect {
        const tree = self.tree;
        var rows: std.ArrayList([2]f64) = .empty;
        var at = tree.get(index).first_child;
        walk: while (at != box_tree.none) {
            const box = tree.get(at);
            if (box.kind == .inline_box and box.first_child != box_tree.none) {
                at = box.first_child;
                continue;
            }
            if (box.out_of_flow == .no and box.isBlockLevel()) {
                const place = try self.placeOf(at);
                try rows.append(self.scratch(), .{ place.y, place.height });
            }
            while (tree.get(at).next_sibling == box_tree.none) {
                at = tree.get(at).parent;
                if (at == index) break :walk;
            }
            at = tree.get(at).next_sibling;
        }
        var count: usize = 0;
        var left = shown.*;
        for (pieces, 0..) |piece, i| {
            const is_around = for (rows.items) |row| {
                if (@abs(row[0] - piece.y) < 0.01 and @abs(row[1] - piece.height) < 0.01) break true;
            } else false;
            if (is_around) {
                if (i < shown.*) left -= 1;
                continue;
            }
            pieces[count] = piece;
            count += 1;
        }
        shown.* = left;
        return pieces[0..count];
    }

    /// Closes what the source left open: the letters of the box cut out what it painted there (`background-clip: text`).
    fn cutOut(self: *Painter, index: Index, opened: u32) Error!void {
        if (opened == 0) return;
        const tree = self.tree;
        const asked: page_text.Asked = .{ .tree = tree, .frame = self.frame, .reader = self.reader };
        var at = index;
        walk: while (true) {
            const box = tree.get(at);
            if (box.kind == .text and box.style.visibility == .visible) {
                const font: text_metrics.Font = .of(box.style);
                var text: page_text.Drawn = try .of(asked, at);
                try self.text.drawLetters(try self.text.placeLetters(&text, &font, box.style, &.{}), &.{}, .{});
            }
            if (box.first_child != box_tree.none) {
                at = box.first_child;
                continue;
            }
            while (at == index or tree.get(at).next_sibling == box_tree.none) {
                if (at == index) break :walk;
                at = tree.get(at).parent;
            }
            at = tree.get(at).next_sibling;
        }
        for (0..opened) |_| try self.to.pop();
    }

    const Piece = struct { whole: Rect, begins: bool = true, ends: bool = true, on_lines: bool = false, gap: Rect = .{} };

    /// How many commands the source left open.
    fn ask(self: *Painter, index: Index, part: platform.BoxToPaint.Part, place: Rect, piece: Piece) Error!u32 {
        const box = self.tree.get(index);
        if (box.node.id == 0) return 0;
        const what: platform.BoxToPaint = .{
            .part = part,
            .box = place,
            .border = box.border(),
            .padding = box.padding,
            .margin = box.margin,
            .whole = piece.whole,
            .begins = piece.begins,
            .ends = piece.ends,
            .on_lines = piece.on_lines,
            .gap = piece.gap,
            .has_edges = part == .box and self.hasEdges(index),
            .viewport = self.window(),
            .scrolled = if (part == .box and fragments.isScrollContainer(self.tree, index)) self.scrolledArea(index, place) else .{},
        };
        return self.askOf(box.node, what);
    }

    /// What scroll container `index`, whose border box is at `place`, scrolls: at least its padding box.
    noinline fn scrolledArea(self: *Painter, index: Index, place: Rect) Rect {
        const width, const height, const client = fragments.scrollingArea(self.tree, index);
        const by: platform.Point = if (self.frame.positions) |positions| scroll_mod.positionOf(self.tree, positions, index) else .{};
        const from_x = if (fragments.scrollsTo(.left, self.tree, index)) client.width - width else 0;
        const from_y = if (fragments.scrollsTo(.up, self.tree, index)) client.height - height else 0;
        return .{ .x = place.x + client.x + from_x - by.x, .y = place.y + client.y + from_y - by.y, .width = width, .height = height };
    }

    fn askOf(self: *Painter, node: platform.LayoutNode, what: platform.BoxToPaint) Error!u32 {
        const paint = self.reader.source.paint orelse return 0;
        var asked = what;
        const writer: platform.LetterWriter = .{ .context = &self.text, .write = &text_writer.Writer.writeLetters };
        // (A drawing with letters may be in the background too.)
        asked.letters = &writer;
        const opened = paint(self.reader.source.context, node, &asked, self.to);
        return if (opened < 0) error.OutOfMemory else @intCast(opened);
    }

    fn window(self: *const Painter) Rect {
        return .{ .width = self.frame.viewport.width, .height = self.frame.viewport.height };
    }

    // What it is under.

    /// What the commands of box `index` are to be under, the outermost first.
    ///
    /// Each box around it has its transform outside of what it is seen through as a group, as CSS has them (Filter Effects 1 5: a filter is done before the box is moved), and its clip in both. A clip
    /// holds what is in it by containing blocks and a group by the tree, so an absolutely positioned box may be in a group and not in a clip that the rest of that group is in: such a clip is
    /// moved into the group, where each box has its own. (A group that holds positioned boxes, by a filter or a transform, has all in it that the clip has, and stays in it.)
    fn under(self: *Painter, index: Index) Error![]const Held {
        const tree = self.tree;
        const allocator = self.scratch();
        var around: std.ArrayList(Index) = .empty;
        var at = index;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            try around.append(allocator, at);
            // Nothing around what is in the top layer moves it or clips it.
            if (tree.get(at).style.top_layer and tree.get(at).kind != .text) break;
        }
        var clips: std.ArrayList(Index) = .empty;
        at = tree.scrolledIn(index);
        while (at != box_tree.none) : (at = tree.scrolledIn(at)) {
            const box = tree.get(at);
            if (box.parent == box_tree.none and !box.style.paint_containment) break;
            if (scroll_mod.shows(tree, at, tree.sizeOf(at)) != null) try clips.append(allocator, at);
        }
        var out: std.ArrayList(Held) = .empty;
        var loose: std.ArrayList(Held) = .empty;
        while (around.pop()) |outer| {
            const box = tree.get(outer);
            // (A text has the style of its element, which is around it.)
            if (box.kind == .text) continue;
            if (tree.any_moved and self.matrices().around(outer, .own) != null) {
                try out.appendSlice(allocator, loose.items);
                loose.clearRetainingCapacity();
                // (The matrix of one in the space of the box around it has that one's in it.)
                if (out.items.len != 0) {
                    const last = &out.items[out.items.len - 1];
                    if (last.kind == .transform and self.sharesSpace(outer, last.box)) _ = out.pop();
                }
                try out.append(allocator, .{ .kind = .transform, .box = outer });
            }
            if ((box.style.stacks or box.out_of_flow.isPositioned()) and box.node.id != 0) {
                if (box.holdsFixed()) {
                    try out.appendSlice(allocator, loose.items);
                    loose.clearRetainingCapacity();
                }
                try out.append(allocator, .{ .kind = .group, .box = outer });
            }
            if (outer == index) continue;
            if (std.mem.indexOfScalar(Index, clips.items, outer) != null) try loose.append(allocator, .{ .kind = .clip, .box = outer });
        }
        try out.appendSlice(allocator, loose.items);
        return out.items;
    }

    /// Whether box `index` is in the 3D space of `outer`, the transformed box next around it (CSS Transforms 2 4).
    fn sharesSpace(self: *const Painter, index: Index, outer: Index) bool {
        var at = self.tree.get(index).parent;
        while (at != box_tree.none) : (at = self.tree.get(at).parent) {
            const box = self.tree.get(at);
            if (box.node.id == 0) continue;
            if (!box.style.preserves_3d) return false;
            if (at == outer) return true;
        }
        return false;
    }

    /// Closes what is open and not wanted, and opens the rest of what is.
    fn open(self: *Painter, wanted: []const Held) Error!void {
        var same: usize = 0;
        while (same < wanted.len and same < self.held.items.len and self.held.items[same].is(&wanted[same])) same += 1;
        try self.close(same);
        for (wanted[same..]) |one_of_them| {
            var held = one_of_them;
            const index = held.box;
            switch (held.kind) {
                .transform => try self.addMatrix(&(self.matrices().upTo(index, .flat).?)),
                .group => {
                    const place = try self.placeOf(index);
                    held.opened = try self.ask(index, .group, place, .{ .whole = place });
                },
                .clip => try self.addClip(index),
            }
            try self.held.append(self.scratch(), held);
        }
    }

    fn close(self: *Painter, count: usize) Error!void {
        while (self.held.items.len > count) {
            const held = self.held.pop().?;
            if (held.opened == 0) continue;
            if (held.kind == .group) {
                const place = try self.placeOf(held.box);
                _ = try self.ask(held.box, .group_end, place, .{ .whole = place });
            }
            for (0..held.opened) |_| try self.to.pop();
        }
    }

    fn addMatrix(self: *Painter, matrix: *const [16]f64) Error!void {
        const m = moved.seenOf(matrix);
        if (m[6] == 0 and m[7] == 0 and m[8] == 1) return self.to.add(.transform, .{ .a = number(m[0]), .b = number(m[3]), .c = number(m[1]), .d = number(m[4]), .e = number(m[2]), .f = number(m[5]) });
        var out: dl.Projection = undefined;
        for (&out.m, m) |*to, n| to.* = number(n);
        return self.to.add(.projection, out);
    }

    /// Of a box in several columns: what is in one of them is seen as far as the piece of the box there goes (CSS Fragmentation 3 5.4, "the box is sliced").
    noinline fn addClipOfPieces(self: *Painter, index: Index, shows: *const scroll_mod.Shows, pieces: []const Rect) Error!void {
        const size = self.tree.sizeOf(index);
        const places = try fragments.placesOf(self.tree, self.frame, index, self.scratch());
        const count = @min(places.len, pieces.len);
        try self.to.beginPath();
        // (How far down the box each begins.)
        var before: f64 = 0;
        for (places[0..count]) |place| {
            // A side that it was cut at is no edge of the box.
            const above = @max(0, shows.edges.top - before);
            const below = @max(0, before + place.height - shows.edges.bottom);
            const clips_down = shows.edges.top != -std.math.inf(f64) or shows.edges.bottom != std.math.inf(f64);
            const left = @max(place.x + shows.edges.left, self.canvas.x - 1);
            const right = @min(place.x + place.width - @min(size.width - shows.edges.right, place.width), self.canvas.x + self.canvas.width + 1);
            const top = if (clips_down) place.y + above else self.canvas.y - 1;
            const bottom = if (clips_down) place.y + place.height - below else self.canvas.y + self.canvas.height + 1;
            before += place.height;
            if (right <= left or bottom <= top) continue;
            const corners = [4][2]f64{ .{ left, top }, .{ right, top }, .{ right, bottom }, .{ left, bottom } };
            for (corners, 0..) |corner, i| if (i == 0) try self.to.moveTo(number(corner[0]), number(corner[1])) else try self.to.lineTo(number(corner[0]), number(corner[1]));
            try self.to.close();
        }
        try self.to.add(.clip_path, .{ .path = try self.to.endPath() });
    }

    fn addClip(self: *Painter, index: Index) Error!void {
        const size = self.tree.sizeOf(index);
        const shows = scroll_mod.shows(self.tree, index, size).?;
        const place = try self.placeOf(index);
        const above, _ = self.tree.captionsOf(index);
        if (self.tree.piecesOf(index)) |pieces| return self.addClipOfPieces(index, &shows, pieces);
        // An axis on which it clips nothing ends where the canvas does.
        const left = @max(place.x + shows.edges.left, self.canvas.x - 1);
        const top = @max(place.y - above + shows.edges.top, self.canvas.y - 1);
        const right = @min(place.x + shows.edges.right, self.canvas.x + self.canvas.width + 1);
        const bottom = @min(place.y - above + shows.edges.bottom, self.canvas.y + self.canvas.height + 1);
        var clip: dl.ClipRect = .{ .shape = .{ .rect = rectOf(.{ .x = left, .y = top, .width = @max(0, right - left), .height = @max(0, bottom - top) }) } };
        if (self.corners.inside(index, shows)) |own| {
            if (!std.mem.allEqual(f64, &own.shapes, 1)) return self.addShapedClip(index, place, &shows.edges);
            for (own.radii, &clip.shape.radii) |radius, *to| to.* = .{ .x = number(radius[0]), .y = number(radius[1]) };
        }
        return self.to.add(.clip_rect, clip);
    }

    /// The same with corners of another shape than round ones (CSS Borders 4 3.9.4: "an element's overflow area is shaped by its inner contour").
    fn addShapedClip(self: *Painter, index: Index, place: Rect, edges: *const scroll_mod.Edges) Error!void {
        const own = self.corners.ofBox(index, place.width, place.height).?;
        var contour: dl.Contour = .{ .outer = .{ .rect = rectOf(place) }, .shapes = own.shapes, .insets = .{ edges.top, place.width - edges.right, place.height - edges.bottom, edges.left } };
        for (own.radii, &contour.outer.radii) |radius, *to| to.* = .{ .x = number(radius[0]), .y = number(radius[1]) };
        try self.to.beginPath();
        try contour.addTo(self.to);
        return self.to.add(.clip_path, .{ .path = try self.to.endPath() });
    }

    /// Box `index` keeps the room of the sign for a picture beside the text that stands in for it (box_tree.zig `signIn`).
    fn sign(self: *Painter, index: Index) Error!void {
        const node = self.tree.get(self.tree.get(index).parent).node;
        if (node.id == 0) return;
        const place = try self.placeOf(index);
        _ = try self.askOf(node, .{ .part = .contents, .box = place, .whole = place, .viewport = self.window() });
    }

    /// A picture in the `content` of a pseudo-element, or its marker's (box_tree.zig `write`).
    fn generatedPicture(self: *Painter, index: Index) Error!void {
        const parent = self.tree.get(index).parent;
        const node = self.tree.get(parent).node;
        if (node.id == 0) return;
        var which: u32 = 0;
        var it = self.tree.children(parent);
        while (it.next()) |child| {
            if (child == index) break;
            if (self.tree.get(child).replaced == .image) which += 1;
        }
        const place = try self.placeOf(index);
        _ = try self.askOf(node, .{ .part = .contents, .box = place, .whole = place, .viewport = self.window(), .picture = which });
    }

    // What stands beside a list item, and in a control.

    /// The marker that stands outside of list item `index`, which has no box (box_tree.zig): on the baseline of the item's first line, up to where that begins.
    fn marker(self: *Painter, index: Index) Error!void {
        const reader = self.reader;
        const ask_marker = reader.source.markerOf orelse return;
        const node = ask_marker(reader.source.context, self.tree.get(index).node);
        if (node.id == 0) return;
        const style = try self.scratch().create(platform.LayoutStyle);
        style.* = .{};
        if (!reader.style(node, style) or style.list_style_position != .outside or style.display.box == .none) return;
        const place = try self.placeOf(index);
        const box = self.tree.get(index);
        const border = box.border();
        const is_turned = style.direction == .rtl;
        // "The marker box is outside the principal block box" (CSS 2 12.5.1): beside its border, in the three browsers.
        const start = if (is_turned) place.x + place.width else place.x;
        const font: text_metrics.Font = .of(style);
        const baseline = try self.firstBaseline(index) orelse place.y + border[0] + box.padding[0] + style_mod.leadingAbove(style_mod.lineHeight(style, font) - font.ascent() - font.descent()) + font.ascent();
        const text = try self.scratch().dupe(u8, reader.text(node));
        if (text.len == 0) {
            const at: Rect = .{ .x = start, .y = baseline - font.ascent(), .height = font.ascent() + font.descent() };
            // (`whole`: its baseline.)
            _ = try self.askOf(node, .{ .part = .marker, .box = at, .whole = .{ .x = start, .y = @round(baseline) }, .viewport = self.window() });
            return;
        }
        var look: platform.TextLook = .{};
        if (reader.source.textLook) |ask_look| if (!ask_look(reader.source.context, node, &look)) return;
        var line: page_text.Drawn = try .written(text, style, if (is_turned) start else start - font.width(text), baseline, self.scratch());
        return self.text.write(&line, &font, style, &look);
    }

    /// The baseline of the first line that is in box `index`; null where it has none.
    fn firstBaseline(self: *Painter, index: Index) Allocator.Error!?f64 {
        const tree = self.tree;
        const asked: page_text.Asked = .{ .tree = tree, .frame = self.frame, .reader = self.reader };
        var at = tree.get(index).first_child;
        while (at != box_tree.none) {
            const box = tree.get(at);
            const is_in_flow = box.out_of_flow == .no;
            if (is_in_flow and box.kind == .text) {
                const lines = try asked.linesOf(at);
                if (lines.len != 0) return lines[0].top + lines[0].baseline;
            } else if (is_in_flow and box.kind == .atomic_inline) {
                const place = try self.placeOf(at);
                return place.y + (box.baselineOrNull() orelse place.height);
            } else if (is_in_flow and box.first_child != box_tree.none) {
                at = box.first_child;
                continue;
            }
            while (tree.get(at).next_sibling == box_tree.none) {
                at = tree.get(at).parent;
                if (at == index or at == box_tree.none) return null;
            }
            at = tree.get(at).next_sibling;
        }
        return null;
    }

    /// The text in a field or a text area, and what a control says beside that.
    fn controlText(self: *Painter, index: Index) Error!void {
        const box = self.tree.get(index);
        const source = &self.reader.source;
        const place = try self.placeOf(index);
        const border = box.border();
        // It is seen in the padding box alone.
        const inside: Rect = .{ .x = place.x + border[3], .y = place.y + border[0], .width = place.width - border[1] - border[3], .height = place.height - border[0] - border[2] };
        if (control_text.isControl(box)) {
            var look: platform.TextLook = .{};
            if (source.textLook) |ask_look| if (!ask_look(source.context, box.node, &look)) return;
            const asked: control_text.Asked = .{ .doc = self.doc, .allocator = self.doc_allocator, .src = source.*, .index = index };
            if (try asked.shown(self.frame, self.scratch())) |shown| {
                const font: text_metrics.Font = .of(shown.style);
                var lines: page_text.Drawn = .{ .text = shown.text, .style = shown.style, .lines = shown.lines };
                try self.to.add(.clip_rect, .{ .shape = .{ .rect = rectOf(inside) } });
                try self.text.write(&lines, &font, shown.style, &look);
                return self.to.pop();
            }
        }
        const ask_label = source.controlLabel orelse return;
        var label: platform.ControlLabel = .{};
        if (!ask_label(source.context, box.node, &label)) return;
        const text = try self.scratch().dupe(u8, label.text.slice());
        const font: text_metrics.Font = .of(box.style);
        const content_height = inside.height - box.padding[0] - box.padding[2];
        const baseline = replaced.baseline(box, content_height) orelse return;
        const is_turned = box.style.direction == .rtl;
        const by: f64 = if (box.replaced == .select and !box.style.appearance_none) replaced.drop_down_start else 0;
        const x = if (is_turned) inside.x + inside.width - box.padding[1] - by - font.width(text) else inside.x + box.padding[3] + by;
        const style = try self.scratch().create(platform.LayoutStyle);
        style.* = box.style.*;
        style.font_italic = style.font_italic or label.is_italic;
        var line: page_text.Drawn = try .written(text, style, x, place.y + baseline, self.scratch());
        try self.to.add(.clip_rect, .{ .shape = .{ .rect = rectOf(inside) } });
        try self.text.write(&line, &font, style, &label.look);
        try self.to.pop();
    }

    // Its letters.

    fn letters(self: *Painter, index: Index) Error!void {
        const box = self.tree.get(index);
        const asked: page_text.Asked = .{ .tree = self.tree, .frame = self.frame, .reader = self.reader };
        const font: text_metrics.Font = .of(box.style);
        var text: page_text.Drawn = try .of(asked, index);
        try self.cutText(index, &text);
        // (Behind that, which asks for the look of the block.)
        var look: platform.TextLook = .{};
        const node = self.whoSays(index);
        if (self.reader.source.textLook) |ask_look| if (!ask_look(self.reader.source.context, node, &look)) return;
        if (look.line_count != 0) try self.linesByOwner(index, &look);
        if (look.part_count != 0) try self.highlighted(&text, &font, look.parts.?[0..look.part_count]);
        return self.text.write(&text, &font, box.style, &look);
    }

    /// Where the lines under, over and through text box `index` are, by the elements that they are of: how far that one's baseline is from the text's, and whether the text is where it begins or ends.
    fn linesByOwner(self: *Painter, index: Index, look: *platform.TextLook) Error!void {
        const tree = self.tree;
        const lines = try self.scratch().dupe(platform.TextLine, look.lines.?[0..look.line_count]);
        look.lines = lines.ptr;
        const around = tree.get(index).parent;
        if (around == box_tree.none) return;
        const own = self.shiftOf(around);
        for (lines) |*line| {
            if (line.owner.id == 0) continue;
            const owner = tree.of(line.owner) orelse {
                line.inset = @splat(0);
                continue;
            };
            const font: text_metrics.Font = .of(tree.get(owner).style);
            line.ascent = font.ascent();
            line.descent = font.descent();
            if (own) |shift| if (self.shiftOf(owner)) |other| {
                line.below = other - shift;
            };
            if (line.inset[0] != 0 and !self.isOutermost(owner, index, .first)) line.inset[0] = 0;
            if (line.inset[1] != 0 and !self.isOutermost(owner, index, .last)) line.inset[1] = 0;
        }
    }

    /// How far the baseline of what is in box `index` is below that of its line; null where that is by the line's edges.
    fn shiftOf(self: *const Painter, index: Index) ?f64 {
        const box = self.tree.get(index);
        if (box.kind != .inline_box) return 0;
        const own = inline_layout.metricsOf(box.style, .of(box.style));
        const place = inline_layout.alignOf(self.tree, index, own.above, own.below);
        return if (place.from == .baseline) place.shift else null;
    }

    /// Whether text box `index` is the first one with letters in `around`, or the last one.
    fn isOutermost(self: *const Painter, around: Index, index: Index, which: enum { first, last }) bool {
        const tree = self.tree;
        var at = index;
        while (at != around) {
            const parent = tree.get(at).parent;
            if (parent == box_tree.none) return false;
            var is_behind = false;
            var it = tree.children(parent);
            while (it.next()) |child| {
                if (child == at) {
                    if (which == .first) break;
                    is_behind = true;
                    continue;
                }
                if (which == .last and !is_behind) continue;
                const box = tree.get(child);
                if (box.inFlow() and box.kind != .line_break and (box.kind != .text or tree.fragmentsOf(box).len != 0)) return false;
            }
            at = parent;
        }
        return true;
    }

    /// The backgrounds of the parts of a text that are highlighted: as high as its letters are, as an inline box's is.
    fn highlighted(self: *Painter, text: *const page_text.Drawn, font: *const text_metrics.Font, parts: []const platform.TextPart) Error!void {
        for (parts) |*part| {
            if (part.background.alpha == 0) continue;
            for (text.lines) |*line| {
                const from, const to = .{ @max(part.from, line.first), @min(part.to, line.last) };
                if (from >= to) continue;
                const edges = text.edgesOn(line, from, to);
                try self.to.add(.fill_rect, .{ .rect = rectOf(.{ .x = edges[0], .y = line.top + line.baseline - font.ascent(), .width = edges[1] - edges[0], .height = font.ascent() + font.descent() }), .paint = .of(part.background) });
            }
        }
    }

    /// Whose style the letters of text box `index` have: a Text's, or the element's or the pseudo-element's that they were generated for.
    fn whoSays(self: *const Painter, index: Index) platform.LayoutNode {
        var at = index;
        while (at != box_tree.none) : (at = self.tree.get(at).parent) if (self.tree.get(at).node.id != 0) return self.tree.get(at).node;
        return .none;
    }

    /// Takes away what of `text` is behind a "…" (page_text.zig `Cuts`).
    fn cutText(self: *Painter, index: Index, text: *page_text.Drawn) Error!void {
        const cuts = &self.cuts;
        if (try cuts.blockOf(index)) |block| {
            const tree = self.tree;
            // (A block without a node is around the lines of the element that it is in.)
            const own = if (tree.get(block).node.id == 0 and tree.get(block).parent != box_tree.none) tree.get(block).parent else block;
            const cuts_off = tree.get(own).style.overflow_x != .visible;
            if (cuts_off or tree.suppressed.count() != 0) {
                var look: platform.TextLook = .{};
                const node = self.whoSays(own);
                if (self.reader.source.textLook) |ask_look| _ = ask_look(self.reader.source.context, node, &look);
                const place = try self.placeOf(block);
                const box = tree.get(block);
                const border = box.border();
                if (cuts_off and look.ends_cut or look.ends_clamped) try cuts.read(block, place.x + border[3] + box.padding[3], place.x + place.width - border[1] - box.padding[1], cuts_off and look.ends_cut, look.ends_clamped);
            }
        }
        cuts.apply(index, text);
    }
};

const number = text_writer.number;
const rectOf = text_writer.rectOf;
