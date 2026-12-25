//! Lane evt657, scheduler (GitHub #58): Long Tasks. A task that keeps the event loop for 50 ms or more is told to every window of its
//! page, with whose script it ran (dom.long_tasks).
//!
//! The web tests of longtask-timing/ have one kind of task each, on a page served over HTTP. These have every kind that the loop times
//! in a way of its own - a timer's while a frame is open, a frame's, a listener's, a microtask's, a posted one's - and each name.
//!
//! A task is long on the Browser's virtual clock: `busy(ms)` moves it, as real time moves under a long script, and no real time passes.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");
const html = @import("html");
const dom = @import("dom");
const platform = @import("platform");
const give_up = @import("give_up");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const loop_settle = @import("loop_settle.zig");

const Case = struct {
    what: []const u8,
    /// An async function's body, that answers with a text.
    script: []const u8,
    answer: []const u8,
};

const helpers =
    \\globalThis.busy = (ms) => advanceClock(typeof ms === 'number' ? ms : 55);
    \\// What follows begins later than the page did.
    \\busy(5);
    \\const now = () => performance.mark('now').startTime;
    \\// The next long task that `win` hears of, `act` having made one.
    \\const next = (win, act) => new Promise((said) => { const observer = new win.PerformanceObserver((list) => { observer.disconnect(); said(list.getEntries()); }); observer.observe({ entryTypes: ['longtask'] }); act(); });
    \\const about = ({ name, entryType, duration, startTime, attribution: [a, ...more] }) => [name, entryType, duration >= 50 && Number.isInteger(duration) ? 'long' : duration, startTime > 0 && startTime + duration <= now() ? 'then' : startTime, a.name, a.entryType, a.startTime, a.duration, a.containerType, a.containerId, a.containerName, a.containerSrc, more.length].join();
    \\const frame = (attributes) => { const f = document.createElement('iframe'); for (const [name, value] of Object.entries(attributes)) f.setAttribute(name, value); return document.body.appendChild(f); };
    \\const plain = 'self,longtask,long,then,unknown,taskattribution,0,0,window,,,,0';
;

