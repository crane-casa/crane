//! The two arrows of a number field, by the mouse (GitHub #1693): where they are, what a press on one does and when, how long it goes on, and what takes them away.
//!
//! HTML leaves them to the browser ("A text control or spinner control"). Chrome 160 has them in the last 15 px of the content box, Firefox 162 in the last 18,
//! WebKit 27.2 in the last 16; the points here are on an arrow, or beside both, in all three. They were asked on Linux on December 26, 2026, by Playwright's mouse.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// put(): a field of 200 by 30 px at the corner of the page, with letters of 16 px. heard(): its value, and the events since.
const setup =
    \\document.head.innerHTML = '<style id=st></style>'; document.body.style.margin = '0';
    \\globalThis.put = (attributes = 'value=5', style = '', sheet = '') => { st.textContent = sheet; document.body.innerHTML = `<input id=a type=number ${attributes} style="position: absolute; left: 0; top: 0; box-sizing: border-box; width: 200px; height: 30px; padding: 0; border: 0; font: 16px monospace; ${style}"><button id=other style="position: absolute; top: 200px">b</button>`; globalThis.log = []; };
    \\for (const type of ['mousedown', 'focus', 'beforeinput', 'input', 'mouseup', 'change', 'click', 'dragstart']) document.addEventListener(type, (e) => log.push(type), true);
    \\globalThis.heard = () => `${a.value}: ${log.splice(0).join(' ')}`;
;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{ .stays = true },

    fn open() !Hand {
        const page = try helpers.Page.open();
        errdefer page.close();
        try page.run(setup);
        return .{ .page = page };
    }

    fn close(self: *Hand) void {
        user_input.pointerGone(&self.mouse);
        self.page.close();
    }

    fn move(self: *Hand, x: f64, y: f64) !void {
        const top = (self.page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        self.mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(top)).?), .x = x, .y = y, .from_viewport = true });
        user_input.pointerMove(&self.mouse, pointer_point.elementAt(top, .{ .x = x, .y = y }) orelse return error.NothingThere, .{});
    }

    fn down(self: *Hand, x: f64, y: f64) !void {
        try self.move(x, y);
        self.mouse.click_count = 1;
        user_input.pointerDown(&self.mouse, 0, .{});
    }

    fn up(self: *Hand) void {
        user_input.pointerUp(&self.mouse, 0, .{});
    }

    fn click(self: *Hand, x: f64, y: f64) !void {
        try self.down(x, y);
        self.up();
    }

    fn expect(self: *Hand, source: []const u8, expected: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{source});
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }

    fn value(self: *Hand) !f64 {
        const got = try self.page.evaluate("String(a.valueAsNumber)");
        defer testing.allocator.free(got);
        return std.fmt.parseFloat(f64, got);
    }
};

