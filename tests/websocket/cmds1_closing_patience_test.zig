//! A closing handshake that the server does not answer ends (GitHub #1893): the page, or the worker, hears `close` with 1006, not clean and without
//! an error, and the connection's files are the system's again. How long the client waits is `NetworkContext.keeping.closing_ns`, which the pages'
//! tests set to their own; what counts as waiting is asked of the connection by hand (websocket_test.zig).
//!
//! Chrome 160 ends it after 60 seconds, Firefox 162 after 20 with an `error` before the `close`, Safari 27.3 after 5.

const std = @import("std");
const give_up = @import("give_up");
const Browser = @import("browser").Browser;
const engine = @import("engine");
const NetworkContext = @import("fetch").network.NetworkContext;
const Server = @import("pv1_socket_server.zig").Server;

fn run(browser: *Browser, source: []const u8) !void {
    const held = try browser.evaluateScript(source);
    held.release();
}

fn waitFor(browser: *Browser, source: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        const held = try browser.evaluateScript(source);
        const yes = engine.toBoolean(browser.getRealm().?, held.borrow());
        held.release();
        if (yes) return;
        _ = try browser.runEventLoopBlocking(10);
    }
    return error.NeverHappened;
}

/// `socket` is a socket whose script, in the page, has it open and closed; the server says nothing to that. What `heard` has then.
fn closes(source: []const u8) !void {
    var server: Server = undefined;
    try server.startThat(false);
    defer server.stop();
    const browser = try Browser.init(std.testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    // hasfield: a tree from before the repair has no such limit, and this test fails there.
    if (@hasField(@FieldType(NetworkContext, "keeping"), "closing_ns")) @field((try browser.scope.of(NetworkContext)).keeping, "closing_ns") = std.time.ns_per_ms;
    const url = "http://127.0.0.1/page.html";
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    try browser.current_context.?.loadHTML("<!doctype html><body></body>", .{ .base_url = url });
    var address: [128]u8 = undefined;
    const allocator = std.testing.allocator;
    const script = try std.mem.replaceOwned(u8, allocator, source, "ADDRESS", try server.url(&address));
    defer allocator.free(script);
    try run(browser, script);
    try waitFor(browser, "heard === 'close 1006 false 3'");
    // The server's end of it is over too.
    const waiting: give_up.Deadline = .default();
    while (!server.ended.load(.acquire)) {
        if (!waiting.on("the connection's end")) return error.NeverHappened;
        std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    try std.testing.expectEqual(3000, server.close_code.load(.acquire));
    try std.testing.expectEqual(null, server.failure);
}

const socket =
    \\const socket = new WebSocket('ADDRESS');
    \\let told = '';
    \\socket.onopen = () => socket.close(3000);
    \\socket.onerror = () => told += 'error ';
    \\socket.onclose = e => say(told + ['close', e.code, e.wasClean, socket.readyState].join(' '));
;

test "a page's socket is closed though the server never answers" {
    try closes("globalThis.heard = ''; globalThis.say = text => heard = text;" ++ socket);
}

test "a worker's socket is closed though the server never answers" {
    try closes("globalThis.heard = ''; const w = new Worker(URL.createObjectURL(new Blob([`const say = postMessage.bind(self);" ++ socket ++ "`]))); w.onmessage = e => heard = e.data;");
}
