//! A select with `multiple` and a display size of 1 is a button with a popup, in which each press takes an option or lets it go (HTML 15.5.16: "it may render as a multi-select drop-down box if the platform
//! supports it"; GitHub #2446). The rows are what Chrome 160 does (December 31, 2026, by its client's mouse and keys); Firefox 162 and Safari 27.3 have a list box of one row there.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const setup =
    \\globalThis.put = (attributes, style, ...on) => {
    \\  document.head.innerHTML = '<style>' + style + '</style>';
    \\  document.body.innerHTML = '<select id=s ' + attributes + '>' + ['one', 'two two', 'three', 'four'].map((t, i) => '<option' + (on.includes(i) ? ' selected' : '') + '>' + t + '</option>').join('') + '</select><button id=b>b</button>';
    \\  globalThis.s = document.getElementById('s'); globalThis.log = [];
    \\  for (const type of ['mousedown', 'mouseup', 'click', 'keydown', 'keyup']) s.addEventListener(type, (e) => log.push(type + ':' + (e.target.id || e.target.textContent)));
    \\  for (const type of ['input', 'change']) s.addEventListener(type, () => log.push(type));
    \\  s.focus();
    \\};
    \\globalThis.state = () => (s.matches(':open') ? 'open' : 'closed') + ' ' + (document.activeElement.id || document.activeElement.textContent) + ' [' + [...s.selectedOptions].map((o) => o.text) + '] ' + log.splice(0).join(' ');
;

const Hands = struct {
    page: helpers.Page,
    keyboard: user_input.Keyboard = .{},
    mouse: user_input.Pointer = .{},

    fn document(self: *Hands) !*runtime.Instance {
        return (self.page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
    }

    /// "press s" is the mouse on the select, "press 1" on its second option; anything else is a key.
    fn does(self: *Hands, what: []const u8) !void {
        const top = try self.document();
        if (!std.mem.startsWith(u8, what, "press ")) {
            const text: ?[]const u8 = if (std.mem.eql(u8, what, "Enter")) "\r" else if (what.len == 1) what else null;
            const key: user_input.Key = .{ .key = what, .code = what, .text = text };
            user_input.keyDown(&self.keyboard, top, key, .{});
            user_input.keyUp(&self.keyboard, top, key, .{});
            return self.page.settle();
        }
        const select = (try interfaces.Document.call_getElementById(top, runtime.DOMString.initInterned("s"))) orelse return error.NoSelect;
        const target = if (what[what.len - 1] == 's') select else (try interfaces.HTMLSelectElement.call_item(select, what[what.len - 1] - '0')) orelse return error.NoOption;
        user_input.pointerMove(&self.mouse, target, .{});
        user_input.pointerDown(&self.mouse, 0, .{});
        user_input.pointerUp(&self.mouse, 0, .{});
        try self.page.settle();
    }

    fn expect(self: *Hands, source: []const u8, expected: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{source});
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

const looks = [_][]const u8{ "", "select, ::picker(select) { appearance: base-select }", "select { appearance: base-select }", "select { appearance: none }" };

fn withHands(steps: *const fn (*Hands) anyerror!void) !void {
    if (comptime !std.mem.eql(u8, @import("platform").name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    var hands: Hands = .{ .page = page };
    try steps(&hands);
}

fn put(hands: *Hands, attributes: []const u8, look: []const u8, on: []const u8) !void {
    const source = try std.fmt.allocPrint(testing.allocator, "put(`{s}`, `{s}`{s})", .{ attributes, look, on });
    defer testing.allocator.free(source);
    try hands.page.run(source);
}

fn follow(hands: *Hands, rows: []const [2][]const u8) !void {
    for (rows, 0..) |row, i| {
        errdefer std.debug.print("step {d}, {s}\n", .{ i, row[0] });
        try hands.does(row[0]);
        try hands.expect("state()", row[1]);
    }
}

fn pressed(hands: *Hands) !void {
    for (looks) |look| {
        errdefer std.debug.print("with \"{s}\"\n", .{look});
        try put(hands, "multiple size=1", look, "");
        try follow(hands, &.{
            .{ "press s", "open one [] mousedown:s mouseup:s click:s" },
            .{ "press 0", "open one [one] mousedown:one mouseup:one input change click:one" },
            .{ "press 2", "open three [one,three] mousedown:three mouseup:three input change click:three" },
            .{ "press 2", "open three [one] mousedown:three mouseup:three input change click:three" },
            .{ "press s", "closed s [one] mousedown:s mouseup:s click:s" },
        });
    }
}

test "a press opens the popup of a select of many choices, takes an option there or lets it go, and closes it on the button" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try withHands(pressed);
        }
    }.run);
}

