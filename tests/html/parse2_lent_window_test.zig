//! parse2 (GitHub #889): whose Window the first page of a frame or a popup gets.
//!
//! HTML's "create and initialize a Document object" step 6 keeps the Window of an initial about:blank for the next document of
//! its origin, however long the frame has been there. Chrome 160, Firefox 162 and Safari 27.3 keep it for a frame, and for a
//! popup, on its way to its first page alone: one that stayed at about:blank, its load over, gives the next page a Window of
//! its own, as any page does. So the globals and listeners that a script gave the about:blank are not in the page that comes
//! after it, and a `const` of one is no redeclaration of the other's. WPT's window-reuse.tentative.html says both of a popup.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const settle = @import("loop_settle.zig").settle;
const onFreshThread = @import("edges_node_holders_helpers.zig").onFreshThread;

const Page = struct {
    browser: *browser_mod.Browser,

    fn open() !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "http://parse2-window.test/" });
        try settle(browser);
        const self: Page = .{ .browser = browser };
        // A page of this page's origin, and what a script leaves in the Window of an about:blank.
        try self.run(
            \\globalThis.next = URL.createObjectURL(new Blob(["<!doctype html><script>const mine = 'the page'; globalThis.said = mine;</script>"], { type: 'text/html' }));
            \\globalThis.leave = (w) => {
            \\  w.document.documentElement.append(Object.assign(w.document.createElement('script'), { textContent: "const mine = 'the about:blank'; globalThis.left = mine;" }));
            \\  globalThis.heard = 0;
            \\  w.addEventListener('load', () => heard++);
            \\  globalThis.realm = w.Object;
            \\};
            \\globalThis.found = (w) => [w.left, w.said, heard, w.Object === realm].join('|');
        );
        return self;
    }

    fn run(self: Page, source: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        page.runScript(source) catch |err| {
            std.debug.print("script failed: {s}\n", .{source});
            return err;
        };
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        const got = try page.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }
};

const a_window_of_its_own = "|the page|0|false";
/// The about:blank's Window: what was left is there, its listener hears the page's load, and the page's `const` is the second.
const the_about_blanks = "the about:blank||1|true";

fn stayed() !void {
    const page = try Page.open();
    defer page.browser.deinit();
    inline for (.{ "undefined", "'about:blank'" }) |first| {
        inline for (.{
            .{ "f.src = next", a_window_of_its_own },
            .{ "f.contentWindow.location = next", a_window_of_its_own },
            .{ "f.srcdoc = \"<script>const mine = 'the page'; globalThis.said = mine;</script>\"", a_window_of_its_own },
            .{ "f.src = 'about:blank?again'", "||0|false" },
        }) |then| {
            errdefer std.debug.print("first {s}, then {s}\n", .{ first, then[0] });
            try page.run("globalThis.f = document.createElement('iframe'); if (" ++ first ++ " !== undefined) f.src = " ++ first ++ "; document.body.append(f); leave(f.contentWindow);");
            try page.run(then[0]);
            try settle(page.browser);
            try page.expect("found(f.contentWindow)", then[1]);
            try page.run("f.remove();");
        }
    }
}

test "a frame that stayed at about:blank gives its next page a Window of its own" {
    try onFreshThread(stayed);
}

fn onItsWay() !void {
    const page = try Page.open();
    defer page.browser.deinit();
    try page.run("globalThis.f = document.createElement('iframe'); f.src = next; document.body.append(f); leave(f.contentWindow);");
    try settle(page.browser);
    try page.expect("found(f.contentWindow)", the_about_blanks);
}

test "a frame on its way to its first page has one Window for its about:blank and the page" {
    try onFreshThread(onItsWay);
}

fn popups() !void {
    const page = try Page.open();
    defer page.browser.deinit();
    inline for (.{ "", "'about:blank'" }) |url| {
        errdefer std.debug.print("window.open({s})\n", .{url});
        try page.run("globalThis.w = window.open(" ++ url ++ "); leave(w); w.location = next;");
        try settle(page.browser);
        try page.expect("found(w)", a_window_of_its_own);
        try page.run("w.close();");
        try settle(page.browser);
    }
    try page.run("globalThis.w = window.open(next); leave(w);");
    try settle(page.browser);
    try page.expect("found(w)", the_about_blanks);
    try page.run("w.close();");
    try settle(page.browser);
}

test "a popup that stayed at about:blank gives its next page a Window of its own, and one on its way keeps it" {
    try onFreshThread(popups);
}
