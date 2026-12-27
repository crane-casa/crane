//! What a page shares with others, asked for over a channel (`--process-per-tab`, GitHub #691).
//!
//! Where each of crane's pages has a process of its own, the browser context's network, cookies
//! and stores are in the browser's, and a page asks for them (src/browser/shared_state.zig). Here
//! the page is the runner's, and the browser's end stands beside it: the Profile, and
//! the thread that answers from it. All that crosses between two processes crosses here, with
//! both ends in one: what a file finds is the channel's or an end's, and no process start's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const browser = @import("browser");
const ipc = @import("ipc");
const platform = @import("platform");
const Away = browser.shared_state.Away;
const Relays = browser.shared_state.Relays;

pub const supported = platform.capabilities.page_processes != .unsupported;

pub const BrowserSideEnd = struct {
    allocator: Allocator,
    /// What BrowserConfig.away is given.
    away: Away,
    relays: Relays,
    page: *ipc.Channel,
    other: *ipc.Channel,
    threads: [2]std.Thread,

    /// From `profile`, which outlives this, its network configured as `config` says.
    pub fn start(allocator: Allocator, profile: *browser.Profile, config: browser.BrowserConfig) !*BrowserSideEnd {
        try profile.configureNetwork(config);
        const self = try allocator.create(BrowserSideEnd);
        errdefer allocator.destroy(self);
        const ends = try platform.newPageChannelPair();
        const other: *ipc.Channel = ipc.Channel.create(allocator, ends[0], .browser) catch |err| {
            for (ends) |end| platform.pageChannelClose(end);
            return err;
        };
        errdefer other.release();
        const page: *ipc.Channel = ipc.Channel.create(allocator, ends[1], .page) catch |err| {
            platform.pageChannelClose(ends[1]);
            return err;
        };
        errdefer page.release();
        const relays: Relays = try .create(allocator, profile, other);
        errdefer relays.destroy();
        const away: Away = try .create(allocator, page);
        errdefer away.destroy();
        self.* = .{ .allocator = allocator, .away = away, .relays = relays, .page = page, .other = other, .threads = undefined };
        self.threads[0] = try .spawn(.{}, ipc.Channel.run, .{other});
        errdefer {
            other.close();
            self.threads[0].join();
        }
        self.threads[1] = try .spawn(.{}, ipc.Channel.run, .{page});
        return self;
    }

    /// Once the Browser that asks has ended.
    pub fn stop(self: *BrowserSideEnd) void {
        self.page.close();
        for (self.threads) |thread| thread.join();
        self.away.destroy();
        self.relays.destroy();
        self.page.release();
        self.other.release();
        self.allocator.destroy(self);
    }
};