fn typed(hands: *Hands) !void {
    for (looks) |look| {
        errdefer std.debug.print("with \"{s}\"\n", .{look});
        try put(hands, "multiple size=1", look, ", 2");
        try follow(hands, &.{
            // Closed, it has no key but those that open it.
            .{ "ArrowDown", "closed s [three] keydown:s keyup:s" },
            .{ "ArrowUp", "closed s [three] keydown:s keyup:s" },
            .{ "b", "closed s [three] keydown:s keyup:s" },
            .{ " ", "open three [three] keydown:s keyup:three" },
            .{ " ", "open three [] keydown:three input change keyup:three" },
            .{ "ArrowDown", "open four [] keydown:three keyup:four" },
            .{ " ", "open four [four] keydown:four input change keyup:four" },
            .{ "ArrowUp", "open three [four] keydown:four keyup:three" },
            .{ "ArrowUp", "open two two [four] keydown:three keyup:two two" },
            .{ "Enter", "open two two [two two,four] keydown:two two input change keyup:two two" },
            .{ "ArrowRight", "open two two [two two,four] keydown:two two keyup:two two" },
            .{ "End", "open four [two two,four] keydown:two two keyup:four" },
            .{ "Home", "open one [two two,four] keydown:four keyup:one" },
            .{ "Escape", "closed s [two two,four] keydown:one keyup:s" },
            .{ " ", "open two two [two two,four] keydown:s keyup:two two" },
        });
    }
}

test "the keys of a select of many choices with a popup" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try withHands(typed);
        }
    }.run);
}

fn turned(hands: *Hands) !void {
    // Which one it is: by a size of 1 that is said, and by nothing else.
    for ([_][2][]const u8{ .{ "multiple size=1", "open" }, .{ "multiple", "closed" }, .{ "multiple size=0", "closed" }, .{ "multiple size=2", "closed" }, .{ "multiple size=x", "closed" } }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        try put(hands, row[0], "", "");
        try hands.does("press s");
        try hands.expect("s.matches(':open') ? 'open' : 'closed'", row[1]);
    }
    // What a client presses in the middle of a list box of three rows is its second one; in that of a button it is the button.
    for ([_][]const u8{ "size=3", "multiple size=3", "multiple size=1", "" }, 0..) |attributes, i| {
        try put(hands, attributes, "", "");
        const select = (try interfaces.Document.call_getElementById(try hands.document(), runtime.DOMString.initInterned("s"))) orelse return error.NoSelect;
        const row = (try interfaces.HTMLSelectElement.call_item(select, 1)) orelse return error.NoOption;
        try testing.expectEqual(if (i < 2) row else select, user_input.hitTest(select, 0, 0));
    }
    // A script that makes another of it closes the popup, and what is taken stays.
    for ([_][]const u8{ "s.size = 3", "s.removeAttribute('size')", "s.multiple = false", "s.remove()" }) |change| {
        errdefer std.debug.print("{s}\n", .{change});
        try put(hands, "multiple size=1", "", ", 1");
        try hands.does("press s");
        try hands.expect("s.matches(':open') + ''", "true");
        try hands.page.run(change);
        try hands.page.settle();
        try hands.expect("s.matches(':open') + ' ' + [...s.selectedOptions].map((o) => o.text)", "false two two");
    }
    // What is disabled is not taken by a press, and the popup stays.
    try put(hands, "multiple size=1", "", ", 3");
    try hands.page.run("s.options[1].disabled = true");
    try hands.does("press s");
    try hands.does("press 1");
    try hands.expect("s.matches(':open') + ' ' + [...s.selectedOptions].map((o) => o.text)", "true four");
    try hands.does("press 0");
    try hands.expect("s.matches(':open') + ' ' + [...s.selectedOptions].map((o) => o.text)", "true one,four");
    // And one that has become it has the popup.
    try put(hands, "multiple", "", ", 1, 3");
    try hands.page.run("s.size = 1");
    try hands.does("press s");
    try hands.expect("s.matches(':open') + ' ' + document.activeElement.text + ' ' + s.selectedOptions.length", "true two two 2");
}

test "which select has the popup, and one that a script turns into the other while it is open" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try withHands(turned);
        }
    }.run);
}

