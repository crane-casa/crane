//! HTML "not restored reasons" (7.2.8): why a document was not served from
//! the back/forward cache, as a tree that mirrors its frames.
//!
//! A Document's "bfcache blocking details" collect the reasons "make document
//! unsalvageable" records (src/dom/bfcache.zig). When a top-level
//! traversable's document is unloaded, "build not restored reasons for a
//! top-level traversable and its descendants" copies them, frame by frame,
//! into this tree, kept with the active session history entry's document
//! state; the document a later traversal makes for that entry reports it
//! through PerformanceNavigationTiming.notRestoredReasons.
//!
//! Spec: https://html.spec.whatwg.org/multipage/nav-history-apis.html#nrr-struct
//! Spec: https://html.spec.whatwg.org/multipage/browsing-the-web.html#make-document-unsalvageable

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A not restored reason: the spec's list, and the user-agent specific
/// blocking reasons Crane reports. The strings are the spec's - and
/// Chrome's, the shipping implementation: its Intent to Ship (blink-dev,
/// "Back/forward cache NotRestoredReasons API", 2024) aligned Chromium's
/// web-exposed strings with these, lowercase "websocket" included, and
/// WPT's performance-timeline/not-restored-reasons and
/// websockets/back-forward-cache-* expect them.
pub const Reason = enum {
    // The spec's reasons.
    fetch,
    navigation_failure,
    parser_aborted,
    websocket,
    lock,
    masked,
    // User-agent specific blocking reasons.
    broadcastchannel_message,
    navigating,
    outstanding_network_request,
    rtc,
    sharedworker,
    unload_listener,
    webtransport,
    /// Chrome's "weblocks-contention" (back_forward_cache_can_store_document_
    /// result.cc, kWebLocksContention): a cached page's worker held a lock
    /// another environment contended for, and the page was evicted
    /// (web_locks registry, `contend`). HTML's list names no reason for it.
    weblocks_contention,
    // A kept page's service worker client could not stay (GitHub #596, lane
    // nrr2, [ruling nrr2-1]): reasons of HTML's list of user-agent specific
    // blocking reasons (specs/whatwg/html.md, "nrr-details-reason"), as
    // Chrome reports them (back_forward_cache_can_store_document_result.cc
    // NotRestoredReasonToReportString, chromium fe50016aaf48, with
    // BackForwardCacheUpdateNotRestoredReasonsName stable; Chrome 159
    // measured: wpt-results/lanes/nrr2/measurements). The registry decides
    // them at the step that causes them (service_worker registry
    // CachedEviction; a client postMessage: realm.zig `deliver`).
    //
    // HTML's fifth, "serviceworker-added" (the client "started to be
    // controlled ... while the page was in back/forward cache"), is not
    // here: nothing in Crane makes a kept client controlled but claim(),
    // which says "serviceworker-claimed" as Chrome's does. Chrome's own
    // kEnteredBackForwardCacheBeforeServiceWorkerHostAdded is a race of its
    // process model - a navigation's client committed to a frame already in
    // the cache (RenderFrameHostImpl::AddServiceWorkerClient) - and a kept
    // page in Crane commits no navigation, and adoptEnvironment sets no
    // controller. A reason with no producer is not listed.
    /// "serviceworker-claimed": Clients' claim() reached the kept client.
    serviceworker_claimed,
    /// "serviceworker-postmessage": its service worker posted the kept
    /// client a message (Client.postMessage).
    serviceworker_postmessage,
    /// "serviceworker-version-activated": a newer version replaced the kept
    /// client's active service worker.
    serviceworker_version_activated,
    /// "serviceworker-unregistered": the kept client's active service
    /// worker's registration was unregistered, and cleared.
    serviceworker_unregistered,
    // Why a top-level document could never be kept (lane bfh1, GitHub #534;
    // [ruling bfh1-11]): reasons of HTML's own list of user-agent specific
    // blocking reasons (specs/whatwg/html.md, "nrr-details-reason"), as
    // Chrome reports them (content/browser/back_forward_cache/
    // back_forward_cache_can_store_document_result.cc, NotRestoredReason-
    // ToReportString, at 2a51551387: kRelatedActiveContentsExist,
    // kHTTPMethodNotGET, kSchemeNotHTTPOrHTTPS). A traversal that skipped
    // the cache for one of them said nothing before.
    /// "The browsing context group of this Document had more than one
    /// top-level browsing context": an opener, or another top-level page
    /// in its group, could reach it.
    non_trivial_browsing_context_group,
    /// "The Document was created from an HTTP request whose method was not
    /// `GET`."
    request_method_not_get,
    /// "The Document was created from an HTTP response whose `Cache-Control`
    /// header included the "`no-store`" token" (GitHub #1550).
    response_cache_control_no_store,
    /// "The Document was created from a response whose URL's scheme was not
    /// an HTTP(S) scheme."
    response_scheme_not_http_or_https,
    // The user agent's own reasons, which a page is told as "masked", as
    // Chrome masks them (NotRestoredReasonToReportString). The host is told
    // which (CDP Page.backForwardCacheNotUsed; GitHub #449).
    /// The Browser keeps no page: its cache's size is 0, or memory is
    /// critical (kBackForwardCacheDisabled).
    cache_disabled,
    /// The page made room for a newer one (kCacheLimit).
    cache_limit,
    /// The page was kept as long as one is (kTimeout).
    timeout,
    /// Memory pressure took it (kCacheLimitPrunedOnModerateMemoryPressure,
    /// kCacheLimitPrunedOnCriticalMemoryPressure).
    moderate_memory_pressure,
    critical_memory_pressure,
    /// It was to answer an event, IndexedDB's versionchange, or to let go of
    /// a store of IndexedDB's that another page or worker waits for
    /// (kIgnoreEventAndEvict).
    ignored_event,
    /// Its renderer crashed (kRendererProcessCrashed).
    renderer_crashed,

    /// Whether a page is told "masked" and no more.
    pub fn isMasked(self: Reason) bool {
        return switch (self) {
            .masked, .cache_disabled, .cache_limit, .timeout, .moderate_memory_pressure, .critical_memory_pressure, .ignored_event, .renderer_crashed => true,
            else => false,
        };
    }

    /// Whether `reason` is among `reasons`, as a page would tell: one "masked"
    /// is as good as another, and the first says which it was.
    fn isIn(reason: Reason, reasons: []const Reason) bool {
        for (reasons) |other| if (other == reason or (other.isMasked() and reason.isMasked())) return true;
        return false;
    }

    /// The reason's string: "navigation-failure" for .navigation_failure.
    pub fn name(self: Reason) []const u8 {
        return switch (self) {
            .fetch => "fetch",
            .navigation_failure => "navigation-failure",
            .parser_aborted => "parser-aborted",
            .websocket => "websocket",
            .lock => "lock",
            .broadcastchannel_message => "broadcastchannel-message",
            .navigating => "navigating",
            .outstanding_network_request => "outstanding-network-request",
            .rtc => "rtc",
            .sharedworker => "sharedworker",
            .unload_listener => "unload-listener",
            .webtransport => "webtransport",
            .weblocks_contention => "weblocks-contention",
            .serviceworker_claimed => "serviceworker-claimed",
            .serviceworker_postmessage => "serviceworker-postmessage",
            .serviceworker_version_activated => "serviceworker-version-activated",
            .serviceworker_unregistered => "serviceworker-unregistered",
            .non_trivial_browsing_context_group => "non-trivial-browsing-context-group",
            .request_method_not_get => "request-method-not-get",
            .response_cache_control_no_store => "response-cache-control-no-store",
            .response_scheme_not_http_or_https => "response-scheme-not-http-or-https",
            .masked, .cache_disabled, .cache_limit, .timeout, .moderate_memory_pressure, .critical_memory_pressure, .ignored_event, .renderer_crashed => "masked",
        };
    }
};

