//! A page on sheets of paper (protocol 6.9 `printList`; CSS Paged Media 3; GitHub #717).
//!
//! A SHEET IS A COLUMN. What is on paper is a layout of its own, made for that and thrown away: the page as wide as what is printed on one sheet, in one container of columns as
//! high as that, one below the other. So breaks, `orphans`, `widows`, boxes in pieces and all that goes on beside them are those of columns.zig, and here is only what paper has
//! of its own:
//!
//! - Two boxes of nobody's around the root element (`put`). The outer one is the container of columns. The inner one holds what the initial containing block does, so that a box 2,000 px
//!   down is on the third sheet; what is placed by its bottom is placed on the first one.
//! - What a browser parts on paper alone: a scroll container, for nobody can scroll there.
//! - What is seen more than once (`Copies`): a fixed box, on every sheet, the header and the footer of a table, on each that it is on, and what is higher than a sheet and has no place for a break, a picture mostly, or a line, which goes on in the next one.
//!
//! Blink's fragmentainers are the page areas of a PaginatedRootLayoutAlgorithm (pagination_utils.cc), Gecko's an nsPageSequenceFrame with an nsPageFrame for each; both repeat fixed boxes, and move a
//! picture that is too high for a sheet to one of its own and go on below its last piece. WebKit cuts the page where it has laid it out as on a screen (RenderView::computePageRects
//! is asked how high a sheet is while that is done).

const std = @import("std");
const dropping = @import("dropping");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");
const moves = @import("moved.zig");

const Allocator = std.mem.Allocator;
const tiny = @import("column_units.zig").tiny;
/// As many sheets as what is moved may come to: where a page ends that goes on without an end (column_breaks.zig `most_columns`).
const most = 10_000;
const Index = box_tree.Index;
const LayoutStyle = platform.LayoutStyle;
const Rect = platform.Rect;
const Tree = box_tree.Tree;

