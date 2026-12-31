//! The network of a page's process: it has none, and asks the browser's process for
//! every transfer (messages.zig; GitHub #691).
//!
//! It stands where the network thread stands in one process (`FarEnd`): an agent's
//! scheduler starts a transfer, and its Exchange, its Port and `pump` are what
//! they always are. Who publishes the news is the thread that reads the process's
//! channel instead of the network thread, and what an agent has read of a body is
//! said to the browser's process, which sends no more than `max_buffered` past
//! it.
//!
//! One for a page's process, made before anything runs in it, for the one network
//! context that its Browser has (`NetworkContext.channel`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const ipc = @import("ipc");
const platform = @import("platform");
const backend = @import("backend.zig");
const messages = @import("messages.zig");
const scheduler = @import("scheduler.zig");
const Exchange = scheduler.Exchange;
const Port = scheduler.Port;
const NetworkRequest = backend.NetworkRequest;
const NetworkResponse = backend.NetworkResponse;
const NetworkError = backend.NetworkError;
const BlockingWait = @import("../internal/blocking_wait.zig").BlockingWait;
const FromPage = messages.FromPage;
const FromBrowser = messages.FromBrowser;
const FarSocket = @import("sockets.zig").FarSocket;

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

/// How much of a body an agent reads before it says so: a small one costs no
/// message, and a long one never waits, with three times as much still allowed.
const said_from: usize = scheduler.max_buffered / 4;
/// A request's body goes in pieces of this, so that neither process holds it twice
/// at once.
const upload_piece: usize = 256 * 1024;
/// What the reading thread keeps of the memory that a message took to read.
const kept_arena: usize = 64 * 1024;

