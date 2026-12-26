//! What a client hears of a rejection that nobody handles and that has no value to show (GitHub #1463). Most pages load their scripts from
//! a content network with no `crossorigin`: the errors of such a script are muted, so the page is told nothing of what is rejected in it
//! (HTML 8.1.7.3, HostPromiseRejectionTracker, step 2), and neither was the client, which Chrome 160 tells the message, the script and the
//! place. A rejection of the browser's own, as `response.json()` makes for a page in place of JSON, was told as "Uncaught (in promise)"
//! with not a word more.
//!
//! V8's inspector leaves the value out of both (V8ConsoleMessage::reportToFrontend) and puts the detailed message into the text, as for a
//! muted exception (evt657_r5_muted_exception_test.zig).
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");

/// The other site's script: one thrown in a promise's job, one of a text, one that is handled later, and one that is handled at once.
const script_body = "(async () => { await 0; null.data; })();\nPromise.reject('a text');\nglobalThis.kept = Promise.reject('kept');\nPromise.reject('handled').catch(() => {});";

const of_json = "Uncaught (in promise) SyntaxError: Expected property name or '}' in JSON at position 1 (line 1 column 2)";

const Pages = struct {
    page_site: *replay.Site,
    other_site: *replay.Site,
    fx: *replay.Fixture,
    session: []u8,
    allocator: std.mem.Allocator,

    fn start(allocator: std.mem.Allocator) !Pages {
        const page_site = try replay.Site.start(allocator);
        errdefer page_site.stop();
        const other_site = try replay.Site.start(allocator);
        errdefer other_site.stop();
        other_site.script = script_body;
        const fx = try replay.Fixture.start(allocator);
        errdefer fx.stop();
        const rec = &fx.rec;
        _ = try rec.result(try rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", ""));
        const attached = try rec.awaitEvent("Target.attachedToTarget", "", 0, &.{.{ .path = "params.targetInfo.type", .equals = "page" }});
        const session = try replay.dupeAt(allocator, rec.at(attached), "params.sessionId");
        errdefer allocator.free(session);
        _ = try rec.result(try rec.send("Runtime.enable", "{}", session));
        var url_buffer: [96]u8 = undefined;
        var params: [256]u8 = undefined;
        _ = try rec.result(try rec.send("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{try page_site.url(&url_buffer, "/frame.html")}), session));
        return .{ .page_site = page_site, .other_site = other_site, .fx = fx, .session = session, .allocator = allocator };
    }

    fn stop(self: *Pages) void {
        self.allocator.free(self.session);
        self.fx.stop();
        self.other_site.stop();
        self.page_site.stop();
    }

    /// `source`'s value in the page, a text of the recorder's.
    fn evaluate(self: *Pages, source: []const u8) ![]const u8 {
        const expression = try std.json.Stringify.valueAlloc(self.allocator, source, .{});
        defer self.allocator.free(expression);
        const params = try std.fmt.allocPrint(self.allocator, "{{\"expression\":{s},\"awaitPromise\":true}}", .{expression});
        defer self.allocator.free(params);
        const answer = try self.fx.rec.result(try self.fx.rec.send("Runtime.evaluate", params, self.session));
        return cdp.stringAt(answer, "result.value") orelse "(none)";
    }

    /// The next report of `session` after `from` says `text`, of the script at `url`, and has no exception's value; its index.
    fn expectNext(self: *Pages, session: []const u8, from: usize, text: []const u8, url: []const u8) !usize {
        const index = try self.fx.rec.awaitEvent("Runtime.exceptionThrown", session, from, &.{});
        const details = cdp.at(self.fx.rec.at(index), "params.exceptionDetails") orelse return error.NoDetails;
        try testing.expectEqualStrings(text, cdp.stringAt(details, "text") orelse "(none)");
        try testing.expectEqualStrings(url, cdp.stringAt(details, "url") orelse "(none)");
        try testing.expect(cdp.at(details, "exception") == null);
        return index;
    }

    /// The three of the other site's script that nobody handles.
    fn expectOther(self: *Pages, session: []const u8, from: usize) !usize {
        var buffer: [96]u8 = undefined;
        const script_url = try self.other_site.url(&buffer, "/script.js");
        const first = try self.expectNext(session, from, "Uncaught (in promise) a text", script_url);
        const second = try self.expectNext(session, first + 1, "Uncaught (in promise) kept", script_url);
        return self.expectNext(session, second + 1, "Uncaught (in promise) TypeError: Cannot read properties of null (reading 'data')", script_url);
    }
};

test "a client is told what is rejected in another site's script, and the page is not" {
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var pages = try Pages.start(gpa.allocator());
    defer pages.stop();
    const rec = &pages.fx.rec;
    const start = rec.log.items.len;
    var url_buffer: [96]u8 = undefined;
    var source: [512]u8 = undefined;
    _ = try pages.evaluate(try std.fmt.bufPrint(&source, "globalThis.heard = []; for (const type of ['unhandledrejection', 'rejectionhandled']) addEventListener(type, (e) => heard.push(type)); " ++
        "document.head.append(Object.assign(document.createElement('script'), {{ src: '{s}' }})); ''", .{try pages.other_site.url(&url_buffer, "/script.js")}));
    const last = try pages.expectOther(pages.session, start);
    // Handled after it was told: the client hears that too.
    _ = try pages.evaluate("kept.catch(() => {}); ''");
    const revoked = try rec.awaitEvent("Runtime.exceptionRevoked", pages.session, last, &.{});
    const kept = try rec.awaitEvent("Runtime.exceptionThrown", pages.session, start, &.{.{ .path = "params.exceptionDetails.text", .equals = "Uncaught (in promise) kept" }});
    try testing.expectEqual(cdp.at(rec.at(kept), "params.exceptionDetails.exceptionId").?.integer, cdp.at(rec.at(revoked), "params.exceptionId").?.integer);
    try testing.expectEqualStrings("", try pages.evaluate("heard.join()"));
    try testing.expectEqual(@as(usize, 3), rec.countEvents("Runtime.exceptionThrown", pages.session, start, &.{}));
}

test "a client is told the message of what the browser itself rejects, and the page's address" {
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var pages = try Pages.start(gpa.allocator());
    defer pages.stop();
    const start = pages.fx.rec.log.items.len;
    _ = try pages.evaluate("new Response('{').json(); ''");
    var url_buffer: [96]u8 = undefined;
    _ = try pages.expectNext(pages.session, start, of_json, try pages.page_site.url(&url_buffer, "/frame.html"));
}

test "a worker's client is told of them as a page's is" {
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    var pages = try Pages.start(allocator);
    defer pages.stop();
    const rec = &pages.fx.rec;
    var other_url: [96]u8 = undefined;
    const worker_script = try std.fmt.allocPrint(allocator, "onunhandledrejection = onrejectionhandled = (e) => postMessage(e.type + ' ' + e.reason); importScripts('{s}');", .{try pages.other_site.url(&other_url, "/script.js")});
    defer allocator.free(worker_script);
    pages.page_site.script = worker_script;
    _ = try rec.result(try rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true}", pages.session));
    const start = rec.log.items.len;
    _ = try pages.evaluate("globalThis.heard = []; globalThis.w = new Worker('/script.js'); w.onmessage = (e) => heard.push(e.data); ''");
    const attached = try rec.awaitEvent("Target.attachedToTarget", pages.session, start, &.{.{ .path = "params.targetInfo.type", .equals = "worker" }});
    const worker = try replay.dupeAt(allocator, rec.at(attached), "params.sessionId");
    defer allocator.free(worker);
    _ = try rec.result(try rec.send("Runtime.enable", "{}", worker));
    _ = try rec.result(try rec.send("Runtime.runIfWaitingForDebugger", "{}", worker));
    const last = try pages.expectOther(worker, start);
    _ = try rec.result(try rec.send("Runtime.evaluate", "{\"expression\":\"onunhandledrejection = null; new Response('{').json(); 0\"}", worker));
    var url_buffer: [96]u8 = undefined;
    _ = try pages.expectNext(worker, last + 1, of_json, try pages.page_site.url(&url_buffer, "/script.js"));
    // The worker's own listeners heard of none of the other site's.
    _ = try rec.result(try rec.send("Runtime.evaluate", "{\"expression\":\"postMessage('end')\"}", worker));
    try testing.expectEqualStrings("end", try pages.evaluate("new Promise((resolve) => { const look = () => heard.includes('end') ? resolve(heard.join()) : setTimeout(look, 1); look(); })"));
}
