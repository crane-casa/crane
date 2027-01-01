//! The Animation domain on page sessions (GitHub #2489): a client hears of the animations of its tab, of those that a style brings, of transitions and of those of script, and sets them.
//! Lighthouse asks for it before it records a page, for the names of what moves there.
//!
//! What is told and when is what Chrome 160.0.8195.19 answered (asked January 1, 2027), but for one thing: an animation that is paused is told of as one that has changed, with
//! `pausedState` and the play state "paused". Chrome says `animationCanceled`, as of one that is over, and nothing when it is canceled after that. Firefox and Safari have no such
//! protocol. A `cssId` is not said: the protocol leaves it open.
//!
//! The registry of the tab's animations (dom.animations.registry) says which was given something, inside whatever gives it. It is looked at when the task is over, so a page that
//! nobody watches pays for one word, and one that changes an animation a hundred times in a task is told of once.

const std = @import("std");
const dom = @import("dom");
const dropping = @import("dropping");
const engine = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const webidl = @import("webidl");
const BrowserSide = @import("../browser_side.zig").BrowserSide;
const PageSession = @import("../page_session.zig").PageSession;
const Reply = @import("../dispatch.zig").Reply;
const dom_domain = @import("dom.zig");
const frames = @import("../frames.zig");
const host_bridge = @import("../host_bridge.zig");
const protocol = @import("../protocol/root.zig");

const A = protocol.Animation;
const Allocator = std.mem.Allocator;
const animations = dom.animations;
const Animation = animations.model.Animation;
const Link = animations.model.Link;
const Registry = animations.registry.Registry;
const log = std.log.scoped(.devtools);

const no_such = "Could not find animation with given id";

/// Per-session state of the domain.
pub const State = struct {
    enabled: bool = false,
    /// How fast the client has the tab's animations go.
    rate: f64 = 1,
    /// Those that the client was told of, by their ids: their places in the tab's list, which no other gets.
    // tombstones: an animation leaves that is gone, and the map goes with the page.
    known: std.AutoHashMapUnmanaged(u64, Known) = .empty,
    /// Those that something has happened to since the last look.
    moved: std.ArrayListUnmanaged(Moved) = .empty,
    /// The look that is on its way.
    notice: ?*Notice = null,
};

const Known = struct {
    link: Link,
    /// Of all that was said of it last, but for where it is (`hashOf`). 0: it does not run, as far as the client knows.
    told: u64 = 0,
    started: bool = false,
    /// The client has let go of it (`releaseAnimations`).
    released: bool = false,
};

const Moved = struct { id: u64, link: Link };

pub fn enable(session: *PageSession, _: A.enable.Params) !A.enable.Result {
    try start(session);
    return .{};
}

fn start(session: *PageSession) Allocator.Error!void {
    const state = &session.states.Animation;
    if (state.enabled) return;
    state.enabled = true;
    const registry = registryOf(session) orelse return;
    watch(session, registry);
    // Those that there are already.
    for (registry.animations.items) |link| {
        const animation = animations.hooks.animationOf(link.get() orelse continue) orelse continue;
        if (animation.playState() != .idle) try state.moved.append(session.allocator, .{ .id = animation.listed, .link = link });
    }
    arm(session);
}

pub fn disable(session: *PageSession, _: A.disable.Params) !A.disable.Result {
    stop(session);
    return .{};
}

fn stop(session: *PageSession) void {
    const state = &session.states.Animation;
    if (state.notice) |notice| notice.session = null;
    state.known.deinit(session.allocator);
    state.moved.deinit(session.allocator);
    const rate = state.rate;
    state.* = .{};
    const registry = registryOf(session) orelse return;
    if (rate != 1) registry.setRate(1);
    const is_watched = for (session.browserSessions()) |other| {
        if (other.tab == session.tab and other.states.Animation.enabled) break true;
    } else false;
    if (!is_watched) registry.watcher = null;
}

pub fn sessionEnded(session: *PageSession) void {
    stop(session);
}

