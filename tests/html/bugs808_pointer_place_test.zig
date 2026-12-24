//! What a pointer that the embedder puts on an element is over, and where its events are (GitHub #525): the in-view centre of the
//! element, as WebDriver and the MCP tools ask for it, on for a frame to what its page has at that point.
//! tests/devtools/bugs808_pointer_point_test.zig has the points of a page's viewport.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Weak = user_input.Weak;

fn byId(page: helpers.Page, id: []const u8) !*runtime.Instance {
    const context = page.browser.current_context orelse return error.NoPage;
    const document = context.document_instance orelse return error.NoDocument;
    return (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse error.NoElement;
}

fn expectLog(page: helpers.Page, expected: []const u8) !void {
    const got = try page.evaluate("log.splice(0).join('\\n')");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

/// The box is 20 px down and 50 px right in the viewport, once scrolled.
const markup =
    \\document.body.style.margin = 0;
    \\document.body.innerHTML = `<style>#a{margin:120px 0 0 50px;width:101px;height:40px;border:3px solid}</style><div id=a></div><div style="height:9000px"></div>`;
    \\scrollTo(0, 100);
    \\globalThis.log = [];
    \\const say = o => [o.clientX, o.clientY, o.pageX, o.pageY, o.screenX - screenX, o.screenY - screenY - outerHeight + innerHeight].join(' ');
;

fn touchIsWhereItTouches() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup ++
        \\for (const type of ['touchstart', 'touchmove', 'touchend']) addEventListener(type, e => log.push(type + ' ' + say(e.changedTouches[0])));
        \\for (const type of ['pointerdown', 'pointermove', 'pointerup', 'mousedown', 'click']) addEventListener(type, e => log.push(type + ' ' + say(e) + ' offset ' + e.offsetX + ' ' + e.offsetY + ' moved ' + e.movementX));
    );
    const a = try byId(page, "a");
    var touch: user_input.Pointer = .{ .pointer_id = 2, .pointer_type = .touch };
    touch.touch_hit = Weak.of(a);
    // The centre of 107 by 46 px at 50, 20, less a pixel each way.
    touch.place(.{ .origin = Weak.of(a), .x = -1, .y = -1 });
    touch.touch_change = .pressed;
    user_input.touchFrame(&.{&touch}, .{});
    try expectLog(page,
        \\pointerdown 102 42 102 142 102 42 offset 49 19 moved 0
        \\touchstart 102 42 102 142 102 42
    );
    touch.place(.{ .origin = Weak.of(a), .x = 9, .y = 4 });
    touch.touch_change = .moved;
    user_input.touchFrame(&.{&touch}, .{});
    touch.touch_change = .released;
    user_input.touchFrame(&.{&touch}, .{});
    // It may be a tap still, and is one: no touchmove tells of so small a move (GitHub #1028).
    try expectLog(page,
        \\pointermove 112 47 112 147 112 47 offset 59 24 moved 10
        \\pointerup 112 47 112 147 112 47 offset 59 24 moved 0
        \\touchend 112 47 112 147 112 47
        \\mousedown 112 47 112 147 112 47 offset 59 24 moved 0
        \\click 112 47 112 147 112 47 offset 59 24 moved 0
    );
    // One that goes further, sideways, where this page has nowhere to go.
    touch.touch_change = .pressed;
    user_input.touchFrame(&.{&touch}, .{});
    touch.place(.{ .origin = Weak.of(a), .x = 39, .y = 4 });
    touch.touch_change = .moved;
    user_input.touchFrame(&.{&touch}, .{});
    touch.touch_change = .released;
    user_input.touchFrame(&.{&touch}, .{});
    try expectLog(page,
        \\pointerdown 112 47 112 147 112 47 offset 59 24 moved 0
        \\touchstart 112 47 112 147 112 47
        \\pointermove 142 47 142 147 142 47 offset 89 24 moved 30
        \\touchmove 142 47 142 147 142 47
        \\touchend 142 47 142 147 142 47
    );
}

test "a touch is where it touches the element, in its pointer events, its Touch objects and the mouse events of its tap" {
    try helpers.onFreshThread(touchIsWhereItTouches);
}

fn dragIsWhereItIs() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(markup ++
        \\a.draggable = true;
        \\for (const type of ['dragstart', 'dragend']) addEventListener(type, e => log.push(type + ' ' + say(e) + ' offset ' + e.offsetX + ' ' + e.offsetY));
    );
    const a = try byId(page, "a");
    var mouse: user_input.Pointer = .{};
    mouse.place(.{ .origin = Weak.of(a), .x = 0, .y = 0 });
    user_input.pointerMove(&mouse, a, .{});
    user_input.pointerDown(&mouse, 0, .{});
    mouse.place(.{ .origin = Weak.of(a), .x = 12, .y = 5 });
    user_input.pointerMove(&mouse, a, .{});
    user_input.pointerUp(&mouse, 0, .{});
    // A drag starts where the button went down, and not where the pointer is once the
    // drag is one (GitHub #1026, Chrome 160 and Firefox 162).
    try expectLog(page,
        \\dragstart 103 43 103 143 103 43 offset 50 20
        \\dragend 115 48 115 148 115 48 offset 62 25
    );
}

test "a drag's events are where the pointer is, and its start where the button went down" {
    try helpers.onFreshThread(dragIsWhereItIs);
}

fn frameGivesWhatIsAtItsCentre() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = `<iframe id=f style="width:200px;height:100px;border:0" srcdoc="<!doctype html><body style='margin:0'><a id=whole href='#x' style='position:absolute;inset:0'>x</a><b id=corner style='position:absolute;left:0;top:0;width:20px;height:20px'></b>"></iframe>`;
    );
    try page.settle();
    const frame = try byId(page, "f");
    const names = [_][]const u8{ "whole", "corner" };
    for ([_]user_input.Position{ .{ .origin = Weak.of(frame), .x = 0, .y = 0 }, .{ .origin = Weak.of(frame), .x = -95, .y = -45 } }, names) |at, name| {
        const hit = user_input.hitTest(frame, at.x, at.y);
        const id = try interfaces.Element.get_id(hit);
        try testing.expectEqualStrings(name, id.asSlice());
    }
}

test "a pointer on a frame is over what the frame's page has at that point" {
    try helpers.onFreshThread(frameGivesWhatIsAtItsCentre);
}
