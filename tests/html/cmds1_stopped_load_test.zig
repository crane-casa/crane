//! window.stop() ends what a page loads as the browsers do (GitHub #1444, #1446): the frames of the page first, the innermost before those that they
//! are in, and then the page. A document that waits for something of its own has not loaded: it is complete, and no load event comes. One that
//! waited for nothing but frames that have stopped loads, before stop() returns. What is expected of each case is what Chrome 160 and Firefox 162
//! say (wpt-results/lanes/cmds1/evidence/stop/), and of a parser that is stopped what HTML does ("abort a parser": interactive, then complete).

const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");
const Site = @import("cmds1_held_site.zig").Site;

const beginning = "<!doctype html><link rel=icon href=data:,>";
/// What a document hears of its load.
const log = "<script>said = []; for (const t of ['load', 'pageshow']) addEventListener(t, () => said.push(t)); document.addEventListener('readystatechange', () => said.push(document.readyState))</script>";
const frame_log = "<script>said = []; for (const t of [`load`, `pageshow`]) addEventListener(t, () => said.push(t)); document.addEventListener(`readystatechange`, () => said.push(document.readyState))</script>";

fn framed(comptime contents: []const u8) []const u8 {
    return "<iframe srcdoc=\"" ++ frame_log ++ contents ++ "\" onload=\"said.push('its load')\"></iframe>";
}

const Case = struct {
    html: []const u8,
    /// What has to be there before the call.
    after: []const u8 = "true",
    call: []const u8 = "stop()",
    page: []const u8,
    /// What the first frame has heard.
    frame: []const u8 = "",
};

const loads = "interactive,stop,complete,load,pageshow,stopped complete";
const does_not_load = "interactive,stop,complete,stopped complete";

fn check(case: Case) !void {
    errdefer std.debug.print("{s}\n", .{case.html});
    var site: Site = .{};
    try site.start(case.html);
    defer site.stop();
    try site.until(case.after);
    var script: [256]u8 = undefined;
    try site.page.run(try std.fmt.bufPrint(&script, "said.push('stop'); {s}; said.push('stopped ' + document.readyState)", .{case.call}));
    const heard = "said.join() + (frames.length ? ' | ' + (frames[0].said || []).join() : '')";
    var expected: [256]u8 = undefined;
    const all = if (std.mem.indexOf(u8, case.html, "<iframe") == null) case.page else try std.fmt.bufPrint(&expected, "{s} | {s}", .{ case.page, case.frame });
    try site.expect(all, heard);
    // And nothing comes later, when the tasks have run or the answers would have come.
    try site.tasksRun();
    site.fail();
    try site.tasksRun();
    try site.expect(all, heard);
}

fn own() !void {
    for ([_][]const u8{
        "<img src=/held>",
        "<div style='background: url(/held)'>x</div>",
        "<script>new FontFace('f', 'url(/held)').load().catch(() => {})</script>",
        "<style>@font-face { font-family: f; src: url(/held) } div { font-family: f }</style><div>x</div>",
        "<script async src=/held></script>",
        "<p>x<script>document.head.append(Object.assign(document.createElement('link'), { rel: 'stylesheet', href: '/held' }))</script>",
        "<video src=/held></video>",
    }) |waits| {
        var html: [2048]u8 = undefined;
        try check(.{ .html = try std.fmt.bufPrint(&html, "{s}{s}{s}", .{ beginning, log, waits }), .page = does_not_load });
    }
}

test "a page that stops while it waits for something of its own is complete, and has not loaded" {
    try helpers.onFreshThread(own);
}

fn frames() !void {
    const waits = "!!(frames[0].said && frames[0].said.includes('interactive'))";
    const image = comptime beginning ++ log ++ framed("<img src=/held>");
    // The page stops, or its frame alone.
    try check(.{ .html = image, .after = waits, .page = loads, .frame = "interactive,complete" });
    try check(.{ .html = image, .after = waits, .call = "frames[0].stop()", .page = loads, .frame = "interactive,complete" });
    // A frame in the frame: that one waited for nothing else, and loads too.
    const nested = comptime beginning ++ log ++ framed("<iframe srcdoc='<img src=/held>'></iframe>");
    const deep = "!!(frames[0].frames.length && frames[0].frames[0].document.images.length && frames[0].said.includes('interactive'))";
    for ([_][]const u8{ "stop()", "frames[0].stop()", "frames[0].frames[0].stop()" }) |call| {
        try check(.{ .html = nested, .after = deep, .call = call, .page = "interactive,stop,its load,complete,load,pageshow,stopped complete", .frame = "interactive,complete,load,pageshow" });
    }
    // The page waits for an image of its own as well.
    try check(.{ .html = comptime beginning ++ log ++ framed("<img src=/held>") ++ "<img src=/held>", .after = waits, .page = does_not_load, .frame = "interactive,complete" });
    // The frame's document has not come.
    for ([_][]const u8{ "stop()", "frames[0].stop()" }) |call| try check(.{ .html = beginning ++ log ++ "<iframe src=/held></iframe>", .call = call, .page = loads });
}

test "a page that waited for nothing but frames that are stopped loads before stop() returns" {
    try helpers.onFreshThread(frames);
}

fn parsed() !void {
    // The frame's parser waits for a script.
    const html = comptime beginning ++ log ++ framed("<p>x<script src=/held></script><p>y");
    for ([_][]const u8{ "stop()", "frames[0].stop()" }) |call| {
        try check(.{ .html = html, .after = "!!(frames[0].said && frames[0].document.querySelector('p'))", .call = call, .page = loads, .frame = "interactive,complete" });
    }
}

test "a frame that is parsed as it is stopped is interactive, then complete, and once each" {
    try helpers.onFreshThread(parsed);
}
