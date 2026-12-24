//! What the wheel and a key scroll where an element has a scrolling box of its own (CSSOM View 13; CSS Overscroll Behavior 1; GitHub
//! #640): the one under the pointer or around the focus, then those around it, then the page. The values are Chrome 159's, asked over
//! CDP: a turn or a key goes whole to one of them.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

/// show(style): `#i`, of 100 by 100 px with 300 px of contents, in `#o`, of 300 by 300 with 920 by 1,020, on a page of 3,000.
const script =
    \\document.head.innerHTML = '<style>body{margin:0;height:3000px}</style>';
    \\const id = name => document.getElementById(name);
    \\globalThis.show = (style = '') => { scrollTo(0, 0);
    \\  document.body.innerHTML = `<div id=o style="width:300px;height:300px;overflow:auto"><div style="height:20px"></div><div id=i style="width:100px;height:100px;overflow:auto;${style}"><p id=c tabindex=0 style="margin:0;height:300px;width:100px"><b id=b>text</b></p></div><div style="height:900px;width:900px"></div></div>`; };
    \\globalThis.where = () => [id('i').scrollLeft, id('i').scrollTop, id('o').scrollLeft, id('o').scrollTop, scrollX, scrollY].join();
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

    fn at(self: *Page, x: f64, y: f64) !*runtime.Instance {
        const top = try self.document();
        self.mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(top)).?), .x = x, .y = y, .from_viewport = true });
        return pointer_point.elementAt(top, .{ .x = x, .y = y }) orelse error.NothingThere;
    }

    fn turn(self: *Page, x: f64, y: f64) !void {
        _ = user_input.wheel(&self.mouse, try self.at(50, 70), .{ .x = x, .y = y }, .{});
    }

    fn click(self: *Page, x: f64, y: f64) !void {
        user_input.pointerMove(&self.mouse, try self.at(x, y), .{});
        user_input.pointerDown(&self.mouse, 0, .{});
        user_input.pointerUp(&self.mouse, 0, .{});
    }

    fn key(self: *const Page, name: []const u8, modifiers: user_input.Modifiers) !void {
        var keyboard: user_input.Keyboard = .{};
        const pressed: user_input.Key = .{ .key = name, .code = if (std.mem.eql(u8, name, " ")) "Space" else name, .text = if (std.mem.eql(u8, name, " ")) " " else null };
        user_input.keyDown(&keyboard, try self.document(), pressed, modifiers);
        user_input.keyUp(&keyboard, try self.document(), pressed, modifiers);
    }

    fn expect(self: *const Page, source: []const u8, expected: []const u8) !void {
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

fn turns() !void {
    var p = try Page.open();
    defer p.page.close();
    const Case = struct { []const u8, []const [2]f64, []const u8 };
    const cases = [_]Case{
        .{ "show()", &.{.{ 0, 50 }}, "0,50,0,0,0,0" },
        // To its end, and the next turn to the one around it; what is left of a turn is nobody's.
        .{ "show()", &.{ .{ 0, 50 }, .{ 0, 300 } }, "0,200,0,0,0,0" },
        .{ "show()", &.{ .{ 0, 300 }, .{ 0, 60 } }, "0,200,0,60,0,0" },
        .{ "show()", &.{ .{ 0, 300 }, .{ 0, 9000 }, .{ 0, 30 } }, "0,200,0,720,0,30" },
        // Across, where it has nothing to show, the one around it goes; down and across at once it goes down.
        .{ "show()", &.{.{ 40, 0 }}, "0,0,40,0,0,0" },
        .{ "show()", &.{.{ 30, 30 }}, "0,30,0,0,0,0" },
        // One that only a script scrolls, and one that keeps its turns.
        .{ "show('overflow:hidden')", &.{.{ 0, 50 }}, "0,0,0,50,0,0" },
        .{ "show('overflow-x:hidden')", &.{.{ 0, 50 }}, "0,50,0,0,0,0" },
        .{ "show('overscroll-behavior:contain')", &.{ .{ 0, 900 }, .{ 0, 50 }, .{ 40, 0 } }, "0,200,0,0,0,0" },
        // What is fixed to the viewport is not in the box around it.
        .{ "show('position:fixed;top:20px')", &.{ .{ 0, 900 }, .{ 0, 50 } }, "0,200,0,0,0,50" },
        // The page keeps a turn, or takes the element out.
        .{ "show(); id('i').addEventListener('wheel', e => e.preventDefault(), { passive: false })", &.{.{ 0, 50 }}, "0,0,0,0,0,0" },
    };
    for (cases) |case| {
        const source, const by, const expected = case;
        errdefer std.debug.print("{s}\n", .{source});
        try p.page.run(source);
        for (by) |turn| try p.turn(turn[0], turn[1]);
        try p.expect("where()", expected);
    }
    try p.page.run("show(); id('i').addEventListener('wheel', e => id('c').remove())");
    try p.turn(0, 50);
    try p.expect("where()", "0,0,0,0,0,50");
}

test "the wheel scrolls the scroll container under the pointer, and at its end the one around it" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(turns);
}

