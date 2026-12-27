//! The state that a page gives history.pushState() or replaceState() has one owner at a time (GitHub #1833): the call, until the steps that make the new entry
//! take it, which let go of it as well when they make none. The heap ends the process when a block comes back to it twice (runtime/heap).
//!
//! Guarded: a Window whose history can take no entry at the moment. Whether it should is another matter.
const std = @import("std");
const http = @import("module1_http_server.zig");
const places = @import("str652_navigation_place.zig");

const routes = [_]http.Route{
    .{ .path = "/first.html", .content_type = "text/html", .body = "<!doctype html><title>first</title><body>" },
    .{ .path = "/second.html", .content_type = "text/html", .body = "<!doctype html><title>second</title>", .held = true, .held_after = 1 },
    .{ .path = "/third.html", .content_type = "text/html", .body = "<!doctype html><title>third</title>", .held = true },
};

test "bst598 state owner: a state that no history entry takes is freed once" {
    const place = try places.Place.startWith(&routes, false, .{ .back_forward_cache_size = 0 });
    defer place.stop();
    try place.show("/first.html");
    try place.run("(w.location.href = '/second.html')");
    try place.until("w.document.title === 'second' && w.document.readyState === 'complete'");
    try place.turns(1);
    try place.run("(w.history.back(), '')");
    try place.until("w.document.title === 'first' && w.document.readyState === 'complete'");
    try place.turns(1);
    // A way forward whose page does not come, a frame that is made meanwhile, and an address of the user's, whose page does not come either.
    try place.run("(w.history.forward(), '')");
    try place.untilAsked("/second.html", 2);
    try place.run("(w.document.body.append(w.document.createElement('iframe')), '')");
    _ = try place.browser.navigateNavigable(place.browser.current_context.?.browsing_context.?.id, places.origin ++ "/third.html", .{});
    try place.untilAsked("/third.html", 1);
    for ([_][]const u8{ "replaceState", "pushState" }) |call| {
        const script = try std.fmt.allocPrint(std.testing.allocator, "(() => {{ try {{ w.frames[0].history.{s}({{ text: 'a state of some length' }}, '') }} catch {{ }} return '' }})()", .{call});
        defer std.testing.allocator.free(script);
        try place.run(script);
    }
    try place.expect("w.document.title + ', ' + w.frames[0].location.href", "first, about:blank");
}
