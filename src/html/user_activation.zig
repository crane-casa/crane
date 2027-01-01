//! HTML 6.4 "Tracking user activation": the activation notification an
//! activation-triggering input event makes, activation consumption, and the
//! sticky, transient and history-action activation states.
//!
//! The timestamps are each Window's own state, reached through the hook
//! Window installs (dom.user_activation_state); the navigables a document's
//! activation reaches are the browsing contexts html_core keeps. Nothing
//! here holds state.
//!
//! Spec: https://html.spec.whatwg.org/multipage/interaction.html#tracking-user-activation

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html_core = @import("html_core");

const engine = @import("engine");
const close_watchers = @import("close_watchers.zig");

const Instance = runtime.Instance;
const BrowsingContext = html_core.window.BrowsingContext;
const state = dom.user_activation_state;

/// HTML "transient activation duration": how long an activation is available
/// to transient activation-gated APIs. Five seconds, as in Blink and Gecko
/// (the spec asks for "at most a few seconds").
pub const transient_activation_duration_ms: f64 = 5000;

/// `window`'s browsing context, when it is some live context's active window.
fn browsingContextOf(window: *Instance) ?*BrowsingContext {
    return dom.browser_state.browsingContextOf(window);
}

fn activeWindowOf(context: *BrowsingContext) ?*Instance {
    const window = context.getActiveWindow() orelse return null;
    return @ptrCast(@alignCast(window));
}

/// HTML 6.4.2 "activation notification", run before an activation-triggering
/// input event is dispatched in `document`.
pub fn notifyActivation(document: *Instance) void {
    // Step 1: "Assert: document is fully active." A document with no window
    // or browsing context is not, and nothing is activated.
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
    // "The current high resolution time", read once: every window here is
    // of document's Browser, whose clock the timestamps are on
    // (dom.user_activation_state.currentTime).
    const now = state.currentTime(window);
    // Step 2: "Let windows be « document's relevant global object »." Step 5
    // is run for each window as it is found: it runs no script and ends no
    // navigable, so there is no list of them that would have to have room.
    activate(window, now);
    if (browsingContextOf(window)) |context| {
        // Step 3: "Extend windows with the active window of each of
        // document's ancestor navigables."
        var ancestor = context.parent;
        while (ancestor) |parent| : (ancestor = parent.parent) {
            if (activeWindowOf(parent)) |w| activate(w, now);
        }
        // Step 4: "Extend windows with the active window of each of
        // document's descendant navigables, filtered to include only those
        // navigables whose active document's origin is same origin with
        // document's origin."
        // The Browser's allocator, read once: the walk below can end
        // navigables, and the list outlives none of them.
        const allocator = context.allocator;
        var descendants: std.ArrayListUnmanaged(*BrowsingContext) = .empty;
        defer descendants.deinit(allocator);
        context.collectDescendants(allocator, &descendants) catch {};
        for (descendants.items) |descendant| {
            if (descendant == context or descendant.orphaned) continue;
            if (!activeDocumentSameOrigin(descendant, document)) continue;
            if (activeWindowOf(descendant)) |w| activate(w, now);
        }
    }
}

/// Step 5: "For each window in windows:"
fn activate(window: *Instance, now: f64) void {
    // 5.1. "Set window's last activation timestamp to the current high
    // resolution time."
    var timestamps = state.get(window);
    timestamps.last_activation = now;
    state.set(window, timestamps);
    // 5.2. "Notify the close watcher manager about user activation given
    // window."
    close_watchers.notifyUserActivation(window);
}

/// Step 4's filter: whether `descendant`'s active document's origin is same
/// origin with `document`'s - the documents' own origin records
/// (dom.origin_record "same origin"). The browsing context's `origin` field
/// is not that: a frame navigated to about:blank after its initial document
/// (iframe.src = "about:blank", which inherits the initiator's origin) kept
/// an origin there that no longer matched, and a click in the parent did not
/// activate the frame (fullscreen/api/element-ready-allowed.html: Chrome 157
/// and Safari 27.2 pass).
fn activeDocumentSameOrigin(descendant: *BrowsingContext, document: *Instance) bool {
    const window = activeWindowOf(descendant) orelse return false;
    const other = (interfaces.Window.get_document(window) catch null) orelse return false;
    const a = (dom.document_origin.shareable(document) catch null) orelse return false;
    const b = (dom.document_origin.shareable(other) catch null) orelse return false;
    return dom.origin_record.sameOrigin(
        .{ .serialized = a.serialized orelse "null", .record = a },
        .{ .serialized = b.serialized orelse "null", .record = b },
    );
}

