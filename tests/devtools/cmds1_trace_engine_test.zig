//! What a trace that a client records has of a page's scripts (CDP's Tracing domain; GitHub #415): what was compiled, which timers and callbacks
//! ran and which events were heard, what the page's console timed, the engine's collections, and where its scripts were from moment to moment.
//!
//! The names, categories and members are those that Chrome 160.0.8195.19 gave for a page like this one (evidence: trace/ in
//! wpt-results/lanes/cmds1/t65-client/evidence/). Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const traces = @import("cmds1_trace_test.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const Trace = traces.Trace;
const int = traces.int;

const Value = std.json.Value;

const script =
    \\clearTimeout(setTimeout(function never() {}, 100000));
    \\setTimeout(function named() { console.time('span'); console.timeEnd('span'); console.timeStamp('stamp'); }, 20);
    \\let ran = 0; const every = setInterval(function ticks() { if (++ran == 3) { clearInterval(every); done.push('interval'); } }, 10);
    \\const done = [];
    \\cancelAnimationFrame(requestAnimationFrame(function never() {}));
    \\requestAnimationFrame(function frame() { document.dispatchEvent(new Event('own')); done.push('frame'); });
    \\document.addEventListener('own', function heard() {});
    \\document.dispatchEvent(new Event('unheard'));
    \\requestIdleCallback(function idle() { done.push('idle'); }, { timeout: 5000 });
    \\function hot(times) { let n = 0; for (let i = 0; i < times * 1e6; i++) n += i % 7; return n > 0; }
    \\function garbage() { const kept = []; for (let i = 0; i < 1000000; i++) kept[i % 1000] = { i, list: [i] }; return kept.length; }
;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script src=/script.js></script>\n<script type=module>import '/module.js'; done.push('module');</script>", "" },
    .{ "/script.js", script, "Content-Type: text/javascript\r\n" },
    .{ "/module.js", "export const x = 1;", "Content-Type: text/javascript\r\n" },
    .{ "/other", "<!doctype html><title>other</title>", "" },
};

/// How many records called `name` have `value` at `path`.
fn countOf(trace: *const Trace, name: []const u8, path: []const u8, value: i64) usize {
    var found: usize = 0;
    for (trace.list) |event| {
        if (std.mem.eql(u8, cdp.stringAt(event, "name").?, name) and int(event, path) == value) found += 1;
    }
    return found;
}

fn expectWithin(inner: Value, outer: Value) !void {
    try testing.expectEqual(int(outer, "pid"), int(inner, "pid"));
    try testing.expectEqual(int(outer, "tid"), int(inner, "tid"));
    try testing.expect(int(inner, "ts") >= int(outer, "ts"));
    const long = if (cdp.at(inner, "dur")) |dur| dur.integer else 0;
    try testing.expect(int(inner, "ts") + long <= int(outer, "ts") + int(outer, "dur"));
}

