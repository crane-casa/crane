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
//!   CorsURLLoaderFactory::IsValidRequest);
//! - what it has this process keep, to be sent once it has gone (`later`), is looked at in
//!   the same way, and is no more than Fetch lets a tab put off (`most_later`).
//! Whether the page may speak for the origin that it names, and may ask of the local
//! network what it asks, is its record's to say once there is one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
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
const FromPage = messages.FromPage;
const FromBrowser = messages.FromBrowser;
const GivenHeaders = @import("given_headers.zig").GivenHeaders;
const sockets = @import("sockets.zig");
const RelayedSocket = sockets.RelayedSocket;
const CookieJar = @import("cookiestore").CookieJar;
const cookies = @import("../algorithms/cookies.zig");
const clear_site_data = @import("../algorithms/clear_site_data.zig");
const relay_cache = @import("relay_cache.zig");
const relay_passwords = @import("relay_passwords.zig");
const Relayed = @import("relayed.zig").Relayed;
const WalkedList = @import("../internal/walked_list.zig").WalkedList;
pub const Lent = @import("../internal/body_pipe.zig").Lent;
const http_fetch = @import("../algorithms/http_fetch.zig");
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
/// For how long a request goes on whose page's process has gone (AgentFetches.kept_limit_ms).
const kept_ns: u64 = 30 * std.time.ns_per_s;
/// How much a page may put off, for each tab that its process has: what Fetch lets the documents of one put off in all (4.12.1: 640 KiB),
/// and beside that a KiB for each of a thousand requests. That is for the headers that Fetch adds to one, which its quota does not count.
pub const most_later: usize = 640 * 1024 + 1024 * least_later;
/// How much one of them counts at least.
const least_later: usize = 1024;

