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
const glyphs = @import("glyphs");
const invariant = @import("invariant");
const sorting = @import("sorting");
const box_tree = @import("box_tree.zig");
const control_text = @import("control_text.zig");
const fragments = @import("fragments.zig");
const hit_test = @import("hit_test.zig");
const moved = @import("moved.zig");
const page_text = @import("page_text.zig");
const replaced = @import("replaced.zig");
const scroll_mod = @import("scroll.zig");
const style_mod = @import("style.zig");
const table_borders = @import("table_borders.zig");
const text_metrics = @import("text_metrics.zig");
const Corners = @import("corners.zig").Corners;
const DocumentLayout = @import("root.zig").DocumentLayout;
const Reader = @import("source.zig").Reader;
const TextLine = @import("inline.zig").TextLine;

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
    outlines: std.ArrayList(Outlined) = .empty,
    /// The fonts of the list, by the page's font that they are.
    fonts: std.AutoArrayHashMapUnmanaged(*const platform.LayoutFace, ?*const Font) = .empty,
    /// Those that have the same letters are one, by their masks' key.
    fonts_by_key: std.AutoArrayHashMapUnmanaged(u64, *const Font) = .empty,
    built_in: [glyphs.builtin.count]?Font = @splat(null),
    files: *Files,
    /// Of one line that goes on under some letters, and of one letter.
    gaps: std.ArrayList([2]f64) = .empty,
    outline: glyphs.Outline = .{},
    cuts: page_text.Cuts,
    /// The document's layout, for the text of a control, and who has the memory of that.
    doc: *DocumentLayout,
    doc_allocator: Allocator,

    /// A font of the list: `index`. A page's own is bolder or leans where the style says so and it has no such letters.
    const Font = struct { index: u32, file: glyphs.Font, drawing: Drawing };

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
            try self.outlinesBefore(index);
            try self.one(index);
            // The borders that two cells share are over the backgrounds of both, and under what is in them.
            if (last.get(at)) |table| try self.tableEdges(table);
        }
        try self.outlinesBefore(null);
        try self.close(0);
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
        if (box.style.display.list_item) try self.marker(index);
        if (self.tree.columns.getPtr(index)) |kept| {
            var gaps: std.ArrayList(Rect) = .empty;
            try kept.gaps(self.scratch(), &gaps);
            const place = try self.placeOf(index);
            const border = box.border();
            for (gaps.items) |gap| {
                const at: Rect = .{ .x = place.x + border[3] + box.padding[3] + gap.x, .y = place.y + border[0] + box.padding[0] + gap.y, .height = gap.height };
                _ = try self.askOf(box.node, .{ .part = .column_rule, .box = at, .whole = at, .viewport = self.window() });
            }
        }
        if (box.replaced != .no) {
            try self.decorate(index, .contents);
            if (box.replaced.isControl()) try self.controlText(index);
        }
        const nowhere: Rect = .{};
        if (try self.ask(index, .has_outline, nowhere, .{ .whole = nowhere }) != 0) try self.outlines.append(self.scratch(), .{ .box = index, .layer = self.layerAround(index) });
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
        const pieces = try fragments.placesOf(self.tree, self.frame, index, self.scratch());
        const shown = if (on_lines) self.tree.shownFragments(index).len else pieces.len;
        var length: f64 = 0;
        for (pieces) |piece| length += if (on_lines) piece.width else piece.height;
        // (From right to left the first line's piece is the row's right end: CSS Fragmentation 3 5.4, "in the direction of the containing block".)
        const is_turned = on_lines and box.style.direction == .rtl;
        var before: f64 = 0;
        for (pieces, 0..) |piece, i| {
            // All of them in one row, of which this piece is where it stands.
            if (is_turned) before = length - before - piece.width;
            const whole: Rect = if (on_lines) .{ .x = piece.x - before, .y = piece.y, .width = length, .height = piece.height } else .{ .x = piece.x, .y = piece.y - before, .width = piece.width, .height = length };
            before = if (is_turned) length - before else before + if (on_lines) piece.width else piece.height;
            if (i >= shown) continue;
            const is_first = i == 0;
            const is_last = i + 1 == pieces.len;
            try self.cutOut(index, try self.ask(index, part, piece, .{ .whole = whole, .begins = if (is_turned) is_last else is_first, .ends = if (is_turned) is_first else is_last, .on_lines = on_lines }));
        }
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
                try self.drawLetters(try self.placeLetters(&text, &font, box.style, &.{}), &.{}, .{});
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
            .whole = piece.whole,
            .begins = piece.begins,
            .ends = piece.ends,
            .on_lines = piece.on_lines,
            .gap = piece.gap,
            .has_edges = part == .box and self.hasEdges(index),
            .viewport = self.window(),
        };
        return self.askOf(box.node, what);
    }

    fn askOf(self: *Painter, node: platform.LayoutNode, what: platform.BoxToPaint) Error!u32 {
        const paint = self.reader.source.paint orelse return 0;
        var asked = what;
        const writer: platform.LetterWriter = .{ .context = self, .write = &writeLetters };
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

    fn addClip(self: *Painter, index: Index) Error!void {
        const size = self.tree.sizeOf(index);
        const shows = scroll_mod.shows(self.tree, index, size).?;
        const place = try self.placeOf(index);
        const above, _ = self.tree.captionsOf(index);
        // An axis on which it clips nothing ends where the canvas does.
        const left = @max(place.x + shows.edges.left, self.canvas.x - 1);
        const top = @max(place.y - above + shows.edges.top, self.canvas.y - 1);
        const right = @min(place.x + shows.edges.right, self.canvas.x + self.canvas.width + 1);
        const bottom = @min(place.y - above + shows.edges.bottom, self.canvas.y + self.canvas.height + 1);
        var clip: dl.ClipRect = .{ .shape = .{ .rect = rectOf(.{ .x = left, .y = top, .width = @max(0, right - left), .height = @max(0, bottom - top) }) } };
        if (self.corners.inside(index, shows)) |own| for (own.radii, &clip.shape.radii) |radius, *to| {
            to.* = .{ .x = number(radius[0]), .y = number(radius[1]) };
        };
        return self.to.add(.clip_rect, clip);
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
        const start = if (is_turned) place.x + place.width - border[1] - box.padding[1] else place.x + border[3] + box.padding[3];
        const font: text_metrics.Font = .of(style);
        const baseline = try self.firstBaseline(index) orelse place.y + border[0] + box.padding[0] + style_mod.leadingAbove(style_mod.lineHeight(style, font) - font.ascent() - font.descent()) + font.ascent();
        const text = try self.scratch().dupe(u8, reader.text(node));
        if (text.len == 0) {
            const at: Rect = .{ .x = start, .y = baseline - font.ascent(), .height = font.ascent() + font.descent() };
            _ = try self.askOf(node, .{ .part = .marker, .box = at, .whole = at, .viewport = self.window() });
            return;
        }
        var look: platform.TextLook = .{};
        if (reader.source.textLook) |ask_look| if (!ask_look(reader.source.context, node, &look)) return;
        var line: page_text.Drawn = try .written(text, style, if (is_turned) start else start - font.width(text), baseline, self.scratch());
        return self.write(&line, &font, style, &look);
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
                try self.write(&lines, &font, shown.style, &look);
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
        try self.write(&line, &font, style, &label.look);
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
        return self.write(&text, &font, box.style, &look);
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

    /// `text` with its lines and its shadows, as `look` has it.
    fn write(self: *Painter, text: *page_text.Drawn, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error!void {
        const placed = try self.placeLetters(text, font, style, look);
        try self.linesOf(look, text.lines, placed, font, false);
        if (look.shadows) |shadows| {
            var i = look.shadow_count;
            while (i != 0) {
                i -= 1;
                const shadow = &shadows[i];
                if (shadow.color.alpha == 0) continue;
                const blurs = shadow.blur > 0;
                if (blurs) {
                    const sigma = number(shadow.blur / 2);
                    try self.to.add(.layer, .{ .bounds = everywhere, .filters = try self.to.filtersOf(&.{.{ .kind = .blur, .numbers = .{ sigma, sigma } ++ @as([18]f32, @splat(0)) }}) });
                }
                try self.drawLetters(placed, &.{ .fill = .of(shadow.color) }, .{ .x = shadow.x, .y = shadow.y });
                if (blurs) try self.to.pop();
            }
        }
        if (look.color.alpha != 0 or look.stroke > 0) try self.drawLetters(placed, &inkOf(look), .{});
        if (look.emphasis != 0 and look.emphasis_color.alpha != 0) try self.emphasize(placed, font, style, look);
        // CSS Text Decoration 3 2.1: "line-through ... drawn over text", and the others below it.
        try self.linesOf(look, text.lines, placed, font, true);
    }

    /// CSS Text Decoration 4 3: a mark over each letter, or under it, in the middle and outside of what the font takes of the line: half as large as the letter is.
    ///
    /// APPROXIMATION: a line whose height leaves no room for them is not higher for them (3.4 has it grow, "as ruby annotations").
    fn emphasize(self: *Painter, placed: []const Placed, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error!void {
        const mark: u21 = @intCast(@min(look.emphasis, 0x10FFFF));
        var bytes: [4]u8 = undefined;
        const shown = bytes[0 .. std.unicode.utf8Encode(mark, &bytes) catch return];
        var half = font.*;
        half.size /= 2;
        half.letter_spacing = 0;
        half.word_spacing = 0;
        const row = [1]page_text.Drawn.Letter{.{ .character = mark, .x = 0, .y = 0, .shown = shown, .begins_line = false }};
        var one_mark: std.ArrayList(Placed) = .empty;
        try self.placeRow(&row, 0, &half, style, look, &one_mark);
        if (one_mark.items.len == 0) return;
        const wide = half.width(shown);
        const down = if (look.emphasis_under) font.descent() + half.ascent() else -font.ascent() - half.descent();
        const ink: Ink = .{ .fill = .of(look.emphasis_color) };
        var run: Run = .{ .painter = self, .ink = &ink };
        for (placed) |*letter| {
            if (isPunctuation(letter.character)) continue;
            const own = if (letter.font) |of_it| of_it.file.advanceOf(letter.id) * letter.size else letter.size;
            for (one_mark.items) |*each| {
                var here = each.*;
                here.line = letter.line;
                // (It is no character of the text.)
                here.shown = "";
                try run.addPlaced(&here, .{ .x = letter.x + (own - wide) / 2, .y = letter.y + down });
            }
        }
        try run.end();
    }

    /// Those that have no mark: "punctuation characters", but signs that are read as words.
    fn isPunctuation(character: u21) bool {
        return switch (character) {
            '!', '"', '\'', '(', ')', '*', ',', '-', '.', '/', ':', ';', '?', '[', '\\', ']', '_', '{', '}', 0xA1, 0xAB, 0xB7, 0xBB, 0xBF => true,
            0x2010...0x2027, 0x2030...0x205E, 0x3001...0x3003, 0x3008...0x3011, 0x3014...0x301F, 0xFF01, 0xFF08, 0xFF09, 0xFF0C, 0xFF0E, 0xFF1A, 0xFF1B, 0xFF1F => true,
            else => false,
        };
    }

    /// Where a group's contents are: anywhere.
    const everywhere: dl.Rect = .of(-1e6, -1e6, 2e6, 2e6);

    /// A letter where it stands.
    const Placed = struct {
        /// Null for one of Ahem's, which are squares.
        font: ?*const Font,
        drawing: Drawing = .{ .index = 0 },
        id: u16 = 0,
        size: f64,
        x: f64,
        y: f64,
        character: u21,
        shown: []const u8,
        /// Of the text's lines.
        line: usize,
    };

    /// Every letter of the text that somebody has one for.
    fn placeLetters(self: *Painter, text: *page_text.Drawn, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error![]const Placed {
        var all: std.ArrayList(Placed) = .empty;
        var row: std.ArrayList(page_text.Drawn.Letter) = .empty;
        var line: usize = 0;
        while (true) {
            const letter = text.next();
            if (letter == null or letter.?.begins_line) {
                try self.placeRow(row.items, line, font, style, look, &all);
                row.clearRetainingCapacity();
                line = text.line;
            }
            try row.append(self.scratch(), letter orelse return all.items);
        }
    }

    /// The letters of a line, which stand in it as the text has them. Several that a page's font has one for are one (page_fonts.zig `unitsOfWord`, `ofOne`).
    fn placeRow(self: *Painter, row: []const page_text.Drawn.Letter, line: usize, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook, all: *std.ArrayList(Placed)) Error!void {
        // Of the letter that marks stand on, with those that do already.
        var base: ?[4]f64 = null;
        var i: usize = 0;
        while (i < row.len) {
            const first = &row[i];
            i += 1;
            const owner: Owner = .of(font.face, first.character);
            if (owner == .installed and owner.installed.square) {
                try all.append(self.scratch(), .{ .font = null, .size = font.size, .x = first.x, .y = first.y, .character = first.character, .shown = first.shown, .line = line });
                continue;
            }
            const its, var glyph = try self.glyphOf(owner, style, look, first.character) orelse continue;
            var x = first.x;
            var shown = first.shown;
            if (owner == .page) if (joinedOf(owner.page, its, row[i - 1 ..], font.face, glyph)) |joined| {
                glyph = joined.glyph;
                // (Where the line runs to the left, the last one is where they begin.)
                for (row[i..][0 .. joined.count - 1]) |*other| {
                    x = @min(x, other.x);
                    shown.len += other.shown.len;
                }
                i += joined.count - 1;
            };
            const scale: f64 = if (owner == .page) owner.page.scale else 1;
            var placed: Placed = .{ .font = its.font, .drawing = its.drawing, .id = glyph, .size = font.size * scale, .x = x, .y = first.y, .character = first.character, .shown = shown, .line = line };
            const stands: Stands = .of(first.character);
            if (stands == .no) {
                base = null;
            } else if (all.items.len != 0 and i > 1 and row[i - 2].shown.ptr + row[i - 2].shown.len == first.shown.ptr) {
                if (base == null) {
                    const letter = &all.items[all.items.len - 1];
                    // (An "i" gives up its dot for what stands over it, and a "j".)
                    const plain: u21 = switch (letter.character) {
                        'i' => 0x131,
                        'j' => 0x237,
                        else => 0,
                    };
                    if (plain != 0 and stands == .above) if (letter.font) |of_it| {
                        const dotless = of_it.file.glyphOf(plain);
                        if (dotless != 0) letter.id = dotless;
                    };
                    base = try self.boxOf(letter);
                }
                if (base) |*box| try self.standOn(box, &placed, stands);
            }
            try all.append(self.scratch(), placed);
        }
    }

    /// Where a mark stands that is a character of its own, "e" and U+0301 for "é" (Unicode's combining classes 230, 220 and 202, and those that go through).
    const Stands = enum {
        no,
        above,
        below,
        /// In the middle, as high as its font has it.
        through,

        fn of(character: u21) Stands {
            return switch (character) {
                0x300...0x314, 0x33D...0x344, 0x346, 0x34A...0x34C, 0x350...0x352, 0x357, 0x35B, 0x363...0x36F, 0x1AB0...0x1AB4, 0x1DC0...0x1DC1, 0x20D0...0x20D1, 0x20D6...0x20D7 => .above,
                0x316...0x319, 0x31C...0x320, 0x323...0x326, 0x329...0x333, 0x339...0x33C, 0x347...0x349, 0x34D...0x34E, 0x353...0x356 => .below,
                0x327, 0x328, 0x334...0x338, 0x591...0x5C7 => .through,
                // (Those of the other scripts have a place of their own beside each letter, which only the font knows: they are where it draws them by themselves.)
                else => .no,
            };
        }
    };

    /// What a letter covers: its left, upper, right and lower edge; null for one with nothing to see.
    fn boxOf(self: *Painter, letter: *const Placed) Error!?[4]f64 {
        const font = letter.font orelse return null;
        self.outline.clear();
        try font.file.outline(self.scratch(), letter.id, number(letter.size), .{ .slant = letter.drawing.slant }, &self.outline);
        const box = self.outline.bounds() orelse return null;
        return .{ letter.x + box.least.x, letter.y + box.least.y, letter.x + box.most.x, letter.y + box.most.y };
    }

    /// Puts `mark` over or under the middle of what is in `base`, which it is a part of then: for a font that says nothing of it, as HarfBuzz does it
    /// (hb-ot-shape-fallback.cc `position_mark`, read for the rule: a sixteenth of an em between the two, and one that has more stays where it is).
    ///
    /// APPROXIMATION: what a font says itself (`GPOS`, `mark`) is not read.
    fn standOn(self: *Painter, base: *[4]f64, mark: *Placed, stands: Stands) Error!void {
        const own = try self.boxOf(mark) orelse return;
        const across = (base[0] + base[2] - own[0] - own[2]) / 2;
        const gap = mark.size / 16;
        const down = switch (stands) {
            .above => @min(0, base[1] - gap - own[3]),
            .below => @max(0, base[3] + gap - own[1]),
            else => 0,
        };
        mark.x += across;
        mark.y += down;
        base.* = .{ base[0], @min(base[1], own[1] + down), base[2], @max(base[3], own[3] + down) };
    }

    /// The one glyph that `face` has for the first letters of `row` together, whose first one's is `glyph`.
    fn joinedOf(face: *const platform.LayoutFace, its: Glyph, row: []const page_text.Drawn.Letter, own: *const text_metrics.Face, glyph: u16) ?glyphs.Ligature {
        if (!face.ligatures and !face.advances.ligatures.are_required or row.len < 2) return null;
        const file = &its.font.file;
        if (!file.ligatures.mayBegin(glyph)) return null;
        var ids: [platform.FontLigatures.most_letters]u16 = undefined;
        ids[0] = glyph;
        var count: usize = 1;
        for (row[1..], row[0 .. row.len - 1]) |*letter, *before| {
            if (count == ids.len) break;
            // (A space between them, which nobody draws, or another font.)
            if (letter.shown.ptr != before.shown.ptr + before.shown.len) break;
            const owner: Owner = .of(own, letter.character);
            if (owner != .page or owner.page != face) break;
            ids[count] = file.glyphOf(letter.character);
            count += 1;
        }
        return file.ligatureOf(ids[0..count]);
    }

    fn drawLetters(self: *Painter, placed: []const Placed, ink: *const Ink, by: platform.Point) Error!void {
        var run: Run = .{ .painter = self, .ink = ink };
        for (placed) |*letter| try run.addPlaced(letter, by);
        try run.end();
    }

    /// The lines under, over and through the text, on each line of it from its beginning to its end.
    fn linesOf(self: *Painter, look: *const platform.TextLook, rows: []const TextLine, placed: []const Placed, font: *const text_metrics.Font, through: bool) Error!void {
        const all = look.lines orelse return;
        for (all[0..look.line_count]) |*line| {
            if ((line.where == .through) != through or line.color.alpha == 0) continue;
            // 2.4: "auto: the user agent chooses an appropriate thickness". A tenth of the letters' size is Blink's (`TextDecorationInfo::ComputeThickness`) and WebKit's
            // (`computeUnderlineOffset`, a sixteenth more or less); Gecko asks the font, which says much the same for most.
            const thick = @max(1, if (std.math.isNan(line.thickness)) @floor(@max(1, line.font_size / 10) + 0.25) else line.thickness);
            var behind: usize = 0;
            for (rows, 0..) |*row, i| {
                while (behind < placed.len and placed[behind].line < i) behind += 1;
                const from = row.left;
                const until = row.right;
                if (until <= from) continue;
                const top = @round(switch (line.where) {
                    // As far below the baseline as half of it is thick, and a pixel at least.
                    .under => (row.top + row.baseline) + if (std.math.isNan(line.offset)) @max(1, @ceil(thick / 2)) else line.offset,
                    .over => (row.top + row.baseline) - font.ascent() - if (line.style == .double) thick else 0,
                    .through => (row.top + row.baseline) - font.ascent() / 3 - thick / 2,
                    _ => continue,
                });
                // CSS Text Decoration 4 2.8 `text-decoration-skip-ink`: a gap on each side of a letter as wide as the line is thick (Blink's and WebKit's; Gecko has a pixel at least).
                self.gaps.clearRetainingCapacity();
                if (!through and look.gaps != .none) {
                    const high = switch (line.style) {
                        .double => 3 * thick,
                        .wavy => 4 * thick,
                        else => thick,
                    };
                    for (placed[behind..]) |*letter| {
                        if (letter.line != i) break;
                        if (look.gaps == .letters and isIdeograph(letter.character)) continue;
                        const gap = try self.crossing(letter, top, top + high) orelse continue;
                        try self.gaps.append(self.scratch(), .{ gap[0] - thick, gap[1] + thick });
                    }
                }
                try self.drawBetween(line, from, until, top, thick);
            }
        }
    }

    /// Those of the scripts whose letters fill their squares: a line under them goes through nearly all.
    fn isIdeograph(character: u21) bool {
        return switch (character) {
            0x2E80...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF => true,
            else => false,
        };
    }

    /// From where to where the outline of a letter is between `top` and `bottom`; null where it is not.
    fn crossing(self: *Painter, letter: *const Placed, top: f64, bottom: f64) Error!?[2]f64 {
        const font = letter.font orelse return if (letter.y + 0.2 * letter.size > top and letter.y - 0.8 * letter.size < bottom) .{ letter.x, letter.x + letter.size } else null;
        self.outline.clear();
        try font.file.outline(self.scratch(), letter.id, number(letter.size), .{ .slant = letter.drawing.slant, .embolden = letter.drawing.embolden }, &self.outline);
        const between = self.outline.between(number(top - @round(letter.y)), number(bottom - @round(letter.y))) orelse return null;
        return .{ letter.x + between[0], letter.x + between[1] };
    }

    /// `line` without its gaps.
    fn drawBetween(self: *Painter, line: *const platform.TextLine, from: f64, until: f64, top: f64, thick: f64) Error!void {
        const gaps = self.gaps.items;
        if (gaps.len == 0) return self.draw(line, from, until, top, thick);
        sorting.unstable([2]f64, gaps, {}, struct {
            fn before(_: void, a: [2]f64, b: [2]f64) bool {
                return a[0] < b[0];
            }
        }.before);
        // One of dots, dashes or waves goes on behind a gap as if there were none.
        const is_even = switch (line.style) {
            .dotted, .dashed, .wavy => false,
            else => true,
        };
        if (!is_even) try self.to.beginPath();
        var any = false;
        var x = from;
        for (0..gaps.len + 1) |i| {
            const stop = if (i == gaps.len) until else @min(until, gaps[i][0]);
            defer if (i < gaps.len) {
                x = @max(x, gaps[i][1]);
            };
            // (Less than a dot between two letters is none.)
            if (stop - x < @min(1, thick)) continue;
            any = true;
            if (is_even) {
                try self.draw(line, x, stop, top, thick);
                continue;
            }
            const high = 6 * thick;
            try self.to.moveTo(number(x), number(top - high));
            for ([3][2]f64{ .{ stop, top - high }, .{ stop, top + high }, .{ x, top + high } }) |corner| try self.to.lineTo(number(corner[0]), number(corner[1]));
            try self.to.close();
        }
        if (is_even) return;
        const path = try self.to.endPath();
        if (!any) return;
        try self.to.add(.clip_path, .{ .path = path });
        try self.draw(line, from, until, top, thick);
        try self.to.pop();
    }

    fn draw(self: *Painter, like: *const platform.TextLine, from: f64, until: f64, top: f64, thick: f64) Error!void {
        const to = self.to;
        const paint: dl.Paint = .of(like.color);
        switch (like.style) {
            .double => for ([2]f64{ top, top + 2 * thick }) |y| try to.add(.fill_rect, .{ .rect = rectOf(.{ .x = from, .y = y, .width = until - from, .height = thick }), .paint = paint }),
            .dotted, .dashed => {
                const is_dotted = like.style == .dotted;
                try to.beginPath();
                try to.moveTo(number(from + if (is_dotted) thick / 2 else 0), number(top + thick / 2));
                try to.lineTo(number(until), number(top + thick / 2));
                try to.add(.stroke_path, .{
                    .path = try to.endPath(),
                    .paint = paint,
                    .width = number(thick),
                    .cap = if (is_dotted) .round else .butt,
                    .dashes = try to.numbersOf(if (is_dotted) &.{ 0, number(2 * thick) } else &.{ number(3 * thick), number(2 * thick) }),
                });
            },
            .wavy => {
                // A wave is as long as six lines are thick, and as high as three: so it is in Chrome 160. (Of 20 px letters: 6 px; Firefox 162 has 3, Safari 27.3 4, whose waves are
                // hard to tell from a line at a glance.)
                const step = 3 * thick;
                const high = 1.1 * thick;
                const middle = top + high + thick / 2;
                try to.beginPath();
                try to.moveTo(number(from), number(middle));
                var x = from;
                var up = false;
                while (x < until) : (up = !up) {
                    const y = middle + if (up) -2 * high else 2 * high;
                    try to.quadTo(.{ .x = number(x + step / 2), .y = number(y) }, .{ .x = number(x + step), .y = number(middle) });
                    x += step;
                }
                const path = try to.endPath();
                try to.add(.clip_rect, .{ .shape = .{ .rect = rectOf(.{ .x = from, .y = top - 4 * thick, .width = until - from, .height = 12 * thick }) }, .edges = .exact });
                try to.add(.stroke_path, .{ .path = path, .paint = paint, .width = number(thick) });
                try to.pop();
            },
            else => try to.add(.fill_rect, .{ .rect = rectOf(.{ .x = from, .y = top, .width = until - from, .height = thick }), .paint = paint }),
        }
    }

    /// In which font a character is shown that is measured in `face`: one of the page's, or a built-in face of text_metrics.zig.
    const Owner = union(enum) {
        page: *const platform.LayoutFace,
        installed: *const text_metrics.Face,

        fn of(face: *const text_metrics.Face, character: u21) Owner {
            const fonts = face.page orelse return .{ .installed = face };
            return switch (fonts.fontOf(character)) {
                .page => |own| .{ .page = own },
                .installed => |installed| .{ .installed = installed },
            };
        }
    };

    const Glyph = struct { font: *const Font, drawing: Drawing };

    /// The letter for `character`; null where nobody has one to draw.
    fn glyphOf(self: *Painter, owner: Owner, style: *const platform.LayoutStyle, look: *const platform.TextLook, character: u21) Error!?struct { Glyph, u16 } {
        switch (owner) {
            .page => |face| {
                const its = try self.pageFont(face) orelse return null;
                var drawing = its.drawing;
                if (!look.may_embolden) drawing.embolden = 0;
                if (!look.may_lean) drawing.slant = 0;
                return .{ .{ .font = its, .drawing = drawing }, its.file.glyphOf(character) };
            },
            .installed => |face| {
                var drawing = BuiltIn.of(face, style);
                if (!look.may_embolden) drawing.embolden = 0;
                if (!look.may_lean) drawing.slant = 0;
                // (Those of the first one that has it: the layout has its width from the same two then.)
                for ([3]glyphs.builtin.Face{ drawing.face, .dejavu_sans, .serif }) |one_of_them| {
                    const its = try self.builtInFont(one_of_them);
                    const glyph = its.file.glyphOf(character);
                    if (glyph != 0) return .{ .{ .font = its, .drawing = .{ .index = its.index, .slant = drawing.slant, .embolden = drawing.embolden } }, glyph };
                }
                // The frame that a font has for what it has not, so that somebody sees that there is a letter: all three browsers have one.
                const its = try self.builtInFont(.dejavu_sans);
                return .{ .{ .font = its, .drawing = .{ .index = its.index } }, 0 };
            },
        }
    }

    /// A font of the list, and what is done to its letters.
    const Drawing = struct { index: u32, slant: f32 = 0, embolden: f32 = 0 };

    /// Which built-in font has the letters of a face that the layout measures in.
    const BuiltIn = struct {
        face: glyphs.builtin.Face,
        slant: f32 = 0,
        embolden: f32 = 0,

        fn of(face: *const text_metrics.Face, style: *const platform.LayoutStyle) BuiltIn {
            const own: glyphs.builtin.Face = for (installed) |pair| {
                if (pair[0] == face) break pair[1];
            } else .serif;
            // 14 degrees (CSS Fonts 4 2.4: "a default oblique angle").
            const lean = 0.25;
            // (The two for code have no bold ones here, and neither they nor DejaVu's have any that lean.)
            const leans = switch (own) {
                .serif_italic, .serif_bold_italic, .sans_italic, .sans_bold_italic => true,
                else => false,
            };
            return .{
                .face = own,
                .slant = if (style.font_italic and !leans) lean else 0,
                .embolden = if (text_metrics.Cut.isBold(style.font_weight) and (own == .mono or own == .dejavu_sans_mono)) bolder else 0,
            };
        }

        /// How much wider a letter is made on each side, in em: Skia's outline is a 24th of it wider in all at the size of a text.
        const bolder = 1.0 / 48.0;

        const installed = [_]struct { *const text_metrics.Face, glyphs.builtin.Face }{
            .{ &text_metrics.liberation_serif, .serif },
            .{ &text_metrics.liberation_serif_bold, .serif_bold },
            .{ &text_metrics.liberation_serif_italic, .serif_italic },
            .{ &text_metrics.liberation_serif_bold_italic, .serif_bold_italic },
            .{ &text_metrics.liberation_sans, .sans },
            .{ &text_metrics.liberation_sans_bold, .sans_bold },
            .{ &text_metrics.liberation_sans_italic, .sans_italic },
            .{ &text_metrics.liberation_sans_bold_italic, .sans_bold_italic },
            .{ &text_metrics.liberation_mono, .mono },
            .{ &text_metrics.dejavu_serif, .dejavu_serif },
            .{ &text_metrics.dejavu_serif_bold, .dejavu_serif_bold },
            .{ &text_metrics.dejavu_sans, .dejavu_sans },
            .{ &text_metrics.dejavu_sans_bold, .dejavu_sans_bold },
            .{ &text_metrics.dejavu_sans_mono, .dejavu_sans_mono },
        };
    };

    fn builtInFont(self: *Painter, face: glyphs.builtin.Face) Error!*const Font {
        const own = &self.built_in[@backingInt(face)];
        if (own.*) |*font| return font;
        const data = try self.files.of(face);
        const file = glyphs.Font.open(self.scratch(), data, 0, &.{}) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // (They are Crane's own.)
            error.BadFont => invariant.fail(@src(), "a built-in font does not open"),
        };
        const index = try self.to.font(.{ .data = data, .key = 1 + @as(u64, @backingInt(face)) }, &.{});
        own.* = .{ .index = index, .file = file, .drawing = .{ .index = index } };
        return &own.*.?;
    }

    /// The page's font as the list has it, which it has once for each place on its axes; null for one whose letters nobody can draw.
    fn pageFont(self: *Painter, face: *const platform.LayoutFace) Error!?*const Font {
        const entry = try self.fonts.getOrPut(self.scratch(), face);
        if (entry.found_existing) return entry.value_ptr.*;
        entry.value_ptr.* = null;
        const ask_file = self.reader.source.fontFile orelse return null;
        var file: platform.FontFile = .{ .data = "" };
        if (!ask_file(self.reader.source.context, face.font, &file)) return null;
        const axes = try self.axesOf(&face.axes);
        const own = glyphs.Font.open(self.scratch(), file.data, file.face, axes) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadFont => return null,
        };
        const is_moved = !own.place.isOwn();
        const key = if (is_moved) std.hash.Wyhash.hash(file.key, std.mem.sliceAsBytes(own.place.at[0..own.place.count])) | 1 << 63 else file.key;
        // (The axis has made them so where the font has it.)
        const drawing: Drawing = .{
            .index = undefined,
            .embolden = if (face.wants_bold and !(face.axes.weight >= 600 and own.hasAxis("wght"))) BuiltIn.bolder else 0,
            .slant = if (face.wants_lean != 0 and !own.hasAxis("slnt") and !own.hasAxis("ital")) number(@tan(std.math.degreesToRadians(face.wants_lean))) else 0,
        };
        const font = try self.scratch().create(Font);
        font.* = .{ .index = 0, .file = own, .drawing = drawing };
        const same = try self.fonts_by_key.getOrPut(self.scratch(), key);
        if (same.found_existing) font.index = same.value_ptr.*.index else {
            same.value_ptr.* = font;
            font.index = try self.to.font(.{ .data = file.data, .face = file.face, .key = key }, if (is_moved) axes else &.{});
        }
        font.drawing.index = font.index;
        self.fonts.getPtr(face).?.* = font;
        return font;
    }

    /// The settings by the axes' names, as kit/sfnt/variation.zig `placeOf` has them.
    fn axesOf(self: *const Painter, axes: *const platform.FontAxes) Error![]const dl.Axis {
        var all: std.ArrayList(dl.Axis) = .empty;
        try all.appendSlice(self.scratch(), &.{
            .{ .tag = "wght".*, .value = axes.weight },
            .{ .tag = "wdth".*, .value = axes.width },
            .{ .tag = "slnt".*, .value = -axes.slant },
            .{ .tag = "ital".*, .value = if (axes.italic) 1 else 0 },
        });
        if (axes.size) |size| try all.append(self.scratch(), .{ .tag = "opsz".*, .value = size });
        for (axes.settings) |setting| try all.append(self.scratch(), .{ .tag = std.mem.toBytes(std.mem.nativeToBig(u32, setting.tag)), .value = setting.value });
        return all.items;
    }

    /// `platform.LetterWriter`, for a drawing in the page.
    fn writeLetters(context: *anyopaque, style: *const platform.LayoutStyle, all: [*]const platform.LetterWriter.PlacedLetter, count: u32, ink: *const Ink) callconv(.c) bool {
        const self: *Painter = @ptrCast(@alignCast(context));
        self.writeEach(style, all[0..count], ink) catch return false;
        return true;
    }

    fn writeEach(self: *Painter, style: *const platform.LayoutStyle, all: []const platform.LetterWriter.PlacedLetter, ink: *const Ink) Error!void {
        const font: text_metrics.Font = .of(style);
        var run: Run = .{ .painter = self, .ink = ink };
        for (all) |*letter| {
            const shown = letter.text.slice();
            const turns = letter.turn != 0;
            if (turns) {
                try run.end();
                try self.to.add(.transform, turnedAt(letter));
            }
            const x = if (turns) 0 else letter.x;
            const y = if (turns) 0 else letter.y;
            var at: usize = 0;
            var width: f64 = 0;
            while (at < shown.len) {
                const from = at;
                const character = text_metrics.decoded(shown, &at);
                // (A mark stands where the letter before it ends.)
                const row = [1]page_text.Drawn.Letter{.{ .character = character, .x = x + width, .y = y, .shown = shown[from..at], .begins_line = false }};
                width += font.width(shown[from..at]);
                var placed: std.ArrayList(Placed) = .empty;
                try self.placeRow(&row, 0, &font, style, &.{}, &placed);
                for (placed.items) |*one_of_them| try run.addPlaced(one_of_them, .{});
            }
            if (turns) {
                try run.end();
                try self.to.pop();
            }
        }
        try run.end();
    }

    fn turnedAt(letter: *const platform.LetterWriter.PlacedLetter) dl.Matrix {
        const way = std.math.degreesToRadians(letter.turn);
        const c = number(@cos(way));
        const s = number(@sin(way));
        return .{ .a = c, .b = s, .c = -s, .d = c, .e = number(letter.x), .f = number(letter.y) };
    }

    const Ink = platform.LetterWriter.Ink;

    fn inkOf(look: *const platform.TextLook) Ink {
        return .{ .fill = .of(look.color), .stroke_width = look.stroke, .stroke = .of(look.stroke_color) };
    }

    /// Letters beside one another that are one command: of one font, on one line.
    const Run = struct {
        painter: *Painter,
        ink: *const Ink,
        size: f64 = 0,
        line: usize = 0,
        font: Drawing = .{ .index = 0 },
        letters: std.ArrayList(dl.Builder.Glyph) = .empty,
        text: std.ArrayList(u8) = .empty,

        fn addPlaced(self: *Run, letter: *const Placed, by: platform.Point) Error!void {
            const x = letter.x + by.x;
            const y = letter.y + by.y;
            if (letter.font != null) return self.add(letter, .{ .id = letter.id, .x = number(x), .y = number(y) });
            try self.end();
            if (self.ink.fill.color.alpha == 0) return;
            try self.painter.to.add(.fill_rect, .{ .rect = rectOf(.{ .x = x, .y = y - 0.8 * letter.size, .width = letter.size, .height = letter.size }), .paint = self.ink.fill });
        }

        fn add(self: *Run, letter: *const Placed, glyph: dl.Builder.Glyph) Error!void {
            if (self.letters.items.len != 0 and (!std.meta.eql(letter.drawing, self.font) or letter.size != self.size or letter.line != self.line)) try self.end();
            self.font = letter.drawing;
            self.size = letter.size;
            self.line = letter.line;
            var own = glyph;
            own.text = @intCast(self.text.items.len);
            try self.letters.append(self.painter.scratch(), own);
            try self.text.appendSlice(self.painter.scratch(), letter.shown);
        }

        fn end(self: *Run) Error!void {
            defer {
                self.letters.clearRetainingCapacity();
                self.text.clearRetainingCapacity();
            }
            if (self.letters.items.len == 0) return;
            const to = self.painter.to;
            const run: dl.GlyphRun = .{
                .font = self.font.index,
                .slant = self.font.slant,
                .embolden = self.font.embolden,
                .size = number(self.size),
                .glyphs = try to.glyphsOf(self.letters.items),
                .text = try to.textOf(self.text.items),
                .paint = self.ink.fill,
            };
            var edge = run;
            edge.outline = number(self.ink.stroke_width);
            edge.paint = self.ink.stroke;
            const has_edge = edge.outline > 0 and edge.paint.color.alpha != 0;
            if (has_edge and self.ink.stroke_first) try to.add(.glyphs, edge);
            if (run.paint.color.alpha != 0) try to.add(.glyphs, run);
            if (has_edge and !self.ink.stroke_first) try to.add(.glyphs, edge);
        }
    };
};

/// The built-in fonts as they are drawn from, each unpacked when it is asked for first: a Browser's, for as long as it is there (a list has slices of them).
pub const Files = struct {
    allocator: Allocator,
    each: [glyphs.builtin.count]?[]const u8 = @splat(null),

    pub fn deinit(self: *Files) void {
        for (self.each) |file| if (file) |data| self.allocator.free(data);
    }

    fn of(self: *Files, face: glyphs.builtin.Face) Allocator.Error![]const u8 {
        const own = &self.each[@backingInt(face)];
        if (own.* == null) own.* = try glyphs.builtin.data(self.allocator, face);
        return own.*.?;
    }
};

/// A number that a list may have: none that is infinite.
fn number(n: f64) f32 {
    return @floatCast(std.math.clamp(if (std.math.isNan(n)) 0 else n, -1e9, 1e9));
}

fn rectOf(rect: Rect) dl.Rect {
    return .of(number(rect.x), number(rect.y), number(@max(0, rect.width)), number(@max(0, rect.height)));
}
