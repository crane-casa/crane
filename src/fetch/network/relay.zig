//! The browser's end of a page's process's network (messages.zig; GitHub #691): it
//! starts the transfers that the page asks for on the network thread of the page's
//! browser context, and sends their news.
//!
//! The network thread itself says what it publishes: it has a Port, as an agent's
//! transfers have, with somebody who takes the news where there is some
//! (`Port.Taker`) in place of a list that an agent looks through. So a response goes
//! through no third thread, and one page's process costs none.
//!
//! WHAT IS LOOKED AT. A page's process may say anything: whoever has found a way
//! through the engine speaks for it. So:
//! - which network it speaks to is the relay's own (`context`): no message names one,
//!   nor a proxy, a certificate option or a timeout (messages.Request has no such field);
//! - what no such process says - a number twice, more taken than was sent - ends the
//!   channel, and the page's process with it (`error.Malformed`);
//! - a request that may not go out is refused (`refusal`): Chrome's network service
//!   looks for the same in what a renderer asks (services/network/public/cpp/
//!   header_util.cc IsRequestHeaderSafe, services/network/cors/cors_url_loader_factory.cc
//!   CorsURLLoaderFactory::IsValidRequest).
//! Whether the page may speak for the origin that it names, and may ask of the local
//! network what it asks, is its record's to say once there is one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const platform = @import("platform");
const backend = @import("backend.zig");
const messages = @import("messages.zig");
const scheduler = @import("scheduler.zig");
const NetworkContext = @import("network_context.zig").NetworkContext;
const Transfer = @import("curl_backend.zig").Transfer;
const Exchange = scheduler.Exchange;
const Port = scheduler.Port;
const NetworkRequest = backend.NetworkRequest;
const NetworkResponse = backend.NetworkResponse;
const NetworkError = backend.NetworkError;
const Route = backend.Route;
const FromPage = messages.FromPage;
const FromBrowser = messages.FromBrowser;
const sockets = @import("sockets.zig");
const RelayedSocket = sockets.RelayedSocket;
const CookieJar = @import("cookiestore").CookieJar;
const cookies = @import("../algorithms/cookies.zig");
const clear_site_data = @import("../algorithms/clear_site_data.zig");
const relay_cache = @import("relay_cache.zig");
const Cached = relay_cache.Cached;
const Waiting = relay_cache.Waiting;
const Answer = relay_cache.Answer;
const StoredResponse = @import("../cache/stored_response.zig").StoredResponse;

const log = std.log.scoped(.network_relay);

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

/// What the reading thread keeps of the memory that a message took to read.
const kept_arena: usize = 64 * 1024;
/// How much of a body may be under way to the page's process.
const max_under_way = scheduler.max_buffered;
/// What a request may have as its body that goes on when its page's process has gone:
/// Fetch's limit for all that one group keeps (HTTP-network-or-cache fetch 8.10.5).
const kept_body: usize = 64 * 1024;
/// And for how long it goes on (AgentFetches.kept_limit_ms).
const kept_ns: u64 = 30 * std.time.ns_per_s;

