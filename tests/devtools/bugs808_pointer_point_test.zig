//! Where a mouse event was, for a page that reads it (GitHub #525): a DevTools client sends the pointer to a point of the page's
//! viewport, and each event says that point as its target has it - from its document's viewport, from the page's origin, from the
//! padding edge of its target, from the layer it is in, on the screen, and how far the pointer moved.
//!
//! The page and the numbers are Chrome 159's, headless, over the same commands. One of them is not Chrome's: a move into or out of
//! a frame says how far it was (Pointer Lock 2, movementX: the difference of screenX), where Chrome starts at 0 in each frame.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Harness = @import("cdpd1_harness.zig").Harness;

/// No double quotes: the harness puts the URL into its JSON as it is.
const page = "data:text/html,<!doctype html><style>body{margin:0;width:3000px;height:3000px;position:relative}" ++
    "%23box{position:absolute;left:150px;top:260px;width:200px;height:100px;border:5px solid;padding:10px}" ++
    "%23inner{position:absolute;left:20px;top:30px;width:50px;height:20px;border:1px solid}" ++
    "%23flat{position:absolute;left:150px;top:500px} p{margin:0;padding:3px;border:2px solid;width:100px;height:40px}" ++
    "%23f{position:absolute;left:400px;top:300px;width:300px;height:200px;border:2px solid;padding:3px}</style>" ++
    "<div id=box><div id=inner></div></div><div id=flat><p id=p></p></div><iframe id=f srcdoc='<!doctype html><style>" ++
    "body{margin:0;width:1000px;height:1000px;position:relative}" ++
    "%23c{position:absolute;left:60px;top:70px;width:100px;height:50px;border:4px solid;padding:6px}</style><div id=c></div>'></iframe>" ++
    "<script>const types = ['pointerover','pointermove','pointerdown','pointerup','pointerout','mouseover','mousemove','mousedown'," ++
    "'mouseup','mouseout','click','dblclick','auxclick','contextmenu','wheel'], log = [];" ++
    "function say(e) { return ['client', e.clientX, e.clientY, 'page', e.pageX, e.pageY, 'offset', e.offsetX, e.offsetY, " ++
    "'layer', e.layerX, e.layerY, 'moved', e.movementX, e.movementY].join(' ') }" ++
    "function right(e) { return e.x === e.clientX %26%26 e.y === e.clientY }" ++
    "function watch(w, place) { for (const t of types) w.addEventListener(t, e => log.push(e.type + ' ' + (e.target.id || e.target.localName) + ': ' + say(e)" ++
    " + (right(e) ? '' : ' x and y differ') + (e.screenX === place(e)[0] %26%26 e.screenY === place(e)[1] ? '' : ' screen ' + e.screenX + ' ' + e.screenY)), true) }" ++
    "watch(window, e => [screenX + e.clientX, screenY + outerHeight - innerHeight + e.clientY]);" ++
    "onload = () => { const w = f.contentWindow; watch(w, e => [screenX + e.clientX + f.getBoundingClientRect().x + 5, " ++
    "screenY + outerHeight - innerHeight + e.clientY + f.getBoundingClientRect().y + 5]); scrollTo(100, 200); w.scrollTo(30, 40) }</script>";

const Page = struct {
    h: *Harness,

    fn mouse(self: Page, comptime format: []const u8, args: anytype) !void {
        _ = try self.h.call("Input.dispatchMouseEvent", try std.fmt.allocPrint(self.h.arena(), "{{" ++ format ++ "}}", args));
    }
    fn move(self: Page, x: f64, y: f64) !void {
        try self.mouse("\"type\":\"mouseMoved\",\"x\":{d},\"y\":{d}", .{ x, y });
    }
    fn press(self: Page, x: f64, y: f64, count: u32) !void {
        try self.mouse("\"type\":\"mousePressed\",\"x\":{d},\"y\":{d},\"button\":\"left\",\"clickCount\":{d}", .{ x, y, count });
    }
    fn release(self: Page, x: f64, y: f64, count: u32) !void {
        try self.mouse("\"type\":\"mouseReleased\",\"x\":{d},\"y\":{d},\"button\":\"left\",\"clickCount\":{d}", .{ x, y, count });
    }

    /// The events since the last call, or what `source` answers.
    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const got = try self.h.host.evaluate(self.h.allocator, self.h.tab, source, .{}, give_up.hostCall(give_up.default_ms));
        defer got.deinit(self.h.allocator);
        const parsed = try std.json.parseFromSlice(struct { value: []const u8 }, self.h.arena(), got.json, .{ .ignore_unknown_fields = true });
        try testing.expectEqualStrings(expected, parsed.value.value);
    }
    fn expectEvents(self: Page, expected: []const u8) !void {
        try self.expect("log.splice(0).join('\\n')", expected);
    }
};

