//! What a frame asks for because a page's styles use it holds the page's load event back, whenever the frame comes (GitHub #1418): between the
//! end of the last thing that the load waited for and the task that fires it, and while a document that document.open() began again is written
//! (Chrome 160 and Firefox 162: wpt-results/lanes/cmds1/evidence/styleres/opened.txt). Whether a page has its images as it loads is not for the
//! time of a frame to say.

const testing = @import("std").testing;
const helpers = @import("edges_node_holders_helpers.zig");
const Site = @import("cmds1_held_site.zig").Site;

const beginning = "<!doctype html><link rel=icon href=data:,>";

fn queued() !void {
    var site: Site = .{};
    try site.start(beginning ++ "<script>loaded = 0; onload = () => loaded++</script><div id=box>x</div><iframe id=held src=/frame></iframe>");
    defer site.stop();
    // The iframe is all that the load waits for, and it goes: the load's task is queued. The frame comes first.
    try site.page.run("box.style.background = 'url(/image)'; held.remove()");
    const before = site.asked();
    site.frame();
    try testing.expectEqual(before + 1, site.asked());
    try site.tasksRun();
    try site.expect("interactive 0", "document.readyState + ' ' + loaded");
    // The image fails, and that is its end.
    site.fail();
    try site.until("loaded == 1");
    try site.expect("complete", "document.readyState");
}

test "an image that a frame finds after the last thing a page's load waited for has ended holds the load" {
    try helpers.onFreshThread(queued);
}

fn opened() !void {
    var site: Site = .{};
    try site.start(beginning ++ "<div>x</div>");
    defer site.stop();
    try site.page.settle();
    try site.page.run("document.open(); loaded = 0; onload = () => loaded++; document.write('" ++ beginning ++ "<div style=\"background: url(/image)\">x</div>')");
    // While the document is written.
    const before = site.asked();
    site.frame();
    try testing.expectEqual(before + 1, site.asked());
    try site.page.run("document.close()");
    try site.tasksRun();
    try site.expect("interactive 0", "document.readyState + ' ' + loaded");
    site.fail();
    try site.until("loaded == 1");
}

test "an image that a frame finds while a document is written again holds that document's load" {
    try helpers.onFreshThread(opened);
}
