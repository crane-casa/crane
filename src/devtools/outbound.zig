//! A connection's outbound FIFO, and a session's link to it.
//!
//! Everything a session sends - responses and events - is produced on the
//! thread of the target it belongs to (the devtools thread for the browser
//! target and tab targets, a Browser's thread for page targets) and appended
//! here; the connection's writer thread takes the messages in order and
//! writes them (tmp/plans/cdp-part1-design.md 2.2: "per-session order is
//! production order"). Chrome does the same through DevToolsSession's
//! client, which posts each message to the IO thread's socket in order
//! (content/browser/devtools/devtools_http_handler.cc, SendOverWebSocket).
//!
//! Both are reference counted: a Browser thread may still hold a session's
//! link after the connection has gone; what it sends then is dropped.
//!
//! What waits for a client that does not read is counted (GitHub #1872). What it
//! asked for - the answers, and a heap snapshot, which comes in pieces before
//! its answer - always goes out, however large it is and however slowly it is
//! read: there is as much of it as the client wanted, and while more than
//! `limit` bytes wait it is not heard, so that it wants no more
//! (`waitForRoom`). What it is told beside that has no end but the page's: a
//! client that lets more than `limit` of it wait has stopped reading. Its
//! connection is over then: what waits is let go at once, and the writer says
//! why, if the client reads again (`Next.overrun`).
//!
//! Chrome bounds what waits as well, by 256 MB for all of a connection, and
//! drops each message that finds no room (`kSendBufferSizeForDevTools` in
//! devtools_http_handler.cc, HttpConnection::QueuedWriteIOBuffer::Append;
//! measured with Chrome 160): the client reads on later and never learns that
//! an answer or an event is missing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dom = @import("dom");
const runtime = @import("runtime");
const NetworkRequest = @import("fetch").network.NetworkRequest;

fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// One queued write.
pub const Item = struct {
    /// OWNED (allocated with the queue's allocator).
    bytes: []u8,
    kind: Kind,

    pub const Kind = enum {
        /// A protocol message: the writer frames it for its transport (a
        /// WebSocket text frame, or the pipe's NUL terminator).
        message,
        /// Bytes written as they are (an HTTP response, a control frame).
        raw,
    };
};

/// What the writer finds (`Outbound.next`).
pub const Next = union(enum) {
    /// One at least, oldest first; OWNED by the writer.
    items: []Item,
    /// Closed, or finished with nothing left to write: the writer stops.
    ended,
    /// The client does not read what it is sent, and nothing waits for it any
    /// more: the writer says so, and stops.
    overrun,
};

/// What `takeAll` found besides the items.
pub const State = struct {
    /// Closed: the items were dropped; the writer stops.
    closed: bool,
    /// Finishing: write what was taken, then stop once nothing is left.
    finishing: bool,
};

/// Whether a client asked for `message`: an answer, or a piece of a heap
/// snapshot, all of which come before the answer to the command that took it.
fn askedFor(message: []const u8) bool {
    return SessionLink.responseId(message) != null or std.mem.startsWith(u8, message, "{\"method\":\"HeapProfiler.addHeapSnapshotChunk\"");
}

