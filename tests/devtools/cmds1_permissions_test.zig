//! Browser.grantPermissions, Browser.setPermission and Browser.resetPermissions (GitHub
//! #1001): Playwright's `context.grantPermissions([...], { origin })` and
//! `clearPermissions()`, Puppeteer's `browserContext.overridePermissions(origin, [...])`,
//! `setPermission(origin, ...)` and `clearPermissionOverrides()`. Each is sent on the
//! browser session with the context's id
//! (packages/playwright-core/src/server/chromium/crBrowser.ts `doGrantPermissions`,
//! packages/puppeteer-core/src/cdp/BrowserContext.ts).
//!
//! What the pages say is what Chrome for Testing 160.0.8195.19 said when it was asked the
//! same (wpt-results/lanes/cmds1/evidence/permissions/), but for what a page is told that
//! nobody has set: there each permission is "prompt" here.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const grant = "Browser.grantPermissions";
const set = "Browser.setPermission";
const reset = "Browser.resetPermissions";

/// `states()`: the first letter of what each permission is - geolocation, notifications,
/// push, midi, midi with sysex, camera, microphone, persistent-storage, storage-access and
/// screen-wake-lock - and what Notification.permission says.
const states_js =
    \\states = async () => {
    \\  const asked = [{ name: 'geolocation' }, { name: 'notifications' }, { name: 'push', userVisibleOnly: true }, { name: 'midi' }, { name: 'midi', sysex: true }, { name: 'camera' }, { name: 'microphone' }, { name: 'persistent-storage' }, { name: 'storage-access' }, { name: 'screen-wake-lock' }];
    \\  const all = await Promise.all(asked.map(what => navigator.permissions.query(what)));
    \\  return all.map(status => status.state[0]).join('') + ' ' + Notification.permission;
    \\};
;
const nobody = "pppppppppp default";

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>" ++ states_js ++ "</script>", "" },
    .{ "/worker.js", "navigator.permissions.query({ name: 'screen-wake-lock' }).then(status => { postMessage(status.state); status.onchange = () => postMessage(status.state) })", "" },
};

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

    fn granted(self: Asked, origin: ?[]const u8, types: []const []const u8) !void {
        _ = try self.browser.ok(grant, .{ .origin = origin, .browserContextId = self.context, .permissions = types });
    }

    fn setTo(self: Asked, permission: anytype, setting: []const u8, origin: ?[]const u8) !void {
        _ = try self.browser.ok(set, .{ .permission = permission, .setting = setting, .origin = origin, .browserContextId = self.context });
    }

    fn cleared(self: Asked) !void {
        _ = try self.browser.ok(reset, .{ .browserContextId = self.context });
    }
};

test "a client grants an origin the permissions that it names, and denies it every other" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    const site = fx.origin;
    try it.page.expect(nobody, "states()");
    try it.page.run("log = []; (async () => { for (const name of ['geolocation', 'notifications', 'camera']) { const status = await navigator.permissions.query({ name }); status.onchange = () => log.push(name + ' ' + status.state) } })().then(() => log.push('asked'))");
    // What the page has asked for hears of each change.
    const heard = "new Promise(all => { const look = () => log.length < 3 ? setTimeout(look) : all(log.splice(0).sort().join()); look() })";
    try it.page.expect("asked", "new Promise(there => { const look = () => log.length ? there(log.splice(0)) : setTimeout(look); look() })");
    try it.granted(site, &.{"geolocation"});
    try it.page.expect("gdddddddpd denied", "states()");
    try it.page.expect("camera denied,geolocation granted,notifications denied", heard);
    // Each call stands for itself: the last one's grants are gone.
    try it.granted(site, &.{"notifications"});
    try it.page.expect("dggdddddpd granted", "states()");
    try it.granted(site, &.{});
    try it.page.expect("ddddddddpd denied", "states()");
    try it.cleared();
    try it.page.expect(nobody, "states()");
    // Every origin, for a client that names none, and one that has its own.
    try it.granted(null, &.{ "geolocation", "videoCapture" });
    const other = try it.browser.opened("/page", it.context);
    try other.go(try other.format("http://localhost:{d}/page", .{fx.site.listener.port()}));
    try it.page.expect("gddddgddpd denied", "states()");
    try other.expect("gddddgddpd denied", "states()");
    try it.granted(try it.page.format("{s}/some/path?query", .{site}), &.{ "midi", "audioCapture", "durableStorage", "storageAccess", "wakeLockScreen", "clipboardReadWrite", "vr" });
    try it.page.expect("dddgddgggg denied", "states()");
    try other.expect("gddddgddpd denied", "states()");
    // A worker asks the same store, and hears of a change too.
    try it.page.expect("granted", "new Promise(said => { said_later = []; w = new Worker('/worker.js'); w.onmessage = e => { said(e.data); said_later.push(e.data) } })");
    try it.granted(site, &.{});
    try it.page.expect("granted,denied", "new Promise(all => { const look = () => said_later.length < 2 ? setTimeout(look) : all(said_later.join()); look() })");
    // The fixture's own tab is in the default context.
    const own: Tab = .first(&fx);
    try own.go("/page");
    try own.expect(nobody, "states()");
    _ = try it.browser.ok(grant, .{ .origin = site, .permissions = &[_][]const u8{"geolocation"} });
    try own.expect("gdddddddpd denied", "states()");
    _ = try it.browser.ok(reset, .{});
    try own.expect(nobody, "states()");
}

