//! Subgrids (CSS Grid Layout 2 9): what a grid and an item of it whose tracks are those of the grid tell each other, on each side of the page.
//!
//! A grid says first what the tracks are that the item is in, and what their lines are called (`Handed.tracks`). Asked how large its contents are, the subgrid says what each item in it takes of which of those
//! tracks (`Told`), and the grid sizes its tracks as if these were its own items: "The grid items of the subgrid participate in the intrinsic size calculations of its parent grid". Then the subgrid
//! hears where the tracks are (`places`), and has those. A subgrid in a subgrid tells the one that it is in, and that tells the next.
//!
//! Blink makes a tree of all grids that share tracks before it lays any of them out, and sizes the tracks of all from there (GridLayoutSubtree, GridSizingTree); Gecko and WebKit walk down into the subgrids for
//! each question (nsGridContainerFrame::SubgridComputeMarginBorderPadding, GridTrackSizingAlgorithm's `accumulateIntrinsicSizesForTrackSubgrid`). Read for the design, and nothing taken. Here every
//! box answers its container and keeps the answer, and what a subgrid tells is one more of those.

const std = @import("std");
const box_tree = @import("box_tree.zig");
const grid = @import("grid.zig");
const Turn = @import("turn.zig").Turn;

const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Index = box_tree.Index;
const Tree = box_tree.Tree;

/// What an item of the subgrid takes, with the edges of the subgrid that are beside it: from which of its tracks to which.
pub const Told = struct {
    first: u32,
    last: u32,
    takes: grid.Takes,
    /// Of one that stands by its baseline (11.6): with which of the others in its row, how far that is from the edge of the row, and `takes` is without what it is moved by for them.
    by: enum { nothing, first, last } = .nothing,
    line: f64 = 0,
};

pub const Handed = struct {
    /// The tracks are those of the grid around on this side.
    is: bool = false,
    /// As they are before anything is known of what is in them, in the order that the subgrid has them in, and the names that their lines have there.
    tracks: []grid.Track = &.{},
    names: []grid.Names.Named = &.{},
    /// The gap of the grid around, which `normal` is here (9: "a used value equal to the gap of its parent").
    gap: f64 = 0,
    /// Where each is, from the start of the content box, and how large, once they have their sizes.
    places: [][2]f64 = &.{},
    /// How far the baselines of each are from its two edges, those that all in it share: less than nothing where none is there.
    lines: [][2]f64 = &.{},
    known: bool = false,
    told: []Told = &.{},
    /// Numbers for the first three, and for where they are: what was asked with others is asked again.
    before: u64 = 0,
    placed: u64 = 0,

    pub fn forget(self: *Handed, allocator: Allocator) void {
        allocator.free(self.tracks);
        allocator.free(self.names);
        allocator.free(self.places);
        allocator.free(self.lines);
        allocator.free(self.told);
        self.* = .{};
    }
};

/// Of one box, on both sides (box_tree.Tree.subgrids).
pub const Kept = struct {
    sides: [2]Handed = .{ .{}, .{} },

    pub fn deinit(self: *Kept, allocator: Allocator) void {
        for (&self.sides) |*side| side.forget(allocator);
    }

    /// Of all that it was told: the box is laid out, or measured, again where that is another one.
    pub fn number(self: *const Kept) u64 {
        var out: u64 = 1;
        for (&self.sides) |*side| if (side.is) {
            out = (out *% 0x9E3779B97F4A7C15) ^ side.before ^ (if (side.known) side.placed else 0);
        };
        return out;
    }
};

/// The box that has the items and the tracks of item `index` of a grid, and how it lies there: itself, or the turned one in it, whose rows may be along the columns of the grid around
/// (turn.zig). What a grid and a subgrid tell each other is kept with it (`Tree.subgrids`), by its own sides.
pub const Inside = struct {
    box: Index,
    turn: Turn = .{},

    pub fn of(tree: *const Tree, index: Index) Inside {
        const own = tree.turnedIn(index);
        return if (own == box_tree.none) .{ .box = index } else .{ .box = own, .turn = tree.turnOf(own) };
    }

    /// Which side of its own is along side `s` of the grid around, and the other way round.
    pub fn side(self: Inside, s: usize) usize {
        return if (self.turn.crosses) s ^ 1 else s;
    }

    /// Whether what comes first in it on that side is the last on side `s` of the grid around, where both go from the top left.
    pub fn reverses(self: Inside, s: usize) bool {
        return if (s == 0) self.turn.from_right else self.turn.from_below;
    }

    /// What the grid around has told of its side `s`.
    pub fn handed(self: Inside, tree: *Tree, s: usize) ?*Handed {
        const kept = tree.subgrids.getPtr(self.box) orelse return null;
        return &kept.sides[self.side(s)];
    }
};

/// Of grid container `index`: the item that it is of the grid around, which is the box around it where it is a turned one.
pub fn itemOf(tree: *const Tree, index: Index) Index {
    const box = tree.get(index);
    return if (box.html_role == .turned) box.parent else index;
}

/// Whether grid container `index` has on its own side `s` the tracks of the grid around.
pub fn isItself(tree: *const Tree, index: Index, s: usize) bool {
    if (!says(tree.get(index), s)) return false;
    const item = itemOf(tree, index);
    return isOn(tree, item, Inside.of(tree, item).side(s));
}

/// Whether item `index` has the tracks of the grid that it is an item of on side `s` of that: 9, "if there is no parent grid ... the used value is the initial value, none, and the grid container is
/// not a subgrid".
pub fn isOn(tree: *const Tree, index: Index, s: usize) bool {
    const box = tree.get(index);
    const own: Inside = .of(tree, index);
    if (!says(tree.get(own.box), own.side(s)) or box.parent == box_tree.none or box.out_of_flow.isApart()) return false;
    // ("... or if the grid container is otherwise forced to establish an independent formatting context (for example, due to layout containment)".)
    const around = tree.get(box.parent);
    if (!around.isGridContainer() or box.style.layout_containment) return false;
    // (Along the lanes of grid lanes there are no tracks: CSS Grid 3 3.)
    const lanes = (around.style.grid orelse return true).lanes;
    return lanes == .none or (s == 0) == (lanes == .columns);
}

/// Whether its style says `subgrid` on its own side `s`.
pub fn says(box: *const Box, s: usize) bool {
    const own = box.style.grid orelse return false;
    if (!box.isGridContainer()) return false;
    const is_columns = s == 0;
    if (own.lanes != .none and is_columns != (own.lanes == .columns)) return false;
    return if (is_columns) own.columns.subgrid else own.rows.subgrid;
}

/// How often the names repeat that `repeat(auto-fill)` has, `each` of them, so that with `others` they are as many as there are lines: "enough times for the name list to match the subgrid's specified grid span".
pub fn timesOf(lines: u32, others: u32, each: u32) u32 {
    return if (each == 0) 0 else (lines -| others) / each;
}
