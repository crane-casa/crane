//! What a page of the public web may ask of this machine (Local Network Access 3.1.1; GitHub #1168): nothing without a permission. A router,
//! a printer and a developer's database trust whoever reaches them, and any page that Crane opened could: `fetch("http://127.0.0.1:9229/json")`
//! answered it.
//!
//! The pages come through a proxy, so that nobody knows their server's address: they are the public web's. The names below localhost are
//! trustworthy with http (Secure Contexts 3.1). This machine's server is not behind the proxy, and it counts what it hears: of a request that is
//! held back not even a connection (GitHub #2057).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");
const loop_settle = @import("loop_settle.zig");
const give_up = @import("give_up");
const permissions = @import("permissions");
const Browser = @import("browser").Browser;

const cors = "Access-Control-Allow-Origin: *\r\n";
const page = "<!doctype html><script src=/asks.js></script><body>";
const web = [_]http.Route{
    .{ .path = "/page", .content_type = "text/html", .body = page },
    .{ .path = "/asks.js", .content_type = "text/javascript", .body = asks },
    .{ .path = "/shared.js", .content_type = "text/javascript", .body = "onconnect = event => { const port = event.ports[0]; port.onmessage = asked => fetches(asked.data).then(said => port.postMessage(said)); };" ++ fetches },
    .{ .path = "/service.js", .content_type = "text/javascript", .body = "onmessage = asked => asked.waitUntil(fetches(asked.data).then(said => asked.source.postMessage(said)));" ++ fetches },
};
/// What a worker answers for a url: whether it got it, and what it is told of the permission.
const fetches = "const fetches = async url => { const query = navigator.permissions.query({name: 'loopback-network'}); return await fetch(url).then(() => 'yes', () => 'no') + ' ' + (await query).state; };";
const here = [_]http.Route{
    .{ .path = "/data", .body = "a secret", .cache_control = "no-store", .headers = cors },
    .{ .path = "/image", .content_type = "image/svg+xml", .body = "<svg xmlns='http://www.w3.org/2000/svg' width='1' height='1'/>", .cache_control = "no-store" },
    .{ .path = "/script", .content_type = "text/javascript", .body = "ran = true;", .cache_control = "no-store" },
    .{ .path = "/frame", .content_type = "text/html", .body = "<!doctype html><script>parent.postMessage('a frame of this machine', '*')</script>", .cache_control = "no-store" },
    .{ .path = "/socket", .cache_control = "no-store" },
    .{ .path = "/kept", .body = "kept", .cache_control = "max-age=600", .headers = cors },
    .{ .path = "/page", .content_type = "text/html", .body = page, .cache_control = "no-store" },
    .{ .path = "/sw.js", .content_type = "text/javascript", .body = "addEventListener('fetch', event => { if (event.request.mode === 'navigate') " ++
        "event.respondWith(new Response(\"<!doctype html><title>kept</title><script src=/asks.js></script><body>\", {headers: {'Content-Type': 'text/html'}})); });" },
    .{ .path = "/asks.js", .content_type = "text/javascript", .body = asks },
};

