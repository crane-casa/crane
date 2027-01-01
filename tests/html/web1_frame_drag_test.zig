//! While a button is down the mouse is the page's that it went down in: outside of the frame that the page is in, but not over a frame in it
//! (GitHub #2591). The next move after the release enters what is under the mouse.
//! (upstream: uievents/mouse/cancel-mousedown-in-subframe.html)
const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

/// A frame at (100, 100) of 200 by 200 with #i, 50 by 50, in its corner, and under that, 50 px down, a frame with #x; #o beside the frame.
const pages =
    \\const style = '<style>*{margin:0;border:0}iframe{display:block}</style>';
    \\document.body.innerHTML = style + '<div id=o style="position:absolute;left:350px;top:100px;width:100px;height:100px"></div><iframe id=f style="position:absolute;left:100px;top:100px;width:200px;height:200px"></iframe>';
    \\const g = f.contentDocument; g.body.innerHTML = style + '<div id=i style="width:50px;height:50px"></div><iframe id=h style="width:100px;height:100px"></iframe>';
    \\const inner = g.getElementById('h').contentDocument; inner.body.innerHTML = style + '<div id=x style="width:50px;height:50px"></div>';
    \\globalThis.log = [];
    \\const watch = (d, where) => { for (const k of ['mousedown', 'mousemove', 'mouseup', 'click', 'mouseout', 'pointermove', 'pointerup']) d.addEventListener(k, e => log.push(where + k + ' ' + (e.target.id || e.target.localName) + ' ' + e.clientX + ',' + e.clientY), true); };
    \\watch(document, ''); watch(g, 'f:'); watch(inner, 'h:');
    \\globalThis.said = () => log.splice(0).join('; ');
;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},

    fn document(self: *Hand) !*@import("runtime").Instance {
        return (self.page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
    }

    fn to(self: *Hand, x: f64, y: f64) !void {
        const top = try self.document();
        self.mouse.place(.{ .origin = user_input.Weak.of((try interfaces.Document.get_documentElement(top)).?), .x = x, .y = y, .from_viewport = true });
        user_input.pointerMove(&self.mouse, html.pointer_point.elementAt(top, .{ .x = x, .y = y }) orelse return error.NoElementThere, .{});
    }

    fn says(self: *Hand, expected: []const u8) !void {
        const got = try self.page.evaluate("said()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

fn drags() !void {
    var hand: Hand = .{ .page = try helpers.Page.open() };
    defer hand.page.close();
    try hand.page.run(pages);
    // Out of the frame, over what is beside it and over nothing, and up there.
    try hand.to(110, 110);
    user_input.pointerDown(&hand.mouse, 0, .{});
    try hand.says("f:pointermove i 10,10; f:mousemove i 10,10; f:mousedown i 10,10");
    try hand.to(380, 130);
    try hand.says("f:mouseout i 280,30; f:pointermove html 280,30; f:mousemove html 280,30");
    try hand.to(20, 20);
    try hand.says("f:pointermove html -80,-80; f:mousemove html -80,-80");
    user_input.pointerUp(&hand.mouse, 0, .{});
    try hand.says("f:pointerup html -80,-80; f:mouseup html -80,-80; f:click html -80,-80");
    try hand.to(25, 25);
    try hand.says("f:mouseout html -75,-75; mouseout f 25,25; pointermove html 25,25; mousemove html 25,25");
    // From the page over its frame, and over the one in that: these have it (upstream: pointerevents/pointerevent_pointercapture_in_frame.html).
    try hand.to(380, 130);
    user_input.pointerDown(&hand.mouse, 0, .{});
    try hand.page.run("said()");
    try hand.to(110, 110);
    try hand.says("mouseout o 110,110; f:pointermove i 10,10; f:mousemove i 10,10");
    try hand.to(110, 160);
    user_input.pointerUp(&hand.mouse, 0, .{});
    try hand.says("f:mouseout i 10,60; h:pointermove x 10,10; h:mousemove x 10,10; h:pointerup x 10,10; h:mouseup x 10,10");
    try hand.to(112, 162);
    try hand.says("h:pointermove x 12,12; h:mousemove x 12,12");
    // From a frame in a frame, over the page around it.
    user_input.pointerDown(&hand.mouse, 0, .{});
    try hand.page.run("said()");
    try hand.to(110, 110);
    user_input.pointerUp(&hand.mouse, 0, .{});
    try hand.says("h:mouseout x 10,-40; h:pointermove html 10,-40; h:mousemove html 10,-40; h:pointerup html 10,-40; h:mouseup html 10,-40; h:click html 10,-40");
    // What was pressed may go: the page has the mouse still.
    try hand.to(25, 25);
    try hand.to(110, 110);
    user_input.pointerDown(&hand.mouse, 0, .{});
    try hand.page.run("g.getElementById('i').remove(); said()");
    try hand.to(20, 20);
    user_input.pointerUp(&hand.mouse, 0, .{});
    try hand.says("f:mouseout body -80,-80; f:pointermove html -80,-80; f:mousemove html -80,-80; f:pointerup html -80,-80; f:mouseup html -80,-80");
    try hand.page.run("g.body.prepend(Object.assign(g.createElement('div'), { id: 'i', style: 'width:50px;height:50px' }))");
    // A frame that goes while the button is down has it no more.
    try hand.to(112, 162);
    user_input.pointerDown(&hand.mouse, 0, .{});
    try hand.page.run("f.remove(); said()");
    try hand.to(380, 130);
    // (The pointer was over what is around the frame by then.)
    try hand.says("mouseout body 380,130; pointermove o 380,130; mousemove o 380,130");
}

test "the page that a button went down in has the mouse until the release, outside of its frame" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(drags);
}
