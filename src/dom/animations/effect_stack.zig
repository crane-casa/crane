//! The effect stack of an element (Web Animations 1 5.4): which keyframe
//! effects apply to it, in composite order; their computed keyframes (5.3.3);
//! the effect value of each target property (5.3.4, effect_values.zig) folded
//! onto the underlying value (5.4.3-5.4.4); and the composited values as the
//! declarations the cascade's animation origin receives (5.4.5).
//!
//! Pulled, like the rest of style (src/dom/style/engine.zig): nothing here
//! runs per frame. The style engine asks when it resolves an element's
//! style and that element's key moved (`component`):
//! - `component(element, pseudo)` is 0 for an element no effect targets,
//!   and else the values revision since which its effects have the same
//!   values (`TargetIndex.Stack.since`) - so a frame moves only the keys of
//!   the elements whose animations move (their descendants follow through the
//!   parent's style serial), never the whole document's, nor those of an
//!   element whose animations stand still.
//! - `animatedBlock` evaluates the stack over the element's base style.
//!
//! Computed keyframe values come from THE cascade: the caller's `Cascader`
//! cascades a keyframe's declarations (keyframes.Keyframe.declarations) above
//! every origin on this element, and each declared longhand's computed value
//! is read back - "compute a property value" (5.3.2) with exactly the
//! declarations' own var(), em, inherit, revert and logical mapping.
//!
//! Engines (designs only): Blink EffectStack::ActiveInterpolations and
//! StyleCascade::ApplyAnimations (core/animation, core/css/resolver); WebKit
//! KeyframeEffectStack and KeyframeEffect::setAnimatedPropertiesInStyle.
//!
//! Spec: https://drafts.csswg.org/web-animations-1/#combining-effects
const std = @import("std");
const builtin = @import("builtin");
const sorting = @import("sorting");
const dropping = @import("dropping");
const invariant = @import("invariant");
const runtime = @import("runtime");
const css = @import("css");
const model = @import("model.zig");
pub const Link = model.Link;
const hooks = @import("hooks.zig");
const registry_mod = @import("registry.zig");
const keyframes_mod = @import("keyframes.zig");
const effect_values = @import("effect_values.zig");
const layout_source = @import("../layout_source.zig");
const element_style = @import("../style/element_style.zig");
const hot = invariant.hot;
const work_counts = @import("../work_counts.zig");

const Allocator = std.mem.Allocator;
const Value = css.style_values.Value;
const Longhand = css.properties.Longhand;
const ComputedStyle = css.computed_style.ComputedStyle;
const DeclarationBlock = css.declarations.DeclarationBlock;
const interpolation = css.interpolation;

/// The caller's cascade of the element being resolved.
pub const Cascader = struct {
    context: *anyopaque,
    /// The element's style with `block` cascaded above every origin (the
    /// transition origin's level): the computed keyframe values. OWNED.
    /// `under`, when given, is cascaded at the animation origin (the first
    /// round's composited values). `tree_scope` is `block`'s declarations'
    /// tree scope (model.Effect.tree_scope): tree-scoped names in them
    /// resolve there (GH #609).
    cascadeAbove: *const fn (context: *anyopaque, under: ?*const DeclarationBlock, block: *const DeclarationBlock, tree_scope: u64) Allocator.Error!*ComputedStyle,
};

// ============================================================================
// The target index (per values revision)
// ============================================================================

/// The effects that apply to each target, rebuilt the first time a style
/// read asks after the values revision moved. OWNED by the Registry.
pub const TargetIndex = struct {
    revision: u64 = 0,
    map: std.AutoHashMapUnmanaged(Key, Stack) = .empty,
    /// Targets leave `map` as their animations end (`finish`): the
    /// tombstones they leave are bounded before each insert
    /// (src/infra/tombstones.zig).
    guard: @import("infra").tombstones.TombstoneGuard = .{},
    /// Every target's address (storage kept like the lists'), for a style
    /// read of an element no effect targets: while there are at most
    /// `scan_max`, a scan answers before the map hashes a key (every
    /// lineage entry of every read asks).
    addresses: std.ArrayListUnmanaged(usize) = .empty,
    /// The effects that were given something since `revision`, where nothing else has moved: their targets
    /// alone are built again (`buildGiven`). A style change that starts a hundred transitions reads the index after each, and
    /// went through every animation of the tab each time (GitHub #1543).
    given: std.ArrayListUnmanaged(model.Link) = .empty,
    /// Something else has moved, or may have: every target is built again.
    whole: bool = true,
    /// The Browser's activity epoch (runtime.BrowserScope.activity_epoch) when every target was built. The timeline of a document that is
    /// not fully active has no time, so none of its effects applies, and nothing is said of each of them.
    activity: u64 = 0,

    /// `pseudo`: of a pseudo-element in the tree of a view transition, by its name; 0 for an element with all others of its own. The document element has four of those for each name, most of them with an
    /// animation, and each that began made the styles of all the others be made again, and every animation of the tab be gone through: with fifty names a billion instructions.
    pub const Key = struct { address: usize, generation: u64, pseudo: u64 = 0 };

    /// The effects on one element and on its pseudo-elements, or on one of the tree of a view transition.
    pub const Stack = struct {
        /// Effects as generation-checked links: an effect collected since the
        /// index was built is skipped, never read.
        effects: std.ArrayListUnmanaged(model.Link) = .empty,
        /// What their values are made from (`madeFrom`), and the values revision
        /// since which that is the same.
        made_from: u64 = 0,
        since: u64 = 0,
        /// The part of `made_from` that the time does not move from one frame of an effect to the next.
        set: u64 = 0,
        /// Whether none of the effects that it had last makes anything of a box (`makesNothing`): so it is where there are none.
        made_nothing: bool = true,
        kept: Kept = .{},

        fn deinit(self: *Stack, allocator: Allocator) void {
            self.effects.deinit(allocator);
            self.kept.deinit(allocator);
        }
    };

    /// The computed keyframes (5.3.3) of the effects on an element, as long as nothing but their time moves: a style is made again of them
    /// and of the one that the element has without its effects (`moved`), and no rule of it is looked at (GitHub #1269). Blink keeps both
    /// so (ElementAnimations::BaseComputedStyle, and the interpolations of an InvalidatableInterpolation).
    pub const Kept = struct {
        /// The style without effects that they were computed over, which the element's own keeps (element_style.Cached.base): never read by this.
        base: ?*const ComputedStyle = null,
        /// `component` of the element's last style that was made of them.
        at: u64 = 0,
        /// `Stack.set` of the effects that they are of.
        set: u64 = 0,
        values: std.ArrayListUnmanaged(Of) = .empty,
        /// They are being computed (`resolveAnimated`).
        open: bool = false,

        const Of = struct { effect: *runtime.Instance, value: ComputedValue };

        fn clear(self: *Kept) void {
            for (self.values.items) |one| one.value.value.release();
            dropping.all(&self.values);
            self.base = null;
            self.open = false;
        }

        fn deinit(self: *Kept, allocator: Allocator) void {
            self.clear();
            self.values.deinit(allocator);
        }
    };

    const scan_max = 8;
    const given_max = 64;

    pub fn deinit(self: *TargetIndex, allocator: Allocator) void {
        var it = self.map.valueIterator();
        while (it.next()) |stack| stack.deinit(allocator);
        self.map.deinit(allocator);
        self.addresses.deinit(allocator);
        self.given.deinit(allocator);
        self.* = .{};
    }

    /// Any effect may be another than when the index was built: a time moved, or an animation let its effect go.
    pub fn moved(self: *TargetIndex) void {
        self.whole = true;
        dropping.all(&self.given);
    }

    /// `effect` was given something (`registry.effectChanged`), which moves its target and no other.
    pub fn give(self: *TargetIndex, allocator: Allocator, effect: *const model.Effect) void {
        if (self.whole) return;
        const animation = effect.animationModel() orelse return self.moved();
        // The order of a CSS animation is its place among the animation-names of its element, which moves with those of the others. (Those of one that has a key of its own are put in order with it.)
        if (animation.class == .css_animation and numberOf(effect.pseudo) == 0 or self.given.items.len == given_max) return self.moved();
        // Most is given to the one that is being started.
        if (self.given.getLastOrNull()) |last| if (last.instance == effect.instance) return;
        self.given.append(allocator, model.Link.to(effect.instance)) catch self.moved();
    }

    /// Time has moved `effect`, or may have: its place in the order stays.
    pub fn giveTime(self: *TargetIndex, allocator: Allocator, effect: *const model.Effect) void {
        if (self.whole) return;
        if (self.given.items.len == given_max) return self.moved();
        if (self.given.getLastOrNull()) |last| if (last.instance == effect.instance) return;
        self.given.append(allocator, model.Link.to(effect.instance)) catch self.moved();
    }

    /// A rebuild starts: every target's list empties and KEEPS its storage,
    /// so the frames of a running animation rebuild the index without
    /// allocating. A list freed and allocated again every frame shifted
    /// which buckets of its size class the WPT runner's DebugAllocator kept
    /// mapped (it never reuses a freed slot and unmaps a bucket with its
    /// last live slot), and the short-lived allocations of every style read
    /// of an UNANIMATED element then mapped and unmapped pages: about one
    /// extra page fault per getComputedStyle read beside one running
    /// animation (crane/r3-cost-one-spinner.html, +31%;
    /// tests/dom/r3_target_index_test.zig).
    pub fn begin(self: *TargetIndex) void {
        self.revision = 0;
        dropping.all(&self.addresses);
        var it = self.map.valueIterator();
        while (it.next()) |stack| dropping.all(&stack.effects);
    }

    /// `link` applies to the target `key` names.
    pub fn add(self: *TargetIndex, allocator: Allocator, key: Key, link: model.Link) Allocator.Error!void {
        self.guard.beforeInsert(&self.map);
        const entry = try self.map.getOrPut(allocator, key);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        try entry.value_ptr.effects.append(allocator, link);
        work_counts.add(.effects_indexed);
    }

    /// `key`'s target has no effect any more, and leaves with its storage.
    fn drop(self: *TargetIndex, allocator: Allocator, key: Key) void {
        const stack = self.map.getPtr(key) orelse return;
        stack.deinit(allocator);
        _ = self.map.remove(key);
        self.guard.noteRemoval(&self.map);
        if (std.mem.indexOfScalar(usize, self.addresses.items, key.address)) |at| _ = self.addresses.swapRemove(at);
    }

    /// The rebuild ends: each target's effects in composite order, and a
    /// target no effect applies to any more leaves with its storage.
    pub fn finish(self: *TargetIndex, allocator: Allocator, context: anytype, comptime lessThan: fn (@TypeOf(context), model.Link, model.Link) bool) Allocator.Error!void {
        var it = self.map.iterator();
        while (it.next()) |entry| {
            const effects = &entry.value_ptr.effects;
            if (effects.items.len != 0) {
                if (effects.items.len > 1) sorting.stable(model.Link, effects.items, context, lessThan);
                try self.addresses.append(allocator, entry.key_ptr.address);
                continue;
            }
            entry.value_ptr.deinit(allocator);
            // Removal leaves a tombstone and never rehashes: the iterator
            // goes on over the same slots.
            self.map.removeByPtr(entry.key_ptr);
            self.guard.noteRemoval(&self.map);
        }
    }

    /// The effects that apply to `key`'s target, in composite order; null
    /// when none does.
    pub fn effectsOf(self: *const TargetIndex, key: Key) ?[]const model.Link {
        return (self.stackOf(key) orelse return null).effects.items;
    }

    fn stackOf(self: *const TargetIndex, key: Key) ?*const Stack {
        if (self.map.count() == 0) return null;
        if (self.addresses.items.len <= scan_max) {
            for (self.addresses.items) |address| {
                if (address == key.address) break;
            } else return null;
        }
        const stack = self.map.getPtr(key) orelse return null;
        return if (stack.effects.items.len == 0) null else stack;
    }
};

