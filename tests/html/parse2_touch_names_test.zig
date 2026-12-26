//! GitHub #145, #1310: `ontouchstart` and the three other handlers of the touch events are on the objects of a page whose tab has touch alone. Pages
//! take the name for a phone: on GitHub no card opened over a name, on Wikipedia no preview over a link. A client that emulates a touch screen gives
//! them to the pages that it opens from then on, and one that emulates a phone gives them `window.orientation` and its handler.
//!
//! On a computer none of Chrome 160, Firefox 162 and Safari 27.3 has any of these names. Where touch is emulated Chrome and Firefox have the touch
//! events' four; where a phone is, Chrome has `orientation` 0 and `onorientationchange` in the window, and Firefox fires the event without them.
//! Safari's responsive design mode was not asked.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const engine = @import("engine");
const html = @import("html");
const interfaces = @import("interfaces");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

const page_text =
    \\<!doctype html><body ontouchend="log.push('content attribute')"><p>x<svg></svg><math></math><script>
    \\const log = [], p = document.querySelector('p');
    \\const places = { window, document, element: p, svg: document.querySelector('svg'), math: document.querySelector('math') };
    \\const has = (name) => Object.entries(places).filter(([, o]) => name in o).map(([n]) => n).join(' ') || 'none';
    \\const own = (name) => Object.entries(places).filter(([, o]) => o[name] === null).map(([n]) => n).join(' ') || 'none';
    \\const made = () => { try { return document.createEvent('TouchEvent').constructor.name; } catch (e) { return e.name; } };
    \\</script>
;

const Visit = struct { path: []const u8, touch: bool = false, phone: bool = false };
const visits = [_]Visit{ .{ .path = "/computer" }, .{ .path = "/touch-screen", .touch = true }, .{ .path = "/phone", .touch = true, .phone = true }, .{ .path = "/phone-without-touch", .phone = true }, .{ .path = "/computer-again" } };
const routes = blk: {
    var made: [visits.len]http.Route = undefined;
    for (visits, &made) |visit, *route| route.* = .{ .path = visit.path, .content_type = "text/html", .body = page_text };
    break :blk made;
};

/// A tab as a client has it, its pages from a server.
const Tab = struct {
    browser: *browser_mod.Browser,
    context: *html.BrowsingContext,

    fn goTo(self: Tab, path: []const u8) !void {
        const url = try std.fmt.allocPrint(testing.allocator, "http://touch.test{s}", .{path});
        defer testing.allocator.free(url);
        try self.browser.navigateTraversable(self.context.id, url);
        const waiting: give_up.Deadline = .default();
        while (waiting.on(path)) {
            _ = try self.browser.runEventLoopBlocking(10);
            const said = self.ask("document.readyState + ' ' + location.pathname") catch continue;
            defer testing.allocator.free(said);
            if (std.mem.startsWith(u8, said, "complete ") and std.mem.eql(u8, said["complete ".len..], path)) return;
        }
        return error.TimedOut;
    }

    fn ask(self: Tab, source: []const u8) ![]u8 {
        const window: *runtime.Instance = @ptrCast(@alignCast(self.context.getActiveWindow() orelse return error.NoWindow));
        return engine.evaluateClassicScriptToString(window.ctx, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = quiet });
    }

    fn say(self: Tab, source: []const u8, expected: []const u8) !void {
        const said = try self.ask(source);
        defer testing.allocator.free(said);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, said);
    }
};

