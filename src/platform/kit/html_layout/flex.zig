//! Flex layout (CSS Flexible Box Layout 1, section 9), and how wide the contents
//! of a flex container are (9.9).
//!
//! A container asks its items three questions, and each answer is kept beside the
//! item's box (box_tree.Item) until something in it is another one:
//! 1. how wide its contents are, at the least and at the most
//!    (`block.intrinsicContent`);
//! 2. how high it is at a width (`Flex.measure`). A container that is met on the
//!    way to that answer says how high it is and places none of its own items
//!    (`block.Context.measuring`);
//! 3. to be laid out, as wide and as high as the container says
//!    (`box_tree.Item.offered`).
//! So in containers in one another, however deep, each box is gone over once for
//! each question: a container that is measured asks 1 and 2 of its items, and one
//! that is laid out finds 2 answered and asks 3. An algorithm that lays an item
//! out to measure it and then again costs twice as much with each level. That a
//! page is laid out in a fixed number of walks - widths up, widths down, heights
//! up, places down - is Meyerovich and Bodik's ("Fast and Parallel Webpage
//! Layout", WWW 2010). The width of an item in a column that wraps is another one
//! when it is laid out than when it was measured, so such columns in one another
//! ask 2 again at each level.
//!
//! The axes are the page's: the main axis goes across or down, from its left or
//! its right side, its top or its bottom (`Axes`), so that rows and columns,
//! their reverses, right-to-left containers and vertical ones are one algorithm.
//! What is in an item is laid out as block.zig does it, vertical writing modes as
//! horizontal ones.
//!
//! The steps are the specification's. Where it leaves something open they are what
//! Chrome 160 and Firefox 162 do, which agree in all but a few of the pages that
//! flex_test.zig asked them (Blink's flex_layout_algorithm.cc and line_flexer.cc
//! were read for that; no code is taken).

const std = @import("std");
const sorting = @import("sorting");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const scratch_arena = @import("scratch_arena.zig");
const block = @import("block.zig");
const turn_mod = @import("turn.zig");
const turned = @import("turned.zig");
const fitted = @import("fitted.zig");
const replaced = @import("replaced.zig");
const style_mod = @import("style.zig");
const gaps_mod = @import("gaps.zig");
const text_metrics = @import("text_metrics.zig");

const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const LayoutStyle = platform.LayoutStyle;
const LayoutLength = platform.LayoutLength;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

const nan = std.math.nan(f64);
const inf = std.math.inf(f64);

/// How a container's two axes lie in the space that it is in, where its lines are
/// horizontal whichever way they go on the page (turn.zig; CSS Flexbox 1 2, 5).
pub const Axes = struct {
    /// The main axis goes across, along the container's lines, and the cross axis down.
    across: bool,
    /// Each begins at its far side: the right one, or the bottom.
    main_far: bool,
    cross_far: bool,
    /// Where `start` is in the container's writing mode, whatever is reversed.
    main_start_far: bool,
    cross_start_far: bool,

    fn of(style: *const LayoutStyle) Axes {
        const row = style.flex_direction == .row or style.flex_direction == .row_reverse;
        const main_start_far = row and style.direction == .rtl;
        const cross_start_far = !row and style.direction == .rtl;
        const reversed = style.flex_direction == .row_reverse or style.flex_direction == .column_reverse;
        return .{
            .across = row,
            .main_far = main_start_far != reversed,
            .cross_far = cross_start_far != (style.flex_wrap == .wrap_reverse or style.flex_wrap == .balance_reverse),
            .main_start_far = main_start_far,
            .cross_start_far = cross_start_far,
        };
    }

    /// The side that a main size begins at, and the one that it ends at.
    fn mainStart(self: Axes) usize {
        return if (self.across) (if (self.main_far) right else left) else (if (self.main_far) bottom else top);
    }

    fn crossStart(self: Axes) usize {
        return if (self.across) (if (self.cross_far) bottom else top) else (if (self.cross_far) right else left);
    }

    fn mainOf(self: Axes, sides: *const [4]f64) f64 {
        return if (self.across) sides[left] + sides[right] else sides[top] + sides[bottom];
    }

    fn crossOf(self: Axes, sides: *const [4]f64) f64 {
        return if (self.across) sides[top] + sides[bottom] else sides[left] + sides[right];
    }
};

fn opposite(side: usize) usize {
    return side ^ 2;
}

/// Where something stands in a room, from the start of the axis: `flex-start` is
/// the start.
pub const Place = enum { start, middle, end, first_baseline, last_baseline };

const Item = struct {
    box: Index,
    order: i32,
    grow: f64,
    shrink: f64,
    /// Its margins, automatic ones 0, and which those are.
    margin: [4]f64,
    auto: [4]bool,
    /// Its borders and paddings, and what `box-sizing` has of them in its sizes.
    frame_width: f64,
    frame_height: f64,
    extra_width: f64,
    extra_height: f64,
    /// Across its line.
    place: Place,
    /// Where it does not fit it stands at the start.
    safe: bool,
    /// Its cross size is automatic, and is its line's.
    stretches: bool,
    /// It is `stretch`: as large as the container, and then its line.
    fills: bool = false,
    /// Those of its contents, where the width of its line is held by them.
    widths: ?block.Intrinsic = null,
    /// Its flex basis is what its contents take.
    by_contents: bool = false,
    /// Its automatic least size, or a size that is called after its contents, asks
    /// for them.
    asks: bool = false,
    /// Of its content box, on the main axis: before it flexes, and the least and
    /// the largest it may be; that held between the two; what comes of it.
    base: f64 = 0,
    least: f64 = 0,
    most: f64 = inf,
    hypothetical: f64 = 0,
    main: f64 = 0,
    state: enum { flexible, frozen, below, above } = .flexible,
    /// Its border box across the line, before it is stretched.
    cross: f64 = 0,
    /// How far from the line's side its baseline is, its margin with it.
    baseline: f64 = 0,
    /// That is from the start of the line, and it stands with those that share their first one.
    by_first: bool = true,
    /// `visibility: collapse`: it takes no room on its line.
    collapsed: bool = false,
    /// How large across the line is at the least, for the collapsed ones after it
    /// (4.4). For one of those: its line, before it is none of the items.
    strut: f64 = 0,
    /// How many items a collapsed one is behind.
    behind: usize = 0,
    /// Whether it was asked for its contents, and before that for what holds it across
    /// (`Flex.next`).
    step: enum { new, held, asked } = .new,
    /// Whether it was measured for `cross`, or was laid out for it (`Flex.askAcross`).
    across: enum { new, measured, known } = .new,

    fn frame(self: *const Item, axes: Axes) f64 {
        return if (axes.across) self.frame_width else self.frame_height;
    }

    fn crossFrame(self: *const Item, axes: Axes) f64 {
        return if (axes.across) self.frame_height else self.frame_width;
    }

    /// What is around its content box on the main axis.
    fn around(self: *const Item, axes: Axes) f64 {
        return self.frame(axes) + axes.mainOf(&self.margin);
    }
};

const Line = struct {
    first: usize,
    count: usize,
    /// The outer sizes of its items and the gaps, before they flex.
    sum: f64,
    cross: f64 = 0,
    /// From the start of the cross axis.
    at: f64 = 0,
    /// The room that its items leave.
    free: f64 = 0,
    automatic: usize = 0,
    /// How far from its start the baseline is that some items share, and from its
    /// end the one of those that are aligned by their last lines; null without.
    first_baseline: ?f64 = null,
    last_baseline: ?f64 = null,
};

/// Lay out the items of flex container `index`, whose own width, and height where
/// that is definite, are in `level`: how high its lines are (its longest column),
/// how far down its items go, and its baseline.
///
/// (This is on the stack once for each container around, with a call for what is in
/// an item, and `Flex.next` in between: block.Midway says why.)
pub noinline fn layout(ctx: *block.Context, index: Index, level: *block.Midway, available: *const block.Available) Allocator.Error!void {
    const scratch = try ctx.scratch.enter();
    defer scratch.leave();
    const flex = try Flex.begin(ctx, index, scratch, level.child_available.width, level.child_available.height, level.child_available.baseline);
    while (true) switch (try flex.next(level, available)) {
        .widths => flex.answer = try block.intrinsicContent(ctx, flex.current.box),
        .layout => _ = try block.layoutBlockLevel(ctx, flex.current.box, flex.offer, .shrink),
        .nothing => return,
    };
}

/// How wide the contents of flex container `index` are, at the least and at the
/// most (CSS Flexbox 1 9.9.1, 9.9.2; of its content box).
pub noinline fn intrinsic(ctx: *block.Context, index: Index) Allocator.Error!block.Intrinsic {
    const scratch = try ctx.scratch.enter();
    defer scratch.leave();
    const widths = try Widths.begin(ctx, index, scratch);
    for (widths.flex.items) |*item| {
        widths.outer = try block.intrinsicOuter(ctx, item.box);
        switch (widths.toSize(item)) {
            .widths => _ = try block.intrinsicContent(ctx, item.box),
            .layout => _ = try block.layoutBlockLevel(ctx, item.box, widths.flex.offer, .shrink),
            .nothing => {},
        }
        try widths.add(item);
    }
    return widths.finish();
}

/// The items of `index` are as they were measured for the widths of its contents:
/// it is laid out again, and what is between it and the box that asks for those with
/// that box itself, whatever they answered before.
pub fn layOutAfter(ctx: *block.Context, index: Index) Allocator.Error!void {
    var at = index;
    while (at != box_tree.none) : (at = ctx.tree.get(at).parent) {
        const box = ctx.tree.get(at);
        box.flags.needs_layout = true;
        // (No box asks how large a positioned one in it is. What is around that may have been laid out for this pass, and nobody would lay it out again.)
        if (box.out_of_flow.isPositioned()) return if (ctx.fresh) |fresh| fresh.marks(at);
        if (at == ctx.known.box) return;
    }
}

/// Item `index`, just laid out in `offer` with no height given, is so high. `placed`: what
/// is in it has its place too.
pub fn keepMeasure(ctx: *const block.Context, index: Index, offer: *const block.Available, width: f64, placed: bool) Allocator.Error!void {
    const box = ctx.tree.get(index);
    const record = ctx.tree.itemOf(index).?;
    const above, const below = ctx.tree.captionsOf(index);
    return remember(ctx, index, .{
        .captions = above + below,
        .shrinks = box.flags.shrink,
        .available_width = offer.width,
        .available_height = offer.height orelse nan,
        .given_width = width,
        .by_contents = record.offered.by_contents,
        .asked = offer.baseline,
        .placed = placed,
        .width = box.width,
        .height = box.height,
        // (A fieldset's have its legend above them: so high is it of itself, and at the least.)
        .contents = if (style_mod.holdsHeight(box.style)) block.Midway.contained(ctx.tree, index, @max(0, box.style.contain_intrinsic_height)) else record.contents.height + ctx.tree.legendRoom(index),
        .baseline = ctx.tree.baselineOf(index),
        .tracks = ctx.tree.subgridNumber(index),
    });
}

/// `measured` is what item `index` answered last, and what it had answered before is kept if it
/// was asked something else.
pub fn remember(ctx: *const block.Context, index: Index, measured: box_tree.Item.Measure) Allocator.Error!void {
    const tree = ctx.tree;
    const record = tree.itemOf(index).?;
    const before = record.measured;
    record.measured = measured;
    if (!record.measure_holds) {
        if (tree.keptAnswers(index)) |kept| kept.measures.clearRetainingCapacity();
    } else if (!before.isOf(&record.measured)) {
        // (Asked two things in one pass, its container had both answers.)
        if (record.measured_in == tree.passes) record.measured_before = true;
        if (record.measured_before) try box_tree.Answers.keep(ctx.allocator, &(try tree.answersOf(ctx.allocator, index)).measures, before);
    }
    record.measured_in = tree.passes;
    record.measure_holds = true;
}

/// Whether item `index` answered what `question` asks, and nothing in it is another one since:
/// `Item.measured` is that answer then.
pub fn wasMeasured(tree: *Tree, index: Index, question: *const box_tree.Item.Measure) bool {
    const record = tree.itemOf(index).?;
    if (!record.measure_holds) return false;
    return record.measured.isOf(question) or (record.measured_before and tree.recallMeasure(index, question));
}

/// What a percentage in an item with no height is of in quirks mode: the walk ends at the
/// container (Quirks Mode 3.5), which is `height` high. In a column it is of what the item
/// is as high as then, and of nothing while that is measured (Chrome and Firefox).
fn quirkHeight(across: bool, height: ?f64) ?f64 {
    return if (across) height else null;
}

