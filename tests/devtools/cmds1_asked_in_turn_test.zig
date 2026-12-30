//! Several sessions that hold a page's requests stand in a row before the network, as Chrome's interceptors do, one for each session
//! (GitHub #1497): the one attached last is asked first, the browser's own come after the page's, each has an id of its own, and what
//! comes back goes the same way back: from the network, or from the one that answered, to those that let the request pass. And a request
//! that a redirect led to names the one that it came from (GitHub #1379).
//!
//! Each test compares what the clients are asked, in order, with Chrome 160's: wpt-results/lanes/cmds1/t62-asked/evidence/asked.txt.
//! Several sessions of the browser itself have no fixed order in Chrome, which has another one from run to run; here the one that
//! enabled Fetch last is asked before the others.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

const both = "{\"patterns\":[{\"urlPattern\":\"*\",\"requestStage\":\"Request\"},{\"urlPattern\":\"*\",\"requestStage\":\"Response\"}]";
const requests = "{\"patterns\":[{\"urlPattern\":\"*\"}]";

const Kind = enum { page, dedicated, service, sync };

/// The sessions that hold requests, by name, and what they are asked.
const Row = struct {
    fx: *Fixture,
    names: [6][]const u8 = undefined,
    ids: [6][]u8 = undefined,
    count: usize = 0,
    /// What one of them says to a request or a response, `request`, `response` or `auth`, instead of letting it go: the method, and its parameters behind the id.
    say: []const [4][]const u8 = &.{},
    jobs: [16]u64 = undefined,
    jobs_count: usize = 0,

    fn deinit(self: *Row) void {
        for (self.ids[0..self.count]) |id| self.fx.allocator.free(id);
    }

    fn add(self: *Row, name: []const u8, id: []const u8) !void {
        self.names[self.count] = name;
        self.ids[self.count] = try self.fx.allocator.dupe(u8, id);
        self.count += 1;
    }

    /// A session more on `target`, or on the browser where there is none.
    fn attach(self: *Row, name: []const u8, target: ?[]const u8) !void {
        var params: [128]u8 = undefined;
        const answer = if (target) |id| try self.fx.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{id}), "") else try self.fx.call("Target.attachToBrowserTarget", "{}", "");
        defer answer.deinit();
        try self.add(name, cdp.stringAt(answer.value, "result.sessionId").?);
    }

    fn enable(self: *Row, name: []const u8, patterns: []const u8, more: []const u8) !void {
        var params: [256]u8 = undefined;
        for (self.names[0..self.count], self.ids[0..self.count]) |its, id| if (std.mem.eql(u8, its, name)) return self.fx.ok("Fetch.enable", try std.fmt.bufPrint(&params, "{s}{s}}}", .{ patterns, more }), id);
        return error.NoSuchSession;
    }

    fn number(self: *Row, job: u64) usize {
        for (self.jobs[0..self.jobs_count], 1..) |its, n| if (its == job) return n;
        self.jobs[self.jobs_count] = job;
        self.jobs_count += 1;
        return self.jobs_count;
    }

    fn writeId(self: *Row, out: *std.Io.Writer, text: []const u8) !void {
        const rest = text["interception-job-".len..];
        const dot = std.mem.indexOfScalar(u8, rest, '.').?;
        try out.print("{d}{s}", .{ self.number(try std.fmt.parseInt(u64, rest[0..dot], 10)), rest[dot..] });
    }

    /// `path`, fetched by the page or a worker of its: who is asked what, line by line, and what the script got.
    fn expect(self: *Row, kind: Kind, path: []const u8, expected: []const u8) !void {
        const client = self.fx.client.?;
        self.jobs_count = 0;
        var source: [700]u8 = undefined;
        const text = "(async (r) => r.status + ' ' + await r.text())";
        const asking = switch (kind) {
            .page => try std.fmt.bufPrint(&source, "fetch('{s}').then({s}, (x) => x.name).then((x) => console.log(x)); 0", .{ path, text }),
            .dedicated => try std.fmt.bufPrint(&source, "fromWorker('{s}').then((x) => console.log(x)); 0", .{path}),
            .service => try std.fmt.bufPrint(&source, "(() => {{ const c = new MessageChannel(); c.port1.onmessage = (e) => console.log(e.data); navigator.serviceWorker.ready.then((r) => r.active.postMessage('fetch|{s}', [c.port2])); }})(); 0", .{path}),
            .sync => try std.fmt.bufPrint(&source, "setTimeout(() => {{ const x = new XMLHttpRequest(); x.open('GET', '{s}', false); x.send(); console.log(x.status + ' ' + x.responseText); }}); 0", .{path}),
        };
        self.fx.allocator.free(try self.fx.evaluate(asking));
        var buffer: [2048]u8 = undefined;
        var out: std.Io.Writer = .fixed(&buffer);
        while (true) {
            const event = try client.nextEventOf(&.{ "Fetch.requestPaused", "Fetch.authRequired", "Runtime.consoleAPICalled" });
            defer event.deinit();
            if (std.mem.eql(u8, cdp.stringAt(event.value, "method").?, "Runtime.consoleAPICalled")) {
                const args = cdp.at(event.value, "params.args").?.array.items;
                try out.print("got {s}", .{cdp.stringAt(args[0], "value").?});
                break;
            }
            const session = cdp.stringAt(event.value, "sessionId") orelse "";
            const name = for (self.names[0..self.count], self.ids[0..self.count]) |its, its_id| {
                if (std.mem.eql(u8, its_id, session)) break its;
            } else "somebody";
            // The page's icon, whenever it comes; a session that has gone by now holds it no more.
            if (std.mem.endsWith(u8, cdp.stringAt(event.value, "params.request.url").?, "/favicon.ico")) {
                var icon: [128]u8 = undefined;
                (try self.fx.call("Fetch.continueRequest", try std.fmt.bufPrint(&icon, "{{\"requestId\":\"{s}\"}}", .{cdp.stringAt(event.value, "params.requestId").?}), session)).deinit();
                continue;
            }
            const is_auth = cdp.at(event.value, "params.authChallenge") != null;
            const failed = cdp.stringAt(event.value, "params.responseErrorReason");
            const status = cdp.at(event.value, "params.responseStatusCode");
            const stage: []const u8 = if (is_auth) "auth" else if (failed != null or status != null) "response" else "request";
            const request_id = cdp.stringAt(event.value, "params.requestId").?;
            try out.print("{s} {s} ", .{ name, stage });
            if (failed) |why| try out.print("{s} ", .{why}) else if (status) |code| try out.print("{d} ", .{code.integer});
            try self.writeId(&out, request_id);
            const url = cdp.stringAt(event.value, "params.request.url").?;
            try out.print(" {s}", .{url[std.mem.indexOfScalarPos(u8, url, "http://".len, '/').?..]});
            if (cdp.stringAt(event.value, "params.redirectedRequestId")) |from| {
                try out.writeAll(" from ");
                try self.writeId(&out, from);
            }
            try out.writeByte('\n');
            const said: struct { []const u8, []const u8 } = for (self.say) |s| {
                if (std.mem.eql(u8, s[0], name) and std.mem.eql(u8, s[1], stage)) break .{ s[2], s[3] };
            } else if (is_auth) .{ "Fetch.continueWithAuth", ",\"authChallengeResponse\":{\"response\":\"ProvideCredentials\",\"username\":\"u\",\"password\":\"p\"}" } else .{ "Fetch.continueRequest", "" };
            var params: [512]u8 = undefined;
            if (std.mem.eql(u8, said[0], "Target.detachFromTarget")) {
                try self.fx.ok(said[0], try std.fmt.bufPrint(&params, "{{\"sessionId\":\"{s}\"}}", .{session}), "");
            } else try self.fx.ok(said[0], try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\"{s}}}", .{ request_id, said[1] }), session);
        }
        try testing.expectEqualStrings(expected, out.buffered());
    }
};

