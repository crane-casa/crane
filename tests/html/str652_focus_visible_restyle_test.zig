//! What a press after a key, and a key after a press, make again of a page's styles (GitHub #1108).
//!
//! Whether the focused element is :focus-visible is the user agent's to say (Selectors 4 9.4), by
//! what the user used last, a key or a pointing device, among other things. A change of that is one
//! of the focused element and of what a rule reaches from it. Every style of the page was made again
//! for it: each click after typing, and each key after a click, cost what a new style sheet does.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Page = helpers.Page;

fn documentOf(page: Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

const Hand = struct {
    page: Page,
    mouse: user_input.Pointer = .{},
    keyboard: user_input.Keyboard = .{},

    fn over(self: *Hand, id: []const u8) !void {
        const element = (try interfaces.Document.call_getElementById(documentOf(self.page), runtime.DOMString.initInterned(id))) orelse return error.NoElement;
        user_input.pointerMove(&self.mouse, element, .{});
    }

    fn press(self: *Hand) void {
        user_input.pointerDown(&self.mouse, 0, .{});
    }

    fn release(self: *Hand) void {
        user_input.pointerUp(&self.mouse, 0, .{});
    }

    /// A key that does nothing by itself.
    fn key(self: *Hand) void {
        const shift: user_input.Key = .{ .key = "Shift", .code = "ShiftLeft", .key_code = 16 };
        user_input.keyDown(&self.keyboard, documentOf(self.page), shift, .{ .shift = true });
        user_input.keyUp(&self.keyboard, documentOf(self.page), shift, .{});
    }

    /// How many styles are made when every element's is read.
    fn made(self: *Hand) !u64 {
        const realm = documentOf(self.page).ctx;
        const before = dom.animations.effect_stack.nextStyleSerial(realm);
        if (before == 0) return error.NoStyleSerialCounter;
        try self.page.run("readAll()");
        return dom.animations.effect_stack.nextStyleSerial(realm) - before - 1;
    }

    fn expectShown(self: *Hand, expected: []const u8) !void {
        const got = try self.page.evaluate("shown()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

/// A button with rules that ask whether its focus is to be seen, before `count` cards that ask for nothing.
const markup =
    \\document.head.innerHTML = `<style>#button:focus-visible {{ order: 1 }} #button:focus-visible + .next {{ order: 2 }} .around:has(:focus-visible) {{ order: 3 }} .card:focus {{ order: 4 }}{s}</style>`;
    \\document.body.innerHTML = '<div class=around id=around><button id=button>button</button><p class=next id=next>next</p></div>' + Array.from({{ length: {d} }}, (_, i) => `<div class=card><p>text</p></div>`).join('');
    \\globalThis.readAll = () => {{ for (const e of document.querySelectorAll('*')) getComputedStyle(e).order; }};
    \\globalThis.shown = () => [button, next, around].map(e => getComputedStyle(e).order).join();
;

/// The styles that a press on the focused button makes again after a key, and a key after the press.
fn madeAgain(count: u32, comptime more: []const u8) ![2]u64 {
    const page = try Page.open();
    defer page.close();
    const setup = try std.fmt.allocPrint(testing.allocator, markup, .{ more, count });
    defer testing.allocator.free(setup);
    try page.run(setup);
    var hand: Hand = .{ .page = page };
    try hand.over("button");
    hand.key();
    try page.run("button.focus()");
    try page.settle();
    try hand.expectShown("1,2,3");
    _ = try hand.made();
    try testing.expectEqual(0, try hand.made());
    var counts: [2]u64 = undefined;
    hand.press();
    counts[0] = try hand.made();
    try hand.expectShown("0,0,0");
    hand.release();
    try page.settle();
    _ = try hand.made();
    hand.key();
    counts[1] = try hand.made();
    try hand.expectShown("1,2,3");
    return counts;
}

fn restyles() !void {
    // The second with an update of the styles before each frame.
    inline for (.{ "", " .card { transition: margin-left 1ms }" }) |more| {
        errdefer std.debug.print("rules:{s}\n", .{more});
        const few = try madeAgain(50, more);
        const many = try madeAgain(200, more);
        errdefer std.debug.print("{d} and {d} styles beside 50 cards, {d} and {d} beside 200\n", .{ few[0], few[1], many[0], many[1] });
        try testing.expectEqual(few, many);
        // The button's, that of what is beside it and that of what is around it; one that is again
        // what it was before may be found, and is not made.
        for (few) |count| try testing.expect(count >= 1 and count < 12);
    }
}

test "a press after a key, and a key after a press, make again the styles that ask for the focus and no other" {
    try helpers.onFreshThread(restyles);
}

fn withNoFocus() !void {
    const page = try Page.open();
    defer page.close();
    const setup = try std.fmt.allocPrint(testing.allocator, markup, .{ "", 50 });
    defer testing.allocator.free(setup);
    try page.run(setup);
    var hand: Hand = .{ .page = page };
    try hand.over("next");
    try page.settle();
    _ = try hand.made();
    for (0..2) |_| {
        hand.press();
        try testing.expectEqual(0, try hand.made());
        hand.release();
        hand.key();
        try testing.expectEqual(0, try hand.made());
    }
}

test "a press and a key in a page where nothing has the focus make no style again" {
    try helpers.onFreshThread(withNoFocus);
}

const framed =
    \\document.body.innerHTML = '<iframe id=frame></iframe>';
    \\globalThis.D = frame.contentDocument;
    \\D.head.innerHTML = '<style>#button:focus-visible { order: 1 } #button:focus-visible + .next { order: 2 } .around:has(:focus-visible) { order: 3 }</style>';
    \\D.body.innerHTML = '<div class=around id=around><button id=button>button</button><p class=next id=next>next</p></div>';
    \\globalThis.shown = () => ['button', 'next', 'around'].map(id => frame.contentWindow.getComputedStyle(D.getElementById(id)).order).join();
    \\globalThis.decide = visible => D.getElementById('button').focus({ focusVisible: visible });
;

fn inAFrame() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(framed);
    var hand: Hand = .{ .page = page };
    hand.key();
    try page.run("D.getElementById('button').focus()");
    try hand.expectShown("1,2,3");
    try hand.over("frame");
    // The page around the frame has the input, and the button keeps the focus.
    try page.run("frame.addEventListener('mousedown', e => e.preventDefault())");
    hand.press();
    hand.release();
    try hand.expectShown("0,0,0");
    hand.key();
    try hand.expectShown("1,2,3");
    // What focus() says for this once.
    try page.run("decide(false)");
    try hand.expectShown("0,0,0");
    try page.run("decide(true)");
    try hand.expectShown("1,2,3");
}

test "the styles of a frame hear whether the focus in it is to be seen" {
    try helpers.onFreshThread(inAFrame);
}