pub const NetworkRelay = struct {
    /// Thread-safe, and there as long as the context is.
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    /// BORROWED: the page's browser context's, there after every relay.
    context: *NetworkContext,
    /// The page's browser context's. BORROWED, as `context`. Null: it has no cookies.
    jar: ?*CookieJar,
    channel: *ipc.Channel,
    /// Who hears what goes over the network for the page. Set before the channel runs.
    watcher: ?Watcher = null,
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: where the network thread finds this relay. Null once the page's
    /// process has gone; each exchange has a reference of its own.
    port: ?*Port,
    /// Under `mutex`: what the page asked for, until it was told the end of it or wants it
    /// no more.
    transfers: std.AutoArrayHashMapUnmanaged(messages.Id, Going) = .empty,
    /// Those of them that wait for another one's response, in the order that they began to: what the
    /// network thread looks at in each of its turns, and not all of them (GitHub #2073).
    waiting: WalkedList = .{},
    /// The stores that wait for the page's word (`FromPage.decided`), each with a
    /// reference.
    stores: std.AutoArrayHashMapUnmanaged(messages.Id, *Cached) = .empty,
    /// What `watcher` has not heard of yet (`FromPage.told`). One whose fetch was cancelled while a
    /// client was asked for the password stays until the page's process has gone: a few headers.
    untold: std.AutoArrayHashMapUnmanaged(messages.Id, Untold) = .empty,
    /// The network thread looks after what waits for another response (`lookAtWaiting`).
    is_attended: bool = false,
    /// The proxies that have asked the page for a password, by the number, from 1, that it
    /// hears (`NetworkResponse.asked_by_proxy`). Their names are the network context's.
    proxies: std.ArrayListUnmanaged([]const u8) = .empty,
    /// And the page's WebSockets.
    sockets_open: std.AutoArrayHashMapUnmanaged(messages.Id, *RelayedSocket) = .empty,
    /// Nobody is left to tell anything.
    is_over: std.atomic.Value(bool) = .init(false),
    /// The network thread's: this turn of it ends with `flush`.
    will_flush: bool = false,

    // -- The reading thread's -------------------------------------------------
    /// Requests whose body is still coming.
    uploads: std.AutoArrayHashMapUnmanaged(messages.Id, *Upload) = .empty,
    /// What the page is to send later, and has not sent or taken back since. This process sends it once that one has gone (`over`).
    later: std.AutoArrayHashMapUnmanaged(messages.Id, Later) = .empty,
    /// How much all of that counts (`most_later`).
    later_counted: usize = 0,
    last: messages.Id = 0,
    /// The tab of its page is another process's from now on, which asks the server for the next page: this one asks for none any more. A navigation that its
    /// thread began in that very moment would ask the server a second time (devtools/remote_renderer.zig `beLeft`; GitHub #2559).
    is_left: std.atomic.Value(bool) = .init(false),
    /// For one message at a time.
    arena: std.heap.ArenaAllocator,

    const Later = struct {
        /// The message (`FromPage.later`), which was looked at as it came. OWNED.
        bytes: []const u8,
        counted: usize,
        /// `FromPage.Later.behind`.
        behind: messages.Id,
    };

    const Untold = struct {
        watched: NetworkRequest.Watched,
        /// Its head. OWNED.
        response: NetworkResponse,
    };

    /// DevTools, for the requests that a session of it watches (`NetworkRequest.watched`): it
    /// hears the headers that the page's process does not have. Each hop of a request is one,
    /// and a stored response none. BORROWED for the call, on whatever thread has it.
    pub const Watcher = struct {
        context: *anyopaque,
        /// It goes out with these, the cookies among them.
        sent: *const fn (context: *anyopaque, watched: NetworkRequest.Watched, url: []const u8, headers: []const NetworkRequest.Header) void,
        /// It was answered with these, `Set-Cookie` among them: the final response's.
        answered: *const fn (context: *anyopaque, watched: NetworkRequest.Watched, response: *const NetworkResponse) void,
        /// The icon at `url` is not there, and a client is told so unless one was before: whether one
        /// was. `again`: whoever was is told once more. On the channel's thread.
        icon_told: *const fn (context: *anyopaque, url: []const u8, again: bool) bool = toldNobody,
        /// How many tabs the page's process has. On the channel's thread.
        tabs: *const fn (context: *anyopaque) usize = hasOne,
        /// The relay goes, which had a reference to `context`: a request that outlives its page has it
        /// until then.
        release: *const fn (context: *anyopaque) void = keepsNone,

        fn keepsNone(_: *anyopaque) void {}

        fn toldNobody(_: *anyopaque, _: []const u8, _: bool) bool {
            return false;
        }

        fn hasOne(_: *anyopaque) usize {
            return 1;
        }
    };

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
        invariant.assert(self.transfers.count() == 0 and self.sockets_open.count() == 0 and self.stores.count() == 0, @src());
        self.transfers.deinit(self.allocator);
        self.proxies.deinit(self.allocator);
        self.stores.deinit(self.allocator);
        self.untold.deinit(self.allocator);
        self.sockets_open.deinit(self.allocator);
        self.dropUploads();
        self.uploads.deinit(self.allocator);
        while (self.later.count() != 0) self.dropLater(self.later.keys()[0]);
        self.later.deinit(self.allocator);
        self.arena.deinit();
        self.channel.release();
        const watcher = self.watcher;
        self.allocator.destroy(self);
        if (watcher) |w| w.release(w.context);
    }

    /// The page's process has gone, and its channel runs no more. A transfer that still runs
    /// has the relay until it has ended.
    pub const destroy = release;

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

    fn heard(context: *anyopaque, channel: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *NetworkRelay = @ptrCast(@alignCast(context));
        defer _ = self.arena.reset(.{ .retain_with_limit = kept_arena });
        const all = try ipc.wire.decode(message.bytes, self.arena.allocator(), FromPage);
        if (all.isCall() != (message.call != null)) return error.Malformed;
        switch (all) {
            .start => |*said| try self.asked(said),
            .more_body => |said| {
                // (One that was refused, or cancelled, has pieces that were on their way.)
                const upload = self.uploads.get(said.id) orelse return if (said.id > self.last) error.Malformed;
                if (said.bytes.len > upload.body_len - upload.body.items.len) return error.Malformed;
                upload.body.appendSlice(upload.arena.allocator(), said.bytes) catch return self.dropUpload(said.id, NetworkError.OutOfMemory);
                if (upload.body.items.len < upload.body_len) return;
                upload.request.body = upload.body.items;
                _ = self.begin(said.id, &upload.request.asked(), null);
                self.dropUpload(said.id, null);
            },
            .early => |*said| {
                if (refusalOfUrl(said.url)) |why| return log.warn("a page's process asked for a connection that may not be made: {s}", .{why});
                const port = self.portOfTransfer() orelse return;
                defer port.release();
                port.startEarly(self.context, &said.asked(), &self.context.routeFor(said.url)) catch |err| log.debug("no connection ahead: {t}", .{err});
            },
            .taken => |said| {
                const ex = (try self.taken(said.id, said.bytes)) orelse return;
                defer ex.release();
                if (!readOn(ex, said.bytes)) return error.Malformed;
            },
            .cancel => |id| {
                if (id > self.last) return error.Malformed;
                self.dropUpload(id, null);
                self.dropLater(id);
                lock(&self.mutex);
                const going = if (self.transfers.fetchSwapRemove(id)) |its| its.value else null;
                const is_ours = if (going) |its| its != .waiting or !its.waiting.begins else false;
                if (is_ours and going.? == .waiting) self.waiting.remove(&going.?.waiting.node);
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
                const store = self.stores.fetchSwapRemove(said.id);
                unlock(&self.mutex);
                const cached = if (store) |its| its.value else return;
                defer cached.unref();
                if (cached.decide(said.keep)) if (self.context.networkThread()) |thread| thread.poke();
            },
            .told => |said| {
                if (said.id > self.last) return error.Malformed;
                lock(&self.mutex);
                const kept = self.untold.fetchSwapRemove(said.id);
                unlock(&self.mutex);
                var its = if (kept) |one| one.value else return;
                defer its.response.deinit();
                if (said.is_told) if (self.watcher) |watcher| watcher.answered(watcher.context, its.watched, &its.response);
            },
            .forget_preflight => |its| self.context.preflight_cache.clear(.{ .network_partition_key = its.partition, .origin = its.origin, .url = its.url }),
            .remembers_preflight => |*its| {
                const request = Relayed.preflighted(self.allocator, self.context, its.url, &its.ask) catch return channel.refuse(.network, message.call.?);
                defer request.deinit();
                const is_needed = http_fetch.corsPreflightNeeded(self.allocator, request) catch return channel.refuse(.network, message.call.?);
                channel.answerWith(.network, message.call.?, bool, !is_needed);
            },
            .icon => |*its| {
                const icons = &self.context.missing_icons;
                const is_so = switch (its.what) {
                    .missing => {
                        _ = icons.note(its.site, its.url);
                        return;
                    },
                    .again => return icons.forget(its.site, its.url),
                    .is_missing => icons.has(its.site, its.url),
                    .tells, .tells_again => if (self.watcher) |watcher| watcher.icon_told(watcher.context, its.url, its.what == .tells_again) else false,
                };
                channel.answerWith(.network, message.call.?, bool, is_so);
            },
            .socket => |*said| try self.askedOfSocket(said),
            .later => |*said| try self.keepLater(said, message.bytes),
        }
    }

    /// The page is to send a request later: `bytes` say it, and are looked at as if it were to go out now.
    fn keepLater(self: *NetworkRelay, said: *const FromPage.Later, bytes: []const u8) ipc.wire.Error!void {
        if (said.id <= self.last or said.behind > self.last) return error.Malformed;
        self.last = said.id;
        const request = &said.request;
        var why = refusal(request, if (request.body) |body| body.len else 0, &self.context.given_headers);
        if (said.preflight) |*preflight| {
            if (preflight.preflight == null) return error.Malformed;
            if (why == null) why = refusal(preflight, if (preflight.body) |body| body.len else 0, &self.context.given_headers);
        }
        if (why) |its| return log.warn("a page's process is to send later what may not be sent: {s}", .{its});
        const counted = @max(lengthOf(request), least_later);
        const tabs = if (self.watcher) |watcher| watcher.tabs(watcher.context) else 1;
        // (It sends this itself still, if it does not crash.)
        if (self.later_counted + counted > tabs *| most_later) return log.debug("a page has put off more than is kept of it", .{});
        const own = self.allocator.dupe(u8, bytes) catch return;
        self.later.put(self.allocator, said.id, .{ .bytes = own, .counted = counted, .behind = said.behind }) catch return self.allocator.free(own);
        self.later_counted += counted;
    }

    /// As Fetch counts it for its quota (4.12.1 "total request length"), but for the headers that it adds itself.
    fn lengthOf(request: *const messages.Request) usize {
        var length = request.url.len + if (request.body) |body| body.len else 0;
        for (request.headers) |header| length += header.name.len + header.value.len;
        return length;
    }

    fn dropLater(self: *NetworkRelay, id: messages.Id) void {
        const later = self.later.fetchSwapRemove(id) orelse return;
        self.later_counted -= later.value.counted;
        self.allocator.free(later.value.bytes);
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
            .open, .release => invariant.fail(@src(), "a WebSocket was opened, or let go, a second time"),
        };
        if (!is_true) return error.Malformed;
        thread.poke();
    }

    fn openSocket(self: *NetworkRelay, asked_: *const messages.Socket.Open) ipc.wire.Error!void {
        if (asked_.id <= self.last) return error.Malformed;
        self.last = asked_.id;
        if (sockets.refusal(asked_, &self.context.given_headers)) |why| {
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
        return (self.sockets_open.fetchSwapRemove(id) orelse return null).value;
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
        if (said.request.instead_of > self.last) return error.Malformed;
        self.last = said.id;
        self.dropLater(said.request.instead_of);
        if (refusal(&said.request, body_len, &self.context.given_headers)) |why| {
            log.warn("a page's process asked for what may not be sent: {s}", .{why});
            return self.sayEnd(said.id, NetworkError.InvalidUrl, .{});
        }
        if (self.is_left.load(.acquire)) if (said.request.cookies) |facts| if (facts.is_top_level_navigation) return self.sayEnd(said.id, NetworkError.Aborted, .{});
        if (first.len == body_len) {
            _ = self.begin(said.id, &said.request.asked(), null);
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
        const upload = self.uploads.fetchSwapRemove(id) orelse return;
        upload.value.destroy(self.allocator);
        if (why) |err| self.sayEnd(id, err, .{});
    }

    fn dropUploads(self: *NetworkRelay) void {
        for (self.uploads.values()) |upload| upload.destroy(self.allocator);
        self.uploads.clearRetainingCapacity();
    }

    /// The page's process has gone. What it kept alive goes on without it (Fetch 2.4
    /// "terminated" step 1), what it had put off goes out ("when a fetch group is
    /// terminated", step 2), and everything else ends. (`later`.)
    fn over(context: *anyopaque, _: *ipc.Channel) void {
        const self: *NetworkRelay = @ptrCast(@alignCast(context));
        self.is_over.store(true, .release);
        self.dropUploads();
        lock(&self.mutex);
        var transfers = self.transfers;
        self.transfers = .empty;
        self.waiting = .{};
        // A preflight goes on that a request waits for, and that goes out behind it.
        for (self.later.values()) |*later| if (transfers.get(later.behind)) |going| if (going == .exchange) if (going.exchange.relayed) |its| {
            if (its.preflight == null or its.is_judged or its.then != null) continue;
            its.then = later.bytes;
            later.bytes = "";
        };
        for (transfers.values()) |going| switch (going) {
            .waiting => |waiting| if (!waiting.begins) waiting.destroy(),
            // (The network thread takes `relayed` from one under the same lock: `goesAgain`.)
            .exchange => |ex| {
                const its = ex.relayed;
                if (its != null and (its.?.keepalive or its.?.then != null)) its.?.give_up_at_ns.store(platform.monotonicNow().ns + kept_ns, .release) else endWithoutPage(ex);
            },
            .answer => {},
        };
        var stores = self.stores;
        self.stores = .empty;
        var untold = self.untold;
        self.untold = .empty;
        const port = self.port.?;
        self.port = null;
        var open = self.sockets_open;
        self.sockets_open = .empty;
        unlock(&self.mutex);
        for (open.values()) |socket| {
            socket.letGo();
            socket.unref();
        }
        if (open.count() != 0) if (self.context.networkThread()) |thread| thread.poke();
        open.deinit(self.allocator);
        // (Nobody has said that they may be stored.)
        for (stores.values()) |cached| {
            _ = cached.decide(false);
            cached.unref();
        }
        stores.deinit(self.allocator);
        for (untold.values()) |*one| one.response.deinit();
        untold.deinit(self.allocator);
        for (transfers.values()) |going| {
            const ex = switch (going) {
                .exchange => |ex| ex,
                .waiting => continue,
                .answer => |its| {
                    its.destroy(self.allocator);
                    continue;
                },
            };
            ex.far.thread.pokeFor(ex);
            ex.release();
        }
        transfers.deinit(self.allocator);
        const ByNumber = struct {
            numbers: []const messages.Id,

            pub fn lessThan(its: @This(), a: usize, b: usize) bool {
                return its.numbers[a] < its.numbers[b];
            }
        };
        self.later.sort(ByNumber{ .numbers = self.later.keys() });
        for (self.later.keys(), self.later.values()) |id, later| if (later.bytes.len != 0) self.sendLeft(port, id, later.bytes, false);
        self.later.clearAndFree(self.allocator);
        self.later_counted = 0;
        // Its exchanges have it for as long as they go on.
        port.release();
    }

    /// The page's process has gone, which had put off what `bytes` say (`Later.bytes`, whose owner this is from here on): it goes out,
    /// behind its preflight unless that has let it through (`is_allowed`), and nobody hears of it. A redirect in its answer is not
    /// followed, nor is one in that of a request that was under way: who would follow it has gone. `port`: a reference of the caller's
    /// to the relay's, which has none any more. The reading thread's, or the network thread's.
    fn sendLeft(self: *NetworkRelay, port: *Port, id: messages.Id, bytes: []const u8, is_allowed: bool) void {
        self.trySendLeft(port, id, bytes, is_allowed) catch |err| log.debug("what a page had put off was not sent: {t}", .{err});
    }

    fn trySendLeft(self: *NetworkRelay, port: *Port, id: messages.Id, bytes: []const u8, is_allowed: bool) (BeginError || ipc.wire.Error)!void {
        var is_mine = true;
        defer if (is_mine) self.allocator.free(bytes);
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        var said = try ipc.wire.decode(bytes, arena.allocator(), FromPage);
        if (said.later.preflight) |*preflight| if (!is_allowed) {
            const asked_ = &preflight.preflight.?;
            const its = try Relayed.preflighted(self.allocator, self.context, preflight.url, asked_);
            defer its.deinit();
            if (try http_fetch.corsPreflightNeeded(self.allocator, its)) {
                // (That was asked.)
                asked_.goes_out = true;
                const request = preflight.asked();
                const relayed = try Relayed.create(self.allocator, &request);
                relayed.then = bytes;
                is_mine = false;
                _ = try self.beginAs(id, &request, relayed, null, port);
                return;
            }
        };
        const request = said.later.request.asked();
        _ = try self.beginAs(id, &request, try .create(self.allocator, &request), null, port);
    }

    // -- What becomes of a request (the reading thread, or the network thread) ---------

    /// `request`, which may be sent, is answered or goes out. `from`: it waited until now.
    /// Whether it waits, again.
    fn begin(self: *NetworkRelay, id: messages.Id, request: *const NetworkRequest, from: ?*Waiting) bool {
        return self.tryToBegin(id, request, from) catch |err| {
            if (from) |waiting| _ = self.takeOut(id, waiting);
            switch (err) {
                error.Gone => {},
                else => |why| self.sayEnd(id, why, .{}),
            }
            return false;
        };
    }

    fn tryToBegin(self: *NetworkRelay, id: messages.Id, request: *const NetworkRequest, from: ?*Waiting) BeginError!bool {
        return self.beginAs(id, request, try .create(self.allocator, request), from, null);
    }

    /// `its` is OWNED. `left_at`: the port of one that the page's process left behind (`sendLeft`).
    fn beginAs(self: *NetworkRelay, id: messages.Id, request: *const NetworkRequest, its: *Relayed, from: ?*Waiting, left_at: ?*Port) BeginError!bool {
        var is_sent = false;
        defer if (!is_sent) its.destroy();
        if (request.preflight) |*asked_| {
            its.preflight = try Relayed.preflighted(self.allocator, self.context, request.url, asked_);
            if (!asked_.goes_out and !try http_fetch.corsPreflightNeeded(self.allocator, its.preflight.?)) {
                // One has said so, to this page's process or another one.
                self.sayStored(id, &.{ .status = 204 }, null, "", true, from != null);
                return false;
            }
        }
        const arena = its.arena.allocator();
        var headers = try self.headersOf(arena, request);
        its.route = self.context.routeFor(request.url);
        its.passwords = try relay_passwords.add(arena, self.context, request, NetworkContext.proxyName(its.route.proxy, request.url), self.proxyNumbered(request.proxy_password_for), &headers);
        var whole = request.*;
        whole.headers = headers.items;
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
                .network => |network| {
                    its.cached = network.cached;
                    if (network.if_none_match) |value| headers.appendAssumeCapacity(.{ .name = "If-None-Match", .value = value });
                    if (network.if_modified_since) |value| headers.appendAssumeCapacity(.{ .name = "If-Modified-Since", .value = value });
                    whole.headers = headers.items;
                    try network.cached.goesWith(whole.headers);
                },
            }
        };
        if (request.offline or (request.nobodys and (try self.context.rules_in_force.conditionsOf(arena, request.url)).offline)) return NetworkError.NetworkUnreachable;
        if (self.context.mayTryAnotherProxy(&its.route)) {
            const copy = try copyOf(arena, &.of(&whole));
            its.again = copy.asked();
            if (request.body) |body| its.again.?.body = try arena.dupe(u8, body);
        }
        is_sent = true;
        try self.send(id, &whole, its, from, left_at);
        return false;
    }

    /// The proxy that `its` request went by, as the page hears it: 0, it went by none, or there
    /// is no memory for it, and then it is asked once more.
    fn numberOf(self: *NetworkRelay, its: *const Relayed) u32 {
        const name = NetworkContext.proxyName(its.route.proxy, its.url) orelse return 0;
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (self.proxies.items, 1..) |one, number| if (std.mem.eql(u8, one, name)) return @intCast(number);
        self.proxies.append(self.allocator, name) catch return 0;
        return @intCast(self.proxies.items.len);
    }

    fn proxyNumbered(self: *NetworkRelay, number: u32) ?[]const u8 {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return if (number == 0 or number > self.proxies.items.len) null else self.proxies.items[number - 1];
    }

    /// The headers of `request` with the cookies that the jar has for it, and room for the
    /// validators of a stored response and a proxy's password.
    fn headersOf(self: *NetworkRelay, arena: Allocator, request: *const NetworkRequest) NetworkError!std.ArrayList(NetworkRequest.Header) {
        var headers: std.ArrayList(NetworkRequest.Header) = try .initCapacity(arena, request.headers.len + 3);
        const facts = if (request.cookies != null and !request.cookie_given) &request.cookies.? else {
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
        if (old != null) _ = self.transfers.swapRemove(id);
        if (old) |its| if (its == .waiting and !its.waiting.begins) self.waiting.remove(&its.waiting.node);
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
            self.waiting.append(&waiting.node);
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
        waiting.id = id;
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            errdefer waiting.destroy();
            if (self.port == null) return error.Gone;
            try self.transfers.put(self.allocator, id, .{ .waiting = waiting });
            self.waiting.append(&waiting.node);
        }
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
            // All that waited for one response are answered in one go.
            var ready: WalkedList = .{};
            var next: ?u64 = null;
            {
                lock(&self.mutex);
                defer unlock(&self.mutex);
                var node = self.waiting.first();
                while (node) |its| {
                    node = its.next;
                    const waiting: *Waiting = @fieldParentPtr("node", its);
                    if (waiting.lookAgainAt(now)) |at| {
                        next = @min(next orelse at, at);
                        continue;
                    }
                    // It is this thread's from here on.
                    waiting.begins = true;
                    self.waiting.remove(its);
                    ready.append(its);
                }
                if (ready.len == 0 and next == null) self.is_attended = false;
            }
            if (ready.len == 0) return next;
            self.flushAfterTurn(self.context.networkThread());
            while (ready.popFirst()) |node| {
                const waiting: *Waiting = @fieldParentPtr("node", node);
                if (!self.begin(waiting.id, &waiting.request, waiting)) waiting.destroy();
            }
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
        const head: Stored = .{ .status = stored.status, .status_message = stored.status_message, .headers = headers, .address_space = stored.address_space };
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
                if (rest) |one| place.* = .{ .answer = one } else _ = self.transfers.swapRemove(id);
            } else if (rest) |one| try self.transfers.put(self.allocator, id, .{ .answer = one });
            if (rest != null) is_mine = false;
            self.sayStored(id, &head, checked, first, rest == null, from != null);
        }
        if (old) |was| if (was == .exchange) was.exchange.release();
    }

    const Stored = struct {
        status: u16,
        status_message: []const u8 = "",
        headers: []const NetworkResponse.Header = &.{},
        address_space: @FieldType(NetworkResponse, "address_space") = null,
    };

    /// The head of `id` is one that was stored: with no network at all, or (`checked`) with
    /// what the server's answer to the question took. `body` is its beginning, or all of it
    /// (`is_all`). `is_soon`: the network thread says it.
    fn sayStored(self: *NetworkRelay, id: messages.Id, stored: *const Stored, checked: ?*const NetworkResponse, body: []const u8, is_all: bool, is_soon: bool) void {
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
        inline for (@typeInfo(Stored).@"struct".field_names) |name| @field(head, name) = @field(stored, name);
        head.encoded_body_size = null;
        head.cache_state = if (checked != null) .validated else .local;
        head.held_store = 0;
        var saying: Saying = .{ .relay = self, .news = .{ .id = id, .head = head }, .is_stored = true, .is_soon = is_soon };
        saying.body(body);
        saying.done(if (is_all) endOf({}, .{}) else null);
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
                var saying: Saying = .{ .relay = self, .news = .{ .id = id, .encoded = its.at }, .is_stored = true };
                saying.body(piece);
                its.at += piece.len;
                its.under_way += piece.len;
                saying.done(if (its.at == all.len) endOf({}, .{}) else null);
                if (its.at < all.len) return null;
                _ = self.transfers.swapRemove(id);
                its.destroy(self.allocator);
                return null;
            },
        }
    }

    /// `bytes` more of what was sent of `ex`'s body are read, and it goes on where it waited for that. False: so much was not sent.
    fn readOn(ex: *Exchange, bytes: u64) bool {
        lock(&ex.mutex);
        const is_true = bytes <= ex.under_way;
        if (is_true) ex.under_way -= @intCast(bytes);
        const goes_on = ex.reader_paused and ex.under_way <= max_under_way / 2;
        if (goes_on) ex.reader_paused = false;
        unlock(&ex.mutex);
        if (goes_on) ex.far.thread.pokeFor(ex);
        return is_true;
    }

    /// The rest of the body of `id`, decoded as the page would have it, is `taker`'s from here on, and the page's process has nothing to
    /// do with that transfer any more: it goes on without it. Null, and `taker` hears nothing: there is no such rest. The reading thread.
    pub fn divert(self: *NetworkRelay, id: messages.Id, taker: Taker) ?Diverted {
        const diverted = self.tryToDivert(id, taker) orelse return null;
        // (It may have waited for the page.)
        if (diverted.exchange) |ex| ex.far.thread.pokeFor(ex);
        return diverted;
    }

    fn tryToDivert(self: *NetworkRelay, id: messages.Id, taker: Taker) ?Diverted {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        switch (self.transfers.get(id) orelse return null) {
            .exchange => |ex| {
                lock(&ex.mutex);
                defer unlock(&ex.mutex);
                const its = ex.relayed orelse return null;
                if (ex.cancelled or !its.said.head or its.said.end) return null;
                its.taker = taker;
                // What the page has not read yet is nothing to this one.
                ex.under_way = 0;
                ex.reader_paused = false;
                _ = self.transfers.swapRemove(id);
                return .{ .at = its.said.bytes, .exchange = ex };
            },
            .waiting => return null,
            .answer => |its| {
                const at = its.at;
                its.stored.retain();
                taker.body(taker.context, .{ .bytes = its.body()[at..], .lender = its.stored, .capacity = 0, .takeBack = takeStoredBack });
                taker.ended(taker.context, {});
                taker.release(taker.context);
                _ = self.transfers.swapRemove(id);
                its.destroy(self.allocator);
                return .{ .at = at, .exchange = null };
            },
        }
    }

    fn takeStoredBack(lent: Lent) void {
        const stored: *StoredResponse = @ptrCast(@alignCast(lent.lender));
        stored.release();
    }

    /// The cookies of the answer to `ex` go into the jar, and none of them to the page: its
    /// process has no use for them, and one that script may not see is among them.
    fn keepCookies(self: *NetworkRelay, ex: *const Exchange, response: *const NetworkResponse) []const NetworkResponse.Header {
        if (ex.relayed.?.cookies) |*facts| if (self.jar) |jar| cookies.storeFrom(self.allocator, jar, facts, response.headers) catch |err| {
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
        const its = ex.relayed.?;
        const facts = if (its.cookies) |*facts| facts else return;
        clear_site_data.clearSiteDataFor(self.allocator, facts, headers, self.jar, self.context, if (its.cached) |cached| @intFromPtr(cached) else 0) catch |err| {
            log.warn("a site's data was not cleared: {s}", .{@errorName(err)});
        };
    }

    /// Start the transfer `id`, by the way that `its` says, which is the transfer's from here on,
    /// or gone if this fails. `from`: what `id` was (`become`). `left_at`: as in `beginAs`.
    fn send(self: *NetworkRelay, id: messages.Id, request: *const NetworkRequest, its: *Relayed, from: ?*const anyopaque, left_at: ?*Port) BeginError!void {
        var theirs: ?*Relayed = its;
        errdefer if (theirs) |one| one.destroy();
        // (First: it takes curl's global state, which the thread needs too.)
        const transfer = try Transfer.create(self.allocator, request, &its.route, .{});
        const thread = self.context.networkThread() orelse {
            transfer.destroy();
            return NetworkError.Unknown;
        };
        const port = (if (left_at) |one| one.retain() else self.portOfTransfer()) orelse {
            transfer.destroy();
            return error.Gone;
        };
        defer port.release();
        const ex = try Exchange.of(thread, transfer, port, request, &its.route, true);
        defer ex.release();
        ex.id = id;
        ex.relayed = its;
        theirs = null;
        if (its.cached) |cached| cached.goes();
        if (its.watched) |watched| if (!watched.is_again) if (self.watcher) |watcher| watcher.sent(watcher.context, watched, request.url, request.headers);
        if (left_at != null) {
            // (`over`, of those that were under way.)
            its.give_up_at_ns.store(platform.monotonicNow().ns + kept_ns, .release);
            return ex.handOver();
        }
        const kept = ex.retain();
        self.become(id, .{ .exchange = kept }, from) catch |err| {
            kept.release();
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

    /// Without its body.
    fn copyOf(arena: Allocator, request: *const messages.Request) Allocator.Error!messages.Request {
        var copy = request.*;
        copy.body = null;
        copy.url = try arena.dupe(u8, request.url);
        copy.method = try arena.dupe(u8, request.method);
        if (request.connection_key.partition) |partition| copy.connection_key.partition = try arena.dupe(u8, partition);
        copy.headers = try copyOfHeaders(arena, request.headers);
        if (request.cookies) |*facts| copy.cookies = try facts.copy(arena);
        if (request.cache) |*ask| copy.cache.?.partition = try arena.dupe(u8, ask.partition);
        if (request.password_ask) |*ask| copy.password_ask = .{
            .partition = try arena.dupe(u8, ask.partition),
            .realm = if (ask.realm) |realm| try arena.dupe(u8, realm) else null,
        };
        if (request.preflight) |*ask| {
            const its = &copy.preflight.?;
            its.partition = try arena.dupe(u8, ask.partition);
            its.origin = try arena.dupe(u8, ask.origin);
            its.method = try arena.dupe(u8, ask.method);
            its.headers = try copyOfHeaders(arena, ask.headers);
        }
        return copy;
    }

    fn copyOfHeaders(arena: Allocator, headers: []const messages.Request.Header) Allocator.Error![]const messages.Request.Header {
        const copy = try arena.alloc(messages.Request.Header, headers.len);
        for (headers, copy) |header, *to| to.* = .{ .name = try arena.dupe(u8, header.name), .value = try arena.dupe(u8, header.value) };
        return copy;
    }

    /// (The network thread is told after this.)
    fn endWithoutPage(ex: *Exchange) void {
        lock(&ex.mutex);
        ex.cancelled = true;
        unlock(&ex.mutex);
    }

    /// Nobody wants `ex` any more, whose reference goes.
    fn end(ex: *Exchange) void {
        endWithoutPage(ex);
        ex.far.thread.pokeFor(ex);
        ex.release();
    }

    // -- The network thread ---------------------------------------------------

    /// `ex` has news (`Port.Taker`).
    fn take(context: *anyopaque, ex: *Exchange) void {
        const self: *NetworkRelay = @ptrCast(@alignCast(context));
        const relayed = ex.relayed.?;
        self.flushAfterTurn(ex.far.thread);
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
        var is_wanted = !ex.cancelled and !relayed.is_answered;
        if (!is_kept) {
            // No memory for what came: it ends here.
            ex.cancelled = true;
            ended = out_of_memory;
        }
        // Whose this is is settled as it is taken: `divert` counts what the page has.
        const taker = relayed.taker;
        if (taker == null) relayed.said.bytes += more;
        if (head != null) relayed.said.head = true;
        if (ended != null) relayed.said.end = true;
        // The page has not read so much of it: the thread reads no more until it has.
        ex.under_way += more;
        var is_to_stop = !is_kept or ex.under_way >= scheduler.max_buffered;
        if (ex.under_way >= scheduler.max_buffered) ex.reader_paused = true;
        unlock(&ex.mutex);
        // (This is its thread, which looks at none that it is not told of.)
        defer if (is_to_stop) ex.far.thread.lookAt(ex);

        var saying: Saying = .{ .relay = self, .news = .{ .id = ex.id, .encoded = encoded }, .is_soon = true };
        // What `saying` has of it is its.
        var its = head;
        defer if (its) |*response| response.deinit();
        if (its) |*response| {
            relayed.has_head = true;
            const is_untold = self.tellAnswer(ex.id, relayed.watched, response, is_wanted);
            // Before the page hears of it: its script may ask for them at once.
            const headers = self.keepCookies(ex, response);
            self.clearSiteData(ex, headers);
            relayed.passwords.answered(self.context, response.status);
            // CORS-preflight fetch 7: what it allows is remembered. (The page's process looks
            // whether it allows what that asks for, and says when its request has failed.)
            if (relayed.preflight) |request| {
                const is_allowed = http_fetch.corsPreflightFetchFinish(self.allocator, request, response) catch false;
                lock(&self.mutex);
                const then = relayed.then;
                relayed.then = null;
                relayed.is_judged = true;
                unlock(&self.mutex);
                // This process looks, for one that a page's left behind.
                if (then) |bytes| if (is_allowed) self.sendLeft(ex.port, ex.id, bytes, true) else self.allocator.free(bytes);
            }
            const stored: ?*StoredResponse = if (relayed.cached) |cached| cached.answered(response, headers) catch blk: {
                lock(&ex.mutex);
                ex.cancelled = true;
                unlock(&ex.mutex);
                is_to_stop = true;
                ended = out_of_memory;
                break :blk null;
            } else null;
            if (stored) |one| {
                // Nothing more is said of this transfer, whose response has no body.
                relayed.is_answered = true;
                if (!is_wanted) one.release() else self.answer(ex.id, one, response, ex) catch |err| switch (err) {
                    error.Gone => {},
                    else => if (self.takeOut(ex.id, ex)) self.sayEnd(ex.id, NetworkError.OutOfMemory, .{}),
                };
                is_wanted = false;
            }
            if (is_wanted) {
                var said: messages.Head = .of(response);
                said.headers = headers;
                if (response.status == 407) said.asked_by_proxy = self.numberOf(relayed);
                said.held_store = self.holdStore(ex);
                if (is_untold) said.untold = ex.id;
                saying.news.head = said;
            }
            // Nobody reads the answer to what a page left behind.
            if (self.is_over.load(.acquire)) {
                lock(&ex.mutex);
                ex.cancelled = true;
                unlock(&ex.mutex);
                is_to_stop = true;
            }
        }
        // Before the page hears of the end: what it asks for next may be this.
        if (relayed.cached) |cached| {
            for (ex.taken.items) |*buffer| cached.data(buffer.items);
            if (ended) |last| cached.ended(if (last.result.stream) |_| true else |_| false);
        }
        defer {
            ex.taken_head = ex.taken.items.len;
            ex.recycle();
        }
        if (taker) |its_taker| {
            if (is_wanted) for (ex.taken.items) |*buffer| if (buffer.items.len != 0) its_taker.body(its_taker.context, ex.lend(buffer));
            if (ended) |last| its_taker.ended(its_taker.context, last.result.stream);
            return;
        }
        if (is_wanted) if (ended) |last| last.result.stream catch |err| if (self.goesAgain(ex, err, last.requests_sent)) return;
        const last = if (ended != null and self.takeOut(ex.id, ex)) ended else null;
        if (is_wanted) for (ex.taken.items) |*buffer| saying.body(buffer.items);
        saying.done(if (last) |of| endOf(of.result.stream, .{ .at_ns = of.at_ns, .requests_sent = of.requests_sent, .by_proxy = relayed.isThroughProxy(), .framing = of.framing }) else null);
    }

    const out_of_memory: Exchange.End = .{ .result = .{ .stream = NetworkError.OutOfMemory }, .at_ns = 0 };

    /// Whoever watches hears of the answer `response` to `id`. Or not yet, for a client may be
    /// asked for the password that it wants, and Chrome's hears of one answer to a request then
    /// (GitHub #1371): whether that is so.
    fn tellAnswer(self: *NetworkRelay, id: messages.Id, watched: ?NetworkRequest.Watched, response: *const NetworkResponse, is_wanted: bool) bool {
        const whose = watched orelse return false;
        const watcher = self.watcher orelse return false;
        if (is_wanted and (response.status == 401 or response.status == 407)) if (messages.Head.of(response).toResponse(self.allocator)) |head| {
            var copy = head;
            // This one stays here, for the watcher.
            copy.head_text = self.allocator.dupe(u8, response.head_text) catch "";
            {
                lock(&self.mutex);
                defer unlock(&self.mutex);
                if (self.port != null) if (self.untold.put(self.allocator, id, .{ .watched = whose, .response = copy })) |_| return true else |_| {};
            }
            copy.deinit();
        } else |_| {};
        watcher.answered(watcher.context, whose, response);
        return false;
    }

    /// The transfer whose store waits for the page's word, if that of `ex` does. 0: none.
    fn holdStore(self: *NetworkRelay, ex: *Exchange) messages.Id {
        const cached = ex.relayed.?.cached orelse return 0;
        if (!cached.waitsForPage()) return 0;
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.port != null) if (self.stores.put(self.allocator, ex.id, cached)) |_| {
                _ = cached.ref();
                return ex.id;
            } else |_| {};
        }
        _ = cached.decide(false);
        return 0;
    }

    /// Whether `ex`, which failed with `err` before there was any answer, goes out once
    /// more, by the next proxy of its list (NetworkContext.nextRoute).
    fn goesAgain(self: *NetworkRelay, ex: *Exchange, err: NetworkError, requests_sent: u32) bool {
        const its = ex.relayed.?;
        const request = if (its.again) |*again| again else return false;
        if (its.has_head or self.is_over.load(.acquire)) return false;
        const told: Told = .{ .requests_sent = requests_sent, .by_proxy = its.isThroughProxy() };
        its.route = self.context.nextRoute(&its.route, request, err, requests_sent) orelse return false;
        request.headers = relay_passwords.forNextProxy(&its.passwords, its.arena.allocator(), self.context, NetworkContext.proxyName(its.route.proxy, request.url), request.headers) catch return false;
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            ex.relayed = null;
        }
        // (The page was sent nothing of this one.)
        its.said = .{};
        self.send(ex.id, request, its, ex, null) catch |why| switch (why) {
            error.Gone => {},
            else => {
                _ = self.takeOut(ex.id, ex);
                self.sayEnd(ex.id, err, told);
            },
        };
        return true;
    }

    // -- What the page's process hears ----------------------------------------

    fn say(self: *NetworkRelay, said: FromBrowser) void {
        _ = self.channel.tell(.network, FromBrowser, said);
    }

    /// `news`, with `bytes` more of the body: soon as `saySoon` has it, or at once.
    fn sayNews(self: *NetworkRelay, news: FromBrowser.News, bytes: []const u8, is_soon: bool) void {
        _ = self.channel.tellSoonWith(.network, FromBrowser, .{ .news = news }, bytes);
        // (No memory for the flush at the turn's end: at once too.)
        if (!is_soon or !self.will_flush) self.channel.flush();
    }

    /// The network thread's `say`, once `flushAfterTurn`: what came together is told in one write,
    /// which wakes the page's process once.
    fn saySoon(self: *NetworkRelay, said: FromBrowser) void {
        // (No memory: at once.)
        if (!self.will_flush) return self.say(said);
        _ = self.channel.tellSoon(.network, FromBrowser, said);
    }

    /// The network thread's, before it says `soon` what it has.
    fn flushAfterTurn(self: *NetworkRelay, network_thread: ?*scheduler.NetworkThread) void {
        if (self.will_flush) return;
        const thread = network_thread orelse return;
        self.will_flush = thread.atTurnEnd(.{ .context = self.ref(), .run = flush });
        if (!self.will_flush) self.release();
    }

    fn flush(context: *anyopaque) void {
        const self: *NetworkRelay = @ptrCast(@alignCast(context));
        self.will_flush = false;
        self.channel.flush();
        self.release();
    }

    /// What a socket has to say on the network thread, which may have more.
    pub fn saySocketSoon(self: *NetworkRelay, news: messages.Socket.News) void {
        if (!self.will_flush) self.flushAfterTurn(self.context.networkThread());
        self.saySoon(.{ .socket = news });
    }

    /// The news of one transfer (`FromBrowser.News`), in as few messages as its body takes.
    const Saying = struct {
        relay: *NetworkRelay,
        /// What the next message has.
        news: FromBrowser.News,
        /// The body's bytes are what is said of how many have arrived.
        is_stored: bool = false,
        /// The network thread says it (`saySoon`).
        is_soon: bool = false,

        fn body(self: *Saying, bytes: []const u8) void {
            var rest = bytes;
            while (rest.len != 0) {
                if (self.news.bytes.len != 0) self.go();
                self.news.bytes = rest[0..@min(rest.len, messages.piece_len)];
                rest = rest[self.news.bytes.len..];
                if (self.is_stored) self.news.encoded += self.news.bytes.len;
            }
        }

        fn done(self: *Saying, last: ?FromBrowser.End) void {
            self.news.end = last;
            if (last != null or self.news.head != null or self.news.bytes.len != 0) self.go();
        }

        fn go(self: *Saying) void {
            const bytes = self.news.bytes;
            self.news.bytes = "";
            self.relay.sayNews(self.news, bytes, self.is_soon);
            self.news.head = null;
        }
    };

    const Told = struct { at_ns: u64 = 0, requests_sent: u32 = 0, by_proxy: bool = false, framing: u64 = 0 };

    fn sayEnd(self: *NetworkRelay, id: messages.Id, result: NetworkError!void, told: Told) void {
        self.say(.{ .news = .{ .id = id, .end = endOf(result, told) } });
    }

    fn endOf(result: NetworkError!void, told: Told) FromBrowser.End {
        return .{
            .result = result,
            .at_ns = if (told.at_ns != 0) told.at_ns else platform.monotonicNow().ns,
            .requests_sent = told.requests_sent,
            .by_proxy = told.by_proxy,
            .framing = told.framing,
        };
    }
};

