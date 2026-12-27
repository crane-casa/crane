//! GitHub #1636 where Browsers share a Profile, and with it the network (tests/html/parse2_worker_last_request_test.zig has a Browser alone):
//! a dedicated worker's last request goes on with its own Browser, the shared worker's - which is the Profile's - with any that is there,
//! and each Browser's memory is its own. Each Browser is on a thread of its own here, and so is each worker.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");
const give_up = @import("give_up");
const http = @import("hc1_http_server.zig");
const BrowserHost = browser_mod.BrowserHost;
const Browser = browser_mod.Browser;
const Profile = browser_mod.Profile;
const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .stack_trace_frames = 0 });

const cors = "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: content-type\r\nAccess-Control-Max-Age: 0\r\n";
const routes = [_]http.Route{
    .{ .path = "/last", .cache_control = "no-store" },
    .{ .path = "/json", .hold = true, .cache_control = "no-store", .headers = cors },
    .{ .path = "/says", .cache_control = "no-store", .body = "[1,2]", .content_type = "application/json" },
    .{ .path = "/shared.js", .cache_control = "no-store", .content_type = "text/javascript", .body =
    \\onconnect = (e) => {
    \\  const port = e.ports[0];
    \\  port.onmessage = () => {
    \\    fetch('http://other.test/json', { method: 'POST', body: '1', keepalive: true, headers: { 'content-type': 'application/json' } }).catch(() => {});
    \\    port.postMessage('asked');
    \\    close();
    \\  };
    \\  port.postMessage('connected');
    \\};
    },
};
const page_url = "http://localhost/page.html";

const Job = struct {
    source: ?[]const u8 = null,
    /// What is run in the task that loads the page, behind that.
    then: ?[]const u8 = null,
    said: ?[]u8 = null,
    failure: ?anyerror = null,

    fn run(context: ?*anyopaque, browser: *Browser) void {
        const self: *Job = @ptrCast(@alignCast(context.?));
        self.steps(browser) catch |err| {
            self.failure = err;
        };
    }

    fn steps(self: *Job, browser: *Browser) !void {
        const source = self.source orelse {
            try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
            const page = browser.current_context orelse return error.NoPage;
            try page.loadHTML("<!doctype html><link rel=icon href='data:,'><body>", .{ .base_url = page_url });
            if (self.then) |script| self.said = try page.evaluateScriptToString(script, testing.allocator);
            return;
        };
        self.said = try (browser.current_context orelse return error.NoPage).evaluateScriptToString(source, testing.allocator);
    }
};

/// Browsers of one Profile, each on its thread, with the memory of each checked by itself.
const Shared = struct {
    server: *http.Server,
    profile_memory: LeakChecked = .init,
    memory: [2]LeakChecked = .{ .init, .init },
    profile: *Profile = undefined,
    hosts: [2]?*BrowserHost = .{ null, null },

    fn open(self: *Shared) !void {
        return self.openRunning(null);
    }

    /// ... with `script` run by each page as soon as the host has been asked for it.
    fn openRunning(self: *Shared, script: ?[]const u8) !void {
        self.* = .{ .server = try http.Server.start(testing.allocator, &routes) };
        self.profile = try Profile.create(self.profile_memory.allocator(), .{});
        var buffer: [64]u8 = undefined;
        for (&self.hosts, &self.memory) |*host, *memory| {
            host.* = try BrowserHost.start(memory.allocator(), .{ .snapshot_path = "", .profile = self.profile, .proxy = .{ .manual = .{ .http = try self.server.proxyUrl(&buffer), .no_proxy = "" } } });
            var job: Job = .{ .then = script };
            try host.*.?.call(&job, Job.run);
            if (job.failure) |err| return err;
            if (job.said) |said| testing.allocator.free(said);
        }
    }

    fn end(self: *Shared, which: usize) void {
        const host = self.hosts[which] orelse return;
        self.hosts[which] = null;
        host.stop();
    }

    fn close(self: *Shared) !void {
        for (0..2) |i| self.end(i);
        self.profile.release();
        self.server.stop();
        var leaked = self.profile_memory.deinit() == .leak;
        for (&self.memory) |*memory| {
            if (memory.deinit() == .leak) leaked = true;
        }
        if (leaked) return error.MemoryLeaked;
    }

    fn says(self: *Shared, which: usize, source: []const u8) ![]u8 {
        var job: Job = .{ .source = source };
        try self.hosts[which].?.call(&job, Job.run);
        if (job.failure) |err| return err;
        return job.said.?;
    }

    fn run(self: *Shared, which: usize, source: []const u8) !void {
        testing.allocator.free(try self.says(which, source));
    }

    fn untilSays(self: *Shared, which: usize, source: []const u8, want: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(source)) {
            const said = try self.says(which, source);
            defer testing.allocator.free(said);
            if (std.mem.eql(u8, said, want)) return;
            std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
        }
        return error.ItNeverSaidSo;
    }

    fn untilHeard(self: *Shared, path: []const u8, times: u32) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(path)) {
            if (self.server.count(path) >= times) return;
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
        std.debug.print("{s}: {d} of {d}\n", .{ path, self.server.count(path), times });
        return error.TheRequestNeverCame;
    }
};

