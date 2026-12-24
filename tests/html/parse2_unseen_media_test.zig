//! A media element that no script has seen goes whole, with its list of text tracks and the tracks of its `<track>` children.
//!
//! HTML 4.8.11.11: a media element has a list of text tracks, and each track element a text track of its own. Crane makes the
//! objects of both when a track comes into a media element, whoever puts it there: a parser, for a page that shows a video and
//! never touches it by script. The element keeps them by an edge from its wrapper. One that has none had the edge wait for it,
//! and the waiting edge holds the object strongly. The list keeps its tracks, the track of a track element keeps that one, and it
//! is in the media element's tree: so none of them ever went, and each video that a page showed stayed with its page.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

/// How many objects of the interface `name` the page has.
fn live(page: Page, name: []const u8) usize {
    const scope = runtime.BrowserScope.ofInstance(page.browser.current_context.?.document_instance.?);
    var count: usize = 0;
    var each = scope.slab.iterateLive();
    while (each.next()) |instance| count += @intFromBool(std.mem.eql(u8, instance.vtable.name, name));
    return count;
}

/// Until a collection frees nothing more.
fn collectAll(page: Page) !void {
    const scope = runtime.BrowserScope.ofInstance(page.browser.current_context.?.document_instance.?);
    while (true) {
        const before = scope.slab.stats().currently_allocated;
        try page.run("TestUtils.gc()");
        try page.settle();
        if (scope.slab.stats().currently_allocated == before) return;
    }
}

const kinds = [_][]const u8{ "TextTrackList", "TextTrack", "HTMLVideoElement", "HTMLAudioElement", "HTMLTrackElement" };

fn unseen() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<div id=box></div>'; globalThis.media = '<video><track kind=captions label=a><track kind=metadata></video><audio><track></audio>';");
    try page.settle();
    var failed = false;
    // Shown and replaced by the next; and one whose list script reads, which is freed by its wrapper's end.
    inline for (.{ "for (let i = 0; i < 20; i++) box.innerHTML = media; box.textContent = '';", "for (let i = 0; i < 20; i++) { box.innerHTML = media; void box.firstChild.textTracks[0].cues; } box.textContent = '';", "setTimeout(() => { box.innerHTML = media; setTimeout(() => { box.textContent = ''; }, 0); }, 0);" }) |source| {
        try page.run(source);
        try page.settle();
        try collectAll(page);
        for (kinds) |name| {
            const left = live(page, name);
            if (left == 0) continue;
            failed = true;
            std.debug.print("{d} {s} left after: {s}\n", .{ left, name, source });
        }
    }
    try testing.expect(!failed);
}

test "parse2 unseen media: a video that no script has touched goes with its text tracks" {
    try helpers.onFreshThread(unseen);
}
