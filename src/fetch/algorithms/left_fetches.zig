//! What ended workers leave to their Browser: requests that outlive who asked
//! for them.
//!
//! Fetch 2.4 "terminated", step 1, ends only the records of a fetch group whose
//! request's keepalive is false. A page's others go on with the page's agent
//! (AsyncFetch.keep), which stays. A worker's agent goes with the worker, and
//! took them with it: all that waited for a connection or for the answer to
//! their preflight, and on a busy machine those that the network thread had not
//! sent yet, up to four of fifty reports of workers that closed themselves
//! (GitHub #1636).
//!
//! So they go on with the window agent of the Browser, as they are: the
//! transfer runs on where it ran, on the Browser's network thread, and the
//! window agent hears what it brings (NetworkScheduler.join), takes the fetch's
//! next step - the request that its preflight allowed - and drops the response.
//! Nothing of the worker's comes along. Such a fetch and its request are in
//! the Browser's memory from the start (AgentFetches.Leaves,
//! InternalRequest.cloneInto), no one is its client any more, and no one
//! watches it (FetchJob.leaveAgent).
//!
//! The browsers (asked 2026-12-26 with a worker that sends one request and
//! closes itself or is terminated, with a preflight, a slow one, and without):
//! Firefox 162 and Safari 27.3 delivered every request, and followed a redirect
//! too; Chrome 160 lost some, of those behind a preflight nearly all. Firefox's
//! parent process makes a worker's fetch and does not end one with keepalive
//! when its worker goes (dom/fetch/FetchParent.cpp RecvFetchOp,
//! RecvAbortFetchOp), and Safari's network process keeps the load for the
//! session (NetworkResourceLoader::abort, transferKeptAliveLoad), whoever asked
//! for it; Chrome's KeepAliveURLLoader is a document's alone (content/browser/
//! loader/keep_alive_url_loader.h).
//!
//! What they may hold: all that ended workers left, waiting here or taken up
//! and not over, is one fetch group of the Browser's, with Fetch's own limit of
//! 64 KiB (HTTP-network-or-cache fetch, step 8.10.5) - here for the requests
//! with their URLs and headers, for a page can start and end workers for ever.
//! One past it ends with its worker, and so does any where the Browser has no
//! window agent any more. And no one lives longer than any other request whose
//! client is gone: AgentFetches.kept_limit_ms.

const std = @import("std");
const AsyncFetch = @import("async_fetch.zig").AsyncFetch;
const InternalRequest = @import("../internal/request.zig").InternalRequest;
const NetworkContext = @import("../network/network_context.zig").NetworkContext;
const Waker = @import("../network/scheduler.zig").Waker;

/// A Browser's window agent's: what its workers have left and it has not taken
/// up yet. Listed in the Browser's network context, where the workers find it
/// from their own threads; the context's `leaving` guards the fields up to
/// `waiting`.
pub const LeftFetches = struct {
    /// Null until `open`, and after `close`.
    network: ?*NetworkContext = null,
    /// The Browser as its workers name it: its scope's address, which nothing
    /// here follows.
    browser: ?*const anyopaque = null,
    /// The window agent's loop. BORROWED from its scheduler until `close`.
    waker: *Waker = undefined,
    /// The next Browser's, of a context that a Profile's Browsers share.
    next: ?*LeftFetches = null,
    /// In the order they were left, in the context's memory.
    list: std.ArrayListUnmanaged(*AsyncFetch) = .empty,
    /// What those in `list` hold, and those that the window agent has taken up
    /// and that are not over (`over`).
    bytes: usize = 0,
    /// How many are in `list`: what the window agent asks at each turn.
    waiting: std.atomic.Value(u32) = .init(0),

    pub const limit: usize = 64 * 1024;

    /// From here on the workers of `browser` leave theirs here, and wake
    /// `waker` with it.
    pub fn open(self: *LeftFetches, network: *NetworkContext, browser: *const anyopaque, waker: *Waker) void {
        lock(network);
        defer unlock(network);
        self.* = .{ .network = network, .browser = browser, .waker = waker, .next = network.left_fetches };
        network.left_fetches = self;
    }

    /// `take` for the last time: nobody leaves anything here from now on.
    pub fn close(self: *LeftFetches) std.ArrayListUnmanaged(*AsyncFetch) {
        const network = self.network orelse return .empty;
        lock(network);
        defer unlock(network);
        var link: *?*LeftFetches = &network.left_fetches;
        while (link.*) |one| : (link = &one.next) {
            if (one != self) continue;
            link.* = self.next;
            break;
        }
        const list = self.list;
        self.* = .{};
        return list;
    }

    /// On the thread of a worker of `browser`, whose agent has ended but for
    /// `going` (AsyncFetch.leaveAgent): they are the window agent's from here
    /// on, or they end.
    pub fn leave(network: *NetworkContext, browser: ?*const anyopaque, going: []const *AsyncFetch) void {
        lock(network);
        defer unlock(network);
        const to = of(network, browser, going[0].allocator);
        var left = false;
        // The others end before the window agent can look into the port that
        // they had with one that goes on (NetworkScheduler.part).
        for (going) |fetch| {
            if (to) |one| if (one.takesIn(network, fetch)) {
                left = true;
                continue;
            };
            fetch.endLeft();
        }
        if (left) to.?.waker.wake();
    }

    /// Where the workers of `browser` leave theirs, which are in `memory`. A
    /// worker that a Profile shares among its Browsers is no Browser's, and its
    /// requests are in the Profile's memory, as the context is: any of the
    /// Browsers will do. Another's go with its own Browser's memory.
    fn of(network: *NetworkContext, browser: ?*const anyopaque, memory: std.mem.Allocator) ?*LeftFetches {
        var at = network.left_fetches;
        while (at) |one| : (at = one.next) {
            if (one.browser == browser) return one;
        }
        if (memory.ptr != network.allocator.ptr or memory.vtable != network.allocator.vtable) return null;
        return network.left_fetches;
    }

    fn takesIn(self: *LeftFetches, network: *NetworkContext, fetch: *AsyncFetch) bool {
        if (self.bytes + fetch.left_bytes > limit) return false;
        self.list.append(network.allocator, fetch) catch return false;
        self.bytes += fetch.left_bytes;
        self.waiting.store(@intCast(self.list.items.len), .release);
        return true;
    }

    /// What was left since the window agent last looked, which takes it up. The
    /// list is the caller's, in the context's memory.
    pub fn take(self: *LeftFetches) std.ArrayListUnmanaged(*AsyncFetch) {
        const network = self.network orelse return .empty;
        lock(network);
        defer unlock(network);
        const list = self.list;
        self.list = .empty;
        self.waiting.store(0, .release);
        return list;
    }

    /// One that the window agent has taken up is over, which held `bytes`.
    pub fn over(self: *LeftFetches, bytes: usize) void {
        const network = self.network orelse return;
        lock(network);
        defer unlock(network);
        self.bytes -= bytes;
    }

    /// What `request` holds: its body, its headers and its URLs.
    pub fn bytesOf(request: *const InternalRequest) usize {
        var bytes: usize = if (request.body) |body| switch (body) {
            .bytes => |given| given.len,
            .body => |own| own.data.items.len,
        } else 0;
        for (request.url_list.items) |url| bytes += url.len;
        for (request.header_list.entries.items) |header| bytes += header.name.len + header.value.len;
        return bytes;
    }

    fn lock(network: *NetworkContext) void {
        std.Io.Threaded.mutexLockUncancelable(&network.leaving);
    }

    fn unlock(network: *NetworkContext) void {
        std.Io.Threaded.mutexUnlock(&network.leaving);
    }
};
