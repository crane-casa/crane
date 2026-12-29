//! The Debugger domain on the session of each kind of worker (GitHub #1234), and what a client does about a worker whose script runs on and on
//! (GitHub #2210): it has it stand in its loop, looks at it, and ends the script. A worker's session had no Debugger domain, and every command of it
//! waited for the worker's thread.
//!
//! Chrome 160 the same, but for one: a loop that a client begins at a breakpoint ends at nothing there (wpt-results/lanes/cmds1/evidence/
//! loopevery1863/{workerloop,breakloop}.py; asked on December 29, 2026). Firefox and Safari do not speak this protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const all_ways = @import("page_ways.zig").ways;
const Tab = @import("cmds1_tabs.zig").Tab;

const js = "Content-Type: text/javascript\r\n";
/// What each worker has: a function whose second line a client stops at.
const steps =
    \\self.rounds = 0;
    \\console.log('early');
    \\function step(n) {
    \\  const next = n + 1;
    \\  return next;
    \\}
    \\function run() {
    \\  console.log('in it');
    \\  for (;;) {
    \\    rounds++;
    \\  }
    \\}
;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/worker.js", steps, js },
};

const Kind = struct { type: []const u8, begins: [2][]const u8 };
const kinds = [_]Kind{
    .{ .type = "worker", .begins = .{ "w = new Worker('", "'), 1" } },
    .{ .type = "shared_worker", .begins = .{ "w = new SharedWorker('", "'), 1" } },
    .{ .type = "service_worker", .begins = .{ "navigator.serviceWorker.register('", "').then(() => 1)" } },
};

/// The session of a worker of `kind` that `page` makes, whose script has run.
fn workerOf(page: Tab, kind: Kind) !Tab {
    const from = page.fx.rec.log.items.len;
    const url = try page.format("{s}/worker.js?{d}", .{ page.fx.origin, from });
    try page.run(try page.format("{s}{s}{s}", .{ kind.begins[0], url, kind.begins[1] }));
    const waiting: @import("give_up").Deadline = .default();
    const target = search: while (waiting.on(kind.type)) {
        const listed = try Tab.browser(page.fx).ok("Target.getTargets", .{ .filter = &[_]struct { type: []const u8 }{.{ .type = kind.type }} });
        for (cdp.at(listed, "targetInfos").?.array.items) |info| {
            if (std.mem.eql(u8, cdp.stringAt(info, "url").?, url)) break :search cdp.stringAt(info, "targetId").?;
        }
    } else return error.NoWorker;
    const worker = try (Tab{ .fx = page.fx, .target = target }).another();
    _ = try worker.hears("Inspector.workerScriptLoaded", from, &.{});
    for ([_][]const u8{ "Runtime.enable", "Debugger.enable" }) |method| _ = try worker.ok(method, .{});
    return worker;
}

/// `one` for a worker of each kind, with the pages of the browser on threads of it, and in processes of their own.
fn inEach(one: *const fn (page: Tab, worker: Tab) anyerror!void) !void {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        for (kinds) |kind| {
            errdefer std.debug.print("a {s}\n", .{kind.type});
            var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
            try fx.start(.{}, &pages);
            defer fx.stop();
            const page: Tab = .first(&fx);
            try page.go("/page");
            const worker = try workerOf(page, kind);
            try one(page, worker);
        }
    }
}

test "a client sets a breakpoint in a worker, looks at what stands there and lets it go on, and the page goes on all the time" {
    try inEach(breaks);
}

fn breaks(page: Tab, worker: Tab) !void {
    // What its script logged and is, for a client that came after it. (The first script that it is told of: it has no other.)
    const logged = worker.fx.rec.at(try worker.hears("Runtime.consoleAPICalled", 0, &.{}));
    try testing.expectEqualStrings("early", cdp.stringAt(cdp.at(logged, "params.args").?.array.items[0], "value").?);
    const parsed = worker.fx.rec.at(try worker.hears("Debugger.scriptParsed", 0, &.{}));
    errdefer std.debug.print("{f}\n", .{std.json.fmt(parsed, .{})});
    const source = try worker.ok("Debugger.getScriptSource", .{ .scriptId = cdp.stringAt(parsed, "params.scriptId").? });
    try testing.expectEqualStrings(steps, cdp.stringAt(source, "scriptSource").?);
    const set = try worker.ok("Debugger.setBreakpointByUrl", .{ .urlRegex = "worker[.]js", .lineNumber = 4 });
    var from = worker.fx.rec.log.items.len;
    const stepped = try worker.tell("Runtime.evaluate", .{ .expression = "String(step(1))" });
    const paused = worker.fx.rec.at(try worker.hears("Debugger.paused", from, &.{}));
    const frame = cdp.at(paused, "params.callFrames").?.array.items[0];
    try testing.expectEqualStrings("step", cdp.stringAt(frame, "functionName").?);
    try page.expect("2", "new Promise(done => setTimeout(() => done(1 + 1)))");
    const there = try worker.ok("Debugger.evaluateOnCallFrame", .{ .callFrameId = cdp.stringAt(frame, "callFrameId").?, .expression = "String(next)" });
    try testing.expectEqualStrings("2", cdp.stringAt(there, "result.value").?);
    // The next line, and on.
    from = worker.fx.rec.log.items.len;
    _ = try worker.ok("Debugger.stepOver", .{});
    _ = try worker.hears("Debugger.paused", from, &.{});
    _ = try worker.ok("Debugger.resume", .{});
    try testing.expectEqualStrings("2", cdp.stringAt(worker.fx.rec.at(try worker.answerAt(stepped)), "result.result.value").?);
    _ = try worker.ok("Debugger.removeBreakpoint", .{ .breakpointId = cdp.stringAt(set, "breakpointId").? });
    try worker.expect("3", "step(2)");
}