test "a client sets one permission of an origin, and leaves the others as they are" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    const site = fx.origin;
    try it.setTo(.{ .name = "geolocation" }, "granted", site);
    try it.page.expect("gppppppppp default", "states()");
    try it.setTo(.{ .name = "geolocation" }, "denied", site);
    try it.page.expect("dppppppppp default", "states()");
    try it.setTo(.{ .name = "geolocation" }, "prompt", site);
    try it.page.expect(nobody, "states()");
    // The stronger one granted grants the weaker, the weaker denied denies the stronger.
    try it.setTo(.{ .name = "midi", .sysex = true }, "granted", site);
    try it.page.expect("pppggppppp default", "states()");
    try it.setTo(.{ .name = "midi" }, "denied", site);
    try it.page.expect("pppddppppp default", "states()");
    // Push is what notifications are, in every origin.
    try it.setTo(.{ .name = "push", .userVisibleOnly = true }, "granted", null);
    try it.page.expect("pggddppppp granted", "states()");
    try it.setTo(.{ .name = "notifications" }, "denied", site);
    try it.page.expect("pddddppppp denied", "states()");
    // No page hears that it was denied the storage of its site.
    try it.setTo(.{ .name = "storage-access" }, "granted", site);
    try it.page.expect("pddddpppgp denied", "states()");
    try it.setTo(.{ .name = "storage-access" }, "denied", site);
    try it.page.expect("pddddppppp denied", "states()");
    try it.cleared();
    try it.page.expect(nobody, "states()");
}

test "a granted permission lets the page do what it is for, and a denied one does not" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    const site = fx.origin;
    _ = try it.page.ok("Emulation.setGeolocationOverride", .{ .latitude = 10, .longitude = 20, .accuracy = 5 });
    const position = "new Promise(there => navigator.geolocation.getCurrentPosition(p => there([p.coords.latitude, p.coords.longitude]), e => there('error ' + e.code)))";
    try it.granted(site, &.{"geolocation"});
    try it.page.expect("10,20", position);
    try it.granted(site, &.{});
    try it.page.expect("error 1", position);
}

test "the pages of a Browser that shares its Profile with none have the permissions that a client sets" {
    var fx: events.Fixture = .{ .shares = false };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const browser: Tab = .browser(&fx);
    try page.go("/page");
    _ = try browser.ok(grant, .{ .origin = fx.origin, .permissions = &[_][]const u8{ "geolocation", "midiSysex" } });
    try page.expect("gddggdddpd denied", "states()");
    _ = try browser.ok(set, .{ .permission = .{ .name = "camera" }, .setting = "granted" });
    try page.expect("gddggdddpd denied", "states()");
    _ = try browser.ok(reset, .{});
    try page.expect(nobody, "states()");
    const second = try page.another();
    _ = try second.ok(set, .{ .permission = .{ .name = "camera" }, .setting = "granted" });
    try page.expect("pppppgpppp default", "states()");
    try second.detach();
    try page.expect(nobody, "states()");
}

