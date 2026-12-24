//! What the other frames of a page show while one of them is on its way back,
//! forward, or is loaded again, and its page has not come yet (GitHub #1007).
//!
//! In Chrome 159 and Firefox 161 each frame waits for its own page alone. HTML
//! finalizes a frame's navigation behind the traversal that runs, which waits for
//! all of its pages ("apply the history step", step 14): a page that never came
//! kept every other frame of the tab where it was.
//!
//! The history is the one that HTML's order gives, with the page that is being left
//! ahead of it: each Back undoes what was shown last (docs/deviations.md).
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const dom = @import("dom");
const engine = @import("engine");
const html = @import("html");
const runtime = @import("runtime");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;

const host_url = "http://beside.test/host.html";

/// The host page's own steps: `w` is the popup, `look()` what it shows - its path, a
/// star when its document is the one it showed before the step, its frames the same
/// way, and history.length - and `mark()` ends a step.
const host_page =
    \\<!doctype html><p>host<script>
    \\var w = null;
    \\function frames(win) { return Array.from({length: win.length}, (_, i) => win[i]); }
    \\function settled(win) { return win.document.readyState === 'complete' && frames(win).every(settled); }
    \\function tree(win) {
    \\  const at = win.location, shown = frames(win).map(tree);
    \\  const path = at.protocol === 'about:' ? at.href : at.pathname + at.hash;
    \\  return path + (win.shown ? '*' : '') + (shown.length ? ' [' + shown.join(' ') + ']' : '');
    \\}
    \\function look() {
    \\  try { return settled(w) ? tree(w) + ' ' + w.history.length : 'loading'; } catch (e) { return 'failed: ' + e; }
    \\}
    \\function mark(win = w) { win.shown = 1; for (let i = 0; i < win.length; i++) mark(win[i]); }
    \\function add(src) { const frame = w.document.createElement('iframe'); frame.src = src; w.document.body.append(frame); }
    \\function entries(win) {
    \\  const path = entry => new URL(entry.url).pathname + new URL(entry.url).hash, all = win.navigation.entries();
    \\  return all.map(path).join(' ') + ' at ' + all.indexOf(win.navigation.currentEntry);
    \\}
    \\</script>
;

fn page(comptime name: []const u8, comptime body: []const u8) http.Route {
    return .{ .path = "/" ++ name, .content_type = "text/html", .body = "<!doctype html><title>" ++ name ++ "</title><body>" ++ body };
}

/// A page whose first answer comes at once, and each later one when the test says.
fn slow(comptime name: []const u8, comptime body: []const u8) http.Route {
    var route = page(name, body);
    route.held = true;
    route.held_after = 1;
    return route;
}

/// A page that is gone when it is asked for again: the answer has no document.
fn gone(comptime name: []const u8) http.Route {
    var route = slow(name, "");
    route.status_after_first = 204;
    return route;
}

const routes = [_]http.Route{
    page("two", "<iframe src=/slow></iframe><iframe src=/b0></iframe>"),
    page("left", "<iframe src=/gone></iframe><iframe src=/b0></iframe>"),
    page("three", "<iframe src=/a0></iframe><iframe src=/b0></iframe>"),
    slow("tab", "<iframe src=/b0></iframe>"),
    slow("slow", ""),
    gone("gone"),
    page("a0", ""),
    page("a1", "<a id=link href=/c0>x</a>"),
    page("b0", ""),
    page("b1", ""),
    page("c0", ""),
};

