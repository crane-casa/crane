//! CDP's DOM.getBoxModel and DOM.getContentQuads read the platform's layout
//! (docs/platform-protocol.md 6.9) through html.layout_reads, as every other
//! geometry consumer does (#511): with the HTML headless renderer an element
//! has its estimated border box; an element with no box (display: none)
//! still gets Chrome's "Could not compute box model." / "Could not compute
//! content quads.".

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");
const platform = @import("platform");

/// A page session on the fixture's tab with Runtime and DOM enabled; its id,
/// OWNED.
fn pageSession(allocator: std.mem.Allocator, rec: *replay.Recorder) ![]u8 {
    _ = try rec.result(try rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", ""));
    const attached = try rec.awaitEvent("Target.attachedToTarget", "", 0, &.{.{ .path = "params.targetInfo.type", .equals = "page" }});
    const session = try replay.dupeAt(allocator, rec.at(attached), "params.sessionId");
    errdefer allocator.free(session);
    _ = try rec.result(try rec.send("Runtime.enable", "{}", session));
    _ = try rec.result(try rec.send("DOM.enable", "{}", session));
    return session;
}

/// The objectId of what `expression` (no double quotes) evaluates to, OWNED.
fn objectOf(allocator: std.mem.Allocator, rec: *replay.Recorder, session: []const u8, expression: []const u8) ![]u8 {
    var buffer: [512]u8 = undefined;
    const id = try rec.send("Runtime.evaluate", try std.fmt.bufPrint(&buffer, "{{\"expression\":\"{s}\"}}", .{expression}), session);
    const r = try rec.result(id);
    return replay.dupeAt(allocator, r, "result.objectId");
}

test "DOM.getBoxModel and DOM.getContentQuads give an element's estimated border box; one with no box has none" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const fx = try replay.Fixture.start(allocator);
    defer fx.stop();
    const rec = &fx.rec;
    const session = try pageSession(allocator, rec);
    defer allocator.free(session);

    const object = try objectOf(allocator, rec, session, "document.body.innerHTML = '<div id=box style=\\\"width:120px;height:30px;margin-left:5px\\\"></div><p id=gone style=\\\"display:none\\\"></p>', document.getElementById('box')");
    defer allocator.free(object);
    var buffer: [256]u8 = undefined;
    const params = try std.fmt.bufPrint(&buffer, "{{\"objectId\":\"{s}\"}}", .{object});

    // The body's 8px margin and the div's own 5px: its border box at
    // (13, 8), 120 x 30.
    const model = try rec.result(try rec.send("DOM.getBoxModel", params, session));
    try testing.expectEqual(@as(i64, 120), (cdp.at(model, "model.width") orelse return error.NoWidth).integer);
    try testing.expectEqual(@as(i64, 30), (cdp.at(model, "model.height") orelse return error.NoHeight).integer);
    const border = (cdp.at(model, "model.border") orelse return error.NoBorder).array.items;
    const expected = [_]f64{ 13, 8, 133, 8, 133, 38, 13, 38 };
    for (expected, border) |want, got| try testing.expectApproxEqAbs(want, switch (got) {
        .integer => |i| @as(f64, @floatFromInt(i)),
        .float => |f| f,
        else => return error.NotANumber,
    }, 0.01);

    const quads = try rec.result(try rec.send("DOM.getContentQuads", params, session));
    try testing.expectEqual(@as(usize, 1), (cdp.at(quads, "quads") orelse return error.NoQuads).array.items.len);

    const gone = try objectOf(allocator, rec, session, "document.getElementById('gone')");
    defer allocator.free(gone);
    const gone_params = try std.fmt.bufPrint(&buffer, "{{\"objectId\":\"{s}\"}}", .{gone});
    try testing.expect((try rec.errorCode(try rec.send("DOM.getBoxModel", gone_params, session))) != null);
}

test "a transformed element's box model and quads are its four corners where they are seen, and its size is its own (GitHub #513)" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    const fx = try replay.Fixture.start(allocator);
    defer fx.stop();
    const rec = &fx.rec;
    const session = try pageSession(allocator, rec);
    defer allocator.free(session);
    // A quarter turn about the corner of the border box, which is 46 by 26 at 103, 53: (x, y) goes to (103 - y, 53 + x).
    const object = try objectOf(allocator, rec, session, "document.body.innerHTML = '<div id=box style=\\\"position:absolute;left:100px;top:50px;width:40px;height:20px;border:1px solid;padding:2px;margin:3px;transform:rotate(90deg);transform-origin:0 0\\\"></div>', document.getElementById('box')");
    defer allocator.free(object);
    var buffer: [256]u8 = undefined;
    const params = try std.fmt.bufPrint(&buffer, "{{\"objectId\":\"{s}\"}}", .{object});
    const model = try rec.result(try rec.send("DOM.getBoxModel", params, session));
    try testing.expectEqual(@as(i64, 46), (cdp.at(model, "model.width") orelse return error.NoWidth).integer);
    try testing.expectEqual(@as(i64, 26), (cdp.at(model, "model.height") orelse return error.NoHeight).integer);
    try expectQuad(cdp.at(model, "model.border"), .{ 103, 53, 103, 99, 77, 99, 77, 53 });
    try expectQuad(cdp.at(model, "model.content"), .{ 100, 56, 100, 96, 80, 96, 80, 56 });
    try expectQuad(cdp.at(model, "model.margin"), .{ 106, 50, 106, 102, 74, 102, 74, 50 });
    const quads = try rec.result(try rec.send("DOM.getContentQuads", params, session));
    const all = (cdp.at(quads, "quads") orelse return error.NoQuads).array.items;
    try testing.expectEqual(@as(usize, 1), all.len);
    try expectQuad(all[0], .{ 103, 53, 103, 99, 77, 99, 77, 53 });
}

fn expectQuad(found: anytype, expected: [8]f64) !void {
    const quad = if (@typeInfo(@TypeOf(found)) == .optional) found orelse return error.NoQuad else found;
    try testing.expectEqual(@as(usize, 8), quad.array.items.len);
    for (expected, quad.array.items) |want, got| try testing.expectApproxEqAbs(want, switch (got) {
        .integer => |i| @as(f64, @floatFromInt(i)),
        .float => |f| f,
        else => return error.NotANumber,
    }, 0.01);
}