/// 5.4.2: the effects in the stack - keyframe effects of animations whose
/// replace state is not removed, with a target, in effect.
fn applies(registry: *registry_mod.Registry, animation: *model.Animation, effect: *model.Effect) bool {
    if (!effect.keyframe_effect) return false;
    if (effect.targetElement() == null) return false;
    if (committing(registry, effect)) |commit| {
        // 6.4 "commit computed styles" steps 5.1-5.3: the partial stack - up
        // to and including the committing animation, which counts even when
        // removed - with the endpoint-inclusive active interval.
        if (animation != commit.animation and registry_mod.compositeOrderLessThan({}, commit.animation, animation)) return false;
        if (animation == commit.animation) return effect.computedWith(true).active_time != null;
        // (The stack that is copied is one of effects that are in effect, 5.4.2: one below that is over and keeps no value is not there at its end either.)
    }
    if (animation.replace_state == .removed) return false;
    return effect.isInEffect();
}

/// Whether `effect` is in the index: one that `applies`, and one that waits and makes something of its element's box even so (`animated`).
fn isIndexed(registry: *registry_mod.Registry, animation: *model.Animation, effect: *model.Effect) bool {
    return applies(registry, animation, effect) or (onlyWaits(effect) and mayApply(registry, animation, effect));
}

/// Whether `effect` `applies` once its time has come.
fn mayApply(registry: *registry_mod.Registry, animation: *model.Animation, effect: *model.Effect) bool {
    return effect.keyframe_effect and effect.targetElement() != null and animation.replace_state != .removed and committing(registry, effect) == null;
}

/// Whether `effect`, one of the index, gives its element no value yet.
fn onlyWaits(effect: *model.Effect) bool {
    return madeBy(effect).holds() and !effect.isInEffect() and effect.isCurrent();
}

/// What the properties that `effect` is on make of the box of its element, whatever their values are. (Kept until it has other keyframes: a page may have a thousand that
/// wait, and this is asked in each frame. A transition knows it as it is made.)
fn madeBy(effect: *model.Effect) model.Effect.Layer {
    if (effect.layer.known) return effect.layer;
    var made: model.Effect.Layer = .{ .known = true };
    for (effect.keyframes.frames.items) |frame| for (frame.properties.items) |property| {
        // (Any property may be made from a custom one, of any element in this one.)
        if (std.mem.startsWith(u8, property.name, "--")) made.boxes = true;
        meets(&made, css.properties.lookup(property.name) orelse continue);
    };
    effect.layer = made;
    return made;
}

fn meets(made: *model.Effect.Layer, property: css.properties.Property) void {
    const longhands: []const Longhand = switch (property) {
        .longhand => |*l| l[0..1],
        .shorthand => |s| s.longhands(),
    };
    if (property == .longhand) made.meets(property.longhand);
    for (longhands) |l| switch (layout_source.madeBy(l)) {
        .boxes => made.boxes = true,
        .place => made.places = true,
        .nothing => {},
    };
}

/// What a transition of `property`, or of a custom one (null), makes of the box of its element.
pub fn layerOf(property: ?css.properties.Property) model.Effect.Layer {
    var made: model.Effect.Layer = .{ .known = true };
    if (property) |known| meets(&made, known) else made.boxes = true;
    return made;
}

/// Whether `effect` makes a stacking context of its element's box: while it is current or in effect (`animated`).
pub fn makesLayer(effect: *model.Effect) bool {
    return madeBy(effect).stacks and (effect.isCurrent() or effect.isInEffect());
}

/// The commit that asks for the stack which `effect` is in: its target's own.
/// What the element inherits is computed with every animation of the elements
/// above it.
fn committing(registry: *registry_mod.Registry, effect: *const model.Effect) ?*Commit {
    const commit = registry.commit orelse return null;
    return if (effect.targetElement() == commit.target and effect.pseudo == null) commit else null;
}

/// What the values of `effects`, one target's, are made from besides the styles
/// of their element and what is above it, as one number, never 0: which effects
/// they are and in which order, what each was given (`Effect.given`), and where
/// it is. (Now, not in the last frame: the time of a document moves for all its
/// animations at once, and a script may ask before a frame has come to each,
/// `registry.updateAnimationsAndSendEvents`. Gecko asks for another style where
/// the last two moved: KeyframeEffect::NotifyAnimationTimingUpdated,
/// HasComputedTimingChanged.)
fn madeFrom(effects: []const model.Link) struct { all: u64, set: u64 } {
    var set: u64 = effects.len;
    var times: u64 = 0;
    for (effects) |link| {
        const effect = hooks.effectOf(link.instance).?;
        const place = effect.place();
        const at: u64 = if (place.at) |at| @bitCast(at) else std.math.maxInt(u64);
        for ([_]u64{ @intFromPtr(link.instance), link.generation, effect.given, @backingInt(place.phase) }) |part| set = mixed(set, part);
        set = mixed(set, @intFromBool(place.at == null) | @as(u64, @intFromBool(effect.isCurrent())) << 1);
        for ([_]u64{ at, @bitCast(place.iteration) }) |part| times = mixed(times, part);
    }
    const all = mixed(set, times);
    return .{ .all = if (all == 0) 1 else all, .set = set };
}

fn mixed(number: u64, part: u64) callconv(hot) u64 {
    const out = (number ^ part) *% 0x9e37_79b9_7f4a_7c15;
    return out ^ out >> 32;
}

/// The effects of `key`'s target are not where they were when `stack` was made of them, or are others: the layout hears of it, and
/// `component` says so. (A commit's stack is evaluated for the commit, and again after it.)
fn stackMoves(registry: *const registry_mod.Registry, key: TargetIndex.Key, stack: *TargetIndex.Stack) void {
    if (registry.commit) |commit| if (keyOf(commit.target).address == key.address and key.pseudo == 0) {
        stack.made_from = 0;
        stack.set = 0;
        stack.since = registry.values_revision;
        return layoutHears(key, stack.effects.items, .boxes);
    };
    const made = madeFrom(stack.effects.items);
    if (made.all == stack.made_from) return;
    const has_moved_alone = stack.made_from != 0 and made.set == stack.set;
    stack.made_from = made.all;
    stack.set = made.set;
    stack.since = registry.values_revision;
    // (Nor where those that came, went or were given something are on a color alone: GitHub #1543. Of an element: what is in a pseudo-element of a view transition, and takes a value from it,
    // the style of the element does not say.)
    const makes_nothing = key.pseudo == 0 and makesNothing(stack.effects.items) and !holdsSize(key);
    layoutHears(key, stack.effects.items, if (has_moved_alone or makes_nothing and stack.made_nothing) movedBy(key, stack.effects.items) else .boxes);
    stack.made_nothing = makes_nothing;
}

/// The last effect of `key`'s target has gone from `stack`.
fn stackGoes(key: TargetIndex.Key, stack: *TargetIndex.Stack) void {
    layoutHears(key, &.{}, if (stack.made_nothing) madeElsewhere(key, .nothing, false) else .boxes);
    stack.made_nothing = true;
}

/// Whether `key`'s element is a size container, or may be one. The style of its `::before` and its `::after` is made with its own, and waits for its size: a layout that had no word of it
/// would meet them too late (GitHub #2639).
fn holdsSize(key: TargetIndex.Key) bool {
    const link: Link = .{ .instance = @ptrFromInt(key.address), .generation = key.generation };
    const state = element_style.existingOf(link.get() orelse return true) orelse return true;
    const cached = if (state.cached) |*its| its else return true;
    return css.container_values.sizeType(cached.style.get(.container_type)) != null;
}

/// Whether `effects` are on properties alone that make nothing of a box, neither by their values nor because an effect is on them (`Effect.Layer`).
fn makesNothing(effects: []const Link) bool {
    return for (effects) |link| {
        const made = madeBy(hooks.effectOf(link.get() orelse return false) orelse return false);
        if (made.boxes or made.places or made.stacks or made.fades or made.holds()) break false;
    } else true;
}

/// What the time of `effects`, all those of `key`'s target, moves for a layout from one frame of them to the next. Nobody reads the
/// style that they make for one that they move nothing of: a page of placeholders that pulse had 156 made in each frame (GitHub #1269).
///
/// A picture of the page is made anew each time that somebody asks for one, and reads the styles as it is made (html.page_picture). One
/// that is kept would have to hear of every move, which `registry.valuesMoved` is.
fn movedBy(key: TargetIndex.Key, effects: []const Link) layout_source.Made {
    var out: layout_source.Made = .nothing;
    var is_of_element = false;
    var is_one_picture = false;
    for (effects) |link| {
        const effect = liveEffect(link) orelse return .boxes;
        is_of_element = is_of_element or effect.pseudo == null;
        const made = madeBy(effect);
        if (made.boxes) return .boxes;
        if (made.places) out = .place;
        is_one_picture = is_one_picture or made.stacks;
    }
    // (Nothing that has a box is in a pseudo-element, and takes a value from it.)
    return if (is_of_element) madeElsewhere(key, out, is_one_picture) else out;
}

/// `out`, what the values on `key`'s target make of its own box, or what they make of more than that: of the boxes of its children.
fn madeElsewhere(key: TargetIndex.Key, out: layout_source.Made, is_one_picture: bool) layout_source.Made {
    // Not where another element's box is made from the same value, or what is in this one is flat by it and in space without it.
    const link: Link = .{ .instance = @ptrFromInt(key.address), .generation = key.generation };
    const state = element_style.existingOf(link.get() orelse return out) orelse return .boxes;
    const cached = if (state.cached) |*its| its else return .boxes;
    if (cached.child_explicit_inheritance) return .boxes;
    return if (is_one_picture and cached.style.get(.transform_style).isKeyword(.preserve_3d)) .boxes else out;
}

fn linkLessThan(_: void, a: model.Link, b: model.Link) bool {
    const ea = hooks.effectOf(a.instance).?;
    const eb = hooks.effectOf(b.instance).?;
    return registry_mod.compositeOrderLessThan({}, ea.animationModel().?, eb.animationModel().?);
}

/// The index for the registry's current revision.
fn current(registry: *registry_mod.Registry) ?*TargetIndex {
    const index = &registry.targets;
    if (index.revision == registry.values_revision) return index;
    if (!index.whole and registry.commit == null) {
        if (buildGiven(registry, index) catch return null) {
            if (comptime builtin.mode == .debug) auditGiven(registry, index);
            dropping.all(&index.given);
            index.revision = registry.values_revision;
            return index;
        }
        index.moved();
    }
    index.begin();
    for (registry.animations.items) |link| {
        const instance = link.get() orelse continue;
        index.activity = activityOf(instance);
        const animation = hooks.animationOf(instance) orelse continue;
        const effect = animation.effectModel() orelse continue;
        if (!isIndexed(registry, animation, effect)) continue;
        index.add(registry.allocator, keyIn(effect.targetElement().?, effect.pseudo), model.Link.to(effect.instance)) catch return null;
    }
    // Before those that no effect targets any more leave it.
    var gone = index.map.iterator();
    while (gone.next()) |entry| if (entry.value_ptr.effects.items.len == 0) stackGoes(entry.key_ptr.*, entry.value_ptr);
    index.finish(registry.allocator, {}, linkLessThan) catch return null;
    var stacks = index.map.iterator();
    while (stacks.next()) |entry| stackMoves(registry, entry.key_ptr.*, entry.value_ptr);
    index.revision = registry.values_revision;
    // (A commit's own stack is not what the next read finds.)
    index.whole = registry.commit != null;
    dropping.all(&index.given);
    return index;
}

