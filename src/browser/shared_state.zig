//! What the pages of a browser context share, where each has a process of its own (GitHub
//! #691, docs/research/a-process-for-each-page.md): the browser's process has it, in the
//! context's Profile, and a page's process asks for it over the channel between the two.
//!
//! Each part has two ends, which know nothing of each other but their messages: `Away`, with
//! which a page's Browser is made (BrowserConfig.away), and `Relays`, one for each page's
//! process. A part that moves to the browser's process gets its line in each.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const cookiestore = @import("cookiestore");
const html = @import("html");
const network = @import("fetch").network;
const caches = @import("service_worker").cache;
const indexeddb = @import("storage").indexeddb;
const Profile = @import("Profile.zig").Profile;

/// The asking ends, in a page's process.
pub const Away = struct {
    cookies: *cookiestore.CookieChannel,
    network: *network.NetworkChannel,
    cache_storage: *caches.CacheChannel,
    indexed_db: *indexeddb.DatabaseChannel,

    /// Before `channel` runs, and before there is a Browser.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!Away {
        const cookies: *cookiestore.CookieChannel = try .create(allocator, channel);
        errdefer cookies.destroy();
        const cache_storage: *caches.CacheChannel = try .create(allocator, channel);
        errdefer cache_storage.destroy();
        const indexed_db: *indexeddb.DatabaseChannel = try .create(allocator, channel);
        errdefer indexed_db.destroy();
        return .{ .cookies = cookies, .cache_storage = cache_storage, .indexed_db = indexed_db, .network = try .create(allocator, channel) };
    }

    /// Once `channel` runs no more, and the Browser has ended.
    pub fn destroy(self: Away) void {
        self.network.destroy();
        self.indexed_db.destroy();
        self.cache_storage.destroy();
        self.cookies.destroy();
    }
};

/// The answering ends for one page's process, in the browser's.
pub const Relays = struct {
    cookies: *cookiestore.CookieRelay,
    network: *network.NetworkRelay,
    cache_storage: *caches.CacheRelay,
    indexed_db: *indexeddb.DatabaseRelay,

    /// Before `channel` runs. What they answer from is `profile`'s, which outlives them.
    pub fn create(allocator: Allocator, profile: *Profile, channel: *ipc.Channel) !Relays {
        const jar = try profile.scope.of(cookiestore.CookieJar);
        const cookies: *cookiestore.CookieRelay = try .create(allocator, jar, channel);
        errdefer cookies.destroy();
        // (A Profile has its stores from its making on: Profile.create.)
        const stores = profile.scope.existing(html.platform_state.PlatformState).?.browser.?;
        const cache_storage: *caches.CacheRelay = try .create(allocator, try profile.scope.of(caches.store.Storage), stores, channel);
        errdefer cache_storage.destroy();
        const indexed_db: *indexeddb.DatabaseRelay = try .create(allocator, try profile.scope.of(indexeddb.IDBServer), channel);
        errdefer indexed_db.destroy();
        return .{ .cookies = cookies, .cache_storage = cache_storage, .indexed_db = indexed_db, .network = try .create(try profile.scope.of(network.NetworkContext), jar, channel) };
    }

    /// Once `channel` runs no more: the page's process has gone, and what it held here is let go.
    pub fn destroy(self: Relays) void {
        self.network.release();
        self.indexed_db.destroy();
        self.cache_storage.destroy();
        self.cookies.destroy();
    }
};
