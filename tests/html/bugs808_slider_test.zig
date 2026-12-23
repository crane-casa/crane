//! What the user does to a slider (HTML 4.10.5.1.13, 4.10.5.5; GitHub #997): its keys, a press on its track and a drag of its thumb.
//! The values and the order of the events are Chrome 159's, asked over CDP.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// show(attributes, style): `#t`, a slider 129 px long at the corner of the page. said(): its events, and its value.
const script =
    \\document.body.style.margin = 0;
    \\globalThis.show = (attributes, style = '') => {
    \\  document.body.innerHTML = `<input id=t type=range style="margin:0;width:129px;${style}" ${attributes}><p id=p style="height:300px"></p>`;
    \\  globalThis.log = [];
    \\  for (const kind of ['input', 'change', 'click', 'mousedown', 'mouseup', 'focus']) t.addEventListener(kind, e => log.push(kind + ' ' + t.value));
    \\};
    \\globalThis.said = () => [...log.splice(0), t.value].join(', ');
;

const Page = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},

    fn open() !Page {
        const self: Page = .{ .page = try helpers.Page.open() };
        errdefer self.page.close();
        try self.page.run(script);
        return self;
    }

    fn document(self: *const Page) !*runtime.Instance {
        return (self.page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
    }

    fn show(self: *const Page, comptime source: []const u8) !void {
        try self.page.run("show(" ++ source ++ ")");
    }

    fn at(self: *Page, x: f64, y: f64) !*runtime.Instance {
        const top = try self.document();
        self.mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(top)).?), .x = x, .y = y, .from_viewport = true });
        return pointer_point.elementAt(top, .{ .x = x, .y = y }) orelse error.NothingThere;
    }

    fn move(self: *Page, x: f64, y: f64) !void {
        user_input.pointerMove(&self.mouse, try self.at(x, y), .{});
    }

    fn press(self: *Page, x: f64, y: f64) !void {
        try self.move(x, y);
        user_input.pointerDown(&self.mouse, 0, .{});
    }

    fn click(self: *Page, x: f64, y: f64) !void {
        try self.press(x, y);
        user_input.pointerUp(&self.mouse, 0, .{});
    }

    fn key(self: *const Page, name: []const u8) !void {
        var keyboard: user_input.Keyboard = .{};
        user_input.keyDown(&keyboard, try self.document(), .{ .key = name, .code = name }, .{});
        user_input.keyUp(&keyboard, try self.document(), .{ .key = name, .code = name }, .{});
    }

    fn expect(self: *const Page, source: []const u8, expected: []const u8) !void {
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

fn keys() !void {
    const p = try Page.open();
    defer p.page.close();
    const names = [_][]const u8{ "ArrowRight", "ArrowLeft", "ArrowUp", "ArrowDown", "PageUp", "PageDown", "Home", "End" };
    // The value after each key, from the first one.
    const cases = [_]struct { []const u8, [names.len][]const u8 }{
        .{ "'value=30'", .{ "31", "29", "31", "29", "40", "20", "0", "100" } },
        .{ "'value=30 dir=rtl'", .{ "29", "31", "31", "29", "40", "20", "0", "100" } },
        .{ "'value=30', 'writing-mode:vertical-lr'", .{ "31", "29", "29", "31", "40", "20", "0", "100" } },
        .{ "'value=30', 'writing-mode:vertical-lr;direction:rtl'", .{ "31", "29", "31", "29", "40", "20", "0", "100" } },
        .{ "'min=1 max=50 step=7 value=22'", .{ "29", "15", "29", "15", "29", "15", "1", "50" } },
        .{ "'min=0 max=1 step=any value=.5'", .{ "0.51", "0.49", "0.51", "0.49", "0.6", "0.4", "0", "1" } },
        .{ "'step=25 value=50'", .{ "75", "25", "75", "25", "75", "25", "0", "100" } },
        .{ "'value=100'", .{ "100", "99", "100", "99", "100", "90", "0", "100" } },
        .{ "'min=50 max=10'", .{ "50", "50", "50", "50", "50", "50", "50", "50" } },
        .{ "'value=30 readonly'", .{ "31", "29", "31", "29", "40", "20", "0", "100" } },
    };
    for (cases) |case| for (names, case[1]) |name, value| {
        errdefer std.debug.print("{s} {s}\n", .{ case[0], name });
        const source = try std.fmt.allocPrint(testing.allocator, "show({s}); t.focus(); globalThis.first = t.value; log.length = 0", .{case[0]});
        defer testing.allocator.free(source);
        try p.page.run(source);
        try p.key(name);
        const expected = try std.fmt.allocPrint(testing.allocator, "{s} true", .{value});
        defer testing.allocator.free(expected);
        // An event of each kind where the value is another, none where it is not.
        try p.expect("t.value + ' ' + (log.join() === (t.value === first ? '' : `input ${t.value},change ${t.value}`))", expected);
    };
    try p.show("'value=30'");
    try p.page.run("t.focus(); t.addEventListener('keydown', e => e.preventDefault()); log.length = 0");
    try p.key("ArrowRight");
    try p.expect("said()", "30");
}

test "the arrows, PageUp, PageDown, Home and End move a slider" {
    try helpers.onFreshThread(keys);
}

fn presses() !void {
    var p = try Page.open();
    defer p.page.close();
    // The middle of the thumb, 16 px long, goes there.
    inline for (.{ .{ 0, "0" }, .{ 8, "0" }, .{ 9, "1" }, .{ 20, "11" }, .{ 64, "50" }, .{ 100, "81" }, .{ 120, "99" }, .{ 121, "100" }, .{ 128, "100" } }) |case| {
        errdefer std.debug.print("at {d}\n", .{case[0]});
        try p.show("'value=30'");
        try p.click(case[0], 8);
        const v = case[1];
        try p.expect("said()", "mousedown 30, input " ++ v ++ ", focus " ++ v ++ ", mouseup " ++ v ++ ", change " ++ v ++ ", click " ++ v ++ ", " ++ v);
    }
    // On the thumb, nothing moves.
    try p.show("'value=30'");
    try p.click(45, 8);
    try p.expect("said()", "mousedown 30, focus 30, mouseup 30, click 30, 30");
    inline for (.{
        .{ "'value=30', 'direction:rtl'", 20, 8, "89" },
        .{ "'min=10 max=20 step=3 value=10', 'width:116px'", 58, 8, "16" },
        .{ "'min=10 max=20 step=3 value=10', 'width:116px'", 115, 8, "19" },
        .{ "'min=0 max=1 step=any', 'width:116px'", 33, 8, "0.25" },
        .{ "'value=30', 'box-sizing:border-box;padding:0 20px;border:5px solid'", 89, 8, "89" },
        .{ "'value=30', 'writing-mode:vertical-lr;width:16px;height:129px'", 8, 20, "11" },
        .{ "'value=30', 'writing-mode:vertical-lr;direction:rtl;width:16px;height:129px'", 8, 20, "89" },
        // The page's own, and one that takes nothing.
        .{ "'value=30 onmousedown=\"event.preventDefault()\"'", 64, 8, "30" },
        .{ "'value=30 onpointerdown=\"event.preventDefault()\"'", 64, 8, "30" },
        .{ "'value=30 disabled'", 64, 8, "30" },
    }) |case| {
        errdefer std.debug.print("{s} at {d}, {d}\n", .{ case[0], case[1], case[2] });
        try p.show(case[0]);
        try p.click(case[1], case[2]);
        try p.expect("t.value", case[3]);
    }
    // The other button.
    try p.show("'value=30'");
    try p.move(64, 8);
    user_input.pointerDown(&p.mouse, 2, .{});
    user_input.pointerUp(&p.mouse, 2, .{});
    try p.expect("t.value", "30");
}

test "a press on a slider's track moves it there" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(presses);
}