test "the permissions that a session set end with it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    const second = try it.page.another();
    _ = try second.ok(grant, .{ .origin = fx.origin, .browserContextId = it.context, .permissions = &[_][]const u8{"videoCapture"} });
    try it.page.expect("dddddgddpd denied", "states()");
    // All of the context's, as in Chrome, the first session's too.
    try it.granted(fx.origin, &.{"audioCapture"});
    try it.page.expect("ddddddgdpd denied", "states()");
    try second.detach();
    try it.page.expect(nobody, "states()");
}

test "a permission that nobody knows, or that cannot be granted, is refused with Chrome's words" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const browser: Tab = .browser(&fx);
    const none: []const []const u8 = &.{};
    const opaque_origin = "Permission can't be granted to opaque origins.";
    try browser.refused(grant, .{ .permissions = &[_][]const u8{"foo"} }, -32602, "Unknown permission type: foo");
    for ([_][]const u8{ "data:text/html,x", "nonsense", "" }) |origin| try browser.refused(grant, .{ .permissions = none, .origin = origin }, -32602, opaque_origin);
    try browser.refused(grant, .{ .permissions = none, .browserContextId = "ABC" }, -32602, "Failed to find browser context for id ABC");
    try browser.refused(grant, .{}, -32602, "Invalid parameters");
    const geolocation = .{ .name = "geolocation" };
    try browser.refused(set, .{ .permission = .{ .name = "foo" }, .setting = "granted" }, -32602, "Invalid PermissionDescriptor name: foo");
    try browser.refused(set, .{ .permission = geolocation, .setting = "maybe" }, -32602, "Unknown permission setting: maybe");
    try browser.refused(set, .{ .permission = geolocation, .setting = "granted", .origin = "data:x" }, -32602, opaque_origin);
    try browser.refused(set, .{ .permission = geolocation, .setting = "granted", .origin = fx.origin, .embeddedOrigin = "data:x" }, -32602, opaque_origin);
    try browser.refused(set, .{ .permission = .{ .name = "push" }, .setting = "granted" }, -32602, "Push Permission without userVisibleOnly:true isn't supported");
    try browser.refused(set, .{ .permission = .{ .name = "fullscreen" }, .setting = "granted" }, -32602, "Fullscreen Permission only supports allowWithoutGesture:true");
    try browser.refused(set, .{ .permission = geolocation, .setting = "granted", .browserContextId = "ABC" }, -32602, "Failed to find browser context for id ABC");
    try browser.refused(set, .{ .permission = geolocation }, -32602, "Invalid parameters");
    try browser.refused(reset, .{ .browserContextId = "ABC" }, -32602, "Failed to find browser context for id ABC");
}

test "the local network and the device itself have a permission each, and the older name stands for both (GitHub #1168)" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    const site = fx.origin;
    const networks = "Promise.all(['local-network', 'loopback-network'].map(name => navigator.permissions.query({ name }))).then(all => all.map(status => status.state).join())";
    try it.page.expect("prompt,prompt", networks);
    try it.granted(site, &.{"localNetwork"});
    try it.page.expect("granted,denied", networks);
    try it.granted(site, &.{"loopbackNetwork"});
    try it.page.expect("denied,granted", networks);
    try it.granted(site, &.{"localNetworkAccess"});
    try it.page.expect("granted,granted", networks);
    try it.granted(site, &.{"geolocation"});
    try it.page.expect("denied,denied", networks);
    try it.cleared();
    try it.setTo(.{ .name = "local-network-access" }, "denied", site);
    try it.page.expect("denied,denied", networks);
    try it.setTo(.{ .name = "loopback-network" }, "granted", site);
    try it.page.expect("denied,granted", networks);
    try it.setTo(.{ .name = "local-network" }, "prompt", site);
    try it.page.expect("prompt,granted", networks);
}