/// `all(base)` asks the server `base` in every way that a page has, and says how each went.
const asks =
    \\const run = steps => { globalThis.answer = 'pending'; steps().then(value => { answer = String(value); }, error => { answer = 'failed: ' + error; }); };
    \\const went = promise => promise.then(() => 'yes', error => error && error.name || 'no');
    \\const element = (name, base, path) => new Promise((yes, no) => { const e = document.createElement(name); e.onload = yes; e.onerror = () => no(); e.src = base + path; document.body.append(e); });
    \\const inWorker = base => new Promise((yes, no) => {
    \\  const worker = new Worker(URL.createObjectURL(new Blob(["fetch('" + base + "/data').then(() => postMessage(true), () => postMessage(false)).finally(close)"])));
    \\  worker.onmessage = event => event.data ? yes() : no();
    \\});
    \\const socket = base => new Promise(done => { const s = new WebSocket(base.replace('http', 'ws') + '/socket'); s.onclose = done; });
    \\const xhr = base => new Promise((yes, no) => { const x = new XMLHttpRequest(); x.open('GET', base + '/data'); x.onload = yes; x.onerror = () => no(); x.send(); });
    \\const frame = (base, path) => new Promise(done => { const f = document.createElement('iframe'); f.onload = done; f.src = base + path; document.body.append(f); });
    \\const all = async base => {
    \\  const said = {
    \\    fetch: await went(fetch(base + '/data')), opaque: await went(fetch(base + '/data', {mode: 'no-cors'})), xhr: await went(xhr(base)), worker: await went(inWorker(base)),
    \\    image: await went(element('img', base, '/image')), script: await went(element('script', base, '/script')),
    \\  };
    \\  await socket(base); await frame(base, '/frame');
    \\  return Object.entries(said).map(([kind, how]) => kind + ' ' + how).join(', ');
    \\};
    \\const inFrame = (url, allow, steps) => new Promise(done => {
    \\  const f = document.createElement('iframe'); f.allow = allow; f.src = url;
    \\  f.onload = () => f.contentWindow.postMessage(steps, '*');
    \\  addEventListener('message', event => { if (event.source === f.contentWindow) done(event.data); }, {once: true});
    \\  document.body.append(f);
    \\});
    \\const ofShared = base => new Promise((done, no) => { const w = new SharedWorker('/shared.js'); w.onerror = no; w.port.onmessage = event => done(event.data); w.port.postMessage(base + '/data'); });
    \\const ofService = async base => {
    \\  await navigator.serviceWorker.register('/service.js'); const { active } = await navigator.serviceWorker.ready;
    \\  return new Promise(done => { navigator.serviceWorker.onmessage = event => done(event.data); active.postMessage(base + '/data'); });
    \\};
    \\if (self !== top) addEventListener('message', async event => parent.postMessage(await eval(event.data), '*'));
;
const refused = "fetch TypeError, opaque TypeError, xhr no, worker no, image no, script no";
const answered = "fetch yes, opaque yes, xhr yes, worker yes, image yes, script yes";

const Web = struct {
    proxy: *http.Server,
    machine: *http.Server,
    browser: *Browser,
    proxy_url: [64]u8 = undefined,
    base: []const u8 = "",
    base_buffer: [64]u8 = undefined,
    /// The web's: those of every test, and one that sends whoever comes to this machine's server.
    routes: [web.len + 1]http.Route = undefined,
    moved_buffer: [96]u8 = undefined,

    /// A Browser with the page `url` of the web, where null is the page of this machine's own server.
    fn open(self: *Web, url: ?[]const u8) !void {
        self.machine = try http.Server.start(testing.allocator, &here);
        errdefer self.machine.stop();
        self.base = try self.machine.proxyUrl(&self.base_buffer);
        self.routes = web ++ .{http.Route{ .path = "/moved", .status = "302 Found", .cache_control = "no-store", .headers = try std.fmt.bufPrint(&self.moved_buffer, cors ++ "Location: {s}/data\r\n", .{self.base}) }};
        self.proxy = try http.Server.start(testing.allocator, &self.routes);
        errdefer self.proxy.stop();
        const proxy = try self.proxy.proxyUrl(&self.proxy_url);
        self.browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .https = proxy, .no_proxy = "127.0.0.1" } } });
        errdefer self.browser.deinit();
        const own = try std.fmt.allocPrint(testing.allocator, "{s}/page", .{self.base});
        defer testing.allocator.free(own);
        try self.browser.navigate(url orelse own, .window);
        try loop_settle.settle(self.browser);
    }

    fn close(self: *Web) void {
        self.browser.deinit();
        self.machine.stop();
        self.proxy.stop();
    }

    fn say(self: *Web, name: []const u8, state: permissions.PermissionState) !void {
        return self.sayOf("http://shop.localhost", name, state);
    }

    fn sayOf(self: *Web, origin: []const u8, name: []const u8, state: permissions.PermissionState) !void {
        const store = try self.browser.getRealm().?.browser_scope.?.of(permissions.BrowserStore);
        const named = permissions.PermissionName.fromString(name) orelse return error.NoSuchPermission;
        const changed = try store.set(origin, .simple(named), state);
        changed.release();
    }

    /// What `steps`, the body of an async function of the page with this machine's server as `base`, answers.
    fn expect(self: *Web, steps: []const u8, want: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const source = try std.fmt.allocPrint(testing.allocator, "run(async () => {{ const base = '{s}'; {s} }})", .{ self.base, steps });
        defer testing.allocator.free(source);
        try context.runScript(source);
        // Not until the loop is idle: a service worker may post for as long as it lives.
        try self.until("answer !== 'pending'");
        const answer = try context.evaluateScriptToString("answer", testing.allocator);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings(want, answer);
    }

    fn until(self: *Web, source: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(source)) {
            const text = try self.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
            defer testing.allocator.free(text);
            if (std.mem.eql(u8, text, "true")) return;
            _ = try self.browser.runEventLoopBlocking(5);
        }
        return error.TimedOut;
    }

    /// How often each path of this machine's server was asked for since the last time.
    fn expectHeard(self: *Web, want: []const u8) !void {
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        for (here, 0..) |route, i| {
            const count = self.machine.counts[i].swap(0, .acq_rel);
            if (count != 0) try text.print(testing.allocator, "{s}{s} {d}", .{ if (text.items.len == 0) "" else ", ", route.path, count });
        }
        try testing.expectEqualStrings(want, text.items);
    }

    /// Nothing has come to this machine's server since it is there, not even a connection.
    fn expectUntouched(self: *Web) !void {
        try self.expectHeard("");
        try testing.expectEqual(@as(u32, 0), self.machine.connections.load(.acquire));
    }
};

