//! measureText() of a 2D context (HTML 4.12.5.1.5, "text preparation algorithm", and 4.12.5.1.12; GitHub #1442): how far a text goes in the context's font,
//! what its letters cover, and where the lines are that a text may be set on. The renderer says the first two (platform.textInk), the one that lays out the text
//! of a page: a text is as wide here as in a box. With no renderer every figure is 0, as a box has no size then.
//!
//! The browsers agree on the width, on the font's own box and on the letters', but have the em box and the baselines of a font each in a way of its own, where
//! the font says nothing of them (Chrome 160 and Firefox 162, an "X" in Arial at 100 px):
//!
//! | | Chrome | Firefox | here |
//! |---|---|---|---|
//! | the top of the em box over the alphabetic baseline | 77.6, the typographic ascent of the font | 80.5, its ascent | 81.0, its ascent |
//! | the hanging baseline | 72.8, 0.8 of the ascent | 60 | 60 |
//! | the ideographic one | -21, the descent | -22, the descent | -21, the descent |
//!
//! Here they are what CSS Inline 3 says, which HTML takes these terms from: "the ascent and descent are both proportionally augmented or reduced to add up to
//! exactly 1em" (A.1), "hanging baseline: .6em" and the descent for the ideographic one (A.2). Firefox has the same, and rounds the descent up.

const std = @import("std");
const dom = @import("dom");
const form_associated = @import("form_associated.zig");
const interfaces = @import("interfaces");
const platform = @import("platform");
const platform_state = @import("platform_state.zig");
const runtime = @import("runtime");

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const Context2D = dom.canvas_2d.Context2D;

/// The attributes of a TextMetrics.
pub const Metrics = struct {
    /// Kept by value in TextMetrics's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    width: f64 = 0,
    actualBoundingBoxLeft: f64 = 0,
    actualBoundingBoxRight: f64 = 0,
    fontBoundingBoxAscent: f64 = 0,
    fontBoundingBoxDescent: f64 = 0,
    actualBoundingBoxAscent: f64 = 0,
    actualBoundingBoxDescent: f64 = 0,
    emHeightAscent: f64 = 0,
    emHeightDescent: f64 = 0,
    hangingBaseline: f64 = 0,
    alphabeticBaseline: f64 = 0,
    ideographicBaseline: f64 = 0,

    /// runtime.VTable.ends_plainly: its numbers alone.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(Metrics, &.{ "width", "actualBoundingBoxLeft", "actualBoundingBoxRight", "fontBoundingBoxAscent", "fontBoundingBoxDescent", "actualBoundingBoxAscent", "actualBoundingBoxDescent", "emHeightAscent", "emHeightDescent", "hangingBaseline", "alphabeticBaseline", "ideographicBaseline" });
        }
        return true;
    }
};
pub const Own = runtime.OwnState(interfaces.TextMetrics.State, Metrics);

/// The measureText(text) method steps of `context`, whose state is `state`: a new TextMetrics.
pub fn measureText(context: *Instance, state: *Context2D, text: []const u8) !*Instance {
    const figures = try measure(context, state, text);
    const metrics = try interfaces.TextMetrics.init(context.ctx.allocator, context.ctx);
    if (Own.get(metrics)) |own| own.* = figures;
    return metrics;
}

