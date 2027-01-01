//! What a site keeps in a Browser, or in the Profile of several: the storage usage of a storage shelf, and its quota (Storage 6), for
//! `navigator.storage.estimate()` and DevTools' Storage.getUsageAndQuota (GitHub #1565, #2161).
//!
//! The bytes of what the site has put there and of the names that it gave, as they are kept. They are the same with a profile directory and
//! without, and do not depend on when a store tidies up: a site that deletes its things has nothing. (For a million zeros in a database
//! Chrome 160 says 73,728 bytes, Firefox 162 some 96,000 and Safari 27.0.1 1,000,056. Chrome leaves localStorage out, Firefox counts it.)

const std = @import("std");
const runtime = @import("runtime");
const storage = @import("storage");
const platform_state = @import("html").platform_state;
const Manager = @import("manager.zig").Manager;
const Caches = @import("cache/store.zig").Storage;

const log = std.log.scoped(.service_worker);

/// The storage quota of every site: Chrome 160's of a device with room enough, and the most that Firefox 162 gives. "It must not be a function
/// of the available storage space on the device" (Storage 6), which would tell one device from another. Of the stores the files alone refuse a
/// site for it (storage.FileStore): one call of a page asks for a file of any size.
pub const quota: u64 = storage.FileStore.default_quota;

/// The storage usage of a site, by what it is of.
pub const Usage = struct {
    databases: u64 = 0,
    caches: u64 = 0,
    workers: u64 = 0,
    local: u64 = 0,
    files: u64 = 0,
    /// What it may have: `quota`, what a client has set for it, or what there is where its files are in memory.
    quota: u64 = quota,
    /// A client has set it (Storage.overrideQuotaForOrigin).
    is_quota_set: bool = false,

    pub fn total(self: Usage) u64 {
        return self.databases + self.caches + self.workers + self.local + self.files;
    }
};

/// How many bytes of local storage the site `key`, serialized, has in `scope` - a Profile's, or that of a Browser that shares nothing: asked
/// before the rest (`of`), on any thread but the storage sequence. Null: the profile directory has it, and no page yet.
/// `is_window_thread`: a Browser that shares nothing has its local storage on that thread alone, and to another one says that there is none.
pub fn localOf(scope: *runtime.BrowserScope, key: []const u8, is_window_thread: bool) ?u64 {
    const areas = scope.existing(storage.UserAgentStorage) orelse return 0;
    if (!areas.shared and !is_window_thread) return 0;
    return areas.localUsage(storage.StorageKey.parse(key) orelse return 0);
}

/// What `scope` has of the site `key`, serialized, whose local storage is `local` (`localOf`). A store that cannot be read counts as empty: "a
/// rough estimate". On the storage sequence, where there is one, behind what the site's pages have written.
pub fn of(scope: *runtime.BrowserScope, key: []const u8, local: ?u64) Usage {
    var its: Usage = .{ .local = local orelse 0 };
    if (scope.existing(Caches)) |caches| if (scope.existing(platform_state.PlatformState)) |state| if (state.browser) |browser| {
        its.caches = caches.usage(browser, key) catch |err| unread("caches", err);
    };
    if (scope.existing(Manager)) |workers| its.workers = workers.usage(key);
    // (An origin alone, of a global that keeps no key, has neither.)
    const parsed = storage.StorageKey.parse(key) orelse return its;
    if (scope.existing(storage.FileStore)) |files| {
        its.quota = files.quotaOf(key);
        its.is_quota_set = files.hasQuotaOfItsOwn(key);
        if (scope.existing(platform_state.PlatformState)) |state| if (state.browser) |browser| {
            its.files = files.usage(browser, key) catch |err| unread("files", err);
        };
    }
    if (scope.existing(storage.indexeddb.IDBServer)) |databases| its.databases = databases.usage(parsed) catch |err| unread("databases", err);
    if (local == null) if (scope.existing(storage.UserAgentStorage)) |areas| {
        its.local = areas.storedLocalUsage(parsed) catch |err| unread("local storage", err);
    };
    return its;
}

fn unread(what: []const u8, err: anyerror) u64 {
    log.warn("a site's {s} could not be counted ({s})", .{ what, @errorName(err) });
    return 0;
}