/// A connection's outbound messages, oldest first. Any thread may push; one
/// thread (the connection's writer) takes.
pub const Outbound = struct {
    /// Thread-safe: messages are made on one thread and freed on another.
    allocator: Allocator,
    mutex: std.Io.Mutex = .init,
    queue: std.Deque(Item) = .empty,
    /// The bytes that wait in `queue`, and those of them that nobody asked for.
    waiting: usize = 0,
    told: usize = 0,
    /// See above; null: this client's queue has no end (`LocalLink`, whose
    /// watcher empties it).
    limit: ?usize = null,
    /// The client does not read: pushes are dropped from then on.
    overrun: bool = false,
    /// Rung once at the overrun, on the thread that found it and under the
    /// queue's lock. Whoever is rung is there until `close` or `finish` has
    /// returned.
    on_overrun: ?Bell = null,
    /// Set when the connection ends: pushes are dropped from then on.
    closed: bool = false,
    /// Set by `finish`: what is queued is written, later pushes dropped.
    finishing: bool = false,
    refs: std.atomic.Value(u32) = .init(1),
    /// Bumped by every push, `finish` and `close`: the futex word the writer
    /// waits on.
    wake: std.atomic.Value(u32) = .init(0),
    /// Who waits on it, or is about to: with nobody there, nobody is woken. A
    /// page says forty things to its client while the writer is at work.
    sleepers: std.atomic.Value(u32) = .init(0),
    /// Bumped when no more than `limit` waits any more, and by all that ends the
    /// connection: the futex word of `waitForRoom`.
    room: std.atomic.Value(u32) = .init(0),
    /// Who hears of each push (`listen`).
    listener: ?Listener = null,

    pub const Bell = struct {
        context: *anyopaque,
        ring: *const fn (context: *anyopaque) void,
    };

    /// Told of each message that joins the queue, with how many are in it then,
    /// on the thread that pushed it and under the queue's lock: it rings a bell
    /// and nothing else. The MCP server's queue has one, since nobody empties it
    /// between two of its client's calls (mcp/watcher.zig).
    pub const Listener = struct {
        context: *anyopaque,
        pushed: *const fn (context: *anyopaque, queued: usize) void,
    };

    pub fn create(allocator: Allocator) Allocator.Error!*Outbound {
        const self = try allocator.create(Outbound);
        self.* = .{ .allocator = allocator };
        return self;
    }

    pub fn retain(self: *Outbound) *Outbound {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *Outbound) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        self.free(&self.queue);
        self.allocator.destroy(self);
    }

    fn free(self: *Outbound, items: *std.Deque(Item)) void {
        while (items.popFront()) |item| self.allocator.free(item.bytes);
        items.deinit(self.allocator);
    }

    /// Append a protocol message, which the queue OWNS from here (allocated
    /// with `allocator`). Dropped, and freed, once the connection is closing.
    pub fn push(self: *Outbound, message: []u8) void {
        self.pushItem(.{ .bytes = message, .kind = .message });
    }

    /// Append bytes written as they are (OWNED, as `push`).
    pub fn pushRaw(self: *Outbound, bytes: []u8) void {
        self.pushItem(.{ .bytes = bytes, .kind = .raw });
    }

    fn pushItem(self: *Outbound, item: Item) void {
        self.pushItemUnless(null, item);
    }

    /// `push` for a session's link (`SessionLink.send`): dropped, and freed,
    /// once `ended` is set too. Read under the queue's lock, which
    /// `SessionLink.end` sets it under, so the message is queued before
    /// anything the ending thread queues after the end, or not at all
    /// (GH #613: an answer queued after its session's detachedFromTarget).
    fn pushLinked(self: *Outbound, ended: *const std.atomic.Value(bool), message: []u8) void {
        self.pushItemUnless(ended, .{ .bytes = message, .kind = .message });
    }

    fn pushItemUnless(self: *Outbound, ended: ?*const std.atomic.Value(bool), item: Item) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        const link_ended = if (ended) |flag| flag.load(.acquire) else false;
        if (self.closed or self.finishing or self.overrun or link_ended) {
            std.Io.Threaded.mutexUnlock(&self.mutex);
            self.allocator.free(item.bytes);
            return;
        }
        const asked_for = askedFor(item.bytes);
        // Counted before the message joins: one goes out whatever its size.
        if (self.limit) |limit| if (!asked_for and self.told > limit) {
            self.allocator.free(item.bytes);
            return self.endUnread();
        };
        self.queue.pushBack(self.allocator, item) catch {
            std.Io.Threaded.mutexUnlock(&self.mutex);
            // Out of memory: the message is lost, as a write that failed is.
            self.allocator.free(item.bytes);
            return;
        };
        self.waiting += weight(item);
        if (!asked_for) self.told += weight(item);
        if (self.listener) |listener| listener.pushed(listener.context, self.queue.len);
        std.Io.Threaded.mutexUnlock(&self.mutex);
        self.wakeWriter();
    }

    /// What an item takes while it waits.
    fn weight(item: Item) usize {
        return item.bytes.len + @sizeOf(Item);
    }

    /// The reader, with a command of the client's: block until no more than
    /// `limit` waits for the client. Meanwhile its next commands lie in the
    /// system's buffers, and in its own. False: the connection is ending, and
    /// nothing more is heard.
    pub fn waitForRoom(self: *Outbound) bool {
        while (true) {
            const seen = self.room.load(.acquire);
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            const over = self.closed or self.finishing or self.overrun;
            const has_room = self.waiting <= self.limit orelse std.math.maxInt(usize);
            std.Io.Threaded.mutexUnlock(&self.mutex);
            if (over or has_room) return !over;
            futexIo().futexWaitTimeout(u32, &self.room.raw, seen, .none) catch {};
        }
    }

    fn wakeReader(self: *Outbound) void {
        _ = self.room.fetchAdd(1, .release);
        futexIo().futexWake(u32, &self.room.raw, 1);
    }

    /// Under the lock, which it gives back: the client does not read, so what
    /// waits for it goes, whoever rings hears of it, and the writer too.
    fn endUnread(self: *Outbound) void {
        self.overrun = true;
        var dropped = self.emptied();
        if (self.on_overrun) |bell| bell.ring(bell.context);
        std.Io.Threaded.mutexUnlock(&self.mutex);
        self.free(&dropped);
        self.wakeWriter();
        self.wakeReader();
    }

    /// Under the lock: the items that waited, for the caller to free after it.
    fn emptied(self: *Outbound) std.Deque(Item) {
        defer self.queue = .empty;
        self.waiting = 0;
        self.told = 0;
        return self.queue;
    }

    /// Tell `listener` of each push from now on (null: nobody). None is told any
    /// more once this has returned.
    pub fn listen(self: *Outbound, listener: ?Listener) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        self.listener = listener;
    }

    /// How many messages wait.
    pub fn queued(self: *Outbound) usize {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return self.queue.len;
    }

    /// Whoever waits for something to take looks again (`waitSince`).
    pub fn wakeAll(self: *Outbound) void {
        self.wakeSleepers(std.math.maxInt(u32));
    }

    fn wakeWriter(self: *Outbound) void {
        self.wakeSleepers(1);
    }

    /// The word changes first, then the sleepers are read; whoever goes to sleep
    /// is among them first, then the system compares the word (`sleep`). So one of
    /// the two sees the other, whichever comes first.
    fn wakeSleepers(self: *Outbound, most: u32) void {
        _ = self.wake.fetchAdd(1, .seq_cst);
        if (self.sleepers.load(.seq_cst) != 0) futexIo().futexWake(u32, &self.wake.raw, most);
    }

    /// Until `wake` is another than `seen`, or `timeout` has gone by.
    fn sleep(self: *Outbound, seen: u32, timeout: std.Io.Timeout) void {
        _ = self.sleepers.fetchAdd(1, .seq_cst);
        defer _ = self.sleepers.fetchSub(1, .seq_cst);
        futexIo().futexWaitTimeout(u32, &self.wake.raw, seen, timeout) catch {};
    }

    /// The writer: the oldest messages, or why there is none any more; waits
    /// until there is one or the other. As many as `into` has room for and as come
    /// to no more than `most_bytes`, but one whatever its size: what the writer
    /// holds is what a client that has stopped reading keeps for good.
    pub fn next(self: *Outbound, into: []Item, most_bytes: usize) Next {
        while (true) {
            const seen = self.wake.load(.acquire);
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            const found: ?Next = if (self.closed) .ended else if (self.overrun) .overrun else if (self.popFew(into, most_bytes)) |items| .{ .items = items } else if (self.finishing) .ended else null;
            std.Io.Threaded.mutexUnlock(&self.mutex);
            if (found) |what| return what;
            self.sleep(seen, .none);
        }
    }

    /// Under the lock.
    fn popFew(self: *Outbound, into: []Item, most_bytes: usize) ?[]Item {
        var count: usize = 0;
        var bytes: usize = 0;
        while (count < into.len) : (count += 1) {
            const oldest = self.queue.front() orelse break;
            if (count != 0 and bytes + oldest.bytes.len > most_bytes) break;
            bytes += oldest.bytes.len;
            into[count] = self.pop().?;
        }
        return if (count == 0) null else into[0..count];
    }

    /// Under the lock: the oldest item, and the room of a queue that was long.
    fn pop(self: *Outbound) ?Item {
        const item = self.queue.popFront() orelse return null;
        const had_room = self.waiting <= self.limit orelse std.math.maxInt(usize);
        self.waiting -= weight(item);
        if (!had_room and self.waiting <= self.limit.?) self.wakeReader();
        if (!askedFor(item.bytes)) self.told -= weight(item);
        if (self.queue.len == 0 and self.queue.buffer.len > 1024) {
            self.queue.deinit(self.allocator);
            self.queue = .empty;
        }
        return item;
    }

    /// The client's own thread, which writes nothing (`LocalLink`): move every
    /// queued item into `out` (in order; the caller owns them) and say whether
    /// the queue is closing.
    pub fn takeAll(self: *Outbound, out: *std.ArrayList(Item)) Allocator.Error!State {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        try out.ensureUnusedCapacity(self.allocator, self.queue.len);
        while (self.pop()) |item| out.appendAssumeCapacity(item);
        return .{ .closed = self.closed, .finishing = self.finishing };
    }

    /// With nothing to take (`takeAll`): block until a push, `finish`,
    /// `close`, or `timeout_ns` (null: none). Spurious returns are allowed.
    pub fn wait(self: *Outbound, timeout_ns: ?u64) void {
        self.waitSince(self.wake.load(.acquire), timeout_ns);
    }

    /// `wait`, which returns at once if anything has been pushed, or everybody been woken, since `wake` was `seen`.
    pub fn waitSince(self: *Outbound, seen: u32, timeout_ns: ?u64) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        const ready = self.queue.len != 0 or self.closed or self.finishing;
        std.Io.Threaded.mutexUnlock(&self.mutex);
        if (ready) return;
        const timeout: std.Io.Timeout = if (timeout_ns) |ns| .{ .duration = .{
            .raw = .fromNanoseconds(ns),
            .clock = .awake,
        } } else .none;
        self.sleep(seen, timeout);
    }

    /// Write what is queued, then end (an HTTP response, a Browser.close
    /// reply before the process ends). Later pushes are dropped.
    pub fn finish(self: *Outbound) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        self.finishing = true;
        std.Io.Threaded.mutexUnlock(&self.mutex);
        self.wakeWriter();
        self.wakeReader();
    }

    /// The connection ended: drop what is queued and every later push.
    pub fn close(self: *Outbound) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        self.closed = true;
        var dropped = self.emptied();
        std.Io.Threaded.mutexUnlock(&self.mutex);
        self.free(&dropped);
        self.wakeWriter();
        self.wakeReader();
    }

    /// Whether nothing more will be written: closed, or its client does not read.
    pub fn isOver(self: *Outbound) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return self.closed or self.overrun;
    }

    pub fn isClosed(self: *Outbound) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return self.closed;
    }
};