/// Who has the rest of a body in the place of a page's process (`NetworkRelay.divert`): what the browser's does with one by itself. Each is
/// called on the network's thread, or in `divert`, and waits for nothing.
pub const Taker = struct {
    context: *anyopaque,
    /// More has come, decoded: the taker's until it gives it back, on any thread. What is not read (`Diverted.taken`) holds the transfer up.
    body: *const fn (context: *anyopaque, piece: Lent) void,
    /// That was all of it, or an error ended it.
    ended: *const fn (context: *anyopaque, result: NetworkError!void) void,
    /// It hears nothing more, once: of a transfer that ended, or of one that nobody wants.
    release: *const fn (context: *anyopaque) void,
};

/// A transfer whose rest is a `Taker`'s. Any thread.
pub const Diverted = struct {
    /// How much of the body the page's process has, or is being sent.
    at: u64,
    /// A reference, OWNED. Null: the taker has had all of it.
    exchange: ?*Exchange,

    /// The taker has done with `bytes` of what it was given.
    pub fn taken(self: Diverted, bytes: usize) void {
        if (self.exchange) |ex| if (bytes != 0) invariant.assert(NetworkRelay.readOn(ex, bytes), @src());
    }

    /// The taker wants nothing more of it, and lets it go: once.
    pub fn end(self: Diverted) void {
        if (self.exchange) |ex| NetworkRelay.end(ex);
    }
};

