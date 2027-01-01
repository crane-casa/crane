//! The press that opens the picker of a select with `appearance: base-select`, and its release (Refs #1030).
//!
//! The picker opens with the press (HTML 4.10.7 "open the picker": a mousedown), and an option of it may come under the pointer: where
//! the page has put the picker over the button, as the pages here do. The release there picks nothing, or a
//! click would open the picker and close it again. A press that goes on to an option and is let go there does pick it.
//!
//! HTML does not say when a mouseup is no pick. Blink and Gecko ask how far the pointer has gone from the press that opened the picker:
//! Blink's HTMLOptionElement::DefaultEventHandlerInternal with Document::PopoverPickerPointerdown() (5 pixels), Gecko's
//! HTMLSelectElement::HandleMouseUp with mPickerMouseDownScreenPoint (the threshold of a drag). WPT customizable-select/
//! select-click-drag-option.optional.html: "Releasing the pointer on an option positioned on top of the invoker button should not close
//! the picker".

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// is(): whether the picker is open, what is selected, and what the page heard since. middle(): the point in the middle of an element.
const markup =
    \\document.head.innerHTML = '<style>* { margin: 0 } select, ::picker(select) { appearance: base-select } ::picker(select) { ' + (globalThis.over ?? 'position-area: none; position-anchor: auto; position-try-fallbacks: none; top: anchor(top); left: anchor(left)') + ' } select, option { box-sizing: border-box; width: 200px; height: 40px; padding: 5px; border: 1px solid }</style>';
    \\document.body.innerHTML = '<select id=s><option id=one>one</option><option id=two>two</option><option id=three>three</option></select>';
    \\globalThis.heard = []; for (const type of ['input', 'change']) s.addEventListener(type, () => heard.push(type));
    \\globalThis.is = () => (s.matches(':open') ? 'open, ' : 'closed, ') + s.value + ', ' + (heard.splice(0).join(' ') || 'nothing');
    \\globalThis.middle = id => { const r = document.getElementById(id).getBoundingClientRect(); return (r.x + r.width / 2) + ' ' + (r.y + r.height / 2); };
;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{ .stays = true },

    fn document(self: *const Hand) !*runtime.Instance {
        return (self.page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
    }

    fn middle(self: *const Hand, id: []const u8) !pointer_point.Point {
        var buffer: [64]u8 = undefined;
        const found = try self.page.evaluate(try std.fmt.bufPrint(&buffer, "middle('{s}')", .{id}));
        defer testing.allocator.free(found);
        var parts = std.mem.splitScalar(u8, found, ' ');
        return .{ .x = try std.fmt.parseFloat(f64, parts.next().?), .y = try std.fmt.parseFloat(f64, parts.next().?) };
    }

    /// The mouse goes to `point`, over what is there.
    fn move(self: *Hand, point: pointer_point.Point) !void {
        const top = try self.document();
        self.mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(top)).?), .x = point.x, .y = point.y, .from_viewport = true });
        user_input.pointerMove(&self.mouse, pointer_point.elementAt(top, point) orelse return error.NothingThere, .{});
    }

    fn down(self: *Hand) void {
        user_input.pointerDown(&self.mouse, 0, .{});
    }

    fn up(self: *Hand) void {
        user_input.pointerUp(&self.mouse, 0, .{});
    }

    /// The page has had a frame, which looks at what is under a mouse that stands still.
    fn frame(self: *Hand) !void {
        try self.page.run("globalThis.frames_ = 0; requestAnimationFrame(() => requestAnimationFrame(() => { frames_ = 2; }));");
        try self.page.settle();
        try self.expect("String(frames_)", "2");
    }

    /// The element that the mouse is over.
    fn expectOver(self: *Hand, id: []const u8) !void {
        const over = self.mouse.currentTarget() orelse return error.OverNothing;
        var name = try interfaces.Element.get_id(over);
        defer name.deinit(over.ctx.allocator);
        try testing.expectEqualStrings(id, name.asSlice());
    }

    fn expect(self: *const Hand, source: []const u8, expected: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{source});
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }

    /// ... once the tasks that the pick queued have run.
    fn expectIs(self: *const Hand, expected: []const u8) !void {
        try self.page.settle();
        try self.expect("is()", expected);
    }
};

