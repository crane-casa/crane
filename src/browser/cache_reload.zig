//! A Browser's reloads past the HTTP cache: a browser's Shift+Reload, which
//! CDP's Page.reload {ignoreCache} asks for (`Browser.reloadTraversable`).
//!
//! HTML's "reload" has none, and leaves a user agent its own: the document
//! and everything that it loads until its load event is over, the frames that
//! it makes included, is asked for as with no cache on the way, and the cache
//! takes the answers - Fetch's cache mode "reload". So Blink has it: the
//! navigation is a WebFrameLoadType::kReloadBypassingCache, a frame's first
//! navigation takes its parent's type (FrameLoader), and
//! FrameFetchContext::ResourceRequestCachePolicy asks the frame, then its
//! parents, for as long as the document's load event has not finished. Gecko's
//! LOAD_FLAGS_BYPASS_CACHE and WebKit's reloadFromOrigin have the same reach.
//!
//! On the Browser's window thread only.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dom = @import("dom");
const fetch = @import("fetch");
const html_mod = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const observer = html_mod.navigation.observer;
const InternalRequest = fetch.internal.InternalRequest;
const Browser = @import("Browser.zig").Browser;

pub const CacheReloads = struct {
    allocator: Allocator,
    /// One for each tab that reloads so now: almost always none.
    reloads: std.ArrayListUnmanaged(Reload) = .empty,

    const Reload = struct {
        tab: u64,
        /// The reload's own navigation, once it has started, and then those of
        /// the page's frames that started while it loaded: whose requests go
        /// past the cache.
        navigations: std.ArrayListUnmanaged(u64) = .empty,
        /// It committed: its document loads.
        loading: bool = false,
    };

    pub fn init(allocator: Allocator) CacheReloads {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *CacheReloads) void {
        for (self.reloads.items) |*reload| reload.navigations.deinit(self.allocator);
        self.reloads.deinit(self.allocator);
        // What still reaches it - a milestone of the Browser's end - finds none.
        self.reloads = .empty;
    }

    fn browser(self: *CacheReloads) *Browser {
        return @fieldParentPtr("cache_reloads", self);
    }

    /// The next reload of `tab`, which is asked for now, is one.
    pub fn begin(self: *CacheReloads, tab: u64) Allocator.Error!void {
        self.end(tab);
        try self.reloads.append(self.allocator, .{ .tab = tab });
    }

    /// The next reload of `tab`, which is asked for now and takes the place of
    /// one before it, is none.
    pub fn beginPlain(self: *CacheReloads, tab: u64) void {
        if (self.reloads.items.len > 0) self.end(tab);
    }

    fn of(self: *CacheReloads, tab: u64) ?*Reload {
        for (self.reloads.items) |*reload| if (reload.tab == tab) return reload;
        return null;
    }

    fn end(self: *CacheReloads, tab: u64) void {
        for (self.reloads.items, 0..) |*reload, i| if (reload.tab == tab) {
            reload.navigations.deinit(self.allocator);
            _ = self.reloads.swapRemove(i);
            return;
        };
    }

    /// A milestone of one of the Browser's navigables (Browser.
    /// notifyMilestone, before its listeners hear it).
    pub fn onMilestone(self: *CacheReloads, milestone: *const observer.Milestone) void {
        if (self.reloads.items.len == 0) return;
        const reload = self.of(milestone.navigable_id) orelse {
            // A frame of a page that loads so.
            if (milestone.event == .started and self.covers(milestone.navigable_id)) self.add(self.of(self.tabOf(milestone.navigable_id).?).?, milestone.navigation_id);
            return;
        };
        // Until the reload has begun, what is told is another navigation's: the
        // one that it has ended as it was asked for (html_core.navigation
        // .apply_history_step.reload, GitHub #942), or one that the page starts
        // while the reload waits for its turn. One that has taken the reload's
        // place ends it.
        if (reload.navigations.items.len == 0) switch (milestone.event) {
            .started => |started| {
                if (started.kind == .reload and started.initiator == .browser_ui) return self.add(reload, milestone.navigation_id);
                if (!self.waits(reload.tab)) self.end(reload.tab);
                return;
            },
            .navigable_destroyed => return self.end(reload.tab),
            else => return,
        };
        switch (milestone.event) {
            .started => self.end(reload.tab),
            .committed => if (milestone.navigation_id == reload.navigations.items[0]) {
                reload.loading = true;
            } else self.end(reload.tab),
            // The page's load event is over, or the reload is. Its icon is
            // still to be asked for.
            .stopped_loading => {
                if (reload.loading) self.loaded(reload.tab);
                self.end(reload.tab);
            },
            .aborted, .navigable_destroyed => self.end(reload.tab),
            else => {},
        }
    }

    /// The document that `tab` has reloaded so has loaded.
    fn loaded(self: *CacheReloads, tab: u64) void {
        const window = self.browser().traversableWindow(tab) orelse return;
        const document = interfaces.Window.get_document(window) catch return;
        html_mod.icon_loading.reloadedPastCache(document);
    }

    /// Whether a reload of `tab` waits for its turn in the tab's history.
    fn waits(self: *CacheReloads, tab: u64) bool {
        const navigables = dom.browser_state.existingNavigablesIn(self.browser().scope) orelse return false;
        return html_mod.navigation.apply_history_step.reloadPendingFor(navigables.byId(tab) orelse return false);
    }

    fn add(self: *CacheReloads, reload: *Reload, navigation_id: u64) void {
        reload.navigations.append(self.allocator, navigation_id) catch {};
    }

    /// The tab that `navigable` is or is in, while it lives.
    fn tabOf(self: *CacheReloads, navigable: u64) ?u64 {
        const navigables = dom.browser_state.existingNavigablesIn(self.browser().scope) orelse return null;
        return (navigables.byId(navigable) orelse return null).getTop().id;
    }

    /// Whether what `navigable` loads now goes past the cache: the document of
    /// a tab that reloads so, or what is in it.
    pub fn covers(self: *CacheReloads, navigable: u64) bool {
        if (self.reloads.items.len == 0) return false;
        const tab = self.tabOf(navigable) orelse return false;
        const reload = self.of(tab) orelse return false;
        return reload.loading or (navigable == tab and reload.navigations.items.len != 0);
    }

    /// Whether `request`, which a fetch begins with, does.
    pub fn coversRequest(self: *CacheReloads, request: *const InternalRequest) bool {
        if (self.reloads.items.len == 0) return false;
        if (request.navigation_id != 0) {
            for (self.reloads.items) |*reload| if (std.mem.indexOfScalar(u64, reload.navigations.items, request.navigation_id) != null) return true;
            return false;
        }
        // The Window standing in for its client's navigable, as the network
        // idleness reads it.
        const window_ptr = switch (request.traversable_for_user_prompts) {
            .traversable => |t| t.window orelse return false,
            else => return false,
        };
        const window: *runtime.Instance = @ptrCast(@alignCast(window_ptr));
        return self.covers((dom.browser_state.browsingContextOf(window) orelse return false).id);
    }
};
