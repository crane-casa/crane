//! What becomes of a page's frame steps once the page is loaded again
//! (GitHub #449, #470; [ruling str652-54]): a page whose frame went from /f1
//! to /f2 and /f3 is left with no back/forward cache - a popup with an opener
//! is never kept - and gone back to, reloaded or replaced.
//!
//! Each flow is one of the probe's that Chrome 160 and Firefox 162 answered
//! (wpt-results/lanes/str652/old3-evidence/hist-chrome160.txt, hist-firefox162
//! .txt, hist2-*.txt), and says after every step what the popup shows: its
//! path, a star when its document is the one it showed before the step, its
//! frames the same way, and history.length.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const html = @import("html");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;

const host_url = "http://hist.test/host.html";

/// The host page's own steps: `w` is the popup, `look()` what it shows -
/// "loading" until every document of it is loaded - and `mark()` ends a step.
const host_page =
    \\<!doctype html><p>host<script>
    \\var w = null;
    \\// In the document's order: an object's frame is made once its data has come.
    \\function frames(win) {
    \\  const made = [...win.document.querySelectorAll('iframe, object')].map(e => e.contentWindow);
    \\  return made.length === win.length ? made : Array.from({length: win.length}, (_, i) => win[i]);
    \\}
    \\function settled(win) {
    \\  return win.document.readyState === 'complete' && frames(win).every(settled);
    \\}
    \\function tree(win) {
    \\  const at = win.location, shown = frames(win).map(tree);
    \\  const path = at.protocol === 'about:' ? at.href : at.pathname + at.hash;
    \\  return path + (win.shown ? '*' : '') + (shown.length ? ' [' + shown.join(' ') + ']' : '');
    \\}
    \\function look() {
    \\  try { return settled(w) ? tree(w) + ' ' + w.history.length : 'loading'; } catch (e) { return 'failed: ' + e; }
    \\}
    \\function mark(win = w) { win.shown = 1; for (let i = 0; i < win.length; i++) mark(win[i]); }
    \\</script>
;

fn plain(comptime name: []const u8) http.Route {
    return page(name, "");
}

fn page(comptime name: []const u8, comptime body: []const u8) http.Route {
    return .{ .path = "/" ++ name, .content_type = "text/html", .body = "<!doctype html><title>" ++ name ++ "</title>" ++ body };
}

const routes = [_]http.Route{
    plain("f1"),
    plain("f2"),
    plain("f3"),
    plain("g1"),
    plain("g2"),
    plain("other"),
    page("framed", "<iframe src=/f1></iframe>"),
    page("outer", "<iframe src=/framed></iframe>"),
    // Two frames of one name and one with no name; loaded again, the frame
    // with a name of its own comes first.
    page("two", "<iframe src=/f1></iframe><iframe src=/g1></iframe>"),
    .{ .path = "/swap", .content_type = "text/html", .body = "<!doctype html><iframe name=one src=/f1></iframe><iframe name=two src=/g1></iframe>", .body_after_first = "<!doctype html><iframe name=two src=/g1></iframe><iframe name=one src=/f1></iframe>" },
    page("same", "<iframe name=n src=/f1></iframe><iframe name=n src=/g1></iframe>"),
    page("script", "<script>const i = document.createElement('iframe'); i.src = '/f1'; document.documentElement.append(i);</script>"),
    page("blank", "<iframe></iframe><iframe src=/g1></iframe>"),
    page("srcdoc", "<iframe srcdoc=one></iframe>"),
    page("lazy", "<iframe loading=lazy src=/f1></iframe>"),
    // An object, whose frame is made when its data has come: after the iframe
    // that follows it, and once the page has a script to wait for, before it.
    .{ .path = "/object", .content_type = "text/html", .body = "<!doctype html><object data=/g1></object><iframe src=/f1></iframe>", .body_after_first = "<!doctype html><object data=/g1></object><script src=/late.js></script><iframe src=/f1></iframe>" },
    .{ .path = "/late.js", .delay_ms = 200 },
    page("embed", "<embed src=/f1>"),
    page("emptyobject", "<object data=about:blank></object>"),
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
        return evaluateIn(realm, source);
    }

    /// The popup at `path`, with this page as its opener.
    fn open(self: *Fixture, comptime path: []const u8, expected: []const u8) !void {
        try self.step("w = window.open('" ++ path ++ "')", expected);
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

    fn back(self: *Fixture, expected: []const u8) !void {
        try self.step("w.history.back()", expected);
    }

    fn forward(self: *Fixture, expected: []const u8) !void {
        try self.step("w.history.forward()", expected);
    }

    /// What `source` answers in the host page.
    fn expect(self: *Fixture, source: []const u8, expected: []const u8) !void {
        const answer = try self.eval(source);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings(expected, answer);
    }
};