/// Between the press and its release: whether the mouse stands still while the page has a frame, or its hand says again where it is.
const Between = enum { a_frame, the_same_place, three_pixels_on };

fn clicks() !void {
    var hand: Hand = .{ .page = try helpers.Page.open() };
    defer hand.page.close();
    defer user_input.pointerGone(&hand.mouse);
    for ([_]Between{ .a_frame, .the_same_place, .three_pixels_on }) |between| {
        errdefer std.debug.print("with {s}\n", .{@tagName(between)});
        try hand.page.run(markup);
        const place = (try hand.middle("s")).plus(.{ .x = 2, .y = 2 });
        try hand.move(place);
        try hand.expectOver("s");
        hand.down();
        try hand.expect("String(s.matches(':open'))", "true");
        switch (between) {
            .a_frame => try hand.frame(),
            .the_same_place => try hand.move(place),
            .three_pixels_on => try hand.move(place.plus(.{ .x = 3, .y = -2 })),
        }
        // The first option is there now.
        try hand.expectOver("one");
        hand.up();
        try hand.expectIs("open, one, nothing");
        // The next press is on the option, and picks it.
        try hand.move(try hand.middle("two"));
        hand.down();
        hand.up();
        try hand.expectIs("closed, two, input change");
    }
}

test "the release of the press that opened a select's picker picks no option, whatever has come under the pointer" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(clicks);
}

fn drags() !void {
    var hand: Hand = .{ .page = try helpers.Page.open() };
    defer hand.page.close();
    defer user_input.pointerGone(&hand.mouse);
    try hand.page.run(markup);
    const place = try hand.middle("s");
    try hand.move(place);
    hand.down();
    try hand.frame();
    try hand.move(try hand.middle("three"));
    hand.up();
    try hand.expectIs("closed, three, input change");
    // Away and back again: what counts is where the button goes up.
    try hand.move(place);
    hand.down();
    try hand.move(try hand.middle("two"));
    try hand.move(place);
    try hand.expectOver("one");
    hand.up();
    try hand.expectIs("open, three, nothing");
    // The picker is open: a press that did not open it does not keep it so.
    hand.down();
    hand.up();
    try hand.expectIs("closed, one, input change");
}

test "a press on a select that goes on to an option of its picker picks that one" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(drags);
}

/// Where the picker is that a press on the select has opened, `above` px down the page of 768.
fn places() !void {
    var hand: Hand = .{ .page = try helpers.Page.open() };
    defer hand.page.close();
    defer user_input.pointerGone(&hand.mouse);
    try hand.page.run("globalThis.over = '';" ++ markup ++
        \\s.style.width = '300px'; s.style.position = 'relative'; s.style.left = '30px';
        \\globalThis.lies = () => { const r = three.getBoundingClientRect(), b = s.getBoundingClientRect(), under = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2); return (r.x - b.x) + ' ' + (r.y - b.y) + ' ' + under.id; };
    );
    // Beside its border it begins where the select does, right below it. (Chrome 159; Safari 27.3 leaves 4 px between them; Firefox 162 has no such picker.)
    try hand.move(try hand.middle("s"));
    hand.down();
    hand.up();
    try hand.expect("lies()", "1 121 three");
    // An element that is in it takes a click at its middle.
    try hand.move(try hand.middle("three"));
    try hand.expectOver("three");
    hand.down();
    hand.up();
    try hand.expectIs("closed, three, input change");
    // At the end of the window there is more room above it (`position-try-order: most-block-size`).
    try hand.page.run("s.style.top = (innerHeight - 60) + 'px'");
    try hand.move(try hand.middle("s"));
    hand.down();
    hand.up();
    try hand.expect("lies()", "1 -41 three");
}

test "the picker of a select is right below it, or above it where there is more room, and what is at the middle of an option is that (GitHub #643)" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(places);
}
