//! The browser's end of shared workers whose pages have a process each (src/html/shared_workers_away.zig, worker_processes.zig; GitHub #691): one home for a site,
//! started when it is first asked for; what is said of a worker reaches whom it is for; a home that ends, however it does, leaves nobody waiting. The processes are this
//! test, which speaks their words over channels; what a home does with them is tests/devtools/page_process_test.zig's.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const give_up = @import("give_up");
const html = @import("html");
const ipc = @import("ipc");
const platform = @import("platform");
const runtime = @import("runtime");
const away = html.shared_workers_away;
const PortLink = dom.port_links.PortLink;
const WorkerProcesses = html.worker_processes.WorkerProcesses;

const allocator = testing.allocator;

/// Who starts processes: which homes it was asked to start and to end, in the order asked.
const Maker = struct {
    said: std.ArrayList(u8) = .empty,
    /// (`Process.say` waits for what is said here, but by way of a socket, which the thread checker does not see through.)
    mutex: std.Io.Mutex = .init,

    fn of(self: *Maker) WorkerProcesses.Maker {
        return .{ .context = self, .start = start, .end = end };
    }

    fn note(context: *anyopaque, sign: u8, home: u64) void {
        const self: *Maker = @ptrCast(@alignCast(context));
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        self.said.print(allocator, "{c}{d} ", .{ sign, home }) catch @panic("no memory");
    }

    /// It was asked `expected` by now.
    fn expect(self: *Maker, expected: []const u8) !void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        try testing.expectEqualStrings(expected, self.said.items);
    }

    fn start(context: *anyopaque, _: *WorkerProcesses, home: u64) void {
        note(context, '+', home);
    }

    fn end(context: *anyopaque, _: *WorkerProcesses, home: u64) void {
        note(context, '-', home);
    }
};

/// A process, with the browser's end for it: each end read on a thread of its own.
const Process = struct {
    browser: *ipc.Channel,
    process: *ipc.Channel,
    ports: *PortLink,
    relay: *away.SharedWorkerRelay,
    threads: [2]std.Thread,
    /// What it was told, in words.
    text: std.ArrayList(u8) = .empty,
    mutex: std.Io.Mutex = .init,

    fn init(self: *Process, processes: *WorkerProcesses) !void {
        const streams = try platform.newPageChannelPair();
        const browser: *ipc.Channel = try .create(allocator, streams[0], .browser);
        const ports: *PortLink = try .create(allocator, browser);
        self.* = .{ .browser = browser, .process = try .create(allocator, streams[1], .page), .ports = ports, .relay = try .create(allocator, processes, ports, browser), .threads = undefined };
        self.process.listen(.workers, .{ .context = self, .heard = heard });
        for (&self.threads, [_]*ipc.Channel{ self.browser, self.process }) |*thread, channel| thread.* = try .spawn(.{}, ipc.Channel.run, .{channel});
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *Process = @ptrCast(@alignCast(context));
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        const said = try ipc.wire.decode(message.bytes, arena.allocator(), away.ToProcess);
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        try switch (said) {
            .connect => |its| {
                try self.text.print(allocator, "{d} asks as {d} for {s}", .{ its.client, its.number, its.what.url });
                const outside = &its.what.outside;
                if (outside.time_zone != null or outside.locale != null or outside.is_off_line) try self.text.print(allocator, " with {s}, {s}, {s}", .{ outside.time_zone orelse "the machine's time zone", outside.locale orelse "its locale", if (outside.is_off_line) "no network" else "the network" });
                try self.text.appendSlice(allocator, ", ");
            },
            .owner => |its| self.text.print(allocator, "owner {d} of {d} is {t}, ", .{ its.owner, its.client, its.state }),
            .given => |its| self.text.print(allocator, "tab {d} of {?d} has {s}, ", .{ its.what.tab, its.frame_token, switch (its.what.what) {
                .region => |region| region.time_zone orelse "the machine's time zone",
                .off_line => |off_line| if (off_line) "no network" else "the network",
            } }),
            .client_gone => |client| self.text.print(allocator, "{d} has gone, ", .{client}),
            .outcome => |its| self.text.print(allocator, "{d} {t}, ", .{ its.number, its.outcome }),
            .violation, .evict => self.text.appendSlice(allocator, "something else, "),
        };
    }

    /// What it was told since this was last asked is `expected`.
    fn expect(self: *Process, expected: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(expected)) {
            {
                std.Io.Threaded.mutexLockUncancelable(&self.mutex);
                defer std.Io.Threaded.mutexUnlock(&self.mutex);
                if (self.text.items.len >= expected.len) {
                    try testing.expectEqualStrings(expected, self.text.items);
                    return self.text.clearRetainingCapacity();
                }
            }
            try std.Thread.yield();
        }
        return error.NotTold;
    }

    /// Say `words`; the browser's end has done all that it does for them when this returns.
    fn say(self: *Process, words: away.FromProcess) !void {
        _ = self.process.tell(.workers, away.FromProcess, words);
        // (Nobody there hears this.)
        try testing.expectError(error.Refused, self.process.call(.web_locks, "", allocator));
    }

    fn end(self: *Process) void {
        self.process.close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.ports.release();
        self.browser.release();
        self.process.release();
        self.text.deinit(allocator);
    }
};

