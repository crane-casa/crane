//! parse2 (GitHub #154): the initial about:blank that a frame or a popup stays at has loaded, as any other document has.
//!
//! A frame inserted with no src, or with one that matches about:blank, keeps the document it was made with, and so does the
//! window of window.open() with no URL. HTML completes that document as it makes it and runs no more than the load event steps of
//! the frame's element: its window hears nothing, and performance.timing says for good that it never loaded. Chrome 160,
//! Firefox 162 and Safari 27.3 complete it as they do every document (the pages and the answers: lane parse2, GitHub #154):
//! DOMContentLoaded at the document and load at its window, with their times, then the element's load, then pageshow. A page
//! sees the times - a script that waits for loadEventEnd in such a frame waits for ever without them - and a host's script,
//! which runs before all of it (html.navigation.document_start), hears the events.
//!
//! Document's `lifecycleLoadInitialAboutBlank` states the departure from the standard; docs/deviations.md lists it.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const html = @import("html");
const browser_mod = @import("browser");
const settle = @import("loop_settle.zig").settle;
const onFreshThread = @import("edges_node_holders_helpers.zig").onFreshThread;

/// Every window keeps a list, `heard`, of what comes to it: the event, and which of its marks were set by then, in the order
/// domInteractive, domContentLoadedEventStart, domContentLoadedEventEnd, domComplete, loadEventStart, loadEventEnd.
const listener =
    \\globalThis.marks = () => ['domInteractive', 'domContentLoadedEventStart', 'domContentLoadedEventEnd', 'domComplete', 'loadEventStart', 'loadEventEnd']
    \\  .map((name) => performance.timing[name] > 0 ? 1 : 0).join('');
    \\globalThis.heard = [];
    \\{
    \\  const hear = (event, target, bubbles) => heard.push(event.type + (event.isTrusted && event.target === document
    \\    && event.currentTarget === target && event.bubbles === bubbles ? '' : ' (another one)') + ' ' + marks());
    \\  document.addEventListener('DOMContentLoaded', (event) => hear(event, document, true));
    \\  addEventListener('load', (event) => hear(event, window, false));
    \\  addEventListener('pageshow', (event) => heard.push('pageshow ' + event.persisted + ' ' + marks()));
    \\}
;

/// A host whose script, `source`, runs in every new document before anything of the page's.
const Host = struct {
    source: []const u8 = listener,

    fn run(context: *anyopaque, start: *const html.navigation.document_start.Start) void {
        const self: *Host = @ptrCast(@alignCast(context));
        const realm: runtime.Context = @ptrCast(@alignCast(start.realm));
        engine.runClassicScript(realm, .{ .utf8 = self.source }, "host.js", null, .{ .report = report }) catch {};
    }

    fn report(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
        std.log.err("the host's script: {s}", .{info.message});
    }
};

const Page = struct {
    browser: *browser_mod.Browser,

    /// `virtual_clock`: the Browser's clock moves only when its loop waits, so everything a script does happens at one moment.
    fn open(host: *Host, virtual_clock: bool) !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = virtual_clock } });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "http://parse2-blank.test/" });
        try settle(browser);
        const navigables = dom.browser_state.existingNavigablesIn(browser.scope) orelse return error.NoNavigables;
        navigables.document_start = .{ .context = host, .run = Host.run };
        return .{ .browser = browser };
    }

    fn run(self: Page, source: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        page.runScript(source) catch |err| {
            std.debug.print("script failed: {s}\n", .{source});
            return err;
        };
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        const got = try page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }
};

const loaded_as_any_other = "DOMContentLoaded 110000|load 111110|the element's load 111111|pageshow false 111111|inserted";

