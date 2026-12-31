//! What the page-side domains read of a Browser's navigables: frames by
//! navigable id, their documents' loader ids, and a frame's description
//! (Page.Frame) - on the Browser's thread (lane cdph, P4; design 1.2, 3.3).
//!
//! Chrome's facts the runners lean on (design 1.2): a page target's id is
//! its main frame's id (ids.zig); a document's loaderId IS the id of the
//! navigation that made it, which is also its navigation request's
//! requestId - so every Page event and every Network event of a document
//! names it the same way. Crane's navigation observer gives each
//! cross-document navigation an id (html.navigation.observer: navigate step
//! 7's navigation ID); `loaderToken` makes CDP's 32-hex-digit loaderId from
//! it, and lane cdpt's Network domain names the navigation request by the
//! same function. A document no navigation made - an initial about:blank,
//! one committed before any session listened - is given an id of its own
//! the first time a session asks (Chrome reports a loaderId for a new tab's
//! about:blank too).
//!
//! The records are a supplement of the Browser's scope (docs/instances.md
//! rule 2): per Browser, freed with it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const html = @import("html");
const dom = @import("dom");
const interfaces = @import("interfaces");
const ids = @import("ids.zig");
const protocol = @import("protocol/root.zig");
const host_bridge = @import("host_bridge.zig");
const PageSession = @import("page_session.zig").PageSession;

pub const BrowsingContext = html.BrowsingContext;
pub const ViewportSize = html.window.browsing_context.ViewportSize;
pub const Milestone = host_bridge.Milestone;

/// A loader id's half that tells it from a frame id with the same Browser
/// token (ids.zig: a frame id's low half is a navigable id; a loader id's
/// has this bit set).
const loader_bit: u64 = 1 << 63;
/// The ids given to documents no navigation made: their own range.
const synthetic_bit: u64 = 1 << 62;

