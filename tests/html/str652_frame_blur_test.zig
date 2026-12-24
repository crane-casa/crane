//! Who has the keys when an element of a page in a frame gives up the focus (GitHub #1031): they
//! went to the page around the frame, and the shortcuts of the frame's own page were dead until
//! the user clicked into it again.
//!
//! Chrome 160 and Firefox 162 on Linux: wpt-results/lanes/str652/fields-evidence/focusrest.txt.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

/// A page with a frame, #middle, that has a button and a frame of its own, #inner, with a
/// button. What each page hears of the focus and of keys is in `said`, by the page's name.
const pages =
    \\document.body.innerHTML = '<button id=button>top</button><iframe id=middle></iframe>';
    \\globalThis.said = [];
    \\globalThis.listen = (name, window) => { for (const type of ['focus', 'blur', 'keydown']) window.addEventListener(type, e => said.push(`${name}: ${type} ${e.target === window ? 'window' : e.target.id || e.target.nodeName}`), true); };
    \\globalThis.M = middle.contentWindow;
    \\M.document.body.innerHTML = '<button id=button>middle</button><iframe id=inner></iframe>';
    \\globalThis.I = M.document.getElementById('inner').contentWindow;
    \\I.document.body.innerHTML = '<button id=button>inner</button>';
    \\listen('top', window); listen('middle', M); listen('inner', I);
    \\globalThis.heard = () => said.splice(0).join('; ');
    \\globalThis.active = () => [window, M, I].map(w => (e => e.id || e.nodeName)(w.document.activeElement) + (w.document.hasFocus() ? '+' : '-')).join(' ');
;

const Hand = struct {
    page: helpers.Page,
    keyboard: user_input.Keyboard = .{},

    fn open() !Hand {
        const page = try helpers.Page.open();
        errdefer page.close();
        try page.run(pages);
        return .{ .page = page };
    }

    fn document(self: *const Hand) *runtime.Instance {
        return self.page.browser.current_context.?.document_instance.?;
    }

    fn key(self: *Hand) !void {
        const x: user_input.Key = .{ .key = "x", .code = "KeyX", .key_code = 88, .text = "x" };
        user_input.keyDown(&self.keyboard, self.document(), x, .{});
        user_input.keyUp(&self.keyboard, self.document(), x, .{});
        try self.page.settle();
    }

    fn expect(self: *const Hand, expected: []const u8, comptime question: []const u8) !void {
        const got = try self.page.evaluate(question);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

test "the page in a frame keeps the keys when its element gives up the focus" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try Hand.open();
            defer hand.page.close();
            try hand.page.run("I.button.focus(); heard()");
            try hand.expect("middle+ inner+ button+", "active()");
            try hand.page.run("I.button.blur()");
            try hand.expect("inner: blur button", "heard()");
            try hand.expect("middle+ inner+ BODY+", "active()");
            try hand.key();
            try hand.expect("inner: keydown BODY", "heard()");
            // One frame further out, from the script of the page around it.
            try hand.page.run("M.button.focus(); heard(); M.button.blur()");
            try hand.expect("middle: blur button", "heard()");
            try hand.expect("middle+ BODY+ BODY-", "active()");
            try hand.key();
            try hand.expect("middle: keydown BODY", "heard()");
        }
    }.run);
}

test "a page that takes the focus from its frame has the keys itself" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try Hand.open();
            defer hand.page.close();
            try hand.page.run("I.button.focus(); heard(); M.document.getElementById('inner').blur(); heard()");
            try hand.expect("middle+ BODY+ BODY-", "active()");
            try hand.key();
            try hand.expect("middle: keydown BODY", "heard()");
            try hand.page.run("I.button.focus(); middle.blur(); heard()");
            try hand.expect("BODY+ BODY- BODY-", "active()");
            try hand.key();
            try hand.expect("top: keydown BODY", "heard()");
            // The top page's own element, as ever.
            try hand.page.run("button.focus(); heard(); button.blur()");
            try hand.expect("top: blur button", "heard()");
            try hand.expect("BODY+ BODY- BODY-", "active()");
        }
    }.run);
}

test "the same is so in a tab that has no system focus, where nobody hears of it" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try Hand.open();
            defer hand.page.close();
            html.focus.setSystemFocus(hand.page.browser.current_context.?.browsing_context.?, false);
            try hand.page.settle();
            try hand.page.run("I.button.focus(); I.button.blur()");
            try hand.expect("middle- inner- BODY-", "active()");
            try hand.key();
            try hand.expect("inner: keydown BODY", "said.filter(line => line.includes('keydown')).join('; ')");
            try hand.page.run("heard(); I.button.focus(); M.document.getElementById('inner').blur()");
            try hand.expect("middle- BODY- BODY-", "active()");
        }
    }.run);
}
