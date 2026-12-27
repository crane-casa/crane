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
const Turn = @import("turn.zig").Turn;

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;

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
    // (One that is as wide as its contents has no width that a part of it could be of.)
    const by_contents = tree.get(index).flags.shrink and std.math.isNan(block.givenTo(tree, index).width);
    // (What is asked of its contents before it is laid out is asked of them as they will be: `block.heightOf`.)
    (try tree.keepItem(ctx.allocator, own)).offered = if (turn.crosses and !by_contents) .{ .height = width, .definite = true } else .{ .by_contents = true };
    if (turn.crosses) {
        const line = known orelse level.usedHeight(ctx, index, available, try lineWithin(ctx, index, own, available.height, available.width));
        tree.itemOf(own).?.offered = .{ .width = line, .height = width, .definite = !by_contents };
        _ = try block.layoutBlockLevel(ctx, own, .{ .width = line, .height = if (by_contents) null else width }, .normal);
    } else {
        tree.itemOf(own).?.offered = .{ .width = width, .height = block.optional(known), .definite = known != null };
        _ = try block.layoutBlockLevel(ctx, own, .{ .width = width, .height = known }, .normal);
    }
    const box = tree.get(own);
    const size = turn.size(.{ .width = box.width, .height = box.height });
    level.content_height = size.height;
    const height = level.usedHeight(ctx, index, available, size.height);
    box.x = if (turn.from_right) width - size.width else 0;
    box.y = if (turn.from_below) height - size.height else 0;
}

/// How wide the content box of box `index` is at the least and at the most by what is in its turned box.
pub noinline fn widths(ctx: *block.Context, index: Index) Allocator.Error!block.Intrinsic {
    const tree = ctx.tree;
    const own = tree.turnedIn(index);
    const turn = tree.turnOf(own);
    const record = try tree.keepItem(ctx.allocator, own);
    if (!turn.crosses) return block.intrinsicContent(ctx, own);
    const offered = record.offered;
    record.offered = .{ .by_contents = true };
    defer tree.itemOf(own).?.offered = offered;
    const before = .{ ctx.known, ctx.placing, ctx.beside, ctx.across };
    defer ctx.known, ctx.placing, ctx.beside, ctx.across = before;
    const style = tree.get(index).style;
    const line = block.definiteHeight(ctx, index) orelse held: {
        const parent = tree.get(index).parent;
        const around = if (parent == box_tree.none) tree.page.size(ctx.viewport).height else block.definiteHeight(ctx, parent);
        const pad = style_mod.paddings(style, 0);
        break :held style_mod.clamp(style, try lineWithin(ctx, index, own, around, 0), style.min_height, style.max_height, around, style_mod.sizingExtra(style, pad, style.border, false));
    };
    const question: box_tree.Item.Across = .{ .available_width = 0, .height = line };
    if (tree.itemOf(own).?.across.isOf(&question)) return block.evenly(tree.itemOf(own).?.across.width);
    // Its layout is that of the box around it, which may not be laid out again for a question: it has what it had then.
    const box = tree.get(own);
    const is_current = box.flags.laid_out and !box.flags.needs_layout;
    const given = tree.itemOf(own).?.given;
    const was: block.Available = .{ .width = box.cache.width, .height = block.numberOrNull(box.cache.height) };
    tree.itemOf(own).?.offered = .{ .width = line, .by_contents = true };
    _ = try block.layoutBlockLevel(ctx, own, .{ .width = line, .height = null }, .normal);
    const width = tree.get(own).height;
    tree.itemOf(own).?.across = .{ .available_width = 0, .height = line, .width = width };
    if (is_current) {
        tree.itemOf(own).?.offered = given;
        _ = try block.layoutBlockLevel(ctx, own, was, .normal);
    }
    return block.evenly(width);
}

/// How long the lines of box `index` are that says nothing of its height, or says it by its contents: as long as these want, in the room that what is
/// around it leaves, `around` high. Where that is not known it is the least of what is: the nearest box around it that scrolls and says how high it is,
/// or how high it may be, and the window (7.3.1).
fn lineWithin(ctx: *block.Context, index: Index, own: Index, around: ?f64, basis: f64) Allocator.Error!f64 {
    const tree = ctx.tree;
    const style = tree.get(index).style;
    // (It asks this itself, and lays it out next: what is as it was measured is laid out up to there.)
    const known = ctx.known;
    ctx.known = .{ .box = own, .height = if (std.math.isNan(tree.itemOf(own).?.offered.height)) null else tree.itemOf(own).?.offered.height };
    defer ctx.known = known;
    const wants = try block.intrinsicContent(ctx, own);
    switch (style.height.kind) {
        .min_content => return wants.min,
        .max_content => return wants.max,
        else => {},
    }
    const room = around orelse roomAround(ctx, index);
    const margins = style_mod.margins(style, basis);
    const pad = style_mod.paddings(style, basis);
    const inside = room - (margins[top] orelse 0) - (margins[bottom] orelse 0) - pad[top] - pad[bottom] - style.border[top] - style.border[bottom];
    return @max(wants.min, @min(wants.max, inside));
}

noinline fn roomAround(ctx: *const block.Context, index: Index) f64 {
    const tree = ctx.tree;
    const space = tree.spaceOf(index);
    var room = space.size(ctx.viewport).height;
    var at = tree.get(index).parent;
    var is_first = true;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        const box = tree.get(at);
        if (!box.isFrame() or box.html_role == .turned) continue;
        // (Down in another space is across here.)
        if (tree.spaceOf(at).crosses != space.crosses) break;
        const pad = style_mod.paddings(box.style, 0);
        const extra = style_mod.sizingExtra(box.style, pad, box.style.border, false);
        if (is_first) if (style_mod.contentSize(box.style, box.style.max_height, null, extra)) |most| {
            room = @min(room, most);
        };
        is_first = false;
        if (!fragments.isScrollContainer(tree, at)) continue;
        const height = block.definiteHeight(ctx, at) orelse style_mod.contentSize(box.style, box.style.max_height, null, extra) orelse continue;
        room = @min(room, height);
        break;
    }
    return room;
}
