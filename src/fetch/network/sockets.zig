//! WebSockets of a page's process, whose connections the browser's has (GitHub
//! #691): `FarSocket` is what stands in the page's process where the platform's socket
//! stands in one process, with the same operations, and `RelayedSocket` has the
//! platform's socket, on the network thread of the page's browser context.
//!
//! What crosses is what the platform's operations take and give: the handshake's
//! request and its answer, a frame's bytes, a chunk of a frame that arrived. The
//! protocol itself - which subprotocol was chosen, what a Close frame says, whether a text is
//! UTF-8 - stays with the page's connection (src/websocket/connection.zig).
//! What is sent and not yet taken is bounded both ways (`window`), as the body of a
//! response is.
//!
//! RFC 6455 4.1 lets one connection to a host be CONNECTING at a time: of all pages, so the
//! gate for it is the browser's here (NetworkContext.connecting).

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const address_space = @import("address_space.zig");
const backend = @import("backend.zig");
const messages = @import("messages.zig");
const GivenHeaders = @import("given_headers.zig").GivenHeaders;
const NetworkContext = @import("network_context.zig").NetworkContext;
const NetworkChannel = @import("channel.zig").NetworkChannel;
const NetworkRelay = @import("relay.zig").NetworkRelay;
const NetworkThread = @import("scheduler.zig").NetworkThread;
const cookies = @import("../algorithms/cookies.zig");

const log = std.log.scoped(.network_relay);

/// How much either side has sent and the other has not taken.
pub const window: usize = 1024 * 1024;
/// What one chunk costs of it besides its bytes: an empty one is no nothing.
const chunk_cost: usize = 64;
/// A long frame goes to the browser's process in pieces of this.
const piece: usize = 256 * 1024;
/// What one read of the platform's socket brings at most.
const read_len: usize = 16 * 1024;
/// How long the network thread sleeps between two looks at a socket of which the platform
/// does not say what it waits for.
const look_ns: u64 = std.time.ns_per_ms;
/// And at whether another connection to its host is still being made.
const gate_look_ns: u64 = 20 * std.time.ns_per_ms;

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

