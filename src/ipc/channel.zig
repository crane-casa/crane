//! The channel between the browser's process and a page's: one stream of bytes,
//! cut into messages, both ways (GitHub #691).
//!
//! What crosses is a SERVICE's: the network's requests, the cookies, a DevTools
//! session's messages. Each service has a number, types of its own and one
//! listener at either end, and knows nothing of the others. All of them share the one stream,
//! so what a page said first is heard first, whichever services the two messages
//! are for: a cookie that a script sets is in the jar before the request that the
//! same script starts asks for it. (Chrome gives each interface a pipe of its own
//! and has to tie together the ones whose order matters: Mojo's associated
//! interfaces; Firefox's IPDL protocols of one toplevel actor share a channel, and
//! so do WebKit's message receivers of one connection.)
//!
//! Two kinds of saying:
//! - a MESSAGE (`send`, `tell`) goes one way and has no answer;
//! - a CALL (`call`, `ask`) waits for one, and only a page's process makes any: a script that reads
//!   `document.cookie` stands still until the browser has said what is in it. The
//!   browser never waits for a page, whatever it does - a page that does not
//!   answer would hold up everybody else's. A call from the browser's side is a bug and
//!   ends the process that tries it.
//!
//! The threads. One thread reads (`run`): the page's process gives its first
//! thread to it, the browser one thread for each page's process. It hands each
//! message to its service's listener, one after the other, and a listener
//! never blocks: it posts, publishes, or answers what it can say at once. Any thread
//! sends. In the page's process a send waits until the system has taken the message,
//! as any write does. In the browser's it never waits: what the system does not
//! take at once stands in a queue that a thread of the channel empties, made when it
//! is first needed, and a page's process that lets more than `most_waiting` stand
//! there does not read any more and is cut off.
//!
//! A write may wake the other process, which costs more than most messages do. Who has several to
//! say in one turn of its thread says them `tellSoon`, and `flush` at its end: they go in one
//! write. Nothing overtakes them: whatever else is said meanwhile takes them along, before it.
//! A page's own thread has turns that end so by themselves (`hasTurns`), and says `tellInTurn` what
//! nobody waits for.
//!
//! The end. When the other process goes, or says what is no message, or `close` is
//! called: every call that waits fails with `error.Gone`, every listener hears `over`
//! once on the reading thread, and from then on a send does nothing and answers false.
//! A page's process that hears it ends at once: nobody is left whose page it runs.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const platform = @import("platform");
const wire = @import("wire.zig");

const log = std.log.scoped(.ipc);

/// Whose a message is. The numbers are both ends' own: they are one program.
pub const Service = enum(u16) {
    /// The page's process itself: what it is given at its start, and its tabs.
    process,
    /// The remote end's page half: sessions, their messages, what the targets do.
    devtools,
    network,
    cookies,
    local_storage,
    session_storage,
    indexed_db,
    cache_storage,
    permissions,
    web_locks,
    broadcast_channel,
    blob_urls,
    downloads,
    /// Message ports whose two ends are in two processes.
    ports,
    /// Shared workers.
    workers,
    service_workers,
    /// The files of a site (File System).
    files,

    pub const count = @typeInfo(Service).@"enum".field_names.len;
};

/// Which end this is.
pub const Side = enum { browser, page };

/// The longest message, as Firefox's (ipc/chromium/src/chrome/common/ipc_channel.h
/// kMaximumMessageSize; read December 27, 2026). What may be longer goes in pieces. (Chrome 160 and WebKit have
/// no such number: they put into shared memory what is longer than 64 KB, mojo/public/cpp/base/
/// big_buffer.h, or than 4 KB, Source/WebKit/Platform/IPC/unix/ConnectionUnix.cpp.)
pub const max_frame: usize = 256 << 20;

/// The longest that a page's process says: what the browser passes on of it to another one
/// has room for what the browser says with it.
pub const most_said: usize = max_frame - (1 << 20);

/// How much may wait in the browser for a page's process to read it.
pub const most_waiting: usize = 512 << 20;

/// `tellSoon` waits for no more once so much is said.
const most_soon: usize = 64 * 1024;
/// What the reading thread reads into, at first and again behind a longer message: 64 KB, which is what a body crosses in, with what a
/// message has beside them. (Without that room it grew for each such piece, and went back.)
const usual_buffer: usize = most_soon + 1024;

/// And so much memory is kept for the next.
const kept_soon: usize = 16 * 1024;

pub const CallId = enum(u64) { none = 0, _ };

/// One message for a service, on the channel's reading thread.
pub const Message = struct {
    /// BORROWED for the listener's call.
    bytes: []const u8,
    /// Who waits for an answer (`Channel.answer`); null: nobody.
    call: ?CallId,
};

/// Who hears a service's messages, at one end.
pub const Listener = struct {
    context: *anyopaque,
    /// A message. `error.Malformed`: the other end said what no such process says,
    /// and the channel is over.
    heard: *const fn (context: *anyopaque, channel: *Channel, message: Message) wire.Error!void,
    /// Nothing comes any more, and nothing goes out. Once.
    over: ?*const fn (context: *anyopaque, channel: *Channel) void = null,
};

/// Why a channel is over (`Channel.ended`).
pub const End = enum(u8) {
    /// It is not.
    open,
    /// The other end closed: its process has gone, as a rule.
    gone,
    /// The other end said what is no message.
    malformed,
    /// The other end did not read (`most_waiting`).
    stuck,
    /// This end closed it.
    closed,
};

const Kind = enum(u8) {
    message,
    call,
    answer,
    /// There is no answer: nobody hears that service there, or it could not say.
    refusal,
};

const Header = extern struct {
    length: u32,
    service: u16,
    kind: u8,
    reserved: u8 = 0,
    call: u64,

    fn of(kind: Kind, service: Service, call_id: CallId, length: usize) Header {
        return .{ .length = @intCast(length), .service = @backingInt(service), .kind = @backingInt(kind), .call = @backingInt(call_id) };
    }
};

comptime {
    std.debug.assert(@sizeOf(Header) == 16);
}

fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