/// What a session sends through: its connection's FIFO and its id (empty for
/// the browser session, which messages name by leaving "sessionId" out).
/// Reference counted, so a `Reply` kept by a handler stays valid after the
/// session has ended - its answer is then dropped.
pub const SessionLink = struct {
    allocator: Allocator,
    outbound: *Outbound,
    id_buffer: [32]u8 = undefined,
    id_len: u8 = 0,
    /// Set when the session detaches: nothing more is sent.
    ended: std.atomic.Value(bool) = .init(false),
    /// True only for an in-process client (`LocalLink`: Crane's MCP server);
    /// never set for WebSocket or pipe CDP clients.
    is_local: bool = false,
    refs: std.atomic.Value(u32) = .init(1),
    /// A page half's link (GH #420): the ids of the commands the devtools
    /// thread sent through it that have no answer yet, in the order they
    /// were sent (`expect`), each forgotten when its answer passes `send`.
    /// What is left when the page's renderer crashes is Chrome's
    /// DevToolsSession pending_messages_ at RenderProcessExited: answered
    /// "Target crashed" when the tab is reloaded (devtools_session.cc
    /// ClearPendingMessages). Under `expect_lock`; empty unless `tracks`.
    tracks: bool = false,
    expect_lock: std.Io.Mutex = .init,
    expected: std.ArrayListUnmanaged(i64) = .empty,
    /// There was no memory for one of them, once. Under the same lock.
    is_not_all: bool = false,
    /// A page half's: its session has sessions on workers, which end on the devtools thread as
    /// the page is left. Written there.
    has_workers: std.atomic.Value(bool) = .init(false),
    /// How many news of its page have to be heard by the devtools thread before anything more goes
    /// out through this link (`hold`), and what waits for that, in order. Written under `hold_lock`.
    holds: std.atomic.Value(u32) = .init(0),
    hold_lock: std.Io.Mutex = .init,
    held: std.ArrayListUnmanaged([]u8) = .empty,
    /// The texts of those among them that may be asked of another page, as they came. The client's navigations: Chrome's browser carries those
    /// out, and a page that goes before it has answered one takes none with it (Server.rendererCrashed). And of a page in a process of its own
    /// each: its tab may go on in another one without it (Server.leaveUnseen). OWNED, under the same lock.
    texts: std.ArrayListUnmanaged(Text) = .empty,
    /// In a page's process (GitHub #691): what is sent goes to the browser's, which has
    /// the connection. Null: `outbound` takes it.
    away: ?Away = null,
    /// A page half's, while it is attached (`speakFor`): its Browser's, and that one's thread, to
    /// which alone it is there as long as it is set. BORROWED.
    speaks_for: std.atomic.Value(?*runtime.BrowserScope) = .init(null),
    speaks_on: std.Thread.Id = undefined,

    /// `place`: of all commands that the server has given to pages, the how manieth. `navigates`: it takes its tab elsewhere.
    pub const Text = struct { id: i64, raw: []u8, place: u64 = 0, navigates: bool = true };

    /// The other process, and what it knows this session by.
    pub const Away = struct {
        context: *anyopaque,
        line: u64,
        /// BORROWED for the call. Any thread.
        say: *const fn (context: *anyopaque, line: u64, message: []const u8) void,
        /// The other process answers Network.getCookies `command` for `urls`: the cookies
        /// are there. BORROWED for the call.
        cookies_of: *const fn (context: *anyopaque, line: u64, command: i64, urls: []const []const u8, top_level_url: ?[]const u8) void,
        /// `say`, of the event of a request that is held, which the jar's cookies go with: the
        /// other process has them (paused_cookies.zig). BORROWED for the call.
        say_paused: *const fn (context: *anyopaque, line: u64, message: []const u8, waiting: *const NetworkRequest) void,
        /// The other process has the network, and tells the session what goes over it.
        hears_network: *const fn (context: *anyopaque, line: u64, hears: bool) void,
        /// `hold` and `letGo`: the other process knows whether the session has sessions on workers, and holds
        /// what this one says from here on.
        hold: *const fn (context: *anyopaque, line: u64, holds: bool) void,
        /// The request of the interception job `job`, which this session held, went with its worker, and this process may go
        /// too: the other answers what the client still decides of it (fetch_interception.BrowserInterceptor.aborted). Any
        /// thread.
        aborted: *const fn (context: *anyopaque, line: u64, job: u64) void,
    };

    /// The session's Network domain was enabled, or disabled.
    pub fn hearNetwork(self: *const SessionLink, hears: bool) void {
        if (self.away) |away| away.hears_network(away.context, away.line, hears);
    }

    pub fn create(allocator: Allocator, outbound: *Outbound, session_id: []const u8) Allocator.Error!*SessionLink {
        std.debug.assert(session_id.len <= 32);
        const self = try allocator.create(SessionLink);
        self.* = .{ .allocator = allocator, .outbound = outbound.retain() };
        @memcpy(self.id_buffer[0..session_id.len], session_id);
        self.id_len = @intCast(session_id.len);
        return self;
    }

    pub fn retain(self: *SessionLink) *SessionLink {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *SessionLink) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        self.expected.deinit(self.allocator);
        for (self.texts.items) |text| self.allocator.free(text.raw);
        self.texts.deinit(self.allocator);
        for (self.held.items) |message| self.allocator.free(message);
        self.held.deinit(self.allocator);
        self.outbound.release();
        self.allocator.destroy(self);
    }

    pub fn sessionId(self: *const SessionLink) []const u8 {
        return self.id_buffer[0..self.id_len];
    }

    /// The Browser's thread: what is sent from here on is what a page of `scope`'s Browser says or
    /// does; null: no more, before that Browser ends.
    pub fn speakFor(self: *SessionLink, scope: ?*runtime.BrowserScope) void {
        if (scope != null) self.speaks_on = std.Thread.getCurrentId();
        self.speaks_for.store(scope, .release);
    }

    /// Send `message` (OWNED, allocated with `allocator`) unless the
    /// session has ended. A tracking link forgets the id a response answers
    /// (`expected`); an ended link forgets nothing.
    pub fn send(self: *SessionLink, message: []u8) void {
        self.sendAbout(message, null);
    }

    /// `send` of a Fetch.requestPaused, whose request is `waiting`.
    pub fn sendPaused(self: *SessionLink, message: []u8, waiting: *const NetworkRequest) void {
        // (In one process they are in the event, as a client's own always are.)
        self.sendAbout(message, if (waiting.cookies != null and !waiting.cookie_given) waiting else null);
    }

    fn sendAbout(self: *SessionLink, message: []u8, waiting: ?*const NetworkRequest) void {
        if (self.ended.load(.acquire)) {
            self.allocator.free(message);
            return;
        }
        // Who hears it may ask a page of another thread, or of another process, for what this one has
        // written to localStorage by now, and its task may go on for long. (Chrome's and Safari's
        // pages send each write as it is made, Firefox's once the task ends.)
        if (self.speaks_for.load(.acquire)) |scope| if (self.speaks_on == std.Thread.getCurrentId()) dom.storage_checkpoint.flushIn(scope);
        if (self.away) |away| {
            defer self.allocator.free(message);
            return if (waiting) |request| away.say_paused(away.context, away.line, message, request) else away.say(away.context, away.line, message);
        }
        if (self.tracks) if (responseId(message)) |id| {
            _ = self.answered(id);
        };
        if (self.holds.load(.acquire) != 0 and self.keep(message)) return;
        self.outbound.pushLinked(&self.ended, message);
    }

    /// The page's thread: what it sends from here on waits until `letGo`, which the news of the same moment
    /// brings once the devtools thread has heard it. That thread and the page's queue side by side, and
    /// what the one says of a commit comes before what the other says of the new page
    /// (GitHub #1967). Once for each such news.
    pub fn hold(self: *SessionLink) void {
        if (self.away) |away| return away.hold(away.context, away.line, true);
        std.Io.Threaded.mutexLockUncancelable(&self.hold_lock);
        defer std.Io.Threaded.mutexUnlock(&self.hold_lock);
        _ = self.holds.fetchAdd(1, .acq_rel);
    }

    /// `hold` is over: with the last one what has waited goes out. Any thread.
    pub fn letGo(self: *SessionLink) void {
        if (self.away) |away| return away.hold(away.context, away.line, false);
        std.Io.Threaded.mutexLockUncancelable(&self.hold_lock);
        defer std.Io.Threaded.mutexUnlock(&self.hold_lock);
        const holds = self.holds.load(.monotonic);
        // (`end` let go before.)
        if (holds == 0) return;
        if (holds == 1) self.sendHeld();
        self.holds.store(holds - 1, .release);
    }

    /// `hold_lock` held.
    fn sendHeld(self: *SessionLink) void {
        for (self.held.items) |message| self.outbound.pushLinked(&self.ended, message);
        self.held.clearAndFree(self.allocator);
    }

    /// Whether `message` waits now, taken.
    fn keep(self: *SessionLink, message: []u8) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.hold_lock);
        defer std.Io.Threaded.mutexUnlock(&self.hold_lock);
        if (self.holds.load(.monotonic) == 0) return false;
        self.held.append(self.allocator, message) catch {
            // No memory to wait with: it goes out behind what has waited so far.
            self.sendHeld();
            self.outbound.pushLinked(&self.ended, message);
        };
        return true;
    }

    /// Any thread, before the command goes to whoever answers it: `id`
    /// awaits its answer on this link. A no-op unless `tracks`. False when
    /// there was no memory to note it (the command is answered as ever; a
    /// crash then leaves it unanswered).
    pub fn expect(self: *SessionLink, id: i64) bool {
        if (!self.tracks) return true;
        std.Io.Threaded.mutexLockUncancelable(&self.expect_lock);
        defer std.Io.Threaded.mutexUnlock(&self.expect_lock);
        self.expected.append(self.allocator, id) catch {
            self.is_not_all = true;
            return false;
        };
        return true;
    }

    /// `expect`, for `text`, whose `raw` is BORROWED. (With no memory for it a crash leaves it as
    /// it leaves the rest.)
    pub fn expectText(self: *SessionLink, text: Text) void {
        if (!self.expect(text.id) or !self.tracks) return;
        std.Io.Threaded.mutexLockUncancelable(&self.expect_lock);
        defer std.Io.Threaded.mutexUnlock(&self.expect_lock);
        var own = text;
        own.raw = self.allocator.dupe(u8, text.raw) catch return;
        self.texts.append(self.allocator, own) catch self.allocator.free(own.raw);
    }

    /// The first navigation that has no answer yet, as it came: the caller's (`allocator`).
    pub fn takeNavigation(self: *SessionLink) ?[]u8 {
        std.Io.Threaded.mutexLockUncancelable(&self.expect_lock);
        defer std.Io.Threaded.mutexUnlock(&self.expect_lock);
        for (self.texts.items, 0..) |text, i| if (text.navigates) return self.takeTextAt(i).raw;
        return null;
    }

    /// The first text of all that have no answer yet: the caller's (`allocator`).
    pub fn takeText(self: *SessionLink) ?Text {
        std.Io.Threaded.mutexLockUncancelable(&self.expect_lock);
        defer std.Io.Threaded.mutexUnlock(&self.expect_lock);
        return if (self.texts.items.len == 0) null else self.takeTextAt(0);
    }

    /// (Under `expect_lock`.)
    fn takeTextAt(self: *SessionLink, at: usize) Text {
        const text = self.texts.orderedRemove(at);
        if (std.mem.indexOfScalar(i64, self.expected.items, text.id)) |i| _ = self.expected.orderedRemove(i);
        return text;
    }

    /// `id` has its answer, through this link or elsewhere. False: it was not awaited, or had one. (True of any where
    /// one could not be noted: `expect`.)
    pub fn answered(self: *SessionLink, id: i64) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.expect_lock);
        defer std.Io.Threaded.mutexUnlock(&self.expect_lock);
        for (self.texts.items, 0..) |text, i| if (text.id == id) {
            self.allocator.free(text.raw);
            _ = self.texts.orderedRemove(i);
            break;
        };
        for (self.expected.items, 0..) |e, i| if (e == id) {
            _ = self.expected.orderedRemove(i);
            return true;
        };
        return self.is_not_all;
    }

    /// The ids still awaiting an answer, in the order they were expected,
    /// moved to `out` (allocated with `allocator`); none are left here.
    pub fn takeExpected(self: *SessionLink, allocator: Allocator, out: *std.ArrayListUnmanaged(i64)) Allocator.Error!void {
        std.Io.Threaded.mutexLockUncancelable(&self.expect_lock);
        defer std.Io.Threaded.mutexUnlock(&self.expect_lock);
        try out.appendSlice(allocator, self.expected.items);
        self.expected.clearRetainingCapacity();
    }

    /// The id of the response `message` is - Crane's encoders and V8's
    /// inspector both write a response's "id" first - or null for an event.
    pub fn responseId(message: []const u8) ?i64 {
        const prefix = "{\"id\":";
        if (!std.mem.startsWith(u8, message, prefix)) return null;
        var stop: usize = prefix.len;
        if (stop < message.len and message[stop] == '-') stop += 1;
        while (stop < message.len and std.ascii.isDigit(message[stop])) stop += 1;
        return std.fmt.parseInt(i64, message[prefix.len..stop], 10) catch null;
    }

    /// Nothing more is sent. Set under the queue's lock, where `send`
    /// reads it as it queues: a message another thread sends is queued
    /// before what this thread queues after the end - the detachedFromTarget
    /// that follows a page half's end - or dropped (GH #613). What waits
    /// (`hold`) was sent before.
    pub fn end(self: *SessionLink) void {
        {
            std.Io.Threaded.mutexLockUncancelable(&self.hold_lock);
            defer std.Io.Threaded.mutexUnlock(&self.hold_lock);
            self.sendHeld();
            self.holds.store(0, .release);
        }
        std.Io.Threaded.mutexLockUncancelable(&self.outbound.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.outbound.mutex);
        self.ended.store(true, .release);
    }
};

