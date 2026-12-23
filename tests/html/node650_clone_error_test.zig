//! A value that cannot be cloned is told with a "DataCloneError" DOMException of the realm whose function was asked (HTML
//! 2.7.3 StructuredSerializeInternal, steps 20 and 23; Web IDL 2.8.2 "throw a DOMException": in the current realm). It is
//! that realm's own DOMException: not what the page has put under the name since, and not the one of the document that the
//! frame shows by then.
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const browser_mod = @import("browser");

const Browser = browser_mod.Browser;

const url = "http://node650.test/page.html";

/// `refuses()` says 'own' when what cannot be cloned is refused with a DataCloneError of this realm's own DOMException, whichever
/// way the value comes, or whichever way whose name begins with `kind`. No backquote, no backslash, no dollar: a template holds
/// it.
const script =
    \\<script>
    \\const own = DOMException;
    \\globalThis.refuses = (kind = '') => {
    \\  const ways = { 'a call': () => structuredClone(() => {}), 'a call, a member': () => structuredClone({ a: [Symbol()] }), 'a call, a node': () => structuredClone(document),
    \\    'a port': () => new MessageChannel().port1.postMessage(() => {}), 'a port, a member': () => new MessageChannel().port1.postMessage({ a: [Symbol()] }) };
    \\  const told = Object.keys(ways).filter((way) => way.startsWith(kind)).map((way) => {
    \\    try { ways[way](); return way + ' took it'; }
    \\    catch (e) { return Object.getPrototypeOf(e) === own.prototype && e.name === 'DataCloneError' && e.code === 25 && typeof e.message === 'string' && e.message !== '' ? '' : way + ': ' + e; }
    \\  });
    \\  return told.filter(Boolean).join(', ') || 'own';
    \\};
    \\</script>
;

const Fixture = struct {
    browser: *Browser,

    fn start() !Fixture {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML("<!doctype html><html><head><title>node650</title>" ++ script ++ "</head><body></body></html>", .{ .base_url = url });
        return .{ .browser = browser };
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
    }

    /// The frames' navigations and loads.
    fn turn(self: *Fixture) !void {
        for (0..8) |_| try self.browser.runEventLoop(20);
    }

    fn expect(self: *Fixture, source: []const u8, expected: []const u8) !void {
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        const answer = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
        defer testing.allocator.free(answer);
        testing.expectEqualStrings(expected, answer) catch |err| {
            std.debug.print("script: {s}\n", .{source});
            return err;
        };
    }
};

fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

test "a value that cannot be cloned is told with the realm's own DOMException, whatever the page calls by that name" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expect("refuses()", "own");
    try fixture.expect("globalThis.asked = 0; globalThis.DOMException = class { constructor() { asked++; } }; refuses() + ' ' + asked", "own 0");
    try fixture.expect("delete globalThis.DOMException; refuses()", "own");
}

test "a value that cannot be cloned is told with the realm's own DOMException, whatever its frame shows by then" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expect("globalThis.page = `" ++ "<p>a page</p>" ++ script ++ "`; " ++
        \\globalThis.kept = ['one origin', 'sandboxed', 'removed'].map((name) => {
        \\  const frame = document.body.appendChild(document.createElement('iframe')); frame.srcdoc = page; return { name, frame };
        \\}); kept.length
    , "3");
    try fixture.turn();
    try fixture.expect("for (const one of kept) one.refuses = one.frame.contentWindow.refuses; kept.map((one) => one.refuses()).join()", "own,own,own");
    try fixture.expect(
        \\const [same, sandboxed, removed] = kept.map((one) => one.frame);
        \\sandboxed.sandbox = 'allow-scripts'; same.srcdoc = sandboxed.srcdoc = page + ' ' + 'the next'; removed.remove(); 'gone'
    , "gone");
    try fixture.turn();
    try fixture.expect("same.contentDocument.body.textContent.includes('the next') + ' ' + sandboxed.contentDocument", "true null");
    // structuredClone(value) names no object to call it on: that is the frame's WindowProxy, which a sandboxed document has by
    // then. A port is its own.
    try fixture.expect("kept.map((one) => one.name + ': ' + one.refuses(one.name === 'sandboxed' ? 'a port' : '')).join('; ')", "one origin: own; sandboxed: own; removed: own");
    try fixture.expect("same.contentWindow.refuses()", "own");
}
