//! What CSSOM View reads of a laid-out box (CSSOM View 6 and 7): its client
//! rects, and its offset, client and scroll metrics with its offsetParent.

const std = @import("std");
const hot = @import("invariant").hot;
const platform = @import("platform");
const anchors = @import("anchors.zig");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const flex = @import("flex.zig");
const grid = @import("grid.zig");
const style_mod = @import("style.zig");
const scroll_mod = @import("scroll.zig");
const columns = @import("columns.zig");
const control_text = @import("control_text.zig");
const moved_mod = @import("moved.zig");
const Turn = @import("turn.zig").Turn;

const Box = box_tree.Box;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const Rect = platform.Rect;
const Allocator = std.mem.Allocator;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

pub const Frame = struct {
    viewport: platform.Size,
    quirks: platform.QuirksMode,
    /// The viewport's scroll position: client rects are in viewport
    /// coordinates.
    scroll: platform.Point = .{},
    /// The scroll containers' own; null while none is scrolled.
    positions: ?*const scroll_mod.Positions = null,

    /// What a place in the layout of `index`'s box, or of what is on its
    /// lines, is less by in viewport coordinates: the viewport's scroll
    /// position and those of the scroll containers around it.
    ///
    /// A box in a position: fixed subtree is placed against the viewport, not
    /// the document: the viewport's scroll does not move it (CSS 2 9.6.1;
    /// Blink, Gecko and WebKit report its client rects at the same place
    /// whatever the scroll). Fixed positioning is approximated (block.zig), so
    /// every fixed box's containing block is the viewport.
    pub fn scrolledBy(self: Frame, tree: *const Tree, index: Index) platform.Point {
        var by: platform.Point = if (inFixedSubtree(tree, index)) .{} else self.scroll;
        if (self.positions) |positions| {
            const own = scroll_mod.moved(tree, positions, index);
            by.x += own.x;
            by.y += own.y;
        }
        return by;
    }
};

/// getClientRects (CSSOM View 6): the border box of each fragment of the
/// node's box, in viewport coordinates; an inline box's fragments, one per
/// line; empty with no box. Where they are seen: "the transforms that apply to
/// the element and its ancestors" with them.
pub fn clientRects(tree: *const Tree, frame: Frame, index: Index, allocator: Allocator) Allocator.Error![]Rect {
    const rects = try placesOf(tree, frame, index, allocator);
    if (tree.any_moved) {
        const matrices: moved_mod.Matrices = .{ .tree = tree, .frame = frame };
        for (rects) |*rect| rect.* = matrices.seen(index, rect.*);
    }
    return rects;
}

/// `clientRects` as the layout has them.
pub fn placesOf(tree: *const Tree, frame: Frame, index: Index, allocator: Allocator) Allocator.Error![]Rect {
    const box = tree.get(index);
    const scroll = frame.scrolledBy(tree, index);
    if (tree.piecesOf(index)) |pieces| return seenAt(tree.cornerOf(index), pieces, scroll, allocator);
    if (box.kind == .inline_box or box.kind == .text) {
        // Fragments and the box's own position are its frame's.
        const frags = tree.fragmentsOf(box);
        // An inline box on no line (empty, at a line's end): one empty
        // rect where it is (Blink gives an empty inline its position).
        return seenAt(tree.flowOrigin(index), if (frags.len != 0) frags else &.{.{ .x = box.x, .y = box.y }}, scroll, allocator);
    }
    const out = try allocator.alloc(Rect, 1);
    out[0] = scrolled(tree.onPage(index), scroll);
    return out;
}

/// Whether one of `placesOf` meets `area`.
pub fn standsIn(tree: *const Tree, frame: Frame, index: Index, area: Rect) bool {
    const box = tree.get(index);
    const scroll = frame.scrolledBy(tree, index);
    const is_on_lines = box.kind == .inline_box or box.kind == .text;
    const pieces: []const Rect = tree.piecesOf(index) orelse if (is_on_lines) tree.fragmentsOf(box) else &.{};
    if (pieces.len == 0) return meet(scrolled(tree.onPage(index), scroll), area);
    const origin = if (tree.piecesOf(index) != null) tree.cornerOf(index) else tree.flowOrigin(index);
    for (pieces) |own| if (meet(scrolled(origin.rect(own), scroll), area)) return true;
    return false;
}

pub fn meet(a: Rect, b: Rect) bool {
    return a.x <= b.x + b.width and b.x <= a.x + a.width and a.y <= b.y + b.height and b.y <= a.y + a.height;
}

/// `rects`, whose positions are from `origin`, on the page as it is scrolled.
fn seenAt(origin: box_tree.Origin, rects: []const Rect, scroll: platform.Point, allocator: Allocator) Allocator.Error![]Rect {
    const out = try allocator.alloc(Rect, rects.len);
    for (rects, out) |own, *o| o.* = scrolled(origin.rect(own), scroll);
    return out;
}

fn scrolled(rect: Rect, by: platform.Point) Rect {
    return .{ .x = rect.x - by.x, .y = rect.y - by.y, .width = rect.width, .height = rect.height };
}

/// The corner of `index`'s border box as the layout has it, in viewport
/// coordinates: of an inline box's first line.
pub fn cornerOf(tree: *const Tree, frame: Frame, index: Index) platform.Point {
    const first = scrolled(firstOnPage(tree, index), frame.scrolledBy(tree, index));
    return .{ .x = first.x, .y = first.y };
}

/// Whether `index` or one of its ancestors is a fixed box of the viewport's.
pub fn inFixedSubtree(tree: *const Tree, index: Index) bool {
    var at = index;
    while (at != box_tree.none) : (at = tree.get(at).parent) switch (tree.get(at).out_of_flow) {
        .fixed => return true,
        .page => return false,
        else => {},
    };
    return false;
}

/// The node's BoxMetrics: offset* relative to its offsetParent (CSSOM View
/// 7), client* (CSSOM View 6: the padding box less scroll bars - none are
/// rendered here; zero for an inline box; the viewport's for the root in
/// no-quirks mode and the body in quirks mode), scroll* (the scrollable
/// overflow, at least the client size).
pub fn metrics(tree: *Tree, frame: Frame, index: Index) platform.BoxMetrics {
    return if (tree.has_turned) turnedMetrics(tree, frame, index) else metricsWhere(false, tree, frame, index);
}

noinline fn turnedMetrics(tree: *Tree, frame: Frame, index: Index) platform.BoxMetrics {
    return metricsWhere(true, tree, frame, index);
}

/// `is_turned`: some space may lie otherwise than the page. (A script asks for these in loops, and nearly no page has such a space.)
fn metricsWhere(comptime is_turned: bool, tree: *Tree, frame: Frame, index: Index) callconv(hot) platform.BoxMetrics {
    const box = tree.get(index);
    const parent = offsetParent(tree, index);
    // (One in several columns has the size of the rectangle around its pieces, as in Chrome 160 and
    // Firefox 162, and a client box, below, that is as high as these together, as in Chrome and
    // Safari 27.3: a script that sets something over it by the one, or asks by the other whether
    // all of it is seen, is right. Safari has the size in one column for both, Firefox the first
    // piece for the other.)
    const space: Turn = if (is_turned) tree.spaceOf(index) else .{};
    const laid_out: platform.Size = .{ .width = box.width, .height = box.height };
    const own_size = if (is_turned) space.size(laid_out) else laid_out;
    var offset: Rect = .{ .width = own_size.width, .height = own_size.height };
    // (It is as large as its lines together.)
    const own = firstOnPage(tree, index);
    if (box.html_role == .body) {
        // offsetTop and offsetLeft step 1: zero for the body.
    } else if (parent) |p| {
        const pb = tree.get(p);
        // DEPARTURE from CSSOM View 7 offsetTop/offsetLeft step 3, which
        // subtracts the offsetParent's padding edge ([ruling geo2-6];
        // docs/deviations.md): a static body offsetParent measures from the
        // root's origin, as Chrome (Blink's LayoutBoxModelObject::
        // AdjustedPositionRelativeTo adds a non-positioned body's location
        // back), Firefox and Safari all do - pages have relied on
        // document-relative offsetTop under a static body for decades
        // (w3c/csswg-drafts#10549, open). Any other offsetParent: from its
        // padding edge.
        if (pb.html_role == .body and pb.style.position == .static) {
            offset.x = own.x;
            offset.y = own.y;
        } else {
            const its = firstOnPage(tree, p);
            // DEPARTURE from the same step for an inline offsetParent: from its
            // border edge, as Chrome and Safari have it and WPT css/cssom-view/
            // offsetTopLeft-inline-offsetParent.html asks; Firefox has the
            // padding edge (docs/deviations.md).
            const p_border: [4]f64 = if (pb.kind == .inline_box) @splat(0) else if (is_turned) tree.spaceOf(p).sidesOut(f64, tree.edgesOf(p)) else pb.edges();
            offset.x = own.x - (its.x + p_border[left]);
            offset.y = own.y - (its.y + p_border[top]);
        }
    } else {
        offset.x = own.x;
        offset.y = own.y;
    }
    const is_window = standsForWindow(tree, frame, index);
    const scroll_container = hasScrollPosition(tree, index);
    const own_client = if (is_window and !scroll_container) Rect{} else clientBox(tree, index);
    const client: Rect = if (is_window) .{ .width = frame.viewport.width, .height = frame.viewport.height } else if (is_turned and !isInline(box)) space.rectIn(own_client, laid_out) else own_client;
    const own_scroll_size = if (is_window) windowScrollSize(tree, frame, index) else scrollSize(tree, index, own_client);
    const scroll_size = if (is_turned and !is_window) space.size(own_scroll_size) else own_scroll_size;
    const scroll_width, const scroll_height = .{ scroll_size.width, scroll_size.height };
    const goes = if (box.out_of_flow == .fixed) anchors.goesWithPage(tree, index) else .{ false, false };
    // (A body that scrolls itself does so in its own box, whatever it says of the window.)
    const room = if (is_window and scroll_container) space.rectIn(own_client, laid_out) else client;
    return .{
        .offset = offset,
        .offset_parent = if (parent) |p| tree.get(p).node else .none,
        .client = client,
        .scroll_width = scroll_width,
        .scroll_height = scroll_height,
        .flags = .{
            .scroll_container = scroll_container,
            .fixed_position = box.out_of_flow == .fixed,
            .inline_box = isInline(box),
            .goes_across = goes[0],
            .goes_down = goes[1],
            .out_of_sight = anchors.isOutOfSight(tree, index),
        },
        .scroll_left_max = if (scroll_container) @max(0, scroll_width - room.width) else 0,
        .scroll_top_max = if (scroll_container) @max(0, scroll_height - room.height) else 0,
    };
}

/// The border box of `index` on the page, where the layout has it; of an inline
/// box what its first line has of it, though a later one begins further left ("the
/// first CSS box associated with the element", CSSOM View 7), and of one in several
/// columns what the first of these has.
pub fn firstOnPage(tree: *const Tree, index: Index) Rect {
    const box = tree.get(index);
    if (tree.piecesOf(index)) |pieces| return tree.cornerOf(index).rect(pieces[0]);
    if (box.fragment_count <= 1) return tree.onPage(index);
    return tree.flowOrigin(index).rect(tree.fragmentsOf(box)[0]);
}