pub const Channel = struct {
    /// Thread-safe.
    allocator: Allocator,
    side: Side,
    stream: platform.PageChannel,
    refs: std.atomic.Value(u32) = .init(1),
    /// Written before `run` alone (`listen`).
    listeners: [Service.count]?Listener = @splat(null),
    ended: std.atomic.Value(End) = .init(.open),
    /// Who is told, on the reading thread, each time that something was read and its messages were heard. Written before `run` alone.
    after_read: ?AfterRead = null,

    // -- Sending: under `sending` ------------------------------------------
    sending: std.Io.Mutex = .init,
    /// Whole messages that `tellSoon` has said, in their order, and room for one more's header:
    /// the first of what goes out next.
    soon: wire.Writer,
    /// The browser's: what the system has not taken yet, oldest first.
    queue: std.Deque(Waiting) = .empty,
    waiting_bytes: usize = 0,
    /// Set with the end: nothing is queued or written from then on.
    sends_nothing: bool = false,
    writer: ?platform.Thread = null,
    /// Bumped by each message that is queued, and by the end: what the writer waits on.
    writer_wake: std.atomic.Value(u32) = .init(0),

    // -- Calls: under `calling` --------------------------------------------
    calling: std.Io.Mutex = .init,
    calls: std.AutoArrayHashMapUnmanaged(u64, *Call) = .empty,
    last_call: u64 = 0,
    answers_nothing: bool = false,

    /// Messages written and read, for counts.
    sent: std.atomic.Value(u64) = .init(0),
    heard: std.atomic.Value(u64) = .init(0),
    /// How often the system was given some of them: each wakes the other end, if it sleeps.
    writes: std.atomic.Value(u64) = .init(0),
    /// How often the reading thread got some.
    reads: std.atomic.Value(u64) = .init(0),
    /// The thread that says `flush` at the end of each of its turns, if one does (`hasTurns`). 0: none.
    turns_of: std.atomic.Value(std.Thread.Id) = .init(0),

    pub const AfterRead = struct {
        context: *anyopaque,
        /// It never blocks.
        call: *const fn (context: *anyopaque) void,
    };

    const Waiting = struct {
        /// OWNED.
        bytes: []u8,
        written: usize = 0,
    };

    /// A call that waits, on its caller's stack.
    const Call = struct {
        /// The caller's: used on the reading thread while the caller stands still.
        allocator: Allocator,
        done: std.atomic.Value(u32) = .init(0),
        result: CallError![]u8 = error.Gone,

        fn settle(self: *Call, result: CallError![]u8) void {
            self.result = result;
            // The caller may be on its way with its stack once it reads this.
            const word = &self.done;
            word.store(1, .release);
            futexIo().futexWake(u32, &word.raw, 1);
        }
    };

    pub const CallError = error{
        OutOfMemory,
        /// The other process has gone, or went while it was asked.
        Gone,
        /// Nobody hears that service there, or it could not answer; or the question or the
        /// answer has no room in a message.
        Refused,
    };

    /// `stream` is the channel's from here on, and closed with its last reference.
    pub fn create(allocator: Allocator, stream: platform.PageChannel, side: Side) Allocator.Error!*Channel {
        const self = try allocator.create(Channel);
        self.* = .{ .allocator = allocator, .side = side, .stream = stream, .soon = .init(allocator) };
        return self;
    }

    pub fn retain(self: *Channel) *Channel {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *Channel) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        self.close();
        if (self.writer) |writer| platform.joinThread(writer);
        while (self.queue.popFront()) |waiting| self.allocator.free(waiting.bytes);
        self.queue.deinit(self.allocator);
        self.soon.deinit();
        self.calls.deinit(self.allocator);
        platform.pageChannelClose(self.stream);
        self.allocator.destroy(self);
    }

    /// `listener` hears `service`'s messages at this end. Before `run`.
    pub fn listen(self: *Channel, service: Service, listener: Listener) void {
        self.listeners[@backingInt(service)] = listener;
    }

    /// End the channel from this side. Any thread; `run` returns soon after.
    pub fn close(self: *Channel) void {
        self.finish(.closed);
    }

    /// `error.Malformed` of a message that its listener has handed on, as `close`.
    pub fn refuseMessage(self: *Channel, service: Service) void {
        self.finish(self.refusedMessage("none of its service's", @backingInt(service)));
    }

    pub fn isOver(self: *const Channel) bool {
        return self.ended.load(.acquire) != .open;
    }

    fn finish(self: *Channel, end: End) void {
        // The first reason stands.
        _ = self.ended.cmpxchgStrong(.open, end, .acq_rel, .acquire);
        platform.pageChannelShutdown(self.stream);
        {
            lock(&self.sending);
            defer unlock(&self.sending);
            self.sends_nothing = true;
        }
        self.wakeWriter();
    }

    fn wakeWriter(self: *Channel) void {
        _ = self.writer_wake.fetchAdd(1, .release);
        futexIo().futexWake(u32, &self.writer_wake.raw, 1);
    }

    // ------------------------------------------------------------------
    // Sending
    // ------------------------------------------------------------------

    /// Say `bytes` (BORROWED) to `service` at the other end. False when the channel is over:
    /// nobody hears it. Any thread.
    pub fn send(self: *Channel, service: Service, bytes: []const u8) bool {
        return self.write(.message, service, .none, bytes);
    }

    /// `send` of one value.
    pub fn tell(self: *Channel, service: Service, comptime T: type, value: T) bool {
        var writer: wire.Writer = .init(self.allocator);
        defer writer.deinit();
        writer.put(T, value) catch return self.cannotSay(service);
        return self.send(service, writer.bytes.items);
    }

    /// `tell`, which the other end hears once this thread has said `flush`, at the end of its turn,
    /// or before: with whatever is said next, by any thread, or once it is much.
    pub fn tellSoon(self: *Channel, service: Service, comptime T: type, value: T) bool {
        return self.tellSoonWith(service, T, value, "");
    }

    /// `tellSoon` of a `value` with `tail` (BORROWED) for its last field, a text that is empty here. Where it is much with what waits already all
    /// of that goes out at once, and `tail` from where it stands: nobody copies it here.
    pub fn tellSoonWith(self: *Channel, service: Service, comptime T: type, value: T, tail: []const u8) bool {
        lock(&self.sending);
        if (self.sends_nothing) {
            unlock(&self.sending);
            return false;
        }
        const soon = &self.soon.bytes;
        const at = soon.items.len;
        const length = tail.len + (self.putSoon(service, T, value, tail.len) catch {
            soon.shrinkRetainingCapacity(at);
            unlock(&self.sending);
            return self.cannotSay(service);
        });
        if (length > self.longest()) {
            soon.shrinkRetainingCapacity(at);
            unlock(&self.sending);
            return self.tooLong(.message, service, .none, length);
        }
        _ = self.sent.fetchAdd(1, .monotonic);
        if (soon.items.len + tail.len >= most_soon) return self.goOut(soon.items, tail);
        // (`putSoon` has made its room.)
        const room = soon.unusedCapacitySlice();
        invariant.assert(room.len >= tail.len + @sizeOf(Header), @src());
        soon.appendSliceAssumeCapacity(tail);
        unlock(&self.sending);
        return true;
    }

    /// `sending` held. How long the message is without its last `tail` bytes, which are not here yet. It has no header where it is too long
    /// for one.
    fn putSoon(self: *Channel, service: Service, comptime T: type, value: T, tail: usize) Allocator.Error!usize {
        const bytes = &self.soon.bytes;
        const at = bytes.items.len;
        try bytes.appendNTimes(self.allocator, 0, @sizeOf(Header));
        try self.soon.put(T, value);
        const length = bytes.items.len - at - @sizeOf(Header);
        if (length + tail > self.longest()) return length;
        if (tail != 0) self.soon.endWithText(T, &value, tail);
        const header: Header = .of(.message, service, .none, length + tail);
        @memcpy(bytes.items[at..][0..@sizeOf(Header)], std.mem.asBytes(&header));
        // For the message that goes out with it (`write`), and for `tail` where it waits here too.
        try bytes.ensureUnusedCapacity(self.allocator, @sizeOf(Header) + if (bytes.items.len + tail < most_soon) tail else 0);
        return length;
    }

    /// `tellSoon` on the thread that has turns (`hasTurns`), for what nobody waits for: `flush` comes behind it by itself. On any other thread `tell`.
    pub fn tellInTurn(self: *Channel, service: Service, comptime T: type, value: T) bool {
        if (self.turns_of.load(.monotonic) == std.Thread.getCurrentId()) return self.tellSoon(service, T, value);
        return self.tell(service, T, value);
    }

    /// The calling thread runs an event loop, and says `flush` between two turns of it from here on. Not `has`: it does so no more, and what
    /// is left goes out now.
    pub fn hasTurns(self: *Channel, has: bool) void {
        self.turns_of.store(if (has) std.Thread.getCurrentId() else 0, .monotonic);
        if (!has) self.flush();
    }

    /// What was said `tellSoon` goes out, if it has not.
    pub fn flush(self: *Channel) void {
        lock(&self.sending);
        if (self.sends_nothing or self.soon.bytes.items.len == 0) return unlock(&self.sending);
        _ = self.goOut(self.soon.bytes.items, "");
    }

    /// Half of what is said is worse than none: the two ends would go on with two pictures of the
    /// page.
    fn cannotSay(self: *Channel, service: Service) bool {
        log.err("no memory to say a {s} to the other process", .{@tagName(service)});
        self.finish(.closed);
        return false;
    }

    /// Answer `call`, once, now or later, from any thread.
    pub fn answer(self: *Channel, service: Service, call_id: CallId, bytes: []const u8) void {
        _ = self.write(.answer, service, call_id, bytes);
    }

    pub fn answerWith(self: *Channel, service: Service, call_id: CallId, comptime T: type, value: T) void {
        var writer: wire.Writer = .init(self.allocator);
        defer writer.deinit();
        writer.put(T, value) catch return self.refuse(service, call_id);
        self.answer(service, call_id, writer.bytes.items);
    }

    /// There is no answer to `call`: its caller hears `error.Refused`.
    pub fn refuse(self: *Channel, service: Service, call_id: CallId) void {
        _ = self.write(.refusal, service, call_id, "");
    }

    /// The longest that is said to `side`.
    fn longestTo(side: Side) usize {
        return if (side == .browser) most_said else max_frame;
    }

    /// The longest that this side says.
    fn longest(self: *const Channel) usize {
        return longestTo(if (self.side == .page) .browser else .page);
    }

    /// A message of `length` bytes, which has no room in one. What may be so long goes in pieces, and what a
    /// script or a client gives a length to is looked at before; this is for what nobody thought of. The browser lets go of
    /// the process that would hear it, and of no other, and a call that has such an answer is refused. A
    /// page's process ends here: its report says who spoke.
    fn tooLong(self: *Channel, kind: Kind, service: Service, call_id: CallId, length: usize) bool {
        if (self.side == .page) invariant.fail(@src(), "a page's process says more at once than a message has room for");
        log.warn("{d} MB are too much for a message to a page's process ({s})", .{ length >> 20, @tagName(service) });
        if (kind == .answer) return self.write(.refusal, service, call_id, "");
        self.finish(.closed);
        return false;
    }

    fn write(self: *Channel, kind: Kind, service: Service, call_id: CallId, payload: []const u8) bool {
        if (payload.len > self.longest()) return self.tooLong(kind, service, call_id, payload.len);
        const header: Header = .of(kind, service, call_id, payload.len);
        const head = std.mem.asBytes(&header);
        lock(&self.sending);
        if (self.sends_nothing) {
            unlock(&self.sending);
            return false;
        }
        _ = self.sent.fetchAdd(1, .monotonic);
        const soon = &self.soon.bytes;
        if (soon.items.len == 0) return self.goOut(head, payload);
        // (Whose room `putSoon` has made.)
        soon.appendSliceAssumeCapacity(head);
        return self.goOut(soon.items, payload);
    }

    /// `sending` held, which it lets go: `head`, which begins with all that was said `tellSoon`, and
    /// `payload` behind it go to the system, or wait until it takes them.
    fn goOut(self: *Channel, head: []const u8, payload: []const u8) bool {
        const total = head.len + payload.len;
        var written: usize = 0;
        if (self.queue.len == 0) {
            _ = self.writes.fetchAdd(1, .monotonic);
            written = platform.pageChannelWrite(self.stream, .from(head), .from(payload), self.side == .page) catch {
                unlock(&self.sending);
                self.finish(.gone);
                return false;
            };
        }
        const is_whole = written == total;
        const kept = is_whole or self.keep(head, payload, written);
        const too_much = self.waiting_bytes > most_waiting;
        if (self.soon.bytes.capacity > kept_soon) self.soon.bytes.clearAndFree(self.allocator) else self.soon.bytes.clearRetainingCapacity();
        unlock(&self.sending);
        if (is_whole) return true;
        if (!kept or too_much) {
            log.warn("a page's process is cut off: {s}", .{if (kept) "it does not read what it is told" else "no memory for what it is told"});
            self.finish(.stuck);
            return false;
        }
        self.wakeWriter();
        return true;
    }

    /// `sending` held: what is left of a message behind its first `written` bytes joins the
    /// queue, and the writer is there to write it. False: no memory, or no thread.
    fn keep(self: *Channel, head: []const u8, payload: []const u8, written: usize) bool {
        const rest = self.allocator.alloc(u8, head.len + payload.len - written) catch return false;
        const of_head = head[@min(written, head.len)..];
        @memcpy(rest[0..of_head.len], of_head);
        @memcpy(rest[of_head.len..], payload[written -| head.len..]);
        self.queue.pushBack(self.allocator, .{ .bytes = rest }) catch {
            self.allocator.free(rest);
            return false;
        };
        self.waiting_bytes += rest.len;
        if (self.writer == null) {
            self.writer = platform.spawnThread(.{ .name = .from("crane-page-out"), .stack_size = 512 * 1024 }, writerMain, self) catch return false;
        }
        return true;
    }

    fn writerMain(context: ?*anyopaque) callconv(.c) void {
        const self: *Channel = @ptrCast(@alignCast(context.?));
        while (true) {
            const woken = self.writer_wake.load(.acquire);
            lock(&self.sending);
            const over = self.sends_nothing;
            // It stays the queue's first until it is written, so that nothing overtakes it.
            const first: ?Waiting = if (self.queue.len == 0) null else self.queue.at(0);
            unlock(&self.sending);
            if (over) return;
            const waiting = first orelse {
                futexIo().futexWaitTimeout(u32, &self.writer_wake.raw, woken, .none) catch {};
                continue;
            };
            _ = self.writes.fetchAdd(1, .monotonic);
            const taken = platform.pageChannelWrite(self.stream, .from(waiting.bytes), .empty, true) catch 0;
            if (taken != waiting.bytes.len) return self.finish(.gone);
            lock(&self.sending);
            _ = self.queue.popFront();
            self.waiting_bytes -= waiting.bytes.len;
            unlock(&self.sending);
            self.allocator.free(waiting.bytes);
        }
    }

    // ------------------------------------------------------------------
    // Calls
    // ------------------------------------------------------------------

    /// Say `bytes` to `service` in the browser's process and wait for its answer, which is OWNED by
    /// `allocator`. A page's process alone, and any thread of it but the one that
    /// reads: it would wait for itself.
    pub fn call(self: *Channel, service: Service, bytes: []const u8, allocator: Allocator) CallError![]u8 {
        if (self.side == .browser) invariant.fail(@src(), "the browser does not wait for a page");
        if (bytes.len > most_said) return error.Refused;
        var waiting: Call = .{ .allocator = allocator };
        const id = id: {
            lock(&self.calling);
            defer unlock(&self.calling);
            if (self.answers_nothing) return error.Gone;
            self.last_call += 1;
            try self.calls.put(self.allocator, self.last_call, &waiting);
            break :id self.last_call;
        };
        if (!self.write(.call, service, @fromBackingInt(id), bytes)) {
            // Unless the end has settled it meanwhile, nobody does.
            if (self.takeCall(id)) |_| return error.Gone;
        }
        while (waiting.done.load(.acquire) == 0) {
            futexIo().futexWaitTimeout(u32, &waiting.done.raw, 0, .none) catch {};
        }
        return waiting.result;
    }

    /// `call` of one value, answered with another, whose parts stand in `arena`.
    pub fn ask(self: *Channel, service: Service, comptime Question: type, question: Question, comptime Answer: type, arena: Allocator) CallError!Answer {
        var writer: wire.Writer = .init(self.allocator);
        defer writer.deinit();
        try writer.put(Question, question);
        const bytes = try self.call(service, writer.bytes.items, arena);
        return wire.decode(bytes, arena, Answer) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            // The browser is the same program: it does not answer so.
            error.Malformed => invariant.fail(@src(), "the browser's answer is none of its question's"),
        };
    }

    fn takeCall(self: *Channel, id: u64) ?*Call {
        lock(&self.calling);
        defer unlock(&self.calling);
        return (self.calls.fetchSwapRemove(id) orelse return null).value;
    }

    // ------------------------------------------------------------------
    // Reading
    // ------------------------------------------------------------------

    /// Read until the end, on the calling thread: the channel's. When it returns every
    /// waiting call has failed and every listener has heard `over`.
    pub fn run(self: *Channel) void {
        self.endWith(self.readAll());
    }

    /// In the place of `run`, where the other end is nobody's that this side knows: the channel is over at once, and no listener
    /// hears what was said there by now.
    pub fn runUnheard(self: *Channel) void {
        self.endWith(.closed);
    }

    fn endWith(self: *Channel, how: End) void {
        self.finish(how);
        // The calls first: a listener's end may wait for a thread that stands in one.
        var left: std.AutoArrayHashMapUnmanaged(u64, *Call) = .empty;
        {
            lock(&self.calling);
            defer unlock(&self.calling);
            self.answers_nothing = true;
            std.mem.swap(@TypeOf(left), &left, &self.calls);
        }
        for (left.values()) |waiting| waiting.settle(error.Gone);
        left.deinit(self.allocator);
        for (self.listeners) |maybe| if (maybe) |listener| if (listener.over) |over| over(listener.context, self);
    }

    fn readAll(self: *Channel) End {
        var buffer = self.allocator.alloc(u8, usual_buffer) catch return .closed;
        defer self.allocator.free(buffer);
        var have: usize = 0;
        while (true) {
            const got = platform.pageChannelRead(self.stream, buffer[have..]) catch return .gone;
            if (got == 0) return .gone;
            _ = self.reads.fetchAdd(1, .monotonic);
            have += got;
            var at: usize = 0;
            var wants: usize = @sizeOf(Header);
            while (have - at >= @sizeOf(Header)) {
                const header = std.mem.bytesToValue(Header, buffer[at..][0..@sizeOf(Header)]);
                if (header.length > longestTo(self.side)) return self.refusedMessage("longer than any may be", header.service);
                wants = @sizeOf(Header) + header.length;
                if (have - at < wants) break;
                self.dispatch(header, buffer[at + @sizeOf(Header) ..][0..header.length]) catch |err| switch (err) {
                    error.Malformed => return self.refusedMessage("none of its service's", header.service),
                    error.OutOfMemory => return .closed,
                };
                at += wants;
                wants = @sizeOf(Header);
            }
            have -= at;
            if (at != 0) @memmove(buffer[0..have], buffer[at..][0..have]);
            // Room for the message that has begun. It grows with what has come, never
            // to a length that is only said: a page's process that says 256 MB and
            // sends none costs nothing.
            if (wants > buffer.len and have == buffer.len) {
                buffer = self.allocator.realloc(buffer, @min(wants, buffer.len * 2)) catch return .closed;
            } else if (have == 0 and buffer.len > usual_buffer) {
                // Another one, and not this one made shorter: the C library's allocator says yes to that and gives nothing back
                // (std.heap.c_allocator), and the longest message that ever came would stay for as long as the process lives.
                if (self.allocator.alloc(u8, usual_buffer)) |usual| {
                    self.allocator.free(buffer);
                    buffer = usual;
                } else |_| {}
            }
            if (self.after_read) |told| told.call(told.context);
        }
    }

    fn refusedMessage(self: *const Channel, what: []const u8, service: u16) End {
        log.warn("the {s} said what is no message: {s} ({s})", .{ if (self.side == .browser) "page's process" else "browser", what, if (std.enums.fromInt(Service, service)) |its| @tagName(its) else "no service" });
        return .malformed;
    }

    fn dispatch(self: *Channel, header: Header, payload: []const u8) wire.Error!void {
        const service = std.enums.fromInt(Service, header.service) orelse return error.Malformed;
        const kind = std.enums.fromInt(Kind, header.kind) orelse return error.Malformed;
        _ = self.heard.fetchAdd(1, .monotonic);
        switch (kind) {
            .message, .call => {
                // The browser makes no calls, and a page's process numbers each of its.
                if (kind == .call and (self.side == .page or header.call == 0)) return error.Malformed;
                if (kind == .message and header.call != 0) return error.Malformed;
                const id: CallId = @fromBackingInt(header.call);
                const listener = self.listeners[header.service] orelse {
                    if (kind == .call) self.refuse(service, id);
                    return;
                };
                try listener.heard(listener.context, self, .{ .bytes = payload, .call = if (kind == .call) id else null });
            },
            .answer, .refusal => {
                if (self.side == .browser) return error.Malformed;
                const waiting = self.takeCall(header.call) orelse return error.Malformed;
                if (kind == .refusal) return waiting.settle(error.Refused);
                waiting.settle(waiting.allocator.dupe(u8, payload));
            },
        }
    }
};