/// A page's process asks for the shared worker of https://a.test, by its own number for it; `port` is its name for the port, an even one.
fn asks(number: u64, port: u64) away.FromProcess {
    return .{ .connect = .{ .site = "https://a.test", .number = number, .what = .{
        .owner = 1,
        .port = .{ .goes = port },
        .url = "https://a.test/w.js",
        .name = "",
        .worker_type = .classic,
        .credentials = .same_origin,
        .extended_lifetime = false,
        .creation_time_ns = null,
        .blob = null,
        .outside = .{ .origin = "https://a.test", .storage_key = "https://a.test https://a.test 0" },
    } } };
}

test "a site has one home, however many pages ask; each answer reaches the page that asked; it ends when nothing runs there or is on its way" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var maker: Maker = .{};
    defer maker.said.deinit(allocator);
    var processes: WorkerProcesses = .init(allocator);
    defer processes.deinit();
    processes.setMaker(maker.of());
    var one: Process = undefined;
    try one.init(&processes);
    var other: Process = undefined;
    try other.init(&processes);
    var home: Process = undefined;
    try home.init(&processes);
    // (Their frames' names have a half for each process, which the browser says and no page's process.)
    one.relay.frame_token = 11;
    other.relay.frame_token = 22;
    // (They have the numbers 1, 2 and 3, and the home 4.) Both ask before its process is there.
    try one.say(asks(7, 2));
    try other.say(asks(8, 2));
    try maker.expect("+4 ");
    try testing.expect(processes.began(4, home.relay));
    try home.expect("1 asks as 7 for https://a.test/w.js, 2 asks as 8 for https://a.test/w.js, ");

    try home.say(.{ .outcome = .{ .client = 2, .number = 8, .outcome = .started } });
    try other.expect("8 started, ");
    try other.say(.{ .owner = .{ .owner = 1, .state = .stored } });
    try home.expect("owner 1 of 2 is stored, ");
    try other.say(.{ .given = .{ .tab = 5, .what = .{ .region = .{ .time_zone = "Asia/Tokyo", .locale = null } } } });
    try other.say(.{ .given = .{ .tab = 5, .what = .{ .off_line = true } } });
    try home.expect("tab 5 of 22 has Asia/Tokyo, tab 5 of 22 has no network, ");
    // One of the two is still on its way as far as the home knows: it goes on.
    try home.say(.{ .idle = 1 });
    try maker.expect("+4 ");
    // The first page's process goes.
    one.end();
    try home.expect("1 has gone, ");
    try home.say(.{ .idle = 2 });
    try maker.expect("+4 -4 ");

    // The next that is asked for is in a new one, which nobody can start.
    try other.say(asks(9, 4));
    try maker.expect("+4 -4 +5 ");
    processes.failed(5);
    try other.expect("9 start_failed, ");
    // Nor is there one where nobody starts any: who did so has gone. (Another one's end is not his.)
    var stranger: Maker = .{};
    processes.forgetMaker(&stranger);
    try testing.expect(processes.maker != null);
    processes.forgetMaker(&maker);
    try other.say(asks(10, 6));
    try other.expect("10 start_failed, ");
    home.end();
    other.end();
}

