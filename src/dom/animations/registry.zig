//! A tab's animations, run by its window event loop: the global animation list, each
//! document's default document timeline, animation time and pending
//! animation event queue, and "update animations and send events" (Web
//! Animations 1 4.4), HTML "update the rendering" step 11.
//!
//! OWNED by a tab's frame clock (src/browser/rendering.zig,
//! `Frames.animations`, the tab scope's `frames` slot: one per tab, as a
//! tab's documents are its own), reached through update_the_rendering's
//! Loop. It
//! holds every animation, timeline and document as a BORROWED,
//! generation-checked Link: an object script dropped is collected and leaves
//! at the next retire pass. What it owns are the queued events (each let go
//! when it is dispatched, dropped, or at the page's end).
//!
//! Spec: https://drafts.csswg.org/web-animations-1/#update-animations-and-send-events
const std = @import("std");
const builtin = @import("builtin");
const sorting = @import("sorting");
const dropping = @import("dropping");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const dictionaries = @import("dictionaries");
const model = @import("model.zig");
const hooks = @import("hooks.zig");
const times = @import("times.zig");
const bridge = @import("../instance_bridge.zig");
const update_the_rendering = @import("../update_the_rendering.zig");
const fire_event = @import("../fire_event.zig");
const event_path = @import("../event_path.zig");
const css_transitions = @import("css_transitions.zig");
const event_construction = @import("../event_construction.zig");
const work_counts = @import("../work_counts.zig");
const refcount = @import("../refcount.zig");
const invariant = @import("invariant");
const document_activity = @import("../document_activity.zig");
const performance_timeline = @import("../performance_timeline.zig");

const Allocator = std.mem.Allocator;
const Link = model.Link;

/// An event queued for dispatch at an animation's document for timing
/// (4.5.18), or in a task (`EventTask`).
pub const QueuedEvent = struct {
    event: union(enum) {
        /// What an AnimationEvent or a TransitionEvent is made of. OWNED.
        of_style: StyleEvent,
        /// What an AnimationPlaybackEvent is made of, when it is sent and
        /// somebody hears it (GitHub #968).
        playback: Playback,
    },
    /// The target: the animation, or a CSS animation's owning element.
    target: Link,
    /// The animation it reports on, whose `queued_events` counts it.
    animation: Link,
    /// 4.5.18 the scheduled event time (origin-relative), or unresolved.
    scheduled: ?f64,
    /// 5.4.2 the animation's composite order at queuing (CSS Animations 2
    /// 2.2: for a cancel, the owning element and position "in use at the
    /// moment when the CSS Animation was cancelled"): its composite class,
    /// its owning element, pseudo-element and position among that element's
    /// animations (`css_events.OrderKey`), and its global list position.
    class: u2,
    key: @import("css_events.zig").OrderKey,
    sequence: u64,
    /// Queue order, for a stable sort.
    order: u64,

    /// Whether a listener may be there for it now.
    fn mayBeHeard(self: *const QueuedEvent) bool {
        const target = self.target.get() orelse return false;
        return switch (self.event) {
            .of_style => |*of_style| of_style.mayBeHeard(target),
            .playback => |*playback| event_path.mayBeHeard(target, playback.event_type),
        };
    }

    fn release(self: *QueuedEvent) void {
        self.dropEvent();
        if (self.animation.get()) |instance| if (hooks.animationOf(instance)) |animation| {
            animation.queued_events -|= 1;
        };
    }

    fn dropEvent(self: *QueuedEvent) void {
        if (self.event == .of_style) self.event.of_style.free();
    }
};

/// An AnimationPlaybackEvent that waits: everything it is made of was known when
/// it was queued. Most have no listener - each cancel() and each end of an
/// animation queues one - and an event, its wrapper and a hold of it were made
/// for the frame that sends it. Blink makes one only for an animation that has a
/// listener when it is queued (Animation::QueueFinishedEvent); a page that adds
/// its listener after cancel() hears it here, as the specification says.
const Playback = struct {
    event_type: []const u8,
    current_time: ?f64,
    timeline_time: ?f64,
    /// Both are percentages of a timeline that the scrolling drives.
    is_percentage: bool,
    /// Its timeStamp: "inner event creation steps" ran when it was queued.
    /// Null for a global with no Performance.
    moment: ?performance_timeline.Moment,

    fn make(self: *const Playback, realm: runtime.Context) ?*runtime.Instance {
        const event = interfaces.AnimationPlaybackEvent.call_constructor(
            realm,
            runtime.DOMString.initInterned(self.event_type),
            webidl.Opt(dictionaries.AnimationPlaybackEventInit).passed(.{
                .base = .{},
                .currentTime = times.toScript(realm, self.current_time, self.is_percentage) catch return null,
                .timelineTime = times.toScript(realm, self.timeline_time, self.is_percentage) catch return null,
            }),
        ) catch return null;
        if (self.moment) |moment| event_construction.setTimeStamp(event, moment);
        return event;
    }
};

/// An AnimationEvent or a TransitionEvent that waits, as a `Playback` does: a page with a hundred transitions queues two hundred of
/// them for a frame, and most have no listener (GitHub #1543). Blink asks before it queues one, whether the document ever had a
/// listener of its type (CSSAnimations::TransitionEventDelegate, HasListenerType); a listener that is added before the frame
/// hears it here.
const StyleEvent = struct {
    allocator: Allocator,
    kind: @import("css_events.zig").Kind,
    /// One of the names of css_events.updateAt's tables.
    event_type: []const u8,
    elapsed: f64,
    /// The animation's or the property's name, and the pseudo-element's behind it. OWNED, but for the name of a property alone.
    names: []const u8,
    name_len: usize,
    is_constant: bool,
    moment: ?performance_timeline.Moment,

    fn free(self: *StyleEvent) void {
        if (!self.is_constant) self.allocator.free(self.names);
        self.names = &.{};
    }

    /// CSS Animations 1 4.2 and CSS Transitions 1 6.2: every animation and transition event "Bubbles: Yes", "Cancelable: No".
    fn make(self: *const StyleEvent, animation: *runtime.Instance) ?*runtime.Instance {
        const realm = animation.ctx;
        css_transitions.show(hooks.animationOf(animation) orelse return null) catch return null;
        const type_string = runtime.DOMString.initInterned(self.event_type);
        const name = runtime.DOMString.initInterned(self.names[0..self.name_len]);
        const pseudo = runtime.DOMString.initInterned(self.names[self.name_len..]);
        const event = switch (self.kind) {
            .animation => interfaces.AnimationEvent.call_constructor(realm, type_string, webidl.Opt(dictionaries.AnimationEventInit).passed(.{
                .base = .{ .bubbles = true },
                .animationName = name,
                .elapsedTime = self.elapsed,
                .pseudoElement = pseudo,
                .animation = animation,
            })),
            .transition => interfaces.TransitionEvent.call_constructor(realm, type_string, webidl.Opt(dictionaries.TransitionEventInit).passed(.{
                .base = .{ .bubbles = true },
                .propertyName = name,
                .elapsedTime = self.elapsed,
                .pseudoElement = pseudo,
                .animation = animation,
            })),
        } catch return null;
        work_counts.add(.style_events_made);
        if (self.moment) |moment| event_construction.setTimeStamp(event, moment);
        return event;
    }

    /// Whether a listener may be there for it, one of the name that such an event had before it was in a specification included
    /// (DOM "inner invoke" step 9.2: the dispatch tries that one next).
    fn mayBeHeard(self: *const StyleEvent, target: *runtime.Instance) bool {
        if (event_path.mayBeHeard(target, self.event_type)) return true;
        const legacy = @import("../event_dispatch.zig").legacyEventType(self.event_type) orelse return false;
        return event_path.mayBeHeard(target, legacy);
    }
};