fn measure(context: *Instance, state: *Context2D, text: []const u8) !Metrics {
    if (platform.capabilities.layout == .unsupported) {
        return .{};
    } else {
        const browser = platform_state.of(context.ctx) orelse return .{};
        const allocator = context.ctx.allocator;
        // 2.
        const shown = try withSpaces(allocator, text);
        defer if (shown.ptr != text.ptr) allocator.free(shown);
        // 3 and 8. (4-6: no language has figures of its own here.)
        const style = try dom.canvas_2d.textStyle(state, documentOf(context));
        const measured = platform.textInk(browser, style, shown) orelse return .{};
        // 10. "The anchor point": how far it is from where the text begins, and how high over the alphabetic baseline.
        const x: f64 = switch (state.drawing.text_align) {
            ._left_ => 0,
            ._right_ => measured.width,
            ._center_ => measured.width / 2,
            ._start_ => if (isRightToLeft(context, state)) measured.width else 0,
            ._end_ => if (isRightToLeft(context, state)) 0 else measured.width,
        };
        const em_descent = style.font_size - measured.em_ascent;
        const hanging = 0.6 * style.font_size;
        const y: f64 = switch (state.drawing.text_baseline) {
            ._alphabetic_ => 0,
            ._top_ => measured.em_ascent,
            ._hanging_ => hanging,
            ._middle_ => (measured.em_ascent - em_descent) / 2,
            ._ideographic_ => -measured.descent,
            ._bottom_ => -em_descent,
        };
        // 4.12.5.1.12: each figure is from the anchor point, and none of them is a zero of the other sign.
        const ink = measured.ink;
        return .{
            .width = measured.width,
            .actualBoundingBoxLeft = x - ink.x,
            .actualBoundingBoxRight = ink.x + ink.width - x,
            .fontBoundingBoxAscent = measured.ascent - y,
            .fontBoundingBoxDescent = measured.descent + y,
            .actualBoundingBoxAscent = 0 - ink.y - y,
            .actualBoundingBoxDescent = ink.y + ink.height + y,
            .emHeightAscent = measured.em_ascent - y,
            .emHeightDescent = em_descent + y,
            .hangingBaseline = hanging - y,
            .alphabeticBaseline = 0 - y,
            .ideographicBaseline = 0 - measured.descent - y,
        };
    }
}

/// The document whose fonts the text may have ("font style source object", 4.12.5.1.4): the canvas's, or that of the window which has an OffscreenCanvas.
fn documentOf(context: *Instance) ?*dom.NodeBase {
    const document = if (dom.canvas_2d.elementOf(context)) |canvas| (interfaces.Node.get_ownerDocument(canvas) catch null) else dom.animations.registry.documentOfRealm(context.ctx);
    return dom.instance_bridge.getNodeBase(document orelse return null);
}

/// "Replace all ASCII whitespace in text with U+0020 SPACE characters." `text` itself where there is none, else a copy.
///
/// So is a vertical tab, which is none of these and is as wide as a space in Chrome and in Firefox; and a null character, which web-platform-tests
/// (2d.text.measure.width.nullCharacter) and Chrome on macOS have no room for, is left out.
fn withSpaces(allocator: Allocator, text: []const u8) Allocator.Error![]const u8 {
    const first = for (text, 0..) |byte, i| {
        if (byte == 0 or std.ascii.isWhitespace(byte) and byte != ' ') break i;
    } else return text;
    var shown: std.ArrayList(u8) = try .initCapacity(allocator, text.len);
    errdefer shown.deinit(allocator);
    shown.appendSliceAssumeCapacity(text[0..first]);
    for (text[first..]) |byte| if (byte != 0) shown.appendAssumeCapacity(if (std.ascii.isWhitespace(byte)) ' ' else byte);
    return shown.toOwnedSlice(allocator);
}

/// 7. The direction of the text.
fn isRightToLeft(context: *Instance, state: *const Context2D) bool {
    switch (state.drawing.direction) {
        ._ltr_ => return false,
        ._rtl_ => return true,
        ._inherit_ => {},
    }
    const canvas = dom.canvas_2d.elementOf(context) orelse
        return dom.image_bitmaps.inheritedDirectionOf(interfaces.OffscreenCanvasRenderingContext2D.get_canvas(context) catch return false) == .rtl;
    // "If sourceObject is a canvas element, then let direction be sourceObject's directionality": what `dir` says. Chrome and Firefox take the computed
    // `direction`, which that sets and a style sheet may set too, and a text of the page around the canvas goes that way: so it is here, where the canvas has a
    // style (docs/deviations.md).
    if (dom.style.engine.computedStyle(canvas, null) catch null) |held| {
        defer held.release();
        return held.style.keyword(.direction) == .rtl;
    }
    return form_associated.directionality(canvas) == .rtl;
}

test "a text is copied only where it has white space of another kind, or a null character" {
    const allocator = std.testing.allocator;
    for ([_][]const u8{ "", "a b", "\u{a0}\u{3000}" }) |text| try std.testing.expectEqual(text.ptr, (try withSpaces(allocator, text)).ptr);
    for ([_][2][]const u8{ .{ "a\tb", "a b" }, .{ "\n\x0b\x0c\r", "    " }, .{ "a\x00b ", "ab " }, .{ "\x00", "" } }) |case| {
        const shown = try withSpaces(allocator, case[0]);
        defer allocator.free(shown);
        try std.testing.expectEqualStrings(case[1], shown);
    }
}
