//! The figures of a font that CSS's units are made of (CSS Values 4 6.1.1): how high its small letters are (ex) and its capitals (cap), and how
//! wide its "0" is (ch), in ems. GitHub #1207.
//!
//! The font is the first available one of the element's list (CSS Fonts 4 5.1): the first family that is there, one that the page has loaded
//! (font_loading.zig) or one that the layout measures a text with (platform.textMetrics), so that a box of 80ch holds 80 letters of a font of
//! one width. A length in one of the units asks, and font-size-adjust's from-font; no other value does, and a page without any pays nothing.
//!
//! What the browsers do: Blink asks the first font of the style's fallback list for its SimpleFontData when a length is converted
//! (CSSToLengthConversionData::FontSizes), and has a bit on each style that did, by which a font that loads finds them
//! (ComputedStyle::HasFontRelativeUnits, StyleEngine::InvalidateStyleAndLayoutForFontUpdates); Gecko goes over the styles of the document
//! where any used a font's figures (nsPresContext::UserFontSetUpdated, UsesFontMetricDependentFontUnits), as is done here.

const std = @import("std");
const css = @import("css");
const platform = @import("platform");
const runtime = @import("runtime");
const engine_mod = @import("engine.zig");
const font_loading = @import("font_loading.zig");
const hooks = @import("hooks.zig");
const invalidation = @import("invalidation.zig");
const instance_bridge = @import("../instance_bridge.zig");

const Instance = runtime.Instance;
const Metric = css.font_size_adjust.Metric;
const View = css.font_request.View;

/// Those of one font, each null where nobody can say it.
const Figures = std.EnumArray(Metric, ?f64);

/// What was read for a font. `by_size`: another font size has others, as a font has whose letters are drawn for theirs; they are kept by the size then, and what is kept without
/// it says so alone.
const Read = struct { figures: Figures, by_size: bool = false };

/// How far a line of a font goes above the baseline and below it, and what stands between two of them, in ems.
const Line = struct { ascent: f64, descent: f64, gap: f64 };

/// What was asked for in a document, by the font (`keyOf`), until its fonts are others.
pub const Known = struct {
    fonts: std.AutoHashMapUnmanaged(u64, Read) = .empty,
    lines: std.AutoHashMapUnmanaged(u64, ?Line) = .empty,
    /// `reach`. (By a pointer: a set of fonts has tests of its own, which make no style and are linked without a JavaScript engine.)
    reaches: *const fn (engine: *engine_mod.StyleEngine, document: *Instance) void,

    pub fn deinit(self: *Known, allocator: std.mem.Allocator) void {
        self.fonts.deinit(allocator);
        self.lines.deinit(allocator);
    }
};

/// The figure `metric` of the first available font of `font`, in `document`, whose style engine is `engine`: a part of the font size, whatever size
/// `font-size-adjust` has the font set in.
pub fn of(engine: *engine_mod.StyleEngine, document: *Instance, font: View, metric: Metric) ?f64 {
    const figures = figuresIn(engine, document, font);
    const figure = figures.get(metric) orelse return null;
    // CSS Fonts 5 3.4: "u = ( m / m′ ) s".
    // (Of one that is no length but a part of another font size nothing is adjusted.)
    const adjust = (if (metric == .script_scale or metric == .script_script_scale) null else font.adjust) orelse return figure;
    const own = figures.get(adjust.metric) orelse return figure;
    return if (own > 0) figure * adjust.to / own else figure;
}

fn figuresIn(engine: *engine_mod.StyleEngine, document: *Instance, font: View) Figures {
    const known = engine.fontFigures() orelse return read(document, font).figures;
    const key = keyOf(font);
    const sized = std.hash.Wyhash.hash(key, std.mem.asBytes(&font.size_px));
    if (known.fonts.get(key)) |kept| {
        if (!kept.by_size) return kept.figures;
        if (known.fonts.get(sized)) |own| return own.figures;
    }
    const found = read(document, font);
    // (A page has a few fonts. One that makes them without end keeps none of the old.)
    if (known.fonts.count() >= 256) known.fonts.clearRetainingCapacity();
    // Without room it is read again.
    known.fonts.put(engine.allocator, key, found) catch {};
    if (found.by_size) known.fonts.put(engine.allocator, sized, found) catch {};
    return found.figures;
}

