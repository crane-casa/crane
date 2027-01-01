//! A Browser's Clear-Site-Data handler: what a response's `Clear-Site-Data`
//! header clears of this Browser's state (Clear Site Data 4.2 steps 4-6).
//!
//! Fetch parses the header and finds the origin (fetch.algorithms.
//! clear_site_data); it reaches this handler through the request's network
//! context, where Browser.init installed it before any realm existed
//! (`clearerFor`). Chromium's shape: the network service hands the header to
//! the browser (NetworkContextClient::OnClearSiteData), whose
//! ClearSiteDataHandler and BrowsingDataRemover clear each storage
//! (content/browser/browsing_data/clear_site_data_handler.cc,
//! clear_site_data_utils.cc).
//!
//! It runs on the fetching thread - a window's, a worker's, the service
//! worker job thread's - before the response is handed on. Each storage is
//! cleared under its own lock, and what a realm must see is queued as a task
//! of that realm: nothing here runs script or touches a realm.
//!
//! A Browser that shares a Profile clears what the Profile's Browsers share
//! (lane conc1 B5b, [ruling conc1-33]): the handler is the Profile's
//! (`clearerForProfile`, which Profile.create gives the Profile's network
//! context), and clears the Profile's HTTP cache and storages once and every
//! one of its Browsers' own - the user agent's (4.2.5), as Chrome's
//! ClearSiteDataHandler clears the whole browser context's through its
//! BrowsingDataRemover - whichever Browser fetched the response. Each Browser
//! of the Profile is on its list (`ProfileBrowsers`) from its start to its
//! end.
//!
//! Of the storages it clears the response's own partition: its origin below
//! the site that it was fetched under (fetch.algorithms.clear_site_data.
//! Site). What one window thread alone touches - session storage, the local
//! storage of a Browser with no Profile, and the pages that are kept for going
//! back (`InWindow`) - is cleared there: at once when that thread fetched the
//! response, so its page finds nothing left; else by a task of its loop, ahead
//! of what the fetching thread sends the page next.
//!
//! Spec: https://w3c.github.io/webappsec-clear-site-data/#clear-response

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const fetch = @import("fetch");
const service_worker = @import("service_worker");
const storage = @import("storage");
const dom = @import("dom");
const platform_events = @import("platform_events.zig");
const back_forward_cache = @import("back_forward_cache.zig");

const Site = fetch.algorithms.clear_site_data.Site;
const Types = fetch.algorithms.clear_site_data.Types;
const SiteDataClearer = fetch.network.NetworkContext.SiteDataClearer;

const log = std.log.scoped(.clear_site_data);

/// The clearer for the Browser whose scope is `scope` (BORROWED: the scope
/// outlives every fetch of the Browser).
pub fn clearerFor(scope: *runtime.BrowserScope) SiteDataClearer {
    return .{ .context = scope, .clear = clear };
}

/// The clearer for the Profile whose scope is `profile_scope` (BORROWED:
/// the Profile outlives every fetch of its Browsers): Profile.create gives
/// it the Profile's network context (NetworkContext.shareIn).
pub fn clearerForProfile(profile_scope: *runtime.BrowserScope) SiteDataClearer {
    return .{ .context = profile_scope, .clear = clearProfile };
}

/// The Browsers of a Profile, for its Clear-Site-Data handler: each one's
/// scope, from its start (Browser.init) to its end (Browser.deinit, before
/// its scope ends). A supplement of the Profile's scope.
pub const ProfileBrowsers = struct {
    /// The Profile's (runtime.BrowserScope.ScopeOwner).
    pub const scope_owner = .profile;

    allocator: std.mem.Allocator,
    /// Guards `scopes`; held while a response's clearing runs through them,
    /// so none ends under it.
    mutex: std.Io.Mutex = .init,
    scopes: std.ArrayListUnmanaged(*runtime.BrowserScope) = .empty,

    pub fn init(allocator: std.mem.Allocator) ProfileBrowsers {
        return .{ .allocator = allocator };
    }

    /// The Profile's end: every Browser of it ended first.
    pub fn deinit(self: *ProfileBrowsers) void {
        invariant.assert(self.scopes.items.len == 0, @src());
        self.scopes.deinit(self.allocator);
    }

    /// Browser.init: `scope`'s Browser is the Profile's from now on.
    pub fn attach(self: *ProfileBrowsers, scope: *runtime.BrowserScope) std.mem.Allocator.Error!void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        try self.scopes.append(self.allocator, scope);
    }

    /// Browser.deinit (or a failed Browser.init): no response's clearing
    /// reaches `scope` from now on - one running now has ended.
    pub fn detach(self: *ProfileBrowsers, scope: *runtime.BrowserScope) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.scopes.items, 0..) |held, i| if (held == scope) {
            _ = self.scopes.swapRemove(i);
            return;
        };
    }
};