const own_answer = "\"responseCode\":200,\"body\":\"b3du\"";

fn withRow(comptime check: fn (row: *Row) anyerror!void) !void {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var fx = try Fixture.open(gpa.allocator(), .{ .browser_auto_attach = false });
    defer fx.close();
    try fx.ok("Runtime.enable", "{}", fx.page_session);
    var row: Row = .{ .fx = &fx };
    defer row.deinit();
    try check(&row);
}

/// The page's service worker, running: its target.
fn startService(fx: *Fixture, buffer: *[64]u8) ![]const u8 {
    fx.allocator.free(try fx.evaluate("navigator.serviceWorker.register('/sw.js').then(() => navigator.serviceWorker.ready).then(() => 1)"));
    const attached = try fx.awaitEvent("Target.attachedToTarget", "", "service_worker");
    defer attached.deinit();
    const target = cdp.stringAt(attached.value, "params.targetInfo.targetId").?;
    @memcpy(buffer[0..target.len], target);
    return buffer[0..target.len];
}

const from_worker = "window.fromWorker = (path) => new Promise((f) => { const w = new Worker(URL.createObjectURL(new Blob([`fetch('${location.origin}${path}').then(async (r) => postMessage(r.status + ' ' + await r.text()), (x) => postMessage(x.name))`]))); w.onmessage = (e) => f(e.data); }); 0";

