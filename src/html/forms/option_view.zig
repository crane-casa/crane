//! What a list box shows of its options: which row is where, how many of them there are to be seen, and that the one that was chosen is among them (HTML
//! 15.5.16, which leaves the box to the browser; GitHub #1403, #1692).
//!
//! A box shows the option that a key has come to at once (`show`). An option that the page has chosen - by its text, by a script, by a reset of the form - it
//! shows by the time that anybody asks where something is, or hears of a scroll (`chosen`, `settle`; caret_view.zig does the same with a caret): most pages
//! never ask. The browsers do it in a task of its own (Chrome), or with the next layout (Firefox, Safari).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const platform = @import("platform");
const associated = @import("../form_associated.zig");
const caret_view = @import("../caret_view.zig");
const field_caret = @import("../field_caret.zig");
const layout_reads = @import("../layout_reads.zig");
const pointer_point = @import("../pointer_point.zig");
const scrolling = @import("../scrolling.zig");
const select_picker = @import("select_picker.zig");

const Instance = runtime.Instance;
const Link = dom.same_object.Link;

const has_layout = platform.capabilities.layout != .unsupported;

/// Bring `option` into what `select`, a list box, shows of its rows: to the nearest edge, and nothing around the box moves, as in Chrome, Firefox and
/// Safari. An option without a box is nowhere to bring it from.
pub fn show(select: *Instance, option: *Instance) void {
    // (An option is a row of the select's own box, and that is the nearest around it.)
    // What the page has chosen is of no interest any more.
    if (existing(select)) |unseen| _ = unseen.lists.swapRemove(select);
    _ = scrolling.reveal(option, .{ .x = .nearest, .y = .nearest, .nearest_only = true });
}

/// How many rows `select`, a list box, shows: as many whole ones as have room in it, whatever has made it so high (Firefox). Where nothing is laid out as many
/// as it asks for: its display size (HTML 4.10.7), or 4 where the element does not say it and has many choices. (Chrome and Safari have that one always.)
pub fn rowsShown(select: *Instance) u32 {
    if (layout_reads.boxSize(select)) |box| {
        var list = dom.option_list.Options.of(dom.instance_bridge.getNodeBase(select).?);
        while (list.next()) |option| {
            const row = layout_reads.boxSize(option.instance()) orelse continue;
            if (row.offset.height > 0) return @intFromFloat(std.math.clamp(@floor(box.client.height / row.offset.height + 0.01), 1, 1e6));
        }
    }
    const size = interfaces.HTMLSelectElement.get_size(select) catch 0;
    return if (size > 0) size else 4;
}

/// Which of `options`, those of a list box, has its row at the height of `point` of the page, however far that is beside it, and whatever shows of the row: the
/// last one where the point is below all of them, the first above. Null between two, where a group has its label, and where none has a box.
pub fn rowAt(options: []const *Instance, point: pointer_point.Point) ?usize {
    var first: usize = 0;
    var last = options.len;
    while (first < last) {
        const middle = first + (last - first) / 2;
        // (A hidden one has no place.)
        var at = middle;
        const side = while (at < last) : (at += 1) {
            if (sideOf(options[at], point)) |side| break side;
        } else {
            last = middle;
            continue;
        };
        switch (side) {
            .in => return at,
            .above => last = middle,
            .below => first = at + 1,
        }
    }
    const before = while (first != 0) {
        first -= 1;
        if (sideOf(options[first], point) != null) break first;
    } else null;
    const after = for (options[last..], last..) |option, i| (if (sideOf(option, point) != null) break i) else null;
    return if (before == null or after == null) before orelse after else null;
}

/// Whether `point` of the page is at the height of the box of `select`, or that has none.
pub fn isBeside(select: *Instance, point: pointer_point.Point) bool {
    return (sideOf(select, point) orelse return true) == .in;
}

/// Where `point` of the page is of the box of `option`, a row, or of the whole select. Null where that has none.
fn sideOf(option: *Instance, point: pointer_point.Point) ?enum { above, in, below } {
    const size = layout_reads.boxSize(option) orelse return null;
    const at = pointer_point.fromPage(documentOf(option) orelse return null, point);
    const inside = layout_reads.mapRect(option, .{ .x = at.x, .y = at.y }, .into) orelse return null;
    return if (inside.y < 0) .above else if (inside.y >= size.offset.height) .below else .in;
}

fn documentOf(node: *Instance) ?*Instance {
    return interfaces.Node.get_ownerDocument(node) catch null;
}

