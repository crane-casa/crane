//! Where the caret of a page stands and how it looks (CSS UI 4 5.2): in a field or in an editing host that has the focus, while nothing is selected there.
//!
//! It is always there: "blinking" is a clock's, and two pictures of one page would differ. (Who wants none in a picture says `caret-color: transparent`, as test tools do.)

const std = @import("std");
const box_picture = @import("box_picture");
const css = @import("css");
const html = @import("html");
const platform = @import("platform");
const runtime = @import("runtime");
const bridge = @import("instance_bridge.zig");
const character_data = @import("character_data.zig");
const focused_area = @import("focused_area.zig");
const interfaces = @import("interfaces");
const layout_source = @import("layout_source.zig");
const selections = @import("selection.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const Instance = runtime.Instance;
const TextCaret = platform.TextCaret;

/// What is selected in `field`, in bytes of what the layout has of its text; null for nothing, and for a field without the focus, which shows it in no browser.
pub fn selectedIn(field: *Instance) ?[2]u32 {
    const document = (interfaces.Node.get_ownerDocument(field) catch return null) orelse return null;
    const designated = focused_area.get(document) orelse return null;
    if (designated.element != field or !designated.isLive()) return null;
    const marked = html.field_caret.marked(field) orelse return null;
    return if (marked.from == marked.to) null else .{ marked.from, marked.to };
}

/// False: `document` shows none.
pub fn of(source: *layout_source.Source, document: *Instance, out: *TextCaret) bool {
    if (!html.focus.hasFocus(document)) return false;
    const focused = if (focused_area.get(document)) |designated| (if (designated.isLive()) designated.element else null) else null;
    if (focused) |field| if (html.user_input.isMutableTextControl(field)) {
        const marked = html.field_caret.marked(field) orelse return false;
        if (marked.from != marked.to) return false;
        out.* = .{ .node = layout_source.idOf(field, .none), .offset = marked.caret, .until = marked.behind, .upstream = marked.upstream };
        return looks(source, field, out);
    };
    const caret = inPage(document) orelse return false;
    const base = bridge.getNodeBase(caret.position.node) orelse return false;
    out.* = .{ .upstream = caret.upstream };
    if (base.node_type == NodeBase.TEXT_NODE) return inText(source, base, caret.position.offset, out);
    // Between two children of an element: at the text beside it, or at what else is there.
    var before: ?*NodeBase = null;
    var behind = base.firstChild();
    for (0..caret.position.offset) |_| {
        const passed = behind orelse break;
        if (hasBox(source, passed)) before = passed;
        behind = passed.next_sibling;
    }
    while (behind) |one| : (behind = one.next_sibling) if (hasBox(source, one)) break;
    if (before) |one| if (one.node_type == NodeBase.TEXT_NODE) return inText(source, one, std.math.maxInt(u32), out);
    if (behind) |one| {
        if (one.node_type == NodeBase.TEXT_NODE) return inText(source, one, 0, out);
        return besideElement(source, base, one, .before, out);
    }
    return if (before) |one| besideElement(source, base, one, .behind, out) else besideElement(source, base, base, .inside, out);
}

fn besideElement(source: *layout_source.Source, around: *NodeBase, element: *NodeBase, where: TextCaret.Where, out: *TextCaret) bool {
    if (element.node_type != NodeBase.ELEMENT_NODE) return false;
    out.where = where;
    out.node = layout_source.idOf(element.instance(), .none);
    return looks(source, (if (around.node_type == NodeBase.ELEMENT_NODE) around else element).instance(), out);
}

/// Where the caret of the page itself is that `document` shows: in its editing host that has the focus, or anywhere where all of it is written in (`designMode`), which no element has the focus of.
fn inPage(document: *Instance) ?html.page_lines.Caret {
    const selection = (interfaces.Document.call_getSelection(document) catch return null) orelse return null;
    if (!(selections.endsOf(selection) orelse return null).isCollapsed()) return null;
    const caret = selections.caretOf(selection) orelse return null;
    const host = (html.execcommand.common.editingHostOf(caret.position.node) catch return null) orelse return null;
    if (focused_area.get(document)) |designated| return if (designated.element == host and designated.isLive()) caret else null;
    var mode = interfaces.Document.get_designMode(document) catch return null;
    defer mode.deinit(document.ctx.allocator);
    return if (std.mem.eql(u8, mode.asSlice(), "on")) caret else null;
}

/// Whether somebody writes in `element`: it has the focus, or the caret of its page is in it.
pub fn isWrittenIn(element: *Instance) bool {
    if (@import("focus_matching.zig").matchesFocus(element)) return true;
    const document = (interfaces.Node.get_ownerDocument(element) catch return false) orelse return false;
    if (focused_area.get(document) == null or !html.focus.hasFocus(document)) return false;
    const caret = inPage(document) orelse return false;
    return (bridge.getNodeBase(element) orelse return false).contains(bridge.getNodeBase(caret.position.node) orelse return false);
}

/// A text with something in it, or an element that is not left out.
fn hasBox(source: *layout_source.Source, node: *NodeBase) bool {
    if (node.node_type == NodeBase.TEXT_NODE) return character_data.Data.ofLeaf(node).getLength() != 0;
    if (node.node_type != NodeBase.ELEMENT_NODE) return false;
    const held = (source.readStyleOf(node.instance(), null) catch return false) orelse return false;
    defer held.release();
    return held.style.display().box != .none;
}

/// In `text`, before unit `at` of it, or at its end.
fn inText(source: *layout_source.Source, text: *NodeBase, at: u32, out: *TextCaret) bool {
    const element = source.elementAround(text.instance()) orelse return false;
    const data: character_data.Data = .ofLeaf(text);
    const length = data.getLength();
    // Behind the line break that ends it the next line begins, which is that of what comes then.
    if (at >= length and length != 0) if (text.next_sibling) |next| if (next.node_type == NodeBase.ELEMENT_NODE and nextLetter(text, length - 1, length) == length - 1 and keepsBreaks(source, element)) return besideElement(source, bridge.getNodeBase(element) orelse return false, next, .before, out);
    out.node = layout_source.idOf(text.instance(), .none);
    out.offset = @intCast(data.position(@min(at, length)).byte);
    out.until = if (at < length) @intCast(data.position(nextLetter(text, at, length)).byte) else out.offset;
    return looks(source, element, out);
}

fn keepsBreaks(source: *layout_source.Source, element: *Instance) bool {
    const held = (source.readStyleOf(element, null) catch return false) orelse return false;
    defer held.release();
    return held.style.keyword(.white_space_collapse) != .collapse;
}

/// Where the letter that begins at unit `at` ends; `at` for a line break, which nobody sees.
fn nextLetter(text: *NodeBase, at: u32, length: u32) u32 {
    var own = interfaces.CharacterData.call_substringData(text.instance(), at, @min(2, length - at)) catch return at;
    defer own.deinit(text.instance().ctx.allocator);
    const bytes = own.asSlice();
    if (bytes.len == 0 or bytes[0] == '\n') return at;
    return at + @as(u32, if (std.unicode.utf8ByteSequenceLength(bytes[0]) catch 1 == 4) 2 else 1);
}

/// The caret has the look that `element` says; false for one that nobody sees.
fn looks(source: *layout_source.Source, element: *Instance, out: *TextCaret) bool {
    const held = (source.readStyleOf(element, null) catch return false) orelse return false;
    defer held.release();
    const style = held.style;
    out.shape = switch (style.keyword(.caret_shape)) {
        .block => .block,
        .underscore => .underscore,
        else => .bar,
    };
    const value = style.get(.caret_color);
    const own = if (value == .caret_pair) value.caret_pair.first else value;
    if (own == .color) {
        out.color = box_picture.color.within(held.style.allocator, style, own.color) catch return false;
    } else {
        // 5.2.1: "User agents should use currentColor", and for a block "a UA-determined color other than currentColor": half of it, so that its letter is seen (Chrome 160).
        out.color = box_picture.color.used(style, .color);
        if (out.shape == .block) out.color.alpha *= 0.5;
    }
    return out.color.alpha > 0;
}