/// HTML 6.4.1 "sticky activation": the current time is at or after the last
/// activation timestamp (which positive infinity never is).
pub fn hasStickyActivation(window: *Instance) bool {
    return isSticky(state.get(window), state.currentTime(window));
}

/// HTML 6.4.1 "transient activation": the current time is at or after the
/// last activation timestamp and before it plus the transient activation
/// duration.
pub fn hasTransientActivation(window: *Instance) bool {
    return isTransient(state.get(window), state.currentTime(window));
}

/// When the user last acted on `window`'s page, by an activation that is a
/// transient one still: on dom.user_activation_state.currentTime's clock.
pub fn transientActivationTime(window: *Instance) ?f64 {
    const timestamps = state.get(window);
    return if (isTransient(timestamps, state.currentTime(window))) timestamps.last_activation else null;
}

/// A Window handling user input (GitHub #560, [ruling net10-3]): from
/// `beginHandlingUserInput` to `end`, around the dispatch of a trusted
/// user-input event and its default action (src/html/user_input.zig), its
/// requests take the urgent connection class (dom.global_settings.
/// requestClient -> fetch's InternalRequest.urgent_start). The listeners'
/// microtasks run inside the dispatch and so inside the span; a timer, a
/// later task, never does. Gecko's AutoHandlingUserInputStatePusher
/// (dom/base/UserActivation.cpp, FIREFOX_161_0_1_RELEASE): the input event
/// depth its FetchDriver, XMLHttpRequestMainThread and HTMLImageElement read
/// through IsHandlingUserInput to mark a channel UrgentStart.
pub const HandlingUserInput = struct {
    /// The Window raised, while it is the object it was: a listener may
    /// end it (navigate its document, close its tab) before the dispatch
    /// returns.
    window: ?dom.same_object.Link = null,

    /// The span ends: the Window's depth goes back down.
    pub fn end(self: HandlingUserInput) void {
        const link = self.window orelse return;
        if (!link.isLive()) return;
        state.lowerInputDepth(link.instance);
    }
};

/// `document`'s Window begins handling a trusted user-input event dispatched
/// in it. Nothing - an empty span - for no document, or one with no Window.
pub fn beginHandlingUserInput(document: ?*Instance) HandlingUserInput {
    const d = document orelse return .{};
    const window = (interfaces.Document.get_defaultView(d) catch null) orelse return .{};
    state.raiseInputDepth(window);
    return .{ .window = dom.same_object.Link.to(window) };
}

/// The Window of `realm`: the active window of the browsing context whose
/// window lives in it. Null for a realm whose global object is not a Window
/// - a worker's, a worklet's, a ShadowRealm's - asked of the realm itself
/// first: the browsing contexts are the window agent's, read on its thread
/// alone, and a worker's realm is on the worker's (lane crash1: a worker's
/// end walked them as the window agent removed frames, and crashed). A realm
/// with no global yet (an engine-less test's) is looked for on the list.
pub fn windowOfRealm(realm: runtime.Context) ?*Instance {
    if (realm.isWorker() or realm.isWorklet()) return null;
    if (realm.getRealm()) |record| if (record.global_object) |object| {
        const global: *Instance = @ptrCast(@alignCast(object));
        if (global.stateAs(interfaces.Window.State) == null) return null;
    };
    const navigables = dom.browser_state.navigablesOf(realm) orelse return null;
    for (navigables.contexts()) |context| {
        if (context.orphaned) continue;
        const window = activeWindowOf(context) orelse continue;
        if (window.ctx == realm) return window;
    }
    return null;
}