/// What a tree has that is laid out for paper.
pub const Sheets = struct {
    /// Who asks says how large they are, and which of its pages is on which.
    asked: platform.PrintSheet,
    /// How many px of the page one of those is.
    times: f64 = 1,
    source: *const platform.LayoutSource,
    /// Who has the memory of the lists.
    allocator: Allocator,
    /// The two boxes around the root element's.
    container: Index = box_tree.none,
    page: Index = box_tree.none,
    /// How many there are.
    count: u32 = 1,
    /// Those that are begun.
    all: std.ArrayList(Sheet) = .empty,
    /// What the boxes say of the pages that they are on, as far as somebody asked (`nameOf`).
    names: std.AutoHashMapUnmanaged(Index, u32) = .empty,
    /// The blocks that a sheet begins with because somebody asks for that: no float of the sheet before is beside them (`findBegins`).
    begins: std.AutoHashMapUnmanaged(Index, void) = .empty,
    tall: std.AutoArrayHashMapUnmanaged(Index, Tall) = .empty,
    /// What stands on lines one of which is higher than a sheet: on which sheets, and where the layout has what is there.
    lined: std.AutoArrayHashMapUnmanaged(Index, std.ArrayList(Slice)) = .empty,
    /// The boxes that `position: relative` or a transform moves over an end of their sheet, each the outermost one: on which sheets, and that where the layout has it (`findMoved`).
    moved: std.AutoArrayHashMapUnmanaged(Index, std.ArrayList(Slice)) = .empty,
    /// The headers and the footers of tables that are said again, and how much further down or up each time.
    headers: std.AutoArrayHashMapUnmanaged(Index, std.ArrayList(f64)) = .empty,

    const Sheet = struct { page: platform.PrintPage, printed: platform.PrintedSheet, above: f64 };

    /// What is higher than a sheet has room for and is not parted, or stands over the top of its sheet: which one it begins on, how many it goes on in, and on which one the layout has it.
    pub const Tall = struct { first: u32, more: u32, at: u32 };

    /// Sheet `sheet` has what of a line goes on there that is on sheet `at` in the layout.
    pub const Slice = struct {
        at: u32,
        sheet: u32,
        /// From where to where that is in the layout, down the page: of a box with a piece on each sheet the next one's may be as near.
        from: f64 = -std.math.inf(f64),
        to: f64 = std.math.inf(f64),
    };

    pub fn deinit(self: *Sheets) void {
        self.all.deinit(self.allocator);
        self.names.deinit(self.allocator);
        self.begins.deinit(self.allocator);
        self.tall.deinit(self.allocator);
        for (self.headers.values()) |*all| all.deinit(self.allocator);
        for (self.lined.values()) |*all| all.deinit(self.allocator);
        self.lined.deinit(self.allocator);
        self.headers.deinit(self.allocator);
        self.forgetMoved();
        self.moved.deinit(self.allocator);
    }

    /// The layout begins again.
    pub fn begin(self: *Sheets) void {
        self.container, self.page = .{ box_tree.none, box_tree.none };
        dropping.all(&self.all);
        dropping.all(&self.names);
        dropping.all(&self.begins);
        self.fill();
    }

    pub fn width(self: *const Sheets) f64 {
        return self.asked.width * self.times;
    }

    pub fn window(self: *const Sheets) platform.Size {
        return .{ .width = self.asked.window.width * self.times, .height = self.asked.window.height * self.times };
    }

    pub fn repeat(self: *Sheets, header: Index, by: f64) Allocator.Error!void {
        const entry = try self.headers.getOrPut(self.allocator, header);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.append(self.allocator, by);
    }

    /// (The tops are as far from one another whatever there is between them.)
    pub fn step(self: *const Sheets) f64 {
        return self.asked.step * self.times;
    }

    /// Sheet `n` begins with something of the page called `printed.name`. `is_sure`: whatever was said of it, and of those behind it, by what is beside that.
    pub fn open(self: *Sheets, n: u32, printed: platform.PrintedSheet, is_sure: bool) Allocator.Error!void {
        if (n < self.all.items.len) {
            if (!is_sure) return;
            dropping.from(&self.all, n);
        }
        while (self.all.items.len < n) try self.append(self.goesOn());
        try self.append(printed);
    }

    fn append(self: *Sheets, printed: platform.PrintedSheet) Allocator.Error!void {
        const n: u32 = @intCast(self.all.items.len);
        try self.all.append(self.allocator, .{ .page = self.look(n, &printed), .printed = printed, .above = self.heightBefore(n) });
    }

    /// One that goes on from the last one that is begun.
    fn goesOn(self: *const Sheets) platform.PrintedSheet {
        const all = self.all.items;
        return .{ .name = if (all.len == 0) 0 else all[all.len - 1].printed.name };
    }

    fn look(self: *const Sheets, n: u32, printed: *const platform.PrintedSheet) platform.PrintPage {
        var out: platform.PrintPage = .{ .height = self.asked.height, .is_right = n % 2 == 0 };
        if (self.asked.look) |ask| ask(self.asked.context, n, printed, &out);
        out.height *= self.times;
        for (&out.around) |*more| more.* *= self.times;
        return out;
    }

    fn pageOf(self: *const Sheets, n: u32) platform.PrintPage {
        return if (n < self.all.items.len) self.all.items[n].page else self.look(n, &self.goesOn());
    }

    pub fn heightOf(self: *const Sheets, n: u32) f64 {
        return self.pageOf(n).height;
    }

    /// Of all sheets before number `n` together.
    pub fn heightBefore(self: *const Sheets, n: u32) f64 {
        const all = self.all.items;
        if (n < all.len) return all[n].above;
        if (all.len == 0) return 0;
        var out = all[all.len - 1].above + all[all.len - 1].page.height;
        for (all.len..n) |k| out += self.look(@intCast(k), &self.goesOn()).height;
        return out;
    }

    /// Sheet `n`, the last one that is begun, is empty, for the next one is to be a left one or a right one ("a blank page", CSS Paged Media 3 4.2.3).
    pub fn leaveBlank(self: *Sheets, n: u32) void {
        const own = &self.all.items[n];
        own.printed.is_blank = true;
        own.printed.begins = 0;
        own.page = self.look(n, &own.printed);
    }

    pub fn isRight(self: *const Sheets, n: u32) bool {
        return self.pageOf(n).is_right;
    }

    /// Something stands on sheet `n`.
    pub fn uses(self: *Sheets, n: u32) void {
        self.count = @max(self.count, n + 1);
    }

    pub fn keepTall(self: *Sheets, index: Index, first: u32, last: u32, at: u32) Allocator.Error!void {
        try self.tall.put(self.allocator, index, .{ .first = first, .more = last - first, .at = at });
        self.uses(last);
    }

    /// Box `index` stands on lines that are on these sheets.
    pub fn keepLines(self: *Sheets, index: Index, slices: []const Slice) Allocator.Error!void {
        const entry = try self.lined.getOrPut(self.allocator, index);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        dropping.all(entry.value_ptr);
        try entry.value_ptr.appendSlice(self.allocator, slices);
        for (slices) |*one| self.uses(one.sheet);
    }

    fn forgetMoved(self: *Sheets) void {
        for (self.moved.values()) |*all| all.deinit(self.allocator);
        dropping.all(&self.moved);
    }

    /// The layout is done: what `position: relative` and the transforms move goes on on the sheets that it comes to, and there are as many as that takes, as Chrome 160, Firefox 162 and Safari 27.3
    /// print it. (CSS Overflow 3 2.2 counts a box where it is moved to, and CSS Paged Media 3 says nothing of it.)
    ///
    /// APPROXIMATION: a box that is transformed and on several sheets stays within what each of its pieces has there, and the borders of a table that collapse are where nothing moved it.
    pub fn findMoved(self: *Sheets, tree: *const Tree, frame: fragments.Frame) Allocator.Error!void {
        if (!tree.any_moved and tree.offsets.count() == 0) return;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        var finder: Finder = .{ .sheets = self, .tree = tree, .frame = frame, .gap = self.gap(), .scratch = arena.allocator() };
        var left: std.ArrayList(Index) = .empty;
        try left.append(self.allocator, self.page);
        defer left.deinit(self.allocator);
        while (left.pop()) |index| {
            defer _ = arena.reset(.retain_capacity);
            if (!try finder.look(index)) continue;
            var it = tree.children(index);
            while (it.next()) |child| try left.append(self.allocator, child);
        }
    }

    const Finder = struct {
        sheets: *Sheets,
        tree: *const Tree,
        frame: fragments.Frame,
        gap: f64,
        /// For one box.
        scratch: Allocator,

        /// Whether what is in box `index` is to be looked at too, and is not done with it.
        fn look(self: *Finder, index: Index) Allocator.Error!bool {
            const tree = self.tree;
            const box = tree.get(index);
            if (box.out_of_flow == .fixed) return false;
            const is_parted = if (tree.piecesOf(index)) |pieces| pieces.len > 1 else false;
            // (Down the page: to the side it stays on its sheet.)
            const down = self.movedDown(index);
            const clips = fragments.clipsAt(tree, index)[if (tree.page.crosses) 0 else 1] or fragments.isScrollContainer(tree, index);
            if (box.isTransformed() or clips or self.sheets.tall.contains(index)) {
                // All of it is moved as one; and what is moved in a box that clips it does not leave that.
                if (!is_parted and (box.isTransformed() or down != 0)) if (try self.reachOf(index, down)) |found| {
                    const slices = try self.slicesOf(&.{found});
                    if (slices.len != 0) {
                        const entry = try self.sheets.moved.getOrPutValue(self.sheets.allocator, index, .empty);
                        try entry.value_ptr.appendSlice(self.sheets.allocator, slices);
                        for (slices) |*one| self.sheets.uses(one.sheet);
                    }
                };
                return false;
            }
            if (down == 0 or self.sheets.lined.contains(index)) return true;
            var places: std.ArrayList(Place) = .empty;
            for (try fragments.placesOf(tree, self.frame, index, self.scratch)) |place| {
                const own = self.sheets.offPaper(tree, place);
                if (own.width > 0 and own.height > 0) try places.append(self.scratch, .{ .from = own.y, .to = own.y + own.height, .at = self.sheets.nearestTo(own.y - down, self.gap) });
            }
            const slices = try self.slicesOf(places.items);
            if (slices.len != 0) try self.sheets.keepLines(index, slices);
            return true;
        }

        /// From where to where something is, as the lines of the page have it, and the sheet that it would be on if nothing moved it.
        const Place = struct { from: f64, to: f64, at: u32 };

        /// By how much `position: relative` has box `index` further down the page, with all that it is in.
        fn movedDown(self: *const Finder, index: Index) f64 {
            const tree = self.tree;
            if (tree.offsets.count() == 0) return 0;
            var by: platform.Point = .{};
            var at = index;
            while (at != box_tree.none) : (at = tree.containingBlock(at)) {
                const own = tree.relativeOffsetOf(at);
                by = .{ .x = by.x + own.x, .y = by.y + own.y };
            }
            const none = self.sheets.offPaper(tree, .{});
            return self.sheets.offPaper(tree, .{ .x = by.x, .y = by.y }).y - none.y;
        }

        /// Around all that is seen of box `index` and of what goes with it. Null: nothing has a size, or it would be on several sheets.
        fn reachOf(self: *const Finder, index: Index, down: f64) Allocator.Error!?Place {
            const tree = self.tree;
            const matrices: moves.Matrices = .{ .tree = tree, .frame = self.frame };
            var at: ?u32 = null;
            var out: ?[2]f64 = null;
            var left: std.ArrayList(Index) = .empty;
            try left.append(self.scratch, index);
            while (left.pop()) |one| {
                for (try fragments.placesOf(tree, self.frame, one, self.scratch)) |place| {
                    const sheet = self.sheets.nearestTo(self.sheets.offPaper(tree, place).y - down, self.gap);
                    if (at != null and at.? != sheet) return null;
                    at = sheet;
                    if (!(place.width > 0 and place.height > 0)) continue;
                    const seen = self.sheets.offPaper(tree, matrices.seen(one, place));
                    if (!std.math.isFinite(seen.y + seen.height)) continue;
                    const was = out orelse .{ seen.y, seen.y + seen.height };
                    out = .{ @min(was[0], seen.y), @max(was[1], seen.y + seen.height) };
                }
                if (fragments.clipsAt(tree, one)[if (tree.page.crosses) 0 else 1] or fragments.isScrollContainer(tree, one)) continue;
                var it = tree.children(one);
                while (it.next()) |child| if (tree.isHeldIn(child, index)) try left.append(self.scratch, child);
            }
            const all = out orelse return null;
            return .{ .from = all[0], .to = all[1], .at = at.? };
        }

        /// The sheets that these come to. None, where each stays on its own.
        fn slicesOf(self: *const Finder, places: []const Place) Allocator.Error![]const Slice {
            const sheets = self.sheets;
            var out: std.ArrayList(Slice) = .empty;
            var leaves = false;
            for (places) |*place| {
                const top = sheets.areaOf(place.at).y;
                if (place.from >= top - tiny and place.to <= top + sheets.heightOf(place.at) + tiny) {
                    try self.add(&out, place, place.at);
                    continue;
                }
                leaves = true;
                // How far down it is below all sheets before the first one: nothing is between two of them.
                const from = sheets.heightBefore(place.at) + place.from - top;
                const to = from + place.to - place.from;
                var above: f64 = 0;
                for (0..most) |sheet| {
                    if (above >= to - tiny) break;
                    above += sheets.heightOf(@intCast(sheet));
                    if (above > from + tiny) try self.add(&out, place, @intCast(sheet));
                }
            }
            return if (leaves) out.items else &.{};
        }

        fn add(self: *const Finder, out: *std.ArrayList(Slice), place: *const Place, sheet: u32) Allocator.Error!void {
            // (What sticks out of it goes on as far as anything does.)
            const from, const to = .{ place.from - self.gap / 2, place.to + self.gap / 2 };
            var k = out.items.len;
            while (k > 0 and out.items[k - 1].at == place.at) {
                k -= 1;
                const own = &out.items[k];
                if (own.sheet != sheet) continue;
                own.from, own.to = .{ @min(own.from, from), @max(own.to, to) };
                return;
            }
            try out.append(self.scratch, .{ .at = place.at, .sheet = sheet, .from = from, .to = to });
        }
    };

    /// How much further down what goes on on sheet `sheet` is there than in the layout, which has it on sheet `at`: nothing is between two sheets in what nobody parts.
    fn between(self: *const Sheets, at: u32, sheet: u32) f64 {
        return self.areaOf(sheet).y - self.areaOf(at).y - (self.heightBefore(sheet) - self.heightBefore(at));
    }

    /// How far to the right anything goes that is on a sheet: how wide a window would have to be that shows all of it.
    pub fn reach(self: *const Sheets, tree: *Tree) f64 {
        const own = fragments.scrollingArea(tree, self.container);
        return @max(self.width(), if (tree.page.crosses) own[1] else own[0]);
    }

    /// How much is between two sheets at the least: what stands out of one by more than half of it belongs to the next.
    pub fn gap(self: *const Sheets) f64 {
        var highest: f64 = 0;
        for (self.all.items) |*own| highest = @max(highest, own.page.height);
        return self.step() - highest;
    }

    /// The sheets that what goes from `from` to `to` is on, as the lines of the page have it: the first, and the one behind the last. `own_gap`: `gap`.
    pub fn sheetsOf(self: *const Sheets, from: f64, to: f64, own_gap: f64) [2]u32 {
        return .{ self.nearestTo(from, own_gap), self.nearestTo(@max(from, to), own_gap) + 1 };
    }

    fn nearestTo(self: *const Sheets, y: f64, own_gap: f64) u32 {
        const n = @floor((y + own_gap / 2) / self.step());
        return if (n > 0) @intFromFloat(@min(n, @as(f64, @floatFromInt(self.count - 1)))) else 0;
    }

    /// What is printed on of sheet `n`, as the lines of the page have it.
    pub fn areaOf(self: *const Sheets, n: u32) Rect {
        return .{ .y = @as(f64, @floatFromInt(n)) * self.step(), .width = self.width(), .height = self.heightOf(n) };
    }

    /// The outermost box that is on several sheets as it is, parted by none, and that box `index` is, or that holds it.
    pub fn tallAround(self: *const Sheets, tree: *const Tree, index: Index) ?Tall {
        if (self.tall.count() == 0) return null;
        var out: ?Tall = null;
        var at = index;
        while (at != box_tree.none) : (at = tree.containingBlock(at)) if (self.tall.get(at)) |own| {
            out = own;
        };
        return out;
    }

    /// `rect` of box `index`, where it is on the sheets, as far down the page as it is there: below all that the sheets before have room for.
    pub fn downPage(self: *const Sheets, tree: *const Tree, index: Index, rect: Rect) Rect {
        // (Nothing is between two sheets in what goes on from one to the next as it is.)
        if (self.tallAround(tree, index)) |tall| return .{ .x = rect.x, .y = rect.y + self.heightBefore(tall.at) - self.areaOf(tall.at).y, .width = rect.width, .height = rect.height };
        const from = self.downTo(rect.y);
        if (self.lined.contains(index)) return .{ .x = rect.x, .y = from, .width = rect.width, .height = rect.height };
        return .{ .x = rect.x, .y = from, .width = rect.width, .height = self.downTo(rect.y + rect.height) - from };
    }

    fn downTo(self: *const Sheets, y: f64) f64 {
        const n: u32 = @intFromFloat(std.math.clamp(@floor(y / self.step()), 0, @as(f64, @floatFromInt(self.count - 1))));
        return self.heightBefore(n) + y - @as(f64, @floatFromInt(n)) * self.step();
    }

    /// They are filled, for the first time or once more (root.zig `placeByAnchors`).
    pub fn fill(self: *Sheets) void {
        self.count = 1;
        dropping.all(&self.tall);
        for (self.headers.values()) |*all| dropping.all(all);
        for (self.lined.values()) |*all| dropping.all(all);
        self.forgetMoved();
    }

    /// `rect` of the page's lines as it lies in the list.
    pub fn onPaper(self: *const Sheets, tree: *const Tree, rect: Rect) Rect {
        var out = tree.page.rect(rect);
        const corner = tree.page.corner(self.window());
        out.x += corner.x;
        out.y += corner.y;
        return out;
    }

    /// The other way: what is at `rect` in the list, as the page's lines have it.
    pub fn offPaper(self: *const Sheets, tree: *const Tree, rect: Rect) Rect {
        const corner = tree.page.corner(self.window());
        const own: Rect = .{ .x = rect.x - corner.x, .y = rect.y - corner.y, .width = rect.width, .height = rect.height };
        return if (tree.page.isNone()) own else tree.page.back().rect(own);
    }

    /// Where the page's own background is on sheet `n`, in the list.
    pub fn canvasOf(self: *const Sheets, tree: *const Tree, n: u32) Rect {
        const around = self.pageOf(n).around;
        const own = self.onPaper(tree, self.areaOf(n));
        return .{ .x = own.x - around[3], .y = own.y - around[0], .width = own.width + around[1] + around[3], .height = own.height + around[0] + around[2] };
    }

    /// All that is seen of any.
    pub fn canvas(self: *const Sheets, tree: *const Tree) Rect {
        const first = self.canvasOf(tree, 0);
        var from: [2]f64 = .{ first.x, first.y };
        var to = from;
        for (0..self.count) |n| {
            const own = self.canvasOf(tree, @intCast(n));
            from = .{ @min(from[0], own.x), @min(from[1], own.y) };
            to = .{ @max(to[0], own.x + own.width), @max(to[1], own.y + own.height) };
        }
        return .{ .x = from[0], .y = from[1], .width = to[0] - from[0], .height = to[1] - from[1] };
    }

    /// All of them are full.
    pub fn tellAll(self: *Sheets, tree: *const Tree) Allocator.Error!void {
        while (self.all.items.len < self.count) try self.append(self.goesOn());
        if (self.asked.tell) |tell| for (self.all.items[0..self.count], 0..) |*own, n| {
            own.printed.area = self.onPaper(tree, self.areaOf(@intCast(n)));
            tell(self.asked.context, @intCast(n), &own.printed);
        };
    }

    /// The boxes behind a break that is asked for: the page is laid out in one column before it is parted, where a float of one sheet would be beside what the next one begins with.
    fn findBegins(self: *Sheets, tree: *const Tree) Allocator.Error!void {
        for (0..tree.boxes.items.len) |i| {
            const around = tree.get(@intCast(i));
            if (around.kind != .block and around.kind != .anonymous_block or around.isItemContainer()) continue;
            var above: Index = box_tree.none;
            var it = tree.children(@intCast(i));
            while (it.next()) |child| {
                const own = tree.get(child);
                if (!own.inFlow()) continue;
                if (own.kind != .block and own.kind != .anonymous_block) break;
                defer above = child;
                if (above == box_tree.none) continue;
                if (asks(tree, above, .last) or asks(tree, child, .first) or try self.nameAt(tree, above, .last) != try self.nameAt(tree, child, .first)) try self.begins.put(self.allocator, child, {});
            }
        }
    }

    const End = enum { first, last };

    /// The first block in box `index`, or the last one, if it has blocks in it.
    fn inner(tree: *const Tree, index: Index, which: End) ?Index {
        const box = tree.get(index);
        if (box.kind != .block or box.isItemContainer() or box.part() != .none) return null;
        var found: ?Index = null;
        var it = tree.children(index);
        while (it.next()) |child| {
            const own = tree.get(child);
            if (!own.inFlow()) continue;
            if (own.kind != .block and own.kind != .anonymous_block) return null;
            found = child;
            if (which == .first) break;
        }
        return found;
    }

    fn asks(tree: *const Tree, index: Index, which: End) bool {
        var at: ?Index = index;
        while (at) |own| : (at = inner(tree, own, which)) {
            const style = tree.get(own).style;
            switch (if (which == .first) style.break_before else style.break_after) {
                .always, .page, .left, .right => return true,
                else => {},
            }
        }
        return false;
    }

    fn nameAt(self: *Sheets, tree: *const Tree, index: Index, which: End) Allocator.Error!u32 {
        if (self.source.pageName == null) return 0;
        var at = index;
        while (inner(tree, at, which)) |own| at = own;
        return self.nameOf(tree, at);
    }

    /// Of which pages box `index` is (CSS Paged Media 3 8.1): "if the value is auto, the used value is the value specified on its nearest ancestor with a non-auto value", or none's. The property is of
    /// "boxes that create class A break points": blocks in the flow of others.
    pub fn nameOf(self: *Sheets, tree: *const Tree, index: Index) Allocator.Error!u32 {
        const ask = self.source.pageName orelse return 0;
        var at = index;
        const name = while (at != self.page and at != box_tree.none) : (at = tree.get(at).parent) {
            if (self.names.get(at)) |known| break known;
            const box = tree.get(at);
            if (box.kind != .block or box.node_kind != .element or !box.inFlow() or box.style.display.box == .internal) continue;
            if (box.parent != box_tree.none and tree.get(box.parent).isItemContainer()) continue;
            const said = ask(self.source.context, box.node);
            if (said != 0) break said;
        } else 0;
        const ends = at;
        at = index;
        while (at != ends) : (at = tree.get(at).parent) try self.names.put(self.allocator, at, name);
        if (ends != self.page and ends != box_tree.none) try self.names.put(self.allocator, ends, name);
        return name;
    }
};