/// How high a line is where `line-height` is `normal`, of the first available font of `font`, `size` px large: what `lh` is then (GitHub #1405).
///
/// It is the layout's own (platform/kit/html_layout/text_metrics.zig `normalLineHeight`: each part in whole px, as in Blink), so that a box of 3lh is as
/// high as three lines, which is what the unit is there for: of a font that the page has loaded, too (layout_fonts.zig, GitHub #514).
pub fn lineOf(engine: *engine_mod.StyleEngine, document: *Instance, font: View, size: f64) ?f64 {
    const known = engine.fontFigures();
    const key = keyOf(font);
    const kept = if (known) |own| own.lines.get(key) else null;
    const line = (kept orelse read: {
        const found = readLine(document, font);
        if (known) |own| {
            if (own.lines.count() >= 256) own.lines.clearRetainingCapacity();
            own.lines.put(engine.allocator, key, found) catch {};
        }
        break :read found;
    }) orelse return null;
    return @round(line.ascent * size) + @round(line.descent * size) + @round(line.gap * size);
}

fn readLine(document: *Instance, font: View) ?Line {
    const set = setOf(document);
    const request = requestOf(font);
    const metrics = for (font.families) |family| switch (family) {
        .named => |named| {
            if (set) |fonts| switch (fonts.figuresOf(named.name, request, font, .space) catch .undeclared) {
                .font => |loaded| return .{ .ascent = loaded.line.ascent, .descent = loaded.line.descent, .gap = loaded.line.line_gap },
                .absent => continue,
                .undeclared => {},
            };
            if (hooks.textMetrics(document, named.name, .none, font)) |metrics| break metrics;
        },
        .generic => |generic| if (hooks.textMetrics(document, "", layoutGeneric(generic), font)) |metrics| break metrics,
    } else hooks.textMetrics(document, "", .none, font);
    const own = metrics orelse return null;
    const em: f64 = @floatFromInt(own.units_per_em);
    if (em == 0) return null;
    return .{ .ascent = own.ascent / em, .descent = own.descent / em, .gap = own.line_gap / em };
}

/// Whether a style of `document` ever asked.
pub fn areKept(document: *Instance) bool {
    return (hooks.engineOf(document) orelse return false).fontFiguresKept() != null;
}

/// Another font is there, or one has gone or describes itself otherwise: each style that has a length made of a font's figures is stale.
pub fn moved(document: *Instance) void {
    const engine = hooks.engineOf(document) orelse return;
    // No style ever asked.
    const known = engine.fontFiguresKept() orelse return;
    known.fonts.clearRetainingCapacity();
    known.lines.clearRetainingCapacity();
    known.reaches(engine, document);
}

/// The styles of `document` that have such a length are stale. (No change of the tree says so: a read that was proven before asks again, and an
/// update is due.)
pub fn reach(engine: *engine_mod.StyleEngine, document: *Instance) void {
    if (invalidation.fontFiguresMoved(instance_bridge.getNodeBase(document) orelse return)) engine.stateChangeHandled(document);
}

fn keyOf(font: View) u64 {
    var hasher: std.hash.Wyhash = .init(0);
    for (font.families) |family| switch (family) {
        .named => |named| {
            hasher.update(named.name);
            hasher.update("\x00");
        },
        .generic => |generic| hasher.update(&.{ 1, @backingInt(generic) }),
    };
    std.hash.autoHash(&hasher, @as(u32, @bitCast(font.weight)));
    std.hash.autoHash(&hasher, @as(u32, @bitCast(font.stretch_pct)));
    switch (font.style) {
        .normal => hasher.update("n"),
        .italic => hasher.update("i"),
        .oblique => |angle| std.hash.autoHash(&hasher, @as(u32, @bitCast(angle))),
    }
    // (Where the axes of a variable font stand.)
    hasher.update(&.{@intFromBool(font.takes_size)});
    if (font.settings) |settings| for (settings.entries) |entry| {
        hasher.update(&entry.tag);
        if (entry.value == .number) hasher.update(std.mem.asBytes(&entry.value.number));
    };
    return hasher.final();
}