test "a trace has a page's timers, callbacks, dispatches, compiles and console, each with what it was for" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        _ = try page.ok("Tracing.start", traces.Start{});
        try page.go("/page");
        _ = try page.says("new Promise(settle => (function look() { if (done.length == 4) settle('done'); else setTimeout(look, 20); })())");
        const trace = try Trace.endBy(page);
        try testing.expect(trace.is_whole);
        const url = try page.format("{s}/script.js", .{fx.origin});
        const frame = page.target;

        // A timer, from the call that sets it to the one of its handler.
        const never = try trace.where("TimerRemove", "args.data.frame", frame);
        try testing.expectEqual(100_000, int(try trace.where("TimerInstall", "args.data.frame", frame), "args.data.timeout"));
        try testing.expectEqualStrings("I", cdp.stringAt(never, "ph").?);
        try testing.expectEqual(0, countOf(&trace, "TimerFire", "args.data.timerId", int(never, "args.data.timerId")));
        const named = try trace.where("FunctionCall", "args.data.functionName", "named");
        const fired = for (trace.list) |event| {
            if (std.mem.eql(u8, cdp.stringAt(event, "name").?, "TimerFire")) expectWithin(named, event) catch continue else continue;
            break event;
        } else return error.NoTimer;
        try testing.expectEqualStrings(frame, cdp.stringAt(fired, "args.data.frame").?);
        for (trace.list) |event| {
            if (!std.mem.eql(u8, cdp.stringAt(event, "name").?, "TimerInstall") or int(event, "args.data.timerId") != int(fired, "args.data.timerId")) continue;
            break try testing.expect(int(event, "args.data.timeout") == 20 and cdp.at(event, "args.data.singleShot").?.bool);
        } else return error.NeverSet;
        const interval = for (trace.list) |event| {
            if (std.mem.eql(u8, cdp.stringAt(event, "name").?, "TimerInstall") and !cdp.at(event, "args.data.singleShot").?.bool) break event;
        } else return error.NoInterval;
        try testing.expectEqual(3, countOf(&trace, "TimerFire", "args.data.timerId", int(interval, "args.data.timerId")));

        // A frame's callback, and the idle one.
        const cancelled = try trace.where("CancelAnimationFrame", "args.data.frame", frame);
        try testing.expectEqual(1, countOf(&trace, "RequestAnimationFrame", "args.data.id", int(cancelled, "args.data.id")));
        try testing.expectEqual(0, countOf(&trace, "FireAnimationFrame", "args.data.id", int(cancelled, "args.data.id")));
        const animated = try trace.where("FireAnimationFrame", "args.data.frame", frame);
        try testing.expectEqual(1, countOf(&trace, "RequestAnimationFrame", "args.data.id", int(animated, "args.data.id")));
        try expectWithin(try trace.where("FunctionCall", "args.data.functionName", "frame"), animated);
        const idle = try trace.where("FireIdleCallback", "args.data.frame", frame);
        const asked = try trace.where("RequestIdleCallback", "args.data.frame", frame);
        try testing.expectEqual(5000, int(asked, "args.data.timeout"));
        try testing.expectEqual(int(asked, "args.data.id"), int(idle, "args.data.id"));
        try testing.expect(!cdp.at(idle, "args.data.timedOut").?.bool);

        // An event that somebody hears, with what heard it inside.
        const own = try trace.where("EventDispatch", "args.data.type", "own");
        try testing.expectEqualStrings("devtools.timeline", cdp.stringAt(own, "cat").?);
        try expectWithin(own, animated);
        for (trace.list) |event| if (std.mem.eql(u8, cdp.stringAt(event, "name").?, "EventDispatch")) try testing.expect(!std.mem.eql(u8, cdp.stringAt(event, "args.data.type").?, "unheard"));

        // What was compiled, which is a part of what was run.
        const compiled = try trace.where("v8.compile", "args.fileName", url);
        try testing.expectEqualStrings("v8,devtools.timeline", cdp.stringAt(compiled, "cat").?);
        try testing.expectEqualStrings(url, cdp.stringAt(compiled, "args.data.url").?);
        try expectWithin(compiled, try trace.where("EvaluateScript", "args.data.url", url));
        _ = try trace.where("v8.compileModule", "args.fileName", try page.format("{s}/module.js", .{fx.origin}));
        _ = try trace.where("v8.compileModule", "args.fileName", try page.format("{s}/page", .{fx.origin}));

        // The page's console.
        const from = try trace.where("span", "ph", "b");
        const to = try trace.where("span", "ph", "e");
        try testing.expectEqualStrings("blink.console", cdp.stringAt(from, "cat").?);
        try testing.expectEqualStrings(cdp.stringAt(from, "id2.local").?, cdp.stringAt(to, "id2.local").?);
        try testing.expect(int(from, "ts") >= int(named, "ts") and int(from, "ts") <= int(to, "ts"));
        const stamp = try trace.where("TimeStamp", "args.data.message", "stamp");
        try testing.expectEqualStrings(frame, cdp.stringAt(stamp, "args.data.frame").?);
    }
}