test "a client has a worker stand in its loop, and ends the script" {
    try inEach(ends);
}

fn ends(_: Tab, worker: Tab) !void {
    for ([_][]const u8{ "setTimeout(run)", "Promise.resolve().then(run)" }) |script| {
        errdefer std.debug.print("{s}\n", .{script});
        var from = worker.fx.rec.log.items.len;
        // (The microtasks of an evaluation are its own.)
        _ = try worker.tell("Runtime.evaluate", .{ .expression = script });
        _ = try worker.hears("Runtime.consoleAPICalled", from, &.{});
        from = worker.fx.rec.log.items.len;
        _ = try worker.ok("Debugger.pause", .{});
        const paused = worker.fx.rec.at(try worker.hears("Debugger.paused", from, &.{}));
        try testing.expectEqualStrings("run", cdp.stringAt(cdp.at(paused, "params.callFrames").?.array.items[0], "functionName").?);
        _ = try worker.ok("Debugger.resume", .{});
        // At a line of it, while it runs.
        from = worker.fx.rec.log.items.len;
        const set = try worker.ok("Debugger.setBreakpointByUrl", .{ .urlRegex = "worker[.]js", .lineNumber = 9 });
        _ = try worker.hears("Debugger.paused", from, &.{});
        _ = try worker.ok("Debugger.removeBreakpoint", .{ .breakpointId = cdp.stringAt(set, "breakpointId").? });
        _ = try worker.ok("Debugger.resume", .{});
        try worker.refused("No.such", .{}, -32601, "'No.such' wasn't found");
        _ = try worker.ok("Runtime.terminateExecution", .{});
        try worker.expect("true", "rounds > 0");
    }
}

test "a loop that a client begins at a breakpoint of a worker ends, and the worker goes on from there" {
    try inEach(endsAtABreakpoint);
}

fn endsAtABreakpoint(_: Tab, worker: Tab) !void {
    var from = worker.fx.rec.log.items.len;
    const stood = try worker.tell("Runtime.evaluate", .{ .expression = "debugger; 'it went on'" });
    _ = try worker.hears("Debugger.paused", from, &.{});
    from = worker.fx.rec.log.items.len;
    const looped = try worker.tell("Runtime.evaluate", .{ .expression = "run()" });
    _ = try worker.hears("Runtime.consoleAPICalled", from, &.{});
    _ = try worker.ok("Runtime.terminateExecution", .{});
    _ = try worker.answerAt(looped);
    _ = try worker.ok("Debugger.resume", .{});
    try testing.expectEqualStrings("it went on", cdp.stringAt(worker.fx.rec.at(try worker.answerAt(stood)), "result.result.value").?);
}

test "a worker that stands at a breakpoint goes on when its client leaves, and ends when its page ends it" {
    for (all_ways) |pages_in| {
        errdefer std.debug.print("the pages have {t}\n", .{pages_in});
        var fx: events.Fixture = .{ .own_processes = pages_in == .processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        const worker = try workerOf(page, kinds[0]);
        var from = fx.rec.log.items.len;
        _ = try worker.tell("Runtime.evaluate", .{ .expression = "debugger; postMessage('it went on')" });
        try page.run("said = new Promise(done => w.onmessage = event => done(event.data)), 1");
        _ = try worker.hears("Debugger.paused", from, &.{});
        try worker.detach();
        try page.expect("it went on", "said");
        const other = try workerOf(page, kinds[0]);
        from = fx.rec.log.items.len;
        _ = try other.tell("Runtime.evaluate", .{ .expression = "debugger; 1" });
        _ = try other.hears("Debugger.paused", from, &.{});
        try page.run("w.terminate(), 1");
        _ = try Tab.browser(&fx).hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = other.session }});
        // And one with the browser.
        const last = try workerOf(page, kinds[1]);
        from = fx.rec.log.items.len;
        _ = try last.tell("Runtime.evaluate", .{ .expression = "debugger; 1" });
        _ = try last.hears("Debugger.paused", from, &.{});
    }
}