const cases = [_]Case{
    .{
        .what = "each kind of task, one entry for one task",
        .script =
        \\const seen = [];
        \\const kinds = {
        \\  timer: () => setTimeout(busy),
        \\  'timer while a frame is open': () => { requestAnimationFrame(() => {}); setTimeout(busy); },
        \\  frame: () => requestAnimationFrame(() => busy()),
        \\  listener: () => { addEventListener('message', () => busy(), { once: true }); postMessage(1, '*'); },
        \\  microtask: () => setTimeout(() => { Promise.resolve().then(() => busy()); }),
        \\  'posted task': () => { scheduler.postTask(() => busy(), { priority: 'background' }); },
        \\  'two halves': () => setTimeout(() => { busy(30); queueMicrotask(() => busy(30)); }),
        \\  idle: () => requestIdleCallback(() => busy()),
        \\};
        \\for (const [kind, act] of Object.entries(kinds)) {
        \\  const entries = await next(self, act);
        \\  if (entries.length !== 1 || about(entries[0]) !== plain) seen.push(kind + ': ' + entries.map(about).join(' and '));
        \\}
        \\return seen.join('; ') || 'as it should';
        ,
        .answer = "as it should",
    },
    .{
        .what = "a short task is none, one before the observer is there for it, and the timeline has none of them",
        .script =
        \\await next(self, () => setTimeout(busy));
        \\const before = await new Promise((said) => { const all = []; const observer = new PerformanceObserver((list) => { all.push(...list.getEntries()); if (all.at(-1).entryType === 'mark') { observer.disconnect(); said(all.filter((e) => e.entryType === 'longtask').length); } }); observer.observe({ type: 'longtask', buffered: true }); observer.observe({ type: 'mark' }); setTimeout(() => { busy(5); performance.mark('over'); }, 1); });
        \\return [before >= 1, performance.getEntriesByType('longtask').length, performance.getEntries().filter((e) => e.entryType === 'longtask').length, PerformanceObserver.supportedEntryTypes.includes('longtask'), PerformanceObserver.supportedEntryTypes.includes('taskattribution')].join();
        ,
        .answer = "true,0,0,true,false",
    },
    .{
        .what = "what a window is told of the task of another one of its page, by where that one is",
        .script =
        \\const child = frame({ id: 'one', name: 'first', src: 'about:blank' }), sibling = frame({ id: 'two' });
        \\const inner = child.contentDocument.body.appendChild(child.contentDocument.createElement('iframe')); inner.id = 'below';
        \\const windows = { page: self, child: child.contentWindow, sibling: sibling.contentWindow, inner: inner.contentWindow };
        \\const heard = async (who) => {
        \\  const all = Promise.all(Object.values(windows).map((win) => next(win, () => {})));
        \\  windows[who].eval('setTimeout(() => top.busy(55))');
        \\  return who + ': ' + (await all).map(([e, more], i) => Object.keys(windows)[i] + ' ' + e.name + ' (' + [e.attribution[0].containerType, e.attribution[0].containerId, e.attribution[0].containerName, e.attribution[0].containerSrc] + ')' + (more ? ' and more' : '')).join(', ');
        \\};
        \\return [await heard('page'), await heard('child'), await heard('inner')].join('; ');
        ,
        .answer = "page: page self (window,,,), child same-origin-ancestor (window,,,), sibling same-origin-ancestor (window,,,), inner same-origin-ancestor (window,,,); " ++
            "child: page same-origin-descendant (iframe,one,first,about:blank), child self (iframe,one,first,about:blank), sibling same-origin (iframe,one,first,about:blank), inner same-origin-ancestor (iframe,one,first,about:blank); " ++
            "inner: page same-origin-descendant (iframe,below,,), child same-origin-descendant (iframe,below,,), sibling same-origin (iframe,below,,), inner self (iframe,below,,)",
    },
    .{
        .what = "a task that ran the scripts of two windows is nobody's",
        .script =
        \\const win = frame({ id: 'other' }).contentWindow;
        \\win.eval('addEventListener("both", () => top.busy(30))');
        \\const [first] = await next(self, () => setTimeout(() => { busy(30); win.dispatchEvent(new win.Event('both')); }));
        \\const [second] = await next(self, () => setTimeout(busy));
        \\return [about(first), second.name].join('; ');
        ,
        .answer = "multiple-contexts,longtask,long,then,unknown,taskattribution,0,0,window,,,,0; self",
    },
    .{
        .what = "its objects",
        .script =
        \\const [entry] = await next(self, () => setTimeout(busy));
        \\const { attribution } = entry, [one] = attribution;
        \\const refused = [() => new PerformanceLongTaskTiming(), () => new TaskAttributionTiming()].every((make) => { try { make(); } catch (e) { return e instanceof TypeError; } });
        \\TestUtils.gc(); TestUtils.gc();
        \\return [entry.attribution === attribution, Object.isFrozen(attribution), entry.attribution[0] === one, entry instanceof PerformanceLongTaskTiming && entry instanceof PerformanceEntry, one instanceof TaskAttributionTiming && one instanceof PerformanceEntry, Object.keys(entry.toJSON()).sort(), Object.keys(one.toJSON()).sort(), refused].join('; ');
        ,
        .answer = "true; true; true; true; true; attribution,duration,entryType,id,name,navigationId,startTime; containerId,containerName,containerSrc,containerType,duration,entryType,id,name,navigationId,startTime; true",
    },
};

/// `advanceClock(ms)`: the testing platform's advanceClock for the Browser whose platform state is `data`, called from inside a script.
fn advanceSteps(data: ?*anyopaque, args: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    const browser_platform: *platform.BrowserPlatform = @ptrCast(@alignCast(data.?));
    if (args.len == 0 or args[0] != .number) return runtime.EngineError.TypeError;
    const ms = args[0].number;
    if (!(ms > 0) or ms > 1_000) return runtime.EngineError.TypeError;
    platform.adapter.advanceClock(browser_platform, @intFromFloat(ms * std.time.ns_per_ms));
    return .undefined;
}