/// HTML "user navigation involvement" for an Event `event`: "activation"
/// when its isTrusted attribute was initialized to true, otherwise "none".
pub fn userNavigationInvolvement(event: *Instance) dom.navigation_api.UserInvolvement {
    const trusted = interfaces.Event.get_isTrusted(event) catch false;
    return if (trusted) .activation else .none;
}

/// Whether the incumbent global object has transient activation: HTML
/// "Location-object navigate" step 3 asks it of the script that navigates.
/// No incumbent realm (a navigation engine code starts) is no activation.
pub fn incumbentHasTransientActivation() bool {
    const realm = engine.incumbentRealm() orelse return false;
    const window = windowOfRealm(realm) orelse return false;
    return hasTransientActivation(window);
}

/// HTML 6.4.1 "history-action activation": the last history-action
/// activation timestamp differs from the last activation timestamp.
pub fn hasHistoryActionActivation(window: *Instance) bool {
    const timestamps = state.get(window);
    return timestamps.last_history_action_activation != timestamps.last_activation;
}

/// Whether a navigation of `target` (a navigable's html_core browsing
/// context) to `url` that `source_document` started is refused: a frame
/// navigating its top-level traversable away while it is cross-origin with
/// it and has no user activation. HTML has no such step - its navigate only
/// checks the sandboxing flags - so this is a deviation, stated (golden rule
/// 2): Firefox and Safari ship it, Chrome stable does not, so it is a 2-of-3
/// majority. wpt.fyi (run cc74d2669f): navigating-across-documents/
/// cross-origin-top-navigation-without-user-activation.window.html and its
/// -nested variant pass in Firefox 157 and Safari 27 and fail in Chrome 154.
/// Gecko: BrowsingContext::CheckFramebusting, with
/// BrowsingContext::ComputeIsFramebustingAllowed (docshell/base/
/// BrowsingContext.cpp), called from LoadURI and nsDocShell::InternalLoad for
/// every load. WebKit: Document::isNavigationBlockedByThirdPartyIFrameRedirectBlocking,
/// called from Document::canNavigate (dom/Document.cpp), whose
/// CanNavigateState::Unable the Location setter throws as a SecurityError
/// (Location::setLocation).
///
/// It applies only when the target is a top-level traversable (Gecko IsTop();
/// WebKit requester.topFrameID == targetFrame.frameID()) other than the
/// source's own navigable, and only to the top of the source's own page
/// (Gecko allows a source in another browser - a popup navigating its opener
/// - and WebKit checks only the requester's own top). Each exception, and who
/// allows it:
/// - No source document - a navigation the engine or the embedder starts,
///   not a page: allowed by all three (Gecko: a null SourceBrowsingContext).
///   Traversals, reloads and a container navigating its own child never get
///   here (the caller does not ask, or the target is not top-level).
/// - The source's window has transient activation: allowed by all three
///   (Gecko: nsDocShellLoadState::HasValidUserGestureActivation; WebKit:
///   hasHadUserInteraction).
/// - The source's window has sticky activation only (the transient window
///   has passed or was consumed): allowed by WebKit (hasHadUserInteraction is
///   "has the user ever interacted") and by Chrome; Gecko refuses - 2 of 3
///   allow.
/// - The source's navigable is same origin-domain with the top-level
///   traversable: allowed by WebKit (canAccessAncestor, which asks
///   SecurityOrigin::isSameOriginDomain of the requester and each inclusive
///   ancestor of the target, so a document.domain both set counts) and by
///   Chrome (which has no such check); Gecko's SameOriginWithTop compares
///   the principals with Equals, which ignores document.domain, and refuses
///   one only same origin-domain - 2 of 3 allow it. Same origin allows it in
///   all three. crane/xo-javascript-domain.sub.html: Chrome 157 and Safari
///   (WebKit 22625) run a javascript: URL a same-domain subdomain sends to
///   top, Firefox 161 does not (lane conf1 probe, 2026-12-11). WebKit
///   Source/WebCore/dom/Document.cpp at 3d20da2afd86
///   (isNavigationBlockedByThirdPartyIFrameRedirectBlocking,
///   canAccessAncestor); Gecko docshell/base/BrowsingContext.cpp at
///   98c13f22ed4f (SameOriginWithTop, ComputeIsFramebustingAllowed).
///   Ruling conf1-1 (2026-12-11).
/// - The source's navigable is sandboxed with allow-top-navigation and its
///   parent is allowed by these rules: allowed by Gecko
///   (ComputeIsFramebustingAllowed recurses to the parent), WebKit (an
///   attribute sandbox whose parent is same origin with top) and Chrome.
/// - The destination is same site with the top-level traversable's origin
///   (same scheme, and same host or registrable domain): allowed by WebKit
///   (the last step of its check) and Chrome; Gecko refuses - 2 of 3 allow.
/// Not taken: Gecko's per-site popup permission (no permission store), and
/// WebKit's "untrusted first-party iframe" (one that loaded both a
/// third-party script and a third-party frame), which neither Gecko nor
/// Chrome blocks.
pub fn topNavigationBlocked(source_document: ?*Instance, target: *BrowsingContext, url: []const u8) bool {
    if (target.parent != null) return false;
    const source = source_document orelse return false;
    const source_window = (interfaces.Document.get_defaultView(source) catch null) orelse return false;
    const source_context = browsingContextOf(source_window) orelse return false;
    if (source_context == target) return false;
    if (source_context.getTop() != target) return false;
    // Transient or sticky activation.
    if (hasStickyActivation(source_window)) return false;
    if (framebustingAllowed(source_context, target)) return false;
    if (sameSiteWithTop(target, url)) return false;
    return true;
}

