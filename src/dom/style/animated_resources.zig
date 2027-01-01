//! What the effects of animations bring to the styles of a document that these have not by themselves: images, the documents that SVG
//! references name, and faces of web fonts (GitHub #1327).
//!
//! CSS Values 4 4.5.4 fetches a style image when a style that uses it applies, and Web Animations 1 5.4.5 makes an effect's value
//! the property's for as long as it is in effect. resource_loading looks at the elements whose style, texts or value became
//! another, and every way to that tells it (`State.touch`). An animation's time is a way that tells nobody: no style is made as it
//! moves, until somebody reads one. So each rendering opportunity touches the elements here whose effects may bring something and
//! have moved since the last look (`look`), and, once more, each that has no such effect any more, whose own style shows again.
//! What is below such an element is looked at too where the element hands down another value, or is displayed and was not.
//!
//! Whether an effect may bring something is known of its keyframes once (`broughtBy`): by the properties that they name and the
//! texts of their values. One of opacity or of a transform may not, and nothing is read for it. The browsers mark the target's
//! style at each frame, whatever moves in it (Blink's KeyframeEffect::ApplyEffects, Gecko's EffectCompositor::RequestRestyle,
//! WebKit's KeyframeEffect::invalidate), and load the images where the style is made (StyleResolver::ResolveStyle); what they can
//! leave to a compositor costs them no style. Nobody draws here: on one page 226 elements turned and faded without end, and
//! making their styles to find no image in them was 78 % of each frame (GitHub #1322).
const std = @import("std");
const Allocator = std.mem.Allocator;
const css = @import("css");
const runtime = @import("runtime");
const hooks = @import("hooks.zig");
const model = @import("../animations/model.zig");
const effect_stack = @import("../animations/effect_stack.zig");
const animation_registry = @import("../animations/registry.zig");
const resource_loading = @import("resource_loading.zig");
const instance_bridge = @import("../instance_bridge.zig");

const State = resource_loading.State;
const Longhand = css.properties.Longhand;
const LonghandSet = std.EnumSet(Longhand);
const ComputedStyle = css.computed_style.ComputedStyle;
const Brings = @import("../animations/keyframes.zig").Brings;

/// Whose values name images and documents: what resource_loading's `selectStyleResources` and `selectSvgReferences` read of a style.
const naming_images: LonghandSet = .initMany(&.{
    .background_image, .shape_outside, .border_image_source, .list_style_image, .cursor,
    .content,          .fill,          .stroke,              .marker_start,     .marker_mid,
    .marker_end,       .clip_path,     .filter,              .mask_image,
});

/// What a face is chosen by, and which texts are shown (font_loading `UsedFonts`).
const choosing_fonts: LonghandSet = .initMany(&.{ .font_family, .font_weight, .font_style, .font_width, .content, .content_visibility });

/// Those of the two that a child has from its parent.
const handed_down = [_]Longhand{
    .list_style_image, .cursor, .fill, .stroke, .marker_start, .marker_mid, .marker_end, .font_family, .font_weight, .font_style, .font_width,
};

/// Whether a value of `l` can bring anything to a style that is fetched for it, or that the texts are looked through for: of no other have the keyframes to be read (`broughtBy`).
pub fn mayBringAnything(l: Longhand) bool {
    return l == .display or naming_images.contains(l) or choosing_fonts.contains(l);
}

/// What `effect`'s keyframes can bring to a style. Kept with them: they are complete when an effect has them.
fn broughtBy(effect: *model.Effect) Brings {
    const list = &effect.keyframes;
    if (list.brings) |known| return known;
    var out: Brings = .{};
    // One whose image does not wait for the element's custom properties.
    var named = false;
    for (list.frames.items) |*frame| for (frame.properties.items) |property| {
        // The value under the effect (css_animations.isImplicit).
        if (property.value.len == 0) continue;
        if (std.mem.startsWith(u8, property.name, "--")) {
            // It may name what a property of any element takes from it: an image, a family, whether there is a box.
            if (isOfNumbers(property.value)) out.numbers = true else {
                out.names = true;
                named = true;
                out.images = true;
                out.fonts = true;
                out.boxes = true;
            }
            continue;
        }
        const longhands: []const Longhand = switch (css.properties.lookup(property.name) orelse continue) {
            .longhand => |*l| l[0..1],
            .shorthand => |s| s.longhands(),
        };
        for (longhands) |l| {
            // An element that gets a box shows its own images and texts, and those of what is in it.
            if (l == .display) {
                named = true;
                out.images = true;
                out.fonts = true;
                out.boxes = true;
            }
            if (choosing_fonts.contains(l)) out.fonts = true;
            if (naming_images.contains(l) and (resource_loading.mayHaveResources(property.value) or takesAnother(property.value))) {
                out.images = true;
                if (!asksOnlyNames(property.value)) named = true;
            }
        }
    };
    out.images_by_name = out.images and !named;
    list.brings = out;
    return out;
}

