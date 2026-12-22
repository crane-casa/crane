//! Lane sel667 (GitHub #667, [ruling sel667-25]): a lone style read that no
//! proof answers - the first after a change - walks its element's flat-tree
//! lineage. Its list of that lineage is on the stack for the depth pages
//! have (engine.inline_lineage entries); before, every such read allocated
//! it, grew it twice and freed it. These tests hold:
//! - a read of an element of ordinary depth puts no lineage on the heap;
//! - one deeper than the buffer does, and answers the same.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const dom = @import("dom");

const base_url = "https://sel667-lineage.test/page.html";

/// The media query list gives the document's style engine its Rare state,
/// where the Debug counter lives.
const markup = "<!doctype html><head><style>.on { color: rgb(2, 2, 2) } i { color: inherit }</style><script>window.mql = matchMedia('all');" ++
    \\window.nest = (depth) => { let at = document.body.appendChild(document.createElement('div')); const top = at; for (let i = 1; i < depth; i++) at = at.appendChild(document.createElement('div')); return [top, at.appendChild(document.createElement('i'))]; };
    \\window.toggled = (depth) => { const [top, leaf] = nest(depth); const read = []; for (let i = 0; i < 4; i++) { top.classList.toggle('on'); read.push(getComputedStyle(leaf).color); } return read.join('|'); };
++ "</script></head><body></body>";

const expected = "rgb(2, 2, 2)|rgb(0, 0, 0)|rgb(2, 2, 2)|rgb(0, 0, 0)";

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

    fn expectText(self: *Page, source: []const u8, text: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(text, got);
    }

    fn heapLineages(self: *Page) !usize {
        if (builtin.mode != .debug) return 0;
        const engine = dom.style.engine.engineOf(self.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
        const rare = engine.rare orelse return error.NoRareState;
        return rare.heap_lineages;
    }
};

test "a lone read of an element of ordinary depth puts no lineage on the heap" {
    var p = try Page.open();
    defer p.close();
    // The leaf, its divs, body and html: 23 entries, then the buffer's own
    // length.
    try p.expectText("toggled(20)", expected);
    try p.expectText(std.fmt.comptimePrint("toggled({d})", .{dom.style.engine.inline_lineage - 3}), expected);
    try testing.expectEqual(@as(usize, 0), try p.heapLineages());
}

test "a lone read deeper than the buffer moves its lineage to the heap once, and answers the same" {
    var p = try Page.open();
    defer p.close();
    try p.expectText(std.fmt.comptimePrint("toggled({d})", .{dom.style.engine.inline_lineage - 2}), expected);
    if (builtin.mode == .debug) try testing.expectEqual(@as(usize, 4), try p.heapLineages());
    try p.expectText("toggled(300)", expected);
    if (builtin.mode == .debug) try testing.expectEqual(@as(usize, 8), try p.heapLineages());
}
