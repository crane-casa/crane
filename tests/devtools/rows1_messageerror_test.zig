//! A message that cannot be read at the other end (HTML 9.3.3; GitHub #2543): a `messageerror` event there, whose `data` is null. What is sent is a
//! file handle, which no other origin reads (File System 2.2), and to another page a module of WebAssembly, which stays in its agent cluster.

const std = @import("std");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{.{
    "/page",
    \\<!doctype html><title>page</title><script>
    \\const root = () => navigator.storage.getDirectory();
    \\const says = `e => e.type + ' ' + e.data`;
    \\const script = text => 'data:text/javascript,' + encodeURIComponent(text);
    \\const frame = text => new Promise(done => { const f = document.createElement('iframe'); f.sandbox = 'allow-scripts'; f.srcdoc = '<script>' + text + '</' + 'script>'; f.onload = () => done(f); document.body.append(f) });
    \\const heard = on => new Promise(done => on.onmessage = e => done(e.data));
    \\</script>
    ,
    "",
}};

test "the data of messageerror is null at a window, a worker, a port and a channel" {
    for (events.forms) |in_own_process| {
        errdefer std.debug.print("a process for each page: {}\n", .{in_own_process});
        var fx: events.Fixture = .{ .own_processes = in_own_process };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const tab: Tab = .first(&fx);
        try tab.go("/page");
        try tab.expect("messageerror null", "(async () => { const f = await frame(`onmessageerror = e => parent.postMessage((${says})(e), '*')`); const said = heard(window); f.contentWindow.postMessage(await root(), '*'); return said })()");
        try tab.expect("messageerror null", "(async () => { const w = new Worker(script(`onmessageerror = e => postMessage((${says})(e))`)); const said = heard(w); w.postMessage(await root()); return said })()");
        try tab.expect("messageerror null", "(async () => { const f = await frame(`onmessage = e => { const p = e.ports[0]; p.onmessageerror = e => p.postMessage((${says})(e)); p.start(); p.postMessage('ready') }`); const c = new MessageChannel(); const ready = heard(c.port1); f.contentWindow.postMessage('x', '*', [c.port2]); await ready; const said = heard(c.port1); c.port1.postMessage(await root()); return said })()");
        try tab.expect("messageerror null", "(async () => { const w = new SharedWorker(script(`onconnect = e => { const p = e.ports[0]; p.onmessageerror = e => p.postMessage((${says})(e)); p.start() }`)); const said = heard(w.port); w.port.postMessage(await root()); return said })()");
        const second = try tab.opened("/page", null);
        try second.expect("ready", "(() => { const b = new BroadcastChannel('b'); globalThis.said = new Promise(done => b.onmessageerror = e => done(e.type + ' ' + e.data)); return 'ready' })()");
        try tab.expect("sent", "(() => { new BroadcastChannel('b').postMessage(new WebAssembly.Module(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]))); return 'sent' })()");
        try second.expect("messageerror null", "said");
    }
}