/// Whether `value`, a custom property's, begins with a number or a colour: `90deg`, `50%`, `#fff`, `rgb(0 0 0)`, `calc(1px * 2)`.
fn isOfNumbers(value: []const u8) bool {
    if (resource_loading.mayHaveResources(value)) return false;
    var tokens = css.Tokenizer.init(value);
    while (true) switch (tokens.next().token_type) {
        .whitespace => {},
        .number, .dimension, .percentage, .hash, .function => return true,
        else => return false,
    };
}

/// Whether `value` is a CSS-wide keyword that may stand for a value of another declaration or of the parent.
fn takesAnother(value: []const u8) bool {
    return for ([_][]const u8{ "inherit", "unset", "revert", "revert-layer" }) |keyword| {
        if (std.ascii.eqlIgnoreCase(value, keyword)) break true;
    } else false;
}

/// Whether `value` names no image, and what may bring it one are var()s alone.
fn asksOnlyNames(value: []const u8) bool {
    if (resource_loading.namesResource(value) or takesAnother(value)) return false;
    var tokens = css.Tokenizer.init(value);
    while (true) {
        const token = tokens.next();
        switch (token.token_type) {
            .eof => return true,
            .function => if (css.substitution.functionId(token.value) != null and !css.tokenizer.nameEql(token.value, "var")) return false,
            // (`var(--a, inherit)`; and a name that is not written as it is.)
            .ident => if (takesAnother(token.value) or std.mem.indexOfScalar(u8, token.value, '\\') != null) return false,
            else => {},
        }
    }
}

/// Whether a var() in the values of `effect`, which `asksOnlyNames`, stands for an image or for what may be given one, on an element
/// whose custom properties are `style`'s.
fn nameStandsForImage(effect: *model.Effect, style: *const ComputedStyle) bool {
    for (effect.keyframes.frames.items) |*frame| for (frame.properties.items) |property| {
        var tokens = css.Tokenizer.init(property.value);
        var in_var = false;
        while (true) {
            const token = tokens.next();
            switch (token.token_type) {
                .eof => break,
                .function => in_var = css.tokenizer.nameEql(token.value, "var"),
                .whitespace, .left_paren => {},
                .ident => {
                    if (in_var) if (style.customValue(token.value)) |text| if (resource_loading.mayHaveResources(text.bytes)) return true;
                    in_var = false;
                },
                else => in_var = false,
            }
        }
    };
    return false;
}

fn mayBring(effect: *model.Effect) bool {
    const brings = broughtBy(effect);
    return brings.images or brings.fonts;
}

fn movesNumbers(effect: *model.Effect) bool {
    return broughtBy(effect).numbers;
}

/// Whether `effect` may bring something that `document` looks for, whose element is in it.
fn concerns(effect: *model.Effect, document: *runtime.Instance, fonts: bool) bool {
    const brings = broughtBy(effect);
    if (!brings.images and !(brings.fonts and fonts)) return false;
    return isIn(effect.targetElement() orelse return false, document);
}

fn isIn(element: *runtime.Instance, document: *runtime.Instance) bool {
    return resource_loading.isElementIn(instance_bridge.getNodeBase(element) orelse return false, document);
}

/// Whether an effect moves numbers of a custom property in `document`: a face that its elements come to need by one
/// (`font-weight: var(--w)`) is asked for when something else touches them, and no selection is held to it.
pub fn numbersMove(document: *runtime.Instance) bool {
    var effects = effect_stack.applying(document.ctx, &movesNumbers, false) orelse return false;
    while (effects.next()) |effect| if (isIn(effect.targetElement() orelse continue, document)) return true;
    return false;
}