const every_kind = "/data 4, /image 1, /script 1, /frame 1, /socket 1";

fn withoutPermission() !void {
    var it: Web = undefined;
    try it.open("http://shop.localhost/page");
    defer it.close();
    try it.expect("return all(base);", refused);
    // An address that sends the request on to this machine, and a connection that is asked for before there is a request.
    try it.expect("return went(fetch('/moved'));", "TypeError");
    try it.expect("const l = document.createElement('link'); l.rel = 'preconnect'; l.href = base; document.head.append(l); return went(fetch(base + '/data'));", "TypeError");
    try it.expectUntouched();
    try it.expect("return (await navigator.permissions.query({name: 'loopback-network'})).state + ' ' + (await navigator.permissions.query({name: 'local-network'})).state;", "prompt prompt");
}

test "a page of the public web gets nothing of this machine without a permission, and this machine hears nothing (GitHub #1168)" {
    try helpers.onFreshThread(withoutPermission);
}

fn withPermission() !void {
    var it: Web = undefined;
    try it.open("http://shop.localhost/page");
    defer it.close();
    // The other one of the two is of the network around this machine.
    try it.say("local-network", .granted);
    try it.expect("return all(base);", refused);
    try it.expectUntouched();
    try it.say("loopback-network", .granted);
    try it.expect("return all(base);", answered);
    try it.expect("return went(fetch('/moved'));", "yes");
    try it.expectHeard("/data 5, /image 1, /script 1, /frame 1, /socket 1");
    // What the page says of the address has to be so (2.5).
    try it.expect("return [await went(fetch(base + '/data', {targetAddressSpace: 'loopback'})), await went(fetch(base + '/data', {targetAddressSpace: 'local'})), new Request(base, {targetAddressSpace: 'local'}).targetAddressSpace].join(', ');", "yes, TypeError, local");
    try it.expectHeard("/data 1");
    // An answer that is kept is as far away as when it came.
    try it.expect("return (await fetch(base + '/kept')).text();", "kept");
    try it.expectHeard("/kept 1");
    try it.say("loopback-network", .denied);
    try it.expect("return went(fetch(base + '/kept'));", "TypeError");
    try it.expectHeard("");
}

test "with the permission for this machine the page reaches it, where it says that the address is" {
    try helpers.onFreshThread(withPermission);
}

fn ofFrames() !void {
    var it: Web = undefined;
    try it.open("http://shop.localhost/page");
    defer it.close();
    try it.say("loopback-network", .granted);
    // The permission is the page's, and its permissions policy says who shares it: its own origin, and whom it allows.
    const steps = "return inFrame('{s}', \"{s}\", \"went(fetch('\" + base + \"/data'))\");";
    try it.expect(std.fmt.comptimePrint(steps, .{ "http://shop.localhost/page", "" }), "yes");
    try it.expect(std.fmt.comptimePrint(steps, .{ "http://ads.localhost/page", "" }), "TypeError");
    try it.expect(std.fmt.comptimePrint(steps, .{ "http://ads.localhost/page", "loopback-network" }), "yes");
    try it.expect(std.fmt.comptimePrint(steps, .{ "http://ads.localhost/page", "local-network-access" }), "yes");
    try it.expect(std.fmt.comptimePrint(steps, .{ "http://shop.localhost/page", "loopback-network 'none'" }), "TypeError");
    try it.expectHeard("/data 3");
}