const DocumentEntry = struct {
    document: Link,
    /// The default document timeline (4.3.1.1), kept by a traced edge from
    /// the document.
    timeline: ?Link = null,
    /// The document's animation time: its timelines' current time at origin
    /// time zero, ms relative to its time origin. Set at each "update
    /// animations and send events" and constant between them (6.13); null
    /// until first read.
    time: ?f64 = null,
    /// A client has made the time of its tab run at another rate (`setRate`): the document's time was `time` at the relative time `now`, and goes on from there.
    since: ?struct { now: f64, time: f64 } = null,
    /// 4.5.18 the pending animation event queue.
    events: std.ArrayListUnmanaged(QueuedEvent) = .empty,
    /// Some animation has something to tell, and nobody sees its element (css_events.
    /// `waitsToBeSeen`): the frame after its element is seen again tells it.
    some_wait: bool = false,
    /// An animation was given something, came to its end or was made: what replaces what may be another than when it was last looked at.
    replaces: bool = true,
    /// The tree version of the document (refcount.DocumentCounts) when it was last looked at for elements that have left it, null for never; and
    /// whether an element of it has lost its style since without that (css_transitions.styleEnded).
    swept_at: ?u64 = null,
    to_sweep: bool = false,
    /// What the document was like when it was looked last who has the names of the timelines of its animations.
    names_settled: ?NamesMoment = null,
};

/// Who looks into the animations of a tab: its DevTools server, for a client with the domain Animation on (GitHub #2489).
pub const Watcher = struct {
    context: *anyopaque,
    /// `animation` came, or was given something, or it began: called inside whatever does it. What it has come to is there when the task is over.
    moved: *const fn (context: *anyopaque, animation: *model.Animation) void,
};

/// What may move who has the name of a timeline: the tree, and what the elements say of names (style/timeline_names.zig).
pub const NamesMoment = struct {
    tree: u64,
    names: u64,

    pub fn of(document: *runtime.Instance, names: ?*const @import("../style/timeline_names.zig").TimelineNames) NamesMoment {
        return .{ .tree = refcount.treeVersion(document) orelse 0, .names = if (names) |its| its.version else 0 };
    }

    pub fn eql(a: NamesMoment, b: NamesMoment) bool {
        return a.tree == b.tree and a.names == b.names;
    }
};

pub const Registry = struct {
    allocator: Allocator,
    next_sequence: u64 = 1,
    next_order: u64 = 0,
    /// The global animation list (4.5): every animation made in this tab's
    /// realms, in creation order.
    animations: std.ArrayListUnmanaged(Link) = .empty,
    /// Those of them that a frame looks at: all but the ones at rest (`model.Animation.rests`). In the order of the list, but for those
    /// that something has been given since the last frame, which are behind (`awakeTimedBy`). A page keeps an animation that is over and
    /// fills for as long as its element has it, and each frame of any other of the tab went over all of them (GitHub #1655).
    awake: std.ArrayListUnmanaged(Link) = .empty,
    next_listed: u64 = 1,
    /// The transitions that are over, and that no script was ever handed (`model.Animation.is_unseen`): they and their effects are freed once nobody has one in
    /// hand (`letGoOfThoseOver`).
    over: std.ArrayListUnmanaged(Link) = .empty,
    /// Retire dead links once the list doubles since the last pass.
    retire_at: usize = 64,
    documents: std.ArrayListUnmanaged(DocumentEntry) = .empty,
    /// The scroll and the view progress timelines of this tab's documents, in the order that they were made: borrowed, and those that are gone leave with the next look.
    progress: std.ArrayListUnmanaged(Link) = .empty,
    /// A style of the tab has given a name for the timeline of an animation: who has it is looked for (css_animations.settleNames).
    has_names: bool = false,
    /// Moves on every change that can move an effect value (any animation's
    /// timing, state, effect, target or keyframes, and each frame in which one
    /// goes on): the style key component of an element is the one since which
    /// its effects have had their values (effect_stack.component). Never 0.
    values_revision: u64 = 1,
    /// The last serial a resolved style took (effect_stack.nextStyleSerial).
    style_serial: u64 = 0,
    /// The serials' epoch, which every cached style's key carries
    /// (effect_stack.beginStyleRead), and the counter value at which the next
    /// read starts the next one.
    serial_epoch: u64 = 0,
    serial_epoch_end: u64 = @import("effect_stack.zig").serial_epoch_span,
    /// The effects per target for `values_revision` (effect_stack.zig).
    targets: @import("effect_stack.zig").TargetIndex = .{},
    /// Debug builds: the properties that style change events looked at (css_transitions.Run.property). A test reads it.
    properties_asked: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
    /// commitStyles' partial effect stack, armed for one style read
    /// (effect_stack.Commit; root.commitStyles). Borrowed.
    commit: ?*@import("effect_stack.zig").Commit = null,
    /// CSS Transitions 2 3.2 "the current transition generation", moved by
    /// each style change event that starts a transition
    /// (css_transitions.Run.start). Kept per tab (its frame clock's): the
    /// browsing contexts of one tab share it.
    transition_generation: u64 = 0,
    /// How often an effect was given something, or stopped or began to apply by more than the time (`valuesChanged`, `effectChanged`, `effectTurned`): who remembers what the effects above
    /// an element are on looks again then (css_transitions.noteAbove).
    changes: u64 = 0,
    watcher: ?Watcher = null,
    /// How fast the time of the tab's document timelines goes beside the clock (`setRate`).
    rate: f64 = 1,

    pub fn init(allocator: Allocator) Registry {
        return .{ .allocator = allocator };
    }

    /// The loop ends. The page's end released the events already
    /// (`endPage`); what is left is storage.
    pub fn deinit(self: *Registry) void {
        // The engine values went at the page's end (`endPage`), before the
        // realms; the loop's end never releases one (its agent may be gone).
        for (self.documents.items) |*entry| entry.events.deinit(self.allocator);
        self.documents.deinit(self.allocator);
        self.animations.deinit(self.allocator);
        self.awake.deinit(self.allocator);
        self.over.deinit(self.allocator);
        self.progress.deinit(self.allocator);
        self.targets.deinit(self.allocator);
        self.* = .{ .allocator = self.allocator };
    }

    /// The page ends (before its realms do): every queued event is released,
    /// never dispatched.
    pub fn endPage(self: *Registry) void {
        for (self.documents.items) |*entry| {
            for (entry.events.items) |*queued| queued.dropEvent();
            entry.events.deinit(self.allocator);
        }
        self.documents.clearAndFree(self.allocator);
        for (self.animations.items) |link| {
            const instance = link.get() orelse continue;
            if (hooks.animationOf(instance)) |animation| {
                animation.queued_events = 0;
                animation.letGo();
                animation.in_awake = false;
                if (animation.is_unseen) free(animation);
            }
        }
        self.animations.clearAndFree(self.allocator);
        self.awake.clearAndFree(self.allocator);
        self.over.clearAndFree(self.allocator);
        self.progress.clearAndFree(self.allocator);
        self.targets.deinit(self.allocator);
        self.values_revision +%= 1;
    }

    /// `realm`'s window goes (its document destroyed): its documents' queued
    /// events are released, and its animations stop keeping themselves.
    pub fn windowDestroyed(self: *Registry, realm: runtime.Context) void {
        var index: usize = 0;
        while (index < self.documents.items.len) {
            const entry = &self.documents.items[index];
            const document = entry.document.get();
            if (document == null or document.?.ctx == realm) {
                for (entry.events.items) |*queued| queued.release();
                entry.events.deinit(self.allocator);
                _ = self.documents.swapRemove(index);
            } else index += 1;
        }
        for (self.animations.items) |link| {
            const instance = link.get() orelse continue;
            if (instance.ctx != realm) continue;
            if (hooks.animationOf(instance)) |animation| {
                self.tellWatcher(animation);
                animation.letGo();
                if (animation.is_unseen) free(animation);
            }
        }
    }

    /// The unseen ones that have nothing more to do go, with their effects. For who has none of them in hand: a frame that has told of its animations, and the
    /// beginning of a style change event where many wait (css_transitions.begin), as where no frame comes.
    pub fn letGoOfThoseOver(self: *Registry) void {
        if (self.over.items.len == 0) return;
        // (A tree that goes with the last of them may end others.)
        var going = self.over;
        self.over = .empty;
        defer going.deinit(self.allocator);
        for (going.items) |link| {
            const animation = hooks.animationOf(link.get() orelse continue) orelse continue;
            animation.is_over = false;
            if (animation.is_unseen and !animation.kept) free(animation);
        }
    }

    /// An unseen animation and its effect.
    fn free(animation: *model.Animation) void {
        work_counts.add(.transitions_unseen);
        const instance = animation.instance;
        const effect = if (animation.effect) |link| link.get() else null;
        const ended = runtime.SlabAllocator.generationOf(instance);
        instance.releaseIfUnwrapped(ended);
        invariant.assert(runtime.SlabAllocator.generationOf(instance) != ended, @src());
        if (effect) |own| own.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(own));
    }

    // inline: a test of one word wherever an animation is given something, and nearly always that is all.
    inline fn tellWatcher(self: *const Registry, animation: *model.Animation) void {
        if (self.watcher) |watcher| watcher.moved(watcher.context, animation);
    }

    /// The time of every document timeline of the tab goes `rate` times as fast as the clock from here on, in the documents that come too: a client looks at the animations slowly, or
    /// stops them all (CDP's Animation.setPlaybackRate).
    pub fn setRate(self: *Registry, rate: f64) void {
        if (rate == self.rate) return;
        defer self.rate = rate;
        // (Each style that is made of one of them is another.)
        self.targets.moved();
        for (self.documents.items) |*entry| {
            const document = entry.document.get() orelse continue;
            const now = relativeTime(document.ctx, update_the_rendering.latestRefresh(document.ctx) orelse continue) orelse continue;
            const time = self.timeAt(entry, now);
            entry.time = time;
            entry.since = .{ .now = now, .time = time };
            requestFrameFor(document);
        }
    }

    /// The animation time of the document of `entry` at its relative time `now`.
    fn timeAt(self: *const Registry, entry: *const DocumentEntry, now: f64) f64 {
        const since = entry.since orelse return @max(entry.time orelse 0, now);
        return since.time + (now - since.now) * self.rate;
    }

    /// The index of the effects is one of other values from here on (effect_stack.current), as its `whole` and `given` say.
    fn valuesMoved(self: *Registry, realm: runtime.Context) void {
        self.values_revision +%= 1;
        if (self.values_revision == 0) self.values_revision = 1;
        // And the layout of a laid-out document has them to read again.
        if (@import("../browser_state.zig").navigablesOf(realm)) |navigables| navigables.animated +%= 1;
    }

    /// The animations that a frame of `document` looks at, in the order of the global list: a snapshot, OWNED by the caller. Those that have
    /// come to rest, and those that are gone, leave the list.
    fn awakeTimedBy(self: *Registry, document: *runtime.Instance) Allocator.Error!std.ArrayListUnmanaged(Link) {
        var write: usize = 0;
        var last: u64 = 0;
        var in_order = true;
        for (self.awake.items) |link| {
            const animation = hooks.animationOf(link.get() orelse continue) orelse continue;
            if (animation.rests) {
                animation.in_awake = false;
                continue;
            }
            in_order = in_order and animation.listed > last;
            last = animation.listed;
            self.awake.items[write] = link;
            write += 1;
        }
        dropping.from(&self.awake, write);
        if (!in_order) sorting.stable(Link, self.awake.items, {}, listedBefore);
        var list: std.ArrayListUnmanaged(Link) = .empty;
        errdefer list.deinit(self.allocator);
        for (self.awake.items) |link| {
            if (hooks.animationOf(link.instance).?.documentForTiming() != document) continue;
            work_counts.add(.animations_seen);
            try list.append(self.allocator, link);
        }
        return list;
    }

    fn listedBefore(_: void, a: Link, b: Link) bool {
        return hooks.animationOf(a.instance).?.listed < hooks.animationOf(b.instance).?.listed;
    }

    /// The time of `document` has moved: the values of what a frame looks at there are to be asked for again.
    fn timeMoves(self: *Registry, document: *runtime.Instance) void {
        for (self.awake.items) |link| {
            const animation = hooks.animationOf(link.get() orelse continue) orelse continue;
            if (animation.rests or animation.documentForTiming() != document) continue;
            if (animation.effectModel()) |effect| self.targets.giveTime(self.allocator, effect);
        }
    }

    pub fn namesSettled(self: *Registry, document: *runtime.Instance) ?NamesMoment {
        return if (self.entryFor(document)) |entry| entry.names_settled else null;
    }

    pub fn settleNamesAt(self: *Registry, document: *runtime.Instance, moment: NamesMoment) void {
        const entry = self.ensureEntry(document) catch return;
        entry.names_settled = moment;
    }

    fn entryFor(self: *Registry, document: *runtime.Instance) ?*DocumentEntry {
        const generation = runtime.SlabAllocator.generationOf(document);
        for (self.documents.items) |*entry| {
            if (entry.document.instance == document and entry.document.generation == generation) return entry;
        }
        return null;
    }

    fn ensureEntry(self: *Registry, document: *runtime.Instance) !*DocumentEntry {
        if (self.entryFor(document)) |entry| return entry;
        self.retireDocuments();
        try self.documents.append(self.allocator, .{ .document = Link.to(document), .since = if (self.rate == 1) null else .{ .now = 0, .time = 0 } });
        return &self.documents.items[self.documents.items.len - 1];
    }

    /// Documents freed since: their entries go, events released.
    fn retireDocuments(self: *Registry) void {
        var index: usize = 0;
        while (index < self.documents.items.len) {
            const entry = &self.documents.items[index];
            if (entry.document.get() == null) {
                for (entry.events.items) |*queued| queued.release();
                entry.events.deinit(self.allocator);
                _ = self.documents.swapRemove(index);
            } else index += 1;
        }
    }

    fn retireAnimations(self: *Registry) void {
        var write: usize = 0;
        for (self.animations.items) |link| {
            if (link.get() == null) continue;
            self.animations.items[write] = link;
            write += 1;
        }
        dropping.from(&self.animations, write);
        self.retire_at = @max(64, write * 2);
    }
};