/// The elements of a document that an effect brings something to, as the last look found them. A resource_loading State's.
pub const Looked = struct {
    elements: std.AutoArrayHashMapUnmanaged(*runtime.Instance, One) = .empty,
    /// The revision of the tab's effects then (Registry.values_revision).
    revision: u64 = 0,
    /// One moved that may ask for no frame of its own (`moved`).
    waits: bool = false,

    const One = struct {
        /// The element may be gone.
        generation: u64,
        /// Where its effects are, and where they were at the last look, each as one number.
        now: u64 = 0,
        then: u64 = 0,
        applies: bool = false,
        /// What its effects may bring is an image that a var() stands for, and no var() of them stood for one at the last look: they bring
        /// nothing for as long as the element's custom properties are those of `style`.
        by_name: bool = false,
        stands_for_none: bool = false,
        /// Its style at the last look, a reference on it: what it handed down then.
        style: ?*ComputedStyle = null,

        fn letGo(self: *One) void {
            if (self.style) |style| style.release();
            self.style = null;
        }
    };

    pub fn deinit(self: *Looked, allocator: Allocator) void {
        for (self.elements.values()) |*one| one.letGo();
        self.elements.deinit(allocator);
    }
};

/// The values of `effect`, whose element is in `document`, are others, or none any more (dom.animations.registry `targetMoves`). What
/// it brings is looked at in the next frame: one that runs asks for its frames, and one that is paused, filled or over does not.
/// `by_time`: it is somewhere else in its iteration, which its place says (`Looked.One.now`), and is what it was.
pub fn moved(document: *runtime.Instance, effect: *model.Effect, by_time: bool) void {
    const engine = hooks.engineOf(document) orelse return;
    // Where its element comes to have no box, what runs below that ends (CSS Animations 2 2.1; CSS Transitions 2 3), and what is there
    // begins where it comes to have one. The update of the styles goes there for changes of the document alone, and this is none.
    // (It was the look for pictures below such an element that made the styles which found it.)
    if (broughtBy(effect).boxes) if (effect.targetElement()) |element| @import("invalidation.zig").boxMayGo(element, engine);
    const known = if (engine.resourceState()) |state| state.animated.elements.count() != 0 else false;
    if (!known and !mayBring(effect)) return;
    const state = engine.ensureResourceState(document) catch return;
    if (!by_time) state.animated.waits = true;
    state.ask();
}

/// Whether the effects that may bring `document` something have moved since the last look, where nothing else is looked for.
pub fn isDue(document: *runtime.Instance) bool {
    const registry = animation_registry.of(document.ctx) orelse return false;
    const state = (hooks.engineOf(document) orelse return false).resourceState();
    if (state) |known| {
        if (known.animated.revision == registry.values_revision) return false;
        if (known.animated.elements.count() != 0) return true;
    }
    const fonts = if (state) |known| known.font_interested else false;
    var effects = effect_stack.applying(document.ctx, &mayBring, false) orelse return false;
    while (effects.next()) |effect| if (concerns(effect, document, fonts)) return true;
    return false;
}

/// Touches each element of the document of `state` that an effect brings something else to than at the last look, and what is below
/// it where it hands that down.
pub fn look(state: *State) Allocator.Error!void {
    const looked = &state.animated;
    // Told of a change: of what, its place in the iteration need not say (other keyframes).
    const told = looked.waits;
    looked.waits = false;
    const registry = animation_registry.of(state.document.ctx) orelse return;
    // (Names that an effect moves are others in each frame, of its element and of what is in it.)
    var names_move = false;
    for (looked.elements.values()) |*one| {
        one.applies = false;
        one.now = 0;
        one.by_name = true;
    }
    if (effect_stack.applying(state.document.ctx, &mayBring, false)) |all| {
        var effects = all;
        while (effects.next()) |effect| {
            if (!concerns(effect, state.document, state.font_interested)) continue;
            // From here on the page looks for images, as one with an image in a sheet.
            if (broughtBy(effect).images and !state.css_interested) {
                state.css_interested = true;
                state.touchAll();
            }
            const brings = broughtBy(effect);
            names_move = names_move or brings.names;
            const element = effect.targetElement().?;
            const generation = runtime.SlabAllocator.generationOf(element);
            const slot = try looked.elements.getOrPut(state.allocator, element);
            const one = slot.value_ptr;
            if (slot.found_existing and one.generation != generation) one.letGo();
            if (!slot.found_existing or one.generation != generation) one.* = .{ .generation = generation, .by_name = true };
            one.applies = true;
            one.by_name = one.by_name and brings.images_by_name and effect.pseudo == null and !(brings.fonts and state.font_interested);
            one.now = whereIs(effect, one.now);
        }
    }
    looked.revision = registry.values_revision;
    var i: usize = 0;
    while (i < looked.elements.count()) {
        const element = looked.elements.keys()[i];
        const one = &looked.elements.values()[i];
        const here = runtime.SlabAllocator.generationOf(element) == one.generation and isIn(element, state.document);
        if (here and (told or !one.applies or one.style == null or one.now != one.then) and (told or names_move or !bringsNone(element, one))) try touch(state, element, one);
        if (here and one.applies) {
            one.then = one.now;
            i += 1;
            continue;
        }
        one.letGo();
        looked.elements.swapRemoveAt(i);
    }
}