fn places() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var hand = try Hand.open();
    defer hand.close();
    const Row = struct { put: []const u8 = "put()", at: [2]f64, by: i32 };
    var wrong: usize = 0;
    for ([_]Row{
        // 1 to 15 px from the edge, the upper one 1 to 9 px over the middle and the lower one as far under it.
        .{ .at = .{ 199, 14 }, .by = 1 },                                                                                                                                            .{ .at = .{ 185.5, 14 }, .by = 1 },                                                                             .{ .at = .{ 192, 7 }, .by = 1 },                                                    .{ .at = .{ 192, 16 }, .by = -1 },                                                                           .{ .at = .{ 192, 23 }, .by = -1 },
        // Beside them, over them and under them the letters are.
        .{ .at = .{ 170, 14 }, .by = 0 },                                                                                                                                            .{ .at = .{ 192, 2 }, .by = 0 },                                                                                .{ .at = .{ 192, 28 }, .by = 0 },                                                   .{ .at = .{ 5, 14 }, .by = 0 },
        // Within the padding and the border.
                                                                                     .{ .put = "put('value=5', 'padding: 0 20px; border: 1px solid')", .at = .{ 172, 13 }, .by = 1 },
        .{ .put = "put('value=5', 'padding: 0 20px; border: 1px solid')", .at = .{ 190, 13 }, .by = 0 },
        // In the middle of a higher field.
                                                                                    .{ .put = "put('value=5', 'height: 60px')", .at = .{ 192, 26 }, .by = 1 },                                      .{ .put = "put('value=5', 'height: 60px')", .at = .{ 192, 34 }, .by = -1 },         .{ .put = "put('value=5', 'height: 60px')", .at = .{ 192, 10 }, .by = 0 },
        // At the left, where the lines begin at the right.
                                          .{ .put = "put('value=5', 'direction: rtl')", .at = .{ 8, 12 }, .by = 1 },
        .{ .put = "put('value=5', 'direction: rtl')", .at = .{ 192, 12 }, .by = 0 },
        // By the field's own step and limits.
                                                                                                        .{ .put = "put('value=5 step=3 min=2')", .at = .{ 192, 12 }, .by = 3 },                                         .{ .put = "put('value=5 max=5')", .at = .{ 192, 12 }, .by = 0 },
        // One that nobody may edit.
                           .{ .put = "put('value=5 disabled')", .at = .{ 192, 12 }, .by = 0 },                                          .{ .put = "put('value=5 readonly')", .at = .{ 192, 12 }, .by = 0 },
        // A page that wants none says so of the arrows (Chrome and WebKit), or of the field (Firefox).
        .{ .put = "put('value=5', '', 'input::-webkit-outer-spin-button, input::-webkit-inner-spin-button { -webkit-appearance: none; margin: 0 }')", .at = .{ 192, 12 }, .by = 0 }, .{ .put = "put('value=5', '', '::-webkit-inner-spin-button { display: none }')", .at = .{ 192, 12 }, .by = 0 }, .{ .put = "put('value=5', 'appearance: textfield')", .at = .{ 192, 12 }, .by = 0 },
        // Seen through, or the field without a look of the system's: they are there.
        .{ .put = "put('value=5', '', '::-webkit-inner-spin-button { opacity: 0 }')", .at = .{ 192, 12 }, .by = 1 }, .{ .put = "put('value=5', 'appearance: none')", .at = .{ 192, 12 }, .by = 1 },
        // No other field has any.
        .{ .put = "put(); a.type = 'text'", .at = .{ 192, 12 }, .by = 0 },
    }) |row| {
        try hand.page.run(row.put);
        try hand.click(row.at[0], row.at[1]);
        const got = try hand.page.evaluate("a.value");
        defer testing.allocator.free(got);
        if (try std.fmt.parseInt(i32, got, 10) == 5 + row.by) continue;
        wrong += 1;
        std.debug.print("{s} at {d}, {d}: {s}, and not {d}\n", .{ row.put, row.at[0], row.at[1], got, 5 + row.by });
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a click on an arrow of a number field steps it, where Chrome, Firefox and WebKit all have one, and nowhere else (GitHub #1693)" {
    try helpers.onFreshThread(places);
}

fn events() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var hand = try Hand.open();
    defer hand.close();
    // The change comes with the release, before the click (Chrome comes to it behind mouseup, Firefox and WebKit with the press).
    try hand.page.run("put()");
    try hand.click(192, 12);
    try hand.expect("heard()", "6: mousedown focus beforeinput input mouseup change click");
    try hand.click(192, 20);
    try hand.expect("heard()", "5: mousedown beforeinput input mouseup change click");
    // An empty one counts from 0.
    try hand.page.run("put('')");
    try hand.click(192, 12);
    try hand.expect("heard()", "1: mousedown focus beforeinput input mouseup change click");
    // At its most nothing is to be told.
    try hand.page.run("put('value=5 max=5')");
    try hand.click(192, 12);
    try hand.expect("heard()", "5: mousedown focus mouseup click");
    // The page takes the press for itself, or the step.
    try hand.page.run("put(); a.addEventListener('mousedown', (e) => e.preventDefault())");
    try hand.click(192, 12);
    try hand.expect("heard()", "5: mousedown mouseup click");
    try hand.page.run("put(); a.addEventListener('beforeinput', (e) => e.preventDefault())");
    try hand.click(192, 12);
    try hand.expect("heard()", "5: mousedown focus beforeinput mouseup click");
    // The other buttons are the browser's.
    try hand.page.run("put()");
    try hand.move(192, 12);
    user_input.pointerDown(&hand.mouse, 2, .{});
    user_input.pointerUp(&hand.mouse, 2, .{});
    try hand.expect("a.value", "5");
    // Let go beside it, the change is told, and there is no click of the field.
    try hand.page.run("put()");
    try hand.down(192, 12);
    try hand.move(100, 150);
    hand.up();
    try hand.expect("a.value + (log.includes('change') ? ', told' : ', not told') + (log.includes('dragstart') ? ', dragged' : '')", "6, told");
    // A page that takes the field away while it is stepped.
    try hand.page.run("put(); a.addEventListener('input', () => a.remove())");
    try hand.click(192, 12);
    try hand.expect("String(document.getElementById('a'))", "null");
    try hand.page.settle();
    // One that goes while the button is down.
    try hand.page.run("put()");
    try hand.down(192, 12);
    try hand.page.run("a.remove(); collectNow();");
    hand.up();
    try hand.page.settle();
}

test "a click on an arrow is a press, a step with beforeinput and input, and one change with the release (GitHub #1693)" {
    try helpers.onFreshThread(events);
}

/// Turn the event loop until the field says at least `least`.
fn wait(hand: *Hand, least: f64) !void {
    const waiting: give_up.Deadline = .default();
    while (try hand.value() < least) {
        try waiting.check("the arrow that is held to step the field");
        try hand.page.turn();
    }
}

fn held() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    var hand = try Hand.open();
    defer hand.close();
    // It goes on while the button is down, each time by one, and one change is told at the end.
    try hand.page.run("put()");
    try hand.down(192, 12);
    try wait(&hand, 9);
    hand.up();
    try hand.expect("a.value === String(5 + log.filter((t) => t === 'input').length) && log.filter((t) => t === 'change').length === 1 && log.at(-1) === 'click'", "true");
    const after = try hand.value();
    try hand.page.settle();
    try testing.expectEqual(after, try hand.value());
    // Not once the mouse has left the arrow.
    try hand.page.run("put()");
    try hand.down(192, 12);
    try hand.move(100, 12);
    try hand.page.settle();
    try hand.expect("a.value", "6");
    hand.up();
    // Nor past the last step, nor in a field that the page has disabled since.
    try hand.page.run("put('value=5 max=7')");
    try hand.down(192, 12);
    try wait(&hand, 7);
    try hand.page.settle();
    try hand.expect("a.value", "7");
    hand.up();
    try hand.page.run("put(); a.addEventListener('input', () => { a.disabled = true; })");
    try hand.down(192, 12);
    try hand.page.settle();
    try hand.expect("a.value", "6");
    hand.up();
    // The page ends while the button is down: nothing is left behind (the allocator says so).
    try hand.page.run("put()");
    try hand.down(192, 12);
}

test "an arrow that is held goes on, until it is let go of, the mouse leaves it or there is no further step (GitHub #1693)" {
    try helpers.onFreshThread(held);
}
