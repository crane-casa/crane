//! HTML 4.12.5.1 (CanvasRenderingContext2D) and 4.12.5.3.1
//! (OffscreenCanvasRenderingContext2D): the state a 2D rendering context
//! keeps - its output bitmap and the drawing state the context's mixins
//! read and write (the fill and stroke styles, the dash list) - and the
//! painting those mixins share. The two context interfaces include the same
//! mixins (CanvasFillStrokeStyles, CanvasPathDrawingStyles, CanvasRect,
//! CanvasImageData, CanvasDrawImage), and a mixin's members are implemented
//! once, in the mixin's impl: each context owns a `Context2D` and installs
//! the step that finds it (`stateOf`), so the mixins never name a context's
//! impl.
//!
//! The drawing state (4.12.5.1.3) is one value, `DrawingState`, which
//! save() pushes and restore() pops whole: it holds the current
//! transformation matrix and the clipping region too. The current default
//! path (4.12.5.1.13) is the context's, outside the drawing state.
//!
//! Drawing: what the context's members draw is kept as a list, and becomes
//! pixels when somebody asks for some (canvas_drawing.zig, `OutputBitmap`).
//! putImageData writes pixels at once: it is no drawing, "not affected by the
//! current transformation matrix, the current clipping region, global alpha,
//! shadows, or the current compositing operator" (4.12.5.1.16;
//! [ruling canvas1-5]). A drawImage is painted at once too.
//!
//! A fill or stroke style can be a CanvasGradient or a CanvasPattern, which
//! the getters must return as the very object they were given for as long
//! as a drawing state holds it - the current one or one save() pushed. The
//! context keeps each such object through a traced edge from its own
//! wrapper (engine.traceChildChecked), one slot per style and state depth
//! (`styleSlot`), as Blink's CanvasRenderingContext2DState traces its
//! CanvasStyle members.
//!
//! lint-impls: hook for CanvasRenderingContext2D, OffscreenCanvasRenderingContext2D

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const css = @import("css");
const enums = @import("enums");
const engine = @import("engine");
const invariant = @import("invariant");
const platform = @import("platform");
const image_sources = @import("image_sources.zig");
const canvas_colors = @import("canvas_colors.zig");
const canvas_path = @import("canvas_path.zig");
const canvas_drawing = @import("canvas_drawing.zig");
const same_object = @import("same_object.zig");
const style_engine = @import("style/engine.zig");
const fire_event = @import("fire_event.zig");
const layout_source = @import("layout_source.zig");
const font_loading = @import("style/font_loading.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const ComputedStyle = css.computed_style.ComputedStyle;
const node_holds = @import("node_holds.zig");
const update_the_rendering = @import("update_the_rendering.zig");

/// A CSS color as a 2D context keeps it: sRGB with 8-bit channels and 8-bit
/// alpha, as Chrome, Firefox and Safari keep a canvas color (their
/// serialization of it is 8-bit quantized: fillStyle = "rgba(0,0,0,0.3)"
/// reads back as alpha 0.3 = 77/255).
pub const Color = struct {
    r: u8,
    g: u8,
    b: u8,
    a: u8,
    /// Of a colour that is no legacy one its own numbers, in sRGB: one that is of a wider space has some below 0 or above 1.
    wide: ?[3]f32 = null,

    pub const black: Color = .{ .r = 0, .g = 0, .b = 0, .a = 255 };
    pub const transparent_black: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
};

/// A fill or stroke style (4.12.5.1.10): "either CSS colors,
/// CanvasPatterns, or CanvasGradients". The objects are kept alive by the
/// context's traced edges (`Context2D.setStyle`), never by the state alone.
pub const Style = union(enum) {
    color: Color,
    gradient: *runtime.Instance,
    pattern: *runtime.Instance,

    /// The CanvasGradient or CanvasPattern this style holds; null for a
    /// color.
    pub fn object(self: Style) ?*runtime.Instance {
        return switch (self) {
            .color => null,
            .gradient, .pattern => |held| held,
        };
    }
};

/// Which of the two styles.
pub const StyleKind = enum { fill, stroke };

/// A CanvasGradient's kind and geometry, as its factory was given them
/// (4.12.5.1.10): the line of a linear gradient, the two circles of a
/// radial one, the start angle and center of a conic one.
pub const Gradient = union(enum) {
    linear: struct { x0: f64, y0: f64, x1: f64, y1: f64 },
    radial: struct { x0: f64, y0: f64, r0: f64, x1: f64, y1: f64, r1: f64 },
    conic: struct { start_angle: f64, x: f64, y: f64 },
};

/// A gradient's color stop: its offset, in [0, 1], and its color.
pub const ColorStop = struct {
    offset: f64,
    color: Color,
};

/// What a CanvasGradient paints with. The stops are its own.
pub const GradientStyle = struct { geometry: Gradient, stops: []const ColorStop };

/// What a CanvasPattern paints with.
pub const Pattern = struct {
    /// The image as it was when the pattern was made. Null: there is nothing on it.
    image: ?*canvas_drawing.PatternImage,
    repetition: Repetition,
    /// "Initially, a pattern's transformation matrix must be the identity matrix."
    transform: canvas_path.Transform,
    /// False: marked as not origin-clean (createPattern step 7).
    origin_clean: bool,
};

/// addColorStop() step 4: "place a new stop on the gradient, at offset
/// offset ... If multiple stops are added at the same offset on a gradient,
/// then they must be placed in the order added": `stops` stays sorted by
/// offset, a new stop after every stop at an offset no greater than its.
pub fn placeStop(allocator: Allocator, stops: *std.ArrayList(ColorStop), stop: ColorStop) Allocator.Error!void {
    var index = stops.items.len;
    while (index > 0 and stops.items[index - 1].offset > stop.offset) index -= 1;
    try stops.insert(allocator, index, stop);
}

/// A CanvasPattern's repetition behavior (createPattern step 5's four
/// values).
pub const Repetition = enum { repeat, repeat_x, repeat_y, no_repeat };

/// createPattern() steps 4-5: the repetition behavior `text` names - the
/// empty string is "repeat" - or null for anything else (a SyntaxError):
/// "identical to" one of the four, so case-sensitive.
pub fn parseRepetition(text: []const u8) ?Repetition {
    if (text.len == 0) return .repeat;
    const names = [_]struct { []const u8, Repetition }{
        .{ "repeat", .repeat }, .{ "repeat-x", .repeat_x }, .{ "repeat-y", .repeat_y }, .{ "no-repeat", .no_repeat },
    };
    for (names) |entry| if (std.mem.eql(u8, text, entry[0])) return entry[1];
    return null;
}

/// getContext()'s step 1 - "If options is not an object, then set options
/// to null" (HTMLCanvasElement's and OffscreenCanvas's alike) - then the 2D
/// context creation algorithm's step 1 (and the offscreen one's): "Let
/// settings be the result of converting options to the dictionary type
/// CanvasRenderingContext2DSettings. (This can throw an exception.)" - in
/// `realm`, where what it throws is left pending (error.ExceptionPending). A
/// null options converts to every member's default.
pub fn convertSettings(realm: runtime.Context, options: runtime.JSValue, allocator: Allocator) (engine.Error || error{ExceptionPending})!Settings {
    if (engine.typeOf(realm, options) != .object) return .{};
    const settings = try engine.convertFromJS(dictionaries.CanvasRenderingContext2DSettings, realm, options, allocator);
    defer settings.release(allocator);
    return Settings.from(settings.value);
}

/// The same of an ImageBitmapRenderingContext (4.12.5.2, the creation algorithm's step 1), whose dictionary, ImageBitmapRenderingContextSettings, has `alpha` alone.
pub fn convertAlpha(realm: runtime.Context, options: runtime.JSValue, allocator: Allocator) (engine.Error || error{ExceptionPending})!bool {
    if (engine.typeOf(realm, options) != .object) return true;
    const settings = try engine.convertFromJS(dictionaries.ImageBitmapRenderingContextSettings, realm, options, allocator);
    defer settings.release(allocator);
    return settings.value.alpha orelse true;
}

/// The clipping region (4.12.5.1.13): "the largest infinite surface"
/// (null) intersected with the area of each path clip() was given, each
/// under its fill rule, implicitly closed. Kept as a chain, newest first,
/// shared by every drawing state that holds it (save() copies a reference,
/// not the paths). OWNED by its references.
pub const Clip = struct {
    allocator: Allocator,
    references: usize = 1,
    /// The region this one was intersected with; null for the whole
    /// surface.
    parent: ?*Clip,
    /// The path's commands as the clip steps got them: the intended path
    /// in the canvas's coordinate space (a Path2D transformed by the
    /// current transformation matrix).
    path: canvas_path.Path,
    rule: enums.CanvasFillRule,

    pub fn retain(self: *Clip) *Clip {
        self.references += 1;
        return self;
    }

    pub fn release(self: *Clip) void {
        var next: ?*Clip = self;
        while (next) |clip| {
            clip.references -= 1;
            if (clip.references > 0) return;
            next = clip.parent;
            clip.path.deinit(clip.allocator);
            clip.allocator.destroy(clip);
        }
    }
};

/// A canvas bitmap larger than this many pixels (Blink's limit, 2^28: 1 GiB
/// of RGBA8) gets no pixels: it is 0 x 0, so nothing is drawn on it and it
/// reads back as transparent black.
pub const max_bitmap_pixels: u64 = 1 << 28;

/// The compositing and blending operators (4.12.5.1.17): the values
/// Compositing and Blending 1's <blend-mode> and <composite-mode> take
/// (HTML's [COMPOSITE] reference), in the order of `operators`.
pub const operators = [_][]const u8{
    // <composite-mode>
    "clear",          "copy",       "source-over",     "destination-over", "source-in",
    "destination-in", "source-out", "destination-out", "source-atop",      "destination-atop",
    "xor",            "lighter",
    // <blend-mode>
       "normal",          "multiply",         "screen",
    "overlay",        "darken",     "lighten",         "color-dodge",      "color-burn",
    "hard-light",     "soft-light", "difference",      "exclusion",        "hue",
    "saturation",     "color",      "luminosity",
};
pub const source_over: u8 = 2;

/// A context's drawing state (4.12.5.1.3), as one value: everything it
/// consists of that this context models, each at its initial value. The
/// owned strings are null at their initial value. Copy it only with
/// `clone`; free it with `deinit`.
pub const DrawingState = struct {
    /// 4.12.5.1.8: "When an object implementing the CanvasTransform
    /// interface is created, its transformation matrix must be initialized
    /// to the identity matrix."
    transform: canvas_path.Transform = .identity,
    /// 4.12.5.1.13: "When the context is initialized, its current clipping
    /// region must be set to the largest infinite surface" - null. A
    /// reference, OWNED.
    clip: ?*Clip = null,
    /// What the two styles and the shadow's colour are read back as, where that is not as `serializeColor` has it. OWNED.
    fill_text: ?[]u8 = null,
    stroke_text: ?[]u8 = null,
    shadow_text: ?[]u8 = null,
    /// The dash list (CanvasPathDrawingStyles), OWNED.
    line_dash: []f64 = &.{},
    line_dash_offset: f64 = 0,
    /// "Initially, both must be the result of parsing the string
    /// "#000000"."
    fill_style: Style = .{ .color = Color.black },
    stroke_style: Style = .{ .color = Color.black },
    /// 4.12.5.1.4: "initially ... 1.0", "butt", "miter", "10.0".
    line_width: f64 = 1.0,
    line_cap: enums.CanvasLineCap = ._butt_,
    line_join: enums.CanvasLineJoin = ._miter_,
    miter_limit: f64 = 10.0,
    /// 4.12.5.1.17: global alpha 1.0; the operator an index into
    /// `operators`, initially source-over.
    global_alpha: f64 = 1.0,
    composite_operator: u8 = source_over,
    /// 4.12.5.1.19: offsets and blur 0; the shadow color transparent black.
    shadow_offset_x: f64 = 0,
    shadow_offset_y: f64 = 0,
    shadow_blur: f64 = 0,
    shadow_color: Color = Color.transparent_black,
    /// 4.12.5.1.20: the current filter, a string, initially "none"; OWNED.
    filter: ?[]u8 = null,
    /// 4.12.5.1.5: the font, the serialization of the computed font,
    /// initially "10px sans-serif"; OWNED.
    font: ?[]u8 = null,
    text_align: enums.CanvasTextAlign = ._start_,
    text_baseline: enums.CanvasTextBaseline = ._alphabetic_,
    direction: enums.CanvasDirection = ._inherit_,
    /// The letter and word spacing, serialized CSS <length>s, initially
    /// "0px"; OWNED.
    letter_spacing: ?[]u8 = null,
    word_spacing: ?[]u8 = null,
    font_kerning: enums.CanvasFontKerning = ._auto_,
    font_stretch: enums.CanvasFontStretch = ._normal_,
    font_variant_caps: enums.CanvasFontVariantCaps = ._normal_,
    text_rendering: enums.CanvasTextRendering = ._auto_,
    /// The language, initially "inherit"; OWNED.
    lang: ?[]u8 = null,
    /// 4.12.5.1.18: true, and "low".
    image_smoothing_enabled: bool = true,
    image_smoothing_quality: enums.ImageSmoothingQuality = ._low_,

    pub const initial_filter = "none";
    pub const initial_font = "10px sans-serif";
    pub const initial_spacing = "0px";
    pub const initial_lang = "inherit";

    /// A copy owning copies of the strings and the dash list.
    pub fn clone(self: *const DrawingState, allocator: Allocator) Allocator.Error!DrawingState {
        var copy = self.*;
        copy.line_dash = &.{};
        copy.filter = null;
        copy.font = null;
        copy.letter_spacing = null;
        copy.word_spacing = null;
        copy.lang = null;
        copy.fill_text = null;
        copy.stroke_text = null;
        copy.shadow_text = null;
        copy.clip = null;
        errdefer copy.deinit(allocator);
        if (self.clip) |clip| copy.clip = clip.retain();
        if (self.line_dash.len > 0) copy.line_dash = try allocator.dupe(f64, self.line_dash);
        inline for (.{ "filter", "font", "letter_spacing", "word_spacing", "lang", "fill_text", "stroke_text", "shadow_text" }) |name| {
            if (@field(self, name)) |text| @field(copy, name) = try allocator.dupe(u8, text);
        }
        return copy;
    }

    pub fn deinit(self: *DrawingState, allocator: Allocator) void {
        if (self.clip) |clip| clip.release();
        if (self.line_dash.len > 0) allocator.free(self.line_dash);
        inline for (.{ "filter", "font", "letter_spacing", "word_spacing", "lang", "fill_text", "stroke_text", "shadow_text" }) |name| {
            if (@field(self, name)) |text| allocator.free(text);
        }
        self.* = .{};
    }

    /// Replace the owned string `field` (one of the optional string fields)
    /// with a copy of `text`; its initial value when `text` is `initial`.
    pub fn setText(self: *DrawingState, allocator: Allocator, comptime field: []const u8, text: []const u8, initial: []const u8) Allocator.Error!void {
        const copy: ?[]u8 = if (std.mem.eql(u8, text, initial)) null else try allocator.dupe(u8, text);
        if (@field(self, field)) |old| allocator.free(old);
        @field(self, field) = copy;
    }

    fn resetByFont(self: *DrawingState) void {
        self.font_stretch = ._normal_;
        self.font_variant_caps = ._normal_;
    }
};

/// CanvasSettings (4.12.5.1.2): what "initialize a CanvasSettings output
/// bitmap" set from the CanvasRenderingContext2DSettings the context was
/// created with, and getContextAttributes() returns.
pub const Settings = struct {
    alpha: bool = true,
    desynchronized: bool = false,
    color_space: enums.PredefinedColorSpace = ._srgb_,
    color_type: enums.CanvasColorType = ._unorm8_,
    will_read_frequently: bool = false,

    /// "Initialize a CanvasSettings output bitmap" steps 1-3 and 5-6 from
    /// `settings`, the converted dictionary: each member its value, or its
    /// IDL default when absent. (Step 4's tone mapping is not in the IDL
    /// Crane's bindings are generated from.)
    pub fn from(settings: dictionaries.CanvasRenderingContext2DSettings) Settings {
        return .{
            .alpha = settings.alpha orelse true, // 1.
            .desynchronized = settings.desynchronized orelse false, // 2.
            .color_space = settings.colorSpace orelse ._srgb_, // 3.
            .color_type = settings.colorType orelse ._unorm8_, // 5.
            .will_read_frequently = settings.willReadFrequently orelse false, // 6.
        };
    }
};

/// The context object a `Context2D` is the state of, and the engine's steps
/// for the edges from it that keep its styles' objects: the context's impl
/// gives `Owner.of(instance)`, so this module's own tests, which make states
/// no object owns, link no engine.
pub const Owner = struct {
    instance: *runtime.Instance,
    trace: *const fn (owner: *runtime.Instance, child: *runtime.Instance, slot: engine.TracedSlot) engine.Error!void,
    forget: *const fn (owner: *runtime.Instance, slot: engine.TracedSlot) void,

    /// `instance`'s edges, drawn and ended by engine.traceChildChecked and
    /// engine.forgetTracedChild.
    pub fn of(instance: *runtime.Instance) Owner {
        return .{ .instance = instance, .trace = traceEdge, .forget = forgetEdge };
    }

    fn traceEdge(owner: *runtime.Instance, child: *runtime.Instance, slot: engine.TracedSlot) engine.Error!void {
        return engine.traceChildChecked(owner, child, slot);
    }

    fn forgetEdge(owner: *runtime.Instance, slot: engine.TracedSlot) void {
        engine.forgetTracedChild(owner, slot);
    }
};

/// A 2D rendering context's state: its output bitmap (shared with its
/// canvas), its drawing state and the stack save() pushes it on, and its
/// current default path.
pub const Context2D = struct {
    allocator: Allocator,
    /// The context object this state is, and the edges that keep its
    /// styles' objects (`Owner`). Null for a state no object owns (a unit
    /// test's): no edges are drawn then.
    owner: ?Owner = null,
    /// The output bitmap: premultiplied RGBA8 with its origin-clean flag.
    bitmap: image_sources.OutputBitmap,
    /// The current drawing state.
    drawing: DrawingState = .{},
    /// The drawing state stack (4.12.5.1.3), OWNED.
    stack: std.ArrayList(DrawingState) = .empty,
    /// The current default path (4.12.5.1.13): "not part of the drawing
    /// state", in the canvas's coordinate space (its points were mapped by
    /// the current transformation matrix as they were added). OWNED.
    path: canvas_path.Path = .{},
    /// The settings the context was created with.
    settings: Settings = .{},
    /// CanvasState's context lost flag: "initialized to false when the
    /// object is created", updated by HTML 8.1.7.3 step 13
    /// (`runContextLostSteps`). Automatic GPU/driver loss detection is
    /// `needs-renderer` (Crane uses CPU bitmaps with no GPU).
    context_lost: bool = false,
    /// The style that a text was last measured in (`textStyle`). OWNED.
    text_style: ?*TextStyle = null,
    /// The last colours that were set, for the two styles and the shadow, and the last fonts, those of them that are the same whatever the canvas's own style is: a page
    /// sets the same few again and again, a chart before each of its points (GitHub #2003). Chrome keeps the last 8 colours too, and Firefox all of a page's.
    color_texts: [8]ColorText = @splat(.{}),
    next_color_text: u8 = 0,
    font_texts: [4]FontText = @splat(.{}),
    next_font_text: usize = 0,
    /// How many texts were read as a colour or a font, for the tests.
    parses: if (builtin.is_test) usize else void = if (builtin.is_test) 0 else {},

    const ColorText = struct { bytes: [32]u8 = undefined, len: u8 = 0, color: Color = .black };
    /// `given` parses to `font`. OWNED, both.
    const FontText = struct { given: []u8 = &.{}, font: []u8 = &.{} };

    pub fn init(allocator: Allocator) Context2D {
        return .{ .allocator = allocator, .bitmap = .init(allocator) };
    }

    /// It is the state of `context`, which keeps its styles' gradients and patterns, and whose the pixels are.
    pub fn ownedBy(self: *Context2D, context: *runtime.Instance) void {
        self.owner = .of(context);
        self.bitmap.counted_by = .{ .context = context, .changed = countAgain };
    }

    fn countAgain(context: *anyopaque) void {
        engine.instanceStorageChanged(@ptrCast(@alignCast(context)));
    }

    /// What it holds beside itself: the engine is told of it with the context (engines/v8 interface_bindings.zig `outsideCounter`; GitHub #2732).
    pub fn outsideBytes(self: *const Context2D) usize {
        return self.bitmap.outsideBytes();
    }

    /// "Reset the rendering context to its default state" (4.12.5.1.3)
    /// steps 2-4: 2. empty the list of subpaths in the current default
    /// path; 3. clear the drawing state stack; 4. reset everything the
    /// drawing state consists of to its initial values. Step 1, clearing
    /// the bitmap, is the caller's ("set bitmap dimensions" resizes it;
    /// reset() clears it: `clearBitmap`). The edges that kept the styles'
    /// objects end with the states that held them.
    pub fn reset(self: *Context2D) void {
        self.path.clear(); // 2.
        const current_depth = self.stack.items.len;
        for (self.stack.items, 0..) |*saved, depth| {
            self.forgetStyles(saved, depth);
            saved.deinit(self.allocator);
        }
        self.stack.clearRetainingCapacity(); // 3.
        self.forgetStyles(&self.drawing, current_depth);
        self.drawing.deinit(self.allocator); // 4.
    }

    /// save(): "push a copy of the current drawing state onto the drawing
    /// state stack". The copy keeps the edges the current state had at its
    /// depth; the current state, one deeper now, gets edges of its own.
    pub fn save(self: *Context2D) (Allocator.Error || engine.Error)!void {
        var copy = try self.drawing.clone(self.allocator);
        errdefer copy.deinit(self.allocator);
        try self.stack.ensureUnusedCapacity(self.allocator, 1);
        const depth = self.stack.items.len + 1;
        try self.traceStyle(.fill, depth, self.drawing.fill_style);
        self.traceStyle(.stroke, depth, self.drawing.stroke_style) catch |err| {
            self.forgetStyle(.fill, depth, self.drawing.fill_style);
            return err;
        };
        self.stack.appendAssumeCapacity(copy);
    }

    /// restore(): "pop the top entry in the drawing state stack, and reset
    /// the drawing state it describes. If there is no saved state, then the
    /// method must do nothing." The popped state already has its edges, at
    /// its depth; the replaced state's end.
    pub fn restore(self: *Context2D) void {
        if (self.stack.items.len == 0) return;
        self.forgetStyles(&self.drawing, self.stack.items.len);
        const saved = self.stack.pop().?;
        self.drawing.deinit(self.allocator);
        self.drawing = saved;
    }

    /// Set the current fill or stroke style to `style`, keeping a
    /// CanvasGradient or CanvasPattern it holds - and no longer the object
    /// it replaces. Fails, changing nothing, when the edge could not be
    /// drawn (engine.traceChildChecked).
    pub fn setStyle(self: *Context2D, kind: StyleKind, style: Style) engine.Error!void {
        const depth = self.stack.items.len;
        const slot = switch (kind) {
            .fill => &self.drawing.fill_style,
            .stroke => &self.drawing.stroke_style,
        };
        // A new object replaces the edge in the slot; a color ends it.
        if (style.object() != null) {
            try self.traceStyle(kind, depth, style);
        } else {
            self.forgetStyle(kind, depth, slot.*);
        }
        slot.* = style;
        const said = self.saidOf(kind);
        if (said.*) |text| self.allocator.free(text);
        said.* = null;
    }

    fn saidOf(self: *Context2D, kind: StyleKind) *?[]u8 {
        return if (kind == .fill) &self.drawing.fill_text else &self.drawing.stroke_text;
    }

    /// The fill or the stroke style is the colour `text` (the setters' steps 1.1 to 1.4); nothing changes where that is none.
    pub fn setColor(self: *Context2D, kind: StyleKind, text: []const u8, source: ?StyleSource) (Allocator.Error || engine.Error)!void {
        const said = try self.colorOf(text, source) orelse return;
        errdefer if (said.text) |own| self.allocator.free(own);
        try self.setStyle(kind, .{ .color = said.color });
        self.saidOf(kind).* = said.text;
    }

    /// The same of the shadow's.
    pub fn setShadowColor(self: *Context2D, text: []const u8, source: ?StyleSource) Allocator.Error!void {
        const said = try self.colorOf(text, source) orelse return;
        if (self.drawing.shadow_text) |own| self.allocator.free(own);
        self.drawing.shadow_text = said.text;
        self.drawing.shadow_color = said.color;
    }

    /// `parseColorIn` of `text`.
    fn colorOf(self: *Context2D, text: []const u8, source: ?StyleSource) Allocator.Error!?SaidColor {
        if (text.len != 0) for (&self.color_texts) |*known| {
            if (known.len == text.len and std.mem.eql(u8, known.bytes[0..text.len], text)) return .{ .color = known.color };
        };
        if (builtin.is_test) self.parses += 1;
        const said = try parseColorIn(self.allocator, text, source) orelse return null;
        // (Others may be another colour when the canvas's own style is: `currentcolor`, one in `em`, a colour of the system in the other scheme.)
        const next = &self.color_texts[self.next_color_text];
        if (text.len <= next.bytes.len and isPlainColor(text)) {
            @memcpy(next.bytes[0..text.len], text);
            next.len = @intCast(text.len);
            next.color = said.color;
            self.next_color_text = @intCast((self.next_color_text + 1) % self.color_texts.len);
        }
        return said;
    }

    /// The font setter: `parseFont` of `text`, and the font is that where it is one.
    ///
    /// `font` says a width and capitals of its own, `normal` where it names none, as the property does: those that `fontStretch` and `fontVariantCaps` said before are
    /// no longer. The standard says nothing of it (web-platform-tests 2d.text.fontVariantCaps.after.reset.font does). Chrome and Firefox have both attributes `normal`
    /// again; in Safari they keep what they were given, and the text has none of it. `fontKerning` stays in all three.
    pub fn setFont(self: *Context2D, text: []const u8, source: ?StyleSource) Allocator.Error!void {
        for (self.font_texts) |known| if (known.given.len != 0 and std.mem.eql(u8, known.given, text)) {
            try self.drawing.setText(self.allocator, "font", known.font, DrawingState.initial_font);
            return self.drawing.resetByFont();
        };
        if (builtin.is_test) self.parses += 1;
        var is_relative = false;
        const font = try parseFont(self.allocator, text, source, &is_relative) orelse return;
        {
            defer self.allocator.free(font);
            try self.drawing.setText(self.allocator, "font", font, DrawingState.initial_font);
            self.drawing.resetByFont();
        }
        // (One that is relative to the canvas's own is another one tomorrow.)
        if (is_relative or text.len > 256) return;
        const given = try self.allocator.dupe(u8, text);
        errdefer self.allocator.free(given);
        const own = try self.allocator.dupe(u8, self.drawing.font orelse DrawingState.initial_font);
        const known = &self.font_texts[self.next_font_text];
        self.next_font_text = (self.next_font_text + 1) % self.font_texts.len;
        self.allocator.free(known.given);
        self.allocator.free(known.font);
        known.* = .{ .given = given, .font = own };
    }

    /// clip()'s clip steps for an intended path already in the canvas's
    /// coordinate space: "create a new clipping region by calculating the
    /// intersection of context's current clipping region and the area
    /// described by the intended path ... The new clipping region replaces
    /// the current clipping region." `path` is copied.
    pub fn clip(self: *Context2D, path: []const canvas_path.Command, rule: enums.CanvasFillRule) Allocator.Error!void {
        const region = try self.allocator.create(Clip);
        errdefer self.allocator.destroy(region);
        var copy: canvas_path.Path = .{};
        try copy.appendTransformed(self.allocator, path, .identity);
        // The current region's reference moves to the new region, its parent.
        region.* = .{ .allocator = self.allocator, .parent = self.drawing.clip, .path = copy, .rule = rule };
        self.drawing.clip = region;
    }

    /// Step 1 of resetting to the default state: "Clear canvas's bitmap to
    /// transparent black." A context whose alpha is false keeps every
    /// pixel's alpha at 1.0 - "attempts to change the alpha component of any
    /// pixel must be silently ignored", so its bitmap "starts off as opaque
    /// black" and clears to it (4.12.5.1.2).
    pub fn clearBitmap(self: *Context2D) void {
        const settings = &self.settings;
        self.bitmap.is_opaque = !settings.alpha;
        self.bitmap.drawing.space = canvas_colors.spaceOf(settings.color_space);
        self.bitmap.is_precise = settings.color_type == ._float16_;
        self.bitmap.clear();
    }

    pub fn deinit(self: *Context2D) void {
        self.bitmap.shown_by = null;
        self.reset();
        if (self.text_style) |known| known.release();
        for (self.font_texts) |known| {
            self.allocator.free(known.given);
            self.allocator.free(known.font);
        }
        self.stack.deinit(self.allocator);
        self.path.deinit(self.allocator);
        self.bitmap.deinit();
    }

    /// The traced-edge slot of the `kind` style of the drawing state at
    /// `depth` (the current state's depth is the stack's length).
    fn styleSlot(buffer: *[48]u8, kind: StyleKind, depth: usize) engine.TracedSlot {
        return .{ .name = std.fmt.bufPrint(buffer, "canvas2d.{s}.{d}", .{ @tagName(kind), depth }) catch |err| invariant.unexpected(err, @src()) };
    }

    /// Keep the object `style` holds, if any, in the slot of `kind` at
    /// `depth`.
    fn traceStyle(self: *Context2D, kind: StyleKind, depth: usize, style: Style) engine.Error!void {
        const owner = self.owner orelse return;
        const object = style.object() orelse return;
        var buffer: [48]u8 = undefined;
        try owner.trace(owner.instance, object, styleSlot(&buffer, kind, depth));
    }

    /// End the edge that kept the object `style` holds, if any, in the slot
    /// of `kind` at `depth`.
    fn forgetStyle(self: *Context2D, kind: StyleKind, depth: usize, style: Style) void {
        const owner = self.owner orelse return;
        if (style.object() == null) return;
        var buffer: [48]u8 = undefined;
        owner.forget(owner.instance, styleSlot(&buffer, kind, depth));
    }

    fn forgetStyles(self: *Context2D, state: *const DrawingState, depth: usize) void {
        self.forgetStyle(.fill, depth, state.fill_style);
        self.forgetStyle(.stroke, depth, state.stroke_style);
    }
};

/// The step each kind of context installs: its Context2D, or null for an
/// object that is not that kind (or whose state is gone).
pub const StateOf = *const fn (context: *runtime.Instance) ?*Context2D;

/// The steps OffscreenCanvasRenderingContext2D installs: its state, and
/// the resize its OffscreenCanvas's width and height setters run.
pub const OffscreenSteps = struct {
    state_of: StateOf,
    /// "Reset the rendering context to its default state and resize the
    /// OffscreenCanvas object's bitmap to the new values of the width and
    /// height attributes" (4.12.5.3).
    set_bitmap_dimensions: *const fn (context: *runtime.Instance, width: u64, height: u64) anyerror!void,
};

/// CanvasRenderingContext2D's installHooks (the step lives in
/// dom.image_sources' one hook table).
pub fn installElementContext(state_of: StateOf) void {
    image_sources.installElementContextState(state_of);
}

/// OffscreenCanvasRenderingContext2D's installHooks.
pub fn installOffscreenContext(steps: OffscreenSteps) void {
    image_sources.installOffscreenContextSteps(steps);
}

/// The OffscreenCanvas width and height setters' steps for its 2d context
/// `context`.
pub fn resizeOffscreen(context: *runtime.Instance, width: u64, height: u64) !void {
    const offscreen = image_sources.installed().offscreen_context orelse return error.NotSupported;
    return offscreen.set_bitmap_dimensions(context, width, height);
}

/// `context`'s state: a CanvasRenderingContext2D's or an
/// OffscreenCanvasRenderingContext2D's; null for anything else.
pub fn stateOf(context: *runtime.Instance) ?*Context2D {
    const table = image_sources.installed();
    if (table.element_context_state) |element| if (element(context)) |state| return state;
    const offscreen = table.offscreen_context orelse return null;
    return offscreen.state_of(context);
}

// ---------------------------------------------------------------------------
// Colors (4.12.5.1.10)
// ---------------------------------------------------------------------------

/// A canvas element, whose own style is what `currentcolor`, an `em` and a `rem` of a context are of ("font style source object", 4.12.5.1.5).
pub const StyleSource = struct {
    element: *runtime.Instance,
    steps: *const Steps,

    /// The style engine's, which this file does not name: a context that no canvas element has asks for none of it.
    pub const Steps = struct {
        computed: *const fn (element: *runtime.Instance) ?style_engine.HeldStyle,
        release: *const fn (held: style_engine.HeldStyle) void,
        /// Of the document's root element: a `rem`.
        root_font_size: *const fn (element: *runtime.Instance) f64,
    };

    const Held = struct {
        of: style_engine.HeldStyle,
        steps: *const Steps,

        fn end(self: Held) void {
            self.steps.release(self.of);
        }
    };

    fn held(source: ?StyleSource) ?Held {
        const own = source orelse return null;
        return .{ .of = own.steps.computed(own.element) orelse return null, .steps = own.steps };
    }
};

/// Whose style the texts and the colours of `context` are of; null for an OffscreenCanvas's.
pub fn styleSourceOf(context: *runtime.Instance) ?StyleSource {
    const steps = struct {
        fn computed(element: *runtime.Instance) ?style_engine.HeldStyle {
            return style_engine.computedStyle(element, null) catch null;
        }
        fn release(held: style_engine.HeldStyle) void {
            held.release();
        }
        const all: StyleSource.Steps = .{ .computed = computed, .release = release, .root_font_size = rootFontSize };
    };
    return .{ .element = elementOf(context) orelse return null, .steps = &steps.all };
}

/// A colour that a context was given, and what it is read back as where that is no legacy one's (`serializeColor`): `color(srgb 0.5 0 0.5)`. OWNED, the text.
pub const SaidColor = struct {
    color: Color,
    text: ?[]u8 = null,
};

/// HTML "parse a CSS <color> value" of `text`, for a style, a shadow or a gradient's stop. `source`: the canvas, whose own `color` is what `currentcolor` names; null for a context that
/// has none and for a gradient, where it is opaque black (CSS Color 4 4.5, step 2). Null on failure.
///
/// What nearly every page writes - a name, `#`, `rgb()`, `hsl()` - is read by itself (`parseColor`); all the others are the computed value of the element's `color`, if it were this.
pub fn parseColorIn(allocator: Allocator, text: []const u8, source: ?StyleSource) Allocator.Error!?SaidColor {
    if (isPlainColor(text)) if (parseColor(text)) |color| return .{ .color = color };
    const needs: Needs = .of(text);
    if (needs.random or source == null and (needs.font or needs.siblings)) return null;
    var block = Block.init(allocator);
    defer block.deinit();
    if (!try block.setProperty(.{ .allocator = allocator }, "color", text, "")) return null;
    if (!plainValues(&block, &.{.color})) return null;
    const held = StyleSource.held(source);
    defer if (held) |of_element| of_element.end();
    const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = if (held) |of_element| of_element.of.style else null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();
    const used = style.usedColor(.color);
    const color: Color = .{ .r = used.r, .g = used.g, .b = used.b, .a = @intFromFloat(@round(std.math.clamp(used.a, 0, 1) * 255)) };
    const value = style.get(.color);
    // (What is no expression, or one that a legacy function said, is a legacy colour.)
    if (value != .color or value.color != .expression or css.color_values.finalLegacy(value.color) != null) return .{ .color = color };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try css.properties.serializeValue(.color, value, &out, allocator);
    var wide = color;
    if (value.color.expression.data == .resolved) {
        const channels = value.color.expression.data.resolved.value.convert(.srgb).channels;
        wide.wide = .{ @floatCast(channels[0]), @floatCast(channels[1]), @floatCast(channels[2]) };
    }
    return .{ .color = wide, .text = try out.toOwnedSlice(allocator) };
}

/// What in a text only an element can say.
const Needs = struct {
    /// How long an `em` is.
    font: bool = false,
    /// Which of its siblings it is.
    siblings: bool = false,
    /// A random number, which no canvas has: "random() is not allowed in contexts without an element" (CSS Values 5 9.2).
    random: bool = false,

    fn of(text: []const u8) Needs {
        var out: Needs = .{};
        var tokens = css.Tokenizer.init(text);
        while (true) {
            const token = tokens.next();
            const is = css.tokenizer.nameEql;
            switch (token.token_type) {
                .eof => return out,
                .function => {
                    if (is(token.value, "random") or is(token.value, "random-item")) out.random = true;
                    if (is(token.value, "sibling-index") or is(token.value, "sibling-count")) out.siblings = true;
                },
                .dimension => for ([_][]const u8{ "em", "ex", "cap", "ch", "ic", "lh", "rem", "rex", "rcap", "rch", "ric", "rlh" }) |unit| {
                    if (is(token.unit orelse "", unit)) out.font = true;
                },
                else => {},
            }
        }
    }
};

/// Whether `text` begins as a legacy colour does that is of no other thing: a name, but not `currentcolor` or a system colour; `#`; `rgb(` or `hsl(` and no `from` in it.
fn isPlainColor(text: []const u8) bool {
    const own = std.mem.trim(u8, text, " \t\r\n\x0c");
    const open = std.mem.indexOfScalar(u8, own, '(') orelse return !std.ascii.eqlIgnoreCase(own, "currentcolor") and css.color.SystemColor.parse(own) == null;
    for ([_][]const u8{ "rgb", "rgba", "hsl", "hsla", "hwb" }) |name| {
        if (std.ascii.eqlIgnoreCase(own[0..open], name)) return std.mem.indexOf(u8, own, "from") == null and std.mem.indexOf(u8, own, "FROM") == null;
    }
    return false;
}

/// A legacy colour with no context. Null: it is none.
pub fn parseColor(text: []const u8) ?Color {
    // The parser's scratch on the stack: its error set has no OutOfMemory,
    // so an allocation failure would read as "not a color".
    var buffer: [4096]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    const float = css.ColorParser.parseWithoutContext(text, fixed.allocator()) catch return null;
    const quantized = float.quantize();
    return .{
        .r = quantized.r,
        .g = quantized.g,
        .b = quantized.b,
        .a = @intFromFloat(@round(std.math.clamp(quantized.a, 0, 1) * 255)),
    };
}

/// The serialization of `color` with HTML-compatible serialization
/// requested (CSS Color 4 15.2 / HTML 4.12.5.1.10): "#rrggbb" in lowercase
/// hex when opaque, otherwise "rgba(r, g, b, a)" with the alpha in its
/// shortest form at 8 bits. OWNED by `allocator`.
pub fn serializeColor(allocator: Allocator, color: Color) Allocator.Error![]u8 {
    if (color.a == 255) return std.fmt.allocPrint(allocator, "#{x:0>2}{x:0>2}{x:0>2}", .{ color.r, color.g, color.b });
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try css.style_values.serializeRgba(.{ .r = color.r, .g = color.g, .b = color.b, .a = @as(f32, @floatFromInt(color.a)) / 255 }, &out, allocator);
    return out.toOwnedSlice(allocator);
}

// ---------------------------------------------------------------------------
// Text styles (4.12.5.1.5) and filters (4.12.5.1.20)
// ---------------------------------------------------------------------------

const Block = css.declarations.DeclarationBlock;

/// Whether every longhand of `block`'s declaration of `longhands` is a value:
/// no CSS-wide keyword ("without supporting property-independent style sheet
/// syntax like 'inherit'"), and no var() (property-independent too).
fn plainValues(block: *const Block, longhands: []const css.properties.Longhand) bool {
    for (longhands) |l| {
        const declaration = block.get(l) orelse return false;
        switch (declaration.value) {
            .css_wide => return false,
            .value => |v| if (v == .pending) return false,
        }
    }
    return true;
}

/// The `font` setter's parsing (4.12.5.1.5): `text` parsed as a CSS
/// <'font'> value without CSS-wide keywords, computed - "with the
/// 'line-height' component forced to 'normal', with the 'font-size'
/// component converted to CSS pixels" - and serialized as the getter
/// returns it, "with no 'line-height' component". OWNED; null when it does
/// not parse (the setter then ignores it).
///
/// A relative size or weight is of the computed font of `source`, the font
/// style source object where that is an element, and of "the normal-weight
/// 10px sans-serif default" where its values are undefined: in no document.
/// (One with `display: none` has them, and Chrome and Firefox take them; the
/// specification's "e.g." counts it among those that have none.) No other
/// font asks for the element's style.
///
/// `is_relative` says whether it is one of those that `source` has a part in.
pub fn parseFont(allocator: Allocator, text: []const u8, source: ?StyleSource, is_relative: *bool) Allocator.Error!?[]u8 {
    const options: css.properties.ParseOptions = .{ .allocator = allocator };
    // (With no element an `em` is of the font that a context begins with, but there are no siblings to count.)
    const needs: Needs = .of(text);
    if (needs.random or source == null and needs.siblings) return null;
    var block = Block.init(allocator);
    defer block.deinit();
    if (!try block.setProperty(options, "font", text, "")) return null;
    const longhands = &css.font_shorthand.longhands;
    if (!plainValues(&block, longhands)) return null;

    var default_block = Block.init(allocator);
    defer default_block.deinit();
    _ = try default_block.setProperty(options, "font", DrawingState.initial_font, "");
    const default_style = try css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &default_block, .source = .{ .origin = .author } }});
    defer default_style.destroy();
    is_relative.* = isRelative(&block);
    // (Of a canvas in a document without a window, and of none, Firefox 162 takes `math` for `medium`, as where an element has no parent; Safari 27.3 for the 10px of the font that a context begins
    // with. Chrome 160 knows no font there. WPT canvas.2d.disconnected-font-size-math has Firefox's.)
    if (is_relative.*) if (block.get(.font_size)) |size| if (size.value.value.isKeyword(.math) and !isInWindow(source)) {
        _ = try block.setProperty(options, "font-size", "medium", "");
    };
    const held = if (is_relative.*) StyleSource.held(source) else null;
    defer if (held) |of_source| of_source.end();
    const root_size = if (held != null) source.?.steps.root_font_size(source.?.element) else 16;
    const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = if (held) |of_source| of_source.of.style else default_style, .root_font_size = root_size }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();

    var assigned: [longhands.len]css.properties.Assigned = undefined;
    for (longhands, 0..) |l, i| assigned[i] = .{ .value = if (l == .line_height) css.style_values.Value.kw(.normal) else style.get(l) };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    if (!try css.properties.serializeShorthand(.font, &assigned, .computed, &out, allocator)) {
        out.deinit(allocator);
        return null;
    }
    return try out.toOwnedSlice(allocator);
}

