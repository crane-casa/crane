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
//! (A font's own table of baselines, BASE, goes before all of this: Chrome reads it, and so it is here.)
//!
//! What the letters cover (the four `actualBoundingBox` figures) is told at once where the renderer knows it with the width. Where each letter has to be drawn for it - in a font of the page's own, in another script, set
//! from the right - that is done when a page first reads one of the four (GitHub #2728): a chart or a table measures every label for its width alone, and its letters take 28 times what that does. Until then the text is kept,
//! with the style that it was measured in, whose fonts are those that there were then.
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
    /// The four `actualBoundingBox` figures are to be found yet. OWNED.
    unread: ?*Unread = null,

    fn setInk(self: *Metrics, ink: *const platform.Rect, x: f64, y: f64) void {
        self.actualBoundingBoxLeft = x - ink.x;
        self.actualBoundingBoxRight = ink.x + ink.width - x;
        self.actualBoundingBoxAscent = 0 - ink.y - y;
        self.actualBoundingBoxDescent = ink.y + ink.height + y;
    }

    pub fn deinit(self: *Metrics) void {
        if (self.unread) |unread| unread.end();
        self.unread = null;
    }

    /// runtime.VTable.ends_plainly: its numbers, and a text that nobody asked more of (`letGo`).
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(Metrics, &.{ "width", "actualBoundingBoxLeft", "actualBoundingBoxRight", "fontBoundingBoxAscent", "fontBoundingBoxDescent", "actualBoundingBoxAscent", "actualBoundingBoxDescent", "emHeightAscent", "emHeightDescent", "hangingBaseline", "alphabeticBaseline", "ideographicBaseline", "unread" });
        }
        return true;
    }

    pub fn letGo(state: anytype) void {
        state._embedded.deinit();
    }
};

/// A text whose letters nobody has asked about yet: what `measure` would have looked at.
const Unread = struct {
    allocator: Allocator,
    /// Held.
    style: *dom.canvas_2d.TextStyle,
    /// The anchor point, from where the text begins and over the alphabetic baseline.
    x: f64,
    y: f64,
    /// As it is shown; it stands behind this.
    len: usize,

    /// A longer one is looked at when it is measured: a page can measure many before a collection tells that they are gone, and the engine counts none of this.
    const most = 1024;

    fn create(allocator: Allocator, style: *dom.canvas_2d.TextStyle, shown: []const u8, x: f64, y: f64) Allocator.Error!*Unread {
        const block = try allocator.alignedAlloc(u8, .of(Unread), @sizeOf(Unread) + shown.len);
        const self: *Unread = @ptrCast(block.ptr);
        self.* = .{ .allocator = allocator, .style = style.retain(), .x = x, .y = y, .len = shown.len };
        @memcpy(block[@sizeOf(Unread)..], shown);
        return self;
    }

    fn blockOf(self: *Unread) []align(@alignOf(Unread)) u8 {
        return @as([*]align(@alignOf(Unread)) u8, @ptrCast(self))[0 .. @sizeOf(Unread) + self.len];
    }

    fn end(self: *Unread) void {
        self.style.release();
        self.allocator.free(self.blockOf());
    }
};

pub const Own = runtime.OwnState(interfaces.TextMetrics.State, Metrics);

/// The figures of `metrics`, a TextMetrics, with what its letters cover.
pub fn withInk(metrics: *Instance) !*const Metrics {
    const own = Own.get(metrics) orelse return error.InvalidStateError;
    if (platform.capabilities.layout == .unsupported) return own;
    const unread = own.unread orelse return own;
    // (A page that is gone has the figures that came with the width.)
    if (platform_state.of(metrics.ctx)) |browser|
        if (try dom.canvas_drawing.inkOf(unread.allocator, browser, &unread.style.style, unread.blockOf()[@sizeOf(Unread)..])) |ink| own.setInk(&ink, unread.x, unread.y);
    own.deinit();
    return own;
}

/// The measureText(text) method steps of `context`, whose state is `state`: a new TextMetrics.
pub fn measureText(context: *Instance, state: *Context2D, text: []const u8) !*Instance {
    var figures = try measure(context, state, text);
    errdefer figures.deinit();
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
        // 3, 4, 7 and 8. (5 and 6 are of `lang` too: languageOf.)
        const is_turned = isRightToLeft(context, state);
        const fonts = fontsOf(context);
        const style = try dom.canvas_2d.textStyle(state, fonts, shown, languageOf(context, state, fonts), if (is_turned) .rtl else .ltr);
        const measured = platform.textInk(browser, style, shown) orelse return .{};
        // 10. "The anchor point": how far it is from where the text begins, and how high over the alphabetic baseline.
        const anchor = anchorOf(state, is_turned).of(style.font_size, &measured);
        const x = anchor.x;
        const y = anchor.y;
        const em_descent = style.font_size - measured.em_ascent;
        // 4.12.5.1.12: each figure is from the anchor point, and none of them is a zero of the other sign.
        var figures: Metrics = .{
            .width = measured.width,
            .fontBoundingBoxAscent = measured.ascent - y,
            .fontBoundingBoxDescent = measured.descent + y,
            .emHeightAscent = measured.em_ascent - y,
            .emHeightDescent = em_descent + y,
            .hangingBaseline = measured.hanging - y,
            .alphabeticBaseline = 0 - y,
            .ideographicBaseline = measured.ideographic - y,
        };
        var ink = measured.ink;
        if (style.fonts != null or is_turned or hasOther(shown)) {
            if (shown.len <= Unread.most) figures.unread = try Unread.create(allocator, state.text_style.?, shown, x, y) else ink = try dom.canvas_drawing.inkOf(allocator, browser, style, shown) orelse ink;
        }
        figures.setInk(&ink, x, y);
        return figures;
    }
}