fn setOf(document: *Instance) ?*font_loading.Set {
    const engine = hooks.engineOf(document) orelse return null;
    return (engine.resourceState() orelse return null).fontSet();
}

fn requestOf(font: View) font_loading.MatchRequest {
    var request: font_loading.MatchRequest = .{ .weight = font.weight, .width = font.stretch_pct };
    switch (font.style) {
        .normal => {},
        .italic => request.style = .italic,
        .oblique => |angle| {
            request.style = .oblique;
            request.angle = angle;
        },
    }
    return request;
}

/// CSS Fonts 4 5.1, "first available font": "the first font that would be matched for the U+0020 (space) character"; and for `ch` the one that has the "0": "the used advance measure of the '0'
/// (ZERO, U+0030) glyph found in the font used to render it" (CSS Values 4 6.1.1), which is another where a face of the page's leaves it out of its `unicode-range`.
fn read(document: *Instance, font: View) Read {
    const set = setOf(document);
    var found = readBy(document, font, set, .space);
    if (set != null) {
        const others = readBy(document, font, set, .zero);
        for ([_]Metric{ .ch_width, .ch_height }) |which| found.figures.set(which, others.figures.get(which));
        found.by_size = others.by_size;
    }
    return found;
}

fn readBy(document: *Instance, font: View, set: ?*font_loading.Set, letter: anytype) Read {
    const request = requestOf(font);
    for (font.families) |family| switch (family) {
        .named => |named| {
            // (Without memory for the search the page's own font is not there.)
            if (set) |fonts| switch (fonts.figuresOf(named.name, request, font, letter) catch .undeclared) {
                .font => |loaded| {
                    var figures = figuresOf(loaded.metrics, loaded.line.scale);
                    // (A variable font says how wide its "0" is as it is drawn itself, and its style may ask for a bold one.)
                    if (loaded.zero) |ems| figures.set(.ch_width, loaded.line.scale * ems);
                    return .{ .figures = figures, .by_size = loaded.by_size };
                },
                // (It hides an installed one of its name, 5.1.)
                .absent => continue,
                .undeclared => {},
            };
            if (hooks.textMetrics(document, named.name, .none, font)) |metrics| return .{ .figures = figuresOf(metrics, 1) };
        },
        // One that there is no font for "must be treated as not matching anything" (CSS Fonts 4 2.1.3).
        .generic => |generic| if (hooks.textMetrics(document, "", layoutGeneric(generic), font)) |metrics| return .{ .figures = figuresOf(metrics, 1) },
    };
    return .{ .figures = if (hooks.textMetrics(document, "", .none, font)) |metrics| figuresOf(metrics, 1) else .initFill(null) };
}

/// CSS Values 4 6.1.1's own for a figure that a font has not: half an em, the ascent, the em. `scale`: how large the font is drawn (CSS Fonts 5
/// 4.2, size-adjust).
fn figuresOf(metrics: platform.FontMetrics, scale: f64) Figures {
    const em = metrics.units_per_em;
    var figures: Figures = .initFill(null);
    figures.set(.ex_height, scale * (metrics.x_height.ratio(em) orelse 0.5));
    figures.set(.cap_height, scale * (metrics.cap_height.ratio(em) orelse @as(f64, metrics.ascent) / @as(f64, @floatFromInt(em))));
    figures.set(.ch_width, scale * (metrics.zero_advance.ratio(em) orelse 0.5));
    figures.set(.ic_width, scale * (metrics.ideographic_advance.ratio(em) orelse 1));
    figures.set(.ch_height, scale * (metrics.zero_vertical_advance.ratio(em) orelse 1));
    figures.set(.script_scale, metrics.script_scale);
    figures.set(.script_script_scale, metrics.script_script_scale);
    figures.set(.ic_height, scale * (metrics.ideographic_vertical_advance.ratio(em) orelse 1));
    return figures;
}

pub fn layoutGeneric(generic: css.font_request.Generic) platform.LayoutGenericFamily {
    return switch (generic) {
        inline else => |known| @field(platform.LayoutGenericFamily, @tagName(known)),
    };
}
