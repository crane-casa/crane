//! CSS.getMatchedStylesForNode names the pseudo-elements that an element has, and not each one that the browser's own style sheet has a rule
//! for: `::marker` and `::backdrop` have one since 0.1.0, which every element matches. One that a rule of the page is for is named in any case,
//! with that rule alone where it is not there. The answers are Chrome 160's (headless, over the raw protocol). Firefox and Safari do not speak it.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Fixture = events.Fixture;

const pages = [_]events.Page{.{
    "/page",
    \\<!doctype html><title>page</title><style>.b::before { content: "x" } .u::marker { color: red } .v::backdrop { color: red }</style>
    \\<div id=div>a</div><p id=p>p</p><div id=before class=b>b</div><q id=q>q</q><p id=u class=u>u</p><p id=v class=v>v</p>
    \\<ul><li id=item>i</li><li id=none style="list-style: none">i</li><li id=block style="display: block">i</li><li id=marked class=u>i</li>
    \\<li id=gone style="display: none">i</li></ul><div style="display: none"><li id=inside>i</li></div><span id=span style="display: list-item">s</span>
    \\<details open><summary id=summary>s</summary>d</details><summary id=lone>s</summary>
    \\<dialog id=modal>m</dialog><dialog id=open open>o</dialog><dialog id=shut>s</dialog><div id=popover popover>p</div><div id=closed popover>p</div><div id=full>f</div>
    \\<input id=text placeholder=a><input id=file type=file><textarea id=area placeholder=a></textarea><select id=select><option id=option>1</select><input id=check type=checkbox>
    \\<script>modal.showModal(); popover.showPopover()</script>
    ,
    "",
}};

/// The pseudo-elements of the element `id`, each with whose rules it has.
fn pseudosOf(f: *Fixture, id: []const u8) ![]const u8 {
    const arena = f.arena_state.allocator();
    const document = try f.call("DOM.getDocument", "{}");
    const root = document.object.get("root").?.object.get("nodeId").?.integer;
    const node = try f.call("DOM.querySelector", try std.fmt.allocPrint(arena, "{{\"nodeId\":{d},\"selector\":\"#{s}\"}}", .{ root, id }));
    const styles = try f.call("CSS.getMatchedStylesForNode", try std.fmt.allocPrint(arena, "{{\"nodeId\":{d}}}", .{node.object.get("nodeId").?.integer}));
    var out: std.ArrayList(u8) = .empty;
    for (styles.object.get("pseudoElements").?.array.items, 0..) |pseudo, i| {
        if (i != 0) try out.appendSlice(arena, "; ");
        try out.appendSlice(arena, pseudo.object.get("pseudoType").?.string);
        var last: []const u8 = "";
        for (pseudo.object.get("matches").?.array.items) |match| {
            const origin = match.object.get("rule").?.object.get("origin").?.string;
            if (!std.mem.eql(u8, origin, last)) try out.print(arena, " {s}", .{origin});
            last = origin;
        }
    }
    return out.items;
}

fn expect(f: *Fixture, all: []const [2][]const u8) !void {
    for (all) |one| {
        errdefer std.debug.print("#{s}\n", .{one[0]});
        try testing.expectEqualStrings(one[1], try pseudosOf(f, one[0]));
    }
}

test "the styles of an element name the pseudo-elements that it has, and those that the page has a rule for" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/page");
    for ([_][]const u8{ "DOM.enable", "CSS.enable" }) |method| _ = try f.call(method, "{}");
    try expect(&f, &.{
        .{ "div", "" },
        .{ "p", "" },
        .{ "before", "before regular" },
        .{ "q", "before user-agent; after user-agent" },
        .{ "item", "marker user-agent" },
        .{ "none", "" },
        .{ "block", "" },
        .{ "marked", "marker user-agent regular" },
        .{ "gone", "" },
        .{ "inside", "" },
        .{ "span", "marker user-agent" },
        .{ "summary", "marker user-agent" },
        .{ "lone", "" },
        .{ "u", "marker regular" },
        .{ "v", "backdrop regular" },
        .{ "modal", "backdrop user-agent" },
        .{ "open", "" },
        .{ "shut", "" },
        .{ "popover", "backdrop user-agent" },
        .{ "closed", "" },
        .{ "text", "" },
        .{ "file", "" },
        .{ "area", "" },
        .{ "select", "" },
        .{ "option", "" },
        .{ "check", "" },
    });
    // It is as the page is now.
    _ = try f.evaluate("modal.close(), popover.hidePopover(), ''");
    try expect(&f, &.{ .{ "modal", "" }, .{ "popover", "" }, .{ "full", "" } });
    const entered = try f.call("Runtime.evaluate", "{\"expression\":\"full.requestFullscreen().then(() => 'there', String)\",\"userGesture\":true,\"awaitPromise\":true}");
    try testing.expectEqualStrings("there", entered.object.get("result").?.object.get("value").?.string);
    try expect(&f, &.{ .{ "full", "backdrop user-agent" }, .{ "div", "" } });
}
