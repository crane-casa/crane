//! The places between the letters of a page, where a caret stands, as the DOM counts them (platform
//! 6.9 textPlace; GitHub #1143, #514): the one that is nearest to a point, for a press on the page
//! (page_press.zig) and for caretPositionFromPoint().

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const form_associated = @import("form_associated.zig");
const layout_reads = @import("layout_reads.zig");

const Instance = runtime.Instance;

/// A boundary point (DOM 5.2).
pub const Position = struct { node: *Instance, offset: u32 };

pub const Nearest = struct {
    position: Position,
    /// The point is behind the last letter of its line.
    is_behind: bool = false,
};

/// The topmost element at (`x`, `y`) of `document`'s viewport; the root element where there is no
/// other, and null outside the viewport.
pub fn elementAt(document: *Instance, x: f64, y: f64) ?*Instance {
    const allocator = document.ctx.allocator;
    const hits = layout_reads.hitTest(document, x, y, allocator) catch return null;
    defer allocator.free(hits);
    return if (hits.len == 0) null else hits[0];
}

/// The place in what `element`, which has a box, shows that is nearest to (`x`, `y`) of its document's
/// viewport: in a text, or beside an image or a line break. Where it shows nothing of the kind it is before
/// the element's first child.
pub fn nearestIn(element: *Instance, x: f64, y: f64) ?Nearest {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
    const place = layout_reads.textPlace(element, .{ .kind = .point, .point = .{ .x = x, .y = y } }) orelse
        return .{ .position = .{ .node = element, .offset = 0 } };
    const node = dom.layout_source.nodeOf(document, place.node) orelse return null;
    if (dom.character_data.dataOf(node)) |data| return .{
        .position = .{ .node = node, .offset = form_associated.utf16Length(data[0..@min(place.offset, data.len)]) },
        .is_behind = place.offset == place.last and x > place.caret.x,
    };
    const base = dom.instance_bridge.getNodeBase(node) orelse return null;
    const parent = (base.parent_node orelse return null).registeredInstance() orelse return null;
    return .{ .position = .{ .node = parent, .offset = @as(u32, @intCast(base.index())) + @as(u32, @intCast(place.offset)) } };
}

/// CSSOM View 5, caretPositionFromPoint(): where the caret would stand at (`x`, `y`) of `document`'s
/// viewport. In a text entry widget that is the widget and how many code units of its text are before
/// it (step 4).
pub fn caretAt(document: *Instance, x: f64, y: f64) ?Position {
    const element = elementAt(document, x, y) orelse return null;
    if (@import("user_input.zig").isTextControl(element)) {
        const to = @import("field_caret.zig").nearestTo(element, x, y) orelse return null;
        return .{ .node = element, .offset = to.offset };
    }
    const found = (nearestIn(element, x, y) orelse return null).position;
    // Beside an element that no place can be in, an image or a video, it is one of its parent's; a canvas has it
    // before its first child (WPT css/cssom/caretPositionFromPoint-audioVideo.html, caretRangeFromPoint.tentative.html;
    // as in Chrome 160, while Firefox 162 names the element for each of them:
    // wpt-results/lanes/str652/richtext-evidence/replaced.txt).
    const base = dom.instance_bridge.getNodeBase(element) orelse return found;
    const parent = (base.parent_node orelse return found).registeredInstance();
    if (parent != found.node or holdsNoPlace(element)) return found;
    return .{ .node = element, .offset = 0 };
}

/// What is seen at (`x`, `y`) of `document`'s viewport and can be in a range: one letter of a text, or a picture that is a child of `node`. Null where there is neither.
pub const Seen = struct {
    /// The topmost element there.
    element: *Instance,
    node: *Instance,
    from: u32,
    to: u32,
};

pub fn seenAt(document: *Instance, x: f64, y: f64) ?Seen {
    const element = elementAt(document, x, y) orelse return null;
    const base = dom.instance_bridge.getNodeBase(element) orelse return null;
    if (dom.highlight_paint.isPicture(base)) {
        const parent = (base.parent_node orelse return null).registeredInstance() orelse return null;
        const index: u32 = @intCast(base.index());
        return .{ .element = element, .node = parent, .from = index, .to = index + 1 };
    }
    const place = layout_reads.textPlace(element, .{ .kind = .point, .point = .{ .x = x, .y = y } }) orelse return null;
    const text = dom.layout_source.nodeOf(document, place.node) orelse return null;
    const data = dom.character_data.dataOf(text) orelse return null;
    const at = @min(place.offset, data.len);
    // The place is between two letters, and the point in the one or the other: whichever that is, in a line that goes to the right, to the left or down.
    const before = letterBefore(data, at);
    for ([_][2]usize{ .{ at, letterBehind(data, at) }, .{ before, at } }) |letter| {
        if (letter[0] == letter[1]) continue;
        const allocator = document.ctx.allocator;
        const rects = layout_reads.textRects(text, letter[0], letter[1], allocator) catch return null;
        defer allocator.free(rects);
        for (rects) |rect| if (x >= rect.x and x < rect.x + rect.width and y >= rect.y and y < rect.y + rect.height)
            return .{ .element = element, .node = text, .from = form_associated.utf16Length(data[0..letter[0]]), .to = form_associated.utf16Length(data[0..letter[1]]) };
    }
    return null;
}

/// Where the code point behind `at` of `data`, in UTF-8, ends.
fn letterBehind(data: []const u8, at: usize) usize {
    if (at >= data.len) return at;
    var end = at + 1;
    while (end < data.len and data[end] & 0xC0 == 0x80) end += 1;
    return end;
}

/// And where the one before it begins.
fn letterBefore(data: []const u8, at: usize) usize {
    if (at == 0) return 0;
    var begin = at - 1;
    while (begin > 0 and data[begin] & 0xC0 == 0x80) begin -= 1;
    return begin;
}

/// CSSOM View 5, caretPositionFromPoint() step 5.3: a place in a shadow tree that is not one of `known`, or around one,
/// is that of its host.
pub fn seenFrom(position: Position, known: []const *Instance) Position {
    var at = position;
    while (dom.instance_bridge.getNodeBase(at.node)) |node| {
        const root = dom.retarget.rootOf(node);
        if (!dom.retarget.isShadowRoot(root)) return at;
        for (known) |shadow_root| {
            if (dom.pointer_states.isShadowIncludingInclusiveDescendant(dom.instance_bridge.getNodeBase(shadow_root) orelse continue, root)) return at;
        }
        const host = dom.retarget.hostOf(root) orelse return at;
        const parent = (host.parent_node orelse return at).registeredInstance() orelse return at;
        at = .{ .node = parent, .offset = @intCast(host.index()) };
    }
    return at;
}

/// An element that never has a child (HTML 13.1.2), or whose children are not shown.
fn holdsNoPlace(element: *Instance) bool {
    const names = dom.node_creation.elementNames(element) orelse return false;
    inline for (.{
        "area",  "base",   "br",    "col",    "embed",    "hr",     "img",   "input", "link", "meta", "source", "track", "wbr",
        "audio", "iframe", "meter", "object", "progress", "select", "video",
    }) |name| {
        if (std.mem.eql(u8, names.local_name, name)) return true;
    }
    return false;
}
