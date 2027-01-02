//! The layout of a turned box (turn.zig): all that an element holds whose lines do not run as those around it.
//!
//! How long its lines may be is what the space around it knows the other way: as long as the element is high, where that is known before what is in it is
//! laid out, and else as its contents want within the room that there is (CSS Writing Modes 4 7.3). How wide the element is, where it does not say so, is
//! how far its lines go then. So this is the one place where a width comes from a height.

const std = @import("std");
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const fragments = @import("fragments.zig");
const style_mod = @import("style.zig");
const table = @import("table.zig");
const list_box = @import("list_box.zig");
const flex = @import("flex.zig");
const Turn = @import("turn.zig").Turn;

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const Tree = box_tree.Tree;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

/// The turned box in box `index`, whose content box is as wide as `level` says, laid out and put in its place.
pub noinline fn layout(ctx: *block.Context, index: Index, level: *block.Midway, available: *const block.Available) Allocator.Error!void {
    const tree = ctx.tree;
    const own = tree.turnedIn(index);
    const turn = tree.turnOf(own);
    const width = level.child_available.width;
    const known = level.child_available.height;
    // (One that is as wide as its contents has no width that a part of it could be of; that of a ratio is one, as a height by a ratio is: CSS Sizing 4 5.1.)
    const shrinks = isWideByContents(ctx, index, level, available);
    const by_contents = shrinks and level.style.aspect_ratio <= 0;
    // (The paddings that it has are the element's, and are of what those of this are.)
    const sides = ctx.sides;
    defer ctx.sides = sides;
    ctx.sides = .{ .box = own, .of = if (sides.box == index) sides.of else available.width };
    const has_sides = style_mod.hasPercentSides(tree.get(own).style);
    // (For `widths`, which lays it out again as it was.)
    if (has_sides) (try tree.keepItem(ctx.allocator, own)).measured.available_width = ctx.sides.of;
    var high = (if (std.math.isNan(block.givenTo(tree, index).width)) saidOfTable(tree, index, level.style, available.width, ctx.sides.of) else null) orelse width;
    if (shrinks and !by_contents and turn.crosses and level.specified_height == null) {
        // (How long the lines are that its width comes from `Item.across` says, and that is of who asked last: its widths may have been kept from before.)
        const before = ctx.known;
        defer ctx.known = before;
        ctx.known = .{ .box = index, .around = .{ available.width, available.height }, .height = null, .quirk_height = available.quirk_height };
        _ = try widths(ctx, index, null);
    }
    // (The layout cache does not know of its paddings. Asked how wide it is, it was laid out with none.)
    if (has_sides) tree.get(own).flags.needs_layout = true;
    // (What is in one that is wider than its ratio says, for what is in it, was a part of that width and stays so.)
    if (shrinks and !by_contents and turn.crosses and !block.holdsTable(tree, index) and !standsInAll(tree, own)) {
        const line = if (level.specified_height != null) known else if (tree.itemOf(own)) |item| block.numberOrNull(item.across.height) else null;
        const pad = tree.get(index).padding;
        if (line) |length| high = @min(high, block.ratioWidth(level.style, length, style_mod.sizingExtra(level.style, pad, level.style.border, true), style_mod.sizingExtra(level.style, pad, level.style.border, false)));
    }
    // (What is asked of its contents before it is laid out is asked of them as they will be: `block.heightOf`.)
    (try tree.keepItem(ctx.allocator, own)).offered = if (turn.crosses and !by_contents) .{ .height = high, .definite = true } else .{ .by_contents = true };
    var needed: f64 = 0;
    if (turn.crosses) {
        const around: [2]?f64 = .{ available.width, available.height };
        const said = (if (level.ratio_height != null and level.specified_height == null) ratio: {
            const line = try byRatio(ctx, index, own, level, available);
            // (What it says in percent of its height comes before the ratio, where there is a room that this is of.)
            const held = ofRoom(ctx, index, own, around, line) orelse break :ratio line;
            level.ratio_height = held;
            break :ratio held;
        } else known) orelse level.heightWithLegend(ctx, index, available, try lineWithin(ctx, index, own, around));
        const line = try heldByLines(ctx, index, own, try longEnough(ctx, own, said), around);
        level.turned_line = line;
        tree.itemOf(own).?.offered = .{ .width = line, .height = high, .definite = !by_contents, .tracks = tree.subgridNumber(own) };
        _ = try block.layoutBlockLevel(ctx, own, .{ .width = line, .height = if (by_contents) null else high, .baseline = available.baseline, .trims = ownTrims(tree.get(index).style) }, .normal);
    } else {
        // (The rows of a table fill the least height that is said of it, as they fill a height.)
        const down = known orelse if (block.holdsTable(tree, index)) least: {
            const says = level.heightWithLegend(ctx, index, available, 0);
            break :least if (says > 0) says else null;
        } else null;
        tree.itemOf(own).?.offered = .{ .width = width, .height = block.optional(down), .definite = down != null, .tracks = tree.subgridNumber(own) };
        // (How far its items reach is asked then, `neededBy`, and one that is measured does not say that.)
        const measuring = ctx.measuring;
        defer ctx.measuring = measuring;
        if (level.ratio_height != null and tree.get(own).isFlexContainer()) ctx.measuring = false;
        _ = try block.layoutBlockLevel(ctx, own, .{ .width = width, .height = down, .baseline = available.baseline, .trims = level.child_available.trims }, .normal);
        // One that a ratio says the height of is no lower than what is in it (CSS Sizing 4 5.1.1).
        if (level.ratio_height != null and level.specified_height == null) {
            needed = neededBy(tree, own);
            const needs = level.usedHeight(ctx, index, available, needed);
            // (Items stand in all of the height that they make.)
            if (standsInAll(tree, own) and needs > tree.get(own).height + 0.001) {
                tree.itemOf(own).?.offered = .{ .width = width, .height = needs, .definite = true, .tracks = tree.subgridNumber(own) };
                _ = try block.layoutBlockLevel(ctx, own, .{ .width = width, .height = needs, .baseline = available.baseline, .trims = level.child_available.trims }, .normal);
            }
        }
        // (One that is held higher or lower than what is in it says that to its lines, and to what stands in them: a percentage is of no such height.)
        if (down == null and (tree.get(own).isItemContainer() or block.alignsContents(tree.get(own).style))) {
            const high_own = tree.get(own).height;
            const held = level.usedHeight(ctx, index, available, high_own);
            if (@abs(held - high_own) > 0.001) {
                tree.itemOf(own).?.offered = .{ .width = width, .height = held, .tracks = tree.subgridNumber(own) };
                _ = try block.layoutBlockLevel(ctx, own, .{ .width = width, .height = null, .baseline = available.baseline, .trims = level.child_available.trims }, .normal);
            }
        }
    }
    const box = tree.get(own);
    const size = turn.size(.{ .width = box.width, .height = box.height });
    const contents = @max(size.height, needed);
    level.content_height = contents;
    const height = level.usedHeight(ctx, index, available, contents);
    box.x = if (turn.from_right) width - size.width else 0;
    box.y = if (turn.from_below) height - size.height else 0;
    // (What is before the side that the box around it is scrolled from counts for nothing in it, and that is where this one stands there: `fragments.extent`.)
    tree.invalidateOverflow(own);
}

