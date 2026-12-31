//! `--disable-features=ThirdPartyStoragePartitioning` (GitHub #2373), which Playwright passes to each browser that it starts: a frame of another site has the storage that its site has in a tab of its own. What a
//! saved state holds for the site of a log-in in a frame is there for it then. Without the switch the frame has a storage of its own under each site that shows it.
//!
//! Chrome 160.0.8195.19: localStorage alike, with the switch and without. Firefox and Safari have no such switch.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const js = "Content-Type: text/javascript\r\n";
const from_worker = "new Promise((done) => { globalThis.w = new SharedWorker('/shared.js'); w.port.onmessage = ({ data }) => done(data); })";
const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>const other = 'http://other.localhost:' + location.port;" ++
        "const show = () => new Promise((done) => { const frame = document.createElement('iframe'); frame.onload = done; frame.src = other + '/frame'; document.body.append(frame); });" ++
        "const ask = (what) => new Promise((done) => { onmessage = ({ data }) => done(data); frames[0].postMessage(what, '*'); });</script><body>", "" },
    // Its site's own tab.
    .{ "/keep", "<!doctype html><title>keep</title><script>const heard = new Promise((done) => addEventListener('storage', (e) => done(e.key + '=' + e.newValue)));" ++
        "const keep = async () => { localStorage.a = 'kept'; await caches.open('cache'); document.cookie = 'apart=1; Secure; SameSite=None; Partitioned';" ++
        "await new Promise((done) => { indexedDB.open('db').onsuccess = done; }); await navigator.serviceWorker.register('/sw.js'); await navigator.serviceWorker.ready;" ++
        "globalThis.c = new BroadcastChannel('c'); c.onmessage = ({ data }) => { if (data === 'who') c.postMessage('the tab'); };" ++
        "return JSON.stringify([await " ++ from_worker ++ ", document.cookie]); };</script>", "" },
    .{ "/frame", "<!doctype html><title>frame</title><script>" ++
        "const look = async (asks) => [localStorage.a ?? 'none', (await indexedDB.databases()).map(({ name }) => name).join(), (await caches.keys()).join(), (await navigator.serviceWorker.getRegistrations()).length, await " ++ from_worker ++ ", document.cookie," ++
        "asks && await new Promise((done) => { const c = new BroadcastChannel('c'); c.onmessage = ({ data }) => done(data); c.postMessage('who'); })];" ++
        "onmessage = async ({ data }) => { if (data === 'write') { localStorage.b = 'frame'; return parent.postMessage('done', '*'); } parent.postMessage(JSON.stringify(await look(data === 'all')), '*'); };</script>", "" },
    .{ "/shared.js", "let n = 0; onconnect = ({ ports: [port] }) => port.postMessage(++n);", js },
    .{ "/sw.js", "", js },
};

/// The tab of the other site and the page that has a frame of it, both open.
fn both(fx: *events.Fixture) !struct { Tab, Tab } {
    const own = try Tab.first(fx).opened("about:blank", null);
    try own.go(try own.format("http://other.localhost:{d}/keep", .{fx.site.listener.port()}));
    try own.expect("[1,\"apart=1\"]", "keep()");
    const page = try Tab.first(fx).opened("/page", null);
    try page.expect("shown", "show().then(() => 'shown')");
    return .{ own, page };
}

test "without storage partitioning a frame has its site's own storage, but not the cookies that asked to be apart" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes, .shares = true };
        try fx.start(.{ .third_party_storage_partitioning = false }, &pages);
        defer fx.stop();
        const own, const page = try both(&fx);
        try page.expect("[\"kept\",\"db\",\"cache\",1,2,\"\",\"the tab\"]", "ask('all')");
        // And what it writes is its site's: the tab hears of it.
        try page.expect("done", "ask('write')");
        try own.expect("b=frame", "heard");
    }
}

test "with it, the default, the frame has a storage of its own" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes, .shares = true };
        try fx.start(.{}, &pages);
        defer fx.stop();
        _, const page = try both(&fx);
        try page.expect("[\"none\",\"\",\"\",0,1,\"\",false]", "ask('stored')");
    }
}
