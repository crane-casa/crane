//! The color scheme that a client emulates is every frame's (Emulation.setEmulatedMedia, `prefers-color-scheme`): a frame that shows its element's scheme otherwise (Media Queries 5 12.5) kept that one, so a page
//! that Playwright opened with `colorScheme: 'dark'` had its frames in light.
//!
//! Chrome 160.0.8195.19 was asked with every `color-scheme` on the frame's element and on the root, in a frame of the same site and of another: with a scheme emulated each frame matches it, whatever the elements
//! say; without one the frame matches its element's. Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const heard = "const dark = matchMedia('(prefers-color-scheme: dark)'), told = []; dark.onchange = (e) => { told.push(e.matches); top.postMessage('changed', '*'); };";
const answers = " onmessage = (e) => e.source.postMessage([dark.matches, told].join(), '*');";
// Of its own site and of another, each with one inside; the second has a scheme of its own.
const pages = [_]events.Page{
    .{
        "/page",
        "<!doctype html><title>page</title><iframe src=/outer></iframe><iframe id=other style='color-scheme: dark'></iframe><script>" ++ heard ++
            "let changed = 0, enough = () => {}; onmessage = (e) => { if (e.data === 'changed') { changed++; enough(); } };" ++
            // Once `n` of the documents have heard of a change. Nobody counts for the last change when that is over: it took from the next one what came before
            // the client asked for that, and the client waited for good (GitHub #2400).
            "const heardBy = (n) => new Promise((done) => { enough = () => { if (changed >= n) { changed -= n; enough = () => {}; done(); } }; enough(); });" ++
            "const ask = (frame) => new Promise((done) => { const hear = (e) => { if (e.data === 'changed') return; removeEventListener('message', hear); done(e.data); }; addEventListener('message', hear); frame.postMessage(0, '*'); });" ++
            "const all = async () => [String(dark.matches), await ask(frames[0]), await ask(frames[0].frames[0]), await ask(frames[1]), await ask(frames[1].frames[0])].join(' ');" ++
            "document.querySelector('#other').src = 'http://other.localhost:' + location.port + '/outer';</script>",
        "",
    },
    .{ "/outer", "<!doctype html><title>outer</title><script>" ++ heard ++ answers ++ "</script><iframe src=/inner></iframe>", "" },
    .{ "/inner", "<!doctype html><title>inner</title><script>" ++ heard ++ answers ++ "</script>", "" },
};

/// A client emulates `scheme`, and `documents` of the page have heard of it.
fn emulate(page: Tab, scheme: []const u8, documents: usize) !void {
    _ = try page.ok("Emulation.setEmulatedMedia", .{ .features = &.{.{ .name = "prefers-color-scheme", .value = scheme }} });
    try page.expect("heard", try page.format("heardBy({d}).then(() => 'heard')", .{documents}));
}

test "each frame of a page matches the color scheme that a client emulates, and its element's without one" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try Tab.first(&fx).opened("/page", null);
        // The page; its first frame and the one in it; its second frame, whose element is dark, and the one in it, whose element says nothing, and which prefers what that frame does (GitHub #2524).
        try page.expect("false false, false, true, true,", "all()");
        try emulate(page, "dark", 3);
        try page.expect("true true,true true,true true, true,", "all()");
        try emulate(page, "light", 5);
        try page.expect("false false,true,false false,true,false false,false false,false", "all()");
        // Taken back: the element's again.
        try emulate(page, "", 2);
        try page.expect("false false,true,false false,true,false true,false,true true,false,true", "all()");
    }
}