/// The tab has another page: those of the last one are over, and nobody is told of each.
pub fn onNavigation(session: *PageSession, milestone: *const host_bridge.Milestone) void {
    const state = &session.states.Animation;
    if (!state.enabled or milestone.navigable_id != session.tab or milestone.event != .committed) return;
    dropping.all(&state.known);
    const registry = registryOf(session) orelse return;
    watch(session, registry);
    if (state.rate != 1) registry.setRate(state.rate);
    if (state.moved.items.len != 0) arm(session);
}

fn registryOf(session: *PageSession) ?*Registry {
    return animations.registry.of(frames.mainRealmOf(frames.navigable(session, session.tab) orelse return null) orelse return null);
}

fn watch(session: *PageSession, registry: *Registry) void {
    registry.watcher = .{ .context = session.side orelse return, .moved = moved };
}

/// Something has happened to `animation`, or it is new: inside whatever did it, so this does no more than keep that.
fn moved(context: *anyopaque, animation: *Animation) void {
    const side: *BrowserSide = @ptrCast(@alignCast(context));
    const tab = (frames.ofRealm(animation.instance.ctx) orelse return).getTop().id;
    for (side.sessions.items) |session| {
        const state = &session.states.Animation;
        if (session.tab != tab or !state.enabled) continue;
        const its: Moved = .{ .id = animation.listed, .link = .to(animation.instance) };
        // (One that a script goes on setting is in the list once.)
        if (state.moved.getLastOrNull()) |last| if (last.id == its.id) continue;
        state.moved.append(session.allocator, its) catch {
            log.warn("out of memory: a client does not hear of an animation", .{});
            continue;
        };
        arm(session);
    }
}

/// Look when the task is over, unless that is on its way.
fn arm(session: *PageSession) void {
    const state = &session.states.Animation;
    if (state.notice != null or state.moved.items.len == 0) return;
    const document = dom_domain.topDocument(session) orelse return;
    const timer = document.ctx.getOptionalTimer() orelse return;
    const notice = session.allocator.create(Notice) catch return;
    notice.* = .{ .session = session, .allocator = session.allocator };
    if (timer.setTimeoutOwned(0, Notice.fire, notice, Notice.drop) == 0) return session.allocator.destroy(notice);
    state.notice = notice;
}

/// A timer that is armed. Its document's loop owns it, and runs it or drops it; what it was for waits for the next page then (`onNavigation`).
const Notice = struct {
    /// Null: the session has ended, or watches no more.
    session: ?*PageSession,
    allocator: Allocator,

    fn fire(context: ?*anyopaque) void {
        const self: *Notice = @ptrCast(@alignCast(context.?));
        defer self.allocator.destroy(self);
        const session = self.session orelse return;
        session.states.Animation.notice = null;
        look(session) catch log.warn("out of memory: a client does not hear of an animation", .{});
    }

    fn drop(context: ?*anyopaque) void {
        const self: *Notice = @ptrCast(@alignCast(context.?));
        if (self.session) |session| session.states.Animation.notice = null;
        self.allocator.destroy(self);
    }
};

/// Tell what has come of those that something has happened to.
fn look(session: *PageSession) Allocator.Error!void {
    const state = &session.states.Animation;
    var arena_state: std.heap.ArenaAllocator = .init(session.allocator);
    defer arena_state.deinit();
    var list = state.moved;
    state.moved = .empty;
    defer list.deinit(session.allocator);
    for (list.items) |one| {
        _ = arena_state.reset(.retain_capacity);
        try tell(session, arena_state.allocator(), one);
    }
    // Those that are gone, and of which nobody has to hear any more.
    const registry = registryOf(session) orelse return;
    if (state.known.count() <= 2 * registry.animations.items.len + 64) return;
    var left: std.AutoHashMapUnmanaged(u64, Known) = .empty; // tombstones: nothing is taken out of it
    errdefer left.deinit(session.allocator);
    var all = state.known.iterator();
    while (all.next()) |entry| if (entry.value_ptr.link.get() != null) try left.put(session.allocator, entry.key_ptr.*, entry.value_ptr.*);
    state.known.deinit(session.allocator);
    state.known = left;
}