/// 4.2 steps 4-6 for a Profile's Browsers: what they share once, then
/// each one's own.
fn clearProfile(context: *anyopaque, site: Site, types: Types) void {
    const profile_scope: *runtime.BrowserScope = @ptrCast(@alignCast(context));
    logClear(site, types);
    if (types.cache) clearCaches(profile_scope, site);
    var kept: ?[]u8 = null;
    defer if (kept) |text| profile_scope.allocator.free(text);
    const key = storageKeyOf(profile_scope, site, &kept) orelse return;
    if (!types.storage and !types.cache) return;
    if (types.storage) clearShared(profile_scope, key, .full);
    const browsers = profile_scope.existing(ProfileBrowsers) orelse return;
    std.Io.Threaded.mutexLockUncancelable(&browsers.mutex);
    defer std.Io.Threaded.mutexUnlock(&browsers.mutex);
    if (types.storage) {
        // Their one local storage; the Browser whose page fetched, if this is
        // its thread, knows of it at once.
        const here = for (browsers.scopes.items) |scope| {
            if (platform_events.of(scope)) |events| if (events.onWindowThread()) break scope;
        } else null;
        if (profile_scope.existing(storage.UserAgentStorage)) |local| dom.storage_events.clearLocal(local, key, here);
    }
    for (browsers.scopes.items) |scope| clearInWindow(scope, key, .{ .sessions = types.storage, .pages = types.cache });
}

/// 4.2 steps 4-6 for a Browser with no Profile: its own state.
fn clear(context: *anyopaque, site: Site, types: Types) void {
    const scope: *runtime.BrowserScope = @ptrCast(@alignCast(context));
    logClear(site, types);
    if (types.cache) clearCaches(scope, site);
    var kept: ?[]u8 = null;
    defer if (kept) |text| scope.allocator.free(text);
    const key = storageKeyOf(scope, site, &kept) orelse return;
    if (!types.storage and !types.cache) return;
    if (types.storage) clearShared(scope, key, .full);
    clearInWindow(scope, key, .{ .sessions = types.storage, .local = types.storage, .pages = types.cache });
}

/// What a DevTools client empties of a site (domains/storage.zig).
pub const Named = struct {
    shared: std.EnumSet(Shared) = .empty,
    /// Its local storage and its session storages.
    areas: bool = false,
};

/// `named` of `key` in the Profile whose scope this is, on any thread. Each of its Browsers then has `clearSessionsOf` to do,
/// where `named.areas`.
pub fn clearOfProfile(profile_scope: *runtime.BrowserScope, key: storage.StorageKey, named: Named) void {
    clearShared(profile_scope, key, named.shared);
    if (named.areas) if (profile_scope.existing(storage.UserAgentStorage)) |local| dom.storage_events.clearLocal(local, key, null);
}

/// The session storages of `key` that a Browser of a Profile, or of a page's process, has, on its window thread; and it knows
/// from here on what has gone of the local storage, before its task for that has run.
pub fn clearSessionsOf(scope: *runtime.BrowserScope, key: storage.StorageKey) void {
    dom.storage_events.hearNow(scope);
    clearHere(scope, key, .{ .sessions = true });
}

/// `named` of `key` in a Browser that has its storages to itself, on its window thread.
pub fn clearOfBrowser(scope: *runtime.BrowserScope, key: storage.StorageKey, named: Named) void {
    clearShared(scope, key, named.shared);
    if (named.areas) clearHere(scope, key, .{ .sessions = true, .local = true });
}

// Of 4.2's other steps: "cookies" (4.2.4) is fetch's own, whose request
// carries the jar and the authentication entries.
//
// TODO(Clear-Site-Data executionContexts): 4, "prepare to clear origin's
// data" (4.2.1), an empty sandboxing directive for every browsing context of
// the origin, and 6, their reload (4.2.2). Safari alone does it, by a reload.
//
// TODO(Clear-Site-Data clientHints): 5, empty the Accept-CH cache[origin].
// Crane keeps no Accept-CH cache yet.

fn logClear(site: Site, types: Types) void {
    log.debug("Clear-Site-Data for {s} below {s}: cache={} cookies={} storage={} executionContexts={} clientHints={}", .{
        site.origin, if (site.partition) |partition| partition.top_level_site else "no site", types.cache, types.cookies, types.storage, types.execution_contexts, types.client_hints,
    });
}

/// The key of the storages that a page of `site` has (dom.global_settings
/// storageKeyOf) in the Browser or Profile of `scope`. BORROWED from it, or from `kept`, which the caller frees. Null
/// for a site without one, and without the memory to say it.
fn storageKeyOf(scope: *runtime.BrowserScope, site: Site, kept: *?[]u8) ?storage.StorageKey {
    const partition = site.partition orelse return null;
    const key: storage.StorageKey = .initBorrowed(site.origin, partition.top_level_site, partition.has_cross_site_ancestor);
    if (scope.divides_storage) return key;
    kept.* = dom.global_settings.undividedKey(scope.allocator, key) catch return null;
    return .parse(kept.*.?);
}

/// The storages of a site that are under a lock of their own, but for its cookies and its local storage.
const Shared = enum { databases, workers, caches, files };