// ============================================================================
// Tests: both ends in one process, each on a thread of its own
// ============================================================================

const testing = std.testing;

/// Two joined channels and the threads that read them.
const Two = struct {
    browser: *Channel,
    page: *Channel,
    threads: [2]std.Thread = undefined,

    fn init() !Two {
        const ends = try platform.newPageChannelPair();
        const browser: *Channel = try .create(testing.allocator, ends[0], .browser);
        errdefer browser.release();
        return .{ .browser = browser, .page = try .create(testing.allocator, ends[1], .page) };
    }

    fn run(self: *Two) !void {
        for (&self.threads, [_]*Channel{ self.browser, self.page }) |*thread, channel| thread.* = try .spawn(.{}, Channel.run, .{channel});
    }

    fn deinit(self: *Two) void {
        self.page.close();
        for (self.threads) |thread| thread.join();
        self.page.release();
        self.browser.release();
    }
};

/// Answers each call with what it was asked, and keeps the messages.
const Echo = struct {
    mutex: std.Io.Mutex = .init,
    messages: std.ArrayList([]u8) = .empty,
    bytes: std.atomic.Value(usize) = .init(0),
    over: std.atomic.Value(u32) = .init(0),

    fn listener(self: *Echo) Listener {
        return .{ .context = self, .heard = hear, .over = isOver };
    }

    fn hear(context: *anyopaque, channel: *Channel, message: Message) wire.Error!void {
        const self: *Echo = @ptrCast(@alignCast(context));
        if (std.mem.eql(u8, message.bytes, "nonsense")) return error.Malformed;
        if (message.call) |id| {
            if (std.mem.eql(u8, message.bytes, "refuse")) return channel.refuse(.cookies, id);
            return channel.answer(.cookies, id, message.bytes);
        }
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const copy = try testing.allocator.dupe(u8, message.bytes);
        errdefer testing.allocator.free(copy);
        try self.messages.append(testing.allocator, copy);
        _ = self.bytes.fetchAdd(message.bytes.len, .release);
    }

    fn isOver(context: *anyopaque, _: *Channel) void {
        const self: *Echo = @ptrCast(@alignCast(context));
        _ = self.over.fetchAdd(1, .release);
    }

    fn waitBytes(self: *Echo, bytes: usize) void {
        while (self.bytes.load(.acquire) < bytes) std.Thread.yield() catch {};
    }

    fn deinit(self: *Echo) void {
        for (self.messages.items) |message| testing.allocator.free(message);
        self.messages.deinit(testing.allocator);
    }
};