fn isInWindow(source: ?StyleSource) bool {
    const own = source orelse return false;
    const document = (interfaces.Node.get_ownerDocument(own.element) catch null) orelse return false;
    return (interfaces.Document.get_defaultView(document) catch null) != null;
}

/// The size of the font of the root element of the document that `element` is in: a `rem`.
fn rootFontSize(element: *runtime.Instance) f64 {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return 16;
    const root = (interfaces.Document.get_documentElement(document) catch null) orelse return 16;
    const own = (style_engine.computedStyle(root, null) catch null) orelse return 16;
    defer own.release();
    const size = own.style.get(.font_size);
    return if (size == .length) size.length.toPixels() orelse 16 else 16;
}

/// Whether the size or the weight of the font that `block` declares may be of another font's.
fn isRelative(block: *const Block) bool {
    const size = block.get(.font_size) orelse return false;
    const stands = switch (size.value.value) {
        .length => |length| length.toPixels() != null,
        .keyword => |keyword| keyword != .larger and keyword != .smaller and keyword != .math,
        else => false,
    };
    const weight = block.get(.font_weight) orelse return !stands;
    return !stands or weight.value.value.isKeyword(.bolder) or weight.value.value.isKeyword(.lighter);
}

/// A computed style of nothing but these values, of properties that know no element. OWNED: `destroy`.
pub fn styleOf(allocator: Allocator, said: []const [2][]const u8) Allocator.Error!*ComputedStyle {
    var block = Block.init(allocator);
    defer block.deinit();
    for (said) |one| _ = try block.setProperty(.{ .allocator = allocator }, one[0], one[1], "");
    return css.cascade.cascade(.{ .allocator = allocator, .parent = null }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
}

/// A style that a text is measured and drawn in, and what it was made of. OWNED, all; and itself by its references.
pub const TextStyle = struct {
    allocator: Allocator,
    references: usize = 1,
    /// Its `fonts` are held.
    style: platform.LayoutStyle,
    /// The computed style that it was made of: the fonts of the page's own are looked for with it, each time that a text is measured.
    computed: *ComputedStyle,
    said: Said,

    const properties = [_][]const u8{ "font", "letter-spacing", "word-spacing", "font-kerning", "font-stretch", "font-variant-caps", "direction" };
    /// The value of each of `properties`; empty where the context says none.
    const Said = [properties.len][]const u8;

    fn valueOf(said: anytype, none: @TypeOf(said)) []const u8 {
        return if (said == none) "" else @TypeOf(said).idl_values[@backingInt(said)];
    }

    fn isOf(self: *const TextStyle, said: Said) bool {
        for (self.said, said) |own, other| if (!std.mem.eql(u8, own, other)) return false;
        return true;
    }

    fn create(allocator: Allocator, said: Said) Allocator.Error!*TextStyle {
        var pairs: [properties.len][2][]const u8 = undefined;
        var count: usize = 0;
        for (properties, said) |property, value| {
            // (What `font` says stands where nothing else is said.)
            if (value.len == 0) continue;
            pairs[count] = .{ property, value };
            count += 1;
        }
        const computed = try styleOf(allocator, pairs[0..count]);
        errdefer computed.destroy();
        const made = try allocator.create(TextStyle);
        errdefer allocator.destroy(made);
        made.* = .{ .allocator = allocator, .style = .{}, .computed = computed, .said = @splat("") };
        errdefer for (made.said) |value| allocator.free(value);
        for (&made.said, said) |*own, value| own.* = try allocator.dupe(u8, value);
        return made;
    }

    /// The style has the fonts that `set` has now, for a text in `language`. False: it has others, and whoever holds it keeps those.
    fn look(self: *TextStyle, fonts: ?Fonts, language: []const u8) bool {
        const now = Fonts.styleOf(fonts, self.computed, language);
        if (now.fonts == self.style.fonts and std.mem.eql(u8, now.family(), self.style.family())) return true;
        if (self.references != 1) return false;
        if (now.fonts) |its| its.retain();
        if (self.style.fonts) |its| its.release();
        self.style = now;
        return true;
    }

    pub fn retain(self: *TextStyle) *TextStyle {
        self.references += 1;
        return self;
    }

    pub fn release(self: *TextStyle) void {
        self.references -= 1;
        if (self.references != 0) return;
        const allocator = self.allocator;
        for (self.said) |value| allocator.free(value);
        if (self.style.fonts) |fonts| fonts.release();
        self.computed.destroy();
        allocator.destroy(self);
    }
};

/// The fonts of a page or of a worker, and what is asked of them.
pub const Fonts = struct {
    set: *font_loading.Set,
    steps: *const Steps,

    /// The style engine's, which this file does not name: who has no fonts of its own asks for none of it.
    pub const Steps = struct {
        /// How a layout reads a style with those of them that it names.
        style: *const fn (set: ?*font_loading.Set, style: *const ComputedStyle, language: []const u8) platform.LayoutStyle,
        /// Those that a text needs and nobody has asked for are asked for.
        select: *const fn (set: *font_loading.Set, style: *const ComputedStyle, text: []const u8) void,
    };

    pub fn of(set: *font_loading.Set) Fonts {
        const own = struct {
            fn select(fonts: *font_loading.Set, style: *const ComputedStyle, text: []const u8) void {
                font_loading.selectForText(fonts, style, text) catch {};
            }
            const steps: Steps = .{ .style = layout_source.textStyleIn, .select = select };
        };
        return .{ .set = set, .steps = &own.steps };
    }

    fn styleOf(fonts: ?Fonts, style: *const ComputedStyle, language: []const u8) platform.LayoutStyle {
        return if (fonts) |its| its.steps.style(its.set, style, language) else layout_source.installedTextStyle(style);
    }
};

/// The text preparation algorithm's step 8 (4.12.5.1.5): the style of "a single inline box containing the text", which the renderer measures the text by
/// (platform.textInk): the current font with the letter spacing, the word spacing, the kerning, the width and the capitals of the context, the direction that step 7 finds, "and with all other properties set to their initial values". BORROWED,
/// until one of them is another.
///
/// It is made once for a font: a page measures many texts in one. Of the other text styles `fontKerning` and `fontVariantCaps` are said to the layout; `fontStretch` and `textRendering` change no
/// width yet, nor does `fontVariantCaps` choose the small capitals that a font of the page's own has.
///
/// `fonts`: those that count beside the installed ones, as they are now (HTML 4.12.5.1.4: a font that is not loaded yet is "treated as if it was an unknown font" when it
/// is used). Those of them that `text` needs and that nobody has asked for yet are asked for. `language`: step 4's, of the context or of its canvas.
pub fn textStyle(context: *Context2D, fonts: ?Fonts, text: []const u8, language: []const u8, direction: enum { ltr, rtl }) Allocator.Error!*const platform.LayoutStyle {
    const drawing = &context.drawing;
    const said: TextStyle.Said = .{
        drawing.font orelse DrawingState.initial_font,
        drawing.letter_spacing orelse DrawingState.initial_spacing,
        drawing.word_spacing orelse DrawingState.initial_spacing,
        TextStyle.valueOf(drawing.font_kerning, ._auto_),
        TextStyle.valueOf(drawing.font_stretch, ._normal_),
        TextStyle.valueOf(drawing.font_variant_caps, ._normal_),
        if (direction == .rtl) "rtl" else "",
    };
    const known = context.text_style;
    const has_own = if (fonts) |its| its.set.members.items.len != 0 else false;
    // (A text that was drawn in it, and has no pixels yet, keeps the fonts that there were.)
    if (known == null or !known.?.isOf(said) or (has_own or known.?.style.fonts != null) and !known.?.look(fonts, language)) {
        const made = try TextStyle.create(context.allocator, said);
        if (known) |old| old.release();
        context.text_style = made;
        made.style = Fonts.styleOf(fonts, made.computed, language);
        if (made.style.fonts) |its| its.retain();
    }
    // (Without them the text has the next font of its list.)
    if (has_own) {
        const own = context.text_style.?;
        fonts.?.steps.select(fonts.?.set, own.computed, text);
        // One that is at hand is this text's own already, as a box's (GitHub #2334).
        if (!own.look(fonts, language)) {
            const made = try TextStyle.create(context.allocator, said);
            own.release();
            context.text_style = made;
            made.style = Fonts.styleOf(fonts, made.computed, language);
            if (made.style.fonts) |its| its.retain();
        }
    }
    return &context.text_style.?.style;
}

/// The letterSpacing and wordSpacing setters' parsing: `text` as a CSS
/// <length>, serialized; OWNED, or null when it is not one (ignored then).
pub fn parseLength(allocator: Allocator, text: []const u8) Allocator.Error!?[]u8 {
    const options: css.properties.ParseOptions = .{ .allocator = allocator };
    var stream = css.properties.Stream.init(text);
    // outline-offset's grammar is exactly <length>, of either sign.
    const value = (try css.properties.parseLonghand(options, .outline_offset, &stream)) orelse return null;
    defer value.release();
    if (!stream.atEnd()) return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try css.properties.serializeValue(.outline_offset, value, &out, allocator);
    return try out.toOwnedSlice(allocator);
}

/// The filter setter's step 2: whether `text` parses as a
/// <filter-value-list> with no property-independent syntax.
pub fn isFilterValueList(allocator: Allocator, text: []const u8) Allocator.Error!bool {
    var block = Block.init(allocator);
    defer block.deinit();
    if (!try block.setProperty(.{ .allocator = allocator }, "filter", text, "")) return false;
    if (!plainValues(&block, &.{.filter})) return false;
    // `none` is filter's other value, not a <filter-value-list> (step 1
    // takes the exact string "none").
    const declaration = block.get(.filter).?;
    return !declaration.value.value.isKeyword(.none);
}

// ---------------------------------------------------------------------------
// Drawing: kept as a list until somebody asks for pixels (canvas_drawing.zig)
// ---------------------------------------------------------------------------

/// Whether the rectangle (x, y, w, h) has the whole bitmap in it, with nothing that would leave some of it as it is. The bitmap's own alpha has no part in that.
fn isWhole(state: *const Context2D, x: f64, y: f64, w: f64, h: f64) bool {
    const t = state.drawing.transform;
    if (state.drawing.clip != null or t.b != 0 or t.c != 0) return false;
    const from: canvas_path.Point = t.apply(.{ .x = x, .y = y });
    const to = t.apply(.{ .x = x + w, .y = y + h });
    return @min(from.x, to.x) <= 0 and @min(from.y, to.y) <= 0 and
        @max(from.x, to.x) >= @as(f64, @floatFromInt(state.bitmap.width)) and @max(from.y, to.y) >= @as(f64, @floatFromInt(state.bitmap.height));
}

/// After something was put on the list: it has a bound.
fn kept(state: *Context2D) Allocator.Error!void {
    state.bitmap.changed();
    if (!state.bitmap.drawing.is_clean) state.bitmap.origin_clean = false;
    if (state.bitmap.drawing.isFull()) _ = try state.bitmap.painted();
}

/// The fill steps (4.12.5.1.13): "fill all the subpaths of the intended path". `path`: a Path2D's, or null for the current default path.
pub fn fill(state: *Context2D, path: ?*canvas_path.Path, rule: enums.CanvasFillRule) Allocator.Error!void {
    if (path) |own| try state.bitmap.drawing.fill(state, own, .own, rule) else try state.bitmap.drawing.fill(state, &state.path, .canvas, rule);
    return kept(state);
}

/// The stroke steps: "trace the intended path".
pub fn stroke(state: *Context2D, path: ?*canvas_path.Path) Allocator.Error!void {
    if (path) |own| try state.bitmap.drawing.stroke(state, own, .own) else try state.bitmap.drawing.stroke(state, &state.path, .canvas);
    return kept(state);
}

/// "Draw a focus ring of the appropriate style along the intended path, following platform conventions" (4.12.5.1.18, step 2): the ring of a page's `outline-style: auto`
/// (box_picture's borders), a dark line of 2 px within a light one that is 1 px wider on each side. "The focus ring should not be subject to the shadow effects, the current
/// global alpha, the current compositing and blending operator, the fill styles, the stroke styles, or any of the members in the CanvasPathDrawingStyles [...], but should
/// be subject to the clipping region."
pub fn focusRing(state: *Context2D, path: ?*canvas_path.Path) Allocator.Error!void {
    const own = state.drawing;
    defer state.drawing = own;
    const drawing = &state.drawing;
    const plain: DrawingState = .{};
    drawing.shadow_color = plain.shadow_color;
    drawing.global_alpha = plain.global_alpha;
    drawing.composite_operator = plain.composite_operator;
    drawing.filter = null;
    drawing.line_dash = &.{};
    drawing.line_cap = plain.line_cap;
    drawing.line_join = ._round_;
    for ([_]Color{ .{ .r = 255, .g = 255, .b = 255, .a = 255 }, .{ .r = 0x10, .g = 0x10, .b = 0x10, .a = 255 } }, [_]f64{ 4, 2 }) |color, width| {
        drawing.stroke_style = .{ .color = color };
        drawing.line_width = width;
        try stroke(state, path);
    }
}

/// fillRect(x, y, w, h), from its second step on (the first, about numbers that are not finite, is the caller's).
pub fn fillRect(state: *Context2D, x: f64, y: f64, w: f64, h: f64) Allocator.Error!void {
    const drawing = &state.drawing;
    // What is under one colour that covers all of it is never seen again. (Its shadow is under it too.)
    if (drawing.fill_style == .color and drawing.fill_style.color.a == 255 and drawing.global_alpha == 1 and drawing.composite_operator == source_over and drawing.filter == null and isWhole(state, x, y, w, h))
        state.bitmap.clear();
    try state.bitmap.drawing.fillRect(state, .{ x, y, w, h });
    return kept(state);
}

/// clearRect(x, y, w, h), from its second step on: "Let pixels be the set of pixels in the specified rectangle that also intersect the current clipping region", cleared to
/// transparent black: of one that it covers in part, that part. Always opaque black where `alpha` is false (4.12.5.1.2).
pub fn clearRect(state: *Context2D, x: f64, y: f64, w: f64, h: f64) Allocator.Error!void {
    // Where nothing is, nothing goes: a page may well clear a canvas that it has not drawn on yet.
    if (state.bitmap.is_blank and state.bitmap.drawing.isEmpty()) return;
    if (isWhole(state, x, y, w, h)) return state.bitmap.clear();
    try state.bitmap.drawing.clearRect(state, .{ x, y, w, h });
    return kept(state);
}

/// strokeRect(x, y, w, h), from its second step on: along the rectangle's four corners, a subpath that is closed; nothing where both sides are zero.
///
/// Where one of them is zero HTML has "two points [...] connected by a single straight line", which would have caps. web-platform-tests have a closed line there, with joins and no caps
/// (2d.strokeRect.zero.4 and .5), and so it is here (docs/deviations.md).
pub fn strokeRect(state: *Context2D, x: f64, y: f64, w: f64, h: f64) Allocator.Error!void {
    if (w == 0 and h == 0) return;
    var path: canvas_path.Path = .{};
    defer path.deinit(state.allocator);
    const builder: canvas_path.Builder = .{ .allocator = state.allocator, .path = &path };
    try builder.rect(x, y, w, h);
    return stroke(state, &path);
}

/// fillText() and strokeText() (4.12.5.1.12), once the text is as it is shown and its style is the context's (`textStyle`).
pub fn drawText(state: *Context2D, kind: StyleKind, text: canvas_drawing.Text) Allocator.Error!void {
    try state.bitmap.drawing.drawText(state, kind, text);
    return kept(state);
}

/// drawImage()'s sixth step: the part `from` of `source`, which is within it, on the rectangle `to`, each of them x, y, width and height, those above 0. The picture of an element is put
/// on the list, and need not even be decoded; anything else is painted at once: its pixels are lent for this call alone.
pub fn drawImage(state: *Context2D, source: image_sources.ImageSource, from: [4]f64, to: [4]f64) Allocator.Error!void {
    const bitmap = &state.bitmap;
    if (source.later) |later| {
        try bitmap.drawing.drawImage(state, later, from, to);
        return kept(state);
    }
    const pixels = try bitmap.painted();
    if (pixels.len == 0) return;
    var own = source;
    // "When a canvas or CanvasRenderingContext2D object is drawn onto itself, the drawing model requires the source to be copied before the image is drawn".
    const copied: ?[]u8 = if (source.pixels.ptr == pixels.ptr) try state.allocator.dupe(u8, pixels) else null;
    defer if (copied) |copy| state.allocator.free(copy);
    if (copied) |copy| own.pixels = copy;
    const Now = struct {
        state: *Context2D,
        source: *const image_sources.ImageSource,
        from: *const [4]f64,
        to: *const [4]f64,

        fn paint(self: @This(), onto: *image_sources.OutputBitmap) error{OutOfMemory}!void {
            var painter: canvas_drawing.Painter = try .init(self.state.allocator, onto);
            defer painter.deinit();
            return painter.drawImage(self.state, self.source, self.from, self.to);
        }
    };
    return bitmap.paintNow(own.space, Now{ .state = state, .source = &own, .from = &from, .to = &to }, Now.paint);
}

// ---------------------------------------------------------------------------
// Context lost steps (HTML 8.1.7.3 step 13)
// ---------------------------------------------------------------------------

const LostEntry = struct {
    document: same_object.Link,
    context: same_object.Link,
};

/// Per-Browser supplement holding 2D rendering contexts whose backing storage
/// was detected as lost since the last rendering opportunity. Created lazily
/// only when `markContextLost` is called; `runContextLostSteps` is strictly
/// read-only when empty (0 allocations on idle frames).
pub const PendingLost = struct {
    allocator: Allocator,
    entries: std.ArrayListUnmanaged(LostEntry) = .empty,

    pub fn init(allocator: Allocator) PendingLost {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *PendingLost) void {
        self.entries.deinit(self.allocator);
    }
};

/// Record that `context` (a `CanvasRenderingContext2D` or
/// `OffscreenCanvasRenderingContext2D` associated with `document`) has lost
/// its backing storage, and request a rendering opportunity so HTML 8.1.7.3
/// step 13 runs the context lost steps for it.
///
/// Note (`needs-renderer`): headless Crane keeps CPU bitmaps in
/// `image_sources.OutputBitmap` with no GPU/driver backing storage, so no
/// context spontaneously loses backing storage without a renderer/host
/// reporting it through this entry point.
pub fn markContextLost(document: *runtime.Instance, context: *runtime.Instance) void {
    const scope = runtime.BrowserScope.ofInstance(document);
    const pending = scope.of(PendingLost) catch return;
    const doc_link = same_object.Link.to(document);
    const ctx_link = same_object.Link.to(context);
    for (pending.entries.items) |item| {
        if (item.document.instance == doc_link.instance and
            item.document.generation == doc_link.generation and
            item.context.instance == ctx_link.instance and
            item.context.generation == ctx_link.generation)
        {
            update_the_rendering.requestFrame(document);
            return;
        }
    }
    pending.entries.append(pending.allocator, .{ .document = doc_link, .context = ctx_link }) catch return;
    update_the_rendering.requestFrame(document);
}

/// Read-only: whether `document` has any 2D contexts pending step 13.
pub fn hasPendingContextLost(document: *runtime.Instance) bool {
    const pending = runtime.BrowserScope.ofInstance(document).existing(PendingLost) orelse return false;
    const gen = runtime.SlabAllocator.generationOf(document);
    for (pending.entries.items) |item| {
        if (item.document.instance == document and item.document.generation == gen) return true;
    }
    return false;
}

/// HTML 8.1.7.3 step 13: "For each doc of docs, if the user agent detects
/// that the backing storage associated with a CanvasRenderingContext2D or an
/// OffscreenCanvasRenderingContext2D, context, has been lost, then it must
/// run the context lost steps for each such context."
/// Read-only when no context is pending (0 allocations).
pub fn runContextLostSteps(document: *runtime.Instance, frame: update_the_rendering.Frame) void {
    _ = frame;
    const pending = runtime.BrowserScope.ofInstance(document).existing(PendingLost) orelse return;
    if (pending.entries.items.len == 0) return;

    const doc_link = same_object.Link.to(document);
    var batch: std.ArrayListUnmanaged(same_object.Link) = .empty;
    defer batch.deinit(pending.allocator);

    var i: usize = 0;
    while (i < pending.entries.items.len) {
        const item = pending.entries.items[i];
        if (!item.document.isLive()) {
            _ = pending.entries.orderedRemove(i);
            continue;
        }
        if (item.document.instance == doc_link.instance and item.document.generation == doc_link.generation) {
            _ = pending.entries.orderedRemove(i);
            batch.append(pending.allocator, item.context) catch continue;
            continue;
        }
        i += 1;
    }
    if (batch.items.len == 0) return;

    var doc_hold: node_holds.TaskHold = .{};
    doc_hold.take(document);
    defer doc_hold.release();

    for (batch.items) |ctx_link| {
        if (doc_hold.get() == null) break;
        if (!ctx_link.isLive()) continue;
        const context = ctx_link.instance;
        const state = stateOf(context) orelse continue;

        // 13.1. Let canvas be context's canvas attribute (CanvasRenderingContext2D)
        //       or associated OffscreenCanvas (OffscreenCanvasRenderingContext2D).
        const canvas = canvasOf(context) orelse continue;
        const canvas_link = same_object.Link.to(canvas);
        const width = state.bitmap.width;
        const height = state.bitmap.height;

        // 13.2. Set context's context lost to true.
        state.context_lost = true;

        // 13.3. Reset the rendering context to its default state given context.
        state.clearBitmap();
        state.reset();

        // 13.4. Let shouldRestore be the result of firing an event named
        //       contextlost at canvas, with cancelable initialized to true.
        const should_restore = dispatchCanvasEvent(canvas, "contextlost", true);

        // 13.5. If shouldRestore is false, then abort these steps.
        if (!should_restore) continue;

        // Revalidate after script ran in step 13.4.
        if (!ctx_link.isLive() or !canvas_link.isLive()) continue;
        const live_state = stateOf(context) orelse continue;

        // 13.6. Attempt to restore context by creating a backing storage
        //       using context's attributes and associating them with context.
        //       If this fails, then abort these steps.
        live_state.bitmap.resize(width, height);

        // 13.7. Set context's context lost to false.
        live_state.context_lost = false;

        // 13.8. Fire an event named contextrestored at canvas.
        _ = dispatchCanvasEvent(canvas_link.instance, "contextrestored", false);
    }
}

/// The font style source object of `context` (4.12.5.1.5) where that is an
/// element: its canvas.
pub fn elementOf(context: *runtime.Instance) ?*runtime.Instance {
    if (context.stateAs(interfaces.CanvasRenderingContext2D.State) == null) return null;
    return interfaces.CanvasRenderingContext2D.get_canvas(context) catch null;
}

fn canvasOf(context: *runtime.Instance) ?*runtime.Instance {
    if (std.mem.eql(u8, context.vtable.name, "CanvasRenderingContext2D")) {
        return interfaces.CanvasRenderingContext2D.get_canvas(context) catch null;
    }
    if (std.mem.eql(u8, context.vtable.name, "OffscreenCanvasRenderingContext2D")) {
        return interfaces.OffscreenCanvasRenderingContext2D.get_canvas(context) catch null;
    }
    return null;
}

fn dispatchCanvasEvent(target: *runtime.Instance, comptime event_name: []const u8, cancelable: bool) bool {
    if (!target.ctx.hasEngine()) return true;
    const event = interfaces.Event.call_constructor(
        target.ctx,
        runtime.DOMString.initInterned(event_name),
        webidl.Opt(dictionaries.EventInit).passed(.{ .bubbles = false, .cancelable = cancelable }),
    ) catch return true;
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    return fire_event.dispatchTrusted(target, event) catch true;
}

test "parseColor quantizes to 8-bit sRGB with 8-bit alpha; serializeColor is HTML-compatible" {
    const allocator = std.testing.allocator;
    const red = parseColor("red").?;
    try std.testing.expectEqual(Color{ .r = 255, .g = 0, .b = 0, .a = 255 }, red);
    const opaque_text = try serializeColor(allocator, red);
    defer allocator.free(opaque_text);
    try std.testing.expectEqualStrings("#ff0000", opaque_text);
    const translucent = parseColor("rgba(0, 0, 255, 0.3)").?;
    try std.testing.expectEqual(@as(u8, 77), translucent.a);
    const translucent_text = try serializeColor(allocator, translucent);
    defer allocator.free(translucent_text);
    try std.testing.expectEqualStrings("rgba(0, 0, 255, 0.3)", translucent_text);
    try std.testing.expect(parseColor("not a color") == null);
    try std.testing.expectEqual(Color.black, parseColor("currentcolor").?);
}

test "fillRect paints whole pixels exactly and a half-covered pixel at half alpha" {
    const allocator = std.testing.allocator;
    var state = Context2D.init(allocator);
    defer state.deinit();
    state.bitmap.resize(3, 1);
    state.drawing.fill_style = .{ .color = .{ .r = 255, .g = 0, .b = 0, .a = 255 } };
    try fillRect(&state, 0, 0, 1.5, 1);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 128, 0, 0, 128, 0, 0, 0, 0 }, try state.bitmap.painted());
    // A negative size draws on the other side of the corner.
    try fillRect(&state, 3, 1, -1, -1);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, (try state.bitmap.painted())[8..12]);
}