/// The registry of `realm`'s event loop; null for a realm no Browser loop
/// runs (a unit test's).
pub fn of(realm: runtime.Context) ?*Registry {
    return update_the_rendering.animationRegistry(realm);
}

/// Something that can move an effect value changed: every targeted
/// element's style key moves (and only theirs).
pub fn valuesChanged(realm: runtime.Context) void {
    const registry = of(realm) orelse return;
    registry.changes +%= 1;
    registry.targets.moved();
    registry.valuesMoved(realm);
}

/// Time has moved `effect`, and it alone: its target has other values.
pub fn effectMoved(effect: *model.Effect) void {
    const registry = of(effect.instance.ctx) orelse return;
    registry.targets.giveTime(registry.allocator, effect);
    registry.valuesMoved(effect.instance.ctx);
}

/// `effect`'s animation plays the other way from now on.
pub fn effectTurned(effect: *model.Effect) void {
    (of(effect.instance.ctx) orelse return).changes +%= 1;
    effectMoved(effect);
}

/// `animation` was given something, or somebody has to look at it: frames do again.
pub fn wake(animation: *model.Animation) void {
    animation.rests = false;
    const registry = of(animation.instance.ctx) orelse return;
    registry.tellWatcher(animation);
    // Of another document perhaps, where its target is.
    for (registry.documents.items) |*entry| entry.replaces = true;
    // One that has left the global list with its page is never looked at again.
    if (animation.in_awake or animation.listed == 0) return;
    // (Without it a frame of its own would pass it by: the next that is given anything tries again.)
    registry.awake.append(registry.allocator, Link.to(animation.instance)) catch return;
    animation.in_awake = true;
}

/// A frame has done what `animation` waited for: it began, or stands.
pub fn began(animation: *model.Animation) void {
    (of(animation.instance.ctx) orelse return).tellWatcher(animation);
}

/// `valuesChanged` for the values of `effect` alone, which was given something:
/// they move its target.
pub fn effectChanged(effect: *model.Effect) void {
    effect.given +%= 1;
    effect.seen_at = effect.place();
    if (effect.animationModel()) |animation| wake(animation);
    if (of(effect.instance.ctx)) |registry| {
        registry.changes +%= 1;
        registry.targets.give(registry.allocator, effect);
        registry.valuesMoved(effect.instance.ctx);
    }
    targetMoves(effect, .given);
}

/// `valuesChanged` for an animation with no effect, which moves nobody. (One that lets its effect go says so: `Animation.setEffect`.)
/// It may have something to tell all the same: one of CSS that loses its effect is over, and a frame tells that (css_events.zig), which nobody
/// else asks for where it stood.
pub fn noEffectChanged(animation: *model.Animation) void {
    wake(animation);
    if (animation.css != null and @import("css_events.zig").isToTell(animation)) if (animation.documentForTiming()) |document| requestFrameFor(document);
    const realm = animation.instance.ctx;
    const registry = of(realm) orelse return;
    registry.changes +%= 1;
    registry.valuesMoved(realm);
}

