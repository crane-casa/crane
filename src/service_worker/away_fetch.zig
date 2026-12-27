//! A fetch of one process that a service worker in another one answers (GitHub #691; away.zig): Handle Fetch's request, the fetch event's answer, and the
//! bodies of the two.
//!
//!   the asker (a page)           the browser                       the home of the worker
//!   fetch, with the request      matches it, starts the worker
//!     (`Route.handle`)           fetch ...........................  the fetch event
//!                                fetch_answer <...................  respondWith(), or nothing
//!   the answer, as in one
//!     process (`Call.answer`)
//!   body, taken, cancel          passes them on, both ways
//!
//! Both ends have what they have in one process: the fetching side a `Call` that is answered, the worker's side one that it answers; a body is a
//! `BodyRelay` at either end, whose other half is here. Each of the two processes says the bytes as they are written, and no more than `window` of them
//! past what the reader has taken, so what waits is where it is made, and the browser's process has none of it. It reads the request's address and what
//! kind of request it is, and nothing of an answer.
//!
//! A page whose client no service worker with a listener for fetch events controls says nothing at all; a navigation costs one turn, and none while the
//! browser context has no registration.
//!
//! In WebKit such a fetch goes through the networking process (Source/WebKit/NetworkProcess/ServiceWorker/ServiceWorkerFetchTask.cpp), in Firefox through
//! the parent (dom/serviceworkers/ServiceWorkerManager.cpp DispatchFetchEvent, dom/fetch/FetchParent.cpp); Chrome's renderer has a pipe to the
//! worker's for its subresources, and only a navigation's goes by the browser (third_party/blink/renderer/platform/loader/fetch/url_loader/
//! service_worker_subresource_loader.cc, controller_service_worker.mojom). A pipe between the two would save the browser's turn here too; what it says
//! would be the same.

const std = @import("std");
const Allocator = std.mem.Allocator;
const fetch = @import("fetch");
const InternalRequest = fetch.internal.InternalRequest;
const InternalResponse = fetch.internal.InternalResponse;
const service_worker_fetch = fetch.internal.service_worker_fetch;
const BodyRelay = service_worker_fetch.BodyRelay;

/// How many bytes of a body are under way at most, and how many one message has.
pub const window: usize = fetch.network.scheduler.max_buffered;
pub const piece: usize = 256 * 1024;

const Header = struct { name: []const u8, value: []const u8 };

fn wireHeaders(arena: Allocator, list: *const fetch.internal.HeaderList) Allocator.Error![]const Header {
    const headers = try arena.alloc(Header, list.entries.items.len);
    for (headers, list.entries.items) |*out, header| out.* = .{ .name = header.name, .value = header.value };
    return headers;
}

fn ownHeaders(allocator: Allocator, headers: []const Header) Allocator.Error!fetch.internal.HeaderList {
    var list: fetch.internal.HeaderList = .init(allocator);
    errdefer list.deinit();
    try list.entries.ensureTotalCapacityPrecise(allocator, headers.len);
    for (headers) |header| list.entries.appendAssumeCapacity(fetch.internal.header_list.Header.init(allocator, header.name, header.value) catch return error.OutOfMemory);
    return list;
}