/// Why a request that a page's process asks for does not go out, if it does not: it is
/// none that Fetch makes there.
pub fn refusal(request: *const messages.Request, body_len: usize, given: *GivenHeaders) ?[]const u8 {
    if (refusalOfUrl(request.url)) |why| return why;
    if (!messages.isToken(request.method)) return "a method that is none";
    for ([_][]const u8{ "CONNECT", "TRACE", "TRACK" }) |forbidden| if (std.ascii.eqlIgnoreCase(request.method, forbidden)) return "a forbidden method";
    for (request.headers) |header| {
        if (!messages.isToken(header.name)) return "a header's name that is none";
        for (header.value) |byte| if (byte == 0 or byte == '\r' or byte == '\n') return "a header's value that has another line";
        if (std.ascii.eqlIgnoreCase(header.name, "cookie") and request.cookies == null and !request.cookie_given) return "cookies, which it has none of";
        if (std.ascii.eqlIgnoreCase(header.name, "content-length")) {
            // (Fetch adds it in the page's process here.)
            if ((std.fmt.parseUnsigned(usize, header.value, 10) catch null) == body_len) continue;
        } else if (std.ascii.eqlIgnoreCase(header.name, "connection")) {
            if (std.ascii.eqlIgnoreCase(header.value, "keep-alive")) continue;
        } else if (!GivenHeaders.isNetworks(header.name)) continue;
        if (!given.has(header.name, header.value)) return "a header that is the network's, and no client gave it";
    }
    return null;
}