test "a home that goes by itself leaves nobody waiting, and a page that asks for no site is none" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var maker: Maker = .{};
    defer maker.said.deinit(allocator);
    var processes: WorkerProcesses = .init(allocator);
    defer processes.deinit();
    processes.setMaker(maker.of());
    var page: Process = undefined;
    try page.init(&processes);
    var home: Process = undefined;
    try home.init(&processes);
    try page.say(asks(1, 2));
    try page.say(asks(2, 4));
    try testing.expect(processes.began(3, home.relay));
    try home.say(.{ .outcome = .{ .client = 1, .number = 1, .outcome = .started } });
    home.end();
    try page.expect("1 started, 2 start_failed, ");
    try testing.expectEqual(0, processes.homes.count());

    var words = asks(3, 6);
    words.connect.site = "";
    _ = page.process.tell(.workers, away.FromProcess, words);
    try testing.expectError(error.Gone, page.process.call(.web_locks, "", allocator));
    try testing.expectEqual(ipc.End.malformed, page.browser.ended.load(.acquire));
    page.end();
}

/// What a page's process says of the tab 5: a client gave it this.
fn gives(time_zone: ?[]const u8, locale: ?[]const u8) away.FromProcess {
    return .{ .given = .{ .tab = 5, .what = .{ .region = .{ .time_zone = time_zone, .locale = locale } } } };
}

test "a worker that is asked for before its process is there begins with what a client has given its page meanwhile (GitHub #2346)" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var maker: Maker = .{};
    defer maker.said.deinit(allocator);
    var processes: WorkerProcesses = .init(allocator);
    defer processes.deinit();
    processes.setMaker(maker.of());
    var one: Process = undefined;
    try one.init(&processes);
    var other: Process = undefined;
    try other.init(&processes);
    var home: Process = undefined;
    try home.init(&processes);
    one.relay.frame_token = 11;
    other.relay.frame_token = 22;
    // The tab 5 of each: what the page of one is given is not the other's.
    for ([_]*Process{ &one, &other }) |page| {
        var words = asks(7, 2);
        words.connect.what.outside.traversable = 5;
        words.connect.what.outside.time_zone = "Europe/Paris";
        try page.say(words);
    }
    try one.say(gives("Asia/Tokyo", null));
    try one.say(gives("Asia/Tokyo", "de-DE"));
    try one.say(.{ .given = .{ .tab = 5, .what = .{ .off_line = true } } });
    try testing.expect(processes.began(4, home.relay));
    try home.expect("1 asks as 7 for https://a.test/w.js with Asia/Tokyo, de-DE, no network, 2 asks as 7 for https://a.test/w.js with Europe/Paris, its locale, the network, tab 5 of 11 has Asia/Tokyo, tab 5 of 11 has Asia/Tokyo, tab 5 of 11 has no network, ");
    home.end();
    other.end();
    one.end();
}