pub const Frames = struct {
    allocator: Allocator,
    /// By navigable id: the document last seen committed there, and its
    /// loader id.
    records: std.AutoHashMapUnmanaged(u64, Record) = .empty,
    /// Navigables come and go (infra.tombstones).
    records_guard: @import("infra").tombstones.TombstoneGuard = .{},
    next_synthetic: u64 = 1,
    /// The tabs' pages that the back/forward cache may show again, as they
    /// were left: a restore gives a document its loader id and its inspector
    /// group back. (A frame of such a page keeps its navigable, and so its
    /// record above.)
    kept: std.ArrayListUnmanaged(Kept) = .empty,
    /// What the last commit in a tab did to its inspector groups.
    turn: Turn = .{},

    const Record = struct {
        document: ?*anyopaque,
        generation: u64,
        loader: u64,
        /// A tab's page: the number of its inspector group among the tab's
        /// (Browser.inspectorGroup).
        group: u16 = 0,
        /// A frame's document: the execution context of its main world, 0
        /// until the inspector knows it (contexts.zig).
        context: i64 = 0,

        fn is(self: Record, document: *anyopaque, generation: u64) bool {
            return self.document == document and self.generation == generation;
        }
    };

    const Kept = struct { tab: u64, record: Record };

    /// A commit in tab `tab`: its page has inspector group `shown` now, and
    /// the page it left had `left`. The same one: the page that was left is
    /// gone, and the next one goes on in its group. Else the left page is
    /// kept by the back/forward cache in its group (`left_is_kept`), or the
    /// tab's page is one that was kept so.
    pub const Turn = struct { tab: u64 = 0, left: u16 = 0, shown: u16 = 0, left_is_kept: bool = false };

    pub fn init(allocator: Allocator) Frames {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Frames) void {
        self.records.deinit(self.allocator);
        self.kept.deinit(self.allocator);
    }

    /// `committed`, the navigation observer's for navigation
    /// `navigation_id`, in `navigable_id`, a tab when `is_tab`: its document's
    /// loader id is the navigation's - an initial about:blank's one of its
    /// own, and a document's that the back/forward cache shows again the one
    /// it had. The execution context that the document a frame left had, if
    /// it had one.
    pub fn noteCommitted(self: *Frames, navigable_id: u64, is_tab: bool, navigation_id: u64, committed: anytype) ?i64 {
        const document = committed.document.document;
        const generation = committed.document.generation;
        const left = self.records.get(navigable_id);
        // Another side of the Browser has told already.
        if (left) |known| if (known.is(document, generation)) return null;
        var record: Record = .{ .document = document, .generation = generation, .loader = 0 };
        if (is_tab) {
            if (left) |page| record.group = page.group;
            // Its unload has kept the page that is left, or destroyed it.
            const left_is_kept = left != null and isKept(left.?) and
                if (self.kept.append(self.allocator, .{ .tab = navigable_id, .record = left.? })) |_| true else |_| false;
            if (if (committed.restored) self.takeKept(navigable_id, document, generation) else null) |page| {
                record = page;
            } else if (left_is_kept) record.group = self.freeGroup(navigable_id);
            self.turn = .{ .tab = navigable_id, .left = if (left) |page| page.group else 0, .shown = record.group, .left_is_kept = left_is_kept };
        }
        if (record.loader == 0) record.loader = if (navigation_id == 0 or committed.restored) self.synthetic() else navigation_id;
        self.records_guard.beforeInsert(&self.records);
        self.records.put(self.allocator, navigable_id, record) catch {};
        if (is_tab) return null;
        const context = if (left) |known| known.context else 0;
        return if (context != 0) context else null;
    }

    /// The main world of `bc`'s document, a frame's, has execution context
    /// `context`.
    pub fn noteContext(self: *Frames, bc: *BrowsingContext, context: i64) void {
        _ = self.loaderOf(bc);
        if (self.records.getPtr(bc.id)) |record| record.context = context;
    }

    /// Whether the back/forward cache keeps, or is about to keep, the page of
    /// `record`. (The document is not read when its slot is another's now.)
    fn isKept(record: Record) bool {
        const document: *runtime.Instance = @ptrCast(@alignCast(record.document orelse return false));
        return runtime.SlabAllocator.generationOf(document) == record.generation and dom.bfcache.isKept(document);
    }

    fn takeKept(self: *Frames, tab: u64, document: *anyopaque, generation: u64) ?Record {
        for (self.kept.items, 0..) |page, i| {
            if (page.tab == tab and page.record.is(document, generation)) return self.kept.orderedRemove(i).record;
        }
        return null;
    }

    /// A number that no kept page of `tab` has for its inspector group.
    fn freeGroup(self: *const Frames, tab: u64) u16 {
        var number: u16 = 0;
        search: while (true) : (number += 1) {
            for (self.kept.items) |page| if (page.tab == tab and page.record.group == number) continue :search;
            return number;
        }
    }

    /// The number of `tab`'s page's inspector group.
    pub fn groupOf(self: *const Frames, tab: u64) u16 {
        return if (self.records.get(tab)) |record| record.group else 0;
    }

    /// The pages that the back/forward cache has let go since, or every one
    /// of the tab `gone`, are put out of `kept`: the inspector group of each,
    /// one at a time, until null.
    pub fn nextGone(self: *Frames, gone: ?u64) ?struct { tab: u64, group: u16 } {
        for (self.kept.items, 0..) |page, i| {
            if (isKept(page.record) and (gone == null or gone.? != page.tab)) continue;
            _ = self.kept.orderedRemove(i);
            return .{ .tab = page.tab, .group = page.record.group };
        }
        return null;
    }

    /// The navigable is gone. The execution context that its document had, a
    /// frame's, if it had one.
    pub fn forget(self: *Frames, navigable_id: u64) ?i64 {
        const gone = self.records.fetchRemove(navigable_id) orelse return null;
        self.records_guard.noteRemoval(&self.records);
        return if (gone.value.context != 0) gone.value.context else null;
    }

    /// The loader id of `bc`'s active document.
    pub fn loaderOf(self: *Frames, bc: *BrowsingContext) u64 {
        const document = bc.getActiveDocument() orelse return 0;
        const generation = runtime.SlabAllocator.generationOf(@as(*runtime.Instance, @ptrCast(@alignCast(document))));
        const known = self.records.get(bc.id);
        if (known) |record| if (record.is(document, generation)) return record.loader;
        const loader = self.synthetic();
        self.records_guard.beforeInsert(&self.records);
        self.records.put(self.allocator, bc.id, .{ .document = document, .generation = generation, .loader = loader, .group = if (known) |record| record.group else 0 }) catch {};
        return loader;
    }

    /// The document that `bc` shows has another loader id from here: a frame
    /// that stays at its initial about:blank (domains/page.zig `tellStays`).
    pub fn renewLoader(self: *Frames, bc: *BrowsingContext) void {
        _ = self.loaderOf(bc);
        if (self.records.getPtr(bc.id)) |record| record.loader = self.synthetic();
    }

    /// A loader id that no navigation of the Browser's has.
    pub fn synthetic(self: *Frames) u64 {
        defer self.next_synthetic += 1;
        return synthetic_bit | self.next_synthetic;
    }
};