/// The node's sizes (protocol 6.9 boxSize; GitHub #585): what `metrics`
/// answers for offset width and height - the border box's - and its client
/// box, with nothing else `metrics` reads.
// inline: it has one caller, and whether the optimizer sees that goes by how much else the program has: 2 % of an offsetWidth.
pub inline fn sizes(tree: *const Tree, frame: Frame, index: Index) platform.BoxSize {
    // (A script asks for them in loops, and nearly no page has a space that lies otherwise than the page does.)
    return if (tree.has_turned) turnedSizes(tree, frame, index) else .{
        .offset = .{ .width = tree.get(index).width, .height = tree.get(index).height },
        .client = if (standsForWindow(tree, frame, index)) .{ .width = frame.viewport.width, .height = frame.viewport.height } else ownClientBox(tree, index),
    };
}

noinline fn turnedSizes(tree: *const Tree, frame: Frame, index: Index) platform.BoxSize {
    const box = tree.get(index);
    const size: platform.Size = .{ .width = box.width, .height = box.height };
    const space = tree.spaceOf(index);
    return .{
        .offset = space.size(size),
        .client = if (standsForWindow(tree, frame, index)) .{ .width = frame.viewport.width, .height = frame.viewport.height } else if (isInline(box)) .{} else space.rectIn(clientBox(tree, index), size),
    };
}

/// The content box of `index`, in its padding box (`contentBox`): that of a fieldset with the room of its legend, as its `height` says it.
fn contentWithLegend(tree: *const Tree, index: Index) Rect {
    const framed = tree.framedIn(index);
    if (framed != box_tree.none) return turnedContent(tree, framed, contentWithLegend(tree, framed));
    var content = contentBox(tree, index);
    const room = tree.legendRoom(index);
    if (room > 0) {
        const box = tree.get(index);
        const border = box.border();
        const padding = tree.ownPaddings(index);
        content.y -= room;
        content.height = @max(0, box.height - border[top] - border[bottom] - padding[top] - padding[bottom]);
    }
    return content;
}

/// `own`, a rectangle in the padding box of turned box `framed`, which has the border, as the box around that sees it.
noinline fn turnedContent(tree: *const Tree, framed: Index, own: Rect) Rect {
    const box = tree.get(framed);
    const border = box.border();
    return tree.turnOf(framed).rectIn(own, .{ .width = box.width - border[left] - border[right], .height = box.height - border[top] - border[bottom] });
}

/// The node's content box, placed in its padding box, and its border box's size
/// (protocol 6.9 contentBox; GitHub #875). That of a fieldset has the room of its legend in it (`usedBox`).
pub fn contentOf(tree: *const Tree, index: Index) platform.ContentBox {
    const box = tree.get(index);
    const inline_box = isInline(box);
    var content: Rect = if (inline_box) .{} else contentWithLegend(tree, index);
    const space = tree.spaceOf(index);
    if (!space.isNone() and !inline_box) {
        const border = tree.borderOf(index);
        content = space.rectIn(content, .{ .width = box.width - border[left] - border[right], .height = box.height - border[top] - border[bottom] });
    }
    return .{
        .content = content,
        .offset = space.size(tree.sizeOf(index)),
        .inline_box = inline_box,
    };
}

/// The node's used values (protocol 6.9 usedBox; GitHub #710). A read lays
/// nothing out: they are what the last layout made of the style, but for what
/// it keeps no more, the percentages, which are resolved again.
///
/// The room that a fieldset's legend takes below the border is a part of the fieldset's height, as a page asks for that (HTML 15.3.12: it "is expected to be
/// subtracted from the 'block-size'" for the box of the contents): `height: 100px` is 100 px in Chrome 160 and Firefox 162, and in Safari 27.3 it is less.
pub fn usedBox(tree: *const Tree, frame: Frame, index: Index) platform.UsedBox {
    const box = tree.get(index);
    const style = box.style;
    const inline_box = isInline(box);
    const around = basisOf(tree, frame.viewport, index);
    const content: Rect = if (inline_box) .{} else contentWithLegend(tree, index);
    // A margin has no effect on the boxes in a table (CSS 2 8.3).
    const in_table = style.display.box == .internal and style.display.internal != .table_caption;
    var used: platform.UsedBox = .{
        .content = .{ .width = content.width, .height = content.height },
        .margin = @splat(0),
        .border = tree.borderOf(index),
        .padding = if (inline_box) style_mod.paddings(style, around.width) else tree.ownPaddings(index),
        .inset = usedInsets(tree, frame.viewport, index, around),
        .inline_box = inline_box,
    };
    if (!in_table) for (&used.margin, style.margin, box.margin) |*side, asked, laid_out| {
        side.* = if (asked.kind != .auto) style_mod.resolveOr(style, asked, around.width, 0) else if (inline_box) 0 else laid_out;
    };
    used.limits = .{ style.min_width, style.min_height, style.max_width, style.max_height };
    const space = tree.spaceOf(index);
    if (space.isNone()) return used;
    if (space.crosses) used.limits = .{ style.min_height, style.min_width, style.max_height, style.max_width };
    for ([_]*[4]f64{ &used.margin, &used.border, &used.padding, &used.inset }) |sides| sides.* = space.sidesOut(f64, sides.*);
    used.content = space.size(used.content);
    return used;
}

/// What the percentages of a box's margins, paddings and insets are of.
const Basis = struct { width: f64, height: ?f64 };

fn basisOf(tree: *const Tree, viewport: platform.Size, index: Index) Basis {
    const box = tree.get(index);
    if (box.out_of_flow.isPositioned()) {
        const room = block.roomOf(tree, viewport, index);
        return .{ .width = room.width, .height = room.height };
    }
    // What it was laid out in; an inline box keeps none.
    if (!isInline(box)) return .{ .width = box.cache.width, .height = block.heightAround(box) };
    const around = tree.frameOf(index);
    if (around == box_tree.none) return .{ .width = tree.page.size(viewport).width, .height = tree.page.size(viewport).height };
    const container = tree.get(around);
    const content = contentBox(tree, around);
    const definite: ?f64 = if (container.kind == .anonymous_block)
        block.heightAround(container)
    else if (!style_mod.isAuto(container.style, container.style.height, block.heightAround(container)) or (container.out_of_flow.isPositioned() and fillsDown(tree, viewport, around)))
        content.height
    else
        null;
    return .{ .width = content.width, .height = definite };
}

/// A height that a layout cache keeps, where it has one.
/// Whether the insets of an absolutely positioned box make its height.
fn fillsDown(tree: *const Tree, viewport: platform.Size, index: Index) bool {
    const style = tree.get(index).style;
    return style.inset[top].kind != .auto and style.inset[bottom].kind != .auto and block.fillsDown(tree, viewport, index);
}

fn usedInsets(tree: *const Tree, viewport: platform.Size, index: Index, around: Basis) [4]f64 {
    const box = tree.get(index);
    const style = box.style;
    var basis = around;
    if (style.position == .sticky) {
        // Of what it sticks in (CSS Position 3 3.4): the content box of the
        // nearest scroll container.
        var in: platform.Size = viewport;
        var at = tree.scrolledIn(index);
        while (at != box_tree.none) : (at = tree.scrolledIn(at)) if (isScrollContainer(tree, at)) {
            const content = contentBox(tree, at);
            in = tree.spaceOf(at).size(.{ .width = content.width, .height = content.height });
            break;
        };
        in = tree.spaceOf(index).size(in);
        basis = .{ .width = in.width, .height = in.height };
    }
    var asked: [4]?f64 = undefined;
    for (&asked, style.inset, 0..) |*side, inset, i| side.* = style_mod.resolve(style, inset, if (i % 2 == 0) basis.height else basis.width);
    var used: [4]f64 = @splat(0);
    switch (style.position) {
        .static => {},
        .sticky => for (&used, asked) |*side, inset| {
            side.* = inset orelse 0;
        },
        .relative => for (&used, asked, 0..) |*side, inset, i| {
            side.* = inset orelse 0 - (asked[i ^ 2] orelse 0);
        },
        .absolute, .fixed => {
            const room = block.roomOf(tree, viewport, index);
            const own = tree.cornerOf(index);
            used[top] = asked[top] orelse own.y - box.margin[top] - room.y;
            used[left] = asked[left] orelse own.x - box.margin[left] - room.x;
            used[bottom] = asked[bottom] orelse room.height - used[top] - box.margin[top] - box.height - box.margin[bottom];
            used[right] = asked[right] orelse room.width - used[left] - box.margin[left] - box.width - box.margin[right];
        },
    }
    return used;
}

/// Whether the box is a non-replaced inline element's, a line break's or a text's
/// (`BoxFlags.inline_box`).
fn isInline(box: *const Box) bool {
    return switch (box.kind) {
        .inline_box, .text, .line_break => true,
        .block, .anonymous_block, .atomic_inline => false,
    };
}

/// The content box of box `index`: of a table that of the table itself, whose captions are outside of it (CSS 2 17.4: what its `height` is of. In
/// Chrome that has the captions in it, in Firefox it does not).
pub fn contentBox(tree: *const Tree, index: Index) Rect {
    const box = tree.get(index);
    const framed = tree.framedIn(index);
    if (framed != box_tree.none) return turnedContent(tree, framed, contentBox(tree, framed));
    const size = tree.sizeOf(index);
    const border = box.border();
    const padding = box.padding;
    const above, const below = tree.captionsOf(index);
    return .{
        .x = padding[left],
        .y = padding[top] + above,
        .width = @max(0, size.width - border[left] - border[right] - padding[left] - padding[right]),
        .height = @max(0, size.height - border[top] - border[bottom] - padding[top] - padding[bottom] - above - below),
    };
}

/// Whether the box stands for the window where it is asked how large that is and what there is to
/// scroll in it (CSSOM View 6): the root, or the body in quirks mode.
fn standsForWindow(tree: *const Tree, frame: Frame, index: Index) callconv(hot) bool {
    return if (frame.quirks == .quirks) tree.get(index).html_role == .body else index == tree.root;
}

/// The node's client box (CSSOM View 6, `metrics`' client*): the padding
/// box less scroll bars - none are rendered here; zero for an inline box.
/// What stands for the window (`standsForWindow`) says how large that is, and
/// not this.
///
/// A field of one line shows its text between its left and right paddings, and
/// that is its client box across, in Chrome 160 and Firefox 162: a page finds out
/// by `scrollWidth > clientWidth` that a text is cut off.
///
/// That of a fieldset that scrolls begins below its legend, which is no part of what it scrolls (`paddingTop`; Firefox 162 and Safari 27.3. In Chrome 160 it begins at the
/// border and is as much too high: with less than that to scroll, `scrollHeight` is less than `clientHeight`).
fn clientBox(tree: *const Tree, index: Index) callconv(hot) Rect {
    if (tree.has_turned) if (framedClientBox(tree, index)) |own| return own;
    return ownClientBox(tree, index);
}

/// The same of a box that has its border itself.
fn ownClientBox(tree: *const Tree, index: Index) callconv(hot) Rect {
    const box = tree.get(index);
    if (isInline(box)) return .{};
    const size = tree.sizeOf(index);
    const border = box.edgesAt();
    if (box.replaced == .text_input) return fieldClientBox(box, border.*);
    const from = paddingTop(tree, index, box, border[top]);
    return .{
        .x = border[left],
        .y = from,
        .width = @max(0, size.width - border[left] - border[right]),
        .height = @max(0, size.height - from - border[bottom]),
    };
}