fn keys() !void {
    var p = try Page.open();
    defer p.page.close();
    const Case = struct { []const u8, []const []const u8, []const u8 };
    const cases = [_]Case{
        .{ "", &.{"ArrowDown"}, "0,40,0,0,0,0" },
        .{ "", &.{ "ArrowDown", "ArrowDown", "ArrowUp" }, "0,40,0,0,0,0" },
        // Seven eighths of 100, in whole pixels.
        .{ "", &.{"PageDown"}, "0,87,0,0,0,0" },
        .{ "", &.{ " ", " " }, "0,174,0,0,0,0" },
        .{ "", &.{"End"}, "0,200,0,0,0,0" },
        .{ "", &.{ "End", "End", "Home" }, "0,0,0,720,0,0" },
        .{ "id('i').scrollTop = 200", &.{"ArrowDown"}, "0,200,0,40,0,0" },
        .{ "id('i').style.overflow = 'hidden'", &.{"ArrowDown"}, "0,0,0,40,0,0" },
        .{ "", &.{"ArrowRight"}, "0,0,40,0,0,0" },
    };
    for (cases) |case| {
        const source, const pressed, const expected = case;
        errdefer std.debug.print("{s} {s}\n", .{ source, pressed[pressed.len - 1] });
        try p.page.run("show(); id('c').focus({ preventScroll: true })");
        try p.page.run(source);
        for (pressed) |name| try p.key(name, .{});
        try p.expect("where()", expected);
    }
    // With the focus on the page: what was pressed last.
    try p.page.run("show(); id('c').removeAttribute('tabindex'); document.activeElement.blur()");
    try p.key("ArrowDown", .{});
    try p.expect("where()", "0,0,0,0,0,40");
    try p.page.run("scrollTo(0, 0)");
    try p.click(10, 30);
    try p.key("ArrowDown", .{});
    try p.expect("where()", "0,40,0,0,0,0");
    try p.page.run("id('i').remove()");
    try p.key("ArrowDown", .{});
    try p.expect("id('o').scrollTop + ' ' + scrollY", "40 0");
}

test "a key scrolls the scroll container that the focus is in, or that was pressed last" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(keys);
}

fn tabs() !void {
    var p = try Page.open();
    defer p.page.close();
    try p.page.run(
        \\scrollTo(0, 0); document.body.innerHTML = '<style>#n>*{display:block;margin:0;height:20px}</style><div id=n><button id=a>a</button><p id=p>text</p><button id=b>b</button><p id=q>text</p><button id=c>c</button></div>';
        \\globalThis.has = () => document.activeElement.id || document.activeElement.localName;
    );
    const press = struct {
        fn at(page: *Page, y: f64, modifiers: user_input.Modifiers, expected: []const u8) !void {
            try page.click(5, y);
            try page.key("Tab", modifiers);
            try page.expect("has()", expected);
        }
    };
    try press.at(&p, 25, .{}, "b");
    try press.at(&p, 65, .{}, "c");
    try press.at(&p, 65, .{ .shift = true }, "b");
    // It is gone: from where it was.
    try p.click(5, 25);
    try p.page.run("p.remove()");
    try p.key("Tab", .{});
    try p.expect("has()", "b");
    // The press takes the focus from another, and the page may keep that.
    try p.page.run("a.focus()");
    try p.click(5, 45);
    try p.expect("has()", "body");
    try p.key("Tab", .{});
    try p.expect("has()", "c");
    try p.page.run("q.addEventListener('mousedown', e => e.preventDefault()); a.focus()");
    try p.click(5, 45);
    try p.key("Tab", .{});
    try p.expect("has()", "b");
}

test "Tab goes on from what was pressed last" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(tabs);
}