fn quiet(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

test "parse2_touch_names: the handlers of touch and of a phone that is turned are on the pages of a tab that emulates it, and on no other" {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var proxy_buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy_buffer), .no_proxy = "" } } });
    defer browser.deinit();
    const id = try browser.createTab(.{});
    const tab: Tab = .{ .browser = browser, .context = for (browser.tabs.items) |each| {
        const context = each.browsing_context orelse continue;
        if (context.id == id) break context;
    } else return error.NoTab };
    for (visits) |visit| {
        errdefer std.debug.print("{s}\n", .{visit.path});
        // The tab's client says so before the page is made, as CDP's Emulation.setTouchEmulationEnabled and setDeviceMetricsOverride do.
        tab.context.getTop().host_overrides.setMaxTouchPoints(1, if (visit.touch) 1 else null);
        try testing.expect(browser_mod.viewport.setDevice(browser.scope, id, .{ .width = 390, .height = 844 }, visit.phone));
        try tab.goTo(visit.path);
        const everywhere = "window document element svg math";
        for ([_][]const u8{ "ontouchstart", "ontouchmove", "ontouchend", "ontouchcancel" }) |name| {
            const source = try std.fmt.allocPrint(testing.allocator, "has('{s}')", .{name});
            defer testing.allocator.free(source);
            try tab.say(source, if (visit.touch) everywhere else "none");
        }
        try tab.say("['orientation' in window, window.orientation, 'onorientationchange' in window, 'onorientationchange' in document.body, 'onorientationchange' in p].map(String).join()", if (visit.phone) "true,0,true,true,false" else "false,undefined,false,false,false");
        if (visit.phone) try tab.say("(() => { const d = Object.getOwnPropertyDescriptor(window, 'orientation'); window.orientation = 5; return [d.get.name, d.set, d.enumerable, d.configurable, window.orientation].map(String).join(); })()", "get orientation,undefined,true,true,0");
        // What the browsers of phones alone have and what does its work here stays on every page.
        try tab.say("(() => { const input = document.createElement('input'); input.capture = 'user'; const touch = new Touch({ identifier: 1, target: p, altitudeAngle: 0.5, azimuthAngle: 1.25, touchType: 'stylus' }); return [input.outerHTML, touch.altitudeAngle, touch.azimuthAngle, touch.touchType].join(); })()", "<input capture=\"user\">,0.5,1.25,stylus");
        if (visit.phone) try tab.say("log.length = 0; document.body.onorientationchange = () => log.push('turned'); window.dispatchEvent(new Event('orientationchange')); [log.join(), window.onorientationchange === document.body.onorientationchange].join()", "turned,true");
        try tab.say("made()", if (visit.touch) "TouchEvent" else "NotSupportedError");
        // What is not the handler's stays: a page may hear the event itself, and a script make one.
        try tab.say("log.length = 0; p.addEventListener('touchstart', () => log.push('listener')); p.dispatchEvent(new TouchEvent('touchstart')); log.join()", "listener");
        // The content attribute is a handler's on every page: what reads markup for them - Trusted Types, the Sanitizer - has them.
        try tab.say("log.length = 0; document.body.dispatchEvent(new Event('touchend')); log.join()", "content attribute");
        try tab.say("p.setHTML('<b ontouchstart=\"x()\" onclick=\"x()\">b</b>'); p.innerHTML", "<b>b</b>");
        try tab.say("trustedTypes.getAttributeType('b', 'ontouchstart')", "TrustedScript");
        // A popup is a tab of its own, which emulates nothing until its client says so.
        try tab.say("(() => { const popup = window.open('about:blank'), names = ['ontouchstart' in popup, 'orientation' in popup].join(); popup.close(); return names; })()", "false,false");
        if (!visit.touch) continue;
        try tab.say("own('ontouchstart')", everywhere);
        try tab.say("log.length = 0; p.ontouchstart = function (e) { log.push(this === p, e.type); }; p.dispatchEvent(new TouchEvent('touchstart')); log.join()", "listener,true,touchstart");
        try tab.say("log.length = 0; window.ontouchmove = () => log.push('window'); p.dispatchEvent(new TouchEvent('touchmove', { bubbles: true })); log.join()", "window");
        try tab.say("(() => { const d = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'ontouchstart'); return [d.get.name, d.set.name, d.set.length, d.enumerable, d.configurable].join(); })()", "get ontouchstart,set ontouchstart,1,true,true");
        // A frame's page is the tab's too.
        try tab.say("(() => { const frame = document.body.appendChild(document.createElement('iframe')).contentWindow; return ['ontouchstart' in frame, 'onorientationchange' in frame].join(); })()", if (visit.phone) "true,true" else "true,false");
    }
}

