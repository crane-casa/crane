//! A function kept from a page that was navigated away works on a window of
//! that page's origin, and on no other (GitHub #749). The function's realm
//! ends with its page, and the access check that asks for its origin found
//! none and refused every window with a SecurityError. Chrome 159 and
//! Firefox 161 answer as here for a method, a getter and a setter, kept from
//! an opener that navigated, an iframe that navigated and an iframe that was
//! removed (probed 2026-12-22): HTML's origin is the settings object's, which
//! outlives the document's navigable.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");

const Browser = browser_mod.Browser;

const page = "<!doctype html><html><head><title>evt657b</title></head><body></body></html>";

/// Three functions of a page: a method, a getter and a setter of its Window.
const keep =
    \\globalThis.member = (name) => Object.getOwnPropertyDescriptor(window, name) || Object.getOwnPropertyDescriptor(Window.prototype, name);
    \\globalThis.give = (target) => { target.kept = { method: setTimeout, get: member('innerWidth').get, set: member('name').set }; };
;

/// `ask(w)`: what each of the kept three does with the window `w`.
const ask =
    \\globalThis.nop = () => {};
    \\globalThis.say = (f) => { try { return typeof f(); } catch (e) { return e.name; } };
    \\globalThis.ask = (w) => [say(() => { const id = kept.method.call(w, nop, 1000); clearTimeout(id); return id; }),
    \\  say(() => kept.get.call(w)), say(() => kept.set.call(w, 'named'))].join();
;

const Fixture = struct {
    browser: *Browser,
    page: u64,

    fn start(url: []const u8) !Fixture {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(page, .{ .base_url = url });
        return .{ .browser = browser, .page = browser.hostTraversableId() orelse return error.NoPage };
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
    }

    fn realm(self: *Fixture) !runtime.Context {
        return self.browser.traversableRealm(self.page) orelse error.NoRealm;
    }

    /// The other page than the opener's: its popup, asked for before the
    /// opener is navigated.
    fn popup(self: *Fixture) !u64 {
        var ids: [4]u64 = undefined;
        if (self.browser.traversableIds(&ids) != 2) return error.NoPopup;
        return if (ids[0] == self.page) ids[1] else ids[0];
    }

    /// The opener's page goes: a navigation to `url` ends its realm.
    fn leave(self: *Fixture, url: []const u8) !void {
        try self.browser.navigateWithOptions(url, .window, .{ .skip_load = true });
        const next = self.browser.current_context orelse return error.NoPage;
        try next.loadHTML(page, .{ .base_url = url });
        for (0..5) |_| try self.browser.runEventLoop(20);
    }

    fn turn(self: *Fixture) !void {
        for (0..5) |_| try self.browser.runEventLoop(20);
    }
};

fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