test "a call is answered with what the browser says, from any thread, and a message has no answer" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var echo: Echo = .{};
    defer echo.deinit();
    var two: Two = try .init();
    two.browser.listen(.cookies, echo.listener());
    try two.run();
    {
        defer two.deinit();
        try testing.expect(two.page.send(.cookies, "one"));
        const Asker = struct {
            fn ask(channel: *Channel, number: u32, failed: *std.atomic.Value(bool)) void {
                var buffer: [64]u8 = undefined;
                for (0..200) |i| {
                    const said = std.fmt.bufPrint(&buffer, "asker {d}, question {d}", .{ number, i }) catch unreachable;
                    const answered = channel.call(.cookies, said, testing.allocator) catch return failed.store(true, .release);
                    defer testing.allocator.free(answered);
                    if (!std.mem.eql(u8, said, answered)) failed.store(true, .release);
                }
            }
        };
        var failed: std.atomic.Value(bool) = .init(false);
        var askers: [4]std.Thread = undefined;
        for (&askers, 0..) |*asker, i| asker.* = try .spawn(.{}, Asker.ask, .{ two.page, @as(u32, @intCast(i)), &failed });
        for (askers) |asker| asker.join();
        try testing.expect(!failed.load(.acquire));
        // What was said first is heard first, a call or a message.
        try testing.expectEqualStrings("one", echo.messages.items[0]);
        try testing.expectError(error.Refused, two.page.call(.cookies, "refuse", testing.allocator));
        // Nobody listens to it.
        try testing.expectError(error.Refused, two.page.call(.permissions, "?", testing.allocator));
        try testing.expect(two.page.send(.permissions, "?"));
    }
    try testing.expectEqual(1, echo.over.load(.acquire));
}