fn logReporter(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

/// `source` evaluated in `realm`, ToString'd: owned by testing.allocator.
fn evaluateIn(realm: runtime.Context, source: []const u8) ![]u8 {
    return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = logReporter });
}

/// /framed, its frame gone on to /f2 and /f3: three steps.
fn framed() !*Fixture {
    const fixture = try Fixture.start();
    errdefer fixture.stop();
    try fixture.open("/framed", "/framed [/f1] 1");
    try fixture.step("w[0].location.href = '/f2'", "/framed* [/f2] 2");
    try fixture.step("w[0].location.href = '/f3'", "/framed* [/f3] 3");
    return fixture;
}

test "a page that Back loads again has its frame where that step left it, and the frame's steps before and after are its own again" {
    const fixture = try framed();
    defer fixture.stop();
    try fixture.step("w.location.href = '/other'", "/other 4");
    try fixture.back("/framed [/f3] 4");
    try fixture.back("/framed* [/f2] 4");
    try fixture.back("/framed* [/f1] 4");
    try fixture.forward("/framed* [/f2] 4");
    try fixture.forward("/framed* [/f3] 4");
    try fixture.forward("/other 4");
    try fixture.step("w.history.go(-2)", "/framed [/f2] 4");
}

test "a reloaded page has its frame at its src, in place of the step it was at: the other steps are a Back and a Forward away" {
    const fixture = try framed();
    defer fixture.stop();
    try fixture.back("/framed* [/f2] 3");
    try fixture.step("w.location.reload()", "/framed [/f1] 3");
    try fixture.forward("/framed* [/f3] 3");
    try fixture.back("/framed* [/f1] 3");
    try fixture.back("/framed* [/f1] 3");
    // The first step's own entry, and not the reload's.
    try fixture.expect("w[0].history.replaceState('first', ''), w.history.forward(), 0", "0");
    try fixture.step("0", "/framed* [/f1] 3");
    try fixture.expect("String(w[0].history.state)", "null");
}

test "frames are known again by their names, wherever the page puts them" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/swap", "/swap [/f1 /g1] 1");
    try fixture.step("w[0].location.href = '/f2'", "/swap* [/f2 /g1*] 2");
    try fixture.step("w[1].location.href = '/g2'", "/swap* [/f2* /g2] 3");
    try fixture.step("w.location.href = '/other'", "/other 4");
    // Loaded again, "two" comes first.
    try fixture.back("/swap [/g2 /f2] 4");
    try fixture.back("/swap* [/g1 /f2*] 4");
    try fixture.back("/swap* [/g1* /f1] 4");
}

test "two frames of one name are known again in their order" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/same", "/same [/f1 /g1] 1");
    try fixture.step("w[1].location.href = '/g2'", "/same* [/f1* /g2] 2");
    try fixture.step("w[0].location.href = '/f2'", "/same* [/f2 /g2*] 3");
    try fixture.step("w.location.href = '/other'", "/other 4");
    try fixture.back("/same [/f2 /g2] 4");
    try fixture.back("/same* [/f1 /g2*] 4");
    try fixture.back("/same* [/f1* /g1] 4");
}

test "frames of no name are known again by their place, each at its own step" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/two", "/two [/f1 /g1] 1");
    try fixture.step("w[0].location.href = '/f2'", "/two* [/f2 /g1*] 2");
    try fixture.step("w[1].location.href = '/g2'", "/two* [/f2* /g2] 3");
    try fixture.step("w[0].location.href = '/f3'", "/two* [/f3 /g2*] 4");
    try fixture.step("w.location.href = '/other'", "/other 5");
    try fixture.back("/two [/f3 /g2] 5");
    try fixture.back("/two* [/f2 /g2*] 5");
    try fixture.back("/two* [/f2* /g1] 5");
    try fixture.back("/two* [/f1 /g1*] 5");
}