/// A Document's "bfcache blocking details": a set of not restored reason
/// details - each one a reason - kept in the order they were first
/// recorded.
pub const BlockingDetails = struct {
    /// The order of first recording ("append to a set"): every reason a page
    /// can be told, "masked" once.
    order: [told]Reason = undefined,
    /// A byte: every Document holds this struct inline (document_state), and
    /// a usize here grew it by 8 bytes once the reasons outnumbered 16
    /// (tests/dom/nav2b7_document_state_size_test.zig pins the size).
    len: u8 = 0,

    const told = blk: {
        var count = 1;
        for (std.enums.values(Reason)) |reason| {
            if (!reason.isMasked()) count += 1;
        }
        break :blk count;
    };

    /// "Append details to document's bfcache blocking details": a reason
    /// already in the set is not appended again.
    pub fn append(self: *BlockingDetails, reason: Reason) void {
        if (reason.isIn(self.items())) return;
        self.order[self.len] = reason;
        self.len += 1;
    }

    pub fn items(self: *const BlockingDetails) []const Reason {
        return self.order[0..self.len];
    }
};

/// HTML's "not restored reasons" struct. Every slice is OWNED by the
/// allocator `deinit` is given.
pub const NotRestoredReasons = struct {
    /// The container iframe's src attribute, encoded-parsed-and-serialized
    /// (or its value as is, if that fails); null for a non-iframe container.
    src: ?[]const u8 = null,
    /// The container iframe's id attribute ("" when it has none); null for a
    /// non-iframe container.
    id: ?[]const u8 = null,
    /// The container iframe's name attribute ("" when it has none); null for
    /// a non-iframe container.
    name: ?[]const u8 = null,
    /// The document's URL, serialized.
    url: ?[]const u8 = null,
    /// A clone of the document's bfcache blocking details.
    reasons: ?[]const Reason = null,
    /// One per document-tree child navigable, in their order.
    children: ?[]NotRestoredReasons = null,
    /// The document is cross-origin to the page's: HTML has its URL, reasons
    /// and children null, and the page is told so (`told`). They are kept for
    /// the host (CDP Page.backForwardCacheNotUsed, whose tree Chrome gives
    /// whole).
    hidden: bool = false,

    /// What the page may read of `url`, `reasons` and `children`.
    pub const Told = struct {
        url: ?[]const u8 = null,
        reasons: ?[]const Reason = null,
        children: ?[]NotRestoredReasons = null,
    };

    pub fn told(self: *const NotRestoredReasons) Told {
        if (self.hidden) return .{};
        return .{ .url = self.url, .reasons = self.reasons, .children = self.children };
    }

    pub fn deinit(self: *NotRestoredReasons, allocator: Allocator) void {
        inline for (.{ "src", "id", "name", "url" }) |field| {
            if (@field(self, field)) |value| allocator.free(value);
        }
        if (self.reasons) |reasons| allocator.free(reasons);
        if (self.children) |children| {
            for (children) |*child| child.deinit(allocator);
            allocator.free(children);
        }
        self.* = .{};
    }

    /// A deep copy, OWNED by `allocator`.
    pub fn clone(self: *const NotRestoredReasons, allocator: Allocator) Allocator.Error!NotRestoredReasons {
        var copy: NotRestoredReasons = .{ .hidden = self.hidden };
        errdefer copy.deinit(allocator);
        inline for (.{ "src", "id", "name", "url" }) |field| {
            if (@field(self, field)) |value| @field(copy, field) = try allocator.dupe(u8, value);
        }
        if (self.reasons) |reasons| copy.reasons = try allocator.dupe(Reason, reasons);
        if (self.children) |children| {
            const made = try allocator.alloc(NotRestoredReasons, children.len);
            for (made) |*child| child.* = .{};
            copy.children = made;
            for (children, made) |*from, *to| to.* = try from.clone(allocator);
        }
        return copy;
    }

    /// Whether this document's own reasons are not empty (the "masked" test
    /// of "build not restored reasons for a top-level traversable" step 5.2).
    pub fn hasReasons(self: *const NotRestoredReasons) bool {
        const reasons = self.reasons orelse return false;
        return reasons.len > 0;
    }

    /// The node at `index` in a preorder walk of the tree - the root is 0,
    /// then each child with its own descendants, in order: a document's node
    /// as dom.bfcache.Builder numbers it (`Builder.nodeOf`) - and whether the
    /// page is told of it: it is not hidden, nor in a hidden one. Null past
    /// the last node.
    pub fn nodeAt(self: *NotRestoredReasons, index: u32) ?struct { node: *NotRestoredReasons, told: bool } {
        var remaining = index;
        var is_told = true;
        const node = self.walkTo(&remaining, &is_told) orelse return null;
        return .{ .node = node, .told = is_told };
    }

    fn walkTo(self: *NotRestoredReasons, remaining: *u32, is_told: *bool) ?*NotRestoredReasons {
        const outside = is_told.*;
        if (self.hidden) is_told.* = false;
        if (remaining.* == 0) return self;
        remaining.* -= 1;
        if (self.children) |children| for (children) |*child| {
            if (child.walkTo(remaining, is_told)) |found| return found;
        };
        is_told.* = outside;
        return null;
    }

    /// Whether a document that the page is not told of, in a frame of this
    /// one's, has reasons: what a `.masked` of this node stands for then.
    pub fn hidesReasons(self: *const NotRestoredReasons) bool {
        const children = self.children orelse return false;
        for (children) |*child| {
            if (child.hidden and child.hasReasons()) return true;
            if (child.hidesReasons()) return true;
        }
        return false;
    }

    /// `reason` added to this node's reasons, unless it is there already
    /// (its reasons are a clone of a document's bfcache blocking details, a
    /// set: "append to a set"). A node with none (null) gets a list of one.
    pub fn appendReason(self: *NotRestoredReasons, allocator: Allocator, reason: Reason) Allocator.Error!void {
        const reasons = self.reasons orelse &.{};
        if (reason.isIn(reasons)) return;
        const grown = try allocator.alloc(Reason, reasons.len + 1);
        @memcpy(grown[0..reasons.len], reasons);
        grown[reasons.len] = reason;
        if (self.reasons) |old| allocator.free(old);
        self.reasons = grown;
    }

    /// A kept document of this tree's page was evicted from the back/forward
    /// cache for `reason` (GitHub #592; HTML "destroy a document and its
    /// descendants" step 1 - see JointHistory.addNotRestoredReason): the
    /// reason goes on the node of the document it concerns, `node` (its
    /// `nodeAt` index), as Chrome reports an eviction on the frame it
    /// evicted (NotRestoredReasonBuilder::PopulateReasons with its
    /// EvictionInfo); when the page is not told of that document - it is
    /// cross-origin to the page's, or inside a cross-origin frame, or `node`
    /// is null - the root says "masked" too, as "build not restored reasons
    /// for a top-level traversable" steps 5-6 mask a cross-origin
    /// descendant's reasons (Chrome's HasUnexposedCrossOriginBlockingIframe):
    /// a page never learns what a cross-origin frame did while it was cached.
    pub fn recordEviction(self: *NotRestoredReasons, allocator: Allocator, node: ?u32, reason: Reason) Allocator.Error!void {
        if (node) |index| if (self.nodeAt(index)) |target| {
            try target.node.appendReason(allocator, reason);
            if (target.told) return;
        };
        return self.appendReason(allocator, .masked);
    }

    /// "Build not restored reasons for a top-level traversable" steps
    /// 5.3-5.5 for a cross-origin descendant: its URL, reasons and children
    /// are not exposed (src, id and name, its container's, stay).
    pub fn mask(self: *NotRestoredReasons) void {
        self.hidden = true;
    }
};