/// What is trimmed of lines that go down in lines that go across, or the other way: what `text-box-trim` of their own box says. That of a box around it is of the first and the last line of
/// that, whose edges are at other sides of this one.
fn ownTrims(style: *const platform.LayoutStyle) box_tree.Trims {
    return .{ .start = style.text_box_trim_start, .end = style.text_box_trim_end };
}

/// How long the lines in the turned box of `index` are where the height of `index` is definite (`block.definiteHeight`), for who asks how wide that is. In its own layout a table or a fieldset knows how large
/// its paddings in percent are, and its lines are as much shorter; for who is around it these count for nothing (CSS Sizing 3 5.2.1). So it may have two widths by its contents, as it has in Chrome 159 and in
/// Firefox 162, and what is kept is kept by this and not by the height, which is the same (GitHub #2628).
pub fn definiteLines(ctx: *const block.Context, index: Index) ?f64 {
    const height = block.definiteHeight(ctx, index) orelse return null;
    if (ctx.known.box != index) return height;
    return @max(0, height - percentSides(ctx.tree, index, if (ctx.sides.box == index) ctx.sides.of else ctx.known.around[0] orelse 0)[1]);
}

/// The room that `widths` has the lines of box `index` in, where nothing says how long they are, for what it answers is kept by that; null where nobody knows it. In its own layout its margins and its paddings in
/// percent are of what it is in, and leave so much less; who is around it has them for nothing. (So a box may have two widths here too, and be as wide as an item was before a change; GitHub #1483.)
pub fn roomOf(ctx: *const block.Context, index: Index) ?f64 {
    if (ctx.known.box != index) return block.definiteHeight(ctx, ctx.tree.get(index).parent);
    const style = ctx.tree.get(index).style;
    const basis = ctx.known.around[0] orelse 0;
    if (basis == 0 or !style_mod.hasPercentSides(style)) return ctx.known.around[1];
    const taken = sidesAlong(style, basis) - sidesAlong(style, 0);
    // (Less than nothing is no room that anybody has.)
    return if (ctx.known.around[1]) |room| room - taken else if (taken == 0) null else -@abs(taken);
}