pub const NetworkRelay = struct {
    /// Thread-safe, and there as long as the context is.
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    /// BORROWED: the page's browser context's, there after every relay.
    context: *NetworkContext,
    /// The page's browser context's. BORROWED, as `context`. Null: it has no cookies.
    jar: ?*CookieJar,
    channel: *ipc.Channel,
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: where the network thread finds this relay. Null once the page's
    /// process has gone; each exchange has a reference of its own.
    port: ?*Port,
    /// Under `mutex`: what the page asked for, until it was told the end of it or wants it
    /// no more.
    transfers: std.AutoHashMapUnmanaged(messages.Id, Going) = .empty,
    /// The stores that wait for the page's word (`FromPage.decided`), each with a
    /// reference.
    stores: std.AutoHashMapUnmanaged(messages.Id, *Cached) = .empty,
    /// The network thread looks after what waits for another response (`lookAtWaiting`).
    is_attended: bool = false,
    /// And the page's WebSockets.
    sockets_open: std.AutoHashMapUnmanaged(messages.Id, *RelayedSocket) = .empty,
    /// Nobody is left to tell anything.
    is_over: std.atomic.Value(bool) = .init(false),

    // -- The reading thread's -------------------------------------------------
    /// Requests whose body is still coming.
    uploads: std.AutoHashMapUnmanaged(messages.Id, *Upload) = .empty,
    last: messages.Id = 0,
    /// For one message at a time.
    arena: std.heap.ArenaAllocator,

    /// What becomes of a request.
    const Going = union(enum) {
        /// The network has it. A reference, OWNED.
        exchange: *Exchange,
        /// It waits for another one's response. OWNED, unless it `begins`.
        waiting: *Waiting,
        /// A stored response is on its way to the page. OWNED.
        answer: *Answer,

        fn is(self: Going, other: *const anyopaque) bool {
            return switch (self) {
                inline else => |its| @as(*const anyopaque, @ptrCast(its)) == other,
            };
        }
    };

    /// `Gone`: the page wants it no more, or its process has gone. Nobody is told anything.
    const BeginError = NetworkError || error{Gone};

    const Upload = struct {
        arena: std.heap.ArenaAllocator,
        request: messages.Request,
        body: std.ArrayList(u8) = .empty,
        body_len: usize,

        fn destroy(self: *Upload, allocator: Allocator) void {
            self.arena.deinit();
            allocator.destroy(self);
        }
    };

    /// For the page's process at the other end of `channel`, on the network of
    /// `context` and with the cookies of `jar`. Before the channel runs. It is let go (`release`) once the channel
    /// runs no more.
    pub fn create(context: *NetworkContext, jar: ?*CookieJar, channel: *ipc.Channel) Allocator.Error!*NetworkRelay {
        const allocator = context.allocator;
        const self = try allocator.create(NetworkRelay);
        errdefer allocator.destroy(self);
        const port = try Port.create(allocator);
        self.* = .{ .allocator = allocator, .context = context, .jar = jar, .channel = channel.retain(), .port = port, .arena = .init(allocator) };
        port.taker = .{ .context = self.ref(), .take = take, .release = letGo };
        channel.listen(.network, .{ .context = self, .heard = heard, .over = over });
        return self;
    }

    pub fn ref(self: *NetworkRelay) *NetworkRelay {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *NetworkRelay) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        std.debug.assert(self.transfers.count() == 0 and self.sockets_open.count() == 0 and self.stores.count() == 0);
        self.transfers.deinit(self.allocator);
        self.stores.deinit(self.allocator);
        self.sockets_open.deinit(self.allocator);
        self.dropUploads();
        self.uploads.deinit(self.allocator);
        self.arena.deinit();
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn letGo(context: *anyopaque) void {
        const self: *NetworkRelay = @ptrCast(@alignCast(context));
        self.release();
    }

    /// How many WebSockets it has.
    pub fn socketsOpen(self: *NetworkRelay) usize {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.sockets_open.count();
    }

    /// How many transfers the page's process has on their way.
    pub fn inFlight(self: *NetworkRelay) usize {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.transfers.count();
    }

    // -- The reading thread ---------------------------------------------------

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *NetworkRelay = @ptrCast(@alignCast(context));
        defer _ = self.arena.reset(.{ .retain_with_limit = kept_arena });
        const all = try ipc.wire.decode(message.bytes, self.arena.allocator(), FromPage);
        switch (all) {
            .start => |*said| try self.asked(said),
            .more_body => |said| {
                // (One that was refused, or cancelled, has pieces that were on their way.)
                const upload = self.uploads.get(said.id) orelse return if (said.id > self.last) error.Malformed;
                if (said.bytes.len > upload.body_len - upload.body.items.len) return error.Malformed;
                upload.body.appendSlice(upload.arena.allocator(), said.bytes) catch return self.dropUpload(said.id, NetworkError.OutOfMemory);
                if (upload.body.items.len < upload.body_len) return;
                upload.request.body = upload.body.items;
                _ = self.begin(upload.arena.allocator(), said.id, &upload.request.asked(), null);
                self.dropUpload(said.id, null);
            },
            .taken => |said| {
                const ex = (try self.taken(said.id, said.bytes)) orelse return;
                defer ex.release();
                lock(&ex.mutex);
                const is_true = said.bytes <= ex.under_way;
                if (is_true) ex.under_way -= @intCast(said.bytes);
                const goes_on = ex.reader_paused and ex.under_way <= max_under_way / 2;
                if (goes_on) ex.reader_paused = false;
                unlock(&ex.mutex);
                if (!is_true) return error.Malformed;
                if (goes_on) ex.far.thread.poke();
            },
            .cancel => |id| {
                if (id > self.last) return error.Malformed;
                self.dropUpload(id, null);
                lock(&self.mutex);
                const going = if (self.transfers.fetchRemove(id)) |its| its.value else null;
                const is_ours = if (going) |its| its != .waiting or !its.waiting.begins else false;
                unlock(&self.mutex);
                if (is_ours) switch (going.?) {
                    .exchange => |ex| end(ex),
                    .waiting => |waiting| waiting.destroy(),
                    .answer => |its| its.destroy(self.allocator),
                };
            },
            .decided => |said| {
                if (said.id > self.last) return error.Malformed;
                lock(&self.mutex);
                const store = self.stores.fetchRemove(said.id);
                unlock(&self.mutex);
                const cached = if (store) |its| its.value else return;
                defer cached.unref();
                if (cached.decide(said.keep)) if (self.context.networkThread()) |thread| thread.poke();
            },
            .socket => |*said| try self.askedOfSocket(said),
        }
    }

    fn askedOfSocket(self: *NetworkRelay, said: *const messages.Socket.Ask) ipc.wire.Error!void {
        const id = switch (said.*) {
            .open => |*asked_| return self.openSocket(asked_),
            .frame => |its| its.id,
            .taken => |its| its.id,
            .release => |its| its,
        };
        if (id > self.last) return error.Malformed;
        const thread = self.context.networkThread() orelse return;
        if (said.* == .release) {
            const socket = self.takeSocket(id) orelse return;
            socket.letGo();
            thread.poke();
            return socket.unref();
        }
        // (One that has ended, or was refused, may have what was on its way.)
        const socket = self.findSocket(id) orelse return;
        defer socket.unref();
        const is_true = switch (said.*) {
            .frame => |its| socket.frame(its.kind, its.bytes, its.is_last) catch {
                self.saySocket(.{ .over = .{ .id = id, .lost = false } });
                socket.letGo();
                self.forgetSocket(socket);
                return thread.poke();
            },
            .taken => |its| socket.taken(its.bytes),
            .open, .release => unreachable,
        };
        if (!is_true) return error.Malformed;
        thread.poke();
    }

    fn openSocket(self: *NetworkRelay, asked_: *const messages.Socket.Open) ipc.wire.Error!void {
        if (asked_.id <= self.last) return error.Malformed;
        self.last = asked_.id;
        if (sockets.refusal(asked_)) |why| {
            log.warn("a page's process asked for a WebSocket that may not be opened: {s}", .{why});
            return self.saySocket(.{ .over = .{ .id = asked_.id, .lost = false } });
        }
        self.startSocket(asked_) catch self.saySocket(.{ .over = .{ .id = asked_.id, .lost = false } });
    }

    fn startSocket(self: *NetworkRelay, asked_: *const messages.Socket.Open) !void {
        const thread = self.context.networkThread() orelse return error.NoNetwork;
        const socket: *RelayedSocket = try .create(self, asked_);
        defer socket.unref();
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            try self.sockets_open.put(self.allocator, socket.id, socket);
            _ = socket.ref();
        }
        const attendant = socket.attendant();
        thread.attendTo(attendant) catch |err| {
            attendant.gone(attendant.context);
            self.forgetSocket(socket);
            return err;
        };
    }

    fn findSocket(self: *NetworkRelay, id: messages.Id) ?*RelayedSocket {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.sockets_open.get(id) orelse return null).ref();
    }

    fn takeSocket(self: *NetworkRelay, id: messages.Id) ?*RelayedSocket {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.sockets_open.fetchRemove(id) orelse return null).value;
    }

    /// `socket` has ended by itself.
    pub fn forgetSocket(self: *NetworkRelay, socket: *RelayedSocket) void {
        if (self.takeSocket(socket.id)) |its| its.unref();
    }

    pub fn saySocket(self: *NetworkRelay, news: messages.Socket.News) void {
        self.say(.{ .socket = news });
    }

    fn asked(self: *NetworkRelay, said: *const FromPage.Start) ipc.wire.Error!void {
        const first = said.request.body orelse "";
        if (said.id <= self.last or said.body_len < first.len or (said.request.body == null and said.body_len != 0)) return error.Malformed;
        const body_len = std.math.cast(usize, said.body_len) orelse return error.Malformed;
        self.last = said.id;
        if (refusal(&said.request, body_len)) |why| {
            log.warn("a page's process asked for what may not be sent: {s}", .{why});
            return self.sayEnd(said.id, NetworkError.InvalidUrl, .{});
        }
        if (first.len == body_len) {
            _ = self.begin(self.arena.allocator(), said.id, &said.request.asked(), null);
            return;
        }
        self.keepUpload(said, body_len) catch return self.sayEnd(said.id, NetworkError.OutOfMemory, .{});
    }

    fn keepUpload(self: *NetworkRelay, said: *const FromPage.Start, body_len: usize) Allocator.Error!void {
        const upload = try self.allocator.create(Upload);
        upload.* = .{ .arena = .init(self.allocator), .request = undefined, .body_len = body_len };
        errdefer upload.destroy(self.allocator);
        const arena = upload.arena.allocator();
        upload.request = try copyOf(arena, &said.request);
        // (As it comes, not at once: the page's word for its length is a number.)
        try upload.body.appendSlice(arena, said.request.body.?);
        upload.request.body = null;
        try self.uploads.put(self.allocator, said.id, upload);
    }

    /// The upload `id` is kept no more; `why`: its page hears that it failed.
    fn dropUpload(self: *NetworkRelay, id: messages.Id, why: ?NetworkError) void {
        const upload = self.uploads.fetchRemove(id) orelse return;
        upload.value.destroy(self.allocator);
        if (why) |err| self.sayEnd(id, err, .{});
    }

    fn dropUploads(self: *NetworkRelay) void {
        var each = self.uploads.valueIterator();
        while (each.next()) |upload| upload.*.destroy(self.allocator);
        self.uploads.clearRetainingCapacity();
    }

    /// The page's process has gone. What it kept alive goes on without it (Fetch 2.4
    /// "terminated" step 1), and everything else ends.
    fn over(context: *anyopaque, _: *ipc.Channel) void {
        const self: *NetworkRelay = @ptrCast(@alignCast(context));
        self.is_over.store(true, .release);
        self.dropUploads();
        lock(&self.mutex);
        var transfers = self.transfers;
        self.transfers = .empty;
        var each_waiting = transfers.valueIterator();
        while (each_waiting.next()) |going| switch (going.*) {
            .waiting => |waiting| if (!waiting.begins) waiting.destroy(),
            else => {},
        };
        var stores = self.stores;
        self.stores = .empty;
        const port = self.port.?;
        self.port = null;
        var open = self.sockets_open;
        self.sockets_open = .empty;
        unlock(&self.mutex);
        var each_socket = open.valueIterator();
        while (each_socket.next()) |socket| {
            socket.*.letGo();
            socket.*.unref();
        }
        if (open.count() != 0) if (self.context.networkThread()) |thread| thread.poke();
        open.deinit(self.allocator);
        // (Nobody has said that they may be stored.)
        var each_store = stores.valueIterator();
        while (each_store.next()) |cached| {
            _ = cached.*.decide(false);
            cached.*.unref();
        }
        stores.deinit(self.allocator);
        var each = transfers.valueIterator();
        while (each.next()) |going| {
            const ex = switch (going.*) {
                .exchange => |ex| ex,
                .waiting => continue,
                .answer => |its| {
                    its.destroy(self.allocator);
                    continue;
                },
            };
            if (ex.keepalive) {
                ex.give_up_at_ns.store(platform.monotonicNow().ns + kept_ns, .release);
                ex.far.thread.poke();
                ex.release();
            } else end(ex);
        }
        transfers.deinit(self.allocator);
        // Its exchanges have it for as long as they go on.
        port.release();
    }

    // -- What becomes of a request (the reading thread, or the network thread) ---------

    /// `request`, which may be sent, is answered or goes out. `from`: it waited until now.
    /// Whether it waits, again. `arena` has what it takes until then.
    fn begin(self: *NetworkRelay, arena: Allocator, id: messages.Id, request: *const NetworkRequest, from: ?*Waiting) bool {
        return self.tryToBegin(arena, id, request, from) catch |err| {
            if (from) |waiting| _ = self.takeOut(id, waiting);
            switch (err) {
                error.Gone => {},
                else => |why| self.sayEnd(id, why, .{}),
            }
            return false;
        };
    }

    fn tryToBegin(self: *NetworkRelay, arena: Allocator, id: messages.Id, request: *const NetworkRequest, from: ?*Waiting) BeginError!bool {
        var headers = try self.headersOf(arena, request);
        var whole = request.*;
        whole.headers = headers.items;
        var cached: ?*Cached = null;
        if (request.cache) |*ask| if (self.context.http_cache) |cache| {
            const may_wait = ask.may_wait and (if (from) |waiting| !waiting.has_given_up else true);
            switch (try Cached.begin(self.allocator, cache, &whole, ask, may_wait)) {
                .bypass => {},
                .refused => return NetworkError.Unknown,
                .stored => |stored| {
                    // Local Network Access 3.1.1's step for a stored response, or a page
                    // would learn what was fetched from somebody's router.
                    if (!request.reach.has(stored.address_space orelse .public)) {
                        stored.release();
                        return NetworkError.LocalNetworkAccess;
                    }
                    try self.answer(id, stored, null, from);
                    return false;
                },
                .wait => |record| {
                    try self.wait(id, request, record, from);
                    return true;
                },
                .network => |its| {
                    cached = its.cached;
                    if (its.if_none_match) |value| headers.appendAssumeCapacity(.{ .name = "If-None-Match", .value = value });
                    if (its.if_modified_since) |value| headers.appendAssumeCapacity(.{ .name = "If-Modified-Since", .value = value });
                    whole.headers = headers.items;
                },
            }
        };
        if (request.offline) {
            if (cached) |its| its.unref();
            return NetworkError.NetworkUnreachable;
        }
        try self.send(id, &whole, &self.context.routeFor(request.url), null, cached, from);
        return false;
    }

    /// The headers of `request` as they go on the wire, with the cookies that the jar has for
    /// it, and room for the validators of a stored response.
    fn headersOf(self: *NetworkRelay, arena: Allocator, request: *const NetworkRequest) NetworkError!std.ArrayList(NetworkRequest.Header) {
        var headers: std.ArrayList(NetworkRequest.Header) = try .initCapacity(arena, request.headers.len + 2);
        const facts = if (request.cookies) |*its| its else {
            headers.appendSliceAssumeCapacity(request.headers);
            return headers;
        };
        const value = if (self.jar) |jar| cookies.headerOf(arena, jar, facts, request.url) catch return NetworkError.OutOfMemory else null;
        for (request.headers) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name, "Cookie")) headers.appendAssumeCapacity(header) else if (value) |its| headers.appendAssumeCapacity(.{ .name = header.name, .value = its });
        }
        return headers;
    }

    /// `id` is `to` from here on, whose reference is the relay's then. `from`: what it was,
    /// unless it has only just been asked for; a transfer's reference goes.
    fn become(self: *NetworkRelay, id: messages.Id, to: Going, from: ?*const anyopaque) (Allocator.Error || error{Gone})!void {
        var old: ?Going = null;
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.port == null) return error.Gone;
            if (from) |was| {
                const place = self.transfers.getPtr(id) orelse return error.Gone;
                if (!place.is(was)) return error.Gone;
                old = place.*;
                place.* = to;
            } else try self.transfers.put(self.allocator, id, to);
        }
        if (old) |was| if (was == .exchange) was.exchange.release();
    }

    /// `id`, if it is still `what`, is on its way no more; a transfer's reference goes.
    fn takeOut(self: *NetworkRelay, id: messages.Id, what: *const anyopaque) bool {
        lock(&self.mutex);
        const place = self.transfers.getPtr(id);
        const old: ?Going = if (place) |its| (if (its.is(what)) its.* else null) else null;
        if (old != null) _ = self.transfers.remove(id);
        unlock(&self.mutex);
        const was = old orelse return false;
        if (was == .exchange) was.exchange.release();
        return true;
    }

    /// `id` waits for the response that `record` is of (whose reference passes in).
    fn wait(self: *NetworkRelay, id: messages.Id, request: *const NetworkRequest, record: *relay_cache.InFlight, from: ?*Waiting) BeginError!void {
        const now = platform.monotonicNow().ns;
        if (from) |waiting| {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            waiting.waitFor(record, now);
            const place = self.transfers.getPtr(id) orelse return error.Gone;
            if (!place.is(waiting)) return error.Gone;
            waiting.begins = false;
            return;
        }
        const waiting = blk: {
            errdefer record.release();
            var arena: std.heap.ArenaAllocator = .init(self.allocator);
            errdefer arena.deinit();
            var copy = (try copyOf(arena.allocator(), &.of(request))).asked();
            if (request.body) |body| copy.body = try arena.allocator().dupe(u8, body);
            break :blk try Waiting.create(arena, &copy, record, now);
        };
        self.become(id, .{ .waiting = waiting }, null) catch |err| {
            waiting.destroy();
            return err;
        };
        self.attend() catch |err| {
            // (The reading thread alone ends one that waits, and this is it.)
            if (self.takeOut(id, waiting)) waiting.destroy();
            return err;
        };
    }

    /// The network thread looks after what waits.
    fn attend(self: *NetworkRelay) NetworkError!void {
        const thread = self.context.networkThread() orelse return NetworkError.Unknown;
        lock(&self.mutex);
        const is_attended = self.is_attended;
        self.is_attended = true;
        unlock(&self.mutex);
        if (is_attended) return thread.poke();
        thread.attendTo(.{ .context = self.ref(), .turn = lookAtWaiting, .gone = letGo }) catch {
            lock(&self.mutex);
            self.is_attended = false;
            unlock(&self.mutex);
            self.release();
            return NetworkError.OutOfMemory;
        };
    }

    /// (`NetworkThread.Attendant.turn`.)
    fn lookAtWaiting(context: *anyopaque, now: u64, _: *scheduler.NetworkThread.Waits) ?u64 {
        const self: *NetworkRelay = @ptrCast(@alignCast(context));
        while (true) {
            var ready: ?struct { id: messages.Id, waiting: *Waiting } = null;
            var next: ?u64 = null;
            {
                lock(&self.mutex);
                defer unlock(&self.mutex);
                var each = self.transfers.iterator();
                while (each.next()) |one| switch (one.value_ptr.*) {
                    .waiting => |waiting| if (waiting.lookAgainAt(now)) |at| {
                        next = @min(next orelse at, at);
                    } else {
                        waiting.begins = true;
                        ready = .{ .id = one.key_ptr.*, .waiting = waiting };
                        break;
                    },
                    else => {},
                };
                if (ready == null and next == null) self.is_attended = false;
            }
            const its = ready orelse return next;
            // (The memory that the request came in is what is needed of it now.)
            if (!self.begin(its.waiting.arena.allocator(), its.id, &its.waiting.request, its.waiting)) its.waiting.destroy();
        }
    }

    /// `stored` (whose reference passes in) is the response to `id`: as it was stored, or
    /// (`checked`) as the server has just said that it still is.
    fn answer(self: *NetworkRelay, id: messages.Id, stored: *StoredResponse, checked: ?*const NetworkResponse, from: ?*const anyopaque) BeginError!void {
        var is_mine = true;
        defer if (is_mine) stored.release();
        const headers = try self.allocator.alloc(NetworkResponse.Header, stored.headers.len);
        defer self.allocator.free(headers);
        for (stored.headers, headers) |header, *to| to.* = .{ .name = header.name, .value = header.value };
        const nothing: NetworkResponse = .{
            .allocator = self.allocator,
            .status = 0,
            .http_version = .http_1_1,
            .headers = &.{},
            .body = null,
            .final_url = null,
            .total_time_ms = 0,
            .time_to_first_byte_ms = 0,
            .redirect_count = 0,
            .remote_ip = null,
            .remote_port = null,
        };
        var head: messages.Head = .of(checked orelse &nothing);
        head.status = stored.status;
        head.status_message = stored.status_message;
        head.headers = headers;
        head.address_space = stored.address_space;
        head.encoded_body_size = null;
        head.cache_state = if (checked != null) .validated else .local;
        head.held_store = 0;

        const body = stored.body.bytes;
        const first = body[0..@min(body.len, max_under_way)];
        const rest: ?*Answer = if (first.len == body.len) null else blk: {
            const rest = try self.allocator.create(Answer);
            rest.* = .{ .stored = stored, .at = first.len, .under_way = first.len };
            break :blk rest;
        };
        errdefer if (rest) |one| self.allocator.destroy(one);
        var old: ?Going = null;
        {
            // (All of it, or the reading thread would say what comes next before this.)
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.port == null) return error.Gone;
            if (from) |was| {
                const place = self.transfers.getPtr(id) orelse return error.Gone;
                if (!place.is(was)) return error.Gone;
                old = place.*;
                if (rest) |one| place.* = .{ .answer = one } else _ = self.transfers.remove(id);
            } else if (rest) |one| try self.transfers.put(self.allocator, id, .{ .answer = one });
            if (rest != null) is_mine = false;
            self.say(.{ .head = .{ .id = id, .head = head } });
            self.sayBody(id, first, 0);
            if (rest == null) self.sayEnd(id, {}, .{ .encoded = body.len });
        }
        if (old) |was| if (was == .exchange) was.exchange.release();
    }

    /// The page has read `bytes` more of the body of `id`. A transfer's: that is a reference
    /// to it.
    fn taken(self: *NetworkRelay, id: messages.Id, bytes: u64) ipc.wire.Error!?*Exchange {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        switch (self.transfers.get(id) orelse return if (id > self.last) error.Malformed else null) {
            .exchange => |ex| return ex.retain(),
            // Nothing of it was sent.
            .waiting => return error.Malformed,
            .answer => |its| {
                if (bytes > its.under_way) return error.Malformed;
                its.under_way -= @intCast(bytes);
                if (its.under_way > max_under_way / 2) return null;
                const all = its.body();
                const piece = all[its.at..][0..@min(all.len - its.at, max_under_way - its.under_way)];
                self.sayBody(id, piece, its.at);
                its.at += piece.len;
                its.under_way += piece.len;
                if (its.at < all.len) return null;
                self.sayEnd(id, {}, .{ .encoded = all.len });
                _ = self.transfers.remove(id);
                its.destroy(self.allocator);
                return null;
            },
        }
    }

    /// The cookies of the answer to `ex` go into the jar, and none of them to the page: its
    /// process has no use for them, and one that script may not see is among them.
    fn keepCookies(self: *NetworkRelay, ex: *const Exchange, response: *const NetworkResponse) []const NetworkResponse.Header {
        if (ex.facts) |facts| if (self.jar) |jar| cookies.storeFrom(self.allocator, jar, &facts.its, response.headers) catch |err| {
            log.warn("a response's cookies were not stored: {s}", .{@errorName(err)});
        };
        var kept: usize = 0;
        for (response.headers) |*header| {
            if (std.ascii.eqlIgnoreCase(header.name, "Set-Cookie")) continue;
            std.mem.swap(NetworkResponse.Header, &response.headers[kept], header);
            kept += 1;
        }
        return response.headers[0..kept];
    }

    /// Clear Site Data 3.2's step 15 (http_fetch.zig httpNetworkFetchFinish), for the answer to
    /// `ex`: what this process keeps for its site. The page's clears what that one does.
    fn clearSiteData(self: *NetworkRelay, ex: *const Exchange, headers: []const NetworkResponse.Header) void {
        for (headers) |header| {
            if (std.ascii.eqlIgnoreCase(header.name, clear_site_data.header_name)) break;
        } else return;
        const facts = ex.facts orelse return;
        clear_site_data.clearSiteDataFor(self.allocator, &facts.its, headers, self.jar, self.context, if (ex.cached) |cached| @intFromPtr(cached) else 0) catch |err| {
            log.warn("a site's data was not cleared: {s}", .{@errorName(err)});
        };
    }

    /// Start the transfer `id`. `again`: what is kept of the request for another go,
    /// null: it is kept if there may be one. That and `cached`, the cache's part in it, are
    /// the transfer's, or gone if this fails. `from`: what `id` was (`become`).
    fn send(self: *NetworkRelay, id: messages.Id, request: *const NetworkRequest, route: *const Route, again: ?*Exchange.Again, cached: ?*Cached, from: ?*const anyopaque) BeginError!void {
        var kept = again;
        errdefer if (kept) |one| one.destroy(self.allocator);
        var store = cached;
        errdefer if (store) |one| one.unref();
        if (kept == null and self.context.mayTryAnotherProxy(route)) kept = remember(self.allocator, request, route) catch return NetworkError.OutOfMemory;
        // (First: it takes curl's global state, which the thread needs too.)
        const transfer = try Transfer.create(self.allocator, request, route, .{});
        const thread = self.context.networkThread() orelse {
            transfer.destroy();
            return NetworkError.Unknown;
        };
        const port = self.portOfTransfer() orelse {
            transfer.destroy();
            return error.Gone;
        };
        defer port.release();
        const ex = try Exchange.of(thread, transfer, port, request, route, true);
        defer ex.release();
        if (request.cookies) |*facts| ex.facts = Exchange.Facts.of(self.allocator, facts) catch return NetworkError.OutOfMemory;
        ex.id = id;
        ex.keepalive = request.keepalive and (if (request.body) |body| body.len else 0) <= kept_body;
        ex.by_proxy = if (route.proxy) |proxy| proxy.url.len != 0 else false;
        if (again == null) if (cached) |its| try its.goes(request.headers);
        ex.cached = store;
        store = null;
        ex.again = kept;
        kept = null;
        const its = ex.retain();
        self.become(id, .{ .exchange = its }, from) catch |err| {
            its.release();
            return err;
        };
        ex.handOver() catch {
            _ = self.takeOut(id, ex);
            return NetworkError.OutOfMemory;
        };
    }

    /// With a reference. Null: the page's process has gone.
    fn portOfTransfer(self: *NetworkRelay) ?*Port {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.port orelse return null).retain();
    }

    fn remember(allocator: Allocator, request: *const NetworkRequest, route: *const Route) Allocator.Error!*Exchange.Again {
        const again = try allocator.create(Exchange.Again);
        again.* = .{ .arena = .init(allocator), .request = undefined, .route = route.* };
        errdefer again.destroy(allocator);
        const arena = again.arena.allocator();
        const copy = try copyOf(arena, &.of(request));
        again.request = copy.asked();
        if (request.body) |body| again.request.body = try arena.dupe(u8, body);
        return again;
    }

    /// Without its body.
    fn copyOf(arena: Allocator, request: *const messages.Request) Allocator.Error!messages.Request {
        var copy = request.*;
        copy.body = null;
        copy.url = try arena.dupe(u8, request.url);
        copy.method = try arena.dupe(u8, request.method);
        if (request.connection_key.partition) |partition| copy.connection_key.partition = try arena.dupe(u8, partition);
        const headers = try arena.alloc(messages.Request.Header, request.headers.len);
        for (request.headers, headers) |header, *to| to.* = .{ .name = try arena.dupe(u8, header.name), .value = try arena.dupe(u8, header.value) };
        copy.headers = headers;
        if (request.cookies) |*facts| copy.cookies = try facts.copy(arena);
        if (request.cache) |*ask| copy.cache.?.partition = try arena.dupe(u8, ask.partition);
        return copy;
    }

    /// Nobody wants `ex` any more, whose reference goes.
    fn end(ex: *Exchange) void {
        lock(&ex.mutex);
        ex.cancelled = true;
        unlock(&ex.mutex);
        ex.far.thread.poke();
        ex.release();
    }

    // -- The network thread ---------------------------------------------------

    /// `ex` has news (`Port.Taker`).
    fn take(context: *anyopaque, ex: *Exchange) void {
        const self: *NetworkRelay = @ptrCast(@alignCast(context));
        lock(&ex.mutex);
        const head = ex.head;
        ex.head = null;
        const is_kept = if (ex.taken.appendSlice(ex.allocator, ex.body.items)) |_| true else |_| false;
        if (!is_kept) for (ex.body.items) |*buffer| buffer.deinit(ex.allocator);
        ex.body.clearRetainingCapacity();
        const more = ex.body_len;
        ex.body_len = 0;
        ex.buffer_full = false;
        const encoded = ex.encoded;
        var ended = ex.end;
        ex.end = null;
        var is_wanted = !ex.cancelled and !ex.is_answered;
        if (!is_kept) {
            // No memory for what came: it ends here.
            ex.cancelled = true;
            ended = out_of_memory;
        }
        // The page has not read so much of it: the thread reads no more until it has.
        ex.under_way += more;
        if (ex.under_way >= scheduler.max_buffered) ex.reader_paused = true;
        unlock(&ex.mutex);

        if (head) |response| {
            var its = response;
            defer its.deinit();
            ex.head_said = true;
            // Before the page hears of it: its script may ask for them at once.
            const headers = self.keepCookies(ex, &its);
            self.clearSiteData(ex, headers);
            const stored: ?*StoredResponse = if (ex.cached) |cached| cached.answered(&its, headers) catch blk: {
                lock(&ex.mutex);
                ex.cancelled = true;
                unlock(&ex.mutex);
                ended = out_of_memory;
                break :blk null;
            } else null;
            if (stored) |one| {
                // Nothing more is said of this transfer, whose response has no body.
                ex.is_answered = true;
                if (!is_wanted) one.release() else self.answer(ex.id, one, &its, ex) catch |err| switch (err) {
                    error.Gone => {},
                    else => if (self.takeOut(ex.id, ex)) self.sayEnd(ex.id, NetworkError.OutOfMemory, .{}),
                };
                is_wanted = false;
            }
            if (is_wanted) {
                var said: messages.Head = .of(&its);
                said.headers = headers;
                said.held_store = self.holdStore(ex);
                self.say(.{ .head = .{ .id = ex.id, .head = said } });
            }
            // Nobody reads the answer to what a page left behind.
            if (self.is_over.load(.acquire)) {
                lock(&ex.mutex);
                ex.cancelled = true;
                unlock(&ex.mutex);
            }
        }
        for (ex.taken.items) |*buffer| {
            if (ex.cached) |cached| cached.data(buffer.items);
            var rest: []const u8 = buffer.items;
            while (is_wanted and rest.len != 0) {
                const piece = rest[0..@min(rest.len, messages.piece_len)];
                rest = rest[piece.len..];
                self.say(.{ .data = .{ .id = ex.id, .bytes = piece, .encoded = encoded } });
            }
        }
        ex.taken_head = ex.taken.items.len;
        ex.recycle();
        const last = ended orelse return;
        // Before the page hears of the end: what it asks for next may be this.
        if (ex.cached) |cached| cached.ended(if (last.result.stream) |_| true else |_| false);
        if (is_wanted) last.result.stream catch |err| if (self.goesAgain(ex, err, last.requests_sent)) return;
        if (self.takeOut(ex.id, ex)) self.sayEnd(ex.id, last.result.stream, .{ .encoded = encoded, .at_ns = last.at_ns, .requests_sent = last.requests_sent, .by_proxy = ex.by_proxy });
    }

    const out_of_memory: Exchange.End = .{ .result = .{ .stream = NetworkError.OutOfMemory }, .at_ns = 0 };

    /// The transfer whose store waits for the page's word, if that of `ex` does. 0: none.
    fn holdStore(self: *NetworkRelay, ex: *Exchange) messages.Id {
        const cached = ex.cached orelse return 0;
        if (!cached.waitsForPage()) return 0;
        lock(&self.mutex);
        const is_kept = self.port != null and (if (self.stores.put(self.allocator, ex.id, cached.ref())) |_| true else |_| false);
        unlock(&self.mutex);
        if (is_kept) return ex.id;
        _ = cached.decide(false);
        return 0;
    }

    /// Whether `ex`, which failed with `err` before there was any answer, goes out once
    /// more, by the next proxy of its list (NetworkContext.nextRoute).
    fn goesAgain(self: *NetworkRelay, ex: *Exchange, err: NetworkError, requests_sent: u32) bool {
        const again = ex.again orelse return false;
        if (ex.head_said or self.is_over.load(.acquire)) return false;
        again.route = self.context.nextRoute(&again.route, &again.request, err, requests_sent) orelse return false;
        ex.again = null;
        const cached = ex.cached;
        ex.cached = null;
        const route = again.route;
        self.send(ex.id, &again.request, &route, again, cached, ex) catch |why| switch (why) {
            error.Gone => {},
            else => {
                _ = self.takeOut(ex.id, ex);
                self.sayEnd(ex.id, err, .{ .requests_sent = requests_sent, .by_proxy = ex.by_proxy });
            },
        };
        return true;
    }

    // -- What the page's process hears ----------------------------------------

    fn say(self: *NetworkRelay, said: FromBrowser) void {
        _ = self.channel.tell(.network, FromBrowser, said);
    }

    /// A piece of a stored body, of which `before` has been said.
    fn sayBody(self: *NetworkRelay, id: messages.Id, bytes: []const u8, before: usize) void {
        var at: usize = 0;
        while (at < bytes.len) {
            const piece = bytes[at..@min(bytes.len, at + messages.piece_len)];
            at += piece.len;
            self.say(.{ .data = .{ .id = id, .bytes = piece, .encoded = before + at } });
        }
    }

    const Told = struct { encoded: u64 = 0, at_ns: u64 = 0, requests_sent: u32 = 0, by_proxy: bool = false };

    fn sayEnd(self: *NetworkRelay, id: messages.Id, result: NetworkError!void, told: Told) void {
        self.say(.{ .end = .{
            .id = id,
            .result = result,
            .encoded = told.encoded,
            .at_ns = if (told.at_ns != 0) told.at_ns else platform.monotonicNow().ns,
            .requests_sent = told.requests_sent,
            .by_proxy = told.by_proxy,
        } });
    }
};