const testing = std.testing;

test "every reason's string is the spec's" {
    try testing.expectEqualStrings("navigation-failure", Reason.navigation_failure.name());
    try testing.expectEqualStrings("parser-aborted", Reason.parser_aborted.name());
    try testing.expectEqualStrings("websocket", Reason.websocket.name());
    try testing.expectEqualStrings("unload-listener", Reason.unload_listener.name());
    try testing.expectEqualStrings("broadcastchannel-message", Reason.broadcastchannel_message.name());
    try testing.expectEqualStrings("serviceworker-claimed", Reason.serviceworker_claimed.name());
    try testing.expectEqualStrings("serviceworker-postmessage", Reason.serviceworker_postmessage.name());
    try testing.expectEqualStrings("serviceworker-version-activated", Reason.serviceworker_version_activated.name());
    try testing.expectEqualStrings("serviceworker-unregistered", Reason.serviceworker_unregistered.name());
}

test "a document has one masked reason at most, the first, and the host knows which" {
    var details: BlockingDetails = .{};
    details.append(.lock);
    details.append(.cache_limit);
    details.append(.masked);
    details.append(.timeout);
    details.append(.lock);
    try testing.expectEqualSlices(Reason, &.{ .lock, .cache_limit }, details.items());
    try testing.expectEqualStrings("masked", details.items()[1].name());
    // Every reason a page can be told has room.
    for (std.enums.values(Reason)) |reason| details.append(reason);
    try testing.expectEqual(details.order.len, details.items().len);
}

