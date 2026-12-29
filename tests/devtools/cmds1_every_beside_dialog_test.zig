//! What needs nothing of a page is answered beside the dialog that the page stands in (GitHub #1952). Chrome 160 answers 217 of the protocol's 670
//! commands there, each asked once with made-up parameters; Crane answered 41 (wpt-results/lanes/cmds1/evidence/dialogevery1952). Firefox and
//! Safari do not speak the protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>keys = 0; onkeydown = () => keys++; onmousedown = () => keys++; focused = 0; onfocus = () => focused++</script>", "" },
};

/// The page of the first tab, which stands in a dialog: `stands` is the command that is answered behind it.
const Asking = struct {
    page: Tab,
    stands: i64,

    fn start(fx: *events.Fixture) !Asking {
        const page: Tab = .first(fx);
        try page.go("/page");
        const from = fx.rec.log.items.len;
        const stands = try page.tell("Runtime.evaluate", .{ .expression = "String(confirm('?'))" });
        _ = try page.hears("Page.javascriptDialogOpening", from, &.{});
        return .{ .page = page, .stands = stands };
    }

    /// The dialog is there still, and is answered now.
    fn end(self: Asking) !void {
        try testing.expectEqual(null, self.page.fx.rec.responseIndex(self.stands));
        _ = try self.page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
        _ = try self.page.answerAt(self.stands);
    }
};

test "a client asks beside a dialog for all that is the browser's" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const asking: Asking = try .start(&fx);
    const page = asking.page;
    _ = try page.ok("Network.setCookie", .{ .url = fx.origin, .name = "a", .value = "1" });
    _ = try page.ok("Network.setCookies", .{ .cookies = &[_]struct { url: []const u8, name: []const u8, value: []const u8 }{ .{ .url = fx.origin, .name = "b", .value = "2" }, .{ .url = fx.origin, .name = "c", .value = "3" } } });
    _ = try page.ok("Network.deleteCookies", .{ .url = fx.origin, .name = "b" });
    try testing.expectEqual(2, cdp.at(try page.ok("Network.getCookies", .{}), "cookies").?.array.items.len);
    try testing.expectEqual(2, cdp.at(try page.ok("Network.getAllCookies", .{}), "cookies").?.array.items.len);
    _ = try page.ok("Emulation.setGeolocationOverride", .{ .latitude = 1, .longitude = 2, .accuracy = 3 });
    _ = try page.ok("WebAuthn.enable", .{});
    _ = try page.ok("WebAuthn.addVirtualAuthenticator", .{ .options = .{ .protocol = "ctap2", .transport = "usb" } });
    for ([_][]const u8{ "Browser.getWindowForTarget", "Emulation.clearDeviceMetricsOverride", "Emulation.clearGeolocationOverride", "Fetch.enable", "Inspector.enable", "Inspector.disable", "Network.canEmulateNetworkConditions", "Network.clearBrowserCache", "Page.bringToFront", "Page.getNavigationHistory", "Page.resetNavigationHistory", "Page.stopLoading", "Page.stopScreencast", "Security.enable", "Security.disable", "Storage.getStorageKey", "WebAuthn.disable" }) |method| {
        errdefer std.debug.print("{s}\n", .{method});
        _ = try page.ok(method, .{});
    }
    _ = try page.ok("Input.setInterceptDrags", .{ .enabled = false });
    _ = try page.ok("Security.setIgnoreCertificateErrors", .{ .ignore = false });
    _ = try page.ok("Page.setDownloadBehavior", .{ .behavior = "deny" });
    _ = try page.ok("Network.emulateNetworkConditionsByRule", .{ .offline = false, .emulateOfflineServiceWorker = false, .matchedNetworkConditions = &[_]bool{} });
    // What Crane does not have is refused there and then.
    for ([_][]const u8{ "Autofill.enable", "Input.imeSetComposition", "Input.setIgnoreInputEvents", "Network.enableReportingApi", "Page.getAppManifest", "No.such" }) |method| try page.refused(method, .{}, -32601, try page.format("'{s}' wasn't found", .{method}));
    try asking.end();
    try page.expect("a=1; c=3", "document.cookie");
    _ = try page.ok("Network.clearBrowserCookies", .{});
}

test "a client that comes while a page stands in a dialog is answered when the page goes on" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const asking: Asking = try .start(&fx);
    // Its session begins with the page's next turn. What it asked of the browser was read before that, and nobody answered.
    const other = try asking.page.another();
    const asked = try other.tell("Network.getCookies", .{});
    // The dialog's own loop has had it.
    _ = try asking.page.ok("Network.getCookies", .{});
    try asking.end();
    const answer = fx.rec.at(try other.answerAt(asked));
    errdefer std.debug.print("{f}\n", .{std.json.fmt(answer, .{})});
    try testing.expectEqual(0, cdp.at(answer, "result.cookies").?.array.items.len);
}

test "a page in a dialog hears of no key and no click, and its client is answered" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const asking: Asking = try .start(&fx);
    const page = asking.page;
    for ([_][]const u8{ "keyDown", "keyUp" }) |kind| _ = try page.ok("Input.dispatchKeyEvent", .{ .type = kind, .key = "a", .code = "KeyA", .text = if (kind.len == 7) "a" else "" });
    for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| _ = try page.ok("Input.dispatchMouseEvent", .{ .type = kind, .x = 5, .y = 5, .button = "left", .clickCount = 1 });
    const wrong = try page.ask("Input.dispatchMouseEvent", .{ .type = "mousePressed" });
    try testing.expectEqual(-32602, cdp.at(wrong, "error.code").?.integer);
    try asking.end();
    try page.expect("0", "keys");
    _ = try page.ok("Input.dispatchKeyEvent", .{ .type = "keyDown", .key = "a", .code = "KeyA", .text = "a" });
    try page.expect("1", "keys");
}

test "a tab that is brought to the front beside its dialog has the focus once the page goes on" {
    var fx: events.Fixture = .{};
    try fx.start(.{ .focus = .active_tab }, &pages);
    defer fx.stop();
    // (The focus goes from tab to tab of one Browser. Only a program that builds Crane in asks for that, and its pages are in one process.)
    _ = try fx.browserHost();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const other = try page.beside("/page?other");
    _ = try other.ok("Page.bringToFront", .{});
    try page.expect("false", "document.hasFocus()");
    const from = fx.rec.log.items.len;
    const stands = try page.tell("Runtime.evaluate", .{ .expression = "before = focused; confirm('?'); String(focused - before)" });
    _ = try page.hears("Page.javascriptDialogOpening", from, &.{});
    _ = try page.ok("Page.bringToFront", .{});
    _ = try page.ok("Page.handleJavaScriptDialog", .{ .accept = true });
    // No listener of the page's has run while its script stood there.
    try testing.expectEqualStrings("0", cdp.stringAt(fx.rec.at(try page.answerAt(stands)), "result.result.value").?);
    try page.expect("true", "new Promise(r => { const l = () => document.hasFocus() ? r(true) : setTimeout(l, 1); l() })");
}