pub const NetworkChannel = struct {
    /// Thread-safe, and there after every agent: the network context's.
    allocator: Allocator,
    /// BORROWED: the process's.
    channel: *ipc.Channel,
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: each transfer that the browser's process has and that has not
    /// ended, with a reference.
    transfers: std.AutoArrayHashMapUnmanaged(messages.Id, *Exchange) = .empty,
    /// And each WebSocket that the page has not let go of.
    sockets: std.AutoArrayHashMapUnmanaged(messages.Id, *FarSocket) = .empty,
    /// The last number that was given. Under `mutex` and `numbering`: the browser's process
    /// hears the numbers in their order, whichever threads ask, so whoever takes one has
    /// `numbering` until that is said. (Not `mutex`, which the reading thread takes: a write
    /// may wait.) LOCK ORDER: `numbering`, then `mutex`.
    last: messages.Id = 0,
    numbering: std.Io.Mutex = .init,
    /// Nobody hears what is asked any more.
    is_over: bool = false,
    /// The reading thread's, for one message at a time.
    arena: std.heap.ArenaAllocator,

    /// Before `channel` runs, and there until it has (`destroy`).
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*NetworkChannel {
        const self = try allocator.create(NetworkChannel);
        self.* = .{ .allocator = allocator, .channel = channel, .arena = .init(allocator) };
        channel.listen(.network, .{ .context = self, .heard = heard, .over = over });
        return self;
    }

    /// The channel runs no more, and every agent has ended.
    pub fn destroy(self: *NetworkChannel) void {
        self.settleAll();
        self.transfers.deinit(self.allocator);
        self.sockets.deinit(self.allocator);
        self.arena.deinit();
        self.allocator.destroy(self);
    }

    /// Ask for `request`, whose news is `ex`'s. Any thread. It waits until the system
    /// has the request, as any write does: from then on the browser's process sends it,
    /// whatever becomes of this one.
    pub fn start(self: *NetworkChannel, ex: *Exchange, request: *const NetworkRequest) Allocator.Error!void {
        const body = request.body orelse "";
        var first: messages.Request = .of(request);
        if (first.body) |all| first.body = all[0..@min(all.len, upload_piece)];
        var is_heard = is_heard: {
            lock(&self.numbering);
            defer unlock(&self.numbering);
            {
                lock(&self.mutex);
                defer unlock(&self.mutex);
                self.last += 1;
                ex.id = self.last;
                if (!self.is_over) {
                    try self.transfers.put(self.allocator, ex.id, ex);
                    _ = ex.retain();
                }
            }
            break :is_heard self.tell(.{ .start = .{ .id = ex.id, .request = first, .body_len = body.len } });
        };
        var at: usize = @min(body.len, upload_piece);
        while (is_heard and at < body.len) {
            const piece = body[at..@min(body.len, at + upload_piece)];
            is_heard = self.tell(.{ .more_body = .{ .id = ex.id, .bytes = piece } });
            at += piece.len;
        }
        if (is_heard) return ex.sent.store(true, .release);
        // The channel is over. Unless `over` had it among the others, it ends here.
        const had = self.take(ex.id);
        if (had or self.isOver()) settle(ex, NetworkError.ConnectionReset, .{});
        if (had) ex.release();
    }

    /// Have the browser's process keep `request`, which the page is to send later, and send it, behind `preflight` where that is
    /// needed, should this process go before it has sent it itself (`NetworkRequest.instead_of`) or taken it back (`takeBack`): its
    /// number for both. 0: nobody hears it. `behind`: the preflight's transfer, if it has gone out. Any thread.
    pub fn putOff(self: *NetworkChannel, request: *const NetworkRequest, preflight: ?*const NetworkRequest, behind: messages.Id) messages.Id {
        lock(&self.numbering);
        defer unlock(&self.numbering);
        const id = id: {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            self.last += 1;
            break :id self.last;
        };
        return if (self.tell(.{ .later = .{ .id = id, .request = .of(request), .preflight = if (preflight) |its| .of(its) else null, .behind = behind } })) id else 0;
    }

    /// The page has given `id` up, which it had put off. (Nothing comes of one that it has sent.)
    pub fn takeBack(self: *NetworkChannel, id: messages.Id) void {
        _ = self.tell(.{ .cancel = id });
    }

    /// `NetworkScheduler.startEarly`: the browser's process makes it, or not, and says nothing of it.
    pub fn startEarly(self: *NetworkChannel, request: *const NetworkRequest) void {
        const its: messages.Request = .of(request);
        _ = self.tell(.{ .early = .{
            .what = switch (request.early) {
                .no => return,
                .connection => .connection,
                .lookup => .lookup,
            },
            .url = its.url,
            .connection_key = its.connection_key,
            .reach = its.reach,
        } });
    }

    /// The agent wants nothing more of `ex` (`Exchange.cancelled`).
    pub fn cancel(self: *NetworkChannel, ex: *Exchange) void {
        if (!self.take(ex.id)) return;
        _ = self.tell(.{ .cancel = ex.id });
        ex.release();
    }

    /// The agent has read `bytes` more of `ex`'s body.
    pub fn taken(self: *NetworkChannel, ex: *Exchange, bytes: usize) void {
        ex.owed += bytes;
        if (ex.owed < said_from) return;
        _ = self.tell(.{ .taken = .{ .id = ex.id, .bytes = ex.owed } });
        ex.owed = 0;
    }

    /// HTTP fetch has let the response of `transfer` through, or not: the
    /// browser's process stores it now, or never (`NetworkResponse.held_store`). What this
    /// thread asks for after this is answered by what is stored.
    pub fn decideStore(self: *NetworkChannel, transfer: messages.Id, is_let_through: bool) void {
        _ = self.tell(.{ .decided = .{ .id = transfer, .keep = is_let_through } });
    }

    /// The answer to `transfer`, which asks for a password, is the page's, or a client has given
    /// one (`NetworkResponse.untold`).
    pub fn tellAnswer(self: *NetworkChannel, transfer: messages.Id, is_told: bool) void {
        _ = self.tell(.{ .told = .{ .id = transfer, .is_told = is_told } });
    }

    /// What a preflight allowed is not to be relied on (http_fetch.zig clearPreflightEntries).
    pub fn forgetPreflight(self: *NetworkChannel, partition: []const u8, origin: []const u8, url: []const u8) void {
        _ = self.tell(.{ .forget_preflight = .{ .partition = partition, .origin = origin, .url = url } });
    }

    /// Whether the preflight to `url` that `ask` stands for need not go out, for what an earlier
    /// one allowed. It waits for the browser's process.
    pub fn remembersPreflight(self: *NetworkChannel, url: []const u8, ask: *const NetworkRequest.PreflightAsk) bool {
        return self.is(.{ .remembers_preflight = .{ .url = url, .ask = ask.* } });
    }

    /// What of the icon at `url` waits for no answer (NetworkContext.noteMissingIcon and
    /// forgetMissingIcon).
    pub fn tellOfIcon(self: *NetworkChannel, what: FromPage.Icon.What, site: []const u8, url: []const u8) void {
        _ = self.tell(.{ .icon = .{ .what = what, .site = site, .url = url } });
    }

    /// And what does (NetworkContext.isIconMissing; devtools/fetch_observer.zig `iconToldOf`).
    pub fn askOfIcon(self: *NetworkChannel, what: FromPage.Icon.What, site: []const u8, url: []const u8) bool {
        return self.is(.{ .icon = .{ .what = what, .site = site, .url = url } });
    }

    /// The answer of the browser's process. False: there is none.
    fn is(self: *NetworkChannel, question: FromPage) bool {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        return self.channel.ask(.network, FromPage, question, bool, arena.allocator()) catch false;
    }

    // -- WebSockets -----------------------------------------------------------

    /// Ask for the connection of `socket`, which hears of it from here on.
    pub fn openSocket(self: *NetworkChannel, socket: *FarSocket, request: messages.Socket.Open) Allocator.Error!void {
        lock(&self.numbering);
        defer unlock(&self.numbering);
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            self.last += 1;
            socket.id = self.last;
            if (self.is_over) return socket.end(error.ConnectionLost);
            try self.sockets.put(self.allocator, socket.id, socket);
            _ = socket.ref();
        }
        var its = request;
        its.id = socket.id;
        _ = self.tellSocket(.{ .open = its });
    }

    pub fn tellSocket(self: *NetworkChannel, said: messages.Socket.Ask) bool {
        return self.tell(.{ .socket = said });
    }

    /// The page lets `socket` go.
    pub fn releaseSocket(self: *NetworkChannel, socket: *FarSocket) void {
        const its = self.takeSocket(socket.id) orelse return;
        _ = self.tellSocket(.{ .release = socket.id });
        its.unref();
    }

    fn takeSocket(self: *NetworkChannel, id: messages.Id) ?*FarSocket {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.sockets.fetchSwapRemove(id) orelse return null).value;
    }

    fn findSocket(self: *NetworkChannel, id: messages.Id) ?*FarSocket {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.sockets.get(id) orelse return null).ref();
    }

    /// `request` and its whole answer, for a thread that has nothing else to do until
    /// it is there, or until `blocking` is over. `sent` is how many times the network
    /// sent it, and whether by a proxy.
    pub fn sendAndWait(self: *NetworkChannel, request: *const NetworkRequest, blocking: ?*BlockingWait, sent: *scheduler.StreamClient.Ended) NetworkError!NetworkResponse {
        const port = Port.create(self.allocator) catch return NetworkError.OutOfMemory;
        defer {
            port.close();
            port.release();
        }
        const ex = try Exchange.create(self.allocator, .{ .channel = self }, port, request, false);
        defer ex.release();
        if (blocking) |wait| wait.enter(.{ .context = port, .wake = Port.look });
        defer if (blocking) |wait| wait.leave();
        self.start(ex, request) catch return NetworkError.OutOfMemory;
        while (true) {
            const seen = port.seq.load(.acquire);
            lock(&ex.mutex);
            const ended = ex.end;
            ex.end = null;
            if (ended == null) if (blocking) |wait| if (wait.over()) {
                ex.cancelled = true;
                unlock(&ex.mutex);
                self.cancel(ex);
                return NetworkError.Aborted;
            };
            unlock(&ex.mutex);
            if (ended) |end| {
                sent.* = .{ .at_ns = end.at_ns, .requests_sent = end.requests_sent, .by_proxy = end.by_proxy, .framing = end.framing };
                return end.result.complete;
            }
            port.waitBehind(seen, std.time.ms_per_s);
        }
    }

    fn tell(self: *NetworkChannel, said: FromPage) bool {
        return self.channel.tell(.network, FromPage, said);
    }

    fn isOver(self: *NetworkChannel) bool {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.is_over;
    }

    /// `id` is a transfer no more: whether it was one, whose reference is the
    /// caller's now.
    fn take(self: *NetworkChannel, id: messages.Id) bool {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.transfers.swapRemove(id);
    }

    /// The transfer `id`, with a reference. Null: it was cancelled meanwhile.
    fn find(self: *NetworkChannel, id: messages.Id) ?*Exchange {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.transfers.get(id) orelse return null).retain();
    }

    // -- The reading thread ---------------------------------------------------

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *NetworkChannel = @ptrCast(@alignCast(context));
        defer _ = self.arena.reset(.{ .retain_with_limit = kept_arena });
        const all = try ipc.wire.decode(message.bytes, self.arena.allocator(), FromBrowser);
        switch (all) {
            .news => |*said| {
                const ex = self.find(said.id) orelse return;
                defer ex.release();
                const is_over = said.end != null and self.take(said.id);
                defer if (is_over) ex.release();
                var response: ?NetworkResponse = null;
                if (said.head) |*head| response = head.toResponse(ex.allocator) catch return self.noMemory(ex, is_over);
                lock(&ex.mutex);
                const is_kept = ex.cancelled or keep(ex, said.bytes);
                if (is_kept and !ex.cancelled) if (response) |its| {
                    ex.head = its;
                    response = null;
                };
                ex.encoded = said.encoded;
                // (Under one lock: the agent finds the end with what came with it.)
                if (is_kept and is_over) setEnd(ex, said.end.?.result, .{ .at_ns = said.end.?.at_ns, .requests_sent = said.end.?.requests_sent, .by_proxy = said.end.?.by_proxy, .framing = said.end.?.framing });
                unlock(&ex.mutex);
                if (response) |*its| its.deinit();
                if (!is_kept) return self.noMemory(ex, is_over);
                if (ex.streamed or is_over) return ex.port.post(ex);
                // A whole answer is read as it comes: it has no bound in one process
                // either.
                self.taken(ex, said.bytes.len);
            },
            .socket => |*news| {
                const socket = self.findSocket(news.id()) orelse return;
                defer socket.unref();
                socket.hear(news) catch {
                    // It goes no further: what comes next would have a hole before it.
                    socket.end(error.OutOfMemory);
                    self.releaseSocket(socket);
                };
            },
        }
    }

    /// The browser's process has gone.
    fn over(context: *anyopaque, _: *ipc.Channel) void {
        const self: *NetworkChannel = @ptrCast(@alignCast(context));
        self.settleAll();
    }

    fn settleAll(self: *NetworkChannel) void {
        lock(&self.mutex);
        self.is_over = true;
        var transfers = self.transfers;
        self.transfers = .empty;
        var sockets = self.sockets;
        self.sockets = .empty;
        unlock(&self.mutex);
        for (sockets.values()) |socket| {
            socket.end(error.ConnectionLost);
            socket.unref();
        }
        sockets.deinit(self.allocator);
        for (transfers.values()) |ex| {
            settle(ex, NetworkError.ConnectionReset, .{});
            ex.release();
        }
        transfers.deinit(self.allocator);
    }

    /// There is no memory for what came of `ex`; `is_over`: with its end, and it is nobody's any
    /// more.
    fn noMemory(self: *NetworkChannel, ex: *Exchange, is_over: bool) void {
        if (is_over) settle(ex, NetworkError.OutOfMemory, .{}) else self.giveUp(ex);
    }

    fn giveUp(self: *NetworkChannel, ex: *Exchange) void {
        if (!self.take(ex.id)) return;
        _ = self.tell(.{ .cancel = ex.id });
        settle(ex, NetworkError.OutOfMemory, .{});
        ex.release();
    }

    /// Under `ex.mutex`: `bytes` behind what there is of the body, in the buffer that is
    /// being filled while there is room in it, or in one that the agent has given
    /// back. False: no memory.
    fn keep(ex: *Exchange, bytes: []const u8) bool {
        if (bytes.len == 0) return true;
        const allocator = ex.allocator;
        const filling = if (ex.body.items.len == 0) null else &ex.body.items[ex.body.items.len - 1];
        if (filling) |buffer| if (buffer.unusedCapacitySlice().len >= bytes.len) {
            buffer.appendSliceAssumeCapacity(bytes);
            ex.body_len += bytes.len;
            return true;
        };
        ex.body.ensureUnusedCapacity(allocator, 1) catch return false;
        var buffer = ex.spare.pop() orelse Exchange.Bytes.empty;
        ex.spare_capacity -= buffer.capacity;
        // A small body has a small block; one that has filled one has more to come.
        const want = if (filling == null) std.math.ceilPowerOfTwo(usize, bytes.len) catch bytes.len else @max(bytes.len, messages.piece_len);
        buffer.ensureTotalCapacityPrecise(allocator, @max(want, buffer.capacity)) catch {
            buffer.deinit(allocator);
            return false;
        };
        buffer.appendSliceAssumeCapacity(bytes);
        ex.body.appendAssumeCapacity(buffer);
        ex.body_len += bytes.len;
        return true;
    }

    const Told = struct { at_ns: u64 = 0, requests_sent: u32 = 0, by_proxy: bool = false, framing: u64 = 0 };

    /// `ex` is over, for its agent to hear.
    fn settle(ex: *Exchange, result: NetworkError!void, told: Told) void {
        lock(&ex.mutex);
        setEnd(ex, result, told);
        unlock(&ex.mutex);
        ex.port.post(ex);
    }

    /// Under `ex.mutex`.
    fn setEnd(ex: *Exchange, result: NetworkError!void, told: Told) void {
        if (!ex.cancelled) ex.end = .{
            .result = if (ex.streamed) .{ .stream = result } else .{ .complete = if (result) |_| whole(ex) else |err| err },
            .at_ns = if (told.at_ns != 0) told.at_ns else platform.monotonicNow().ns,
            .requests_sent = told.requests_sent,
            .by_proxy = told.by_proxy,
            .framing = told.framing,
        };
    }

    /// Under `ex.mutex`: the head with all of the body.
    fn whole(ex: *Exchange) NetworkError!NetworkResponse {
        const allocator = ex.allocator;
        var response = ex.head orelse return NetworkError.ProtocolError;
        ex.head = null;
        errdefer response.deinit();
        response.encoded_body_size = ex.encoded;
        if (ex.body_len == 0) return response;
        if (ex.body.items.len == 1) {
            response.body = ex.body.items[0].toOwnedSlice(allocator) catch return NetworkError.OutOfMemory;
            return response;
        }
        const body = allocator.alloc(u8, ex.body_len) catch return NetworkError.OutOfMemory;
        var at: usize = 0;
        for (ex.body.items) |buffer| {
            @memcpy(body[at..][0..buffer.items.len], buffer.items);
            at += buffer.items.len;
        }
        response.body = body;
        return response;
    }
};
