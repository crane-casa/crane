//! Who is told that a resource (resources.zig) is another one than it was, and when (GitHub #1494).
//!
//! Two ways to ask for it, by the version that a client speaks. Up to 2025-11-25: `resources/subscribe` for one address after the other, and
//! the word comes on the session's one channel (stdio, or the stream of a GET). 2026-07-28: `subscriptions/listen` names all of them, is
//! answered by `notifications/subscriptions/acknowledged`, and goes on until it is taken back; what is told on it carries its id.
//!
//! Nothing is kept for a client that does not read. A resource has been told or has not, whatever happened to it meanwhile, so what waits for a
//! client is as much as it has asked for, and never more. A page that changes all the time is told of once in `between_ms`: each word may start
//! a turn of a model.
//!
//! The watcher looks (`look`) after it has brought the session up to date, and says to the transport that there is something; the transport
//! takes it (`take`) on a thread of its own, and writes it.

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const json = std.json;
const Session = @import("session.zig").Session;
const TickClock = @import("tick_clock.zig").TickClock;
const resources = @import("resources.zig");

/// The time between two words about one resource, on the server's clock.
pub const between_ms = 1000;
/// The resources of one client: more than the pages of an agent's work have.
pub const most_resources = 100;

/// One client of the older versions, or one `subscriptions/listen`.
pub const Subscriber = struct {
    allocator: Allocator,
    /// The request's id as JSON text. Null: the client of an older version. OWNED.
    id: ?[]u8 = null,
    /// By address, OWNED, as the client has written it.
    resources: std.StringArrayHashMapUnmanaged(Subscribed) = .empty,
    /// It has asked for the list, and hears when that is another one.
    list: ?Subscribed = null,
    /// There is something to take. Read without the feed's lock.
    ready: std.atomic.Value(bool) = .init(false),
    /// It is among the feed's.
    fed: bool = false,

    const Subscribed = struct {
        name: resources.Name,
        /// `resources.state` as it was when the client was told last, or subscribed.
        known: u64,
        now: u64,
        told_ms: ?i64 = null,

        fn isNews(self: *const Subscribed) bool {
            return self.now != self.known;
        }

        fn isDue(self: *const Subscribed, now_ms: i64) bool {
            return self.isNews() and now_ms - (self.told_ms orelse return true) >= between_ms;
        }

        fn tell(self: *Subscribed, now_ms: i64) void {
            self.known = self.now;
            self.told_ms = now_ms;
        }
    };

    pub fn deinit(self: *Subscriber) void {
        invariant.assert(!self.fed, @src());
        for (self.resources.keys()) |uri| self.allocator.free(uri);
        self.resources.deinit(self.allocator);
        if (self.id) |id| self.allocator.free(id);
    }

    const News = struct {
        /// There is something to tell now.
        due: bool = false,
        /// There is something else, of which it was told a moment ago.
        later: bool = false,

        fn count(self: *News, one: *const Subscribed, now_ms: i64) void {
            if (one.isDue(now_ms)) self.due = true else if (one.isNews()) self.later = true;
        }
    };

    fn hasNews(self: *const Subscriber) bool {
        if (self.list) |*one| if (one.isNews()) return true;
        for (self.resources.values()) |*one| if (one.isNews()) return true;
        return false;
    }

    fn news(self: *const Subscriber, now_ms: i64) News {
        var all: News = .{};
        if (self.list) |*one| all.count(one, now_ms);
        for (self.resources.values()) |*one| all.count(one, now_ms);
        return all;
    }
};

