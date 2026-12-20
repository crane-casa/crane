//! GitHub #671: a node moved into a level another change of the same batch
//! generates first, made display: contents (or none) between the two, laid
//! out through the real DOM and style engine.
//!
//! Crane reports each change to the layout as it happens, in mutation order:
//! the body's new child (`.inserted`), the moved node's style (`.style`, from
//! its style invalidation), its leaving its old parent (`.removed`) and its
//! arrival (`.inserted`, and `.style` from markInserted). The layout reads
//! them at the next geometry read, against the document as it is then. The
//! body's level, changed twice, is generated again from the source at the
//! first report, and meets the moved node where it is now: display: contents
//! (its children are the body's level) or none, no box of its own, its style
//! answered. Its own style report comes next, while the box it had still
//! stands in the level it left - whose report, read after, frees it. The
//! layout's map of node to box must not name that box as the node's: it is
//! not, and the style report would take it for the node's box, skip it as
//! "unchanged" (the source just answered it) and, in a Debug build such as
//! this one, panic in the check of that answer (kit html_layout
//! incremental.zig `verifyUnchanged`). The kit's incremental_test.zig pins
//! the same batch on its test tree, for every kind of node that makes no box.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const platform = @import("platform");
const Browser = browser_mod.Browser;

fn expectAnswer(browser: *Browser, script: []const u8, want: []const u8) !void {
    const ctx = browser.current_context orelse return error.NoContext;
    const got = try ctx.evaluateScriptToString(script, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

const page =
    \\<!doctype html>
    \\<style>
    \\body { margin: 0; }
    \\div { margin: 0; padding: 0; border: 0; }
    \\#a { height: 3px; }
    \\#c { height: 7px; }
    \\.n { height: 5px; }
    \\</style>
    \\<body><div id="a"><div id="x"><div id="c"></div></div></div>
    \\<script>
    \\globalThis.a = document.getElementById('a');
    \\globalThis.x = document.getElementById('x');
    \\globalThis.c = document.getElementById('c');
    \\</script>
;

fn open() !*Browser {
    const browser = try Browser.init(testing.allocator, .{});
    errdefer browser.deinit();
    try browser.current_context.?.loadHTML(page, .{ .base_url = "https://fuzz671.test/" });
    // The first read lays the whole document out: x's box is in a's level.
    try expectAnswer(browser, "String(c.getBoundingClientRect().top)", "0");
    return browser;
}

test "a node made display: contents and moved into the body after the body's level changed lays its child out in the body's level at the next read (GitHub #671)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\const n = document.createElement('div');
        \\n.className = 'n';
        \\document.body.append(n);
        \\x.style.display = 'contents';
        \\document.body.append(x);
        \\String(c.getBoundingClientRect().top)
    , "8");
}

test "a node made display: none and moved into the body after the body's level changed has no box at the next read, and what precedes it keeps its place (GitHub #671)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\const n = document.createElement('div');
        \\n.className = 'n';
        \\document.body.append(n);
        \\x.style.display = 'none';
        \\document.body.append(x);
        \\n.getBoundingClientRect().top + ',' + c.getClientRects().length
    , "3,0");
}
