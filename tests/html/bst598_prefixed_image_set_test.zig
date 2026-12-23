//! An address that a style attribute gives as a string in -webkit-image-set()
//! (GitHub #957): it is one beside the document, as in image-set() and in a sheet.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;

test "bst598 image set: a string in the prefixed function of a style attribute is an address beside the document" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(
        \\<!doctype html><style>#sheet { background-image: -webkit-image-set("a.png" 1x) }</style>
        \\<body><div id=sheet></div><div id=markup style='background-image: -webkit-image-set("a.png" 1x)'></div><div id=e></div>
        \\<script>globalThis.of = (id) => getComputedStyle(document.getElementById(id)).backgroundImage; globalThis.e = document.getElementById('e');</script>
    , .{ .base_url = "http://127.0.0.1:9/dir/page.html" });
    var wrong: usize = 0;
    for ([_][]const u8{
        "of('sheet')",
        "of('markup')",
        "e.style.backgroundImage = '-webkit-image-set(\"a.png\" 1x)'; of('e')",
        "e.style.cssText = 'background: -webkit-image-set(\"a.png\" 1x)'; of('e')",
        "e.setAttribute('style', 'background-image: -WEBKIT-IMAGE-SET(\"a.png\" 1x)'); of('e')",
        "e.style.setProperty('background-image', '-webkit-image-set( \"a.png\" 1x )', 'important'); of('e')",
        "e.style.cssText = ''; e.style.backgroundImage = '-webkit-image-set(url(a.png) 1x)'; of('e')",
        "e.style.backgroundImage = 'image-set(\"a.png\" 1x)'; of('e')",
        "e.style.backgroundImage = 'image-set(url(\"a.png\") 1x)'; of('e')",
    }) |source| {
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "image-set(url(\"http://127.0.0.1:9/dir/a.png\") 1dppx)")) continue;
        std.debug.print("{s}: {s}\n", .{ source, got });
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}