fn drags() !void {
    var p = try Page.open();
    defer p.page.close();
    try p.show("'value=0'");
    try p.press(64, 8);
    try p.expect("said()", "mousedown 0, input 50, focus 50, 50");
    try p.move(75, 8);
    try p.expect("said()", "input 59, 59");
    // Wherever the pointer goes it holds the slider, which has its events.
    try p.move(300, 200);
    try p.expect("said()", "input 100, 100");
    try p.move(310, 200);
    try p.expect("said()", "100");
    user_input.pointerUp(&p.mouse, 0, .{});
    try p.expect("said()", "mouseup 100, change 100, click 100, 100");
    try p.move(20, 8);
    try p.expect("said()", "100");
    // By the thumb, and back to where it was: that is no change.
    try p.show("'value=30'");
    try p.press(45, 8);
    try p.move(56, 8);
    try p.expect("said()", "mousedown 30, focus 30, input 42, 42");
    try p.move(42, 8);
    user_input.pointerUp(&p.mouse, 0, .{});
    try p.expect("said()", "input 30, mouseup 30, click 30, 30");
    // The page may keep the move, and move the slider itself.
    try p.show("'value=30'");
    try p.page.run("t.addEventListener('mousemove', e => { if (held) e.preventDefault(); }); globalThis.held = false;");
    try p.press(45, 8);
    try p.page.run("held = true;");
    try p.move(56, 8);
    try p.page.run("t.value = 70");
    user_input.pointerUp(&p.mouse, 0, .{});
    try p.expect("said()", "mousedown 30, focus 30, mouseup 70, change 70, click 70, 70");
    // One that goes while it is held is held no more.
    try p.show("'value=0'");
    try p.press(64, 8);
    try p.page.run("const gone = t; gone.remove(); globalThis.t = gone; globalThis.hits = []; addEventListener('mousemove', e => hits.push(e.target.id))");
    try p.move(75, 100);
    user_input.pointerUp(&p.mouse, 0, .{});
    try p.expect("hits.join() + ' ' + said()", "p mousedown 0, input 50, focus 50, change 50, 50");
}

test "a slider follows the pointer that holds it, and its change comes when it is let go of" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(drags);
}