/// The target of `effect` has other values, or none any more: whoever waits for
/// a box of its document is told, whether or not the animation runs (HTML 8.1.7.3
/// "update the rendering", steps 16 and 19). A running one asks for its frames
/// itself (`Animation.settle`). (Blink's KeyframeEffect::ApplyEffects, Gecko's
/// EffectCompositor::RequestRestyle and WebKit's KeyframeEffect::invalidate mark
/// the target's style, and that asks for the frame.)
///
/// `by`: whether the time alone moved them, in a frame, or it may have other keyframes, another timing or another target.
pub fn targetMoves(effect: *const model.Effect, by: enum { given, time }) void {
    const target = effect.targetElement() orelse return;
    const node = bridge.getNodeBase(target) orelse return;
    const document = (node.getNodeDocument() orelse return).registeredInstance() orelse return;
    if (by == .given) @import("../paint_timing.zig").looksOtherwise(document);
    update_the_rendering.boxesMayMove(document);
    // What it brings to a style: an image, a web font.
    if (hooks.effectOf(effect.instance)) |own| @import("../style/animated_resources.zig").moved(document, own, by == .time);
}

/// `animation` takes the next position in the global animation list: a CSS
/// animation that lost its owning element, the first time it leaves idle
/// (CSS Animations 2 2.2; css_animations.settled).
pub fn takeSequence(animation: *model.Animation) void {
    const registry = of(animation.instance.ctx) orelse return;
    animation.sequence = registry.next_sequence;
    registry.next_sequence += 1;
}

/// A new animation joins the global animation list (4.5).
pub fn register(animation: *model.Animation) void {
    const registry = of(animation.instance.ctx) orelse return;
    animation.sequence = registry.next_sequence;
    registry.next_sequence += 1;
    if (registry.animations.items.len >= registry.retire_at) registry.retireAnimations();
    registry.animations.append(registry.allocator, Link.to(animation.instance)) catch return;
    animation.listed = registry.next_listed;
    registry.next_listed += 1;
    wake(animation);
}

/// `animation`, which is unseen, has nothing more to do: it goes when nobody has it in hand.
pub fn isOver(animation: *model.Animation) void {
    if (animation.is_over) return;
    const registry = of(animation.instance.ctx) orelse return;
    registry.over.append(registry.allocator, Link.to(animation.instance)) catch return;
    animation.is_over = true;
}

/// The document's animation time (4.3.1, 6.13): what its document timelines'
/// current time is measured from. Null while the document is not fully
/// active (an inactive timeline). Before the document's first update it is
/// taken once from the loop's latest refresh moment (Blink AnimationClock,
/// Gecko's most recent refresh), and then holds until the next update.
pub fn documentTime(document: *runtime.Instance) ?f64 {
    if (!document_activity.fullyActive(document, runtime.SlabAllocator.generationOf(document))) return null;
    const registry = of(document.ctx) orelse return null;
    const entry = registry.ensureEntry(document) catch return null;
    if (entry.time) |time| return time;
    const refresh = update_the_rendering.latestRefresh(document.ctx) orelse return null;
    const time = registry.timeAt(entry, relativeTime(document.ctx, refresh) orelse return null);
    entry.time = time;
    registry.targets.moved();
    return time;
}

/// The relative high resolution time of the monotonic moment `moment_ns`
/// for `realm`'s global, as rAF timestamps are (HTML update the rendering
/// step 14).
fn relativeTime(realm: runtime.Context, moment_ns: i64) ?f64 {
    const unsafe_ms = @as(f64, @floatFromInt(moment_ns)) / std.time.ns_per_ms;
    return performance_timeline.relativeCoarseTime(realm, unsafe_ms);
}

/// `document`'s default document timeline (4.3.1.1), made the first time
/// it is asked for. The document keeps it through a traced edge for the
/// document's life; the registry finds it by Link.
pub fn defaultTimeline(document: *runtime.Instance) !*runtime.Instance {
    const registry = of(document.ctx);
    if (registry) |r| if (r.entryFor(document)) |entry| {
        if (entry.timeline) |link| if (link.get()) |timeline| return timeline;
    };
    const timeline = try interfaces.DocumentTimeline.init(document.ctx.allocator, document.ctx);
    if (hooks.timelineOf(timeline)) |t| {
        t.document = Link.to(document);
        t.origin_time = 0;
    }
    // Kept only once the edge is drawn (lane traceerr1).
    engine.traceChildChecked(document, timeline, .{ .name = "Document:timeline" }) catch |err| {
        runtime.gc.releaseOwned(timeline);
        return err;
    };
    if (registry) |r| {
        const entry = try r.ensureEntry(document);
        entry.timeline = Link.to(timeline);
    }
    return timeline;
}

/// The document a realm's global is associated with: "the Document
/// associated with the Window that is the current global object".
pub fn documentOfRealm(realm: runtime.Context) ?*runtime.Instance {
    const global = performance_timeline.globalOf(realm) orelse return null;
    if (!std.mem.eql(u8, global.vtable.name, "Window")) return null;
    return interfaces.Window.get_document(global) catch null;
}

pub fn requestFrameFor(document: *runtime.Instance) void {
    update_the_rendering.requestFrame(document);
}

/// Whether `document`'s animations have work for its next frame: a queued
/// event, or an animation it times that is running or has a pending task.
/// Its reactivation asks for a frame then (lesson: restoring a document must
/// restore native rendering work).
pub fn needsFrames(document: *runtime.Instance) bool {
    const registry = of(document.ctx) orelse return false;
    if (registry.entryFor(document)) |entry| if (entry.events.items.len != 0) return true;
    for (registry.animations.items) |link| {
        const instance = link.get() orelse continue;
        const animation = hooks.animationOf(instance) orelse continue;
        if (animation.documentForTiming() != document) continue;
        if (animation.waitsForFrame()) return true;
    }
    return false;
}

// ============================================================================
// Timelines that the scrolling drives (Scroll-driven Animations 1, 5.1)
// ============================================================================

/// `timeline`, a scroll or a view progress timeline that was just made, is looked at in the frames of its document from here on.
pub fn registerProgress(timeline: *model.Timeline) void {
    const registry = of(timeline.instance.ctx) orelse return;
    // (One that is not in the list stays inactive: a page without memory for it has other worries.)
    registry.progress.append(registry.allocator, Link.to(timeline.instance)) catch return;
    const document = timeline.documentInstance() orelse return;
    refcount.watchRendering(document, true);
    requestFrameFor(document);
}

/// Whether somebody hears of a change of the boxes of `document` by one of these: a frame looks at them then (dom.update_the_rendering).
pub fn hasProgress(document: *runtime.Instance) bool {
    const registry = of(document.ctx) orelse return false;
    if (registry.progress.items.len == 0) return false;
    for (registry.progress.items) |link| {
        const timeline = hooks.timelineOf(link.get() orelse continue) orelse continue;
        if (timeline.documentInstance() == document) return true;
    }
    return false;
}

const Look = enum {
    /// "Update the current time of all timelines associated with doc" (Web Animations 1 4.4 step 1).
    all,
    /// Those that nobody has looked at: a style of this very frame made them.
    new,
    /// "The stale timelines" (5.1), once in a frame: those whose places its layout has moved, and new ones.
    stale,
};