/// Something in item `index` is another one than when its container was laid out:
/// whether it answers all that it was asked then as it did. It is laid out then as
/// it was, its container has nothing new to hear, and nothing around that either.
pub noinline fn answersAsBefore(ctx: *block.Context, index: Index) Allocator.Error!bool {
    const tree = ctx.tree;
    const before = (tree.itemOf(index) orelse return false).*;
    const box = tree.get(index).*;
    // One with a size of its own is asked for that each time (`Flex.contentsOf`),
    // one whose widths are of its height for each that it might have, and one that
    // was measured for the widths of its container at another width too. Of a collapsed
    // one its line was asked, and it is laid out without that. One in which something
    // has a percentage of its height may have been measured in a container that had a
    // height and in one that had none. One may have answered already, to a box around
    // the container that asked for its widths.
    if (box.replaced != .no or box.style.visibility == .collapse or before.widths_by_height or before.measured_before or before.widths_moved or !std.math.isNan(before.across.height)) return false;
    // (What a subgrid tells its grid is not in its own sizes.)
    if (isMeasuredOtherwise(tree, index) or tree.subgridNumber(index) != 0) return false;
    // (How long its lines want to be where they cross those of the container: `turned.linesOf`.)
    const own = tree.turnedIn(index);
    const lines: ?box_tree.Item = if (own != box_tree.none and block.crossesLines(box.style)) (tree.itemOf(own) orelse return false).* else null;
    if (lines) |was| if (was.widths_by_height) return false;
    if (!std.math.isNan(before.least)) {
        const known = ctx.known;
        // (Lines that go down in it are as long as there is room in its container: `block.heightsOf`.)
        const room = if (block.crossesLines(box.style)) block.definiteHeight(ctx, box.parent) else null;
        ctx.known = .{ .box = index, .around = .{ null, room } };
        const now = try block.intrinsicContent(ctx, index);
        ctx.known = known;
        if (tree.itemOf(index).?.widths_by_height or now.min != before.least or now.max != before.most) return false;
    }
    const measured = &before.measured;
    const container = tree.get(box.parent);
    const across = !container.isFlexContainer() or Axes.of(container.style).across;
    var offer: block.Available = .{ .width = box.cache.width, .height = null, .baseline = box.more.asked };
    if (!std.math.isNan(measured.height)) {
        offer.width = measured.available_width;
        offer.height = block.numberOrNull(measured.available_height);
        offer.quirk_height = quirkHeight(across, offer.height);
        tree.itemOf(index).?.offered = .{ .width = measured.given_width, .by_contents = measured.by_contents };
        const measuring = ctx.measuring;
        // (One that its container gives no height is laid out so once.)
        ctx.measuring = !std.math.isNan(before.given.height);
        _ = try block.layoutBlockLevel(ctx, index, offer, .shrink);
        try keepMeasure(ctx, index, &offer, measured.given_width, !ctx.measuring);
        // (The container has not heard it.)
        tree.itemOf(index).?.measured_in = 0;
        ctx.measuring = measuring;
        const now = &tree.itemOf(index).?.measured;
        if (now.width != measured.width or now.height != measured.height or now.contents != measured.contents or now.captions != measured.captions or !box_tree.Item.same(now.baseline, measured.baseline)) return false;
        if (lines) |was| if (!std.math.isNan(was.least) and try turned.linesOf(ctx, index) != null) {
            const asked = tree.itemOf(own).?;
            if (asked.least != was.least or asked.most != was.most) return false;
        };
    }
    offer.width = box.cache.width;
    offer.height = block.numberOrNull(box.cache.height);
    offer.quirk_height = quirkHeight(across, offer.height);
    tree.itemOf(index).?.offered = before.given;
    const baseline = tree.baselineOf(index);
    _ = try block.layoutBlockLevel(ctx, index, offer, .shrink);
    const now = tree.get(index);
    if (now.width != box.width or now.height != box.height or !box_tree.Item.same(now.baseline, box.baseline) or !box_tree.Item.same(tree.baselineOf(index), baseline)) return false;
    if (tree.itemOf(index).?.lends_line != before.lends_line) return false;
    // (Something in it has a percentage of its height now, and nothing had: it is offered what its line or its area is, and not what its contents held it to.)
    if (!before.given.held and !std.math.isNan(before.given.height) and block.isHeldInside(tree, index)) return false;
    // The automatic ones are the container's to say.
    now.margin = box.margin;
    return true;
}

/// Whether a container of `style` is scrolled from its right, and from its bottom
/// edge: an axis of it begins there (CSS Overflow 3 2.3).
pub fn scrollsFrom(style: *const LayoutStyle) struct { right: bool, bottom: bool } {
    const axes: Axes = .of(style);
    return if (axes.across) .{ .right = axes.main_far, .bottom = axes.cross_far } else .{ .right = axes.cross_far, .bottom = axes.main_far };
}

/// Whether `index` is an item whose measure may be another one where nothing in it
/// has another size: what has a percentage of the item's height has that when it is
/// laid out, and its contents' height when it is measured; and of one that was measured
/// more than once only the last answer is of the sizes that the boxes in it have.
pub fn isMeasuredOtherwise(tree: *const Tree, index: Index) bool {
    const item = tree.itemOf(index) orelse return false;
    return (item.reads_height or item.measured_before) and !std.math.isNan(item.measured.height);
}

/// Whether `index` is an item that is as high as the only line of a row, which has
/// the height of its container (8.3 `stretch`, 9.4 step 8, 9.8 case 1).
pub fn isStretched(tree: *const Tree, index: Index) bool {
    const box = tree.get(index);
    const style = box.style;
    if (box.parent == box_tree.none or (style.height.kind != .auto and style.height.kind != .stretch) or box.out_of_flow.isApart()) return false;
    const container = tree.get(box.parent);
    if (!container.isFlexContainer() or container.style.flex_wrap != .nowrap or !Axes.of(container.style).across) return false;
    if (style.height.kind == .stretch) return true;
    if (style.margin[top].kind == .auto or style.margin[bottom].kind == .auto) return false;
    return switch (alignOf(container.style, style).position) {
        .normal, .auto, .stretch => true,
        else => false,
    };
}

/// 8.3: `align-self` of an item of `style`, and the container's `align-items` where
/// that is `auto`.
fn alignOf(container: *const LayoutStyle, style: *const LayoutStyle) platform.LayoutAlign {
    // (In a `-webkit-box` none says it for itself: Chrome 160, Firefox 162 and Safari 27.3.)
    return if (style.align_self.position == .auto or container.is_webkit_box) container.align_items else style.align_self;
}

/// The two widths, of the items so far, in the arena of the container's depth.
const Widths = struct {
    flex: *Flex,
    least: f64 = 0,
    most: f64 = 0,
    count: usize = 0,
    /// The contributions of the item that is asked now, with its margins (9.9.3).
    outer: block.Intrinsic = .{},
    /// It is asked for more: what it is before it flexes counts (`toSize`).
    sizes: bool = false,
    /// How high a column may be before it goes on in another one beside it.
    highest: ?f64 = null,
    /// What each item adds to `most`, where they are to be on several lines (`Flex.isBalanced`).
    each: std.ArrayList(f64) = .empty,

    noinline fn begin(ctx: *block.Context, index: Index, scratch: block.Scratch.Level) Allocator.Error!*Widths {
        const style = ctx.tree.get(index).style;
        const goes_on = style.flex_wrap != .nowrap and !Axes.of(style).across;
        const flex = try Flex.begin(ctx, index, scratch, null, if (goes_on) block.definiteHeight(ctx, index) else null, .first);
        if (flex.collapses) flex.leaveOut();
        const self = try scratch.allocator().create(Widths);
        // (One that is as high as its contents has so many columns beside one another as it says.)
        self.* = .{ .flex = flex, .highest = if (goes_on) flex.height orelse flex.largestHeight(null) orelse if (style.flex_wrap.balances() and style.flex_line_count > 1) inf else null else null };
        return self;
    }

    /// What `item`, whose contributions are known, is asked for besides: its size on
    /// the main axis where its flex basis decides what it adds to a row, and where a
    /// column goes on beside itself.
    noinline fn toSize(self: *Widths, item: *Item) Question {
        const flex = self.flex;
        self.sizes = if (flex.axes.across) flex.isRigid(item) else self.highest != null;
        if (!self.sizes) return .nothing;
        if (!flex.axes.across) {
            // Each as wide as its contents are at the most.
            item.cross = self.outer.max - item.margin[left] - item.margin[right];
            flex.ctx.tree.itemOf(item.box).?.measured_before = true;
        }
        return flex.toSize(item);
    }

    /// `item` answered.
    noinline fn add(self: *Widths, item: *Item) Allocator.Error!void {
        const flex = self.flex;
        try flex.hear();
        if (self.sizes) try flex.sized(item);
        defer self.count += 1;
        const outer = &self.outer;
        if (!flex.axes.across) {
            // One below the other: the widest.
            self.least = if (self.count == 0) outer.min else @max(self.least, outer.min);
            self.most = if (self.count == 0) outer.max else @max(self.most, outer.max);
            return;
        }
        // The sum of what the items take, a line that wraps at the least the widest
        // of them (9.9.1.2, 9.9.1.3). An item that cannot leave its flex basis for
        // what its contents take is as wide as that basis lets it be: "each
        // contribution is capped by the item's flex base size if the item is not
        // growable, floored ... if the item is not shrinkable" (9.9.3; Chrome and
        // Safari, which hold it by its least size too; Firefox does not).
        const gap = if (self.count == 0) 0 else flex.gap;
        const margins = item.margin[left] + item.margin[right];
        const most = if (self.sizes and flex.isStuck(item, outer.max - margins)) item.hypothetical + item.frame_width + margins else outer.max;
        // (`fit-content` is the least of its contents for the one, the most for the
        // other.)
        if (self.sizes and flex.fitsRoom(item)) {
            flex.pressed = true;
            try flex.sized(item);
            flex.pressed = false;
        }
        const least = if (self.sizes and flex.isStuck(item, outer.min - margins)) item.hypothetical + item.frame_width + margins else outer.min;
        self.least = if (flex.wraps) (if (self.count == 0) outer.min else @max(self.least, outer.min)) else self.least + gap + least;
        self.most += gap + most;
        if (flex.isBalanced()) try self.each.append(flex.allocator, most);
    }

    noinline fn finish(self: *Widths) Allocator.Error!block.Intrinsic {
        if (self.highest) |highest| {
            try self.ofColumns(highest);
            try layOutAfter(self.flex.ctx, self.flex.index);
        }
        if (self.flex.axes.across and self.flex.isBalanced()) self.most = self.flex.narrowestOf(self.each.items);
        return .{ .min = @max(0, self.least), .max = @max(0, self.least, self.most) };
    }

    /// Of columns that go on beside one another where one is `highest` high: "the sum
    /// of the flex line cross sizes resulting from sizing the flex container under a
    /// cross-axis max-content constraint" (9.9.2; Chrome. Firefox and Safari say the
    /// widest item).
    fn ofColumns(self: *Widths, highest: f64) Allocator.Error!void {
        const flex = self.flex;
        try flex.breakLines(highest);
        self.most = 0;
        for (flex.lines.items, 0..) |line, i| {
            var widest: f64 = 0;
            for (flex.items[line.first..][0..line.count]) |*item| widest = @max(widest, item.cross + item.margin[left] + item.margin[right]);
            self.most += widest + if (i == 0) 0 else flex.line_gap;
        }
    }
};

/// What an item is asked for: how wide its contents are, or its layout in
/// `Flex.offer`, which may be a measure.
const Question = enum { nothing, widths, layout };

