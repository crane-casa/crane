//! A worker that ends touches none of the media query lists that its Browser keeps for the pages.
//!
//! A media query list with a `change` listener is kept until its Window ends (GitHub #1368), by a list of the Browser's that is the window agent's
//! (MediaQueryList's `KeptLists`). The step for that end ran for a worker's end too, on the worker's thread. Workers that ended together, or beside
//! a page, broke each other's walk of it: "assertion failed at dom:live_range_list.zig in endWalk", and the browser was gone, in one of two loads of a
//! shop's start page.
//!
//! The crash is a race; the read is not. A Debug build checks who reads the list (dom.browser_state `checkWindowAgentThread`), so that a worker's end
//! that comes to it fails here in every run; ThreadSanitizer names the two that met.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const engine = @import("engine");
const html = @import("html");

/// The page: `lists` lists of a frame's window that hear of its size, and `workers` workers that are up.
const page_script =
    \\globalThis.heard = 0; globalThis.up = 0; globalThis.wrong = '';
    \\const frame = document.createElement('iframe'); frame.style.cssText = 'width: 300px; height: 100px; border: 0'; document.body.append(frame);
    \\globalThis.frame = frame; globalThis.lists = 200; globalThis.workers = [];
    \\for (let i = 0; i < lists; i++) frame.contentWindow.matchMedia('(min-width: ' + (250 + i % 40) + 'px)').addEventListener('change', () => { heard++; });
    \\globalThis.start = (scope) => {
    \\  const worker = new scope.Worker(URL.createObjectURL(new Blob(["postMessage('up')"], { type: 'text/javascript' })));
    \\  worker.onmessage = () => { up++; }; worker.onerror = (event) => { wrong = 'a worker says ' + event.message; };
    \\  workers.push(worker);
    \\};
    \\// The window's own part: a list that is kept, and one that is no longer.
    \\const own = matchMedia('(min-width: 1px)'), hear = () => {}; let listens = false;
    \\globalThis.churn = () => { listens ? own.removeEventListener('change', hear) : own.addEventListener('change', hear); listens = !listens; return true; };
;

const count = 8;

fn open() !*browser_mod.Browser {
    // No back/forward cache: a page that is left ends, and its workers with it.
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .back_forward_cache_size = 0 });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "http://127.0.0.1:65533/workers" });
    try page.runScript(page_script);
    return browser;
}

fn run(browser: *browser_mod.Browser, script: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript(script);
}

/// Turn the page's loop until `source` is `expected`, with the kept lists changing at every turn.
fn expectAnswer(browser: *browser_mod.Browser, source: []const u8, expected: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const waiting: give_up.Deadline = .default();
    while (true) {
        const answer = try page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, expected)) return;
        if (!waiting.on(source)) return testing.expectEqualStrings(expected, answer);
        try run(browser, "churn();");
        _ = try browser.runEventLoopBlocking(2);
    }
}

/// A worker has ended once its owner has joined its thread: none is on the Browser's list.
fn expectNoWorkers(browser: *browser_mod.Browser) !void {
    const realm = browser.getRealm() orelse return error.NoRealm;
    const registry = html.WorkerRegistry.existingOf(realm) orelse return error.NoWorkerRegistry;
    const waiting: give_up.Deadline = .default();
    while (registry.count() != 0) {
        if (!waiting.on("the workers to end")) return error.WorkersDidNotEnd;
        try run(browser, "globalThis.churn?.();");
        _ = try browser.runEventLoopBlocking(2);
    }
}

fn endTogether() !void {
    const browser = try open();
    defer browser.deinit();
    try run(browser, std.fmt.comptimePrint("for (let i = 0; i < {d}; i++) start(window);", .{count}));
    try expectAnswer(browser, "wrong || up", std.fmt.comptimePrint("{d}", .{count}));
    try run(browser, "for (const worker of workers) worker.terminate();");
    try expectNoWorkers(browser);
    // Each list is kept as before, and hears.
    try run(browser, "frame.style.width = '200px';");
    try expectAnswer(browser, "heard", "200");
}

test "workers that end together leave the page's media query lists alone, and each list goes on hearing" {
    for (0..3) |_| try endTogether();
}

fn endWithTheirFrame() !void {
    const browser = try open();
    defer browser.deinit();
    try run(browser, std.fmt.comptimePrint("for (let i = 0; i < {d}; i++) start(frame.contentWindow);", .{count}));
    try expectAnswer(browser, "wrong || up", std.fmt.comptimePrint("{d}", .{count}));
    // The frame's end takes its lists off, on the page's thread, and its workers end, each on its own.
    try run(browser, "frame.remove(); globalThis.frame = null; workers.length = 0;");
    try expectNoWorkers(browser);
}

test "workers that end with the frame that made them leave its media query lists to its own end" {
    for (0..3) |_| try endWithTheirFrame();
}

fn endWithTheirPage() !void {
    const browser = try open();
    defer browser.deinit();
    try run(browser, std.fmt.comptimePrint("for (let i = 0; i < {d}; i++) start(window);", .{count}));
    try expectAnswer(browser, "wrong || up", std.fmt.comptimePrint("{d}", .{count}));
    try browser.navigate("about:blank", .window);
    const next = browser.current_context orelse return error.NoPage;
    try next.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
    try expectNoWorkers(browser);
}

test "workers that end with their page leave its media query lists to its own end" {
    for (0..3) |_| try endWithTheirPage();
}
