//! The coordinate that a click on an image button selects (HTML 4.10.5.1.19): what its form is sent, and what a dialog's form returns
//! (GitHub #525: a click has a place). Chrome 159's values: the click's offset in the button's box; 0, 0 for a click that has none.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Weak = user_input.Weak;

fn clickAt(page: helpers.Page, id: []const u8, x: f64, y: f64) !void {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse return error.NoElement;
    var mouse: user_input.Pointer = .{};
    mouse.place(.{ .origin = Weak.of(element), .x = x, .y = y });
    user_input.pointerMove(&mouse, element, .{});
    user_input.pointerDown(&mouse, 0, .{});
    user_input.pointerUp(&mouse, 0, .{});
}

fn expectSaid(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn coordinates() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = `<div style="height:70px"></div>
        \\  <form id=f><input type=image id=i name=spot width=41 height=31 alt=x></form>
        \\  <dialog id=d><form method=dialog><input type=image id=j width=41 height=41 alt=x></form></dialog>`;
        \\globalThis.sent = [];
        \\f.onsubmit = e => { e.preventDefault(); const data = new FormData(f, e.submitter); sent.push(data.get('spot.x') + ',' + data.get('spot.y')); };
        \\globalThis.offset = null;
        \\j.onclick = e => { offset = e.offsetX + ',' + e.offsetY; };
    );
    // The middle of 41 by 31, and a point beside it.
    try clickAt(page, "i", 0, 0);
    try clickAt(page, "i", -12, 7);
    try expectSaid(page, "sent.splice(0).join(' ')", "20,15 8,22");
    // The last one selected stays the element's.
    try expectSaid(page, "f.requestSubmit(i), sent.splice(0).join(' ')", "8,22");
    // A click that nothing points with selects none; a script's event has the place it is given.
    try expectSaid(page, "i.click(), sent.splice(0).join(' ')", "0,0");
    try expectSaid(page, "{ const r = i.getBoundingClientRect(); i.dispatchEvent(new MouseEvent('click', { clientX: r.x + 3, clientY: r.y + 4, cancelable: true })); } sent.splice(0).join(' ')", "3,4");
    // A dialog's form returns it: the middle of 41 by 41, in a box that may stand at half a pixel.
    try page.run("d.showModal()");
    try clickAt(page, "j", 0, 0);
    try expectSaid(page, "[d.open, d.returnValue === offset, /^2[01],2[01]$/.test(offset)].join(' ')", "false true true");
}

test "a click on an image button selects the point that it is at" {
    if (comptime @import("platform").capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(coordinates);
}