test "a frame in a frame is where its step left it, whichever of the pages around it is loaded again" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/outer", "/outer [/framed [/f1]] 1");
    try fixture.step("w[0][0].location.href = '/f2'", "/outer* [/framed* [/f2]] 2");
    try fixture.step("w[0].location.href = '/other'", "/outer* [/other] 3");
    try fixture.back("/outer* [/framed [/f2]] 3");
    try fixture.forward("/outer* [/other] 3");
    try fixture.step("w.location.href = '/other'", "/other 4");
    try fixture.back("/outer [/other] 4");
    try fixture.back("/outer* [/framed [/f2]] 4");
    try fixture.back("/outer* [/framed* [/f1]] 4");
}

test "a frame that script made has no steps left once its page is gone: Back is the page before" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/other", "/other 1");
    try fixture.step("w.location.href = '/script'", "/script [/f1] 2");
    try fixture.step("w[0].location.href = '/f2'", "/script* [/f2] 3");
    try fixture.step("w[0].location.href = '/f3'", "/script* [/f3] 4");
    // While the page shows them they are steps as any other.
    try fixture.back("/script* [/f2] 4");
    try fixture.forward("/script* [/f3] 4");
    try fixture.step("w.location.href = '/f1'", "/f1 3");
    try fixture.back("/script [/f1] 3");
    try fixture.back("/other 3");
    try fixture.forward("/script [/f1] 3");
    try fixture.forward("/f1 3");
}

test "a cross-document replace takes the place of the current step alone: Back is the old page, its frame at the step before" {
    const fixture = try framed();
    defer fixture.stop();
    try fixture.step("w.location.replace('/other')", "/other 3");
    // The old entry is there still, so the new one has a key of its own.
    try fixture.expect("w.navigation.entries().length + ' ' + new Set(w.navigation.entries().map(e => e.key)).size + ' ' + w.navigation.currentEntry.index", "2 2 1");
    try fixture.back("/framed [/f2] 3");
    try fixture.back("/framed* [/f1] 3");
    try fixture.forward("/framed* [/f2] 3");
    try fixture.forward("/other 3");
}

test "a cross-document replace between a page's frame steps: the old page is before it and after it" {
    const fixture = try framed();
    defer fixture.stop();
    try fixture.back("/framed* [/f2] 3");
    try fixture.step("w.location.replace('/other')", "/other 3");
    try fixture.forward("/framed [/f3] 3");
    try fixture.back("/other 3");
    try fixture.back("/framed [/f1] 3");
    // The forward steps go with a push, as ever.
    try fixture.forward("/other 3");
    try fixture.step("w.location.href = '/f1'", "/f1 3");
    try fixture.back("/other 3");
}

test "a cross-document replace of a page whose frames made no steps keeps its key and its place" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/other", "/other 1");
    try fixture.step("w.location.href = '/framed'", "/framed [/f1] 2");
    try fixture.expect("var key = w.navigation.currentEntry.key; w.navigation.entries().length", "2");
    try fixture.step("w.location.replace('/f1')", "/f1 2");
    try fixture.expect("w.navigation.entries().length + ' ' + (w.navigation.currentEntry.key === key)", "2 true");
    try fixture.back("/other 2");
}

test "a frame whose own frame made steps is replaced at the current step alone" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/outer", "/outer [/framed [/f1]] 1");
    try fixture.step("w[0][0].location.href = '/f2'", "/outer* [/framed* [/f2]] 2");
    try fixture.step("w[0][0].location.href = '/f3'", "/outer* [/framed* [/f3]] 3");
    try fixture.step("w[0].location.replace('/other')", "/outer* [/other] 3");
    try fixture.back("/outer* [/framed [/f2]] 3");
    try fixture.back("/outer* [/framed* [/f1]] 3");
    try fixture.forward("/outer* [/framed* [/f2]] 3");
    try fixture.forward("/outer* [/other] 3");
}

