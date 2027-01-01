//! What the pages of a browser context share, where each has a process of its own (GitHub
//! #691, docs/research/a-process-for-each-page.md): the browser's process has it, in the
//! context's Profile, and a page's process asks for it over the channel between the two.
//!
//! Each part has two ends, which know nothing of each other but their messages: `Away`, with
//! which a page's Browser is made (BrowserConfig.away), and `Relays`, one for each page's
//! process. A part that moves to the browser's process gets its line in each: they are made in
//! the order of those lines, and let go in the other.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const platform = @import("platform");
const Profile = @import("Profile.zig").Profile;
/// A Profile's list of the processes of shared workers, for whoever starts them.
pub const WorkerProcesses = @import("html").worker_processes.WorkerProcesses;

/// The asking ends, in a page's process.
pub const Away = struct {
    cookies: *@import("cookiestore").CookieChannel,
    local_storage: *@import("storage").LocalStorageChannel,
    session_storage: *@import("storage").SessionStorageChannel,
    permissions: *@import("permissions").PermissionChannel,
    broadcast_channels: *@import("dom").broadcast_away.BroadcastLink,
    web_locks: *@import("html").web_locks.LockChannel,
    blob_urls: *@import("dom").blob_urls_away.BlobURLChannel,
    downloads: *@import("html").downloads.DownloadChannel,
    ports: *@import("dom").port_links.PortLink,
    shared_workers: *@import("html").shared_workers_away.SharedWorkerChannel,
    service_workers: *@import("service_worker").away.ServiceWorkerChannel,
    cache_storage: *@import("service_worker").cache.CacheChannel,
    indexed_db: *@import("storage").indexeddb.DatabaseChannel,
    files: *@import("storage").files.FileChannel,
    network: *@import("fetch").network.NetworkChannel,

    /// Before `channel` runs, and before there is a Browser.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!Away {
        var self: Away = undefined;
        inline for (Parts(Away).names, Parts(Away).types, 0..) |name, Part, made| {
            errdefer letGo(Away, self, made);
            var given: std.meta.ArgsTuple(@TypeOf(Part.create)) = undefined;
            inline for (0..given.len) |i| given[i] = switch (@TypeOf(given[i])) {
                Allocator => allocator,
                *ipc.Channel => channel,
                else => |Other| @field(self, partOf(Away, made, Other).?),
            };
            @field(self, name) = try @call(.auto, Part.create, given);
        }
        return self;
    }

    /// Once `channel` runs no more, and the Browser has ended.
    pub fn destroy(self: Away) void {
        letGo(Away, self, Parts(Away).names.len);
    }
};

/// The answering ends for one page's process, in the browser's.
pub const Relays = struct {
    cookies: *@import("cookiestore").CookieRelay,
    local_storage: *@import("storage").LocalStorageRelay,
    session_storage: *@import("storage").SessionStorageRelay,
    permissions: *@import("permissions").PermissionRelay,
    broadcast_channels: *@import("dom").broadcast_away.BroadcastRelay,
    web_locks: *@import("html").web_locks.LockRelay,
    blob_urls: *@import("dom").blob_urls_away.BlobURLRelay,
    // (Before who has what comes over it.)
    network: *@import("fetch").network.NetworkRelay,
    downloads: *@import("html").downloads.DownloadRelay,
    ports: *@import("dom").port_links.PortLink,
    shared_workers: *@import("html").shared_workers_away.SharedWorkerRelay,
    service_workers: *@import("service_worker").away.ServiceWorkerRelay,
    cache_storage: *@import("service_worker").cache.CacheRelay,
    indexed_db: *@import("storage").indexeddb.DatabaseRelay,
    files: *@import("storage").files.FileRelay,

    /// Before `channel` runs. What they answer from is `profile`'s, which outlives them, and
    /// each says what that is with the parameters of its `create`: a store of the Profile's, or
    /// a part that stands before it in this list.
    pub fn create(allocator: Allocator, profile: *Profile, channel: *ipc.Channel) !Relays {
        var self: Relays = undefined;
        inline for (Parts(Relays).names, Parts(Relays).types, 0..) |name, Part, made| {
            errdefer letGo(Relays, self, made);
            var given: std.meta.ArgsTuple(@TypeOf(Part.create)) = undefined;
            inline for (0..given.len) |i| given[i] = switch (@TypeOf(given[i])) {
                Allocator => allocator,
                *ipc.Channel => channel,
                // (A Profile has its stores from its making on: Profile.create.)
                *platform.BrowserPlatform => profile.scope.existing(@import("html").platform_state.PlatformState).?.browser.?,
                *@import("runtime").BrowserScope => profile.scope,
                else => |Other| if (comptime partOf(Relays, made, Other)) |part|
                    @field(self, part)
                else
                    try profile.scope.of(std.meta.Child(if (@typeInfo(Other) == .optional) std.meta.Child(Other) else Other)),
            };
            @field(self, name) = try @call(.auto, Part.create, given);
        }
        return self;
    }

    /// Once `channel` runs no more: the page's process has gone, and what it held here is let go.
    pub fn destroy(self: Relays) void {
        letGo(Relays, self, Parts(Relays).names.len);
    }
};

fn Parts(comptime Ends: type) type {
    return struct {
        const names = @typeInfo(Ends).@"struct".field_names;
        const types = blk: {
            var all: [names.len]type = undefined;
            for (&all, @typeInfo(Ends).@"struct".field_types) |*one, Field| one.* = std.meta.Child(Field);
            break :blk all;
        };
    };
}

/// The one of the first `made` of `Ends` that is a `Wanted`.
fn partOf(comptime Ends: type, comptime made: usize, comptime Wanted: type) ?[]const u8 {
    for (Parts(Ends).names[0..made], Parts(Ends).types[0..made]) |name, Part| if (*Part == Wanted) return name;
    return null;
}

/// The first `made` of `ends`, the last one first.
fn letGo(comptime Ends: type, ends: Ends, made: usize) void {
    comptime var i = Parts(Ends).names.len;
    inline while (i > 0) {
        i -= 1;
        if (i < made) {
            @field(ends, Parts(Ends).names[i]).destroy();
        }
    }
}