/// That of a table or a fieldset whose turned box has its border.
noinline fn framedClientBox(tree: *const Tree, index: Index) ?Rect {
    const framed = tree.framedIn(index);
    if (framed == box_tree.none) return null;
    const own = tree.get(framed);
    return tree.turnOf(framed).rectIn(clientBox(tree, framed), .{ .width = own.width, .height = own.height });
}

/// That of a field, whose `border` is this: what is before and after its line is none of it.
noinline fn fieldClientBox(box: *const Box, border: [4]f64) Rect {
    const crosses = Turn.of(box.style.writing_mode).crosses;
    var outside = border;
    for (if (crosses) [2]usize{ top, bottom } else [2]usize{ left, right }) |side| outside[side] += box.padding[side];
    return .{
        .x = outside[left],
        .y = outside[top],
        .width = @max(0, box.width - outside[left] - outside[right]),
        .height = @max(0, box.height - outside[top] - outside[bottom]),
    };
}

/// Where the padding box of what `index`'s box, `box`, scrolls begins, whose top border is `border` high: below that, and below the legend of a fieldset.
/// (A read of `scrollHeight` asks twice, of any box: one that is no fieldset answers with one test.)
fn paddingTop(tree: *const Tree, index: Index, box: *const Box, border: f64) callconv(hot) f64 {
    if (box.html_role != .fieldset) return border;
    const room = tree.legendRoom(index);
    return if (room != 0 and isScrollContainer(tree, index)) border + room else border;
}

/// The node's scroll width and height (CSSOM View 6, `metrics`'
/// scroll_width and scroll_height): its scrollable overflow, at least its
/// client box `client`.
fn scrollSize(tree: *Tree, index: Index, client: Rect) platform.Size {
    if (control_text.isControl(tree.get(index))) return controlScrollSize(tree, index, client);
    const framed = tree.framedIn(index);
    if (framed != box_tree.none) return tree.turnOf(framed).size(scrollSize(tree, framed, clientBox(tree, framed)));
    const overflow_width, const overflow_height = overflow(tree, index);
    return .{ .width = @max(client.width, overflow_width), .height = @max(client.height, overflow_height) };
}

/// `clientBox` and `scrollSize` on the page, where no read of a size waits for it: of a box that scrolls, and of a body that has that beside the size of
/// the window.
noinline fn ownScrollArea(tree: *Tree, index: Index) struct { platform.Size, Rect } {
    const client = clientBox(tree, index);
    const space = tree.spaceOf(index);
    const box = tree.get(index);
    const size: platform.Size = .{ .width = box.width, .height = box.height };
    return .{ space.size(scrollSize(tree, index, client)), space.rectIn(client, size) };
}

/// The scroll width and height of what stands for the window (`standsForWindow`): the page's (steps
/// 4 and 5). But a body in quirks mode that is "potentially scrollable" - its `overflow` is its own,
/// and not the viewport's - has its own, and the window's size is no part of that (step 7; Chrome
/// 160, Firefox 162, Safari 27.3).
fn windowScrollSize(tree: *Tree, frame: Frame, index: Index) platform.Size {
    if (index != tree.root and isScrollContainer(tree, index)) return ownScrollArea(tree, index)[0];
    const width, const height = viewportScrollingArea(tree, frame);
    return .{ .width = width, .height = height };
}

/// `scrollSize` of a control whose text was measured just now (control_text.zig;
/// without that, its client box): as far as the text goes, with the padding before
/// it, and in a text area the one under it - the one at the end of its lines is
/// none of it in Chrome and in Firefox. A field of one line scrolls across alone.
noinline fn controlScrollSize(tree: *const Tree, index: Index, client: Rect) platform.Size {
    const box = tree.get(index);
    const text = tree.control orelse return .{ .width = client.width, .height = client.height };
    if (text.index != index) return .{ .width = client.width, .height = client.height };
    // (As its own lines see it: they may go down where it stands.)
    const lines: Turn = .of(box.style.writing_mode);
    const content = lines.size(sizeIn(contentBox(tree, index)));
    const shown = lines.size(sizeIn(client));
    const padding = lines.sidesIn(f64, box.padding);
    const begins_right = box.style.direction == .rtl;
    const across = if (begins_right) content.width - text.left else text.right;
    if (box.replaced == .text_input) return lines.size(.{ .width = @max(shown.width, across), .height = shown.height });
    const before = padding[if (begins_right) right else left];
    return lines.size(.{ .width = @max(shown.width, before + across), .height = @max(shown.height, padding[top] + text.height + padding[bottom]) });
}

fn sizeIn(rect: Rect) platform.Size {
    return .{ .width = rect.width, .height = rect.height };
}

/// The client box of `index`'s box on the page, as the layout has it: what a scroll container shows its contents in.
pub fn portOnPage(tree: *const Tree, index: Index) Rect {
    return tree.cornerOf(index).rect(clientBox(tree, index));
}

/// How far right and down `index`'s box and what it lets out of it reach, from its corner; nowhere for one with no area and nothing in it.
pub fn reachesTo(tree: *Tree, index: Index) struct { f64, f64 } {
    const contents = extent(tree, index);
    return reach(tree, index, contents);
}

/// Whether `index`'s box has a scroll position of its own: a scroll container, and
/// a control, which scrolls its text whatever its `overflow` says.
pub fn hasScrollPosition(tree: *const Tree, index: Index) bool {
    return isScrollContainer(tree, index) or control_text.isControl(tree.get(index));
}

/// The viewport's scrolling area (CSSOM View 1): the root element box's
/// scroll width and height, as documentElement.scrollWidth and scrollHeight
/// read them (`metrics`) - what a scroll of the viewport is clamped to. The
/// renderer's clamp asks for this alone, not the root's whole BoxMetrics, so
/// `metrics` keeps the one caller a geometry read makes [ruling
/// lazy635-36].
pub fn viewportScrollingArea(tree: *Tree, frame: Frame) struct { f64, f64 } {
    const window = tree.page.size(frame.viewport);
    const width, const height = pageSize(tree, .{ .width = window.width, .height = window.height });
    return if (tree.page.crosses) .{ height, width } else .{ width, height };
}

/// The same of `index`'s box, a scroll container, and its client box: its own one, though it is the
/// body in quirks mode.
pub fn scrollingArea(tree: *Tree, index: Index) struct { f64, f64, Rect } {
    const area, const client = ownScrollArea(tree, index);
    return .{ area.width, area.height, client };
}

/// Whether `index`'s box is a scroll container: its used overflow is not
/// visible (CSS Overflow 3 3.1), after "Overflow Viewport Propagation" (CSS
/// Overflow 3 3.1.4) - what overflows the element it propagates from is the
/// viewport's to scroll (the viewport's scrolling area, the document's
/// scroll width and height; css/cssom-view/scrolling-quirks-vs-nonquirks.html:
/// a body with overflow: hidden and 720 px of content in a 300 px frame)
/// [rulings lazy635-24, lazy635-25]:
/// 1. "UAs must apply the overflow values set on the root element to the
///    viewport when the root element's display value is not none" (a box
///    here has a display other than none).
/// 2. "However, when the root element is an [HTML] html element ... whose
///    overflow value is visible (in both axes), and that element has as a
///    child a body element whose display value is also not none, user
///    agents must instead apply the overflow values of the first such child
///    element to the viewport."
/// 3. "The element from which the value is propagated must then have a used
///    overflow value of visible": it is no scroll container.
/// Containment on the html or the body element ends step 2 (its note; CSS
/// Contain 2 2: "when any containments are active on either ... propagation
/// of properties from the body element to ... the viewport ... is disabled"):
/// the body's overflow is then its own (GitHub #648).
pub inline fn isScrollContainer(tree: *const Tree, index: Index) bool {
    // The common case, overflow visible, is one test where it is asked: a
    // read's metrics and every child of an extent walk [ruling lazy635-36].
    const box = tree.get(index);
    if (!style_mod.isScrollContainer(box.style)) return false;
    return takesOverflow(box) and !propagatesToViewport(tree, index);
}

/// Whether the overflow of `index`'s box, a box whose overflow is not
/// visible, propagates to the viewport (`isScrollContainer` steps 1-3): its
/// used overflow is then visible.
pub fn propagatesToViewport(tree: *const Tree, index: Index) bool {
    // 1 and 3: the root's own propagates, whatever its namespace.
    if (index == tree.root) return true;
    return tree.get(index).html_role == .body and index == bodyOfViewport(tree);
}

/// 2 and 3: the body element of an HTML html root whose overflow is
/// visible in both axes, no containment on either; none where there is no such,
/// or it has no box: another body element keeps its own overflow (Chrome 160,
/// Firefox 162 and Safari 27.3).
pub fn bodyOfViewport(tree: *const Tree) Index {
    if (tree.root == box_tree.none) return box_tree.none;
    const root = tree.get(tree.root);
    if (root.html_role != .root or root.style.overflow_x != .visible or root.style.overflow_y != .visible or root.style.contained) return box_tree.none;
    var child = root.first_child;
    while (child != box_tree.none) : (child = tree.get(child).next_sibling) {
        if (tree.get(child).html_role == .body) return if (tree.get(child).style.contained or tree.get(child).node.id != tree.body) box_tree.none else child;
    }
    return box_tree.none;
}

/// CSSOM View 7's offsetParent over the box tree: null for the root, the
/// body, a fixed box that no ancestor holds and one in the top layer, which no
/// ancestor holds either (as in Chrome); else the nearest ancestor that
/// is a containing block of absolutely positioned descendants (for a fixed
/// box: of fixed ones), the body, or - for a static element - a td, th or
/// table. (Closed shadow trees are Crane's to judge: the box tree is the flat
/// tree's.)
pub fn offsetParent(tree: *const Tree, index: Index) ?Index {
    const box = tree.get(index);
    if (box.html_role == .root or box.html_role == .body or box.out_of_flow == .fixed or box.style.top_layer) return null;
    // (A pseudo-element's too, for a DevTools client.)
    switch (box.node_kind) {
        .element, .before, .after, .marker, .backdrop, .first_letter, .details_content, .picker, .checkmark, .picker_icon, .legend => {},
        else => return null,
    }
    var at = box.parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        const a = tree.get(at);
        if (a.node_kind != .element) continue;
        if (if (box.out_of_flow == .fixed_held) a.holdsFixed() else a.holdsPositioned()) return at;
        if (a.html_role == .body) return at;
        if (box.style.position == .static and (a.html_role == .table or a.html_role == .cell)) return at;
    }
    return null;
}

