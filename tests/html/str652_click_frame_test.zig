//! A click, a press and a move that change no style ask for no update of the rendering (GitHub #1090).
//!
//! HTML 8.1.7.3 "update the rendering", step 4, leaves out a document for which "the user agent
//! believes that updating the rendering ... would have no visible effect". Since the layout hears of
//! what a designation moves (GitHub #1053) every click marked its button for :active going on and off,
//! and nobody could say without reading a style that nothing had come of it: whoever waits for a
//! change - a focused element, an observer, a page with images - got a frame, and in Long Animation
//! Frames the next key belonged to the click's.
//!
//! Each input is a task of its own, whose end asks whether an update is due (dom.script_timing
//! `endDocumentTask`): the press that a rule names is drawn, and so is its release.
//!
//! The changes that these updates are for, by the way: tests/html/parse2_unneeded_updates_test.zig.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const platform = @import("platform");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const Page = helpers.Page;

/// How many times the rendering of `page`'s tab was updated.
fn updates(page: Page) !u64 {
    const clocks = page.browser.event_loop.?.frame_clocks.items;
    try testing.expectEqual(@as(usize, 1), clocks.len);
    return clocks[0].frame_number;
}

const markup =
    \\document.body.innerHTML = `
    \\  <style>a:hover, a:active { color: rgb(1, 2, 3) } .painted:active { color: rgb(4, 5, 6) } .painted:hover { color: rgb(7, 8, 9) }
    \\    .tall { height: 20px } .tall:active { height: 40px } .row:hover > .menu { height: 30px } .menu { height: 0; overflow: hidden }</style>
    \\  <button id=plain>plain</button><button id=other>other</button><button id=painted class=painted>painted</button><button id=tall class=tall>tall</button>
    \\  <div class=row id=row><span id=label>row</span><div class=menu id=menu>menu</div></div><a id=link href="#x">link</a><p id=text>text</p><div id=component></div>`;
    \\component.attachShadow({ mode: 'open' }).innerHTML = '<style>:host(:hover) { color: rgb(1, 2, 3) } :host(:active) .in { color: rgb(4, 5, 6) }</style><i class=in>in</i>';
    \\globalThis.heard = [];
;

const Waiting = struct {
    who: []const u8,
    script: []const u8,
    /// Another style of any element is something to it. The focus asks for no more than whether its own
    /// element is rendered still, and the press has looked.
    any_style: bool = true,
};

/// Who waits for a change, in the page of each test.
const waiting = [_]Waiting{
    .{ .who = "an element that has the focus", .script = "plain.focus();", .any_style = false },
    .{ .who = "a page with an image", .script = "document.head.insertAdjacentHTML('beforeend', '<style>#text { background-image: url(data:image/gif;base64,R0lGODlhAQABAAAAACwAAAAAAQABAAA=) }</style>'); plain.focus();" },
    .{ .who = "observers", .script = "globalThis.observers = [new ResizeObserver(e => heard.push('size ' + e.map(e => e.target.id).join('+'))), new IntersectionObserver(() => {})]; for (const o of observers) for (const e of [tall, menu, text]) o.observe(e);" },
    .{ .who = "a transition", .script = "document.head.insertAdjacentHTML('beforeend', '<style>#text { transition: margin-left 1ms }</style>'); plain.focus();" },
};

const Hand = struct {
    page: Page,
    mouse: user_input.Pointer = .{},

    fn over(self: *Hand, id: []const u8) !void {
        const document = self.page.browser.current_context.?.document_instance.?;
        const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse return error.NoElement;
        user_input.pointerMove(&self.mouse, element, .{});
    }

    fn down(self: *Hand) void {
        user_input.pointerDown(&self.mouse, 0, .{});
    }

    fn up(self: *Hand) void {
        user_input.pointerUp(&self.mouse, 0, .{});
    }

    fn click(self: *Hand, id: []const u8) !void {
        try self.over(id);
        self.down();
        self.up();
    }

    /// The updates that what was done since `before` brought, once the page is at rest.
    fn settled(self: *Hand, before: u64) !u64 {
        try self.page.settle();
        return try updates(self.page) - before;
    }

    fn expectNone(self: *Hand, what: []const u8, who: []const u8, before: u64) !void {
        const brought = try self.settled(before);
        if (brought == 0) return;
        std.debug.print("{d} updates for {s}, where what waits is {s}\n", .{ brought, what, who });
        return error.AnUpdateForNothing;
    }
};

fn nothingMoves(case: Waiting) !void {
    const who = case.who;
    const page = try Page.open();
    defer page.close();
    try page.run(markup);
    try page.run(case.script);
    // Laid out, so that the layout hears of what moves.
    try page.run("document.body.offsetHeight;");
    var hand: Hand = .{ .page = page };
    try hand.click("plain");
    try page.settle();
    try page.run("document.body.offsetHeight;");
    try page.settle();

    // It has the hover and the focus already.
    var before = try updates(page);
    try hand.click("plain");
    try hand.expectNone("a second click", who, before);
    // A press and a release with nothing of either.
    before = try updates(page);
    hand.down();
    try hand.expectNone("a press that no rule names", who, before);
    hand.up();
    try hand.expectNone("its release", who, before);
    before = try updates(page);
    try hand.over("other");
    try hand.expectNone("a move from one button to another", who, before);
    try hand.over("text");
    try hand.expectNone("a move over a text", who, before);
    try hand.over("other");
    try page.settle();
    if (!case.any_style) return;
    // One whose press a rule names is drawn, and so is its release.
    try hand.over("painted");
    try page.run("painted.focus(); document.body.offsetHeight;");
    try page.settle();
    for ([_]*const fn (*Hand) void{ Hand.down, Hand.up }, [_][]const u8{ "press", "release" }) |act, name| {
        before = try updates(page);
        act(&hand);
        if (try hand.settled(before) == 0) {
            std.debug.print("no update for a {s} that a rule names, where what waits is {s}\n", .{ name, who });
            return error.NoUpdate;
        }
        try page.run("document.body.offsetHeight;");
        try page.settle();
    }
}

