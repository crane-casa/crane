//! What a page hears when the focus goes into its frame and comes out again (GitHub #1078): blur
//! and focus at its window, and nothing at the frame's element. By the letter of HTML's focus
//! update steps it is the other way round, and a page that asks at its window whether a click went
//! into an embedded video was never told.
//!
//! The rows are Chrome 160's and Firefox 162's on Linux, which agree but for frame.focus(), where
//! they are Firefox's (wpt-results/lanes/str652/fields-evidence/framefocus.txt).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const setup =
    \\document.body.innerHTML = '<button id=button>b</button><input id=before><iframe id=frame></iframe><button id=after>a</button><p id=plain>text</p>';
    \\globalThis.F = frame.contentWindow;
    \\F.document.body.innerHTML = '<input id=inside><p id=words>text</p>';
    \\globalThis.said = [];
    \\for (const [name, window_] of [['page', window], ['frame', F]]) for (const type of ['focus', 'blur', 'focusin', 'focusout'])
    \\  window_.addEventListener(type, e => said.push(`${name}: ${type} ${e.target === window_ ? 'window' : e.target.id}${e.relatedTarget ? ` and ${e.relatedTarget.id}` : ''}`), true);
    \\globalThis.heard = () => said.splice(0).filter(line => !/focus(in|out)/.test(line)).join('; ');
;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},
    keyboard: user_input.Keyboard = .{},

    fn document(self: *const Hand) *runtime.Instance {
        return self.page.browser.current_context.?.document_instance.?;
    }

    fn click(self: *Hand, comptime in_frame: bool, id: []const u8) !void {
        const frame = (try interfaces.Document.call_getElementById(self.document(), runtime.DOMString.initInterned("frame"))).?;
        const document_ = if (in_frame) (try interfaces.HTMLIFrameElement.get_contentDocument(frame)).? else self.document();
        const element = (try interfaces.Document.call_getElementById(document_, runtime.DOMString.initInterned(id))).?;
        user_input.pointerMove(&self.mouse, element, .{});
        user_input.pointerDown(&self.mouse, 0, .{});
        user_input.pointerUp(&self.mouse, 0, .{});
    }

    fn tab(self: *Hand, back: bool) !void {
        const key: user_input.Key = .{ .key = "Tab", .code = "Tab", .key_code = 9 };
        user_input.keyDown(&self.keyboard, self.document(), key, .{ .shift = back });
        user_input.keyUp(&self.keyboard, self.document(), key, .{ .shift = back });
    }

    fn heard(self: *Hand, expected: []const u8) !void {
        try self.page.settle();
        const got = try self.page.evaluate("heard()");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

test "the focus that goes into a frame leaves the page's window, and comes back to it, by the mouse, by script and by the Tab key" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand: Hand = .{ .page = try helpers.Page.open() };
            defer hand.page.close();
            try hand.page.run(setup);
            try hand.page.run("button.focus(); heard()");
            try hand.click(true, "inside");
            try hand.heard("page: blur button; page: blur window; frame: focus window; frame: focus inside");
            try hand.click(true, "words");
            try hand.heard("frame: blur inside");
            try hand.click(false, "before");
            try hand.heard("frame: blur window; page: focus window; page: focus before");
            try hand.click(true, "words");
            try hand.heard("page: blur before; page: blur window; frame: focus window");
            try hand.click(false, "plain");
            try hand.heard("frame: blur window; page: focus window");
            for ([_][2][]const u8{
                .{ "F.focus()", "page: blur window; frame: focus window" },
                .{ "before.focus()", "frame: blur window; page: focus window; page: focus before" },
                .{ "frame.focus()", "page: blur before; page: blur window; frame: focus window" },
                .{ "frame.blur()", "frame: blur window; page: focus window" },
                .{ "before.focus()", "page: focus before" },
                // In one page the two still know each other.
                .{ "button.focus()", "page: blur before and button; page: focus button and before" },
                .{ "before.focus()", "page: blur button and before; page: focus before and button" },
            }) |row| {
                errdefer std.debug.print("{s}\n", .{row[0]});
                try hand.page.run(row[0]);
                try hand.heard(row[1]);
            }
            try hand.tab(false);
            try hand.heard("page: blur before; page: blur window; frame: focus window; frame: focus inside");
            try hand.tab(true);
            try hand.heard("frame: blur inside; frame: blur window; page: focus window; page: focus before");
        }
    }.run);
}

test "from one frame to its neighbour, and to one inside it, the page around them hears nothing" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand: Hand = .{ .page = try helpers.Page.open() };
            defer hand.page.close();
            try hand.page.run(setup);
            try hand.page.run(
                \\after.outerHTML = '<iframe id=other></iframe>'; globalThis.O = other.contentWindow; O.document.body.innerHTML = '<input id=there>';
                \\F.document.body.append(Object.assign(F.document.createElement('iframe'), { id: 'deep' })); globalThis.D = F.document.getElementById('deep').contentWindow; D.document.body.innerHTML = '<input id=deepest>';
                \\for (const [name, w] of [['other', O], ['deep', D]]) for (const type of ['focus', 'blur']) w.addEventListener(type, e => said.push(`${name}: ${type} ${e.target === w ? 'window' : e.target.id}`), true);
                \\F.document.getElementById('inside').focus(); heard()
            );
            try hand.page.run("O.document.getElementById('there').focus()");
            try hand.heard("frame: blur inside; frame: blur window; other: focus window; other: focus there");
            try hand.page.run("D.document.getElementById('deepest').focus()");
            try hand.heard("other: blur there; other: blur window; deep: focus window; deep: focus deepest");
            try hand.page.run("F.document.getElementById('inside').focus()");
            try hand.heard("deep: blur deepest; deep: blur window; frame: focus window; frame: focus inside");
        }
    }.run);
}