/// A box's scrollable overflow area (CSS Overflow 3 3.3), approximated: its
/// padding box and what its contents reach (`extent`), from its padding
/// box's origin. Its width and height.
///
/// DEPARTURE from 3.3's note "Border boxes with zero area do not affect the
/// scrollable overflow area" (docs/deviations.md, [ruling bst598-51]): the
/// box's own in-flow and floated children do, whatever its overflow is
/// (`flatReach`); no ancestor's scroll size counts them, and none counts an
/// absolutely positioned one. A scroll container's count in every browser, to
/// be scrolled to. Chrome and Safari leave them out for a box that is none,
/// so that `overflow` changes what scrollHeight says of the same contents;
/// Firefox counts them for every box, which WPT
/// css/cssom-view/scrollWidthHeight-contain-layout.html asks for. A script
/// that reads scrollHeight asks how much room the contents take: a 0 wide,
/// 100 high child takes 100 pixels of its parent's height, scrolled or not.
///
/// A right-to-left box is scrolled from its right edge to the left, and the
/// area past that edge is the "unreachable scrollable overflow region" (CSS
/// Overflow 3 2.3): its width is up to what reaches out farthest to the left
/// (`lefts`). So it is with a flex container whose main or cross axis begins at
/// its right, or at its bottom edge, which is scrolled up (`tops`). A child with no
/// area is as the note has it on that side.
pub fn overflow(tree: *Tree, index: Index) struct { f64, f64 } {
    const box = tree.get(index);
    // (One in several columns has what is in it one below the other: docs/deviations.md.)
    if (tree.pieces.count() != 0) if (tree.pieces.getPtr(index)) |own| {
        if (!tree.reaches_known) columns.measure(tree);
        const edges = box.border();
        return .{ @max(own.reach.width, own.width - edges[left] - edges[right]), @max(own.reach.height, own.height - edges[top] - edges[bottom]) };
    };
    const contents_right, const contents_bottom = extent(tree, index);
    const flat_right, const flat_bottom = if (box.more.flat_reaches) flatReach(tree, index) else nowhere;
    const border = box.border();
    const from = paddingTop(tree, index, box, border[top]);
    return .{
        if (tree.keeps_lefts and scrollsTo(.left, tree, index))
            @max(0, box.width - border[right] - @min(border[left], Near.left.contentsOf(tree, index)))
        else
            @max(0, @max(box.width - border[right], contents_right, flat_right) - border[left]),
        if (tree.keeps_tops and scrollsTo(.up, tree, index))
            @max(0, box.height - border[bottom] - @min(from, Near.up.contentsOf(tree, index)))
        else
            @max(0, @max(box.height - border[bottom], contents_bottom, flat_bottom) - from),
    };
}

/// How large the page is in its window, `client`: the scroll size of the root
/// element is the window's, to which that element's box is one like any other (CSS
/// Overflow 3 3.3). It is where its margins and its own position have it, shows what it
/// lets out (with layout containment nothing at all; Safari 27.3 has it all), and is as
/// large as a transform makes it; its margins at the end count while it is in the flow
/// (Chrome; Firefox leaves them out here, and in no other scroller). A fixed one is not
/// scrolled, nor what is in it. (The root's `extent` has what is positioned in the
/// initial containing block.)
noinline fn pageSize(tree: *Tree, client: Rect) struct { f64, f64 } {
    const index = tree.root;
    const contents = extent(tree, index);
    const root = tree.get(index);
    if (root.out_of_flow == .fixed) return .{ client.width, client.height };
    const moved = tree.relativeOffsetOf(index);
    const own_right, const own_bottom = if (root.isTransformed()) endOf(seenFrom(tree, .{ 0, 0 }, index, null)) else reach(tree, index, contents);
    const flat_right, const flat_bottom = if (root.more.flat_reaches and !root.style.holdsContents()) flatReach(tree, index) else nowhere;
    const in_flow = !root.out_of_flow.isPositioned();
    const asked = style_mod.margins(root.style, client.width);
    const bottom_end = @max(root.y + moved.y + @max(own_bottom, flat_bottom), if (in_flow) root.y + root.height + (asked[bottom] orelse 0) else nothing);
    if (tree.keeps_lefts and scrollsTo(.left, tree, index)) {
        const own_left = if (root.isTransformed()) seenFrom(tree, .{ 0, 0 }, index, .left).x else ownNear(.left, tree, index, Near.left.contentsOf(tree, index));
        const left_end = @min(root.x + moved.x + own_left, if (in_flow) root.x - (asked[left] orelse 0) else no_near);
        return .{ @max(client.width, client.width - left_end), @max(client.height, bottom_end) };
    }
    const right_end = @max(root.x + moved.x + @max(own_right, flat_right), if (in_flow) root.x + root.width + (asked[right] orelse 0) else nothing);
    return .{ @max(client.width, right_end), @max(client.height, bottom_end) };
}

/// Whether `index`'s box is scrolled to the left from its right edge, or up from its
/// bottom edge.
///
/// A flex container is, where its main axis or its cross axis begins there: its
/// scroll origin is "the main-start cross-start corner" (CSS Overflow 3 2.3; Chrome
/// and Firefox), and that of a grid container is where its first column and its first
/// row are. The root element's axes say nothing of the viewport.
///
/// Any other box is scrolled to the left where its own direction is right-to-left,
/// or - for the root element, whose scrolling is the viewport's (CSS Overflow 3
/// 2.3: the root viewport "uses the principal writing mode for determining its
/// scroll origin") - its body's is: the direction "on root element are taken from
/// the computed writing-mode and direction of the first such child element instead
/// of from the root element's own values", but for containment (CSS Writing Modes 4
/// 8). Chrome and Firefox do so; Safari reads the root's own. An inline box scrolls
/// nowhere, and the tree is not told of one's direction (`Tree.keepNear`).
///
/// A direction is along the lines, so it says left and right of horizontal ones
/// alone. (A vertical box that is neither is scrolled to the right:
/// `vertical-rl` goes to the left, but vertical writing modes are not laid out yet.)
pub fn scrollsTo(side: Near, tree: *const Tree, index: Index) bool {
    const box = tree.get(index);
    if (tree.turnedIn(index) != box_tree.none) return turnedBegins(tree, index)[@backingInt(side)];
    if (index == tree.root) {
        if (box.html_role == .root and !box.style.contained) {
            var it = tree.children(index);
            while (it.next()) |child| {
                const c = tree.get(child);
                if (c.html_role == .body and !c.style.contained) return side == .left and isRightToLeft(c.style);
            }
        }
    } else if (box.isFlexContainer()) {
        const from = flex.scrollsFrom(box.style);
        return if (side == .left) from.right else from.bottom;
    } else if (box.isGridContainer()) {
        const from = grid.scrollsFrom(box.style);
        return if (side == .left) from.right else from.bottom;
    }
    if (control_text.isControl(box) and box.style.writing_mode != .horizontal_tb) return seenBegins(.of(box.style.writing_mode), box.style.direction == .rtl, false)[@backingInt(side)];
    return side == .left and isRightToLeft(box.style) and takesOverflow(box);
}

/// Whether box `index`, whose contents are in a turned box, is scrolled from its right edge, and from its bottom one: from where these begin.
fn turnedBegins(tree: *const Tree, index: Index) [2]bool {
    const own = tree.turnedIn(index);
    return seenBegins(tree.turnOf(own), scrollsTo(.left, tree, own), scrollsTo(.up, tree, own));
}

/// Whether what begins `from_right` and `from_bottom` in a space that lies so does that around it.
fn seenBegins(turn: Turn, from_right: bool, from_bottom: bool) [2]bool {
    const across = turn.side(if (from_right) right else left);
    const down = turn.side(if (from_bottom) bottom else top);
    return .{ (if (turn.crosses) down else across) == right, (if (turn.crosses) across else down) == bottom };
}

/// The same of any box `index`, as the space `from` sees it.
pub fn beginsAtEnd(tree: *const Tree, index: Index, from: Turn) [2]bool {
    return seenBegins(tree.spaceOf(index).within(from.back()), scrollsTo(.left, tree, index), scrollsTo(.up, tree, index));
}

fn isRightToLeft(style: *const platform.LayoutStyle) bool {
    return style.direction == .rtl and style.writing_mode == .horizontal_tb;
}

/// How far the children of `index`'s box reach that have no area (`isFlat`),
/// from its border box's origin, where the flow put them - wherever relative
/// positioning moves them, as in a scroll container (`flowEnd`), and as there
/// with the box's own end padding after them: `overflow` changes nothing in what
/// scrollHeight says of them (WPT css/cssom-view/
/// scrollWidthHeight-contain-layout.html). They count in its own scroll size
/// alone.
fn flatReach(tree: *const Tree, index: Index) Reach {
    var max_right, var max_bottom = nowhere;
    const child_x, const child_y = childOrigin(tree, index);
    var it = tree.children(index);
    while (it.next()) |child| {
        const c = tree.get(child);
        if (!isFlat(c)) continue;
        max_right = @max(max_right, child_x + c.x + c.width);
        max_bottom = @max(max_bottom, flatEnd(c, child_y + c.y));
    }
    const box = tree.get(index);
    return .{ max_right + box.padding[right], max_bottom + box.padding[bottom] };
}

/// Whether child `box` is a block-level one with no area, in the flow or
/// floated.
inline fn isFlat(box: *const Box) bool {
    if (hasArea(box) or !box.isBlockLevel()) return false;
    return !box.out_of_flow.isPositioned();
}

/// Where such a one at `y` ends. One that margins go through takes no room there: at the
/// end of a box, where an empty paragraph is that an editor has left, its margins go
/// through that too, and the box ends above them (Chrome 160, Firefox 162 and Safari
/// 27.3; GitHub #1676).
inline fn flatEnd(box: *const Box, y: f64) f64 {
    return if (box.flags.collapses_through) nothing else y + box.height;
}

/// Where the positions of box `index`'s children are from, from its border
/// box's origin: its content box (`Tree.contentShift`), or - for inline flow
/// content - the frame its own position is from too.
inline fn childOrigin(tree: *const Tree, index: Index) Reach {
    const box = tree.get(index);
    if (!box.isFrame()) return .{ -box.x, -box.y };
    const border = box.border();
    return .{ border[left] + box.padding[left], border[top] + box.padding[top] + tree.contentShift(index) };
}

/// How far something reaches right and down from a box's origin; minus
/// infinity where it adds nothing to the scrollable overflow.
const Reach = struct { f64, f64 };
const nothing = -std.math.inf(f64);
const nowhere: Reach = .{ nothing, nothing };

