//! What a scroll progress timeline and a view progress timeline are made of (Scroll-driven Animations 1, 2.2 and 3.3).
//!
//! Nothing reads yet how far a box is scrolled for them, so both are inactive: their current time is null (AnimationTimeline's), and an animation that has one waits
//! (GitHub #277).

const std = @import("std");
const css = @import("css");
const enums = @import("enums");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const containing_block = @import("containing_block.zig");
const dictionary_event = @import("dictionary_event.zig");
const style_engine = @import("style/engine.zig");
const typedefs = @import("typedefs");

const Instance = runtime.Instance;
const properties = css.properties;

/// What a ScrollTimeline's own attributes return. A ViewTimeline, which is one too, has the axis there, and finds its source when it is asked (`sourceOf`).
pub const Scroll = struct { source: ?*Instance, axis: enums.ScrollAxis };
pub const ScrollState = dictionary_event.DictionaryObject(interfaces.ScrollTimeline, Scroll);

/// 3.3.2, `source`: "the nearest ancestor of the subject whose principal box establishes a scroll container in the specified axis". Null for a subject without a box.
/// The box that is asked is the one that contains the other's, as in Chrome 159: an absolutely positioned subject passes a scroll container that it does not move with.
pub fn sourceOf(subject: *Instance, axis: enums.ScrollAxis) !?*Instance {
    if (!style_engine.generatesPrincipalBox(subject)) return null;
    const document = (try interfaces.Node.get_ownerDocument(subject)) orelse return null;
    const scrolling = try interfaces.Document.get_scrollingElement(document);
    const root = try interfaces.Document.get_documentElement(document);
    var at = subject;
    while (true) switch (containing_block.containerOf(at)) {
        // The page itself scrolls.
        .viewport, .initial => return scrolling,
        .element => |ancestor| {
            // (The root's overflow is the viewport's, and so is that of a body which gives the page its own.)
            if (ancestor == root) return scrolling;
            if (ancestor != scrolling and try scrolls(ancestor, axis)) return ancestor;
            at = ancestor;
        },
    };
}

/// CSS Overflow 3 3.1: a box whose overflow is neither `visible` nor `clip` is a scroll container, by script if not by its user.
fn scrolls(element: *Instance, axis: enums.ScrollAxis) !bool {
    const held = (try style_engine.computedStyle(element, null)) orelse return false;
    defer held.release();
    const upright = held.style.keyword(.writing_mode) == .horizontal_tb;
    const horizontal = switch (axis) {
        ._x_ => true,
        ._y_ => false,
        ._inline_ => upright,
        ._block_ => !upright,
    };
    return switch (if (horizontal) held.style.keyword(.overflow_x) else held.style.keyword(.overflow_y)) {
        .visible, .clip => false,
        else => true,
    };
}

/// 3.3.2 step 4: whether `inset` is one or two of `auto` and a length or a percentage.
pub fn isInset(allocator: std.mem.Allocator, inset: typedefs.DOMStringOrSequenceOfCSSNumericValueOrCSSKeywordValue) !bool {
    switch (inset) {
        .domstring => |text| return isInsetText(allocator, text.asSlice()),
        .cssnumeric_value_or_csskeyword_value_sequence => |values| {
            if (values.len == 0 or values.len > 2) return false;
            for (values) |value| switch (value) {
                .csskeyword_value => |keyword| {
                    const word = try interfaces.CSSKeywordValue.get_value(keyword);
                    defer keyword.ctx.allocator.free(word);
                    if (!std.ascii.eqlIgnoreCase(word, "auto")) return false;
                },
                .cssnumeric_value => |number| {
                    const kind = try interfaces.CSSNumericValue.call_type(number);
                    const lengths = (kind.length orelse 0) + (kind.percent orelse 0);
                    if (lengths != 1 or (kind.angle orelse 0) != 0 or (kind.time orelse 0) != 0 or (kind.frequency orelse 0) != 0 or (kind.resolution orelse 0) != 0 or (kind.flex orelse 0) != 0) return false;
                },
            };
            return true;
        },
    }
}

/// 3.4.3, "[ auto | <length-percentage> ]{1,2}".
fn isInsetText(allocator: std.mem.Allocator, text: []const u8) !bool {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    const options: properties.ParseOptions = .{ .allocator = arena.allocator() };
    var stream: properties.Stream = .init(text);
    for (0..2) |_| {
        if (properties.takeKeyword(&stream, &.{.auto}) == null and (try properties.lengthPercentage(options, &stream, .{ .negative = true, .quirky = false })) == null) return false;
        if (stream.atEnd()) return true;
    }
    return false;
}

test "a view progress timeline's inset is one or two of auto and a length" {
    const allocator = std.testing.allocator;
    for ([_][]const u8{ "auto", "10px", " 10px  20% ", "AUTO 5px", "1em", "-5px", "calc(1px + 1%)", "0" }) |text| try std.testing.expect(try isInsetText(allocator, text));
    for ([_][]const u8{ "", "none", "10px 10px 10px", "10", "10deg", "inherit", "10px, 5px", "calc(1deg)" }) |text| try std.testing.expect(!try isInsetText(allocator, text));
}