/// 4.2.5 "clear DOM-accessible storage for origin" for what `scope` - a
/// Browser's, or the Profile's of several - keeps under a lock of its own:
/// what `of` has of it. Any thread.
fn clearShared(scope: *runtime.BrowserScope, key: storage.StorageKey, of: std.EnumSet(Shared)) void {
    const serialized = key.serialize(scope.allocator) catch |err| return log.err("a site's storage could not be cleared ({s})", .{@errorName(err)});
    defer scope.allocator.free(serialized);
    // 3. "For each database in the set of databases with the origin (...),
    // delete the database." By force, as the browsers do (IDBServer.clear).
    if (of.contains(.databases)) if (scope.existing(storage.indexeddb.IDBServer)) |databases| databases.clear(key);
    // 4. Every service worker registration whose scope URL's origin is the
    // origin: unregistered - at once, as Chrome and Safari do
    // (Registry.clearStorageKey says why).
    if (of.contains(.workers)) if (scope.existing(service_worker.Manager)) |manager| manager.clearStorageKey(serialized);
    // 6. "Clear any other data that is accessible to script": Cache Storage,
    // and the site's files.
    const state = scope.existing(@import("html").platform_state.PlatformState) orelse return;
    const browser = state.browser orelse return;
    if (of.contains(.caches)) if (scope.existing(service_worker.cache.store.Storage)) |caches| caches.clear(browser, serialized, of.eql(.full));
    if (of.contains(.files)) if (scope.existing(storage.FileStore)) |files| files.clear(browser, serialized);
}

/// What a Browser's window thread alone clears of a site.
const InWindow = packed struct {
    /// 4.2.5 step 1, "execute clear()" on the session storage area that each
    /// of its tabs has.
    sessions: bool = false,
    /// Step 2, on its local storage area, the storage being its own.
    local: bool = false,
    /// 4.2.3's "caches beyond a pure network cache": the pages that it keeps
    /// for going back (GitHub #1214).
    pages: bool = false,
};

/// `what` of `key` for `scope`'s Browser, on its window thread.
fn clearInWindow(scope: *runtime.BrowserScope, key: storage.StorageKey, what: InWindow) void {
    const events = platform_events.of(scope) orelse return;
    if (events.onWindowThread()) return clearHere(scope, key, what);
    const task = WindowTask.create(events.allocator, scope, key, what) catch |err| return log.err("a site's data could not be cleared ({s})", .{@errorName(err)});
    events.postToWindow(.{ .run = WindowTask.run, .drop = WindowTask.drop, .data = task, .source = .internal });
}

fn clearHere(scope: *runtime.BrowserScope, key: storage.StorageKey, what: InWindow) void {
    if (what.local) if (scope.existing(storage.UserAgentStorage)) |areas| dom.storage_events.clearLocal(areas, key, scope);
    if (what.sessions) dom.storage_events.clearSessions(scope, key);
    if (what.pages) back_forward_cache.evictSiteIn(scope, key);
}

/// `clearHere`, posted from another thread. The scope outlives its loop.
const WindowTask = struct {
    allocator: std.mem.Allocator,
    scope: *runtime.BrowserScope,
    /// OWNED.
    key: storage.StorageKey,
    what: InWindow,

    fn create(allocator: std.mem.Allocator, scope: *runtime.BrowserScope, key: storage.StorageKey, what: InWindow) !*WindowTask {
        const self = try allocator.create(WindowTask);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .scope = scope, .key = try key.clone(allocator), .what = what };
        return self;
    }

    fn run(data: ?*anyopaque) void {
        const self: *WindowTask = @ptrCast(@alignCast(data.?));
        clearHere(self.scope, self.key, self.what);
        drop(self);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *WindowTask = @ptrCast(@alignCast(data.?));
        const allocator = self.allocator;
        self.key.deinit();
        allocator.destroy(self);
    }
};

/// 4.2.3 "clear cache for origin", in the HTTP cache of `scope`'s network
/// context (a Profile's when `scope` is one).
fn clearCaches(scope: *runtime.BrowserScope, site: Site) void {
    // 4.2.3 "clear cache for origin": the spec removes every network
    // cache entry whose target URI's host is the origin's host - any
    // scheme or port. Chrome and Safari clear the exact origin instead:
    // Chromium's SiteDataClearer adds the origin to the cache's filter
    // (clear_site_data_utils.cc, `AddOrigin(origin_)`, a URL filter over
    // every partition), WebKit's processClearSiteDataHeader removes
    // DiskCache and MemoryCache for a ClientOrigin whose origin is the
    // response URL's (NetworkResourceLoader.cpp). Golden rule 2: the two
    // shipping browsers agree, no newer spec text - the exact origin, in
    // every partition of the Browser's HTTP cache.
    //
    // "If a user agent implements caches beyond a pure network cache, it MUST
    // remove all entries from those caches which match origin": the
    // permissions that preflights gave (PreflightCache.clearOrigin says whose
    // and what the browsers do; GitHub #1214), and the pages that are kept for
    // going back (`InWindow.pages`).
    if (scope.existing(fetch.network.NetworkContext)) |network| network.clearCachesOf(site.origin, site.writer);
}