fn nothingMovesIn(comptime case: Waiting) !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(struct {
        fn run() !void {
            try nothingMoves(case);
        }
    }.run);
}

test "a click, a press and a move that change no style ask for no update of the rendering where an element has the focus" {
    try nothingMovesIn(waiting[0]);
}

test "a click, a press and a move that change no style ask for no update of the rendering in a page with an image" {
    try nothingMovesIn(waiting[1]);
}

test "a click, a press and a move that change no style ask for no update of the rendering where observers wait" {
    try nothingMovesIn(waiting[2]);
}

test "a click, a press and a move that change no style ask for no update of the rendering in a page with a transition" {
    try nothingMovesIn(waiting[3]);
}

fn boxesMove() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(markup);
    try page.run(waiting[2].script);
    try page.settle();
    var hand: Hand = .{ .page = page };
    const steps = [_]struct { enum { press, release, row, away }, []const u8 }{
        .{ .press, "size tall" },
        .{ .release, "size tall" },
        .{ .row, "size menu" },
        .{ .away, "size menu" },
    };
    try hand.over("tall");
    try page.settle();
    try page.run("heard.length = 0;");
    for (steps) |step| {
        errdefer std.debug.print("{t}\n", .{step[0]});
        switch (step[0]) {
            .press => hand.down(),
            .release => hand.up(),
            .row => try hand.over("label"),
            .away => try hand.over("text"),
        }
        try page.settle();
        const got = try page.evaluate("heard.splice(0).join()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(step[1], got);
    }
}

test "a state that gives a box another size brings the update that tells an observer" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(boxesMove);
}

/// Pages in which nobody reads a style or a box but the one who waits, with what it hears when the mouse goes over a row
/// whose menu a hover shows, and when it leaves.
const lone = [_]struct { who: []const u8, script: []const u8, over: []const u8, away: []const u8 }{
    .{
        .who = "a ResizeObserver",
        .script = "new ResizeObserver(entries => heard.push(entries.map(e => e.contentRect.height).join())).observe(menu);",
        .over = "30",
        .away = "0",
    },
    .{
        .who = "an IntersectionObserver",
        .script = "document.head.insertAdjacentHTML('beforeend', '<style>.menu { display: none } .row:hover > .menu { display: block }</style>'); new IntersectionObserver(entries => heard.push(entries.map(e => e.isIntersecting).join())).observe(menu);",
        .over = "true",
        .away = "false",
    },
    .{
        .who = "a transition",
        .script = "document.head.insertAdjacentHTML('beforeend', '<style>.menu { transition: height 1ms }</style>'); menu.addEventListener('transitionrun', e => heard.push(e.propertyName));",
        .over = "height",
        .away = "height",
    },
    // The rule only paints, so that the layout, which is there, is told of nothing.
    .{
        .who = "a transition of a colour",
        .script = "document.head.insertAdjacentHTML('beforeend', '<style>.mark { transition: color 1ms } .row:hover > .mark { color: rgb(1, 2, 3) }</style>'); menu.className = 'mark'; menu.addEventListener('transitionrun', e => heard.push(e.propertyName)); document.body.offsetHeight;",
        .over = "color",
        .away = "color",
    },
};

fn nobodyElseReads() !void {
    for (lone) |case| {
        errdefer std.debug.print("{s} alone\n", .{case.who});
        const page = try Page.open();
        defer page.close();
        try page.run(markup);
        try page.run(case.script);
        var hand: Hand = .{ .page = page };
        try hand.over("text");
        try page.settle();
        for (0..3) |_| {
            try page.run("heard.length = 0;");
            for ([_][2][]const u8{ .{ "label", case.over }, .{ "text", case.away } }) |step| {
                errdefer std.debug.print("over {s}\n", .{step[0]});
                try hand.over(step[0]);
                try page.settle();
                const got = try page.evaluate("heard.splice(0).join(' and ')");
                defer testing.allocator.free(got);
                try testing.expectEqualStrings(step[1], got);
            }
        }
    }
}

test "an observer and a transition hear of what a hover shows in the frame after it, though nobody else reads a style or a box" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(nobodyElseReads);
}

fn hiddenByItsFocus() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<style>.box:has(> input:focus-visible) > .field { display: none }</style><input id=first><div class=box><input id=field class=field></div><p id=other>other</p>'; first.focus(); document.body.offsetHeight;");
    var hand: Hand = .{ .page = page };
    try hand.over("field");
    // The end of the press finds that an update is due. Each input after it asks again: what has moved
    // since may be nothing, and the field is hidden and has the focus still.
    hand.down();
    const until = try page.evaluate("document.activeElement.id + ' ' + getComputedStyle(field).display");
    defer testing.allocator.free(until);
    try testing.expectEqualStrings("field none", until);
    try hand.over("other");
    hand.down();
    hand.up();
    try hand.over("first");
    try page.settle();
    const got = try page.evaluate("document.activeElement.localName + ' ' + getComputedStyle(field).display");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("body inline-block", got);
}

test "a field that its focus hides loses the focus at the update, whatever the mouse does before it" {
    try helpers.onFreshThread(hiddenByItsFocus);
}