test "clearRect clears what it covers; strokeRect traces the rectangle's outline" {
    const allocator = std.testing.allocator;
    var state = Context2D.init(allocator);
    defer state.deinit();
    state.bitmap.resize(4, 4);
    try fillRect(&state, 0, 0, 4, 4);
    try clearRect(&state, 1, 1, 2, 2);
    const filled = try state.bitmap.painted();
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255 }, filled[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, filled[(1 * 4 + 1) * 4 ..][0..4]);
    try clearRect(&state, 0, 0, 4, 4);
    // A 1-wide stroke of the rectangle (0.5, 0.5)-(3.5, 3.5) covers the
    // edge pixels exactly and leaves the middle.
    try strokeRect(&state, 0.5, 0.5, 3, 3);
    const traced = try state.bitmap.painted();
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255 }, traced[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, traced[(1 * 4 + 1) * 4 ..][0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255 }, traced[(3 * 4 + 3) * 4 ..][0..4]);
}

test "what a bitmap has nobody makes before it is asked for, and what is cleared or covered whole is forgotten" {
    const allocator = std.testing.allocator;
    var state = Context2D.init(allocator);
    defer state.deinit();
    state.bitmap.resize(4, 4);
    try std.testing.expect(state.bitmap.isTransparent());
    const drawing = &state.bitmap.drawing;
    // Part of nothing is cleared.
    try clearRect(&state, 1, 1, 2, 2);
    try std.testing.expect(drawing.isEmpty());
    try (canvas_path.Builder{ .allocator = allocator, .path = &state.path }).arc(2, 2, 1, 0, 6, false);
    try fill(&state, null, ._nonzero_);
    try stroke(&state, null);
    // The circle is there once, for both of them.
    try std.testing.expectEqual([2]usize{ 2, 1 }, [2]usize{ drawing.ops.items.len, drawing.paths.items.len });
    try std.testing.expectEqual(0, state.bitmap.pixels.len);
    // Not all of it, and then all of it.
    try clearRect(&state, 0, 0, 4, 3);
    try std.testing.expectEqual(3, drawing.ops.items.len);
    state.drawing.transform = state.drawing.transform.scale(2, 2);
    try clearRect(&state, 0, 0, 2, 2);
    try std.testing.expect(drawing.isEmpty() and state.bitmap.isTransparent());
    try fill(&state, null, ._nonzero_);
    try fillRect(&state, -1, -1, 9, 9);
    try std.testing.expectEqual(1, drawing.ops.items.len);
    // One that lets something through covers nothing, and a clip leaves some as it is.
    state.drawing.fill_style = .{ .color = .{ .r = 9, .g = 9, .b = 9, .a = 254 } };
    try fillRect(&state, -1, -1, 9, 9);
    try state.clip(state.path.commands.items, ._nonzero_);
    try clearRect(&state, -1, -1, 9, 9);
    try std.testing.expectEqual(3, drawing.ops.items.len);
    try std.testing.expectEqual(0, state.bitmap.pixels.len);
    // An opaque one is black, whatever is cleared.
    state.reset();
    state.settings.alpha = false;
    state.clearBitmap();
    try clearRect(&state, 0.5, 0.5, 2, 2);
    for (std.mem.bytesAsSlice([4]u8, try state.bitmap.painted())) |pixel| try std.testing.expectEqual([4]u8{ 0, 0, 0, 255 }, pixel);
}

