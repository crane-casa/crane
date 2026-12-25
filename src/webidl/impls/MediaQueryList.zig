//! Implementation for MediaQueryList interface (CSSOM View 4.2)
//!
//! A MediaQueryList is matchMedia()'s answer: a parsed media query list, the
//! document it is evaluated against, and its matches state. `matches` is
//! evaluated when read, against the document's media environment (the same
//! one style resolution uses: dom.style's `media_values`). The list registers
//! with its document's style engine, which runs CSSOM View's "evaluate media
//! queries and report changes" for the document in each rendering update and
//! asks each list, oldest first, to report its own change
//! (`reportChange`): `change` fires when the matches state differs from the
//! one the last report saw.
//!
//! A list with a `change` listener is kept while its global lives, whether or
//! not script holds it (GitHub #1368): 4.2 reports to "each MediaQueryList
//! object target that has doc as its document", and a collection is not to be
//! seen by a page. So in Blink (MediaQueryList::HasPendingActivity), WebKit
//! (virtualHasPendingActivity) and Gecko (EventListenerAdded). The list hears
//! of its own listeners (dom.event_listener_changes) and has one counted keep
//! (engine.keepPlatformObjectAlive) while one of them is for `change`, which
//! ends with the last of these or with its global (`endKeepsInRealm`), and
//! never in the list's own teardown - as a PermissionStatus.
//!
//! What moves the media environment asks for the
//! rendering update that reports it: the host's change of a window or a media
//! feature, and for a frame the change of the page around it that gives the
//! frame another size (dom.update_the_rendering, `watchAround`; GitHub #974).
//!
//! Spec: https://drafts.csswg.org/cssom-view/#the-mediaquerylist-interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const engine = @import("engine");
const dom = @import("dom");
const MediaQueryList = interfaces.MediaQueryList;

const log = std.log.scoped(.css);

pub const State = MediaQueryList.State;

pub const ImplError = error{
    NotImplemented,
};

/// Facts given at construction (matchMedia): the document, and the query's
/// text, parsed here.
pub const construction_args = .{ "media_document", "media_query" };

pub const InternalState = struct {
    /// The associated document: a raw back link (the document's engine
    /// lists this object by `link`, not the other way), with its generation.
    document: *runtime.Instance,
    document_generation: u64,
    link: dom.style.engine.MediaQueryLists.Link = .{},
    /// The associated media query list and the associated media, the list serialized: what the text was parsed to, which lists of
    /// one text share. OWNED: one count on it.
    parsed: *dom.style.media_texts.Parsed,
    /// The matches state the last report saw (initially the state at
    /// creation).
    reported_matches: bool,
    /// Its place among the kept ones of its Browser (`KeptLists`), while it has
    /// the keep of its change listeners.
    kept: KeptLists.List.Link = .{},

    fn liveDocument(self: *const InternalState) ?*runtime.Instance {
        if (runtime.SlabAllocator.generationOf(self.document) != self.document_generation) return null;
        return self.document;
    }
};

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    const state = instance.stateAs(State) orelse return null;
    return state.own._internal;
}

/// The lists of a Browser that are kept for their change listeners, for the
/// end of their global (`endKeepsInRealm`). They are Windows' alone, so it is
/// read and written on the window agent's thread, which a Debug build checks.
const KeptLists = struct {
    list: List = .empty,

    const List = dom.style.engine.MediaQueryLists;

    fn checkThread(scope: *runtime.BrowserScope) void {
        dom.browser_state.checkWindowAgentThread(scope, "kept media query lists");
    }

    pub fn init(_: std.mem.Allocator) KeptLists {
        return .{};
    }

    /// With the Browser's scope: the objects are not touched.
    pub fn deinit(_: *KeptLists) void {}
};

