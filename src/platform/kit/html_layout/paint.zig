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
const markers = @import("markers.zig");
const math = @import("math.zig");
const moved = @import("moved.zig");
const page_text = @import("page_text.zig");
const replaced = @import("replaced.zig");
const scratch_arena = @import("scratch_arena.zig");
const scroll_mod = @import("scroll.zig");
const style_mod = @import("style.zig");
const table_borders = @import("table_borders.zig");
const text_metrics = @import("text_metrics.zig");
const text_writer = @import("text_writer.zig");
const corners_mod = @import("corners.zig");
const Corners = corners_mod.Corners;
const DocumentLayout = @import("root.zig").DocumentLayout;
const Turn = @import("turn.zig").Turn;
const Reader = @import("source.zig").Reader;
const sheets_mod = @import("sheets.zig");

const dl = platform.display_list;
const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Index = box_tree.Index;
const joining = @import("glyphs").joining;
const Rect = platform.Rect;
const Tree = box_tree.Tree;
const Error = error{ OutOfMemory, TooLarge };

pub const Painter = struct {
    tree: *Tree,
    frame: fragments.Frame,
    /// What it reads is in `brief`.
    reader: Reader,
    /// What is made for the box that is painted now, and let go of where a page may have many more of them than boxes: with each time that a box is painted on paper (`onSheets`, `eachOf`).
    brief: *scratch_arena.Arena,
    /// What the painter knows from one box to the next, until the page is painted.
    kept: Allocator,
    to: *dl.Builder,
    /// All of the page that the picture may show, in the viewport's coordinates.
    canvas: Rect,
    /// What is seen of the page, where that is known: a box that has nothing in it is left out (`isUnseen`). Null: everything may be.
    seen: ?Rect = null,
    /// How far from itself each box is seen that was asked for that, with what is around it; less than nothing for any other.
    reaches: []f64 = &.{},
    /// The box of the element whose own picture this is, and of no other (`Layout.elementList`); `none` for the page's.
    alone: Index = box_tree.none,
    corners: Corners,
    /// What the commands that come are under now, the outermost first.
    held: std.ArrayList(Held) = .empty,
    /// Those that are to be painted yet (`outlinesBefore`), the ones of the innermost layer last.
    /// The blocks whose contents are not painted yet (`replacedBefore`).
    replaced_blocks: std.ArrayList(Outlined) = .empty,
    /// The markers beside list items, and the signs and bars of formulas, that are not painted yet (`markersBefore`), by the flow that they are in, those of the innermost one last.
    markers: std.ArrayList(Markers) = .empty,
    /// Of each box how many stand before it in the tree, once a marker waits.
    places_in_tree: []const u32 = &.{},
    outlines: std.ArrayList(Outlined) = .empty,
    /// The blocks whose ::first-line is painted.
    // tombstones: it lives for one painting.
    first_lines_done: std.AutoHashMapUnmanaged(Index, void) = .empty,
    /// The inline boxes with blocks in them, and up to which of these each is painted: what comes behind a block is over what is in that, as the box around it would be if it were parted there
    /// (CSS 2 9.2.1.1, E.2). `layer`: what they are in.
    parted: std.ArrayList(Parted) = .empty,
    last_within: std.AutoHashMapUnmanaged(Index, usize) = .empty,
    /// The stacking contexts with something in them that has a `mix-blend-mode`, by their boxes.
    isolated: std.AutoHashMapUnmanaged(Index, void) = .empty,
    /// Writes the letters, on the same list.
    text: text_writer.Writer,
    cuts: page_text.Cuts,
    /// Which of them is painted now, of what is painted more than once (sheets.zig `Copies`).
    copy: ?sheets_mod.Copies.One = null,
    /// On paper: those of all tables (`OnSheets`).
    strips: StripsOfTables = .empty,
    /// Which sheets of paper are painted now (`someSheets`), and all that is nearer to them than to any other. Null: it is no paper.
    some: ?struct { first: u32, end: u32, area: Rect, of_copies: CopiesOnSheets, gap: f64 } = null,
    /// Of one of several columns: what is seen of the page then, before the matrix (`areaOfPiece`).
    copy_area: Rect = .{},
    /// The letters that come cut out what is under them (`cutOut`): all are in one ink, those at the end of a line that is cut off too.
    is_mask: bool = false,
    /// Where the page's caret stands, until it is painted. (None on paper.)
    caret: ?platform.TextCaret = null,
    /// The document's layout, for the text of a control, and who has the memory of that.
    doc: *DocumentLayout,
    doc_allocator: Allocator,

    /// Of the inline boxes and the texts that come only what is on this line is painted (`byRows`).
    row: ?Row = null,

    /// What is painted again now, how far from itself, and what is around it.
    again: ?struct { box: Index, by: platform.Point, around: []const Held } = null,

    /// A box with an outline, and the one whose layer it is painted in.
    const Outlined = struct { box: Index, layer: Index };

    /// The first `done` of `items` are painted.
    const Markers = struct { flow: Index, items: std.ArrayList(Index) = .empty, done: usize = 0 };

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
            /// A stacking context with something in it that is mixed with what is under it there, and with nothing beyond (`isolated`).
            isolation,
            /// Its overflow.
            clip,
            /// It is a group of rows that is painted again elsewhere (`repeat`).
            again,
            /// What is seen on several sheets of paper, or in several columns, on the one that is number `box`.
            sheet,
        };

        fn is(a: *const Held, b: *const Held) bool {
            return a.kind == b.kind and a.box == b.box;
        }
    };

    /// (Whoever keeps something longer has it in `kept`.)
    fn scratch(self: *const Painter) Allocator {
        return self.reader.scratch;
    }

    /// What was read and made for the boxes that are painted is let go of.
    fn forget(self: *Painter) void {
        _ = self.brief.reset(.{ .retain_with_limit = 64 * 1024 });
    }

    /// The boxes of a page on paper in the order that they are painted in, found once for all of its sheets, which are painted some at a time (`someSheets`).
    pub const OnSheets = struct {
        order: []const Index,
        /// On which sheets each of them is: the first, and the one behind the last.
        spans: []const [2]u32,
        /// The places in `order` of those that `hasBackdropBehind`.
        backdrops: []const usize,
        ends: []const TableEnd,
        last_within: std.AutoHashMapUnmanaged(Index, usize),
        isolated: std.AutoHashMapUnmanaged(Index, void),
        places_in_tree: []const u32,
        of_copies: CopiesOnSheets,
        strips: StripsOfTables,
        gap: f64,
    };

    /// The borders of each table whose borders collapse (`stripsOf`).
    const StripsOfTables = std.AutoHashMapUnmanaged(Index, []const table_borders.Strip);

    /// Of each box that is moved in each of its pieces by itself, and of each header that is painted for the sheets that its table goes on on (sheets.zig `Copies.Many`): the sheets that each of these is seen
    /// on, with all that is in it.
    const CopiesOnSheets = std.AutoHashMapUnmanaged(Index, []const [2]u32);

    /// (All of it is in `kept`.)
    pub fn prepareSheets(self: *Painter, given: []const Index, sheets: *const sheets_mod.Sheets) Error!OnSheets {
        const order = try self.byDepth(given);
        try self.findIsolated(order);
        const read = try sheets_mod.inReadingOrder(self.tree, self.kept, order);
        const ends = try self.tableEnds(read);
        try self.lastWithin(read);
        const gap = sheets.gap();
        for (ends) |*end| {
            const its = try self.strips.getOrPut(self.kept, end.table);
            if (!its.found_existing) its.value_ptr.* = try self.kept.dupe(table_borders.Strip, try self.stripsOf(end.table));
            self.forget();
        }
        const of_copies = try self.copiesOnSheets(sheets, read, ends, gap);
        const spans = try self.kept.alloc([2]u32, read.len);
        var backdrops: std.ArrayList(usize) = .empty;
        for (spans, read, 0..) |*span, index, place| {
            if (self.hasBackdropBehind(index) and !self.tree.isSuppressed(index)) try backdrops.append(self.kept, place);
            span.* = try self.sheetsOfBox(sheets, index, &of_copies, gap);
            self.forget();
        }
        return .{ .order = read, .spans = spans, .backdrops = backdrops.items, .ends = ends, .last_within = self.last_within, .isolated = self.isolated, .places_in_tree = try placesInTree(self.tree, self.kept), .of_copies = of_copies, .strips = self.strips, .gap = gap };
    }

    /// (A matrix may take a piece to another sheet than its own, and a header may go on over several.)
    fn copiesOnSheets(self: *Painter, sheets: *const sheets_mod.Sheets, order: []const Index, ends: []const TableEnd, gap: f64) Error!CopiesOnSheets {
        var out: CopiesOnSheets = .empty;
        if (!self.tree.any_moved and !self.tree.has_clip_paths and sheets.headers.count() == 0) return out;
        const copies: sheets_mod.Copies = .{ .tree = self.tree, .sheets = sheets };
        // What is in each of them, before it is moved. Null: something in it is moved too, and may be anywhere. (The box itself may be in another one still, which does not hold all that is in it.)
        const Whole = struct { many: sheets_mod.Copies.Many, rect: ?Rect };
        var all: std.AutoArrayHashMapUnmanaged(Index, Whole) = .empty;
        for (order) |index| {
            const many = copies.of(index) orelse continue;
            if (many.isOfSheets()) continue;
            defer self.forget();
            const pieces = try fragments.placesOf(self.tree, self.frame, index, self.scratch());
            const own = if (pieces.len == 0) try self.placeOf(index) else unionOf(pieces);
            const its = try all.getOrPut(self.kept, many.box);
            if (!its.found_existing) its.value_ptr.* = .{ .many = many, .rect = own };
            if (its.value_ptr.rect) |before| its.value_ptr.rect = if (index != many.box and self.isMovedIn(index, many.box, .without)) null else unionOf(&.{ before, own });
        }
        // (Half of a border that is two boxes' stands out of both: of the last row on a sheet it may be on the next one.)
        for (ends) |*end| if (copies.of(order[end.place])) |many| if (!many.isOfSheets() and isIn(self.tree, end.part orelse end.table, many.box)) try self.addEdges(&all.getPtr(many.box).?.rect, end.table, end.table);
        for (all.keys(), all.values()) |index, *whole| if (whole.many.down != null) if (self.tree.tableOf(index)) |table| if (self.tree.collapsing.contains(table)) try self.addEdges(&whole.rect, table, index);
        for (all.keys(), all.values()) |index, *whole| {
            const many = &whole.many;
            const spans = try self.kept.alloc([2]u32, many.count);
            for (spans, 0..) |*span, n| {
                defer self.forget();
                span.* = .{ 0, sheets.count };
                const inner = if (self.isMovedAround(index)) continue else whole.rect orelse continue;
                if (many.down) |down| {
                    // (A header that is moved itself is moved wherever it is said again.)
                    const place = sheets.offPaper(self.tree, self.matrices().seen(index, inner));
                    if (!std.math.isFinite(place.y) or !std.math.isFinite(place.height)) continue;
                    const so_far = if (n == 0) 0 else down[n - 1];
                    span.* = sheets.sheetsOf(place.y + so_far, place.y + so_far + place.height, gap);
                    continue;
                }
                const area = try self.areaOfPiece(index, n);
                const matrix = self.matrices().ofPiece(index, n) orelse {
                    // One that no matrix moves is on the sheet that the layout has it on, with what stands out of it where no other piece is; and with what `position: relative` has in the gap beside it.
                    const own = (try fragments.placesOf(self.tree, self.frame, index, self.scratch()))[n];
                    const any_offsets = self.tree.offsets.count() != 0;
                    const top = if (any_offsets or area.y <= -far) @min(own.y, @max(area.y, inner.y)) else own.y;
                    const end = if (any_offsets or area.y + area.height >= far) @max(own.y + own.height, @min(area.y + area.height - 0.01, inner.y + inner.height)) else own.y + own.height;
                    const left = @min(own.x, @max(area.x, inner.x));
                    const right = @max(own.x + own.width, @min(area.x + area.width, inner.x + inner.width));
                    span.* = sheetsAt(sheets, self.tree, .{ .x = left, .y = top, .width = right - left, .height = end - top }, gap);
                    continue;
                };
                const from: platform.Point = .{ .x = @max(area.x, inner.x - reach), .y = @max(area.y, inner.y - reach) };
                const seen: Rect = .{ .x = from.x, .y = from.y, .width = @max(0, @min(area.x + area.width, inner.x + inner.width + reach) - from.x), .height = @max(0, @min(area.y + area.height, inner.y + inner.height + reach) - from.y) };
                span.* = sheetsAt(sheets, self.tree, moved.boundsOf(&matrix, seen), gap);
            }
            try out.put(self.kept, index, spans);
        }
        return out;
    }

    /// The borders of `table` that are those of boxes in `part`.
    fn addEdges(self: *Painter, all: *?Rect, table: Index, part: Index) Error!void {
        defer self.forget();
        const space = self.linesIn(table);
        for (self.strips.get(table) orelse try self.stripsOf(table)) |*strip| if (isIn(self.tree, strip.box, part)) {
            all.* = unionOf(&.{ all.* orelse return, space.rect(strip.rect) });
        };
    }

    /// On which sheets something is that is painted for box `index`.
    fn sheetsOfBox(self: *Painter, sheets: *const sheets_mod.Sheets, index: Index, of_copies: *const CopiesOnSheets, gap: f64) Error![2]u32 {
        const copies: sheets_mod.Copies = .{ .tree = self.tree, .sheets = sheets };
        if (copies.of(index)) |many| {
            if (self.isMovedAround(many.box)) return .{ 0, sheets.count };
            if (many.slices) |slices| {
                var out: [2]u32 = .{ sheets.count, 0 };
                for (slices) |*slice| out = .{ @min(out[0], slice.sheet), @max(out[1], slice.sheet + 1) };
                return out;
            }
            if (many.tall != null) return .{ many.sheetOf(0), many.sheetOf(many.count - 1) + 1 };
            if (many.isOfSheets()) return .{ 0, sheets.count };
            var out: [2]u32 = .{ sheets.count, 0 };
            for (of_copies.get(many.box).?) |*span| out = .{ @min(out[0], span[0]), @max(out[1], span[1]) };
            return out;
        }
        // (One in pieces is no higher for what is between the sheets.)
        const pieces = try fragments.placesOf(self.tree, self.frame, index, self.scratch());
        return sheetsAt(sheets, self.tree, self.matrices().seen(index, if (pieces.len == 0) try self.placeOf(index) else unionOf(pieces)), gap);
    }

    fn sheetsAt(sheets: *const sheets_mod.Sheets, tree: *const Tree, seen: Rect, gap: f64) [2]u32 {
        const place = sheets.offPaper(tree, seen);
        // (What is painted for one that is no higher than nothing is on its sheet too. Of one that a matrix has nowhere all sheets are asked.)
        if (!std.math.isFinite(place.y) or !std.math.isFinite(place.height)) return .{ 0, sheets.count };
        return sheets.sheetsOf(place.y, place.y + place.height, gap);
    }

    fn unionOf(rects: []const Rect) Rect {
        var out = rects[0];
        for (rects[1..]) |*rect| {
            const end: [2]f64 = .{ @max(out.x + out.width, rect.x + rect.width), @max(out.y + out.height, rect.y + rect.height) };
            out.x, out.y = .{ @min(out.x, rect.x), @min(out.y, rect.y) };
            out.width, out.height = .{ end[0] - out.x, end[1] - out.y };
        }
        return out;
    }

    /// What is on the sheets from `first` to before `end`.
    pub fn someSheets(self: *Painter, sheets: *const sheets_mod.Sheets, its: *const OnSheets, first: u32, end: u32) Error!void {
        if (self.tree.root == box_tree.none) return;
        self.last_within, self.isolated, self.places_in_tree, self.strips = .{ its.last_within, its.isolated, its.places_in_tree, its.strips };
        // (Farther than any sheet is.)
        const beyond = 1e12;
        const from = if (first == 0) -beyond else sheets.areaOf(first).y - its.gap / 2;
        const to = if (end == sheets.count) beyond else sheets.areaOf(end).y - its.gap / 2;
        self.some = .{ .first = first, .end = end, .area = sheets.onPaper(self.tree, .{ .x = -beyond, .y = from, .width = 2 * beyond, .height = to - from }), .of_copies = its.of_copies, .gap = its.gap };
        // (What the root element is seen through, the canvas is seen through too: `page`.)
        if (!self.tree.isCaptured(self.tree.root) and self.isolated.contains(self.tree.root)) try self.open(&.{.{ .kind = .isolation, .box = self.tree.root }});
        try self.canvasOfSheets(sheets);
        try self.onSheets(sheets, its);
        if (self.parted.items.len != 0) try self.partsBefore(null, its.order.len);
        try self.replacedBefore(null);
        try self.markersBefore(null);
        try self.outlinesBefore(null);
        try self.close(0);
    }

    /// The page, whose boxes are painted in `order`.
    pub fn page(self: *Painter, given: []const Index) Error!void {
        if (self.tree.root == box_tree.none) return;
        const order = try self.byDepth(given);
        try self.findIsolated(order);
        const root = self.tree.root;
        const is_alone = self.alone != box_tree.none;
        if (is_alone and self.alone != root) {
            const corner = try self.cornerAlone();
            try self.to.add(.transform, .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = number(-corner.x), .f = number(-corner.y) });
        }
        // (A captured document element is not painted here, and the canvas of the page goes with it. What is under that is the page's still.)
        const is_root_here = if (is_alone) self.alone == root else !self.tree.isCaptured(root);
        // (The background of the canvas is the root element's.)
        // What the root element is seen through, this is seen through too: "the root element group" has the canvas with it (Compositing 1 3.2.1.1; Chrome 160 and Safari 27.3 with an opacity, Chrome
        // and Firefox 162 with a filter). Not where that turns or cuts off the element's box.
        var first: std.ArrayList(Held) = .empty;
        if (is_root_here and self.isolated.contains(root)) try first.append(self.kept, .{ .kind = .isolation, .box = root });
        const its = self.tree.get(root).style;
        if (is_root_here and self.tree.isLayered(root) and !its.clip_path and self.tree.get(root).node.id != 0 and (!self.tree.any_moved or self.matrices().around(root, .own) == null)) try first.append(self.kept, .{ .kind = .group, .box = root });
        if (first.items.len != 0) try self.open(first.items);
        if (!is_alone or is_root_here) _ = try self.ask(root, .canvas, if (is_root_here) self.canvas else .{}, .{ .whole = try self.placeOf(root) });
        var ends = try self.tableEnds(order);
        try self.lastWithin(order);
        const repeats = try self.repeatEnds(order);
        const copies: sheets_mod.Copies = .{ .tree = self.tree, .sheets = null };
        const has_copies = (self.tree.any_moved or self.tree.has_clip_paths) and self.tree.pieces.count() != 0;
        var at: usize = 0;
        while (at < order.len) {
            const many = if (has_copies) copies.of(order[at]) else null;
            const end = if (many) |*several| try self.eachOf(&copies, several, order, at, &ends) else try self.byRows(order, at, &ends);
            for (repeats) |*one_| if (one_.last >= at and one_.last < end) try self.repeat(order[one_.first .. one_.last + 1], one_.box);
            at = end;
        }
        if (self.parted.items.len != 0) try self.partsBefore(null, order.len);
        try self.replacedBefore(null);
        try self.markersBefore(null);
        try self.outlinesBefore(null);
        try self.close(0);
        if (is_alone and self.alone != root) try self.to.pop();
    }

    /// Where the border box of `alone` begins, as if nothing were transformed: of an inline one on several lines the corner of all of them.
    fn cornerAlone(self: *Painter) Error!platform.Point {
        const box = self.tree.get(self.alone);
        // (Of a table with captions it is the corner of them all, as it is for who asks where the element is.)
        if (box.kind != .inline_box) return fragments.cornerOf(self.tree, self.frame, self.alone);
        const pieces = try fragments.placesOf(self.tree, self.frame, self.alone, self.scratch());
        if (pieces.len == 0) return .{};
        var out: platform.Point = .{ .x = pieces[0].x, .y = pieces[0].y };
        for (pieces) |*piece| out = .{ .x = @min(out.x, piece.x), .y = @min(out.y, piece.y) };
        return out;
    }

    /// The box at `at` in `order`, or an inline box with all that is in it, line by line: where that ends in `order`.
    ///
    /// CSS 2 E.2, 7.2: all that is on a line is painted before what is on the next one, so the background of an inline box covers what reaches down to it from its line above. Of a box on several lines
    /// with nothing behind its letters that is not seen, and what comes before it in the text is on lines that are no farther down: so all others are painted as wholes.
    fn byRows(self: *Painter, order: []const Index, at: usize, ends: *[]const TableEnd) Error!usize {
        const index = order[at];
        const tree = self.tree;
        const middles = (if (tree.get(index).kind == .inline_box and tree.get(index).fragment_count > 1) try self.rowsOf(index) else null) orelse {
            try self.oneOf(order, at, ends);
            return at + 1;
        };
        var end = at + 1;
        while (end < order.len and isIn(tree, order[end], index)) end += 1;
        try self.replacedBefore(index);
        try self.markersBefore(index);
        try self.outlinesBefore(index);
        // (APPROXIMATION: one of very many lines is painted as a whole.)
        if (middles.len * (end - at) > most_rows) {
            try self.one(index);
            return at + 1;
        }
        const space = tree.spaceOf(index);
        for (0..middles.len) |now| {
            const row: Row = .{ .middles = middles, .now = now };
            var k = at;
            while (k < end) {
                const own = order[k];
                if (tree.get(own).kind == .inline_box or tree.get(own).kind == .text) {
                    self.row = row;
                    defer self.row = null;
                    try self.one(own);
                    k += 1;
                    continue;
                }
                // One that is on a line as a whole, with what is in it.
                var last = k + 1;
                while (last < end and isIn(tree, order[last], own)) last += 1;
                const place = seenFrom(space, try self.placeOf(own));
                if (row.has(place.y + place.height / 2)) for (k..last) |i| try self.oneOf(order, i, ends);
                k = last;
            }
        }
        return end;
    }

    const most_rows = 4096;

    const Row = struct {
        /// How far down the middles are of the pieces of the box that is painted line by line.
        middles: []const f64,
        now: usize,

        /// Whether what has its middle there is on that line: it is nearest to this one's.
        fn has(self: *const Row, middle: f64) bool {
            var best: usize = 0;
            for (self.middles, 0..) |other, i| if (@abs(other - middle) < @abs(self.middles[best] - middle)) {
                best = i;
            };
            return best == self.now;
        }
    };

    /// The middles of the lines that inline box `index` is on, where it is on several and has something behind its letters; null for any other.
    noinline fn rowsOf(self: *Painter, index: Index) Error!?[]const f64 {
        const box = self.tree.get(index);
        // (One with a block in it is painted in parts: `partsBefore`.)
        if (box.flags.block_line or box.node.id == 0 or self.parted.items.len != 0 or box.style.visibility != .visible) return null;
        const nowhere: Rect = .{};
        if (try self.ask(index, .look, nowhere, .{ .whole = nowhere }) == 0) return null;
        const space = self.tree.spaceOf(index);
        var out: std.ArrayList(f64) = .empty;
        var last: f64 = 0;
        for (try fragments.placesOf(self.tree, self.frame, index, self.scratch())) |own| {
            const piece = seenFrom(space, own);
            if (out.items.len != 0 and @abs(piece.y - last) < 0.5) continue;
            last = piece.y;
            try out.append(self.scratch(), piece.y + piece.height / 2);
        }
        return if (out.items.len > 1) out.items else null;
    }

    /// What waits for its turn, as far as that is before box `index`, which is at `at` in the order.
    fn waitingBefore(self: *Painter, index: Index, at: usize) Error!void {
        if (self.parted.items.len != 0) try self.partsBefore(index, at);
        try self.replacedBefore(index);
        try self.markersBefore(index);
        try self.outlinesBefore(index);
    }

    /// The borders of the tables whose last box is before place `before`: of all, or of those that are in box `of` or not, and of the others nothing.
    fn edgesOf(self: *Painter, ends: *[]const TableEnd, before: usize, which: union(enum) { all, of: Index, not_of: Index }) Error!void {
        while (ends.len != 0 and ends.*[0].place < before) : (ends.* = ends.*[1..]) {
            const end = &ends.*[0];
            switch (which) {
                .all => {},
                .of => |box| if (!isIn(self.tree, end.part orelse end.table, box)) continue,
                .not_of => |box| if (isIn(self.tree, end.part orelse end.table, box)) continue,
            }
            try self.tableEdges(end);
        }
    }

    /// The box at `at` in `order`, and the borders of the tables that end there: the first of `ends`.
    fn oneOf(self: *Painter, order: []const Index, at: usize, ends: *[]const TableEnd) Error!void {
        const index = order[at];
        try self.waitingBefore(index, at);
        try self.one(index);
        try self.edgesOf(ends, at + 1, if (self.copy) |*copy| .{ .of = copy.box } else .all);
    }

    /// The background of the page is on what is printed on of each sheet, and goes on from one to the next, as in Chrome 160 and Firefox 162. (Safari 27.3 has it on the paper around that too.)
    noinline fn canvasOfSheets(self: *Painter, sheets: *const sheets_mod.Sheets) Error!void {
        const root = self.tree.root;
        const lines = self.tree.page;
        const pieces = self.tree.piecesOf(root);
        // As the page's lines have it.
        var whole = seenFrom(lines, try self.placeOf(root));
        if (pieces) |all| {
            whole.height = 0;
            for (all) |*piece| whole.height += piece.height;
        }
        const from = whole.y;
        for (self.some.?.first..self.some.?.end) |n| {
            whole.y = from + sheets.areaOf(@intCast(n)).y - sheets.heightBefore(@intCast(n));
            _ = try self.ask(root, .canvas, sheets.canvasOf(self.tree, @intCast(n)), .{ .whole = lines.rect(whole) });
        }
    }

    /// The boxes on sheets of paper: what is seen on several is painted for each of them, one after the other.
    noinline fn onSheets(self: *Painter, sheets: *const sheets_mod.Sheets, its: *const OnSheets) Error!void {
        const copies: sheets_mod.Copies = .{ .tree = self.tree, .sheets = sheets };
        const some = &self.some.?;
        const order = its.order;
        var ends = its.ends;
        var backdrops = its.backdrops;
        var at: usize = 0;
        while (at < order.len) {
            while (backdrops.len != 0 and backdrops[0] <= at) : (backdrops = backdrops[1..]) {
                try self.edgesOf(&ends, at, .all);
                try self.waitingBefore(order[at], at);
                try self.backdropBehind(order[backdrops[0]], &copies);
            }
            const span = its.spans[at];
            if (span[0] >= some.end or span[1] <= some.first) {
                // (Nor are the borders here that are painted with it.)
                if (ends.len != 0 and ends[0].place <= at) if (copies.of(order[at])) |many| {
                    try self.edgesOf(&ends, at, .all);
                    try self.edgesOf(&ends, at + 1, .{ .not_of = many.box });
                };
                at += 1;
                continue;
            }
            try self.edgesOf(&ends, at, .all);
            if (copies.of(order[at])) |many| {
                at = try self.eachOf(&copies, &many, order, at, &ends);
            } else {
                try self.oneOf(order, at, &ends);
                at += 1;
            }
            self.forget();
        }
        try self.edgesOf(&ends, order.len, .all);
    }

    /// Whether number `n` of `many` is on one of the sheets that are painted now.
    fn isCopyHere(self: *const Painter, many: *const sheets_mod.Copies.Many, n: u32) bool {
        const some = self.some orelse return true;
        // (Then it is moved with that, to any of them.)
        if (self.isMovedAround(many.box)) return true;
        if (many.isOfSheets()) {
            const sheet = many.sheetOf(n);
            return sheet >= some.first and sheet < some.end;
        }
        const span = &some.of_copies.get(many.box).?[n];
        return span[0] < some.end and span[1] > some.first;
    }

    /// The boxes of `many`, which begin at `at` in `order`, each time that they are painted: where they end there.
    noinline fn eachOf(self: *Painter, copies: *const sheets_mod.Copies, many: *const sheets_mod.Copies.Many, order: []const Index, at: usize, ends: *[]const TableEnd) Error!usize {
        var end = at + 1;
        while (end < order.len) : (end += 1) if (copies.of(order[end])) |other| {
            if (other.box != many.box) break;
        } else break;
        try self.waitingBefore(order[at], at);
        // (What waits for its turn behind all of these is there once.)
        const waiting = .{ self.parted, self.replaced_blocks, self.markers, self.outlines };
        defer self.parted, self.replaced_blocks, self.markers, self.outlines = waiting;
        self.parted, self.replaced_blocks, self.markers, self.outlines = .{ .empty, .empty, .empty, .empty };
        defer self.copy = null;
        const of_all = ends.*;
        for (0..many.count) |n| {
            if (!self.isCopyHere(many, @intCast(n))) continue;
            ends.* = of_all;
            self.copy = copies.one(many.*, @intCast(n));
            if (many.in_pieces) self.copy_area = try self.areaOfPiece(many.box, n);
            if (n != 0) {
                self.cutsAgain(order[at..end], many.box);
                // (So is what ::first-line has of its own.)
                if (self.first_lines_done.count() != 0) for (order[at..end]) |index| if (self.tree.under.get(index)) |line| {
                    _ = self.first_lines_done.remove(line.line);
                };
            }
            for (at..end) |k| try self.oneOf(order, k, ends);
            if (n != 0 and many.down != null) try self.edgesOfHeader(many.box);
            if (self.parted.items.len != 0) try self.partsBefore(null, order.len);
            try self.replacedBefore(null);
            try self.markersBefore(null);
            try self.outlinesBefore(null);
            // (What all of them are under is one: a group that is seen through a filter is so once.)
            for (self.held.items, 0..) |*held, k| if (held.kind == .sheet) break try self.close(k);
            // (There may be ten thousand sheets, and a header on each.)
            if (self.tree.sheets != null) self.forget();
        }
        // (A table around them has its borders once.)
        self.copy = null;
        ends.* = of_all;
        try self.edgesOf(ends, end, .{ .not_of = many.box });
        return end;
    }

    /// Compositing 1 3.2: "Everything in CSS that creates a stacking context must be considered an 'isolated' group", and the page's is one. It is a sheet of its own only where something in it is
    /// mixed: there it is seen what that is mixed with.
    fn findIsolated(self: *Painter, order: []const Index) Error!void {
        const tree = self.tree;
        if (!tree.any_blends) return;
        for (order) |index| {
            const box = tree.get(index);
            if (box.kind == .text or !box.style.blends or box.isTopLayer()) continue;
            var at = box.parent;
            while (at != box_tree.none and tree.get(at).parent != box_tree.none and !hit_test.isStackingContext(tree, at)) at = tree.get(at).parent;
            if (at != box_tree.none) try self.isolated.put(self.kept, at, {});
        }
    }

    /// `order` with the boxes of each 3D rendering context from the farthest to the nearest: "the final value of the accumulated transforms of the elements is used to compute a depth", by which the planes
    /// are sorted (CSS Transforms 2 4.1.2).
    ///
    /// APPROXIMATION: a plane is as near as its middle is, and of two that go through one another the one is wholly over the other. (The text would have Newell's algorithm, which parts them.)
    fn byDepth(self: *Painter, order: []const Index) Error![]const Index {
        const tree = self.tree;
        if (!tree.any_moved) return order;
        const all = self.matrices();
        const Item = struct { index: Index, depth: f64 };
        var planes: std.AutoHashMapUnmanaged(Index, Plane) = .empty;
        var out: ?[]Index = null;
        var i: usize = 0;
        while (i < order.len) {
            const first = try self.planeOf(all, &planes, order[i]) orelse {
                i += 1;
                continue;
            };
            var items: std.ArrayList(Item) = .empty;
            var end = i;
            while (end < order.len) : (end += 1) {
                const plane = try self.planeOf(all, &planes, order[end]) orelse break;
                if (plane.space != first.space) break;
                try items.append(self.kept, .{ .index = order[end], .depth = plane.depth });
            }
            sorting.stable(Item, items.items, {}, struct {
                fn isBefore(_: void, a: Item, b: Item) bool {
                    return a.depth < b.depth;
                }
            }.isBefore);
            if (out == null) out = try self.kept.dupe(Index, order);
            for (items.items, out.?[i..end]) |*item, *to| to.* = item.index;
            i = end;
        }
        return out orelse order;
    }

    const Plane = struct { space: Index, depth: f64 };

    /// The plane that box `index` is drawn on, where that is one of a 3D rendering context: the box that has the context, and how near the plane is. Null: it is in none.
    fn planeOf(self: *Painter, all: moved.Matrices, planes: *std.AutoHashMapUnmanaged(Index, Plane), index: Index) Error!?Plane {
        const tree = self.tree;
        var own: Index = box_tree.none;
        var at = index;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            const box = tree.get(at);
            if (box.isTopLayer()) return null;
            const in_space = all.isInSpace(at);
            if (own == box_tree.none and (in_space or all.joins(at) and box.isTransformable())) own = at;
            if (own != box_tree.none and !in_space and all.joins(at) and box.isTransformable()) break;
            // (What is drawn flat on it is in the space that it is in itself.)
        }
        if (own == box_tree.none or at == box_tree.none) return null;
        const known = try planes.getOrPut(self.kept, own);
        if (!known.found_existing) {
            const place = try self.placeOf(own);
            const depth = all.depthOf(own, .{ .x = place.x + place.width / 2, .y = place.y + place.height / 2 });
            // (Two that are on one plane but for the last digits are painted as they come.)
            known.value_ptr.* = .{ .space = at, .depth = if (std.math.isNan(depth)) 0 else @round(depth * 1e5) / 1e5 };
        }
        return known.value_ptr.*;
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

    /// The marker beside a list item is painted with the texts, over the backgrounds of the blocks behind the item, as in Chrome, Firefox and Safari; and right before what stands behind the item in the
    /// tree, so that who reads the texts as they were painted, as the readers of a document do, has it before those of the item. So are the root signs of a formula, and its bars, before what is in the root. `next` is painted now; null: nothing more is.
    fn markersBefore(self: *Painter, next: ?Index) Error!void {
        while (self.markers.items.len != 0) {
            const last = &self.markers.items[self.markers.items.len - 1];
            const place = place: {
                const index = next orelse break :place std.math.maxInt(u32);
                // (Those of a flow that is painted are all of them.)
                if (!self.isBefore(index, last.flow)) break :place std.math.maxInt(u32);
                if (!isOnLine(self.tree.get(index)) or self.flowAround(index) != last.flow) return;
                break :place self.places_in_tree[index];
            };
            while (last.done < last.items.items.len) : (last.done += 1) {
                const item = last.items.items[last.done];
                if (self.places_in_tree[item] > place) return;
                if (self.tree.get(item).html_role == .formula) try self.signs(item) else if (self.isMarkerHere(item)) try self.markerOf(item);
            }
            _ = self.markers.pop();
        }
    }

    /// Of an item that goes on over the sheets the marker is on the one where it begins.
    fn isMarkerHere(self: *const Painter, item: Index) bool {
        if (self.some == null) return true;
        const near = self.nearOf(item) orelse return true;
        const corner = fragments.cornerOf(self.tree, self.frame, item);
        return fragments.meet(.{ .x = corner.x, .y = corner.y }, near);
    }

    fn markerWaits(self: *Painter, index: Index) Error!void {
        if (self.places_in_tree.len == 0) self.places_in_tree = try placesInTree(self.tree, self.kept);
        const flow = self.flowAround(index);
        const all = &self.markers;
        if (all.items.len == 0 or all.items[all.items.len - 1].flow != flow) try all.append(self.kept, .{ .flow = flow });
        try all.items[all.items.len - 1].items.append(self.kept, index);
    }

    fn placesInTree(tree: *const Tree, allocator: Allocator) Allocator.Error![]const u32 {
        const out = try allocator.alloc(u32, tree.boxes.items.len);
        var at = tree.root;
        var count: u32 = 0;
        while (true) {
            out[at] = count;
            count += 1;
            if (tree.get(at).first_child != box_tree.none) {
                at = tree.get(at).first_child;
                continue;
            }
            while (tree.get(at).next_sibling == box_tree.none) {
                at = tree.get(at).parent;
                if (at == box_tree.none) return out;
            }
            at = tree.get(at).next_sibling;
        }
    }

    /// The box around `index`, or itself, whose backgrounds, floats and lines are painted one after the other: what is in one is painted at one place in that around it (hit_test.zig `Flow`).
    fn flowAround(self: *const Painter, index: Index) Index {
        const tree = self.tree;
        // (An inline-block is on the line of the flow that it is in.)
        var at = if (tree.get(index).kind == .atomic_inline) tree.get(index).parent else index;
        while (tree.get(at).parent != box_tree.none) : (at = tree.get(at).parent) {
            const box = tree.get(at);
            if (box.kind == .atomic_inline or box.style.top_layer or box.out_of_flow.isFloat() or hit_test.isItem(tree, box) or hit_test.layerOf(tree, at) != null) break;
        }
        return at;
    }

    fn isOnLine(box: *const box_tree.Box) bool {
        return box.kind == .text or box.kind == .inline_box or box.kind == .atomic_inline;
    }

    /// Whether `index` is a text of `layer`, or something else on a line of it, and in no float.
    fn isInFront(self: *const Painter, index: Index, layer: Index) bool {
        const tree = self.tree;
        const box = tree.get(index);
        if (!isOnLine(box)) return false;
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

    /// The groups of rows that are painted again, with the places in `order` of the first box and the last one in each.
    const Repeat = struct { box: Index, first: usize, last: usize };

    fn repeatEnds(self: *Painter, order: []const Index) Allocator.Error![]const Repeat {
        const tree = self.tree;
        if (tree.repeats.count() == 0) return &.{};
        const out = try self.kept.alloc(Repeat, tree.repeats.count());
        for (out, tree.repeats.keys()) |*to, box| to.* = .{ .box = box, .first = order.len, .last = order.len };
        for (order, 0..) |index, place| {
            var at = index;
            while (at != box_tree.none) : (at = tree.get(at).parent) if (tree.repeats.getIndex(at)) |i| {
                out[i].first = @min(out[i].first, place);
                out[i].last = place;
            };
        }
        return out;
    }

    /// Group of rows `box` is painted again, all of it at once, in each other column that its table goes on in (`Tree.repeats`). `order`: the boxes of it, and others among them.
    ///
    /// APPROXIMATION: what is in it and has its place by a box around the table is there once.
    noinline fn repeat(self: *Painter, order: []const Index, box: Index) Error!void {
        const tree = self.tree;
        const around = try self.under(box);
        const before = .{ self.replaced_blocks, self.outlines, self.parted };
        defer self.replaced_blocks, self.outlines, self.parted, self.again = before ++ .{null};
        for (tree.repeats.get(box).?) |by| {
            self.replaced_blocks, self.outlines, self.parted = .{ .empty, .empty, .empty };
            self.again = .{ .box = box, .by = by, .around = around };
            self.cutsAgain(order, box);
            for (order) |index| {
                if (!tree.isHeldIn(index, box) or !self.isAround(around, try self.under(index))) continue;
                try self.replacedBefore(index);
                try self.outlinesBefore(index);
                try self.one(index);
            }
            try self.replacedBefore(null);
            try self.outlinesBefore(null);
            // (The next one is elsewhere.)
            try self.close(@min(self.held.items.len, around.len));
        }
    }

    fn isAround(_: *const Painter, around: []const Held, all: []const Held) bool {
        if (all.len < around.len) return false;
        for (around, all[0..around.len]) |*one_, *other| if (!one_.is(other)) return false;
        return true;
    }

    /// `part`: a row or a cell that is painted by itself, behind which those borders come again that are on it.
    const TableEnd = struct { place: usize, table: Index, part: ?Index = null, depth: u32 };

    /// The tables whose borders collapse (table_borders.zig), by the place in `order` behind which these are painted: the last box of a block in each, for they are over the backgrounds and the borders
    /// of all of those, and under what floats in it and is on its lines (no text says so: Chrome 160, Firefox 162 and Safari 27.3). Of two that end there the inner one is first. What is positioned
    /// in the table, a cell or a row, comes later, and its background would hide them.
    fn tableEnds(self: *Painter, order: []const Index) Allocator.Error![]const TableEnd {
        const tree = self.tree;
        if (tree.collapsing.count() == 0) return &.{};
        var ends: std.AutoArrayHashMapUnmanaged(Index, TableEnd) = .empty;
        for (order, 0..) |index, place| {
            const box = tree.get(index);
            if (box.kind == .text or box.isInlineLevel() and !box.flags.block_line) continue;
            var at = index;
            while (at != box_tree.none) : (at = tree.get(at).parent) {
                if (tree.collapsing.contains(at)) try ends.put(self.kept, at, .{ .place = place, .table = at, .depth = 0 });
                if (hit_test.layerOf(tree, at) != null) {
                    const own = tree.get(at).part();
                    if (own != .none and own != .table) if (tree.tableOf(at)) |table| if (tree.collapsing.contains(table)) try ends.put(self.kept, at, .{ .place = place, .table = table, .part = at, .depth = 0 });
                    break;
                }
                if (hit_test.isInOnePlace(tree, at)) break;
            }
        }
        const out = ends.values();
        for (out) |*end| {
            var at = tree.get(end.table).parent;
            while (at != box_tree.none) : (at = tree.get(at).parent) end.depth += 1;
        }
        sorting.stable(TableEnd, out, {}, struct {
            fn isBefore(_: void, a: TableEnd, b: TableEnd) bool {
                return if (a.place != b.place) a.place < b.place else a.depth > b.depth;
            }
        }.isBefore);
        return out;
    }

    /// The borders of a header that is said again, in a table whose cells share theirs.
    fn edgesOfHeader(self: *Painter, header: Index) Error!void {
        const table = self.tree.tableOf(header) orelse return;
        if (!self.tree.collapsing.contains(table)) return;
        try self.open(try self.under(header));
        try self.edgesIn(table, header, .{ .in = header });
    }

    fn tableEdges(self: *Painter, end: *const TableEnd) Error!void {
        // (The last box in the table may be clipped by one in there, or seen through a group: they are not.)
        try self.open(try self.under(end.part orelse end.table));
        return self.edgesIn(end.table, end.part orelse end.table, if (end.part) |part| .{ .on = try self.placeOf(part) } else .all);
    }

    /// The borders of `table`, as its lines have them (`linesIn`).
    fn stripsOf(self: *Painter, table: Index) Error![]const table_borders.Strip {
        const Places = struct {
            painter: *Painter,
            space: Turn,

            pub fn of(places: @This(), index: Index) Allocator.Error!Rect {
                return places.painter.seenPlaceOf(index);
            }

            pub fn pieces(places: @This(), index: Index) Allocator.Error![]const Rect {
                const own = places.painter;
                const all = try fragments.placesOf(own.tree, own.frame, index, own.scratch());
                for (all) |*rect| rect.* = seenFrom(own.tree.spaceOf(index), rect.*);
                return all;
            }

            /// How strong the style of each border of box `index` is, by the sides of the table's lines.
            pub fn ranksOf(places: @This(), index: Index) Allocator.Error![4]u8 {
                const painter = places.painter;
                const nowhere: Rect = .{};
                const said = painter.ask(index, .look, nowhere, .{ .whole = nowhere }) catch return error.OutOfMemory;
                var out: [4]u8 = undefined;
                for (&out, 0..) |*rank, side| rank.* = @intCast(said >> @intCast(platform.BoxToPaint.Part.ranks + 4 * side) & 15);
                return places.space.sidesIn(u8, out);
            }
        };
        return table_borders.strips(self.tree, self.doc_allocator, self.scratch(), table, Places{ .painter = self, .space = self.linesIn(table) });
    }

    /// Of all cells of `table`, of those in a part of it, or what is on a rectangle. `with`: they are seen where box `with` is, which a matrix may have on another sheet than the table.
    fn edgesIn(self: *Painter, table: Index, with: Index, which: union(enum) { all, in: Index, on: Rect }) Error!void {
        // (They are the table's: a cell that is hidden has them, and a hidden table has none, as in Chrome 160 and Firefox 162.)
        if (self.tree.get(table).style.visibility != .visible) return;
        const space = self.linesIn(table);
        const near = self.nearOf(with);
        for (self.strips.get(table) orelse try self.stripsOf(table)) |*strip| {
            const box = self.tree.get(strip.box);
            if (which == .in and !isIn(self.tree, strip.box, which.in)) continue;
            const node = if (box.html_role == .turned) self.tree.get(box.parent).node else box.node;
            if (node.id == 0) continue;
            const at = space.rect(strip.rect);
            if (isFar(at, near)) continue;
            if (which == .on) {
                const area = &which.on;
                if (at.x >= area.x + area.width or at.x + at.width <= area.x or at.y >= area.y + area.height or at.y + at.height <= area.y) continue;
            }
            _ = try self.askOf(node, .{ .part = .edge, .box = at, .whole = at, .viewport = self.window(strip.box), .side = @intCast(space.side(strip.side)) });
        }
    }

    /// Whether the borders of box `index` are drawn with its table's (`tableEdges`).
    fn hasEdges(self: *const Painter, index: Index) bool {
        if (self.tree.collapsing.count() == 0) return false;
        if (self.tree.collapsing.contains(self.tree.insideOf(index))) return true;
        return self.tree.get(index).part() == .cell and self.tree.collapsing.contains(self.tree.tableOf(index) orelse return false);
    }

    /// Where in `order` the last box is that is in each inline box with blocks in it, and of its layer: behind that all of the inline box is painted (`partsBefore`).
    fn lastWithin(self: *Painter, order: []const Index) Error!void {
        const tree = self.tree;
        if (tree.line_areas.count() == 0) return;
        for (order, 0..) |index, place| {
            var at = index;
            while (at != box_tree.none) : (at = tree.get(at).parent) {
                if (tree.line_areas.contains(at)) try self.last_within.put(self.kept, at, place);
                if (tree.get(at).style.top_layer or hit_test.layerOf(tree, at) != null) break;
            }
        }
    }

    /// `next`: the first of its parts that is not painted yet, of `count`. `last`: `lastWithin`. `at`, `passed`: how far it was looked through, and how many blocks were met (`lineIn`).
    const Parted = struct { box: Index, last: usize, next: u32 = 0, count: u32, at: Index = box_tree.none, passed: u32 = 0 };

    /// What is seen of the inline boxes around `next`, which is at `place` in the order, on its line, and all of those that nothing more comes of; null is the end of the page.
    noinline fn partsBefore(self: *Painter, next: ?Index, place: usize) Error!void {
        // (From the outside in.)
        var i: usize = 0;
        while (i < self.parted.items.len) {
            const own = &self.parted.items[i];
            if (place <= own.last) {
                if (next) |index| if (self.lineIn(own, index)) |line| try self.partsUpTo(i, line + 1);
                i += 1;
                continue;
            }
            try self.partsUpTo(i, own.count);
            _ = self.parted.orderedRemove(i);
        }
    }

    fn partsUpTo(self: *Painter, k: usize, end: u32) Error!void {
        const own = self.parted.items[k];
        if (own.next >= end) return;
        self.parted.items[k].next = end;
        try self.open(try self.under(own.box));
        try self.decoratePart(own.box, .box, .{ own.next, end });
    }

    fn isIn(tree: *const Tree, index: Index, box: Index) bool {
        var at = index;
        while (at != box_tree.none) : (at = tree.get(at).parent) if (at == box) return true;
        return false;
    }

    /// How many of the blocks in the box of `own` are before `index`, which is on a line of it; null for one that is in one of the blocks. (What is on the lines comes in the order of the tree, so
    /// each search goes on where the last one ended.)
    fn lineIn(self: *const Painter, own: *Parted, index: Index) ?u32 {
        const tree = self.tree;
        if (own.next == own.count or !tree.get(index).isInlineLevel() or tree.get(index).out_of_flow != .no) return null;
        var up = tree.get(index).parent;
        while (up != own.box) : (up = tree.get(up).parent) if (up == box_tree.none or tree.get(up).kind != .inline_box) return null;
        for (0..2) |_| {
            var at = if (own.at == box_tree.none) tree.get(own.box).first_child else own.at;
            var count = own.passed;
            while (at != box_tree.none) {
                if (at == index) {
                    own.at = at;
                    own.passed = count;
                    return count;
                }
                const box = tree.get(at);
                if (box.kind == .inline_box and box.first_child != box_tree.none) {
                    at = box.first_child;
                    continue;
                }
                count += @intFromBool(box.out_of_flow == .no and box.isBlockLevel());
                while (at != own.box and tree.get(at).next_sibling == box_tree.none) at = tree.get(at).parent;
                at = if (at == own.box) box_tree.none else tree.get(at).next_sibling;
            }
            own.at = box_tree.none;
            own.passed = 0;
        }
        return null;
    }

    fn one(self: *Painter, index: Index) Error!void {
        const box = self.tree.get(index);
        if (self.tree.isSuppressed(index)) return;
        // (On paper: `onSheets`.)
        if (self.some == null and self.hasBackdropBehind(index)) try self.backdropBehind(index, null);
        // (What is not seen itself may have something in it that is, which is another box.)
        const is_group = self.tree.isLayered(index);
        // (Nor has a drawing to be, for what is in it: each shape says it of itself.)
        const has_shapes = box.replaced == .svg and box.kind != .text;
        if (box.style.visibility != .visible and !is_group and !has_shapes) return;
        if (self.seen != null and try self.isUnseen(index)) return;
        if (self.tree.any_moved and self.isTurnedAway(index)) return;
        if (self.isElsewhere(index)) return;
        try self.open(try self.under(index));
        if (self.tree.has_first_lines and (box.kind == .text or box.kind == .inline_box)) try self.firstLine(index);
        if (box.kind == .atomic_inline) try self.cutLines(index);
        if (self.cuts.hides(index)) return;
        if (box.style.visibility != .visible) return if (has_shapes) self.replacedContents(index);
        if (box.kind == .text) return self.letters(index);
        // (An anonymous box is no element: nothing is seen of it, but for a picture in what is generated, and the sign for one that is not there.)
        if (box.html_role == .turned) {
            if (box.style.has_rules or self.tree.has_columns and self.tree.columns.contains(index)) try self.rules(index);
            return;
        }
        if (box.node.id == 0) return if (box.replaced == .image) self.generatedPicture(index) else if (box.out_of_flow.isFloat()) self.sign(index);
        // (Nor of a pseudo-element with `display: contents`.)
        if (box.style.display.box == .contents) return;
        try self.decorate(index, .box);
        if (box.html_role == .formula and hasSigns(self.tree, index)) try self.markerWaits(index);
        if (self.row) |*row| if (row.now + 1 != row.middles.len) return;
        if (self.caret) |*caret| if (caret.where != .in_text and caret.node.id == box.node.id) try self.caretBeside(index, caret);
        if (self.tree.sheets != null and box.node_kind == .element) try self.leads(index);
        if (box.style.display.list_item) try self.markerWaits(index);
        if (box.style.has_rules or self.tree.has_columns and self.tree.columns.contains(index)) try self.rules(index);
        // (The root of a document that is a drawing has no replaced box, and is all that is seen of it.)
        if (box.replaced != .no or box.html_role == .drawing) {
            const waits = box.out_of_flow == .no and box.isBlockLevel() and hit_test.layerOf(self.tree, index) == null and box.parent != box_tree.none and !self.tree.get(box.parent).isItemContainer();
            if (waits) try self.replaced_blocks.append(self.kept, .{ .box = index, .layer = self.layerAround(index) }) else try self.replacedContents(index);
        }
        // (A column has no outline: of its properties only four apply, CSS 2 17.3.)
        if (box.part() == .column or box.part() == .column_group) return;
        const nowhere: Rect = .{};
        if (try self.ask(index, .has_outline, nowhere, .{ .whole = nowhere }) != 0) try self.outlines.append(self.kept, .{ .box = index, .layer = self.layerAround(index) });
    }

    /// Whether box `index` is so far from all that is seen that nothing of it is: a window shows a screen of a page that may have a hundred, and most of the work of a picture is in the boxes.
    fn isUnseen(self: *Painter, index: Index) Error!bool {
        const seen = self.seen.?;
        // (A letter hangs over its box by less than that, and so do a marker, a caret and a line under a text.)
        const near = 1000;
        if (fragments.standsIn(self.tree, self.frame, index, widened(seen, near))) return false;
        const thrown = try self.reachOf(index);
        return thrown != std.math.inf(f64) and (thrown == 0 or !fragments.standsIn(self.tree, self.frame, index, widened(seen, near + thrown)));
    }

    fn widened(rect: Rect, by: f64) Rect {
        return .{ .x = rect.x - by, .y = rect.y - by, .width = rect.width + 2 * by, .height = rect.height + 2 * by };
    }

    /// How far from box `index` something is seen of it, or of what is in it: by its own shadows and filters, and those of all that it is in. Infinite where a matrix moves it, or a part of it may be
    /// anywhere.
    fn reachOf(self: *Painter, index: Index) Error!f64 {
        const tree = self.tree;
        if (self.reaches.len == 0) {
            self.reaches = try self.kept.alloc(f64, tree.boxes.items.len);
            @memset(self.reaches, -1);
        }
        // Up to one that is known, and down again.
        var way: std.ArrayList(Index) = .empty;
        var at = index;
        var sum: f64 = 0;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            if (self.reaches[at] >= 0) {
                sum = self.reaches[at];
                break;
            }
            try way.append(self.scratch(), at);
            // (Nothing that is around what is in the top layer moves it.)
            if (tree.get(at).isTopLayer()) break;
        }
        while (way.pop()) |one_| {
            sum += if (sum == std.math.inf(f64)) 0 else try self.ownReach(one_);
            self.reaches[one_] = sum;
        }
        return sum;
    }

    fn ownReach(self: *Painter, index: Index) Error!f64 {
        const box = self.tree.get(index);
        if (box.isTransformed()) return std.math.inf(f64);
        // (A text throws what its element says, and an anonymous box nothing.)
        if (box.kind == .text or box.node.id == 0) return 0;
        const nowhere: Rect = .{};
        const said = try self.askOf(box.node, .{ .part = .reach, .box = nowhere, .whole = nowhere, .viewport = nowhere });
        return if (said == platform.BoxToPaint.Part.anywhere) std.math.inf(f64) else @floatFromInt(said);
    }

    /// On paper: where box `index` leads to, and those around it whose lines it stands on, which are no higher than their letters. (What is on a sheet again is no other place.)
    noinline fn leads(self: *Painter, index: Index) Error!void {
        const tree = self.tree;
        const is_first = self.copy == null or self.copy.?.n == 0;
        const near = self.nearOf(index);
        for (try fragments.placesOf(tree, self.frame, index, self.scratch()), 0..) |own, i| {
            if (isFar(own, near)) continue;
            // (The line of a block in an inline box is less than nothing high where its margins are.)
            const piece: Rect = .{ .x = own.x, .y = own.y, .width = own.width, .height = @max(0, own.height) };
            _ = try self.askOf(tree.get(index).node, .{ .part = .link, .box = piece, .whole = if (is_first and i == 0) self.seenOnPaper(index, piece) else piece, .viewport = self.window(index), .begins = is_first and i == 0 });
            if (tree.get(index).kind == .inline_box) continue;
            var at = tree.get(index).parent;
            while (at != box_tree.none and tree.get(at).kind == .inline_box) : (at = tree.get(at).parent) {
                if (tree.get(at).node_kind == .element) _ = try self.askOf(tree.get(at).node, .{ .part = .link, .box = piece, .whole = piece, .viewport = self.window(at), .begins = false });
            }
        }
    }

    /// Where piece `own` of box `index` is on paper, by what is painted now: around it, where it is turned.
    fn seenOnPaper(self: *const Painter, index: Index, own: Rect) Rect {
        if (self.copy) |*copy| if (copy.in_pieces) {
            return if (self.matrices().ofPiece(copy.box, copy.n)) |matrix| moved.boundsOf(&matrix, own) else own;
        };
        const seen = self.matrices().seen(index, own);
        const by = if (self.copy) |*copy| copy.by else platform.Point{};
        return .{ .x = seen.x + by.x, .y = seen.y + by.y, .width = seen.width, .height = seen.height };
    }

    /// The ::backdrop of box `index` in the top layer, which has no boxes in it as others have (`img[popover]`, a video in fullscreen, `content-visibility: hidden`).
    ///
    /// APPROXIMATION: it is as large as the window, whatever the page says of its place, and no pointer meets it.
    /// On paper it is on each sheet, whether the element is or not: it is fixed, and as large as the window.
    noinline fn backdropBehind(self: *Painter, index: Index, copies: ?*const sheets_mod.Copies) Error!void {
        for (try self.reader.children(self.tree.get(index).node)) |child| {
            if (self.reader.kind(child) != .backdrop) continue;
            var values: platform.LayoutStyle = .{};
            if (!self.reader.style(child, &values) or values.display.box == .none or values.visibility != .visible) continue;
            // (It is beside the element, whose own transform and opacity it has no part in.)
            try self.close(0);
            const window_: Rect = .{ .width = self.frame.viewport.width, .height = self.frame.viewport.height };
            const what: platform.BoxToPaint = .{ .part = .box, .box = window_, .whole = window_, .viewport = window_ };
            const range: [2]u32 = if (self.some) |some| .{ some.first, some.end } else .{ 0, 1 };
            for (range[0]..range[1]) |n| {
                const moved_by = if (copies) |own| try self.addSheet(&own.one(.{ .box = index, .count = own.sheets.?.count }, @intCast(n))) else 0;
                const opened = try self.askOf(child, what);
                for (0..opened + moved_by) |_| try self.to.pop();
            }
        }
    }

    /// Whether what box `index` has behind it in the top layer is in no box: nothing that it has in it is.
    fn hasBackdropBehind(self: *const Painter, index: Index) bool {
        const box = self.tree.get(index);
        return box.isTopLayer() and (box.replaced != .no or box.style.content_visibility_hidden);
    }

    /// The backgrounds of the ::first-line of the blocks whose first line box `index` is on, under all that is on it: it is the first box there that is painted.
    noinline fn firstLine(self: *Painter, index: Index) Error!void {
        const tree = self.tree;
        const under_ = tree.under.getPtr(index) orelse return;
        if ((try self.first_lines_done.getOrPut(self.kept, under_.line)).found_existing) return;
        const kept = tree.first_lines.getPtr(under_.line).?;
        if (kept.area.width <= 0) return;
        const space = tree.spaceOf(tree.insideOf(under_.line));
        const place = space.rect(tree.contentOrigin(under_.line).scrolled(self.frame.scrolledBy(tree, index)).asSeen().rect(kept.area));
        defer self.reader.onLine(null);
        for (1..kept.blocks.items.len + 1) |count| {
            self.reader.onFirstLine(kept, count);
            const opened = try self.askOf(kept.holder, .{ .part = .box, .box = place, .whole = place, .viewport = self.window(index), .on_lines = !space.crosses });
            for (0..opened) |_| try self.to.pop();
        }
    }

    /// The lines in the gaps of a grid, a flex or a multi-column container: "just above the border of the container", and scrolled with what is in it (CSS Gap Decorations 1 3). `index` is the
    /// container, or the turned box in one.
    fn rules(self: *Painter, index: Index) Error!void {
        const box = self.tree.get(index);
        const own = if (box.html_role == .turned) box.parent else index;
        const space = self.linesIn(index);
        var place = try self.placeOf(index);
        if (fragments.isScrollContainer(self.tree, own)) {
            const by: platform.Point = if (self.frame.positions) |positions| scroll_mod.positionOf(self.tree, positions, own) else .{};
            place.x -= by.x;
            place.y -= by.y;
        }
        // All of it as the container's lines have it.
        const seen = seenFrom(space, place);
        const border = box.border();
        const at: Rect = .{
            .x = seen.x + border[3] + box.padding[3],
            .y = seen.y + border[0] + box.padding[0],
            .width = @max(0, seen.width - border[3] - border[1] - box.padding[3] - box.padding[1]),
            .height = @max(0, seen.height - border[0] - border[2] - box.padding[0] - box.padding[2]),
        };
        // In the columns of another container each piece of it has its own.
        const in_pieces = self.tree.columns.contains(index) or self.tree.flex_lines.contains(index) or self.tree.grid_lines.contains(index);
        const pieces = (if (in_pieces) self.tree.piecesOf(index) else null) orelse &[_]Rect{.{}};
        var is_open = false;
        for (pieces, 0..) |*piece, n| {
            const near = self.nearOf(index);
            if (pieces.len != 1 and isFar(space.rect(.{ .x = at.x + piece.x, .y = seen.y + piece.y, .width = at.width, .height = piece.height }), near)) continue;
            const its: Rect = if (pieces.len == 1) at else .{ .x = at.x + piece.x, .y = (if (n == 0) at.y else seen.y) + piece.y, .width = at.width, .height = piece.height };
            var found = try self.gapsIn(index, its, space, n, pieces) orelse continue;
            if (!is_open and scroll_mod.shows(self.tree, own, self.tree.sizeOf(own)) != null) {
                const held = try self.under(own);
                const all = try self.scratch().alloc(Held, held.len + 1);
                @memcpy(all[0..held.len], held);
                all[held.len] = .{ .kind = .clip, .box = own };
                try self.open(all);
            }
            is_open = true;
            try self.askRules(own, space.rect(its), &found);
        }
    }

    fn gapsIn(self: *Painter, index: Index, at: Rect, space: Turn, piece: usize, pieces: []const Rect) Error!?platform.GapLines {
        const box = self.tree.get(index);
        var edges = box.border();
        for (&edges, box.padding) |*edge, own| edge.* += own;
        var finder: gaps.Finder = .{ .allocator = self.scratch(), .tree = self.tree, .origin = .{ at.x, at.y }, .piece = piece, .pieces = pieces, .edges = edges };
        var found = try finder.of(index) orelse return null;
        if (!space.isNone()) finder.turn(&found, space);
        return found;
    }

    fn askRules(self: *Painter, index: Index, at: Rect, found: *const platform.GapLines) Error!void {
        _ = try self.askOf(self.tree.get(index).node, .{ .part = .rules, .box = at, .whole = at, .viewport = self.window(index), .gaps = found });
    }

    /// Whether the box, or one that it is in, shows its back and says that nothing is seen there.
    /// Whether nothing is seen of what is drawn on the plane of box `index`: by a matrix around it that has no inverse ("the element and its content must not be displayed", CSS Transforms 1 9), or
    /// for the plane shows its back. One of its own in the space of the boxes around it does not turn with theirs.
    fn isTurnedAway(self: *const Painter, index: Index) bool {
        const all = self.matrices();
        const tree = self.tree;
        var at = index;
        var is_apart = false;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            const box = tree.get(at);
            if (box.kind == .text) continue;
            // (Of the one whose picture it is neither its own matrix counts nor any around it.)
            if (at == self.alone) break;
            if (all.isFlattened(at) or !is_apart and all.isTurnedAway(at)) return true;
            // (What is in the top layer is seen from the viewport alone.)
            if (box.isTopLayer()) break;
            if (box.node.id != 0) is_apart = all.isInSpace(at) and (is_apart or box.style.transformed or box.style.holds == .transformable);
        }
        return false;
    }

    // Where it is.

    fn matrices(self: *const Painter) moved.Matrices {
        return .{ .tree = self.tree, .frame = self.frame, .has_apart = self.tree.captured_boxes.count() != 0 };
    }

    /// The border box of `index`, without the captions of a table.
    fn placeOf(self: *const Painter, index: Index) Allocator.Error!Rect {
        return fragments.placeOf(self.tree, self.frame, index);
    }

    /// The same as the space sees it that the box is in (turn.zig): where a line has it, which runs from left to right there.
    fn seenPlaceOf(self: *const Painter, index: Index) Allocator.Error!Rect {
        return seenFrom(self.tree.spaceOf(index), try self.placeOf(index));
    }

    /// `rect` of the page as `space` sees it.
    fn seenFrom(space: Turn, rect: Rect) Rect {
        return if (space.isNone()) rect else space.back().rect(rect);
    }

    /// How the lines lie on the page that are in box `index`.
    fn linesIn(self: *const Painter, index: Index) Turn {
        return self.tree.spaceOf(self.tree.insideOf(index));
    }

    /// The same of the text in control `index`, which has no box of its own for it.
    fn linesOfControl(self: *const Painter, index: Index) Turn {
        return Turn.of(self.tree.get(index).style.writing_mode).within(self.tree.spaceOf(index));
    }

    /// The borders of box `index` and its paddings, by the page's sides.
    fn bordersOf(self: *const Painter, index: Index) [4]f64 {
        return self.tree.spaceOf(index).sidesOut(f64, self.tree.borderOf(index));
    }

    fn paddingsOf(self: *const Painter, index: Index) [4]f64 {
        const framed = self.tree.framedIn(index);
        return if (framed == box_tree.none) self.tree.spaceOf(index).sidesOut(f64, self.tree.get(index).padding) else self.linesIn(index).sidesOut(f64, self.tree.get(framed).padding);
    }

    /// (A margin that had to give way, because more is said than there is room for (CSS 2 10.3.3), is as wide as it was asked to be in the margin box of a clip path, in Chrome 160, Firefox 162 and
    /// Safari 27.3 alike.)
    fn marginsOf(self: *const Painter, index: Index) [4]f64 {
        const box = self.tree.get(index);
        var margin = box.margin;
        if (box.kind == .inline_box) {
            // (Those above and below move nothing on a line, and are there all the same.)
            var holder = box.parent;
            while (holder != box_tree.none and self.tree.get(holder).kind == .inline_box) holder = self.tree.get(holder).parent;
            const asked = style_mod.margins(box.style, if (holder == box_tree.none) 0 else self.tree.get(holder).width);
            for (&margin, asked) |*side, its| side.* = its orelse 0;
        } else if (box.out_of_flow == .no and box.parent != box_tree.none and self.tree.get(box.parent).kind != .inline_box) {
            const holder = self.tree.get(box.parent);
            const border = self.tree.borderOf(box.parent);
            const asked = style_mod.margins(box.style, @max(0, holder.width - border[1] - border[3] - holder.padding[1] - holder.padding[3]));
            const end: usize = if (holder.style.direction == .rtl) style_mod.left else style_mod.right;
            if (asked[end]) |its| margin[end] = its;
        }
        return self.tree.spaceOf(index).sidesOut(f64, margin);
    }

    // What the source writes.

    /// `part` of box `index`, piece after piece.
    fn decorate(self: *Painter, index: Index, part: platform.BoxToPaint.Part) Error!void {
        return self.decoratePart(index, part, null);
    }

    /// The same of its lines from behind `parts[0]` of the blocks in it to those behind `parts[1]`; null for all of them.
    fn decoratePart(self: *Painter, index: Index, part: platform.BoxToPaint.Part, parts: ?[2]u32) Error!void {
        const box = self.tree.get(index);
        if (box.kind != .inline_box and self.tree.piecesOf(index) == null) {
            var place = try self.placeOf(index);
            var gap: Rect = .{};
            const framed = self.tree.framedIn(index);
            const legend = self.tree.legendOf(if (framed == box_tree.none) index else framed);
            if (legend != box_tree.none) {
                // HTML 15.3.12: the border begins in the middle of the legend. None of it is seen behind a rectangle that is as wide as that, and as high as the border and its margin box together, where
                // the flow has it ("at its static position").
                const lines = self.tree.spaceOf(legend);
                var its = seenFrom(lines, try self.placeOf(legend));
                const shift = self.tree.relativeOffsetOf(legend);
                its.x -= shift.x;
                its.y -= shift.y;
                var own = seenFrom(lines, place);
                const down = @max(0, its.y + its.height / 2 - own.y - lines.sidesIn(f64, self.bordersOf(index))[0] / 2);
                own.y += down;
                own.height = @max(0, own.height - down);
                place = lines.rect(own);
                const margin = self.tree.get(legend).margin;
                const from = @min(own.y, its.y - margin[0]);
                gap = lines.rect(.{ .x = its.x, .y = from, .width = its.width, .height = @max(own.y + lines.sidesIn(f64, self.bordersOf(index))[0], its.y + its.height + margin[2]) - from });
            }
            if (part == .box and box.part() != .none) {
                if (box.part() == .cell and try self.hidesEmpty(index)) return;
                if (try self.behindCells(index, &.{place})) |cells| {
                    // (All of a cell that goes on in the next row has the background of its own one: Chrome 160 and Firefox 162.)
                    const is_beyond = cells.width > 0 and (cells.x < place.x - 0.5 or cells.y < place.y - 0.5 or cells.x + cells.width > place.x + place.width + 0.5 or cells.y + cells.height > place.y + place.height + 0.5);
                    try self.cutOut(index, try self.ask(index, part, place, .{ .whole = place, .cells = if (is_beyond) cells else .{}, .shadow_apart = true }));
                    return self.to.pop();
                }
            }
            return self.cutOut(index, try self.ask(index, part, place, .{ .whole = place, .gap = gap }));
        }
        // As the box's space has them, where lines run from left to right.
        const space = self.tree.spaceOf(index);
        const on_lines = box.kind == .inline_box;
        var pieces = try fragments.placesOf(self.tree, self.frame, index, self.scratch());
        const is_behind = part == .box and box.part() != .none and try self.behindCells(index, pieces) != null;
        for (pieces) |*piece| piece.* = seenFrom(space, piece.*);
        if (self.tree.captions.contains(index)) pieces = try self.withoutCaptions(index, space, pieces);
        // (One with a block in it that is in several columns has a piece for each of these, and no more fragments than before.)
        var shown = if (on_lines and self.tree.shownFragments(index).len != box.fragment_count) self.tree.shownFragments(index).len else pieces.len;
        var behind: []const u32 = &.{};
        if (box.flags.block_line) {
            const has = try self.withoutBlocks(index, pieces, &shown);
            pieces = has.pieces;
            behind = has.behind;
        }
        // One with blocks in it waits for what is on its lines (`partsBefore`): hit_test.zig has it below these, where a pointer meets it around them.
        const wanted: [2]u32 = parts orelse if (part != .box or behind.len == 0) .{ 0, std.math.maxInt(u32) } else {
            return self.parted.append(self.kept, .{ .box = index, .last = self.last_within.get(index) orelse 0, .count = behind[behind.len - 1] + 1 });
        };
        var length: f64 = 0;
        for (pieces) |piece| length += if (on_lines) piece.width else piece.height;
        // (From right to left the first line's piece is the row's right end: CSS Fragmentation 3 5.4, "in the direction of the containing block".)
        const is_turned = on_lines and box.style.direction == .rtl;
        const sides = if (on_lines) sidesOf(pieces, is_turned) else [2]usize{ 0, pieces.len -| 1 };
        // What is before the line that `row` has the pieces of, or before the piece in a column.
        var before: f64 = 0;
        var row: [2]usize = .{ 0, 0 };
        const in_first = if (on_lines and self.tree.under.count() != 0) self.tree.under.getPtr(index) else null;
        defer if (in_first != null) self.reader.onLine(null);
        const near = self.nearOf(index);
        for (pieces, 0..) |piece, i| {
            // All of them in one row, of which this piece is where it stands. (Those on one line are in the order of the text, and not from the left, where it goes both ways.)
            if (on_lines and i == row[1]) {
                for (pieces[row[0]..row[1]]) |other| before += other.width;
                row = .{ i, i + 1 };
                while (row[1] < pieces.len and @abs(pieces[row[1]].y - piece.y) < 0.5) row[1] += 1;
            }
            var from = before;
            if (on_lines) for (pieces[row[0]..row[1]]) |other| {
                if (if (is_turned) other.x > piece.x else other.x < piece.x) from += other.width;
            };
            if (is_turned) from = length - from - piece.width;
            const whole: Rect = if (on_lines) .{ .x = piece.x - from, .y = piece.y, .width = length, .height = piece.height } else .{ .x = piece.x, .y = piece.y - from, .width = piece.width, .height = length };
            if (!on_lines) before += piece.height;
            if (i >= shown or behind.len != 0 and (behind[i] < wanted[0] or behind[i] >= wanted[1])) continue;
            if (self.row) |*own| if (on_lines and !own.has(piece.y + piece.height / 2)) continue;
            if (isFar(space.rect(piece), near)) continue;
            // (Of a row of them on the page the left one begins it, and of a column the upper one.)
            const goes_back = if (on_lines != space.crosses) space.from_right else space.from_below;
            // (On the first line of a block it may look otherwise.)
            if (in_first) |on_first| if (i == 0) {
                self.reader.onLine(self.tree.first_lines.getPtr(on_first.line).?);
            } else if (i == on_first.count) self.reader.onLine(null);
            try self.cutOut(index, try self.ask(index, part, space.rect(piece), .{ .whole = space.rect(if (box.style.frames_each_piece) piece else whole), .begins = box.style.frames_each_piece or i == sides[@intFromBool(goes_back)], .ends = box.style.frames_each_piece or i == sides[@intFromBool(!goes_back)], .on_lines = on_lines != space.crosses, .shadow_apart = is_behind }));
        }
        if (is_behind) try self.to.pop();
    }

    /// Whether cell `index` has nothing in it, and shows nothing for that: "no borders or backgrounds are drawn around/behind empty cells" (CSS 2 17.6.1.1), whose borders do not collapse.
    fn hidesEmpty(self: *Painter, index: Index) Error!bool {
        const tree = self.tree;
        var it = tree.children(tree.insideOf(index));
        while (it.next()) |child| {
            const box = tree.get(child);
            if (box.out_of_flow.isPositioned() or box.kind == .text and tree.shownFragments(child).len == 0) continue;
            return false;
        }
        const table = tree.tableOf(index) orelse return false;
        if (tree.collapsing.contains(table)) return false;
        const nowhere: Rect = .{};
        return try self.ask(index, .look, nowhere, .{ .whole = nowhere }) & @as(u32, platform.BoxToPaint.Part.hides) != 0;
    }

    /// A background of a row, a column or a group of them, which is at `place`, is seen behind its cells, and not between them (CSS 2 17.5.1: "the background of the table shows through" there): the
    /// clip is opened, and the answer is all that its cells are in. Null for a box that has none, and for any other. Its shadows, which are around all of it, are painted before that.
    ///
    /// `places`: its pieces.
    fn behindCells(self: *Painter, index: Index, places: []const Rect) Error!?Rect {
        const tree = self.tree;
        const part = tree.get(index).part();
        const of_columns = part == .column or part == .column_group;
        if (part != .row and part != .row_group and !of_columns) return null;
        const nowhere: Rect = .{};
        const look = try self.ask(index, .look, nowhere, .{ .whole = nowhere });
        if (look & @as(u32, platform.BoxToPaint.Part.background) == 0) return null;
        if (look & @as(u32, platform.BoxToPaint.Part.shadows) != 0) for (places) |place| try self.cutOut(index, try self.ask(index, .shadow, place, .{ .whole = place }));
        const within = if (of_columns) tree.tableOf(index) orelse return null else index;
        // As the table's lines have them.
        const space = self.linesIn(within);
        var cells: std.ArrayList(Rect) = .empty;
        var at = tree.get(within).first_child;
        while (at != box_tree.none) {
            const box = tree.get(at);
            switch (box.part()) {
                .row, .row_group => if (box.first_child != box_tree.none) {
                    at = box.first_child;
                    continue;
                },
                .cell => if (!try self.hidesEmpty(at)) for (try fragments.placesOf(tree, self.frame, at, self.scratch())) |cell| {
                    const its = seenFrom(space, cell);
                    // (A cell is of the columns that it begins in.)
                    const begins = if (tree.get(within).style.direction == .rtl) its.x + its.width - 0.5 else its.x + 0.5;
                    const is_in = for (places) |place| {
                        const own = seenFrom(space, place);
                        if (begins > own.x and begins < own.x + own.width) break true;
                    } else !of_columns;
                    if (is_in) try cells.append(self.scratch(), cell);
                },
                else => {},
            }
            while (at != within and tree.get(at).next_sibling == box_tree.none) at = tree.get(at).parent;
            at = if (at == within) box_tree.none else tree.get(at).next_sibling;
        }
        if (cells.items.len == 0) {
            try self.to.add(.clip_rect, .{ .shape = .{ .rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 } } });
            return nowhere;
        }
        var all = cells.items[0];
        for (cells.items[1..]) |cell| {
            const right, const bottom = .{ @max(all.x + all.width, cell.x + cell.width), @max(all.y + all.height, cell.y + cell.height) };
            all.x, all.y = .{ @min(all.x, cell.x), @min(all.y, cell.y) };
            all.width, all.height = .{ right - all.x, bottom - all.y };
        }
        try self.to.beginPath();
        for (cells.items) |cell| {
            // (On whole pixels, where the sides of the cells are.)
            const left, const top = .{ number(@round(cell.x)), number(@round(cell.y)) };
            const right, const bottom = .{ number(@round(cell.x + cell.width)), number(@round(cell.y + cell.height)) };
            try self.to.moveTo(left, top);
            for ([_][2]f32{ .{ right, top }, .{ right, bottom }, .{ left, bottom } }) |corner| try self.to.lineTo(corner[0], corner[1]);
            try self.to.close();
        }
        try self.to.add(.clip_path, .{ .path = try self.to.endPath() });
        return all;
    }

    /// `pieces` of table `index` but for its captions: its border and its background are around its rows (CSS Tables 3 2).
    noinline fn withoutCaptions(self: *Painter, index: Index, space: Turn, pieces: []Rect) Error![]Rect {
        const tree = self.tree;
        var it = tree.children(index);
        while (it.next()) |child| {
            const caption = tree.get(child);
            if (caption.part() != .caption) continue;
            const is_below = caption.style.caption_bottom;
            const own = try fragments.placesOf(tree, self.frame, child, self.scratch());
            for (own, 0..) |place, n| {
                const its = seenFrom(space, place);
                for (pieces) |*piece| {
                    if (its.x + its.width / 2 < piece.x or its.x + its.width / 2 > piece.x + piece.width or its.y > piece.y + piece.height + 0.5 or its.y + its.height < piece.y - 0.5) continue;
                    const ends = piece.y + piece.height;
                    if (is_below) {
                        piece.height = @max(0, @min(ends, its.y - if (n == 0) caption.margin[0] else 0) - piece.y);
                    } else {
                        piece.y = @min(ends, @max(piece.y, its.y + its.height + if (n + 1 == own.len) caption.margin[2] else 0));
                        piece.height = ends - piece.y;
                    }
                }
            }
        }
        var count: usize = 0;
        for (pieces) |piece| if (piece.height > 0) {
            pieces[count] = piece;
            count += 1;
        };
        return pieces[0..count];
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
    /// `behind`: how many of the blocks each piece is behind.
    noinline fn withoutBlocks(self: *Painter, index: Index, pieces: []Rect, shown: *usize) Error!struct { pieces: []Rect, behind: []const u32 } {
        const tree = self.tree;
        const kept = tree.pieces.getPtr(index);
        const parted: ?[]const u32 = if (kept != null and kept.?.rects.len != 0) kept.?.blocks else null;
        const rows = tree.block_rows.get(index).?;
        const behind = try self.scratch().alloc(u32, pieces.len);
        var count: usize = 0;
        var left = shown.*;
        var blocks: u32 = 0;
        for (pieces, 0..) |piece, i| {
            const nth = if (parted) |all| all[i] else if (i < rows.len and rows[i]) blocks + 1 else 0;
            if (nth != 0) {
                blocks = @max(blocks, nth);
                if (i < shown.*) left -= 1;
                continue;
            }
            pieces[count] = piece;
            behind[count] = blocks;
            count += 1;
        }
        shown.* = left;
        return .{ .pieces = pieces[0..count], .behind = behind[0..count] };
    }

    /// Closes what the source left open: the letters of the box cut out what it painted there (`background-clip: text`).
    fn cutOut(self: *Painter, index: Index, opened: u32) Error!void {
        if (opened == 0) return;
        const tree = self.tree;
        // (The lines are cut off once more when they are written themselves.)
        const kept = self.cuts;
        self.cuts = .{ .asked = kept.asked };
        self.is_mask = true;
        defer self.cuts, self.is_mask = .{ kept, false };
        var at = index;
        walk: while (true) {
            const box = tree.get(at);
            if (box.kind == .text and box.style.visibility == .visible) {
                const font: text_metrics.Font = .of(box.style);
                var text = try self.drawnText(at);
                try self.stencil(self.tree.spaceOf(at), &text, &font, box.style);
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

    /// The letters of `text`, whose places are as `space` sees them, in one ink.
    fn stencil(self: *Painter, space: Turn, text: *page_text.Drawn, font: *const text_metrics.Font, style: *const platform.LayoutStyle) Error!void {
        try self.alongLines(space, text);
        try self.text.drawLetters(try self.text.placeLetters(text, font, style, &.{}), &.{}, .{});
        return self.alongPage(space);
    }

    const Piece = struct { whole: Rect, begins: bool = true, ends: bool = true, on_lines: bool = false, gap: Rect = .{}, in_pieces: bool = false, cells: Rect = .{}, shadow_apart: bool = false };

    /// How many commands the source left open.
    fn ask(self: *Painter, index: Index, part: platform.BoxToPaint.Part, place: Rect, piece: Piece) Error!u32 {
        const box = self.tree.get(index);
        if (box.node.id == 0) return 0;
        const what: platform.BoxToPaint = .{
            .part = part,
            .box = place,
            .border = self.bordersOf(index),
            .padding = self.paddingsOf(index),
            .margin = self.marginsOf(index),
            .whole = piece.whole,
            .begins = piece.begins,
            .ends = piece.ends,
            .on_lines = piece.on_lines,
            .gap = piece.gap,
            .cells = piece.cells,
            .in_pieces = piece.in_pieces,
            .shadow_apart = piece.shadow_apart,
            .has_edges = part == .box and self.hasEdges(index),
            .viewport = self.window(index),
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
        const space = self.tree.spaceOf(index);
        const around = seenFrom(space, place);
        const seen = space.rect(.{ .x = around.x + client.x + from_x, .y = around.y + client.y + from_y, .width = width, .height = height });
        return .{ .x = seen.x - by.x, .y = seen.y - by.y, .width = seen.width, .height = seen.height };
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

    /// (None under a transform: there `background-attachment: fixed` "is treated as if it had a value of scroll", CSS Transforms 1 3.)
    fn window(self: *const Painter, index: Index) Rect {
        if (self.tree.any_moved) {
            // (One that moves nothing, `translate(0)`, is one too.)
            var at = index;
            while (at != box_tree.none) : (at = self.tree.get(at).parent) if (self.tree.get(at).style.transformed) return .{};
        }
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
            // Nothing around what is in the top layer moves it or clips it, and nothing that is around one has a part in its own picture.
            if (at == self.alone or tree.get(at).isTopLayer()) break;
        }
        var clips: std.ArrayList(Index) = .empty;
        at = tree.scrolledIn(index);
        while (at != box_tree.none) : (at = tree.scrolledIn(at)) {
            const box = tree.get(at);
            if (at == tree.root and !box.style.paint_containment) break;
            if (self.alone != box_tree.none and !isIn(tree, at, self.alone)) break;
            if (scroll_mod.shows(tree, at, tree.sizeOf(at)) != null) try clips.append(allocator, at);
        }
        var out: std.ArrayList(Held) = .empty;
        var loose: std.ArrayList(Held) = .empty;
        const has_isolated = self.isolated.count() != 0;
        const outermost = around.getLast();
        if (has_isolated and tree.get(outermost).parent == box_tree.none and self.isolated.contains(outermost)) try out.append(allocator, .{ .kind = .isolation, .box = outermost });
        while (around.pop()) |outer| {
            const box = tree.get(outer);
            // (What is around that is moved is where it is, and holds what is moved.)
            var is_piece = false;
            if (self.copy) |*copy| if (copy.box == outer) {
                try out.appendSlice(allocator, loose.items);
                loose.clearRetainingCapacity();
                try out.append(allocator, .{ .kind = .sheet, .box = copy.n });
                is_piece = copy.in_pieces;
            };
            // (A text has the style of its element, which is around it.)
            if (box.kind == .text) continue;
            if (tree.any_moved and !is_piece and outer != self.alone and self.matrices().around(outer, .own) != null) {
                try out.appendSlice(allocator, loose.items);
                loose.clearRetainingCapacity();
                // (The matrix of one in the space of the box around it has that one's in it.)
                if (self.spaceAmong(out.items, outer)) |place| _ = out.orderedRemove(place);
                try out.append(allocator, .{ .kind = .transform, .box = outer });
            }
            if ((tree.isLayered(outer) or box.out_of_flow.isPositioned()) and box.node.id != 0) {
                if (box.holdsFixed()) {
                    try out.appendSlice(allocator, loose.items);
                    loose.clearRetainingCapacity();
                }
                try out.append(allocator, .{ .kind = .group, .box = outer });
            }
            if (has_isolated and tree.get(outer).parent != box_tree.none and self.isolated.contains(outer)) {
                // (One that has a space is around the matrices of that, for each box in it has its own: so all of them are in one.)
                const place = if (self.matrices().joins(outer)) self.spaceAmong(out.items, outer) else null;
                try out.insert(allocator, place orelse out.items.len, .{ .kind = .isolation, .box = outer });
            }
            if (outer == index) continue;
            if (std.mem.indexOfScalar(Index, clips.items, outer) != null) try loose.append(allocator, .{ .kind = .clip, .box = outer });
        }
        try out.appendSlice(allocator, loose.items);
        if (self.again) |*own| if (self.isAround(own.around, out.items)) try out.insert(allocator, own.around.len, .{ .kind = .again, .box = own.box });
        return out.items;
    }

    /// Where the matrix is among the last of `held` that is that of box `index` or of the box whose space it is in. Behind it there may be the group of that box, which is seen through nothing, and that by
    /// which it is isolated.
    fn spaceAmong(self: *const Painter, held: []const Held, index: Index) ?usize {
        var at = held.len;
        while (at != 0 and (held[at - 1].kind == .group or held[at - 1].kind == .isolation)) at -= 1;
        if (at == 0 or held[at - 1].kind != .transform) return null;
        return if (held[at - 1].box == index or self.sharesSpace(index, held[at - 1].box)) at - 1 else null;
    }

    /// Whether box `index` is in the 3D space of `outer`, the transformed box next around it (CSS Transforms 2 4).
    fn sharesSpace(self: *const Painter, index: Index, outer: Index) bool {
        var at = self.tree.get(index).parent;
        while (at != box_tree.none) : (at = self.tree.get(at).parent) {
            const box = self.tree.get(at);
            if (box.node.id == 0) continue;
            if (!self.matrices().joins(at)) return false;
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
                    const place = try self.placeInGroup(index);
                    held.opened = try self.ask(index, .group, place, .{ .whole = try self.firstOf(index, place) });
                },
                .isolation => try self.to.add(.layer, .{ .bounds = .of(-1e6, -1e6, 2e6, 2e6) }),
                .clip => try self.addClip(index),
                .again => try self.to.add(.transform, .{ .a = 1, .b = 0, .c = 0, .d = 1, .e = number(self.again.?.by.x), .f = number(self.again.?.by.y) }),
                .sheet => held.opened = try self.addSheet(&self.copy.?),
            }
            try self.held.append(self.kept, held);
        }
    }

    fn close(self: *Painter, count: usize) Error!void {
        while (self.held.items.len > count) {
            const held = self.held.pop().?;
            if (held.opened == 0) continue;
            if (held.kind == .group) {
                const place = try self.placeInGroup(held.box);
                const in_pieces = self.tree.get(held.box).kind == .inline_box or self.tree.piecesOf(held.box) != null;
                const sheets = try self.ask(held.box, .group_end, place, .{ .whole = place, .in_pieces = in_pieces });
                if (sheets != 0) try self.decorate(held.box, .mask);
                for (0..sheets) |_| try self.to.pop();
            }
            for (0..held.opened) |_| try self.to.pop();
        }
    }

    fn addSheet(self: *Painter, copy: *const sheets_mod.Copies.One) Error!u32 {
        if (copy.in_pieces) return self.addPiece(copy.box, copy.n);
        if (copy.area) |area| try self.to.add(.clip_rect, .{ .shape = .{ .rect = .of(number(area.x), number(area.y), number(area.width), number(area.height)) } });
        try self.to.add(.transform, .{ .e = number(copy.by.x), .f = number(copy.by.y) });
        return if (copy.area == null) 1 else 2;
    }

    /// What is of box `index` in the column of its piece `n`, seen through that piece's matrix.
    ///
    /// APPROXIMATION: that is all between the middles of the gaps beside the piece. So what stands out of its column into the next one is cut off there.
    noinline fn addPiece(self: *Painter, index: Index, n: usize) Error!u32 {
        if (self.matrices().ofPiece(index, n)) |matrix| try self.addMatrix(&matrix) else try self.to.add(.transform, .{});
        const area = &self.copy_area;
        try self.to.add(.clip_rect, .{ .shape = .{ .rect = .of(number(area.x), number(area.y), number(area.width), number(area.height)) } });
        return 2;
    }

    /// Whether nothing of box `index` stands near the column that is painted now, of a box that is moved in each of its columns.
    fn isElsewhere(self: *const Painter, index: Index) bool {
        const near = self.nearOf(index) orelse return false;
        return !fragments.standsIn(self.tree, self.frame, index, near);
    }

    /// Whether what has its place at `place`, and is near `near` if it is seen now (`nearOf`), is not.
    fn isFar(place: Rect, near: ?Rect) bool {
        return if (near) |area| !fragments.meet(place, area) else false;
    }

    /// What of the page is near to what is painted now, in the coordinates of box `index`; null: nobody knows, and all of the box is painted.
    fn nearOf(self: *const Painter, index: Index) ?Rect {
        if (self.copy) |*copy| {
            if (copy.in_pieces) return self.nearArea();
            if (!copy.is_tall or self.isMovedIn(index, copy.box, .with)) return null;
            const area = copy.area orelse return null;
            return .{ .x = area.x - copy.by.x - reach, .y = area.y - copy.by.y - reach, .width = area.width + 2 * reach, .height = area.height + 2 * reach };
        }
        const some = if (self.some) |*own| own else return null;
        return if (self.isMovedIn(index, box_tree.none, .with)) null else some.area;
    }

    /// Whether a box around `index` has a matrix.
    fn isMovedAround(self: *const Painter, index: Index) bool {
        const outer = self.tree.get(index).parent;
        return outer != box_tree.none and self.isMovedIn(outer, box_tree.none, .with);
    }

    /// Whether box `index` has a matrix, or one around it up to `outer` has (`.without`: one within that).
    fn isMovedIn(self: *const Painter, index: Index, outer: Index, comptime which: enum { with, without }) bool {
        if (!self.tree.any_moved) return false;
        var at = index;
        while (at != box_tree.none) : (at = self.tree.get(at).parent) {
            if (which == .without and at == outer) break;
            if (self.tree.get(at).isTransformed()) return true;
            if (at == outer) break;
        }
        return false;
    }

    /// APPROXIMATION: what reaches farther than this out of its own place, a shadow or a letter, is not seen in another column, or on another sheet.
    const reach = 200;

    fn nearArea(self: *const Painter) Rect {
        const area = &self.copy_area;
        return .{ .x = area.x - reach, .y = area.y - reach, .width = area.width + 2 * reach, .height = area.height + 2 * reach };
    }

    /// From the middle of the gap on one side of piece `n` of box `index` to that on the other.
    fn areaOfPiece(self: *Painter, index: Index, n: usize) Allocator.Error!Rect {
        const places = try fragments.placesOf(self.tree, self.frame, index, self.scratch());
        const own = places[n];
        const hair = 1e-6;
        var from: platform.Point = .{ .x = -far, .y = -far };
        var to: platform.Point = .{ .x = far, .y = far };
        for (places, 0..) |*other, m| {
            if (m == n) continue;
            if (other.x + other.width <= own.x + hair) {
                from.x = @max(from.x, (other.x + other.width + own.x) / 2);
            } else if (own.x + own.width <= other.x + hair) {
                to.x = @min(to.x, (own.x + own.width + other.x) / 2);
            } else if (other.y + other.height <= own.y + hair) {
                from.y = @max(from.y, (other.y + other.height + own.y) / 2);
            } else if (own.y + own.height <= other.y + hair) to.y = @min(to.y, (own.y + own.height + other.y) / 2);
        }
        // (Of a piece that has no height there may be a hair less than nothing.)
        return .{ .x = from.x, .y = from.y, .width = @max(0, to.x - from.x), .height = @max(0, to.y - from.y) };
    }

    fn addMatrix(self: *Painter, matrix: *const [16]f64) Error!void {
        var m = moved.seenOf(matrix);
        // (Turned there and back again, a box is not turned: the last digits say otherwise, and it would have blurred edges for that.)
        const most = @max(@abs(m[0]), @abs(m[1]), @abs(m[3]), @abs(m[4]));
        for ([_]usize{ 0, 1, 3, 4 }) |i| if (@abs(m[i]) < most * 1e-9) {
            m[i] = 0;
        };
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
        // (As the box's space has them.)
        const space = self.tree.spaceOf(index);
        for (places) |*place| place.* = seenFrom(space, place.*);
        try self.to.beginPath();
        // (How far down the box each begins; or each is one of its own.)
        const is_framed = self.tree.get(index).style.frames_each_piece;
        var before: f64 = 0;
        for (places[0..count]) |place| {
            // A side that it was cut at is no edge of the box.
            const above = @max(0, if (is_framed) shows.edges.top else shows.edges.top - before);
            const below = @max(0, if (is_framed) size.height - shows.edges.bottom else before + place.height - shows.edges.bottom);
            const clips_down = shows.edges.top != -std.math.inf(f64) or shows.edges.bottom != std.math.inf(f64);
            const left = @max(place.x + shows.edges.left, -far);
            const right = @min(place.x + place.width - @min(size.width - shows.edges.right, place.width), far);
            const top = if (clips_down) place.y + above else -far;
            const bottom = if (clips_down) place.y + place.height - below else far;
            before += place.height;
            if (right <= left or bottom <= top) continue;
            const at = space.rect(.{ .x = left, .y = top, .width = right - left, .height = bottom - top });
            const corners = [4][2]f64{ .{ at.x, at.y }, .{ at.x + at.width, at.y }, .{ at.x + at.width, at.y + at.height }, .{ at.x, at.y + at.height } };
            for (corners, 0..) |corner, i| if (i == 0) try self.to.moveTo(number(corner[0]), number(corner[1])) else try self.to.lineTo(number(corner[0]), number(corner[1]));
            try self.to.close();
        }
        try self.to.add(.clip_path, .{ .path = try self.to.endPath() });
    }

    /// Where a clip ends on an axis on which it clips nothing. (Not at the canvas: what is beyond that may be moved into it, by a transform or a filter around the box.)
    const far = 1e6;

    fn addClip(self: *Painter, index: Index) Error!void {
        const size = self.tree.sizeOf(index);
        const shows = scroll_mod.shows(self.tree, index, size).?;
        if (self.tree.piecesOf(index)) |pieces| return self.addClipOfPieces(index, &shows, pieces);
        const space = self.tree.spaceOf(index);
        const at = self.tree.cornerOf(index).scrolled(self.frame.scrolledBy(self.tree, index)).edges(shows.edges);
        const left, const top, const right, const bottom = .{ @max(at.left, -far), @max(at.top, -far), @min(at.right, far), @min(at.bottom, far) };
        var clip: dl.ClipRect = .{ .shape = .{ .rect = rectOf(.{ .x = left, .y = top, .width = @max(0, right - left), .height = @max(0, bottom - top) }) } };
        if (self.corners.inside(index, shows)) |own| {
            const on_page = if (space.isNone()) own else corners_mod.turned(&own, space.back());
            if (!std.mem.allEqual(f64, &own.shapes, 1)) return self.addShapedClip(index, try self.placeOf(index), &shows.edges);
            for (on_page.radii, &clip.shape.radii) |radius, *to| to.* = .{ .x = number(radius[0]), .y = number(radius[1]) };
        }
        return self.to.add(.clip_rect, clip);
    }

    /// The same with corners of another shape than round ones (CSS Borders 4 3.9.4: "an element's overflow area is shaped by its inner contour").
    fn addShapedClip(self: *Painter, index: Index, place: Rect, edges: *const scroll_mod.Edges) Error!void {
        const space = self.tree.spaceOf(index);
        const seen = seenFrom(space, place);
        const its = self.corners.ofBox(index, seen.width, seen.height).?;
        const own = if (space.isNone()) its else corners_mod.turned(&its, space.back());
        var contour: dl.Contour = .{ .outer = .{ .rect = rectOf(place) }, .shapes = own.shapes, .insets = space.sidesOut(f64, .{ edges.top, seen.width - edges.right, seen.height - edges.bottom, edges.left }) };
        for (own.radii, &contour.outer.radii) |radius, *to| to.* = .{ .x = number(radius[0]), .y = number(radius[1]) };
        try self.to.beginPath();
        try contour.addTo(self.to);
        return self.to.add(.clip_path, .{ .path = try self.to.endPath() });
    }

    /// Whether element `index` of a formula has a sign or a bar that is none of its text. (The sign of an operator stands in the place of its text, and is drawn with that.)
    fn hasSigns(tree: *const Tree, index: Index) bool {
        const record = tree.formulaOf(index) orelse return false;
        return record.bar != null or record.operator.sign != null and record.facts.kind != .operator;
    }

    /// The bar of a fraction or of a root, and the root sign, of element `index` of a formula (`hasSigns`): in the colour of its text (MathML Core 3.3.2.1, 3.3.3.1). (By 3.1.4 they are over what is in
    /// it. Here they are over the backgrounds of that, and under its letters, which they do not touch.)
    noinline fn signs(self: *Painter, index: Index) Error!void {
        const record = self.tree.formulaOf(index).?;
        const root: ?*const @import("math_fonts.zig").Sign = if (record.facts.kind != .operator) (if (record.operator.sign) |*own| own else null) else null;
        const held = try self.under(index);
        const is_clipped = scroll_mod.shows(self.tree, index, self.tree.sizeOf(index)) != null;
        try self.open(if (is_clipped) try std.mem.concat(self.scratch(), Held, &.{ held, &.{.{ .kind = .clip, .box = index }} }) else held);
        const box = self.tree.get(index);
        var look: platform.TextLook = .{};
        if (self.reader.source.textLook) |ask_look| if (!ask_look(self.reader.source.context, box.node, &look)) return;
        const place = try self.placeOf(index);
        const border = box.border();
        const x = place.x + border[3] + box.padding[3];
        const y = place.y + border[0] + box.padding[0];
        if (root) |own| {
            const at: platform.Point = .{ .x = x + record.sign_at.x, .y = y + record.sign_at.y };
            if (own.is_mirrored) try self.to.add(.transform, .{ .a = -1, .e = number(2 * at.x + own.width) });
            try self.text.writeSign(own, box.style, at, &look);
            if (own.is_mirrored) try self.to.pop();
        }
        if (record.bar) |bar| if (look.color.alpha != 0) try self.to.add(.fill_rect, .{ .rect = text_writer.rectOf(.{ .x = x + bar.x, .y = y + bar.y, .width = bar.width, .height = bar.height }), .paint = .of(look.color) });
    }

    /// Box `index` keeps the room of the sign for a picture beside the text that stands in for it (box_tree.zig `signIn`).
    fn sign(self: *Painter, index: Index) Error!void {
        const node = self.tree.get(self.tree.get(index).parent).node;
        if (node.id == 0) return;
        const place = try self.placeOf(index);
        _ = try self.askOf(node, .{ .part = .contents, .box = place, .whole = place, .viewport = self.window(index) });
    }

    /// A picture in the `content` of a pseudo-element, or its marker's (box_tree.zig `write`).
    fn generatedPicture(self: *Painter, index: Index) Error!void {
        // (It may be in boxes of nobody in that: in a cell, where the pseudo-element is a table.)
        const tree = self.tree;
        var around = tree.get(index).parent;
        while (around != box_tree.none and tree.get(around).node.id == 0) around = tree.get(around).parent;
        if (around == box_tree.none) return;
        const node = tree.get(around).node;
        var which: u32 = 0;
        var at = tree.get(around).first_child;
        while (at != index and at != box_tree.none) : (at = tree.following(at, around)) which += @intFromBool(tree.get(at).replaced == .image);
        const place = try self.placeOf(index);
        _ = try self.askOf(node, .{ .part = .contents, .box = place, .whole = place, .viewport = self.window(index), .picture = which });
    }

    // What stands beside a list item, and in a control.

    /// The marker that stands outside of list item `index`, which has no box (box_tree.zig): on the baseline of the item's first line, up to where that begins.
    fn markerOf(self: *Painter, index: Index) Error!void {
        const reader = self.reader;
        const ask_marker = reader.source.markerOf orelse return;
        const node = ask_marker(reader.source.context, self.tree.get(index).node);
        if (node.id == 0) return;
        const style = try self.scratch().create(platform.LayoutStyle);
        style.* = .{};
        if (!reader.style(node, style) or style.list_style_position != .outside or style.display.box == .none) return;
        const held = try self.under(index);
        // (It is in the item, whose clip leaves nothing of one that stands beside it.)
        const is_clipped = scroll_mod.shows(self.tree, index, self.tree.sizeOf(index)) != null and self.tree.get(index).parent != box_tree.none;
        try self.open(if (is_clipped) try std.mem.concat(self.scratch(), Held, &.{ held, &.{.{ .kind = .clip, .box = index }} }) else held);
        // All of it as the item's lines have it.
        const space = self.linesIn(index);
        const place = seenFrom(space, try self.placeOf(index));
        const border = space.sidesIn(f64, self.bordersOf(index));
        const padding = space.sidesIn(f64, self.paddingsOf(index));
        // (The item says on which side of it, and the marker in which order its own letters are: `marker-side: match-self`, CSS Lists 3 3.7.)
        const is_turned = self.tree.get(index).style.direction == .rtl;
        // "The marker box is outside the principal block box" (CSS 2 12.5.1): beside its border, in the three browsers.
        const start = if (is_turned) place.x + place.width else place.x;
        const font: text_metrics.Font = .of(style);
        const baseline = try markers.firstBaseline(.{ .tree = self.tree, .frame = self.frame, .reader = self.reader }, index) orelse place.y + border[0] + padding[0] + @import("block.zig").loneLine(self.tree, index).above;
        const text = try self.scratch().dupe(u8, if (style.text_transform == .none) reader.text(node) else reader.shownText(node, .none).shown);
        if (text.len == 0) {
            const at: Rect = .{ .x = start, .y = baseline - font.ascent(), .height = font.ascent() + font.descent() };
            // (`whole`: its baseline. APPROXIMATION: a picture is turned with the line, as the signs are.)
            var what: platform.BoxToPaint = .{ .part = .marker, .box = at, .whole = .{ .x = start, .y = @round(baseline) }, .viewport = self.window(index), .side = @intFromBool(is_turned) };
            if (!space.isNone()) {
                if (space.overIsLast()) {
                    what.box.y = -at.y - at.height;
                    what.whole.y = what.box.y + font.ascent();
                }
                try self.turnTo(space);
            }
            _ = try self.askOf(node, what);
            return self.alongPage(space);
        }
        var look: platform.TextLook = .{};
        if (reader.source.textLook) |ask_look| if (!ask_look(reader.source.context, node, &look)) return;
        var line: page_text.Drawn = try .writtenBothWays(text, style, if (is_turned) start else start - font.width(text), baseline, style.direction == .rtl, self.scratch());
        return self.writeAlong(space, &line, &font, style, &look);
    }

    /// The text in a field or a text area, and what a control says beside that, with the caret.
    fn controlText(self: *Painter, index: Index) Error!void {
        // (What the source says of a label stands until the next question: so the caret is asked where it is before that, or behind it.)
        try self.caretOfField(index, .block);
        try self.controlLetters(index);
        return self.caretOfField(index, null);
    }

    fn controlLetters(self: *Painter, index: Index) Error!void {
        const box = self.tree.get(index);
        const source = self.reader.source;
        const place = try self.placeOf(index);
        const border = self.bordersOf(index);
        const inside: Rect = .{ .x = place.x + border[3], .y = place.y + border[0], .width = place.width - border[1] - border[3], .height = place.height - border[0] - border[2] };
        const asked: control_text.Asked = .{ .doc = self.doc, .allocator = self.doc_allocator, .src = source, .index = index };
        const is_field = control_text.isControl(box);
        var label: platform.ControlLabel = .{};
        const has_label = if (source.controlLabel) |ask_label| ask_label(source.context, box.node, &label) else false;
        // (A text area's own text is its hint while it has no other, for how high that is: so the hint is asked for first.)
        if (is_field and !(has_label and label.hint != null)) {
            var look: platform.TextLook = .{};
            if (source.textLook) |ask_look| if (!ask_look(source.context, box.node, &look)) return;
            if (try asked.shown(self.frame, self.scratch())) |shown| return self.fieldLines(index, inside, &shown, &look);
            if (has_label and !source.controlLabel.?(source.context, box.node, &label)) return;
        }
        if (!has_label) return;
        const text = try self.scratch().dupe(u8, label.text.slice());
        if (label.hint) |*values| if (is_field) return self.fieldLines(index, inside, &try asked.hint(self.frame, self.scratch(), text, values), &label.look);
        const font: text_metrics.Font = .of(box.style);
        const space = self.linesOfControl(index);
        const seen = seenFrom(space, inside);
        const padding = space.sidesIn(f64, self.paddingsOf(index));
        const baseline = replaced.baselineInLines(box, seen.height - padding[0] - padding[2]) orelse return;
        const is_turned = box.style.direction == .rtl;
        const by: f64 = if (box.replaced == .select and !box.style.appearance_none) replaced.drop_down_start else 0;
        const y = seenFrom(space, place).y + baseline;
        try self.to.add(.clip_rect, .{ .shape = .{ .rect = rectOf(self.shownOfText(index, inside)) } });
        const beside = if (label.button) |*button| try self.fileButton(index, button, space, if (is_turned) seen.x + seen.width - padding[1] else seen.x + padding[3], y) else 0;
        const x = if (is_turned) seen.x + seen.width - padding[1] - by - beside - font.width(text) else seen.x + padding[3] + by + beside;
        const style = box.style;
        var line: page_text.Drawn = try .writtenBothWays(text, style, x, y, is_turned, self.scratch());
        // The name of a file ends with "…" where it has not the room: in the three browsers, two of which leave out its middle.
        if (box.replaced == .file and line.lines.len == 1) {
            const own = try self.scratch().dupe(page_text.Line, line.lines);
            line.lines = own;
            const from, const to = .{ seen.x + padding[3], seen.x + seen.width - padding[1] };
            if (page_text.cutLine(&own[0], line.text, style, "\u{2026}", if (is_turned) from else from + beside, if (is_turned) to - beside else to)) |end_x| {
                var end: page_text.Drawn = try .writtenBothWays("\u{2026}", style, end_x, y, is_turned, self.scratch());
                try self.writeAlong(space, &end, &font, style, &label.look);
            }
        }
        try self.writeAlong(space, &line, &font, style, &label.look);
        try self.to.pop();
    }

    /// Where the text of control `index` is seen, whose padding box is `inside`: between its paddings where it has one line, and of a drop-down box before its arrow (Chrome 160, Firefox 162 and
    /// Safari 27.3; CSS UI 4 says nothing of it). That of a text area is over its paddings too, as in a box that scrolls.
    fn shownOfText(self: *const Painter, index: Index, inside: Rect) Rect {
        const box = self.tree.get(index);
        switch (box.replaced) {
            .text_input, .date_input, .file, .select => {},
            else => return inside,
        }
        const space = self.linesOfControl(index);
        const padding = space.sidesIn(f64, self.paddingsOf(index));
        const arrow: f64 = if (box.replaced == .select and !box.style.appearance_none) replaced.drop_down_end else 0;
        var seen = seenFrom(space, inside);
        const is_turned = box.style.direction == .rtl;
        seen.x += padding[3] + if (is_turned) arrow else 0;
        seen.width = @max(0, seen.width - padding[1] - padding[3] - arrow);
        return space.rect(seen);
    }

    /// The caret, where it stands in field `index`, if it has the shape `only`: that has room for it at the end of its line.
    fn caretOfField(self: *Painter, index: Index, only: ?platform.TextCaret.Shape) Error!void {
        const caret = &(self.caret orelse return);
        const box = self.tree.get(index);
        if (caret.where != .in_text or caret.node.id != box.node.id or !control_text.isControl(box) or (only != null and caret.shape != only.?)) return;
        const at_ = try self.placeOf(index);
        const border = self.bordersOf(index);
        const inside: Rect = .{ .x = at_.x + border[3], .y = at_.y + border[0], .width = at_.width - border[1] - border[3], .height = at_.height - border[0] - border[2] };
        const asked: control_text.Asked = .{ .doc = self.doc, .allocator = self.doc_allocator, .src = self.reader.source, .index = index };
        const place = try asked.place(self.frame, .{ .kind = .offset, .offset = caret.offset, .upstream = caret.upstream }) orelse return;
        const behind = if (caret.until > caret.offset) try asked.place(self.frame, .{ .kind = .offset, .offset = caret.until, .upstream = true }) else null;
        const style = self.tree.get(index).style;
        const space = self.linesOfControl(index);
        const shown = self.shownOfText(index, inside);
        const seen = seenFrom(space, shown);
        var at = seenFrom(space, place.caret);
        at.width = 0;
        if (caret.shape == .bar) at.x = @max(seen.x, @min(at.x, seen.x + seen.width - 1));
        try self.to.add(.clip_rect, .{ .shape = .{ .rect = rectOf(shown) } });
        try self.paintCaret(space, at, if (behind) |*its| seenFrom(space, its.caret).x else null, &.of(style), style.direction == .rtl);
        return self.to.pop();
    }

    /// The button of the file's control `index`, whose letters stand at `y`, and which begins at `x`, or ends there where the line runs from right to left: how much of the line it takes.
    fn fileButton(self: *Painter, index: Index, button: *platform.ControlLabel.Button, space: Turn, x: f64, y: f64) Error!f64 {
        const font: text_metrics.Font = .of(&button.style);
        const text = try self.scratch().dupe(u8, button.text.slice());
        const margin, const border, const padding = .{ space.sidesIn(f64, button.margin), space.sidesIn(f64, button.border), space.sidesIn(f64, button.padding) };
        const its = &self.tree.get(index).style.file_button;
        const line = font.normalLineHeight();
        const height = its.contentHeight(line);
        const text_width = font.width(text);
        const content = its.contentWidth(text_width);
        // (In the middle of it, both ways.)
        const over = style_mod.leadingAbove(line - font.ascent() - font.descent()) + font.ascent() + (height - line) / 2;
        const wide = content + border[1] + border[3] + padding[1] + padding[3];
        const is_turned = self.tree.get(index).style.direction == .rtl;
        const box: Rect = .{ .x = if (is_turned) x - margin[1] - wide else x + margin[3], .y = y - over - padding[0] - border[0], .width = wide, .height = height + border[0] + border[2] + padding[0] + padding[2] };
        const place = space.rect(box);
        _ = try self.askOf(self.tree.get(index).node, .{ .part = .file_button, .box = place, .whole = place, .border = button.border, .padding = button.padding, .margin = button.margin, .viewport = self.window(index) });
        var letters_: page_text.Drawn = try .writtenBothWays(text, &button.style, box.x + border[3] + padding[3] + (content - text_width) / 2, y, is_turned, self.scratch());
        try self.writeAlong(space, &letters_, &font, &button.style, &button.look);
        return wide + margin[1] + margin[3];
    }

    /// The lines of field `index`, whose padding box is `inside`.
    fn fieldLines(self: *Painter, index: Index, inside: Rect, shown: *const control_text.Asked.Shown, look: *platform.TextLook) Error!void {
        const font: text_metrics.Font = .of(shown.style);
        var lines: page_text.Drawn = .{ .text = shown.text, .style = shown.style, .lines = shown.lines };
        const space = self.linesOfControl(index);
        try self.to.add(.clip_rect, .{ .shape = .{ .rect = rectOf(self.shownOfText(index, inside)) } });
        var ends: std.ArrayList(page_text.Drawn) = .empty;
        if (look.cut_end.len != 0) {
            const seen = seenFrom(space, inside);
            const padding = space.sidesIn(f64, self.paddingsOf(index));
            const words = look.cut_end.slice();
            const own = try self.scratch().dupe(page_text.Line, shown.lines);
            lines.lines = own;
            for (own) |*line| if (page_text.cutLine(line, shown.text, shown.style, words, seen.x + padding[3], seen.x + seen.width - padding[1])) |x| {
                try ends.append(self.scratch(), try .writtenBothWays(words, shown.style, x, line.top + line.baseline, shown.style.direction == .rtl, self.scratch()));
            };
        }
        if (hasBackgrounds(look)) try self.writeMarked(space, null, &lines, &font, shown.style, look, null) else try self.writeAlong(space, &lines, &font, shown.style, look);
        for (ends.items) |*end| try self.writeAlong(space, end, &font, shown.style, look);
        return self.to.pop();
    }

    // Its letters.

    fn letters(self: *Painter, index: Index) Error!void {
        var text = try self.drawnText(index);
        if (text.takeFirst()) |on_first| {
            var first = on_first;
            self.reader.onLine(self.tree.first_lines.getPtr(self.tree.under.get(index).?.line).?);
            defer self.reader.onLine(null);
            try self.lettersOf(index, &first);
            if (text.lines.len == 0) return;
        }
        return self.lettersOf(index, &text);
    }

    /// `text`, of box `index`, all of it in its style.
    fn lettersOf(self: *Painter, index: Index, drawn: *page_text.Drawn) Error!void {
        const font: text_metrics.Font = .of(drawn.style);
        var text = drawn.*;
        if (self.row) |*row| {
            const middle = (font.descent() - font.ascent()) / 2;
            var from: usize = 0;
            while (from < text.lines.len and !row.has(text.lines[from].top + text.lines[from].baseline + middle)) from += 1;
            var end = from;
            while (end < text.lines.len and row.has(text.lines[end].top + text.lines[end].baseline + middle)) end += 1;
            text.lines = text.lines[from..end];
            if (from == end) return;
        }
        if (self.nearOf(index)) |near| {
            const area = seenFrom(self.tree.spaceOf(index), near);
            var from: usize = 0;
            while (from < text.lines.len and isBeside(&text.lines[from], &area)) from += 1;
            var end = text.lines.len;
            while (end > from and isBeside(&text.lines[end - 1], &area)) end -= 1;
            text.lines = text.lines[from..end];
            if (from == end) return;
        }
        var look: platform.TextLook = .{};
        const node = self.whoSays(index);
        if (self.reader.source.textLook) |ask_look| if (!ask_look(self.reader.source.context, node, &look)) return;
        if (look.line_count != 0) try self.linesByOwner(index, &look);
        if (joining.isJoining(endOf(text.text.shown, false)) or joining.isJoining(endOf(text.text.shown, true))) {
            // (The text of a pseudo-element is there until the next one is read.)
            text.text.shown = try self.scratch().dupe(u8, text.text.shown);
            self.text.beside = self.lettersBeside(index, text.text.shown);
            text.beside = self.text.beside;
        }
        defer self.text.beside = .{ 0, 0, 0 };
        self.text.sign = if (self.tree.formulas != null) math.signOf(self.tree, index) else null;
        defer self.text.sign = null;
        const start = self.tree.startOf(index);
        if (look.part_count != 0 and start != 0) {
            // (They are of all of the text, of which this box shows a part.)
            const parts = try self.scratch().dupe(platform.TextPart, look.parts.?[0..look.part_count]);
            for (parts) |*part| {
                part.from -|= @intCast(start);
                part.to -|= @intCast(start);
            }
            look.parts = parts.ptr;
        }
        // (A block is under its letter, "so that the character it overlaps with is not obscured", and a line over all: CSS UI 4 5.2.3.)
        const caret: ?platform.TextCaret = if (self.caret) |its| (if (its.where == .in_text and its.node.id == node.id) its else null) else null;
        const plain = text;
        const block: ?Block = if (caret) |its| (if (its.shape == .block) .{ .caret = its, .start = start } else null) else null;
        const is_marked = hasBackgrounds(&look);
        if (block != null and !is_marked) try self.caretIn(&plain, &font, self.tree.spaceOf(index), &block.?.caret, start);
        if (box_tree.Builder.isCombined(self.tree, index) and text.lines.len != 0) {
            // Writing Modes 4 9.1.3: "Otherwise, the UA may use any means to compress the text": it is made as narrow, where its font has no letters that are (box_tree.zig `fontsOfCombined`).
            const line = &text.lines[0];
            const wide = line.right - line.left;
            const square = text.style.font_size;
            if (wide > square and square > 0) {
                const by = square / wide;
                const left = (try self.placeOf(self.tree.get(index).parent)).x;
                const narrow: dl.Matrix = .{ .a = number(by), .b = 0, .c = 0, .d = 1, .e = number(left - line.left * by), .f = 0 };
                if (is_marked) return self.writeMarked(self.tree.spaceOf(index), narrow, &text, &font, text.style, &look, block);
                try self.to.add(.transform, narrow);
                try self.writeAlong(self.tree.spaceOf(index), &text, &font, text.style, &look);
                return self.to.pop();
            }
        }
        if (is_marked) try self.writeMarked(self.tree.spaceOf(index), null, &text, &font, text.style, &look, block) else try self.writeAlong(self.tree.spaceOf(index), &text, &font, text.style, &look);
        if (caret) |*its| if (its.shape != .block) try self.caretIn(&plain, &font, self.tree.spaceOf(index), its, start);
    }

    /// Whether nothing of `line` is in `area`, both as the lines have it.
    fn isBeside(line: *const page_text.Line, area: *const Rect) bool {
        return line.top + line.height < area.y or line.top > area.y + area.height or line.right < area.x or line.left > area.x + area.width;
    }

    /// `text`, whose places are as `space` sees them, where that has it on the page.
    fn writeAlong(self: *Painter, space: Turn, text: *page_text.Drawn, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error!void {
        try self.alongLines(space, text);
        try self.text.write(text, font, style, look);
        return self.alongPage(space);
    }

    /// Whether a part of the text has a background of its own.
    fn hasBackgrounds(look: *const platform.TextLook) bool {
        if (look.part_count != 0) for (look.parts.?[0..look.part_count]) |*part| if (part.background.alpha != 0) return true;
        return false;
    }

    /// Where a caret as large as a letter stands in a text with highlighted parts, which begins at byte `start` of its own.
    const Block = struct { caret: platform.TextCaret, start: usize };

    /// `text`, of which parts are highlighted: their backgrounds are over the letters beside them that hang over into them, and under their own (CSS Pseudo-Elements 4 3.6.1, where they are
    /// over all but positioned boxes, and 3.6.3; Chrome 159 the same, Firefox 162 and Safari 27.3 have them under all letters). A letter that ends where a background begins shares a pixel with
    /// it, and is seen there as it is beside an element's own background: over it. APPROXIMATION: a letter of another element that hangs over into one is over it. A line under all of the text
    /// goes on over the backgrounds. `narrow`: what the letters alone are under (`lettersOf`).
    noinline fn writeMarked(self: *Painter, space: Turn, narrow: ?dl.Matrix, text: *page_text.Drawn, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook, block: ?Block) Error!void {
        const plain = text.*;
        const backgrounds = try self.backgroundsOf(&plain, font, space, look.parts.?[0..look.part_count]);
        try self.turnLines(space, text);
        const placed = try self.text.placeLetters(text, font, style, look);
        const hanging = try self.text.hangingOf(text, placed, look, backgrounds);
        if (hanging) |which| {
            // (The caret is under its letter, which may be in no part, and over what is under that.)
            if (block) |*own| try self.caretIn(&plain, font, space, &own.caret, own.start);
            try self.writeShare(space, narrow, .hanging, which, text, placed, font, style, look);
        }
        for (backgrounds) |*own_background| {
            try self.to.add(.fill_rect, .{ .rect = own_background.rect, .paint = .of(own_background.color) });
            if (hanging == null or look.line_count == 0 and block == null) continue;
            try self.to.add(.clip_rect, .{ .shape = .{ .rect = own_background.rect } });
            if (block) |*own| try self.caretIn(&plain, font, space, &own.caret, own.start);
            if (!space.isNone()) try self.turnTo(space);
            try self.text.writeLinesUnder(own_background.row, text, placed, font, style, look);
            try self.alongPage(space);
            try self.to.pop();
        }
        if (hanging == null) if (block) |*own| try self.caretIn(&plain, font, space, &own.caret, own.start);
        try self.writeShare(space, narrow, if (hanging == null) .all else .others, hanging orelse &.{}, text, placed, font, style, look);
    }

    fn writeShare(self: *Painter, space: Turn, narrow: ?dl.Matrix, share: text_writer.Writer.Share, hanging: []const bool, text: *const page_text.Drawn, placed: anytype, font: *const text_metrics.Font, style: *const platform.LayoutStyle, look: *const platform.TextLook) Error!void {
        if (narrow) |matrix| try self.to.add(.transform, matrix);
        if (!space.isNone()) try self.turnTo(space);
        try self.text.writeParts(share, hanging, text, placed, font, style, look);
        try self.alongPage(space);
        if (narrow != null) try self.to.pop();
    }

    /// Where box `index` is for what its group is seen through. Of one with a clip path that goes on in the next column, or on the next sheet, that is where the whole of it would be, as the piece has it
    /// that is painted now: "the effect is as though the element were rendered with no breaks present, and then sliced by the breaks afterward" (CSS Fragmentation 3 5.4). So Safari 27.3; Chrome 160
    /// has the shape about each piece, and Firefox 162 a basic shape about the first one alone.
    fn placeInGroup(self: *Painter, index: Index) Error!Rect {
        const place = try self.placeOf(index);
        const box = self.tree.get(index);
        if (!box.style.clip_path or box.kind == .inline_box) return place;
        const pieces = self.tree.piecesOf(index) orelse return place;
        if (pieces.len < 2) return place;
        const places = try fragments.placesOf(self.tree, self.frame, index, self.scratch());
        // APPROXIMATION: one that is painted as one (`Copies.of`) is as high as its columns are far apart: none of it is missing, and its shape is not right.
        const copy = if (self.copy) |*own| (if (own.in_pieces) own else return unionOf(places)) else return unionOf(places);
        var n: usize = copy.n;
        if (copy.box != index) n = for (places, 0..) |one_, k| {
            const area = &self.copy_area;
            const x, const y = .{ one_.x + one_.width / 2, one_.y + one_.height / 2 };
            if (x >= area.x and x < area.x + area.width and y >= area.y and y < area.y + area.height) break k;
        } else return place;
        // ("box-decoration-break: clone".)
        if (box.style.frames_each_piece) return places[n];
        const space = self.tree.spaceOf(index);
        var out = seenFrom(space, places[n]);
        out.height = 0;
        for (places, 0..) |one_, k| {
            const height = seenFrom(space, one_).height;
            if (k < n) out.y -= height;
            out.height += height;
        }
        return space.rect(out);
    }

    /// Of an inline box on several lines, which is at `place` with all of them, its part on the first one: a clip path is about that (Chrome 160 and Firefox 162: WPT css/css-masking/clip-path/
    /// clip-path-reference-box-004.html).
    fn firstOf(self: *Painter, index: Index, place: Rect) Error!Rect {
        const box = self.tree.get(index);
        if (box.kind != .inline_box or box.fragment_count < 2 or !box.style.clip_path) return place;
        const pieces = try fragments.placesOf(self.tree, self.frame, index, self.scratch());
        return if (pieces.len == 0) place else pieces[0];
    }

    /// What comes is written as the lines have it that lie as `space` does, up to `alongPage`. Letters are turned to one side or the other and are never seen in a mirror, as `vertical-lr` would
    /// have them, whose tops are where the next line is (`Turn.overIsLast`): so the lines of `text`, which is one of these, are told from the other end there.
    fn alongLines(self: *Painter, space: Turn, text: *page_text.Drawn) Error!void {
        if (space.isNone()) return;
        try self.turnLines(space, text);
        return self.turnTo(space);
    }

    /// The lines of `text` as they are where the page is turned for them (`turnTo`), and how its letters lie there.
    fn turnLines(self: *Painter, space: Turn, text: *page_text.Drawn) Error!void {
        if (space.isNone()) return;
        if (space.overIsLast()) {
            const lines = try self.scratch().dupe(@TypeOf(text.lines[0]), text.lines);
            for (lines) |*line| line.top = -line.top - line.height;
            text.lines = lines;
        }
        _ = self.wayOf(space);
    }

    fn wayOf(self: *Painter, space: Turn) Turn {
        const way: Turn = if (space.overIsLast()) .{ .crosses = true, .from_right = true } else space;
        self.text.lies = if (!way.crosses) .level else if (way.from_below) .up else .down;
        return way;
    }

    fn turnTo(self: *Painter, space: Turn) Error!void {
        const way = self.wayOf(space);
        const across = way.point(.{ .x = 1 });
        const down = way.point(.{ .y = 1 });
        return self.to.add(.transform, .{ .a = number(across.x), .b = number(across.y), .c = number(down.x), .d = number(down.y), .e = 0, .f = 0 });
    }

    fn alongPage(self: *Painter, space: Turn) Error!void {
        if (space.isNone()) return;
        self.text.lies = .level;
        return self.to.pop();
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
                line.inset_percent = @splat(0);
                continue;
            };
            const font: text_metrics.Font = .of(tree.get(owner).style);
            line.ascent = font.ascent();
            line.descent = font.descent();
            if (own) |shift| if (self.shiftOf(owner)) |other| {
                line.below = other - shift;
            };
            // (Of one that is on several lines each piece of the text is as long as the piece of it.)
            if (!line.clones and (line.inset_percent[0] != 0 or line.inset_percent[1] != 0)) {
                const length = self.decorated(owner);
                for (&line.inset, &line.inset_percent) |*to, *percent| {
                    to.* += percent.* * length / 100;
                    percent.* = 0;
                }
            }
            for (0..2) |i| if (line.inset[i] != 0 or line.inset_percent[i] != 0) if (if (i == 0) !self.isOutermost(owner, index, .first) else !self.isOutermost(owner, index, .last)) {
                line.inset[i] = 0;
                line.inset_percent[i] = 0;
            };
        }
    }

    /// How long the lines of box `owner` are together: of a block, those of the texts in it that they are at.
    noinline fn decorated(self: *const Painter, owner: Index) f64 {
        const tree = self.tree;
        var length: f64 = 0;
        for (tree.fragmentsOf(tree.get(owner))) |*piece| length += piece.width;
        if (tree.get(owner).kind == .inline_box) return length;
        var at = owner;
        while (true) {
            const box = tree.get(at);
            const goes_in = at == owner or box.kind == .inline_box or box.inFlow() and box.isBlockLevel();
            if (box.kind == .text) for (tree.shownFragments(at)) |*piece| {
                length += piece.width;
            };
            if (goes_in and box.first_child != box_tree.none) {
                at = box.first_child;
                continue;
            }
            while (tree.get(at).next_sibling == box_tree.none) {
                if (at == owner) return length;
                at = tree.get(at).parent;
            }
            if (at == owner) return length;
            at = tree.get(at).next_sibling;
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

    /// The letters of other elements that stand right before `shown`, the text of box `index`, and right behind it, where one at that end of it may be joined to them: the layout has them joined
    /// (inline.zig `Collector.letter`, `emitEdge`).
    fn lettersBeside(self: *const Painter, index: Index, shown: []const u8) [3]u21 {
        if (shown.len == 0) return .{ 0, 0, 0 };
        var out: [3]u21 = .{ 0, 0, 0 };
        for (out[0..2], [_]bool{ false, true }) |*letter, is_behind| {
            if (joining.isJoining(endOf(shown, is_behind))) letter.* = self.letterBeside(index, is_behind, &out[2]);
        }
        return out;
    }

    /// The first character of `shown`, or its last one, that is no mark; 0 for none.
    fn endOf(shown: []const u8, is_last: bool) u21 {
        if (!is_last) {
            var at: usize = 0;
            while (at < shown.len) {
                const character = text_metrics.decoded(shown, &at);
                if (!joining.isTransparent(character)) return character;
            }
            return 0;
        }
        var from = shown.len;
        while (from != 0) {
            from -= 1;
            while (from != 0 and shown[from] & 0xC0 == 0x80) from -= 1;
            var end = from;
            const character = text_metrics.decoded(shown, &end);
            if (!joining.isTransparent(character)) return character;
        }
        return 0;
    }

    /// `farther` is told what stands before the letter, where that is a lam before the text (letters.zig `Letters.beside`).
    fn letterBeside(self: *const Painter, index: Index, is_behind: bool, farther: ?*u21) u21 {
        const tree = self.tree;
        const font = tree.fontOf(index);
        var at = index;
        while (true) {
            var next = self.neighbor(at, is_behind);
            if (next == box_tree.none) {
                const parent = tree.get(at).parent;
                if (parent == box_tree.none or tree.get(parent).kind != .inline_box or partsLetters(tree.get(parent))) return 0;
                at = parent;
                continue;
            }
            while (tree.get(next).kind == .inline_box) {
                const box = tree.get(next);
                if (partsLetters(box)) return 0;
                next = if (is_behind) box.first_child else box.last_child;
                if (next == box_tree.none) return 0;
            }
            if (tree.get(next).kind != .text) return 0;
            const other = tree.fontOf(next);
            if (other.face != font.face or other.size != font.size) return 0;
            const text = box_tree.shownOf(tree, self.reader, next);
            if (text.shown.len != 0) {
                const letter = endOf(text.shown, !is_behind);
                if (farther) |its| if (letter == joining.lam and !is_behind) {
                    const before = endOf(text.shown[0..std.mem.lastIndexOf(u8, text.shown, "\u{644}").?], true);
                    its.* = if (before != 0) before else self.letterBeside(next, false, null);
                };
                return letter;
            }
            at = next;
        }
    }

    /// The sibling before box `at`, or the one behind it.
    fn neighbor(self: *const Painter, at: Index, is_behind: bool) Index {
        const box = self.tree.get(at);
        if (is_behind) return box.next_sibling;
        if (box.parent == box_tree.none) return box_tree.none;
        var before: Index = box_tree.none;
        var child = self.tree.get(box.parent).first_child;
        while (child != at and child != box_tree.none) : (child = self.tree.get(child).next_sibling) before = child;
        return before;
    }

    /// Whether the letters on both sides of an edge of inline box `box` are shaped by themselves (inline.zig `emitEdge`).
    fn partsLetters(box: *const box_tree.Box) bool {
        const style = box.style;
        switch (style.unicode_bidi) {
            .isolate, .isolate_override, .plaintext => return true,
            .normal, .embed, .bidi_override => if (style.vertical_align.kind != .baseline or style.vertical_align.baseline != .auto) return true,
        }
        for (box.margin, box.border(), box.padding, 0..) |margin, border, padding, side| if (side % 2 == 1) {
            if (margin != 0 or border != 0 or padding != 0) return true;
        };
        return false;
    }

    /// Whether text box `index` is the first one with letters of `around`, or the last one. What is around a block begins and ends in it anew: a line is propagated to the inline boxes that
    /// the lines of each block are in (CSS Text Decoration 3 2.1), and an inline box that a block stands in has a part before it and a part behind it.
    fn isOutermost(self: *const Painter, around: Index, index: Index, which: enum { first, last }) bool {
        const tree = self.tree;
        var at = index;
        while (at != around) {
            const parent = tree.get(at).parent;
            if (parent == box_tree.none) return false;
            var is_behind = false;
            var before = false;
            var it = tree.children(parent);
            while (it.next()) |child| {
                if (child == at) {
                    if (which == .first) break;
                    is_behind = true;
                    continue;
                }
                if (which == .last and !is_behind) continue;
                const box = tree.get(child);
                if (!box.inFlow()) continue;
                if (box.isBlockLevel()) {
                    if (which == .last) break;
                    before = false;
                } else if (box.kind != .line_break and (box.kind != .text or tree.fragmentsOf(box).len != 0)) {
                    if (which == .last) return false;
                    before = true;
                }
            }
            if (before) return false;
            if (tree.get(parent).kind != .inline_box) return true;
            at = parent;
        }
        return true;
    }

    const Background = text_writer.Writer.Background;

    /// The backgrounds of the parts of a text that are highlighted: as high as its letters are, as an inline box's is.
    fn backgroundsOf(self: *Painter, text: *const page_text.Drawn, font: *const text_metrics.Font, space: Turn, parts: []const platform.TextPart) Error![]const Background {
        var out: std.ArrayList(Background) = .empty;
        for (parts) |*part| {
            if (part.background.alpha == 0) continue;
            for (text.lines, 0..) |*line, i| {
                const from, const to = .{ @max(part.from, line.first), @min(part.to, line.last) };
                if (from >= to) continue;
                const edges = text.edgesOn(line, from, to);
                const high = font.ascent() + font.descent();
                const top = if (space.overIsLast()) line.top + line.height - line.baseline - font.descent() else line.top + line.baseline - font.ascent();
                try out.append(self.scratch(), .{ .rect = rectOf(space.rect(.{ .x = edges[0], .y = top, .width = edges[1] - edges[0], .height = high })), .color = part.background, .row = i, .from = @min(edges[0], edges[1]), .to = @max(edges[0], edges[1]) });
            }
        }
        return out.items;
    }

    /// `caret` stands in `text`, which is all of its own from byte `start` on; in another part of that it is not painted here.
    fn caretIn(self: *Painter, text: *const page_text.Drawn, font: *const text_metrics.Font, space: Turn, caret: *const platform.TextCaret, start: usize) Error!void {
        if (caret.offset < start or text.lines.len == 0) return;
        const at = caret.offset - start;
        var own: usize = 0;
        while (own + 1 < text.lines.len and text.lines[own + 1].first <= at) own += 1;
        if (caret.upstream and own != 0 and text.lines[own].first == at) own -= 1;
        const line = &text.lines[own];
        // (What is behind the last letter of its line may be a space that nobody sees, or the next part of the text.)
        if (at > line.last and self.tree.text_cuts.count() != 0) return;
        const x = text.edgesOn(line, @min(at, line.last), @min(at, line.last))[0];
        const until: ?f64 = if (at < line.last and caret.until > caret.offset) text.edgesOn(line, @min(caret.until - start, line.last), @min(caret.until - start, line.last))[0] else null;
        const top = if (space.overIsLast()) line.top + line.height - line.baseline - font.descent() else line.top + line.baseline - font.ascent();
        return self.paintCaret(space, .{ .x = x, .y = top, .height = font.ascent() + font.descent() }, until, font, text.style.direction == .rtl);
    }

    /// `caret` stands beside box `index`, as high as that, or in it where it has nothing in it: as its first letter would.
    noinline fn caretBeside(self: *Painter, index: Index, caret: *const platform.TextCaret) Error!void {
        const box = self.tree.get(index);
        const font: text_metrics.Font = .of(box.style);
        const is_turned = box.style.direction == .rtl;
        const space = self.linesIn(index);
        var place = seenFrom(space, try self.placeOf(index));
        if (caret.where == .inside) {
            const border = space.sidesIn(f64, self.bordersOf(index));
            const padding = space.sidesIn(f64, self.paddingsOf(index));
            place.x += border[3] + padding[3];
            place.width = @max(0, place.width - border[1] - border[3] - padding[1] - padding[3]);
            const high = font.ascent() + font.descent();
            place.y += border[0] + padding[0] + style_mod.leadingAbove(style_mod.lineHeight(box.style, font) - high);
            place.height = high;
        }
        const is_right = (caret.where == .behind) != is_turned;
        place.x += if (is_right) place.width else 0;
        place.width = 0;
        return self.paintCaret(space, place, null, &font, is_turned);
    }

    /// The caret is painted: at `at`, which is as high as the letters there, before a letter that ends at `until`. The width of a block and of an underscore "should be the advance measure of the
    /// next visible character after the insertion point, or 1ch if there is no next visible character"; how thick a bar and an underscore are is ours to say (CSS UI 4 5.2.3).
    fn paintCaret(self: *Painter, space: Turn, at: Rect, until: ?f64, font: *const text_metrics.Font, is_turned: bool) Error!void {
        const caret = self.caret orelse return;
        self.caret = null;
        var place = at;
        if (caret.shape == .bar) {
            place.width = 1;
        } else {
            const wide = font.width("0");
            const end = until orelse at.x + if (is_turned) -wide else wide;
            place.x, place.width = .{ @min(at.x, end), @abs(end - at.x) };
            if (caret.shape == .underscore) {
                place.height = @max(1, @round(at.height / 16));
                place.y = at.y + if (space.overIsLast()) 0 else at.height - place.height;
            }
        }
        try self.to.add(.fill_rect, .{ .rect = rectOf(space.rect(place)), .paint = .of(caret.color) });
    }

    /// Whose style the letters of text box `index` have: a Text's, or the element's or the pseudo-element's that they were generated for.
    fn whoSays(self: *const Painter, index: Index) platform.LayoutNode {
        var at = self.tree.letterAround(index) orelse index;
        while (at != box_tree.none) : (at = self.tree.get(at).parent) if (self.tree.get(at).node.id != 0) return self.tree.get(at).node;
        return .none;
    }

    /// The text of box `index` where it is drawn, without what of it is behind a "…" (page_text.zig `Cuts`). Its letters are the source's until that is asked for another text, so they are the last thing
    /// that is asked for: where the lines are cut off is of all the texts on them.
    fn drawnText(self: *Painter, index: Index) Error!page_text.Drawn {
        try self.cutLines(index);
        var text: page_text.Drawn = try .of(.{ .tree = self.tree, .frame = self.frame, .reader = self.reader }, index);
        self.cuts.apply(index, &text);
        return text;
    }

    /// What is in `box`, of `order`, is painted once more: the "…" at the end of its lines too.
    fn cutsAgain(self: *Painter, order: []const Index, box: Index) void {
        if (self.cuts.blocks.count() == 0) return;
        for (order) |index| if (self.cuts.linesOf(index)) |block| if (isIn(self.tree, block, box)) {
            _ = self.cuts.blocks.remove(block);
        };
    }

    /// The lines that `index` is on are cut off where they are to be, and end with what they end with then, in the letters of their block.
    fn cutLines(self: *Painter, index: Index) Error!void {
        const cuts = &self.cuts;
        const block = try cuts.blockOf(index) orelse return;
        const tree = self.tree;
        // (A block without a node is around the lines of the element that it is in.)
        const own = if (tree.get(block).node.id == 0 and tree.get(block).parent != box_tree.none) tree.get(block).parent else block;
        const cuts_off = tree.get(own).style.overflow_x != .visible;
        if (!cuts_off and tree.suppressed.count() == 0) return;
        const ask_look = self.reader.source.textLook orelse return;
        var look: platform.TextLook = .{};
        const is_seen = ask_look(self.reader.source.context, self.whoSays(own), &look);
        const cut_end = if (cuts_off) try self.kept.dupe(u8, look.cut_end.slice()) else "";
        const clamp_end = try self.kept.dupe(u8, look.clamp_end.slice());
        if (cut_end.len == 0 and clamp_end.len == 0) return;
        const space = self.linesIn(block);
        const place = seenFrom(space, try self.placeOf(block));
        const border = space.sidesIn(f64, self.bordersOf(block));
        const padding = space.sidesIn(f64, self.paddingsOf(block));
        try cuts.read(block, place.x + border[3] + padding[3], place.x + place.width - border[1] - padding[1], cut_end, clamp_end, look.clamps_by_letter);
        if (!is_seen or cuts.ends.items.len == 0) return;
        const style = tree.get(block).style;
        const font: text_metrics.Font = .of(style);
        // (The lines under the text of the block are under this too: the letters that it stands for have them.)
        look.part_count = 0;
        look.emphasis = 0;
        for (cuts.ends.items) |*end| {
            var line: page_text.Drawn = try .writtenBothWays(end.text, style, end.x, end.y, style.direction == .rtl, self.scratch());
            if (self.is_mask) try self.stencil(space, &line, &font, style) else try self.writeAlong(space, &line, &font, style, &look);
        }
    }
};

const number = text_writer.number;
const rectOf = text_writer.rectOf;