/// What a page hears while its tab is turned: `orientationchange` at the window, then `change` at screen.orientation, each with the new angles.
const turning_page =
    \\<!doctype html><body><iframe srcdoc="<script>addEventListener('orientationchange', () => top.heard.push('frame ' + window.orientation))</script>"></iframe><script>
    \\globalThis.heard = [];
    \\const angles = () => window.orientation + ' ' + screen.orientation.angle;
    \\addEventListener('orientationchange', (e) => heard.push(['window', e.target === window, e.isTrusted, e.bubbles, e.cancelable, angles()].join(' ')));
    \\document.body.onorientationchange = () => heard.push('handler');
    \\screen.orientation.onchange = () => heard.push('change ' + angles());
    \\</script>
;

/// The client turns what the tab emulates, as CDP's setDeviceMetricsOverride with another screenOrientation does.
fn turn(tab: Tab, angle: u16) void {
    const top = tab.context.getTop();
    const before = html.screen_info.current(top);
    top.host_overrides.setScreen(1, .{ .orientation = .{ .type = if (angle % 180 == 0) .portrait_primary else .landscape_primary, .angle = angle } });
    html.screen_info.changed(top, before);
}

/// The loop runs until the page has heard all of one turn: its last word is the frame's on a phone, and `change` on a computer.
fn untilHeard(tab: Tab) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the turn")) {
        _ = try tab.browser.runEventLoopBlocking(10);
        const said = try tab.ask("heard.some((what) => what.startsWith('change')) && (!('orientation' in window) || heard.some((what) => what.startsWith('frame')))");
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, "true")) return;
    }
    return error.TimedOut;
}

test "parse2_touch_names: a phone that is turned tells its windows, with the new angle, and a computer whose screen is turned does not" {
    const routes_of_turns = [_]http.Route{.{ .path = "/turns", .content_type = "text/html", .body = turning_page }};
    const server = try http.Server.start(testing.allocator, &routes_of_turns);
    defer server.stop();
    var proxy_buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy_buffer), .no_proxy = "" } } });
    defer browser.deinit();
    for ([_]bool{ true, false }) |phone| {
        errdefer std.debug.print("a phone: {}\n", .{phone});
        const id = try browser.createTab(.{});
        const tab: Tab = .{ .browser = browser, .context = for (browser.tabs.items) |each| {
            const context = each.browsing_context orelse continue;
            if (context.id == id) break context;
        } else return error.NoTab };
        try testing.expect(browser_mod.viewport.setDevice(browser.scope, id, .{ .width = 390, .height = 844 }, phone));
        turn(tab, 0);
        try tab.goTo("/turns");
        for ([_]struct { u16, []const u8 }{ .{ 90, "90 90" }, .{ 180, "180 180" }, .{ 270, "-90 270" }, .{ 0, "0 0" } }) |step| {
            const angle, const angles = step;
            turn(tab, angle);
            // The same angle again is no turn.
            turn(tab, angle);
            try untilHeard(tab);
            var buffer: [160]u8 = undefined;
            const change = angles[std.mem.indexOfScalar(u8, angles, ' ').? + 1 ..];
            const expected = if (phone)
                try std.fmt.bufPrint(&buffer, "window true true false false {s}, handler, change {s}, frame {s}", .{ angles, angles, angles[0 .. angles.len - change.len - 1] })
            else
                try std.fmt.bufPrint(&buffer, "change undefined {s}", .{change});
            try tab.say("heard.splice(0).join(', ')", expected);
        }
        // The client lets go of the phone while the page is turned: the page has `window.orientation`, so it hears that this moved.
        turn(tab, 90);
        try untilHeard(tab);
        try tab.say("heard.splice(0).length", if (phone) "4" else "1");
        const top = tab.context.getTop();
        const before = html.screen_info.current(top);
        try testing.expect(browser_mod.viewport.setDevice(browser.scope, id, null, false));
        top.host_overrides.setScreen(1, null);
        html.screen_info.changed(top, before);
        try untilHeard(tab);
        try tab.say("heard.splice(0).filter((what) => /^(frame|window)/.test(what)).join(', ') + ' ' + String(window.orientation)", if (phone) "window true true false false 0 0, frame 0 0" else " undefined");
    }
}
