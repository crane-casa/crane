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
const downloads = @import("html").downloads;
const Profile = @import("Profile.zig").Profile;

/// The asking ends, in a page's process.
pub const Away = struct {
    cookies: *cookiestore.CookieChannel,
    network: *network.NetworkChannel,
    downloads: *downloads.DownloadChannel,

    /// Before `channel` runs, and before there is a Browser.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!Away {
        const cookies: *cookiestore.CookieChannel = try .create(allocator, channel);
        errdefer cookies.destroy();
        const its_network: *network.NetworkChannel = try .create(allocator, channel);
        errdefer its_network.destroy();
        return .{ .cookies = cookies, .network = its_network, .downloads = try .create(allocator, channel) };
    }

    /// Once `channel` runs no more, and the Browser has ended.
    pub fn destroy(self: Away) void {
        self.downloads.destroy();
        self.network.destroy();
        self.cookies.destroy();
    }
};

/// The answering ends for one page's process, in the browser's.
pub const Relays = struct {
    cookies: *cookiestore.CookieRelay,
    network: *network.NetworkRelay,
    downloads: *downloads.DownloadRelay,

    /// Before `channel` runs. What they answer from is `profile`'s, which outlives them.
    pub fn create(allocator: Allocator, profile: *Profile, channel: *ipc.Channel) !Relays {
        const jar = try profile.scope.of(cookiestore.CookieJar);
        const cookies: *cookiestore.CookieRelay = try .create(allocator, jar, channel);
        errdefer cookies.destroy();
        const its_downloads: *downloads.DownloadRelay = try .create(allocator, try profile.scope.of(downloads.Store), channel);
        errdefer its_downloads.destroy();
        // (Last: it is counted, and nothing ends it but its last reference.)
        return .{ .cookies = cookies, .downloads = its_downloads, .network = try .create(try profile.scope.of(network.NetworkContext), jar, channel) };
    }

    /// Once `channel` runs no more: the page's process has gone, and what it held here is let go.
    pub fn destroy(self: Relays) void {
        self.network.release();
        self.downloads.destroy();
        self.cookies.destroy();
    }
};
