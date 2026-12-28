//! The getter of `imageData.data` is JavaScript of the binding's own (engines/v8 kept_answers.zig; GitHub #2015), and no client hears of it: not as a script of the
//! page, not in its coverage, nor in a profile, none steps into it or stops in it, and its function stands nowhere. Chrome, Firefox and Safari have no script of
//! their own to tell of there. It is the same for a page in the browser's process and for one in its own (GitHub #691), whose inspector says it there.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const give_up = @import("give_up");
const page_ways = @import("page_ways.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script src=/lib.js></script>", "" },
    .{ "/lib.js", "function sum() {\n  const image = new ImageData(50, 50); let s = 0;\n  for (let round = 0; round < 40; round++) for (let j = 0; j < image.data.length; j++) s += image.data[j];\n  return s;\n}\nfunction once(image) {\n  debugger;\n  return image.data;\n}\nfunction wrong() {\n  return Object.create(ImageData.prototype).data;\n}\nsum();", "" },
};

/// How many scripts `list` names whose address is not the page's own, of those that stand under `key`.
fn strangers(list: []const std.json.Value, comptime key: []const u8) !usize {
    var n: usize = 0;
    for (list) |entry| {
        const url = cdp.stringAt(entry, key).?;
        // (What a client evaluates has no address either, and is told of by its own evaluation; none of these did.)
        if (!std.mem.endsWith(u8, url, "/lib.js")) n += 1;
    }
    return n;
}

test "no client hears of the script that reads an ImageData's array" {
    for (page_ways.ways) |way| try noScriptIsTold(way);
}