/// How far right and down the contents of `index`'s box reach, from its
/// border box's origin (CSS Overflow 3 3.3): its descendants' border boxes
/// where they are (`reach`), and what counts where the flow put it, whatever
/// relative positioning moves it to: its lines (`inFlowReach`,
/// `Tree.content_ends`) and, for a scroll container, its in-flow and floated
/// content with its margins and then the container's own end padding - "as
/// necessary to enable scroll positions that satisfy the requirements of both
/// place-content: start and place-content: end alignment" (3.3's last item;
/// `flowEnd`; GitHub #839). Kept in the box
/// (`extent_right`/`extent_bottom`) until a layout moves something in its
/// subtree (Tree.invalidateOverflow), so a read after a change computes the
/// boxes on the changed path only.
///
/// A box's contents are what has it in its containing block chain ("the
/// border boxes of all boxes for which it is the containing block";
/// Tree.containingBlock): not a fixed box, the viewport's, nor an absolutely
/// positioned one whose containing block is further up. That one counts
/// there (`escaped`; `flags.escapes` says that there is one). So every
/// child's extent is asked, a scroll container's too, whose own overflow
/// stops at its box.
pub fn extent(tree: *Tree, index: Index) Reach {
    const box = tree.get(index);
    if (box.flags.overflow_valid) return .{ box.extent_right, box.extent_bottom };
    if (holdsNothingSeen(tree, index)) {
        box.extent_right, box.extent_bottom = nowhere;
        if (tree.keeps_lefts) tree.lefts.items[index] = no_near;
        if (tree.keeps_tops) tree.tops.items[index] = no_near;
        box.more.flat_reaches = false;
        box.flags.overflow_valid = true;
        box.flags.escapes = false;
        return nowhere;
    }
    var max_right, var max_bottom = nowhere;
    // Those of the children with no area (`flatReach`).
    var flat_right, var flat_bottom = nowhere;
    // (What is in a turned box is that of the box around it, and scrolled with that.)
    const is_turned = box.html_role == .turned;
    const scrolls = isScrollContainer(tree, if (is_turned) box.parent else index);
    // The end of a scroll container's content, which its end padding follows.
    var end_right, var end_bottom = nowhere;
    // Line boxes are in this box itself, not in an anonymous one.
    var holds_lines = false;
    const held: Held = .in(box);
    const begins: ?Beginning = if (is_turned) Beginning.ofTurned(tree, index, scrolls) else .of(tree, index, scrolls);
    const end_pad = if (is_turned) tree.turnOf(index).sidesIn(f64, tree.get(box.parent).padding) else box.padding;
    var escapes = false;
    const child_x, const child_y = childOrigin(tree, index);
    var child = box.first_child;
    while (child != box_tree.none) {
        const contents = extent(tree, child);
        const c = tree.get(child);
        if (tree.leaves_across and isAcross(tree, child)) {
            child = c.next_sibling;
            continue;
        }
        // (The legend of a fieldset is on its border, and is not scrolled.)
        if (scrolls and c.out_of_flow == .legend) {
            child = c.next_sibling;
            continue;
        }
        if (c.html_role == .turned) {
            // (All that is in the box is in it, whichever way it lies there.)
            const own = turnedReach(tree, child, .{ child_x, child_y }, reach(tree, child, contents), .{ ownNear(.left, tree, child, Near.left.contentsOf(tree, child)), ownNear(.up, tree, child, Near.up.contentsOf(tree, child)) });
            max_right, max_bottom = own.ends;
            if (c.flags.escapes) {
                if (held.absolute) {
                    const from = Beginning.ofTurned(tree, child, scrolls);
                    const out = turnedReach(tree, child, .{ child_x, child_y }, escaped(tree, child, held, from), .{ escapedNear(.left, tree, child, held, from), escapedNear(.up, tree, child, held, from) });
                    max_right = @max(max_right, out.ends[0]);
                    max_bottom = @max(max_bottom, out.ends[1]);
                }
                if (!held.absolute or (!held.fixed and holdsHeld(tree, child)) or (!held.page and holdsPage(tree, child))) escapes = true;
            }
            child = c.next_sibling;
            continue;
        }
        const x = child_x + c.x;
        const y = child_y + c.y;
        const moved = tree.relativeOffsetOf(child);
        if (!c.out_of_flow.isPositioned() or held.counts(c.out_of_flow)) {
            var own_right, var own_bottom = if (c.isTransformed()) endOf(seenOn(tree, index, child, null)) else reach(tree, child, contents);
            if (begins) |*from| if ((scrolls or c.out_of_flow.isPositioned()) and from.isAfter(tree, index, child, x + moved.x, y + moved.y, .{ own_right, own_bottom })) {
                own_right, own_bottom = nowhere;
            };
            const flow_right, const flow_bottom = inFlowReach(tree, child, c, contents);
            max_right = @max(max_right, x + @max(moved.x + own_right, flow_right));
            max_bottom = @max(max_bottom, y + @max(moved.y + own_bottom, flow_bottom));
            if (c.out_of_flow == .no and c.isInlineLevel()) holds_lines = true;
            if (scrolls) {
                // (The bottom one is every container's.)
                const flow_end_right, const flow_end_bottom = flowEnd(tree, box, child);
                end_right = @max(end_right, x + flow_end_right);
                end_bottom = @max(end_bottom, y + flow_end_bottom);
            }
        } else if (c.out_of_flow != .fixed) escapes = true;
        if (c.flags.escapes) {
            if (held.absolute) {
                const escaped_right, const escaped_bottom = escaped(tree, child, held, if (begins) |from| from.within(x + moved.x, y + moved.y) else null);
                max_right = @max(max_right, x + moved.x + escaped_right);
                max_bottom = @max(max_bottom, y + moved.y + escaped_bottom);
            }
            if (!held.absolute or (!held.fixed and holdsHeld(tree, child)) or (!held.page and holdsPage(tree, child))) escapes = true;
        }
        if (isFlat(c)) {
            flat_right = @max(flat_right, x + c.width);
            flat_bottom = @max(flat_bottom, flatEnd(c, y));
        }
        child = c.next_sibling;
    }
    if ((scrolls or holds_lines or box.style.line_clamp != 0) and takesOverflow(box)) if (tree.contentEnd(index)) |below| {
        // Of a box that is no scroll container, the margins under the last
        // child are no content; its lines are.
        if (holds_lines) max_bottom = @max(max_bottom, child_y + below.lines);
        if (below.cut) max_bottom = @max(max_bottom, child_y + below.all);
        end_bottom = @max(end_bottom, child_y + below.all);
    };
    if (columns.farthestOf(tree, index)) |end| if (!isRightToLeft(box.style)) {
        max_right = @max(max_right, child_x + end);
        end_right = @max(end_right, child_x + end);
    };
    if (scrolls) {
        if (tracksOf(tree, index, .left)) |ends| end_right = @max(end_right, child_x + ends[1]);
        if (tracksOf(tree, index, .up)) |ends| end_bottom = @max(end_bottom, child_y + ends[1]);
        max_right = @max(max_right, end_right + end_pad[right]);
        max_bottom = @max(max_bottom, end_bottom + end_pad[bottom]);
    }
    const kept = tree.get(index);
    kept.extent_right = max_right;
    kept.extent_bottom = max_bottom;
    // An empty element is one of these, and nearly none reaches past what
    // holds it.
    kept.more.flat_reaches = flat_right != nothing and flat: {
        const border = kept.border();
        break :flat flat_right + kept.padding[right] > @max(max_right, kept.width - border[right]) or
            flat_bottom + kept.padding[bottom] > @max(max_bottom, kept.height - border[bottom]);
    };
    if (tree.keeps_lefts) tree.lefts.items[index] = nearReach(.left, tree, index, scrolls, held, begins);
    if (tree.keeps_tops) tree.tops.items[index] = nearReach(.up, tree, index, scrolls, held, begins);
    kept.flags.overflow_valid = true;
    kept.flags.escapes = escapes;
    return .{ max_right, max_bottom };
}

/// The padding box of scroll container `index`, from its corner, and around what the flow has in it with its paddings (CSS Position 4 2, the scrollable containing
/// block): "this includes floats, but ignores absolutely positioned descendants, content overflowing descendant boxes, and the effects of relative positioning".
pub fn scrollableRoom(tree: *const Tree, index: Index) Rect {
    const box = tree.get(index);
    const border = box.border();
    var ends = Reach{ box.width - border[right], box.height - border[bottom] };
    var starts = [2]f64{ border[left], border[top] + tree.legendRoom(index) };
    const inside = tree.insideOf(index);
    const origin = childOrigin(tree, inside);
    const pad = if (inside == index) box.padding else tree.turnOf(inside).sidesIn(f64, box.padding);
    const from_right, const from_below = beginsAtEnd(tree, index, tree.spaceOf(inside));
    var far = nowhere;
    var near = [2]f64{ no_near, no_near };
    var it = tree.children(inside);
    while (it.next()) |child| {
        const c = tree.get(child);
        const x = origin[0] + c.x;
        const y = origin[1] + c.y;
        const end = flowEnd(tree, tree.get(inside), child);
        far = .{ @max(far[0], x + end[0]), @max(far[1], y + end[1]) };
        near = .{ @min(near[0], x + flowEndNear(.left, tree, tree.get(inside), child)), @min(near[1], y + flowEndNear(.up, tree, tree.get(inside), child)) };
    }
    if (tree.contentEnd(inside)) |below| far[1] = @max(far[1], origin[1] + below.all);
    if (tracksOf(tree, inside, .left)) |lines| far[0] = @max(far[0], origin[0] + lines[1]);
    if (tracksOf(tree, inside, .up)) |lines| far[1] = @max(far[1], origin[1] + lines[1]);
    far = .{ far[0] + pad[right], far[1] + pad[bottom] };
    near = .{ if (from_right) near[0] - pad[left] else no_near, if (from_below) near[1] - pad[top] else no_near };
    if (from_right) far[0] = nothing;
    if (from_below) far[1] = nothing;
    if (inside != index) {
        const own = tree.get(inside);
        const turn = tree.turnOf(inside);
        const from = [2]f64{ if (near[0] == no_near) 0 else near[0], if (near[1] == no_near) 0 else near[1] };
        const to = [2]f64{ @max(far[0], own.width), @max(far[1], own.height) };
        const seen = turn.rectIn(.{ .x = from[0], .y = from[1], .width = to[0] - from[0], .height = to[1] - from[1] }, .{ .width = own.width, .height = own.height });
        const x, const y = childOrigin(tree, index);
        near = .{ x + own.x + seen.x, y + own.y + seen.y };
        far = .{ near[0] + seen.width, near[1] + seen.height };
    }
    starts = .{ @min(starts[0], near[0]), @min(starts[1], near[1]) };
    ends = .{ @max(ends[0], far[0]), @max(ends[1], far[1]) };
    return .{ .x = starts[0], .y = starts[1], .width = ends[0] - starts[0], .height = ends[1] - starts[1] };
}

/// Whether nothing in box `index` counts for how far that is scrolled, or what is around it. Paint containment: what is skipped is drawn nowhere (CSS Contain 2 3.4, 4). (A scroll container has
/// it to scroll all the same: root.zig `scrollerOf`.) And a drawing scrolls nothing, whatever it holds (Chrome, Firefox).
fn holdsNothingSeen(tree: *const Tree, index: Index) bool {
    const box = tree.get(index);
    return box.isDrawing() or box.style.content_visibility_hidden and !(tree.lays_out_skipped and isScrollContainer(tree, index));
}

/// How far something reaches that is `ends` to the right and down of the corner of turned box `child` and `begins` to the left and up from there, in its
/// space, as the box around it sees that, `origin` being where its contents are from.
const Turned = struct { ends: Reach, begins: [2]f64 };

noinline fn turnedReach(tree: *const Tree, child: Index, origin: Reach, ends: Reach, begins: [2]f64) Turned {
    const box = tree.get(child);
    const far = [2]f64{ @min(begins[0], ends[0]), @min(begins[1], ends[1]) };
    if (ends[0] == nothing or ends[1] == nothing or far[0] == no_near or far[1] == no_near) return .{ .ends = nowhere, .begins = .{ no_near, no_near } };
    const rect = tree.turnOf(child).rectIn(.{ .x = far[0], .y = far[1], .width = ends[0] - far[0], .height = ends[1] - far[1] }, .{ .width = box.width, .height = box.height });
    const x = origin[0] + box.x + rect.x;
    const y = origin[1] + box.y + rect.y;
    return .{ .ends = .{ x + rect.width, y + rect.height }, .begins = .{ x, y } };
}

/// Whether box `child` stands across the columns of a container that its parent is in.
noinline fn isAcross(tree: *const Tree, child: Index) bool {
    const holder = tree.across.get(child) orelse return false;
    return holder != box_tree.none and holder != tree.get(child).parent;
}