/// HTML "navigate" step 6.2: whether `source_document` - the navigation's
/// sourceDocument - is NOT allowed to navigate `target`: by sandboxing, given
/// the source snapshot params taken now (the document's active sandboxing
/// flag set, and whether its window has transient activation), or because
/// `target` is another's (`isOthersNavigable`). No source, or
/// one without a navigable, may navigate anything.
/// Spec: https://html.spec.whatwg.org/multipage/browsing-the-web.html#allowed-to-navigate
pub fn navigationDisallowed(source_document: ?*Instance, target: *BrowsingContext) bool {
    const source = source_document orelse return false;
    if (isOthersNavigable(source, target)) return true;
    const flags = dom.document_scripts.activeSandboxingFlags(source);
    // A document with no sandbox may navigate what is left: every step returns true for an empty set.
    if (flags.isEmpty()) return false;
    const window = (interfaces.Document.get_defaultView(source) catch null) orelse return false;
    const source_context = browsingContextOf(window) orelse return false;
    return !html_core.navigation.sandbox_navigation.allowedBySandboxingToNavigate(source_context, target, .{
        .sandboxing_flags = flags,
        .has_transient_activation = hasTransientActivation(window),
    });
}

/// Whether `target` is another's, which `source` may not navigate. Its own are: its navigable and what is under it; what is of its origin, or under a
/// document of its origin; a popup whose opener is its own ("familiar with", HTML 7.3.1); and its opener, whose origin does not count (Chrome 159 and
/// Safari 27.3; Firefox 161 refuses that one). The page that `source` is a frame of is `topNavigationBlocked`'s. (docs/deviations.md; GitHub #2527)
pub fn isOthersNavigable(source: *Instance, target: *BrowsingContext) bool {
    const window = (interfaces.Document.get_defaultView(source) catch null) orelse return false;
    const own = browsingContextOf(window) orelse return false;
    if (own.getTop() == target or openerOf(own) == target) return false;
    // (One made without an opener is nobody's by that, and its first page is asked for by who made it: nobody else knows it.)
    if (target.parent == null and openerOf(target) == null and showsNothingYet(target)) return false;
    const navigables = own.navigables orelse return false;
    // (Openers can go in a circle: no more steps than there are contexts.)
    var asked = target;
    for (navigables.contexts()) |_| {
        var around = asked;
        while (true) {
            if (around == own) return false;
            if (activeWindowOf(around)) |shown| if (dom.global_settings.sameOriginDomain(window, shown)) return false;
            around = around.parent orelse break;
        }
        if (asked.parent != null) break;
        asked = openerOf(asked) orelse break;
    }
    return true;
}

