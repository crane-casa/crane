//! How large a video is that shows its poster (HTML 4.8.8, "natural dimensions"; GitHub #1291): as the picture, which one without a natural size
//! never was. The sizes are those of Chrome 160 and Firefox 162 (wpt-results/lanes/parse2/evidence/video-poster-sizes-chrome-firefox-crane.txt).
//! With no poster, Firefox keeps the ratio of the default 300 by 150 pixels and Chrome does not, as the CSS working group decided
//! (csswg-drafts#12053; WPT the-video-element/intrinsic_sizes.htm). Until the picture is there Chrome shows nothing, and Firefox the default size.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// The first picture is 4 by 2, the second 8 by 8.
fn sizes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR42mP4z8AARwzIHABvqgf5aN2vpwAAAABJRU5ErkJggg==';
        \\const square = 'data:image/svg+xml,' + encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"></svg>');
        \\const given = ['', 'width=400', 'height=100', 'style="width: 400px"', 'style="height: 100px"', 'style="width: 50%"', 'style="max-width: 100px"', 'width=400 height=100', 'style="aspect-ratio: 1"', 'style="aspect-ratio: 1; width: 80px"'];
        \\document.head.innerHTML = '<style>* { margin: 0 } #none, #with { width: 200px }</style>';
        \\const row = more => given.map(a => `<video ${more} ${a}></video>`).join('');
        \\document.body.innerHTML = `<div id=none>${row('')}</div><div id=with>${row(`poster="${png}"`)}</div><div id=others><video poster="data:,nothing"></video><video id=other poster="${png}"></video><video id=gone poster="${png}"></video><video id=empty poster="${png}"></video><video id=bad poster="${png}"></video><video id=late></video></div>`;
        \\globalThis.all = box => [...box.children].map(e => e.offsetWidth + 'x' + e.offsetHeight).join(' ');
        \\globalThis.first = all(none) + '\n' + all(others);
        \\globalThis.change = () => { other.poster = square; gone.removeAttribute('poster'); empty.poster = ''; bad.poster = 'data:,nothing'; late.poster = square; };
    );
    for ([_][2][]const u8{
        .{
            "first",
            \\300x150 400x150 300x100 400x150 300x100 100x150 100x150 400x100 200x200 80x80
            \\300x150 300x150 300x150 300x150 300x150 300x150
        },
        .{ "all(none)", "300x150 400x150 300x100 400x150 300x100 100x150 100x150 400x100 200x200 80x80" },
        .{ "all(this.with)", "4x2 400x200 200x100 400x200 200x100 100x50 4x2 400x100 4x4 80x80" },
        .{ "all(others)", "300x150 4x2 4x2 4x2 4x2 300x150" },
        // The poster that there was stays until there is another one, or none.
        .{ "change(), all(others)", "300x150 4x2 300x150 300x150 4x2 300x150" },
        .{ "all(others)", "300x150 8x8 300x150 300x150 300x150 8x8" },
    }, 0..) |row, i| {
        errdefer std.debug.print("{d}: {s}\n", .{ i, row[0] });
        if (i != 0) try page.settle();
        const said = try page.evaluate(row[0]);
        defer testing.allocator.free(said);
        try testing.expectEqualStrings(row[1], said);
    }
}

test "a video is as large as its poster, and with none as the default size with no ratio" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(sizes);
}