fn tell(session: *PageSession, arena: Allocator, one: Moved) Allocator.Error!void {
    const state = &session.states.Animation;
    const id = try std.fmt.allocPrint(arena, "{d}", .{one.id});
    const animation = liveOne(session, one.link);
    if (!state.known.contains(one.id)) {
        // (One that a style brought and took away in the same task was none.)
        const new = animation orelse return;
        if (new.css != null and new.playState() == .idle) return;
        // What a client has heard of it may name for as long as a script could have it, and have as an object. (One that is over already goes with its frame.)
        if (new.is_unseen) {
            if (!new.kept) return;
            animations.css_transitions.show(new) catch return error.OutOfMemory;
        }
        try state.known.put(session.allocator, one.id, .{ .link = one.link });
        session.emit(A.animationCreated, .{ .id = id });
    }
    const known = state.known.getPtr(one.id).?;
    if (known.released) return;
    const its = animation orelse return tellOver(session, id, known);
    if (its.playState() == .idle) return tellOver(session, id, known);
    // (It begins in a frame, and nobody knows its start before that.)
    if (its.hasPendingTask()) return;
    const is_paused = its.playState() == .paused;
    if (is_paused and !known.started) return;
    const said = try describe(session, arena, its, id);
    const hash = try hashOf(arena, &said);
    if (hash == known.told) return;
    known.told = hash;
    if (known.started) return session.emit(A.animationUpdated, .{ .animation = said });
    known.started = true;
    session.emit(A.animationStarted, .{ .animation = said });
}

fn tellOver(session: *PageSession, id: []const u8, known: *Known) void {
    if (known.told == 0) return;
    known.told = 0;
    session.emit(A.animationCanceled, .{ .id = id });
}

/// The animation of `link`, while its page is there.
fn liveOne(session: *PageSession, link: Link) ?*Animation {
    const instance = link.get() orelse return null;
    const navigable = frames.ofRealm(instance.ctx) orelse return null;
    if (navigable.getTop().id != session.tab) return null;
    const document = frames.documentOf(navigable) orelse return null;
    return if (document.ctx == instance.ctx) animations.hooks.animationOf(instance) else null;
}

/// Of what is said of an animation, but for what the time alone moves: where it is, and that it came to its end.
fn hashOf(arena: Allocator, said: *const A.Animation) Allocator.Error!u64 {
    var still = said.*;
    still.currentTime = 0;
    if (std.mem.eql(u8, still.playState, "finished")) still.playState = "running";
    const text = try std.json.Stringify.valueAlloc(arena, still, .{});
    return @max(std.hash.Wyhash.hash(0, text), 1);
}

fn describe(session: *PageSession, arena: Allocator, animation: *const Animation, id: []const u8) Allocator.Error!A.Animation {
    const is_paused = animation.playState() == .paused;
    return .{
        .id = id,
        .name = try arena.dupe(u8, if (animation.id.len != 0) animation.id else animations.css_events.nameOf(animation)),
        .pausedState = is_paused,
        .playState = @tagName(animation.playState()),
        .playbackRate = animation.playback_rate,
        .startTime = finite(animation.start_time),
        .currentTime = finite(animation.currentTime()),
        .type = switch (animation.class) {
            .css_transition => .CSSTransition,
            .css_animation => .CSSAnimation,
            .script => .WebAnimation,
        },
        .source = if (animation.effectModel()) |effect| try sourceOf(session, arena, animation, effect) else null,
        .viewOrScrollTimeline = try timelineOf(session, animation),
    };
}

/// (A number without end has no place in JSON.)
fn finite(number: ?f64) f64 {
    const its = number orelse return 0;
    return if (std.math.isFinite(its)) its else 0;
}