/// A process that has shared workers, whose Browser's thread is this test's: it comes to what waits for it when the test says so.
const Home = struct {
    const Manager = std.meta.Child(std.meta.Child(@FieldType(away.SharedWorkerChannel, "manager")));

    browser: *ipc.Channel,
    process: *ipc.Channel,
    ports: *PortLink,
    shared: *away.SharedWorkerChannel,
    threads: [2]std.Thread,
    scope: runtime.BrowserScope,
    manager: Manager,
    sink: *runtime.TaskSink,
    /// What waits for the Browser's thread.
    waiting: std.ArrayListUnmanaged(runtime.CrossThreadTask) = .empty,

    fn init(self: *Home) !void {
        self.waiting = .empty;
        const streams = try platform.newPageChannelPair();
        self.browser = try .create(allocator, streams[0], .browser);
        self.process = try .create(allocator, streams[1], .page);
        self.ports = try .create(allocator, self.process);
        self.shared = try .create(allocator, self.ports, self.process);
        self.scope = .init(allocator);
        self.manager = .init(allocator);
        self.sink = try .create(allocator);
        self.shared.serve(&self.manager, &self.scope, self.sink, null);
        for (&self.threads, [_]*ipc.Channel{ self.browser, self.process }) |*thread, channel| thread.* = try .spawn(.{}, ipc.Channel.run, .{channel});
    }

    /// The page of the tab 5 in the process 11 is given `words`; its reading thread has heard them when this returns.
    fn hears(self: *Home, words: away.FromProcess) !void {
        return self.isTold(.{ .given = .{ .frame_token = 11, .what = words.given } });
    }

    /// The process is told `what`, and its reading thread has heard it when this returns.
    fn isTold(self: *Home, what: away.ToProcess) !void {
        const before = self.waiting.items.len;
        _ = self.browser.tell(.workers, away.ToProcess, what);
        // (The last that it does for a word is to leave one for the Browser's thread.)
        const until: give_up.Deadline = .default();
        while (self.waiting.items.len == before) {
            if (!until.on("a word that is heard")) return error.NotHeard;
            try self.sink.takeAll(&self.waiting, allocator);
        }
    }

    /// A worker of the page of the tab `tab`, which had nothing of its own as it asked.
    fn worker(self: *Home, tab: u64) !*html.WorkerLink {
        const link = try html.WorkerLink.createIn(&self.scope, allocator, self.sink);
        defer link.release();
        link.tab = tab;
        link.tab_token = 11;
        try (try self.scope.of(html.WorkerRegistry)).register(link);
        return link;
    }

    /// The Browser's thread does the next of what waits for it. False: nothing does.
    fn step(self: *Home) bool {
        if (self.waiting.items.len == 0) return false;
        const task = self.waiting.orderedRemove(0);
        task.run(task.data);
        return true;
    }

    fn end(self: *Home) !void {
        self.browser.close();
        for (self.threads) |thread| thread.join();
        const registry = try self.scope.of(html.WorkerRegistry);
        while (registry.links.items.len != 0) registry.unregister(registry.links.items[0]);
        for (self.waiting.items) |task| task.drop(task.data);
        self.waiting.deinit(allocator);
        self.sink.close();
        self.shared.destroy();
        self.manager.deinit();
        self.scope.deinit();
        self.sink.release();
        self.ports.release();
        self.browser.release();
        self.process.release();
    }
};

/// Documents of pages in other processes, which own workers of a home's, as its Browser's thread leaves them when they have connected.
const Owners = struct {
    const Known = @FieldType(away.SharedWorkerChannel, "away_owners");
    const Key = @FieldType(Known.KV, "key");

    home: *Home,

    /// The Document `owner` of the process 1 owns the worker of `link` from here on, `name`d in the manager.
    fn joins(self: Owners, owner: u64, link: *html.WorkerLink, name: []const u8, extended_lifetime: bool) !void {
        const key: Key = .{ .client = 1, .owner = owner };
        const known = self.home.shared.away_owners.get(key) orelse made: {
            const made = try allocator.create(Key);
            made.* = key;
            try self.home.shared.away_owners.put(allocator, key, made);
            break :made made;
        };
        const options: Home.Manager.Options = .{ .worker_type = .classic, .credentials = .same_origin, .extended_lifetime = extended_lifetime };
        const at: Home.Manager.Key = .{ .storage_key = "https://a.test", .url = "https://a.test/shared.js", .name = name };
        if (try self.home.manager.connect(at, options, .{ .realm = known })) |found| {
            defer found.link.release();
            if (found.resumes) _ = found.link.resumeFromSuspension();
        } else try self.home.manager.add(at, options, link, self.home, .{ .realm = known });
    }

    fn are(self: Owners, owner: u64, state: Home.Manager.OwnerState) !void {
        return self.home.isTold(.{ .owner = .{ .client = 1, .owner = owner, .state = state } });
    }
};

