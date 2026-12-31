//! A client's own session on a worker (Target.attachToTarget) whose page the back/forward cache keeps (GitHub #1843). The worker
//! runs nothing of its own meanwhile, and answers its client all the same: one that waits for each answer stood still until the
//! page was shown again.
//!
//! Chrome 160.0.8195.19 answers too (wpt-results/lanes/cmds1/t56-keptworker/evidence/keptworker.txt). It ends the sessions that a
//! client has on a dedicated worker as its page is left and as it is shown again, and answers on one that is made between the two;
//! here the client keeps the session that it asked for. (Those that a page's session attaches by itself end with the page in
//! both: cmds1_worker_left_test.zig.) Firefox and Safari have no DevTools protocol to ask.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

const Kept = struct {
    fx: Fixture,
    /// The worker's target, and the client's session on it.
    target: [32]u8 = undefined,
    session: [32]u8 = undefined,

    /// `make` run in a page that is then left, and kept: with a session of the client's own on its worker; the worker's address ends in `script_end`.
    fn open(gpa: std.mem.Allocator, make: []const u8, script_end: []const u8) !Kept {
        var self: Kept = .{ .fx = try .open(gpa, .{}) };
        errdefer self.fx.close();
        const fx = &self.fx;
        try fx.ok("Page.enable", "{}", fx.page_session);
        try self.go(fx.page_session, "/kept.html");
        gpa.free(try fx.evaluate(make));
        const made = try fx.call("Target.getTargets", "{}", "");
        defer made.deinit();
        const id = for (cdp.at(made.value, "result.targetInfos").?.array.items) |info| {
            if (std.mem.endsWith(u8, cdp.stringAt(info, "url").?, script_end)) break cdp.stringAt(info, "targetId").?;
        } else return error.NoWorker;
        self.target = id[0..32].*;
        self.session = try self.attach();
        // Its timer runs while its page is shown.
        try self.expect("new Promise((done) => setTimeout(() => done('its timer'), 0))", "its timer");
        try self.go(fx.page_session, "/idle.html");
        return self;
    }

    /// Another session on the worker.
    fn attach(self: *Kept) ![32]u8 {
        var params: [128]u8 = undefined;
        const attached = try self.fx.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{&self.target}), "");
        defer attached.deinit();
        return (cdp.stringAt(attached.value, "result.sessionId") orelse return error.AttachRefused)[0..32].*;
    }

    fn go(self: *Kept, page: []const u8, path: []const u8) !void {
        const fx = &self.fx;
        var address: [96]u8 = undefined;
        var params: [160]u8 = undefined;
        _ = fx.client.?.dropQueued("Page.loadEventFired");
        try fx.ok("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{try fx.url(&address, path)}), page);
        (try fx.awaitEvent("Page.loadEventFired", page, null)).deinit();
    }

    fn expect(self: *Kept, source: []const u8, expected: []const u8) !void {
        return self.expectOn(&self.session, source, expected);
    }

    fn expectOn(self: *Kept, session: []const u8, source: []const u8, expected: []const u8) !void {
        var buffer: [512]u8 = undefined;
        const answer = try self.fx.call("Runtime.evaluate", try std.fmt.bufPrint(&buffer, "{{\"expression\":\"{s}\",\"awaitPromise\":true}}", .{source}), session);
        defer answer.deinit();
        errdefer std.debug.print("{s}: {s}\n", .{ source, cdp.stringAt(answer.value, "error.message") orelse "another value" });
        try testing.expectEqualStrings(expected, cdp.stringAt(answer.value, "result.result.value") orelse return error.NoValue);
    }

    /// The worker answers while its page is kept, runs none of its own tasks, and does once the page is shown again, on the same session.
    fn answers(self: *Kept, still_runs: bool) !void {
        const fx = &self.fx;
        const waits = try fx.sendOnly("Runtime.evaluate", "{\"expression\":\"new Promise((done) => setTimeout(() => { self.ran = 'ran'; done(ran); }, 0))\",\"awaitPromise\":true}", &self.session);
        try self.expect("name", "its name");
        try fx.ok("Runtime.enable", "{}", &self.session);
        // A client written for Chrome, whose own session ends with the page there, attaches again: it has two then.
        const second = try self.attach();
        try testing.expect(!std.mem.eql(u8, &second, &self.session));
        try self.expectOn(&second, "name", "its name");
        for (0..20) |_| if (!still_runs) try self.expect("String(self.ran)", "undefined");
        if (!still_runs) try testing.expect(!try fx.answered(waits));
        _ = fx.client.?.dropQueued("Page.frameNavigated");
        (try fx.call("Runtime.evaluate", "{\"expression\":\"history.back()\"}", fx.page_session)).deinit();
        (try fx.awaitEvent("Page.frameNavigated", fx.page_session, null)).deinit();
        try self.expect("new Promise((done) => setTimeout(() => done(ran), 0))", "ran");
        try self.expectOn(&second, "ran", "ran");
        fx.allocator.free(try fx.evaluate("window.w ? 1 : Promise.reject('a new document')"));
    }
};

const shared = "window.w = new SharedWorker('/shared.js?kept', 'its name'); new Promise((r) => { w.port.onmessage = r; }).then(() => 1)";

test "a worker answers its client while its page is kept for going back" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var kept: Kept = try .open(gpa.allocator(), "window.w = new Worker('/dw.js?kept', {name: 'its name'}); new Promise((r) => { w.onmessage = r; }).then(() => 1)", "/dw.js?kept");
    defer kept.fx.close();
    try kept.answers(false);
}

test "a worker's own worker answers its client while their page is kept for going back" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var kept: Kept = try .open(gpa.allocator(),
        \\window.w = new Worker(URL.createObjectURL(new Blob([`self.inner = new Worker('${origin}/nested.js?kept', {name: 'its name'}); inner.onmessage = () => postMessage(1)`])));
        \\new Promise((r) => { w.onmessage = r; }).then(() => 1)
    , "/nested.js?kept");
    defer kept.fx.close();
    try kept.answers(false);
}

test "a shared worker answers its client while the only page that uses it is kept for going back" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var kept: Kept = try .open(gpa.allocator(), shared, "/shared.js?kept");
    defer kept.fx.close();
    try kept.answers(false);
}

test "a shared worker that another page uses goes on while one of its pages is kept, and answers its client" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var kept: Kept = try .open(gpa.allocator(), shared, "/shared.js?kept");
    defer kept.fx.close();
    const fx = &kept.fx;
    var params: [128]u8 = undefined;
    const other = try fx.call("Target.createTarget", "{\"url\":\"about:blank\"}", "");
    defer other.deinit();
    const on = try fx.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{cdp.stringAt(other.value, "result.targetId").?}), "");
    defer on.deinit();
    const page = cdp.stringAt(on.value, "result.sessionId").?;
    try fx.ok("Page.enable", "{}", page);
    try kept.go(page, "/kept.html");
    const uses = "{\"awaitPromise\":true,\"expression\":\"window.w = new SharedWorker('/shared.js?kept', 'its name'); new Promise((r) => { w.port.onmessage = r; }).then(() => 'used')\"}";
    const used = try fx.call("Runtime.evaluate", uses, page);
    defer used.deinit();
    try testing.expectEqualStrings("used", cdp.stringAt(used.value, "result.result.value") orelse "not used");
    try kept.answers(true);
}