test "a list that grows without end is painted" {
    const allocator = std.testing.allocator;
    var state = Context2D.init(allocator);
    defer state.deinit();
    state.bitmap.resize(2, 1);
    var longest: usize = 0;
    for (0..40_000) |i| {
        state.drawing.fill_style = .{ .color = .{ .r = @truncate(i), .g = @truncate(i >> 8), .b = 0, .a = 255 } };
        try fillRect(&state, 1, 0, 1, 1);
        longest = @max(longest, state.bitmap.drawing.ops.items.len);
    }
    try std.testing.expect(longest < 1 << 14);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 39_999 & 255, 39_999 >> 8, 0, 255 }, try state.bitmap.painted());
}

test "a colour and a font that were set before are known, and what is none changes nothing" {
    const allocator = std.testing.allocator;
    var state = Context2D.init(allocator);
    defer state.deinit();
    for ([_][]const u8{ "red", "red", "", "rgba(0, 0, 255, 0.3)", "no colour", "rgba(0, 0, 255, 0.3)", "#ff0000", "red", "RED" }) |text| {
        const before = state.drawing.fill_style.color;
        try state.setColor(.fill, text, null);
        try std.testing.expectEqual(parseColor(text) orelse before, state.drawing.fill_style.color);
    }
    for ([_][]const u8{ "12px serif", "bold 9px/2 Arial", "12px serif", "", "12 serif", "italic 1in x", "12px serif", "10px sans-serif", "2px a", "3px a", "4px a", "12px serif" }) |text| {
        var is_relative = false;
        const font = try parseFont(allocator, text, null, &is_relative);
        defer if (font) |own| allocator.free(own);
        try state.setFont(text, null);
        if (font) |own| try std.testing.expectEqualStrings(own, state.drawing.font orelse DrawingState.initial_font);
    }
}

