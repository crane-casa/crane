//! None of many requests is lost (GitHub #2073). What a turn looks at is in lists, and a request that belongs into one and is in none would stay open for ever: nothing else goes
//! through all of them. So: requests of every kind to servers that answer in no order and now and then not at all, over HTTP/1.1 and HTTP/2, in one process and with the page in one of its own. Some have a connection that was made
//! ahead for them, some a service worker that answers them or races the network, some a body that is still being written. Meanwhile some are cancelled, the clients of others go,
//! documents end and connections are cut. When the servers let go of all they hold, every request has ended.
//!
//! The seed is the run's (testing.random_seed): a failure prints it.

const std = @import("std");
const testing = std.testing;
const clock = @import("clock");
const give_up = @import("give_up");
const fetch = @import("fetch");
const network = fetch.network;
const kit = @import("kit_curl_share");
const http2 = @import("platform_options").http2;
const AsyncFetch = fetch.algorithms.AsyncFetch;
const AgentFetches = fetch.algorithms.AgentFetches;
const InternalRequest = fetch.internal.InternalRequest;
const Rig = @import("page_network_rig").Rig;
const h2 = @import("net2_h2_server.zig");
const random_server = @import("random_server.zig");
const RandomServer = random_server.RandomServer;
const RandomWorker = @import("random_worker.zig").RandomWorker;
const Writer = @import("random_worker.zig").Writer;

/// One request, and what its client has heard of it.
const Asked = struct {
    world: *World,
    fetch: ?*AsyncFetch = null,
    is_there: bool = true,
    is_streamed: bool = false,
    /// It wants to read its body, one piece now and one then.
    reads: ?fetch.algorithms.FetchResult = null,
    state: enum { open, answered, failed, gone, cancelled } = .open,
    kind: []const u8 = "",

    fn client(self: *Asked) AsyncFetch.Client {
        return .{ .context = self, .done = done, .alive = isAlive, .gone = gone, .finished = finished };
    }

    fn done(context: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        const self: *Asked = @ptrCast(@alignCast(context));
        self.world.expect(self.state == .open and self.is_there, "a client hears its answer once, while it is there");
        var result = outcome catch {
            self.state = .failed;
            return;
        };
        self.state = if (result.response.response_type == .@"error") .failed else .answered;
        if (self.is_streamed and self.state == .answered) self.reads = result else result.deinit();
    }

    fn isAlive(context: *anyopaque) bool {
        const self: *Asked = @ptrCast(@alignCast(context));
        return self.is_there;
    }

    fn gone(context: *anyopaque) void {
        const self: *Asked = @ptrCast(@alignCast(context));
        self.world.expect(self.fetch != null, "a client hears once that it has gone");
        self.fetch = null;
        self.state = .gone;
        self.dropBody();
    }

    /// The fetch is over: nothing is left of it.
    fn finished(context: *anyopaque) void {
        const self: *Asked = @ptrCast(@alignCast(context));
        self.fetch = null;
    }

    fn cancel(self: *Asked) void {
        const its = self.fetch orelse return;
        self.fetch = null;
        self.state = .cancelled;
        its.terminate();
        self.dropBody();
    }

    fn dropBody(self: *Asked) void {
        if (self.reads) |*result| result.deinit();
        self.reads = null;
    }

    fn read(self: *Asked) !void {
        const result = &(self.reads orelse return);
        const pipe = (result.response.body orelse return self.dropBody()).pipe orelse return self.dropBody();
        if (pipe.hasBytes()) testing.allocator.free(try pipe.take());
        if (pipe.state != .open and !pipe.hasBytes()) self.dropBody();
    }
};

/// What a Window is to `AgentFetches.terminateGroup`: its address.
const Window = struct { byte: u8 = 0 };