pub const FarSocket = struct {
    /// Thread-safe.
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    channel: *NetworkChannel,
    id: messages.Id = 0,

    mutex: std.Io.Mutex = .init,
    // -- Under `mutex`: what the browser's process said -----------------------
    /// The answer to the handshake, and its text, in `said`.
    said: std.heap.ArenaAllocator,
    answer: ?platform.WebSocketHandshake = null,
    text: platform.WebSocketHandshakeText = .{},
    /// What arrived, oldest first.
    chunks: std.Deque(Chunk) = .empty,
    /// How much may be sent.
    room: usize = window,
    /// The connection has gone, behind what is in `chunks`.
    over: ?platform.WebSocketError = null,

    // -- The agent's ----------------------------------------------------------
    /// How much of the first chunk the agent has.
    at: usize = 0,
    /// It has come to the connection's end (`over`), behind all that arrived.
    knows_the_end: bool = false,
    /// What it has taken and not said.
    owed: usize = 0,

    const Chunk = struct {
        /// OWNED.
        bytes: []u8,
        kind: platform.WebSocketFrameKind,
        bytes_left: u64,
        more_fragments: bool,
    };

    /// Ask for a connection. BORROWED: `request`, for the call.
    pub fn open(channel: *NetworkChannel, request: messages.Socket.Open) Allocator.Error!*FarSocket {
        const self = try channel.allocator.create(FarSocket);
        self.* = .{ .allocator = channel.allocator, .channel = channel, .said = .init(channel.allocator) };
        errdefer self.unref();
        try channel.openSocket(self, request);
        return self;
    }

    pub fn ref(self: *FarSocket) *FarSocket {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn unref(self: *FarSocket) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        while (self.chunks.popFront()) |chunk| self.allocator.free(chunk.bytes);
        self.chunks.deinit(self.allocator);
        self.said.deinit();
        self.allocator.destroy(self);
    }

    /// `platform.pollWebSocketHandshake`.
    pub fn pollHandshake(self: *FarSocket) platform.HttpError!?platform.WebSocketHandshake {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.answer) |answer| return answer;
        return if (self.over != null) error.NetworkError else null;
    }

    /// `platform.webSocketHandshakeText`.
    pub fn handshakeText(self: *FarSocket) platform.WebSocketHandshakeText {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.text;
    }

    /// `platform.sendWebSocketFrame`: how much of `remaining`, all that is left of a
    /// frame, the browser's process has now.
    pub fn send(self: *FarSocket, kind: platform.WebSocketFrameKind, remaining: []const u8) platform.WebSocketError!usize {
        const count = count: {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            // Until the agent comes to the end what it sends is lost, as a socket takes it whose server has gone: it answers
            // the server's Close, and the end behind that is a clean one (RFC 6455 7.1.4; Chrome's WebSocketChannel, which has
            // the frames in the network's process, says so of every Close that the connection's end follows).
            if (self.over) |err| return if (self.knows_the_end or err != error.ConnectionLost) err else @min(remaining.len, piece);
            const count = @min(remaining.len, self.room, piece);
            if (count == 0 and remaining.len != 0) return error.WouldBlock;
            self.room -= count;
            break :count count;
        };
        if (!self.channel.tellSocket(.{ .frame = .{ .id = self.id, .kind = kind, .bytes = remaining[0..count], .is_last = count == remaining.len } })) return error.ConnectionLost;
        return count;
    }

    /// `platform.receiveWebSocketFrame`.
    pub fn receive(self: *FarSocket, buffer: []u8) platform.WebSocketError!platform.WebSocketChunk {
        const chunk = chunk: {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            // (The bytes are nobody else's: the reading thread adds behind them.)
            if (self.chunks.len == 0) {
                self.knows_the_end = self.over != null;
                return self.over orelse error.WouldBlock;
            }
            break :chunk self.chunks.at(0);
        };
        const rest = chunk.bytes[self.at..];
        const count = @min(rest.len, buffer.len);
        @memcpy(buffer[0..count], rest[0..count]);
        self.at += count;
        if (count == rest.len) {
            {
                lock(&self.mutex);
                defer unlock(&self.mutex);
                _ = self.chunks.popFront();
            }
            self.allocator.free(chunk.bytes);
            self.at = 0;
            self.owed += chunk.bytes.len + chunk_cost;
            if (self.owed >= window / 4) {
                _ = self.channel.tellSocket(.{ .taken = .{ .id = self.id, .bytes = self.owed } });
                self.owed = 0;
            }
        }
        return .{
            .bytes = .from(buffer[0..count]),
            .kind = chunk.kind,
            .bytes_left = chunk.bytes_left + (rest.len - count),
            .more_fragments = chunk.more_fragments,
        };
    }

    /// `platform.releaseWebSocket`.
    pub fn release(self: *FarSocket) void {
        self.channel.releaseSocket(self);
        self.unref();
    }

    /// The reading thread: what the browser's process said of it. `error.OutOfMemory`: it is
    /// over.
    pub fn hear(self: *FarSocket, news: *const messages.Socket.News) Allocator.Error!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const said = self.said.allocator();
        switch (news.*) {
            .request => |its| self.text.request = .from(try said.dupe(u8, its.text)),
            .answer => |its| {
                const headers = try said.alloc(platform.Header, its.headers.len);
                for (its.headers, headers) |header, *to| to.* = .{ .name = .from(try said.dupe(u8, header.name)), .value = .from(try said.dupe(u8, header.value)) };
                self.text.response = .from(try said.dupe(u8, its.text));
                self.text.outcome = its.outcome;
                self.answer = .{ .head = .{ .status = its.status, .version = its.version, .headers = .from(headers) }, .verified = its.verified };
            },
            .chunk => |its| {
                const bytes = try self.allocator.dupe(u8, its.bytes);
                self.chunks.pushBack(self.allocator, .{ .bytes = bytes, .kind = its.kind, .bytes_left = its.bytes_left, .more_fragments = its.more_fragments }) catch |err| {
                    self.allocator.free(bytes);
                    return err;
                };
            },
            .took => |its| self.room += @intCast(its.bytes),
            .over => |its| if (self.over == null) {
                self.over = if (its.lost) error.ConnectionLost else error.NetworkError;
            },
        }
    }

    /// Nothing comes any more, and nothing goes out.
    pub fn end(self: *FarSocket, err: platform.WebSocketError) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.over == null) self.over = err;
    }
};