fn everyCase() !void {
    var failed = false;
    for (cases) |case| {
        // It outlives the realm that it is defined on: the Browser ends first.
        var advance: runtime.BuiltinFunction = .{ .steps = advanceSteps, .data = null };
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true, .platform = .{ .virtual_clock = true } });
        defer browser.deinit();
        const state = browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
        advance.data = state.browser orelse return error.NoPlatformState;
        try browser.navigateWithOptions("https://evt657-s4.test/page.html", .window, .{ .skip_load = true });
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "https://evt657-s4.test/page.html" });
        try loop_settle.settle(browser);
        try engine.defineBuiltinFunction(browser.getRealm() orelse return error.NoRealm, "advanceClock", 1, &advance);
        const source = try std.fmt.allocPrint(testing.allocator, "globalThis.answer = undefined; (async () => {{ {s} {s} }})().then((a) => {{ answer = a; }}, (e) => {{ answer = 'failed: ' + e + e.stack; }});", .{ helpers, case.script });
        defer testing.allocator.free(source);
        try page.runScript(source);
        try loop_settle.settle(browser);
        const found = try page.evaluateScriptToString("String(answer)", testing.allocator);
        defer testing.allocator.free(found);
        testing.expectEqualStrings(case.answer, found) catch {
            std.debug.print("{s}\n", .{case.what});
            failed = true;
        };
    }
    try testing.expect(!failed);
}

test "evt657 s4: a long task is told to every window of its page, once, with whose script it ran" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try everyCase();
}

/// A frame of another origin has a time of its own for its scripts and for its events (Long Animation Frames), and the page above hears an
/// event in the middle of the frame's task, that it has loaded: whatever is timed by itself in it, a task is one, and whose script ran is
/// known at its end.
fn ofAnotherOrigin() !void {
    var ours: runtime.BuiltinFunction = .{ .steps = advanceSteps, .data = null };
    var theirs: runtime.BuiltinFunction = .{ .steps = advanceSteps, .data = null };
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true, .platform = .{ .virtual_clock = true } });
    defer browser.deinit();
    const state = browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
    ours.data = state.browser orelse return error.NoPlatformState;
    theirs.data = ours.data;
    try browser.navigateWithOptions("https://evt657-s4.test/page.html", .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(
        \\<!doctype html><body><input id="ours">
        \\<iframe id="other" sandbox="allow-scripts" srcdoc="<script>
        \\  const acts = { nothing() {}, post() { parent.postMessage('of the frame', '*'); } };
        \\  addEventListener('message', (e) => { advanceClock(55); acts[e.data](); advanceClock(5); });
        \\</script>"></iframe></body>
    , .{ .base_url = "https://evt657-s4.test/page.html" });
    try loop_settle.settle(browser);
    try engine.defineBuiltinFunction(browser.getRealm() orelse return error.NoRealm, "advanceClock", 1, &ours);
    const document: *runtime.Instance = @ptrCast(@alignCast(page.document_instance orelse return error.NoDocument));
    var children = dom.navigables.childNavigablesInAllTreesOf(document, testing.allocator);
    defer children.deinit(testing.allocator);
    try testing.expectEqual(1, children.items.len);
    const inner: *runtime.Instance = @ptrCast(@alignCast(children.items[0].browsing_context.getActiveDocument() orelse return error.NoDocument));
    try engine.defineBuiltinFunction(inner.ctx, "advanceClock", 1, &theirs);
    try page.runScript(
        \\globalThis.heard = [];
        \\globalThis.blurs = 0;
        \\ours.addEventListener('blur', () => { blurs++; });
        \\new PerformanceObserver((list) => { for (const { name, duration, attribution: [a] } of list.getEntries()) heard.push([name, duration, a.containerType, a.containerId].join(' ')); }).observe({ entryTypes: ['longtask'] });
        \\addEventListener('message', () => { advanceClock(1); });
    );
    const Act = struct { script: []const u8, heard: []const u8 };
    for ([_]Act{
        .{ .script = "other.contentWindow.postMessage('nothing', '*');", .heard = "cross-origin-descendant 60 iframe other" },
        .{ .script = "other.contentWindow.postMessage('post', '*');", .heard = "cross-origin-descendant 60 iframe other" },
        // An event of the page's in its own tasks.
        .{ .script = "ours.focus(); setTimeout(() => { advanceClock(55); ours.blur(); advanceClock(5); });", .heard = "self 60 window " },
        .{ .script = "ours.focus(); requestAnimationFrame(() => { advanceClock(55); ours.blur(); advanceClock(5); });", .heard = "self 60 window " },
        // The frame's next document, whose task it is that the page hears of its load in.
        .{ .script = "other.onload = () => { advanceClock(60); }; other.srcdoc = '<p>';", .heard = "self 60 window " },
    }) |act| {
        try page.runScript("heard.length = 0;");
        try page.runScript(act.script);
        try loop_settle.settle(browser);
        const found = try page.evaluateScriptToString("heard.join(' and ')", testing.allocator);
        defer testing.allocator.free(found);
        errdefer std.debug.print("{s}\n", .{act.script});
        try testing.expectEqualStrings(act.heard, found);
    }
    const blurs = try page.evaluateScriptToString("String(blurs)", testing.allocator);
    defer testing.allocator.free(blurs);
    try testing.expectEqualStrings("2", blurs);
}