test "a channel that is run unheard is over at once, for both ends, and what was said on it by then reaches nobody" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var echo: Echo = .{};
    defer echo.deinit();
    const streams = try platform.newPageChannelPair();
    const browser: *Channel = try .create(testing.allocator, streams[0], .browser);
    defer browser.release();
    const page: *Channel = try .create(testing.allocator, streams[1], .page);
    defer page.release();
    browser.listen(.cookies, echo.listener());
    try testing.expect(page.send(.cookies, "one"));
    browser.runUnheard();
    try testing.expectEqual(0, echo.messages.items.len);
    try testing.expectEqual(1, echo.over.load(.acquire));
    try testing.expect(!browser.send(.cookies, "two"));
    // (It returns: the other end hears of it.)
    page.run();
    try testing.expect(page.isOver());
}

test "values of the services' own types, both ways" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const Question = union(enum) { sum: struct { a: u32, b: u32 }, name };
    const Counter = struct {
        fn hear(_: *anyopaque, channel: *Channel, message: Message) wire.Error!void {
            var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
            defer arena_state.deinit();
            switch (try wire.decode(message.bytes, arena_state.allocator(), Question)) {
                .sum => |sum| channel.answerWith(.cookies, message.call orelse return error.Malformed, u64, @as(u64, sum.a) + sum.b),
                .name => channel.answerWith(.cookies, message.call orelse return error.Malformed, []const u8, "counter"),
            }
        }
    };
    var two: Two = try .init();
    two.browser.listen(.cookies, .{ .context = undefined, .heard = Counter.hear });
    try two.run();
    defer two.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(4_294_967_296, try two.page.ask(.cookies, Question, .{ .sum = .{ .a = 4_294_967_295, .b = 1 } }, u64, arena));
    try testing.expectEqualStrings("counter", try two.page.ask(.cookies, Question, .name, []const u8, arena));
}