fn refusalOfUrl(url: []const u8) ?[]const u8 {
    if (!std.ascii.startsWithIgnoreCase(url, "http://") and !std.ascii.startsWithIgnoreCase(url, "https://")) return "a URL that is no HTTP(S) one";
    // (A URL record's serialization is ASCII without spaces: whatever else is in one is
    // not from a parser.)
    for (url) |byte| if (byte <= 0x20 or byte >= 0x7F) return "a URL with a character that none has";
    return null;
}

test "what a page's process may not ask for" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    const testing = std.testing;
    var given: GivenHeaders = .init(testing.allocator);
    defer given.deinit();
    const good: messages.Request = .of(&.{ .url = "https://a.test/x?y", .method = "POST", .headers = &.{ .{ .name = "Connection", .value = "keep-alive" }, .{ .name = "content-length", .value = "3" }, .{ .name = "x", .value = "\xC3\xA4 \t" } }, .body = "abc" });
    try testing.expectEqual(null, refusal(&good, 3, &given));
    try testing.expect(refusal(&good, 4, &given) != null);
    inline for (.{ "file:///etc/passwd", "ftp://a.test/", "https://a.test/\r\nX: y", "https://a.test/a b", "" }) |url| {
        var bad = good;
        bad.url = url;
        try testing.expect(refusal(&bad, 3, &given) != null);
    }
    inline for (.{ "", "GET /x", "connect", "TRACE", "a\nb" }) |method| {
        var bad = good;
        bad.method = method;
        try testing.expect(refusal(&bad, 3, &given) != null);
    }
    inline for (.{ .{ "Host", "b.test" }, .{ "a:b", "" }, .{ "", "x" }, .{ "x", "a\r\nb: c" }, .{ "x", "a\x00" }, .{ "transfer-encoding", "chunked" }, .{ "Connection", "upgrade" }, .{ "Content-Length", "-1" } }) |header| {
        var bad = good;
        bad.headers = &.{.{ .name = header[0], .value = header[1] }};
        try testing.expect(refusal(&bad, 3, &given) != null);
    }
    // But what a client gave.
    try given.note("Host", "b.test");
    for ([_][]const u8{ "b.test", "c.test" }) |host| {
        var bad = good;
        bad.headers = &.{.{ .name = "host", .value = host }};
        try testing.expectEqual(host[0] == 'c', refusal(&bad, 3, &given) != null);
    }
}