fn liveAgents() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |one| if (std.mem.eql(u8, one.name, "live_agents")) return @intCast(one.value);
    return error.NoSuchCounter;
}

const workers =
    \\globalThis.workers ??= [];
    \\const source = "fetch('http://localhost/last', { method: 'POST', body: 'x', keepalive: true }).catch(() => {}); close();";
    \\const url = URL.createObjectURL(new Blob([source]));
    \\for (let i = 0; i < 8; i++) workers.push(new Worker(url));
    \\'started'
;

test "parse2_worker_last_request_profile: every worker's last request comes from two Browsers at once, and both end while more is left to them" {
    var shared: Shared = undefined;
    // As a call of the host's that comes right behind the one that loads the page does where the Browser's thread waits for a processor.
    try shared.openRunning(workers);
    try shared.untilHeard("/last", 16);
    // Now nobody waits for the workers: they leave theirs while their Browser ends, or after it has gone on without looking.
    for (0..2) |i| try shared.run(i, "{" ++ workers ++ "}");
    shared.end(0);
    try shared.close();
}

test "parse2_worker_last_request_profile: a shared worker's last request goes on with a Browser that is there, not with the one that made it" {
    var shared: Shared = undefined;
    try shared.open();
    const agents = try liveAgents();
    const connect = "globalThis.heard = []; globalThis.shared = new SharedWorker('/shared.js'); shared.port.onmessage = (e) => heard.push(e.data); 'connecting'";
    for (0..2) |i| {
        try shared.run(i, connect);
        try shared.untilSays(i, "heard.join()", "connected");
    }
    shared.end(0);
    try shared.run(1, "shared.port.postMessage('go'); 'told'");
    try shared.untilSays(1, "heard.join()", "connected,asked");
    // Its agent has ended, and the first Browser's.
    const waiting: give_up.Deadline = .default();
    while (try liveAgents() != agents - 1) {
        if (!waiting.on("the shared worker to end")) return error.TheWorkerNeverEnded;
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    try shared.untilHeard("/json", 1);
    try testing.expectEqual(1, shared.server.count("/json"));
    shared.server.release();
    try shared.untilHeard("/json", 2);
    try shared.close();
}

test "parse2_worker_last_request_profile: what answers a request with keepalive is a worker's to read, in every way" {
    var shared: Shared = undefined;
    try shared.open();
    try shared.run(0,
        \\globalThis.heard = [];
        \\const reads = `(async () => {
        \\  const ask = () => fetch('http://localhost/says', { method: 'POST', body: 'x', keepalive: true });
        \\  const said = [await (await ask()).text(), (await (await ask()).json()).length, (await (await ask()).blob()).size];
        \\  const one = await ask(), other = one.clone();
        \\  said.push((await one.arrayBuffer()).byteLength, await other.text());
        \\  const reader = (await ask()).body.getReader();
        \\  let bytes = 0;
        \\  for (let part = await reader.read(); !part.done; part = await reader.read()) bytes += part.value.length;
        \\  said.push(bytes, new Request('http://localhost/', { keepalive: true }).keepalive);
        \\  await (await ask()).body.cancel();
        \\  postMessage(said.join('|'));
        \\})().catch((e) => postMessage(String(e)));`;
        \\globalThis.worker = new Worker(URL.createObjectURL(new Blob([reads])));
        \\worker.onmessage = (e) => heard.push(e.data);
        \\'asked'
    );
    try shared.untilSays(0, "heard.join()", "[1,2]|2|5|5|[1,2]|5|true");
    try shared.close();
}