const Fixture = struct {
    server: *http.Server,
    browser: *Browser,
    proxy_buf: [64]u8 = undefined,

    fn start() !*Fixture {
        const self = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(self);
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        const proxy = try self.server.proxyUrl(&self.proxy_buf);
        self.browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigateWithOptions(host_url, .window, .{ .skip_load = true });
        const context = self.browser.current_context orelse return error.NoPage;
        try context.loadHTML(host_page, .{ .base_url = host_url });
        return self;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.destroy(self);
    }

    fn eval(self: *Fixture, source: []const u8) ![]u8 {
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = logReporter });
    }

    /// Run `action` in the host page and turn the loop until the popup shows
    /// `expected`.
    fn step(self: *Fixture, action: []const u8, expected: []const u8) !void {
        testing.allocator.free(try self.eval(action));
        const waiting: give_up.Deadline = .default();
        while (true) {
            _ = try self.browser.runEventLoopBlocking(10);
            const shown = try self.eval("look()");
            defer testing.allocator.free(shown);
            if (std.mem.eql(u8, shown, expected)) break;
            if (waiting.on(expected)) continue;
            std.debug.print("after {s}\n", .{action});
            return testing.expectEqualStrings(expected, shown);
        }
        testing.allocator.free(try self.eval("mark()"));
    }

    /// `action` asks for the page `path` once more, whose answer waits: until the
    /// server has been asked.
    fn waits(self: *Fixture, action: []const u8, path: []const u8) !void {
        const asked = self.server.count(path) + 1;
        testing.allocator.free(try self.eval(action));
        try self.untilAsked(path, asked);
    }

    fn untilAsked(self: *Fixture, path: []const u8, times: u32) !void {
        const waiting: give_up.Deadline = .default();
        while (self.server.count(path) < times) {
            _ = try self.browser.runEventLoopBlocking(10);
            if (!waiting.on(path)) return error.NeverAsked;
        }
    }

    fn untilAnswered(self: *Fixture, path: []const u8, times: u32) !void {
        const waiting: give_up.Deadline = .default();
        while (self.server.answered(path) < times) {
            _ = try self.browser.runEventLoopBlocking(10);
            if (!waiting.on(path)) return error.NeverAnswered;
        }
        // What comes of the answer.
        for (0..8) |_| _ = try self.browser.runEventLoopBlocking(5);
    }

    /// The answers for `path` come, and the popup shows `expected`.
    fn comes(self: *Fixture, path: []const u8, expected: []const u8) !void {
        self.server.release(path);
        try self.step("0", expected);
    }

    /// What `source` answers in the host page.
    fn expect(self: *Fixture, source: []const u8, expected: []const u8) !void {
        const answer = try self.eval(source);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings(expected, answer);
    }

    /// The tab of the popup.
    fn tab(self: *Fixture) !*dom.browser_state.BrowsingContext {
        const own = self.browser.current_context.?.browsing_context.?;
        for (own.navigables.?.live.items) |bc| if (bc.parent == null and bc != own) return bc;
        return error.NoPopup;
    }

    /// The user presses the link of the popup's first frame.
    fn pressLink(self: *Fixture) !void {
        const popup = try self.tab();
        for (popup.navigables.?.live.items) |bc| {
            if (bc.parent != popup) continue;
            const document: *runtime.Instance = @ptrCast(@alignCast(bc.getActiveDocument() orelse return error.NoDocument));
            const link = (try dom.selector_matching.querySelector(document, "#link")) orelse return error.NoLink;
            var pointer: html.user_input.Pointer = .{};
            html.user_input.pointerMove(&pointer, link, .{});
            pointer.click_count = 1;
            html.user_input.pointerDown(&pointer, 0, .{});
            html.user_input.pointerUp(&pointer, 0, .{});
            return;
        }
        return error.NoFrame;
    }

    fn back(self: *Fixture, expected: []const u8) !void {
        try self.step("w.history.back()", expected);
    }

    fn forward(self: *Fixture, expected: []const u8) !void {
        try self.step("w.history.forward()", expected);
    }
};

fn logReporter(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

test "while a frame goes back to a page that does not come, the others show theirs, and each Back then undoes what was shown last" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.step("w = window.open('/two')", "/two [/slow /b0] 1");
    try fixture.step("w[0].location.href = '/a1'", "/two* [/a1 /b0*] 2");
    try fixture.waits("w[0].history.back()", "/slow");

    // Its next page, a frame that is added, a reload, and a step inside a page.
    try fixture.step("w[1].location.href = '/b1'", "/two* [/a1* /b1] 3");
    try fixture.step("add('/c0')", "/two* [/a1* /b1* /c0] 3");
    try fixture.step("w[1].location.reload()", "/two* [/a1* /b1 /c0*] 3");
    try fixture.step("w[2].history.pushState(1, '', '#x')", "/two* [/a1* /b1* /c0#x*] 4");

    try fixture.comes("/slow", "/two* [/slow /b1* /c0#x*] 4");
    try fixture.back("/two* [/slow* /b1* /c0*] 4");
    try fixture.back("/two* [/slow* /b0 /c0*] 4");
    try fixture.forward("/two* [/slow* /b1 /c0*] 4");
    try fixture.forward("/two* [/slow* /b1* /c0#x*] 4");
    // The page that the frame had gone back from.
    try fixture.forward("/two* [/a1 /b1* /c0#x*] 4");
}