/// The list boxes of a Browser in which the page has chosen an option since anybody asked where things are (runtime.BrowserScope).
const Unseen = struct {
    allocator: std.mem.Allocator,
    lists: std.AutoArrayHashMapUnmanaged(*Instance, Noted) = .empty,

    const Noted = struct { list: Link, at_the_start: bool };

    pub fn init(allocator: std.mem.Allocator) Unseen {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Unseen) void {
        self.lists.deinit(self.allocator);
    }

    /// Those that are gone make room.
    fn prune(self: *Unseen) void {
        var i = self.lists.count();
        while (i != 0) {
            i -= 1;
            if (!self.lists.values()[i].list.isLive()) self.lists.swapRemoveAt(i);
        }
    }
};

fn existing(node: *Instance) ?*Unseen {
    const unseen = runtime.BrowserScope.ofInstance(node).existing(Unseen) orelse return null;
    return if (unseen.lists.count() != 0) unseen else null;
}

/// The page has chosen an option of `select`: a list box shows the first that is chosen, before anybody is told where it is. With `.at_the_start` only one that
/// nobody has scrolled: an option that comes to those of many choices, or a select that becomes a list box, takes nobody's place from him.
///
/// All three browsers do so for `selectedIndex` and `value`, whatever was chosen before, and for an option that becomes the chosen one of a list with one
/// choice. In a list of many Chrome 160 and WebKit 27.2 show the first that is chosen after `selected = true`, and Firefox 162 the one that it was said of;
/// after a reset of the form Firefox alone shows what is chosen then.
pub fn chosen(select: *Instance, how: enum { always, at_the_start }) void {
    if (!has_layout or !select_picker.isListbox(select)) return;
    const unseen = runtime.BrowserScope.ofInstance(select).of(Unseen) catch return;
    if (unseen.lists.count() == unseen.lists.capacity()) unseen.prune();
    // Out of memory: the box stays as it is.
    const noted = unseen.lists.getOrPut(unseen.allocator, select) catch return;
    const again = noted.found_existing and noted.value_ptr.list.isLive();
    noted.value_ptr.* = .{ .list = .to(select), .at_the_start = how == .at_the_start and (!again or noted.value_ptr.at_the_start) };
    awaits(select);
}

/// `select` has come to a tree, with options that may be chosen already.
pub fn came(select: *Instance) void {
    if (!has_layout) return;
    const unseen = existing(select) orelse return;
    if (unseen.lists.contains(select)) awaits(select);
}

fn awaits(select: *Instance) void {
    const document = caret_view.shownIn(select) orelse return;
    caret_view.leaveWord(document);
    if (hears(select)) dom.update_the_rendering.requestFrame(document);
}

/// Whether somebody hears that `select` has scrolled.
fn hears(select: *Instance) bool {
    const types = dom.event_listener_types;
    return field_caret.isHeard(select, types.known("scroll")) or field_caret.isHeard(select, types.known("scrollend"));
}

/// Whether somebody hears of a list box in `document` that has yet to scroll.
pub fn isHeardIn(document: *Instance) bool {
    const unseen = existing(document) orelse return false;
    return for (unseen.lists.values()) |noted| {
        if (noted.list.isLive() and caret_view.isShownIn(noted.list.instance, document) and hears(noted.list.instance)) break true;
    } else false;
}

/// Somebody asks where something in `document` is, or in a page in it (caret_view.zig `settle`). A box that is not rendered then will not show its choice
/// when it is, as in the three browsers.
pub fn settle(document: *Instance) void {
    const unseen = existing(document) orelse return;
    var left = unseen.lists.count();
    while (true) {
        // (A page in this one settles by itself while one of its boxes is asked for.)
        left = @min(left, unseen.lists.count());
        if (left == 0) return;
        left -= 1;
        const noted = unseen.lists.values()[left];
        const is_live = noted.list.isLive();
        if (is_live and !caret_view.isShownIn(noted.list.instance, document)) continue;
        unseen.lists.swapRemoveAt(left);
        if (is_live) showChosen(noted.list.instance, noted.at_the_start);
    }
}

fn showChosen(select: *Instance, at_the_start: bool) void {
    if (!select_picker.isListbox(select)) return;
    var list = dom.option_list.Options.of(dom.instance_bridge.getNodeBase(select) orelse return);
    const option = while (list.next()) |option| {
        if (interfaces.HTMLOptionElement.direct_selected(option)) break option.instance();
    } else return;
    if (at_the_start and !std.meta.eql(layout_reads.scrollPosition(select), .{})) return;
    show(select, option);
}
