//! The HTTP cache, for the requests of a page's process (GitHub #691): the browser's
//! process has it, with the network and the cookies (relay.zig). HTTP-network-or-cache
//! fetch steps 24-26 and 11.3-11.5 run here so, by the same code as in one process
//! (cache/transaction.zig): a `Transaction` reads what the page says of its request
//! (`NetworkRequest.CacheAsk`) and the headers that go on the wire - the cookies among
//! them, which the page's process does not have and a response may vary by.
//!
//! What becomes of a request:
//! - a stored response answers it, and the network never hears of it (`Answer`);
//! - it goes to the network, with the stored response's validators if there are any, and
//!   what comes back is stored as it goes by (`Cached`), or says that the stored one
//!   is still good, which is then the answer;
//! - it waits for a response of its key that is on its way (`Waiting`).
//! A response that HTTP fetch may yet block - opaque-response blocking, whose last step
//! needs the page's JavaScript engine - is stored once the page's process has said that
//! it may be (`Cached.decide`). It can say so of nothing but what the network gave.
//!
//! Chrome: net::HttpCache in the network service's process, below every URLLoader
//! (services/network/url_loader.cc, net/http/http_cache.cc). Firefox: the parent
//! process's cache, which HttpChannelParent's nsHttpChannel asks (netwerk/protocol/http/
//! HttpChannelParent.cpp, nsHttpChannel.cpp OpenCacheEntry). WebKit: the networking
//! process's (Source/WebKit/NetworkProcess/cache/NetworkCache.cpp, asked by
//! NetworkResourceLoader).

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const backend = @import("backend.zig");
const cache_transaction = @import("../cache/transaction.zig");
const http_cache = @import("../cache/http_cache.zig");
const stored_response = @import("../cache/stored_response.zig");
const WalkedList = @import("../internal/walked_list.zig").WalkedList;
const Transaction = cache_transaction.Transaction;
const HttpCache = http_cache.HttpCache;
pub const InFlight = http_cache.InFlight;
const StoredResponse = stored_response.StoredResponse;
const NetworkRequest = backend.NetworkRequest;
const NetworkResponse = backend.NetworkResponse;

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

/// One request that went past the cache to the network, and what of its response is
/// stored. The network thread tells it what comes, the reading thread what HTTP fetch has
/// decided. Counted: its transfer has it, and the relay while the page has yet to decide.
pub const Cached = struct {
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    mutex: std.Io.Mutex = .init,
    /// The key, and the headers as they were sent.
    arena: std.heap.ArenaAllocator,
    sent: []const NetworkRequest.Header,
    /// The page's process says whether the response may be stored.
    hold: bool,
    /// Under `mutex`, as the rest.
    transaction: Transaction,
    /// Who is to hear the body, until its end.
    writer: ?*cache_transaction.Writer = null,

    /// What the cache says of a request.
    pub const Begun = union(enum) {
        /// Nothing: it has no part in it.
        bypass,
        /// This is the response. A reference, OWNED.
        stored: *StoredResponse,
        /// It may ask no server, and nothing is stored.
        refused,
        /// The network is asked, with these.
        network: struct { cached: *Cached, if_none_match: ?[]const u8, if_modified_since: ?[]const u8 },
        /// Another request is to bring it. A reference, OWNED.
        wait: *InFlight,
    };

    /// Ask `cache` for `request`, whose headers are as they would go on the wire.
    pub fn begin(allocator: Allocator, cache: *HttpCache, request: *const NetworkRequest, ask: *const NetworkRequest.CacheAsk, may_wait: bool) Allocator.Error!Begun {
        const found = Transaction.find(&.{
            .cache = cache,
            .partition = ask.partition,
            .url = request.url,
            .credentialed = ask.credentialed,
            .method = request.method,
            .mode = ask.mode,
            // (No request's address: a retry of the page's is another request here.)
            .owner = 0,
        }, .{ .added = request.headers }, cache_transaction.clockNow(), .{ .may_wait = may_wait });
        switch (found) {
            .bypass => return .bypass,
            .stored => |stored| return .{ .stored = stored },
            .network_error => return .refused,
            .wait => |record| return .{ .wait = record },
            .network => |its| {
                var transaction = its.transaction;
                errdefer transaction.deinit();
                const self = try allocator.create(Cached);
                self.* = .{ .allocator = allocator, .arena = .init(allocator), .sent = &.{}, .hold = ask.hold, .transaction = undefined };
                errdefer {
                    self.arena.deinit();
                    allocator.destroy(self);
                }
                const arena = self.arena.allocator();
                transaction.partition = try arena.dupe(u8, transaction.partition);
                transaction.url = try arena.dupe(u8, transaction.url);
                transaction.owner = @intFromPtr(self);
                self.transaction = transaction;
                return .{ .network = .{ .cached = self, .if_none_match = its.if_none_match, .if_modified_since = its.if_modified_since } };
            },
        }
    }

    pub fn ref(self: *Cached) *Cached {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    /// The last one ends it: what is not stored by then never is.
    pub fn unref(self: *Cached) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        if (self.writer) |writer| cache_transaction.Writer.end(writer, false);
        self.transaction.deinit();
        self.arena.deinit();
        self.allocator.destroy(self);
    }

    /// The headers that the request goes out with: what is stored may vary by them.
    pub fn goesWith(self: *Cached, headers: []const NetworkRequest.Header) Allocator.Error!void {
        const arena = self.arena.allocator();
        const sent = try arena.alloc(NetworkRequest.Header, headers.len);
        for (headers, sent) |header, *to| to.* = .{ .name = try arena.dupe(u8, header.name), .value = try arena.dupe(u8, header.value) };
        self.sent = sent;
    }

    /// The request goes out: from here on another one of its key waits for what it brings.
    pub fn goes(self: *Cached) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.transaction.requestSent();
    }

    /// The network's answer: the response's head, with `headers` for its own. The stored
    /// response that is still good, if that is what it says: a reference, OWNED.
    pub fn answered(self: *Cached, response: *const NetworkResponse, headers: []const NetworkResponse.Header) Allocator.Error!?*StoredResponse {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const its = try self.arena.allocator().alloc(stored_response.Header, headers.len);
        for (headers, its) |header, *to| to.* = .{ .name = header.name, .value = header.value };
        switch (try self.transaction.answered(.{ .added = self.sent }, &.{
            .failed = response.status == 0,
            .status = response.status,
            .status_message = response.status_message,
            .address_space = response.address_space,
            .headers = its,
            .body = .arriving,
        }, cache_transaction.clockNow(), .{ .hold = self.hold })) {
            .forward => return null,
            .arriving => |writer| {
                self.writer = writer;
                return null;
            },
            .validated => |stored| return stored,
        }
    }

    /// Whether its store waits for `decide`.
    pub fn waitsForPage(self: *Cached) bool {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.transaction.isHolding();
    }

    /// The next piece of the body.
    pub fn data(self: *Cached, bytes: []const u8) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.writer) |writer| cache_transaction.Writer.data(writer, bytes);
    }

    /// The body has ended, or failed. What is stored of it is, before this returns.
    pub fn ended(self: *Cached, is_whole: bool) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const writer = self.writer orelse return;
        self.writer = null;
        cache_transaction.Writer.end(writer, is_whole);
    }

    /// HTTP fetch has let the response through (`keep`), or not. Whether another request
    /// waited for that.
    pub fn decide(self: *Cached, keep: bool) bool {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const record = self.transaction.in_flight orelse if (self.transaction.held_writer) |writer| writer.in_flight else null;
        const is_awaited = if (record) |its| its.waited.load(.acquire) else false;
        if (keep) self.transaction.commit() else self.transaction.deinit();
        return is_awaited;
    }
};