test "a clone owns its copy, and masking keeps a descendant's URL, reasons and children from the page" {
    const allocator = testing.allocator;
    var leaf: NotRestoredReasons = .{ .url = try allocator.dupe(u8, "http://b.test/"), .reasons = try allocator.dupe(Reason, &.{.lock}) };
    var children = try allocator.alloc(NotRestoredReasons, 1);
    children[0] = leaf;
    leaf = .{};
    var root: NotRestoredReasons = .{
        .url = try allocator.dupe(u8, "http://a.test/"),
        .reasons = try allocator.dupe(Reason, &.{}),
        .children = children,
    };
    defer root.deinit(allocator);
    var copy = try root.clone(allocator);
    defer copy.deinit(allocator);
    try testing.expectEqualStrings("http://b.test/", copy.children.?[0].url.?);
    try testing.expect(copy.children.?[0].hasReasons());
    try testing.expect(!copy.hasReasons());
    try testing.expect(!copy.hidesReasons());
    copy.children.?[0].mask();
    try testing.expectEqual(NotRestoredReasons.Told{}, copy.children.?[0].told());
    // The original is untouched; the host reads the masked one's.
    try testing.expectEqualStrings("http://b.test/", root.children.?[0].told().url.?);
    try testing.expect(copy.hidesReasons() and !root.hidesReasons());
    try testing.expectEqualStrings("http://b.test/", copy.children.?[0].url.?);
}