fn sidesAlong(style: *const platform.LayoutStyle, basis: f64) f64 {
    const margins, const pad = .{ style_mod.margins(style, basis), style_mod.paddings(style, basis) };
    return (margins[top] orelse 0) + (margins[bottom] orelse 0) + pad[top] + pad[bottom];
}

/// What a grid asks of a box that is to stand by one of its lines: which one, of the box when its content box is `width` wide.
pub const Asked = struct { baseline: box_tree.AskedBaseline, width: f64 };

/// How wide the content box of box `index` is at the least and at the most by what is in its turned box. Where its line is then says `Tree.askedBaselineOf`, for who has `asked` for it.
pub noinline fn widths(ctx: *block.Context, index: Index, asked: ?Asked) Allocator.Error!block.Intrinsic {
    const tree = ctx.tree;
    const own = tree.turnedIn(index);
    const turn = tree.turnOf(own);
    const record = try tree.keepItem(ctx.allocator, own);
    if (!turn.crosses) return byContents(ctx, own);
    const style = tree.get(index).style;
    // Its layout is that of the box around it, which may not be laid out again for a question: it has what it had then.
    const box = tree.get(own);
    const is_current = box.flags.laid_out and !box.flags.needs_layout and !std.math.isNan(box.cache.width);
    const was: block.Available = .{ .width = box.cache.width, .height = block.numberOrNull(box.cache.height), .baseline = box.more.asked, .trims = tree.trimsOf(own) };
    const offered, const given = .{ record.offered, record.given };
    record.offered = .{ .by_contents = true };
    defer tree.itemOf(own).?.offered = offered;
    const before = .{ ctx.known, ctx.placing, ctx.beside, ctx.across, ctx.measuring, ctx.unfinished, ctx.sides };
    defer ctx.known, ctx.placing, ctx.beside, ctx.across, ctx.measuring, ctx.unfinished, ctx.sides = before;
    const known_line = if (tree.get(index).part() == .cell) null else definiteLines(ctx, index);
    const parent = tree.get(index).parent;
    // (Its own layout asks in what it was offered, and so is as wide as the line that it has then.
    // A cell is asked before its row has a height.)
    const around: [2]?f64 = if (ctx.known.box == index) ctx.known.around else .{ null, if (parent == box_tree.none) tree.page.size(ctx.viewport).height else if (tree.get(index).part() == .cell) null else block.definiteHeight(ctx, parent) };
    // (A padding in percent counts for nothing in how wide a box is by its contents: CSS Sizing 3 5.2.1.)
    const has_sides = style_mod.hasPercentSides(tree.get(own).style);
    if (has_sides) ctx.sides = .{ .box = own, .of = 0 };
    const line = try heldByLines(ctx, index, own, if (known_line) |said| try longEnough(ctx, own, said) else held: {
        const pad = style_mod.paddings(style, around[0] orelse 0);
        // (Of one that is as high as if it were empty nothing in it is asked, as `usedHeight` has it when it is laid out.)
        const wide = if (style_mod.holdsHeight(style)) block.Midway.contained(tree, index, 0) else try lineWithin(ctx, index, own, around);
        const beside: [2]f64 = .{ style_mod.sizingExtra(style, pad, style.border, true), style_mod.sizingExtra(style, pad, style.border, false) };
        break :held style_mod.clamp(style, block.heldByRatio(style, wide, false, around[0], beside[0], beside[1]), style.min_height, style.max_height, around[1], beside[1]);
    }, around);
    // (A percentage says nothing here, whoever asks: its widths are kept. And no row of an empty table fills the width that this says: Chrome 159, Firefox 162 and Safari 27.3, GitHub #2359.)
    const of_table = if (block.holdsTable(tree, index) and table.hasRow(tree, own)) saidOfTable(tree, index, style, null, 0) else null;
    // (A ratio makes the width of the lines' length, and that is by what is in them: CSS Sizing 4 5.1. What is in it goes by that width then, and makes it no wider but for what needs more.)
    const extra: [2]f64 = if (style.aspect_ratio > 0) .{ style_mod.sizingExtra(style, style_mod.paddings(style, 0), style.border, true), style_mod.sizingExtra(style, style_mod.paddings(style, 0), style.border, false) } else undefined;
    const by_ratio: ?f64 = if (style.aspect_ratio > 0 and !block.holdsTable(tree, index)) block.ratioWidth(style, line, extra[0], extra[1]) else null;
    var question: box_tree.Item.Across = .{ .available_width = by_ratio orelse 0, .available_height = block.optional(of_table), .height = line, .definite = by_ratio != null, .asked = tree.itemOf(own).?.across.asked, .tracks = tree.subgridNumber(own) };
    if (asked) |one| {
        // (One that is as wide as its contents has said where its line is with how wide it is. One that says its width was asked for that as if it said none, and what is in it may be a part of it.)
        const last = &tree.itemOf(own).?.across;
        question.asked = one.baseline;
        if (of_table == null and (last.available_width != 0 or !(@abs(last.width - one.width) < 0.01) or style_mod.resolve(style, style.width, null) != null)) question.available_width = one.width;
    }
    if (!tree.itemOf(own).?.across.isOf(&question)) {
        // (As `layout` offers it to one of that width.)
        const said: ?f64 = of_table orelse if (question.definite or (question.available_width != 0 and style_mod.resolve(style, style.width, null) != null)) question.available_width else null;
        tree.itemOf(own).?.offered = if (said orelse if (question.available_width != 0) question.available_width else null) |high| .{ .width = line, .height = high, .definite = said != null, .tracks = question.tracks } else .{ .width = line, .by_contents = true, .tracks = question.tracks };
        // (For good, whoever is only measured now: a table, a grid or a flex container that is measured does not say where its line is.)
        ctx.measuring = false;
        if (has_sides) tree.get(own).flags.needs_layout = true;
        _ = try block.layoutBlockLevel(ctx, own, .{ .width = line, .height = said, .baseline = question.asked, .trims = ownTrims(style) }, .normal);
        // (What is asked is as wide as the ratio makes it: with it goes how wide what is in it needs that to be, also where only its line is asked for. Who asks how wide it is has that answer, GitHub #2663.)
        question.width = if (tree.get(index).html_role == .list_box) list_box.heightOf(tree, index) else if (question.definite and question.available_width == by_ratio.?) neededBy(tree, own) else if (question.available_width != 0) question.available_width else tree.get(own).height;
        question.baseline = tree.get(own).baseline;
        tree.itemOf(own).?.across = question;
        // (The box around it may answer as before and not be laid out: what is in this one can reach elsewhere all the same.)
        tree.invalidateOverflow(index);
    }
    // (Of a list box as many rows as it shows, as that layout has them: a later one may be in other lines, of which something in a row is a part.)
    const contents = tree.itemOf(own).?.across.width;
    var width = contents;
    // (Of a height that is known it is made elsewhere.)
    if (style.aspect_ratio > 0 and known_line == null) {
        const own_width = by_ratio orelse block.ratioWidth(style, line, extra[0], extra[1]);
        width = if (block.hasRatioMinimum(style)) @max(own_width, width) else own_width;
    }
    if (is_current and question.tracks != 0) {
        // (Where the tracks are that it shares with the grid around is not known while that asks: it is laid out once it is.)
        try @import("flex.zig").layOutAfter(ctx, own);
    } else if (is_current) {
        // (All of it, whoever is only measured now. It answers so itself where nothing was laid out.)
        ctx.measuring = false;
        if (has_sides) {
            ctx.sides.of = tree.itemOf(own).?.measured.available_width;
            tree.get(own).flags.needs_layout = true;
        }
        tree.itemOf(own).?.offered = given;
        _ = try block.layoutBlockLevel(ctx, own, was, .normal);
    }
    // (What is stale in it is so in what is around it: `Tree.invalidateOverflow` stops at the first one that is.)
    if (!tree.get(own).flags.overflow_valid) tree.invalidateOverflow(index);
    // (Of one that says its width only a table is asked: at the least what its rows need, whatever the ratio makes of its lines.)
    if (style.aspect_ratio > 0 and style_mod.resolve(style, style.width, around[0]) != null) return .{ .min = contents, .max = @max(contents, width) };
    return block.evenly(width);
}