/// The hooks this type owns, installed once, at process start.
pub fn installHooks() void {
    dom.style.hooks.install(.{ .report_media_query_list = &reportChange });
    dom.event_listener_changes.installStep(&listenersChanged);
    // The global's end, not a document's: a page in the back/forward cache is
    // unloaded and hears of its changes when it is shown again, and a Window that
    // the next document takes over is the same global (dom.unloading_cleanup). A
    // worker's end, on the worker's thread, has none of them.
    dom.unloading_cleanup.installWindowTeardown(&endKeepsInRealm);
}

/// dom.event_listener_changes: the listeners of `target` are others. Kept while
/// one is for `change`, an `onchange` handler's and addListener()'s among them.
fn listenersChanged(target: *runtime.Instance) void {
    const internal = getInternal(target) orelse return;
    const wanted = internal.liveDocument() != null and dom.event_listener_types.hasListenersOfType(target, "change");
    if (wanted == (internal.kept.list != null)) return;
    if (!wanted) return endKeep(target, internal);
    // Script added the listener, so there is a wrapper; a keep of an object that
    // has none may fail and say nothing, and nothing collects such a one (lesson
    // architecture-a-keep-on-an-unwrapped-object-can-fail-silently.md).
    if (!engine.hasWrapper(target)) return;
    const scope = target.ctx.browser_scope orelse return;
    KeptLists.checkThread(scope);
    const lists = scope.of(KeptLists) catch return;
    // One that the engine could not record is not taken: the next change of the
    // listeners tries again.
    engine.keepPlatformObjectAliveChecked(target) catch return;
    lists.list.add(&internal.kept, target);
}

fn endKeep(list: *runtime.Instance, internal: *InternalState) void {
    KeptLists.List.leave(&internal.kept);
    engine.releasePlatformObject(list);
}

/// A Window's teardown step (dom.unloading_cleanup): the lists of `realm` are kept
/// no longer. None can hear of a change any more, and what their listeners hold
/// would keep the realm.
fn endKeepsInRealm(realm: runtime.Context) void {
    const scope = realm.browser_scope orelse return;
    KeptLists.checkThread(scope);
    const lists = scope.existing(KeptLists) orelse return;
    var walk: KeptLists.List.Walk = undefined;
    lists.list.beginWalk(&walk);
    defer lists.list.endWalk(&walk);
    while (walk.nextEntry()) |list| {
        if (list.ctx != realm) continue;
        endKeep(list, getInternal(list) orelse continue);
    }
}

/// The construction chain's own step: matchMedia's steps 1-2 - "Let parsed
/// media query list be the result of parsing query", and the list's
/// document.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    const document: *runtime.Instance = args.media_document;
    const query: []const u8 = args.media_query;
    // First: what may fail comes before what is to be undone. (EventTarget's
    // state is made, so it asks for no memory.)
    try dom.event_listener_changes.watch(instance);
    const styles = dom.style.engine.engineOf(document);
    const parsed = if (styles) |of| try of.parsedMediaText(allocator, query) else try dom.style.media_texts.Parsed.make(allocator, query);
    errdefer parsed.release();
    const internal = try runtime.arenaOf(instance).create(InternalState);
    internal.* = .{
        .document = document,
        .document_generation = runtime.SlabAllocator.generationOf(document),
        .parsed = parsed,
        .reported_matches = false,
    };
    internal.reported_matches = evaluate(internal);
    instance.getState(State).own._internal = internal;
    if (styles) |of| of.addMediaQueryList(instance, &internal.link) catch |err| {
        // The list still answers `matches`; it reports no change.
        log.warn("MediaQueryList not registered for change events: {}", .{err});
    };
    // One of a frame's document: the page around the frame is looked at for it from here on, and it was just evaluated by the
    // size that the frame has there.
    dom.update_the_rendering.watchAround(document);
    @import("html").layout_reads.askedForViewport(document);
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    if (internal.liveDocument()) |document| {
        if (dom.style.engine.engineOf(document)) |styles| styles.removeMediaQueryList(&internal.link);
    }
    // Releases nothing: this runs once the wrapper that the keep was counted on
    // is gone (lesson architecture-a-teardown-never-releases-its-own-keep.md).
    KeptLists.List.leave(&internal.kept);
    internal.parsed.release();
    runtime.arenaOf(instance).destroy(InternalState, internal);
    state.own._internal = null;
}

