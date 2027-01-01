//! What a PointerEvent says besides where it is: the movements that it stands for (Pointer Events 4, 9.1) and its angles (3.1.5), of an event of the user's and of one that a script makes
//! (GitHub #2465).
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");
const http = @import("module1_http_server.zig");

const user_input = html.user_input;

fn expectSays(page: helpers.Page, want: []const u8, source: []const u8) !void {
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(want, said);
}

fn movements() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=a></div>'; globalThis.seen = {};
        \\for (const type of ['pointerover', 'pointermove', 'pointerdown', 'pointerup', 'click']) a.addEventListener(type, (e) => { seen[type] ??= e; });
    );
    const context = page.browser.current_context orelse return error.NoPage;
    const a = (try interfaces.Document.call_getElementById(context.document_instance.?, runtime.DOMString.initInterned("a"))) orelse return error.NoElement;
    var mouse: user_input.Pointer = .{};
    defer user_input.pointerGone(&mouse);
    user_input.pointerMove(&mouse, a, .{});
    user_input.pointerDown(&mouse, 0, .{});
    user_input.pointerUp(&mouse, 0, .{});
    try expectSays(page, "pointerover 0 0, pointermove 1 0, pointerdown 0 0, pointerup 0 0, click 0 0", "Object.keys(seen).map((t) => `${t} ${seen[t].getCoalescedEvents().length} ${seen[t].getPredictedEvents().length}`).join(', ')");
    try page.run("globalThis.move = seen.pointermove; globalThis.one = move.getCoalescedEvents()[0];");
    try expectSays(page, "true", "'' + (one !== move && one === move.getCoalescedEvents()[0] && one instanceof PointerEvent)");
    try expectSays(page, "pointermove true false false true true true true 0", "[one.type, one.isTrusted, one.bubbles, one.cancelable, one.target === a, one.timeStamp === move.timeStamp, one.pointerId === move.pointerId, one.pointerType === move.pointerType, one.getCoalescedEvents().length].join(' ')");
    // Sent again by a script it is the script's, and its list is the user's still.
    try page.run("a.dispatchEvent(move);");
    try expectSays(page, "false true", "[move.isTrusted, move.getCoalescedEvents()[0].isTrusted].join(' ')");
}

test "a movement of the user's has one coalesced event at least, and nothing else has any (GitHub #2465)" {
    try helpers.onFreshThread(movements);
}

fn passed() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.x = new PointerEvent('x'); globalThis.y = new PointerEvent('y'); globalThis.e = new PointerEvent('pointermove', { coalescedEvents: [x, y], predictedEvents: [y] });");
    try expectSays(page, "true 2 true", "const c = e.getCoalescedEvents(), p = e.getPredictedEvents(); [c[0] === x && c[1] === y, c.length, p.length === 1 && p[0] === y].join(' ')");
    try expectSays(page, "0 0", "[new PointerEvent('pointermove').getCoalescedEvents().length, x.getPredictedEvents().length].join(' ')");
    try expectSays(page, "TypeError", "try { new PointerEvent('x', { coalescedEvents: [new Event('x')] }); 'taken' } catch (error) { error.name }");
}

test "a script's event has the lists that it was made with (GitHub #2465)" {
    try helpers.onFreshThread(passed);
}

fn angles() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.of = (init) => { const e = new PointerEvent('x', init); return [e.tiltX, e.tiltY, e.altitudeAngle.toFixed(3), e.azimuthAngle.toFixed(3)].join(' '); };");
    try expectSays(page, "0 45 0.785 1.571, -45 0 0.785 3.142, 0 0 1.571 0.000", "[of({ tiltY: 45 }), of({ tiltX: -45, tiltY: 0 }), of({})].join(', ')");
    try expectSays(page, "0 -45 0.785 4.712, 45 0 0.785 0.000", "[of({ altitudeAngle: Math.PI / 4, azimuthAngle: 3 * Math.PI / 2 }), of({ altitudeAngle: Math.PI / 4 })].join(', ')");
    // Something of both: each as it was said.
    try expectSays(page, "45 0 1.571 0.785", "of({ tiltX: 45, azimuthAngle: Math.PI / 4 })");
}

test "the angles of a pen are made from its tilt, and its tilt from them (GitHub #2465)" {
    try helpers.onFreshThread(angles);
}