fn placed(hands: *Hands) !void {
    // As wide as the widest that it may say, "4 selected" or an option; one line high; the options are below it.
    try hands.page.run("document.body.style.margin = 0; globalThis.box = (e) => { const r = e.getBoundingClientRect(); return { x: r.x, y: r.y, w: r.width, h: r.height, b: r.bottom }; };");
    try put(hands, "multiple size=1", "", ", 0, 2");
    try hands.page.run("const one = document.createElement('select'); one.id = 'one'; one.innerHTML = '<option>2 selected'; document.body.append(one)");
    try hands.expect("[box(s).w === box(one).w, box(s).h === box(one).h].join()", "true,true");
    // With `contain: size` it is as wide as one without an option, which says "0 selected".
    try hands.expect("const empty = document.createElement('select'); empty.multiple = true; empty.size = 1; document.body.append(empty); s.style.contain = 'size'; s.options[1].text = 'much longer than that'; [box(s).w === box(empty).w, box(s).w > 60].join()", "true,true");
    try hands.page.run("s.style.contain = ''; s.options[1].text = 'two two'");
    try hands.expect("s.options[0].getClientRects().length + ''", "0");
    try hands.does("press s");
    try hands.expect("[box(s.options[0]).y >= box(s).b, box(s.options[1]).y === box(s.options[0]).b, box(s.options[0]).h, box(s.options[0]).w >= box(s).w - 2].join()", "true,true,24,true");
    try hands.expect("const r = box(s.options[2]); document.elementFromPoint(r.x + 5, r.y + 5).text", "three");
    // `<selectedcontent>` has each one that is taken.
    try hands.page.run(
        \\document.body.innerHTML = '<select id=t multiple size=1><button><selectedcontent></selectedcontent></button><option selected><b>x</b> one</option><option>two</option><option selected>three</option></select>';
        \\globalThis.t = document.getElementById('t'); globalThis.content = t.querySelector('selectedcontent');
    );
    try hands.page.settle();
    try hands.expect("content.innerHTML", "<div><b>x</b> one</div><div>three</div>");
    try hands.page.run("t.options[0].selected = false; t.options[1].selected = true");
    try hands.expect("content.innerHTML", "<div>two</div><div>three</div>");
}

test "how large a select of many choices with a popup is, where its options are, and what it shows" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try withHands(placed);
        }
    }.run);
}

/// The popup of an open select while its attributes change: `what`, and whether it is open then.
fn kept(hands: *Hands) !void {
    for (looks) |look| {
        errdefer std.debug.print("with \"{s}\"\n", .{look});
        for ([_]struct { []const u8, []const u8, []const u8 }{
            // A button it stays by each of these, and the press behind them closes it (WPT select-pseudo-open-size.html; GitHub #2512).
            .{ "", "size = 1; removeAttribute('size'); size = 0; setAttribute('size', 'x'); setAttribute('size', ' 1 ')", "open open open open open" },
            .{ "size=1", "removeAttribute('size')", "open" },
            .{ "multiple size=1", "setAttribute('size', '01')", "open" },
            // A list box has none, and is a closed button when it is one again.
            .{ "", "size = 2; removeAttribute('size')", "closed closed" },
            .{ "", "multiple = true; multiple = false", "closed closed" },
            .{ "multiple size=1", "removeAttribute('size'); size = 1", "closed closed" },
            .{ "multiple size=1", "size = 4; size = 1", "closed closed" },
        }) |row| {
            errdefer std.debug.print("{s}: {s}\n", .{ row[0], row[1] });
            // (One of a single choice has a popup that a page sees in this look alone.)
            if (!std.mem.startsWith(u8, row[0], "multiple") and std.mem.indexOf(u8, look, "::picker") == null) continue;
            try put(hands, row[0], look, ", 1");
            try hands.does("press s");
            try hands.expect("s.matches(':open') ? 'open' : 'closed'", "open");
            const source = try std.fmt.allocPrint(testing.allocator, "`{s}`.split('; ').map((step) => {{ with (s) eval(step); return s.matches(':open') ? 'open' : 'closed'; }}).join(' ')", .{row[1]});
            defer testing.allocator.free(source);
            try hands.expect(source, row[2]);
            try hands.does("press s");
            try hands.expect("s.matches(':open') ? 'open' : 'closed'", if (std.mem.startsWith(u8, row[2], "open")) "closed" else "open");
        }
    }
}

test "the popup of an open select stays while it stays a button, and goes when it becomes a list box" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            try withHands(kept);
        }
    }.run);
}