/// The matches state: whether the list matches the state of its document.
/// A document that has gone matches nothing.
fn evaluate(internal: *const InternalState) bool {
    const document = internal.liveDocument() orelse return false;
    const values = dom.style.hooks.mediaValues(document);
    return internal.parsed.list.matches(&values);
}

/// CSSOM View 4.2 "evaluate media queries and report changes", step 1.1,
/// for one list: "If target's matches state has changed since the last time
/// these steps were run, fire an event named change at target using
/// MediaQueryListEvent, with its isTrusted attribute initialized to true,
/// its media attribute initialized to target's media, and its matches
/// attribute initialized to target's matches state."
fn reportChange(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    const now = evaluate(internal);
    if (now == internal.reported_matches) return;
    internal.reported_matches = now;
    const event = interfaces.MediaQueryListEvent.call_constructor(
        instance.ctx,
        runtime.DOMString.initInterned("change"),
        webidl.Opt(dictionaries.MediaQueryListEventInit).passed(.{ .base = .{}, .media = runtime.DOMString.initInterned(internal.parsed.media), .matches = now }),
    ) catch |err| {
        log.warn("MediaQueryList change event not made: {}", .{err});
        return;
    };
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);
    // Kept for its own dispatch too: a listener for once goes before it is called,
    // and the keep of the listeners with it. A list that the engine cannot keep is
    // not dispatched at: a collection in there would free it.
    const hold = engine.hasWrapper(instance);
    if (hold) engine.keepPlatformObjectAliveChecked(instance) catch return;
    defer if (hold) engine.releasePlatformObject(instance);
    _ = dom.fire_event.dispatchTrusted(instance, event) catch {};
}

/// `list.matches` and `list.media`, the binding's direct members (codegen direct_members.zig): evaluating the list reads the
/// document's media environment and runs nothing.
pub fn direct_matches(state: *const State) error{AskGeneric}!bool {
    return evaluate(state.own._internal orelse return error.AskGeneric);
}

pub fn direct_media(state: *const State) error{AskGeneric}![]const u8 {
    return (state.own._internal orelse return error.AskGeneric).parsed.media;
}

/// Getter for media: the associated media.
pub fn get_media(instance: *runtime.Instance) anyerror!typedefs.CSSOMString {
    const internal = getInternal(instance) orelse return runtime.DOMString.initEmpty();
    // The list outlives the call.
    return runtime.DOMString.initInterned(internal.parsed.media);
}

/// Getter for matches: the associated matches state.
pub fn get_matches(instance: *runtime.Instance) anyerror!bool {
    const internal = getInternal(instance) orelse return false;
    return evaluate(internal);
}

/// addListener(callback): "Add an event listener with this and an event
/// listener whose type is change, and callback is callback."
pub fn call_addListener(instance: *runtime.Instance, callback: ?runtime.BorrowedCallbackInterface) anyerror!void {
    try interfaces.EventTarget.call_addEventListener(instance, runtime.DOMString.initInterned("change"), callback, .notPassed());
}

/// removeListener(callback): "If this's event listener list contains an
/// event listener whose type is change, callback is callback, and capture is
/// false, then remove an event listener with this and that event listener" -
/// removeEventListener with no options, whose capture is false.
pub fn call_removeListener(instance: *runtime.Instance, callback: ?runtime.BorrowedCallbackInterface) anyerror!void {
    try interfaces.EventTarget.call_removeEventListener(instance, runtime.DOMString.initInterned("change"), callback, .notPassed());
}