fn sourceOf(session: *PageSession, arena: Allocator, animation: *const Animation, effect: *const animations.model.Effect) Allocator.Error!A.AnimationEffect {
    var room: animations.timing.Timing = undefined;
    const timing = effect.usedTiming(&room);
    return .{
        .delay = finite(timing.delay),
        .endDelay = finite(timing.end_delay),
        .iterationStart = finite(timing.iteration_start),
        .iterations = if (std.math.isFinite(timing.iterations)) timing.iterations else null,
        .duration = finite(timing.iterationDuration()),
        .direction = switch (timing.direction) {
            .alternate_reverse => "alternate-reverse",
            inline else => |direction| @tagName(direction),
        },
        .fill = @tagName(timing.computedFill()),
        .backendNodeId = if (effect.targetElement()) |element| try nodeIdOf(session, element, effect.pseudo) else null,
        // (A transition has none that anybody wrote.)
        .keyframesRule = if (animation.class == .css_transition) null else try keyframesOf(arena, animation, effect),
        .easing = try easingOf(arena, &timing.easing),
    };
}

fn nodeIdOf(session: *PageSession, element: *runtime.Instance, pseudo: ?[]const u8) Allocator.Error!?i64 {
    const ids = dom_domain.nodeIds(session) orelse return null;
    if (pseudo) |name| for (dom_domain.pseudo_kinds) |kind| if (std.mem.eql(u8, name, kind.name)) return try ids.idOfPseudo(element, kind.kind);
    return try ids.idOf(element);
}

fn easingOf(arena: Allocator, easing: *const animations.easing.Easing) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    try easing.serialize(&text, arena);
    return text.items;
}

fn keyframesOf(arena: Allocator, animation: *const Animation, effect: *const animations.model.Effect) Allocator.Error!A.KeyframesRule {
    const frames_of_it = effect.keyframes.frames.items;
    const out = try arena.alloc(A.KeyframeStyle, frames_of_it.len);
    for (out, frames_of_it) |*to, *from| to.* = .{
        .offset = try std.fmt.allocPrint(arena, "{d}%", .{from.computed_offset * 100}),
        .easing = try easingOf(arena, &from.easing),
    };
    return .{ .name = if (animation.class == .css_animation) try arena.dupe(u8, animations.css_events.nameOf(animation)) else null, .keyframes = out };
}

/// Of one that the scrolling drives.
fn timelineOf(session: *PageSession, animation: *const Animation) Allocator.Error!?A.ViewOrScrollTimeline {
    const timeline = animation.timelineModel() orelse return null;
    const progress = timeline.progress orelse return null;
    const source = progress.sourceElement();
    return .{
        .sourceNodeId = if (source) |element| try nodeIdOf(session, element, null) else null,
        .startOffset = if (progress.sample) |sample| sample.from else null,
        .endOffset = if (progress.sample) |sample| sample.to else null,
        .subjectNodeId = if (progress.view) |view| (if (view.subject.get()) |element| try nodeIdOf(session, element, null) else null) else null,
        .axis = if (progress.scroller) |scroller| (if (scroller.axis.axis == 0) .horizontal else .vertical) else if (progress.axis == .x) .horizontal else .vertical,
    };
}

// ============================================================================
// What a client does with one
// ============================================================================

/// The animation that a client names.
fn named(session: *PageSession, id: []const u8) error{Protocol}!*Animation {
    const number = std.fmt.parseInt(u64, id, 10) catch return session.fail(no_such);
    const known = session.states.Animation.known.get(number) orelse return session.fail(no_such);
    if (known.released) return session.fail(no_such);
    return animations.hooks.animationOf(known.link.get() orelse return session.fail(no_such)) orelse session.fail(no_such);
}

pub fn getCurrentTime(session: *PageSession, params: A.getCurrentTime.Params) !A.getCurrentTime.Result {
    return .{ .currentTime = finite((try named(session, params.id)).currentTime()) };
}