/// The samples of the one profile that `trace` has.
const Samples = struct {
    trace: *const Trace,
    profile: Value,

    fn of(trace: *const Trace) !Samples {
        const profile = try trace.where("Profile", "ph", "P");
        try testing.expectEqual(1, trace.count("Profile"));
        const thread = try trace.where("thread_name", "args.name", "CrRendererMain");
        try testing.expect(int(thread, "pid") == int(profile, "pid") and int(thread, "tid") == int(profile, "tid"));
        return .{ .trace = trace, .profile = profile };
    }

    /// Those in the function `name` of the script at `url`, between `from` and `to`. (The thread that samples may stand between its look at the clock and that at the
    /// page: one now and then is of a moment before.)
    fn expectIn(self: *const Samples, name: []const u8, url: []const u8, from: i64, to: i64) !void {
        var at = int(self.profile, "args.data.startTime");
        var node: i64 = 0;
        var found: usize = 0;
        var beside: usize = 0;
        for (self.trace.list) |event| {
            if (!std.mem.eql(u8, cdp.stringAt(event, "name").?, "ProfileChunk")) continue;
            try testing.expectEqualStrings(cdp.stringAt(self.profile, "id").?, cdp.stringAt(event, "id").?);
            if (cdp.at(event, "args.data.cpuProfile.nodes")) |nodes| for (nodes.array.items) |one| {
                if (!std.mem.eql(u8, cdp.stringAt(one, "callFrame.functionName").?, name)) continue;
                try testing.expectEqualStrings(url, cdp.stringAt(one, "callFrame.url").?);
                node = int(one, "id");
            };
            const samples = (cdp.at(event, "args.data.cpuProfile.samples") orelse continue).array.items;
            const deltas = cdp.at(event, "args.data.timeDeltas").?.array.items;
            try testing.expectEqual(samples.len, deltas.len);
            for (samples, deltas) |sample, delta| {
                at += delta.integer;
                if (node == 0 or sample.integer != node) continue;
                // (What a page reads of the time is coarser: a tenth of a millisecond.)
                if (at >= from and at <= to + 100) found += 1 else beside += 1;
            }
        }
        errdefer std.debug.print("{d} samples between the marks, {d} beside them\n", .{ found, beside });
        try testing.expect(found > 1 and beside * 4 < found);
    }

    /// The last chunk says that there is none behind it.
    fn expectEnds(self: *const Samples) !void {
        var last: ?Value = null;
        for (self.trace.list) |event| if (std.mem.eql(u8, cdp.stringAt(event, "name").?, "ProfileChunk")) {
            last = event;
        };
        try testing.expect(cdp.at(last.?, "args.data.endTime") != null);
    }
};

test "a trace has the engine's collections, and where a page's scripts were from moment to moment" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        const url = try page.format("{s}/script.js", .{fx.origin});
        // Twice: nothing of the first is in the second.
        for (0..2) |_| {
            _ = try page.ok("Tracing.start", traces.Start{});
            try page.run("performance.mark('from'); hot(100); performance.mark('to'); garbage()");
            _ = try page.ok("HeapProfiler.collectGarbage", .{});
            const trace = try Trace.endBy(page);
            try testing.expect(trace.is_whole);
            const samples: Samples = try .of(&trace);
            // The two clocks are one: the page's own marks have all of the samples between them.
            try samples.expectIn("hot", url, int(try trace.where("from", "ph", "I"), "ts"), int(try trace.where("to", "ph", "I"), "ts"));
            try samples.expectEnds();
            const young = try trace.where("MinorGC", "cat", "devtools.timeline,v8");
            try testing.expect(int(young, "args.usedHeapSizeBefore") > int(young, "args.usedHeapSizeAfter"));
            try testing.expect(int(young, "args.usedHeapSizeAfter") > 0 and int(young, "dur") >= 0);
            const full = try trace.where("MajorGC", "cat", "devtools.timeline,v8");
            try testing.expect(int(full, "args.usedHeapSizeBefore") > 0);
        }
        // Who did not ask for them has none.
        var start: traces.Start = .{};
        start.traceConfig.includedCategories = &.{"blink.user_timing"};
        _ = try page.ok("Tracing.start", start);
        try page.run("performance.mark('alone'); hot(10); garbage()");
        const plain = try Trace.endBy(page);
        try testing.expect(plain.is_whole and plain.count("alone") == 1);
        for ([_][]const u8{ "Profile", "ProfileChunk", "MinorGC", "TimerInstall", "EventDispatch" }) |name| try testing.expectEqual(0, plain.count(name));
    }
}

