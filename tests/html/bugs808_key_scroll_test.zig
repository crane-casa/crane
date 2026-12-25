//! What a key scrolls that nothing else took (GitHub #989): the page that has the focus, a frame's before the one around it. How far
//! is Chrome 159's, asked over CDP: 40 px for an arrow, 560 of 600 for a page.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const Page = struct {
    page: helpers.Page,

    fn open(source: []const u8) !Page {
        const self: Page = .{ .page = try helpers.Page.open() };
        errdefer self.page.close();
        try self.page.run(source);
        return self;
    }

    fn press(self: Page, name: []const u8, modifiers: user_input.Modifiers) !void {
        const document = (self.page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        var keyboard: user_input.Keyboard = .{};
        const key: user_input.Key = .{ .key = name, .code = if (std.mem.eql(u8, name, " ")) "Space" else name, .text = if (std.mem.eql(u8, name, " ")) " " else null };
        user_input.keyDown(&keyboard, document, key, modifiers);
        user_input.keyUp(&keyboard, document, key, modifiers);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

/// A page of 3,000 by 5,000 px in a viewport of 1,024 by 768, `#x` its first element.
fn tall(comptime first: []const u8) []const u8 {
    return "document.body.style.margin = 0; document.body.innerHTML = `" ++ first ++ "<div style='width:3000px;height:5000px'></div>`;" ++
        "globalThis.at = () => scrollX + ' ' + scrollY; globalThis.x = document.getElementById('x');";
}

fn pageScrolls() !void {
    const p = try Page.open(tall(""));
    defer p.page.close();
    const Case = struct { []const u8, user_input.Modifiers, []const u8 };
    const cases = [_]Case{
        // All but 40 px of 768; seven eighths of a viewport that is lower than 320.
        .{ "PageDown", .{}, "0 728" },             .{ "PageDown", .{}, "0 1456" },            .{ "PageUp", .{}, "0 728" },
        .{ " ", .{}, "0 1456" },                   .{ " ", .{ .shift = true }, "0 728" },     .{ "ArrowDown", .{}, "0 768" },
        .{ "ArrowUp", .{}, "0 728" },              .{ "ArrowRight", .{}, "40 728" },          .{ "End", .{}, "40 4232" },
        .{ "PageDown", .{}, "40 4232" },           .{ "Home", .{}, "40 0" },                  .{ "ArrowLeft", .{}, "0 0" },
        .{ "End", .{ .ctrl = true }, "0 4232" },   .{ "Home", .{ .ctrl = true }, "0 0" },
        // Some other command.
            .{ "PageDown", .{ .shift = true }, "0 0" },
        .{ "PageDown", .{ .ctrl = true }, "0 0" }, .{ "ArrowDown", .{ .alt = true }, "0 0" }, .{ "ArrowDown", .{ .ctrl = true }, "0 0" },
        .{ "End", .{ .shift = true }, "0 0" },     .{ " ", .{ .ctrl = true }, "0 0" },        .{ "End", .{ .meta = true }, "0 0" },
        .{ "a", .{}, "0 0" },                      .{ "Escape", .{}, "0 0" },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}: {s}\n", .{ i, case[0] });
        try p.press(case[0], case[1]);
        try p.expect("at()", case[2]);
    }
    // The page's own events come as for any scroll, and it may keep the key.
    try p.page.run("globalThis.seen = []; for (const type of ['keydown', 'scroll']) document.addEventListener(type, e => seen.push(type + ' ' + scrollY));");
    try p.press("PageDown", .{});
    try p.page.settle();
    try p.expect("seen.splice(0).join()", "keydown 0,scroll 728");
    try p.page.run("scrollTo(0, 0); addEventListener('keydown', e => { if (e.key != ' ') e.preventDefault(); }); addEventListener('keypress', e => e.preventDefault());");
    try p.press("PageDown", .{});
    try p.press(" ", .{});
    try p.expect("at()", "0 0");
}

test "the arrows, PageUp, PageDown, Home, End and Space scroll the page" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(pageScrolls);
}