test "a request behind a redirect names the one that it came from, at both stages: a page's, a dedicated worker's, a service worker's and one that the browser's session holds" {
    try withRow(struct {
        fn check(row: *Row) !void {
            const fx = row.fx;
            const twice = "/redirect?/redirect?/data.json";
            const expected = "A request 1.0 " ++ twice ++ "\nA response 302 1.0 " ++ twice ++
                "\nA request 1.1 /redirect?/data.json from 1.0\nA response 302 1.1 /redirect?/data.json from 1.0" ++
                "\nA request 1.2 /data.json from 1.1\nA response 200 1.2 /data.json from 1.1\ngot 200 {\"ok\":true}";
            try row.attach("A", fx.pageId());
            try row.enable("A", both, "");
            try row.expect(.page, twice, expected);
            try row.expect(.sync, twice, expected);
            // Whether it was asked about the first or not.
            var last: [96]u8 = undefined;
            var params: [160]u8 = undefined;
            try fx.ok("Fetch.enable", try std.fmt.bufPrint(&params, "{{\"patterns\":[{{\"urlPattern\":\"{s}\"}}]}}", .{try fx.url(&last, "/data.json")}), row.ids[0]);
            try row.expect(.page, twice, "A request 1.2 /data.json from 1.1\ngot 200 {\"ok\":true}");
            fx.allocator.free(try fx.evaluate(from_worker));
            try fx.ok("Fetch.enable", "{\"patterns\":[{\"urlPattern\":\"http*\"}]}", row.ids[0]);
            try row.expect(.dedicated, "/redirect?/data.json", "A request 1.0 /redirect?/data.json\nA request 1.1 /data.json from 1.0\ngot 200 {\"ok\":true}");
            try fx.ok("Fetch.disable", "{}", row.ids[0]);

            try row.attach("browser", null);
            try row.enable("browser", requests, "");
            var buffer: [64]u8 = undefined;
            const target = startServiceHeld(row, &buffer) catch |err| return err;
            try row.attach("S", target);
            try row.enable("S", requests, "");
            try row.expect(.service, "/redirect?/data.json", "S request 1.0 /redirect?/data.json\nbrowser request 2.0 /redirect?/data.json\nS request 1.1 /data.json from 1.0\nbrowser request 2.1 /data.json from 2.0\ngot status 200 {\"ok\":true}");
        }

        /// The browser's session holds the worker's script too.
        fn startServiceHeld(row: *Row, buffer: *[64]u8) ![]const u8 {
            const fx = row.fx;
            fx.allocator.free(try fx.evaluate("window.ready = navigator.serviceWorker.register('/sw.js').then(() => navigator.serviceWorker.ready).then(() => 1); 0"));
            const attached = try fx.awaitEvent("Target.attachedToTarget", "", "service_worker");
            defer attached.deinit();
            if (fx.awaitFirstOf(&.{"Fetch.requestPaused"}, row.ids[row.count - 1], null)) |paused| {
                defer paused.deinit();
                var params: [128]u8 = undefined;
                try fx.ok("Fetch.continueRequest", try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\"}}", .{cdp.stringAt(paused.value, "params.requestId").?}), row.ids[row.count - 1]);
            } else |err| return err;
            fx.allocator.free(try fx.evaluate("window.ready"));
            const target = cdp.stringAt(attached.value, "params.targetInfo.targetId").?;
            @memcpy(buffer[0..target.len], target);
            return buffer[0..target.len];
        }
    }.check);
}

test "two sessions that hold a page's requests: the one attached last is asked first, whichever enabled first, and the answer comes back the other way" {
    try withRow(struct {
        fn check(row: *Row) !void {
            try row.attach("A", row.fx.pageId());
            try row.attach("B", row.fx.pageId());
            try row.enable("B", both, "");
            try row.enable("A", both, "");
            const expected = "B request 1.0 /data.json\nA request 2.0 /data.json\nA response 200 2.0 /data.json\nB response 200 1.0 /data.json\ngot 200 {\"ok\":true}";
            try row.expect(.page, "/data.json", expected);
            try row.expect(.sync, "/data.json", expected);
            // Enabled again: as before.
            try row.enable("B", both, "");
            try row.expect(.page, "/data.json", expected);
            try row.expect(.page, "/redirect?/data.json", "B request 1.0 /redirect?/data.json\nA request 2.0 /redirect?/data.json\nA response 302 2.0 /redirect?/data.json\nB response 302 1.0 /redirect?/data.json\n" ++
                "B request 1.1 /data.json from 1.0\nA request 2.1 /data.json from 2.0\nA response 200 2.1 /data.json from 2.0\nB response 200 1.1 /data.json from 1.0\ngot 200 {\"ok\":true}");
            // What the first asked changes, the second is asked about.
            row.say = &.{ .{ "B", "request", "Fetch.continueRequest", ",\"url\":\"http://elsewhere.invalid/x\"" }, .{ "A", "request", "Fetch.fulfillRequest", "," ++ own_answer } };
            try row.expect(.page, "/data.json", "B request 1.0 /data.json\nA request 2.0 /x\nB response 200 1.0 /x\ngot 200 own");
        }
    }.check);
}

