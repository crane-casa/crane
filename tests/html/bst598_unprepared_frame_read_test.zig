//! Lane bst598 (GitHub #598): a script's style read in a frame's document
//! prepares nothing in it when nothing moved, as in a top-level one
//! (bst598_unprepared_read_test.zig). What it reads of its parent - whether
//! its container is being rendered, and the viewport its container's box
//! gives it - is asked at each read (dom.style.engine.frameHolds), so each
//! write to a parent, or a parent's parent, is answered by the next read.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const dom = @import("dom");
const runtime = @import("runtime");

const base_url = "https://bst598-frame.test/page.html";

const markup =
    "<!doctype html><style>.gone { display: none }</style><body style='margin: 0'><div id=box><iframe id=f width=300 height=150></iframe></div>" ++
    "<script>const $ = (id) => document.getElementById(id); const f = $('f'); const fd = f.contentDocument;" ++
    "fd.body.innerHTML = '<style>#c { color: rgb(1, 1, 1) } @media (min-width: 350px) { #c { color: rgb(2, 2, 2) } }</style><div id=c></div><iframe id=g width=200></iframe>';" ++
    "const c = fd.getElementById('c'); const g = fd.getElementById('g'); const e = g.contentDocument.body.appendChild(g.contentDocument.createElement('b')); e.style.color = 'rgb(3, 3, 3)';" ++
    "const color = () => f.contentWindow.getComputedStyle(c).color; const deep = () => getComputedStyle(e).color;</script>";

const Page = struct {
    browser: *Browser,

    fn open() !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(markup, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: *Page) void {
        self.browser.deinit();
    }

    fn expectText(self: *Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        const text = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(text);
        testing.expectEqualStrings(expected, text) catch |err| {
            std.debug.print("  read by {s}\n", .{source});
            return err;
        };
    }

    /// The document `depth` frames down.
    fn framed(self: *Page, depth: usize) !*runtime.Instance {
        const navigables = dom.browser_state.existingNavigablesIn(self.browser.scope) orelse return error.NoNavigables;
        for (navigables.live.items) |context| {
            var above: usize = 0;
            var parent = context.parent;
            while (parent) |p| : (parent = p.parent) above += 1;
            if (above == depth) return @ptrCast(@alignCast(context.active_document orelse return error.NoDocument));
        }
        return error.NoFrame;
    }

    fn unprepared(self: *Page, depth: usize) !usize {
        const engine = dom.style.engine.engineOf(try self.framed(depth)) orelse return error.NoStyleEngine;
        const rare = engine.rare orelse return 0;
        return if (builtin.mode == .debug) rare.unprepared_reads else 0;
    }

    /// `source` answers `expected` until it is proven, and `after` once
    /// `write` has run.
    fn expectAfter(self: *Page, source: []const u8, expected: []const u8, write: []const u8, after: []const u8) !void {
        for (0..4) |_| try self.expectText(source, expected);
        const context = self.browser.current_context orelse return error.NoContext;
        const text = try context.evaluateScriptToString(write, testing.allocator);
        testing.allocator.free(text);
        try self.expectText(source, after);
    }
};

test "bst598: a read of an unchanged element in a frame, and in a frame's frame, prepares nothing in its document" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var p = try Page.open();
    defer p.close();
    for ([_]struct { []const u8, []const u8 }{ .{ "color()", "rgb(1, 1, 1)" }, .{ "deep()", "rgb(3, 3, 3)" } }, 1..) |case, depth| {
        for (0..4) |_| try p.expectText(case[0], case[1]);
        const before = try p.unprepared(depth);
        for (0..8) |_| try p.expectText(case[0], case[1]);
        try testing.expectEqual(@as(usize, 8), try p.unprepared(depth) - before);
    }
}

test "bst598: a frame's read answers a write to its parent: its container's size, its rendering, its removal" {
    var p = try Page.open();
    defer p.close();
    const one = "rgb(1, 1, 1)";
    const two = "rgb(2, 2, 2)";
    try p.expectAfter("color()", one, "f.width = 400", two);
    try p.expectAfter("color()", two, "f.style.width = '300px'", one);
    try p.expectAfter("color()", one, "f.style.width = '100%'; $('box').style.width = '500px'", two);
    try p.expectAfter("color()", two, "$('box').style.width = '200px'", one);
    try p.expectAfter("color()", one, "f.className = 'gone'", "");
    try p.expectAfter("color()", "", "f.className = ''", one);
    try p.expectAfter("color()", one, "$('box').hidden = true", "");
    try p.expectAfter("color()", "", "$('box').hidden = false", one);
    try p.expectAfter("color()", one, "document.styleSheets[0].insertRule('iframe { display: none }')", "");
    try p.expectAfter("color()", "", "document.styleSheets[0].deleteRule(0)", one);
    try p.expectAfter("color()", one, "f.remove()", "");
}

test "bst598: a frame's frame's read answers a write two documents up" {
    var p = try Page.open();
    defer p.close();
    const three = "rgb(3, 3, 3)";
    try p.expectAfter("deep()", three, "g.style.display = 'none'", "");
    try p.expectAfter("deep()", "", "g.style.display = ''", three);
    try p.expectAfter("deep()", three, "$('box').style.display = 'none'", "");
    try p.expectAfter("deep()", "", "$('box').style.display = ''", three);
    try p.expectAfter("deep()", three, "f.remove()", "");
}
