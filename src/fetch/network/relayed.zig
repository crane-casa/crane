//! What the browser's process has of one transfer of a page's process beside what the network
//! does with it (relay.zig; GitHub #691): by what its answer's cookies are kept, the HTTP
//! cache's part in it, the passwords that it went out with, whether it is a CORS preflight,
//! and by which proxy it went. An Exchange of one process has none (`Exchange.relayed`).
//!
//! It is made with the request, goes to the Exchange that carries that, and on to the next
//! one when the request goes out again by another proxy. The network thread's from then on.

const std = @import("std");
const Allocator = std.mem.Allocator;
const backend = @import("backend.zig");
const cookies = @import("../algorithms/cookies.zig");
const relay_passwords = @import("relay_passwords.zig");
const Cached = @import("relay_cache.zig").Cached;
const Taker = @import("relay.zig").Taker;
const InternalRequest = @import("../internal/request.zig").InternalRequest;
const NetworkContext = @import("network_context.zig").NetworkContext;
const NetworkRequest = backend.NetworkRequest;
const Route = backend.Route;
const Exchange = @import("scheduler.zig").Exchange;
const WalkedList = @import("../internal/walked_list.zig").WalkedList;

/// What a request may have as its body that goes on when its page's process has gone:
/// Fetch's limit for all that one group keeps (HTTP-network-or-cache fetch 8.10.5).
const kept_body: usize = 64 * 1024;

pub const Relayed = struct {
    allocator: Allocator,
    /// What the rest points into.
    arena: std.heap.ArenaAllocator,
    url: []const u8 = "",
    cookies: ?cookies.Facts = null,
    /// A reference, OWNED.
    cached: ?*Cached = null,
    passwords: relay_passwords.Sent = .{},
    /// It is the CORS preflight of this request, as far as that needs one. OWNED.
    preflight: ?*InternalRequest = null,
    /// And of one that a page's process left behind (`FromPage.later`), which goes out once this has let it through: what that said of
    /// it. OWNED. Under the relay's `mutex`, and so is whether the answer was looked at for that.
    then: ?[]const u8 = null,
    is_judged: bool = false,
    route: Route = .{},
    /// The request, for another go: only where there may be one.
    again: ?NetworkRequest = null,
    watched: ?NetworkRequest.Watched,
    /// It goes on when the page's process has gone.
    keepalive: bool,
    /// The page's process has its head.
    has_head: bool = false,
    /// The page has a stored response for it, and hears nothing more of this.
    is_answered: bool = false,
    /// Under the exchange's `mutex`: what of the answer the page's process was sent, or is being sent.
    said: struct { head: bool = false, bytes: u64 = 0, end: bool = false } = .{},
    /// Under that lock too: who has the rest of the body in that process's place (`NetworkRelay.divert`).
    taker: ?Taker = null,
    /// When nobody waits for it any longer (the monotonic clock, ns). 0: somebody does.
    give_up_at_ns: std.atomic.Value(u64) = .init(0),
    /// The network thread's: whose it is, once that thread keeps the time
    /// (`NetworkThread.giving_up`).
    given_up_of: ?*Exchange = null,
    in_giving_up: WalkedList.Node = .{},

    pub fn create(allocator: Allocator, request: *const NetworkRequest) Allocator.Error!*Relayed {
        const self = try allocator.create(Relayed);
        self.* = .{
            .allocator = allocator,
            .arena = .init(allocator),
            .watched = request.watched,
            .keepalive = request.keepalive and (if (request.body) |body| body.len else 0) <= kept_body,
        };
        errdefer self.destroy();
        self.url = try self.arena.allocator().dupe(u8, request.url);
        if (request.cookies) |*facts| self.cookies = try facts.copy(self.arena.allocator());
        return self;
    }

    pub fn destroy(self: *Relayed) void {
        if (self.cached) |cached| cached.unref();
        if (self.preflight) |request| request.deinit();
        if (self.then) |bytes| self.allocator.free(bytes);
        if (self.taker) |taker| taker.release(taker.context);
        self.arena.deinit();
        self.allocator.destroy(self);
    }

    pub fn isThroughProxy(self: *const Relayed) bool {
        return if (self.route.proxy) |proxy| proxy.url.len != 0 else false;
    }

    /// `asked`, of a preflight to `url`, as the request that it is for: as much of that as
    /// CORS-preflight fetch reads (algorithms/http_fetch.zig corsPreflightNeeded,
    /// corsPreflightFetchFinish). OWNED.
    pub fn preflighted(allocator: Allocator, context: *NetworkContext, url: []const u8, asked: *const NetworkRequest.PreflightAsk) Allocator.Error!*InternalRequest {
        const request = try InternalRequest.init(allocator, url);
        errdefer request.deinit();
        try request.setMethod(asked.method);
        try request.setOrigin(asked.origin);
        for (asked.headers) |header| try request.header_list.append(header.name, header.value);
        request.credentials_mode = if (asked.includes_credentials) .include else .same_origin;
        request.use_cors_preflight = asked.is_always_needed;
        request.network = context;
        request.network_partition_key = try allocator.dupe(u8, asked.partition);
        request.preflight_clearings = context.preflight_cache.clearings.load(.acquire);
        return request;
    }
};