/// Whether what is in turned box `own` stands in all of the height that it makes for a box with a ratio that needs more than that says: the items of a container do, but where one of a line
/// is a part of that height, which is of what the ratio says.
fn standsInAll(tree: *const box_tree.Tree, own: Index) bool {
    const box = tree.get(own);
    if (!box.isItemContainer()) return false;
    if (!box.isFlexContainer() or box.style.flex_direction == .column or box.style.flex_direction == .column_reverse) return true;
    var child = box.first_child;
    while (child != box_tree.none) : (child = tree.get(child).next_sibling) {
        // (A positioned one is no item.)
        if (tree.get(child).out_of_flow != .no) continue;
        const style = tree.get(child).style;
        if (style.height.has_percent or style.min_height.has_percent or style.max_height.has_percent) return false;
    }
    return true;
}

/// How high turned box `own` has to be for what is in it, which was laid out in a height that a ratio says: how far its items reach, where it has some. (Those that are stretched need no more than there is.)
fn neededBy(tree: *const box_tree.Tree, own: Index) f64 {
    const contents = tree.itemOf(own).?.contents.height;
    if (!tree.get(own).isFlexContainer()) return contents;
    var least: f64 = std.math.inf(f64);
    var most: f64 = -std.math.inf(f64);
    var child = tree.get(own).first_child;
    while (child != box_tree.none) : (child = tree.get(child).next_sibling) {
        const box = tree.get(child);
        if (box.out_of_flow != .no) continue;
        least = @min(least, box.y - box.margin[top]);
        most = @max(most, box.y + box.height + box.margin[bottom]);
    }
    return @max(contents, most - least);
}