test "while a frame goes forward to a page that does not come, the others show theirs, a step after it" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.step("w = window.open('/three')", "/three [/a0 /b0] 1");
    try fixture.step("w[0].location.href = '/slow'", "/three* [/slow /b0*] 2");
    try fixture.back("/three* [/a0 /b0*] 2");
    try fixture.waits("w[0].history.forward()", "/slow");

    try fixture.step("w[1].location.href = '/b1'", "/three* [/a0* /b1] 3");
    try fixture.comes("/slow", "/three* [/slow /b1*] 3");
    try fixture.back("/three* [/slow* /b0] 3");
    try fixture.back("/three* [/a0 /b0*] 3");
}

test "while a frame is loaded again and does not come, the others show their pages" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.step("w = window.open('/two')", "/two [/slow /b0] 1");
    try fixture.waits("w[0].location.reload()", "/slow");
    try fixture.step("w[1].location.href = '/b1'", "/two* [/slow* /b1] 2");
    try fixture.step("w[1].location.reload()", "/two* [/slow* /b1] 2");
    try fixture.step("add('/c0')", "/two* [/slow* /b1* /c0] 2");
    try fixture.comes("/slow", "/two* [/slow /b1* /c0*] 2");
    try fixture.back("/two* [/slow* /b0 /c0*] 2");
}

test "what the page that is being left does with the history is ahead of what the others are shown, and gone back to as it was" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.step("w = window.open('/two')", "/two [/slow /b0] 1");
    try fixture.step("w[0].location.href = '/a1'", "/two* [/a1 /b0*] 2");
    try fixture.waits("w[0].history.back()", "/slow");
    try fixture.step("w[1].location.href = '/b1'", "/two* [/a1* /b1] 3");
    try fixture.step("w[0].history.pushState('left', '', '#y')", "/two* [/a1#y* /b1*] 4");
    // Its own entry, not the one of the page that is to come.
    try fixture.expect("w[0].history.state + ', ' + entries(w[0])", "left, /slow /a1 /a1#y at 2");
    try fixture.comes("/slow", "/two* [/slow /b1*] 4");
    try fixture.back("/two* [/slow* /b0] 4");
    try fixture.forward("/two* [/slow* /b1] 4");
    try fixture.forward("/two* [/a1 /b1*] 4");
    try fixture.forward("/two* [/a1#y* /b1*] 4");
    try fixture.expect("w[0].history.state", "left");
}

test "the user's Back goes on from what is shown, while a frame's page is still to come" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.step("w = window.open('/two')", "/two [/slow /b0] 1");
    try fixture.step("w[0].location.href = '/a1'", "/two* [/a1 /b0*] 2");
    try fixture.waits("w[0].history.back()", "/slow");
    try fixture.step("w[1].location.href = '/b1'", "/two* [/a1* /b1] 3");

    try testing.expect(try fixture.browser.traverseHistoryByDelta((try fixture.tab()).id, -1));
    try fixture.step("0", "/two* [/a1* /b0] 3");
    try fixture.comes("/slow", "/two* [/slow /b0*] 3");
    try testing.expectEqual(@as(u32, 2), fixture.server.count("/slow"));
}

test "a step inside another frame's page, while a frame's Back waits, is one that Back undoes" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.step("w = window.open('/two')", "/two [/slow /b0] 1");
    try fixture.step("w[0].location.href = '/a1'", "/two* [/a1 /b0*] 2");
    try fixture.waits("w[0].history.back()", "/slow");
    try fixture.step("w[1].history.pushState('inside', '', '#x')", "/two* [/a1* /b0#x*] 3");
    try fixture.comes("/slow", "/two* [/slow /b0#x*] 3");
    try fixture.expect("w[1].history.state + ', ' + entries(w[1])", "inside, /b0 /b0#x at 1");
    try fixture.back("/two* [/slow* /b0*] 3");
    try fixture.forward("/two* [/slow* /b0#x*] 3");
    try fixture.forward("/two* [/a1 /b0#x*] 3");
}