/// The activity epoch of `instance`'s Browser, which is that of every animation of its tab.
fn activityOf(instance: *const runtime.Instance) u64 {
    return if (instance.ctx.browserScope()) |scope| scope.activityEpoch() else 0;
}

/// `current` for the targets of the effects that were given something, where nothing else has moved. False, and the index is as it
/// may be, where one of them cannot be told of by itself, or where a page has gone or come since every target was built.
fn buildGiven(registry: *registry_mod.Registry, index: *TargetIndex) Allocator.Error!bool {
    errdefer index.moved();
    for (index.given.items) |given| {
        const instance = given.get() orelse return false;
        if (activityOf(instance) != index.activity) return false;
        const effect = hooks.effectOf(instance) orelse return false;
        const animation = effect.animationModel() orelse return false;
        const key = keyIn(effect.targetElement() orelse return false, effect.pseudo);
        const had = if (index.map.getPtr(key)) |stack| had: {
            // Out of its place, and with it what was collected since: an effect, or its animation alone, where a script holds the effect.
            var kept: usize = 0;
            for (stack.effects.items) |link| {
                if (link.instance == effect.instance or liveEffect(link) == null) continue;
                stack.effects.items[kept] = link;
                kept += 1;
            }
            const before = stack.effects.items.len;
            dropping.from(&stack.effects, kept);
            break :had before != 0;
        } else false;
        if (isIndexed(registry, animation, effect)) {
            try index.add(registry.allocator, key, model.Link.to(effect.instance));
            if (!had) try index.addresses.append(registry.allocator, key.address);
        }
        const stack = index.map.getPtr(key) orelse continue;
        if (stack.effects.items.len == 0) {
            stackGoes(key, stack);
            index.drop(registry.allocator, key);
            continue;
        }
        if (stack.effects.items.len > 1) sorting.stable(model.Link, stack.effects.items, {}, linkLessThan);
        stackMoves(registry, key, stack);
    }
    return true;
}

/// Debug builds: the index that `buildGiven` leaves is the one that a walk over every animation makes. (Not of so many that a test
/// waits for it.)
fn auditGiven(registry: *registry_mod.Registry, index: *const TargetIndex) void {
    if (registry.animations.items.len > 128) return;
    var walked: usize = 0;
    for (registry.animations.items) |link| {
        const animation = hooks.animationOf(link.get() orelse continue) orelse continue;
        const effect = animation.effectModel() orelse continue;
        if (!isIndexed(registry, animation, effect)) continue;
        walked += 1;
        const found = for (index.effectsOf(keyIn(effect.targetElement().?, effect.pseudo)) orelse &.{}) |held| {
            if (held.instance == effect.instance and held.generation == runtime.SlabAllocator.generationOf(effect.instance)) break true;
        } else false;
        invariant.assert(found, @src());
    }
    var held: usize = 0;
    var stacks = index.map.valueIterator();
    while (stacks.next()) |stack| {
        var live = true;
        for (stack.effects.items, 0..) |link, i| {
            // One that was collected leaves with the next that is built for its target.
            if (link.get() == null) {
                live = false;
                continue;
            }
            held += 1;
            if (i != 0 and live) invariant.assert(!linkLessThan({}, link, stack.effects.items[i - 1]), @src());
        }
    }
    invariant.assert(held == walked, @src());
}

/// Debug builds: `effect`, which a frame leaves as it is (`Animation.timeMoved`), is in the index where it applies, and nowhere else.
/// Whatever has it apply or not says so (`registry.valuesChanged`): its element would stay without it for good, or with it.
pub fn assertIndexed(registry: *registry_mod.Registry, animation: *model.Animation, effect: *model.Effect) void {
    if (comptime builtin.mode != .debug) return;
    const index = &registry.targets;
    if (index.revision != registry.values_revision) return;
    const target = effect.targetElement() orelse return;
    const found = for (index.effectsOf(keyIn(target, effect.pseudo)) orelse &.{}) |link| {
        if (link.instance == effect.instance) break true;
    } else false;
    invariant.assert(found == isIndexed(registry, animation, effect), @src());
}

/// Goes over the effects that apply now to an element, of any document of the tab whose realm `realm` is, and that `asks` says
/// yes to, and those that wait for their time if it `waits`; null where the tab has no animation. No index is made to know them, and between two of them a style may be resolved.
pub fn applying(realm: runtime.Context, asks: *const fn (*model.Effect) bool, waits: bool) ?Applying {
    const registry = registry_mod.of(realm) orelse return null;
    if (registry.animations.items.len == 0) return null;
    return .{ .registry = registry, .asks = asks, .waits = waits };
}

pub const Applying = struct {
    registry: *registry_mod.Registry,
    asks: *const fn (*model.Effect) bool,
    waits: bool,
    at: usize = 0,

    pub fn next(self: *Applying) ?*model.Effect {
        while (self.at < self.registry.animations.items.len) {
            const link = self.registry.animations.items[self.at];
            self.at += 1;
            const animation = hooks.animationOf(link.get() orelse continue) orelse continue;
            const effect = animation.effectModel() orelse continue;
            if (self.asks(effect) and (applies(self.registry, animation, effect) or self.waits and mayApply(self.registry, animation, effect))) return effect;
        }
        return null;
    }
};

/// The style of a target may be another than when the index was last built, or
/// no effect is for it any more: the layout of its document reads it again. Of
/// one whose animations stand still nothing is said: a page with an animation
/// that is over was laid out in every frame of any other animation of its tab
/// (GitHub #1598). (The browsers push it: Blink's KeyframeEffect::ApplyEffects
/// calls the target's SetNeedsAnimationStyleRecalc(), Gecko's EffectCompositor::
/// RequestRestyle, WebKit's KeyframeEffect::invalidate.)
///
/// Where the time of its effects has moved and nothing else, it hears of what they move (`movedBy`).
///
/// `effects`: those of the target now.
fn layoutHears(key: TargetIndex.Key, effects: []const Link, what: layout_source.Made) void {
    const link: model.Link = .{ .instance = @ptrFromInt(key.address), .generation = key.generation };
    const element = link.get() orelse return;
    const reason: @import("platform").InvalidationReason = switch (what) {
        .nothing => return,
        .place => .transform,
        .boxes => .style,
    };
    // (One that has a box of its own has a name too. Where none of its effects is left to say that, all of them are looked at.)
    if (key.pseudo != 0) for (effects) |its| if (liveEffect(its)) |effect| if (effect.pseudo) |pseudo| return layout_source.pseudoChanged(element, std.mem.trimStart(u8, pseudo, ":"), reason);
    layout_source.changed(element, reason);
}

/// The layout of a document of `realm` is about to be read: what the
/// animations have changed since the index was built is reported first.
pub fn layoutAsks(realm: runtime.Context) void {
    const registry = registry_mod.of(realm) orelse return;
    if (registry.animations.items.len != 0 or registry.targets.map.count() != 0) _ = current(registry);
}

fn liveEffect(link: model.Link) ?*model.Effect {
    const instance = link.get() orelse return null;
    const effect = hooks.effectOf(instance) orelse return null;
    if (effect.animationModel() == null) return null;
    return effect;
}

fn samePseudo(effect: *const model.Effect, pseudo: ?[]const u8) bool {
    const own = effect.pseudo orelse return pseudo == null;
    const wanted = pseudo orelse return false;
    // The effect's pseudo is "::before"-style; the style engine's is bare.
    const bare = std.mem.trimStart(u8, own, ":");
    return std.ascii.eqlIgnoreCase(bare, wanted);
}

/// The effects on `element` and on its pseudo-elements, in their order: until the next change of one, or of what animates. Those on a pseudo-element of a view transition are had for that one alone.
pub fn effectsOf(element: *runtime.Instance, pseudo: ?[]const u8) ?[]const Link {
    const registry = registry_mod.of(element.ctx) orelse return null;
    if (registry.animations.items.len == 0) return null;
    const index = current(registry) orelse return null;
    return index.effectsOf(keyIn(element, pseudo));
}

/// `effects` without those that go by how far the page is scrolled: on paper it is not, and their timeline is inactive ("if there is no such ancestor, e.g. in print media", Scroll-driven Animations 1
/// 3.3.2; w3c/csswg-drafts issue 8226: of one that goes by the page alone, and not of a frame's, which is a box that scrolls there too). So what comes into view by scrolling is printed, as in Firefox 162; Chrome 160 and Safari 27.3 print what the window shows
/// of it. An animation that a script has paused stays where it is. `effects` itself, or OWNED where one of them is left out.
pub fn onPaper(allocator: Allocator, effects: []const Link) Allocator.Error![]const Link {
    for (effects) |link| {
        if (goesByPage(link)) break;
    } else return effects;
    var out: std.ArrayList(Link) = .empty;
    errdefer out.deinit(allocator);
    for (effects) |link| if (!goesByPage(link)) try out.append(allocator, link);
    return out.toOwnedSlice(allocator);
}

fn goesByPage(link: Link) bool {
    const effect = liveEffect(link) orelse return false;
    const animation = effect.animationModel().?;
    const progress = (animation.timelineModel() orelse return false).progress orelse return false;
    const scroller = progress.scroller orelse return false;
    return scroller.axis.is_page and animation.playState() != .paused;
}

/// A serial for a style the engine just resolved in a document of `realm`
/// (element_style.Cached.serial): its children compare it with the one they
/// were resolved under, so an animated parent resolved alone makes them
/// resolve again. Unique per event loop; 0 where no loop runs (a unit
/// test's), which keeps the serial check inert there. Kept on the Registry
/// so the StyleEngine embedded in Document's state does not grow.
///
/// A cached style keeps its serials as u32s (four in the 16 bytes two u64s
/// took), so they are compared within one epoch only (`beginStyleRead`).
pub fn nextStyleSerial(realm: runtime.Context) u64 {
    return nextStyleSerialOn(registry_mod.of(realm));
}

/// `nextStyleSerial` on the registry of the realm, found by the caller: an
/// update of the styles takes one for each style that it makes, and finds
/// the registry once (`beginStyleReadOn`; GitHub #2333).
pub fn nextStyleSerialOn(found: ?*registry_mod.Registry) u64 {
    const registry = found orelse return 0;
    registry.style_serial +%= 1;
    if (registry.style_serial == 0) registry.style_serial = 1;
    return registry.style_serial;
}

/// How far the serial counter moves in one epoch before the next read
/// starts a new one. A read begun inside an epoch takes its serials there
/// even past this mark, and resolves far fewer than 2^31 styles, so the
/// counter values one epoch hands out span less than 2^32: their u32 forms
/// are unique within it.
pub const serial_epoch_span: u64 = 1 << 31;

