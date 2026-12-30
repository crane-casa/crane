//! A page on sheets of paper (protocol 6.9 `printList`; CSS Paged Media 3; GitHub #717).
//!
//! A SHEET IS A COLUMN. What is on paper is a layout of its own, made for that and thrown away: the page as wide as what is printed on one sheet, in one container of columns as
//! high as that, one below the other. So breaks, `orphans`, `widows`, boxes in pieces and all that goes on beside them are those of columns.zig, and here is only what paper has
//! of its own:
//!
//! - Two boxes of nobody's around the root element (`put`). The outer one is the container of columns. The inner one holds what the initial containing block does, so that a box 2,000 px
//!   down is on the third sheet; what is placed by its bottom is placed on the first one.
//! - What a browser parts on paper alone: a scroll container, for nobody can scroll there.
//! - What is seen more than once (`Copies`): a fixed box, on every sheet, the header and the footer of a table, on each that it is on, and what is higher than a sheet and has no place for a break, a picture mostly, which goes on in the next one.
//!
//! Blink's fragmentainers are the page areas of a PaginatedRootLayoutAlgorithm (pagination_utils.cc), Gecko's an nsPageSequenceFrame with an nsPageFrame for each; both repeat fixed boxes, and move a
//! picture that is too high for a sheet to one of its own and go on below its last piece. WebKit cuts the page where it has laid it out as on a screen (RenderView::computePageRects
//! is asked how high a sheet is while that is done). Read for this, and nothing taken.

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const fragments = @import("fragments.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const LayoutStyle = platform.LayoutStyle;
const Rect = platform.Rect;
const Tree = box_tree.Tree;

/// What a tree has that is laid out for paper.
pub const Sheets = struct {
    /// What is printed on of each, and how far below it that of the next one begins.
    width: f64,
    height: f64,
    gap: f64,
    /// How high that of the first one is, if that is another height (`@page :first` with other margins); else 0.
    first: f64 = 0,
    /// Who has the memory of the lists.
    allocator: Allocator,
    /// The two boxes around the root element's.
    container: Index = box_tree.none,
    page: Index = box_tree.none,
    /// How many there are.
    count: u32 = 1,
    /// The second one begins where a break is asked for.
    is_first_apart: bool = false,
    tall: std.AutoArrayHashMapUnmanaged(Index, Tall) = .empty,
    /// The headers and the footers of tables that are said again, and how much further down or up each time.
    headers: std.AutoArrayHashMapUnmanaged(Index, std.ArrayList(f64)) = .empty,

    /// What is higher than a sheet has room for and is not parted: which one it begins on, and how many it goes on in.
    pub const Tall = struct { first: u32, more: u32 };

    pub fn deinit(self: *Sheets) void {
        self.tall.deinit(self.allocator);
        for (self.headers.values()) |*all| all.deinit(self.allocator);
        self.headers.deinit(self.allocator);
    }

    /// The layout begins again.
    pub fn begin(self: *Sheets) void {
        self.container, self.page = .{ box_tree.none, box_tree.none };
        self.count = 1;
        self.is_first_apart = false;
        self.tall.clearRetainingCapacity();
        for (self.headers.values()) |*all| all.clearRetainingCapacity();
    }

    pub fn repeat(self: *Sheets, header: Index, by: f64) Allocator.Error!void {
        const entry = try self.headers.getOrPut(self.allocator, header);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        try entry.value_ptr.append(self.allocator, by);
    }

    /// (The tops are as far from one another whatever there is between them.)
    pub fn step(self: *const Sheets) f64 {
        return @max(self.height, self.first) + self.gap;
    }

    pub fn heightOf(self: *const Sheets, n: u32) f64 {
        return if (n == 0 and self.first > 0) self.first else self.height;
    }

    /// Of all sheets before number `n` together.
    pub fn heightBefore(self: *const Sheets, n: u32) f64 {
        return if (n == 0) 0 else self.heightOf(0) + @as(f64, @floatFromInt(n - 1)) * self.height;
    }

    /// Something stands on sheet `n`.
    pub fn uses(self: *Sheets, n: u32) void {
        self.count = @max(self.count, n + 1);
    }

    pub fn keepTall(self: *Sheets, index: Index, first: u32, last: u32) Allocator.Error!void {
        try self.tall.put(self.allocator, index, .{ .first = first, .more = last - first });
        self.uses(last);
    }

    /// How far to the right anything goes that is on a sheet: how wide a window would have to be that shows all of it.
    pub fn reach(self: *const Sheets, tree: *Tree) f64 {
        return @max(self.width, fragments.scrollingArea(tree, self.container)[0]);
    }

    /// What is printed on of sheet `n`, as the lines of the page have it.
    pub fn areaOf(self: *const Sheets, n: u32) Rect {
        return .{ .y = @as(f64, @floatFromInt(n)) * self.step(), .width = self.width, .height = self.heightOf(n) };
    }
};

/// What is painted more than once: on paper what is on several sheets, and anywhere a box in several columns whose pieces a transform moves each by itself.
pub const Copies = struct {
    tree: *const Tree,
    /// Null: it is no paper.
    sheets: ?*const Sheets,

    /// That is box `box`, with what is in it, on `count` of them; `tall` where it goes on from one to the next, and else it is the same on each: a fixed one on all, and one `down` so far.
    /// `in_pieces`: each time what is of it in one of its columns.
    pub const Many = struct { box: Index, count: u32, tall: ?Sheets.Tall = null, down: ?[]const f64 = null, in_pieces: bool = false };

    /// Number `n` of box `box`: how far it is from where the layout has it, and what is seen of that; null: all of it.
    pub const One = struct { box: Index, n: u32, by: platform.Point = .{}, area: ?Rect = null, in_pieces: bool = false };

    /// "Such effects are applied per fragment: for example, rotation applied to a fragmented box will calculate a rotation origin for each fragment and independently rotate that fragment around its
    /// origin" (CSS Fragmentation 3 5.5): the outermost such box that box `index` is in, or is.
    fn movedInPieces(self: Copies, index: Index) ?Many {
        const tree = self.tree;
        if (!tree.any_moved or tree.pieces.count() == 0) return null;
        var out: ?Many = null;
        var at = index;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            if (!tree.get(at).isTransformed()) continue;
            const pieces = tree.piecesOf(at) orelse continue;
            // APPROXIMATION: one in more than 256 columns or on more sheets is moved as one.
            if (pieces.len > 1 and pieces.len <= 256) out = .{ .box = at, .count = @intCast(pieces.len), .in_pieces = true };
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
        if (!tree.has_fixed and !has_tall and !has_headers) return null;
        var out: ?Many = null;
        var at = index;
        while (at != box_tree.none) : (at = tree.get(at).parent) {
            if (tree.get(at).out_of_flow == .fixed) out = .{ .box = at, .count = sheets.count };
            if (out != null) continue;
            if (has_tall) if (sheets.tall.get(at)) |tall| {
                out = .{ .box = at, .count = tall.more + 1, .tall = tall };
            };
            if (has_headers) if (sheets.headers.get(at)) |all| if (all.items.len != 0 and tree.isHeldIn(index, at)) {
                out = .{ .box = at, .count = @intCast(all.items.len + 1), .down = all.items };
            };
        }
        return out;
    }

    pub fn one(self: Copies, many: Many, n: u32) One {
        if (many.in_pieces) return .{ .box = many.box, .n = n, .in_pieces = true };
        const sheets = self.sheets.?;
        const steps = @as(f64, @floatFromInt(n)) * sheets.step();
        const down = if (many.down) |all| (if (n == 0) 0 else all[n - 1]) else if (many.tall) |tall| steps - (sheets.heightBefore(tall.first + n) - sheets.heightBefore(tall.first)) else steps;
        const by = self.tree.page.rect(.{ .y = down });
        const area: ?Rect = if (many.down == null) area: {
            // (Beside what is printed on it is seen as anything else is that sticks out.)
            var own = sheets.areaOf(if (many.tall) |tall| tall.first + n else n);
            own.x -= platform.max_layout_length;
            own.width += 2 * platform.max_layout_length;
            // "Boxes with fixed position that are larger than the page area are clipped" (CSS 2 9.6.1), so that nothing of one is on a sheet twice. What of it is in the margins is seen, as with
            // any other box. Chrome 160 lets it go on over the next sheet, and what is above the area is below that of the sheet before.
            if (many.tall == null) {
                own.y -= sheets.gap / 2;
                own.height += sheets.gap;
            }
            break :area self.tree.page.rect(own);
        } else null;
        return .{ .box = many.box, .n = n, .by = .{ .x = by.x, .y = by.y }, .area = area };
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
                if (other.part() == .row_group and other.style.display.internal != .table_footer_group) break :found true;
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
    outer.width = .fixed(sheets.width);
    outer.height = .fixed(sheets.height);
    outer.column_width = sheets.width;
    outer.column_height = sheets.height;
    outer.column_fill_auto = true;
    var inner = box_tree.anonymousStyle(root.style);
    inner.writing_mode = root.style.writing_mode;
    const outer_style = try tree.styles.intern(builder.allocator, &outer);
    const inner_style = try tree.styles.intern(builder.allocator, &inner);
    sheets.container = try builder.append(box_tree.none, .{ .node = .none, .node_kind = .none, .kind = .block, .style = outer_style });
    // (An anonymous block: what is in it is as high as a part of what it is in itself.)
    sheets.page = try builder.append(sheets.container, .{ .node = .none, .node_kind = .none, .kind = .anonymous_block, .style = inner_style });
    tree.link(sheets.page, tree.root);
    try tree.hearColumns(builder.allocator, sheets.container, outer_style);
}