/// The Browser's records, made on first use.
pub fn of(browser: *host_bridge.Browser) ?*Frames {
    return ofScope(browser.scope);
}

/// The records of the Browser whose scope is `scope`.
pub fn ofScope(scope: *runtime.BrowserScope) ?*Frames {
    return scope.of(Frames) catch null;
}

/// Whether `navigable` is a top-level traversable: a tab.
pub fn isTab(scope: *runtime.BrowserScope, navigable_id: u64) bool {
    const navigables = dom.browser_state.existingNavigablesIn(scope) orelse return false;
    const bc = navigables.byId(navigable_id) orelse return false;
    return bc.parent == null;
}

/// The inspector group that `tab`'s page has in the Browser of `scope`
/// (contexts.zig).
pub fn inspectorGroupOf(scope: *runtime.BrowserScope, tab: u64) u64 {
    return host_bridge.Browser.inspectorGroup(tab, if (ofScope(scope)) |records| records.groupOf(tab) else 0);
}

/// CDP's loaderId (Network.LoaderId) for loader id `loader` of the session's
/// Browser - the requestId of the navigation request that made the document
/// (lane cdpt's Network domain uses this function for it).
pub fn loaderToken(session: *const PageSession, loader: u64) ids.Token {
    return loaderTokenOf(session.side.?.own_token, loader);
}

/// loaderToken for a Browser's own token (BrowserSide.own_token), where no session is at hand
/// (fetch_observer's Log entries, which run for the tab with or without a
/// Network session).
pub fn loaderTokenOf(own_token: u64, loader: u64) ids.Token {
    return ids.Token.of(own_token, loader_bit | loader);
}

/// The navigable with id `id` in the session's Browser, while it lives.
pub fn navigable(session: *const PageSession, id: u64) ?*BrowsingContext {
    const browser = session.browser orelse return null;
    const navigables = dom.browser_state.existingNavigablesIn(browser.scope) orelse return null;
    const bc = navigables.byId(id) orelse return null;
    if (bc.is_closed or bc.active_window == null) return null;
    return bc;
}

/// Whether navigable `id` is the session's tab or one of its frames.
pub fn inTab(session: *const PageSession, id: u64) bool {
    if (id == session.tab) return true;
    const bc = navigable(session, id) orelse return false;
    return bc.getTop().id == session.tab;
}

/// The navigable a CDP frame id names in the session's tab, or the tab's
/// main frame for null.
pub fn frameNamed(session: *const PageSession, frame_id: ?[]const u8) ?*BrowsingContext {
    const id = if (frame_id) |text| session.navigableOf(text) orelse return null else session.tab;
    if (!inTab(session, id)) return null;
    return navigable(session, id);
}