test "what a link sends while it is held comes behind what others send, in order, and at its end at the latest" {
    const allocator = std.testing.allocator;
    const out = try Outbound.create(allocator);
    defer out.release();
    const half = try SessionLink.create(allocator, out, "S");
    defer half.release();
    const session = try SessionLink.create(allocator, out, "S");
    defer session.release();
    half.send(try allocator.dupe(u8, "1"));
    half.hold();
    half.hold();
    half.send(try allocator.dupe(u8, "4"));
    session.send(try allocator.dupe(u8, "2"));
    half.letGo();
    half.send(try allocator.dupe(u8, "5"));
    session.send(try allocator.dupe(u8, "3"));
    half.letGo();
    half.send(try allocator.dupe(u8, "6"));
    half.hold();
    half.send(try allocator.dupe(u8, "7"));
    half.end();
    half.letGo();
    half.send(try allocator.dupe(u8, "none"));
    var taken: std.ArrayList(Item) = .empty;
    defer {
        for (taken.items) |m| allocator.free(m.bytes);
        taken.deinit(allocator);
    }
    _ = try out.takeAll(&taken);
    try std.testing.expectEqual(7, taken.items.len);
    for (taken.items, "1234567") |item, expected| try std.testing.expectEqualStrings(&.{expected}, item.bytes);
}