/// Of the page at `url`, a mouse that moves onto `a`, goes down, and a second button of it that goes down and up; then one move whose first listener takes the pointer.
fn expectRaw(server: *const http.Server, url: []const u8, want: []const u8, then: []const u8) !void {
    var buffer: [64]u8 = undefined;
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&buffer), .no_proxy = "" } } });
    defer browser.deinit();
    try browser.navigate(url, .window);
    try loop_settle.settle(browser);
    const context = browser.current_context orelse return error.NoPage;
    try context.runScript(
        \\document.body.innerHTML = '<div id=a></div><div id=b></div>'; globalThis.log = [];
        \\for (const type of ['pointerrawupdate', 'pointermove', 'pointerdown', 'pointerup']) document.body.addEventListener(type, (e) => log.push(`${type.slice(7)}@${e.target.id} ${e.cancelable} ${e.getCoalescedEvents?.().length ?? 'none'}`));
    );
    const a = (try interfaces.Document.call_getElementById(context.document_instance.?, runtime.DOMString.initInterned("a"))) orelse return error.NoElement;
    var mouse: user_input.Pointer = .{};
    defer user_input.pointerGone(&mouse);
    user_input.pointerMove(&mouse, a, .{});
    user_input.pointerDown(&mouse, 0, .{});
    user_input.pointerDown(&mouse, 1, .{});
    user_input.pointerUp(&mouse, 1, .{});
    const said = try context.evaluateScriptToString("log.splice(0).join(', ')", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(want, said);
    try context.runScript("a.addEventListener('pointerrawupdate', (e) => b.setPointerCapture(e.pointerId), { once: true });");
    user_input.pointerMove(&mouse, a, .{});
    const captured = try context.evaluateScriptToString("log.splice(0).join(', ')", testing.allocator);
    defer testing.allocator.free(captured);
    try testing.expectEqualStrings(then, captured);
}

test "pointerrawupdate comes before the pointermove of the same change, in a secure context alone (GitHub #1170)" {
    const server = try http.Server.start(testing.allocator, &.{.{ .path = "/page.html", .body = "<!doctype html><body>", .content_type = "text/html" }});
    defer server.stop();
    const moved = "rawupdate@a false 1, move@a true 1";
    try expectRaw(server, "http://localhost/page.html", moved ++ ", down@a true 0, " ++ moved ++ ", " ++ moved, "rawupdate@a false 1, move@b true 1");
    // (Nor is there getCoalescedEvents().)
    const plain = "move@a true none";
    try expectRaw(server, "http://own.test/page.html", plain ++ ", down@a true none, " ++ plain ++ ", " ++ plain, plain);
}

fn fractions() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("globalThis.at = { screenX: 1.5, screenY: 2.5, clientX: -3.5, clientY: 4.25 }; globalThis.of = (e) => [e.screenX, e.screenY, e.clientX, e.clientY, e.x, e.pageY].join(' ');");
    try expectSays(page, "1.5 2.5 -3.5 4.25 -3.5 4.25", "of(new PointerEvent('pointermove', at))");
    try expectSays(page, "1 2 -4 4 -4 4; 1 2 -4 4 -4 4", "[of(new PointerEvent('click', at)), of(new MouseEvent('mousemove', at))].join('; ')");
    try expectSays(page, "0 0 0 0 0 0; TypeError", "let said; try { new PointerEvent('x', { clientX: NaN }); } catch (e) { said = e.name; } [of(new PointerEvent('x')), said].join('; ')");
    // The user's.
    try page.run("document.body.innerHTML = '<div id=a></div>'; globalThis.seen = []; for (const t of ['pointermove', 'mousemove', 'pointerdown', 'mousedown', 'click']) a.addEventListener(t, (e) => seen.push(`${t} ${e.clientX} ${e.clientY}`));");
    const context = page.browser.current_context orelse return error.NoPage;
    const a = (try interfaces.Document.call_getElementById(context.document_instance.?, runtime.DOMString.initInterned("a"))) orelse return error.NoElement;
    var mouse: user_input.Pointer = .{ .point = .{ .x = 10.5, .y = 7.75 } };
    defer user_input.pointerGone(&mouse);
    user_input.pointerMove(&mouse, a, .{});
    user_input.pointerDown(&mouse, 0, .{});
    user_input.pointerUp(&mouse, 0, .{});
    try expectSays(page, "pointermove 10.5 7.75, mousemove 10 7, pointerdown 10.5 7.75, mousedown 10 7, click 10 7", "seen.join(', ')");
}

test "a pointer event says where it is with its fraction, a click and a mouse event the pixel (GitHub #2465)" {
    try helpers.onFreshThread(fractions);
}
