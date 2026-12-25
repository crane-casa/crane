//! What an agent does with a chart: it asks where a bar or an icon is, and clicks it (GitHub #1096). DOM.getContentQuads and
//! DOM.getBoxModel said that nothing inside an svg element has a box, and a click there reached the svg element. A label is its letters
//! (GitHub #1167).
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");
const platform = @import("platform");

const markup =
    \\<!doctype html><style>body { margin: 0 } svg { display: block; margin: 10px 0 0 20px }</style>
    \\<svg id=chart width=400 height=200 viewBox="0 0 100 50"><g id=bars transform="translate(10 0)"><rect id=low x=0 y=30 width=10 height=20 />
    \\<rect id=high x=20 y=10 width=10 height=40 /></g><a id=link href="#next"><path id=icon d="M60 10h20v20h-20z" fill=none stroke=red stroke-width=8 /></a>
    \\<circle id=under cx=70 cy=20 r=5 /><text id=label x=40 y=45 font-size=5 font-family=Ahem>mid</text></svg><div style="height: 2000px"></div><svg id=far width=50 height=50><rect id=button width=50 height=50 /></svg>
;

/// Each element, the middle of its box on the page once it is scrolled into view, and what a click there reached. The path's middle is the
/// circle's: only its stroke is painted, and the circle is above.
const said = "bars: 120,130 chart; low: 80,170 low; high: 160,130 high; icon: 300,90 under; under: 300,90 under; label: 210,184 label; button: 45,575 button";

fn clicks(rec: *replay.Recorder, allocator: std.mem.Allocator) !void {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    _ = try rec.result(try rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", ""));
    const attached = try rec.awaitEvent("Target.attachedToTarget", "", 0, &.{.{ .path = "params.targetInfo.type", .equals = "page" }});
    const session = try replay.dupeAt(arena, rec.at(attached), "params.sessionId");
    const page: struct {
        rec: *replay.Recorder,
        session: []const u8,
        arena: std.mem.Allocator,

        fn call(self: @This(), method: []const u8, comptime format: []const u8, args: anytype) !std.json.Value {
            return self.rec.result(try self.rec.send(method, try std.fmt.allocPrint(self.arena, format, args), self.session));
        }

        fn run(self: @This(), source: []const u8) !std.json.Value {
            return self.call("Runtime.evaluate", "{{\"expression\":{f}}}", .{std.json.fmt(source, .{})});
        }
    } = .{ .rec = rec, .session = session, .arena = arena };
    for ([_][]const u8{ "Runtime.enable", "DOM.enable", "Page.enable" }) |method| _ = try page.call(method, "{{}}", .{});
    _ = try page.call("Emulation.setDeviceMetricsOverride", "{{\"width\":800,\"height\":600,\"deviceScaleFactor\":1,\"mobile\":false}}", .{});
    _ = try page.run(try std.fmt.allocPrint(arena, "document.open(); document.write({f}); document.close(); globalThis.reached = []; addEventListener('click', e => reached.push(e.target.id)); 1", .{std.json.fmt(markup, .{})}));
    var out: std.Io.Writer.Allocating = .init(arena);
    for ([_][]const u8{ "bars", "low", "high", "icon", "under", "label", "button" }, 0..) |id, i| {
        const object = try arena.dupe(u8, (cdp.at(try page.run(try std.fmt.allocPrint(arena, "document.getElementById('{s}')", .{id})), "result.objectId") orelse return error.NoObject).string);
        _ = try page.call("DOM.scrollIntoViewIfNeeded", "{{\"objectId\":\"{s}\"}}", .{object});
        const quads = (cdp.at(try page.call("DOM.getContentQuads", "{{\"objectId\":\"{s}\"}}", .{object}), "quads") orelse return error.NoQuads).array;
        try testing.expectEqual(@as(usize, 1), quads.items.len);
        var x: f64 = 0;
        var y: f64 = 0;
        for (quads.items[0].array.items, 0..) |number, k| {
            const value = switch (number) {
                .integer => |n| @as(f64, @floatFromInt(n)),
                .float => |n| n,
                else => return error.NotANumber,
            };
            if (k % 2 == 0) x += value / 4 else y += value / 4;
        }
        for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| {
            _ = try page.call("Input.dispatchMouseEvent", "{{\"type\":\"{s}\",\"x\":{d},\"y\":{d},\"button\":\"left\",\"clickCount\":1}}", .{ kind, x, y });
        }
        const reached = (cdp.at(try page.run("reached.splice(0).join()"), "result.value") orelse return error.NoValue).string;
        try out.writer.print("{s}{s}: {d},{d} {s}", .{ if (i == 0) "" else "; ", id, x, y, reached });
    }
    try testing.expectEqualStrings(said, out.written());
}

test "an agent finds and clicks what is in a drawing (GitHub #1096)" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const fx = try replay.Fixture.start(gpa.allocator());
    defer fx.stop();
    try clicks(&fx.rec, gpa.allocator());
}