test "a colour and a font that were set a moment ago are not parsed again (GitHub #2003)" {
    const allocator = std.testing.allocator;
    var state = Context2D.init(allocator);
    defer state.deinit();
    for (0..50) |_| {
        for ([_][]const u8{ "#36c", "red", "rgba(75, 192, 192, 0.2)", "hsl(10 50% 50%)" }) |text| {
            try state.setColor(.fill, text, null);
            try state.setColor(.stroke, text, null);
            try state.setShadowColor(text, null);
        }
        for ([_][]const u8{ "12px sans-serif", "italic 20px Arial" }) |text| try state.setFont(text, null);
    }
    try std.testing.expectEqual(4 + 2, state.parses);
    try std.testing.expectEqualStrings("italic 20px Arial", state.drawing.font.?);
    // What depends on the canvas's own style is read each time: it may be another one now.
    const before = state.parses;
    for (0..3) |_| for ([_][]const u8{ "currentcolor", "CanvasText", "color-mix(in srgb, currentcolor, red)" }) |text| try state.setColor(.fill, text, null);
    try std.testing.expectEqual(before + 9, state.parses);
    // One that is none changes nothing, however often it is asked for.
    try state.setColor(.fill, "red", null);
    try state.setColor(.fill, "reddish", null);
    try std.testing.expectEqual(Color{ .r = 255, .g = 0, .b = 0, .a = 255 }, state.drawing.fill_style.color);
}