fn framesLoad(virtual_clock: bool) !void {
    var host: Host = .{};
    const page = try Page.open(&host, virtual_clock);
    defer page.browser.deinit();
    try page.run(
        \\globalThis.insert = (parent, name, src) => {
        \\  const f = document.createElement(name);
        \\  if (src !== undefined) f.src = src;
        \\  f.addEventListener('load', () => f.contentWindow.heard.push("the element's load " + f.contentWindow.marks()));
        \\  parent.append(f);
        \\  f.contentWindow.heard.push('inserted');
        \\  return f;
        \\};
    );
    inline for (.{ "undefined", "''", "'about:blank'", "'about:blank?q'", "'about:blank#part'" }) |src| {
        errdefer std.debug.print("src {s}\n", .{src});
        try page.run("globalThis.f = insert(document.body, 'iframe', " ++ src ++ ");");
        try page.expect("f.contentWindow.heard.join('|')", loaded_as_any_other);
        // And nothing more comes later.
        try settle(page.browser);
        try page.expect("f.contentWindow.heard.join('|')", loaded_as_any_other);
    }
    // Moved, it has a new document, which loads too.
    try page.run("const box = document.createElement('div'); document.body.append(box); box.append(f); f.contentWindow.heard.push('inserted');");
    try page.expect("f.contentWindow.heard.join('|')", loaded_as_any_other);
    // A frame of a frameset.
    try page.run("document.documentElement.append(document.createElement('frameset')); f = insert(document.querySelector('frameset'), 'frame', undefined);");
    try page.expect("f.contentWindow.heard.join('|')", loaded_as_any_other);
}

test "a frame that stays at its initial about:blank hears DOMContentLoaded and load, with their times, before its element's load" {
    try onFreshThread(struct {
        fn onTheHostsClock() !void {
            try framesLoad(false);
        }
    }.onTheHostsClock);
}

test "a load that is over in the tick of the clock that its document began in has its times" {
    // Of 2,000 frames with no src 100 loaded within the tick on an Apple M5 Pro. A time of 0 would say that the load never was.
    try onFreshThread(struct {
        fn onAClockThatStands() !void {
            try framesLoad(true);
        }
    }.onAClockThatStands);
}

fn thePagesView() !void {
    var host: Host = .{ .source = "" };
    const page = try Page.open(&host, false);
    defer page.browser.deinit();
    try page.run(
        \\globalThis.f = document.createElement('iframe');
        \\globalThis.observed = 'nothing';
        \\f.onload = () => {
        \\  const w = f.contentWindow, observer = new w.PerformanceObserver((list) => {
        \\    observed = list.getEntries().map((entry) => entry.entryType + ' ' + entry.name + ' ' + (entry.loadEventEnd > 0)).join();
        \\    observer.disconnect();
        \\  });
        \\  observer.observe({ type: 'navigation' });
        \\};
        \\document.body.append(f);
        \\globalThis.t = f.contentWindow.performance.timing;
        \\globalThis.entry = f.contentWindow.performance.getEntriesByType('navigation')[0];
        \\globalThis.times = () => ['navigationStart', 'domLoading', 'domInteractive', 'domContentLoadedEventStart', 'domContentLoadedEventEnd', 'domComplete',
        \\  'loadEventStart', 'loadEventEnd'].map((name) => t[name]);
        \\globalThis.entryTimes = () => ['domInteractive', 'domContentLoadedEventStart', 'domContentLoadedEventEnd', 'domComplete', 'loadEventStart', 'loadEventEnd']
        \\  .map((name) => entry[name]);
        \\globalThis.inOrder = (list) => list.every((time, i) => time > 0 && (i === 0 || time >= list[i - 1]));
    );
    try page.expect("[inOrder(times()), inOrder(entryTimes()), entry.duration === entry.loadEventEnd, f.contentDocument.readyState].join()", "true,true,true,complete");
    // An observer hears of the entry once the load is over, as of any other document's (HTML "the end" step 9.13).
    try settle(page.browser);
    try page.expect("observed", "navigation about:blank true");
    try page.expect("f.contentWindow.performance.getEntriesByType('navigation').length", "1");

    // A document opened over it later loads again, and the first times stay, as in the three browsers.
    try page.run(
        \\globalThis.first = entryTimes().join();
        \\globalThis.later = [];
        \\f.contentDocument.open();
        \\f.contentWindow.addEventListener('load', () => later.push('load'));
        \\f.contentDocument.write('<p>written</p>');
        \\f.contentDocument.close();
    );
    try settle(page.browser);
    try page.expect("[later.join(), entryTimes().join() === first, f.contentDocument.body.textContent].join('|')", "load|true|written");
}