test "a worker stands still, and goes on, from the moment on in which its process hears what became of its page, however late the page's thread there is (GitHub #2392)" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home: Home = undefined;
    try home.init();
    const owners: Owners = .{ .home = &home };
    const link = try home.worker(5);
    try owners.joins(7, link, "one", false);
    try owners.are(7, .stored);
    try testing.expect(link.isSuspended());
    try owners.are(7, .restored);
    try testing.expect(!link.isSuspended());
    // The older word is not in force again when its turn comes.
    while (home.step()) try testing.expect(!link.isSuspended());
    try owners.are(7, .stored);
    while (home.step()) try testing.expect(link.isSuspended());
    // One of two pages keeps it going.
    try owners.are(7, .restored);
    try owners.joins(8, link, "one", false);
    try owners.are(7, .stored);
    try testing.expect(!link.isSuspended());
    while (home.step()) try testing.expect(!link.isSuspended());
    try owners.are(8, .stored);
    try testing.expect(link.isSuspended());
    while (home.step()) {}
    try home.end();
}

test "a worker that its page asked for right before that went into the cache stands still once it is there (GitHub #2392)" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home: Home = undefined;
    try home.init();
    const owners: Owners = .{ .home = &home };
    // (Its `connect` waits for the page's thread ahead of them.)
    try owners.are(7, .stored);
    try owners.are(7, .restored);
    try owners.are(7, .stored);
    const link = try home.worker(5);
    try owners.joins(7, link, "one", false);
    while (home.step()) {}
    try testing.expect(link.isSuspended());
    try home.end();
}

test "a worker in extended lifetime goes on when its page is kept, and its time is counted by the Browser's thread (GitHub #2392)" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home: Home = undefined;
    try home.init();
    const owners: Owners = .{ .home = &home };
    const link = try home.worker(5);
    // (There are no timers here: the thread that would arm one suspends the worker in its place.)
    try owners.joins(7, link, "one", true);
    try owners.are(7, .stored);
    try testing.expect(!link.isSuspended());
    while (home.step()) {}
    try testing.expect(link.isSuspended());
    // The page is shown again before its time was to be counted.
    try owners.are(7, .restored);
    try testing.expect(!link.isSuspended());
    try owners.are(7, .stored);
    try owners.are(7, .restored);
    while (home.step()) try testing.expect(!link.isSuspended());
    // It never comes to that thread: the process ends.
    try owners.are(7, .stored);
    try home.end();
}

fn expectRegion(link: *html.WorkerLink, time_zone: ?[]const u8, locale: ?[]const u8, off_line: bool) !void {
    const now = link.regionNow();
    try testing.expectEqualDeep(time_zone, if (now.time_zone) |*name| name.slice() else null);
    try testing.expectEqualDeep(locale, if (now.locale) |*name| name.slice() else null);
    try testing.expectEqual(off_line, link.tab_off_line.load(.acquire));
}

test "a running worker keeps the newest that its tab was given, however late the page's thread of its process comes to the older words (GitHub #2346)" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home: Home = undefined;
    try home.init();
    const link = try home.worker(5);
    const another = try home.worker(6);
    try home.hears(gives("Asia/Tokyo", null));
    try expectRegion(link, "Asia/Tokyo", null, false);
    try home.hears(gives("Asia/Tokyo", "de-DE"));
    try home.hears(.{ .given = .{ .tab = 5, .what = .{ .off_line = true } } });
    try home.hears(.{ .given = .{ .tab = 5, .what = .{ .off_line = false } } });
    try expectRegion(link, "Asia/Tokyo", "de-DE", false);
    while (home.step()) try expectRegion(link, "Asia/Tokyo", "de-DE", false);
    try expectRegion(another, null, null, false);
    // And all of it is taken back.
    try home.hears(gives(null, null));
    while (home.step()) try expectRegion(link, null, null, false);
    try home.end();
}

test "a worker that begins late begins with the newest that its tab was given, before the page's thread comes to those words (GitHub #2346)" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home: Home = undefined;
    try home.init();
    try home.hears(gives("Asia/Tokyo", null));
    try home.hears(gives("Asia/Tokyo", "de-DE"));
    try home.hears(.{ .given = .{ .tab = 5, .what = .{ .off_line = true } } });
    // (Its `connect` waited there ahead of them.)
    const link = try home.worker(5);
    try expectRegion(link, "Asia/Tokyo", "de-DE", true);
    try expectRegion(try home.worker(6), null, null, false);
    while (home.step()) try expectRegion(link, "Asia/Tokyo", "de-DE", true);
    try home.end();
}