/// How wide `index` around a table says to be, if it does, by `style` in what is `around` wide. The rows go across there, and are laid out by that as those of any table are by its height,
/// however much more they need, its paddings in percent being of `sides_of`: it is as wide as they are then ("return the greater of either that value or the table-root specified height", CSS Tables 3 3.10.1).
pub fn saidOfTable(tree: *const box_tree.Tree, index: Index, style: *const platform.LayoutStyle, around: ?f64, sides_of: f64) ?f64 {
    if (!block.holdsTable(tree, index)) return null;
    const extra = style_mod.sizingExtra(style, style_mod.paddings(style, around orelse 0), style.border, true) - if (style.box_sizing == .content_box) percentSides(tree, index, sides_of)[0] else 0;
    return style_mod.clamp(style, style_mod.contentSize(style, style.width, around, extra) orelse return null, style.min_width, style.max_width, around, extra);
}

/// How much wider and higher box `index` is for the paddings in percent, of `of`, that the turned box in it has: a table and a fieldset have theirs there (turn.zig `outside`).
pub noinline fn percentSides(tree: *const box_tree.Tree, index: Index, of: f64) [2]f64 {
    const own = tree.framedIn(index);
    if (own == box_tree.none) return @splat(0);
    const sides = percentsOf(tree.get(own).style, of);
    return if (tree.turnOf(own).crosses) .{ sides[1], sides[0] } else sides;
}

/// How wide and how high the borders and the paddings are that the turned box in box `index` has in its place: a table's and a fieldset's.
pub noinline fn frameInside(tree: *const box_tree.Tree, index: Index) [2]f64 {
    const own = tree.framedIn(index);
    if (own == box_tree.none) return @splat(0);
    const style = tree.get(own).style;
    const collapses = style.border_collapse and block.isTable(style);
    const pad: [4]f64 = if (collapses) @splat(0) else style_mod.paddings(style, 0);
    const border = tree.get(own).border();
    const along, const down = .{ pad[left] + pad[right] + border[left] + border[right], pad[top] + pad[bottom] + border[top] + border[bottom] };
    return if (tree.turnOf(own).crosses) .{ down, along } else .{ along, down };
}

/// How much wider and higher a box of `style` is for what its paddings have in percent, of `of`. (A table whose borders are those of its cells has none.)
fn percentsOf(style: *const platform.LayoutStyle, of: f64) [2]f64 {
    if (!style_mod.hasPercentSides(style) or (style.border_collapse and block.isTable(style))) return @splat(0);
    const all, const none = .{ style_mod.paddings(style, of), style_mod.paddings(style, 0) };
    return .{ all[left] + all[right] - none[left] - none[right], all[top] + all[bottom] - none[top] - none[bottom] };
}

/// Whether nothing says how wide `box` is, but what is in it. (A table that says it is asked for its least width all the same, and counts as one that shrinks.)
fn isByContents(box: *const box_tree.Box, style: *const platform.LayoutStyle, given_width: f64, basis: ?f64) bool {
    return box.flags.shrink and std.math.isNan(given_width) and style.width.kind != .stretch and style_mod.resolve(style, style.width, basis) == null;
}

/// The same of box `index` as it is laid out now: one that is stretched has a width in the style of `level`, and one that is positioned may have it from its insets.
fn isWideByContents(ctx: *const block.Context, index: Index, level: *const block.Midway, available: *const block.Available) bool {
    const box = ctx.tree.get(index);
    if (box.out_of_flow.isPositioned() and ctx.placing.width != null) return false;
    return isByContents(box, level.style, block.givenTo(ctx.tree, index).width, available.width);
}

/// How long the lines of turned box `own` are where `index` around it has a ratio and says nothing of its height. One that has a width goes by that, and its lines are no shorter than
/// what is in them needs (CSS Sizing 4 5.1.1). Of any other they came first, and made its width.
fn byRatio(ctx: *block.Context, index: Index, own: Index, level: *block.Midway, available: *const block.Available) Allocator.Error!f64 {
    const tree = ctx.tree;
    const across = &tree.itemOf(own).?.across;
    if (isWideByContents(ctx, index, level, available) and !std.math.isNan(across.height)) {
        level.ratio_height = across.height;
        return across.height;
    }
    // (Where its container made the width of the ratio, they are asked as those of any box are that is as wide as its contents.)
    const offered = tree.itemOf(own).?.offered;
    if (style_mod.resolve(level.style, level.style.width, available.width) == null) tree.itemOf(own).?.offered = .{ .by_contents = true };
    const wants = try wanted(ctx, own);
    tree.itemOf(own).?.offered = offered;
    return level.usedHeight(ctx, index, available, wants.min);
}