/// A style read of a document of `realm` begins - before its cache key is
/// taken and before any style of it resolves: the serials' epoch, which the
/// read folds into the generation every style it caches is keyed on
/// (dom.style's readGeneration). An epoch ends once the counter has moved
/// `serial_epoch_span` serials, so a cached style resolved in an earlier
/// epoch is never valid in a later one, and no two serials compared - a
/// child's record of its parent's, the parent's own - can be one u32 taken
/// 2^32 serials apart (lane smalls3 item 1b, ruling smalls3-2). 0 where no
/// loop runs, as the serials are.
pub fn beginStyleRead(realm: runtime.Context) u64 {
    return beginStyleReadOn(registry_mod.of(realm));
}

/// `beginStyleRead` on the registry of the read's realm, found by the
/// caller: a walk's reader finds it once for all its reads (GitHub #669:
/// the lookup, through the realm's tab, was a fifth of a warm read).
pub fn beginStyleReadOn(found: ?*registry_mod.Registry) u64 {
    const registry = found orelse return 0;
    if (registry.style_serial >= registry.serial_epoch_end) {
        registry.serial_epoch +%= 1;
        registry.serial_epoch_end = registry.style_serial +| serial_epoch_span;
    }
    return registry.serial_epoch;
}

/// Tests only: the last serial a style of `realm` took, set as if `serial`
/// styles had been resolved there (tests/html/smalls3_style_serial_epoch_test.zig).
pub fn setStyleSerialForTest(realm: runtime.Context, serial: u64) void {
    if (!@import("builtin").is_test) @compileError("setStyleSerialForTest is for tests");
    const registry = registry_mod.of(realm) orelse return;
    registry.style_serial = serial;
}

/// The style-key component of (element, pseudo): 0 when no effect applies
/// to it, else the values revision since which the effects on the element and
/// its pseudo-elements have had the values that they have.
pub fn component(element: *runtime.Instance, pseudo: ?[]const u8) u64 {
    return reader(element).component(element, pseudo);
}

/// One style read's view of the effect stack (StyleEngine.computedStyle):
/// the index for the current revision,
/// found once for the read's whole lineage - every ancestor of every read
/// asks `component`, and nearly all of them are targeted by nothing.
pub const Reader = struct {
    index: ?*const TargetIndex = null,

    /// `component` (above) of `element`, which is in the same event loop
    /// as the element the reader was made for.
    pub fn component(self: Reader, element: *runtime.Instance, pseudo: ?[]const u8) u64 {
        const index = self.index orelse return 0;
        const stack = index.stackOf(keyIn(element, pseudo)) orelse return 0;
        for (stack.effects.items) |link| {
            const effect = liveEffect(link) orelse continue;
            if (samePseudo(effect, pseudo)) return stack.since;
        }
        return 0;
    }
};

/// The reader for a style read of `element` (and its flat-tree ancestors).
pub fn reader(element: *runtime.Instance) Reader {
    return readerOn(registry_mod.of(element.ctx));
}

/// `reader` on the registry of the read's realm, found by the caller
/// (`beginStyleReadOn`). Made again for each read: a read that resolves a
/// style can start or cancel a transition, which moves the values revision.
pub fn readerOn(found: ?*registry_mod.Registry) Reader {
    const registry = found orelse return .{};
    if (registry.animations.items.len == 0) return .{};
    const index = current(registry) orelse return .{};
    if (index.map.count() == 0) return .{};
    return .{ .index = index };
}

fn keyOf(element: *runtime.Instance) TargetIndex.Key {
    return .{ .address = @intFromPtr(element), .generation = runtime.SlabAllocator.generationOf(element) };
}

/// The key that the effects on `pseudo` of `element` are under, or on the element itself.
fn keyIn(element: *runtime.Instance, pseudo: ?[]const u8) TargetIndex.Key {
    var key = keyOf(element);
    if (pseudo != null) key.pseudo = numberOf(pseudo);
    return key;
}

/// `TargetIndex.Key.pseudo` of the pseudo-element `pseudo`, with its "::" or without.
fn numberOf(pseudo: ?[]const u8) u64 {
    const own = std.mem.trimStart(u8, pseudo orelse return 0, ":");
    if (own.len == 0 or (own[0] | 0x20) != 'v' or !std.ascii.startsWithIgnoreCase(own, "view-transition")) return 0;
    // (As `samePseudo` has them.)
    var hash: u64 = own.len;
    for (own) |byte| hash = mixed(hash, std.ascii.toLower(byte));
    return hash | 1;
}

// ============================================================================
// commitStyles (6.4 "commit computed styles")
// ============================================================================

/// While armed on the Registry, a style read of `target` evaluates the
/// partial effect stack of `animation` and copies the effect values of the
/// properties `animation` targets.
pub const Commit = struct {
    allocator: Allocator,
    animation: *model.Animation,
    target: *runtime.Instance,
    /// The longhands `animation`'s effects set on `target` (step 4).
    targeted: std.AutoArrayHashMapUnmanaged(Longhand, void) = .empty,
    /// Their effect values (step 5.4), range-checked. OWNED.
    values: std.AutoArrayHashMapUnmanaged(Longhand, Value) = .empty,
    /// The custom properties `animation`'s effects set on `target` (step 4:
    /// "every property", custom properties included), each with its effect
    /// value once captured (`frame` unused). OWNED.
    customs: Customs = .empty,
    captured: bool = false,

    pub fn deinit(self: *Commit) void {
        for (self.values.values()) |v| v.release();
        self.values.deinit(self.allocator);
        self.targeted.deinit(self.allocator);
        releaseCustoms(self.allocator, &self.customs);
    }

    /// Custom property `name` is one `animation`'s effects target.
    fn targetCustom(self: *Commit, name: *css.custom_properties.Text) Allocator.Error!void {
        if (customIndex(&self.customs, name.bytes) != null) return;
        try self.customs.ensureUnusedCapacity(self.allocator, 1);
        name.retain();
        self.customs.appendAssumeCapacity(.{ .frame = 0, .name = name, .value = null });
    }

    /// Step 4: "the set of physical longhand properties that are a target property for at least one animation effect associated
    /// with animation whose effect target is target", whether it is in effect or not (GitHub #1910), and its custom properties.
    fn targetAll(self: *Commit, base: *const ComputedStyle) Allocator.Error!void {
        const effect = self.animation.effectModel() orelse return;
        for (effect.keyframes.frames.items) |frame| for (frame.properties.items) |property| {
            const known = css.properties.lookup(property.name) orelse {
                if (!std.mem.startsWith(u8, property.name, "--")) continue;
                const name = try css.custom_properties.Text.create(self.allocator, property.name);
                defer name.release();
                try self.targetCustom(name);
                continue;
            };
            const longhands: []const Longhand = switch (known) {
                .longhand => |*l| l[0..1],
                .shorthand => |s| s.longhands(),
            };
            for (longhands) |l| if (interpolation.animationType(l) != .not_animatable) try self.targeted.put(self.allocator, base.physical(l), {});
        };
    }

    /// Step 5.4 for the target properties that no effect of the stack says anything of: the underlying value, that of `base`.
    pub fn finish(self: *Commit, base: *const ComputedStyle) Allocator.Error!void {
        try self.targetAll(base);
        for (self.targeted.keys()) |l| {
            const slot = try self.values.getOrPut(self.allocator, l);
            if (slot.found_existing) continue;
            slot.value_ptr.* = base.get(l);
            slot.value_ptr.retain();
        }
        for (self.customs.items) |*custom| if (custom.value == null) if (base.customValue(custom.name.bytes)) |value| {
            value.retain();
            custom.value = value;
        };
    }

    fn capture(self: *Commit, base: *const ComputedStyle, composited: *const Composited, composited_customs: *const Customs) Allocator.Error!void {
        try self.targetAll(base);
        for (self.customs.items) |*custom| {
            const i = customIndex(composited_customs, custom.name.bytes) orelse continue;
            const value = composited_customs.items[i].value;
            if (value) |v| v.retain();
            if (custom.value) |old| old.release();
            custom.value = value;
        }
        self.captured = true;
        for (self.targeted.keys()) |l| {
            const v = composited.get(l) orelse continue;
            v.retain();
            const final = try interpolation.clampFinal(self.allocator, l, v);
            const slot = self.values.getOrPut(self.allocator, l) catch |err| {
                final.release();
                return err;
            };
            if (slot.found_existing) slot.value_ptr.release();
            slot.value_ptr.* = final;
        }
    }
};

// ============================================================================
// Evaluating the stack
// ============================================================================

/// css.interpolation for one longhand, as effect_values' ops.
const ValueOps = struct {
    allocator: Allocator,
    longhand: Longhand,

    pub fn interpolate(self: ValueOps, a: Value, b: Value, p: f64) Allocator.Error!Value {
        return interpolation.interpolate(self.allocator, self.longhand, a, b, p);
    }
    pub fn add(self: ValueOps, a: Value, b: Value) Allocator.Error!Value {
        return interpolation.add(self.allocator, self.longhand, a, b);
    }
    pub fn accumulate(self: ValueOps, a: Value, b: Value) Allocator.Error!Value {
        return interpolation.accumulate(self.allocator, self.longhand, a, b);
    }
    pub fn isMatrix(_: ValueOps, v: Value) bool {
        return interpolation.isMatrix(v);
    }
    pub fn retain(_: ValueOps, v: Value) Value {
        v.retain();
        return v;
    }
    pub fn release(_: ValueOps, v: Value) void {
        v.release();
    }
};

const PK = effect_values.PropertyKeyframe(Value);

/// One computed keyframe value of one longhand.
const ComputedValue = struct { frame: usize, longhand: Longhand, value: Value };

/// The composited values so far: physical longhand -> OWNED value.
const Composited = std.AutoArrayHashMapUnmanaged(Longhand, Value);

fn releaseAll(allocator: Allocator, composited: *Composited) void {
    for (composited.values()) |v| v.release();
    composited.deinit(allocator);
}

/// Which of the stack's effects a block composites (CSS Transitions 2 4.2):
/// CSS transitions with an owning element apply at the transitions level of
/// the cascade, every other effect at the animations level.
pub const Level = enum { animations, transitions };

fn levelOf(effect: *const model.Effect) Level {
    const animation = effect.animationModel() orelse return .animations;
    if (animation.class == .css_transition and @import("css_events.zig").hasOwningElement(animation)) return .transitions;
    return .animations;
}