fn others() !void {
    // (Below what the page is scrolled by, for a key that a text takes brings its line into view: GitHub #1137.)
    const p = try Page.open(tall("<div style='height:600px'></div><a id=link href='#'>a</a><button id=button>b</button><input id=box type=checkbox><input id=radio type=radio name=r><input type=radio name=r id=second>" ++
        "<input id=text value=abc><textarea id=area>a</textarea><input id=slider type=range><select id=select><option>a<option>b</select>" ++
        "<div id=host contenteditable>ab</div><details><summary id=summary>s</summary></details><div id=plain tabindex=0>p</div><input id=day type=date>"));
    defer p.page.close();
    try p.page.run(
        \\globalThis.log = []; addEventListener('click', e => { log.push(e.target.id); e.preventDefault(); });
        \\globalThis.focused = id => { log.length = 0; document.getElementById(id).focus({ preventScroll: true }); scrollTo(0, 500); };
        \\globalThis.moved = () => [scrollX, scrollY - 500].join(' ') + (log.length ? ' ' + log.join() : '');
    );
    const Case = struct { []const u8, []const u8, []const u8 };
    const cases = [_]Case{
        .{ "link", "ArrowDown", "0 40" },        .{ "link", " ", "0 728" },          .{ "plain", "PageUp", "0 -500" },
        // A control takes Space, and the page the others.
        .{ "button", " ", "0 0 button" },        .{ "button", "ArrowDown", "0 40" }, .{ "box", " ", "0 0 box" },
        .{ "box", "PageDown", "0 728" },         .{ "summary", " ", "0 0 summary" }, .{ "summary", "ArrowUp", "0 -40" },
        .{ "radio", "ArrowDown", "0 0 second" }, .{ "radio", "PageDown", "0 728" },
        // One where it writes, or that goes by keys, takes them all, but for the pages of a text of one
        // line (GitHub #1036).
         .{ "text", " ", "0 0" },
        .{ "text", "PageDown", "0 728" },        .{ "area", "ArrowDown", "0 0" },    .{ "area", "PageDown", "0 728" },
        .{ "slider", "PageDown", "0 0" },        .{ "slider", "ArrowUp", "0 0" },    .{ "host", "PageDown", "0 0" },
        .{ "host", "ArrowDown", "0 0" },         .{ "select", "ArrowDown", "0 0" },  .{ "day", "ArrowUp", "0 0" },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s} with {s}\n", .{ case[1], case[0] });
        const source = try std.fmt.allocPrint(testing.allocator, "focused('{s}')", .{case[0]});
        defer testing.allocator.free(source);
        try p.page.run(source);
        try p.press(case[1], .{});
        try p.expect("moved()", case[2]);
    }
}

test "a control, a field and an editing host keep the keys that are theirs" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(others);
}

fn frames() !void {
    const p = try Page.open(comptime tall("<iframe id=x style='display:block;border:0;width:300px;height:200px'></iframe>") ++
        \\ const inner = x.contentDocument; inner.body.style.margin = 0; inner.body.innerHTML = '<div style="width:500px;height:350px"></div>'; x.contentWindow.focus();
        \\ globalThis.both = () => x.contentWindow.scrollX + ' ' + x.contentWindow.scrollY + ' ' + at();
    );
    defer p.page.close();
    // 175 of 200, but there are 150; then the page around it goes on.
    try p.press("PageDown", .{});
    try p.expect("both()", "0 150 0 0");
    try p.press("PageDown", .{});
    try p.expect("both()", "0 150 0 728");
    try p.press("ArrowUp", .{});
    try p.expect("both()", "0 110 0 728");
    try p.page.run("x.contentWindow.scrollTo(0, 150); globalThis.root = x.contentDocument.documentElement; root.style.overscrollBehavior = 'contain'");
    try p.press("ArrowDown", .{});
    try p.expect("both()", "0 150 0 728");
    // Seven eighths of a low one.
    try p.page.run("x.contentWindow.scrollTo(0, 0); x.contentDocument.body.firstChild.style.height = '900px'");
    try p.press("PageDown", .{});
    try p.expect("both()", "0 175 0 728");
    // What only a script may scroll, and one whose pages go to the side.
    try p.page.run("root.style.overflow = 'hidden'");
    try p.press("PageUp", .{});
    try p.expect("both()", "0 175 0 728");
    try p.page.run("root.style.overflow = ''; x.contentWindow.scrollTo(0, 0); root.style.writingMode = 'vertical-lr'");
    try p.press("PageDown", .{});
    try p.expect("both()", "200 0 0 728");
}

test "a key scrolls the frame that has the focus, and at its end the page around it" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(frames);
}