/// Whether `text` may have letters that the built-in fonts have none for, or that do not stand in its own order: those from the Hebrew ones on.
fn hasOther(text: []const u8) bool {
    return for (text) |byte| {
        if (byte >= 0xD6) break true;
    } else false;
}

fn anchorOf(state: *const Context2D, is_turned: bool) dom.canvas_drawing.Anchor {
    return .{
        .across = switch (state.drawing.text_align) {
            ._left_ => .left,
            ._right_ => .right,
            ._center_ => .center,
            ._start_ => if (is_turned) .right else .left,
            ._end_ => if (is_turned) .left else .right,
        },
        .down = state.drawing.text_baseline,
    };
}

/// The fillText() and strokeText() method steps (4.12.5.1.12). The glyphs of the text, and where they go, are found when they are painted.
pub fn drawText(context: *Instance, state: *Context2D, kind: dom.canvas_2d.StyleKind, text: []const u8, x: f64, y: f64, max_width: ?f64) !void {
    // 1. If any of the arguments are infinite or NaN, then return.
    if (!std.math.isFinite(x) or !std.math.isFinite(y) or !std.math.isFinite(max_width orelse 0)) return;
    // 2. (The text preparation algorithm: "If maxWidth was provided but is less than or equal to zero [...], then return an empty array.")
    if (max_width) |most| if (most <= 0) return;
    if (platform.capabilities.layout == .unsupported) return;
    const browser = platform_state.of(context.ctx) orelse return;
    const allocator = context.ctx.allocator;
    const shown = try withSpaces(allocator, text);
    defer if (shown.ptr != text.ptr) allocator.free(shown);
    if (shown.len == 0) return;
    const is_turned = isRightToLeft(context, state);
    const fonts = fontsOf(context);
    _ = try dom.canvas_2d.textStyle(state, fonts, shown, languageOf(context, state, fonts), if (is_turned) .rtl else .ltr);
    // 3-4.
    return dom.canvas_2d.drawText(state, kind, .{ .browser = browser, .shown = shown, .x = x, .y = y, .max_width = max_width, .anchor = anchorOf(state, is_turned) });
}

/// The fonts that the text may have beside the installed ones ("font style source object", 4.12.5.1.4): of the canvas's document, or of the window or the worker
/// which has an OffscreenCanvas.
fn fontsOf(context: *Instance) ?dom.canvas_2d.Fonts {
    return .of(setOf(context) orelse return null);
}

fn setOf(context: *Instance) ?*dom.style.font_loading.Set {
    const document = if (dom.canvas_2d.elementOf(context)) |canvas| (interfaces.Node.get_ownerDocument(canvas) catch null) else dom.animations.registry.documentOfRealm(context.ctx);
    if (document) |its| {
        dom.style.engine.resource_loading.facesForRead(its);
        return dom.style.layout_fonts.setOf(dom.instance_bridge.getNodeBase(its) orelse return null);
    }
    const set = dom.document_internals.workerFontsOf(runtime.global_tasks.realmGlobal(context.ctx) orelse return null) catch return null;
    return dom.style.hooks.fontSetOf(set orelse return null);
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
/// Steps 4 to 6 (4.12.5.1.5): "the language of the text": what `lang` says, or with "inherit" the language of the canvas element, or what an OffscreenCanvas was made in. Empty where no font of `fonts` has
/// rules of their own for any: nobody else asks.
fn languageOf(context: *Instance, state: *const Context2D, fonts: ?dom.canvas_2d.Fonts) []const u8 {
    if (!(fonts orelse return "").set.knowsLanguages()) return "";
    if (state.drawing.lang) |own| return own;
    const canvas = dom.canvas_2d.elementOf(context) orelse
        return dom.image_bitmaps.inheritedLanguageOf(interfaces.OffscreenCanvasRenderingContext2D.get_canvas(context) catch return "");
    return dom.selector_matching.languageOf(dom.instance_bridge.getNodeBase(canvas) orelse return "");
}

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
    if (dom.style.engine.repeatedStyle(canvas) catch null) |held| {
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