/// Whether `context` has shown no page but its initial about:blank.
fn showsNothingYet(context: *BrowsingContext) bool {
    const window = activeWindowOf(context) orelse return true;
    const document = interfaces.Window.get_document(window) catch return false;
    return dom.document_lifecycle.isInitialAboutBlank(document);
}

/// (A context that ends is taken out of `opener` wherever it stands.)
fn openerOf(context: *const BrowsingContext) ?*BrowsingContext {
    return if (context.disowned) null else context.opener;
}

/// Whether `context`, a frame of `top` that its user has not touched, may navigate `top` for who shows it: it is of `top`'s own origin, or the document
/// around it has given it leave and may do so itself. `top` may navigate itself. (html/semantics/embedded-content/the-iframe-element/
/// sandbox-top-navigation-*.tentative.sub.window.js has each case, and crane/nf-top-navigation.sub.html those that are refused.)
fn framebustingAllowed(context: *BrowsingContext, top: *BrowsingContext) bool {
    var frame = context;
    // Up to the first of them that is of `top`'s origin, as long as each on the way was given leave.
    while (frame != top) : (frame = frame.parent orelse return false) {
        if (sameOriginDomainWith(frame, top)) return true;
        if (!hasLeaveToNavigateTop(frame, top)) return false;
    }
    return true;
}

/// Whether the document around `context` lets it navigate `top` unasked: by `allow-top-navigation` in its iframe's `sandbox` (HTML 7.1.5, "sandboxed top-level
/// navigation without user activation"), or, with no `sandbox` there, by the leave that this document has itself, as a frame inherits its flags. What a
/// document's own Content-Security-Policy says counts for nothing: it would give itself leave.
fn hasLeaveToNavigateTop(context: *BrowsingContext, top: *BrowsingContext) bool {
    var frame = context;
    while (frame != top) : (frame = frame.parent orelse return false) {
        const container: *Instance = @ptrCast(@alignCast(frame.container orelse return false));
        const data = dom.element_data.of(container) orelse return false;
        const sandbox = data.findValue(null, "sandbox") orelse continue;
        return !dom.sandboxing.parseSandboxingDirective(sandbox).top_level_navigation_without_user_activation;
    }
    return false;
}

/// Whether the active windows of `a` and `b` are same origin-domain (HTML
/// 7.1.1.2: their settings objects' origins, whose domains document.domain
/// sets; an opaque origin is the same as none other).
fn sameOriginDomainWith(a: *BrowsingContext, b: *BrowsingContext) bool {
    const window_a = activeWindowOf(a) orelse return false;
    const window_b = activeWindowOf(b) orelse return false;
    return dom.global_settings.sameOriginDomain(window_a, window_b);
}

/// The serialized origin of `context`'s active window, owned by `allocator`.
fn windowOriginOf(context: *BrowsingContext, allocator: std.mem.Allocator) ?[]u8 {
    const window = activeWindowOf(context) orelse return null;
    const origin = interfaces.Window.get_origin(window) catch return null;
    defer window.ctx.allocator.free(origin);
    return allocator.dupe(u8, origin) catch null;
}

/// WebKit's last step: `url` has the scheme of `top`'s origin, and the same
/// host or registrable domain.
fn sameSiteWithTop(top: *BrowsingContext, url: []const u8) bool {
    const allocator = top.allocator;
    const url_mod = @import("url");
    const parse = url_mod.parser.basic_url_parser.parse;
    const origin = windowOriginOf(top, allocator) orelse return false;
    defer allocator.free(origin);
    var top_record = parse(allocator, origin, null) catch return false;
    defer top_record.deinit();
    var destination = parse(allocator, url, null) catch return false;
    defer destination.deinit();
    if (!std.mem.eql(u8, top_record.scheme(), destination.scheme())) return false;
    const top_host = top_record.host orelse return false;
    const destination_host = destination.host orelse return false;
    if (hostsEqual(top_host, destination_host)) return true;
    const top_site = (url_mod.public_suffix.getRegistrableDomain(allocator, top_host) catch return false) orelse return false;
    defer allocator.free(top_site);
    const destination_site = (url_mod.public_suffix.getRegistrableDomain(allocator, destination_host) catch return false) orelse return false;
    defer allocator.free(destination_site);
    return std.ascii.eqlIgnoreCase(top_site, destination_site);
}