/// A request that waits for the response that another one of its key is to bring
/// (RFC 9111 4's collapsed requests; http_cache.zig `InFlight`).
pub const Waiting = struct {
    /// It, whole, and this.
    arena: std.heap.ArenaAllocator,
    request: NetworkRequest,
    /// OWNED: a reference.
    record: *InFlight,
    /// The network thread asks the cache again with it: this is that thread's then.
    begins: bool = false,
    /// It waits no more: the network is asked.
    has_given_up: bool = false,
    /// When it began to wait, and when that response last had news (`progress`): the
    /// monotonic clock, ns.
    since: u64,
    news_at: u64,
    progress: u32 = 0,
    /// Its request, and its place among those that wait (`NetworkRelay.waiting`), unless it
    /// `begins`.
    id: u64 = 0,
    node: WalkedList.Node = .{},

    /// Who brings that response may be in this process itself, on another thread, which
    /// wakes nobody here: it is looked at so often.
    const look_ns: u64 = 50 * std.time.ns_per_ms;

    /// `request` is `arena`'s, which goes with this.
    pub fn create(arena: std.heap.ArenaAllocator, request: *const NetworkRequest, record: *InFlight, now: u64) Allocator.Error!*Waiting {
        var its = arena;
        const self = try its.allocator().create(Waiting);
        self.* = .{ .arena = its, .request = request.*, .record = record, .since = now, .news_at = now };
        return self;
    }

    pub fn destroy(self: *Waiting) void {
        self.record.release();
        var arena = self.arena;
        arena.deinit();
    }

    /// It waits for `record` instead (whose reference passes in).
    pub fn waitFor(self: *Waiting, record: *InFlight, now: u64) void {
        self.record.release();
        self.record = record;
        self.progress = 0;
        self.news_at = now;
    }

    /// Null: the cache is to be asked again now. Else when to look next: FetchJob.
    /// httpCacheReady's bounds.
    pub fn lookAgainAt(self: *Waiting, now: u64) ?u64 {
        const record = self.record;
        if (record.isSettled()) return null;
        const until = self.since + @as(u64, record.wait_ms) * std.time.ns_per_ms;
        if (now >= until) return self.giveUp();
        if (!record.hasHead()) return @min(until, now + look_ns);
        const progress = record.progressCount();
        if (progress != self.progress) {
            self.progress = progress;
            self.news_at = now;
        }
        const stalls = self.news_at + @as(u64, record.stall_ms) * std.time.ns_per_ms;
        if (now >= stalls) return self.giveUp();
        return @min(until, stalls, now + look_ns);
    }

    fn giveUp(self: *Waiting) ?u64 {
        self.has_given_up = true;
        return null;
    }
};

/// A stored response whose body is on its way to the page's process, which takes it as it
/// reads.
pub const Answer = struct {
    /// OWNED: a reference.
    stored: *StoredResponse,
    at: usize = 0,
    under_way: usize = 0,

    pub fn destroy(self: *Answer, allocator: Allocator) void {
        self.stored.release();
        allocator.destroy(self);
    }

    pub fn body(self: *const Answer) []const u8 {
        return self.stored.body.bytes;
    }
};
