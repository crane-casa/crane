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
const network = @import("fetch").network;
const storage = @import("storage");
const permissions = @import("permissions");
const broadcast_channels = @import("dom").broadcast_channels;
const broadcast_away = @import("dom").broadcast_away;
const blob_urls_away = @import("dom").blob_urls_away;
const web_locks = @import("html").web_locks;
const Profile = @import("Profile.zig").Profile;

/// The asking ends, in a page's process.
pub const Away = struct {
    cookies: *cookiestore.CookieChannel,
    network: *network.NetworkChannel,
    local_storage: *storage.LocalStorageChannel,
    permissions: *permissions.PermissionChannel,
    broadcast_channels: *broadcast_away.BroadcastLink,
    web_locks: *web_locks.LockChannel,
    blob_urls: *blob_urls_away.BlobURLChannel,

    /// Before `channel` runs, and before there is a Browser.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!Away {
        const cookies: *cookiestore.CookieChannel = try .create(allocator, channel);
        errdefer cookies.destroy();
        const local_storage: *storage.LocalStorageChannel = try .create(allocator, channel);
        errdefer local_storage.destroy();
        const asked: *permissions.PermissionChannel = try .create(allocator, channel);
        errdefer asked.destroy();
        const broadcast: *broadcast_away.BroadcastLink = try .create(allocator, channel);
        errdefer broadcast.destroy();
        const locks: *web_locks.LockChannel = try .create(allocator, channel);
        errdefer locks.destroy();
        const blob_urls: *blob_urls_away.BlobURLChannel = try .create(allocator, channel);
        errdefer blob_urls.destroy();
        return .{ .blob_urls = blob_urls, .web_locks = locks, .cookies = cookies, .network = try .create(allocator, channel), .local_storage = local_storage, .permissions = asked, .broadcast_channels = broadcast };
    }

    /// Once `channel` runs no more, and the Browser has ended.
    pub fn destroy(self: Away) void {
        self.blob_urls.destroy();
        self.web_locks.destroy();
        self.broadcast_channels.destroy();
        self.permissions.destroy();
        self.network.destroy();
        self.local_storage.destroy();
        self.cookies.destroy();
    }
};

/// The answering ends for one page's process, in the browser's.
pub const Relays = struct {
    cookies: *cookiestore.CookieRelay,
    network: *network.NetworkRelay,
    local_storage: *storage.LocalStorageRelay,
    permissions: *permissions.PermissionRelay,
    broadcast_channels: *broadcast_away.BroadcastRelay,
    web_locks: *web_locks.LockRelay,
    blob_urls: *blob_urls_away.BlobURLRelay,

    /// Before `channel` runs. What they answer from is `profile`'s, which outlives them.
    pub fn create(allocator: Allocator, profile: *Profile, channel: *ipc.Channel) !Relays {
        const jar = try profile.scope.of(cookiestore.CookieJar);
        const cookies: *cookiestore.CookieRelay = try .create(allocator, jar, channel);
        errdefer cookies.destroy();
        const local_storage: *storage.LocalStorageRelay = try .create(allocator, try profile.scope.of(storage.UserAgentStorage), channel);
        errdefer local_storage.destroy();
        const asked: *permissions.PermissionRelay = try .create(allocator, try profile.scope.of(permissions.BrowserStore), channel);
        errdefer asked.destroy();
        const broadcast: *broadcast_away.BroadcastRelay = try .create(allocator, try profile.scope.of(broadcast_channels.Registry), channel);
        errdefer broadcast.destroy();
        const locks: *web_locks.LockRelay = try .create(allocator, try profile.scope.of(web_locks.Registry), channel);
        errdefer locks.destroy();
        const blob_urls: *blob_urls_away.BlobURLRelay = try .create(allocator, try profile.scope.of(blob_urls_away.Index), channel);
        errdefer blob_urls.destroy();
        return .{ .blob_urls = blob_urls, .web_locks = locks, .broadcast_channels = broadcast, .permissions = asked, .cookies = cookies, .network = try .create(try profile.scope.of(network.NetworkContext), jar, channel), .local_storage = local_storage };
    }

    /// Once `channel` runs no more: the page's process has gone, and what it held here is let go.
    pub fn destroy(self: Relays) void {
        self.blob_urls.destroy();
        self.web_locks.destroy();
        self.broadcast_channels.destroy();
        self.permissions.destroy();
        self.network.release();
        self.local_storage.destroy();
        self.cookies.destroy();
    }
};