pub const Feed = struct {
    /// Of the list, and of everything in its subscribers. The last lock that is taken: nothing is called under it that takes another.
    lock: std.Io.Mutex = .init,
    subscribers: std.ArrayList(*Subscriber) = .empty,
    allocator: Allocator,

    pub fn deinit(self: *Feed) void {
        invariant.assert(self.subscribers.items.len == 0, @src());
        self.subscribers.deinit(self.allocator);
    }

    fn acquire(self: *Feed) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
    }

    fn release(self: *Feed) void {
        std.Io.Threaded.mutexUnlock(&self.lock);
    }

    pub const Error = error{ OutOfMemory, NoSuchResource, TooMany };

    /// `subscriber` hears of `uri` from now on. Under the server's lock, as all that reads the session.
    pub fn subscribe(self: *Feed, session: *Session, subscriber: *Subscriber, uri: []const u8) Error!void {
        const name = resources.Name.parse(uri) orelse return error.NoSuchResource;
        if (!resources.exists(session, name)) return error.NoSuchResource;
        const state = resources.state(session, name).?;
        self.acquire();
        defer self.release();
        if (subscriber.resources.contains(uri)) return;
        if (subscriber.resources.count() == most_resources) return error.TooMany;
        try subscriber.resources.ensureUnusedCapacity(subscriber.allocator, 1);
        try self.join(subscriber);
        subscriber.resources.putAssumeCapacity(try subscriber.allocator.dupe(u8, uri), .{ .name = name, .known = state, .now = state });
    }

    /// It hears from now on when `resources/list` gives another list.
    pub fn followList(self: *Feed, session: *Session, subscriber: *Subscriber) Error!void {
        self.acquire();
        defer self.release();
        if (subscriber.list != null) return;
        try self.join(subscriber);
        subscriber.list = .{ .name = .{ .kind = .pages }, .known = session.list_state, .now = session.list_state };
    }

    fn join(self: *Feed, subscriber: *Subscriber) Error!void {
        if (subscriber.fed) return;
        try self.subscribers.append(self.allocator, subscriber);
        subscriber.fed = true;
    }

    /// `resources/unsubscribe`.
    pub fn unsubscribe(self: *Feed, subscriber: *Subscriber, uri: []const u8) void {
        self.acquire();
        defer self.release();
        const gone = subscriber.resources.fetchOrderedRemove(uri) orelse return;
        subscriber.allocator.free(gone.key);
    }

    /// `subscriber` hears nothing more, and may be freed.
    pub fn drop(self: *Feed, subscriber: *Subscriber) void {
        self.acquire();
        defer self.release();
        if (!subscriber.fed) return;
        subscriber.fed = false;
        for (self.subscribers.items, 0..) |one, i| if (one == subscriber) {
            _ = self.subscribers.orderedRemove(i);
            return;
        };
    }

    pub fn isEmpty(self: *Feed) bool {
        self.acquire();
        defer self.release();
        return self.subscribers.items.len == 0;
    }

    /// Whether somebody hears of what a page does, or has opened a subscription. A client of an older version that has asked for the list - most
    /// do as they begin - hears that it is another one when the session is used next.
    pub fn isListened(self: *Feed) bool {
        self.acquire();
        defer self.release();
        for (self.subscribers.items) |subscriber| if (subscriber.id != null or subscriber.resources.count() != 0) return true;
        return false;
    }

    /// What a look has found.
    pub const Look = struct {
        /// A subscriber that had nothing to take has something now.
        ready: bool = false,
        /// Something is to be told, and not yet: it was told of a moment ago.
        later: bool = false,
    };

    /// Compare what each has been told with what there is. Under the server's lock. The clock is read when there is something to tell and not else: most looks
    /// find nothing, and a test's clock may be set to go on after the read of the call that the test is about (tests/devtools/mcp_test_clock.zig).
    pub fn look(self: *Feed, session: *Session, clock: TickClock) Look {
        var found: Look = .{};
        var now_ms: ?i64 = null;
        self.acquire();
        defer self.release();
        for (self.subscribers.items) |subscriber| {
            if (subscriber.list) |*one| one.now = session.list_state;
            var i: usize = 0;
            while (i < subscriber.resources.count()) {
                const one = &subscriber.resources.values()[i];
                one.now = resources.state(session, one.name) orelse {
                    // Its page is closed. The list is another one with that.
                    subscriber.allocator.free(subscriber.resources.keys()[i]);
                    subscriber.resources.orderedRemoveAt(i);
                    continue;
                };
                i += 1;
            }
            if (!subscriber.hasNews()) continue;
            if (now_ms == null) now_ms = clock.nowMs();
            const news = subscriber.news(now_ms.?);
            if (news.due and !subscriber.ready.swap(true, .acq_rel)) found.ready = true;
            if (news.later) found.later = true;
        }
        return found;
    }

    /// How many hear of `page`'s document.
    pub fn readersOf(self: *Feed, page: u32) u32 {
        self.acquire();
        defer self.release();
        var count: u32 = 0;
        for (self.subscribers.items) |subscriber| for (subscriber.resources.values()) |*one| {
            if (one.name.kind == .document and one.name.page == page) count += 1;
        };
        return count;
    }

    /// The next thing to say to `subscriber`, in `arena`, and it counts as said. Null: there is nothing more for now.
    pub fn take(self: *Feed, arena: Allocator, subscriber: *Subscriber, now_ms: i64) Allocator.Error!?[]u8 {
        self.acquire();
        defer self.release();
        if (subscriber.list) |*one| if (one.isDue(now_ms)) {
            const message = try notification(arena, "notifications/resources/list_changed", subscriber.id, null);
            one.tell(now_ms);
            return message;
        };
        for (subscriber.resources.keys(), subscriber.resources.values()) |uri, *one| if (one.isDue(now_ms)) {
            const message = try notification(arena, "notifications/resources/updated", subscriber.id, uri);
            one.tell(now_ms);
            return message;
        };
        subscriber.ready.store(false, .release);
        return null;
    }
};