test "a frame of another site has the page's permission only where the page allows it" {
    try helpers.onFreshThread(ofFrames);
}

fn ofItsWorkers() !void {
    var it: Web = undefined;
    try it.open("http://shop.localhost/page");
    defer it.close();
    const both = "return await ofShared(base) + ', ' + await ofService(base);";
    try it.expect(both, "no prompt, no prompt");
    try it.expectUntouched();
    try it.say("loopback-network", .granted);
    try it.expect(both, "yes granted, yes granted");
    try it.expectHeard("/data 2");
    // The site of a frame has it as a site of its own, and not in here.
    try it.sayOf("http://ads.localhost", "loopback-network", .granted);
    try it.expect("return inFrame('http://ads.localhost/page', 'loopback-network', \"ofShared('\" + base + \"')\");", "no prompt");
    try it.expectHeard("");
}

test "a shared and a service worker have the permission of their site" {
    try helpers.onFreshThread(ofItsWorkers);
}

fn notOfThePublicWeb() !void {
    var it: Web = undefined;
    // A page of this machine, and one that no server sent.
    try it.open(null);
    defer it.close();
    try it.expect("return all(base);", answered);
    try it.expectHeard(every_kind ++ ", /page 1, /asks.js 1");
    try it.browser.navigate("about:blank", .window);
    try it.browser.current_context.?.runScript(asks);
    try it.expect("return all(base);", answered);
    try it.expectHeard(every_kind);
}

test "a page of this machine, and a document that no server sent, is not held back" {
    try helpers.onFreshThread(notOfThePublicWeb);
}

fn whatThePageMakes() !void {
    var it: Web = undefined;
    try it.open("http://shop.localhost/page");
    defer it.close();
    try it.expect("const made = window.open('about:blank'); const said = await went(made.fetch(base + '/data')); made.close(); return said;", "TypeError");
    try it.expect("const f = document.createElement('iframe'); document.body.append(f); return went(f.contentWindow.fetch(base + '/data'));", "TypeError");
    try it.expect("const f = document.createElement('iframe'); f.srcdoc = '<p>'; await new Promise(yes => { f.onload = yes; document.body.append(f); }); return went(f.contentWindow.fetch(base + '/data'));", "TypeError");
    try it.expectUntouched();
    // Where a tab goes is where it is sent, as in every browser.
    const source = try std.fmt.allocPrint(testing.allocator, "location.href = '{s}/page';", .{it.base});
    defer testing.allocator.free(source);
    try it.browser.current_context.?.runScript(source);
    try loop_settle.settle(it.browser);
    try it.expectHeard("/page 1, /asks.js 1");
}

test "the documents that a page makes are held back as it is, and where the tab goes is not" {
    try helpers.onFreshThread(whatThePageMakes);
}

fn ofItsServiceWorker() !void {
    var it: Web = undefined;
    try it.open(null);
    defer it.close();
    try it.expect("await navigator.serviceWorker.register('/sw.js'); return !!(await navigator.serviceWorker.ready).active;", "true");
    var buffer: [64]u8 = undefined;
    const own = try std.fmt.bufPrint(&buffer, "{s}/page", .{it.base});
    try it.browser.navigateInPlace(own);
    try it.until("document.title === 'kept' && document.readyState === 'complete'");
    // The other server of this machine is the one that plays the proxy.
    var other_buffer: [64]u8 = undefined;
    it.base = try it.proxy.proxyUrl(&other_buffer);
    try it.expect("return went(fetch(base + '/page', {mode: 'no-cors'}));", "yes");
}

test "a page that its service worker answers is as local as the worker, whatever server the answer never came from" {
    try helpers.onFreshThread(ofItsServiceWorker);
}