/// The navigable that shows `document`, in whichever tab of its Browser; null
/// for one that is shown nowhere.
pub fn showing(document: *runtime.Instance) ?*BrowsingContext {
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return null;
    const bc = dom.browser_state.browsingContextOf(window) orelse return null;
    return if (!bc.is_closed and documentOf(bc) == document) bc else null;
}

/// The navigable whose document has the realm `realm`; null for one that is shown
/// nowhere.
pub fn ofRealm(realm: runtime.Context) ?*BrowsingContext {
    const window = @import("html").origin_domain.windowOfRealm(realm) orelse return null;
    const bc = dom.browser_state.browsingContextOf(window) orelse return null;
    return if (!bc.is_closed and mainRealmOf(bc) == realm) bc else null;
}

/// `bc`'s active document and Window.
pub fn documentOf(bc: *BrowsingContext) ?*runtime.Instance {
    const document = bc.getActiveDocument() orelse return null;
    return @ptrCast(@alignCast(document));
}

pub fn windowOf(bc: *BrowsingContext) ?*runtime.Instance {
    const window = bc.getActiveWindow() orelse return null;
    return @ptrCast(@alignCast(window));
}

/// The realm of `bc`'s active Window (its main world).
pub fn mainRealmOf(bc: *BrowsingContext) ?runtime.Context {
    const window = windowOf(bc) orelse return null;
    return window.ctx;
}

/// Whether `bc` is a tab that a page opened and that has shown no page yet: its
/// document is the empty one that it was made with, which lends its first page its
/// Window. A client is told no URL of it, as Chrome tells none (GitHub #1245).
pub fn isNew(bc: *BrowsingContext) bool {
    if (bc.parent != null or !bc.is_created_by_web_content) return false;
    return dom.document_lifecycle.lendsItsWindow(documentOf(bc) orelse return true);
}

/// `document`'s URL, in `arena`.
pub fn documentUrl(arena: Allocator, document: *runtime.Instance) ![]const u8 {
    const url = interfaces.Document.get_URL(document) catch return "about:blank";
    defer document.ctx.allocator.free(url);
    return arena.dupe(u8, if (url.len == 0) "about:blank" else url);
}

/// The Page.Frame of `bc` (Blink's InspectorPageAgent::BuildObjectForFrame),
/// its strings in `arena`.
pub fn describe(session: *const PageSession, arena: Allocator, bc: *BrowsingContext) !protocol.Page.Frame {
    if (isNew(bc)) return describeAt(session, arena, bc, "");
    return describeAt(session, arena, bc, if (documentOf(bc)) |d| try documentUrl(arena, d) else "about:blank");
}

