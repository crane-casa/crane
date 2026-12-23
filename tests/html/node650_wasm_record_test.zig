//! A realm's WebAssembly record is the realm's own: the constructors and prototypes that a document's functions get from
//! WebAssembly are those of their own realm, whenever they first ask and whichever document their frame shows then
//! (WebAssembly JavaScript Interface 5, a namespace object for each realm; Web IDL 3.8, the interface prototype object of
//! NewTarget's realm).
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const engine = @import("engine");
const browser_mod = @import("browser");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;

/// What every document here has: `asks()` says 'own', or names what its WebAssembly gave that is not its realm's own. A
/// function's realm is the one whose Array.prototype it falls back to as a NewTarget with no prototype (GetFunctionRealm;
/// a bound function has none of its own). A document asks when its parent says so, and says what it found.
const script =
    \\<script>
    \\globalThis.asks = () => {
    \\  const bytes = new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]), F = function () {}; F.prototype = 1;
    \\  const isOwn = (C) => Object.getPrototypeOf(Reflect.construct(Array, [], Function.prototype.bind.call(C))) === Array.prototype;
    \\  const { Module, Memory } = WebAssembly;
    \\  const found = {
    \\    'Module': isOwn(Module), "Module.prototype's constructor": Module.prototype.constructor === Module,
    \\    'Memory': isOwn(Memory), "Memory.prototype's constructor": Memory.prototype.constructor === Memory,
    \\    'the prototype for a NewTarget with none': Object.getPrototypeOf(Reflect.construct(Module, [bytes], F)) === Module.prototype,
    \\    'new Module()': Object.getPrototypeOf(new Module(bytes)) === Module.prototype,
    \\  };
    \\  return Object.keys(found).filter((name) => !found[name]).join(', ') || 'own';
    \\};
    \\addEventListener('message', () => parent.postMessage(name + ': ' + asks(), '*'));
    \\</script>
;
const quiet = "<!doctype html><p>a page that has not asked</p>" ++ script ++ "<script>parent.postMessage('here', '*')</script>";
const used = "<!doctype html><p>a page that has asked</p>" ++ script ++ "<script>asks(); parent.postMessage('here', '*')</script>";

const routes = [_]http.Route{
    .{ .path = "/quiet.html", .content_type = "text/html", .body = quiet },
    .{ .path = "/used.html", .content_type = "text/html", .body = used },
};

const page_url = "http://node650.test/page.html";

const Page = struct {
    server: *http.Server,
    browser: *Browser,
    proxy: [64]u8 = undefined,

    fn open(self: *Page) !void {
        self.server = try http.Server.start(testing.allocator, &routes);
        errdefer self.server.stop();
        self.browser = try Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .proxy = .{ .manual = .{ .http = try self.server.proxyUrl(&self.proxy), .no_proxy = "" } },
        });
        errdefer self.browser.deinit();
        try self.browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = self.browser.current_context orelse return error.NoPage;
        try context.loadHTML("<!doctype html><body></body>", .{ .base_url = page_url });
    }

    fn close(self: *Page) void {
        self.browser.deinit();
        self.server.stop();
    }

    fn answer(self: *Page, source: []const u8) ![]const u8 {
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
    }

    fn expect(self: *Page, source: []const u8, expected: []const u8) !void {
        const got = try self.answer(source);
        defer testing.allocator.free(got);
        testing.expectEqualStrings(expected, got) catch |err| {
            std.debug.print("script: {s}\n", .{source});
            return err;
        };
    }

    /// Turns of the event loop until `condition` holds.
    fn until(self: *Page, condition: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(condition)) {
            const got = try self.answer(condition);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
            _ = try self.browser.runEventLoopBlocking(10);
        }
        std.debug.print("never true: {s}\n", .{condition});
        return error.ConditionNeverMet;
    }
};

fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

/// Frames that show a page that has not asked, whose `asks` is kept, and then go on: `next` is the document that comes
/// after it, whatever its origin. First the documents that are gone ask, then the ones that are shown.
fn afterAnother(comptime next: []const u8) !void {
    var page: Page = undefined;
    try page.open();
    defer page.close();
    try page.expect(
        \\globalThis.said = []; addEventListener('message', (e) => said.push(e.data));
        \\globalThis.kept = ['one origin', 'sandboxed', 'another host', 'removed'].map((name) => {
        \\  const frame = document.createElement('iframe'); frame.name = name; frame.src = '/quiet.html'; document.body.append(frame); return { name, frame };
        \\});
        \\kept.length
    , "4");
    try page.until("said.length === 4");
    try page.expect(
        \\for (const one of kept) one.asks = one.frame.contentWindow.asks;
        \\said.length = 0;
        \\const [same, sandboxed, other, removed] = kept.map((one) => one.frame);
        \\sandboxed.sandbox = 'allow-scripts';
    ++ "same.src = sandboxed.src = '" ++ next ++ "'; other.src = 'http://other.test" ++ next ++ "'; removed.remove(); kept.map((one) => typeof one.asks).join()", "function,function,function,function");
    try page.until("said.length === 3");
    // The documents that are gone, each asking for the first time.
    try page.expect("kept.map((one) => one.name + ': ' + one.asks()).join('; ')", "one origin: own; sandboxed: own; another host: own; removed: own");
    // The documents that are shown.
    try page.expect("said.length = 0; for (const one of kept.slice(0, 3)) one.frame.contentWindow.postMessage('ask', '*'); said.length", "0");
    try page.until("said.length === 3");
    try page.expect("said.sort().join('; ')", "another host: own; one origin: own; sandboxed: own");
    // And those that are gone once more, now that every document has asked.
    try page.expect("kept.map((one) => one.name + ': ' + one.asks()).join('; ')", "one origin: own; sandboxed: own; another host: own; removed: own");
}

test "a realm's WebAssembly record is the realm's own: before the document after it has asked for its own" {
    try afterAnother("/quiet.html");
}

test "a realm's WebAssembly record is the realm's own: after the document after it has asked for its own" {
    try afterAnother("/used.html");
}
