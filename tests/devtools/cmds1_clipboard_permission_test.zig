//! navigator.permissions.query() of the clipboard's two permissions and of the older name of the local network's (GitHub #1679):
//! each was a TypeError, though Crane asks these permissions before it does what they are for, and a client can grant them.
//!
//! What the browsers say, asked with Playwright 1.66.1 on December 26, 2026 (wpt-results/lanes/cmds1/evidence/names/
//! permissions-all.txt, evidence/permissions/clipboard-all.txt and local-network-access.txt): Chrome 160 answers "prompt" for
//! clipboard-read, "granted" for clipboard-write and "prompt" for local-network-access, and follows its client's word; Firefox
//! 162 and WebKit 27.2 have a TypeError for the three.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const script =
    \\const state = what => navigator.permissions.query(what).then(status => status.state, thrown => thrown.name);
    \\const states = async all => (await Promise.all(all.map(state))).join();
    \\clipboard = () => states([{ name: 'clipboard-read' }, { name: 'clipboard-write' }]);
    \\alone = () => states([{ name: 'clipboard-read', allowWithoutGesture: true }, { name: 'clipboard-write', allowWithoutGesture: true }]);
    \\networks = () => states(['local-network-access', 'local-network', 'loopback-network'].map(name => ({ name })));
    \\const done = async act => { try { return await act() ?? 'done' } catch (thrown) { return thrown.name } };
    \\does = async () => [
    \\  await done(() => navigator.clipboard.writeText('text')),
    \\  await done(() => navigator.clipboard.write([new ClipboardItem({ 'text/plain': 'text' })])),
    \\  await done(() => navigator.clipboard.readText()),
    \\].join();
    \\heard = [];
    \\listen = async name => { const status = kept = await navigator.permissions.query({ name }); status.onchange = () => heard.push(`${status.name} ${status.state}`); return status.state };
    \\hears = () => new Promise(told => { const look = () => heard.length ? told(heard.splice(0).join()) : setTimeout(look); look() });
;

const pages = [_]events.Page{.{ "/page", "<!doctype html><title>page</title><script>" ++ script ++ "</script>", "" }};

/// A page in a context of its own, and the browser session, which names the context.
const Asked = struct {
    browser: Tab,
    page: Tab,
    context: []const u8,

    fn open(fx: *events.Fixture) !Asked {
        const browser: Tab = .browser(fx);
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        return .{ .browser = browser, .page = try browser.opened("/page", context), .context = context };
    }

    fn granted(self: Asked, types: []const []const u8) !void {
        _ = try self.browser.ok("Browser.grantPermissions", .{ .origin = self.page.fx.origin, .browserContextId = self.context, .permissions = types });
    }

    fn setTo(self: Asked, name: []const u8, setting: []const u8) !void {
        _ = try self.browser.ok("Browser.setPermission", .{ .permission = .{ .name = name }, .setting = setting, .origin = self.page.fx.origin, .browserContextId = self.context });
    }

    fn cleared(self: Asked) !void {
        _ = try self.browser.ok("Browser.resetPermissions", .{ .browserContextId = self.context });
    }

    /// What the page is told of the clipboard, and what comes of a write, another one and a read that the user has asked for.
    fn clipboard(self: Asked, says: []const u8, does: []const u8) !void {
        try self.page.expect(says, "clipboard()");
        try self.page.expect(does, "does()");
        // No page does either without the user, whatever a client has granted.
        try self.page.expect("denied,denied", "alone()");
    }
};

test "a page is told what a read and a write of the clipboard go by, before and after a client's grant" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    // What this page has written it may read.
    try it.clipboard("prompt,granted", "done,done,text");
    try it.granted(&.{"clipboardReadWrite"});
    try it.clipboard("granted,denied", "NotAllowedError,NotAllowedError,text");
    try it.granted(&.{"clipboardSanitizedWrite"});
    try it.clipboard("denied,granted", "done,done,NotAllowedError");
    try it.granted(&.{ "clipboardReadWrite", "clipboardSanitizedWrite" });
    try it.clipboard("granted,granted", "done,done,text");
    try it.granted(&.{"geolocation"});
    try it.clipboard("denied,denied", "NotAllowedError,NotAllowedError,NotAllowedError");
    try it.cleared();
    try it.clipboard("prompt,granted", "done,done,text");
    try it.setTo("clipboard-write", "denied");
    try it.clipboard("prompt,denied", "NotAllowedError,NotAllowedError,text");
    // There is nobody who could be asked.
    try it.setTo("clipboard-write", "prompt");
    try it.clipboard("prompt,prompt", "NotAllowedError,NotAllowedError,text");
}

test "a page that has asked for a permission of the clipboard hears of a client's grant and of its end" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    try it.page.expect("prompt", "listen('clipboard-read')");
    try it.granted(&.{"clipboardReadWrite"});
    try it.page.expect("clipboard-read granted", "hears()");
    try it.cleared();
    try it.page.expect("clipboard-read prompt", "hears()");
    try it.page.expect("granted", "listen('clipboard-write')");
    try it.setTo("clipboard-write", "denied");
    try it.page.expect("clipboard-write denied", "hears()");
}

test "the older name of the local network's two permissions says what both are" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    try it.page.expect("prompt,prompt,prompt", "networks()");
    try it.setTo("local-network", "granted");
    try it.page.expect("prompt,granted,prompt", "networks()");
    try it.setTo("loopback-network", "granted");
    try it.page.expect("granted,granted,granted", "networks()");
    try it.setTo("local-network", "denied");
    try it.page.expect("denied,denied,granted", "networks()");
    try it.cleared();
    try it.page.expect("prompt", "listen('local-network-access')");
    try it.setTo("local-network-access", "granted");
    try it.page.expect("local-network-access granted", "hears()");
    try it.page.expect("granted,granted,granted", "networks()");
    try it.granted(&.{"localNetwork"});
    try it.page.expect("local-network-access denied", "hears()");
    try it.page.expect("denied,granted,denied", "networks()");
}

test "a grant that no page can use is answered, and the browser's log says so once" {
    const logged = @import("root").logs;
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    var lines = logged.warnings(.devtools);
    try it.granted(&.{ "clipboardReadWrite", "geolocation", "midiSysex", "localNetworkAccess" });
    try testing.expectEqual(lines, logged.warnings(.devtools));
    // One line for the command, whatever it names.
    try it.granted(&.{ "backgroundSync", "geolocation", "localFonts", "pointerLock" });
    lines += 1;
    try testing.expectEqual(lines, logged.warnings(.devtools));
    // A client that grants a list to each of its contexts is told once.
    try it.granted(&.{ "backgroundSync", "localFonts" });
    try it.setTo("local-fonts", "granted");
    try it.setTo("nfc", "denied");
    try testing.expectEqual(lines, logged.warnings(.devtools));
    try it.setTo("nfc", "granted");
    try testing.expectEqual(lines + 1, logged.warnings(.devtools));
    // The page is told the truth: there is no such feature.
    try it.page.expect("TypeError", "navigator.permissions.query({ name: 'background-sync' }).catch(thrown => thrown.name)");
}