test "a frame whose page does not come at all stays on the one that it shows, which has its place in the history" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.step("w = window.open('/left')", "/left [/gone /b0] 1");
    try fixture.step("w[0].location.href = '/a1'", "/left* [/a1 /b0*] 2");
    try fixture.waits("w[0].history.back()", "/gone");
    try fixture.step("w[1].location.href = '/b1'", "/left* [/a1* /b1] 3");
    // A 204: there is no document to show.
    try fixture.comes("/gone", "/left* [/a1* /b1*] 3");
    try fixture.untilAnswered("/gone", 2);
    try fixture.step("0", "/left* [/a1* /b1*] 3");
    try fixture.expect("entries(w[0]) + ', ' + entries(w[1])", "/gone /a1 at 1, /b0 /b1 at 1");

    // The history is at what the window shows: what comes next is after it.
    try fixture.step("w[0].history.pushState(1, '', '#x')", "/left* [/a1#x* /b1*] 4");
    try fixture.back("/left* [/a1* /b1*] 4");
    // Back asks for the page again, which is gone still, and then undoes /b1.
    try fixture.waits("w.history.back()", "/gone");
    try fixture.untilAnswered("/gone", 3);
    try fixture.step("0", "/left* [/a1* /b1*] 4");
    try fixture.expect("entries(w[0]) + ', ' + entries(w[1])", "/gone /a1 /a1#x at 1, /b0 /b1 at 1");
    try fixture.back("/left* [/a1* /b0] 4");
    try fixture.expect("entries(w[0]) + ', ' + entries(w[1])", "/gone /a1 /a1#x at 1, /b0 /b1 at 0");
    try fixture.forward("/left* [/a1* /b1] 4");
}

test "a forward step whose page does not come at all leaves the history at what the window shows" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.step("w = window.open('/three')", "/three [/a0 /b0] 1");
    try fixture.step("w[0].location.href = '/gone'", "/three* [/gone /b0*] 2");
    try fixture.back("/three* [/a0 /b0*] 2");
    try fixture.waits("w[0].history.forward()", "/gone");
    try fixture.step("w[1].location.href = '/b1'", "/three* [/a0* /b1] 3");
    fixture.server.release("/gone");
    try fixture.untilAnswered("/gone", 2);
    try fixture.step("0", "/three* [/a0* /b1*] 3");
    try fixture.expect("entries(w[0]) + ', ' + entries(w[1])", "/a0 /gone at 0, /b0 /b1 at 1");
    try fixture.back("/three* [/a0* /b0] 3");
    try fixture.forward("/three* [/a0* /b1] 3");
}

test "the page that is being left does not stop its Back by stop(), and a link that the user presses there does" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.step("w = window.open('/two')", "/two [/slow /b0] 1");
    try fixture.step("w[0].location.href = '/a1'", "/two* [/a1 /b0*] 2");
    try fixture.waits("w[0].history.back()", "/slow");
    try fixture.step("w[1].location.href = '/b1'", "/two* [/a1* /b1] 3");
    // What a page has on its way by a Back is not its own to stop.
    try fixture.step("w[0].stop()", "/two* [/a1* /b1*] 3");
    try fixture.comes("/slow", "/two* [/slow /b1*] 3");

    const other = try Fixture.start();
    defer other.stop();
    try other.step("w = window.open('/two')", "/two [/slow /b0] 1");
    try other.step("w[0].location.href = '/a1'", "/two* [/a1 /b0*] 2");
    try other.waits("w[0].history.back()", "/slow");
    try other.step("w[1].location.href = '/b1'", "/two* [/a1* /b1] 3");
    try other.pressLink();
    try other.step("0", "/two* [/c0 /b1*] 4");
    other.server.release("/slow");
    try other.back("/two* [/a1 /b1*] 4");
    try other.back("/two* [/slow /b1*] 4");
    try other.back("/two* [/slow* /b0] 4");
}

test "a tab's own Back comes before what its frames ask for" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.step("w = window.open('/tab')", "/tab [/b0] 1");
    try fixture.step("w.location.href = '/two'", "/two [/slow /b0] 2");
    try fixture.waits("w.history.back()", "/tab");
    try fixture.waits("w[1].location.href = '/b1'", "/b1");
    // Its page is there, and is not shown.
    for (0..8) |_| {
        _ = try fixture.browser.runEventLoopBlocking(5);
        const shown = try fixture.eval("look()");
        defer testing.allocator.free(shown);
        try testing.expectEqualStrings("/two* [/slow* /b0*] 2", shown);
    }
    try fixture.comes("/tab", "/tab [/b0] 2");
}
