//! Lane evt657, scheduler (GitHub #58): the order that a page's tasks run in when the page never calls `scheduler`.
//!
//! The event loop takes the oldest runnable task, with input and rendering in front of the rest (tests/html/loop1_task_selection_test.zig,
//! which has the browsers' reasons). `scheduler.postTask()` brings tasks that go in front of those, and some that wait behind them.
//! A page that has none is to see no difference: what is recorded here was so before the loop knew of a priority, with timers, posted
//! messages, ports, fetches, a file, a script, an image, a frame and an idle period asked for by one script.
//!
//! On a clock that stands still while the page works (platform `virtual_clock`), so that the order is the loop's and not the machine's.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const script =
    \\globalThis.log = [];
    \\globalThis.note = (name) => { log.push(name); };
    \\addEventListener('message', (e) => note(e.data));
    \\globalThis.ask = () => {
    \\  setTimeout(note, 0, 'timer 0');
    \\  requestIdleCallback(() => note('idle'));
    \\  requestAnimationFrame(() => { note('frame'); requestAnimationFrame(() => note('next frame')); setTimeout(note, 0, 'timer of the frame'); });
    \\  postMessage('message', '*');
    \\  const channel = new MessageChannel();
    \\  channel.port1.onmessage = (e) => { note(e.data); if (e.data === 'port 2') { channel.port1.close(); } };
    \\  channel.port2.postMessage('port 1');
    \\  fetch('data:text/plain,text').then((r) => { note('fetch'); return r.text(); }).then(() => note('its text'));
    \\  const reader = new FileReader(); reader.onload = () => note('file'); reader.readAsText(new Blob(['text']));
    \\  const s = document.createElement('script'); s.onload = () => note('script loaded'); s.src = 'data:text/javascript,note("script")'; document.head.append(s);
    \\  const image = new Image(); image.onload = image.onerror = () => note('image'); image.src = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';
    \\  setTimeout(note, 4, 'timer 4'); setTimeout(note, 1, 'timer 1'); setTimeout(note, 40, 'timer 40');
    \\  Promise.resolve().then(() => note('microtask'));
    \\  setTimeout(() => {
    \\    note('nested');
    \\    postMessage('nested message', '*');
    \\    setTimeout(note, 0, 'nested timer');
    \\    Promise.resolve().then(() => note('nested microtask'));
    \\    channel.port2.postMessage('port 2');
    \\  }, 0);
    \\  const details = document.body.appendChild(document.createElement('details')); details.ontoggle = () => note('toggle'); details.open = true;
    \\  note('script end');
    \\};
;

/// As the loop ran them on 2026-12-24, before it knew of a priority.
const recorded =
    "script end, microtask, " ++
    "timer 0, message, file, nested, nested microtask, toggle, port 1, port 2, nested message, nested timer, " ++
    "fetch, script, script loaded, image, its text, " ++
    "timer 1, timer 4, frame, timer of the frame, idle, next frame, timer 40";

/// A worker's loop has fewer kinds of task, and no frame. Its clock goes on while it works, and a machine with too much to do may leave its thread without a
/// processor for any time: 60 ms go by here in the middle of the tasks. So none of its timers has a delay, and what ends a round is the last entry and no moment
/// (GitHub #1839).
const worker_script =
    \\const log = [], note = (name) => { if (log.push(name) === 11) postMessage(log.join(', ')); };
    \\const cell = new Int32Array(new WebAssembly.Memory({ initial: 1, maximum: 1, shared: true }).buffer);
    \\const ask = () => {
    \\  log.length = 0;
    \\  setTimeout(note, 0, 'timer 0');
    \\  const channel = new MessageChannel();
    \\  channel.port1.onmessage = (e) => { note(e.data); if (e.data === 'port 1') Atomics.wait(cell, 0, 0, 60); else channel.port1.close(); };
    \\  channel.port2.postMessage('port 1');
    \\  fetch('data:text/plain,text').then((r) => { note('fetch'); return r.text(); }).then(() => note('its text'));
    \\  const reader = new FileReader(); reader.onload = () => note('file'); reader.readAsText(new Blob(['text']));
    \\  Promise.resolve().then(() => note('microtask'));
    \\  setTimeout(() => {
    \\    note('nested');
    \\    setTimeout(note, 0, 'nested timer');
    \\    Promise.resolve().then(() => note('nested microtask'));
    \\    channel.port2.postMessage('port 2');
    \\  }, 0);
    \\  note('script end');
    \\};
    \\onmessage = ask;
;

/// As the loop ran them on 2026-12-24, too.
const recorded_in_worker = "script end, microtask, timer 0, nested, nested microtask, file, fetch, port 1, nested timer, its text, port 2";

/// The worker's answer to the last question is there.
fn untilAnswered(browser: *browser_mod.Browser, page: anytype) !void {
    const waiting: give_up.Deadline = .default();
    while (true) {
        const count = try page.evaluateScriptToString("String(answers.length)", testing.allocator);
        defer testing.allocator.free(count);
        if (!std.mem.eql(u8, count, "0")) return;
        if (!waiting.on("the worker's answer")) return error.TheWorkerIsSilent;
        _ = try browser.runEventLoopBlocking(20);
    }
}

fn askAWorker() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true } });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
    try loop_settle.settle(browser);
    const source = try std.fmt.allocPrint(testing.allocator, "globalThis.answers = []; globalThis.worker = new Worker(URL.createObjectURL(new Blob([{f}]))); worker.onmessage = (e) => {{ answers.push(e.data); }}; worker.onerror = (e) => {{ answers.push(e.message); }};", .{std.json.fmt(worker_script, .{})});
    defer testing.allocator.free(source);
    try page.runScript(source);
    for (0..3) |round| {
        try page.runScript("answers.length = 0; worker.postMessage('ask');");
        try untilAnswered(browser, page);
        const order = try page.evaluateScriptToString("answers[0]", testing.allocator);
        defer testing.allocator.free(order);
        errdefer std.debug.print("round {d}\n", .{round});
        try testing.expectEqualStrings(recorded_in_worker, order);
    }
}

test "evt657 s1: the tasks of a worker that calls no scheduler run in the order they always did" {
    try helpers.onFreshThread(askAWorker);
}

fn askAPage() !void {
    // Each in a Browser of its own: an image that was loaded before is there at once.
    for (0..2) |round| {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true } });
        defer browser.deinit();
        try browser.navigate("about:blank", .window);
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
        try loop_settle.settle(browser);
        try page.runScript(script);
        try page.runScript("ask();");
        try loop_settle.settle(browser);
        const order = try page.evaluateScriptToString("log.join(', ')", testing.allocator);
        defer testing.allocator.free(order);
        errdefer std.debug.print("round {d}\n", .{round});
        try testing.expectEqualStrings(recorded, order);
    }
}

test "evt657 s1: the tasks of a page that calls no scheduler run in the order they always did" {
    try helpers.onFreshThread(askAPage);
}
