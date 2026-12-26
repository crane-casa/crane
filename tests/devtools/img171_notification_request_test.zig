//! Notification.requestPermission() (GitHub #1464): a page that asks is answered,
//! by its promise and by the callback that older pages give, with what a client has
//! said of the origin; and where no client has, for nobody is there to be asked:
//! "denied", from then on.
//!
//! Chrome 160.0.8195.19 (headless, x86-64 Linux) told the same scripts the same.
//! Firefox 162, headless, says "default" where nobody has said anything, and Safari
//! has no mode without a window. All three call the callback before the promise.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const ask_js =
    \\query = async name => (await navigator.permissions.query({ name, userVisibleOnly: true })).state;
    \\ask = async () => {
    \\  const log = [Notification.permission];
    \\  const asked = Notification.requestPermission(answer => { log.push('callback ' + answer + ' ' + Notification.permission) });
    \\  log.push(asked instanceof Promise ? 'asked' : typeof asked, Notification.permission);
    \\  log.push('promise ' + await asked, Notification.permission, await query('notifications'), await query('push'));
    \\  return log.join();
    \\};
;

const nobody_asked = "default,asked,default,callback denied denied,promise denied,denied,denied,denied";
const denied = "denied,asked,denied,callback denied denied,promise denied,denied,denied,denied";
const granted = "granted,asked,granted,callback granted granted,promise granted,granted,granted,granted";

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>" ++ ask_js ++ "</script>", "" },
    .{ "/worker.js", "postMessage([typeof Notification, typeof Notification.requestPermission].join())", "" },
};

/// A page in a context of its own, and the client's word on notifications there.
const Asked = struct {
    browser: Tab,
    page: Tab,
    context: []const u8,

    fn open(fx: *events.Fixture) !Asked {
        const browser: Tab = .browser(fx);
        const context = cdp.stringAt(try browser.ok("Target.createBrowserContext", .{}), "browserContextId").?;
        return .{ .browser = browser, .page = try browser.opened("/page", context), .context = context };
    }

    fn setTo(self: Asked, setting: []const u8, origin: ?[]const u8) !void {
        _ = try self.browser.ok("Browser.setPermission", .{ .permission = .{ .name = "notifications" }, .setting = setting, .origin = origin, .browserContextId = self.context });
    }

    fn cleared(self: Asked) !void {
        _ = try self.browser.ok("Browser.resetPermissions", .{ .browserContextId = self.context });
    }

    /// The page has a frame with `attributes`, whose script runs `ask`.
    fn asksInFrame(self: Asked, attributes: []const u8, want: []const u8) !void {
        const script = try self.page.format(
            \\new Promise(there => {{
            \\  addEventListener('message', e => there(e.data), {{ once: true }});
            \\  document.body.innerHTML = '<iframe {s}></iframe>';
            \\}})
        , .{attributes});
        try self.page.expect(want, script);
    }
};

test "a page that asks for the notification permission is answered, by its promise and by its callback" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    // Nobody has said anything, and nobody is there to be asked.
    try it.page.expect(nobody_asked, "ask()");
    // The origin has its answer now, in each of its pages.
    try it.page.expect(denied, "ask()");
    const second = try it.browser.opened("/page", it.context);
    try second.expect(denied, "ask()");
    // A client's word goes before it.
    try it.setTo("granted", fx.origin);
    try it.page.expect(granted, "ask()");
    try it.setTo("denied", fx.origin);
    try it.page.expect(denied, "ask()");
    // One that says that the page is to be asked: it is, and has no answer.
    try it.setTo("prompt", fx.origin);
    try it.page.expect("default,asked,default,callback default default,promise default,default,prompt,prompt", "ask()");
    // When a client takes all of its words back the origin's answer still stands.
    try it.cleared();
    try it.page.expect(denied, "ask()");
    _ = try it.browser.ok("Browser.grantPermissions", .{ .permissions = &[_][]const u8{"notifications"}, .browserContextId = it.context });
    try it.page.expect(granted, "ask()");
    _ = try it.browser.ok("Browser.grantPermissions", .{ .permissions = &[_][]const u8{"geolocation"}, .browserContextId = it.context });
    try it.page.expect(denied, "ask()");
}