const World = struct {
    random: std.Random,
    fetches: AgentFetches,
    context: *network.NetworkContext,
    server: *RandomServer,
    secure: ?*h2.Server,
    /// All that is open in the end is cancelled while the servers still hold on to it. (None goes on without its page then.)
    closes: bool,
    owners: std.atomic.Value(u64) = .init(1),
    windows: [3]Window = @splat(.{}),
    asked: std.ArrayList(*Asked) = .empty,
    worker: RandomWorker,
    writers: std.ArrayList(*Writer) = .empty,
    broken: ?[]const u8 = null,

    fn expect(self: *World, is_so: bool, what: []const u8) void {
        if (!is_so and self.broken == null) self.broken = what;
    }

    /// Some at once to the server that speaks HTTP/2, which has no connection yet, or none any more: they
    /// race for the first one, or wait for it.
    fn askForSession(self: *World) !void {
        if (self.secure != null) for (0..self.random.uintLessThan(usize, 12)) |_| try self.askFrom(true);
    }

    fn makeReady(self: *World) !void {
        var buffer: [128]u8 = undefined;
        const of_the_secure_one = self.secure != null and self.random.boolean();
        const request = try InternalRequest.init(testing.allocator, if (of_the_secure_one) try self.secure.?.url(&buffer, "/") else try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}/", .{self.server.listener.port()}));
        defer request.deinit();
        request.network = self.context;
        request.network_partition_key = try testing.allocator.dupe(u8, "http://a.test");
        try fetch.algorithms.early_connection.start(testing.allocator, request, &self.fetches, if (self.random.uintLessThan(u8, 4) == 0) .lookup else .connection);
    }

    fn ask(self: *World) !void {
        return self.askFrom(self.random.uintLessThan(u8, 3) == 0);
    }

    fn askFrom(self: *World, of_the_secure_one: bool) !void {
        const random = self.random;
        var buffer: [128]u8 = undefined;
        const one = try testing.allocator.create(Asked);
        errdefer testing.allocator.destroy(one);
        one.* = .{ .world = self };
        const url = url: {
            if (self.secure) |server| if (of_the_secure_one) {
                one.kind = "http/2";
                break :url try server.url(&buffer, "/any");
            };
            const how = random.enumValue(random_server.How);
            one.kind = @tagName(how);
            // What may be stored has one of a few addresses, so that some wait for the answer of another.
            if (how == .stored) {
                const which = random.uintLessThan(u32, 24);
                break :url try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}/stored/{d}/{d}", .{ self.server.listener.port(), which * 200, which * 700 });
            }
            const late = if (random.boolean()) 0 else random.uintLessThan(u32, 4000);
            const bytes: usize = switch (random.uintLessThan(u8, 16)) {
                0, 1 => 0,
                2 => random.uintLessThan(usize, 1_000_000),
                // More than the network thread keeps for a page that does not come to take it.
                3 => 3 * network.scheduler.max_buffered + random.uintLessThan(usize, 3_000_000),
                else => random.uintLessThan(usize, 3000),
            };
            break :url try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}/{s}/{d}/{d}", .{ self.server.listener.port(), @tagName(how), late, bytes });
        };
        const request = try InternalRequest.init(testing.allocator, url);
        request.network = self.context;
        request.network_partition_key = try testing.allocator.dupe(u8, "http://a.test");
        request.priority = random.enumValue(@TypeOf(request.priority));
        request.keepalive = !self.closes and random.uintLessThan(u8, 8) == 0;
        const its_origin = url[0..std.mem.indexOfScalarPos(u8, url, "https://".len, '/').?];
        if (random.uintLessThan(u8, 5) == 0) {
            request.service_worker = self.worker.route();
            request.mode = .same_origin;
            try request.setOrigin(its_origin);
        }
        if (!of_the_secure_one and random.uintLessThan(u8, 8) == 0) {
            const writer = try testing.allocator.create(Writer);
            errdefer testing.allocator.destroy(writer);
            try self.writers.append(testing.allocator, writer);
            try request.setMethod("POST");
            request.body = .{ .body = try writer.begin() };
        }
        request.traversable_for_user_prompts = .{ .traversable = .{ .tab = 1, .window = @ptrCast(&self.windows[random.uintLessThan(usize, self.windows.len)]) } };
        one.is_streamed = random.boolean();
        try self.asked.append(testing.allocator, one);
        one.fetch = if (one.is_streamed)
            try AsyncFetch.startStreaming(testing.allocator, request, .{}, &self.fetches, one.client())
        else
            try AsyncFetch.start(testing.allocator, request, .{}, &self.fetches, one.client());
    }

    fn anyOpen(self: *World) ?*Asked {
        if (self.asked.items.len == 0) return null;
        const one = self.asked.items[self.random.uintLessThan(usize, self.asked.items.len)];
        return if (one.fetch != null) one else null;
    }

    /// Something of what a page does.
    fn act(self: *World) !void {
        const random = self.random;
        switch (random.uintLessThan(u8, 40)) {
            // A script cancels it.
            0...2 => if (self.anyOpen()) |one| one.cancel(),
            // Its element lets it go.
            3...5 => if (self.anyOpen()) |one| {
                one.is_there = false;
                one.fetch.?.ownerEnded();
            },
            // A realm ends, with whatever of it was open.
            6 => {
                for (0..random.uintLessThan(usize, 12)) |_| if (self.anyOpen()) |one| {
                    one.is_there = false;
                };
                _ = self.owners.fetchAdd(1, .monotonic);
            },
            // A document navigates away.
            7 => _ = self.fetches.terminateGroup(&self.windows[random.uintLessThan(usize, self.windows.len)]),
            // The server goes away for a moment.
            8 => if (self.secure) |server| if (random.boolean()) {
                server.cutConnections();
                clock.sleep(random.uintLessThan(u64, 10) * std.time.ns_per_ms);
                try self.askForSession();
            },
            9 => if (self.secure) |server| if (random.boolean()) server.hold() else server.release(),
            10...19 => for (0..random.uintLessThan(usize, 20)) |_| try self.ask(),
            // A link names a server that the page will need: its connection is made ahead of any request, or its address found.
            21, 22 => try self.makeReady(),
            // A script runs, and nobody looks.
            20 => clock.sleep(random.uintLessThan(u64, 20) * std.time.ns_per_ms),
            else => for (self.asked.items) |one| if (random.uintLessThan(u8, 4) == 0) try one.read(),
        }
    }

    fn turn(self: *World, all: bool) !void {
        try self.worker.act(all);
        for (self.writers.items) |writer| if (all or self.random.uintLessThan(u8, 6) == 0) writer.goOn(self.random, all);
        if (!self.fetches.pump() and self.random.boolean()) clock.sleep(self.random.uintLessThan(u64, 300) * std.time.ns_per_us);
    }

    fn deinit(self: *World) void {
        for (self.asked.items) |one| {
            one.cancel();
            one.dropBody();
            testing.allocator.destroy(one);
        }
        self.asked.deinit(testing.allocator);
        self.fetches.deinit();
        self.worker.deinit();
        for (self.writers.items) |writer| {
            writer.goOn(self.random, true);
            testing.allocator.destroy(writer);
        }
        self.writers.deinit(testing.allocator);
    }
};