/// Looks where the timelines of `document` are that go by its scrolling, and wakes the animations of those that moved. Lays the document out where it has any.
fn sampleTimelines(registry: *Registry, document: *runtime.Instance, which: Look) void {
    if (registry.progress.items.len == 0) return;
    var write: usize = 0;
    for (registry.progress.items) |link| {
        const timeline = hooks.timelineOf(link.get() orelse continue) orelse continue;
        timeline.progress.?.moved = .nothing;
        registry.progress.items[write] = link;
        write += 1;
    }
    dropping.from(&registry.progress, write);
    var any = false;
    // (The first that is looked at lays the document out, and a style of that may make more of them. All are where they were until all were looked at.)
    var i: usize = 0;
    while (i < registry.progress.items.len) : (i += 1) {
        const progress = progressOf(registry.progress.items[i], document) orelse continue;
        if (which == .new and progress.looked_at) continue;
        // (What the animations have changed since is told to the layout first, for it to say whether it is that of now.)
        if (!any) @import("effect_stack.zig").layoutAsks(document.ctx);
        progress.look();
        any = true;
    }
    if (!any) return;
    // (Whoever is told of the boxes says so, for the next change of one to be news.)
    @import("html").layout_reads.asked(document);
    var moved = false;
    for (registry.progress.items[0..i]) |link| {
        const progress = progressOf(link, document) orelse continue;
        if (which == .new and progress.looked_at) continue;
        progress.moved = if (which == .stale and progress.looked_at) progress.takeAgain() else progress.take();
        moved = moved or progress.moved != .nothing;
    }
    if (!moved) return;
    for (registry.animations.items) |link| {
        const animation = hooks.animationOf(link.get() orelse continue) orelse continue;
        const timeline = animation.timelineModel() orelse continue;
        const progress = timeline.progress orelse continue;
        if (progress.moved == .nothing) continue;
        if (progress.moved == .places) _ = animation.attach();
        if (animation.effectModel()) |effect| effectMoved(effect);
        wake(animation);
    }
}

fn progressOf(link: Link, document: *runtime.Instance) ?*@import("../scroll_timelines.zig").Progress {
    const timeline = hooks.timelineOf(link.get() orelse return null) orelse return null;
    const progress = timeline.progress orelse return null;
    return if (progress.document.get() == document) progress else null;
}

/// A script asks something of `timeline`: one that it made is where it is as it is made, in the three browsers ("The values of subject, source, and currentTime are all computed when any of
/// them is requested or updated", Scroll-driven Animations 1 3.3.2). What is not asked lays nothing out before the next frame does.
pub fn askedOf(timeline: *model.Timeline) void {
    const progress = timeline.progress orelse return;
    if (!progress.of_script or progress.looked_at) return;
    @import("effect_stack.zig").layoutAsks(timeline.instance.ctx);
    progress.look();
    if (progress.take() == .nothing) return;
    const registry = of(timeline.instance.ctx) orelse return;
    for (registry.animations.items) |link| {
        const animation = hooks.animationOf(link.get() orelse continue) orelse continue;
        if (animation.timelineModel() != timeline) continue;
        _ = animation.attach();
        animation.settle();
    }
}

/// `registry.updateAnimationsAndSendEvents`, behind the layout of the frame and all that it brings about (5.1): what moved then is where it is before anybody sees the page.
pub fn sampleAgain(document: *runtime.Instance) void {
    const registry = of(document.ctx) orelse return;
    if (registry.progress.items.len != 0) commitWhatWaits(document, .stale);
}

/// How long those of `document`'s animations still go on that come to their end within `most` milliseconds, the longest of them; 0 where none does.
pub fn restWithin(document: *runtime.Instance, most: f64) f64 {
    const registry = of(document.ctx) orelse return 0;
    var rest: f64 = 0;
    for (registry.animations.items) |link| {
        const animation = hooks.animationOf(link.get() orelse continue) orelse continue;
        // (One that the scrolling drives comes to no end by itself.)
        if (animation.documentForTiming() != document or animation.isOnProgress() or animation.playState() != .running) continue;
        const rate = animation.effectivePlaybackRate();
        const now = animation.currentTime() orelse 0;
        const left = if (rate > 0) (animation.effectEnd() - now) / rate else if (rate < 0) now / -rate else continue;
        if (left <= most) rest = @max(rest, left);
    }
    return rest;
}

/// Something in `document` that was skipped may be seen from now on, or has left it: a frame tells what
/// its animations have to say, where some wait for that.
pub fn mayBeSeen(document: *runtime.Instance) void {
    const entry = (of(document.ctx) orelse return).entryFor(document) orelse return;
    if (entry.some_wait) requestFrameFor(document);
}

// ============================================================================
// Animation events (4.5.18)
// ============================================================================

/// Queue an AnimationPlaybackEvent `event_type` of `animation` at its document
/// for timing, or - with none - in a task (4.5.12 step 5.1.7, 4.5.14 step 1.10,
/// 5.5.2 step 6).
pub fn queuePlaybackEvent(animation: *model.Animation, event_type: []const u8, current_time: ?f64, timeline_time: ?f64, scheduled: ?f64) void {
    const realm = animation.instance.ctx;
    if (!realm.hasEngine()) return;
    // Its target is the animation. One that no script has been handed has no listener, and gets none before this is sent, but of an event sent before.
    if (animation.is_unseen and animation.queued_events == 0) return;
    queue(animation, .{ .playback = .{
        .event_type = event_type,
        .current_time = current_time,
        .timeline_time = timeline_time,
        .is_percentage = animation.isOnProgress(),
        .moment = performance_timeline.momentNow(realm),
    } }, animation.instance, scheduled);
}

/// Queue the AnimationEvent or TransitionEvent `event_type` for `target`, reporting on `animation`, whose name - or whose property's -
/// is `name`, and whose pseudo-element is `pseudo`. The caller settles the animation next, which lives for as long as it has an
/// event queued.
pub fn queueStyleEvent(animation: *model.Animation, kind: @import("css_events.zig").Kind, event_type: []const u8, name: @import("css_events.zig").Name, pseudo: []const u8, elapsed: f64, target: *runtime.Instance, scheduled: ?f64) void {
    const realm = animation.instance.ctx;
    if (!realm.hasEngine()) return;
    const allocator = animation.allocator;
    const is_constant = name == .constant and pseudo.len == 0;
    const text = switch (name) {
        inline else => |text| text,
    };
    const names = if (is_constant) text else std.mem.concat(allocator, u8, &.{ text, pseudo }) catch return;
    queue(animation, .{ .of_style = .{
        .allocator = allocator,
        .kind = kind,
        .event_type = event_type,
        .elapsed = elapsed,
        .names = names,
        .name_len = text.len,
        .is_constant = is_constant,
        .moment = performance_timeline.momentNow(realm),
    } }, target, scheduled);
}

fn queue(animation: *model.Animation, event: @FieldType(QueuedEvent, "event"), target: *runtime.Instance, scheduled: ?f64) void {
    const realm = animation.instance.ctx;
    var queued: QueuedEvent = .{
        .event = event,
        .target = Link.to(target),
        .animation = Link.to(animation.instance),
        .scheduled = if (scheduled) |time| atTimePrecision(time) else null,
        .class = compositeClass(animation),
        .key = @import("css_events.zig").orderKey(animation),
        .sequence = animation.sequence,
        .order = 0,
    };
    if (animation.documentForTiming()) |document| {
        if (of(realm)) |registry| if (registry.ensureEntry(document)) |entry| {
            queued.order = registry.next_order;
            registry.next_order += 1;
            if (entry.events.append(registry.allocator, queued)) {
                animation.queued_events += 1;
                requestFrameFor(document);
                return;
            } else |_| {}
        } else |_| {};
        queued.dropEvent();
        return;
    }
    // "Otherwise, queue a task to dispatch the event at animation", on the
    // DOM manipulation task source.
    EventTask.queue(animation, queued) catch queued.dropEvent();
}

/// A scheduled event time at the precision of time values (Web Animations 1
/// 8.1: "it is RECOMMENDED that user agents be able to represent input time
/// values with microsecond precision"): `ms` rounded to the microsecond.
///
/// 4.4 step 6 sorts by scheduled event time, and "within events with equal
/// scheduled event times" keeps queue order. Times that are equal in the model
/// must compare equal here, and doubles alone do not make them so: finish()
/// sets the start time to (timeline time - effect end / rate) and the finish
/// event's scheduled time converts the effect end back (effect end * (1 /
/// rate) + start time), which lands a rounding step above or below the
/// timeline time a cancel() right after it is scheduled at. About 2 in 5 runs
/// of update-and-send-events.html "Playback events with the same timeline
/// retain the order in which they are queued" sorted cancel before finish
/// (lane flaky2). Gecko keeps scheduled event times as integer TimeStamp ticks
/// (Animation::AnimationTimeToTimeStamp, AnimationEventInfo::Compare), so the
/// round trip there is exact; WebKit never reorders two playback events of one
/// animation (compareAnimationEventsByCompositeOrder). Chrome, Firefox and
/// Safari all pass the subtest on wpt.fyi (stable d399fdd963).
pub fn atTimePrecision(ms: f64) f64 {
    if (!std.math.isFinite(ms)) return ms;
    return @round(ms * 1000) / 1000;
}