/// requestForServiceWorker (manager.zig copyRequestForWorker), as another process has it.
pub const WireRequest = struct {
    url: []const u8,
    method: []const u8,
    headers: []const Header,
    body: WireBody,
    has_client_headers: bool,
    mode: @FieldType(InternalRequest, "mode"),
    credentials_mode: @FieldType(InternalRequest, "credentials_mode"),
    cache_mode: @FieldType(InternalRequest, "cache_mode"),
    redirect_mode: @FieldType(InternalRequest, "redirect_mode"),
    destination: @FieldType(InternalRequest, "destination"),
    initiator: @FieldType(InternalRequest, "initiator"),
    keepalive: bool,
    priority: @FieldType(InternalRequest, "priority"),
    reload_navigation: bool,
    history_navigation: bool,
    referrer_policy: @FieldType(InternalRequest, "referrer_policy"),
    service_workers_mode: @FieldType(InternalRequest, "service_workers_mode"),
    target_address_space: @FieldType(InternalRequest, "target_address_space"),
    referrer: fetch.internal.request.Referrer,
    origin: ?[]const u8,
    redirect_tainted: bool,
    dropped_urls_site: @FieldType(InternalRequest, "dropped_urls_site"),
    user_activation: bool,
    integrity_metadata: []const u8,

    pub const WireBody = union(enum) {
        none,
        whole: []const u8,
        /// It has this length, and comes in pieces: the event has it whole.
        parts: u64,
        /// It comes in pieces, and the event has its stream.
        stream,
    };

    /// What crosses by its name.
    const plain = [_][]const u8{ "has_client_headers", "mode", "credentials_mode", "cache_mode", "redirect_mode", "destination", "initiator", "keepalive", "priority", "reload_navigation", "history_navigation", "referrer_policy", "service_workers_mode", "target_address_space", "redirect_tainted", "dropped_urls_site", "user_activation" };

    /// `copy`, which copyRequestForWorker has made. The arena's, and borrowed of it.
    pub fn of(arena: Allocator, copy: *const InternalRequest, body: WireBody) Allocator.Error!WireRequest {
        var wired: WireRequest = undefined;
        inline for (plain) |name| @field(wired, name) = @field(copy, name);
        wired.url = copy.currentUrl();
        wired.method = copy.method;
        wired.headers = try wireHeaders(arena, &copy.header_list);
        wired.body = body;
        wired.referrer = copy.referrer;
        wired.origin = switch (copy.origin) {
            .origin => |origin| origin,
            .client => null,
        };
        wired.integrity_metadata = copy.integrity_metadata;
        return wired;
    }

    /// The request, without its body. OWNED.
    pub fn make(self: *const WireRequest, allocator: Allocator) Allocator.Error!*InternalRequest {
        return self.made(allocator) catch error.OutOfMemory;
    }

    fn made(self: *const WireRequest, allocator: Allocator) !*InternalRequest {
        const request = try InternalRequest.init(allocator, self.url);
        errdefer request.deinit();
        inline for (plain) |name| @field(request, name) = @field(self, name);
        try request.setMethod(self.method);
        request.header_list.deinit();
        request.header_list = .init(allocator);
        request.header_list = try ownHeaders(allocator, self.headers);
        switch (self.referrer) {
            .url => |url| try request.setReferrerUrl(url),
            .no_referrer => request.setReferrer(.no_referrer),
            .client => request.setReferrer(.client),
        }
        if (self.origin) |origin| try request.setOrigin(origin);
        if (self.integrity_metadata.len != 0) try request.setIntegrityMetadata(self.integrity_metadata);
        return request;
    }

    /// `request`'s body is `bytes`, all of them: as copyRequestForWorker makes it.
    pub fn giveBody(request: *InternalRequest, bytes: []const u8) Allocator.Error!void {
        const body = try newBody(request);
        body.data.appendSlice(request.allocator, bytes) catch |err| {
            body.deinit();
            return err;
        };
        body.length = bytes.len;
        body.source = .{ .bytes = body.data.items };
        request.body = .{ .body = body };
    }

    /// `request`'s body is a stream, whose bytes come by `relay`: the reader's reference is taken.
    pub fn giveStream(request: *InternalRequest, relay: *BodyRelay) Allocator.Error!void {
        const body = try newBody(request);
        body.upload_relay = relay;
        request.body = .{ .body = body };
    }

    fn newBody(request: *InternalRequest) Allocator.Error!*fetch.internal.Body {
        const body = try request.allocator.create(fetch.internal.Body);
        body.* = fetch.internal.Body.init(request.allocator);
        return body;
    }
};

