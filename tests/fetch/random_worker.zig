//! A service worker for random_requests_test.zig, on the test's own thread: it answers what it is asked for in no order, late, whole or in pieces, or not at all until it has to, and
//! reads the body of a request or lets go of it. And whoever writes those bodies.

const std = @import("std");
const testing = std.testing;
const fetch = @import("fetch");
const swf = fetch.internal.service_worker_fetch;
const InternalRequest = fetch.internal.InternalRequest;
const InternalResponse = fetch.internal.InternalResponse;
const PipeSource = fetch.internal.body_pipe.PipeSource;

pub const RandomWorker = struct {
    random: std.Random,
    events: std.ArrayList(Event) = .empty,

    /// One fetch event: what the worker still has of it.
    const Event = struct {
        url: []const u8,
        /// Until it has answered.
        call: ?*swf.Call,
        /// Its response's body, until that is written.
        body: ?*swf.BodyRelay = null,
        /// The request's, until it lets go of it.
        upload: ?*swf.BodyRelay = null,

        fn isOver(self: *const Event) bool {
            return self.call == null and self.body == null and self.upload == null;
        }

        fn end(self: *Event) void {
            if (self.call) |call| {
                call.answer(.fallback);
                call.release();
            }
            if (self.body) |body| {
                body.fail();
                body.release();
            }
            self.letGoOfUpload();
            testing.allocator.free(self.url);
        }

        fn letGoOfUpload(self: *Event) void {
            const upload = self.upload orelse return;
            self.upload = null;
            upload.cancel();
            upload.release();
        }
    };

    pub fn route(self: *RandomWorker) fetch.internal.ServiceWorkerRoute {
        return .{ .context = self, .client = 1, .handle = handle };
    }

    fn handle(context: *anyopaque, request: *const InternalRequest, _: u64) std.mem.Allocator.Error!swf.Route.Start {
        const self: *RandomWorker = @ptrCast(@alignCast(context));
        if (self.random.uintLessThan(u8, 8) == 0) return .network;
        try self.events.ensureUnusedCapacity(testing.allocator, 1);
        var event: Event = .{ .url = try testing.allocator.dupe(u8, request.currentUrl()), .call = null };
        errdefer testing.allocator.free(event.url);
        const call = try swf.Call.create(testing.allocator);
        event.call = call;
        if (request.body) |body| if (body == .body) if (body.body.pipe) |pipe| {
            const relay = try swf.BodyRelay.create(testing.allocator);
            call.upload = .{ .pipe = try pipe.tee(), .relay = relay };
            event.upload = relay;
        };
        self.events.appendAssumeCapacity(event);
        return if (self.random.uintLessThan(u8, 3) == 0) .{ .race = call } else .{ .call = call };
    }

    /// It does something about some of them, or (`all`) as much as it can about each.
    pub fn act(self: *RandomWorker, all: bool) !void {
        var i: usize = 0;
        while (i < self.events.items.len) {
            const event = &self.events.items[i];
            if (all or self.random.uintLessThan(u8, 6) == 0) try self.goOn(event, all);
            if (!event.isOver()) {
                i += 1;
                continue;
            }
            event.end();
            _ = self.events.swapRemove(i);
        }
    }

    fn goOn(self: *RandomWorker, event: *Event, all: bool) !void {
        const random = self.random;
        if (event.upload != null and (all or random.uintLessThan(u8, 3) == 0)) event.letGoOfUpload();
        if (event.call) |call| {
            event.call = null;
            defer call.release();
            switch (random.uintLessThan(u8, 8)) {
                0 => return call.answer(.fallback),
                1 => return call.answer(.network_error),
                else => {},
            }
            const response = try InternalResponse.init(testing.allocator);
            response.response_type = .basic;
            try response.addUrl(event.url);
            if (random.uintLessThan(u8, 5) != 0) event.body = try swf.BodyRelay.create(testing.allocator);
            return call.answer(.{ .response = .{ .response = response, .body = event.body } });
        }
        const body = event.body orelse return;
        const piece: [700]u8 = @splat('s');
        const is_read = body.write(piece[0..random.uintLessThan(usize, piece.len)]);
        if (is_read and !all and random.uintLessThan(u8, 3) != 0) return;
        if (random.uintLessThan(u8, 6) == 0) body.fail() else body.close();
        body.release();
        event.body = null;
    }

    pub fn deinit(self: *RandomWorker) void {
        for (self.events.items) |*event| event.end();
        self.events.deinit(testing.allocator);
    }
};

/// The body of a request, which arrives while the request is under way.
pub const Writer = struct {
    source: ?*PipeSource,

    /// The body, for a request; `writer` stands where it is until it is ended.
    pub fn begin(writer: *Writer) !*fetch.internal.Body {
        const source = try PipeSource.create(testing.allocator);
        source.producer = .{ .context = writer, .cancel = nobodyReads };
        writer.* = .{ .source = source };
        return fetch.internal.Body.fromPipe(testing.allocator, try source.branch());
    }

    fn nobodyReads(context: *anyopaque) void {
        const self: *Writer = @ptrCast(@alignCast(context));
        self.source = null;
    }

    pub fn goOn(self: *Writer, random: std.Random, all: bool) void {
        const source = self.source orelse return;
        if (!all and random.uintLessThan(u8, 3) != 0) return source.push("a piece of the request's body");
        self.source = null;
        if (random.uintLessThan(u8, 6) == 0) source.fail(.{ .kind = .network }) else source.finish();
    }
};