/// An event dispatched from a task: the animation has no document for
/// timing.
const EventTask = struct {
    allocator: Allocator,
    queued: QueuedEvent,

    fn queue(animation: *model.Animation, queued: QueuedEvent) !void {
        const realm = animation.instance.ctx;
        if (realm.getOptionalEventLoop() == null) return error.NoEventLoop;
        // Web Animations 4.5.12 / 4.5.14 / 5.5.2 "queue a task ... on the DOM
        // manipulation task source": a global task given the animation's
        // relevant global (runtime.global_tasks; lane queuetask1).
        const task = try realm.allocator.create(EventTask);
        task.* = .{ .allocator = realm.allocator, .queued = queued };
        animation.queued_events += 1;
        runtime.global_tasks.queueRealmGlobalTask(realm, .dom_manipulation, run, task, drop) catch drop(task);
    }

    fn run(context: ?*anyopaque) void {
        const self: *EventTask = @ptrCast(@alignCast(context.?));
        var queued = self.queued;
        self.allocator.destroy(self);
        dispatch(&queued);
    }

    fn drop(context: ?*anyopaque) void {
        const self: *EventTask = @ptrCast(@alignCast(context.?));
        var queued = self.queued;
        self.allocator.destroy(self);
        queued.release();
    }
};

/// Release one queued event, for which its animation stayed.
fn letGo(queued: *QueuedEvent) void {
    const animation_instance = queued.animation.get();
    queued.release();
    if (animation_instance) |instance| if (hooks.animationOf(instance)) |animation| animation.attend();
}

/// Dispatch one queued event at its target, then release it.
fn dispatch(queued: *QueuedEvent) void {
    defer letGo(queued);
    const target = queued.target.get() orelse return;
    switch (queued.event) {
        .of_style => |*of_style| {
            if (!of_style.mayBeHeard(target)) return;
            const event = of_style.make(queued.animation.get() orelse return) orelse return;
            const generation = runtime.SlabAllocator.generationOf(event);
            defer event.releaseIfUnwrapped(generation);
            _ = fire_event.dispatchTrusted(target, event) catch {};
        },
        .playback => |*playback| {
            if (!event_path.mayBeHeard(target, playback.event_type)) return;
            const event = playback.make(target.ctx) orelse return;
            const generation = runtime.SlabAllocator.generationOf(event);
            defer event.releaseIfUnwrapped(generation);
            _ = fire_event.dispatchTrusted(target, event) catch {};
        },
    }
}

// ============================================================================
// Update animations and send events (4.4)
// ============================================================================

/// HTML update the rendering step 11 for `document` at `frame`: Web
/// Animations "update animations and send events" given the relative high
/// resolution time of frameTimestamp.
pub fn updateAnimationsAndSendEvents(document: *runtime.Instance, frame: update_the_rendering.Frame) void {
    const realm = document.ctx;
    const registry = of(realm) orelse return;
    const now = relativeTime(realm, frame.timestamp_ns) orelse return;
    // 1. "Update the current time of all timelines associated with doc
    // passing now as the timestamp": a document timeline's current time is
    // the document's time less its origin time. Monotonic: never earlier
    // than a time already read (4.3.1). And never before the document's time
    // origin: a frame stamped before the document was made - its refresh
    // moment passed, then the document came, then the frame ran - gives a
    // negative `now`, which the spec's "now - origin" would report. Golden
    // rule 2 (no newer spec; the browsers never report a negative document
    // timeline time): Blink takes the document's zero time when the
    // animation clock is behind it (core/animation/document_timeline.cc
    // CurrentAnimationTime, chromium 495ad8aa6df8), Gecko its navigation
    // start (dom/animation/DocumentTimeline.cpp EnsureValidTimestamp, firefox
    // 4158417dea79), and WebKit's timestamp is each document's now, frozen
    // when the rendering update starts, never before its origin
    // (page/Page.cpp Page::updateRendering freezeNowTimestamp,
    // animation/AnimationTimelinesController.cpp, WebKit fe29e6680e61). The
    // first read clamps the same way (`documentTime`).
    {
        const entry = registry.ensureEntry(document) catch return;
        entry.time = registry.timeAt(entry, now);
    }
    // (Of those that go by the scrolling, where they are now.)
    sampleTimelines(registry, document, .all);
    // Every animation that a frame looks at may be at another place, and a script may ask for the values before the frame has come to
    // each (effect_stack.madeFrom).
    registry.timeMoves(document);
    // ... which updates every animation associated with them: the pending
    // tasks of an animation that is now ready, its finished state, and the
    // events it queues. Snapshot first: resolving a promise can reach
    // script (a `then` getter on the animation).
    // CSS Transitions 1 section 3: the transitions of an element that left
    // the document are canceled - here, before the events, so that their
    // transitioncancel is dispatched in this frame (css_transitions.sweep).
    // The same for CSS animations (css_animations.sweep).
    sweep(document);
    var snapshot = registry.awakeTimedBy(document) catch return;
    defer snapshot.deinit(registry.allocator);
    var some_wait = false;
    var around: @import("css_events.zig").Around = .{};
    for (snapshot.items) |link| {
        const instance = link.get() orelse continue;
        const animation = hooks.animationOf(instance) orelse continue;
        if (animation.documentForTiming() != document) continue;
        animation.alignStart();
        animation.runPendingTasks();
        const state = animation.stateAtItsEnd(false);
        const is_finished = state == .finished;
        // (Nothing moves its time from here on.)
        const at = if (animation.css != null) @import("css_events.zig").ask(animation) else null;
        if (@import("css_events.zig").noteWaits(animation, at, &around)) {
            some_wait = true;
            animation.settle();
            continue;
        }
        animation.tellFinishedState(is_finished, false);
        if (animation.css != null) {
            // CSS Transitions 1 section 5: a finished transition moves to
            // the completed transitions before its events are fired.
            css_transitions.completeIfFinished(animation, is_finished);
            @import("css_events.zig").updateAt(animation, at);
        }
        // (Nobody has one in hand that is unseen, so it is as it was found.)
        if (animation.is_unseen) animation.timeMovedIn(state) else animation.timeMoved();
        if (is_finished) looksForReplaced(registry);
        animation.rests = animation.isAtRest();
    }
    if (comptime builtin.mode == .debug) auditResting(registry, document);
    if (registry.entryFor(document)) |entry| entry.some_wait = some_wait;
    // 2. Remove replaced animations for doc.
    removeReplacedAnimations(registry, document);
    // 3. Perform a microtask checkpoint.
    if (realm.hasEngine()) if (realm.agent) |agent| engine.performMicrotaskCheckpoint(agent) catch {};
    // 4-7.
    sendEvents(document);
    registry.letGoOfThoseOver();
}

/// HTML update the rendering step 16, after the style update (the step's
/// owner, update_the_rendering.styleAndLayout, part 3): every animation
/// `document` times whose pending play or pause task is still waiting is
/// ready now, and completes it with the timeline's current time - THIS
/// rendering update's, set at step 11 and constant until the next one.
///
/// Web Animations 1 4.5.6 leaves "as soon as possible" to the user agent.
/// The browsers give an animation made during a rendering update (in its
/// rAF callbacks or their microtasks, in an animation event listener, or by
/// the update's own style change event) that update's timeline time: Blink
/// PendingAnimations::Update after the lifecycle's style update
/// (NotifyReady with the timeline's current time), WebKit since 294049@main
/// (bug 290993, processPendingAnimations with the update's cached time).
/// Chrome, Firefox and Safari pass
/// web-animations/timing-model/animations/start-time-compat.html. An
/// animation made in a task between two updates still completes at the next
/// update's step 11 (`updateAnimationsAndSendEvents`).
pub fn commitPendingAnimations(document: *runtime.Instance) void {
    commitWhatWaits(document, .new);
}