/// Where a scroll container begins, from some box's origin: what is wholly before that
/// on one axis is in "the unreachable scrollable overflow region", and counts for
/// nothing in how far the container scrolls on the other one (CSS Overflow 3 3.3). So
/// it is in Chrome; Firefox counts it. What the flow put there counts in both, as the
/// container's content (`flowEnd`).
const Beginning = struct {
    x: f64,
    y: f64,
    /// It is scrolled to the left from its right edge, or up from its bottom one.
    from_right: bool = false,
    from_bottom: bool = false,

    /// Of the box `index`, from its border box's origin: null where it is none.
    /// `scrolls`: it is a scroll container.
    fn of(tree: *const Tree, index: Index, scrolls: bool) ?Beginning {
        if (!scrolls and index != tree.root) return null;
        const box = tree.get(index);
        const from_right = scrollsTo(.left, tree, index);
        // The page begins at a corner of the window, for what is positioned there.
        if (!scrolls) return if (box.holdsPositioned()) null else .{ .x = (if (from_right) tree.page.size(tree.window).width else 0) - box.x, .y = -box.y, .from_right = from_right };
        const border = box.border();
        const from_bottom = scrollsTo(.up, tree, index);
        return .{
            .x = if (from_right) box.width - border[right] else border[left],
            .y = if (from_bottom) box.height - border[bottom] else border[top] + tree.legendRoom(index),
            .from_right = from_right,
            .from_bottom = from_bottom,
        };
    }

    /// The same from the corner of turned box `index`, in the box that scrolls or not.
    noinline fn ofTurned(tree: *const Tree, index: Index, scrolls: bool) ?Beginning {
        const around = tree.get(index).parent;
        const own = of(tree, around, scrolls) orelse return null;
        return own.inTurned(tree, index, childOrigin(tree, around));
    }

    /// The same from the corner of turned box `index`, as its space sees it, which is in a box whose contents are from `origin`.
    fn inTurned(self: *const Beginning, tree: *const Tree, index: Index, origin: Reach) Beginning {
        const box = tree.get(index);
        const back = tree.turnOf(index).back();
        const size = back.back().size(.{ .width = box.width, .height = box.height });
        const at = back.rectIn(.{ .x = self.x - origin[0] - box.x, .y = self.y - origin[1] - box.y }, size);
        const across = back.side(if (self.from_right) right else left);
        const down = back.side(if (self.from_bottom) bottom else top);
        return .{
            .x = at.x,
            .y = at.y,
            .from_right = (if (back.crosses) down else across) == right,
            .from_bottom = (if (back.crosses) across else down) == bottom,
        };
    }

    /// The same from a box's origin that is `x` and `y` from here.
    fn within(self: Beginning, x: f64, y: f64) Beginning {
        var out = self;
        out.x -= x;
        out.y -= y;
        return out;
    }

    /// Whether this is after all of child `child` of `parent`'s box, whose origin is at
    /// `x` and `y`, and which reaches as far as `ends` from there.
    fn isAfter(self: *const Beginning, tree: *const Tree, parent: Index, child: Index, x: f64, y: f64, ends: Reach) bool {
        // Less than this is what the places around it leave when they are added in one
        // order or another. (Blink counts them in 64ths of a px.)
        const hair = 1.0 / 128.0;
        if (if (self.from_right) x + begins(.left, tree, parent, child) >= self.x - hair else x + ends[0] <= self.x + hair) return true;
        return if (self.from_bottom) y + begins(.up, tree, parent, child) >= self.y - hair else y + ends[1] <= self.y + hair;
    }

    fn begins(comptime side: Near, tree: *const Tree, parent: Index, child: Index) f64 {
        return if (tree.get(child).isTransformed()) side.startOf(seenOn(tree, parent, child, side)) else ownNear(side, tree, child, side.contentsOf(tree, child));
    }
};

/// Where nothing reaches: right of everything, and below it.
const no_near = std.math.inf(f64);

/// The sides that a box is scrolled to whose scroll origin is at the other one: to
/// its left from its right edge, and up from its bottom one.
pub const Near = enum {
    left,
    up,

    /// The box's edge on this side, among those of a margin or a border.
    fn edge(comptime self: Near) usize {
        return if (self == .left) left else top;
    }

    fn of(comptime self: Near, x: f64, y: f64) f64 {
        return if (self == .left) x else y;
    }

    fn startOf(comptime self: Near, rect: Rect) f64 {
        return if (self == .left) rect.x else rect.y;
    }

    fn sizeOf(comptime self: Near, box: *const Box) f64 {
        return if (self == .left) box.width else box.height;
    }

    /// How far the contents of `index`'s box reach to this side, for every reader. A tree keeps it once a
    /// box that is scrolled there was laid out (`Tree.keepNear`), so where it keeps none, or none of this
    /// box, nobody laid the box out: nothing of it reaches anywhere, and asking for it ends nothing (GitHub
    /// #1642).
    fn contentsOf(comptime self: Near, tree: *const Tree, index: Index) f64 {
        const kept = if (self == .left) tree.lefts.items else tree.tops.items;
        return if (index < kept.len) kept[index] else no_near;
    }

    /// The same of a box in one that is turned (`seenFrom`), whether the tree keeps it or not. Such a box holds little on most pages, or is alone there: what it holds is walked each time.
    fn foundOf(comptime self: Near, tree: *const Tree, index: Index) f64 {
        return if (if (self == .left) tree.keeps_lefts else tree.keeps_tops) self.contentsOf(tree, index) else self.walk(tree, index);
    }

    noinline fn walk(comptime self: Near, tree: *const Tree, index: Index) f64 {
        if (holdsNothingSeen(tree, index)) return no_near;
        const scrolls = isScrollContainer(tree, index);
        return nearReach(self, tree, index, scrolls, .in(tree.get(index)), .of(tree, index, scrolls));
    }
};

/// How far left, or up, the contents of `index`'s box reach, from its border box's
/// origin: `extent` to the other side, read of the same boxes at the same places,
/// in a tree that keeps it (`Tree.lefts`, `tops`). `scrolls`: the box is a scroll
/// container, and its content ends at this side when it is scrolled to it, its
/// padding there after it; `held`: the positioned boxes in it that it is the
/// containing block of; `begins`: as `extent` has it. The children's are known.
noinline fn nearReach(comptime side: Near, tree: *const Tree, index: Index, scrolls: bool, held: Held, begins: ?Beginning) f64 {
    const box = tree.get(index);
    const ends_there = scrolls and scrollsTo(side, tree, index);
    var nearest = no_near;
    var end = no_near;
    const child_x, const child_y = childOrigin(tree, index);
    var it = tree.children(index);
    while (it.next()) |child| {
        if (tree.leaves_across and isAcross(tree, child)) continue;
        const c = tree.get(child);
        // (The legend of a fieldset is on its border, and is not scrolled.)
        if (scrolls and c.out_of_flow == .legend) continue;
        if (c.html_role == .turned) {
            const own = turnedReach(tree, child, .{ child_x, child_y }, reach(tree, child, .{ c.extent_right, c.extent_bottom }), .{ ownNear(.left, tree, child, Near.left.contentsOf(tree, child)), ownNear(.up, tree, child, Near.up.contentsOf(tree, child)) });
            nearest = @min(nearest, side.of(own.begins[0], own.begins[1]));
            if (held.absolute and c.flags.escapes) {
                const from = Beginning.ofTurned(tree, child, scrolls);
                const out = turnedReach(tree, child, .{ child_x, child_y }, escapedKnown(tree, child, held, from), .{ escapedNear(.left, tree, child, held, from), escapedNear(.up, tree, child, held, from) });
                nearest = @min(nearest, side.of(out.begins[0], out.begins[1]));
            }
            continue;
        }
        const at = side.of(child_x + c.x, child_y + c.y);
        const offset = tree.relativeOffsetOf(child);
        const moved = at + side.of(offset.x, offset.y);
        if (held.counts(c.out_of_flow)) {
            const contents = side.foundOf(tree, child);
            const own = if (c.isTransformed()) side.startOf(seenOn(tree, index, child, side)) else ownNear(side, tree, child, contents);
            const counts = if (begins) |*from| !((scrolls or c.out_of_flow.isPositioned()) and
                from.isAfter(tree, index, child, child_x + c.x + offset.x, child_y + c.y + offset.y, knownReach(tree, index, child))) else true;
            nearest = @min(nearest, if (counts) moved + own else no_near, at + inFlowNear(side, tree, child, c, contents));
            if (ends_there) end = @min(end, at + flowEndNear(side, tree, box, child));
        }
        if (held.absolute and c.flags.escapes) nearest = @min(nearest, moved + escapedNear(side, tree, child, held, if (begins) |from| from.within(child_x + c.x + offset.x, child_y + c.y + offset.y) else null));
    }
    if (ends_there) if (tracksOf(tree, index, side)) |ends| {
        end = @min(end, side.of(child_x, child_y) + ends[0]);
    };
    if (side == .left) if (columns.farthestOf(tree, index)) |first| if (isRightToLeft(box.style)) {
        nearest = @min(nearest, child_x + first);
        if (ends_there) end = @min(end, child_x + first);
    };
    const pad = if (box.html_role == .turned) tree.turnOf(index).sidesIn(f64, tree.ownPaddings(box.parent)) else tree.ownPaddings(index);
    return @min(nearest, end - pad[side.edge()]);
}

/// Where the tracks of `index`'s box end across or down, which is a grid container that
/// scrolls, from its content box: "the grid container's scrollable overflow area includes"
/// them (CSS Grid 2 5.3).
fn tracksOf(tree: *const Tree, index: Index, side: Near) ?[2]f64 {
    if (tree.grid_lines.count() == 0) return null;
    const box = tree.get(index);
    if (!style_mod.isScrollContainer(if (box.html_role == .turned) tree.get(box.parent).style else box.style)) return null;
    const kept = tree.grid_lines.getPtr(index) orelse return null;
    return kept.sides[if (side == .left) 0 else 1].ends();
}

/// How far child `child` of `parent`'s box reaches, whose extent is known.
fn knownReach(tree: *const Tree, parent: Index, child: Index) Reach {
    const c = tree.get(child);
    return if (c.isTransformed()) endOf(seenOn(tree, parent, child, null)) else reach(tree, child, .{ c.extent_right, c.extent_bottom });
}

/// `escaped` of a box whose extent is known, and that of all that is in it.
fn escapedKnown(tree: *const Tree, index: Index, up: Held, begins: ?Beginning) Reach {
    return escaped(@constCast(tree), index, up, begins);
}