test "of two sessions, what one answers or fails is the other's to see where that one was asked before, by a page's request and by one that blocks its thread" {
    try withRow(struct {
        fn check(row: *Row) !void {
            try row.attach("A", row.fx.pageId());
            try row.attach("B", row.fx.pageId());
            try row.enable("A", both, "");
            try row.enable("B", both, "");
            for ([_]Kind{ .page, .sync }) |kind| {
                row.say = &.{.{ "B", "request", "Fetch.fulfillRequest", "," ++ own_answer }};
                try row.expect(kind, "/data.json", "B request 1.0 /data.json\ngot 200 own");
                row.say = &.{.{ "A", "request", "Fetch.fulfillRequest", "," ++ own_answer }};
                try row.expect(kind, "/data.json", "B request 1.0 /data.json\nA request 2.0 /data.json\nB response 200 1.0 /data.json\ngot 200 own");
                row.say = &.{ .{ "A", "request", "Fetch.failRequest", ",\"errorReason\":\"Failed\"" }, .{ "B", "response", "Fetch.fulfillRequest", "," ++ own_answer } };
                try row.expect(kind, "/data.json", "B request 1.0 /data.json\nA request 2.0 /data.json\nB response Failed 1.0 /data.json\ngot 200 own");
                row.say = &.{.{ "A", "response", "Fetch.continueResponse", ",\"responseCode\":203,\"responseHeaders\":[{\"name\":\"content-type\",\"value\":\"text/plain\"}]" }};
                try row.expect(kind, "/data.json", "B request 1.0 /data.json\nA request 2.0 /data.json\nA response 200 2.0 /data.json\nB response 203 1.0 /data.json\ngot 203 {\"ok\":true}");
            }
            row.say = &.{.{ "A", "request", "Fetch.failRequest", ",\"errorReason\":\"Failed\"" }};
            try row.expect(.page, "/data.json", "B request 1.0 /data.json\nA request 2.0 /data.json\nB response Failed 1.0 /data.json\ngot TypeError");
            // One that goes away while it is asked is passed over.
            row.say = &.{.{ "A", "request", "Target.detachFromTarget", "" }};
            try row.expect(.page, "/data.json", "B request 1.0 /data.json\nA request 2.0 /data.json\nB response 200 1.0 /data.json\ngot 200 {\"ok\":true}");
        }
    }.check);
}

test "a client that asks for the response of a request that it lets go has that of its own pause, whichever of two sessions it is" {
    try withRow(struct {
        fn check(row: *Row) !void {
            try row.attach("A", row.fx.pageId());
            try row.attach("B", row.fx.pageId());
            try row.enable("A", requests, "");
            try row.enable("B", requests, "");
            const asks = ",\"interceptResponse\":true";
            row.say = &.{.{ "A", "request", "Fetch.continueRequest", asks }};
            try row.expect(.page, "/data.json", "B request 1.0 /data.json\nA request 2.0 /data.json\nA response 200 2.0 /data.json\ngot 200 {\"ok\":true}");
            row.say = &.{.{ "B", "request", "Fetch.continueRequest", asks }};
            try row.expect(.page, "/data.json", "B request 1.0 /data.json\nA request 2.0 /data.json\nB response 200 1.0 /data.json\ngot 200 {\"ok\":true}");
            row.say = &.{ .{ "A", "request", "Fetch.continueRequest", asks }, .{ "B", "request", "Fetch.continueRequest", asks } };
            try row.expect(.page, "/data.json", "B request 1.0 /data.json\nA request 2.0 /data.json\nA response 200 2.0 /data.json\nB response 200 1.0 /data.json\ngot 200 {\"ok\":true}");
        }
    }.check);
}