fn commitWhatWaits(document: *runtime.Instance, which: Look) void {
    const registry = of(document.ctx) orelse return;
    if (registry.animations.items.len == 0) return;
    sampleTimelines(registry, document, which);
    // Snapshot first: resolving the ready promise can reach script (a
    // `then` getter on the animation).
    var snapshot = registry.awakeTimedBy(document) catch return;
    defer snapshot.deinit(registry.allocator);
    // (The styles are those of now: one that waited may be seen, and tells in the next frame.)
    const waited = if (registry.entryFor(document)) |entry| entry.some_wait else false;
    // (Each that begins tells of that, and that it runs: of a thousand the list is made once, and not copied each time that it is full.)
    var begins: usize = 0;
    for (snapshot.items) |link| begins += @intFromBool((hooks.animationOf(link.get() orelse continue) orelse continue).pending_play);
    if (begins > 1) if (registry.entryFor(document)) |entry| entry.events.ensureUnusedCapacity(registry.allocator, 2 * begins) catch {};
    var around: @import("css_events.zig").Around = .{};
    for (snapshot.items) |link| {
        const instance = link.get() orelse continue;
        const animation = hooks.animationOf(instance) orelse continue;
        if (animation.documentForTiming() != document) continue;
        const on_progress = animation.isOnProgress();
        if (!animation.hasPendingTask() and !on_progress) {
            if (waited and @import("css_events.zig").isToTell(animation)) requestFrameFor(document);
            continue;
        }
        // (A script that has scrolled and calls play() waits for the frame that sees both.)
        if (on_progress and animation.hasPendingTask()) if (animation.timelineModel().?.progress) |its| if (its.of_script and (which == .new or its.is_behind)) {
            if (which == .stale) requestFrameFor(document);
            continue;
        };
        animation.alignStart();
        animation.runPendingTasks();
        if (on_progress) animation.updateFinishedState(false, false);
        // A CSS animation or transition's phase moved with its start time:
        // its events are queued now and dispatched at the next "update
        // animations and send events" (Blink's event delegate sees the phase
        // change when the start time is set, PendingAnimations::Update).
        if (animation.css != null) {
            const at = @import("css_events.zig").ask(animation);
            if (@import("css_events.zig").noteWaits(animation, at, &around)) {
                if (registry.entryFor(document)) |entry| entry.some_wait = true;
            } else @import("css_events.zig").updateAt(animation, at);
        }
        // A document's time alone is given here, and most are where they were, at their beginning: their styles stand (GitHub #2253).
        if (on_progress) animation.settle() else animation.timeMoved();
    }
}

/// What left `document`, or has no style any more, takes its CSS transitions and animations with it (css_transitions.sweep,
/// css_animations.sweep): looked for where the tree has changed since the last time, or an element said so. HTML update the rendering steps
/// 11 and 16, and the getAnimations() flush.
pub fn sweep(document: *runtime.Instance) void {
    const registry = of(document.ctx) orelse return;
    if (registry.animations.items.len == 0) return;
    const entry = registry.ensureEntry(document) catch return;
    const version: ?u64 = if (refcount.documentCounts(document)) |counts| counts.version.tree else null;
    if (version != null and entry.swept_at == version and !entry.to_sweep) return;
    entry.swept_at = version;
    entry.to_sweep = false;
    // An animation at rest is let go of where its target has left (`Animation.attend`), and may replace another no more.
    for (registry.animations.items) |link| {
        const animation = hooks.animationOf(link.get() orelse continue) orelse continue;
        if (animation.rests and animation.kept and animation.documentForTiming() == document) animation.attend();
    }
    entry.replaces = true;
    css_transitions.sweep(document);
    @import("css_animations.zig").sweep(document);
}

/// `document` has an element whose style has ended (css_transitions.styleEnded).
pub fn sweepsNext(document: *runtime.Instance) void {
    const registry = of(document.ctx) orelse return;
    if (registry.entryFor(document)) |entry| entry.to_sweep = true;
}

/// What replaces what may be another from here on.
fn looksForReplaced(registry: *Registry) void {
    for (registry.documents.items) |*entry| entry.replaces = true;
}

/// Debug builds: an animation that the frames of `document` pass by is where it was, and has nothing to do or to tell. (Not of so many that a
/// test waits for it.)
fn auditResting(registry: *Registry, document: *runtime.Instance) void {
    if (registry.animations.items.len > 128) return;
    for (registry.animations.items) |link| {
        const animation = hooks.animationOf(link.get() orelse continue) orelse continue;
        if (!animation.rests or animation.documentForTiming() != document) continue;
        invariant.assert(animation.isAtRest(), @src());
        if (animation.effectModel()) |effect| invariant.assert(effect.place().eql(effect.seen_at), @src());
        if (animation.css != null) invariant.assert(!@import("css_events.zig").isToTell(animation), @src());
    }
}

/// 4.4 steps 4-7: take doc's pending animation event queue, sort it, and
/// dispatch each event at its target.
fn sendEvents(document: *runtime.Instance) void {
    const registry = of(document.ctx) orelse return;
    const entry = registry.entryFor(document) orelse return;
    // 4-5. Take the queue before any dispatch (lesson: take what an event
    // reports before dispatching it): events listeners queue wait for the
    // next update.
    var events = entry.events;
    entry.events = .empty;
    var next: usize = 0;
    defer {
        for (events.items[next..]) |*queued| queued.release();
        events.deinit(registry.allocator);
    }
    // (Where nobody hears any of them no script runs between two, and nobody can tell their order, which a tree is asked for of every two: GitHub #1543.)
    for (events.items) |*queued| {
        if (queued.mayBeHeard()) break;
    } else while (next < events.items.len) {
        const queued = &events.items[next];
        next += 1;
        letGo(queued);
    }
    if (next == events.items.len) return;
    // 6. A stable sort: scheduled event time (unresolved first), then
    // composite order.
    onePositionEach(registry.allocator, events.items);
    sorting.stable(QueuedEvent, events.items, {}, eventLessThan);
    // 7.
    while (next < events.items.len) {
        const queued = &events.items[next];
        next += 1;
        dispatch(queued);
    }
}

/// The composite order is one of animations, and an animation has one position in it: what waits of one is sorted by the position that it had when the last of that was
/// queued. One that was cancelled is among the cancelled then with its beginning too, which was queued before. (By the position that each event was queued with, the end of
/// a transition was told before its beginning: GitHub #2600. To keep the queue's order between the events of one animation alone would be none: its beginning stands behind
/// an animation of the same element that its cancel stands in front of.) Without memory for it they stay as they were queued with.
fn onePositionEach(allocator: Allocator, events: []QueuedEvent) void {
    for (events) |*queued| {
        if (queued.key.canceled) break;
    } else return;
    var last: std.AutoHashMapUnmanaged(Link, usize) = .empty;
    defer last.deinit(allocator);
    var at = events.len;
    while (at != 0) {
        at -= 1;
        const found = last.getOrPut(allocator, events[at].animation) catch return;
        if (!found.found_existing) {
            found.value_ptr.* = at;
            continue;
        }
        const its = &events[found.value_ptr.*];
        events[at].class = its.class;
        events[at].key = its.key;
        events[at].sequence = its.sequence;
    }
}

fn eventLessThan(_: void, a: QueuedEvent, b: QueuedEvent) bool {
    if (a.scheduled == null and b.scheduled != null) return true;
    if (a.scheduled != null and b.scheduled == null) return false;
    if (a.scheduled != null and b.scheduled != null and a.scheduled.? != b.scheduled.?) return a.scheduled.? < b.scheduled.?;
    if (a.class != b.class) return a.class < b.class;
    // Owned CSS transitions and animations: the composite order captured at
    // queuing (CSS Transitions 2 4.1, CSS Animations 2 2.2).
    if (a.class != 2) if (@import("css_events.zig").OrderKey.lessThan(a.key, b.key)) |less| return less;
    if (a.sequence != b.sequence) return a.sequence < b.sequence;
    return a.order < b.order;
}

// ============================================================================
// 5.5.2 Removing replaced animations
// ============================================================================