test "frames at about:blank, with and without a src, and of a srcdoc's markup come back as their steps left them" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/blank", "/blank [about:blank /g1] 1");
    // The first frame leaves its first about:blank: no step, and a new Window,
    // as in Chrome and Firefox (GitHub #889).
    try fixture.step("w[0].location.href = '/f2'", "/blank* [/f2 /g1*] 1");
    try fixture.step("w.document.querySelectorAll('iframe')[1].src = 'about:blank'", "/blank* [/f2* about:blank] 2");
    try fixture.step("w.location.href = '/other'", "/other 3");
    try fixture.back("/blank [/f2 about:blank] 3");
    try fixture.back("/blank* [/f2* /g1] 3");

    try fixture.step("w.location.href = '/srcdoc'", "/srcdoc [about:srcdoc] 2");
    try fixture.step("w[0].location.href = '/f2'", "/srcdoc* [/f2] 3");
    try fixture.step("w.location.href = '/other'", "/other 4");
    try fixture.back("/srcdoc [/f2] 4");
    try fixture.back("/srcdoc* [about:srcdoc] 4");
    try fixture.expect("w[0].document.body.textContent", "one");
}

test "an object's and an embed's frame come back where their steps left them, and no iframe is taken for one" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/object", "/object [/g1 /f1] 1");
    try fixture.step("w.document.querySelector('object').contentWindow.location.href = '/g2'", "/object* [/g2 /f1*] 2");
    try fixture.step("w.document.querySelector('iframe').contentWindow.location.href = '/f2'", "/object* [/g2* /f2] 3");
    try fixture.step("w.location.href = '/other'", "/other 4");
    try fixture.back("/object [/g2 /f2] 4");
    try fixture.back("/object* [/g2* /f1] 4");
    try fixture.back("/object* [/g1 /f1*] 4");

    try fixture.step("w.location.href = '/embed'", "/embed [/f1] 2");
    try fixture.step("w[0].location.href = '/f2'", "/embed* [/f2] 3");
    try fixture.step("w.location.href = '/other'", "/other 4");
    try fixture.back("/embed [/f2] 4");
    try fixture.back("/embed* [/f1] 4");

    try fixture.step("w.location.href = '/emptyobject'", "/emptyobject [about:blank] 3");
    try fixture.step("w[0].location.href = '/f2'", "/emptyobject* [/f2] 3");
    try fixture.step("w.location.href = '/other'", "/other 4");
    try fixture.back("/emptyobject [/f2] 4");
}

test "a lazily loaded frame comes back where its step left it" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/lazy", "/lazy [/f1] 1");
    try fixture.step("w[0].location.href = '/f2'", "/lazy* [/f2] 2");
    try fixture.step("w.location.href = '/other'", "/other 3");
    try fixture.back("/lazy [/f2] 3");
    try fixture.back("/lazy* [/f1] 3");
}

test "a frame's own entries come back with their states, which its first about:blank never shows" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.open("/framed", "/framed [/f1] 1");
    try fixture.step("w[0].history.replaceState('first', '')", "/framed* [/f1*] 1");
    try fixture.step("w[0].history.pushState('second', '', '#p')", "/framed* [/f1#p*] 2");
    try fixture.step("w.location.href = '/other'", "/other 3");
    // Read at every turn until the frame's document is there: about:blank's
    // state is null, whatever entry the frame is on its way to.
    testing.allocator.free(try fixture.eval("var seen = new Set(); w.history.back()"));
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the frame's document of the entry")) {
        _ = try fixture.browser.runEventLoopBlocking(1);
        testing.allocator.free(try fixture.eval("try { if (w.length) seen.add(w[0].location.href.replace(/^http:..hist.test/, '') + ' ' + w[0].history.state); } catch (e) { seen.add('failed: ' + e); } 0"));
        const shown = try fixture.eval("look()");
        defer testing.allocator.free(shown);
        if (std.mem.eql(u8, shown, "/framed [/f1#p] 3")) break;
    }
    try fixture.expect("seen.delete('about:blank null'); [...seen].join()", "/f1#p second");
    try fixture.step("0", "/framed [/f1#p] 3");
    try fixture.back("/framed* [/f1*] 3");
    try fixture.expect("w[0].history.state", "first");
}

