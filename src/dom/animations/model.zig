//! Web Animations 1 4.3-4.5: timelines, animation effects and animations,
//! and every procedure that changes an animation's timing.
//!
//! The models are OWNED by their interfaces' impls (made in initOwn, freed in
//! deinitOwn; hooks.zig reaches them). What one model keeps of another:
//!   - an animation's timeline and effect, a keyframe effect's target: what
//!     script can read back, so each is a TRACED edge from the owner's
//!     wrapper (engine.traceChild) plus a generation-checked Link to read it
//!     by - never a root;
//!   - an effect's animation, a timeline's document: back links, BORROWED and
//!     generation-checked.
//! A transition that no script has been handed has no wrapper, no edge and no keep (`Animation.is_unseen`): it is the registry's, which frees it and its
//! effect once it is over, and `css_transitions.show` gives it all three before anybody gets it.
//!
//! An animation keeps itself alive (engine.keepPlatformObjectAlive, counted
//! once by `kept`) while it has work the engine cannot see: a pending task,
//! a queued finish notification or event, a running timeline it advances
//! on, or a target it is relevant to (Blink: Animation::HasPendingActivity
//! and DocumentTimeline's animations_needing_update_, the element's effect
//! stack keeping in-effect animations).
//!
//! Spec: https://drafts.csswg.org/web-animations-1/#animations
const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const Longhand = @import("css").properties.Longhand;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const timing_mod = @import("timing.zig");
const promise_mod = @import("promise.zig");
const hooks = @import("hooks.zig");
const registry = @import("registry.zig");
const keyframes_mod = @import("keyframes.zig");
const node_holds = @import("../node_holds.zig");
const scroll_timelines = @import("../scroll_timelines.zig");
const css = @import("css");

const Allocator = std.mem.Allocator;
pub const Timing = timing_mod.Timing;

/// A link to an Instance that may be freed without telling the holder: the
/// slab generation names the object it was taken on.
pub const Link = struct {
    instance: *runtime.Instance,
    generation: u64,

    pub fn to(instance: *runtime.Instance) Link {
        return .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) };
    }

    /// The instance, while it is still the object this link was taken on.
    pub fn get(self: Link) ?*runtime.Instance {
        if (runtime.SlabAllocator.generationOf(self.instance) != self.generation) return null;
        return self.instance;
    }
};

/// 5.4.1 animation classes, in inter-class composite order.
pub const Class = enum(u2) { css_transition, css_animation, script };

pub const PlayState = enum { idle, running, paused, finished };
pub const ReplaceState = enum { active, removed, persisted };
pub const Composite = enum { replace, add, accumulate };

// ============================================================================
// Timelines (4.3)
// ============================================================================

pub const Timeline = struct {
    /// By value in the timeline's State: a scroll and a pointer timeline have a level of their own above it.
    pub const embedded_in_state = true;

    /// Back link to its own instance.
    instance: *runtime.Instance,
    /// A document timeline's document (4.3.1).
    document: ?Link = null,
    /// 4.3.1 the origin time, ms relative to the document's time origin.
    origin_time: f64 = 0,
    /// A scroll or a view progress timeline's, whose time is a percentage
    /// (scroll_timelines.zig). OWNED. Null for a document timeline, and for one
    /// that Crane cannot run (a pointer timeline: inactive).
    progress: ?*scroll_timelines.Progress = null,

    /// The model goes with its object.
    pub fn deinit(self: *Timeline) void {
        if (self.progress) |progress| progress.destroy();
        self.progress = null;
    }

    /// 4.3 the timeline's current time: for a document timeline, the
    /// document's animation time less the origin time; unresolved while
    /// the document is not an active document (4.3.1). For one with a progress,
    /// where it was when it was looked at last.
    pub fn currentTime(self: *const Timeline) ?f64 {
        if (self.progress) |progress| return progress.time();
        const link = self.document orelse return null;
        const document = link.get() orelse return null;
        const time = registry.documentTime(document) orelse return null;
        return time - self.origin_time;
    }

    /// 4.3.1 "convert a timeline time to an origin-relative time". One that goes
    /// by a position has no such times: its events are in the composite order.
    pub fn toOriginRelative(self: *const Timeline, time: ?f64) ?f64 {
        if (self.progress != null) return null;
        const t = time orelse return null;
        if (self.currentTime() == null) return null;
        return t + self.origin_time;
    }

    /// The document the timeline is associated with, while it lives.
    pub fn documentInstance(self: *const Timeline) ?*runtime.Instance {
        if (self.progress) |progress| return progress.document.get();
        const link = self.document orelse return null;
        return link.get();
    }
};

// ============================================================================
// Animation effects (4.6) and keyframe effects (5.3)
// ============================================================================