fn hostsEqual(a: anytype, b: @TypeOf(a)) bool {
    return switch (a) {
        .domain => |d| b == .domain and std.mem.eql(u8, d, b.domain),
        .opaque_host => |o| b == .opaque_host and std.mem.eql(u8, o, b.opaque_host),
        .ipv4 => |v| b == .ipv4 and v == b.ipv4,
        .ipv6 => |v| b == .ipv6 and std.mem.eql(u16, &v, &b.ipv6),
        .empty => b == .empty,
    };
}

fn isSticky(timestamps: state.Timestamps, now: f64) bool {
    return now >= timestamps.last_activation;
}

fn isTransient(timestamps: state.Timestamps, now: f64) bool {
    return now >= timestamps.last_activation and now < timestamps.last_activation + transient_activation_duration_ms;
}

/// `then` for the active window of each inclusive descendant navigable of the
/// top-level traversable of `window`'s navigable: steps 1-4 of both
/// consumption algorithms, and step 5 as each is found (`notifyActivation`).
fn forWindowsOfTop(window: *Instance, comptime then: fn (window: *Instance) void) void {
    // Step 1: "If W's navigable is null, then return."
    const context = browsingContextOf(window) orelse return;
    // Step 2: "Let top be W's navigable's top-level traversable."
    const top = context.getTop();
    // Step 3: "Let navigables be the inclusive descendant navigables of
    // top's active document." Step 4: their active windows.
    // The Browser's allocator, read once: the walk below can end
    // navigables, and the list outlives none of them.
    const allocator = top.allocator;
    var navigables: std.ArrayListUnmanaged(*BrowsingContext) = .empty;
    defer navigables.deinit(allocator);
    top.collectDescendants(allocator, &navigables) catch {};
    for (navigables.items) |navigable| {
        if (navigable.orphaned) continue;
        if (activeWindowOf(navigable)) |w| then(w);
    }
}

/// HTML 6.4.2 "consume user activation" given `window`.
pub fn consume(window: *Instance) void {
    forWindowsOfTop(window, struct {
        // Step 5: "For each window in windows, if window's last activation
        // timestamp is not positive infinity, then set window's last activation
        // timestamp to negative infinity."
        fn then(w: *Instance) void {
            var timestamps = state.get(w);
            if (std.math.isPositiveInf(timestamps.last_activation)) return;
            timestamps.last_activation = -std.math.inf(f64);
            state.set(w, timestamps);
        }
    }.then);
}

/// HTML 6.4.2 "consume history-action user activation" given `window`.
pub fn consumeHistoryAction(window: *Instance) void {
    forWindowsOfTop(window, struct {
        // Step 5: "For each window in windows, set window's last history-action
        // activation timestamp to window's last activation timestamp."
        fn then(w: *Instance) void {
            var timestamps = state.get(w);
            timestamps.last_history_action_activation = timestamps.last_activation;
            state.set(w, timestamps);
        }
    }.then);
}

test "sticky and transient activation from the timestamps" {
    const never: state.Timestamps = .{};
    try std.testing.expect(!isSticky(never, 1000));
    try std.testing.expect(!isTransient(never, 1000));
    const activated: state.Timestamps = .{ .last_activation = 1000 };
    try std.testing.expect(isSticky(activated, 1000));
    try std.testing.expect(isTransient(activated, 1000));
    try std.testing.expect(isTransient(activated, 1000 + transient_activation_duration_ms - 1));
    try std.testing.expect(!isTransient(activated, 1000 + transient_activation_duration_ms));
    try std.testing.expect(isSticky(activated, 1000 + transient_activation_duration_ms));
    try std.testing.expect(!isSticky(activated, 999));
    // Consumed: negative infinity keeps sticky activation, ends transient.
    const consumed: state.Timestamps = .{ .last_activation = -std.math.inf(f64) };
    try std.testing.expect(isSticky(consumed, 1000));
    try std.testing.expect(!isTransient(consumed, 1000));
}