/// The browser's end of one: the relay has it by its number, and the network thread
/// drives it (`NetworkThread.Attendant`), each with a reference.
pub const RelayedSocket = struct {
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    relay: *NetworkRelay,
    id: messages.Id,
    /// The request, copied.
    request: std.heap.ArenaAllocator,
    asked: messages.Socket.Open,
    /// The host and port that CONNECTING is held for; null: a URL without one.
    gate: ?[]const u8,

    mutex: std.Io.Mutex = .init,
    // -- Under `mutex`: what the page's process said --------------------------
    outgoing: std.Deque(Frame) = .empty,
    /// The frame whose end has not come.
    coming: std.ArrayList(u8) = .empty,
    coming_kind: ?platform.WebSocketFrameKind = null,
    /// What is in both.
    unsent: usize = 0,
    /// What was taken from the page and not said to be (`room`).
    owed: usize = 0,
    /// What the page was sent and has not taken.
    under_way: usize = 0,
    is_released: bool = false,

    // -- The network thread's -------------------------------------------------
    socket: ?*platform.WebSocket = null,
    buffer: []u8 = &.{},
    has_gate: bool = false,
    request_said: bool = false,
    is_open: bool = false,

    const Frame = struct {
        kind: platform.WebSocketFrameKind,
        /// OWNED.
        bytes: []u8,
        at: usize = 0,
    };

    pub fn create(relay: *NetworkRelay, asked: *const messages.Socket.Open) Allocator.Error!*RelayedSocket {
        const allocator = relay.allocator;
        const self = try allocator.create(RelayedSocket);
        self.* = .{ .allocator = allocator, .relay = relay, .id = asked.id, .request = .init(allocator), .asked = asked.*, .gate = null };
        errdefer {
            self.request.deinit();
            allocator.destroy(self);
        }
        const arena = self.request.allocator();
        self.asked.url = try arena.dupe(u8, asked.url);
        self.asked.user_agent = try arena.dupe(u8, asked.user_agent);
        const headers = try arena.alloc(messages.Request.Header, asked.headers.len);
        for (asked.headers, headers) |header, *to| to.* = .{ .name = try arena.dupe(u8, header.name), .value = try arena.dupe(u8, header.value) };
        self.asked.headers = headers;
        self.gate = asked.gate;
        if (asked.gate) |gate| self.gate = try arena.dupe(u8, gate);
        if (asked.cookies) |*facts| self.asked.cookies = try facts.copy(arena);
        _ = relay.ref();
        return self;
    }

    pub fn ref(self: *RelayedSocket) *RelayedSocket {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn unref(self: *RelayedSocket) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        invariant.assert(self.socket == null, @src());
        while (self.outgoing.popFront()) |one| self.allocator.free(one.bytes);
        self.outgoing.deinit(self.allocator);
        self.coming.deinit(self.allocator);
        self.request.deinit();
        const relay = self.relay;
        self.allocator.destroy(self);
        relay.release();
    }

    // -- The reading thread ---------------------------------------------------

    /// A piece of a frame. False: no page's process says that.
    pub fn frame(self: *RelayedSocket, kind: platform.WebSocketFrameKind, bytes: []const u8, is_last: bool) Allocator.Error!bool {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.coming_kind) |one| if (one != kind) return false;
        // No more than it was given room for.
        if (bytes.len > window - self.owed) return false;
        try self.coming.appendSlice(self.allocator, bytes);
        self.coming_kind = kind;
        self.unsent += bytes.len;
        self.owed += bytes.len;
        if (is_last) {
            const all = try self.coming.toOwnedSlice(self.allocator);
            errdefer self.allocator.free(all);
            try self.outgoing.pushBack(self.allocator, .{ .kind = kind, .bytes = all });
            self.coming_kind = null;
        }
        // A frame that has begun has to come to its end, whatever waits before it.
        if (!is_last) self.sayRoom();
        return true;
    }

    /// The page has read so much more. False: it was not sent as much.
    pub fn taken(self: *RelayedSocket, bytes: u64) bool {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (bytes > self.under_way) return false;
        self.under_way -= @intCast(bytes);
        return true;
    }

    /// The page wants it no more.
    pub fn letGo(self: *RelayedSocket) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.is_released = true;
    }

    /// Under `mutex`: the page may send as much again as was taken from it, said once
    /// it is worth a message. (One that has no room left has all of it owed.)
    fn sayRoom(self: *RelayedSocket) void {
        if (self.owed < window / 4) return;
        self.relay.saySocket(.{ .took = .{ .id = self.id, .bytes = self.owed } });
        self.owed = 0;
    }

    // -- The network thread ---------------------------------------------------

    pub fn attendant(self: *RelayedSocket) NetworkThread.Attendant {
        return .{ .context = self.ref(), .turn = turn, .gone = gone };
    }

    fn of(context: *anyopaque) *RelayedSocket {
        return @ptrCast(@alignCast(context));
    }

    /// `NetworkThread.Attendant.turn`.
    fn turn(context: *anyopaque, now: u64, waits: *NetworkThread.Waits) ?u64 {
        const self = of(context);
        lock(&self.mutex);
        const is_released = self.is_released;
        unlock(&self.mutex);
        if (is_released) {
            // What the page sent before it let go goes out, as far as the connection takes it now: in one
            // process the connection had it as it was sent. A page's last word is among it, and its Close.
            if (self.is_open) _ = self.sendAll(self.socket.?) catch {};
            return null;
        }
        const moved = self.step() catch |err| {
            self.relay.saySocket(.{ .over = .{ .id = self.id, .lost = err == error.ConnectionLost } });
            self.relay.forgetSocket(self);
            return null;
        };
        return if (moved) now else self.sleepsUntil(now, waits);
    }

    /// Nothing more can be done now: what it waits for, and for how long at most.
    fn sleepsUntil(self: *RelayedSocket, now: u64, waits: *NetworkThread.Waits) u64 {
        const socket = self.socket orelse return now + gate_look_ns;
        lock(&self.mutex);
        const reads = !self.is_open or self.under_way < window;
        unlock(&self.mutex);
        var some: [8]platform.WebSocketWait = undefined;
        const its = platform.webSocketWaits(socket, reads, &some) orelse return now + look_ns;
        if (!waits.add(some[0..its.count])) return now + look_ns;
        return if (its.ms) |ms| now + @as(u64, ms) * std.time.ns_per_ms else NetworkThread.Attendant.never;
    }

    /// The network thread has it no more: its connection ends, and its reference
    /// goes.
    fn gone(context: *anyopaque) void {
        const self = of(context);
        self.leaveGate();
        if (self.socket) |socket| platform.releaseWebSocket(socket);
        self.socket = null;
        self.allocator.free(self.buffer);
        self.buffer = &.{};
        self.unref();
    }

    fn leaveGate(self: *RelayedSocket) void {
        if (!self.has_gate) return;
        self.has_gate = false;
        self.relay.context.releaseConnecting(self);
    }

    /// Whether anything moved. An error: the connection has ended.
    fn step(self: *RelayedSocket) platform.WebSocketError!bool {
        const socket = self.socket orelse {
            if (self.gate) |key| if (!self.has_gate) {
                if (!(self.relay.context.tryAcquireConnecting(key, self) catch return error.OutOfMemory)) return false;
                self.has_gate = true;
            };
            try self.connect();
            return true;
        };
        if (!self.is_open) return self.shake(socket);
        var moved = try self.sendAll(socket);
        while (try self.receive(socket)) moved = true;
        return moved;
    }

    fn connect(self: *RelayedSocket) platform.WebSocketError!void {
        const context = self.relay.context;
        const arena = self.request.allocator();
        const cookie = if (self.asked.cookies) |*facts| cookie: {
            const jar = self.relay.jar orelse break :cookie null;
            // A DevTools client's own goes in the place of the jar's.
            for (self.asked.headers) |header| if (std.ascii.eqlIgnoreCase(header.name, "Cookie")) break :cookie null;
            break :cookie cookies.socketHeaderOf(arena, jar, facts, self.asked.url) catch return error.OutOfMemory;
        } else null;
        const headers = try arena.alloc(platform.Header, self.asked.headers.len + @intFromBool(cookie != null));
        for (self.asked.headers, headers[0..self.asked.headers.len]) |header, *to| to.* = .{ .name = .from(header.name), .value = .from(header.value) };
        if (cookie) |value| headers[headers.len - 1] = .{ .name = .from("Cookie"), .value = .from(value) };
        const route = context.routeFor(self.asked.url);
        const password = if (NetworkContext.proxyName(route.proxy, self.asked.url)) |name| try context.proxyPassword(arena, name) else null;
        const username: ?[]const u8 = if (password) |kept| kept.username else if (route.proxy) |proxy| proxy.username else null;
        const secret: ?[]const u8 = if (password) |kept| kept.password else if (route.proxy) |proxy| proxy.password else null;
        self.buffer = try self.allocator.alloc(u8, read_len);
        self.socket = try platform.openWebSocket(self.allocator, &.{
            .url = .from(self.asked.url),
            .keeps_text = self.asked.keeps_text,
            .connect_timeout_ms = backend.connect_cap_ms,
            .tls_handshake_timeout_ms = backend.tls_handshake_cap_ms,
            .headers = .from(headers),
            .network = .{
                .user_agent = .from(self.asked.user_agent),
                .verify_peer = route.cert_options.verify_peer,
                .verify_host = route.cert_options.verify_host,
                .ca_bundle_path = .from(route.cert_options.ca_bundle_path orelse ""),
                .has_ca_bundle = route.cert_options.ca_bundle_path != null,
                .trust_store = route.cert_options.trust,
                .connect_to = route.connect_to,
                .may_reach = &mayReach,
                .may_reach_context = self,
                .proxy_has_credentials = username != null and secret != null,
                .has_no_proxy = if (route.proxy) |proxy| proxy.no_proxy != null else false,
                .has_proxy = route.proxy != null,
                .proxy_url = .from(if (route.proxy) |proxy| proxy.url else ""),
                .proxy_username = .from(username orelse ""),
                .proxy_password = .from(secret orelse ""),
                .no_proxy = .from(if (route.proxy) |proxy| proxy.no_proxy orelse "" else ""),
            },
        });
    }

    /// "Local Network Access check" (3.1.1) of the connection's address.
    fn mayReach(context: ?*anyopaque, address: platform.Bytes, port: u16) callconv(.c) bool {
        const self: *RelayedSocket = of(context.?);
        const reach: address_space.Reach = .{ .local = self.asked.reach.local, .loopback = self.asked.reach.loopback, .named = self.asked.reach.named };
        return reach.has(address_space.of(address.slice(), port, self.relay.context.address_overrides));
    }

    fn shake(self: *RelayedSocket, socket: *platform.WebSocket) platform.WebSocketError!bool {
        const result = try platform.pollWebSocketHandshake(socket);
        const text = platform.webSocketHandshakeText(socket);
        if (self.asked.keeps_text and !self.request_said and text.request.len != 0) {
            self.request_said = true;
            self.relay.saySocket(.{ .request = .{ .id = self.id, .text = text.request.slice() } });
        }
        const answer = result orelse return false;
        self.leaveGate();
        const arena = self.request.allocator();
        var headers: std.ArrayList(messages.Request.Header) = try .initCapacity(arena, answer.head.headers.slice().len);
        for (answer.head.headers.slice()) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name.slice(), "Set-Cookie")) {
                headers.appendAssumeCapacity(.{ .name = header.name.slice(), .value = header.value.slice() });
                continue;
            }
            // (Of a handshake that failed too; and none is for the page's process.)
            if (self.asked.cookies) |*facts| if (self.relay.jar) |jar| cookies.storeSocketCookie(self.allocator, jar, facts, self.asked.url, header.value.slice()) catch |err| {
                log.warn("handshake Set-Cookie not stored: {s}", .{@errorName(err)});
            };
        }
        self.relay.saySocket(.{ .answer = .{
            .id = self.id,
            .status = answer.head.status,
            .version = answer.head.version,
            .headers = headers.items,
            .verified = answer.verified,
            .text = if (self.asked.keeps_text) text.response.slice() else "",
            .outcome = text.outcome,
        } });
        // (Of one that failed the page has what there is to say, and lets it go.)
        if (!answer.verified) return error.NetworkError;
        self.is_open = true;
        return true;
    }

    fn sendAll(self: *RelayedSocket, socket: *platform.WebSocket) platform.WebSocketError!bool {
        var moved = false;
        while (true) {
            const first = first: {
                lock(&self.mutex);
                defer unlock(&self.mutex);
                if (self.outgoing.len == 0) break :first null;
                break :first self.outgoing.at(0);
            } orelse return moved;
            const count = platform.sendWebSocketFrame(socket, first.kind, .from(first.bytes[first.at..])) catch |err| switch (err) {
                error.WouldBlock => return moved,
                else => return err,
            };
            moved = true;
            lock(&self.mutex);
            defer unlock(&self.mutex);
            self.unsent -= count;
            if (first.at + count == first.bytes.len) {
                _ = self.outgoing.popFront();
                self.allocator.free(first.bytes);
            } else {
                // (Only this thread takes from the front.)
                var rest = self.outgoing.popFront().?;
                rest.at += count;
                self.outgoing.pushFrontAssumeCapacity(rest);
            }
            if (self.unsent <= window / 2) self.sayRoom();
        }
    }

    /// Whether a chunk came.
    fn receive(self: *RelayedSocket, socket: *platform.WebSocket) platform.WebSocketError!bool {
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.under_way >= window) return false;
        }
        const chunk = platform.receiveWebSocketFrame(socket, self.buffer) catch |err| switch (err) {
            error.WouldBlock => return false,
            else => return err,
        };
        const bytes = chunk.bytes.slice();
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            self.under_way += bytes.len + chunk_cost;
        }
        self.relay.saySocketSoon(.{ .chunk = .{ .id = self.id, .kind = chunk.kind, .bytes = bytes, .bytes_left = chunk.bytes_left, .more_fragments = chunk.more_fragments } });
        return true;
    }
};