/// `said`, which box `own` is to have for its lines: a table takes no less than its columns need ("the greater of [...] and the used min-width of the table", CSS Tables 3 3.8.1).
fn longEnough(ctx: *block.Context, own: Index, said: f64) Allocator.Error!f64 {
    return if (block.isTable(ctx.tree.get(own).style)) @max(said, (try wanted(ctx, own)).min) else said;
}

/// `longEnough` and `heldByLines` of what is in box `index`, if its lines go down where those of `index` go across.
pub noinline fn lineOf(ctx: *block.Context, index: Index, said: f64, around: [2]?f64) Allocator.Error!f64 {
    const own = ctx.tree.turnedIn(index);
    if (own == box_tree.none) return said;
    // (Asked as one of no known width, whoever asked it last.)
    const offered = (try ctx.tree.keepItem(ctx.allocator, own)).offered;
    ctx.tree.itemOf(own).?.offered = .{ .by_contents = true };
    defer ctx.tree.itemOf(own).?.offered = offered;
    return heldByLines(ctx, index, own, try longEnough(ctx, own, said), around);
}

/// `line`, how long those of turned box `own` are to be, held by what the least and the largest height of `index` around it say by its contents: along the lines each of `min-content`,
/// `max-content` and `fit-content` is a length of its own (CSS Sizing 3 5.1), where they are all one across them (`block.withinHeight`).
fn heldByLines(ctx: *block.Context, index: Index, own: Index, line: f64, around: [2]?f64) Allocator.Error!f64 {
    const style = ctx.tree.get(index).style;
    if (!ctx.tree.turnOf(own).crosses or !block.isHeldHigh(style)) return line;
    // (By its contents one that is as high as if it were empty is no higher than that: CSS Contain 2 3.2.)
    const wants = if (style_mod.holdsHeight(style)) block.evenly(block.Midway.contained(ctx.tree, index, 0)) else try wantedAround(ctx, index, own);
    var out = line;
    for ([_]platform.LayoutLength{ style.max_height, style.min_height }, [_]bool{ true, false }) |length, is_most| {
        const said = switch (length.kind) {
            .min_content => wants.min,
            .max_content => wants.max,
            .fit_content => @max(wants.min, @min(wants.max, roomSaid(ctx, index, own, around, length, if (is_most) std.math.inf(f64) else 0))),
            else => continue,
        };
        out = if (is_most) @min(out, said) else @max(out, said);
    }
    return out;
}

/// How long the lines of turned box `own` want to be, at the least and at the most.
fn wanted(ctx: *block.Context, own: Index) Allocator.Error!block.Intrinsic {
    // (It asks this itself, and lays it out next: what is as it was measured is laid out up to there.)
    const known = ctx.known;
    // (How far the lines go is no size that they may be of where it is by them: it is said there all the same once they are laid out, `layout`.)
    const offered = &ctx.tree.itemOf(own).?.offered;
    ctx.known = .{ .box = own, .height = if (offered.definite) block.numberOrNull(offered.height) else null };
    defer ctx.known = known;
    // (Its paddings in percent count for nothing in that, but for as much as they are where it is laid out.)
    return (try byContents(ctx, own)).with(if (ctx.sides.box == own and ctx.sides.of != 0) percentsOf(ctx.tree.get(own).style, ctx.sides.of)[0] else 0);
}

/// How wide turned box `own` is by what is in it. (That of a table says how wide it is to be too, `turn.inside`: it is no wider for that where something holds it narrower.)
fn byContents(ctx: *block.Context, own: Index) Allocator.Error!block.Intrinsic {
    return if (block.isTable(ctx.tree.get(own).style)) block.contentsOuter(ctx, own) else block.intrinsicOuter(ctx, own);
}