/// What is painted more than once: on paper what is on several sheets, and anywhere a box in several columns whose pieces a transform moves each by itself.
pub const Copies = struct {
    tree: *const Tree,
    /// Null: it is no paper.
    sheets: ?*const Sheets,

    /// That is box `box`, with what is in it, on `count` of them; `tall` where it goes on from one to the next, and else it is the same on each: a fixed one on all, and one `down` so far.
    /// `in_pieces`: each time what is of it in one of its columns.
    pub const Many = struct {
        box: Index,
        count: u32,
        tall: ?Sheets.Tall = null,
        /// What stands on lines that go on from sheet to sheet: one for each of these.
        slices: ?[]const Sheets.Slice = null,
        down: ?[]const f64 = null,
        in_pieces: bool = false,

        /// Whether it is known on which sheet each is (`sheetOf`).
        pub fn isOfSheets(self: *const Many) bool {
            return !self.in_pieces and self.down == null;
        }

        /// On which sheet number `n` is.
        pub fn sheetOf(self: *const Many, n: u32) u32 {
            if (self.slices) |slices| return slices[n].sheet;
            return n + if (self.tall) |tall| tall.first else 0;
        }
    };

    /// Number `n` of box `box`: how far it is from where the layout has it, and what is seen of that; null: all of it.
    /// `is_tall`: what of the box is on other sheets is not on this one.
    pub const One = struct { box: Index, n: u32, by: platform.Point = .{}, area: ?Rect = null, in_pieces: bool = false, is_tall: bool = false };

    /// "Such effects are applied per fragment: for example, rotation applied to a fragmented box will calculate a rotation origin for each fragment and independently rotate that fragment around its
    /// origin" (CSS Fragmentation 3 5.5): the outermost such box that box `index` is in, or is. So is one with a clip path, whose piece in the next column would be seen through what the path leaves
    /// of the one before.
    fn movedInPieces(self: Copies, index: Index) ?Many {
        const tree = self.tree;
        if (!tree.any_moved and !tree.has_clip_paths or tree.pieces.count() == 0) return null;
        var out: ?Many = null;
        var at = index;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            // APPROXIMATION: one in more than 256 columns or on more sheets is moved as one.
            if (tree.get(at).isTransformed() or tree.get(at).style.clip_path) if (tree.piecesOf(at)) |pieces| if (pieces.len > 1 and pieces.len <= 256) {
                out = .{ .box = at, .count = @intCast(pieces.len), .in_pieces = true };
            };
            if (tree.get(at).isTopLayer()) break;
        }
        return out;
    }

    pub fn of(self: Copies, index: Index) ?Many {
        const sheets = self.sheets orelse return self.movedInPieces(index);
        return self.onSheets(sheets, index) orelse self.movedInPieces(index);
    }

    fn onSheets(self: Copies, sheets: *const Sheets, index: Index) ?Many {
        const tree = self.tree;
        const has_tall = sheets.tall.count() != 0;
        const has_headers = sheets.headers.count() != 0;
        const has_lined = sheets.lined.count() != 0;
        const has_moved = sheets.moved.count() != 0;
        if (!tree.has_fixed and !has_tall and !has_headers and !has_lined and !has_moved) return null;
        var out: ?Many = null;
        if (has_lined) if (sheets.lined.get(index)) |all| if (all.items.len != 0) {
            out = .{ .box = index, .count = @intCast(all.items.len), .slices = all.items };
        };
        var at = index;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            const is_top = tree.get(at).isTopLayer();
            if (tree.get(at).out_of_flow == .fixed) out = .{ .box = at, .count = sheets.count };
            if (out) |*many| if (many.slices == null) if (is_top) break else continue;
            if (has_tall) if (sheets.tall.get(at)) |tall| if (tree.isHeldIn(index, at)) {
                out = .{ .box = at, .count = tall.more + 1, .tall = tall };
            };
            if (has_headers) if (sheets.headers.get(at)) |all| if (all.items.len != 0 and tree.isHeldIn(index, at)) {
                out = .{ .box = at, .count = @intCast(all.items.len + 1), .down = all.items };
            };
            if (has_moved) if (sheets.moved.get(at)) |all| if (all.items.len != 0 and tree.isHeldIn(index, at)) {
                out = .{ .box = at, .count = @intCast(all.items.len), .slices = all.items };
            };
            if (is_top) break;
        }
        return out;
    }

    pub fn one(self: Copies, many: Many, n: u32) One {
        if (many.in_pieces) return .{ .box = many.box, .n = n, .in_pieces = true };
        const sheets = self.sheets.?;
        const sheet = if (many.isOfSheets()) many.sheetOf(n) else 0;
        const at: ?u32 = if (many.slices) |slices| slices[n].at else if (many.tall) |tall| tall.at else null;
        const down = if (many.down) |all| (if (n == 0) 0 else all[n - 1]) else if (at) |own| sheets.between(own, sheet) else @as(f64, @floatFromInt(n)) * sheets.step();
        const by = self.tree.page.rect(.{ .y = down });
        const area: ?Rect = if (at != null) area: {
            // (Beside what is printed on it is seen as anything else is that sticks out.)
            var own = sheets.areaOf(sheet);
            if (many.slices) |slices| {
                const from, const to = .{ @max(own.y, slices[n].from + down), @min(own.y + own.height, slices[n].to + down) };
                own.y, own.height = .{ from, @max(0, to - from) };
            }
            own.x -= platform.max_layout_length;
            own.width += 2 * platform.max_layout_length;
            break :area sheets.onPaper(self.tree, own);
        } else if (many.down == null)
            // "Boxes with fixed position that are larger than the page area are clipped. Parts of the fixed position box that are not visible in the initial containing block will not print" (CSS 2
            // 9.6.1), as in Firefox 161. In Chrome 160 what is below the area is on the next sheet too, and what is above it on the one before; Safari was not asked.
            sheets.onPaper(self.tree, sheets.areaOf(n))
        else
            null;
        return .{ .box = many.box, .n = n, .by = .{ .x = by.x, .y = by.y }, .area = area, .is_tall = at != null };
    }
};