test "the answer comes later: after the script and its microtasks, the callback before the promise, one request after another" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    try it.page.expect("asked,microtask,callback 1,promise 1,callback 2,promise 2",
        \\new Promise(there => {
        \\  const log = [];
        \\  const first = Notification.requestPermission(() => log.push('callback 1')).then(() => log.push('promise 1'));
        \\  const second = Notification.requestPermission(() => log.push('callback 2')).then(() => log.push('promise 2'));
        \\  log.push('asked');
        \\  queueMicrotask(() => log.push('microtask'));
        \\  Promise.all([first, second]).then(() => there(log));
        \\})
    );
    // Who has asked what the permission is hears that it is another. (Of a page of
    // whose origin nothing is known yet.)
    const fresh: Asked = try .open(&fx);
    try fresh.page.expect("prompt,denied",
        \\(async () => {
        \\  const status = await navigator.permissions.query({ name: 'notifications' });
        \\  const before = status.state, heard = new Promise(there => { status.onchange = () => there(status.state) });
        \\  await Notification.requestPermission();
        \\  return [before, await heard];
        \\})()
    );
}

test "a callback that throws is reported, and one that is no function refuses the request" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    try it.page.expect("denied,from the callback",
        \\new Promise(async there => {
        \\  const reported = new Promise(heard => addEventListener('error', e => { e.preventDefault(); heard(e.error.message) }, { once: true }));
        \\  const answer = await Notification.requestPermission(() => { throw new Error('from the callback') });
        \\  there([answer, await reported]);
        \\})
    );
    try it.page.expect("TypeError,TypeError,denied,denied,0",
        \\Promise.all([5, {}, undefined].map(what => Notification.requestPermission(what)).concat(Notification.requestPermission()).map(asked => asked.catch(e => e.name))).then(all => all.concat(Notification.requestPermission.length))
    );
}

test "a page that is no secure context is denied, whatever a client says, and a worker cannot ask" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    try it.page.expect("function,undefined", "new Promise(there => { new Worker('/worker.js').onmessage = e => there(e.data) })");
    const plain = try it.browser.opened("/page", it.context);
    try plain.go(try plain.format("http://insecure.test:{d}/page", .{fx.site.listener.port()}));
    try plain.expect("false", "isSecureContext");
    // Its query has a type that needs one too.
    const asked =
        \\(async () => { const log = [Notification.permission]; log.push(await Notification.requestPermission(answer => log.push(answer)), Notification.permission); return log })()
    ;
    try plain.expect("denied,denied,denied,denied", asked);
    try it.setTo("granted", null);
    try plain.expect("denied,denied,denied,denied", asked);
    try it.page.expect(granted, "ask()");
}

test "a frame of the page's own origin is as the page, and one of another origin is denied unless the page's is granted" {
    var fx: events.Fixture = .{};
    const frame = "<!doctype html><script>" ++ ask_js ++ "ask().then(said => parent.postMessage(said, '*'))</script>";
    try fx.start(.{}, &(pages ++ [_]events.Page{.{ "/frame", frame, "" }}));
    defer fx.stop();
    const it: Asked = try .open(&fx);
    const own = try it.page.format("src={s}/frame", .{fx.origin});
    const other_origin = try it.page.format("http://localhost:{d}", .{fx.site.listener.port()});
    const other = try it.page.format("src={s}/frame", .{other_origin});
    try it.asksInFrame(other, denied);
    // One that is sandboxed is of no page's origin.
    try it.asksInFrame(try it.page.format("sandbox=allow-scripts {s}", .{own}), denied);
    // Its request is not the page's.
    try it.asksInFrame(own, nobody_asked);
    try it.page.expect(denied, "ask()");
    // Whose origin is granted: the frame's own is nothing to it, the page's is.
    const second: Asked = try .open(&fx);
    try second.setTo("granted", other_origin);
    try second.asksInFrame(other, denied);
    try second.setTo("granted", fx.origin);
    try second.asksInFrame(other, granted);
    try second.asksInFrame(own, granted);
}

test "a page of a file may ask as well: it is denied, and nothing is kept, for its origin is no other page's" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "page.html", .data = "<!doctype html><script>" ++ ask_js ++ "</script>" });
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const path = buffer[0..try tmp.dir.realPathFile(testing.io, "page.html", &buffer)];
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    try it.page.go(try it.page.format("file://{s}", .{path}));
    for (0..2) |_| try it.page.expect("default,asked,default,callback denied default,promise denied,default,prompt,prompt", "ask()");
    // A frame that has the page's origin from it is as the page.
    try it.page.expect("default", "document.body.appendChild(document.createElement('iframe')).contentWindow.Notification.permission");
}

test "the window of a frame that has gone still has its answer, and calls nobody" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const it: Asked = try .open(&fx);
    try it.page.expect("denied,denied,0",
        \\(async () => {
        \\  const frame = document.body.appendChild(document.createElement('iframe'));
        \\  const N = frame.contentWindow.Notification;
        \\  let called = 0;
        \\  const before = N.requestPermission(() => called++);
        \\  frame.remove();
        \\  return [await before, await N.requestPermission(() => called++), called];
        \\})()
    );
}
