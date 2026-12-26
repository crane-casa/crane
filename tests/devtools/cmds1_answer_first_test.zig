//! The client of `Target.attachToTarget` has the answer that names its session before the session says anything by itself, as in Chrome, whose
//! browser process answers and whose renderer speaks later. A worker that has started already says `Inspector.workerScriptLoaded` at once, on
//! its own thread; Puppeteer makes its object for the session when it has the answer, and before its first call on the worker it waits for that
//! event, which had come and gone (GitHub #1569).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const page_with_worker = events.markup("start", "<script>worker = new SharedWorker('/worker.js'); started = new Promise(done => worker.port.onmessage = () => done('started'))</script>");

test "what a new session says by itself comes after the answer that names it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &.{ .{ "/start", page_with_worker, "" }, .{ "/worker.js", "onconnect = e => e.ports[0].postMessage(1)", "" } });
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/start");
    try page.expect("started", "started");
    const browser: Tab = .browser(&fx);
    const worker = for (cdp.at(try browser.ok("Target.getTargets", .{}), "targetInfos").?.array.items) |info| {
        if (std.mem.eql(u8, cdp.stringAt(info, "type").?, "shared_worker")) break try page.format("{s}", .{cdp.stringAt(info, "targetId").?});
    } else return error.NoWorker;
    // Many at once, and again and again: the worker's thread is awake then, and the two race.
    for (0..20) |_| {
        const from = fx.rec.log.items.len;
        var asked: [50]i64 = undefined;
        for (&asked) |*id| id.* = try browser.tell("Target.attachToTarget", .{ .targetId = worker, .flatten = true });
        for (asked) |id| {
            const session = cdp.stringAt(try fx.rec.result(id), "sessionId").?;
            const said = try fx.rec.awaitEvent("Inspector.workerScriptLoaded", session, from, &.{});
            try testing.expect(fx.rec.responseIndex(id).? < said);
            _ = try browser.ok("Target.detachFromTarget", .{ .sessionId = session });
        }
    }
}
