//! Lane evt657, round 56 (GitHub #1211): a frame with a blob: address runs, whatever the page is that made the address.
//!
//! File API 8.3.2 "check for same-partition blob URL usage": an environment obtains a blob whose URL an environment of an equal storage key
//! made. The environment of a frame's navigation is not there yet; its origin is that of the blob URL's entry, its top-level site the
//! page's, and it has a cross-site ancestor where the page has one or is not same site with it. The page is the one that made the URL.
//!
//! Chrome 160 and Firefox 162 run such a frame of a page opened as a file, with "null" as its origin (2026-12-24). The standard has the
//! frame's document of the origin that made the URL, so the page reaches it, as in Firefox; Chrome gives it an opaque origin of its own.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const Case = struct { page: []const u8, heard: []const u8 };

const cases = [_]Case{
    .{ .page = "https://evt657-r56.test/page.html", .heard = "its document says hello; load; ran as https://evt657-r56.test, said by https://evt657-r56.test" },
    .{ .page = "file:///evt657-r56/page.html", .heard = "its document says hello; load; ran as null, said by null" },
};

const load =
    \\globalThis.heard = [];
    \\addEventListener('message', (e) => { heard.push(e.data + ', said by ' + e.origin); });
    \\const f = document.createElement('iframe');
    \\f.onload = () => { heard.push('load', 'its document says ' + f.contentDocument?.querySelector('p')?.textContent); };
    \\const address = URL.createObjectURL(new Blob(["<p>hello</p><script>parent.postMessage('ran as ' + origin, '*')<\/script>"], { type: 'text/html' }));
    \\f.src = address;
    \\document.body.append(f);
    \\// (A page lets go of such an address as soon as it has used it.)
    \\URL.revokeObjectURL(address);
;

test "evt657 r56: a frame with a blob address runs, of a page of a site and of a page opened as a file" {
    var failed = false;
    for (cases) |case| {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
        defer browser.deinit();
        try browser.navigateWithOptions(case.page, .window, .{ .skip_load = true });
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><link rel=icon href=data:,><body></body>", .{ .base_url = case.page });
        try loop_settle.settle(browser);
        try page.runScript(load);
        try loop_settle.settle(browser);
        const found = try page.evaluateScriptToString("heard.sort().join('; ')", testing.allocator);
        defer testing.allocator.free(found);
        testing.expectEqualStrings(case.heard, found) catch {
            std.debug.print("{s}\n", .{case.page});
            failed = true;
        };
    }
    try testing.expect(!failed);
}
