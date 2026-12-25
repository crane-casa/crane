//! `userGesture` of Runtime.evaluate and Runtime.callFunctionOn (GitHub #1215), which
//! Playwright and Puppeteer send with every `page.evaluate()`
//! (packages/playwright-core/src/server/chromium/crExecutionContext.ts,
//! packages/puppeteer-core/src/cdp/ExecutionContext.ts): the script runs as if the user
//! had just acted on its page.
//!
//! What the pages say is what Chrome for Testing 160.0.8195.19 said when it was asked the
//! same (wpt-results/lanes/cmds1/evidence/gesture/).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><iframe src=/frame></iframe>", "" },
    .{ "/frame", "<!doctype html>frame", "" },
    .{ "/fields", "<!doctype html><title>fields</title><body><script>for (const host of ['127.0.0.1', 'localhost']) { const f = document.createElement('iframe'); f.src = `http://${host}:${location.port}/field`; document.body.append(f) }</script>", "" },
    .{ "/field", "<!doctype html><input>", "" },
};

/// Whether the page has a user's activation now, and whether it ever had one.
const active = "[navigator.userActivation.isActive, navigator.userActivation.hasBeenActive].join()";

/// What `expression` comes to, evaluated with `gesture` in the execution context `context`.
fn evaluated(tab: Tab, expression: []const u8, gesture: ?bool, context: ?i64) ![]const u8 {
    const answer = try tab.ok("Runtime.evaluate", .{ .expression = expression, .userGesture = gesture, .contextId = context, .awaitPromise = true, .returnByValue = true });
    return cdp.stringAt(answer, "result.value").?;
}

fn expectEvaluated(expected: []const u8, tab: Tab, expression: []const u8, gesture: ?bool, context: ?i64) !void {
    try testing.expectEqualStrings(expected, try evaluated(tab, expression, gesture, context));
}

/// A page that nobody has acted on.
fn fresh(tab: Tab) !void {
    try tab.go("/page");
    try expectEvaluated("false,false", tab, active, null, null);
}

test "a script that a client evaluates as the user's has the user's activation, and so has its page" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try fresh(page);
    try expectEvaluated("false,false", page, active, false, null);
    try expectEvaluated("true,true", page, active, true, null);
    try expectEvaluated("true,true", page, active, null, null);
    // Its frames of the same origin have it too.
    try expectEvaluated("true,true", page, "[frames[0].navigator.userActivation.isActive, frames[0].navigator.userActivation.hasBeenActive].join()", null, null);
    // Through the function that the clients call.
    try fresh(page);
    const window = cdp.stringAt(try page.ok("Runtime.evaluate", .{ .expression = "window" }), "result.objectId").?;
    for ([_]struct { ?bool, []const u8 }{ .{ null, "false,false" }, .{ true, "true,true" } }) |each| {
        const answer = try page.ok("Runtime.callFunctionOn", .{ .functionDeclaration = "function() { return " ++ active ++ " }", .objectId = window, .userGesture = each[0], .returnByValue = true, .awaitPromise = true });
        try testing.expectEqualStrings(each[1], cdp.stringAt(answer, "result.value").?);
    }
    // In a world of the client's, and in a frame.
    try fresh(page);
    const world = cdp.at(try page.ok("Page.createIsolatedWorld", .{ .frameId = page.target, .worldName = "util" }), "executionContextId").?.integer;
    try expectEvaluated("true,true", page, active, true, world);
    try expectEvaluated("true,true", page, active, null, null);
    try fresh(page);
    const tree = try page.ok("Page.getFrameTree", .{});
    const child = cdp.stringAt(cdp.at(tree, "frameTree.childFrames").?.array.items[0], "frame.id").?;
    const inside = cdp.at(try page.ok("Page.createIsolatedWorld", .{ .frameId = child }), "executionContextId").?.integer;
    try expectEvaluated("true,true", page, active, true, inside);
    try expectEvaluated("true,true", page, active, null, null);
    // A script that throws is the user's all the same.
    try fresh(page);
    _ = try page.ok("Runtime.evaluate", .{ .expression = "throw 1", .userGesture = true });
    try expectEvaluated("true,true", page, active, null, null);
}

test "a page that a client evaluates in writes the clipboard, as with a user's press" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    const write = "navigator.clipboard.writeText('copied').then(() => 'written', e => e.name)";
    try fresh(page);
    try expectEvaluated("NotAllowedError", page, write, null, null);
    try expectEvaluated("written", page, write, true, null);
    // What Playwright's grantPermissions(['clipboard-read']) is for.
    _ = try Tab.browser(&fx).ok("Browser.grantPermissions", .{ .origin = fx.origin, .permissions = &[_][]const u8{ "clipboardReadWrite", "clipboardSanitizedWrite" } });
    try expectEvaluated("copied", page, "navigator.clipboard.readText()", true, null);
    _ = try Tab.browser(&fx).ok("Browser.grantPermissions", .{ .origin = fx.origin, .permissions = &[_][]const u8{} });
    try expectEvaluated("NotAllowedError", page, "navigator.clipboard.readText().catch(e => e.name)", true, null);
}

test "a client puts the focus into a frame of another origin, where what it types goes then" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/fields");
    const tree = try page.ok("Page.getFrameTree", .{});
    const field = "document.querySelector('input')";
    // Playwright's fill(), in one frame and then in the other.
    var worlds: [2]i64 = undefined;
    for (cdp.at(tree, "frameTree.childFrames").?.array.items, &worlds, [_][]const u8{ "in", "out" }) |child, *world, text| {
        world.* = cdp.at(try page.ok("Page.createIsolatedWorld", .{ .frameId = cdp.stringAt(child, "frame.id").? }), "executionContextId").?.integer;
        const input = cdp.stringAt(try page.ok("Runtime.evaluate", .{ .expression = field, .contextId = world.* }), "result.objectId").?;
        _ = try page.ok("Runtime.callFunctionOn", .{ .functionDeclaration = "e => e.focus()", .arguments = &[_]struct { objectId: []const u8 }{.{ .objectId = input }}, .executionContextId = world.*, .userGesture = true });
        _ = try page.ok("Input.insertText", .{ .text = text });
    }
    try expectEvaluated("in", page, field ++ ".value", null, worlds[0]);
    try expectEvaluated("out", page, field ++ ".value", null, worlds[1]);
}