/// The potential response (fetch_event.zig potentialResponse), as another process has it: all but its body.
pub const WireResponse = struct {
    response_type: @FieldType(InternalResponse, "response_type"),
    status: u16,
    status_message: []const u8,
    headers: []const Header,
    urls: []const []const u8,
    exposed_header_names: []const []const u8,
    cache_state: @FieldType(InternalResponse, "cache_state"),
    cache_name: []const u8,
    range_requested: bool,
    request_includes_credentials: bool,
    timing_allow_passed: bool,
    encoded_size: u64,
    decoded_size: u64,
    content_encoding: []const u8,
    redirect_taint: @FieldType(InternalResponse, "redirect_taint"),
    aborted: bool,
    service_worker_timing_info: @FieldType(InternalResponse, "service_worker_timing_info"),
    service_worker_source: InternalResponse.ServiceWorkerSource,
    address_space: @FieldType(InternalResponse, "address_space"),

    const plain = [_][]const u8{ "response_type", "status", "cache_state", "range_requested", "request_includes_credentials", "timing_allow_passed", "redirect_taint", "aborted", "service_worker_timing_info", "service_worker_source", "address_space" };

    /// The arena's, and borrowed of `response`.
    pub fn of(arena: Allocator, response: *const InternalResponse) Allocator.Error!WireResponse {
        var wired: WireResponse = undefined;
        inline for (plain) |name| @field(wired, name) = @field(response, name);
        wired.status_message = response.status_message;
        wired.headers = try wireHeaders(arena, &response.header_list);
        wired.urls = response.url_list.items;
        wired.exposed_header_names = response.cors_exposed_header_name_list.items;
        wired.cache_name = response.cache_name;
        wired.encoded_size = response.body_info.encoded_size;
        wired.decoded_size = response.body_info.decoded_size;
        wired.content_encoding = response.body_info.content_encoding;
        return wired;
    }

    /// OWNED.
    pub fn make(self: *const WireResponse, allocator: Allocator) Allocator.Error!*InternalResponse {
        return self.made(allocator) catch error.OutOfMemory;
    }

    fn made(self: *const WireResponse, allocator: Allocator) !*InternalResponse {
        const response = try InternalResponse.init(allocator);
        errdefer response.deinit();
        inline for (plain) |name| @field(response, name) = @field(self, name);
        if (self.status_message.len != 0) try response.setStatusMessage(self.status_message);
        response.header_list.deinit();
        response.header_list = .init(allocator);
        response.header_list = try ownHeaders(allocator, self.headers);
        for (self.urls) |url| try response.addUrl(url);
        try response.cors_exposed_header_name_list.ensureTotalCapacity(allocator, self.exposed_header_names.len);
        for (self.exposed_header_names) |name| response.cors_exposed_header_name_list.appendAssumeCapacity(try allocator.dupe(u8, name));
        try response.setCacheName(self.cache_name);
        // (Nobody frees this one's: a coding's name is the program's own text.)
        response.body_info = .{ .encoded_size = self.encoded_size, .decoded_size = self.decoded_size, .content_encoding = codingNamed(self.content_encoding) };
        return response;
    }

    fn codingNamed(name: []const u8) []const u8 {
        for ([_][]const u8{ "gzip", "br", "deflate", "zstd", "dcb", "dcz", "compress" }) |known| if (std.ascii.eqlIgnoreCase(name, known)) return known;
        return "";
    }
};

/// How Handle Fetch ended (`Call.Answer`).
pub const WireAnswer = union(enum) {
    fallback,
    timing_info: fetch.internal.ServiceWorkerTimingInfo,
    network_error,
    response: struct { head: WireResponse, has_body: bool },
};

/// A body that goes to another process: what is written to `relay` in this one is said there. Any thread.
pub const Outgoing = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// The relay's, whose writer calls here, and that of whoever listed it.
    refs: std.atomic.Value(u32) = .init(2),
    /// The reader's reference, until `is_over`.
    relay: *BodyRelay,
    /// The relay's.
    bytes_allocator: Allocator,
    sayer: Sayer,
    mutex: std.Io.Mutex = .init,
    // -- Under `mutex` ---------------------------------------------------------
    /// What was taken out of the relay, and how much of that was said.
    rest: std.ArrayListUnmanaged(u8) = .empty,
    said: usize = 0,
    end: BodyRelay.End = .open,
    under_way: usize = 0,
    is_over: bool = false,

    pub const Sayer = struct {
        context: *anyopaque,
        number: u64,
        /// `bytes` are BORROWED.
        say: *const fn (context: *anyopaque, number: u64, bytes: []const u8, end: BodyRelay.End) void,
        /// Nothing of the body is said any more.
        over: *const fn (context: *anyopaque, number: u64) void,
    };

    /// `relay`'s reader's reference is taken where this succeeds. The caller lists it, and then has it begin.
    pub fn create(allocator: Allocator, relay: *BodyRelay, sayer: Sayer) Allocator.Error!*Outgoing {
        const self = try allocator.create(Outgoing);
        self.* = .{ .allocator = allocator, .relay = relay, .bytes_allocator = relay.allocator, .sayer = sayer };
        return self;
    }

    pub fn begin(self: *Outgoing) void {
        self.relay.readBy(.{ .context = self, .written = written, .drop = dropped });
    }

    pub fn retain(self: *Outgoing) *Outgoing {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *Outgoing) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        self.rest.deinit(self.bytes_allocator);
        self.allocator.destroy(self);
    }

    fn dropped(context: *anyopaque) void {
        const self: *Outgoing = @ptrCast(@alignCast(context));
        self.release();
    }

    fn lock(self: *Outgoing) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *Outgoing) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    /// (`BodyRelay.Reader`: the writer's thread.)
    fn written(context: *anyopaque) void {
        const self: *Outgoing = @ptrCast(@alignCast(context));
        self.goOn(0);
    }

    /// The other end has read `bytes` more.
    pub fn taken(self: *Outgoing, bytes: u64) void {
        self.goOn(bytes);
    }

    fn goOn(self: *Outgoing, taken_bytes: u64) void {
        const ends = ends: {
            self.lock();
            defer self.unlock();
            self.under_way -|= std.math.cast(usize, taken_bytes) orelse self.under_way;
            if (self.is_over) return;
            while (true) {
                if (self.said == self.rest.items.len) {
                    self.rest.deinit(self.bytes_allocator);
                    self.rest, self.end = self.relay.take();
                    self.said = 0;
                    if (self.rest.items.len == 0) {
                        if (self.end == .open) return;
                        self.sayer.say(self.sayer.context, self.sayer.number, "", self.end);
                        break;
                    }
                }
                if (self.under_way >= window) return;
                const part = self.rest.items[self.said..@min(self.said + piece, self.rest.items.len)];
                self.said += part.len;
                self.under_way += part.len;
                const is_last = self.said == self.rest.items.len and self.end != .open;
                self.sayer.say(self.sayer.context, self.sayer.number, part, if (is_last) self.end else .open);
                if (is_last) break;
            }
            self.is_over = true;
            break :ends self.sayer;
        };
        ends.over(ends.context, ends.number);
        // (With it `self` may go, where nobody has listed it any more.)
        self.relay.release();
    }

    /// Nobody reads it at the other end: its writer stops.
    pub fn cancel(self: *Outgoing) void {
        const first = first: {
            self.lock();
            defer self.unlock();
            defer self.is_over = true;
            break :first !self.is_over;
        };
        if (!first) return;
        self.relay.cancel();
        self.relay.release();
    }
};