/// `order` with the rows of each table in the order that they stand in: a page may have its footer before the rows that it is below (HTML 4 asked for that), and who copies the text of a
/// document has it as it was painted.
pub fn inReadingOrder(tree: *const Tree, scratch: Allocator, order: []const Index) Allocator.Error![]const Index {
    var out = order;
    var seen: std.AutoHashMapUnmanaged(Index, void) = .empty;
    for (order) |index| {
        const own = tree.get(index);
        if (own.part() != .row_group or own.style.display.internal != .table_footer_group) continue;
        const has_more = found: {
            var at = own.next_sibling;
            while (at != box_tree.none) : (at = tree.get(at).next_sibling) {
                const other = tree.get(at);
                // (A row in no group is right in the table, and so is a cell in no row.)
                switch (other.part()) {
                    .row, .cell => break :found true,
                    .row_group => if (other.style.display.internal != .table_footer_group) break :found true,
                    else => {},
                }
            }
            break :found false;
        };
        if (!has_more or (try seen.getOrPut(scratch, index)).found_existing) continue;
        // In each stretch of what is in the table the footer goes last.
        const all = try scratch.alloc(Index, order.len);
        const late = try scratch.alloc(Index, order.len);
        var count: usize = 0;
        var waiting: usize = 0;
        for (out) |one| {
            const where = placeIn(tree, one, own.parent, index);
            if (where == .footer) {
                late[waiting] = one;
                waiting += 1;
                continue;
            }
            if (where == .outside and waiting != 0) {
                @memcpy(all[count..][0..waiting], late[0..waiting]);
                count += waiting;
                waiting = 0;
            }
            all[count] = one;
            count += 1;
        }
        @memcpy(all[count..][0..waiting], late[0..waiting]);
        out = all;
    }
    return out;
}