/// `escaped` to this side.
fn escapedNear(comptime side: Near, tree: *const Tree, index: Index, up: Held, begins: ?Beginning) f64 {
    const held = up.past(tree.get(index));
    var nearest = no_near;
    const child_x, const child_y = childOrigin(tree, index);
    var it = tree.children(index);
    while (it.next()) |child| {
        const c = tree.get(child);
        if (c.html_role == .turned) {
            if (!c.flags.escapes) continue;
            const from = if (begins) |*around| around.inTurned(tree, child, .{ child_x, child_y }) else null;
            const out = turnedReach(tree, child, .{ child_x, child_y }, escapedKnown(tree, child, held, from), .{ escapedNear(.left, tree, child, held, from), escapedNear(.up, tree, child, held, from) });
            nearest = @min(nearest, side.of(out.begins[0], out.begins[1]));
            continue;
        }
        const offset = tree.relativeOffsetOf(child);
        const x = child_x + c.x + offset.x;
        const y = child_y + c.y + offset.y;
        const at = side.of(x, y);
        if (c.out_of_flow.isPositioned() and held.counts(c.out_of_flow) and !(if (begins) |*from| from.isAfter(tree, index, child, x, y, knownReach(tree, index, child)) else false))
            nearest = @min(nearest, at + if (c.isTransformed()) side.startOf(seenOn(tree, index, child, side)) else ownNear(side, tree, child, side.foundOf(tree, child)));
        if (c.flags.escapes) nearest = @min(nearest, at + escapedNear(side, tree, child, held, if (begins) |from| from.within(x, y) else null));
    }
    return nearest;
}

/// `reach` to this side: the box's edge there, 0, and its `contents` as far as it
/// lets them out.
fn ownNear(comptime side: Near, tree: *const Tree, index: Index, contents: f64) f64 {
    const box = tree.get(index);
    const inside = if (letsAllOut(box.style)) contents else clippedNear(side, tree, index, contents);
    if (box.flags.block_line) {
        const own = linesOf(tree, index, box) orelse return inside;
        return @min(side.of(own.x, own.y), inside);
    }
    if (inside == no_near and !hasArea(box)) return no_near;
    return @min(0, inside);
}

/// `clippedContents` to this side.
fn clippedNear(comptime side: Near, tree: *const Tree, index: Index, contents: f64) f64 {
    // The other sides' contents say whether the box lets out any.
    const let_right, _ = clippedContents(tree, index, .{ 0, 0 });
    if (let_right == nothing) return no_near;
    const box = tree.get(index);
    const clips_x, const clips_y = clipsAt(tree, index);
    if (!takesOverflow(box) or contents == no_near or !(if (side == .left) clips_x else clips_y)) return contents;
    const edges = clipEdge(tree, index, .{ .width = box.width, .height = box.height });
    return @max(contents, side.of(edges.left, edges.top));
}

/// `inFlowReach` to this side. (Up, a line begins where the box around it does.)
fn inFlowNear(comptime side: Near, tree: *const Tree, index: Index, box: *const Box, contents: f64) f64 {
    if (box.out_of_flow.isPositioned()) return no_near;
    return switch (box.kind) {
        .text => if (hasArea(box)) 0 else no_near,
        .line_break => no_near,
        .atomic_inline => if (side == .up) 0 else if (box.margin[left] + box.width + box.margin[right] > 0) -box.margin[left] else no_near,
        .inline_box => if (linesOf(tree, index, box)) |own| (if (side == .up) @min(own.y, contents) else @min(own.x, inlineSide(tree, box, false), contents)) else contents,
        .block, .anonymous_block => no_near,
    };
}

/// Where the lines of inline box `box` are, from its origin: its rectangle, but
/// for the lines that a block in it has (`Tree.line_areas`). Null with no area.
fn linesOf(tree: *const Tree, index: Index, box: *const Box) ?Rect {
    if (!box.flags.block_line) return if (hasArea(box)) .{ .width = box.width, .height = box.height } else null;
    var own = tree.line_areas.get(index).?;
    if (own.width <= 0 or own.height <= 0) return null;
    own.x -= box.x;
    own.y -= box.y;
    return own;
}

/// `flowEnd` to this side, where the content of a `container` ends that is scrolled
/// to it. (One that is scrolled up is a flex container, which has no lines.)
fn flowEndNear(comptime side: Near, tree: *const Tree, container: *const Box, child: Index) f64 {
    const box = tree.get(child);
    switch (box.out_of_flow) {
        .absolute, .fixed, .fixed_held, .page, .legend => return no_near,
        .float_left, .float_right => return -box.margin[side.edge()],
        .no => {},
    }
    if (box.isInlineLevel()) return if (side == .left) lineStart(tree, child) else 0;
    const border = container.border();
    const room = container.width - border[left] - border[right] - container.padding[left] - container.padding[right];
    return -style_mod.resolveOr(box.style, box.style.margin[side.edge()], room, 0);
}

/// `lineEnd` to the left.
fn lineStart(tree: *const Tree, index: Index) f64 {
    const box = tree.get(index);
    switch (box.kind) {
        .text => return if (hasArea(box)) 0 else no_near,
        .atomic_inline => return -box.margin[left],
        .inline_box => {
            var start = if (linesOf(tree, index, box)) |own| @min(own.x, inlineSide(tree, box, false)) else no_near;
            var it = tree.children(index);
            while (it.next()) |child| {
                const c = tree.get(child);
                if (c.out_of_flow == .no and c.kind == .inline_box) start = @min(start, c.x - box.x + lineStart(tree, child));
            }
            return start;
        },
        .line_break, .block, .anonymous_block => return no_near,
    }
}

/// The positioned boxes that a box is the containing block of.
const Held = struct {
    absolute: bool,
    fixed: bool,
    /// Those of the top layer that are in the initial containing block: the
    /// root's box counts them, as it does what is in that block otherwise.
    page: bool = false,

    /// Of `box`. The root's is the initial containing block's.
    fn in(box: *const Box) Held {
        const fixed = box.holdsFixed();
        return .{ .absolute = fixed or box.style.position != .static or box.parent == box_tree.none, .fixed = fixed, .page = box.parent == box_tree.none };
    }

    /// Whether a child that is `out_of_flow` counts in the box: every one in
    /// its flow, and the positioned ones that it holds.
    fn counts(self: Held, out_of_flow: box_tree.OutOfFlow) bool {
        return switch (out_of_flow) {
            .no, .float_left, .float_right, .legend => true,
            .absolute => self.absolute,
            .fixed_held => self.fixed,
            .page => self.page,
            .fixed => false,
        };
    }

    /// What is left of them in `box`, which holds some itself.
    fn past(self: Held, box: *const Box) Held {
        return .{ .absolute = self.absolute and !box.holdsPositioned(), .fixed = self.fixed and !box.holdsFixed(), .page = self.page };
    }
};

/// Whether a fixed box of `index`'s subtree is held by a box above it: few
/// pages have one, so a box between the two looks for it.
noinline fn holdsHeld(tree: *const Tree, index: Index) bool {
    if (!tree.has_fixed_held or tree.get(index).holdsFixed()) return false;
    var it = tree.children(index);
    while (it.next()) |child| {
        const c = tree.get(child);
        if (c.out_of_flow == .fixed_held or (c.flags.escapes and holdsHeld(tree, child))) return true;
    }
    return false;
}

/// Whether a box of `index`'s subtree is in the top layer and counts in the
/// root's: no box between the two holds it.
noinline fn holdsPage(tree: *const Tree, index: Index) bool {
    if (!tree.has_top_layer) return false;
    var it = tree.children(index);
    while (it.next()) |child| {
        const c = tree.get(child);
        if (c.out_of_flow == .page or (c.flags.escapes and holdsPage(tree, child))) return true;
    }
    return false;
}

/// How far right and down the positioned boxes of `index`'s subtree reach
/// whose containing block is the box above it that asks (`flags.escapes`;
/// `up`: those it holds), from `index`'s border box's origin. Once a computed
/// extent of its own. `begins`: where that box above begins, from there.
fn escaped(tree: *Tree, index: Index, up: Held, begins: ?Beginning) Reach {
    const held = up.past(tree.get(index));
    var max_right, var max_bottom = nowhere;
    const child_x, const child_y = childOrigin(tree, index);
    var it = tree.children(index);
    while (it.next()) |child| {
        const c = tree.get(child);
        if (c.html_role == .turned) {
            if (!c.flags.escapes) continue;
            const from = if (begins) |*around| around.inTurned(tree, child, .{ child_x, child_y }) else null;
            const out = turnedReach(tree, child, .{ child_x, child_y }, escaped(tree, child, held, from), .{ escapedNear(.left, tree, child, held, from), escapedNear(.up, tree, child, held, from) });
            max_right = @max(max_right, out.ends[0]);
            max_bottom = @max(max_bottom, out.ends[1]);
            continue;
        }
        const moved = tree.relativeOffsetOf(child);
        const x = child_x + c.x + moved.x;
        const y = child_y + c.y + moved.y;
        if (c.out_of_flow.isPositioned() and held.counts(c.out_of_flow)) {
            const contents = extent(tree, child);
            const own_right, const own_bottom = if (c.isTransformed()) endOf(seenOn(tree, index, child, null)) else reach(tree, child, contents);
            if (!(if (begins) |*from| from.isAfter(tree, index, child, x, y, .{ own_right, own_bottom }) else false)) {
                max_right = @max(max_right, x + own_right);
                max_bottom = @max(max_bottom, y + own_bottom);
            }
        }
        if (c.flags.escapes) {
            const escaped_right, const escaped_bottom = escaped(tree, child, held, if (begins) |from| from.within(x, y) else null);
            max_right = @max(max_right, x + escaped_right);
            max_bottom = @max(max_bottom, y + escaped_bottom);
        }
    }
    return .{ max_right, max_bottom };
}

/// What `index`'s box adds to its containing block's scrollable overflow
/// where it is, from its border box's origin: its border box and its
/// `contents` (its `extent`) - a scroll container's stop at its own box, and
/// those of a box that clips on an axis at that box's edge there
/// (`clippedContents`).
/// "Border boxes with zero area do not affect the scrollable overflow
/// area", but the overflow of what is in them does, and the box's own edges
/// with it, as in Chrome, Firefox and Safari.
inline fn reach(tree: *const Tree, index: Index, contents: Reach) Reach {
    const box = tree.get(index);
    const in_right, const in_bottom = if (letsAllOut(box.style)) contents else clippedContents(tree, index, contents);
    const holds = in_right != nothing and in_bottom != nothing;
    if (box.flags.block_line) return reachAroundBlocks(tree, index, contents);
    if (!holds and !hasArea(box)) return nowhere;
    return .{ @max(box.width, in_right), @max(box.height, in_bottom) };
}

/// `reach` of an inline box that has a block's line: its other lines, and its
/// contents. The block stands in the anonymous box around the inline box's
/// pieces (CSS 2 9.2.1.1), and nothing of the inline box is there.
noinline fn reachAroundBlocks(tree: *const Tree, index: Index, contents: Reach) Reach {
    const own = linesOf(tree, index, tree.get(index)) orelse return contents;
    return .{ @max(own.x + own.width, contents[0]), @max(own.y + own.height, contents[1]) };
}

/// `reach` of transformed child `index` of `parent`'s box, whose extent is known, or
/// `ownNear` of it to the `near` side: where it is seen on that box, from the corner
/// of its own border box where the layout has it. Of no area, `unseen`.
///
/// What reaches out of the box itself to its left, or up, is there too where the box is turned (`moved.turns`). In any other it changes nothing at the right or below, and it is read for the
/// `near` side alone: else the box is said to begin at its corner. (Where it has no size and nothing in it reaches past that corner, a px before where that ends: it has an area.)
fn seenOn(tree: *const Tree, parent: Index, index: Index, comptime near: ?Near) Rect {
    return seenFrom(tree, childOrigin(tree, parent), index, near);
}