test "a colour and a font that are said by an element are none where there is no element" {
    const allocator = std.testing.allocator;
    var state = Context2D.init(allocator);
    defer state.deinit();
    try state.setColor(.fill, "red", null);
    try state.setFont("17px Arial", null);
    for ([_][]const u8{ "rgb(calc(1em / 1px) 0 0)", "color(srgb calc(1EM / 1px) 0 0)", "color-mix(in srgb, blue calc(1% * random(1, 50)), red)" }) |text| try state.setColor(.fill, text, null);
    for ([_][]const u8{ "calc(10px * sibling-index()) serif", "calc(1px * Sibling-Count()) serif" }) |text| try state.setFont(text, null);
    try std.testing.expectEqual(Color{ .r = 255, .g = 0, .b = 0, .a = 255 }, state.drawing.fill_style.color);
    try std.testing.expectEqualStrings("17px Arial", state.drawing.font.?);
    // All the others are what they are without one too, and a text that ends too early is ended.
    for ([_][]const u8{ "rgb(0, 255, 0", "color-mix(in srgb, #0f0, #0f0)", "rgb(from #0f0 r g b)", "rgb(from lime r g b / alpha)", "color(srgb 0 1 0)" }) |text| {
        try state.setColor(.fill, "red", null);
        try state.setColor(.fill, text, null);
        const color = state.drawing.fill_style.color;
        try std.testing.expectEqual([4]u8{ 0, 255, 0, 255 }, [4]u8{ color.r, color.g, color.b, color.a });
    }
}