test "nodeAt numbers the nodes in preorder, and knows which of them the page is told of" {
    const allocator = testing.allocator;
    // root(0) -> [same(1) -> [grandchild(2)], masked(3) -> [in it(4)], last(5)]
    const grandchildren = try allocator.alloc(NotRestoredReasons, 1);
    grandchildren[0] = .{ .reasons = try allocator.dupe(Reason, &.{}) };
    const within = try allocator.alloc(NotRestoredReasons, 1);
    within[0] = .{};
    const children = try allocator.alloc(NotRestoredReasons, 3);
    children[0] = .{ .url = try allocator.dupe(u8, "http://a.test/same"), .reasons = try allocator.dupe(Reason, &.{}), .children = grandchildren };
    children[1] = .{ .name = try allocator.dupe(u8, "other"), .children = within, .hidden = true };
    children[2] = .{ .url = try allocator.dupe(u8, "http://a.test/last"), .reasons = try allocator.dupe(Reason, &.{}), .children = try allocator.alloc(NotRestoredReasons, 0) };
    var root: NotRestoredReasons = .{ .url = try allocator.dupe(u8, "http://a.test/"), .reasons = try allocator.dupe(Reason, &.{}), .children = children };
    defer root.deinit(allocator);
    const expected = [_]struct { *NotRestoredReasons, bool }{
        .{ &root, true },
        .{ &root.children.?[0], true },
        .{ &root.children.?[0].children.?[0], true },
        .{ &root.children.?[1], false },
        .{ &root.children.?[1].children.?[0], false },
        .{ &root.children.?[2], true },
    };
    for (expected, 0..) |want, i| {
        const found = root.nodeAt(@intCast(i)).?;
        try testing.expectEqual(want[0], found.node);
        try testing.expectEqual(want[1], found.told);
    }
    try testing.expect(root.nodeAt(expected.len) == null);
}

test "an eviction's reason goes on its document's node, or masked on the root for a hidden one, each once" {
    const allocator = testing.allocator;
    const children = try allocator.alloc(NotRestoredReasons, 2);
    children[0] = .{ .url = try allocator.dupe(u8, "http://a.test/same"), .reasons = try allocator.dupe(Reason, &.{}), .children = try allocator.alloc(NotRestoredReasons, 0) };
    // A masked (cross-origin) frame.
    children[1] = .{ .name = try allocator.dupe(u8, "other"), .hidden = true };
    var root: NotRestoredReasons = .{ .url = try allocator.dupe(u8, "http://a.test/"), .reasons = try allocator.dupe(Reason, &.{}), .children = children };
    defer root.deinit(allocator);

    try root.recordEviction(allocator, 1, .broadcastchannel_message);
    try testing.expectEqualSlices(Reason, &.{.broadcastchannel_message}, root.children.?[0].reasons.?);
    try testing.expectEqual(@as(usize, 0), root.reasons.?.len);
    // A document nobody can name (null), a masked node, or a node past the
    // end: the root says masked - once - and the host is told of the frame's.
    try root.recordEviction(allocator, null, .broadcastchannel_message);
    try root.recordEviction(allocator, 2, .weblocks_contention);
    try root.recordEviction(allocator, 9, .lock);
    try testing.expectEqualSlices(Reason, &.{.masked}, root.reasons.?);
    try testing.expect(root.children.?[1].told().reasons == null);
    try testing.expectEqualSlices(Reason, &.{.weblocks_contention}, root.children.?[1].reasons.?);
    // The page's own document.
    try root.recordEviction(allocator, 0, .weblocks_contention);
    try testing.expectEqualSlices(Reason, &.{ .masked, .weblocks_contention }, root.reasons.?);
}

test "a clone that runs out of memory frees what it made" {
    const allocator = testing.allocator;
    var root: NotRestoredReasons = .{ .url = try allocator.dupe(u8, "http://a.test/"), .reasons = try allocator.dupe(Reason, &.{ .fetch, .masked }) };
    defer root.deinit(allocator);
    var index: usize = 0;
    while (index < 3) : (index += 1) {
        var failing = testing.FailingAllocator.init(allocator, .{ .fail_index = index });
        if (root.clone(failing.allocator())) |made| {
            var copy = made;
            copy.deinit(failing.allocator());
        } else |err| try testing.expectEqual(error.OutOfMemory, err);
    }
}