/// The same of item `index`, whose lines go down or up where those around it go across: how high its contents are at the least and at the most, where it says nothing of its height (CSS Writing
/// Modes 4 7.3: it is its inline size). Null for any other, which is as high as its lines make it, or as it is without any (CSS Contain 2 3.2).
pub noinline fn linesOf(ctx: *block.Context, index: Index) Allocator.Error!?block.Intrinsic {
    const own = ctx.tree.turnedIn(index);
    if (own == box_tree.none or style_mod.holdsHeight(ctx.tree.get(index).style) or !ctx.tree.turnOf(own).crosses or ctx.tree.itemOf(own) == null) return null;
    // (They are asked as they were when it was measured, whatever else it was laid out for since: `layout`.)
    const tree = ctx.tree;
    const measured = &tree.itemOf(index).?.measured;
    const box = tree.get(index);
    const pad = style_mod.paddings(box.style, measured.available_width);
    const is_by_contents = isByContents(box, box.style, measured.given_width, measured.available_width);
    // (Its width says it then: `byRatio`.)
    if (box.style.aspect_ratio > 0 and !is_by_contents) return null;
    const offered = tree.itemOf(own).?.offered;
    tree.itemOf(own).?.offered = if (is_by_contents) .{ .by_contents = true } else .{ .height = @max(0, measured.width - pad[left] - pad[right] - box.style.border[left] - box.style.border[right]), .definite = true };
    defer tree.itemOf(own).?.offered = offered;
    const is_current = !tree.get(own).flags.needs_layout;
    var out = try wantedAround(ctx, index, own);
    // (Its items are as they were measured for that, if it has some: so what is around it is laid out again too.)
    if (is_current and tree.get(own).flags.needs_layout) try flex.layOutAfter(ctx, index);
    for ([_]*f64{ &out.min, &out.max }) |line| line.* = block.heldByRatio(box.style, line.*, false, measured.available_width, style_mod.sizingExtra(box.style, pad, box.style.border, true), style_mod.sizingExtra(box.style, pad, box.style.border, false));
    return out;
}

/// `wanted`, with what is beside the lines in box `index`.
fn wantedAround(ctx: *block.Context, index: Index, own: Index) Allocator.Error!block.Intrinsic {
    const wants = try wanted(ctx, own);
    const beside = list_box.besideLines(ctx.tree.get(index));
    return .{ .min = wants.min + beside, .max = wants.max + beside };
}

/// The room that there is for box `index`, which holds turned box `own`, along its lines, in what is `around` it, and for what is in it. `is_known`: something says how much, and it is not looked for (`roomAround`).
const RoomFor = struct { all: f64, inside: f64, is_known: bool };

fn roomFor(ctx: *const block.Context, index: Index, own: Index, around: [2]?f64) RoomFor {
    const tree = ctx.tree;
    const style = tree.get(index).style;
    // (One that is absolutely positioned has what its insets leave.)
    const known = if (tree.get(index).out_of_flow.isPositioned()) ctx.placing.room_down else around[1];
    const room = known orelse roomAround(tree, ctx.viewport, index);
    // (A change of that is looked for, incremental.zig `markRooms`: whatever it was asked since in a room that is known, what it said without one may be kept around it.)
    if (known == null) tree.itemOf(own).?.measured.available_height = room;
    const basis = around[0] orelse 0;
    const margins = style_mod.margins(style, basis);
    const pad = style_mod.paddings(style, basis);
    return .{ .all = room, .inside = room - (margins[top] orelse 0) - (margins[bottom] orelse 0) - pad[top] - pad[bottom] - style.border[top] - style.border[bottom], .is_known = known != null };
}

/// `roomFor`, or what `length`, one of the heights of box `index` that is `fit-content()`, says of it: `cyclic` for a percentage of what nobody knows.
fn roomSaid(ctx: *const block.Context, index: Index, own: Index, around: [2]?f64, length: platform.LayoutLength, cyclic: f64) f64 {
    const room = roomFor(ctx, index, own, around);
    const style = ctx.tree.get(index).style;
    const extra = style_mod.sizingExtra(style, style_mod.paddings(style, around[0] orelse 0), style.border, false);
    return style_mod.roomToFit(style, length, around[1] orelse room.all, extra, room.inside, cyclic);
}

/// The room that there is along the lines of box `index`, whose lines cross those around it and of whose height nobody knows a whole.
pub fn roomAlong(ctx: *const block.Context, index: Index) ?f64 {
    const own = ctx.tree.turnedIn(index);
    return if (own == box_tree.none) null else roomFor(ctx, index, own, .{ null, null }).all;
}

/// How long the lines of box `index` are that says nothing of its height, or says it by its contents: as long as these want, in the room that what is
/// around it leaves, `around` wide and high, or where that height is not known `roomAround` (CSS Writing Modes 4 7.3.2, 7.3.3).
fn lineWithin(ctx: *block.Context, index: Index, own: Index, around: [2]?f64) Allocator.Error!f64 {
    const tree = ctx.tree;
    const style = tree.get(index).style;
    const wants = try wantedAround(ctx, index, own);
    // (A cell's height is its least one: "the height of a cell box is the minimum height required by the content", CSS 2 17.5.3. Its lines are as long as that says, where their words let them:
    // Chrome 160, Firefox 162 and Safari 27.3.)
    if (tree.get(index).part() == .cell) if (block.definiteHeight(ctx, index)) |said| return @max(wants.min, said);
    switch (style.height.kind) {
        .min_content => return wants.min,
        .max_content => return wants.max,
        .fit_content => if (style.height.says_room) return @max(wants.min, @min(wants.max, roomSaid(ctx, index, own, around, style.height, std.math.inf(f64)))),
        else => {},
    }
    const room = roomFor(ctx, index, own, around);
    const pad = style_mod.paddings(style, around[0] orelse 0);
    // (The largest height of a cell holds its lines, as the largest width of one in a horizontal table does.)
    const most = if (tree.get(index).part() == .cell) fixed(style, &style.max_height, style_mod.sizingExtra(style, pad, style.border, false)) orelse std.math.inf(f64) else std.math.inf(f64);
    const by_contents = @max(wants.min, @min(wants.max, room.inside, most));
    return ofRoom(ctx, index, own, around, by_contents) orelse by_contents;
}