fn placeIn(tree: *const Tree, index: Index, table: Index, footer: Index) enum { outside, inside, footer } {
    var at = index;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        if (at == footer) return .footer;
        if (at == table) return .inside;
    }
    return .outside;
}

/// The boxes around the root element's box, which is made.
pub fn put(builder: *box_tree.Builder) Allocator.Error!void {
    const tree = builder.tree;
    const sheets = tree.sheets.?;
    const root = tree.get(tree.root);
    var outer: LayoutStyle = box_tree.anonymousStyle(root.style);
    outer.display.inner = .flow_root;
    outer.writing_mode = root.style.writing_mode;
    outer.width = .fixed(sheets.width());
    outer.height = .fixed(tree.page.size(sheets.window()).height);
    outer.column_width = sheets.width();
    outer.column_height = tree.page.size(sheets.window()).height;
    outer.column_fill_auto = true;
    var inner = box_tree.anonymousStyle(root.style);
    inner.writing_mode = root.style.writing_mode;
    const outer_style = try tree.styles.intern(builder.allocator, &outer);
    sheets.container = try builder.append(box_tree.none, .{ .node = .none, .node_kind = .none, .kind = .block, .style = outer_style });
    const inner_style = try tree.styles.intern(builder.allocator, &inner);
    // (An anonymous block: what is in it is as high as a part of what it is in itself.)
    sheets.page = try builder.append(sheets.container, .{ .node = .none, .node_kind = .none, .kind = .anonymous_block, .style = inner_style });
    tree.link(sheets.page, tree.root);
    try tree.hearColumns(builder.allocator, sheets.container, outer_style);
    try sheets.findBegins(tree);
}