test "what is said soon goes out in one write, before whatever is said behind it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var echo: Echo = .{};
    defer echo.deinit();
    var two: Two = try .init();
    two.page.listen(.network, echo.listener());
    try two.run();
    defer two.deinit();
    const Said = struct { []const u8, u8 };
    for ([_]Said{ .{ "one", 1 }, .{ "two", 2 }, .{ "three", 3 } }) |said| try testing.expect(two.browser.tellSoon(.network, Said, said));
    try testing.expectEqual(0, two.browser.writes.load(.acquire));
    two.browser.flush();
    try testing.expectEqual(1, two.browser.writes.load(.acquire));
    // Nothing is left of them.
    two.browser.flush();
    try testing.expectEqual(1, two.browser.writes.load(.acquire));
    try testing.expect(two.browser.tellSoon(.network, Said, .{ "four", 4 }));
    try testing.expect(two.browser.send(.network, "five"));
    try testing.expectEqual(2, two.browser.writes.load(.acquire));
    // One that is long waits for nobody, and what stood there goes with it.
    const long = try testing.allocator.alloc(u8, most_soon);
    defer testing.allocator.free(long);
    @memset(long, 'l');
    try testing.expect(two.browser.tellSoon(.network, Said, .{ "six", 6 }));
    try testing.expect(two.browser.tellSoon(.network, Said, .{ long, 7 }));
    try testing.expectEqual(3, two.browser.writes.load(.acquire));
    try testing.expectEqual(7, two.browser.sent.load(.acquire));
    // (Each with its length and its number, but the fifth.)
    echo.waitBytes("onetwothreefourfivesix".len + most_soon + 6 * 5);
    lock(&echo.mutex);
    defer unlock(&echo.mutex);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqual(7, echo.messages.items.len);
    for (echo.messages.items, [_][]const u8{ "one", "two", "three", "four", "five", "six", long }, 1..) |message, text, number| {
        if (number == 5) {
            try testing.expectEqualStrings(text, message);
            continue;
        }
        const said = try wire.decode(message, arena_state.allocator(), Said);
        try testing.expectEqualStrings(text, said[0]);
        try testing.expectEqual(number, said[1]);
    }
}

test "what a thread says in its turn goes out as the turn ends, or with whatever anybody says next, and other threads say theirs at once" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var echo: Echo = .{};
    defer echo.deinit();
    var two: Two = try .init();
    two.browser.listen(.network, echo.listener());
    try two.run();
    defer two.deinit();
    const page = two.page;
    const Other = struct {
        fn say(channel: *Channel) void {
            _ = channel.tellInTurn(.network, u8, 'o');
        }
    };
    const writes = &page.writes;
    // Nobody has turns yet.
    try testing.expect(page.tellInTurn(.network, u8, 'a'));
    try testing.expectEqual(1, writes.load(.acquire));
    page.hasTurns(true);
    for ("bcd") |c| try testing.expect(page.tellInTurn(.network, u8, c));
    try testing.expectEqual(1, writes.load(.acquire));
    page.flush();
    try testing.expectEqual(2, writes.load(.acquire));
    try testing.expect(page.tellInTurn(.network, u8, 'e'));
    (try std.Thread.spawn(.{}, Other.say, .{page})).join();
    try testing.expectEqual(3, writes.load(.acquire));
    // It has no more of them, and nothing stays behind.
    try testing.expect(page.tellInTurn(.network, u8, 'f'));
    page.hasTurns(false);
    try testing.expectEqual(4, writes.load(.acquire));
    try testing.expect(page.tellInTurn(.network, u8, 'g'));
    try testing.expectEqual(5, writes.load(.acquire));
    echo.waitBytes(8);
    lock(&echo.mutex);
    defer unlock(&echo.mutex);
    for (echo.messages.items, "abcdeofg") |message, c| try testing.expectEqualStrings(&.{c}, message);
}

test "what is said soon by one thread while others say what they have comes whole and in its order" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var echo: Echo = .{};
    defer echo.deinit();
    var two: Two = try .init();
    two.page.listen(.network, echo.listener());
    try two.run();
    defer two.deinit();
    const each = 500;
    const Teller = struct {
        fn tell(channel: *Channel, who: u32, is_soon: bool) void {
            for (0..each) |i| {
                const said: [2]u32 = .{ who, @intCast(i) };
                _ = if (is_soon) channel.tellSoon(.network, [2]u32, said) else channel.tell(.network, [2]u32, said);
                if (is_soon and i % 7 == 0) channel.flush();
            }
            channel.flush();
        }
    };
    var tellers: [3]std.Thread = undefined;
    for (&tellers, 0..) |*teller, who| teller.* = try .spawn(.{}, Teller.tell, .{ two.browser, @as(u32, @intCast(who)), who != 0 });
    for (tellers) |teller| teller.join();
    echo.waitBytes(3 * each * 8);
    lock(&echo.mutex);
    defer unlock(&echo.mutex);
    var next: [3]u32 = @splat(0);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    for (echo.messages.items) |message| {
        const said = try wire.decode(message, arena_state.allocator(), [2]u32);
        try testing.expectEqual(next[said[0]], said[1]);
        next[said[0]] += 1;
    }
    try testing.expectEqual([3]u32{ each, each, each }, next);
}

test "the browser says 20 MB to a page's process that does not read yet, and does not wait for it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var echo: Echo = .{};
    defer echo.deinit();
    var two: Two = try .init();
    two.page.listen(.network, echo.listener());
    const piece = try testing.allocator.alloc(u8, 1 << 20);
    defer testing.allocator.free(piece);
    // Nobody reads either end: what is said here and not taken by the system waits.
    for (0..20) |i| {
        @memset(piece, @intCast(i));
        try testing.expect(two.browser.send(.network, piece));
    }
    try testing.expect(two.browser.send(.network, "the last"));
    {
        // (The thread that writes them has begun.)
        lock(&two.browser.sending);
        defer unlock(&two.browser.sending);
        try testing.expect(two.browser.waiting_bytes > 10 << 20);
    }
    try two.run();
    defer two.deinit();
    echo.waitBytes((20 << 20) + "the last".len);
    lock(&echo.mutex);
    defer unlock(&echo.mutex);
    try testing.expectEqual(21, echo.messages.items.len);
    for (echo.messages.items[0..20], 0..) |message, i| {
        try testing.expectEqual(1 << 20, message.len);
        try testing.expect(std.mem.allEqual(u8, message, @intCast(i)));
    }
    try testing.expectEqualStrings("the last", echo.messages.items[20]);
}

/// The allocator that a crane has (std.heap.c_allocator), as far as a block that is made shorter goes: that is always done where it
/// stands, and all of its memory stays with it until it is freed. Counts what is held so.
const AsMalloc = struct {
    mutex: std.Io.Mutex = .init,
    /// Each block by its address, with its length as it was made.
    // tombstones: the few blocks of one channel's life in a test
    blocks: std.AutoHashMapUnmanaged(usize, usize) = .empty,
    held: usize = 0,
    /// The bytes of all blocks that were ever made.
    made: usize = 0,

    fn allocator(self: *AsMalloc) Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn deinit(self: *AsMalloc) void {
        self.blocks.deinit(testing.allocator);
    }

    fn holds(self: *AsMalloc) usize {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.held;
    }

    fn hasMade(self: *AsMalloc) usize {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.made;
    }

    fn alloc(context: *anyopaque, length: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *AsMalloc = @ptrCast(@alignCast(context));
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.blocks.ensureUnusedCapacity(testing.allocator, 1) catch return null;
        const block = testing.allocator.rawAlloc(length, alignment, return_address) orelse return null;
        self.blocks.putAssumeCapacity(@intFromPtr(block), length);
        self.held += length;
        self.made += length;
        return block;
    }

    fn resize(_: *anyopaque, block: []u8, _: std.mem.Alignment, length: usize, _: usize) bool {
        return length <= block.len;
    }

    fn remap(context: *anyopaque, block: []u8, alignment: std.mem.Alignment, length: usize, return_address: usize) ?[*]u8 {
        return if (resize(context, block, alignment, length, return_address)) block.ptr else null;
    }

    fn free(context: *anyopaque, block: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        const self: *AsMalloc = @ptrCast(@alignCast(context));
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const length = self.blocks.fetchRemove(@intFromPtr(block.ptr)).?.value;
        self.held -= length;
        testing.allocator.rawFree(block.ptr[0..length], alignment, return_address);
    }
};