/// How long the lines of box `index` are, `line` without that, where it says something of its height in percent and that of what is around it is not known. Null for any other box.
fn ofRoom(ctx: *const block.Context, index: Index, own: Index, around: [2]?f64, line: f64) ?f64 {
    const tree = ctx.tree;
    const style = tree.get(index).style;
    if (!(style.height.has_percent or style.min_height.has_percent or style.max_height.has_percent)) return null;
    const room = roomFor(ctx, index, own, around);
    if (room.is_known) return null;
    // (An item of a grid stands in a row, whose height is known once it is sized: until then the percentage says nothing, CSS Sizing 3 5.2.1.)
    const parent = tree.get(index).parent;
    if (parent != box_tree.none and tree.get(parent).isGridContainer()) return null;
    // "In such cases a percentage of the containing block's inline size cannot be defined [...] an additional constraint is used as a fallback in place of the available inline space for calculations
    // that require a definite available inline space" (7.3.1): a part of the same room. (So have it Chrome 160, Firefox 162 and Safari 27.3.)
    const extra = style_mod.sizingExtra(style, style_mod.paddings(style, around[0] orelse 0), style.border, false);
    const said = if (style.height.has_percent) style_mod.contentSize(style, style.height, room.all, extra) orelse line else line;
    return style_mod.clamp(style, said, style.min_height, style.max_height, room.all, extra);
}

/// "An additional constraint is used as a fallback in place of the available inline space [...] the smallest of": the largest height that the containing
/// block says, that of the nearest box around it that scrolls, or the largest one that this says, and the window's (7.3.1). Each of them is a length that
/// the page says, so that no layout has a part in it; which box says one may be another after a change, and is looked for again then (incremental.zig `markRooms`).
pub noinline fn roomAround(tree: *const Tree, viewport: platform.Size, index: Index) f64 {
    var crosses = tree.spaceOf(index).crosses;
    var room = if (crosses) viewport.width else viewport.height;
    // (Across the page or down it: in the space of each box around it is the one or the other.)
    const is_down = !crosses;
    var at = tree.get(index).parent;
    var is_first = true;
    while (at != box_tree.none) : (at = tree.containingBlock(at)) {
        const box = tree.get(at);
        if (!box.isFrame() or box.html_role == .turned or box.kind == .anonymous_block) continue;
        crosses = tree.spaceOf(at).crosses;
        // (A table scrolls nothing, whatever it says of what is outside of it.)
        const scrolls = fragments.isScrollContainer(tree, at) and !block.isTable(box.style) and !block.holdsTable(tree, at);
        if (is_first or scrolls) {
            const style = box.style;
            const goes_down = crosses != is_down;
            const own, const least, const most = if (goes_down) .{ &style.height, &style.min_height, &style.max_height } else .{ &style.width, &style.min_width, &style.max_width };
            const extra = style_mod.sizingExtra(style, style_mod.paddings(style, 0), style.border, !goes_down);
            const said = if (scrolls) fixed(style, own, extra) else null;
            if (said orelse fixed(style, most, extra)) |size| room = @min(room, @max(if (said != null) @min(size, fixed(style, most, extra) orelse size) else size, fixed(style, least, extra) orelse 0));
        }
        is_first = false;
        if (scrolls) break;
    }
    return room;
}

/// Whether `new` may say another room than `old` did for lines that go down in it.
pub fn saysRoom(old: *const platform.LayoutStyle, new: *const platform.LayoutStyle) bool {
    inline for (.{ "width", "height", "min_width", "min_height", "max_width", "max_height", "overflow_x", "overflow_y", "box_sizing", "contained", "padding", "border" }) |name| {
        if (!std.meta.eql(@field(old, name), @field(new, name))) return true;
    }
    return false;
}

/// The length that `size` says; null for any other than one.
fn fixed(style: *const platform.LayoutStyle, size: *const platform.LayoutLength, extra: f64) ?f64 {
    if (size.kind != .length or size.has_percent) return null;
    return style_mod.contentSize(style, size.*, null, extra);
}
