//! Lane bst598 (GitHub #1587): what a client asked of a worker is answered before the worker is gone, however it ends.
//!
//! An agent that is ended for good tells its clients nothing more, where it is a tab's: the renderer of a browser is gone then, and the host answers for it. A
//! worker is ended the same way since #1587, by `terminate()` and at its memory limit, and nobody answers for a worker later. What waits for a busy worker as it
//! is terminated is f3_worker_targets_test.zig's ("F3a 7", "F3a 16b").
//!
//! - Guarded: the command that runs as the worker ends is answered with an error, and one that waits behind it with its result, both before the session detaches.
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");
const give_up = @import("give_up");

const Fixture = fixture.Fixture;

/// How the messages that the client has by now answer `id`: at which place, and with what error, "" for none.
const Answer = struct { at: usize, message: []const u8 };

fn answerTo(messages: []const std.json.Parsed(std.json.Value), id: i64) !Answer {
    for (messages, 0..) |message, at| {
        const got = cdp.at(message.value, "id") orelse continue;
        if (got == .integer and got.integer == id) return .{ .at = at, .message = cdp.stringAt(message.value, "error.message") orelse "" };
    }
    return error.NeverAnswered;
}

/// `Runtime.evaluate` with `params` and `Runtime.enable` go to `session`, and the server has read both: the ids of the two.
///
/// In one write. After the first of two the system keeps the second back until the first has been acknowledged (RFC 1122 4.2.3.4), which may take 40 ms, and a
/// worker that ended meanwhile has no session that could be asked.
fn sendBoth(fx: *Fixture, session: []const u8, params: []const u8) ![2]i64 {
    const client = fx.client.?;
    const ids = [2]i64{ client.next_id, client.next_id + 1 };
    client.next_id += ids.len;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    for (ids, [_][]const u8{ "evaluate", "enable" }, [_][]const u8{ params, "{}" }) |id, method, given| {
        const text = try std.fmt.allocPrint(testing.allocator, "{{\"id\":{d},\"method\":\"Runtime.{s}\",\"params\":{s},\"sessionId\":\"{s}\"}}", .{ id, method, given, session });
        defer testing.allocator.free(text);
        const frame = try cdp.maskedFrame(testing.allocator, 0x81, text);
        defer testing.allocator.free(frame);
        try bytes.appendSlice(testing.allocator, frame);
    }
    try client.sendRaw(bytes.items);
    // It answers what it has read in turn.
    (try fx.call("Browser.getVersion", "{}", "")).deinit();
    return ids;
}

/// A worker runs `expression` for its client while `Runtime.enable` waits behind it; `end`, evaluated in the page once the worker says "in", ends it, or the
/// expression does so by itself.
fn endsWhileAsked(options: Fixture.Options, expression: []const u8, end: ?[]const u8) !void {
    var fx = try Fixture.open(testing.allocator, options);
    defer fx.close();
    testing.allocator.free(try fx.evaluate("window.log = []; window.w = new Worker('/dw.js'); w.onmessage = (e) => log.push(e.data); 0"));
    const attached = try fx.awaitEvent("Target.attachedToTarget", fx.page_session, "worker");
    defer attached.deinit();
    var session_buffer: [64]u8 = undefined;
    const session = fixture.sessionOf(attached.value, &session_buffer);
    try fx.expectLog(1, "started");

    const running, const waiting = try sendBoth(&fx, session, expression);
    if (end) |source| {
        try fx.expectLog(2, "started,in");
        testing.allocator.free(try fx.evaluate(source));
    }

    var messages: std.ArrayList(std.json.Parsed(std.json.Value)) = .empty;
    defer {
        for (messages.items) |message| message.deinit();
        messages.deinit(testing.allocator);
    }
    const deadline: give_up.Deadline = .default();
    const detached = said: while (true) {
        const answer = try fx.call("Browser.getVersion", "{}", "");
        answer.deinit();
        const queued = &fx.client.?.queued;
        while (queued.items.len != 0) {
            const text = queued.orderedRemove(0);
            defer testing.allocator.free(text);
            try messages.append(testing.allocator, try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{ .allocate = .alloc_always }));
        }
        for (messages.items, 0..) |message, at| {
            if (std.mem.eql(u8, cdp.stringAt(message.value, "method") orelse "", "Target.detachedFromTarget")) break :said at;
        } else if (deadline.expired()) return error.NoDetach;
    };
    const first = try answerTo(messages.items, running);
    try testing.expectEqualStrings("Execution was terminated", first.message);
    const second = try answerTo(messages.items, waiting);
    try testing.expectEqualStrings("", second.message);
    try testing.expect(first.at < second.at and second.at < detached);
}

test "bst598 worker clients: a command that runs as its worker is terminated, and one that waits behind it, are answered before the session detaches" {
    try endsWhileAsked(.{ .page_auto_attach = false }, "{\"expression\":\"postMessage('in'); for (;;);\"}", "w.terminate(); 0");
}

test "bst598 worker clients: so are they where the worker ends at its memory limit" {
    try endsWhileAsked(.{ .page_auto_attach = false, .js_memory_limit = 48 * 1024 * 1024 }, "{\"expression\":\"const keep = []; for (;;) keep.push(new Array(8192).fill(0));\"}", null);
}