test "the memory that a long message was read into goes with it, at either end" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const long = try testing.allocator.alloc(u8, 8 << 20);
    defer testing.allocator.free(long);
    @memset(long, 'l');
    for ([_]Side{ .browser, .page }) |reads| {
        var memory: AsMalloc = .{};
        defer memory.deinit();
        var echo: Echo = .{};
        defer echo.deinit();
        const ends = try platform.newPageChannelPair();
        const reader: *Channel = try .create(memory.allocator(), ends[0], reads);
        defer reader.release();
        const speaker: *Channel = try .create(testing.allocator, ends[1], if (reads == .browser) .page else .browser);
        defer speaker.release();
        reader.listen(.network, echo.listener());
        const reading: std.Thread = try .spawn(.{}, Channel.run, .{reader});
        defer reading.join();
        defer speaker.close();
        try testing.expect(speaker.send(.network, long));
        echo.waitBytes(long.len);
        // (What is read behind it is read once its memory has gone.)
        try testing.expect(speaker.send(.network, "one"));
        echo.waitBytes(long.len + "one".len);
        errdefer std.debug.print("{t}: {d} bytes\n", .{ reads, memory.holds() });
        try testing.expect(memory.holds() <= 2 * usual_buffer);
    }
}

/// Hears a body in pieces, which come whole and in their order.
const Pieces = struct {
    next: std.atomic.Value(u32) = .init(0),
    is_wrong: std.atomic.Value(bool) = .init(false),

    const all = 200;
    const length = 64 * 1024;
    const Piece = struct { number: u32, is_last: bool, bytes: []const u8 };

    fn hear(context: *anyopaque, _: *Channel, message: Message) wire.Error!void {
        const self: *Pieces = @ptrCast(@alignCast(context));
        const piece = try wire.decode(message.bytes, testing.allocator, Piece);
        const number = self.next.load(.monotonic);
        if (piece.number != number or piece.is_last != (number == all - 1) or piece.bytes.len != length or !std.mem.allEqual(u8, piece.bytes, @truncate(number))) self.is_wrong.store(true, .monotonic);
        self.next.store(number + 1, .release);
    }

    fn wait(self: *Pieces, pieces: u32) void {
        while (self.next.load(.acquire) < pieces) std.Thread.yield() catch {};
    }
};

test "a body's pieces of 64 KB are read with no memory made for any of them" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var memory: AsMalloc = .{};
    defer memory.deinit();
    var hearer: Pieces = .{};
    const ends = try platform.newPageChannelPair();
    const browser: *Channel = try .create(testing.allocator, ends[0], .browser);
    defer browser.release();
    const page: *Channel = try .create(memory.allocator(), ends[1], .page);
    defer page.release();
    page.listen(.network, .{ .context = &hearer, .heard = Pieces.hear });
    const reading: std.Thread = try .spawn(.{}, Channel.run, .{page});
    defer reading.join();
    defer browser.close();
    var bytes: [Pieces.length]u8 = undefined;
    var before: usize = 0;
    for (0..Pieces.all) |i| {
        // (What the first one took is there for all of them. Each is heard before the next is said.)
        if (i == 1) before = memory.hasMade();
        @memset(&bytes, @truncate(i));
        try testing.expect(browser.tellSoon(.network, Pieces.Piece, .{ .number = @intCast(i), .is_last = i == Pieces.all - 1, .bytes = &bytes }));
        hearer.wait(@intCast(i + 1));
    }
    try testing.expect(!hearer.is_wrong.load(.monotonic));
    try testing.expectEqual(before, memory.hasMade());
}

test "a long last field goes out from where it stands: no memory is made for any of a body's pieces" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var memory: AsMalloc = .{};
    defer memory.deinit();
    var hearer: Pieces = .{};
    const ends = try platform.newPageChannelPair();
    const browser: *Channel = try .create(memory.allocator(), ends[0], .browser);
    defer browser.release();
    const page: *Channel = try .create(testing.allocator, ends[1], .page);
    defer page.release();
    page.listen(.network, .{ .context = &hearer, .heard = Pieces.hear });
    const reading: std.Thread = try .spawn(.{}, Channel.run, .{page});
    defer reading.join();
    defer browser.close();
    var bytes: [Pieces.length]u8 = undefined;
    var before: usize = 0;
    for (0..Pieces.all) |i| {
        // (Each is heard before the next is said: none waits for the system to take it.)
        if (i == 1) before = memory.hasMade();
        @memset(&bytes, @truncate(i));
        try testing.expect(browser.tellSoonWith(.network, Pieces.Piece, .{ .number = @intCast(i), .is_last = i == Pieces.all - 1, .bytes = "" }, &bytes));
        hearer.wait(@intCast(i + 1));
    }
    try testing.expect(!hearer.is_wrong.load(.monotonic));
    try testing.expectEqual(before, memory.hasMade());
}

test "a short last field waits with what is said soon, and a long one takes all of that along, before it" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const Said = struct { u8, []const u8 };
    var echo: Echo = .{};
    defer echo.deinit();
    var two: Two = try .init();
    two.page.listen(.network, echo.listener());
    try two.run();
    defer two.deinit();
    const long = try testing.allocator.alloc(u8, most_soon);
    defer testing.allocator.free(long);
    @memset(long, 'l');
    try testing.expect(two.browser.tellSoon(.network, Said, .{ 1, "one" }));
    try testing.expect(two.browser.tellSoonWith(.network, Said, .{ 2, "" }, "two"));
    try testing.expect(two.browser.tellSoonWith(.network, Said, .{ 3, "" }, ""));
    try testing.expectEqual(0, two.browser.writes.load(.acquire));
    try testing.expect(two.browser.tellSoonWith(.network, Said, .{ 4, "" }, long));
    try testing.expectEqual(1, two.browser.writes.load(.acquire));
    try testing.expectEqual(4, two.browser.sent.load(.acquire));
    echo.waitBytes("onetwo".len + long.len + 4 * 5);
    lock(&echo.mutex);
    defer unlock(&echo.mutex);
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqual(4, echo.messages.items.len);
    for (echo.messages.items, [_][]const u8{ "one", "two", "", long }, 1..) |message, text, number| {
        const said = try wire.decode(message, arena_state.allocator(), Said);
        try testing.expectEqual(number, said[0]);
        try testing.expectEqualStrings(text, said[1]);
    }
}

