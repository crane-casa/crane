//! What the MCP server hears between two calls of its client's (GitHub #1494).
//!
//! The server's records of a page - its console, its requests, what has happened on it - are made from DevTools events, which lie in the link's
//! queue until somebody takes them out. A tool does as it begins. Between two calls nobody did: a tool that waits had to hold the whole server
//! for as long as it waited, a client could not be told of anything, and the queue of a page that logs or polls for hours had no end.
//!
//! One thread does it now. It sleeps until a call rests, somebody listens, or `most_queued` messages lie there. Then it takes the server's lock,
//! brings the session up to date, wakes the calls that rest, and looks what there is to tell to whom (feed.zig).

const std = @import("std");
const platform = @import("platform");
const Session = @import("session.zig").Session;
const Client = @import("client.zig").Client;
const LocalLink = @import("../server.zig").LocalLink;
const Request = @import("protocol.zig").Request;
const Feed = @import("feed.zig").Feed;
const TickClock = @import("tick_clock.zig").TickClock;

const log = std.log.scoped(.mcp);

fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

pub const Watcher = struct {
    session: *Session,
    link: *LocalLink,
    clock: TickClock,
    /// Held by whoever uses the session: a message of a client's while it is handled, and this thread while it looks.
    lock: std.Io.Mutex = .init,
    /// How many wait for it.
    wanting: std.atomic.Value(u32) = .init(0),
    /// Who has subscribed to what.
    feed: Feed,
    /// Told, without any of the locks, that a subscriber has something to take. The transport's.
    teller: std.atomic.Value(?*const Teller) = .init(null),
    /// Rung for the thread.
    bell: std.atomic.Value(u32) = .init(0),
    /// Moved after each look: what a call that rests waits on.
    looked: std.atomic.Value(u32) = .init(0),
    /// How many calls rest, and listeners. With none the thread sleeps, whatever the pages do.
    interested: std.atomic.Value(u32) = .init(0),
    stopping: std.atomic.Value(bool) = .init(false),
    /// A message that was handled has moved something that a subscriber may hear of, or has changed who hears of what.
    moved: std.atomic.Value(bool) = .init(false),
    thread: ?platform.Thread = null,

    pub const Teller = struct {
        context: *anyopaque,
        run: *const fn (context: *anyopaque) void,
    };

    /// So many messages may lie in the queue while nobody is interested: as many as a busy page sends in some seconds, and little to keep.
    pub const most_queued = 1000;
    /// The shortest time between two looks: a page that speaks all the time is heard in portions.
    const between_looks_ns = 5 * std.time.ns_per_ms;
    /// The longest sleep of a call that rests: the server's clock is a test's own at times, and is read again after it.
    const longest_rest_ms = 250;

    /// `self` stays where it is until `stop`.
    pub fn start(self: *Watcher) !void {
        self.thread = try platform.spawnThread(.{ .name = .from("mcp-watcher") }, main, self);
        self.link.listen(.{ .context = self, .pushed = pushed });
    }

    /// Every call that rests goes on at once and none rests any more: the server ends.
    pub fn hurry(self: *Watcher) void {
        self.stopping.store(true, .release);
        self.wakeResting();
    }

    /// No call rests, and none begins.
    pub fn stop(self: *Watcher) void {
        self.link.listen(null);
        self.hurry();
        self.ring();
        if (self.thread) |thread| platform.joinThread(thread);
        self.thread = null;
        self.feed.deinit();
    }

    pub fn acquire(self: *Watcher) void {
        _ = self.wanting.fetchAdd(1, .acq_rel);
        defer _ = self.wanting.fetchSub(1, .acq_rel);
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
    }

    pub fn release(self: *Watcher) void {
        const moved = self.session.moved;
        self.session.moved = false;
        std.Io.Threaded.mutexUnlock(&self.lock);
        if (moved and !self.feed.isEmpty()) self.lookAtFeed();
    }

    /// The thread looks what there is to tell.
    pub fn lookAtFeed(self: *Watcher) void {
        self.moved.store(true, .release);
        self.ring();
    }

    /// Somebody wants to know of everything as it comes, until `leave`.
    pub fn attend(self: *Watcher) void {
        _ = self.interested.fetchAdd(1, .acq_rel);
        self.ring();
    }

    pub fn leave(self: *Watcher) void {
        _ = self.interested.fetchSub(1, .acq_rel);
    }

    /// Give the lock back, which the caller holds and has again afterwards, until the session has been brought up to date, or for `most_ms`. Others
    /// use the session meanwhile. The caller has attended.
    pub fn rest(self: *Watcher, most_ms: i64, idle: ?Request.Idle) error{Cancelled}!void {
        const seen = self.looked.load(.acquire);
        self.release();
        defer self.acquire();
        if (idle) |its| its.run(its.context) catch return error.Cancelled;
        if (most_ms <= 0 or self.stopping.load(.acquire)) return;
        futexIo().futexWaitTimeout(u32, &self.looked.raw, seen, .{ .duration = .{ .raw = .fromMilliseconds(@min(most_ms, longest_rest_ms)), .clock = .awake } }) catch {};
    }

    /// For a tool that waits for an answer, or for something that it looks for itself: the lock is given back until a page says
    /// something, or for `ms`, 0 for no longer than others want it.
    pub fn turns(self: *Watcher) Client.Turns {
        return .{
            .context = self,
            .give = struct {
                fn give(context: *anyopaque, ms: i64) void {
                    const watcher: *Watcher = @ptrCast(@alignCast(context));
                    // An answer that somebody hands over from here on ends the wait.
                    const moment = watcher.link.now();
                    watcher.release();
                    defer watcher.acquire();
                    if (watcher.stopping.load(.acquire)) return;
                    if (ms > 0) watcher.link.awaitMessage(moment, @as(u64, @intCast(ms)) * std.time.ns_per_ms);
                    // A lock goes to whoever is quick, and the pages may speak all the time: who waited has it first.
                    if (watcher.wanting.load(.acquire) != 0) platform.sleepThread(std.time.ns_per_ms);
                }
            }.give,
        };
    }

    /// Calls that rest look again: one of them was taken back.
    pub fn wakeResting(self: *Watcher) void {
        _ = self.looked.fetchAdd(1, .release);
        futexIo().futexWake(u32, &self.looked.raw, std.math.maxInt(u32));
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
        // Something is to be told once its time has come.
        var later = false;
        // Somebody hears of what pages do.
        var listened = false;
        while (true) {
            const seen = self.bell.load(.acquire);
            if (self.stopping.load(.acquire)) return;
            const queued = self.link.queued();
            const hears = queued >= most_queued or (queued != 0 and self.interested.load(.acquire) != 0);
            if (!hears and !self.moved.swap(false, .acq_rel) and !later) {
                futexIo().futexWaitTimeout(u32, &self.bell.raw, seen, .none) catch {};
                continue;
            }
            self.acquire();
            if (hears) self.session.catchUp() catch |err| log.warn("mcp: what the pages said was not recorded: {t}", .{err});
            const found = self.feed.look(self.session, self.clock);
            self.watchDocuments();
            if (self.feed.isListened() != listened) {
                listened = !listened;
                if (listened) self.attend() else self.leave();
            }
            self.session.moved = false;
            self.release();
            if (hears) self.wakeResting();
            if (found.ready) if (self.teller.load(.acquire)) |teller| teller.run(teller.context);
            if (found.later and !hears and later) {
                // The clock may be a test's own: it is read again soon, whatever the time is.
                futexIo().futexWaitTimeout(u32, &self.bell.raw, seen, .{ .duration = .{ .raw = .fromMilliseconds(longest_rest_ms), .clock = .awake } }) catch {};
            } else platform.sleepThread(between_looks_ns);
            later = found.later;
        }
    }

    /// A page tells of its document while somebody hears of it, and no longer. Under the lock.
    pub fn watchDocuments(self: *Watcher) void {
        for (self.session.pages.items) |page| if (!page.closed) {
            self.session.readContent(page, self.feed.readersOf(page.id)) catch |err| log.warn("mcp: page {d} was not asked to tell of its document: {t}", .{ page.id, err });
        };
    }
};