/// Each as a script of the page would: what it has set, a style sets no more.
pub fn setPaused(session: *PageSession, params: A.setPaused.Params) !A.setPaused.Result {
    for (params.animations) |id| {
        const animation = try named(session, id);
        const is_paused = animation.playState() == .paused;
        if (is_paused == params.paused) continue;
        const done = if (params.paused) interfaces.Animation.call_pause(animation.instance) else interfaces.Animation.call_play(animation.instance);
        done catch return session.fail("The animation cannot be played");
    }
    return .{};
}

pub fn seekAnimations(session: *PageSession, params: A.seekAnimations.Params) !A.seekAnimations.Result {
    if ((params.currentTime == null) == (params.currentTimes == null)) return session.failWithCode(.invalid_request, "Only one of current_time or current_times may be set.");
    if (params.currentTimes) |list| if (list.len != params.animations.len) return session.failWithCode(.invalid_request, "There must be one current time for each animation.");
    for (params.animations, 0..) |id, i| {
        const animation = try named(session, id);
        const time = params.currentTime orelse params.currentTimes.?[i];
        // (The time of one that the scrolling drives is a percentage.)
        animation.setCurrentTime(time) catch return session.fail("The animation has no such time");
    }
    return .{};
}

pub fn setTiming(session: *PageSession, params: A.setTiming.Params) !A.setTiming.Result {
    const animation = try named(session, params.animationId);
    const effect = animation.effectModel() orelse return session.fail(no_such);
    interfaces.AnimationEffect.call_updateTiming(effect.instance, .passed(.{ .duration = .{ .double = params.duration }, .delay = params.delay })) catch return session.fail("The animation cannot have such a timing");
    return .{};
}

pub fn releaseAnimations(session: *PageSession, params: A.releaseAnimations.Params) !A.releaseAnimations.Result {
    for (params.animations) |id| {
        const number = std.fmt.parseInt(u64, id, 10) catch continue;
        if (session.states.Animation.known.getPtr(number)) |known| known.released = true;
    }
    return .{};
}

pub fn resolveAnimation(session: *PageSession, params: A.resolveAnimation.Params, reply: Reply(A.resolveAnimation)) !void {
    const animation = try named(session, params.animationId);
    const inspector = session.states.Runtime.inspector orelse return session.fail("Element not associated with a document.");
    const realm = animation.instance.ctx;
    if (frames.ofRealm(realm)) |navigable| @import("../contexts.zig").makeWaiting(session, navigable);
    const json = engine.inspectorWrap(inspector, realm, .{ .instance = animation.instance }, "animation", session.allocator) catch return session.fail("Element not associated with a document.");
    defer session.allocator.free(json);
    var result: std.Io.Writer.Allocating = .init(session.allocator);
    defer result.deinit();
    try result.writer.print("{{\"remoteObject\":{s}}}", .{json});
    reply.okRaw(result.written());
}

pub fn getPlaybackRate(session: *PageSession, _: A.getPlaybackRate.Params) !A.getPlaybackRate.Result {
    return .{ .playbackRate = if (registryOf(session)) |registry| registry.rate else session.states.Animation.rate };
}

pub fn setPlaybackRate(session: *PageSession, params: A.setPlaybackRate.Params) !A.setPlaybackRate.Result {
    session.states.Animation.rate = params.playbackRate;
    if (registryOf(session)) |registry| registry.setRate(params.playbackRate);
    return .{};
}

// ============================================================================
// What the browser keeps for the tab's next page (GH #420, #691; page_domains.Kept)
// ============================================================================

pub const Kept = struct { enabled: bool = false, rate: f64 = 1 };

pub fn keep(session: *PageSession, _: Allocator) Allocator.Error!Kept {
    const state = &session.states.Animation;
    return .{ .enabled = state.enabled, .rate = state.rate };
}

pub fn restore(session: *PageSession, kept: *const Kept) void {
    if (kept.enabled) start(session) catch log.warn("out of memory: a client does not hear of the animations that run", .{});
    if (kept.rate == 1) return;
    session.states.Animation.rate = kept.rate;
    if (registryOf(session)) |registry| registry.setRate(kept.rate);
}
