//! The elements that `Image`, `Option` and `Audio` of a window make belong to that window's own document (HTML 4.8.4.1,
//! 4.10.10, 4.8.11.1, step 1: "Let document be the current global object's associated Document"), before its frame shows
//! another document and after.
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");

const Browser = browser_mod.Browser;

const url = "http://node650.test/page.html";
const page = "<!doctype html><html><head><title>node650</title></head><body></body></html>";

const Fixture = struct {
    browser: *Browser,

    fn start() !Fixture {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(page, .{ .base_url = url });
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

test "the elements that Image, Option and Audio of a window make belong to that window's own document" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expect(
        \\globalThis.kept = ['sandboxed', 'navigated', 'removed'].map((how) => {
        \\  const frame = document.body.appendChild(document.createElement('iframe')); frame.srcdoc = '<p>the first page</p>'; return { how, frame };
        \\});
        \\globalThis.belongs = (F, to) => [new F('5'), new F(), new F()].every((made) => made.ownerDocument === to) && new F().localName;
        \\kept.length
    , "3");
    try fixture.turn();
    try fixture.expect(
        \\for (const one of kept) { one.window = one.frame.contentWindow; one.document = one.frame.contentDocument; one.made = [one.window.Image, one.window.Option, one.window.Audio]; }
        \\kept.map((one) => one.document.body.textContent + ': ' + one.made.map((F) => belongs(F, one.document))).join('; ')
    , "the first page: img,option,audio; the first page: img,option,audio; the first page: img,option,audio");
    try fixture.expect(
        \\const [sandboxed, navigated, removed] = kept;
        \\sandboxed.frame.sandbox = 'allow-scripts'; sandboxed.frame.srcdoc = '<p>the second page</p>'; navigated.frame.srcdoc = '<p>the second page</p>'; removed.frame.remove(); 'gone'
    , "gone");
    try fixture.turn();
    // The former windows' own.
    try fixture.expect("kept[0].frame.contentDocument + ' ' + kept[1].frame.contentDocument.body.textContent + ' ' + kept[2].frame.contentWindow", "null the second page null");
    try fixture.expect("kept.map((one) => one.how + ': ' + one.made.map((F) => belongs(F, one.document))).join('; ')", "sandboxed: img,option,audio; navigated: img,option,audio; removed: img,option,audio");
    // The present window's: `contentWindow` is one object, and names the window of the document that the frame shows.
    try fixture.expect(
        \\const one = kept[1], w = one.frame.contentWindow, now = [w.Image, w.Option, w.Audio];
        \\[w === one.window, now.some((F, i) => F === one.made[i]), now.map((F) => belongs(F, one.frame.contentDocument)), one.made.map((F) => belongs(F, one.document))].join('; ')
    , "true; false; img,option,audio; img,option,audio");
    try fixture.expect("[Image, Option, Audio].map((F) => belongs(F, document)).join()", "img,option,audio");
}