test "a picture with more colours than the canvas's space keeps them where the canvas has numbers beyond its own" {
    const allocator = std.testing.allocator;
    var state = Context2D.init(allocator);
    defer state.deinit();
    state.settings.color_type = ._float16_;
    state.bitmap.resize(4, 1);
    state.clearBitmap();
    state.drawing.fill_style = .{ .color = .{ .r = 10, .g = 20, .b = 30, .a = 255 } };
    try fillRect(&state, 0, 0, 1, 1);
    // The red of display-p3, all of it and half of it.
    const red = [_]u8{ 255, 0, 0, 255, 255, 0, 0, 128 };
    const source: image_sources.ImageSource = .{ .width = 2, .height = 1, .pixels = &red, .alpha = .straight, .space = .display_p3, .origin_clean = true };
    try drawImage(&state, source, .{ 0, 0, 2, 1 }, .{ 1, 0, 2, 1 });
    var bytes: [4][4]u8 = undefined;
    try state.bitmap.read(0, 0, 4, .{ .bytes = &bytes }, .display_p3);
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 255 }, bytes[1]);
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 128 }, bytes[2]);
    // What it is not on is as it was, and each colour is also the nearest one that the canvas has a byte for.
    try state.bitmap.read(0, 0, 4, .{ .bytes = &bytes }, .srgb);
    try std.testing.expectEqual([4][4]u8{ .{ 10, 20, 30, 255 }, .{ 255, 0, 0, 255 }, .{ 255, 0, 0, 128 }, .{ 0, 0, 0, 0 } }, bytes);
    var halves: [4][4]f16 = undefined;
    try state.bitmap.read(0, 0, 4, .{ .halves = &halves }, .srgb);
    try std.testing.expect(halves[1][0] > 1.09 and halves[1][1] < -0.2);
}