/// Why a request that a page's process asks for does not go out, if it does not: it is
/// none that Fetch makes there.
pub fn refusal(request: *const messages.Request, body_len: usize) ?[]const u8 {
    const url = request.url;
    if (!std.ascii.startsWithIgnoreCase(url, "http://") and !std.ascii.startsWithIgnoreCase(url, "https://")) return "a URL that is no HTTP(S) one";
    // (A URL record's serialization is ASCII without spaces: whatever else is in one is
    // not from a parser.)
    for (url) |byte| if (byte <= 0x20 or byte >= 0x7F) return "a URL with a character that none has";
    if (!messages.isToken(request.method)) return "a method that is none";
    for ([_][]const u8{ "CONNECT", "TRACE", "TRACK" }) |forbidden| if (std.ascii.eqlIgnoreCase(request.method, forbidden)) return "a forbidden method";
    for (request.headers) |header| {
        if (!messages.isToken(header.name)) return "a header's name that is none";
        for (header.value) |byte| if (byte == 0 or byte == '\r' or byte == '\n') return "a header's value that has another line";
        if (std.ascii.eqlIgnoreCase(header.name, "cookie") and request.cookies == null and !request.cookie_given) return "cookies, which it has none of";
        for (unsafe_headers) |name| if (std.ascii.eqlIgnoreCase(header.name, name)) return "a header that is the network's";
        if (std.ascii.eqlIgnoreCase(header.name, "connection") and !std.ascii.eqlIgnoreCase(header.value, "keep-alive")) return "a header that is the network's";
        if (std.ascii.eqlIgnoreCase(header.name, "content-length")) {
            const said = std.fmt.parseUnsigned(usize, header.value, 10) catch return "a length that is none";
            if (said != body_len) return "another length than the body's";
        }
    }
    return null;
}