test "a mouse event sent to a point says where it was: in the viewport, on the page, in its target and its layer, on the screen, and how far the pointer moved" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try h.load(page);
    const p: Page = .{ .h = &h };
    try p.expect("[scrollX, scrollY, f.contentWindow.scrollX, f.contentWindow.scrollY].join()", "100,200,30,40");

    try p.move(70, 80);
    try p.expectEvents(
        \\pointerover box: client 70 80 page 170 280 offset 15 15 layer 20 20 moved 0 0
        \\mouseover box: client 70 80 page 170 280 offset 15 15 layer 20 20 moved 0 0
        \\pointermove box: client 70 80 page 170 280 offset 15 15 layer 20 20 moved 0 0
        \\mousemove box: client 70 80 page 170 280 offset 15 15 layer 20 20 moved 0 0
    );
    // The old target's events are at the new point too.
    try p.move(90, 110);
    try p.expectEvents(
        \\pointerout box: client 90 110 page 190 310 offset 35 45 layer 40 50 moved 0 0
        \\mouseout box: client 90 110 page 190 310 offset 35 45 layer 40 50 moved 0 0
        \\pointerover inner: client 90 110 page 190 310 offset 14 14 layer 15 15 moved 0 0
        \\mouseover inner: client 90 110 page 190 310 offset 14 14 layer 15 15 moved 0 0
        \\pointermove inner: client 90 110 page 190 310 offset 14 14 layer 15 15 moved 20 30
        \\mousemove inner: client 90 110 page 190 310 offset 14 14 layer 15 15 moved 20 30
    );
    // A press where the pointer is not yet: it is over that element then, and no move is told of.
    try p.press(200, 120, 1);
    try p.release(200, 120, 1);
    try p.press(201, 121, 2);
    try p.release(201, 121, 2);
    try p.expectEvents(
        \\pointerout inner: client 200 120 page 300 320 offset 124 24 layer 125 25 moved 0 0
        \\mouseout inner: client 200 120 page 300 320 offset 124 24 layer 125 25 moved 0 0
        \\pointerover box: client 200 120 page 300 320 offset 145 55 layer 150 60 moved 0 0
        \\mouseover box: client 200 120 page 300 320 offset 145 55 layer 150 60 moved 0 0
        \\pointerdown box: client 200 120 page 300 320 offset 145 55 layer 150 60 moved 0 0
        \\mousedown box: client 200 120 page 300 320 offset 145 55 layer 150 60 moved 0 0
        \\pointerup box: client 200 120 page 300 320 offset 145 55 layer 150 60 moved 0 0
        \\mouseup box: client 200 120 page 300 320 offset 145 55 layer 150 60 moved 0 0
        \\click box: client 200 120 page 300 320 offset 145 55 layer 150 60 moved 0 0
        \\pointerdown box: client 201 121 page 301 321 offset 146 56 layer 151 61 moved 0 0
        \\mousedown box: client 201 121 page 301 321 offset 146 56 layer 151 61 moved 0 0
        \\pointerup box: client 201 121 page 301 321 offset 146 56 layer 151 61 moved 0 0
        \\mouseup box: client 201 121 page 301 321 offset 146 56 layer 151 61 moved 0 0
        \\click box: client 201 121 page 301 321 offset 146 56 layer 151 61 moved 0 0
        \\dblclick box: client 201 121 page 301 321 offset 146 56 layer 151 61 moved 0 0
    );
    // An element in no layer of its own: the layer is its positioned ancestor's. The move goes on from the press.
    try p.move(70, 330);
    try p.expect("log.pop()", "mousemove p: client 70 330 page 170 530 offset 18 28 layer 20 30 moved -131 209");
    try p.mouse("\"type\":\"mouseWheel\",\"x\":71,\"y\":331,\"deltaX\":0,\"deltaY\":0", .{});
    try p.expect("log.pop()", "wheel p: client 71 331 page 171 531 offset 19 29 layer 21 31 moved 0 0");
    try p.expect("log.splice(0).length + ''", "5");
}

