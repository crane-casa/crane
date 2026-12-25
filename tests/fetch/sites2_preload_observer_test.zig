//! What the observer of a Browser's fetches hears of a request that a document's preload answers (Fetch, "fetch" step 11; GitHub
//! #1410): nothing, for no request is made. It hears the preload. A request whose preload went without an answer makes a request of
//! its own, and is heard.
const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const fetch_job = fetch.algorithms.fetch_job;
const FetchJob = fetch_job.FetchJob;
const InternalRequest = fetch.internal.InternalRequest;
const Entry = fetch.internal.document_resources.Entry;
const NetworkResponse = fetch.network.NetworkResponse;
const Observer = fetch.network.observer.Observer;

const allocator = testing.allocator;

/// A document that keeps the answer of one preload.
const Document = struct {
    entry: ?*Entry = null,

    fn consume(context: *anyopaque, _: *const InternalRequest, _: bool) ?*Entry {
        const self: *Document = @ptrCast(@alignCast(context));
        return (self.entry orelse return null).retain();
    }

    fn register(context: *anyopaque, _: *const InternalRequest) ?*Entry {
        const self: *Document = @ptrCast(@alignCast(context));
        if (self.entry != null) return null;
        self.entry = Entry.create(allocator, true) catch return null;
        return self.entry.?.retain();
    }

    fn request(self: *Document) !*InternalRequest {
        const r = try InternalRequest.init(allocator, "https://a.test/s.js");
        errdefer r.deinit();
        try r.setOrigin("https://a.test");
        r.mode = .no_cors;
        r.destination = .script;
        r.document_resources = .{ .context = self, .consume = consume, .register = register };
        return r;
    }

    fn deinit(self: *Document) void {
        if (self.entry) |entry| entry.release();
    }
};

/// What the observer hears, a letter each: Sent, Received, Finished, eXpired.
const Heard = struct {
    said: std.ArrayList(u8) = .empty,
    slot: ?Observer = null,

    fn listen(self: *Heard) void {
        self.slot = .{ .context = self, .will_send_request = sent, .response_received = received, .loading_finished = finished, .loading_failed = failed };
    }

    fn say(context: *anyopaque, letter: u8) void {
        const self: *Heard = @ptrCast(@alignCast(context));
        self.said.append(allocator, letter) catch {};
    }

    fn sent(context: *anyopaque, _: *const InternalRequest) u64 {
        say(context, 'S');
        return 1;
    }

    fn received(context: *anyopaque, _: *const InternalRequest, _: *const fetch.internal.InternalResponse) void {
        say(context, 'R');
    }

    fn finished(context: *anyopaque, _: *const InternalRequest, _: u64) void {
        say(context, 'F');
    }

    fn failed(context: *anyopaque, _: *const InternalRequest, _: []const u8, _: bool) void {
        say(context, 'X');
    }
};

fn answer() !NetworkResponse {
    return .{
        .allocator = allocator,
        .status = 200,
        .http_version = .http_1_1,
        .headers = try allocator.alloc(NetworkResponse.Header, 0),
        .body = try allocator.dupe(u8, "/* */"),
        .final_url = null,
        .total_time_ms = 0,
        .time_to_first_byte_ms = 0,
        .redirect_count = 0,
        .remote_ip = null,
        .remote_port = null,
    };
}

test "a request that a preload answers is not heard of, the preload is" {
    var document: Document = .{};
    defer document.deinit();
    var heard: Heard = .{};
    defer heard.said.deinit(allocator);
    heard.listen();
    const ahead = try document.request();
    defer ahead.deinit();
    const preload = try FetchJob.create(allocator, ahead, false, .{ .agent_observer = &heard.slot });
    defer preload.destroy();
    preload.keeps_whole_body = true;
    try testing.expect(try preload.start() == .network);
    // One that comes while the preload is on its way, and one that comes after it.
    const early = try document.request();
    defer early.deinit();
    const waiting = try FetchJob.create(allocator, early, false, .{ .agent_observer = &heard.slot });
    defer waiting.destroy();
    waiting.can_wait_for_document_resource = true;
    try testing.expect(try waiting.start() == .document_resource);
    try testing.expectEqualStrings("S", heard.said.items);

    try testing.expect(try preload.resumeNetwork(try answer()) == .done);
    var produced: fetch_job.FetchError!fetch_job.FetchResult = preload.takeResult();
    preload.keepForDocument(&produced);
    if (produced) |*r| r.deinit() else |_| {}
    try testing.expectEqualStrings("SRF", heard.said.items);

    try testing.expect(try waiting.resumeDocumentResource() == .done);
    var first = waiting.takeResult();
    defer first.deinit();
    try testing.expectEqual(@as(u16, 200), first.response.status);
    const late = try document.request();
    defer late.deinit();
    const after = try FetchJob.create(allocator, late, false, .{ .agent_observer = &heard.slot });
    defer after.destroy();
    after.can_wait_for_document_resource = true;
    var step = try after.start();
    if (step == .document_resource) step = try after.resumeDocumentResource();
    try testing.expect(step == .done);
    var second = after.takeResult();
    defer second.deinit();
    try testing.expectEqual(@as(u16, 200), second.response.status);
    try testing.expectEqualStrings("SRF", heard.said.items);
}

test "a request whose preload went without an answer is heard of as it makes its own" {
    var document: Document = .{};
    defer document.deinit();
    var heard: Heard = .{};
    defer heard.said.deinit(allocator);
    heard.listen();
    const ahead = try document.request();
    defer ahead.deinit();
    const preload = try FetchJob.create(allocator, ahead, false, .{ .agent_observer = &heard.slot });
    preload.keeps_whole_body = true;
    try testing.expect(try preload.start() == .network);
    const own = try document.request();
    defer own.deinit();
    const job = try FetchJob.create(allocator, own, false, .{ .agent_observer = &heard.slot });
    defer job.destroy();
    job.can_wait_for_document_resource = true;
    try testing.expect(try job.start() == .document_resource);
    // The element that preloaded it goes.
    preload.destroy();
    try testing.expectEqualStrings("SX", heard.said.items);
    try testing.expect(try job.resumeDocumentResource() == .network);
    try testing.expectEqualStrings("SXS", heard.said.items);
    try testing.expect(try job.resumeNetwork(try answer()) == .done);
    var result = job.takeResult();
    defer result.deinit();
    try testing.expectEqualStrings("SXSRF", heard.said.items);
}