/// The animated values of (element, pseudo) over `base` (its style without
/// animations), as declarations for the cascade level `level`: typed entries
/// of computed values, range-checked (Values 4 3.1). Null when no effect of
/// that level applies. OWNED.
pub fn animatedBlock(allocator: Allocator, element: *runtime.Instance, effects: []const Link, pseudo: ?[]const u8, base: *const ComputedStyle, cascader: Cascader, level: Level) Allocator.Error!?DeclarationBlock {
    // 5.3.2: "the computed values of dependencies held by value must be
    // calculated first". Two rounds, as Blink's StyleCascade applies its
    // high-priority interpolations first: the properties other values
    // depend on (font-size for em, line-height for lh, color for
    // currentcolor) are composited first, and the second round's keyframes
    // compute with those animated values in place.
    var early: Composited = .empty;
    defer releaseAll(allocator, &early);
    // Custom properties composite in the first round too: the later
    // longhands' keyframes substitute their animated values with var().
    var customs: Customs = .empty;
    defer releaseCustoms(allocator, &customs);
    // The typed values behind the custom property texts this evaluation
    // combines (TypedCustoms).
    var typed: TypedCustoms = .{ .allocator = allocator };
    defer typed.deinit();
    var any = false;
    for (effects) |link| {
        const effect = liveEffect(link) orelse continue;
        if (!samePseudo(effect, pseudo) or levelOf(effect) != level or onlyWaits(effect)) continue;
        any = true;
        try applyEffect(allocator, effect, base, cascader, null, .early, &early, &customs, &typed);
    }
    if (!any) return null;
    try settleDependencies(allocator, effects, pseudo, base, cascader, level, &early, &customs, &typed);
    var early_block = try blockOf(allocator, &early, &customs);
    defer if (early_block) |*b| b.deinit();
    var composited: Composited = .empty;
    defer releaseAll(allocator, &composited);
    for (effects) |link| {
        const effect = liveEffect(link) orelse continue;
        if (!samePseudo(effect, pseudo) or levelOf(effect) != level) continue;
        try applyEffect(allocator, effect, base, cascader, if (early_block) |*b| b else null, .late, &composited, &customs, &typed);
    }
    for (early.keys(), early.values()) |l, *v| {
        try composited.put(allocator, l, v.*);
        v.* = .{ .keyword = .none }; // moved
    }
    // CSS Transitions 1 section 4: a transition says nothing of a property
    // that a CSS animation of the same element has now.
    if (level == .transitions) dropUnderCssAnimations(allocator, effects, pseudo, base, &composited, &customs);
    if (registry_mod.of(element.ctx)) |registry| if (registry.commit) |commit| {
        if (commit.target == element and pseudo == null) try commit.capture(base, &composited, &customs);
    };
    return try blockOf(allocator, &composited, &customs);
}

/// Web Animations 1 5.3.2: "When computing a property value, the computed
/// values of dependencies held by value must be calculated first." A first
/// round keyframe that substitutes var() - a custom property's, or font-size's,
/// line-height's or color's - holds the custom properties it names by value,
/// and their computed values include their own animations' effect values.
/// The first round computes every keyframe over the base style, so a
/// keyframe reading another ANIMATED custom property saw its base value;
/// each further pass recomputes the round over the custom properties the
/// previous one composited (as `under`), until they no longer change: a
/// chain of n custom properties, each substituting the next, settles in n
/// passes, whatever order their animations run in. Blink resolves the same
/// dependency lazily (StyleCascade applies an interpolated custom property
/// when a var() reaches it, CSSInterpolationTypesMap); Chrome 157 passes
/// css-properties-values-api/animation/registered-var-to-registered-
/// animating.html, Firefox 159 and Safari 27.2 fail it differently, so the
/// spec decides (golden rule 2; the integrator's ruling 2026-11-08). The
/// passes stop at one more than the number of composited custom
/// properties: a cycle through animations (A's keyframe reads B, B's reads
/// A) has no fixed point to settle on.
fn settleDependencies(allocator: Allocator, effects: []const model.Link, pseudo: ?[]const u8, base: *const ComputedStyle, cascader: Cascader, level: Level, early: *Composited, customs: *Customs, typed: *TypedCustoms) Allocator.Error!void {
    if (customs.items.len == 0 or !substitutesInFirstRound(effects, pseudo, base, level)) return;
    var pass: usize = 0;
    while (pass <= customs.items.len) : (pass += 1) {
        var empty: Composited = .empty;
        var under = (try blockOf(allocator, &empty, customs)) orelse return;
        defer under.deinit();
        var next_early: Composited = .empty;
        errdefer releaseAll(allocator, &next_early);
        var next_customs: Customs = .empty;
        errdefer releaseCustoms(allocator, &next_customs);
        for (effects) |link| {
            const effect = liveEffect(link) orelse continue;
            if (!samePseudo(effect, pseudo) or levelOf(effect) != level) continue;
            try applyEffect(allocator, effect, base, cascader, &under, .early, &next_early, &next_customs, typed);
        }
        const settled = sameCustoms(customs, &next_customs);
        releaseAll(allocator, early);
        early.* = next_early;
        releaseCustoms(allocator, customs);
        customs.* = next_customs;
        if (settled) return;
    }
}

/// Whether a first-round keyframe value (a custom property's, or an early
/// longhand's) of an applicable effect substitutes var().
fn substitutesInFirstRound(effects: []const model.Link, pseudo: ?[]const u8, base: *const ComputedStyle, level: Level) bool {
    for (effects) |link| {
        const effect = liveEffect(link) orelse continue;
        if (!samePseudo(effect, pseudo) or levelOf(effect) != level) continue;
        for (effect.keyframes.frames.items) |frame| for (frame.properties.items) |property| {
            if (std.ascii.findIgnoreCase(property.value, "var(") == null) continue;
            if (std.mem.startsWith(u8, property.name, "--")) return true;
            const found = css.properties.lookup(property.name) orelse continue;
            switch (found) {
                .longhand => |l| if (isEarly(base.physical(l))) return true,
                .shorthand => |sh| for (sh.longhands()) |l| {
                    if (isEarly(base.physical(l))) return true;
                },
            }
        };
    }
    return false;
}

/// Whether two composited custom property lists hold the same names with
/// the same texts.
fn sameCustoms(a: *const Customs, b: *const Customs) bool {
    if (a.items.len != b.items.len) return false;
    for (a.items) |x| {
        const i = customIndex(b, x.name.bytes) orelse return false;
        const y = b.items[i].value;
        if ((x.value == null) != (y == null)) return false;
        if (x.value) |text| if (!std.mem.eql(u8, text.bytes, y.?.bytes)) return false;
    }
    return true;
}

/// The longhands whose value an effect gives a style by itself: no other one's computed value hangs on it, and what its keyframes compute to is
/// what the cascade of that comes to (`TargetIndex.Kept`).
const stands_alone: std.EnumSet(Longhand) = alone: {
    @setEvalBranchQuota(20_000);
    var out: std.EnumSet(Longhand) = .initMany(&.{
        .opacity,                    .filter,          .backdrop_filter,   .clip_path,              .background_color,        .background_position_x,
        .background_position_y,      .background_size, .border_top_color,  .border_right_color,     .border_bottom_color,     .border_left_color,
        .outline_color,              .outline_offset,  .width,             .height,                 .min_width,               .min_height,
        .max_width,                  .max_height,      .margin_top,        .margin_right,           .margin_bottom,           .margin_left,
        .padding_top,                .padding_right,   .padding_bottom,    .padding_left,           .top,                     .right,
        .bottom,                     .left,            .z_index,           .flex_grow,              .flex_shrink,             .flex_basis,
        .row_gap,                    .column_gap,      .stroke_dashoffset, .border_top_left_radius, .border_top_right_radius, .border_bottom_left_radius,
        .border_bottom_right_radius,
    });
    for (layout_source.transform_longhands) |l| out.insert(l);
    break :alone out;
};

/// Whether an effect of `l` may be kept (`keep`).
pub fn standsAlone(l: Longhand) bool {
    return stands_alone.contains(l);
}

/// Whether a transition of `l` from one value that is known to another may be kept. Its color as well: what an element has of that is `currentcolor` still in its
/// computed style, and its children are made with the style that the transition gives it. (Not where the colors are the reader's own, which go before it.)
fn isKeptOf(base: *const ComputedStyle, l: Longhand) bool {
    return stands_alone.contains(l) or (l == .color and !base.flags.forced_colors_active);
}

/// Whether the effects on (element, `pseudo`) are transitions alone between two values that are known: there is no text in their keyframes that may read a custom property.
pub fn readNothing(element: *runtime.Instance, pseudo: ?[]const u8) bool {
    for (effectsOf(element, pseudo) orelse return true) |link| {
        const effect = liveEffect(link) orelse continue;
        if (samePseudo(effect, pseudo) and ownValues(effect) == null) return false;
    }
    return true;
}

/// The two values of `effect`, the effect of a transition with the keyframes that this was made with.
fn ownValues(effect: *const model.Effect) ?@import("css_transitions.zig").OwnValues {
    return @import("css_transitions.zig").ownLonghandValues(effect.animationModel() orelse return null, effect);
}

/// The computed keyframes of `element`'s effects are about to be computed over `base`, its style without them, and are kept from there on
/// where a style may be made of them again. `has_important`: a rule of the element has an important declaration, which goes before them.
pub fn keep(element: *runtime.Instance, base: *const ComputedStyle, has_important: bool) void {
    const registry = registry_mod.of(element.ctx) orelse return;
    const stack = (current(registry) orelse return).map.getPtr(keyOf(element)) orelse return;
    stack.kept.clear();
    if (registry.commit != null or has_important) return;
    for (stack.effects.items) |link| {
        const effect = liveEffect(link) orelse return;
        if (effect.pseudo != null) return;
        if (ownValues(effect)) |own| {
            if (!isKeptOf(base, base.physical(own.longhand))) return;
            continue;
        }
        for (effect.keyframes.frames.items) |*frame| {
            // (Its place says where it is in a timeline that may have another size.)
            if (frame.range != null) return;
            for (frame.properties.items) |property| switch (css.properties.lookup(property.name) orelse return) {
                .longhand => |l| if (!stands_alone.contains(base.physical(l))) return,
                .shorthand => |s| for (s.longhands()) |l| if (!stands_alone.contains(base.physical(l)) and interpolation.animationType(base.physical(l)) != .not_animatable) return,
            };
        }
    }
    stack.kept.base = base;
    stack.kept.set = stack.set;
    stack.kept.open = true;
}

/// The style of `element` that was made with them is kept, `component` its number, and `base` with it.
pub fn endKeep(element: *runtime.Instance, number: u64, base: *const ComputedStyle) void {
    const registry = registry_mod.of(element.ctx) orelse return;
    const stack = registry.targets.map.getPtr(keyOf(element)) orelse return;
    if (!stack.kept.open) return;
    stack.kept.open = false;
    stack.kept.at = number;
    stack.kept.base = base;
}

/// Where the keyframes of `effect` are kept, which are being computed.
fn openKept(found: ?*registry_mod.Registry, effect: *const model.Effect) ?*TargetIndex.Kept {
    const registry = found orelse return null;
    const stack = registry.targets.map.getPtr(keyIn(effect.targetElement() orelse return null, effect.pseudo)) orelse return null;
    return if (stack.kept.open) &stack.kept else null;
}

/// The style that `element`'s effects make now over `base`, where nothing but their time has moved since its last style, whose number was
/// `at`, was made: null where that is not known, and the cascade says it. OWNED.
pub fn moved(allocator: Allocator, element: *runtime.Instance, base: *const ComputedStyle, at: u64) Allocator.Error!?*ComputedStyle {
    const registry = registry_mod.of(element.ctx) orelse return null;
    if (registry.commit != null) return null;
    const stack = (current(registry) orelse return null).map.getPtr(keyOf(element)) orelse return null;
    const kept = &stack.kept;
    if (kept.open or kept.base != base or kept.at != at or kept.set != stack.set or at == 0) return null;
    const style = (try madeOf(allocator, stack, base)) orelse return null;
    kept.at = component(element, null);
    return style;
}

/// The style that `element`'s effects give it over `base`, its style without them, as the first of them begins (`keep` has looked at them): of transitions alone,
/// whose two values are known, and where no other value hangs on theirs. Null where the cascade says it (GitHub #1543).
pub fn ownStyle(allocator: Allocator, element: *runtime.Instance, base: *const ComputedStyle) Allocator.Error!?*ComputedStyle {
    const registry = registry_mod.of(element.ctx) orelse return null;
    const stack = (current(registry) orelse return null).map.getPtr(keyOf(element)) orelse return null;
    if (!stack.kept.open) return null;
    var gives = false;
    for (stack.effects.items) |link| {
        const effect = liveEffect(link) orelse return null;
        if (ownValues(effect) == null) return null;
        gives = gives or effect.isInEffect();
    }
    return if (gives) madeOf(allocator, stack, base) else null;
}