test "the times of the load are what performance.timing and the navigation entry of the frame say, and they stay" {
    try onFreshThread(thePagesView);
}

fn objectsLoad() !void {
    var host: Host = .{};
    const page = try Page.open(&host, false);
    defer page.browser.deinit();
    try page.run(
        \\globalThis.o = document.createElement('object');
        \\o.data = 'about:blank';
        \\o.onload = () => o.contentWindow.heard.push("the element's load " + o.contentWindow.marks());
        \\document.body.append(o);
    );
    try settle(page.browser);
    try page.expect("o.contentWindow.heard.join('|')", "DOMContentLoaded 110000|load 111110|the element's load 111111|pageshow false 111111");
}

test "an object whose data is about:blank has the load of a frame" {
    try onFreshThread(objectsLoad);
}

fn popupsLoad() !void {
    var host: Host = .{};
    const page = try Page.open(&host, false);
    defer page.browser.deinit();
    inline for (.{ "", "'about:blank'", "'about:blank?q'" }) |url| {
        errdefer std.debug.print("window.open({s})\n", .{url});
        try page.run("globalThis.w = window.open(" ++ url ++ "); w.heard.push('opened');");
        try page.expect("w.heard.join('|')", "DOMContentLoaded 110000|load 111110|pageshow false 111111|opened");
        try settle(page.browser);
        try page.expect("w.heard.join('|')", "DOMContentLoaded 110000|load 111110|pageshow false 111111|opened");
        try page.run("w.close();");
        try settle(page.browser);
    }
}

test "a popup at about:blank has loaded when window.open() returns" {
    try onFreshThread(popupsLoad);
}

fn onTheWayElsewhere() !void {
    var host: Host = .{};
    const page = try Page.open(&host, false);
    defer page.browser.deinit();
    // The initial about:blank of a frame that goes to another document is replaced, not loaded.
    try page.run(
        \\globalThis.f = document.createElement('iframe');
        \\f.srcdoc = '<p>another</p>';
        \\document.body.append(f);
        \\globalThis.t = f.contentWindow.performance.timing;
        \\globalThis.at_once = [t.domInteractive, t.domContentLoadedEventStart, t.domComplete, t.loadEventStart, t.loadEventEnd].join();
    );
    try page.expect("at_once", "0,0,0,0,0");
    try settle(page.browser);
    try page.expect("[f.contentDocument.body.textContent, f.contentWindow.performance.timing.loadEventEnd > 0].join()", "another,true");
}

test "a frame that navigates to another document has no load at its initial about:blank" {
    try onFreshThread(onTheWayElsewhere);
}

/// A host's script that takes the frame out of the page when `event` comes to it.
fn removedBy(comptime event: []const u8) !void {
    var host: Host = .{ .source = "if (window !== top) addEventListener('" ++ event ++ "', () => { top.log.push('" ++ event ++ "'); frameElement.remove(); });" };
    const page = try Page.open(&host, false);
    defer page.browser.deinit();
    try page.run(
        \\globalThis.log = [];
        \\const f = document.createElement('iframe');
        \\f.onload = () => log.push("the element's load");
        \\document.body.append(f);
        \\log.push(String(f.contentWindow));
    );
    // As of any other document whose window's listener removes its frame: nothing comes after it.
    try page.expect("log.join()", event ++ ",null");
    try settle(page.browser);
}

test "a frame that its window's load listener removes hears nothing more" {
    try onFreshThread(struct {
        fn onLoad() !void {
            try removedBy("load");
        }
    }.onLoad);
}

test "a frame that its DOMContentLoaded listener removes hears nothing more" {
    try onFreshThread(struct {
        fn onContent() !void {
            try removedBy("DOMContentLoaded");
        }
    }.onContent);
}