test "a password is asked for of the session nearest to the network that gives them" {
    try withRow(struct {
        fn check(row: *Row) !void {
            const gives = ",\"handleAuthRequests\":true";
            try row.attach("A", row.fx.pageId());
            try row.attach("B", row.fx.pageId());
            try row.enable("A", requests, "");
            try row.enable("B", requests, gives);
            try row.expect(.page, "/password?1", "B request 1.0 /password?1\nA request 2.0 /password?1\nB auth 1.0 /password?1\ngot 200 let in");
            try row.enable("A", requests, gives);
            row.say = &.{.{ "A", "auth", "Fetch.continueWithAuth", ",\"authChallengeResponse\":{\"response\":\"ProvideCredentials\",\"username\":\"u\",\"password\":\"q\"}" }};
            try row.expect(.page, "/other-password", "B request 1.0 /other-password\nA request 2.0 /other-password\nA auth 2.0 /other-password\ngot 200 let in");
        }
    }.check);
}

test "the workers of a page and the browser's sessions: the page's sessions first, the last attached before the others, then the browser's, the last enabled first" {
    try withRow(struct {
        fn check(row: *Row) !void {
            const fx = row.fx;
            try row.attach("one", null);
            try row.attach("two", null);
            try row.attach("A", fx.pageId());
            try row.attach("B", fx.pageId());
            for ([_][]const u8{ "two", "one", "A", "B" }) |name| try row.enable(name, "{\"patterns\":[{\"urlPattern\":\"http*\"},{\"urlPattern\":\"http*\",\"requestStage\":\"Response\"}]", "");
            const expected = "B request 1.0 /data.json\nA request 2.0 /data.json\none request 3.0 /data.json\ntwo request 4.0 /data.json\n" ++
                "two response 200 4.0 /data.json\none response 200 3.0 /data.json\nA response 200 2.0 /data.json\nB response 200 1.0 /data.json\ngot 200 {\"ok\":true}";
            try row.expect(.page, "/data.json", expected);
            fx.allocator.free(try fx.evaluate(from_worker));
            try row.expect(.dedicated, "/data.json", expected);
            row.say = &.{.{ "two", "request", "Fetch.fulfillRequest", "," ++ own_answer }};
            try row.expect(.dedicated, "/data.json", "B request 1.0 /data.json\nA request 2.0 /data.json\none request 3.0 /data.json\ntwo request 4.0 /data.json\n" ++
                "one response 200 3.0 /data.json\nA response 200 2.0 /data.json\nB response 200 1.0 /data.json\ngot 200 own");
        }
    }.check);
}

test "two sessions of a service worker are asked in the same order, each by an id of its own" {
    try withRow(struct {
        fn check(row: *Row) !void {
            var buffer: [64]u8 = undefined;
            const target = try startService(row.fx, &buffer);
            try row.attach("A", target);
            try row.attach("B", target);
            try row.enable("B", both, "");
            try row.enable("A", both, "");
            try row.expect(.service, "/data.json", "B request 1.0 /data.json\nA request 2.0 /data.json\nA response 200 2.0 /data.json\nB response 200 1.0 /data.json\ngot status 200 {\"ok\":true}");
        }
    }.check);
}

test "Fetch.enable with a type that no request is held by is refused, on a page's session, a worker's and the browser's" {
    try withRow(struct {
        fn check(row: *Row) !void {
            const fx = row.fx;
            var buffer: [64]u8 = undefined;
            const target = try startService(fx, &buffer);
            try row.attach("S", target);
            for ([_][]const u8{ fx.page_session, row.ids[0], "" }) |session| {
                for ([_][]const u8{ "Prefetch", "WebSocket", "SignedExchange", "Preflight", "FedCM" }) |name| {
                    var params: [128]u8 = undefined;
                    const answer = try fx.call("Fetch.enable", try std.fmt.bufPrint(&params, "{{\"patterns\":[{{\"resourceType\":\"{s}\"}}]}}", .{name}), session);
                    defer answer.deinit();
                    var message: [96]u8 = undefined;
                    try testing.expectEqualStrings(try std.fmt.bufPrint(&message, "Unknown resource type in fetch filter: '{s}'", .{name}), cdp.stringAt(answer.value, "error.message") orelse "(taken)");
                    try testing.expectEqual(@as(i64, -32602), cdp.at(answer.value, "error.code").?.integer);
                }
                for ([_][]const u8{ "Document", "Stylesheet", "Image", "Media", "Font", "Script", "TextTrack", "XHR", "Fetch", "EventSource", "Manifest", "Ping", "CSPViolationReport", "Other" }) |name| {
                    var params: [128]u8 = undefined;
                    try fx.ok("Fetch.enable", try std.fmt.bufPrint(&params, "{{\"patterns\":[{{\"resourceType\":\"{s}\"}}]}}", .{name}), session);
                }
            }
        }
    }.check);
}