test "a trace ends whole while a script of its page runs on, and where the debugger has one paused" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes, .close_wait_ms = 60_000 };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page: Tab = .first(&fx);
        try page.go("/page");
        const other = try page.another();

        _ = try other.ok("Tracing.start", traces.Start{});
        const looped = try page.tell("Runtime.evaluate", .{ .expression = "performance.mark('looping'); fetch('/looping'); for (;;) hot(1)" });
        // (Its request says that it runs: the page answers nobody until the end.)
        try testing.expect(fx.site.awaitAsked("/looping"));
        const trace = try Trace.endBy(other);
        try testing.expect(trace.is_whole);
        try (try Samples.of(&trace)).expectEnds();
        try testing.expectEqual(1, trace.count("looping"));
        _ = try other.ok("Runtime.terminateExecution", .{});
        _ = try page.answerAt(looped);

        _ = try page.ok("Debugger.enable", .{});
        _ = try other.ok("Tracing.start", traces.Start{});
        const from = fx.rec.log.items.len;
        const paused = try page.tell("Runtime.evaluate", .{ .expression = "performance.mark('before'); hot(20); debugger" });
        _ = try page.hears("Debugger.paused", from, &.{});
        const stands = try Trace.endBy(other);
        try testing.expect(stands.is_whole and stands.count("before") == 1);
        // (The engine has not said the last of its samples, for that takes a step of a script.)
        _ = try Samples.of(&stands);
        _ = try page.ok("Debugger.resume", .{});
        _ = try page.answerAt(paused);
    }
}

test "a page that goes with a trace of its scripts, and a client that does, leave nothing" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes, .close_wait_ms = 60_000 };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const browser: Tab = .browser(&fx);
        const page: Tab = .first(&fx);
        try page.go("/page");
        _ = try browser.ok("Tracing.start", traces.Start{});
        // A context's page has a Browser of its own, which goes with it.
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        const goes = try page.opened("/page", context);
        try goes.run("hot(20)");
        _ = try browser.ok("Target.disposeBrowserContext", .{ .browserContextId = context });
        try page.run("hot(20)");
        const trace = try Trace.endBy(browser);
        // Each has a profile. That of the page which went may stop where it was, with no end said.
        try testing.expectEqual(2, trace.count("Profile"));
        var ends: usize = 0;
        for (trace.list) |event| if (std.mem.eql(u8, cdp.stringAt(event, "name").?, "ProfileChunk")) {
            ends += @intFromBool(cdp.at(event, "args.data.endTime") != null);
        };
        try testing.expect(ends >= 1);

        // The client goes in the middle, and the next one begins at once.
        const other = try page.another();
        _ = try other.ok("Tracing.start", traces.Start{});
        try page.run("hot(20)");
        try other.detach();
        _ = try page.ok("Tracing.start", traces.Start{});
        try page.run("hot(20)");
        const next = try Trace.endBy(page);
        try testing.expect(next.is_whole);
        try (try Samples.of(&next)).expectEnds();
        // And the server ends in the middle of one.
        _ = try browser.ok("Tracing.start", traces.Start{});
        try page.run("hot(5)");
    }
}