/// Whether `effects` are transitions of their element alone, each of which puts a value of its own in the place of what was there: as they are made.
fn areTransitions(effects: []const Link) bool {
    return for (effects) |link| {
        const effect = liveEffect(link) orelse break false;
        const own = ownValues(effect) orelse break false;
        if (effect.composite != .replace or effect.iteration_accumulate or levelOf(effect) != .transitions) break false;
        if (own.longhand == .overlay or interpolation.animationType(own.longhand) == .not_animatable) break false;
    } else true;
}

/// `base` with what the effects of `stack` make now of the values that are kept of them. OWNED.
fn madeOf(allocator: Allocator, stack: *const TargetIndex.Stack, base: *const ComputedStyle) Allocator.Error!?*ComputedStyle {
    const kept = &stack.kept;
    const style = try base.clone(base.allocator);
    errdefer style.destroy();
    if (areTransitions(stack.effects.items)) {
        for (stack.effects.items) |link| {
            const effect = liveEffect(link).?;
            const timing = effect.computed();
            if (timing.progress == null) continue;
            const own = ownValues(effect).?;
            const longhand = base.physical(own.longhand);
            const keyframes = keyframesOf(&own);
            const place: Place = .{ .effect = effect, .timing = timing, .commit = null };
            const value = try place.valueOf(allocator, longhand, &keyframes, base.get(longhand)) orelse continue;
            try style.set(longhand, try interpolation.clampFinal(allocator, longhand, value));
            css.cascade.noteEffectOn(style, longhand);
        }
        work_counts.add(.styles_moved);
        return style;
    }
    for ([_]Level{ .animations, .transitions }) |level| {
        var composited: Composited = .empty;
        defer releaseAll(allocator, &composited);
        for (stack.effects.items) |link| {
            const effect = liveEffect(link) orelse return dropped(style);
            if (levelOf(effect) != level) continue;
            const timing = effect.computed();
            if (timing.progress == null) continue;
            const place: Place = .{ .effect = effect, .timing = timing, .commit = null };
            if (ownValues(effect)) |own| {
                const longhand = base.physical(own.longhand);
                try applyOwnTransition(allocator, place, base, longhand, own.start, own.end, if (isEarly(longhand)) .early else .late, &composited);
                continue;
            }
            var values: std.ArrayListUnmanaged(ComputedValue) = .empty;
            defer values.deinit(allocator);
            for (kept.values.items) |one| if (one.effect == effect.instance) try values.append(allocator, one.value);
            try applyComputed(allocator, &place, base, values.items, &composited);
        }
        if (level == .transitions and composited.count() != 0) {
            var customs: Customs = .empty;
            dropUnderCssAnimations(allocator, stack.effects.items, null, base, &composited, &customs);
        }
        for (composited.keys(), composited.values()) |l, v| {
            v.retain();
            try style.set(l, try interpolation.clampFinal(allocator, l, v));
            css.cascade.noteEffectOn(style, l);
        }
    }
    work_counts.add(.styles_moved);
    return style;
}

fn dropped(style: *ComputedStyle) ?*ComputedStyle {
    style.destroy();
    return null;
}

/// Whether an owned CSS animation in effect on (the element, `pseudo`) has
/// the longhand `l` or the custom property `custom` among its target
/// properties.
fn cssAnimationDrives(effects: []const model.Link, pseudo: ?[]const u8, base: *const ComputedStyle, l: ?Longhand, custom: ?[]const u8) bool {
    for (effects) |link| {
        const effect = liveEffect(link) orelse continue;
        if (!samePseudo(effect, pseudo)) continue;
        const animation = effect.animationModel() orelse continue;
        if (animation.class != .css_animation or !@import("css_events.zig").hasOwningElement(animation)) continue;
        for (effect.keyframes.frames.items) |frame| for (frame.properties.items) |property| {
            if (propertyNames(base, property.name, l, custom)) return true;
        };
    }
    return false;
}

/// Whether the keyframe property `name` sets `l` (a physical longhand, on
/// the element whose style is `style`) or is the custom property `custom`.
fn propertyNames(style: *const ComputedStyle, name: []const u8, l: ?Longhand, custom: ?[]const u8) bool {
    if (custom) |c| return std.mem.eql(u8, name, c);
    const wanted = l orelse return false;
    const found = css.properties.lookup(name) orelse return false;
    switch (found) {
        .longhand => |x| return style.physical(x) == wanted,
        .shorthand => |sh| for (sh.longhands()) |x| {
            if (style.physical(x) == wanted) return true;
        },
    }
    return false;
}

fn dropUnderCssAnimations(allocator: Allocator, effects: []const model.Link, pseudo: ?[]const u8, base: *const ComputedStyle, composited: *Composited, customs: *Customs) void {
    var i: usize = 0;
    while (i < composited.count()) {
        const l = composited.keys()[i];
        if (cssAnimationDrives(effects, pseudo, base, l, null)) {
            composited.values()[i].release();
            composited.swapRemoveAt(i);
        } else i += 1;
    }
    var j: usize = 0;
    while (j < customs.items.len) {
        const c = customs.items[j];
        if (cssAnimationDrives(effects, pseudo, base, null, c.name.bytes)) {
            c.name.release();
            if (c.value) |v| v.release();
            _ = customs.orderedRemove(j);
        } else j += 1;
    }
    _ = allocator;
}

/// Whether keyframe `frame` holds an IMPLICIT value (a CSS animation's
/// generated keyframe, css_animations) for the longhand `l` or the custom
/// property `custom`: the effect samples the underlying value there.
fn implicitIn(frame: *const keyframes_mod.Keyframe, base: *const ComputedStyle, l: ?Longhand, custom: ?[]const u8) bool {
    for (frame.properties.items) |property| {
        if (property.value.len != 0) continue;
        if (propertyNames(base, property.name, l, custom)) return true;
    }
    return false;
}

/// The composited values as typed declarations, range-checked (Values 4
/// 3.1), and the composited custom properties as custom declarations; null
/// when there are none. The block takes references of its own.
fn blockOf(allocator: Allocator, composited: *Composited, customs: *const Customs) Allocator.Error!?DeclarationBlock {
    if (composited.count() == 0 and customs.items.len == 0) return null;
    var block = DeclarationBlock.init(allocator);
    errdefer block.deinit();
    try block.entries.ensureTotalCapacity(allocator, composited.count() + customs.items.len);
    for (customs.items) |custom| {
        // A guaranteed-invalid effect value (an endpoint's) is the initial
        // value, as the custom property's own invalid value computes.
        const value: css.custom_properties.Specified = if (custom.value) |text| .{ .text = text } else .{ .css_wide = .initial };
        _ = block.setValidatedCustom(custom.name.bytes, value) catch |err| switch (err) {
            error.Invalid => invariant.fail(@src(), "a composited custom property name is valid in a style block"),
            error.OutOfMemory => return error.OutOfMemory,
        };
    }
    for (composited.keys(), composited.values()) |l, *v| {
        v.retain();
        const final = try interpolation.clampFinal(allocator, l, v.*);
        block.entries.appendAssumeCapacity(.{ .typed = .{ .longhand = l, .value = .{ .value = final }, .important = false } });
    }
    return block;
}

const Round = enum { early, late };

/// The longhands the first round composites (see animatedBlock).
fn isEarly(l: Longhand) bool {
    return switch (l) {
        .font_size, .line_height, .color => true,
        else => false,
    };
}

fn roundDeclares(block: *const DeclarationBlock, round: Round) bool {
    for (block.entries.items) |*entry| {
        // Custom properties composite in the first round (see applyEffect).
        if (entry.* == .custom and round == .early) return true;
        if (entry.* != .typed) continue;
        // Logical longhands are never early.
        if (isEarly(entry.typed.longhand) == (round == .early)) return true;
    }
    return false;
}

/// One effect of the stack, where it is now.
const Place = struct {
    effect: *model.Effect,
    timing: @import("timing.zig").Computed,
    commit: ?*Commit,

    /// The effect value of `longhand`, made of `keyframes`, takes the place of the value so far (5.3.4).
    fn composite(self: *const Place, allocator: Allocator, longhand: Longhand, keyframes: []const PK, underlying: Value, composited: *Composited) Allocator.Error!void {
        const result = try self.valueOf(allocator, longhand, keyframes, underlying) orelse return;
        const slot = composited.getOrPut(allocator, longhand) catch |err| {
            result.release();
            return err;
        };
        if (slot.found_existing) slot.value_ptr.release();
        slot.value_ptr.* = result;
        if (self.commit) |c| if (self.effect.animationModel() == c.animation) try c.targeted.put(c.allocator, longhand, {});
    }

    /// The effect value of `longhand` (5.3.4). OWNED; null where it has none.
    fn valueOf(self: *const Place, allocator: Allocator, longhand: Longhand, keyframes: []const PK, underlying: Value) Allocator.Error!?Value {
        const ops: ValueOps = .{ .allocator = allocator, .longhand = longhand };
        return effect_values.effectValue(Value, ops, keyframes, .{
            .progress = self.timing.progress,
            .current_iteration = self.timing.current_iteration orelse 0,
            .before_flag = self.timing.before_flag,
        }, .{
            .composite = switch (self.effect.composite) {
                .replace => .replace,
                .add => .add,
                .accumulate => .accumulate,
            },
            .iteration_accumulate = self.effect.iteration_accumulate,
        }, underlying);
    }
};

/// `applyEffect` for the effect of a CSS transition with the keyframes that it was made with: from `start` to `end`, two computed
/// values of the physical `longhand`. (Its keyframes were cascaded, each over a whole style of the element, for the two values that
/// were then put in the place of what came of it: 80,000 cycles for each transition of each style; GitHub #1543. Blink's
/// TransitionKeyframes hold the values, and its CompositorKeyframeValue the same for the compositor.)
fn applyOwnTransition(allocator: Allocator, place: Place, base: *const ComputedStyle, longhand: Longhand, start: Value, end: Value, round: Round, composited: *Composited) Allocator.Error!void {
    if (interpolation.animationType(longhand) == .not_animatable or isEarly(longhand) != (round == .early)) return;
    // As for any effect (applyEffect): what is on top is moved by a transition of the property itself alone.
    if (longhand == .overlay and !@import("css_transitions.zig").isOwnTransitionOf(place.effect, longhand)) return;
    const keyframes = keyframesOf(&.{ .longhand = longhand, .start = start, .end = end });
    try place.composite(allocator, longhand, &keyframes, composited.get(longhand) orelse base.get(longhand), composited);
}

/// The keyframes of a transition: at the two ends, and without an easing.
fn keyframesOf(own: *const @import("css_transitions.zig").OwnValues) [2]PK {
    return .{
        .{ .offset = 0, .easing = null, .composite = null, .value = own.start },
        .{ .offset = 1, .easing = null, .composite = null, .value = own.end },
    };
}