test "a mouse event in a scrolled frame of a scrolled page has its place in the frame, and the one that leaves the frame has too" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try h.load(page);
    const p: Page = .{ .h = &h };
    try p.move(350, 150);
    try p.expect("log.splice(0).filter(l => !/ f:/.test(l)).join('\\n')",
        \\pointerover c: client 45 45 page 75 85 offset 11 11 layer 15 15 moved 0 0
        \\mouseover c: client 45 45 page 75 85 offset 11 11 layer 15 15 moved 0 0
        \\pointermove c: client 45 45 page 75 85 offset 11 11 layer 15 15 moved 0 0
        \\mousemove c: client 45 45 page 75 85 offset 11 11 layer 15 15 moved 0 0
    );
    try p.press(352, 155, 1);
    try p.release(352, 155, 1);
    try p.expect("log.splice(0).pop()", "click c: client 47 50 page 77 90 offset 13 16 layer 17 20 moved 0 0");
    try p.move(70, 80);
    try p.expect("log.splice(0).filter(l => !/ f:/.test(l)).join('\\n')",
        \\pointerout c: client -235 -25 page -205 15 offset -269 -59 layer -265 -55 moved 0 0
        \\mouseout c: client -235 -25 page -205 15 offset -269 -59 layer -265 -55 moved 0 0
        \\pointerover box: client 70 80 page 170 280 offset 15 15 layer 20 20 moved 0 0
        \\mouseover box: client 70 80 page 170 280 offset 15 15 layer 20 20 moved 0 0
        \\pointermove box: client 70 80 page 170 280 offset 15 15 layer 20 20 moved -282 -75
        \\mousemove box: client 70 80 page 170 280 offset 15 15 layer 20 20 moved -282 -75
    );
}

test "an event that script made has its page coordinates from its view's scroll position, and its offset from the target it is dispatched at" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try h.load(page);
    const p: Page = .{ .h = &h };
    try p.expect(
        \\(() => { const lines = [], line = (name, e) => lines.push(name + ': ' + say(e));
        \\for (const view of [null, window]) {
        \\  const make = () => new MouseEvent('made', { clientX: 90, clientY: 110, movementX: 3, view });
        \\  const event = make(); line('new', event);
        \\  box.addEventListener('made', e => line('at the box', e), { once: true }); box.dispatchEvent(event);
        \\  inner.addEventListener('made', e => line('again, in it', e), { once: true }); inner.dispatchEvent(event);
        \\  document.createElement('div').dispatchEvent(event); line('at no box', event);
        \\  line('pointer', new PointerEvent('made', { clientX: 90, clientY: 110, view }));
        \\  line('wheel', new WheelEvent('made', { clientX: 90, clientY: 110, view }));
        \\  line('drag', new DragEvent('made', { clientX: 90, clientY: 110, view }));
        \\  const old = document.createEvent('MouseEvent'); old.initMouseEvent('made', true, true, view, 0, 1, 2, 90, 110, false, false, false, false, 0, null); line('init', old);
        \\} return lines.join('\n') })()
    ,
        \\new: client 90 110 page 90 110 offset 90 110 layer 90 110 moved 3 0
        \\at the box: client 90 110 page 90 110 offset 35 45 layer 40 50 moved 3 0
        \\again, in it: client 90 110 page 90 110 offset 14 14 layer 15 15 moved 3 0
        \\at no box: client 90 110 page 90 110 offset 90 110 layer 90 110 moved 3 0
        \\pointer: client 90 110 page 90 110 offset 90 110 layer 90 110 moved 0 0
        \\wheel: client 90 110 page 90 110 offset 90 110 layer 90 110 moved 0 0
        \\drag: client 90 110 page 90 110 offset 90 110 layer 90 110 moved 0 0
        \\init: client 90 110 page 90 110 offset 90 110 layer 90 110 moved 0 0
        \\new: client 90 110 page 190 310 offset 190 310 layer 190 310 moved 3 0
        \\at the box: client 90 110 page 190 310 offset 35 45 layer 40 50 moved 3 0
        \\again, in it: client 90 110 page 190 310 offset 14 14 layer 15 15 moved 3 0
        \\at no box: client 90 110 page 190 310 offset 190 310 layer 190 310 moved 3 0
        \\pointer: client 90 110 page 190 310 offset 190 310 layer 190 310 moved 0 0
        \\wheel: client 90 110 page 190 310 offset 190 310 layer 190 310 moved 0 0
        \\drag: client 90 110 page 190 310 offset 190 310 layer 190 310 moved 0 0
        \\init: client 90 110 page 190 310 offset 190 310 layer 190 310 moved 0 0
    );
}