/// Chrome's list (header_util.cc kUnsafeHeaders), but for `Content-Length`, which Fetch adds in the
/// page's process here.
const unsafe_headers = [_][]const u8{ "Host", "Trailer", "TE", "Upgrade", "Cookie2", "Keep-Alive", "Transfer-Encoding", "Proxy-Connection" };

test "what a page's process may not ask for" {
    const testing = std.testing;
    const good: messages.Request = .of(&.{ .url = "https://a.test/x?y", .method = "POST", .headers = &.{ .{ .name = "Connection", .value = "keep-alive" }, .{ .name = "content-length", .value = "3" }, .{ .name = "x", .value = "\xC3\xA4 \t" } }, .body = "abc" });
    try testing.expectEqual(null, refusal(&good, 3));
    try testing.expect(refusal(&good, 4) != null);
    inline for (.{ "file:///etc/passwd", "ftp://a.test/", "https://a.test/\r\nX: y", "https://a.test/a b", "" }) |url| {
        var bad = good;
        bad.url = url;
        try testing.expect(refusal(&bad, 3) != null);
    }
    inline for (.{ "", "GET /x", "connect", "TRACE", "a\nb" }) |method| {
        var bad = good;
        bad.method = method;
        try testing.expect(refusal(&bad, 3) != null);
    }
    inline for (.{ .{ "Host", "b.test" }, .{ "a:b", "" }, .{ "", "x" }, .{ "x", "a\r\nb: c" }, .{ "x", "a\x00" }, .{ "transfer-encoding", "chunked" }, .{ "Connection", "upgrade" }, .{ "Content-Length", "-1" } }) |header| {
        var bad = good;
        bad.headers = &.{.{ .name = header[0], .value = header[1] }};
        try testing.expect(refusal(&bad, 3) != null);
    }
}