test "pushed messages come out in order and a closed queue drops pushes" {
    const out = try Outbound.create(std.testing.allocator);
    defer out.release();
    out.push(try std.testing.allocator.dupe(u8, "one"));
    out.pushRaw(try std.testing.allocator.dupe(u8, "two"));
    var taken: std.ArrayList(Item) = .empty;
    defer {
        for (taken.items) |m| std.testing.allocator.free(m.bytes);
        taken.deinit(std.testing.allocator);
    }
    const state = try out.takeAll(&taken);
    try std.testing.expect(!state.closed and !state.finishing);
    try std.testing.expectEqual(@as(usize, 2), taken.items.len);
    try std.testing.expectEqualStrings("one", taken.items[0].bytes);
    try std.testing.expectEqual(Item.Kind.raw, taken.items[1].kind);
    out.close();
    out.push(try std.testing.allocator.dupe(u8, "late"));
    var after: std.ArrayList(Item) = .empty;
    defer after.deinit(std.testing.allocator);
    try std.testing.expect((try out.takeAll(&after)).closed);
    try std.testing.expectEqual(@as(usize, 0), after.items.len);
}

test "the writer takes what waits together, in order, up to its room, and a large one by itself" {
    const out = try Outbound.create(std.testing.allocator);
    defer out.release();
    for ([_]usize{ 10, 20, 30, 500, 40, 50 }) |n| out.push(try testMessage("", n));
    var few: [4]Item = undefined;
    var lengths: [6]usize = undefined;
    var taken: usize = 0;
    // Three come to 60 of 100 bytes, the large one goes alone, and the last two are what is there.
    for ([_]usize{ 3, 1, 2 }) |expected| {
        const items = out.next(&few, 100).items;
        try std.testing.expectEqual(expected, items.len);
        for (items) |item| {
            lengths[taken] = item.bytes.len;
            taken += 1;
            std.testing.allocator.free(item.bytes);
        }
    }
    try std.testing.expectEqualSlices(usize, &.{ 10, 20, 30, 500, 40, 50 }, &lengths);
    try std.testing.expectEqual(0, out.queued());
}