/// The effect value of each longhand that `computed_values`, the computed keyframes of `place`'s effect, have.
fn applyComputed(allocator: Allocator, place: *const Place, base: *const ComputedStyle, computed_values: []const ComputedValue, composited: *Composited) Allocator.Error!void {
    if (computed_values.len == 0) return;
    // Those at a place in a named range of the timeline are where that is, and some may be nowhere.
    const frames = place.effect.keyframes.frames.items;
    const order = try place.effect.keyframes.order(allocator);
    defer if (order) |places| allocator.free(places);
    const count = if (order) |places| places.len else frames.len;
    // Each target property in turn (5.3.4).
    var keyframe_list: std.ArrayListUnmanaged(PK) = .empty;
    defer keyframe_list.deinit(allocator);
    var done: std.AutoHashMapUnmanaged(Longhand, void) = .empty;
    defer done.deinit(allocator);
    for (computed_values) |seed| {
        if (done.contains(seed.longhand)) continue;
        try done.put(allocator, seed.longhand, {});
        dropping.all(&keyframe_list);
        const underlying = composited.get(seed.longhand) orelse base.get(seed.longhand);
        // The keyframes in order; a CSS animation's generated keyframe
        // holding an implicit value samples the underlying value with its
        // own easing (CSS Animations 2 3.2 step 3; Blink's neutral
        // keyframes).
        for (0..count) |i| {
            const frame_index = if (order) |places| places[i] else i;
            const frame = &frames[frame_index];
            const declared = for (computed_values) |c| {
                if (c.longhand == seed.longhand and c.frame == frame_index) break true;
            } else false;
            if (!declared and implicitIn(frame, base, seed.longhand, null)) {
                if (order) |places| if (hasBeyond(frames, places, frame.computed_offset, computed_values, seed.longhand)) continue;
                try keyframe_list.append(allocator, .{
                    .offset = frame.computed_offset,
                    .easing = if (frame.easing.value != null) &frame.easing else null,
                    .composite = .replace,
                    .value = underlying,
                });
                continue;
            }
            for (computed_values) |c| {
                if (c.longhand != seed.longhand or c.frame != frame_index) continue;
                try keyframe_list.append(allocator, .{
                    .offset = frame.computed_offset,
                    .easing = if (frame.easing.value != null) &frame.easing else null,
                    .composite = switch (frame.composite) {
                        .auto => null,
                        .replace => .replace,
                        .add => .add,
                        .accumulate => .accumulate,
                    },
                    .value = c.value,
                });
            }
        }
        try place.composite(allocator, seed.longhand, keyframe_list.items, underlying, composited);
    }
}

/// One effect of the stack (5.4.3): each target property's effect value over
/// the underlying value so far, which it replaces.
fn applyEffect(allocator: Allocator, effect: *model.Effect, base: *const ComputedStyle, cascader: Cascader, under: ?*const DeclarationBlock, round: Round, composited: *Composited, composited_customs: *Customs, typed: *TypedCustoms) Allocator.Error!void {
    const registry = registry_mod.of(effect.instance.ctx);
    const commit = if (registry) |r| committing(r, effect) else null;
    const timing = effect.computedWith(commit != null);
    if (timing.progress == null) return;
    const place: Place = .{ .effect = effect, .timing = timing, .commit = commit };
    // A CSS transition's keyframes are its start and end values themselves, not their serialized text
    // (css_transitions.ownLonghandValues): there is nothing to compute.
    if (ownValues(effect)) |own| return applyOwnTransition(allocator, place, base, base.physical(own.longhand), own.start, own.end, round, composited);
    // 5.3.3: the computed keyframes.
    var computed_values: std.ArrayListUnmanaged(ComputedValue) = .empty;
    defer {
        for (computed_values.items) |c| c.value.release();
        computed_values.deinit(allocator);
    }
    var computed_customs: Customs = .empty;
    defer releaseCustoms(allocator, &computed_customs);
    for (effect.keyframes.frames.items, 0..) |*frame, frame_index| {
        if (frame.properties.items.len == 0) continue;
        const block = try frame.declarations(effect.allocator);
        if (block.entries.items.len == 0) continue;
        if (!roundDeclares(block, round)) continue;
        work_counts.add(.keyframe_cascades);
        const style = try cascader.cascadeAbove(cascader.context, under, block, effect.tree_scope);
        defer style.destroy();
        for (block.entries.items) |*entry| {
            if (entry.* == .custom) {
                // Custom properties composite in the first round: a value the
                // later longhands substitute with var() is a dependency held
                // by value (5.3.2), as Blink's StyleCascade applies custom
                // property interpolations before every other.
                if (round != .early) continue;
                const name = entry.custom.name;
                const value = style.customValue(name.bytes);
                try computed_customs.ensureUnusedCapacity(allocator, 1);
                name.retain();
                if (value) |v| v.retain();
                computed_customs.appendAssumeCapacity(.{ .frame = frame_index, .name = name, .value = value });
                continue;
            }
            if (entry.* != .typed) continue;
            const l = style.physical(entry.typed.longhand);
            if (interpolation.animationType(l) == .not_animatable) continue;
            if (isEarly(l) != (round == .early)) continue;
            // What is on top is the user agent's to say, by an important rule for every element (CSS Position 4 3.4), which stands before every effect
            // (GitHub #1775); a transition of the property itself is what the same section allows.
            if (l == .overlay and !@import("css_transitions.zig").isOwnTransitionOf(effect, l)) continue;
            const v = style.get(l);
            v.retain();
            computed_values.append(allocator, .{ .frame = frame_index, .longhand = l, .value = v }) catch |err| {
                v.release();
                return err;
            };
            if (round == .late) if (openKept(registry, effect)) |kept| {
                v.retain();
                kept.values.append(registry.?.allocator, .{ .effect = effect.instance, .value = .{ .frame = frame_index, .longhand = l, .value = v } }) catch {
                    v.release();
                    kept.clear();
                };
            };
        }
    }
    try applyComputed(allocator, &place, base, computed_values.items, composited);
    // Those at a place in a named range of the timeline are where that is, and some may be nowhere.
    const frames = effect.keyframes.frames.items;
    const order = try effect.keyframes.order(allocator);
    defer if (order) |places| allocator.free(places);
    const count = if (order) |places| places.len else frames.len;
    // A CSS transition's custom property keyframes are its start and end
    // values themselves, as Blink's TransitionKeyframes hold their values:
    // the computed text with its attr() taint (CSS Values 5 8.7.2), which
    // the keyframe's serialized text alone would lose
    // (css/css-variables/transition-with-attribute-taint.html).
    if (round == .early) if (effect.animationModel()) |animation| {
        if (@import("css_transitions.zig").ownCustomValues(animation, effect)) |own| {
            for (computed_customs.items) |*c| {
                if (!std.mem.eql(u8, c.name.bytes, own.name)) continue;
                const value = if (c.frame == 0) own.start else own.end;
                if (value) |v| v.retain();
                if (c.value) |old| old.release();
                c.value = value;
            }
        }
    };
    // Each target custom property in turn (5.3.4), combined by its
    // registered syntax (CSS Properties and Values API 1 2.5), or discretely
    // when it has none.
    var custom_keyframes: std.ArrayListUnmanaged(effect_values.PropertyKeyframe(CustomValue)) = .empty;
    defer custom_keyframes.deinit(allocator);
    for (computed_customs.items, 0..) |seed, seed_index| {
        const seen = for (computed_customs.items[0..seed_index]) |earlier| {
            if (std.mem.eql(u8, earlier.name.bytes, seed.name.bytes)) break true;
        } else false;
        if (seen) continue;
        dropping.all(&custom_keyframes);
        const existing = customIndex(composited_customs, seed.name.bytes);
        const underlying: CustomValue = if (existing) |i| composited_customs.items[i].value else base.customValue(seed.name.bytes);
        for (0..count) |i| {
            const frame_index = if (order) |places| places[i] else i;
            const frame = &frames[frame_index];
            const declared = for (computed_customs.items) |c| {
                if (c.frame == frame_index and std.mem.eql(u8, c.name.bytes, seed.name.bytes)) break true;
            } else false;
            if (!declared and implicitIn(frame, base, null, seed.name.bytes)) {
                if (order) |places| if (hasBeyond(frames, places, frame.computed_offset, computed_customs.items, seed.name.bytes)) continue;
                try custom_keyframes.append(allocator, .{
                    .offset = frame.computed_offset,
                    .easing = if (frame.easing.value != null) &frame.easing else null,
                    .composite = .replace,
                    .value = underlying,
                });
                continue;
            }
            for (computed_customs.items) |c| {
                if (c.frame != frame_index or !std.mem.eql(u8, c.name.bytes, seed.name.bytes)) continue;
                try custom_keyframes.append(allocator, .{
                    .offset = frame.computed_offset,
                    .easing = if (frame.easing.value != null) &frame.easing else null,
                    .composite = switch (frame.composite) {
                        .auto => null,
                        .replace => .replace,
                        .add => .add,
                        .accumulate => .accumulate,
                    },
                    .value = c.value,
                });
            }
        }
        const ops: CustomOps = .{ .allocator = allocator, .syntax = registeredSyntax(base, seed.name.bytes), .typed = typed };
        const result = try effect_values.effectValue(CustomValue, ops, custom_keyframes.items, .{
            .progress = timing.progress,
            .current_iteration = timing.current_iteration orelse 0,
            .before_flag = timing.before_flag,
        }, .{
            .composite = switch (effect.composite) {
                .replace => .replace,
                .add => .add,
                .accumulate => .accumulate,
            },
            .iteration_accumulate = effect.iteration_accumulate,
        }, underlying) orelse continue;
        if (existing) |i| {
            ops.release(composited_customs.items[i].value);
            composited_customs.items[i].value = result;
        } else {
            composited_customs.ensureUnusedCapacity(allocator, 1) catch |err| {
                ops.release(result);
                return err;
            };
            seed.name.retain();
            composited_customs.appendAssumeCapacity(.{ .frame = 0, .name = seed.name, .value = result });
        }
        if (commit) |c| if (effect.animationModel() == c.animation) try c.targetCustom(seed.name);
    }
}

/// "The automatic from (0%) and to (100%) keyframes are only generated for properties that don't have keyframes at or earlier than 0% or at or after 100% (respectively)" (Scroll-driven
/// Animations 1, "Named Timeline Range Keyframe Selectors"): whether one of `order` is such for `target`, which `values` has a value of, and the one that asks at `end`, 0 or 1.
fn hasBeyond(frames: []const keyframes_mod.Keyframe, order: []const usize, end: f64, values: anytype, target: anytype) bool {
    for (order) |index| {
        const offset = frames[index].computed_offset;
        if (frames[index].range == null or (if (end == 0) offset > 0 else offset < 1)) continue;
        for (values) |value| {
            if (value.frame != index) continue;
            if (if (@TypeOf(target) == Longhand) value.longhand == target else std.mem.eql(u8, value.name.bytes, target)) return true;
        }
    }
    return false;
}

/// A custom property's computed value in the stack: its token text (one
/// reference per holder), or null for the guaranteed-invalid value.
const CustomValue = ?*css.custom_properties.Text;

/// One custom property's value: a computed keyframe's (`frame`), or a
/// composited one. Holds a reference on `name` and on `value`.
const CustomEntry = struct { frame: usize, name: *css.custom_properties.Text, value: CustomValue };

/// The custom properties composited so far, in first-composited order.
const Customs = std.ArrayListUnmanaged(CustomEntry);

fn releaseCustoms(allocator: Allocator, customs: *Customs) void {
    for (customs.items) |c| {
        c.name.release();
        if (c.value) |v| v.release();
    }
    customs.deinit(allocator);
}