/// A notification of the server's own: `id`, a listen request's as JSON text, is in its `_meta`.
fn notification(arena: Allocator, method: []const u8, id: ?[]const u8, uri: ?[]const u8) Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    writeNotification(&out.writer, method, id, uri) catch return error.OutOfMemory;
    return out.written();
}

fn writeNotification(w: *std.Io.Writer, method: []const u8, id: ?[]const u8, uri: ?[]const u8) std.Io.Writer.Error!void {
    try w.print("{{\"jsonrpc\":\"2.0\",\"method\":\"{s}\"", .{method});
    if (id != null or uri != null) {
        try w.writeAll(",\"params\":{");
        if (id) |its| try w.print("\"_meta\":{{\"io.modelcontextprotocol/subscriptionId\":{s}}}", .{its});
        if (id != null and uri != null) try w.writeAll(",");
        if (uri) |its| {
            try w.writeAll("\"uri\":");
            try json.Stringify.encodeJsonString(its, .{}, w);
        }
        try w.writeAll("}");
    }
    try w.writeAll("}");
}

test "what is due does not hide what is to be told later" {
    var subscriber: Subscriber = .{ .allocator = std.testing.allocator };
    defer subscriber.deinit();
    const now = 5 * between_ms;
    for ([_][]const u8{ "crane://pages/1/console", "crane://pages/1/network" }) |uri| {
        const key = try std.testing.allocator.dupe(u8, uri);
        errdefer std.testing.allocator.free(key);
        try subscriber.resources.put(std.testing.allocator, key, .{ .name = resources.Name.parse(uri).?, .known = 1, .now = 1 });
    }
    try std.testing.expectEqual(Subscriber.News{}, subscriber.news(now));
    const console = &subscriber.resources.values()[0];
    const network = &subscriber.resources.values()[1];
    console.now = 2;
    console.told_ms = now - 1;
    try std.testing.expectEqual(Subscriber.News{ .later = true }, subscriber.news(now));
    network.now = 2;
    try std.testing.expectEqual(Subscriber.News{ .due = true, .later = true }, subscriber.news(now));
    network.tell(now);
    try std.testing.expectEqual(Subscriber.News{ .later = true }, subscriber.news(now));
    try std.testing.expectEqual(Subscriber.News{ .due = true }, subscriber.news(now + between_ms));
}