pub const Effect = struct {
    /// (One byte, which an effect has room for: a page has one for each row of a list that fades, and sixteen more made each a size class larger.)
    pub const Layer = packed struct(u8) {
        /// It is found (effect_stack.zig `madeBy`), and the keyframes are the same since (`setKeyframes`).
        known: bool = false,
        /// A stacking context.
        stacks: bool = false,
        /// What holds the fixed boxes in it, as one with a `transform` does, and as one with a `filter`.
        moves: bool = false,
        filters: bool = false,
        /// Whatever its values are, the box of its element is made from one of them, or may be: a size, a colour that a container is asked for by name.
        boxes: bool = false,
        /// They say where the box is seen, of one that is transformed.
        places: bool = false,
        /// One of them is `opacity`.
        fades: bool = false,
        _: u1 = 0,

        pub fn holds(self: Layer) bool {
            return self.moves or self.filters;
        }

        /// It is on `longhand`, which has no logical name.
        pub fn meets(self: *Layer, longhand: Longhand) void {
            switch (longhand) {
                .transform, .translate, .rotate, .scale, .offset_path, .perspective => {
                    self.stacks = true;
                    self.moves = true;
                },
                .filter, .backdrop_filter => {
                    self.stacks = true;
                    self.filters = true;
                },
                .opacity => {
                    self.stacks = true;
                    self.fades = true;
                },
                .mix_blend_mode, .isolation, .clip_path, .mask_image => self.stacks = true,
                else => {},
            }
        }
    };

    allocator: Allocator,
    /// Back link to its own instance.
    instance: *runtime.Instance,
    timing: Timing = .{},
    /// 4.6.2 the associated animation: BORROWED back link.
    animation: ?Link = null,
    /// Web Animations 2 2.9 the parent group (groups.zig, whose edge keeps it).
    parent: ?Link = null,
    /// A KeyframeEffect (5.3); a bare AnimationEffect has no target.
    keyframe_effect: bool = false,
    /// 5.3 the target element, kept for the effect and for script by one
    /// counted reference, named to the collector (`traceHeldNodes`; GitHub
    /// #785): an animation of an element script never touched makes no wrapper
    /// for it. None for a bare AnimationEffect.
    target_hold: node_holds.NodeMemberHold = .{},
    /// The target pseudo-selector, OWNED; null for the element itself.
    pseudo: ?[]u8 = null,
    composite: Composite = .replace,
    /// Web Animations 2 the iteration composite operation (kept; applied
    /// with the animated values).
    iteration_accumulate: bool = false,
    /// Another number for whatever it or its animation was given: keyframes, a
    /// target, a composition, a timing, a state (`Animation.settle`,
    /// `registry.effectChanged`). What the time alone moves is its `place`.
    given: u64 = 0,
    /// What the properties that it is on make of the box of its element.
    layer: Layer = .{},
    /// Its `place` that was told last: when it was given something, or in a
    /// frame (`Animation.timeMoved`).
    seen_at: Place = .{},
    keyframes: keyframes_mod.List = .{},
    /// The tree scope (opaque, css.cascade.TreeScopeRef.serial) tree-scoped
    /// names in the keyframes' values resolve in: a CSS animation's
    /// @keyframes rule's - the tree it was found in (CSS Scoping 3
    /// tree-scoped references; CSS Mixins 1 §3: a <dashed-function> in a
    /// keyframe names that tree's custom functions, GH #609). 0, the
    /// document's, for keyframes a script gave.
    tree_scope: u64 = 0,

    /// The edge an engine that traces no held node keeps in the hold's place.
    const target_slot: engine.TracedSlot = .{ .name = "KeyframeEffect:target" };

    /// VTable.trace_held_nodes (AnimationEffect's impl, whose state this is).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const effect = hooks.effectOf(instance) orelse return;
        effect.target_hold.trace(tracer);
    }

    pub fn deinit(self: *Effect) void {
        self.timing.deinit(self.allocator);
        if (self.pseudo) |pseudo| self.allocator.free(pseudo);
        self.keyframes.deinit(self.allocator);
    }

    /// 5.3 its keyframes are `list`, which it owns from here on.
    pub fn setKeyframes(self: *Effect, list: keyframes_mod.List) void {
        self.keyframes.deinit(self.allocator);
        self.keyframes = list;
        self.layer = .{};
    }

    /// The associated animation's model, while it lives.
    pub fn animationModel(self: *const Effect) ?*Animation {
        const link = self.animation orelse return null;
        const instance = link.get() orelse return null;
        return hooks.animationOf(instance);
    }

    /// The target element, while it lives.
    pub fn targetElement(self: *const Effect) ?*runtime.Instance {
        return self.target_hold.get();
    }

    /// 5.3 "set the target element", or let it go (the effect's teardown).
    pub fn setTarget(self: *Effect, element: ?*runtime.Instance) void {
        // The index has it at the target that it had (effect_stack.TargetIndex.give).
        if (self.animation != null) if (registry.of(self.instance.ctx)) |own| own.targets.moved();
        self.target_hold.set(self.instance, element, target_slot);
    }

    /// 4.6.3 the local time: the associated animation's current time.
    pub fn localTime(self: *const Effect) ?f64 {
        const animation = self.animationModel() orelse return null;
        return animation.currentTime();
    }

    /// 4.6.6-4.7 for the effect's local time now.
    pub fn computed(self: *const Effect) timing_mod.Computed {
        return self.computedWith(false);
    }

    pub fn computedWith(self: *const Effect, inclusive: bool) timing_mod.Computed {
        const animation = self.animationModel();
        // 4.6.6 "animation direction": backwards when the associated
        // animation's playback rate is less than zero.
        const backwards = if (animation) |a| a.playback_rate < 0 else false;
        const local = if (animation) |a| a.currentTime() else null;
        const at_boundary = if (animation) |a| a.isAtBoundary() else false;
        var room: Timing = undefined;
        return timing_mod.compute(self.usedTiming(&room), local, backwards, inclusive or at_boundary);
    }

    /// The timing that its phases are taken from: as specified, or in relation to
    /// how much its animation has of a timeline with an end (`Timing.within`, in
    /// `room`).
    pub fn usedTiming(self: *const Effect, room: *Timing) *const Timing {
        const animation = self.animationModel() orelse return &self.timing;
        if (!animation.isOnProgress()) return &self.timing;
        room.* = self.timing.within(@max(animation.attached[1] - animation.attached[0], 0));
        return room;
    }

    /// Where an effect is. The iteration progress, the current iteration and
    /// the before flag, which its values are taken at (5.3.4), are made of its
    /// timing, its phase and its active time (4.7.3 to 4.7.8): these are enough,
    /// where its easing moves with the time. One with steps stands still between
    /// two of them.
    pub const Place = struct {
        phase: timing_mod.Phase = .idle,
        /// The active time (4.7.2), or what steps make of it. Null: not in effect.
        at: ?f64 = null,
        /// The current iteration (4.7.5) of one with steps.
        iteration: f64 = 0,

        pub fn eql(a: Place, b: Place) bool {
            return a.phase == b.phase and a.at == b.at and a.iteration == b.iteration;
        }
    };

    pub fn place(self: *const Effect) Place {
        const animation = self.animationModel();
        const local = if (animation) |a| a.currentTime() else null;
        const backwards = if (animation) |a| a.playback_rate < 0 else false;
        const at_boundary = if (animation) |a| a.isAtBoundary() else false;
        var room: Timing = undefined;
        const timing = self.usedTiming(&room);
        const phase = timing_mod.phase(timing, local, backwards, at_boundary);
        const active_time = timing_mod.activeTime(timing, local, phase) orelse return .{ .phase = phase };
        switch (self.timing.easing.function) {
            .linear, .cubic => return .{ .phase = phase, .at = active_time },
            .steps, .points => {
                const made = timing_mod.compute(timing, local, backwards, at_boundary);
                return .{ .phase = phase, .at = made.progress, .iteration = made.current_iteration orelse 0 };
            },
        }
    }

    /// 4.6.6 "in play": in the active phase, and its animation not finished.
    pub fn inPlay(self: *const Effect) bool {
        const animation = self.animationModel() orelse return false;
        return self.place().phase == .active and animation.playState() != .finished;
    }

    /// 4.6.6 "current".
    pub fn isCurrent(self: *const Effect) bool {
        const animation = self.animationModel() orelse return false;
        const the_phase = self.place().phase;
        if (the_phase == .active and animation.playState() != .finished) return true;
        if (the_phase == .before and animation.playback_rate > 0) return true;
        if (the_phase == .after and animation.playback_rate < 0) return true;
        // "... associated with an animation not in the idle play state with a
        // non-null associated timeline that is not monotonically increasing."
        return animation.isOnProgress() and animation.playState() != .idle;
    }

    /// 4.6.6 "in effect": a resolved active time.
    pub fn isInEffect(self: *const Effect) bool {
        return self.place().at != null;
    }
};

// ============================================================================
// Animations (4.5)
// ============================================================================

/// One end of an animation attachment range: `normal`, or a place in the timeline or in one of its named ranges.
pub const RangeEnd = struct {
    name: ?scroll_timelines.Range = null,
    /// A <length-percentage>, null for `normal`. OWNED.
    offset: ?css.numeric_values.Number = null,

    pub fn release(self: RangeEnd) void {
        if (self.offset) |offset| offset.unref();
    }

    pub fn eql(a: RangeEnd, b: RangeEnd) bool {
        if (a.name != b.name or (a.offset == null) != (b.offset == null)) return false;
        return if (a.offset) |offset| offset.eql(b.offset.?) else true;
    }

    /// As a time of the timeline that `sample` is of. A timeline that has no named ranges has all of itself for each: as Chrome 160, Firefox 162 and Safari 27.3 have it (the
    /// text says nothing of it).
    fn on(self: RangeEnd, sample: *const scroll_timelines.Sample, allocator: Allocator, is_end: bool) f64 {
        const offset = self.offset orelse return if (is_end) scroll_timelines.whole else 0;
        return sample.placeIn(allocator, if (sample.ranges == null) null else self.name, offset) orelse invariant.fail(@src(), "a timeline without named ranges has all of itself for each");
    }
};

