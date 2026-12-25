//! What the MCP server hears between two calls of its client's.
//!
//! The server's records of a page - its console, its requests - are made from DevTools events, which lie in the link's queue until somebody
//! takes them out. A tool does as it begins. Between two calls nobody did, so the queue of a page that logs or polls for hours had no end.
//!
//! One thread does it now. It sleeps until somebody is interested (`attend`) in what comes, or `most_queued` messages lie there. Then it takes
//! the server's lock, and brings the session up to date.

const std = @import("std");
const platform = @import("platform");
const Session = @import("session.zig").Session;
const LocalLink = @import("../server.zig").LocalLink;

const log = std.log.scoped(.mcp);

fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

pub const Watcher = struct {
    session: *Session,
    link: *LocalLink,
    /// Held by whoever uses the session: a message of a client's while it is handled, and this thread while it looks.
    lock: std.Io.Mutex = .init,
    /// Rung for the thread.
    bell: std.atomic.Value(u32) = .init(0),
    /// How many want to know of everything as it comes. With none the thread sleeps, whatever the pages do.
    interested: std.atomic.Value(u32) = .init(0),
    stopping: std.atomic.Value(bool) = .init(false),
    thread: ?platform.Thread = null,

    /// So many messages may lie in the queue while nobody is interested: as many as a busy page sends in some seconds, and little to keep.
    pub const most_queued = 1000;
    /// The shortest time between two looks: a page that speaks all the time is heard in portions.
    const between_looks_ns = 5 * std.time.ns_per_ms;

    /// `self` stays where it is until `stop`.
    pub fn start(self: *Watcher) !void {
        self.thread = try platform.spawnThread(.{ .name = .from("mcp-watcher") }, main, self);
        self.link.listen(.{ .context = self, .pushed = pushed });
    }

    pub fn stop(self: *Watcher) void {
        self.link.listen(null);
        self.stopping.store(true, .release);
        self.ring();
        if (self.thread) |thread| platform.joinThread(thread);
        self.thread = null;
    }

    pub fn acquire(self: *Watcher) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
    }

    pub fn release(self: *Watcher) void {
        std.Io.Threaded.mutexUnlock(&self.lock);
    }

    /// Somebody wants to know of everything as it comes, until `leave`.
    pub fn attend(self: *Watcher) void {
        _ = self.interested.fetchAdd(1, .acq_rel);
        self.ring();
    }

    pub fn leave(self: *Watcher) void {
        _ = self.interested.fetchSub(1, .acq_rel);
    }

    fn ring(self: *Watcher) void {
        _ = self.bell.fetchAdd(1, .release);
        futexIo().futexWake(u32, &self.bell.raw, 1);
    }

    /// Outbound.Listener: a message joined the queue, on the thread of the page that sent it.
    fn pushed(context: *anyopaque, queued: usize) void {
        const self: *Watcher = @ptrCast(@alignCast(context));
        if (self.interested.load(.acquire) != 0 or queued % most_queued == 0) self.ring();
    }

    fn main(context: ?*anyopaque) callconv(.c) void {
        const self: *Watcher = @ptrCast(@alignCast(context.?));
        while (true) {
            const seen = self.bell.load(.acquire);
            if (self.stopping.load(.acquire)) return;
            const queued = self.link.queued();
            if (queued >= most_queued or (queued != 0 and self.interested.load(.acquire) != 0)) {
                self.acquire();
                self.session.catchUp() catch |err| log.warn("mcp: what the pages said was not recorded: {t}", .{err});
                self.release();
                platform.sleepThread(between_looks_ns);
                continue;
            }
            futexIo().futexWaitTimeout(u32, &self.bell.raw, seen, .none) catch {};
        }
    }
};
