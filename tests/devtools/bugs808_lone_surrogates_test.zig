//! A message with a lone surrogate's escape is a message like another (GitHub #729): Chrome 159 takes it, gives the DOM that code unit,
//! and V8 too; and what it answers has the escape again.
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");

test "a lone surrogate in a command reaches the DOM and the script as it is" {
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const fx = try replay.Fixture.start(allocator);
    defer fx.stop();
    const rec = &fx.rec;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    _ = try rec.result(try rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", ""));
    const attached = try rec.awaitEvent("Target.attachedToTarget", "", 0, &.{.{ .path = "params.targetInfo.type", .equals = "page" }});
    const session = try replay.dupeAt(allocator, rec.at(attached), "params.sessionId");
    defer allocator.free(session);
    inline for (.{ "Runtime.enable", "DOM.enable" }) |method| _ = try rec.result(try rec.send(method, "{}", session));
    _ = try rec.result(try rec.send("Runtime.evaluate", "{\"expression\":\"document.body.id = 'b'\"}", session));
    // One that waits for a promise, which is answered when that settles.
    try expectValue(rec, session, "{\"expression\":\"Promise.resolve('\\udc00a'.charCodeAt(0) + ' ' + '\\udc00a'.length)\",\"awaitPromise\":true}", "56320 2");
    const document = try rec.result(try rec.send("DOM.getDocument", "{}", session));
    const root = (cdp.at(document, "root.nodeId") orelse return error.NoNode).integer;
    const body = try rec.result(try rec.send("DOM.querySelector", try std.fmt.allocPrint(arena, "{{\"nodeId\":{d},\"selector\":\"#b\"}}", .{root}), session));
    const node = (cdp.at(body, "nodeId") orelse return error.NoNode).integer;
    _ = try rec.result(try rec.send("DOM.setAttributeValue", try std.fmt.allocPrint(arena, "{{\"nodeId\":{d},\"name\":\"title\",\"value\":\"a\\udc00\\ud83d\\ude00\\ud800b\\ufffd\"}}", .{node}), session));
    const attributes = try rec.result(try rec.send("DOM.getAttributes", try std.fmt.allocPrint(arena, "{{\"nodeId\":{d}}}", .{node}), session));
    try testing.expectEqualStrings("a\xED\xB0\x80\u{1F600}\xED\xA0\x80b\u{FFFD}", (cdp.at(attributes, "attributes") orelse return error.NoValue).array.items[3].string);
    try expectValue(rec, session, "{\"expression\":\"[...b.title].map(c => c.codePointAt(0).toString(16)).join()\"}", "61,dc00,1f600,d800,62,fffd");
}

fn expectValue(rec: *replay.Recorder, session: []const u8, params: []const u8, expected: []const u8) !void {
    const got = try rec.result(try rec.send("Runtime.evaluate", params, session));
    try testing.expectEqualStrings(expected, (cdp.at(got, "result.value") orelse return error.NoValue).string);
}
