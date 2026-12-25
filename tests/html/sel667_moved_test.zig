//! Boxes that a transform or a scroll position moves, with nothing laid out for it (GitHub #513): where they are, what they hold, what is hit, who hears
//! of it.
//!
//! The rows are in sel667_moved.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const html = @import("html");
const interfaces = @import("interfaces");
const helpers = @import("edges_node_holders_helpers.zig");

fn expectOk(comptime what: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_moved.js"));
    const answer = try page.evaluate("moved." ++ what ++ "()");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn rects() !void {
    try expectOk("rects");
}

fn hits() !void {
    try expectOk("hits");
}

fn drawn() !void {
    try expectOk("drawn");
}

fn sticky() !void {
    try expectOk("sticky");
}

fn images() !void {
    try expectOk("images");
}

test "a transformed box is where its matrix puts it, and so is what is in it" {
    try helpers.onFreshThread(rects);
}

test "a point hits a transformed box where it is drawn, and boxes of a stacking context above those of the flow" {
    try helpers.onFreshThread(hits);
}

test "the matrix from a drawing to the screen has the transforms of the boxes around it" {
    try helpers.onFreshThread(drawn);
}

test "a sticky box stays in what scrolls, as far as its container goes" {
    try helpers.onFreshThread(sticky);
}

test "an image is where it was laid out for its own x and y, whatever moves it where it is seen" {
    try helpers.onFreshThread(images);
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn observed() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.margin = 0;
        \\document.body.innerHTML = '<style>.away { transform: translateY(5000px) }</style><div style="height: 100px"><p id=t style="margin: 0; width: 50px; height: 50px"></p></div><p id=u style="margin: 0; width: 50px; height: 50px; transform: translate(1px)"></p>';
        \\globalThis.log = []; const watch = new IntersectionObserver((all) => { for (const e of all) log.push(`${e.target.id} ${e.isIntersecting} ${e.boundingClientRect.top}`); }); watch.observe(t); watch.observe(u);
    );
    try page.settle();
    try expect(page, "log.splice(0).join()", "t true 0,u true 100");
    const layout = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoPlatform;
    // (Not those of the layouts that check these.)
    const checks = platform.adapter.setLayoutVerification(layout, false);
    defer _ = platform.adapter.setLayoutVerification(layout, checks);
    const laid_out = platform.adapter.layoutBoxLayouts(layout);
    // A class, a style and an animation: no box is laid out, nothing is scrolled.
    try page.run("t.className = 'away';");
    try page.settle();
    try expect(page, "log.splice(0).join()", "t false 5000");
    try page.run("u.style.transform = 'translateX(-200px)';");
    try page.settle();
    try expect(page, "log.splice(0).join()", "u false 100");
    try page.run("globalThis.turning = u.animate([{ transform: 'translateX(-200px)' }, { transform: 'translateX(200px)' }], 1000); turning.pause(); turning.currentTime = 100;");
    try page.settle();
    try expect(page, "log.splice(0).join()", "");
    try page.run("turning.currentTime = 500;");
    try page.settle();
    try expect(page, "log.splice(0).join() + ' ' + u.getBoundingClientRect().left", "u true 100 0");
    try page.run("t.className = '';");
    try page.settle();
    try expect(page, "log.splice(0).join()", "t true 0");
    try testing.expectEqual(laid_out, platform.adapter.layoutBoxLayouts(layout));
}

test "an IntersectionObserver hears of a target that a transform alone moves, and nothing is laid out for it" {
    try helpers.onFreshThread(observed);
}

/// The pointer at `x`, `y` of the page, and what the page and its frame heard of it.
fn pointAt(page: helpers.Page, mouse: *html.user_input.Pointer, x: f64, y: f64, expected: []const u8) !void {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const root = (try interfaces.Document.get_documentElement(document)) orelse return error.NoElement;
    const hit = html.pointer_point.elementAt(document, .{ .x = x, .y = y }) orelse return error.NoElementThere;
    mouse.place(.{ .origin = html.user_input.Weak.of(root), .x = x, .y = y, .from_viewport = true });
    html.user_input.pointerMove(mouse, hit, .{});
    try expect(page, "log.splice(0).join()", expected);
}

fn pointed() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.style.margin = 0;
        \\document.body.innerHTML = '<iframe id=f style="border: 2px solid; padding: 3px; width: 200px; height: 100px; transform: scale(0.5); transform-origin: 0 0"></iframe><p id=r style="position: absolute; margin: 0; left: 300px; top: 0; width: 100px; height: 50px; border: 1px solid; transform: rotate(90deg); transform-origin: 0 0"></p>';
        \\globalThis.log = []; const inner = f.contentDocument;
        \\inner.body.innerHTML = '<style>* { margin: 0 } p { height: 20px }</style><p id=a></p><p id=b style="transform: translateX(20px)"></p>';
        \\for (const d of [document, inner]) d.addEventListener('mousemove', (e) => log.push(`${e.target.id || e.target.localName} ${e.clientX} ${e.clientY} ${e.offsetX} ${e.offsetY}`), true);
    );
    var mouse: html.user_input.Pointer = .{};
    // The frame's page begins 2.5 px in, and is half as large as it knows.
    try pointAt(page, &mouse, 10, 5, "a 15 5 15 5");
    try pointAt(page, &mouse, 30, 15, "b 55 25 35 5");
    try pointAt(page, &mouse, 6, 15, "body 7 25 7 25");
    // Of a box that stands on its side, along its own edges, from the padding edge.
    try pointAt(page, &mouse, 290, 41, "r 290 41 40 9");
    // (50 px and two borders wide there.)
    try expect(page, "document.elementFromPoint(249, 41) === r", "true");
    try expect(page, "document.elementFromPoint(247, 41) === r", "false");
}

test "a pointer in a scaled frame is over what is seen there, and an event says where it is in a turned box" {
    try helpers.onFreshThread(pointed);
}

fn scrolledInto() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // In a box that is half as large as it is, 100 px of its own are 50 of the page's.
    try page.run(
        \\document.body.innerHTML = '<div id=s style="width: 200px; height: 100px; overflow: hidden; transform: scale(0.5); transform-origin: 0 0"><div style="height: 300px"></div><p id=t style="margin: 0; height: 40px"></p><div style="height: 300px"></div></div>';
    );
    try expect(page, "t.scrollIntoView(); s.scrollTop + ' ' + (t.getBoundingClientRect().top - s.getBoundingClientRect().top)", "300 0");
    try expect(page, "s.scrollTop = 0; t.scrollIntoView({ block: 'end' }); s.scrollTop + ' ' + (t.getBoundingClientRect().bottom - s.getBoundingClientRect().bottom)", "240 0");
}

test "what is in a scaled box is scrolled into view by the box's own pixels" {
    try helpers.onFreshThread(scrolledInto);
}
