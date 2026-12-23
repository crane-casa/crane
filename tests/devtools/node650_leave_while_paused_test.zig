//! A CDP client that goes away while the page is paused inside a command of its own (GitHub #890).
//!
//! `debugger;` in what Runtime.evaluate runs, or a breakpoint it meets, pauses the page inside the dispatch of that command, and
//! the page's thread goes on taking session messages there. A client that closes its connection then is detached inside the
//! pause, by design; its session went at once, and the command returned into a session that was freed memory. Chrome's page goes
//! on: DevToolsSession::Detach stops V8's session and lets go of it, and V8 keeps it until its dispatch is over
//! (V8Inspector::connectShared).
//!
//! What this file pins: the page goes on to the end of what the command ran and answers whoever is left; the client that left
//! hears nothing more; one who still debugs the page keeps it paused, and resumes it.
const std = @import("std");
const give_up = @import("give_up");
const testing = std.testing;
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// What `source` comes to in the page, as JSON: through the browser, with no session.
fn ask(h: *Harness, source: []const u8) ![]u8 {
    const answer = try h.host.evaluate(testing.allocator, h.tab, source, .{}, give_up.hostCall(give_up.default_ms));
    return answer.json;
}

fn expect(h: *Harness, source: []const u8, want: []const u8) !void {
    const got = try ask(h, source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

/// Session `index` runs `expression`, which pauses the page, and hears of the pause.
fn pauseIn(h: *Harness, index: usize, expression: []const u8) !i64 {
    const from = h.seen.items.len;
    const params = try std.fmt.allocPrint(h.arena(), "{{\"expression\":\"{s}\"}}", .{expression});
    const command = try h.sendOn(index, "Runtime.evaluate", params);
    _ = try h.waitEvent("Debugger.paused", from);
    return command;
}

fn answered(h: *Harness, command: i64) bool {
    h.drain();
    for (h.seen.items) |parsed| if (parsed.value.object.get("id")) |id| if (id == .integer and id.integer == command) return true;
    return false;
}

test "#890: a client that leaves while its own command is paused: the page goes on, and the client hears no more" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    // Again and again: a client that comes back finds the page as any other.
    for ([_][]const u8{ "one", "two", "three" }) |round| {
        if (h.sessions[0] == null) {
            h.links[0].?.release();
            h.links[0] = null;
            try h.attach(0);
        }
        _ = try h.call("Debugger.enable", "{}");
        const command = try pauseIn(&h, 0, try std.fmt.allocPrint(h.arena(), "globalThis.at = '{s} begins'; debugger; globalThis.at = '{s} ends'; at", .{ round, round }));
        h.detach(0);
        try expect(&h, "at", try std.fmt.allocPrint(h.arena(), "\"{s} ends\"", .{round}));
        try testing.expect(!answered(&h, command));
    }
}

test "#890: a client that leaves two pauses deep, and one that leaves at a step" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    _ = try h.call("Debugger.enable", "{}");
    // A command inside the pause, on the paused frame.
    const from = h.seen.items.len;
    _ = try pauseIn(&h, 0, "globalThis.outer = 0; (() => { const local = 7; debugger; globalThis.outer = local; })()");
    const paused = h.seen.items[try h.waitEvent("Debugger.paused", from)].value.object.get("params").?.object;
    const frame = paused.get("callFrames").?.array.items[0].object.get("callFrameId").?.string;
    const inner = try h.call("Debugger.evaluateOnCallFrame", try std.fmt.allocPrint(h.arena(), "{{\"callFrameId\":\"{s}\",\"expression\":\"globalThis.inner = local; local\",\"returnByValue\":true}}", .{frame}));
    try testing.expectEqual(@as(i64, 7), inner.object.get("result").?.object.get("value").?.integer);
    const again = h.seen.items.len;
    _ = try h.sendOn(0, "Debugger.stepOver", "{}");
    _ = try h.waitEvent("Debugger.paused", again);
    h.detach(0);
    try expect(&h, "[outer, inner]", "[7,7]");
}

test "#890: a page another client debugs stays paused when the one whose command it is leaves, and goes on when that one says" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    try h.attach(1);
    _ = try h.callOn(1, "Debugger.enable", "{}");
    _ = try h.call("Debugger.enable", "{}");
    _ = try pauseIn(&h, 0, "globalThis.at = 'before'; debugger; globalThis.at = 'after'; at");
    h.detach(0);
    // Paused still: the one that stays reads the page through its session, inside the pause.
    const seen = try h.callOn(1, "Runtime.evaluate", "{\"expression\":\"at\",\"returnByValue\":true}");
    try testing.expectEqualStrings("before", seen.object.get("result").?.object.get("value").?.string);
    _ = try h.callOn(1, "Debugger.resume", "{}");
    try expect(&h, "at", "\"after\"");
    const after = try h.callOn(1, "Runtime.evaluate", "{\"expression\":\"at + '!'\",\"returnByValue\":true}");
    try testing.expectEqualStrings("after!", after.object.get("result").?.object.get("value").?.string);
}