test "who asked is told each time that something was read, once its messages were heard" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const Hearer = struct {
        echo: *Echo,
        /// The bytes that had been heard by the last time.
        by_then: std.atomic.Value(usize) = .init(0),

        fn hear(context: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.by_then.store(self.echo.bytes.load(.acquire), .release);
        }
    };
    var echo: Echo = .{};
    defer echo.deinit();
    var hearer: Hearer = .{ .echo = &echo };
    var two: Two = try .init();
    two.browser.listen(.network, echo.listener());
    two.browser.after_read = .{ .context = &hearer, .call = Hearer.hear };
    try two.run();
    defer two.deinit();
    for ([_][]const u8{ "one", "two", "three" }, [_]usize{ 3, 6, 11 }) |message, bytes| {
        try testing.expect(two.page.send(.network, message));
        while (hearer.by_then.load(.acquire) < bytes) try std.Thread.yield();
    }
}

test "the end of one process fails the other's calls, tells its services once, and nothing is said any more" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const Silent = struct {
        asked: std.atomic.Value(u32) = .init(0),
        fn hear(context: *anyopaque, _: *Channel, _: Message) wire.Error!void {
            const self: *@This() = @ptrCast(@alignCast(context));
            _ = self.asked.fetchAdd(1, .release);
        }
    };
    var silent: Silent = .{};
    var echo: Echo = .{};
    defer echo.deinit();
    var two: Two = try .init();
    two.browser.listen(.cookies, .{ .context = &silent, .heard = Silent.hear });
    two.page.listen(.cookies, echo.listener());
    try two.run();
    const Asker = struct {
        fn ask(channel: *Channel, result: *Channel.CallError![]u8) void {
            result.* = channel.call(.cookies, "never answered", testing.allocator);
        }
    };
    var result: Channel.CallError![]u8 = "";
    const asker: std.Thread = try .spawn(.{}, Asker.ask, .{ two.page, &result });
    while (silent.asked.load(.acquire) == 0) try std.Thread.yield();
    two.browser.close();
    asker.join();
    try testing.expectError(error.Gone, result);
    for (two.threads) |thread| thread.join();
    try testing.expectEqual(1, echo.over.load(.acquire));
    try testing.expect(!two.page.send(.cookies, "too late"));
    try testing.expect(!two.browser.send(.cookies, "too late"));
    try testing.expectError(error.Gone, two.page.call(.cookies, "too late", testing.allocator));
    try testing.expectEqual(End.closed, two.browser.ended.load(.acquire));
    try testing.expectEqual(End.gone, two.page.ended.load(.acquire));
    two.page.release();
    two.browser.release();
}

/// Answers "long" with more than a message has room for, and anything else with itself.
const TooLong = struct {
    /// Nothing is written to it, and nothing read: it takes no memory.
    bytes: []u8,

    // page-allocator: a test's 256 MB of pages that nobody touches; any other allocator writes to them where the build checks.
    const pages = std.heap.page_allocator;

    fn init() !TooLong {
        // (Not `alloc`, which writes to all of it as well.)
        const bytes = pages.rawAlloc(max_frame + 1, .@"1", @returnAddress()) orelse return error.OutOfMemory;
        return .{ .bytes = bytes[0 .. max_frame + 1] };
    }

    fn deinit(self: *TooLong) void {
        pages.rawFree(self.bytes, .@"1", @returnAddress());
    }

    fn hear(context: *anyopaque, channel: *Channel, message: Message) wire.Error!void {
        const self: *TooLong = @ptrCast(@alignCast(context));
        channel.answer(.cookies, message.call.?, if (std.mem.eql(u8, message.bytes, "long")) self.bytes else message.bytes);
    }
};

test "what no message has room for never ends the browser's process: a call is refused, and a page's process is let go of" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var long: TooLong = try .init();
    defer long.deinit();
    var two: Two = try .init();
    two.browser.listen(.cookies, .{ .context = &long, .heard = TooLong.hear });
    try two.run();
    // A question that is too long, and one whose answer is.
    try testing.expectError(error.Refused, two.page.call(.cookies, long.bytes, testing.allocator));
    try testing.expectError(error.Refused, two.page.call(.cookies, "long", testing.allocator));
    const answered = try two.page.call(.cookies, "short", testing.allocator);
    defer testing.allocator.free(answered);
    try testing.expectEqualStrings("short", answered);
    // What is only said is not said in part.
    try testing.expect(!two.browser.send(.cookies, long.bytes));
    for (two.threads) |thread| thread.join();
    try testing.expectEqual(End.closed, two.browser.ended.load(.acquire));
    try testing.expectEqual(End.gone, two.page.ended.load(.acquire));
    two.page.release();
    two.browser.release();
}

test "a page's process that says what is no message is cut off" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    const good: Header = .{ .length = 4, .service = @backingInt(Service.cookies), .kind = @backingInt(Kind.message), .call = 0 };
    var no_service = good;
    no_service.service = Service.count;
    var no_kind = good;
    no_kind.kind = 4;
    var too_long = good;
    too_long.length = most_said + 1;
    var an_answer = good;
    an_answer.kind = @backingInt(Kind.answer);
    an_answer.call = 1;
    var no_caller = good;
    no_caller.kind = @backingInt(Kind.call);
    var from_a_message = good;
    from_a_message.call = 7;
    for ([_]Header{ no_service, no_kind, too_long, an_answer, no_caller, from_a_message }) |bad| {
        var echo: Echo = .{};
        defer echo.deinit();
        const ends = try platform.newPageChannelPair();
        const browser: *Channel = try .create(testing.allocator, ends[0], .browser);
        defer browser.release();
        browser.listen(.cookies, echo.listener());
        defer platform.pageChannelClose(ends[1]);
        _ = try platform.pageChannelWrite(ends[1], .from(std.mem.asBytes(&good)), .from("good"), true);
        _ = try platform.pageChannelWrite(ends[1], .from(std.mem.asBytes(&bad)), .from("evil"), true);
        browser.run();
        try testing.expectEqual(End.malformed, browser.ended.load(.acquire));
        try testing.expectEqual(1, echo.messages.items.len);
        try testing.expectEqual(1, echo.over.load(.acquire));
    }
    // A service's own word for it does the same.
    var echo: Echo = .{};
    defer echo.deinit();
    var two: Two = try .init();
    two.browser.listen(.cookies, echo.listener());
    try two.run();
    try testing.expect(two.page.send(.cookies, "nonsense"));
    for (two.threads) |thread| thread.join();
    try testing.expectEqual(End.malformed, two.browser.ended.load(.acquire));
    two.page.release();
    two.browser.release();
}