/// The popup that no page can reach: the Browser's one top-level browsing
/// context besides the host page's.
fn unreachablePopup(browser: *Browser) ?*html.BrowsingContext {
    const realm = browser.getRealm() orelse return null;
    const navigables = dom.browser_state.navigablesOf(realm) orelse return null;
    const host_window: *runtime.Instance = @ptrCast(@alignCast((realm.getRealm() orelse return null).global_object orelse return null));
    for (navigables.contexts()) |bc| {
        if (bc.parent != null or bc.orphaned or bc.is_closed) continue;
        if (dom.browser_state.browsingContextOf(host_window) == bc) continue;
        return bc;
    }
    return null;
}

/// A popup the host page is not the opener of, which the back/forward cache
/// keeps: driven and read in its own window, once it and its frames have loaded.
/// A page that is left while a frame of it still loads is not kept, and a frame
/// that script made takes its steps along then.
const Popup = struct {
    fn show(f: *Fixture, action: []const u8, expected: []const u8) !void {
        if (unreachablePopup(f.browser)) |bc| {
            const window: *runtime.Instance = @ptrCast(@alignCast(bc.getActiveWindow().?));
            testing.allocator.free(try evaluateIn(window.ctx, action));
        }
        const waiting: give_up.Deadline = .default();
        while (true) {
            _ = try f.browser.runEventLoopBlocking(10);
            const bc = unreachablePopup(f.browser) orelse continue;
            const window: *runtime.Instance = @ptrCast(@alignCast(bc.getActiveWindow() orelse continue));
            const shown = try evaluateIn(window.ctx, "location.pathname + (globalThis.kept || '') + ' ' + Array.from({length: length}, (_, i) => window[i].location.pathname + window[i].location.hash + (window[i].kept || '')).join() + ' ' + history.length + ' ' + (Array.from({length: length}, (_, i) => window[i].document.readyState).find(state => state !== 'complete') || document.readyState)");
            defer testing.allocator.free(shown);
            if (std.mem.eql(u8, shown, expected)) return;
            if (waiting.on(expected)) continue;
            std.debug.print("after {s}\n", .{action});
            return testing.expectEqualStrings(expected, shown);
        }
    }
};

test "a page that the back/forward cache kept comes back with the very frames it had, the parser's and script's, and all their steps" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    testing.allocator.free(try fixture.eval("window.open('/framed', '_blank', 'noopener')"));
    try Popup.show(fixture, "0", "/framed /f1 1 complete");
    try Popup.show(fixture, "document.documentElement.append(Object.assign(document.createElement('iframe'), {src: '/g1'})), 0", "/framed /f1,/g1 1 complete");
    try Popup.show(fixture, "window[0].location.href = '/f2'", "/framed /f2,/g1 2 complete");
    try Popup.show(fixture, "window[1].location.href = '/g2'", "/framed /f2,/g2 3 complete");
    try Popup.show(fixture, "kept = '*'; window[0].kept = '*'; window[1].kept = '*'; location.href = '/other'", "/other  4 complete");
    try Popup.show(fixture, "history.back()", "/framed* /f2*,/g2* 4 complete");
    try Popup.show(fixture, "history.back()", "/framed* /f2*,/g1 4 complete");
    try Popup.show(fixture, "history.back()", "/framed* /f1,/g1 4 complete");
}

test "a page that the back/forward cache kept, shown again at a step before the one it was left at, has its frame at that step" {
    const fixture = try Fixture.start();
    defer fixture.stop();
    testing.allocator.free(try fixture.eval("window.open('/framed', '_blank', 'noopener')"));
    try Popup.show(fixture, "0", "/framed /f1 1 complete");
    try Popup.show(fixture, "window[0].location.href = '/f2'", "/framed /f2 2 complete");
    try Popup.show(fixture, "window[0].history.pushState(null, '', '#p')", "/framed /f2#p 3 complete");
    try Popup.show(fixture, "kept = '*'; window[0].kept = '*'; location.href = '/other'", "/other  4 complete");
    // Another entry of the document that the frame shows.
    try Popup.show(fixture, "history.go(-2)", "/framed* /f2* 4 complete");
    try Popup.show(fixture, "history.go(2)", "/other  4 complete");
    // An entry of another document's.
    try Popup.show(fixture, "history.go(-3)", "/framed* /f1 4 complete");
    try Popup.show(fixture, "history.forward()", "/framed* /f2 4 complete");
}