/// Why a socket that a page's process asks for is not opened, if it is not.
pub fn refusal(asked: *const messages.Socket.Open, given: *GivenHeaders) ?[]const u8 {
    const url = asked.url;
    if (!std.ascii.startsWithIgnoreCase(url, "ws://") and !std.ascii.startsWithIgnoreCase(url, "wss://")) return "a URL that is no WS(S) one";
    for (url) |byte| if (byte <= 0x20 or byte >= 0x7F) return "a URL with a character that none has";
    for ([_][]const u8{asked.user_agent}) |value| if (!isValue(value)) return "a user agent that has another line";
    for (asked.headers) |header| {
        if (!messages.isToken(header.name)) return "a header's name that is none";
        if (!isValue(header.value)) return "a header's value that has another line";
        for (own_headers) |name| if (std.ascii.eqlIgnoreCase(header.name, name)) return "a header that is the handshake's own";
        if (std.ascii.eqlIgnoreCase(header.name, "Host") and !given.has(header.name, header.value)) return "a host that no client gave";
    }
    return null;
}

/// RFC 6455 4.1: what the handshake says of itself.
const own_headers = [_][]const u8{ "Connection", "Upgrade", "Sec-WebSocket-Key", "Sec-WebSocket-Version", "Sec-WebSocket-Extensions", "Content-Length", "Transfer-Encoding" };

fn isValue(text: []const u8) bool {
    return std.mem.indexOfAny(u8, text, "\r\n\x00") == null;
}