/// Answers each request for a frame with the beginning of a document, and with its last bytes, the end of the body in the same packet,
/// when the test lets them go: so they are there together, for a document that has its parser.
const FrameServer = struct {
    listener: LoopbackListener,
    thread: std.Thread = undefined,
    last: []const u8 = "",
    let_go: std.atomic.Value(bool) = .init(false),
    stopping: std.atomic.Value(bool) = .init(false),

    const head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n";
    /// (Past what a browser waits for before it decides on an encoding.)
    const beginning = "<!doctype html><p id=begun><!--" ++ &@as([2048:0]u8, @splat('x')) ++ "-->";

    fn serve(self: *FrameServer) void {
        while (self.listener.accept()) |stream| {
            self.answer(stream) catch {};
            stream.close(testing.io);
        }
    }

    fn answer(self: *FrameServer, stream: std.Io.net.Stream) !void {
        var in: [4096]u8 = undefined;
        var reader = stream.reader(testing.io, &in);
        try reader.interface.fillMore();
        var out: [4096]u8 = undefined;
        var writer = stream.writer(testing.io, &out);
        const w = &writer.interface;
        if (!std.mem.startsWith(u8, reader.interface.buffered(), "GET /frame.html ")) {
            try w.writeAll("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return w.flush();
        }
        try w.print("{s}{x}\r\n{s}\r\n", .{ head, beginning.len, beginning });
        try w.flush();
        const waiting: give_up.Deadline = .default();
        while (!self.let_go.swap(false, .acquire)) {
            if (self.stopping.load(.acquire) or !waiting.on("the last bytes of the frame")) return;
            testing.io.sleep(.fromMilliseconds(2), .awake) catch {};
        }
        try w.print("{x}\r\n{s}\r\n0\r\n\r\n", .{ self.last.len, self.last });
        try w.flush();
    }

    fn stop(self: *FrameServer) void {
        self.stopping.store(true, .release);
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }
};

/// The end of a document, all of whose bytes are there, is parsed, and hears that it has loaded, in one task of the event loop, and so does
/// the page that it is a frame of. In the standard the load is a task of its own.
fn aFrameThatLoads() !void {
    var server: FrameServer = .{ .listener = try .open(.{}) };
    server.thread = try std.Thread.spawn(.{}, FrameServer.serve, .{&server});
    defer server.stop();
    var advance: runtime.BuiltinFunction = .{ .steps = advanceSteps, .data = null };
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true, .platform = .{ .virtual_clock = true } });
    defer browser.deinit();
    const state = browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
    advance.data = state.browser orelse return error.NoPlatformState;
    const address = try std.fmt.allocPrint(testing.allocator, "http://127.0.0.1:{d}/page.html", .{server.listener.port()});
    defer testing.allocator.free(address);
    try browser.navigateWithOptions(address, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><link rel=icon href=data:,><body></body>", .{ .base_url = address });
    try loop_settle.settle(browser);
    try engine.defineBuiltinFunction(browser.getRealm() orelse return error.NoRealm, "advanceClock", 1, &advance);
    try page.runScript(
        \\globalThis.heard = [];
        \\new PerformanceObserver((list) => { for (const { name, duration, attribution: [a] } of list.getEntries()) heard.push([name, duration, a.containerType, a.containerId].join(' ').trim()); }).observe({ entryTypes: ['longtask'] });
        \\// A frame from the network, and what the page does when it hears of its load.
        \\globalThis.load = (act) => {
        \\  heard.length = 0;
        \\  document.querySelector('iframe')?.remove();
        \\  const frame = document.createElement('iframe'); frame.id = 'one'; frame.onload = act; frame.src = '/frame.html'; document.body.append(frame);
        \\};
    );
    var failed = false;
    const Step = struct { what: []const u8, last: []const u8, act: []const u8, heard: []const u8 };
    for ([_]Step{
        .{ .what = "a long script of the frame's is the frame's, though the page hears of its load behind it", .last = "<script>top.advanceClock(60)</script>", .act = "() => { advanceClock(1); }", .heard = "same-origin-descendant 60 iframe one" },
        .{ .what = "what the page does then is the page's", .last = "<script>top.advanceClock(60)</script>", .act = "() => { advanceClock(70); }", .heard = "same-origin-descendant 60 iframe one and self 70 window" },
        .{ .what = "what the frame does as it hears of its load is a task too", .last = "<script>top.advanceClock(60); onload = () => { top.advanceClock(80); };</script>", .act = "() => {}", .heard = "same-origin-descendant 60 iframe one and same-origin-descendant 80 iframe one" },
    }) |step| {
        const script = try std.fmt.allocPrint(testing.allocator, "load({s});", .{step.act});
        defer testing.allocator.free(script);
        try page.runScript(script);
        const waiting: give_up.Deadline = .default();
        while (true) {
            const begun = try page.evaluateScriptToString("String(!!document.querySelector('iframe').contentDocument?.getElementById('begun'))", testing.allocator);
            defer testing.allocator.free(begun);
            if (std.mem.eql(u8, begun, "true")) break;
            if (!waiting.on("the beginning of the frame")) return error.NoFrame;
            _ = try browser.runEventLoopBlocking(5);
        }
        server.last = step.last;
        server.let_go.store(true, .release);
        try loop_settle.settle(browser);
        const found = try page.evaluateScriptToString("heard.join(' and ')", testing.allocator);
        defer testing.allocator.free(found);
        testing.expectEqualStrings(step.heard, found) catch {
            std.debug.print("{s}\n", .{step.what});
            failed = true;
        };
    }
    // A document that a script loads, with its close(), loads in the middle of the script's task.
    try page.runScript(
        \\heard.length = 0;
        \\setTimeout(() => {
        \\  const frame = document.body.appendChild(document.createElement('iframe'));
        \\  advanceClock(60);
        \\  frame.contentDocument.open(); frame.contentDocument.write('<p>'); frame.contentDocument.close();
        \\  advanceClock(60);
        \\});
    );
    try loop_settle.settle(browser);
    const found = try page.evaluateScriptToString("heard.join(' and ')", testing.allocator);
    defer testing.allocator.free(found);
    try testing.expectEqualStrings("self 120 window", found);
    try testing.expect(!failed);
}

test "evt657 s4: a frame that loads in one go is told of as the standard's tasks" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try aFrameThatLoads();
}

test "evt657 s4: a task is told of once, whatever is timed by itself in the middle of it" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try ofAnotherOrigin();
}