test "a writer that sleeps is woken by the next message, whenever it went to sleep, and one that works by nobody" {
    const messages = 20_000;
    const Writer = struct {
        out: *Outbound,
        taken: usize = 0,

        fn run(self: *@This()) void {
            var few: [8]Item = undefined;
            while (true) switch (self.out.next(&few, 1024)) {
                .items => |items| for (items) |item| {
                    self.taken += 1;
                    std.testing.allocator.free(item.bytes);
                },
                else => return,
            };
        }
    };
    const out = try Outbound.create(std.testing.allocator);
    defer out.release();
    // Nobody sleeps: nobody is woken, and the word says that something came.
    out.push(try testMessage("", 1));
    try std.testing.expectEqual(0, out.sleepers.load(.seq_cst));
    try std.testing.expectEqual(1, out.wake.load(.seq_cst));
    var writer: Writer = .{ .out = out };
    const thread = try std.Thread.spawn(.{}, Writer.run, .{&writer});
    for (1..messages) |i| {
        out.push(try testMessage("", 1 + i % 7));
        // Every so often the writer has time to go to sleep.
        if (i % 100 == 0) while (out.sleepers.load(.seq_cst) == 0) std.Thread.yield() catch {};
    }
    out.finish();
    thread.join();
    try std.testing.expectEqual(messages, writer.taken);
}