pub const Animation = struct {
    allocator: Allocator,
    /// Back link to its own instance.
    instance: *runtime.Instance,
    class: Class = .script,
    /// The position in the global animation list (4.5): creation order.
    sequence: u64 = 0,
    id: []u8 = &.{},
    timeline: ?Link = null,
    effect: ?Link = null,
    start_time: ?f64 = null,
    hold_time: ?f64 = null,
    /// 4.5.12 the previous current time.
    previous_current_time: ?f64 = null,
    /// The hold time is one that a script set, behind an end.
    holds_sought: bool = false,
    playback_rate: f64 = 1,
    /// 4.5.15.2 the pending playback rate.
    pending_playback_rate: ?f64 = null,
    pending_play: bool = false,
    pending_pause: bool = false,
    /// Web Animations 2 2.3.7, "auto align start time": the start time is where
    /// the part of the timeline begins that the animation has, or ends where it
    /// plays backwards, each time that the timeline is looked at.
    auto_align: bool = false,
    /// The animation attachment range (Scroll-driven Animations 1, Appendix A).
    range: [2]RangeEnd = .{ .{}, .{} },
    /// The same as times of its timeline, as it was looked at last.
    attached: [2]f64 = .{ 0, scroll_timelines.whole },
    replace_state: ReplaceState = .active,
    ready: promise_mod.Slot = .{ .slot = .{ .name = "Animation:ready" }, .status = .fulfilled },
    finished: promise_mod.Slot = .{ .slot = .{ .name = "Animation:finished" }, .status = .pending },
    /// 4.5.12 step 5.2: a microtask to run the finish notification steps is
    /// queued; `finish_serial` cancels it ("cancel any queued microtask").
    finish_queued: bool = false,
    finish_serial: u32 = 0,
    /// Events queued for this animation and not dispatched yet.
    queued_events: u32 = 0,
    /// One keepPlatformObjectAlive of this model's own; of one that is unseen, that it has work still.
    kept: bool = false,
    /// A transition that no script has been handed yet, nor its effect (css_transitions.show): neither has a wrapper, and the registry frees them
    /// (`Registry.letGoOfThoseOver`).
    is_unseen: bool = false,
    /// Unseen, and in the registry's list of those that have no work any more.
    is_over: bool = false,
    /// A frame has found nothing to do for it, and will not while nothing is given to it: time alone does not move it, and all that it had
    /// to tell is told (`isAtRest`). Whatever it is given wakes it (`registry.wake`).
    rests: bool = false,
    /// It is in the list of those that a frame looks at (`Registry.awake`), which it leaves in the next frame after it has come to rest.
    in_awake: bool = false,
    /// Its place in the global animation list, by which that list is in order. (`sequence` moves.)
    listed: u64 = 0,
    /// A CSS animation's or transition's own state (css_events.zig).
    css: ?*@import("css_events.zig").State = null,

    /// Nearly every animation has both, and a place for each in its wrapper (engine.TracedSlot.field).
    pub const traced_fields: u8 = 2;
    pub const timeline_slot: engine.TracedSlot = .{ .name = "Animation:timeline", .field = 0 };
    pub const effect_slot: engine.TracedSlot = .{ .name = "Animation:effect", .field = 1 };

    /// The owner frees its instance: what the model owns goes. A collected
    /// owner's edges went with its wrapper (`owner_live` false).
    pub fn deinit(self: *Animation, owner_live: bool) void {
        // The index may have its effect, which a script can hold for longer (as `Effect.setTarget`).
        // (Nobody holds that of one that is unseen: it goes with it, and the index asks of each whether it is there.)
        if (self.effect != null and !self.is_unseen) if (registry.of(self.instance.ctx)) |own| own.targets.moved();
        self.ready.deinit(self.instance, owner_live);
        self.finished.deinit(self.instance, owner_live);
        if (self.id.len != 0) self.allocator.free(self.id);
        self.id = &.{};
        if (self.css) |state| @import("css_events.zig").destroy(self.allocator, state);
        self.css = null;
        for (&self.range) |*end| {
            end.release();
            end.* = .{};
        }
    }

    /// Its timeline has an end: a scroll or a view progress timeline, active or
    /// not ("a timeline that is not monotonically increasing").
    pub fn isOnProgress(self: *const Animation) bool {
        const timeline = self.timelineModel() orelse return false;
        return timeline.progress != null;
    }

    /// Web Animations 2 2.4.4, "at timeline boundary": an animation that ends
    /// where its timeline can be scrolled to and no further is not over there,
    /// for nobody could bring it behind its end. (By the text whatever ends
    /// before that place is so too, once the page is at its bottom: the hold
    /// time puts it at its end again. Such a one was over long before, and is:
    /// docs/deviations.md.) Chrome 160 goes by the text; Firefox 162 and Safari
    /// 27.3 ask whether the timeline is at 0 % or at 100 %, wherever that is, as
    /// an older text did.
    fn isAtBoundary(self: *const Animation) bool {
        const timeline = self.timelineModel() orelse return false;
        const sample = if ((timeline.progress orelse return false).sample) |*sample| sample else return false;
        if (!sample.atBoundary()) return false;
        return self.hold_time == null or self.start_time == null or self.hold_time == self.currentTimeIgnoringHold();
    }

    /// Where the animation is attached to its timeline, and where the keyframes
    /// are that named ranges say the place of. Whether any of it is another.
    pub fn attach(self: *Animation) bool {
        const effect = self.effectModel();
        const timeline = self.timelineModel();
        const progress = if (timeline) |model| model.progress else null;
        const sample: ?*const scroll_timelines.Sample = if (progress) |its| (if (its.sample) |*sample| sample else null) else null;
        const before = self.attached;
        self.attached = .{ 0, scroll_timelines.whole };
        if (sample) |now| for (&self.attached, self.range, 0..) |*to, end, i| {
            to.* = end.on(now, self.allocator, i == 1);
        };
        var moved = !std.meta.eql(before, self.attached);
        if (effect) |its| if (its.keyframes.place(self.allocator, progress != null, sample, self.attached)) {
            moved = true;
            its.given +%= 1;
        };
        return moved;
    }

    /// Another attachment range: the animation takes it.
    pub fn setRange(self: *Animation, index: u1, end: RangeEnd) void {
        const old = self.range[index];
        self.range[index] = end;
        old.release();
        if (!self.attach()) return;
        self.alignStart();
        self.updateFinishedState(false, false);
        self.settle();
    }

    /// Web Animations 2 2.3.7.1, "calculating an auto-aligned start time".
    pub fn alignStart(self: *Animation) void {
        // 1-2.
        if (!self.auto_align or !self.isOnProgress() or self.timelineTime() == null) return;
        // 3-4.
        const state = self.playState();
        if (state == .idle or (state == .paused and self.hold_time != null)) return;
        // 5-7.
        self.start_time = if (self.effectivePlaybackRate() >= 0) self.attached[0] else self.attached[1];
        // 8-9.
        self.applyPendingPlaybackRate();
        self.hold_time = null;
    }

    pub fn timelineModel(self: *const Animation) ?*Timeline {
        const link = self.timeline orelse return null;
        const instance = link.get() orelse return null;
        return hooks.timelineOf(instance);
    }

    pub fn effectModel(self: *const Animation) ?*Effect {
        const link = self.effect orelse return null;
        const instance = link.get() orelse return null;
        return hooks.effectOf(instance);
    }

    /// The timeline's current time: unresolved without an active timeline.
    pub fn timelineTime(self: *const Animation) ?f64 {
        const timeline = self.timelineModel() orelse return null;
        return timeline.currentTime();
    }

    /// 4.5 the document for timing: the timeline's document.
    pub fn documentForTiming(self: *const Animation) ?*runtime.Instance {
        const timeline = self.timelineModel() orelse return null;
        return timeline.documentInstance();
    }

    /// 4.5.1 the current time.
    pub fn currentTime(self: *const Animation) ?f64 {
        if (self.hold_time) |hold| return hold;
        return self.currentTimeIgnoringHold();
    }

    /// 4.5.1 with an unresolved hold time (4.5.12 step 1's "unconstrained").
    fn currentTimeIgnoringHold(self: *const Animation) ?f64 {
        // The start time first: one that has not started asks its timeline for nothing.
        const start = self.start_time orelse return null;
        const timeline_time = self.timelineTime() orelse return null;
        // "+ 0" turns a negative zero (a zero offset times a negative rate)
        // into zero: Blink's AnimationTimeDelta and Gecko's TimeDuration keep
        // times as integers, which have no negative zero, and script reads
        // 0 (updating-the-finished-state.html, a reversed animation seeked
        // to zero).
        return (timeline_time - start) * self.playback_rate + 0.0;
    }

    /// 4.5.15.2 the effective playback rate.
    pub fn effectivePlaybackRate(self: *const Animation) f64 {
        return self.pending_playback_rate orelse self.playback_rate;
    }

    /// 4.5.12 the associated effect end: the effect's end time, or zero.
    pub fn effectEnd(self: *const Animation) f64 {
        const effect = self.effectModel() orelse return 0;
        var room: Timing = undefined;
        return effect.usedTiming(&room).endTime();
    }

    pub fn hasPendingTask(self: *const Animation) bool {
        return self.pending_play or self.pending_pause;
    }

    /// 4.5.17 the play state.
    pub fn playState(self: *const Animation) PlayState {
        const current = self.currentTime();
        if (current == null and self.start_time == null and !self.hasPendingTask()) return .idle;
        if (self.pending_pause or (self.start_time == null and !self.pending_play)) return .paused;
        if (current) |time| {
            const rate = self.effectivePlaybackRate();
            if ((rate > 0 and time >= self.effectEnd()) or (rate < 0 and time <= 0)) return .finished;
        }
        return .running;
    }

    /// 4.5.15.2 "apply any pending playback rate".
    fn applyPendingPlaybackRate(self: *Animation) void {
        const pending = self.pending_playback_rate orelse return;
        const was = self.playback_rate;
        self.playback_rate = pending;
        self.pending_playback_rate = null;
        // Whether its effect is yet to come goes by which way it plays (`Effect.isCurrent`), and that may be all that is another: no step of the pending tasks tells of it
        // (GitHub #2650).
        if ((was > 0) != (pending > 0) or (was < 0) != (pending < 0)) if (self.effectModel()) |effect| registry.effectTurned(effect);
    }

    /// 4.6.7 relevant: its effect current or in effect, and not removed.
    pub fn isRelevant(self: *const Animation) bool {
        if (self.replace_state == .removed) return false;
        const effect = self.effectModel() orelse return false;
        return effect.isCurrent() or effect.isInEffect();
    }

    // ------------------------------------------------------------------
    // 4.5.2 Setting the timeline
    // ------------------------------------------------------------------

    pub fn setTimeline(self: *Animation, new_timeline: ?*runtime.Instance) void {
        // 1-2.
        const old = if (self.timeline) |link| link.get() else null;
        if (old == new_timeline and (self.timeline == null) == (new_timeline == null)) return;
        // (The numbers of Web Animations 2, 2.3.1, from here on.) 3-6.
        const previous_state = self.playState();
        const previous_time = self.currentTime();
        const previous_end = self.effectEnd();
        const previous_progress: ?f64 = if (previous_time) |time| (if (previous_end == 0) 0 else time / previous_end) else null;
        const was_on_progress = self.isOnProgress();
        // 8. The traced edge follows the member script reads.
        if (new_timeline) |timeline| {
            // traced-edges: leak-shape: the timeline is a generation Link (Link.get answers null once it is freed), so a lost edge never reads a freed timeline
            engine.traceChild(self.instance, timeline, timeline_slot);
            self.timeline = Link.to(timeline);
        } else {
            if (self.timeline != null) engine.forgetTracedChild(self.instance, timeline_slot);
            self.timeline = null;
        }
        _ = self.attach();
        // 9.
        if (self.isOnProgress()) {
            self.applyPendingPlaybackRate();
            self.auto_align = true;
            self.start_time = null;
            self.hold_time = null;
            switch (previous_state) {
                .finished, .running => {
                    if (!self.hasPendingTask()) self.ready.replace(self.instance, .pending);
                    self.pending_play = true;
                },
                .paused => if (previous_progress) |progress| {
                    self.hold_time = progress * self.effectEnd();
                },
                .idle => {},
            }
        } else if (was_on_progress) {
            if (previous_progress) |progress| {
                self.setCurrentTime(progress * self.effectEnd()) catch |err| invariant.unexpected(err, @src());
            } else if (self.pending_play and self.start_time == null) {
                // (One that waited on an inactive timeline begins, as `play` has one
                // begin that has no time: the text leaves it waiting for good, and
                // Chrome 160, Firefox 162 and Safari 27.3 do not; WPT
                // scroll-animations/css/scroll-timeline-dynamic.tentative.html.)
                self.hold_time = if (self.playback_rate >= 0 or std.math.isInf(self.effectEnd())) 0 else self.effectEnd();
            }
        }
        // 10.
        if (self.start_time != null) self.hold_time = null;
        // 11.
        self.updateFinishedState(false, false);
        // Events queued for the old document for timing stay in its queue.
        self.settle();
    }

    // ------------------------------------------------------------------
    // 4.5.3 Setting the associated effect
    // ------------------------------------------------------------------

    pub fn setEffect(self: *Animation, new_effect: ?*runtime.Instance) void {
        // 1-2.
        const old = if (self.effect) |link| link.get() else null;
        if (old == new_effect and (self.effect == null) == (new_effect == null)) return;
        // 3-4. "Reschedule" a pending task: it runs when the animation is
        // ready, which does not depend on the effect here.
        // 5. A new effect leaves its previous animation first.
        if (new_effect) |instance| if (hooks.effectOf(instance)) |effect| {
            // Web Animations 2 2.4.1: "is removed from its parent group before being associated with the animation".
            if (effect.parent != null) @import("groups.zig").remove(instance);
            if (effect.animationModel()) |previous| if (previous != self) previous.setEffect(null);
        };
        // The old effect no longer has an associated animation.
        if (self.effectModel()) |effect| {
            // (The index has it, and is not told of it by what is given to the new one.)
            if (registry.of(self.instance.ctx)) |own| {
                own.changes +%= 1;
                own.targets.moved();
            }
            registry.targetMoves(effect, .given);
            effect.animation = null;
        }
        // 6.
        if (new_effect) |instance| {
            // traced-edges: leak-shape: the effect is a generation Link (Link.get answers null once it is freed), so a lost edge never reads a freed effect
            engine.traceChild(self.instance, instance, effect_slot);
            self.effect = Link.to(instance);
            if (hooks.effectOf(instance)) |effect| effect.animation = Link.to(self.instance);
        } else {
            if (self.effect != null) engine.forgetTracedChild(self.instance, effect_slot);
            self.effect = null;
        }
        _ = self.attach();
        // 7.
        self.updateFinishedState(false, false);
        self.settle();
    }

    // ------------------------------------------------------------------
    // 4.5.4 Setting the current time
    // ------------------------------------------------------------------

    /// "Silently set the current time".
    fn silentlySetCurrentTime(self: *Animation, seek_time: ?f64) error{TypeError}!void {
        // 1.
        const seek = seek_time orelse {
            if (self.currentTime() != null) return error.TypeError;
            return;
        };
        self.auto_align = false;
        // 2.
        const timeline_time = self.timelineTime();
        if (self.hold_time != null or self.start_time == null or timeline_time == null or self.playback_rate == 0) {
            self.hold_time = seek;
        } else {
            self.start_time = timeline_time.? - (seek / self.playback_rate);
        }
        // 3.
        if (timeline_time == null) self.start_time = null;
        // 4.
        self.previous_current_time = null;
    }

    /// "Set the current time" (the currentTime setter).
    pub fn setCurrentTime(self: *Animation, seek_time: ?f64) error{TypeError}!void {
        // 1.
        try self.silentlySetCurrentTime(seek_time);
        // 2. A pending pause completes now.
        if (self.pending_pause) {
            self.hold_time = seek_time;
            self.applyPendingPlaybackRate();
            self.start_time = null;
            self.pending_pause = false;
            self.ready.resolve(self.instance);
        }
        // 3.
        self.updateFinishedState(true, false);
        self.settle();
    }

    // ------------------------------------------------------------------
    // 4.5.5 Setting the start time
    // ------------------------------------------------------------------

    pub fn setStartTime(self: *Animation, new_start_time: ?f64) void {
        self.auto_align = false;
        // 1.
        const timeline_time = self.timelineTime();
        // 2.
        if (timeline_time == null and new_start_time != null) self.hold_time = null;
        // 3.
        const previous_current_time = self.currentTime();
        // 4.
        self.applyPendingPlaybackRate();
        // 5.
        self.start_time = new_start_time;
        // 6.
        if (new_start_time != null) {
            if (self.playback_rate != 0) self.hold_time = null;
        } else self.hold_time = previous_current_time;
        // 7.
        if (self.hasPendingTask()) {
            self.pending_play = false;
            self.pending_pause = false;
            self.ready.resolve(self.instance);
        }
        // 8.
        self.updateFinishedState(true, false);
        self.settle();
    }

    // ------------------------------------------------------------------
    // 4.5.8 Playing
    // ------------------------------------------------------------------

    /// What the constructor (6.4) and `play` leave of an unseen animation with `new_timeline`, a document's, and `new_effect`: it waits for the next frame at its start. Each
    /// step of those tells everybody of it, which nobody has heard of (GitHub #1543). Where its end is there too (`endTime` 0, GitHub #2639), it is finished from here on, as
    /// one that has run: that frame has its events and takes it from the running ones.
    pub fn beginUnseen(self: *Animation, new_timeline: *runtime.Instance, new_effect: *Effect) void {
        invariant.assert(self.is_unseen and new_effect.animation == null, @src());
        self.timeline = Link.to(new_timeline);
        self.effect = Link.to(new_effect.instance);
        new_effect.animation = Link.to(self.instance);
        self.hold_time = 0;
        self.previous_current_time = 0;
        self.ready.status = .pending;
        self.pending_play = true;
        if (comptime builtin.mode == .debug) self.assertPlayed();
        self.settle();
    }

    /// `beginUnseen` leaves what the steps themselves leave, whatever the times of the effect are, whose end may be where it begins (GitHub #2639): they are done beside it, on a copy
    /// of which nobody hears, for each transition of a Debug build.
    fn assertPlayed(self: *const Animation) void {
        var played = self.*;
        played.hold_time = null;
        played.previous_current_time = null;
        played.pending_play = false;
        _ = played.stateAtItsEnd(false);
        invariant.assert(played.playTimes(true) catch false, @src());
        played.pending_play = true;
        const state = played.stateAtItsEnd(false);
        invariant.assert(state == self.playState(), @src());
        inline for (.{ "hold_time", "start_time", "previous_current_time", "pending_play", "pending_pause", "pending_playback_rate", "auto_align", "holds_sought", "attached" }) |name|
            invariant.assert(std.meta.eql(@field(played, name), @field(self, name)), @src());
    }

    pub fn play(self: *Animation, auto_rewind: bool) error{InvalidStateError}!void {
        try self.playSteps(auto_rewind);
        self.settle();
    }

    fn playSteps(self: *Animation, auto_rewind: bool) error{InvalidStateError}!void {
        const has_pending_ready_promise = self.hasPendingTask();
        // 1-10.
        if (!try self.playTimes(auto_rewind)) return;
        // 11.
        if (!has_pending_ready_promise) self.ready.replace(self.instance, .pending);
        // 12. The pending play task runs when the animation is ready: at its
        // document for timing's next "update animations and send events".
        self.pending_play = true;
        // 13.
        self.updateFinishedState(false, false);
    }

    /// Steps 1 to 10 of `play`, which move its times and tell nobody. Whether the others follow.
    fn playTimes(self: *Animation, auto_rewind: bool) error{InvalidStateError}!bool {
        // 1-3.
        const aborted_pause = self.pending_pause;
        var seek_time: ?f64 = null;
        const current = self.currentTime();
        const rate = self.effectivePlaybackRate();
        const effect_end = self.effectEnd();
        const on_progress = self.isOnProgress();
        // 4. (Web Animations 2 2.3.7, "enable seek".)
        if (auto_rewind and !on_progress) {
            if (rate >= 0 and (current == null or current.? < 0 or current.? >= effect_end)) {
                seek_time = 0;
            } else if (rate < 0 and (current == null or current.? <= 0 or current.? > effect_end)) {
                if (std.math.isPositiveInf(effect_end)) return error.InvalidStateError;
                seek_time = effect_end;
            }
        }
        // 5.
        if (seek_time == null and self.start_time == null and current == null and (!on_progress or rate == 0)) seek_time = 0;
        // 6.
        if (seek_time) |seek| self.hold_time = seek;
        // 7. On a timeline with an end the animation begins where its part of
        // it does, once that is known. (The text says so of `auto_rewind` alone,
        // which a style's animation has not as it begins: it would never play.)
        if (on_progress and (auto_rewind or (current == null and self.start_time == null))) {
            self.auto_align = true;
            if (seek_time == null) self.hold_time = current;
        }
        // 8.
        if (self.hold_time != null) self.start_time = null;
        // 9.
        if (self.hasPendingTask()) {
            self.pending_play = false;
            self.pending_pause = false;
        }
        // 10.
        return !(self.hold_time == null and seek_time == null and !aborted_pause and self.pending_playback_rate == null and !(on_progress and self.start_time == null));
    }

    // ------------------------------------------------------------------
    // 4.5.9 Pausing
    // ------------------------------------------------------------------

    pub fn pause(self: *Animation) error{InvalidStateError}!void {
        // 1-2.
        if (self.pending_pause) return;
        if (self.playState() == .paused) return;
        // 3-6. (Web Animations 2 2.3.8: on a timeline with an end it is held where
        // it is once that is known.)
        if (self.currentTime() == null) {
            if (self.isOnProgress()) {
                self.auto_align = true;
            } else if (self.playback_rate >= 0) {
                self.hold_time = 0;
            } else {
                const effect_end = self.effectEnd();
                if (std.math.isPositiveInf(effect_end)) return error.InvalidStateError;
                self.hold_time = effect_end;
            }
        }
        // 7-8.
        var has_pending_ready_promise = false;
        if (self.pending_play) {
            self.pending_play = false;
            has_pending_ready_promise = true;
        }
        // 9.
        if (!has_pending_ready_promise) self.ready.replace(self.instance, .pending);
        // 10.
        self.pending_pause = true;
        // 11.
        self.updateFinishedState(false, false);
        self.settle();
    }

    // ------------------------------------------------------------------
    // The pending tasks, run when the animation is ready (4.5.6)
    // ------------------------------------------------------------------

    /// The animation is ready (4.5.6): its pending play or pause task runs,
    /// with `ready_time` the timeline's time now. Crane has no compositor to
    /// set up, so an animation is ready at its document for timing's next
    /// "update animations and send events" with an active timeline (WebKit
    /// runs the pending tasks there too: AnimationTimelinesController::
    /// updateAnimationsAndSendEvents).
    pub fn runPendingTasks(self: *Animation) void {
        if (!self.hasPendingTask()) return;
        const ready_time = self.timelineTime() orelse return;
        // (Web Animations 2 2.3.3.)
        if (self.start_time == null and self.hold_time == null) return;
        if (self.pending_play) {
            self.pending_play = false;
            // 12.3.
            if (self.hold_time) |hold| {
                self.applyPendingPlaybackRate();
                self.start_time = if (self.playback_rate == 0) ready_time else ready_time - hold / self.playback_rate;
                if (self.playback_rate != 0) self.hold_time = null;
            } else if (self.start_time != null and self.pending_playback_rate != null) {
                const current_time_to_match = (ready_time - self.start_time.?) * self.playback_rate;
                self.applyPendingPlaybackRate();
                if (self.playback_rate == 0) self.hold_time = current_time_to_match;
                self.start_time = if (self.playback_rate == 0) ready_time else ready_time - current_time_to_match / self.playback_rate;
            }
            // 12.4-12.5.
            self.ready.resolve(self.instance);
            self.updateFinishedState(false, false);
            registry.began(self);
        } else if (self.pending_pause) {
            self.pending_pause = false;
            // 10.2.
            if (self.start_time != null and self.hold_time == null) self.hold_time = (ready_time - self.start_time.?) * self.playback_rate;
            // 10.3-10.6.
            self.applyPendingPlaybackRate();
            self.start_time = null;
            self.ready.resolve(self.instance);
            self.updateFinishedState(false, false);
            registry.began(self);
        }
    }

    // ------------------------------------------------------------------
    // 4.5.12 Updating the finished state
    // ------------------------------------------------------------------

    pub fn updateFinishedState(self: *Animation, did_seek: bool, synchronously_notify: bool) void {
        self.tellFinishedState(self.holdAtItsEnd(did_seek), synchronously_notify);
    }

    /// Steps 5 and 6, once `holdAtItsEnd` has said whether it is at its end.
    pub fn tellFinishedState(self: *Animation, current_finished_state: bool, synchronously_notify: bool) void {
        // 5.
        if (current_finished_state and !self.finished.isResolved()) {
            // (And where no script is, which alone could tell the microtask from now: it would have a context made for a page that has none.)
            if (synchronously_notify or self.instance.ctx.waitsForEngine()) {
                // 5.2: cancel a queued microtask and notify now.
                self.finish_serial +%= 1;
                self.finish_queued = false;
                self.finishNotificationSteps();
            } else if (!self.finish_queued) {
                self.queueFinishNotification();
            }
        }
        // 6.
        if (!current_finished_state and self.finished.isResolved()) self.finished.replace(self.instance, .pending);
    }

    /// Steps 1 to 4, alone where nobody is told of the end yet (css_events.
    /// `waitsToBeSeen`): the current time goes no further than that. Whether it is there.
    pub fn holdAtItsEnd(self: *Animation, did_seek: bool) bool {
        return self.stateAtItsEnd(did_seek) == .finished;
    }

    /// `holdAtItsEnd`, and the play state that it is in then.
    pub fn stateAtItsEnd(self: *Animation, did_seek: bool) PlayState {
        // 1.
        const unconstrained = if (did_seek) self.currentTime() else self.currentTimeIgnoringHold();
        // 2.
        if (unconstrained != null and self.start_time != null and !self.hasPendingTask()) {
            const time = unconstrained.?;
            const effect_end = self.effectEnd();
            // (On a timeline with an end it was behind this one if that has
            // come nearer, and is no longer, but where a script set it: WPT
            // scroll-animations/view-timelines/change-animation-range-updates-play-state.html,
            // scroll-timelines/updating-the-finished-state.html.)
            const previous = if (self.isOnProgress() and !self.holds_sought) null else self.previous_current_time;
            if (self.playback_rate > 0 and time >= effect_end) {
                self.hold_time = if (did_seek) time else if (previous) |before| @max(before, effect_end) else effect_end;
            } else if (self.playback_rate < 0 and time <= 0) {
                self.hold_time = if (did_seek) time else if (previous) |before| @min(before, 0) else 0;
            } else if (self.playback_rate != 0 and self.timelineTime() != null) {
                if (did_seek) if (self.hold_time) |hold| {
                    self.start_time = self.timelineTime().? - (hold / self.playback_rate);
                };
                self.hold_time = null;
            }
        }
        if (did_seek or self.hold_time == null) self.holds_sought = did_seek and self.hold_time != null;
        // 3.
        self.previous_current_time = self.currentTime();
        // 4.
        return self.playState();
    }

    fn queueFinishNotification(self: *Animation) void {
        const record = self.allocator.create(FinishMicrotask) catch return;
        record.* = .{ .allocator = self.allocator, .animation = Link.to(self.instance), .serial = self.finish_serial };
        engine.queueRealmMicrotask(self.instance.ctx, &FinishMicrotask.steps, record) catch {
            self.allocator.destroy(record);
            return;
        };
        self.finish_queued = true;
    }

    /// 4.5.12 step 5.1 "the finish notification steps".
    fn finishNotificationSteps(self: *Animation) void {
        // 1.
        if (self.playState() != .finished) return;
        // 2.
        self.finished.resolve(self.instance);
        // 3-6.
        const timeline_time = self.timelineTime();
        // 7. The scheduled event time: the associated effect end, as an
        // origin-relative time.
        const scheduled = self.animationTimeToOriginRelative(self.effectEnd());
        registry.queuePlaybackEvent(self, "finish", self.currentTime(), timeline_time, scheduled);
    }

    // ------------------------------------------------------------------
    // 4.5.13 Finishing
    // ------------------------------------------------------------------

    pub fn finish(self: *Animation) error{InvalidStateError}!void {
        // 1.
        const rate = self.effectivePlaybackRate();
        if (rate == 0 or (rate > 0 and std.math.isPositiveInf(self.effectEnd()))) return error.InvalidStateError;
        // 2.
        self.applyPendingPlaybackRate();
        // 3.
        const limit: f64 = if (self.playback_rate > 0) self.effectEnd() else 0;
        // 4.
        self.silentlySetCurrentTime(limit) catch |err| invariant.unexpected(err, @src());
        // 5.
        if (self.start_time == null) if (self.timelineTime()) |timeline_time| {
            self.start_time = timeline_time - (limit / self.playback_rate);
        };
        // 6.
        if (self.pending_pause and self.start_time != null) {
            self.hold_time = null;
            self.pending_pause = false;
            self.ready.resolve(self.instance);
        }
        // 7.
        if (self.pending_play and self.start_time != null) {
            self.pending_play = false;
            self.ready.resolve(self.instance);
        }
        // 8.
        self.updateFinishedState(true, true);
        self.settle();
    }

    // ------------------------------------------------------------------
    // 4.5.14 Canceling
    // ------------------------------------------------------------------

    pub fn cancel(self: *Animation) void {
        self.cancelSteps();
        // A CSS animation queues its animationcancel when it is canceled,
        // not at the next frame: a play() in the same task must not hide
        // the cancel (css-animations event-dispatch.tentative "Restart
        // animation after canceling animation immediately"; Gecko queues
        // a CSSAnimation's events from Cancel, Blink's event delegate sees
        // the phase change there).
        if (self.css) |state| if (state.kind == .animation) @import("css_events.zig").update(self);
        self.settle();
    }

    fn cancelSteps(self: *Animation) void {
        // 1.
        if (self.playState() != .idle) {
            self.resetPendingTasks();
            self.finished.rejectAbort(self.instance);
            self.finished.replace(self.instance, .pending);
            const timeline_time = self.timelineTime();
            const scheduled = if (self.timelineModel()) |timeline| timeline.toOriginRelative(timeline_time) else null;
            registry.queuePlaybackEvent(self, "cancel", null, timeline_time, scheduled);
            if (self.css != null) @import("css_events.zig").canceled(self);
        }
        // 2-3.
        self.hold_time = null;
        self.start_time = null;
    }

    /// 4.5.14 "reset an animation's pending tasks".
    fn resetPendingTasks(self: *Animation) void {
        // 1-3.
        if (!self.hasPendingTask()) return;
        self.pending_play = false;
        self.pending_pause = false;
        // 4.
        self.applyPendingPlaybackRate();
        // 5-7.
        self.ready.rejectAbort(self.instance);
        self.ready.replace(self.instance, .fulfilled);
    }

    // ------------------------------------------------------------------
    // 4.5.15 Speed control
    // ------------------------------------------------------------------

    /// 4.5.15.1 "set the playback rate" (the playbackRate setter).
    pub fn setPlaybackRate(self: *Animation, new_playback_rate: f64) void {
        // 1.
        self.pending_playback_rate = null;
        // 2-3.
        const previous_time = self.currentTime();
        const turned = (self.playback_rate < 0) != (new_playback_rate < 0);
        // 4.
        self.playback_rate = new_playback_rate;
        if (self.isOnProgress()) {
            // 6. "If animation is associated with a non-null timeline that is not
            // monotonically increasing", and it plays the other way from here on.
            if (turned) if (self.start_time) |start| if (!std.math.isInf(self.effectEnd())) {
                self.start_time = self.effectEnd() - start;
            };
            self.alignStart();
        } else if (self.timeline != null and previous_time != null) {
            // 5.
            self.setCurrentTime(previous_time) catch {};
        }
        self.updateFinishedState(true, false);
        self.settle();
    }

    /// 4.5.15.2 "seamlessly update the playback rate" (updatePlaybackRate).
    pub fn updatePlaybackRate(self: *Animation, new_playback_rate: f64) void {
        // 1.
        const previous_play_state = self.playState();
        // 2.
        self.pending_playback_rate = new_playback_rate;
        // 3.
        if (self.hasPendingTask()) {
            // The pending tasks apply it.
        } else if (previous_play_state == .idle or previous_play_state == .paused or self.currentTime() == null) {
            self.applyPendingPlaybackRate();
        } else if (previous_play_state == .finished) {
            const unconstrained = self.currentTimeIgnoringHold();
            const timeline_time = self.timelineTime();
            if (timeline_time) |time| {
                self.start_time = if (new_playback_rate == 0) time else time - ((unconstrained orelse 0) / new_playback_rate);
            }
            self.applyPendingPlaybackRate();
            self.updateFinishedState(false, false);
        } else {
            self.playSteps(false) catch {};
        }
        self.settle();
    }

    // ------------------------------------------------------------------
    // 4.5.16 Reversing
    // ------------------------------------------------------------------

    pub fn reverse(self: *Animation) error{InvalidStateError}!void {
        // 1.
        if (self.timelineTime() == null) return error.InvalidStateError;
        // 2-3.
        const original_pending_playback_rate = self.pending_playback_rate;
        // The additive inverse, written 0 - rate so that a zero rate stays
        // zero, not negative zero (reversing-an-animation.html: "reverse()
        // should preserve playbackRate if the playbackRate == 0"; browsers
        // read 0).
        self.pending_playback_rate = 0.0 - self.effectivePlaybackRate();
        // 4.
        self.playSteps(true) catch |err| {
            self.pending_playback_rate = original_pending_playback_rate;
            return err;
        };
        self.settle();
    }

    /// persist(): the replace state becomes persisted.
    pub fn persist(self: *Animation) void {
        self.replace_state = .persisted;
        self.settle();
    }

    // ------------------------------------------------------------------
    // 4.5.18.1 Time conversions for scheduled event times
    // ------------------------------------------------------------------

    /// "Convert an animation time to timeline time".
    pub fn animationTimeToTimelineTime(self: *const Animation, time: ?f64) ?f64 {
        const t = time orelse return null;
        if (std.math.isInf(t)) return null;
        if (self.playback_rate == 0) return null;
        const start = self.start_time orelse return null;
        return t * (1 / self.playback_rate) + start;
    }

    /// "Convert a timeline time to an origin-relative time", from a time
    /// relative to the animation's start time.
    pub fn animationTimeToOriginRelative(self: *const Animation, time: ?f64) ?f64 {
        // 1-2.
        const timeline_time = self.animationTimeToTimelineTime(time) orelse return time;
        // 3-6.
        const timeline = self.timelineModel() orelse return null;
        return timeline.toOriginRelative(timeline_time);
    }

    // ------------------------------------------------------------------
    // Keep-alive and frames
    // ------------------------------------------------------------------

    /// After any change: keep the animation alive while it has work the
    /// engine cannot see, and ask for a frame while its timing needs one
    /// (lesson: frames on demand need every owner to ask).
    pub fn settle(self: *Animation) void {
        // Every change to an animation ends here: the effect values may
        // have moved (effect_stack.component).
        if (self.effectModel()) |effect| registry.effectChanged(effect) else registry.noEffectChanged(self);
        self.attend();
    }

    /// `settle` in a frame, which has given the animation nothing but a time
    /// (`registry.updateAnimationsAndSendEvents`): the values of one that stands
    /// still are those of the last frame. (One that is over and fills, or is
    /// paused, was a change in each frame that its page had for another reason.)
    pub fn timeMoved(self: *Animation) void {
        self.timeMovedIn(self.playState());
    }

    /// `timeMoved` of one that is in `state`.
    pub fn timeMovedIn(self: *Animation, state: PlayState) void {
        if (self.effectModel()) |effect| {
            const place = effect.place();
            if (!place.eql(effect.seen_at)) {
                effect.seen_at = place;
                registry.effectMoved(effect);
                registry.targetMoves(effect, .time);
            } else if (registry.of(self.instance.ctx)) |own| @import("effect_stack.zig").assertIndexed(own, self, effect);
        }
        self.attendIn(state);
    }

    /// Whether time alone moves nothing of it, and it has nothing to do or to tell: it is over, stands or has not been started. It has been
    /// looked at in this frame, `seen_at` is where its effect is. (Blink takes such a one out of AnimationTimeline::
    /// animations_needing_update_, and Gecko's timeline out of its list, for it NeedsTicks() no more.)
    pub fn isAtRest(self: *const Animation) bool {
        if (self.queued_events != 0 or self.finish_queued) return false;
        // The timeline tells those that it moves (`registry.sampleTimelines`).
        if (self.isOnProgress()) return !self.waitsForFrame() and (if (self.css) |state| !state.waits else true);
        if (self.hasPendingTask()) return false;
        // Its time is held, or it has none. (One that is over by its times and not held yet is held in its next frame.)
        if (self.hold_time == null and self.start_time != null) return false;
        if (self.playState() == .running) return false;
        return if (self.css) |state| !state.waits else true;
    }

    /// Whether it has something for the next frame, and whoever asks of it is to see to it that there is one: an event, a task, or that it runs. One on a timeline with an end
    /// moves with that, which asks for its frames itself (a scroll does, and the watch over the boxes: dom.update_the_rendering), and has a task to do if the timeline is active,
    /// or was not looked at yet.
    pub fn waitsForFrame(self: *const Animation) bool {
        if (self.queued_events > 0) return true;
        const timeline = self.timelineModel();
        const progress = if (timeline) |model| model.progress else null;
        const its = progress orelse return self.hasPendingTask() or self.playState() == .running;
        return self.hasPendingTask() and !its.of_nobody and (!its.looked_at or its.sample != null);
    }

    /// The frames it needs, and whether it stays alive.
    pub fn attend(self: *Animation) void {
        self.attendIn(self.playState());
    }

    /// `play_state`: the one that it is in.
    fn attendIn(self: *Animation, play_state: PlayState) void {
        if (comptime builtin.mode == .debug) invariant.assert(play_state == self.playState(), @src());
        const on_progress = self.isOnProgress();
        const running = play_state == .running and !on_progress;
        const needs_frame = if (on_progress) self.waitsForFrame() else self.queued_events > 0 or self.hasPendingTask() or running;
        const document = self.documentForTiming();
        if (needs_frame) if (document) |d| registry.requestFrameFor(d);
        // A CSS animation that lost its owning element takes its place in
        // the global animation list when it leaves idle (css_animations).
        if (self.css != null) @import("css_animations.zig").settled(self);
        // A CSS transition is also kept while it is a member of its owning
        // element's running set (css_transitions; Blink's TransitionMap
        // Member), until it leaves that set; a CSS animation while its owning
        // element lists it (css_animations; Blink's running_animations_).
        // (One on a timeline with an end is kept for the element that it moves, and
        // for a task that it can do: the timeline may stay inactive for good.)
        const keep = (if (on_progress) needs_frame else self.hasPendingTask()) or self.queued_events > 0 or self.finish_queued or
            (running and document != null) or
            @import("css_transitions.zig").isRunningMember(self) or
            @import("css_animations.zig").isListedMember(self) or
            (self.isRelevant() and self.targetConnected()) or
            // And while the page has to hear of it yet (css_events.State.waits).
            (if (self.css) |state| state.waits else false);
        if (self.is_unseen) {
            self.kept = keep;
            if (!keep) registry.isOver(self);
            return;
        }
        if (keep == self.kept) return;
        if (!self.instance.ctx.hasEngine()) return;
        // A keep the engine could not record is not taken (lane traceerr1):
        // `kept` stays false, so no release ends another owner's keep, and
        // the next settle tries again. The animation's links are generation
        // Links: one collected meanwhile is read as gone.
        if (keep) {
            engine.keepPlatformObjectAliveChecked(self.instance) catch return;
        } else engine.releasePlatformObject(self.instance);
        self.kept = keep;
    }

    /// The realm's window goes: no step of it will run again here. One that a
    /// style made is idle, as no style asks for it any more, and nobody is
    /// left to hear of it.
    pub fn letGo(self: *Animation) void {
        if (self.css != null) {
            self.pending_play = false;
            self.pending_pause = false;
            self.hold_time = null;
            self.start_time = null;
        }
        if (!self.kept) return;
        self.kept = false;
        if (self.is_unseen) return;
        if (self.instance.ctx.hasEngine()) engine.releasePlatformObject(self.instance);
    }

    fn targetConnected(self: *const Animation) bool {
        const effect = self.effectModel() orelse return false;
        const target = effect.targetElement() orelse return false;
        return interfaces.Node.get_isConnected(target) catch false;
    }
};

/// The queued "finish notification steps" (4.5.12 step 5.2).
const FinishMicrotask = struct {
    allocator: Allocator,
    animation: Link,
    serial: u32,

    const steps: engine.PromiseReactionSteps = .{ .fulfilled = run, .dropped = dropped };

    fn run(data: ?*anyopaque, _: runtime.JSValue) void {
        const self: *FinishMicrotask = @ptrCast(@alignCast(data.?));
        defer self.allocator.destroy(self);
        const instance = self.animation.get() orelse return;
        const animation = hooks.animationOf(instance) orelse return;
        if (animation.finish_serial != self.serial or !animation.finish_queued) return;
        animation.finish_queued = false;
        animation.finishNotificationSteps();
        animation.settle();
    }

    fn dropped(data: ?*anyopaque) void {
        const self: *FinishMicrotask = @ptrCast(@alignCast(data.?));
        defer self.allocator.destroy(self);
        // The realm ended or the queue was discarded: the animation's
        // engine side is gone or going; only the flag is ours to reset.
        const instance = self.animation.get() orelse return;
        const animation = hooks.animationOf(instance) orelse return;
        if (animation.finish_serial == self.serial) animation.finish_queued = false;
    }
};
