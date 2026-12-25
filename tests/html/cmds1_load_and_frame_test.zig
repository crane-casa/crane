//! What a frame asks for because a page's styles use it holds the page's load event back, whenever the frame comes (GitHub #1418): between the
//! end of the last thing that the load waited for and the task that fires it, and while a document that document.open() began again is written
//! (Chrome 160 and Firefox 162: wpt-results/lanes/cmds1/evidence/styleres/opened.txt). Whether a page has its images as it loads is not for the
//! time of a frame to say.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
/// A server that never answers: what is asked of it is on its way until the test ends it.
const Unanswered = @import("unanswered_listener.zig").Unanswered;

const Site = struct {
    server: Unanswered = undefined,
    page: helpers.Page = undefined,

    fn start(self: *Site, html: []const u8) !void {
        try self.server.open();
        errdefer self.server.close();
        self.page = try .open();
        errdefer self.page.close();
        var address: [64]u8 = undefined;
        try self.page.browser.current_context.?.loadHTML(html, .{ .base_url = try std.fmt.bufPrint(&address, "{s}/page", .{try self.server.origin()}) });
    }

    fn document(self: *Site) *@import("runtime").Instance {
        return self.page.browser.current_context.?.document_instance.?;
    }

    /// The document's part of a frame that finds its styles.
    fn frame(self: *Site) void {
        dom.update_the_rendering.styleAndLayout(self.document(), .{ .timestamp_ns = 0 });
    }

    fn asked(self: *Site) usize {
        return self.page.browser.agent_host.fetches.inFlight();
    }

    fn expect(self: *Site, expected: []const u8, source: []const u8) !void {
        const got = try self.page.evaluate(source);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }

    fn until(self: *Site, source: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(source)) {
            _ = try self.page.browser.runEventLoopBlocking(5);
            const got = try self.page.evaluate(source);
            defer testing.allocator.free(got);
            if (std.mem.eql(u8, got, "true")) return;
        }
        return error.NeverSo;
    }

    /// A timer that is set now comes after every task that is queued now.
    fn tasksRun(self: *Site) !void {
        try self.page.run("timers = 0; setTimeout(() => setTimeout(() => timers++))");
        try self.until("timers == 1");
    }
};

const beginning = "<!doctype html><link rel=icon href=data:,>";

fn queued() !void {
    var site: Site = .{};
    try site.start(beginning ++ "<script>loaded = 0; onload = () => loaded++</script><div id=box>x</div><iframe id=held src=/frame></iframe>");
    var serves = true;
    defer if (serves) site.server.close();
    defer site.page.close();
    // The iframe is all that the load waits for, and it goes: the load's task is queued. The frame comes first.
    try site.page.run("box.style.background = 'url(/image)'; held.remove()");
    const before = site.asked();
    site.frame();
    try testing.expectEqual(before + 1, site.asked());
    try site.tasksRun();
    try site.expect("interactive 0", "document.readyState + ' ' + loaded");
    // The image fails, and that is its end.
    site.server.close();
    serves = false;
    try site.until("loaded == 1");
    try site.expect("complete", "document.readyState");
}

test "an image that a frame finds after the last thing a page's load waited for has ended holds the load" {
    try helpers.onFreshThread(queued);
}

fn opened() !void {
    var site: Site = .{};
    try site.start(beginning ++ "<div>x</div>");
    var serves = true;
    defer if (serves) site.server.close();
    defer site.page.close();
    try site.page.settle();
    try site.page.run("document.open(); loaded = 0; onload = () => loaded++; document.write('" ++ beginning ++ "<div style=\"background: url(/image)\">x</div>')");
    // While the document is written.
    const before = site.asked();
    site.frame();
    try testing.expectEqual(before + 1, site.asked());
    try site.page.run("document.close()");
    try site.tasksRun();
    try site.expect("interactive 0", "document.readyState + ' ' + loaded");
    site.server.close();
    serves = false;
    try site.until("loaded == 1");
}

test "an image that a frame finds while a document is written again holds that document's load" {
    try helpers.onFreshThread(opened);
}