/// Whether the effects of `element` still bring nothing: what their var()s stand for is what it was at the last look. (The styles that a
/// change made stale were made again before this look, all but those of what is animated, whose custom properties no effect moves.) A page
/// of placeholders that shine from one of its colours to the other had each one's style made in every frame to look for an image (GitHub #1269).
fn bringsNone(element: *runtime.Instance, one: *const Looked.One) bool {
    if (!one.applies or !one.by_name or !one.stands_for_none) return false;
    const was = one.style orelse return false;
    const state = @import("element_style.zig").existingOf(element) orelse return false;
    const cached = if (state.cached) |*its| its else return false;
    return !cached.invalidated and cached.style.custom == was.custom and cached.style.custom_own == was.custom_own and cached.style.registered == was.registered;
}

/// Whether none of the effects on `element`, which `asksOnlyNames` all, has a var() that stands for an image there.
fn standForNone(element: *runtime.Instance, style: *const ComputedStyle) bool {
    for (effect_stack.effectsOf(element, null) orelse return false) |link| {
        const effect = @import("../animations/hooks.zig").effectOf(link.get() orelse continue) orelse continue;
        if (mayBring(effect) and nameStandsForImage(effect, style)) return false;
    }
    return true;
}

/// Where `effect` is in its iteration, as one number with that of the effects before it on its element.
fn whereIs(effect: *const model.Effect, before: u64) u64 {
    const timing = effect.computed();
    var hash = std.hash.Wyhash.init(before);
    std.hash.autoHash(&hash, @intFromPtr(effect));
    std.hash.autoHash(&hash, @as(u64, @bitCast(timing.progress orelse -1)));
    std.hash.autoHash(&hash, @as(u64, @bitCast(timing.current_iteration orelse -1)));
    return hash.final();
}

fn touch(state: *State, element: *runtime.Instance, one: *Looked.One) Allocator.Error!void {
    const engine = @import("engine.zig");
    const held = (try engine.computedStyle(element, null)) orelse return;
    defer held.release();
    // What runs below it ends with an effect that showed it.
    try engine.endBelowHidden(element);
    // Those below it had what it hands down without the effect before there was one.
    const before: ?*const ComputedStyle = one.style orelse baseOf(element);
    state.touch(element, if (before) |was| handsDownOther(was, held.style) else false);
    one.letGo();
    if (!one.applies) return;
    one.stands_for_none = one.by_name and standForNone(element, held.style);
    const style = @constCast(held.style);
    style.retain();
    one.style = style;
}

/// The style that `element` has without its effects; null where none applies.
fn baseOf(element: *runtime.Instance) ?*const ComputedStyle {
    const own = @import("element_style.zig").existingOf(element) orelse return null;
    return if (own.cached) |*cached| cached.base else null;
}

/// Whether what is below an element whose style was `a` and is `b` may have another image or another face for it.
fn handsDownOther(a: *const ComputedStyle, b: *const ComputedStyle) bool {
    if (a == b) return false;
    if (a.display().box != b.display().box) return true;
    if (!a.inheritedEqual(b)) for (handed_down) |l| if (!a.get(l).eql(b.get(l))) return true;
    return a.custom != b.custom and !css.custom_properties.CustomProperties.eql(a.custom, b.custom);
}