const Form = enum { one_process, page_process, page_process_goes };

fn run(comptime form: Form, seed: u64) !void {
    if (comptime form != .one_process and !@import("ipc").built_in) return error.SkipZigTest;
    var prng: std.Random.DefaultPrng = .init(seed);
    try network.globalInit();
    defer network.globalCleanup();
    var server: RandomServer = undefined;
    try server.start();
    defer server.stop();
    const secure: ?*h2.Server = if (http2 and kit.trust.enabled) try .start(testing.allocator, .{ .at_random = prng.random().int(u64), .max_streams = 1 + prng.random().uintLessThan(u32, 40), .body = "some" }) else null;
    defer if (secure) |its| its.deinit();
    var context: network.NetworkContext = .init(testing.allocator);
    defer context.deinit();
    const options: network.NetworkContext.Options = .{ .ca_bundle_path = h2.root_pem };
    var rig: Rig = undefined;
    if (form == .one_process) try context.configure(options) else try rig.init(options);
    defer if (form != .one_process) rig.deinit();

    var world: World = .{
        .random = prng.random(),
        .fetches = .init(testing.allocator),
        .context = if (form == .one_process) &context else &rig.page,
        .server = &server,
        .secure = secure,
        .closes = form != .page_process_goes and prng.random().boolean(),
        .worker = .{ .random = prng.random() },
    };
    world.fetches.owners = &world.owners;
    defer world.deinit();
    try world.askForSession();
    // counted wait: so many things a page does, and none of them waits for anything.
    for (0..150) |i| {
        try world.act();
        try world.turn(false);
        if (form == .page_process_goes and i == 110) rig.endPage();
        if (world.broken) |what| return wrong(form, seed, what);
    }
    const deadline = give_up.Deadline.default();
    const slots = if (form == .one_process) &context else &rig.browser;
    if (world.closes) {
        for (world.asked.items) |one| one.cancel();
        while (slots.connectionSlotsInUse() != 0) {
            deadline.check("every connection to be given back") catch |err| {
                wrong(form, seed, "a cancelled request goes on") catch {};
                return err;
            };
            clock.sleep(std.time.ns_per_ms);
        }
    }
    // From here on nobody holds anything back.
    server.letGo();
    if (secure) |its| its.release();
    while (world.fetches.inFlight() != 0) {
        deadline.check("every request to end") catch |err| {
            for (world.asked.items) |one| if (one.fetch != null) std.debug.print("  still open: {s}, {s}, streamed {}, there {}, its body waits to be read {}\n", .{ one.kind, @tagName(one.state), one.is_streamed, one.is_there, one.reads != null });
            std.debug.print("  {d} open, {d} at the server\n", .{ world.fetches.inFlight(), server.holding.load(.acquire) });
            wrong(form, seed, "a request was lost") catch {};
            return err;
        };
        for (world.asked.items) |one| try one.read();
        try world.turn(true);
        if (world.broken) |what| return wrong(form, seed, what);
    }
    for (world.asked.items) |one| if (one.state == .open) return wrong(form, seed, "a client never heard");
    while (slots.connectionSlotsInUse() != 0 or (form == .page_process and rig.relay.inFlight() != 0)) {
        try deadline.check("the network thread to have none left");
        clock.sleep(std.time.ns_per_ms);
    }
}

fn wrong(form: Form, seed: u64, what: []const u8) !void {
    std.debug.print("{s} ({s}, seed 0x{x})\n", .{ what, @tagName(form), seed });
    return error.NotAsItShouldBe;
}

test "every request ends, whatever happens to the others, in one process" {
    for (0..3) |i| try run(.one_process, testing.random_seed +% i);
}

test "every request ends, whatever happens to the others, with the page in a process of its own" {
    for (0..3) |i| try run(.page_process, testing.random_seed +% i);
}

test "every request ends as the page's process goes" {
    for (0..2) |i| try run(.page_process_goes, testing.random_seed +% i);
}