/// The items of one container and its lines, in the arena of the depth that the
/// container is at.
const Flex = struct {
    ctx: *block.Context,
    index: Index,
    allocator: Allocator,
    axes: Axes,
    /// More than one line is possible (`flex-wrap`).
    wraps: bool,
    items: []Item,
    /// Some of them are collapsed, and are among the items still.
    collapses: bool = false,
    /// The collapsed ones, once they are none of the items.
    aside: []Item = &.{},
    /// The largest strut, where all of them are.
    strut: f64 = 0,
    lines: std.ArrayList(Line),
    /// Its content box. How wide its contents are is asked before there is a width.
    width: ?f64,
    /// Where it is definite.
    height: ?f64,
    /// Asked how wide its contents are, it is asked how narrow it may be.
    pressed: bool = false,
    /// Between two items of a line, and between two lines.
    gap: f64,
    line_gap: f64,
    /// Its size on the main axis, and across once that is known.
    main: f64 = 0,
    cross: f64 = 0,
    /// The cross size of the only line, where the container's is definite (9.4 step
    /// 2).
    line_cross: ?f64 = null,
    /// Its items are asked for their heights all the same, for they may be higher than that line, and hold the container (`block.isHeldInside`, GitHub #2352).
    is_held: bool = false,
    /// What `justify-content` puts between two items of the line that is placed
    /// now, and each automatic margin in it; whether nothing is free behind its last
    /// item then.
    between: f64 = 0,
    automatic: f64 = 0,
    filled: bool = false,
    /// Which baseline the container is asked for.
    asked: box_tree.AskedBaseline,
    /// `Context.known` as it was.
    known_before: block.Known,
    /// Below the lowest margin edge of an item, from the content box's top.
    end: f64 = 0,
    /// Which of the steps comes next (`next`), and of which item and line.
    step: enum { ask, size, cross, place, aside } = .ask,
    at_item: usize = 0,
    at_line: usize = 0,
    /// Where the next item on that line begins, from the start of the main axis.
    at: f64 = 0,
    /// The item that is asked something now, and for what.
    current: *Item = undefined,
    asked_for: enum { nothing, held, contents, height, across, place, aside } = .nothing,
    /// Its answer where that is two widths, else it is in its box and its record. A
    /// layout is in `offer`: `Available` is large, and who asks is on the stack once
    /// for each container around.
    answer: block.Intrinsic = .{},
    offer: block.Available,
    /// `Context.measuring` as it was before the item is measured, and how wide it is
    /// (`isMeasured`).
    measuring: bool = false,
    measured_width: f64 = nan,

    /// 9.1 and what the later steps read of each item.
    noinline fn begin(ctx: *block.Context, index: Index, scratch: block.Scratch.Level, width: ?f64, height: ?f64, asked: box_tree.AskedBaseline) Allocator.Error!*Flex {
        const tree = ctx.tree;
        const allocator = scratch.allocator();
        const style = tree.get(index).style;
        const self = try allocator.create(Flex);
        const axes: Axes = .of(style);
        // A gap in percent is none of a size that is not known yet. DEPARTURE from CSS
        // Gaps 1 2.3, "cyclic percentage sizes resolve against zero in all cases"
        // (docs/deviations.md): of a width that the contents made without the gap it is
        // a part, once the items are laid out in that (Chrome and Firefox).
        const column_gap = style_mod.gapOf(style, style.column_gap, width);
        const row_gap = style_mod.gapOf(style, style.row_gap, height);
        self.* = .{
            .ctx = ctx,
            .index = index,
            .allocator = allocator,
            .axes = axes,
            .wraps = style.flex_wrap != .nowrap,
            .items = &.{},
            .lines = .empty,
            .width = width,
            .height = height,
            .gap = if (axes.across) column_gap else row_gap,
            .line_gap = if (axes.across) row_gap else column_gap,
            .asked = asked,
            .known_before = ctx.known,
            .offer = .{ .width = width orelse 0, .height = height, .quirk_height = quirkHeight(axes.across, height) },
        };
        var count: usize = 0;
        var it = tree.children(index);
        while (it.next()) |child| count += @intFromBool(!tree.get(child).out_of_flow.isApart());
        // (Each is written below. Nearly every container has one line.)
        self.items = (try scratch_arena.list(Item, allocator, count)).allocatedSlice()[0..count];
        self.lines = try scratch_arena.list(Line, allocator, 1);
        var in_order = true;
        var i: usize = 0;
        it = tree.children(index);
        while (it.next()) |child| {
            // (A container of items cuts none of them off: one that comes from elsewhere may have been.)
            tree.showAll(child);
            if (tree.get(child).out_of_flow.isApart()) continue;
            _ = try tree.keepItem(ctx.allocator, child);
            // (Its turned box is asked for the room along its lines before anything else is: `wholeOf`.)
            if (tree.has_turned) if (tree.turnedIn(child) != box_tree.none) {
                _ = try tree.keepItem(ctx.allocator, tree.turnedIn(child));
            };
            self.items[i] = self.describe(child);
            if (self.items[i].order != self.items[0].order) in_order = false;
            if (self.items[i].collapsed) self.collapses = true;
            i += 1;
        }
        // 5.4: "order-modified document order".
        if (!in_order) sorting.stable(Item, self.items, {}, struct {
            fn lessThan(_: void, a: Item, b: Item) bool {
                return a.order < b.order;
            }
        }.lessThan);
        return self;
    }

    /// What was asked last is heard, and the steps go on to where an item is asked
    /// again: `current`. Nothing once each has its place, or where no more than the
    /// container's own size is asked.
    noinline fn next(self: *Flex, level: *block.Midway, available: *const block.Available) Allocator.Error!Question {
        try self.hear();
        while (true) switch (self.step) {
            .ask => {
                try self.asks();
                self.step = .size;
            },
            .size => {
                while (self.at_item < self.items.len) {
                    const item = &self.items[self.at_item];
                    self.current = item;
                    switch (item.step) {
                        .new => {
                            item.step = .held;
                            // (Every size of it is of its natural one, `widthsOf` too.)
                            if (self.ctx.tree.get(item.box).replaced != .no) _ = try self.ctx.tree.naturalOf(self.ctx.reader, item.box);
                            if (self.isHeldAcross(item)) {
                                self.asked_for = .held;
                                return .widths;
                            }
                        },
                        .held => {
                            item.step = .asked;
                            const question = self.toSize(item);
                            if (question != .nothing) return question;
                        },
                        .asked => {
                            try self.sized(item);
                            self.at_item += 1;
                        },
                    }
                }
                self.ctx.known = self.known_before;
                try self.flexLines(level, available);
                self.step = .cross;
                self.at_item = 0;
            },
            .cross => {
                while (self.at_item < self.items.len) {
                    if (self.askAcross(&self.items[self.at_item])) return .layout;
                    self.at_item += 1;
                }
                self.at_item = 0;
                if (self.collapses) {
                    try self.setAside(level, available);
                    continue;
                }
                if (self.finishLines(level, available)) return .nothing;
                self.step = .place;
            },
            .place => {
                while (self.at_line < self.lines.items.len) {
                    const line = &self.lines.items[self.at_line];
                    if (self.at_item == line.first + line.count) {
                        self.at_line += 1;
                        continue;
                    }
                    if (self.at_item == line.first) self.at = self.beginLine(line);
                    self.current = &self.items[self.at_item];
                    self.at_item += 1;
                    self.give(line, self.current);
                    self.asked_for = .place;
                    return .layout;
                }
                self.step = .aside;
                self.at_item = 0;
            },
            .aside => {
                if (self.at_item < self.aside.len) {
                    self.current = &self.aside[self.at_item];
                    self.at_item += 1;
                    self.giveNothing(self.current);
                    self.asked_for = .aside;
                    return .layout;
                }
                try self.finish(level);
                return .nothing;
            },
        };
    }

    /// `current` answered what it was asked for.
    fn hear(self: *Flex) Allocator.Error!void {
        const item = self.current;
        switch (self.asked_for) {
            .nothing, .contents => {},
            .held => item.widths = self.byRatio(item, self.answer),
            .height => {
                try keepMeasure(self.ctx, item.box, &self.offer, self.measured_width, !self.ctx.measuring);
                self.ctx.measuring = self.measuring;
            },
            .across => {
                const placed = !self.ctx.measuring;
                self.ctx.measuring = self.measuring;
                const tree = self.ctx.tree;
                const record = tree.itemOf(item.box).?;
                item.cross = tree.get(item.box).width;
                item.across = .known;
                if (std.math.isNan(record.across.height)) {
                    if (tree.keptAnswers(item.box)) |kept| kept.across.clearRetainingCapacity();
                } else try box_tree.Answers.keep(self.ctx.allocator, &(try tree.answersOf(self.ctx.allocator, item.box)).across, record.across);
                record.across = .{
                    .available_width = self.offer.width,
                    .available_height = self.offer.height orelse nan,
                    .height = record.offered.height,
                    .definite = record.offered.definite,
                    .placed = placed,
                    .asked = self.offer.baseline,
                    .width = item.cross,
                    .baseline = tree.baselineOf(item.box),
                };
            },
            .place => self.place(&self.lines.items[self.at_line], item),
            .aside => self.placeAside(item),
        }
        self.asked_for = .nothing;
    }

    /// `widths`, of the contents of an item of a column, as they are where it has an aspect
    /// ratio and a height of its own (block.zig `begin`).
    fn byRatio(self: *const Flex, item: *const Item, widths: block.Intrinsic) block.Intrinsic {
        const style = self.ctx.tree.get(item.box).style;
        if (style.aspect_ratio <= 0) return widths;
        const own = style_mod.contentSize(style, style.height, self.height, item.extra_height) orelse return block.bothByRatio(style, widths, self.height, item.extra_width, item.extra_height);
        return block.evenly(block.ratioWidth(style, style_mod.clamp(style, own, style.min_height, style.max_height, self.height, item.extra_height), item.extra_width, item.extra_height));
    }

    /// The items are asked for their contents from here on, in a container of which so
    /// much is known.
    noinline fn asks(self: *Flex) Allocator.Error!void {
        const tree = self.ctx.tree;
        if (self.axes.main_far or self.axes.cross_far) {
            const from = scrollsFrom(tree.get(self.index).style);
            try tree.keepNear(self.ctx.allocator, from.right, from.bottom);
        }
        self.ctx.known = .{ .box = self.index, .width = self.width, .height = self.height, .quirk_height = self.offer.quirk_height };
    }

    fn describe(self: *const Flex, index: Index) Item {
        const box = self.ctx.tree.get(index);
        const style = box.style;
        const container = self.ctx.tree.get(self.index).style;
        const basis = self.width orelse 0;
        const pad = style_mod.paddings(style, basis);
        const border = box.border();
        var item: Item = .{
            .box = index,
            .order = if (container.is_webkit_box) style.box_order else style.order,
            .grow = if (container.is_webkit_box) style.box_flex else style.flex_grow,
            .shrink = if (container.is_webkit_box) style.box_flex else style.flex_shrink,
            .margin = undefined,
            .auto = undefined,
            .frame_width = pad[left] + pad[right] + border[left] + border[right],
            .frame_height = pad[top] + pad[bottom] + border[top] + border[bottom],
            .extra_width = style_mod.sizingExtra(style, pad, border, true),
            .extra_height = style_mod.sizingExtra(style, pad, border, false),
            .place = .start,
            .safe = false,
            .stretches = false,
            .collapsed = style.visibility == .collapse,
        };
        for (style_mod.margins(style, basis), &item.margin, &item.auto) |margin, *used, *automatic| {
            used.* = margin orelse 0;
            automatic.* = margin == null;
        }
        // One with an automatic margin across is where its margins put it (9.6 step
        // 1), and is not stretched.
        const start = self.axes.crossStart();
        if (!item.auto[start] and !item.auto[opposite(start)]) self.alignItem(style, &item);
        // One that says so itself is as large across as its line, whatever aligns it (CSS
        // Sizing 4 `stretch`; Chrome).
        if ((if (self.axes.across) style.height.kind else style.width.kind) == .stretch) {
            item.stretches = true;
            item.fills = true;
            if (item.place != .first_baseline) item.place = .start;
        }
        return item;
    }

    /// 8.3: where it stands across its line.
    fn alignItem(self: *const Flex, style: *const LayoutStyle, item: *Item) void {
        const axes = self.axes;
        const own = alignOf(self.ctx.tree.get(self.index).style, style);
        item.safe = own.safe;
        const from_start = axes.cross_far == axes.cross_start_far;
        item.place = switch (own.position) {
            // A cross size that is a percentage of nothing is not automatic
            // (csswg-drafts#4312).
            .normal, .auto, .stretch => stretched: {
                item.stretches = (if (axes.across) style.height.kind else style.width.kind) == .auto;
                break :stretched .start;
            },
            .baseline => .first_baseline,
            .last_baseline => .last_baseline,
            .center => .middle,
            .flex_start => .start,
            .flex_end => .end,
            .start, .left, .space_between, .space_around, .space_evenly => if (from_start) .start else .end,
            .end, .right => if (from_start) .end else .start,
            .self_start, .self_end => own_side: {
                // The side is of the item's own writing mode.
                const far = block.beginsLast(style.writing_mode, style.direction, if (axes.across) .down else .across);
                break :own_side if ((far == axes.cross_far) == (own.position == .self_start)) .start else .end;
            },
        };
    }

    /// The size of the content box on the main axis, where it is definite.
    fn definiteMain(self: *const Flex) ?f64 {
        return if (self.axes.across) self.width else self.height;
    }

    // ------------------------------------------------------------------
    // 9.2: the flex base size and the hypothetical main size of each item
    // ------------------------------------------------------------------

    /// What `item` is asked for before its sizes on the main axis are known (`sized`):
    /// its contents, where one of those is by them.
    fn toSize(self: *Flex, item: *Item) Question {
        self.current = item;
        switch (self.whatToAsk(item)) {
            .nothing => {},
            .widths => {
                self.asked_for = .contents;
                return .widths;
            },
            .height => if (self.toMeasure(item)) return .layout,
        }
        return .nothing;
    }

    /// Whether `item` is as wide as its column but for what its contents say
    /// (`max-width: min-content`), or has its height by a width that they hold so.
    noinline fn isHeldAcross(self: *const Flex, item: *const Item) bool {
        if (self.axes.across) return false;
        const box = self.ctx.tree.get(item.box);
        const style = box.style;
        if (box.replaced == .no and style.width.kind == .auto and self.shareOfRoom() != null) return true;
        return box.replaced == .no and block.isHeldByContents(style) and (item.stretches or style.aspect_ratio > 0);
    }

    /// Whether what `item` adds to the width of what is around the container is its
    /// flex basis, which it cannot leave in one direction at the least
    /// (`Widths.add`).
    fn isRigid(self: *const Flex, item: *const Item) bool {
        return (item.grow == 0 or item.shrink == 0) and self.definiteBase(self.ctx.tree.get(item.box).style, item) != null;
    }

    /// Whether one of the sizes of an item of a row is `fit-content`.
    fn fitsRoom(self: *const Flex, item: *const Item) bool {
        const style = self.ctx.tree.get(item.box).style;
        return self.basisOf(style).kind == .fit_content or style.min_width.kind == .fit_content or style.max_width.kind == .fit_content;
    }

    /// Whether it cannot get from there to `width`, of its border box.
    fn isStuck(self: *const Flex, item: *const Item, width: f64) bool {
        const base = item.base + item.frame(self.axes);
        return (width > base and item.grow == 0) or (width < base and item.shrink == 0);
    }

    /// The largest height of the container's content box, null for none. `basis`: what
    /// a percentage is of. (No less than its least one, which has the last word: CSS 2
    /// 10.7.) Of one that is asked how wide its contents are, the paddings in percent are
    /// none, as they are for how wide it is itself (CSS Sizing 3 5.2.1); its box has those of
    /// the layout before, if there was one.
    fn largestHeight(self: *const Flex, basis: ?f64) ?f64 {
        const box = self.ctx.tree.get(self.index);
        const style = box.style;
        const most = style_mod.resolve(style, style.max_height, basis) orelse return null;
        const least = style_mod.resolve(style, style.min_height, basis) orelse 0;
        const pad = if (self.width == null) style_mod.paddings(style, 0) else box.padding;
        return @max(0, @max(most, least) - style_mod.sizingExtra(style, pad, box.border(), false));
    }

    fn basisOf(self: *const Flex, style: *const LayoutStyle) LayoutLength {
        if (style.flex_basis.kind != .auto) return style.flex_basis;
        return if (self.axes.across) style.width else style.height;
    }

    /// 9.2 step 3 A: the flex base size that the flex basis says, null where that
    /// is by the contents.
    fn definiteBase(self: *const Flex, style: *const LayoutStyle, item: *const Item) ?f64 {
        const basis = self.basisOf(style);
        if (basis.kind == .stretch) return self.filling(item);
        const base = style_mod.contentSize(style, basis, self.wholeOf(item, &.{basis}), if (self.axes.across) item.extra_width else item.extra_height) orelse return null;
        // (A table or a fieldset with other lines has its borders and paddings inside, and its width and its height count them already: turn.zig `outside`.)
        if (self.ctx.tree.has_turned and style.flex_basis.kind == .length and style.box_sizing == .content_box) return base + turned.frameInside(self.ctx.tree, item.box)[@intFromBool(!self.axes.across)];
        return base;
    }

    /// What a percentage in one of `lengths` of `item` on the main axis is of: how large the container is there; and where nothing says that of a column, the room that there is for an item
    /// whose lines go down ("an additional constraint is used as a fallback", CSS Writing Modes 4 7.3.1; Chrome 160 and Firefox 162).
    fn wholeOf(self: *const Flex, item: *const Item, lengths: []const LayoutLength) ?f64 {
        if (self.definiteMain()) |main| return main;
        if (self.axes.across or !self.goesDown(item)) return null;
        for (lengths) |length| if (length.has_percent) return turned.roomAlong(self.ctx, item.box);
        return null;
    }

    /// The size on the main axis of the content box of an `item` that fills its container
    /// (CSS Sizing 3 4.2 `stretch`), null where that has none before its items have theirs.
    fn filling(self: *const Flex, item: *const Item) ?f64 {
        return @max(0, (self.definiteMain() orelse return null) - item.around(self.axes));
    }

    noinline fn whatToAsk(self: *Flex, item: *Item) enum { nothing, widths, height } {
        const tree = self.ctx.tree;
        const box = tree.get(item.box);
        const style = box.style;
        const across = self.axes.across;
        const base = self.definiteBase(style, item);
        item.by_contents = base == null;
        const min = if (across) style.min_width else style.min_height;
        const max = if (across) style.max_width else style.max_height;
        item.asks = item.by_contents or block.isNamed(min) or block.isNamed(max) or block.isTable(style) or block.holdsTable(tree, item.box) or
            (self.hasAutomaticMinimum(box) and !self.staysAbove(box, item, base.?));
        if (!item.asks or box.replaced != .no) return .nothing;
        return if (across) .widths else .height;
    }

    /// 4.5: a scroll container has no automatic least size, nor has a body whose overflow
    /// is the viewport's (Chrome and Firefox). (Nor has one with `contain: size` in Chrome,
    /// whatever `contain-intrinsic-size` says that its contents take; it is held by that
    /// here, as the text says and Firefox does.)
    /// Nor has an item of a `-webkit-box` (Chrome 159, Firefox 162 and Safari 27.3; docs/deviations.md; GitHub #2494).
    fn hasAutomaticMinimum(self: *const Flex, box: *const Box) bool {
        const style = box.style;
        if (self.ctx.tree.get(self.index).style.is_webkit_box) return false;
        if (self.axes.across) return style.min_width.kind == .auto and !style_mod.scrolls(style.overflow_x);
        return style.min_height.kind == .auto and !style_mod.scrolls(style.overflow_y);
    }

    /// Whether an item with a size of its own never gets smaller than that, so that
    /// nobody has to ask how small it might be: it does not shrink, or it is alone
    /// on a line that has room for it. (Blink's: ConstructAndAppendFlexItems,
    /// "This is an extremely subtle optimization.")
    fn staysAbove(self: *const Flex, box: *const Box, item: *const Item, base: f64) bool {
        const own = self.specified(box, item) orelse return false;
        if (own > base) return false;
        if (item.shrink == 0) return true;
        const main = self.definiteMain() orelse return false;
        return own + item.around(self.axes) <= main and (self.wraps or self.items.len == 1);
    }

    /// 4.5's specified size suggestion. A percentage in that of a control is of nothing:
    /// it is one of the "compressible replaced elements", which `width: 100%` lets shrink
    /// with what is around them (CSS Sizing 3 5.2.2; Chrome and Firefox. A picture is one
    /// too by the text and in Firefox, but not in Chrome, and not here: it is held by its
    /// natural size).
    fn specified(self: *const Flex, box: *const Box, item: *const Item) ?f64 {
        const across = self.axes.across;
        const style = box.style;
        const basis = if (replaced.isControl(box.replaced)) 0 else self.wholeOf(item, &.{style.height});
        return style_mod.contentSize(style, if (across) style.width else style.height, basis, if (across) item.extra_width else item.extra_height);
    }

    /// The cross size of `item`'s content box where that is definite before the
    /// lines have theirs (9.8 cases 1 and 3): its own, or that of the only line.
    fn crossBefore(self: *const Flex, box: *const Box, item: *const Item) ?f64 {
        const style = box.style;
        if (self.axes.across) {
            // (Asked how wide its contents are, the container has no height yet.)
            if (self.width == null) return block.definiteHeight(self.ctx, item.box);
            const own = style_mod.contentSize(style, style.height, self.height, item.extra_height) orelse stretched: {
                if (!item.stretches or self.wraps) return null;
                break :stretched @max(0, (self.height orelse return null) - item.margin[top] - item.margin[bottom] - item.frame_height);
            };
            return @max(block.withinHeight(style, own, self.height, item.extra_height, self.ofItself(box, item, null)), self.leastBefore(style, item) orelse 0);
        }
        const own = style_mod.contentSize(style, style.width, self.width, item.extra_width) orelse stretched: {
            if (!item.stretches or self.wraps) return null;
            break :stretched @max(0, (self.width orelse return null) - item.margin[left] - item.margin[right] - item.frame_width);
        };
        return @max(block.within(style, own, self.width, item.extra_width, self.widthsOf(box, item, null), own), self.leastBefore(style, item) orelse 0);
    }

    /// The least that the content box of `item` is across the only line, where its least size there is `stretch` and that is definite before the line has its
    /// size: what the container has room for (CSS Sizing 4 4.2; Chrome 160 and Safari 27.3, and Firefox 162 where the item is stretched).
    fn leastBefore(self: *const Flex, style: *const LayoutStyle, item: *const Item) ?f64 {
        const across = self.axes.across;
        if (self.wraps or (if (across) style.min_height.kind else style.min_width.kind) != .stretch) return null;
        const room = (if (across) self.height else self.width) orelse return null;
        return @max(0, room - self.axes.crossOf(&item.margin) - item.crossFrame(self.axes));
    }

    /// 9.2 step 3, with the item's contents known if it `asks`.
    noinline fn sized(self: *Flex, item: *Item) Allocator.Error!void {
        const tree = self.ctx.tree;
        const box = tree.get(item.box);
        const style = box.style;
        const across = self.axes.across;
        const extra = if (across) item.extra_width else item.extra_height;
        const main = self.wholeOf(item, &.{ style.min_height, style.max_height });
        const contents: Contents = if (item.asks) try self.contentsOf(box, item) else .{};
        const basis = self.basisOf(style);
        // `fit-content`: of the room that the line has for it alone.
        const filling_size = self.filling(item);
        const room = filling_size orelse if (self.pressed) 0 else inf;
        // A, or C and E: "its used flex basis in place of its main size, treating a
        // value of content as max-content".
        // (What says how high a table is says nothing of its captions, which its box has too: it is their wrapper, CSS Tables 3 2.)
        // (As high as they were when it was measured: a caption with a height in percent may have another one since it was laid out in the height that the table got.)
        const captions: f64 = if (across or tree.captions.count() == 0) 0 else if (tree.itemOf(item.box)) |record| record.measured.captions else 0;
        item.base = if (self.definiteBase(style, item)) |base| base + captions else switch (basis.kind) {
            .min_content => contents.least,
            .fit_content => contents.named(.fit_content, style_mod.roomToFit(style, basis, self.wholeOf(item, &.{basis}), extra, room, room)),
            // (An item of a `-webkit-box` that says nothing begins no wider than there is room for it, and does not shrink where `-webkit-box-flex` does not say so: Chrome 160.)
            else => if (across and tree.get(self.index).style.is_webkit_box) contents.named(.fit_content, room) else contents.most,
        };
        const max = if (across) style.max_width else style.max_height;
        const min = if (across) style.min_width else style.min_height;
        // (Asked how narrow it may be, one that is no wider than its contents is that:
        // Chrome and Firefox.)
        item.most = if (block.isNamed(max)) contents.named(max.kind, style_mod.roomToFit(style, max, main, extra, if (self.pressed) inf else room, inf)) else if (max.kind == .stretch) filling_size orelse inf else if (style_mod.resolve(style, max, main)) |most| @max(0, most - extra) + captions else inf;
        // 4.5: the content-based minimum size is no more than the size that the item
        // says, nor than its largest one.
        item.least = if (self.hasAutomaticMinimum(box))
            (if (item.asks) @min((self.specified(box, item) orelse inf) + captions, contents.suggested, item.most) else 0)
        else if (block.isNamed(min)) contents.named(min.kind, style_mod.roomToFit(style, min, main, extra, room, 0)) else if (min.kind == .stretch) filling_size orelse 0 else if (style_mod.resolve(style, min, main)) |least| @max(0, least - extra) + captions else 0;
        if (block.isTable(style) or block.holdsTable(tree, item.box)) item.least = @max(item.least, contents.least);
        item.most = @max(item.most, item.least);
        item.hypothetical = @max(item.least, @min(item.most, item.base));
        item.main = item.hypothetical;
    }

    /// What an item's contents take on the main axis, at the least and at the most,
    /// and its content size suggestion (4.5).
    const Contents = struct {
        least: f64 = 0,
        most: f64 = 0,
        suggested: f64 = 0,

        fn named(self: *const Contents, kind: LayoutLength.Kind, room: f64) f64 {
            return switch (kind) {
                .min_content => self.least,
                .max_content => self.most,
                else => @min(@max(self.least, room), self.most),
            };
        }
    };

    /// How wide the content box of `item` is where the item fills the container, which a
    /// picture does that has a ratio and no size of its own (CSS 2 10.3.2; replaced.zig
    /// `contentSize`), and gets smaller from there. Null in a container that is as wide as
    /// what is in it.
    fn roomFor(self: *const Flex, item: *const Item) ?f64 {
        return @max(0, (self.width orelse return null) - item.margin[left] - item.margin[right] - item.frame_width);
    }

    fn contentsOf(self: *Flex, box: *const Box, item: *const Item) Allocator.Error!Contents {
        const tree = self.ctx.tree;
        const across = self.axes.across;
        const cross = self.crossBefore(box, item);
        // (One that has no size of its own there is no less than that by its ratio.)
        const least = if (cross == null) self.leastBefore(box.style, item) else null;
        if (box.replaced != .no) {
            if (fitted.isFitted(box)) return self.contentsOfField(box, item, cross);
            const own = try tree.naturalOf(self.ctx.reader, item.box);
            var size = replaced.mainSizeOfItem(box, own, self.width, self.height, item.extra_width, item.extra_height, across, cross orelse if (across or self.width != null) null else item.cross - item.frame_width, self.roomFor(item));
            if (least) |other| size = @max(size, replaced.mainSizeOfItem(box, own, self.width, self.height, item.extra_width, item.extra_height, across, other, self.roomFor(item)));
            return .{ .least = size, .most = size, .suggested = size };
        }
        const record = tree.itemOf(item.box).?;
        var out: Contents = undefined;
        if (across) {
            // (A table whose rows go across counts with what its ratio makes of its lines: turned.zig `widths`.)
            const least_width = if (box.style.aspect_ratio > 0 and block.holdsTable(tree, item.box)) record.most else record.least;
            out = .{ .least = least_width, .most = record.most, .suggested = least_width };
        } else {
            const height = record.measured.contents;
            const lines: block.Intrinsic = (if (block.crossesLines(box.style)) try turned.linesOf(self.ctx, item.box) else null) orelse block.evenly(height);
            out = .{ .least = lines.min, .most = lines.max, .suggested = lines.min };
        }
        const style = box.style;
        const ratio = style.aspect_ratio;
        if (ratio <= 0) return out;
        // 4.5: "clamped, if it has a preferred aspect ratio, by any definite minimum and
        // maximum cross sizes converted through the aspect ratio".
        const basis = if (across) self.height else self.width;
        for ([_]*f64{ &out.least, &out.most, &out.suggested }) |size| {
            size.* = block.heldByRatio(style, size.*, across, basis, item.extra_width, item.extra_height);
            if (least) |other| size.* = @max(size.*, if (across) block.ratioWidth(style, other, item.extra_width, item.extra_height) else block.ratioHeight(style, other, item.extra_width, item.extra_height).?);
            // One that its contents say (`max-width: min-content`) counts too (Chrome and Firefox).
            const widths = if (across) null else item.widths;
            if (widths == null) continue;
            const width = block.ratioWidth(style, size.*, item.extra_width, item.extra_height);
            const held = block.within(style, width, basis, item.extra_width, widths, width);
            if (held != width) size.* = block.ratioHeight(style, held, item.extra_width, item.extra_height).?;
        }
        // 9.2 step 3 B, CSS Sizing 4 4.2: from its other size, but no smaller than its
        // contents need.
        // (Of one whose lines go down that nothing says a width of, the lines came first, and are in `out`.)
        const other = cross orelse if (across or (least == null and self.goesDown(item))) return out else @max(record.measured.width - item.frame_width, least orelse 0);
        const size = if (across) block.ratioWidth(style, other, item.extra_width, item.extra_height) else block.ratioHeight(style, other, item.extra_width, item.extra_height).?;
        return .{ .least = size, .most = size, .suggested = @max(size, out.suggested) };
    }

    // ------------------------------------------------------------------
    // How high an item is at a width
    // ------------------------------------------------------------------

    /// The width of `item`'s border box for `measure`: the one that it will have, or
    /// NaN for the one that it makes itself.
    fn widthToMeasure(self: *const Flex, item: *const Item) f64 {
        if (self.axes.across) return item.main + item.frame_width;
        // Asked how wide its contents are, a column measures each item as wide as
        // that one's are (`intrinsic`).
        const width = self.width orelse return item.cross;
        if (self.shareOfRoom()) |room| {
            const box = self.ctx.tree.get(item.box);
            if (box.replaced == .no and box.style.width.kind == .auto) if (item.widths) |*own| {
                const its = @max(0, room - item.margin[left] - item.margin[right] - item.frame_width);
                return item.frame_width + block.within(box.style, @min(own.max, @max(own.min, its)), self.width, item.extra_width, own.*, own.max);
            };
        }
        if (!item.stretches or self.wraps) return nan;
        return self.stretchedAcross(item, width);
    }

    /// How wide the room is that each column has of a container that goes on beside itself, where `flex-line-count` says that there are several (CSS Flexbox 2 6.1: "subtracting the size of N-1 gaps from
    /// the normal available space, then dividing the leftover by N"). TODO: the same of the height of a row, for items whose lines go down.
    fn shareOfRoom(self: *const Flex) ?f64 {
        if (!self.wraps or self.axes.across) return null;
        const count: f64 = @floatFromInt(self.ctx.tree.get(self.index).style.flex_line_count);
        if (count <= 1) return null;
        return @max(0, (self.width orelse return null) - (count - 1) * self.line_gap) / count;
    }

    /// The border box of an item of a column that is stretched to a line `room`
    /// wide, or of a row to one `room` high: held by its least and largest size (9.4
    /// step 5).
    fn stretchedAcross(self: *const Flex, item: *const Item, room: f64) f64 {
        const box = self.ctx.tree.get(item.box);
        const style = box.style;
        const own = self.filledAcross(item, room) - item.crossFrame(self.axes);
        // (One whose least size is `stretch` is no less, whatever the largest one is: CSS Sizing 4 4.2, CSS 2 10.4.)
        if ((if (self.axes.across) style.min_height.kind else style.min_width.kind) == .stretch) return own + item.crossFrame(self.axes);
        if (self.axes.across) return item.frame_height + block.withinHeight(style, own, self.height, item.extra_height, self.ofItself(box, item, item.main));
        return item.frame_width + block.within(style, own, self.width, item.extra_width, self.widthsOf(box, item, item.main), own);
    }

    /// The same before anything holds it.
    fn filledAcross(self: *const Flex, item: *const Item, room: f64) f64 {
        const frame = item.crossFrame(self.axes);
        return frame + @max(0, room - self.axes.crossOf(&item.margin) - frame);
    }

    /// The border box of an item of a row for what is in it, where its contents hold it on one side (`block.isHeldInside`): the other limit is known before them,
    /// and no percentage is of more than that lets it be (GitHub #2352). `stretch` is the line here, so that such a limit holds nothing.
    fn insideAcross(self: *const Flex, item: *const Item, room: f64) f64 {
        const own = self.filledAcross(item, room) - item.frame_height;
        return item.frame_height + block.withinHeight(self.ctx.tree.get(item.box).style, own, self.height, item.extra_height, null);
    }

    /// The border box across its line of an item that is not stretched, where its least or its
    /// largest size there is `stretch`: no less, or no more, than the line has room for, once
    /// that is known (Chrome). Until then it was what the container has room for. NaN where that
    /// comes to the same, and of any other item: it makes that itself.
    noinline fn heldByLine(self: *const Flex, item: *const Item, line: f64) f64 {
        if (self.line_cross != null) return nan;
        const axes = self.axes;
        const box = self.ctx.tree.get(item.box);
        const style = box.style;
        const least = if (axes.across) style.min_height else style.min_width;
        const most = if (axes.across) style.max_height else style.max_width;
        if (least.kind != .stretch and most.kind != .stretch) return nan;
        const frame = item.crossFrame(axes);
        const room = @max(0, line - axes.crossOf(&item.margin) - frame);
        // As large as it says, or as its contents are, held to what the other of the two says.
        const own = if (axes.across) high: {
            const height = style_mod.contentSize(style, style.height, self.height, item.extra_height) orelse self.heightByWidth(box, item, item.main).?;
            break :high block.withinHeight(style, height, self.height, item.extra_height, self.ofItself(box, item, item.main));
        } else wide: {
            const width = style_mod.contentSize(style, style.width, self.width, item.extra_width) orelse item.cross - frame;
            break :wide block.within(style, width, self.width, item.extra_width, self.widthsOf(box, item, item.main), width);
        };
        const below = if (most.kind == .stretch) @min(own, room) else own;
        const size = frame + if (least.kind == .stretch) @max(below, room) else below;
        return if (size == item.cross) nan else size;
    }

    /// The same of a control that is as large as the text that it shows (fitted.zig): as wide as this at the least, and at the most, and as high as its lines are.
    noinline fn contentsOfField(self: *Flex, box: *const Box, item: *const Item, cross: ?f64) Allocator.Error!Contents {
        if (self.axes.across) {
            const widths = try fitted.widthsOf(self.ctx, item.box);
            return .{ .least = widths.min, .most = widths.max, .suggested = widths.min };
        }
        const natural = if (cross) |width| try fitted.naturalIn(self.ctx, item.box, width) else try fitted.naturalOf(self.ctx, item.box, self.roomFor(item));
        const height = replaced.mainSizeOfItem(box, natural, self.width, self.height, item.extra_width, item.extra_height, false, cross, self.roomFor(item));
        return .{ .least = height, .most = height, .suggested = height };
    }

    /// The natural size of replaced item `item`: that of a control that is as large as its text as it was measured last, which is in the width that it has.
    fn naturalOf(self: *const Flex, box: *const Box, item: *const Item) ?platform.NaturalSize {
        return if (fitted.isFitted(box)) fitted.known(self.ctx.tree, item.box) else self.ctx.tree.naturals.get(item.box);
    }

    /// How high an item of a row is of itself, `width` wide, where that holds it (block.zig
    /// `withinHeight`). Null of one that is not held so, or was not measured yet.
    fn ofItself(self: *const Flex, box: *const Box, item: *const Item, width: ?f64) ?f64 {
        return if (block.isHeldHigh(box.style)) self.heightByWidth(box, item, width) else null;
    }

    /// The same of any: what its ratio makes of `width`, or how high its contents are.
    fn heightByWidth(self: *const Flex, box: *const Box, item: *const Item, width: ?f64) ?f64 {
        const style = box.style;
        const tree = self.ctx.tree;
        if (box.replaced != .no) return replaced.mainSizeOfItem(box, self.naturalOf(box, item), self.width, self.height, item.extra_width, item.extra_height, false, width, self.roomFor(item));
        const main = width orelse return null;
        return block.ratioHeight(style, main, item.extra_width, item.extra_height) orelse tree.itemOf(item.box).?.measured.contents;
    }

    /// What the contents of an item of a column take across it, where they say how wide it
    /// may be. A picture's are its own width, by its `height` where it has that.
    fn widthsOf(self: *const Flex, box: *const Box, item: *const Item, height: ?f64) ?block.Intrinsic {
        if (box.replaced == .no or !block.isHeldByContents(box.style)) return item.widths;
        const width = replaced.sizeOfItem(box, self.naturalOf(box, item), self.width, self.height, item.extra_width, item.extra_height, null, height, self.roomFor(item))[0];
        return .{ .min = width, .max = width };
    }

    /// Whether `item` has to be laid out for how high it is, as wide as it is to be: it
    /// was not asked before (box_tree.Item.measured). One that is aligned by its
    /// baseline is laid out for good, since only that says where the baseline is;
    /// nothing stretches it, so it is as it will be.
    fn toMeasure(self: *Flex, item: *Item) bool {
        const width = self.widthToMeasure(item);
        if (self.isMeasured(item, width)) return false;
        self.current = item;
        self.asked_for = .height;
        self.measured_width = width;
        self.measuring = self.ctx.measuring;
        self.ctx.measuring = !self.isByItsLine(item);
        return true;
    }

    /// Whether the place of `item` across its line is by a line in it, which only a layout of
    /// all that is in it says. In a column it is by the item's edge (`baselineOf`).
    fn isByItsLine(self: *const Flex, item: *const Item) bool {
        return (item.place == .first_baseline or item.place == .last_baseline) and (self.axes.across or self.goesDown(item));
    }

    /// Whether the lines of `item` lie along the items of a column.
    fn goesDown(self: *const Flex, item: *const Item) bool {
        return block.crossesLines(self.ctx.tree.get(item.box).style);
    }

    /// Whether it is known; if not, `offer` is what it is to be laid out in.
    noinline fn isMeasured(self: *Flex, item: *const Item, width: f64) bool {
        const tree = self.ctx.tree;
        // (Asked in a column, it is asked for how high its contents are.)
        const by_contents = !self.axes.across;
        self.offer.width = self.width orelse 0;
        self.offer.baseline = self.baselineAsked(item);
        if (wasMeasured(tree, item.box, &.{
            .available_width = self.offer.width,
            .available_height = self.height orelse nan,
            .given_width = width,
            .by_contents = by_contents,
            .asked = self.offer.baseline,
            .placed = self.isByItsLine(item),
        })) return true;
        tree.itemOf(item.box).?.offered = .{ .width = width, .by_contents = by_contents };
        return false;
    }

    /// Which baseline `item` is asked for: the one that it is aligned by, else the
    /// one that the container is asked for, which may be this item's. (Those of a
    /// column's lines are no part of its items' places.)
    fn baselineAsked(self: *const Flex, item: *const Item) box_tree.AskedBaseline {
        return if (!self.axes.across and !self.goesDown(item)) self.asked else switch (item.place) {
            .first_baseline => .first,
            .last_baseline => .last,
            else => self.asked,
        };
    }

    // ------------------------------------------------------------------
    // 9.3 and 9.7: lines, and the main size of each item
    // ------------------------------------------------------------------

    /// Step 5: the items in lines, none longer than `room` that has more than one.
    ///
    /// Sizes are counted in whole 64ths of a px here, as Chrome and Safari have
    /// them: three items of 33.34% are on one line in the browsers.
    fn breakLines(self: *Flex, room: f64) Allocator.Error!void {
        const limit = whole64ths(room);
        if (self.ctx.tree.get(self.index).style.flex_wrap.balances() and try self.balanceLines(limit)) return;
        var first: usize = 0;
        var sum: f64 = 0;
        var counted: f64 = 0;
        for (self.items, 0..) |*item, i| {
            const outer = item.hypothetical + item.around(self.axes);
            const gap = if (i == first) 0 else self.gap;
            if (self.wraps and i > first and counted + whole64ths(gap) + whole64ths(outer) > limit) {
                try self.lines.append(self.allocator, .{ .first = first, .count = i - first, .sum = sum });
                first = i;
                sum = outer;
                counted = whole64ths(outer);
                continue;
            }
            sum += gap + outer;
            counted += whole64ths(gap) + whole64ths(outer);
        }
        if (first < self.items.len) try self.lines.append(self.allocator, .{ .first = first, .count = self.items.len - first, .sum = sum });
    }

    /// Whether the lines are to be as many as `flex-line-count` says at the least.
    fn isBalanced(self: *const Flex) bool {
        const style = self.ctx.tree.get(self.index).style;
        return style.flex_line_count > 1 and style.flex_wrap.balances();
    }

    /// How narrow the container may be for items of `sizes` on so many lines as it says: its largest size then (CSS Flexbox 2 says nothing of that; Chrome 160, the only one that has balanced lines).
    fn narrowestOf(self: *const Flex, sizes: []const f64) f64 {
        const most: usize = self.ctx.tree.get(self.index).style.flex_line_count;
        var least: f64 = 0;
        var all: f64 = 0;
        for (sizes, 0..) |size, i| {
            least = @max(least, size);
            all += @max(0, size) + if (i == 0) 0 else self.gap;
        }
        // (Of the places for the ends of the lines so many are tried as a length has digits.)
        for (0..64) |_| {
            if (all - least <= 1.0 / 128.0) break;
            const room = (least + all) / 2;
            var lines: usize = 1;
            var sum: f64 = 0;
            for (sizes, 0..) |given, i| {
                const size = @max(0, given);
                if (i != 0 and sum + self.gap + size > room) {
                    lines += 1;
                    sum = size;
                } else sum += size + if (i == 0) 0 else self.gap;
            }
            if (lines <= most) all = room else least = room;
        }
        return @round(all * 64) / 64;
    }

    /// 9.7 of CSS Flexbox 2: the items on so many lines as they would take otherwise, or as `flex-line-count` says, and the squares of what is left of each come to the least. "If multiple possible sequence
    /// assignments have equal minimum error, select the sequence that assigns the most items to the first line [...] the second line; etc." False where there are too many ways to try: they are
    /// filled one after the other then.
    ///
    /// (As many lines have as much in them, whatever is on which: the least sum of the squares of their own lengths is the same.)
    noinline fn balanceLines(self: *Flex, limit: f64) Allocator.Error!bool {
        const items = self.items;
        const count = items.len;
        if (count < 2) return false;
        const allocator = self.allocator;
        const gap = whole64ths(self.gap);
        // Where each item begins if all are on one line. "Floored at 0."
        const starts = try allocator.alloc(f64, count + 1);
        starts[0] = 0;
        for (items, 0..) |*item, i| starts[i + 1] = starts[i] + whole64ths(@max(0, item.hypothetical + item.around(self.axes))) + gap;
        const Ways = struct {
            starts: []const f64,
            gap: f64,
            limit: f64,

            fn length(ways: *const @This(), first: usize, last: usize) f64 {
                return ways.starts[last] - ways.starts[first] - ways.gap;
            }

            fn fits(ways: *const @This(), first: usize, last: usize) bool {
                return last == first + 1 or ways.length(first, last) <= ways.limit;
            }
        };
        const ways: Ways = .{ .starts = starts, .gap = gap, .limit = limit };
        var needed: usize = 1;
        var first: usize = 0;
        for (1..count) |i| if (!ways.fits(first, i + 1)) {
            needed += 1;
            first = i;
        };
        const lines = @min(count, @max(needed, self.ctx.tree.get(self.index).style.flex_line_count));
        // The first and the last item that each line may begin with.
        const from = try allocator.alloc(usize, lines + 1);
        const to = try allocator.alloc(usize, lines + 1);
        to[0] = 0;
        for (1..lines) |k| {
            var last = to[k - 1] + 1;
            while (last < count - (lines - k) and ways.fits(to[k - 1], last + 1)) last += 1;
            to[k] = last;
        }
        from[lines], to[lines] = .{ count, count };
        var k = lines;
        while (k > 0) {
            k -= 1;
            from[k] = from[k + 1] - 1;
            while (from[k] > k and ways.fits(from[k] - 1, from[k + 1])) from[k] -= 1;
        }
        from[0] = 0;
        var work: usize = 0;
        for (from[0..lines], to[0..lines], from[1..], to[1..]) |a, b, c, d| work +|= (b - a + 1) *| (d - c + 1);
        if (work > 1 << 24) return false;
        // How little what begins with an item on line k comes to, and where that line ends.
        const inf_ = std.math.inf(f64);
        const ends = try allocator.alloc([]u32, lines);
        var below: []f64 = try allocator.dupe(f64, &.{0});
        k = lines;
        while (k > 0) {
            k -= 1;
            const own = try allocator.alloc(f64, to[k] - from[k] + 1);
            ends[k] = try allocator.alloc(u32, own.len);
            for (own, ends[k], from[k]..) |*least, *end, i| {
                least.* = inf_;
                end.* = 0;
                for (from[k + 1]..to[k + 1] + 1) |j| {
                    if (j <= i) continue;
                    if (!ways.fits(i, j)) break;
                    const length = ways.length(i, j);
                    const sum = length * length + below[j - from[k + 1]];
                    if (sum <= least.*) {
                        least.* = sum;
                        end.* = @intCast(j);
                    }
                }
            }
            below = own;
        }
        if (below[0] == inf_) return false;
        first = 0;
        for (ends, from[0..lines]) |own, one| {
            const end = own[first - one];
            var sum: f64 = 0;
            for (items[first..end], 0..) |*item, i| sum += item.hypothetical + item.around(self.axes) + if (i == 0) 0 else self.gap;
            try self.lines.append(allocator, .{ .first = first, .count = end - first, .sum = sum });
            first = end;
        }
        return true;
    }

    fn whole64ths(length: f64) f64 {
        return @floor(length * 64 + 0.001);
    }

    /// 9.3: the lines, the container's main size, and that of each item.
    noinline fn flexLines(self: *Flex, level: *const block.Midway, available: *const block.Available) Allocator.Error!void {
        if (self.axes.across) {
            self.main = self.width.?;
            try self.breakLines(self.main);
            // One that has its height by its aspect ratio is as high as its lines need,
            // too.
            if (!self.wraps and level.ratio_height == null) self.line_cross = self.height;
            // (One that its contents hold is as high as its items at the least, where the line that it is given is lower.)
            self.is_held = self.line_cross != null and if (self.ctx.tree.itemOf(self.index)) |record| record.offered.held and !std.math.isNan(record.offered.height) else false;
        } else {
            // A height that its container gives, if no definite one.
            // (One that its contents hold asks them for that, once they are on lines.)
            const given = if (self.ctx.tree.itemOf(self.index)) |record| !std.math.isNan(record.offered.height) and !record.offered.held else false;
            const own = if (given) level.usedHeight(self.ctx, self.index, available, 0) else self.height orelse self.largestHeight(available.height) orelse inf;
            try self.breakLines(own);
            self.main = level.usedHeight(self.ctx, self.index, available, self.longest());
            if (!self.wraps) self.line_cross = self.width;
        }
        for (self.lines.items) |*line| self.resolveLengths(self.items[line.first..][0..line.count], line.sum);
    }

    /// The longest line, before its items flex.
    fn longest(self: *const Flex) f64 {
        var most: f64 = 0;
        for (self.lines.items) |line| most = @max(most, line.sum);
        return most;
    }

    /// 9.7: the target main size of each of `items`, a line whose outer hypothetical
    /// sizes come to `sum`.
    fn resolveLengths(self: *const Flex, items: []Item, sum: f64) void {
        const axes = self.axes;
        // 1. Which flex factors are used.
        const grows = sum < self.main;
        const gaps = self.gap * @as(f64, @floatFromInt(items.len -| 1));
        // 2, 3. "Size inflexible items."
        for (items) |*item| {
            const factor = if (grows) item.grow else item.shrink;
            const stays = factor == 0 or (if (grows) item.base > item.hypothetical else item.base < item.hypothetical);
            item.state = if (stays) .frozen else .flexible;
            item.main = item.hypothetical;
        }
        // 4. "Calculate initial free space."
        const initial = self.main - gaps - taken(items, axes);
        // (Each round freezes one at the least.)
        for (0..items.len + 1) |_| {
            // 5 a. "Check for flexible items."
            var factors: f64 = 0;
            var scaled: f64 = 0;
            var flexible = false;
            for (items) |*item| if (item.state != .frozen) {
                item.state = .flexible;
                flexible = true;
                factors += if (grows) item.grow else item.shrink;
                scaled += item.shrink * item.base;
            };
            if (!flexible) return;
            // b. "Calculate the remaining free space."
            var free = self.main - gaps - taken(items, axes);
            if (factors < 1 and @abs(initial * factors) < @abs(free)) free = initial * factors;
            // c, d. "Distribute it proportional to the flex factors", and "fix min/max
            // violations".
            var violation: f64 = 0;
            for (items) |*item| if (item.state != .frozen) {
                const share = if (grows)
                    (if (free > 0) free * item.grow / factors else 0)
                else if (free < 0 and scaled > 0) free * (item.shrink * item.base) / scaled else 0;
                const size = item.base + share;
                item.main = @max(item.least, @min(item.most, size), 0);
                if (item.main > size) item.state = .below else if (item.main < size) item.state = .above;
                violation += item.main - size;
            };
            // e. "Freeze over-flexed items."
            for (items) |*item| switch (item.state) {
                .frozen => {},
                .below => if (violation >= 0) {
                    item.state = .frozen;
                },
                .above => if (violation <= 0) {
                    item.state = .frozen;
                },
                .flexible => if (violation == 0) {
                    item.state = .frozen;
                },
            };
        }
    }

    /// The outer sizes of `items`: the target main size of a frozen one, the flex
    /// base size of any other.
    fn taken(items: []const Item, axes: Axes) f64 {
        var sum: f64 = 0;
        for (items) |*item| sum += item.around(axes) + if (item.state == .frozen) item.main else item.base;
        return sum;
    }

    // ------------------------------------------------------------------
    // 9.4: how large the lines are across, and each item
    // ------------------------------------------------------------------

    /// `item` is laid out for how large it is across its line, unless that is known or
    /// nobody asks. One of a row is measured. One of a column has its main size: step 7,
    /// "with the used main size", by which a picture is as wide, a box with an aspect
    /// ratio, and what has one of them in it. One that was measured for its height is as
    /// wide as it was then if there is no such thing.
    noinline fn askAcross(self: *Flex, item: *Item) bool {
        if (!self.asksCross(item) or item.across != .new) return false;
        item.across = .measured;
        if (self.axes.across) return self.toMeasure(item);
        if (item.asks and self.ctx.tree.get(item.box).replaced == .no and !self.isWideByHeight(item)) return false;
        const record = self.ctx.tree.itemOf(item.box).?;
        const offered = self.givenTo(item, nan);
        const question: box_tree.Item.Across = .{ .available_width = self.offer.width, .available_height = self.offer.height orelse nan, .height = offered.height, .definite = offered.definite, .placed = self.isByItsLine(item), .asked = self.baselineAsked(item) };
        if (record.across.isOf(&question) or self.ctx.tree.recallAcross(item.box, &question)) {
            item.cross = record.across.width;
            item.across = .known;
            return false;
        }
        self.current = item;
        self.asked_for = .across;
        record.offered = offered;
        self.offer.baseline = self.baselineAsked(item);
        self.measuring = self.ctx.measuring;
        // What is stretched then is laid out again; what is aligned by a line in it is laid out for good, as in `toMeasure`.
        self.ctx.measuring = !question.placed and (self.measuring or item.stretches);
        return true;
    }

    fn isWideByHeight(self: *const Flex, item: *const Item) bool {
        const style = self.ctx.tree.get(item.box).style;
        if (style_mod.contentSize(style, style.width, self.width, item.extra_width) != null) return false;
        const record = self.ctx.tree.itemOf(item.box).?;
        // (And one whose lines go down is as wide as they are many at the length that they have now.)
        return style.aspect_ratio > 0 or record.widths_by_height or self.goesDown(item);
    }

    /// Whether the size of `item` across its line is asked: it makes that of the
    /// line, it is aligned by its baseline, or it is stretched in a row no further than its
    /// contents let it be.
    fn asksCross(self: *const Flex, item: *const Item) bool {
        return self.line_cross == null or self.is_held or item.place == .first_baseline or item.place == .last_baseline or
            (self.axes.across and item.stretches and block.isHeldHigh(self.ctx.tree.get(item.box).style));
    }

    /// Steps 8, 9 and 15, 16: the lines have their cross sizes and their places, and
    /// the container its cross size. Whether that is all that is asked.
    noinline fn finishLines(self: *Flex, level: *block.Midway, available: *const block.Available) bool {
        const ctx = self.ctx;
        const style = ctx.tree.get(self.index).style;
        var sum: f64 = 0;
        for (self.lines.items, 0..) |*line, i| {
            const own = self.crossOfLine(line);
            line.cross = self.line_cross orelse own;
            if (self.is_held) line.cross = @max(line.cross, own);
            sum += line.cross + if (i == 0) 0 else self.line_gap;
        }
        // An empty editing host has a line of its own (LayoutStyle.line_if_empty).
        if (self.items.len == 0 and style.line_if_empty) sum = style_mod.lineHeight(style, text_metrics.Font.of(style));
        // One whose items are all collapsed has a line, with nothing on it.
        if (self.items.len == 0 and self.aside.len != 0) sum = self.strut;
        const height = if (self.axes.across) sum else self.longest();
        self.cross = if (self.axes.across) level.usedHeight(ctx, self.index, available, height) else self.width.?;
        level.flow = .{ .end = height, .trailing = .{}, .collapses_through = false, .baseline = null };
        level.content_height = height;
        if (ctx.measuring and (self.items.len != 0 or self.aside.len != 0)) {
            ctx.unfinished += 1;
            // It has one, wherever that is (block.Midway.finish asks for a list item).
            if (self.items.len != 0) level.flow.baseline = 0;
            return true;
        }
        self.alignLines(style, sum);
        return false;
    }

    fn alignLines(self: *Flex, style: *const LayoutStyle, sum: f64) void {
        const lines = self.lines.items;
        if (lines.len == 0) return;
        if (!self.wraps) {
            // "The cross size of the flex line is the flex container's inner cross
            // size"; one that has it from the line is held by the container's least and
            // largest.
            lines[0].cross = self.cross;
            return;
        }
        var free = self.cross - sum;
        const position = style.align_content.position;
        const stretched = free >= 0 and (position == .normal or position == .stretch);
        const filled = stretched or (free > 0 and lines.len > 1 and position == .space_between);
        if (stretched) {
            const each = free / @as(f64, @floatFromInt(lines.len));
            for (lines) |*line| line.cross += each;
            free = 0;
        }
        const shared: Shared = .of(style.align_content, free, lines.len, self.axes.cross_far != self.axes.cross_start_far);
        var at = shared.first;
        for (lines) |*line| {
            line.at = at;
            at += line.cross + self.line_gap + shared.between;
        }
        if (!filled) return;
        // (The last one ends there to the last digit, whatever the others come to.)
        const last = &lines[lines.len - 1];
        if (stretched) last.cross = self.cross - last.at else last.at = self.cross - last.cross;
    }

    /// Step 8: as large as its largest item, and as what is above and what is below
    /// the baseline that some of them share.
    fn crossOfLine(self: *const Flex, line: *Line) f64 {
        const axes = self.axes;
        const tree = self.ctx.tree;
        var largest: f64 = 0;
        var first: Extent = .{};
        var last: Extent = .{};
        for (self.items[line.first..][0..line.count]) |*item| {
            largest = @max(largest, item.strut);
            const by_baseline = item.place == .first_baseline or item.place == .last_baseline;
            if (!by_baseline and self.line_cross != null and !self.is_held) continue;
            const measured_as = &tree.itemOf(item.box).?.measured;
            if (self.asksCross(item) and item.across != .known) item.cross = if (axes.across) measured_as.height else measured_as.width;
            // (What says `stretch` fills the container, before it is as large as its line.)
            if (item.fills) if (if (axes.across) self.height else self.width) |room| {
                item.cross = @max(0, room - axes.crossOf(&item.margin));
            };
            // In a row of one line whose height is its aspect ratio's, one that is stretched is as high as that (9.8 case 1), and
            // makes it no higher: only what is not stretched does, or has a height of its own.
            if (item.stretches and axes.across and !self.wraps and self.line_cross == null) if (self.height) |height| {
                item.cross = self.stretchedAcross(item, height);
            };
            const outer = item.cross + axes.crossOf(&item.margin);
            if (!by_baseline) {
                largest = @max(largest, outer);
                continue;
            }
            const stand = self.baselineOf(item);
            const from_start = stand.at;
            item.by_first = (item.place == .first_baseline) != stand.is_opposite;
            if (item.by_first) {
                item.baseline = from_start;
                first.add(from_start, outer - from_start);
            } else {
                item.baseline = outer - from_start;
                last.add(outer - from_start, from_start);
            }
        }
        line.first_baseline = first.before;
        line.last_baseline = last.before;
        return @max(largest, first.sum(), last.sum());
    }

    /// Step 4, once all items are on their lines as if none was collapsed: the size
    /// across of a collapsed one's line is its strut, and the lines are made again
    /// with no collapsed item among the others. What comes after it goes on the line
    /// that the one before it is on. (Firefox does so; in Chrome and Safari a collapsed
    /// item is hidden, and has its room still.)
    noinline fn setAside(self: *Flex, level: *const block.Midway, available: *const block.Available) Allocator.Error!void {
        for (self.lines.items) |*line| {
            const cross = self.line_cross orelse self.crossOfLine(line);
            for (self.items[line.first..][0..line.count]) |*item| if (item.collapsed) {
                item.strut = cross;
            };
        }
        const aside = try self.allocator.alloc(Item, self.items.len);
        var kept: usize = 0;
        var apart: usize = 0;
        for (self.items) |*item| {
            if (item.collapsed) {
                aside[apart] = item.*;
                aside[apart].behind = kept;
                apart += 1;
            } else {
                self.items[kept] = item.*;
                self.items[kept].across = .new;
                self.ctx.tree.itemOf(item.box).?.measured_before = true;
                kept += 1;
            }
        }
        self.items = self.items[0..kept];
        self.aside = aside[0..apart];
        // (Each is laid out as if nothing was in it, which is not what its strut is of: a change in it that shows in the one only is heard by the container all the same, `isMeasuredOtherwise`.)
        for (self.aside) |*item| self.ctx.tree.itemOf(item.box).?.measured_before = true;
        for (self.aside) |*item| {
            const strut = if (kept == 0) &self.strut else &self.items[item.behind -| 1].strut;
            strut.* = @max(strut.*, item.strut);
        }
        self.collapses = false;
        self.lines.clearRetainingCapacity();
        try self.flexLines(level, available);
    }

    /// `setAside` for who asks how wide the contents are.
    noinline fn leaveOut(self: *Flex) void {
        var kept: usize = 0;
        for (self.items) |*item| if (!item.collapsed) {
            self.items[kept] = item.*;
            kept += 1;
        };
        self.items = self.items[0..kept];
        self.collapses = false;
    }

    /// How far the items that share a baseline reach to its two sides.
    const Extent = struct {
        before: ?f64 = null,
        after: f64 = 0,

        fn add(self: *Extent, before: f64, after: f64) void {
            self.after = if (self.before == null) after else @max(self.after, after);
            self.before = @max(self.before orelse before, before);
        }

        fn sum(self: *const Extent) f64 {
            return if (self.before) |before| before + self.after else 0;
        }
    };

    /// How far the baseline of `item`, as it was measured, is from the margin edge that is
    /// at the start of its line. An item of a column whose lines run across the page, as that of
    /// its container do, has it on its left border edge (Chrome and Firefox).
    fn baselineOf(self: *const Flex, item: *const Item) block.Stand {
        const axes = self.axes;
        const tree = self.ctx.tree;
        const start = item.margin[axes.crossStart()];
        if (!axes.across and !self.goesDown(item) and !tree.spaceOf(self.index).crosses) return .{ .at = start + if (axes.cross_far) item.cross else 0 };
        const record = tree.itemOf(item.box).?;
        const size = if (axes.across) record.measured.height else item.cross;
        const own = if (axes.across or item.across != .known) record.measured.baseline else record.across.baseline;
        const stand = block.standOf(tree, self.index, item.box, if (axes.across) .down else .across, own, size);
        // (Which side is the first one the container's direction says in a column, and the item's own lines for those that go down: grid.zig `beginsAtTheEnd`.)
        const is_rtl = !axes.across and tree.get(self.index).style.direction == .rtl;
        return .{ .at = start + if (axes.cross_far) size - stand.at else stand.at, .is_opposite = stand.is_opposite != is_rtl };
    }

    // ------------------------------------------------------------------
    // 9.4 step 11, 9.5, 9.6: each item laid out, and its place
    // ------------------------------------------------------------------

    /// Step 12: what is free on `line` is its automatic margins', or shared by
    /// `justify-content`. Where its first item begins.
    noinline fn beginLine(self: *Flex, line: *const Line) f64 {
        const axes = self.axes;
        const items = self.items[line.first..][0..line.count];
        var free = self.main - self.gap * @as(f64, @floatFromInt(items.len -| 1));
        var automatic: usize = 0;
        const start = axes.mainStart();
        for (items) |*item| {
            free -= item.main + item.around(axes);
            automatic += @as(usize, @intFromBool(item.auto[start])) + @intFromBool(item.auto[opposite(start)]);
        }
        self.automatic = 0;
        const justified = self.justification();
        self.filled = free > 0 and (automatic != 0 or (items.len > 1 and justified.position == .space_between));
        if (automatic != 0 and free > 0) {
            self.automatic = free / @as(f64, @floatFromInt(automatic));
            free = 0;
        }
        const shared: Shared = .of(justified, free, items.len, axes.main_far != axes.main_start_far);
        self.between = shared.between;
        return shared.first;
    }

    /// `justify-content` with `left` and `right` said as sides of the main axis:
    /// they are of the lines' two ends in a row, of the page's in a column that goes
    /// across there (its lines go down), and `start` in one that goes down (CSS Align 3
    /// 4.1).
    fn justification(self: *const Flex) platform.LayoutAlign {
        const tree = self.ctx.tree;
        const style = tree.get(self.index).style;
        var own = style.justify_content;
        if (own.position != .left and own.position != .right) return own;
        const is_left = own.position == .left;
        own.position = if (self.axes.across)
            (if (is_left == (style.direction == .ltr)) .start else .end)
        else if (!tree.has_turned or !tree.spaceOf(self.index).crosses) .start else if (is_left != (tree.spaceOf(self.index).from_right != self.axes.main_far)) .flex_start else .flex_end;
        return own;
    }

    /// Step 11: what `item` of `line` is laid out in. Its height is definite in a row
    /// (9.8 cases 3 and 4); in a column where the container's is, where its flex basis
    /// was, and where it is of its width (cases 1 and 2); and where it is how long its lines are.
    noinline fn give(self: *Flex, line: *const Line, item: *const Item) void {
        const record = self.ctx.tree.itemOf(item.box).?;
        const is_held = item.stretches and self.axes.across and block.isHeldInside(self.ctx.tree, item.box);
        record.offered = self.givenTo(item, if (is_held) self.insideAcross(item, line.cross) else if (item.stretches) self.stretchedAcross(item, line.cross) else self.heldByLine(item, line.cross));
        record.offered.held = is_held;
        self.offer.baseline = self.baselineAsked(item);
    }

    /// As long as it came out, and `cross` across.
    fn givenTo(self: *const Flex, item: *const Item, cross: f64) box_tree.Item.Given {
        const main = item.main + item.frame(self.axes);
        if (self.axes.across) return .{ .width = main, .height = cross, .definite = true };
        const box = self.ctx.tree.get(item.box);
        return .{ .width = cross, .height = main, .definite = self.height != null or !item.by_contents or box.style.aspect_ratio > 0 or self.goesDown(item) };
    }

    /// Steps 12, 13 and 14: `item`, laid out, has its place on `line`, where the one
    /// before it ends (`at`).
    noinline fn place(self: *Flex, line: *const Line, item: *const Item) void {
        const axes = self.axes;
        const box = self.ctx.tree.get(item.box);
        // (A fieldset may be higher than it is as an item: it has room for its legend always. The next one is where the item ends, in Chrome 160 and Firefox 162.)
        const main = if (axes.across) box.width else if (self.ctx.tree.legendRoom(item.box) > 0) item.main + item.frame_height else box.height;
        const cross = if (axes.across) box.height else box.width;
        var margin = item.margin;
        const main_start = axes.mainStart();
        const cross_start = axes.crossStart();
        for ([_]usize{ main_start, opposite(main_start) }) |side| if (item.auto[side]) {
            margin[side] = self.automatic;
        };
        // (The last one is there to the last digit, whatever the others come to.)
        const is_last = self.at_item == line.first + line.count;
        const from_start = if (is_last and self.filled) self.main - main - margin[opposite(main_start)] else self.at + margin[main_start];
        self.at = from_start + main + margin[opposite(main_start)] + self.gap + self.between;
        const space = line.cross - cross - margin[cross_start] - margin[opposite(cross_start)];
        // What has no room stands at the start of the writing mode, where that is asked
        // (`safe`) or the margins are automatic.
        const at_start = if (axes.cross_far == axes.cross_start_far) 0 else space;
        const both = item.auto[cross_start] and item.auto[opposite(cross_start)];
        var offset: f64 = 0;
        if (both or item.auto[cross_start] or item.auto[opposite(cross_start)]) {
            if (space < 0) offset = at_start else for ([_]usize{ cross_start, opposite(cross_start) }) |side| if (item.auto[side]) {
                margin[side] = if (both) space / 2 else space;
            };
        } else offset = switch (item.place) {
            .start => if (item.safe and space < 0) at_start else 0,
            .middle => if (item.safe and space < 0) at_start else space / 2,
            .end => if (item.safe and space < 0) at_start else space,
            .first_baseline, .last_baseline => if (item.by_first) line.first_baseline.? - item.baseline else space - (line.last_baseline.? - item.baseline),
        };
        const across_line = line.at + offset + margin[cross_start];
        const on_main = if (axes.main_far) self.main - from_start - main else from_start;
        const on_cross = if (axes.cross_far) self.cross - across_line - cross else across_line;
        box.x = if (axes.across) on_main else on_cross;
        box.y = if (axes.across) on_cross else on_main;
        box.margin = margin;
        self.ctx.tree.itemOf(item.box).?.widths_moved = false;
        self.end = @max(self.end, box.y + box.height + margin[bottom]);
    }

    /// A collapsed item is laid out with no room along its line.
    noinline fn giveNothing(self: *Flex, item: *const Item) void {
        const main = item.frame(self.axes);
        self.ctx.tree.itemOf(item.box).?.offered = if (self.axes.across) .{ .width = main } else .{ .height = main, .definite = true };
        self.offer.baseline = self.asked;
    }

    /// It stands where the item before it ends, at the start of the line.
    noinline fn placeAside(self: *Flex, item: *const Item) void {
        const axes = self.axes;
        const tree = self.ctx.tree;
        const box = tree.get(item.box);
        const main = if (axes.across) box.width else box.height;
        const cross = if (axes.across) box.height else box.width;
        var from_start: f64 = 0;
        var line_at: f64 = 0;
        if (item.behind > 0) {
            const before = tree.get(self.items[item.behind - 1].box);
            const at = if (axes.across) before.x else before.y;
            const size = if (axes.across) before.width else before.height;
            from_start = (if (axes.main_far) self.main - at else at + size) + before.margin[opposite(axes.mainStart())];
            for (self.lines.items) |*line| if (item.behind - 1 >= line.first) {
                line_at = line.at;
            };
        }
        const on_main = if (axes.main_far) self.main - from_start - main else from_start;
        const on_cross = if (axes.cross_far) self.cross - line_at - cross else line_at;
        box.x = if (axes.across) on_main else on_cross;
        box.y = if (axes.across) on_cross else on_main;
        box.margin = @splat(0);
        tree.itemOf(item.box).?.widths_moved = false;
    }

    /// The container's own baseline (8.5), and the places of the children that are
    /// absolutely positioned.
    noinline fn finish(self: *Flex, level: *block.Midway) Allocator.Error!void {
        level.content_height = self.end;
        if (self.items.len != 0) level.flow.baseline = self.ownBaseline();
        if (self.ctx.tree.get(self.index).style.has_rules) try self.keepLines();
        try self.standPositioned();
    }

    /// Where its lines are, for who draws something between them (gaps.zig).
    fn keepLines(self: *const Flex) Allocator.Error!void {
        const allocator = self.ctx.allocator;
        const lines = try allocator.alloc(gaps_mod.Lines.One, self.lines.items.len);
        errdefer allocator.free(lines);
        for (lines, self.lines.items) |*to, *line| {
            const from = if (self.axes.cross_far) self.cross - line.at - line.cross else line.at;
            to.* = .{ .first = line.first, .count = line.count, .from = from, .to = from + line.cross };
        }
        const items = try allocator.alloc(Index, self.items.len);
        errdefer allocator.free(items);
        const beside = try allocator.alloc([2]f64, self.items.len);
        errdefer allocator.free(beside);
        for (items, self.items) |*to, *item| to.* = item.box;
        for (lines) |*line| for (items[line.first..][0..line.count], beside[line.first..][0..line.count]) |item, *free| {
            const box = self.ctx.tree.get(item);
            free.* = .{ box.y - line.from, line.to - box.y - box.height };
        };
        try self.ctx.tree.keepFlexLines(allocator, self.index, .{ .axes = self.axes, .main = self.main, .lines = lines, .items = items, .beside = beside });
    }

    /// 8.5: the one that items of its first line share, else that of the first item
    /// there; of its last one for who asks for the last. The first is the one at
    /// `start`, whatever is reversed (Chrome and Firefox). From the content box's
    /// top.
    ///
    /// DEPARTURE from rule 3, "take the baseline set from the first such flex item",
    /// the first one that has any (docs/deviations.md): one that has none, such as a
    /// picture before a text, gives its bottom border edge, as rule 4 has it where no
    /// item has any (Chrome and Firefox).
    fn ownBaseline(self: *const Flex) f64 {
        const axes = self.axes;
        const lines = self.lines.items;
        const first = self.asked == .first;
        const line = &lines[if (first == (axes.cross_far == axes.cross_start_far)) 0 else lines.len - 1];
        if (axes.across) {
            const line_top = if (axes.cross_far) self.cross - line.at - line.cross else line.at;
            const from_start: ?f64 = line.first_baseline;
            const from_end: ?f64 = if (line.last_baseline) |b| line.cross - b else null;
            if (if (first) from_start orelse from_end else from_end orelse from_start) |own| return line_top + if (axes.cross_far) line.cross - own else own;
        }
        const item = &self.items[line.first + if (first == (axes.main_far == axes.main_start_far)) 0 else line.count - 1];
        const box = self.ctx.tree.get(item.box);
        return box.y + alongLine(box.style, box.baseline, block.edgeBaseline(self.ctx.tree, self.index, box.height));
    }

    /// 4.1: "the static-position rectangle of an absolutely-positioned child" is the
    /// content box across; along the main axis the child is where it would be as the
    /// only item. (Its own margins are not automatic there.)
    fn standPositioned(self: *const Flex) Allocator.Error!void {
        const tree = self.ctx.tree;
        const axes = self.axes;
        var it = tree.children(self.index);
        while (it.next()) |child| {
            const box = tree.get(child);
            if (!box.out_of_flow.isPositioned()) continue;
            var item = self.describe(child);
            item.place = .start;
            // (By its own style: which of its fallbacks it takes is found after this, anchors.zig.)
            self.alignItem(tree.nodeStyle(child), &item);
            const from_start = axes.main_far == axes.main_start_far;
            const main: Place = switch (self.justification().position) {
                .center, .space_around, .space_evenly => .middle,
                .flex_end => .end,
                .start => if (from_start) .start else .end,
                .end => if (from_start) .end else .start,
                else => .start,
            };
            const main_edge = edgeOf(main, axes.main_far);
            // One alone is aligned by no baseline: "the fallback alignment for first
            // baseline is safe self-start, for last baseline safe self-end" (CSS Align 3
            // 4.2).
            const cross_edge = switch (item.place) {
                .first_baseline => edgeOf(.start, axes.cross_start_far),
                .last_baseline => edgeOf(.end, axes.cross_start_far),
                else => edgeOf(item.place, axes.cross_far),
            };
            const main_safe: ?box_tree.Static.Start = if (self.justification().safe) .{ .room = self.main, .edge = if (axes.main_start_far) .last else .first } else null;
            const cross_safe: ?box_tree.Static.Start = if (item.safe) .{ .room = self.cross, .edge = if (axes.cross_start_far) .last else .first } else null;
            const x_edge = if (axes.across) main_edge else cross_edge;
            const y_edge = if (axes.across) cross_edge else main_edge;
            try block.recordStatic(self.ctx, child, .{
                .origin_box = self.index,
                .x = atEdge(x_edge, if (axes.across) self.main else self.cross),
                .y = atEdge(y_edge, if (axes.across) self.cross else self.main),
                .x_edge = x_edge,
                .y_edge = y_edge,
                .safe = if (axes.across) .{ main_safe, cross_safe } else .{ cross_safe, main_safe },
            });
        }
    }
};