fn expectIn(target: runtime.Context, source: []const u8, expected: []const u8) !void {
    const answer = try engine.evaluateClassicScriptToString(target, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
    defer testing.allocator.free(answer);
    testing.expectEqualStrings(expected, answer) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

/// A method answers an id, the getter a width; the setter answers nothing.
const works = "number,number,undefined";
const refused = "SecurityError,SecurityError,SecurityError";

test "a function of a page that was navigated away works on a window of its origin" {
    var fixture = try Fixture.start("http://evt657b.test/opener.html");
    defer fixture.stop();
    try expectIn(try fixture.realm(), keep ++
        \\give(open('about:blank'));
        \\'ok'
    , "ok");
    try fixture.turn();
    const popup = try fixture.popup();
    const popup_realm = fixture.browser.traversableRealm(popup) orelse return error.NoRealm;
    try expectIn(popup_realm, ask ++ "ask(window)", works);
    try fixture.leave("http://evt657b.test/next.html");
    try expectIn(popup_realm, "ask(window)", works);
    try expectIn(popup_realm, "window.name", "named");
    // The function's own window went with its page: it has no receiver of its
    // own any more.
    try expectIn(popup_realm, "typeof kept.method", "function");
}

test "a function of a page that was navigated away is refused on a window of another origin" {
    var fixture = try Fixture.start("http://evt657b.test/opener.html");
    defer fixture.stop();
    try expectIn(try fixture.realm(), keep ++
        \\give(open('about:blank'));
        \\'ok'
    , "ok");
    try fixture.turn();
    const popup = try fixture.popup();
    const popup_realm = fixture.browser.traversableRealm(popup) orelse return error.NoRealm;
    // A sandboxed document's origin is an opaque one of its own.
    try expectIn(popup_realm, ask ++
        \\globalThis.other = document.body.appendChild(document.createElement('iframe'));
        \\other.sandbox = 'allow-scripts';
        \\other.srcdoc = '<p>another origin</p>';
        \\'ok'
    , "ok");
    try fixture.turn();
    try expectIn(popup_realm, "ask(other.contentWindow)", refused);
    try fixture.leave("http://evt657b.test/next.html");
    try expectIn(popup_realm, "ask(other.contentWindow)", refused);
    try expectIn(popup_realm, "ask(window)", works);
}

test "the domain a page set before it left still counts: its functions work where both set it, and only there" {
    var fixture = try Fixture.start("http://www.evt657b.test/opener.html");
    defer fixture.stop();
    // The popup's initial document has its opener's origin itself, so the
    // domain the opener sets is the popup's too.
    try expectIn(try fixture.realm(), keep ++
        \\document.domain = 'evt657b.test';
        \\give(open('about:blank'));
        \\'ok'
    , "ok");
    try fixture.turn();
    const popup = try fixture.popup();
    const popup_realm = fixture.browser.traversableRealm(popup) orelse return error.NoRealm;
    try expectIn(popup_realm, ask ++ "[document.domain, ask(window)].join()", "evt657b.test," ++ works);
    // A blob: document of the popup's has the tuple origin and no domain.
    try expectIn(popup_realm,
        \\globalThis.plain = document.body.appendChild(document.createElement('iframe'));
        \\plain.src = URL.createObjectURL(new Blob(['<p>no domain</p>'], { type: 'text/html' }));
        \\'ok'
    , "ok");
    try fixture.turn();
    try expectIn(popup_realm, "ask(plain.contentWindow)", refused);
    try fixture.leave("http://www.evt657b.test/next.html");
    try expectIn(popup_realm, "ask(window)", works);
    try expectIn(popup_realm, "ask(plain.contentWindow)", refused);
}

test "an opaque origin is known again after its page left, and only by the windows that share it" {
    var fixture = try Fixture.start("http://evt657b.test/opener.html");
    defer fixture.stop();
    // A data: document's origin is an opaque one, which the initial document
    // of a popup it opens shares (HTML "determine the origin": about:blank
    // takes its creator's; a sandboxed creator's popup would have an opaque
    // one of its own). Its functions outlive the frame in the popup.
    try expectIn(try fixture.realm(),
        \\const script = `
        \\  const member = (name) => Object.getOwnPropertyDescriptor(window, name) || Object.getOwnPropertyDescriptor(Window.prototype, name);
        \\  const popup = open('about:blank');
        \\  popup.kept = { method: setTimeout, get: member('innerWidth').get, set: member('name').set };
        \\`;
        \\globalThis.frame = document.body.appendChild(document.createElement('iframe'));
        \\frame.src = 'data:text/html,' + encodeURIComponent('<script>' + script + '<' + '/script>');
        \\'ok'
    , "ok");
    try fixture.turn();
    const popup = try fixture.popup();
    const popup_realm = fixture.browser.traversableRealm(popup) orelse return error.NoRealm;
    try expectIn(popup_realm, ask ++ "[origin, ask(window)].join()", "null," ++ works);
    // Another opaque origin is another origin.
    try expectIn(popup_realm,
        \\globalThis.other = document.body.appendChild(document.createElement('iframe'));
        \\other.src = 'data:text/html,<p>another opaque origin</p>';
        \\'ok'
    , "ok");
    try fixture.turn();
    try expectIn(popup_realm, "ask(other.contentWindow)", refused);
    // The page goes, and its frame with it.
    try fixture.leave("http://evt657b.test/next.html");
    try expectIn(popup_realm, "ask(window)", works);
    try expectIn(popup_realm, "ask(other.contentWindow)", refused);
}

test "a function of a frame that was removed, or navigated, before its page left works on a window of its origin" {
    for ([_][]const u8{ "f.remove();", "f.srcdoc = '<p>gone</p>';" }) |end| {
        var fixture = try Fixture.start("http://evt657b.test/opener.html");
        defer fixture.stop();
        try expectIn(try fixture.realm(),
            \\globalThis.popup = open('about:blank');
            \\globalThis.f = document.body.appendChild(document.createElement('iframe'));
            \\f.srcdoc = '<p>a frame of the opener</p>';
            \\'ok'
        , "ok");
        try fixture.turn();
        try expectIn(try fixture.realm(),
            \\const inner = f.contentWindow;
            \\const member = (name) => Object.getOwnPropertyDescriptor(inner, name) || Object.getOwnPropertyDescriptor(inner.Window.prototype, name);
            \\popup.kept = { method: inner.setTimeout, get: member('innerWidth').get, set: member('name').set };
            \\'ok'
        , "ok");
        const popup = try fixture.popup();
        const popup_realm = fixture.browser.traversableRealm(popup) orelse return error.NoRealm;
        const source = try std.mem.concat(testing.allocator, u8, &.{ end, " 'ok'" });
        defer testing.allocator.free(source);
        try expectIn(try fixture.realm(), source, "ok");
        try fixture.turn();
        try expectIn(popup_realm, ask ++ "ask(window)", works);
        try fixture.leave("http://evt657b.test/next.html");
        try expectIn(popup_realm, "ask(window)", works);
    }
}