test "save and restore carry the matrix and the clipping region; reset ends both and empties the path" {
    const allocator = std.testing.allocator;
    var state = Context2D.init(allocator);
    defer state.deinit();
    state.drawing.transform = state.drawing.transform.scale(2, 2);
    var path: canvas_path.Path = .{};
    defer path.deinit(allocator);
    try (canvas_path.Builder{ .allocator = allocator, .path = &path }).rect(0, 0, 5, 5);
    try state.clip(path.commands.items, ._nonzero_);
    const first_clip = state.drawing.clip.?;
    try state.save();
    // The saved state shares the region; a further clip() chains onto it.
    try std.testing.expectEqual(first_clip, state.stack.items[0].clip.?);
    try state.clip(path.commands.items, ._evenodd_);
    try std.testing.expectEqual(first_clip, state.drawing.clip.?.parent.?);
    state.drawing.transform = state.drawing.transform.translate(1, 1);
    state.restore();
    try std.testing.expectEqual(first_clip, state.drawing.clip.?);
    try std.testing.expectEqual(canvas_path.Transform{ .a = 2, .d = 2 }, state.drawing.transform);
    // reset(): the path emptied, the region and the matrix back to their
    // initial values.
    try (canvas_path.Builder{ .allocator = allocator, .path = &state.path }).moveTo(1, 1);
    try state.save();
    state.reset();
    try std.testing.expect(!state.path.hasSubpaths());
    try std.testing.expect(state.drawing.clip == null);
    try std.testing.expect(state.drawing.transform.isIdentity());
    try std.testing.expectEqual(@as(usize, 0), state.stack.items.len);
}

test "addColorStop places stops by offset, equal offsets in the order added" {
    const allocator = std.testing.allocator;
    var stops: std.ArrayList(ColorStop) = .empty;
    defer stops.deinit(allocator);
    const red = parseColor("red").?;
    const green = parseColor("lime").?;
    const blue = parseColor("blue").?;
    try placeStop(allocator, &stops, .{ .offset = 1, .color = red });
    try placeStop(allocator, &stops, .{ .offset = 0.5, .color = green });
    try placeStop(allocator, &stops, .{ .offset = 0.5, .color = blue });
    try placeStop(allocator, &stops, .{ .offset = 0, .color = red });
    try std.testing.expectEqual(@as(usize, 4), stops.items.len);
    try std.testing.expectEqual(@as(f64, 0), stops.items[0].offset);
    try std.testing.expectEqual(green, stops.items[1].color);
    try std.testing.expectEqual(blue, stops.items[2].color);
    try std.testing.expectEqual(@as(f64, 1), stops.items[3].offset);
}

test "createPattern's repetition: the four values, the empty string, nothing else" {
    try std.testing.expectEqual(Repetition.repeat, parseRepetition("").?);
    try std.testing.expectEqual(Repetition.repeat_x, parseRepetition("repeat-x").?);
    try std.testing.expectEqual(Repetition.no_repeat, parseRepetition("no-repeat").?);
    try std.testing.expect(parseRepetition("Repeat") == null);
    try std.testing.expect(parseRepetition("repeat ") == null);
}