fn noScriptIsTold(way: page_ways.Way) !void {
    errdefer std.debug.print("with its pages in {t}\n", .{way});
    var fx: events.Fixture = .{ .own_processes = way == .processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");

    // The page has run it by now: a debugger that opens is told of each script there is, and of the page's alone.
    const from = fx.rec.log.items.len;
    _ = try tab.ok("Runtime.enable", .{});
    _ = try tab.ok("Debugger.enable", .{});
    _ = try tab.hears("Debugger.scriptParsed", from, &.{});
    // Coverage, over a page that loads with it on and with the debugger open.
    _ = try tab.ok("Profiler.enable", .{});
    _ = try tab.ok("Profiler.startPreciseCoverage", .{ .callCount = true, .detailed = true });
    try tab.go("/page");
    const answer = try tab.ok("Runtime.evaluate", .{ .expression = "sum()\n//# sourceURL=/lib.js", .returnByValue = true });
    try testing.expectEqual(0, cdp.at(answer, "result.value").?.integer);
    var scripts: usize = 0;
    for (fx.rec.log.items[from..], from..) |_, i| {
        const told = fx.rec.at(i);
        if (!std.mem.eql(u8, cdp.stringAt(told, "method") orelse continue, "Debugger.scriptParsed")) continue;
        scripts += 1;
        errdefer std.debug.print("{s} of {d} letters\n", .{ cdp.stringAt(told, "params.url").?, cdp.at(told, "params.length").?.integer });
        try testing.expect(std.mem.endsWith(u8, cdp.stringAt(told, "params.url").?, "/lib.js"));
    }
    try testing.expect(scripts >= 3);
    const covered = try tab.ok("Profiler.takePreciseCoverage", .{});
    try testing.expectEqual(0, try strangers(cdp.at(covered, "result").?.array.items, "url"));

    // A step into the read of `data` stays in the page's function, or leaves it for its caller.
    var paused = fx.rec.log.items.len;
    const asked = try tab.begin("once(new ImageData(1, 1)).length");
    for (0..4) |step| {
        const stands = fx.rec.at(try tab.hears("Debugger.paused", paused, &.{}));
        const frame = cdp.at(stands, "params.callFrames").?.array.items[0];
        errdefer std.debug.print("step {d}: {f}\n", .{ step, std.json.fmt(frame, .{}) });
        const name = cdp.stringAt(frame, "functionName").?;
        try testing.expectEqualStrings(if (step < 2) "once" else name, name);
        try testing.expect(std.mem.indexOf(u8, name, "data") == null);
        paused = fx.rec.log.items.len;
        if (name.len == 0) break;
        _ = try tab.ok("Debugger.stepInto", .{});
    }
    // (It has stepped out of `once`, into what called it, and goes on.)
    _ = try tab.ok("Debugger.resume", .{});
    _ = try fx.rec.awaitResponse(asked);

    // An error of the getter stops the debugger where the page asked, and says no other place.
    _ = try tab.ok("Debugger.setPauseOnExceptions", .{ .state = "all" });
    paused = fx.rec.log.items.len;
    const wrong = try tab.begin("wrong()");
    const stopped = fx.rec.at(try tab.hears("Debugger.paused", paused, &.{}));
    for (cdp.at(stopped, "params.callFrames").?.array.items, 0..) |frame, i| try testing.expectEqualStrings(if (i == 0) "wrong" else "", cdp.stringAt(frame, "functionName").?);
    _ = try tab.ok("Debugger.resume", .{});
    const threw = cdp.at(fx.rec.at(try fx.rec.awaitResponse(wrong)), "result.exceptionDetails").?;
    const stack = cdp.at(threw, "stackTrace.callFrames").?.array.items;
    try testing.expectEqualStrings(cdp.stringAt(stack[0], "scriptId").?, cdp.stringAt(threw, "scriptId").?);
    try testing.expectEqual(10, cdp.at(threw, "lineNumber").?.integer);
    for (stack, 0..) |frame, i| try testing.expectEqualStrings(if (i == 0) "wrong" else "", cdp.stringAt(frame, "functionName").?);
    _ = try tab.ok("Debugger.disable", .{});
}

test "a profile and a function's location name no script of the binding's" {
    for (page_ways.ways) |way| try noScriptIsNamed(way);
}

fn noScriptIsNamed(way: page_ways.Way) !void {
    errdefer std.debug.print("with its pages in {t}\n", .{way});
    var fx: events.Fixture = .{ .own_processes = way == .processes };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/page");

    const getter = try tab.ok("Runtime.evaluate", .{ .expression = "Object.getOwnPropertyDescriptor(ImageData.prototype, 'data').get" });
    try testing.expectEqualStrings("function get data() { [native code] }", cdp.stringAt(getter, "result.description").?);
    const has = try tab.ok("Runtime.getProperties", .{ .objectId = cdp.stringAt(getter, "result.objectId").?, .ownProperties = true });
    const internal = cdp.at(has, "internalProperties").?.array.items;
    try testing.expect(internal.len > 0);
    for (internal) |property| try testing.expect(!std.mem.eql(u8, cdp.stringAt(property, "name").?, "[[FunctionLocation]]"));

    // A profile is of samples: one that met the getter is waited for.
    _ = try tab.ok("Profiler.enable", .{});
    _ = try tab.ok("Profiler.setSamplingInterval", .{ .interval = 50 });
    const waiting: give_up.Deadline = .default();
    var met: usize = 0;
    while (met == 0 and waiting.on("a sample in the getter")) {
        _ = try tab.ok("Profiler.start", .{});
        _ = try tab.ok("Runtime.evaluate", .{ .expression = "for (let i = 0; i < 20; i++) sum()" });
        const profile = try tab.ok("Profiler.stop", .{});
        for (cdp.at(profile, "profile.nodes").?.array.items) |node| {
            const frame = cdp.at(node, "callFrame").?;
            errdefer std.debug.print("{f}\n", .{std.json.fmt(frame, .{})});
            const url = cdp.stringAt(frame, "url").?;
            try testing.expect(url.len == 0 or std.mem.endsWith(u8, url, "/lib.js"));
            if (!std.mem.eql(u8, cdp.stringAt(frame, "functionName").?, "get data")) continue;
            met += 1;
            try testing.expectEqualStrings("0", cdp.stringAt(frame, "scriptId").?);
            try testing.expectEqual(-1, cdp.at(frame, "lineNumber").?.integer);
            try testing.expectEqual(-1, cdp.at(frame, "columnNumber").?.integer);
        }
    }
    try testing.expect(met > 0);
}