fn customIndex(customs: *const Customs, name: []const u8) ?usize {
    for (customs.items, 0..) |c, i| if (std.mem.eql(u8, c.name.bytes, name)) return i;
    return null;
}

/// Whether an animation that is not an owned CSS transition, in effect on
/// (element, pseudo), has `longhand` (a physical longhand) or the custom
/// property `custom` among its target properties: such a property starts no
/// transition (Gecko nsTransitionManager skips a property an effect set
/// animates, HasEffectiveAnimationOfProperty; Blink
/// CanCalculateTransitionUpdateForProperty; Chrome, Firefox and Safari pass
/// web-animations/interfaces/Animation/style-change-events.html, whose
/// covering animation keeps every probe transition from starting).
pub fn animatesProperty(element: *runtime.Instance, pseudo: ?[]const u8, style: *const ComputedStyle, longhand: ?Longhand, custom: ?[]const u8) bool {
    return drives(element, pseudo, style, longhand, custom, .animations);
}

/// Whether an effect in place on (element, pseudo), a transition or an animation, is on its `display`.
pub fn movesDisplay(element: *runtime.Instance, pseudo: ?[]const u8, style: *const ComputedStyle) bool {
    return drives(element, pseudo, style, .display, null, null);
}

/// What those of an element's `effects` that are on it or on its `pseudo` make of the box by the properties that they are on, whatever the values of these are: "the user agent must act as if the will-change property ... on the element
/// additionally includes all the properties animated by the animation" (CSS Animations 1 3; Web Animations 1 5.6). What is fixed in it it holds, as `will-change: transform` does, while one is current: a fixed
/// box does not jump in the frames whose value is `none`. That it is a stacking context too moves nothing, and no style says it, nor by the value of an `opacity` or a `filter` that moves: who paints the page, or looks for what is at a point, asks for all of those at
/// once (`makesLayer`). A page that lets a thousand items fade is not laid out for it (GitHub #1543).
///
/// One that is over and fills holds nothing by that, as in Chrome 160, Firefox 162 and Safari 27.3, for all that it is in effect: a card that has come in with `transform: none` and `forwards` opens what covers the
/// window from in there (docs/deviations.md).
pub fn animated(effects: []const Link, pseudo: ?[]const u8) css.computed_style.Animated {
    var out: css.computed_style.Animated = .{};
    for (effects) |link| {
        const effect = liveEffect(link) orelse continue;
        const made = madeBy(effect);
        if (!(made.holds() or made.fades) or !samePseudo(effect, pseudo) or !effect.isCurrent()) continue;
        out.fades = out.fades or made.fades;
        out.moves = out.moves or made.moves;
        out.filters = out.filters or made.filters;
    }
    return out;
}

/// `level`: of effects of that one alone.
fn drives(element: *runtime.Instance, pseudo: ?[]const u8, style: *const ComputedStyle, longhand: ?Longhand, custom: ?[]const u8, level: ?Level) bool {
    const effects = effectsOf(element, pseudo) orelse return false;
    for (effects) |link| {
        const effect = liveEffect(link) orelse continue;
        if (!samePseudo(effect, pseudo) or level != null and levelOf(effect) != level.? or onlyWaits(effect)) continue;
        for (effect.keyframes.frames.items) |frame| for (frame.properties.items) |property| {
            if (custom) |name| {
                if (std.mem.eql(u8, property.name, name)) return true;
                continue;
            }
            const wanted = longhand orelse continue;
            const found = css.properties.lookup(property.name) orelse continue;
            switch (found) {
                .longhand => |l| if (style.physical(l) == wanted) return true,
                .shorthand => |sh| for (sh.longhands()) |l| {
                    if (style.physical(l) == wanted) return true;
                },
            }
        };
    }
    return false;
}

/// CSS Transitions 1 "transitionable" for custom property `name` in
/// `style`: its registered syntax combines the pair smoothly (an
/// unregistered or universal one is discrete).
pub fn customSmooth(allocator: Allocator, style: *const ComputedStyle, name: []const u8, a: CustomValue, b: CustomValue) Allocator.Error!bool {
    const ops: CustomOps = .{ .allocator = allocator, .syntax = registeredSyntax(style, name) };
    const value = (try ops.combine(a, b, 0.5, .interpolate)) orelse return false;
    ops.release(value);
    return true;
}

/// Custom property `name`'s values `a` and `b` interpolated at `p` by its
/// registered syntax, discretely without one. OWNED.
pub fn customInterpolate(allocator: Allocator, style: *const ComputedStyle, name: []const u8, a: CustomValue, b: CustomValue, p: f64) Allocator.Error!CustomValue {
    const ops: CustomOps = .{ .allocator = allocator, .syntax = registeredSyntax(style, name) };
    return ops.interpolate(a, b, p);
}

/// The registered syntax of custom property `name` in `style`'s
/// registrations; null for an unregistered property or the universal
/// syntax, which animate discretely.
fn registeredSyntax(style: *const ComputedStyle, name: []const u8) ?*const css.syntax_definitions.Definition {
    const snapshot = style.registered orelse return null;
    const registration = snapshot.find(name) orelse return null;
    if (registration.syntax.universal) return null;
    return &registration.syntax;
}

/// effect_values' ops for a custom property: by its registered syntax
/// (css.interpolation.combineSyntax over the parsed computed values), else
/// discrete and not additive (Web Animations 1 5.2: an unregistered custom
/// property's animation type is discrete).
const CustomOps = struct {
    allocator: Allocator,
    syntax: ?*const css.syntax_definitions.Definition,
    /// The evaluation's typed values (TypedCustoms); null outside one.
    typed: ?*TypedCustoms = null,

    pub fn interpolate(self: CustomOps, a: CustomValue, b: CustomValue, p: f64) Allocator.Error!CustomValue {
        // "p = 0 produces V_A and p = 1 produces V_B" (Values 4 3). (With the taint of the other, `combine`.)
        if (p == 0 and !isTainted(b)) return self.retain(a);
        if (p == 1 and !isTainted(a)) return self.retain(b);
        if (try self.combine(a, b, p, .interpolate)) |v| return v;
        return self.retain(if (p < 0.5) a else b);
    }
    pub fn add(self: CustomOps, underlying: CustomValue, value: CustomValue) Allocator.Error!CustomValue {
        if (try self.combine(underlying, value, 1, .add)) |v| return v;
        return self.retain(value);
    }
    pub fn accumulate(self: CustomOps, underlying: CustomValue, value: CustomValue) Allocator.Error!CustomValue {
        if (try self.combine(underlying, value, 1, .accumulate)) |v| return v;
        return self.retain(value);
    }
    pub fn isMatrix(_: CustomOps, v: CustomValue) bool {
        const text = (v orelse return false).bytes;
        return std.mem.indexOf(u8, text, "matrix") != null or std.mem.indexOf(u8, text, "perspective") != null;
    }
    pub fn retain(_: CustomOps, v: CustomValue) CustomValue {
        if (v) |text| text.retain();
        return v;
    }
    pub fn release(_: CustomOps, v: CustomValue) void {
        if (v) |text| text.release();
    }

    /// The combination as computed text, or null when the syntax has no
    /// smooth combination for the pair. Within an evaluation, an operand
    /// that an earlier combination made is its typed value, and the result
    /// keeps its own (TypedCustoms).
    fn combine(self: CustomOps, a: CustomValue, b: CustomValue, p: f64, op: interpolation.SyntaxOp) Allocator.Error!CustomValue {
        const definition = self.syntax orelse return null;
        const ta = a orelse return null;
        const tb = b orelse return null;
        var oa = (try self.operand(definition, ta)) orelse return null;
        defer oa.deinit();
        var ob = (try self.operand(definition, tb)) orelse return null;
        defer ob.deinit();
        var result = (try interpolation.combineSyntax(self.allocator, oa.value(), ob.value(), p, op)) orelse return null;
        var kept = false;
        defer if (!kept) result.deinit();
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(self.allocator);
        try result.serialize(&text, self.allocator);
        // What is made of two values is tainted where one of them is (CSS Values 5 8.7.2: a url() that it is in would tell
        // the value of the attribute), and all of it, at each end too, as in Chrome and Firefox.
        const Text = css.custom_properties.Text;
        const combined = if (isTainted(a) or isTainted(b)) try Text.ofTainted(self.allocator, if (op == .interpolate and p == 0) ta.bytes else if (op == .interpolate and p == 1) tb.bytes else text.items) else try Text.create(self.allocator, text.items);
        if (self.typed) |typed| {
            typed.put(combined, result) catch |err| {
                combined.release();
                return err;
            };
            kept = true;
        }
        return combined;
    }

    fn isTainted(v: CustomValue) bool {
        return if (v) |text| text.taint.len != 0 else false;
    }

    /// `text`'s typed value: the one an earlier combination kept, else
    /// `text` parsed by `definition`; null when it does not parse.
    fn operand(self: CustomOps, definition: *const css.syntax_definitions.Definition, text: *css.custom_properties.Text) Allocator.Error!?Operand {
        if (self.typed) |typed| if (typed.find(text)) |value| return .{ .kept = value };
        const parsed = (try css.syntax_values.parse(definition, .{ .allocator = self.allocator }, text.bytes)) orelse return null;
        return .{ .parsed = parsed };
    }

    const Operand = union(enum) {
        kept: *const css.syntax_values.Value,
        parsed: css.syntax_values.Value,

        fn value(self: *const Operand) *const css.syntax_values.Value {
            return switch (self.*) {
                .kept => |v| v,
                .parsed => |*v| v,
            };
        }
        fn deinit(self: *Operand) void {
            if (self.* == .parsed) self.parsed.deinit();
        }
    };
};

/// The typed values of the custom property texts one evaluation of the
/// stack (animatedBlock) combines. A combination's result travels as text
/// (custom properties are token streams), but the next combination starts
/// from the typed value it serialized, never from that text: the text of a
/// registered <color> is its FINAL, clamped rgb(), while CSS Values 4 3.1
/// clamps "only ... the final result of applying all interpolation-related
/// operations" (custom-property-animation-color's iterationComposite case
/// accumulates 100 to 300 and interpolates back to 250; Chrome 157, Firefox
/// 159 and Safari 27.2 pass it). Blink's CSS*InterpolationType keep the
/// same values typed (InterpolableValue) between steps. Each entry holds a
/// reference to its text, so no text it names is freed - and its address
/// reused - while the table lives.
const TypedCustoms = struct {
    allocator: Allocator,
    entries: std.ArrayListUnmanaged(Entry) = .empty,

    const Entry = struct { text: *css.custom_properties.Text, value: css.syntax_values.Value };

    fn find(self: *const TypedCustoms, text: *const css.custom_properties.Text) ?*const css.syntax_values.Value {
        for (self.entries.items) |*entry| if (entry.text == text) return &entry.value;
        return null;
    }

    /// Keep `value` (OWNED: taken only on success) as `text`'s typed value.
    fn put(self: *TypedCustoms, text: *css.custom_properties.Text, value: css.syntax_values.Value) Allocator.Error!void {
        try self.entries.ensureUnusedCapacity(self.allocator, 1);
        text.retain();
        self.entries.appendAssumeCapacity(.{ .text = text, .value = value });
    }

    fn deinit(self: *TypedCustoms) void {
        for (self.entries.items) |*entry| {
            entry.value.deinit();
            entry.text.release();
        }
        self.entries.deinit(self.allocator);
    }
};