test "finish keeps what is queued and drops later pushes" {
    const out = try Outbound.create(std.testing.allocator);
    defer out.release();
    out.push(try std.testing.allocator.dupe(u8, "reply"));
    out.finish();
    out.push(try std.testing.allocator.dupe(u8, "late"));
    var taken: std.ArrayList(Item) = .empty;
    defer {
        for (taken.items) |m| std.testing.allocator.free(m.bytes);
        taken.deinit(std.testing.allocator);
    }
    const state = try out.takeAll(&taken);
    try std.testing.expect(state.finishing);
    try std.testing.expectEqual(@as(usize, 1), taken.items.len);
}

/// What a writer that takes one at a time finds. (`one` is the caller's until the next call: a test has one writer.)
fn takeOneInto(out: *Outbound, one: *[1]Item) Next {
    return out.next(one, 0);
}

/// One message of a kind, of `n` bytes, for a queue.
fn testMessage(comptime begins: []const u8, n: usize) ![]u8 {
    const message = try std.testing.allocator.alloc(u8, n);
    @memset(message, ' ');
    @memcpy(message[0..begins.len], begins);
    return message;
}

const Rung = struct {
    times: usize = 0,

    fn ring(context: *anyopaque) void {
        @as(*Rung, @ptrCast(@alignCast(context))).times += 1;
    }
};

test "a client that lets more than the limit wait of what it did not ask for is over, and what it asked for never counts (GH #1872)" {
    var one: [1]Item = undefined;
    const out = try Outbound.create(std.testing.allocator);
    defer out.release();
    var rung: Rung = .{};
    out.limit = 1000;
    out.on_overrun = .{ .context = &rung, .ring = Rung.ring };
    // Its answers and a heap snapshot, however large.
    for (0..5) |_| out.push(try testMessage("{\"id\":1,\"result\":{}}", 5000));
    for (0..5) |_| out.push(try testMessage("{\"method\":\"HeapProfiler.addHeapSnapshotChunk\"", 5000));
    // An event of any size joins while no more than the limit waits.
    out.push(try testMessage("{\"method\":\"Runtime.consoleAPICalled\"", 900));
    out.push(try testMessage("{\"method\":\"Runtime.consoleAPICalled\"", 5000));
    try std.testing.expectEqual(@as(usize, 12), out.queued());
    // Once the writer has taken them, more join.
    for (0..12) |_| std.testing.allocator.free(takeOneInto(out, &one).items[0].bytes);
    try std.testing.expectEqual(@as(usize, 0), out.told + out.waiting);
    out.push(try testMessage("{\"method\":\"Page.loadEventFired\"", 5000));
    try std.testing.expect(!out.isOver() and rung.times == 0);
    out.push(try testMessage("{\"method\":\"Page.loadEventFired\"", 100));
    try std.testing.expect(out.isOver() and rung.times == 1);
    // Nothing waits any more, and nothing joins.
    out.push(try testMessage("{\"id\":2,\"result\":{}}", 100));
    out.pushRaw(try testMessage("pong", 100));
    try std.testing.expectEqual(@as(usize, 0), out.queued());
    try std.testing.expect(takeOneInto(out, &one) == .overrun);
    try std.testing.expect(!out.waitForRoom());
    out.close();
    try std.testing.expect(takeOneInto(out, &one) == .ended);
    try std.testing.expectEqual(@as(usize, 1), rung.times);
}