/// How `justify-content` or `align-content` shares what is free on an axis (CSS
/// Align 3 5.3, 4.5): where the first thing begins, from the start of the axis,
/// and what comes between two.
pub const Shared = struct {
    first: f64 = 0,
    between: f64 = 0,

    /// `reversed`: the axis begins at the end of the writing mode's. What has no room
    /// and is `safe`, or is placed so by its fallback, stands at the writing mode's
    /// start.
    pub fn of(alignment: platform.LayoutAlign, free: f64, things: usize, reversed: bool) Shared {
        const count: f64 = @floatFromInt(things);
        const at_start = if (reversed) free else 0;
        const position: platform.LayoutAlign.Position = switch (alignment.position) {
            .space_between => if (free > 0 and things > 1) return .{ .between = free / (count - 1) } else .flex_start,
            .space_around => return if (free > 0) .{ .first = free / count / 2, .between = free / count } else .{ .first = at_start },
            .space_evenly => return if (free > 0) .{ .first = free / (count + 1), .between = free / (count + 1) } else .{ .first = at_start },
            else => |own| own,
        };
        if (alignment.safe and free <= 0) return .{ .first = at_start };
        return .{ .first = switch (position) {
            .center => free / 2,
            .flex_end => free,
            .start => at_start,
            .end => free - at_start,
            else => 0,
        } };
    }
};

/// Where a box of `style` has the baseline that a line of a page's direction asks it for:
/// at `own`, if it has one (`Box.baseline`). One that is written down has none that goes
/// that way, but the edge that `none` is (CSS Align 3 9.1).
pub fn alongLine(style: *const LayoutStyle, own: f64, none: f64) f64 {
    return if (!turn_mod.liesAlike(style) or std.math.isNan(own)) none else own;
}

/// The edge of a box that a static position is of, for one that stands there.
pub fn edgeOf(place_of: Place, far: bool) box_tree.Static.Edge {
    return switch (place_of) {
        .start => if (far) .last else .first,
        .middle, .first_baseline, .last_baseline => .middle,
        .end => if (far) .first else .last,
    };
}

/// Where that edge of a room `size` large is.
pub fn atEdge(edge: box_tree.Static.Edge, size: f64) f64 {
    return switch (edge) {
        .first => 0,
        .middle => size / 2,
        .last => size,
    };
}