fn removeReplacedAnimations(registry: *Registry, document: *runtime.Instance) void {
    const asked = registry.entryFor(document) orelse return;
    if (!asked.replaces) return;
    asked.replaces = false;
    // The replaceable animations whose target is in doc, in composite order.
    var candidates: std.ArrayListUnmanaged(*model.Animation) = .empty;
    defer candidates.deinit(registry.allocator);
    for (registry.animations.items) |link| {
        const instance = link.get() orelse continue;
        const animation = hooks.animationOf(instance) orelse continue;
        work_counts.add(.animations_seen);
        if (!isReplaceable(animation)) continue;
        const effect = animation.effectModel() orelse continue;
        const target = effect.targetElement() orelse continue;
        // "whose effect target is a descendant of doc".
        const owner = interfaces.Node.get_ownerDocument(target) catch continue;
        if (owner != document or !(interfaces.Node.get_isConnected(target) catch false)) continue;
        candidates.append(registry.allocator, animation) catch return;
    }
    if (candidates.items.len < 2) return;
    sorting.stable(*model.Animation, candidates.items, {}, compositeOrderLessThan);
    // From the highest composite order down: an active animation is removed
    // when every one of its target properties is already covered by a
    // higher one on the same target.
    var covered = Covered.init(registry.allocator);
    defer covered.deinit();
    var index = candidates.items.len;
    while (index > 0) {
        index -= 1;
        const animation = candidates.items[index];
        const effect = animation.effectModel() orelse continue;
        const target = effect.targetElement() orelse continue;
        var all_covered = true;
        var any = false;
        for (effect.keyframes.frames.items) |frame| for (frame.properties.items) |property| {
            any = true;
            if (!covered.has(target, effect.pseudo, property.name)) all_covered = false;
        };
        if (animation.replace_state == .active and any and all_covered) {
            // 1-6.
            animation.replace_state = .removed;
            const timeline_time = animation.timelineTime();
            const scheduled = if (animation.timelineModel()) |timeline| timeline.toOriginRelative(timeline_time) else null;
            queuePlaybackEvent(animation, "remove", animation.currentTime(), timeline_time, scheduled);
            animation.settle();
        }
        for (effect.keyframes.frames.items) |frame| for (frame.properties.items) |property| {
            covered.add(target, effect.pseudo, property.name) catch {};
        };
    }
}

/// 5.5.2 "replaceable".
fn isReplaceable(animation: *model.Animation) bool {
    if (animation.class != .script and animation.css != null and @import("css_events.zig").hasOwningElement(animation)) return false;
    if (animation.playState() != .finished) return false;
    if (animation.replace_state == .removed) return false;
    if (animation.timelineModel() == null) return false;
    const effect = animation.effectModel() orelse return false;
    if (!effect.isInEffect()) return false;
    return effect.targetElement() != null;
}

/// 5.4.2 the composite order's class of `animation`: 0 for a CSS transition
/// with an owning element, 1 for a CSS animation with one, 2 for every other
/// animation - script animations, and CSS animations and transitions that
/// lost their owning element, which sort by their global list position.
/// CSS Transitions 2 4.1 steps 1-2 keep an unowned transition among the
/// transitions; Blink (AnimationClassPriority), Gecko
/// (Animation::HasLowerCompositeOrderThan, IsTiedToMarkup) and WebKit
/// (compareAnimationsByCompositeOrder, owningElement) all rank by owning
/// element as here, and CSS Animations 2 2.2's own note asks for it: no
/// newer spec, the browsers decide (AGENTS.md golden rule 2).
pub fn compositeClass(animation: *const model.Animation) u2 {
    const css_events = @import("css_events.zig");
    return switch (animation.class) {
        .css_transition => if (css_events.hasOwningElement(animation)) 0 else 2,
        .css_animation => if (css_events.hasOwningElement(animation)) 1 else 2,
        .script => 2,
    };
}

pub fn compositeOrderLessThan(_: void, a: *model.Animation, b: *model.Animation) bool {
    const ca = compositeClass(a);
    const cb = compositeClass(b);
    if (ca != cb) return ca < cb;
    switch (ca) {
        // CSS Transitions 2 4.1: two owned CSS transitions by owning element,
        // tree order, transition generation and property name.
        0 => if (css_transitions.compositeLessThan(a, b)) |less| return less,
        // CSS Animations 2 2.2: two owned CSS animations by owning element,
        // tree order and animation-name position.
        1 => if (@import("css_animations.zig").compositeLessThan(a, b)) |less| return less,
        else => {},
    }
    return a.sequence < b.sequence;
}

/// The (target, pseudo, property) triples a higher animation sets: target
/// properties as the longhands their names expand to.
const Covered = struct {
    allocator: Allocator,
    entries: std.ArrayListUnmanaged(Entry) = .empty,

    const Entry = struct { target: *runtime.Instance, pseudo: []const u8, longhand: Key };
    const Key = union(enum) { longhand: u16, custom: []const u8 };

    fn init(allocator: Allocator) Covered {
        return .{ .allocator = allocator };
    }

    fn deinit(self: *Covered) void {
        self.entries.deinit(self.allocator);
    }

    fn add(self: *Covered, target: *runtime.Instance, pseudo: ?[]const u8, name: []const u8) !void {
        var keys: [64]Key = undefined;
        for (keysOf(target, name, &keys)) |key| try self.entries.append(self.allocator, .{ .target = target, .pseudo = pseudo orelse "", .longhand = key });
    }

    fn has(self: *const Covered, target: *runtime.Instance, pseudo: ?[]const u8, name: []const u8) bool {
        var keys: [64]Key = undefined;
        const wanted = keysOf(target, name, &keys);
        if (wanted.len == 0) return false;
        outer: for (wanted) |key| {
            for (self.entries.items) |entry| {
                if (entry.target != target or !std.mem.eql(u8, entry.pseudo, pseudo orelse "")) continue;
                if (keyEql(entry.longhand, key)) continue :outer;
            }
            return false;
        }
        return true;
    }

    fn keyEql(a: Key, b: Key) bool {
        return switch (a) {
            .longhand => |l| b == .longhand and b.longhand == l,
            .custom => |c| b == .custom and std.mem.eql(u8, b.custom, c),
        };
    }

    /// The physical longhands `name` sets on `target` (5.5.2 "target
    /// property": shorthands expanded, logical properties resolved with the
    /// target's computed writing mode and direction).
    fn keysOf(target: *runtime.Instance, name: []const u8, out: *[64]Key) []const Key {
        if (std.mem.startsWith(u8, name, "--")) {
            out[0] = .{ .custom = name };
            return out[0..1];
        }
        const css = @import("css");
        const property = css.properties.lookup(name) orelse return out[0..0];
        const held = @import("../style/root.zig").engine.computedStyle(target, null) catch null;
        defer if (held) |h| h.release();
        const style: ?*const css.computed_style.ComputedStyle = if (held) |h| h.style else null;
        var count: usize = 0;
        switch (property) {
            .longhand => |l| {
                out[0] = .{ .longhand = @backingInt(if (style) |s| s.physical(l) else l) };
                count = 1;
            },
            .shorthand => |s| for (s.longhands()) |l| {
                if (count == out.len) break;
                out[count] = .{ .longhand = @backingInt(if (style) |cs| cs.physical(l) else l) };
                count += 1;
            },
        }
        return out[0..count];
    }
};

// ============================================================================
// getAnimations() (6.8, 6.10)
// ============================================================================

/// The relevant animations (4.6.7) whose effect target `matches`, in
/// composite order, as a new Array of the current realm. OWNED.
pub fn relevantAnimations(realm: runtime.Context, context: anytype, comptime matches: fn (@TypeOf(context), *const model.Effect) bool) !engine.Owned {
    const allocator = realm.allocator;
    var found: std.ArrayListUnmanaged(*model.Animation) = .empty;
    defer found.deinit(allocator);
    if (of(realm)) |registry| {
        for (registry.animations.items) |link| {
            const instance = link.get() orelse continue;
            const animation = hooks.animationOf(instance) orelse continue;
            const effect = animation.effectModel() orelse continue;
            if (!matches(context, effect)) continue;
            if (!animation.isRelevant()) continue;
            try css_transitions.show(animation);
            try found.append(allocator, animation);
        }
    }
    sorting.stable(*model.Animation, found.items, {}, compositeOrderLessThan);
    const instances = try allocator.alloc(*runtime.Instance, found.items.len);
    defer allocator.free(instances);
    for (found.items, instances) |animation, *instance| instance.* = animation.instance;
    const result_realm = engine.currentRealm() orelse realm;
    return engine.createSequenceOfPlatformObjects(result_realm, instances);
}