/// The same of a box whose place is from `origin`.
noinline fn seenFrom(tree: *const Tree, origin: Reach, index: Index, comptime near: ?Near) Rect {
    const c = tree.get(index);
    const own_right, const own_bottom = reach(tree, index, .{ c.extent_right, c.extent_bottom });
    if (own_right == nothing) return unseen;
    const before: f64 = if (hasArea(c)) 0 else 1;
    var own_left = @min(0, if (near == .left) ownNear(.left, tree, index, Near.left.foundOf(tree, index)) else own_right - before);
    var own_top = @min(0, if (near == .up) ownNear(.up, tree, index, Near.up.foundOf(tree, index)) else own_bottom - before);
    if (c.first_child != box_tree.none and moved_mod.turns(tree, index)) {
        const all_left = ownNear(.left, tree, index, Near.left.foundOf(tree, index));
        const all_top = ownNear(.up, tree, index, Near.up.foundOf(tree, index));
        if (all_left != no_near) own_left = all_left;
        if (all_top != no_near) own_top = all_top;
    }
    const moved = tree.relativeOffsetOf(index);
    const rect = moved_mod.reachOf(tree, index, origin[0] + c.x + moved.x, origin[1] + c.y + moved.y, .{ .x = own_left, .y = own_top, .width = own_right - own_left, .height = own_bottom - own_top });
    return if (rect.width > 0 and rect.height > 0) rect else unseen;
}

/// To the right of everything, and ends to the left of it (`no_near`, `nowhere`).
const unseen: Rect = .{ .x = no_near, .y = no_near, .width = nothing, .height = nothing };

fn endOf(rect: Rect) Reach {
    return if (rect.x == no_near) nowhere else .{ rect.x + rect.width, rect.y + rect.height };
}

/// Whether `overflow` applies to `box`: to "block containers, flex containers,
/// and grid containers" (CSS Overflow 3 3.1), so to no text, no inline box, and no
/// row of a table, group of them or column.
pub inline fn takesOverflow(box: *const Box) bool {
    return box.isFrame() and !box.part().isBare();
}

/// Whether a box of `style` lets out all that overflows it: `overflow` is
/// `visible` on both axes, and it has neither paint nor layout containment.
/// Asked for each child of each box whose extent is found again.
pub inline fn letsAllOut(style: *const platform.LayoutStyle) bool {
    comptime std.debug.assert(@backingInt(platform.LayoutStyle.Overflow.visible) == 0);
    return style.allZero(&.{ "overflow_x", "overflow_y", "paint_containment", "layout_containment" });
}

/// Whether nothing is seen of what is in box `index` below its end: it clips that, or is a scroll container, which is in several pieces on paper alone, where nobody scrolls.
pub fn endsContents(tree: *const Tree, index: Index) bool {
    return clipsAt(tree, index)[1] or isScrollContainer(tree, index);
}

/// The axes on which `index`'s box clips what is in it at its overflow clip
/// edge (`clipEdge`), across and down: `overflow: clip`, where the viewport
/// has not taken it, and paint containment, which clips on both (CSS Contain
/// 2 3.4). A scroll container clips at its padding box.
pub fn clipsAt(tree: *const Tree, index: Index) [2]bool {
    const style = tree.get(index).style;
    if (style.paint_containment) return .{ true, true };
    if (style.overflow_x != .clip and style.overflow_y != .clip) return .{ false, false };
    if (propagatesToViewport(tree, index)) return .{ false, false };
    return .{ style.overflow_x == .clip, style.overflow_y == .clip };
}

pub const Edges = box_tree.Edges;

/// The overflow clip edge of `index`'s box, as large as `size` (CSS Overflow 3 3.2): the
/// edge that `overflow-clip-margin` names, the padding edge without it, moved out
/// by its length. (Those of a fieldset are of the box of its contents, below its legend.)
pub fn clipEdge(tree: *const Tree, index: Index, size: platform.Size) Edges {
    const box = tree.get(index);
    const style = box.style;
    const out: f64 = style.overflow_clip_margin;
    var in: [4]f64 = @splat(0);
    if (style.overflow_clip_box != .border_box) in = box.border();
    if (style.overflow_clip_box == .padding_box) in[top] += tree.legendRoom(index);
    if (style.overflow_clip_box == .content_box) for (&in, box.padding) |*side, padding| {
        side.* += padding;
    };
    return .{ .left = in[left] - out, .top = in[top] - out, .right = size.width - in[right] + out, .bottom = size.height - in[bottom] + out };
}

/// What `index`'s box, which does not let all out (`letsAllOut`), lets out of
/// its `contents`: nothing when it is a scroll container or has layout
/// containment, whose overflow is ink overflow (CSS Contain 2 3.3), and from a
/// box that clips on an axis nothing past its overflow clip edge there (the boxes of 3.3
/// are "clipped to their overflow clip edge if overflow is not visible"). A
/// clip edge with no width inside it clips all of what is in the box away, and
/// what is left has no area.
noinline fn clippedContents(tree: *const Tree, index: Index, contents: Reach) Reach {
    const box = tree.get(index);
    if (!takesOverflow(box)) return contents;
    if (box.style.layout_containment) return nowhere;
    // The viewport has the overflow of the root and of its body.
    if (style_mod.isScrollContainer(box.style) and !propagatesToViewport(tree, index)) return nowhere;
    const clips_x, const clips_y = clipsAt(tree, index);
    if (!clips_x and !clips_y) return contents;
    var in_right, var in_bottom = contents;
    const edge = clipEdge(tree, index, .{ .width = box.width, .height = box.height });
    if (clips_x) {
        if (edge.right <= edge.left) return nowhere;
        in_right = @min(in_right, edge.right);
    }
    if (clips_y) {
        if (edge.bottom <= edge.top) return nowhere;
        in_bottom = @min(in_bottom, edge.bottom);
    }
    return .{ in_right, in_bottom };
}

/// What a child box adds where the flow put it, from its border box's
/// origin, wherever relative positioning moves it (`contents`: its
/// `extent`). "All line boxes it directly contains": what stands on a line, as
/// far as it makes the line there, its end margin with it (an inline box with
/// nothing on it makes none, CSS 2 9.4.2; a <br> makes one as high as its
/// font), and what an inline box holds, a block too. How far down the last line
/// reaches past what stands on it, `Tree.content_ends` says.
inline fn inFlowReach(tree: *const Tree, index: Index, box: *const Box, contents: Reach) Reach {
    if (box.out_of_flow.isPositioned()) return nowhere;
    switch (box.kind) {
        .text => return if (hasArea(box)) .{ box.width, box.height } else nowhere,
        .line_break => return .{ nothing, box.height },
        .atomic_inline => return .{ if (box.margin[left] + box.width + box.margin[right] > 0) box.width + box.margin[right] else nothing, box.height },
        .inline_box => {
            const in_right, const in_bottom = contents;
            const own = linesOf(tree, index, box) orelse return contents;
            return .{ @max(own.x + own.width, inlineSide(tree, box, true), in_right), @max(own.y + own.height, in_bottom) };
        },
        .block, .anonymous_block => return nowhere,
    }
}

/// How far inline box `box` goes to its right side, or to its left one, with the
/// margin that it has there, from its own origin: on the last line that it is on, or
/// on the first one if it begins at that side (line_order.zig `Placing.openRange`).
fn inlineSide(tree: *const Tree, box: *const Box, comptime to_right: bool) f64 {
    const own = tree.fragmentsOf(box);
    if (own.len == 0) return if (to_right) nothing else 0;
    const begins_there = (box.style.direction == .rtl) == to_right;
    const its = own[if (begins_there) 0 else own.len - 1];
    var side = if (to_right) its.x + its.width else its.x;
    for (own) |part| if (part.y == its.y) {
        side = if (to_right) @max(side, part.x + part.width) else @min(side, part.x);
    };
    return side - box.x + if (to_right) box.margin[right] else -box.margin[left];
}

/// Where `child` ends the content of `container`, a scroll container, from the
/// child's border box's origin, in a left-to-right container (`flowEndLeft`): a
/// block or a float at its margin edge, area or
/// not, and what stands on a line where the line ends (`inFlowReach` gives that
/// to any box; this one's end padding follows it). Down, a float alone: where
/// the flow ends, `Tree.content_ends` says. The margin is the one asked for,
/// not the used one, which gives the block what is left of its container's
/// width (CSS 2 10.3.3): the three browsers add the one asked for.
///
/// What is in a child ends nothing, its floats neither, as in Chrome and
/// Firefox (Safari counts a float in a child with its margin). A float among
/// lines is Firefox's: the same float ends the content wherever it stands in
/// the container (Chrome leaves out its margins and the padding after them,
/// Safari its end margin).
fn flowEnd(tree: *const Tree, container: *const Box, child: Index) Reach {
    const box = tree.get(child);
    switch (box.out_of_flow) {
        .absolute, .fixed, .fixed_held, .page, .legend => return nowhere,
        .float_left, .float_right => return .{ box.width + box.margin[right], box.height + box.margin[bottom] },
        .no => {},
    }
    if (box.isInlineLevel()) return .{ lineEnd(tree, child), nothing };
    const border = container.border();
    const room = container.width - border[left] - border[right] - container.padding[left] - container.padding[right];
    return .{ box.width + style_mod.resolveOr(box.style, box.style.margin[right], room, 0), nothing };
}

/// How far right a line reaches that `index`'s inline-level box stands on, from
/// the box's origin: to its own end, or to that of an inline box in it.
fn lineEnd(tree: *const Tree, index: Index) f64 {
    const box = tree.get(index);
    switch (box.kind) {
        .text => return if (hasArea(box)) box.width else nothing,
        .atomic_inline => return box.width + box.margin[right],
        .inline_box => {
            var end = if (linesOf(tree, index, box)) |own| @max(own.x + own.width, inlineSide(tree, box, true)) else nothing;
            var it = tree.children(index);
            while (it.next()) |child| {
                const c = tree.get(child);
                if (c.out_of_flow == .no and c.kind == .inline_box) end = @max(end, c.x - box.x + lineEnd(tree, child));
            }
            return end;
        },
        .line_break, .block, .anonymous_block => return nothing,
    }
}

/// A length from which on a box has an area: a narrower one is what is left of adding up others, which is 0 in one order and 0.00000000000003 px in another (GitHub #2312). Chrome 159 and Safari 27.3 count in
/// 64ths of a px and have the same; Firefox 162 counts in 60ths, and a box has one from half of that on.
const least_seen = 1.0 / 64.0;

fn hasArea(box: *const Box) bool {
    return box.width >= least_seen and box.height >= least_seen;
}

/// Where the border box of `index` is seen before anything moves it, in the viewport of `frame`, without the captions of a table.
pub fn placeOf(tree: *const Tree, frame: Frame, index: Index) Rect {
    const framed = tree.framedIn(index);
    // (Its captions stand outside of the turned box then, which has the borders.)
    if (framed != box_tree.none) return placeOf(tree, frame, framed);
    var at = tree.cornerOf(index).scrolled(frame.scrolledBy(tree, index));
    const size = tree.sizeOf(index);
    const above, const below = tree.captionsOf(index);
    // (A turned box is as large as it is said to be where its own lines run.)
    if (tree.get(index).html_role == .turned) {
        const turn = tree.turnOf(index);
        at = at.into(turn, turn.size(size));
    }
    // (One of several columns may be all that is left of a table, less high than its captions are.)
    return at.rect(.{ .y = above, .width = size.width, .height = @max(0, size.height - above - below) });
}