test "a client is not heard while more than the limit waits for it, and is again once it has read (GH #1872)" {
    var one: [1]Item = undefined;
    const Reader = struct {
        fn run(out: *Outbound, waited: *usize, heard: *bool) void {
            heard.* = out.waitForRoom();
            std.Io.Threaded.mutexLockUncancelable(&out.mutex);
            defer std.Io.Threaded.mutexUnlock(&out.mutex);
            waited.* = out.waiting;
        }
    };
    for (0..50) |turn| {
        const out = try Outbound.create(std.testing.allocator);
        defer out.release();
        out.limit = 1000;
        try std.testing.expect(out.waitForRoom());
        for (0..10) |_| out.push(try testMessage("{\"id\":1,\"result\":{}}", 500));
        var waited: usize = 0;
        var heard = false;
        const reader = try std.Thread.spawn(.{}, Reader.run, .{ out, &waited, &heard });
        // Read by the client, or its connection finishes, or is closed.
        switch (turn % 3) {
            0 => for (0..10) |_| std.testing.allocator.free(takeOneInto(out, &one).items[0].bytes),
            1 => out.finish(),
            else => out.close(),
        }
        reader.join();
        try std.testing.expectEqual(turn % 3 == 0, heard);
        if (heard) try std.testing.expect(waited <= 1000);
    }
}

test "a session link outlives its session; an ended link sends nothing" {
    const out = try Outbound.create(std.testing.allocator);
    defer out.release();
    const link = try SessionLink.create(std.testing.allocator, out, "ABC");
    const kept = link.retain();
    link.release();
    try std.testing.expectEqualStrings("ABC", kept.sessionId());
    kept.end();
    kept.send(try std.testing.allocator.dupe(u8, "dropped"));
    kept.release();
    var taken: std.ArrayList(Item) = .empty;
    defer taken.deinit(std.testing.allocator);
    _ = try out.takeAll(&taken);
    try std.testing.expectEqual(@as(usize, 0), taken.items.len);
}

test "a link ended on one thread while another sends on it: what it sent is queued before what the ending thread queues next, or not at all (GH #613)" {
    const Sender = struct {
        fn run(link: *SessionLink, started: *std.atomic.Value(bool)) void {
            started.store(true, .release);
            for (0..64) |i| {
                const message = std.fmt.allocPrint(std.testing.allocator, "{{\"id\":{d},\"result\":{{}}}}", .{i}) catch return;
                link.send(message);
            }
        }
    };
    for (0..200) |_| {
        const out = try Outbound.create(std.testing.allocator);
        defer out.release();
        const link = try SessionLink.create(std.testing.allocator, out, "S");
        defer link.release();
        var started: std.atomic.Value(bool) = .init(false);
        const sender = try std.Thread.spawn(.{}, Sender.run, .{ link, &started });
        while (!started.load(.acquire)) std.atomic.spinLoopHint();
        // The devtools thread's detach: the page half's link ends, then the
        // event is queued.
        link.end();
        out.push(try std.testing.allocator.dupe(u8, "detachedFromTarget"));
        sender.join();
        var taken: std.ArrayList(Item) = .empty;
        defer {
            for (taken.items) |m| std.testing.allocator.free(m.bytes);
            taken.deinit(std.testing.allocator);
        }
        _ = try out.takeAll(&taken);
        try std.testing.expectEqualStrings("detachedFromTarget", taken.items[taken.items.len - 1].bytes);
    }
}

test "a tracking link forgets each id its response answers, keeps the rest in order, and an ended link forgets nothing (GH #420)" {
    const out = try Outbound.create(std.testing.allocator);
    defer out.release();
    const link = try SessionLink.create(std.testing.allocator, out, "S");
    defer link.release();
    link.tracks = true;
    for ([_]i64{ 3, 4, 5, 6 }) |id| try std.testing.expect(link.expect(id));
    link.send(try std.testing.allocator.dupe(u8, "{\"id\":4,\"result\":{},\"sessionId\":\"S\"}"));
    // An event naming an id of its own answers nothing.
    link.send(try std.testing.allocator.dupe(u8, "{\"method\":\"Runtime.executionContextCreated\",\"params\":{\"context\":{\"id\":5}}}"));
    link.end();
    link.send(try std.testing.allocator.dupe(u8, "{\"id\":6,\"result\":{}}"));
    var left: std.ArrayListUnmanaged(i64) = .empty;
    defer left.deinit(std.testing.allocator);
    try link.takeExpected(std.testing.allocator, &left);
    try std.testing.expectEqualSlices(i64, &.{ 3, 5, 6 }, left.items);
    // A navigation is kept as it came, until it is answered or taken.
    const again = try SessionLink.create(std.testing.allocator, out, "T");
    defer again.release();
    again.tracks = true;
    const said = try std.testing.allocator.dupe(u8, "{\"method\":\"Page.navigate\"}");
    defer std.testing.allocator.free(said);
    for ([_]i64{ 6, 7, 8, 9, 10 }) |id| again.expectText(.{ .id = id, .raw = said, .navigates = id == 7 or id == 9 });
    try std.testing.expect(again.answered(7) and !again.answered(7));
    const taken_back = again.takeNavigation().?;
    defer std.testing.allocator.free(taken_back);
    try std.testing.expectEqualStrings(said, taken_back);
    try std.testing.expectEqual(null, again.takeNavigation());
    // And so is any other of a page that may be left, in the order in which they came.
    const first = again.takeText().?;
    defer std.testing.allocator.free(first.raw);
    try std.testing.expectEqual(6, first.id);
    left.clearRetainingCapacity();
    try again.takeExpected(std.testing.allocator, &left);
    try std.testing.expectEqualSlices(i64, &.{ 8, 10 }, left.items);
    var taken: std.ArrayList(Item) = .empty;
    defer {
        for (taken.items) |m| std.testing.allocator.free(m.bytes);
        taken.deinit(std.testing.allocator);
    }
    _ = try out.takeAll(&taken);
    try std.testing.expectEqual(@as(usize, 2), taken.items.len);
}