/// A body that comes from another process, as its reader has it in this one: `relay`, whose writer is whoever hears the channel.
pub const Incoming = struct {
    allocator: Allocator,
    hearer: Hearer,

    pub const Hearer = struct {
        context: *anyopaque,
        number: u64,
        /// The reader has taken `bytes` more. Its thread.
        taken: *const fn (context: *anyopaque, number: u64, bytes: u64) void,
        /// And wants no more.
        cancelled: *const fn (context: *anyopaque, number: u64) void,
    };

    /// OWNED twice: the reader's reference and the writer's.
    pub fn createRelay(allocator: Allocator, hearer: Hearer) Allocator.Error!*BodyRelay {
        const self = try allocator.create(Incoming);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .hearer = hearer };
        const relay = try BodyRelay.create(allocator);
        relay.watchCancel(.{ .context = self, .run = cancelled, .drop = drop, .taken = taken });
        return relay;
    }

    fn taken(context: *anyopaque, bytes: usize) void {
        const self: *Incoming = @ptrCast(@alignCast(context));
        self.hearer.taken(self.hearer.context, self.hearer.number, bytes);
    }

    fn cancelled(context: *anyopaque) void {
        const self: *Incoming = @ptrCast(@alignCast(context));
        self.hearer.cancelled(self.hearer.context, self.hearer.number);
        self.allocator.destroy(self);
    }

    fn drop(context: *anyopaque) void {
        const self: *Incoming = @ptrCast(@alignCast(context));
        self.allocator.destroy(self);
    }
};

const testing = std.testing;

/// Keeps what an `Outgoing` says, and reads it when it is let.
const Heard = struct {
    text: std.ArrayListUnmanaged(u8) = .empty,
    pieces: usize = 0,
    end: BodyRelay.End = .open,
    overs: usize = 0,

    fn sayer(self: *Heard) Outgoing.Sayer {
        return .{ .context = self, .number = 7, .say = say, .over = over };
    }

    fn say(context: *anyopaque, number: u64, bytes: []const u8, end: BodyRelay.End) void {
        const self: *Heard = @ptrCast(@alignCast(context));
        testing.expectEqual(7, number) catch @panic("another number");
        self.text.appendSlice(testing.allocator, bytes) catch @panic("no memory");
        self.pieces += 1;
        self.end = end;
    }

    fn over(context: *anyopaque, _: u64) void {
        const self: *Heard = @ptrCast(@alignCast(context));
        self.overs += 1;
    }
};