/// `describe`, at `url`.
pub fn describeAt(session: *const PageSession, arena: Allocator, bc: *BrowsingContext, url: []const u8) !protocol.Page.Frame {
    const document = documentOf(bc);
    // The URL without its fragment, and the fragment with its '#'.
    const hash = std.mem.indexOfScalar(u8, url, '#');
    // An opaque origin reads "://", as Chrome's SecurityOrigin::ToRawString
    // of an opaque origin gives (contexts.zig the same).
    const origin: []const u8 = blk: {
        const window = windowOf(bc) orelse break :blk "://";
        const text = interfaces.Window.get_origin(window) catch break :blk "://";
        defer window.ctx.allocator.free(text);
        if (std.mem.eql(u8, text, "null")) break :blk "://";
        break :blk try arena.dupe(u8, text);
    };
    const mime: []const u8 = blk: {
        const d = document orelse break :blk "text/html";
        var content_type = interfaces.Document.get_contentType(d) catch break :blk "text/html";
        defer content_type.deinit(d.ctx.allocator);
        break :blk try arena.dupe(u8, content_type.asSlice());
    };
    const frames = of(session.browser.?);
    const loader = if (frames) |f| f.loaderOf(bc) else 0;
    const loader_id = loaderToken(session, loader);
    const frame_id = session.frameId(bc.id);
    const secure = if (mainRealmOf(bc)) |realm| realm.secure_context else false;
    return .{
        .id = try arena.dupe(u8, frame_id.slice()),
        .parentId = if (bc.parent) |parent| try arena.dupe(u8, session.frameId(parent.id).slice()) else null,
        .loaderId = try arena.dupe(u8, loader_id.slice()),
        .name = if (bc.target_name.len > 0) try arena.dupe(u8, bc.target_name) else if (bc.parent != null) try arena.dupe(u8, elementsId(bc)) else null,
        .url = if (hash) |i| url[0..i] else url,
        .urlFragment = if (hash) |i| url[i..] else null,
        .unreachableUrl = if (@import("html").window.unreachableUrl(bc)) |failed| try arena.dupe(u8, failed) else null,
        // TODO(cdph): the registrable domain from the public suffix list
        // (Chrome's net::registry_controlled_domains); "" as Chrome gives for
        // an IP address or a host with no registrable domain.
        .domainAndRegistry = "",
        .securityOrigin = origin,
        .mimeType = mime,
        .secureContextType = if (!secure) .InsecureScheme else if (isLocalhostOrigin(origin)) .SecureLocalhost else .Secure,
        .crossOriginIsolatedContextType = if (bc.groupIsCrossOriginIsolated()) .Isolated else .NotIsolated,
        .gatedAPIFeatures = &.{},
    };
}

/// The id of the element that shows `bc`, which names a frame without a name for a client, as in Chrome 160 (GitHub #1317); "" for none. BORROWED.
fn elementsId(bc: *BrowsingContext) []const u8 {
    const element = dom.navigable_container.of(windowOf(bc) orelse return "") orelse return "";
    return (dom.element_data.of(element) orelse return "").findValue(null, "id") orelse "";
}

/// Chrome's SecureLocalhost: a potentially trustworthy origin only because
/// its host is localhost or a loopback address.
fn isLocalhostOrigin(origin: []const u8) bool {
    const rest = if (std.mem.indexOf(u8, origin, "://")) |i| origin[i + 3 ..] else return false;
    const host = if (std.mem.lastIndexOfScalar(u8, rest, ':')) |i| rest[0..i] else rest;
    return std.mem.eql(u8, host, "localhost") or std.mem.endsWith(u8, host, ".localhost") or
        std.mem.startsWith(u8, host, "127.") or std.mem.eql(u8, host, "[::1]");
}

/// The Page.FrameTree of `bc` and its open child navigables, in `arena`.
pub fn tree(session: *const PageSession, arena: Allocator, bc: *BrowsingContext) !protocol.Page.FrameTree {
    var children: std.ArrayListUnmanaged(protocol.Page.FrameTree) = .empty;
    for (bc.children.items) |child| {
        if (child.is_closed or child.active_window == null) continue;
        try children.append(arena, try tree(session, arena, child));
    }
    return .{
        .frame = try describe(session, arena, bc),
        .childFrames = if (children.items.len > 0) children.items else null,
    };
}

/// Seconds on the monotonic clock: CDP's MonotonicTime (Chrome's
/// base::TimeTicks in seconds), as lane cdpt's Network timestamps.
pub fn monotonicSeconds() f64 {
    const ns = @import("platform").monotonicNow().ns;
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_s;
}

test "a loader id never reads as a frame id of the same Browser" {
    const loader = ids.Token.of(7, loader_bit | 42);
    const ref = ids.parseFrameId(loader.slice()).?;
    try std.testing.expect(ref.navigable_id != 42);
}

test "localhost origins are SecureLocalhost" {
    try std.testing.expect(isLocalhostOrigin("http://localhost:9090"));
    try std.testing.expect(isLocalhostOrigin("http://127.0.0.1:8000"));
    try std.testing.expect(!isLocalhostOrigin("https://example.test"));
    try std.testing.expect(!isLocalhostOrigin("null"));
}