test "a body is said in pieces, and no further ahead of its reader than the window" {
    var heard: Heard = .{};
    defer heard.text.deinit(testing.allocator);
    const relay = try BodyRelay.create(testing.allocator);
    const outgoing = try Outgoing.create(testing.allocator, relay, heard.sayer());
    const bytes = try testing.allocator.alloc(u8, window + piece + 5);
    defer testing.allocator.free(bytes);
    for (bytes, 0..) |*byte, i| byte.* = @truncate(i / 7);
    // Some is there before it begins.
    try testing.expect(relay.write(bytes[0..3]));
    outgoing.begin();
    try testing.expectEqual(3, heard.text.items.len);
    try testing.expect(relay.write(bytes[3..]));
    relay.close();
    const ahead = heard.text.items.len;
    try testing.expect(ahead >= window and ahead < window + piece);
    try testing.expectEqual(.open, heard.end);
    outgoing.taken(piece);
    try testing.expect(heard.text.items.len > ahead);
    outgoing.taken(window);
    try testing.expectEqual(.closed, heard.end);
    try testing.expectEqual(1, heard.overs);
    try testing.expect(std.mem.eql(u8, bytes, heard.text.items));
    // Late words change nothing.
    outgoing.taken(1);
    outgoing.cancel();
    outgoing.release();
    relay.release();
}

test "a body that nobody reads any more stops its writer; one that fails says so" {
    var heard: Heard = .{};
    defer heard.text.deinit(testing.allocator);
    for ([_]bool{ true, false }) |cancels| {
        const relay = try BodyRelay.create(testing.allocator);
        const outgoing = try Outgoing.create(testing.allocator, relay, heard.sayer());
        outgoing.begin();
        try testing.expect(relay.write("ab"));
        if (cancels) {
            outgoing.cancel();
            try testing.expect(!relay.write("c"));
        } else {
            relay.fail();
            try testing.expectEqual(.errored, heard.end);
        }
        outgoing.release();
        relay.release();
    }
    try testing.expectEqualStrings("abab", heard.text.items);
}

test "the reader of a body from another process says what it has taken, and when it wants no more" {
    const Hears = struct {
        bytes: u64 = 0,
        cancels: usize = 0,

        fn taken(context: *anyopaque, _: u64, bytes: u64) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.bytes += bytes;
        }

        fn cancelled(context: *anyopaque, _: u64) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.cancels += 1;
        }
    };
    for ([_]bool{ true, false }) |cancels| {
        var hears: Hears = .{};
        const relay = try Incoming.createRelay(testing.allocator, .{ .context = &hears, .number = 1, .taken = Hears.taken, .cancelled = Hears.cancelled });
        try testing.expect(relay.write("abc"));
        if (cancels) {
            relay.cancel();
            try testing.expectEqual(1, hears.cancels);
            try testing.expect(!relay.write("d"));
        } else {
            relay.close();
            const all = try relay.collect(testing.allocator, 10_000, null);
            defer testing.allocator.free(all);
            try testing.expectEqualStrings("abc", all);
            try testing.expectEqual(3, hears.bytes);
        }
        relay.release();
        relay.release();
    }
}

test "a request and a response cross whole" {
    const allocator = testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const request = try InternalRequest.init(allocator, "https://a.test/x");
    defer request.deinit();
    try request.setMethod("POST");
    try request.header_list.append("X-One", "1");
    try request.header_list.append("X-Two", "2");
    try request.setReferrerUrl("https://a.test/");
    try request.setOrigin("https://b.test");
    try request.setIntegrityMetadata("sha256-x");
    request.mode = .cors;
    request.destination = .script;
    request.redirect_tainted = true;
    request.user_activation = true;
    const wired: WireRequest = try .of(arena, request, .{ .whole = "body" });
    const made = try wired.make(allocator);
    defer made.deinit();
    try WireRequest.giveBody(made, wired.body.whole);
    try testing.expectEqualDeep(wired, try WireRequest.of(arena, made, .{ .whole = made.body.?.body.getBytes() }));

    const response = try InternalResponse.init(allocator);
    defer response.deinit();
    response.response_type = .cors;
    response.status = 203;
    try response.setStatusMessage("Fine");
    try response.header_list.append("Content-Type", "text/plain");
    try response.addUrl("https://a.test/x");
    try response.addUrl("https://a.test/y");
    try response.cors_exposed_header_name_list.append(allocator, try allocator.dupe(u8, "x"));
    try response.setCacheName("v1");
    response.body_info = .{ .encoded_size = 3, .decoded_size = 9, .content_encoding = "gzip" };
    response.service_worker_timing_info = .{ .start_time = 1.5, .fetch_event_dispatch_time = 2.5 };
    response.address_space = .loopback;
    const head: WireResponse = try .of(arena, response);
    try testing.checkAllAllocationFailures(allocator, struct {
        fn cross(own: Allocator, said: *const WireResponse, scratch: Allocator) !void {
            const back = try said.make(own);
            defer back.deinit();
            try testing.expectEqualDeep(said.*, try WireResponse.of(scratch, back));
        }
    }.cross, .{ &head, arena });
}
