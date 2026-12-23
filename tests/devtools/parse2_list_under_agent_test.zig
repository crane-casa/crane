//! parse2 (GitHub #651, [ruling parse2-54]): the nodes the fast fragment parser takes are made and
//! linked as one list (html.parser_construction.Births) while a DevTools client has the DOM and CSS
//! agents open, as every client that drives a page has for as long as it is attached. The agents are
//! asked one question a list (dom.inspector_probes.recordsNewNodes):
//!
//! - with DOM.enable and CSS.enable the answer is no. The list stays one, and the client is sent,
//!   byte for byte, what it is sent when each node is made and put in by itself: childNodeInserted,
//!   childNodeCountUpdated, childNodeRemoved, attributeModified, characterDataModified, and the
//!   whole tree when it asks for it. So it is for an element it knows that is in no document, whose
//!   new children are made in place;
//! - DOM.setNodeStackTracesEnabled keeps the script that made every node, and DOMSnapshot.enable the
//!   one that inserted it: with either, each node is made by itself, and has its record.
//!
//! Through a page session with no transport (cdpd1_harness.zig).

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const devtools = @import("devtools");
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// Each sink, onto nodes the client has and onto ones it has not; then what the client hears of the
/// new nodes afterwards: of the list and the text it was given, and nothing of what is inside the
/// list, which it knows by its number alone.
const build =
    \\function build() {
    \\  const a = document.getElementById('a'), b = document.getElementById('b');
    \\  b.innerHTML = '<ul class="l"><li id="i1" title="t">one <b>two</b></li><li>three</li></ul>';
    \\  b.insertAdjacentHTML('beforeend', '<p>four <i>five</i></p>tail');
    \\  b.insertAdjacentHTML('afterbegin', '<em>six</em>');
    \\  b.firstChild.outerHTML = '<q>seven</q><q>eight</q>';
    \\  const i1 = document.getElementById('i1'), ul = b.querySelector('ul');
    \\  i1.setAttribute('title', 'u');
    \\  i1.firstChild.data = 'nine ';
    \\  ul.setAttribute('class', 'm');
    \\  ul.title = 'n';
    \\  b.lastChild.data = 'tail of b';
    \\  i1.insertAdjacentHTML('afterend', '<li>ten<ol><li>eleven</li></ol></li>');
    \\  a.innerHTML = 'twelve';
    \\  a.innerHTML = 'thirteen';
    \\  const parsed = new DOMParser().parseFromString('<section><p>fourteen</p></section>', 'text/html');
    \\  b.append(parsed.querySelector('section'));
    \\  b.querySelector('ul').innerHTML = '<li>fifteen</li>';
    \\}
    \\build();
;

const Told = struct {
    /// The nodes linked as a list's while the script ran.
    links: u64 = 0,
    /// Every DOM and CSS message, as sent, a line each.
    messages: std.ArrayList(u8) = .empty,

    fn deinit(self: *Told) void {
        self.messages.deinit(testing.allocator);
    }
};

/// What the client is told of `build`, with the DOM and CSS agents open and the calls of `also` made.
fn told(also: []const []const u8, out: *Told) !void {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    _ = try h.call("CSS.enable", "{}");
    for (also) |method| _ = try h.call(method, "{\"enable\":true}");
    const from = h.seen.items.len;
    {
        const counting = dom.mutation.cloned_appends.overrideForTest(&out.links);
        defer counting.restore();
        try h.run(build);
    }
    // The page's next rendering update tells of the quotes' ::before and ::after (DOM.pseudoElementAdded). It comes when
    // the page's clock says: before the client asks for the tree, always.
    try h.settle();
    // Every node the page has now, as the client asks for it; ids are the Browser's own.
    const tree = try h.call("DOM.getDocument", "{\"depth\":-1}");
    h.drain();
    for (h.seen.items[from..]) |parsed| {
        const method = parsed.value.object.get("method") orelse continue;
        if (!std.mem.startsWith(u8, method.string, "DOM.") and !std.mem.startsWith(u8, method.string, "CSS.")) continue;
        try out.messages.print(testing.allocator, "{f}\n", .{std.json.fmt(parsed.value, .{})});
    }
    // Its frame is named after the tab, which is another one in every Browser of the process.
    const text = try std.fmt.allocPrint(h.arena(), "{f}\n", .{std.json.fmt(tree, .{})});
    const frame = devtools.ids.frameId(0xC0FFEE, h.tab);
    try out.messages.appendSlice(testing.allocator, try std.mem.replaceOwned(u8, h.arena(), text, frame.slice(), "the frame"));
}

test "a list stays one with DOM.enable and CSS.enable on, and the client is sent byte for byte what one node at a time sends" {
    var list: Told = .{};
    defer list.deinit();
    try told(&.{}, &list);
    var each: Told = .{};
    defer each.deinit();
    try told(&.{"DOM.setNodeStackTracesEnabled"}, &each);
    try testing.expectEqual(@as(u64, 0), each.links);
    try testing.expect(list.links >= 12);
    for ([_][]const u8{ "childNodeInserted", "childNodeCountUpdated", "childNodeRemoved", "attributeModified", "characterDataModified", "pseudoElementAdded" }) |event| {
        errdefer std.log.err("no {s}:\n{s}", .{ event, list.messages.items });
        try testing.expect(std.mem.find(u8, list.messages.items, event) != null);
    }
    try testing.expectEqualStrings(each.messages.items, list.messages.items);
}

/// What a client that was given `loose`, an element in no document, is told while that is given children; `also` as in `told`.
fn toldOfLoose(also: []const []const u8, out: *Told) !void {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    _ = try h.call("CSS.enable", "{}");
    for (also) |method| _ = try h.call(method, "{\"enable\":true}");
    const loose = try h.call("Runtime.evaluate", "{\"expression\":\"globalThis.loose = document.createElement('div')\"}");
    const known = try h.call("DOM.requestNode", try std.fmt.allocPrint(h.arena(), "{{\"objectId\":\"{s}\"}}", .{loose.object.get("result").?.object.get("objectId").?.string}));
    _ = try h.call("DOM.requestChildNodes", try std.fmt.allocPrint(h.arena(), "{{\"nodeId\":{d}}}", .{known.object.get("nodeId").?.integer}));
    h.drain();
    const from = h.seen.items.len;
    {
        const counting = dom.mutation.cloned_appends.overrideForTest(&out.links);
        defer counting.restore();
        try h.run("loose.innerHTML = '<p>one <b>two</b></p> <p>three</p>'; loose.insertAdjacentHTML('beforeend', 'four<i>five</i>'); loose.lastChild.title = 't';");
    }
    try h.settle();
    h.drain();
    for (h.seen.items[from..]) |parsed| {
        const method = parsed.value.object.get("method") orelse continue;
        if (std.mem.startsWith(u8, method.string, "DOM.")) try out.messages.print(testing.allocator, "{f}\n", .{std.json.fmt(parsed.value, .{})});
    }
}

test "nodes are made in an element in no document with a client's agents on, which is told of them what it is told when each is put in by itself" {
    var list: Told = .{};
    defer list.deinit();
    try toldOfLoose(&.{}, &list);
    var each: Told = .{};
    defer each.deinit();
    try toldOfLoose(&.{"DOM.setNodeStackTracesEnabled"}, &each);
    errdefer std.log.err("{s}", .{list.messages.items});
    // Every node of the markup is linked where it belongs: no fragment, and none is put in by itself.
    try testing.expectEqual(@as(u64, 0), each.links);
    try testing.expectEqual(@as(u64, 10), list.links);
    // The DOM agent tells of changes in the document alone, as Blink's does (InspectorDOMAgent::DidInsertDOMNode asks the
    // document's own node map); the other agents hear of each child as well.
    try testing.expectEqualStrings(each.messages.items, list.messages.items);
}

/// The ids of the list and of every node below it, in a DOM.getDocument answer.
fn idsUnder(node: std.json.Value, inside: bool, ids: *std.ArrayList(i64)) !void {
    const object = node.object;
    const here = inside or std.mem.eql(u8, object.get("nodeName").?.string, "UL");
    if (here) try ids.append(testing.allocator, object.get("nodeId").?.integer);
    const children = object.get("children") orelse return;
    for (children.array.items) |child| try idsUnder(child, here, ids);
}

test "with DOM.setNodeStackTracesEnabled and DOMSnapshot.enable on every node of a list has the script that made it, and either alone takes the nodes one by one" {
    for ([_][]const []const u8{ &.{ "DOM.setNodeStackTracesEnabled", "DOMSnapshot.enable" }, &.{"DOM.setNodeStackTracesEnabled"}, &.{"DOMSnapshot.enable"} }) |methods| {
        errdefer std.log.err("with {s}", .{methods[0]});
        var h: Harness = undefined;
        try h.init(testing.allocator);
        defer h.deinit();
        try harness.setUp(&h, harness.page, null);
        var stacks = false;
        for (methods) |method| {
            _ = try h.call(method, "{\"enable\":true}");
            stacks = stacks or std.mem.eql(u8, method, "DOM.setNodeStackTracesEnabled");
        }
        var links: u64 = 0;
        {
            const counting = dom.mutation.cloned_appends.overrideForTest(&links);
            defer counting.restore();
            _ = try h.call("Runtime.evaluate", "{\"expression\":\"function makeList() { document.getElementById('b').innerHTML = '<ul><li>one <b>two</b></li><li title=t>three</li></ul>'; } makeList();\"}");
        }
        try testing.expectEqual(@as(u64, 0), links);
        const tree = try h.call("DOM.getDocument", "{\"depth\":-1}");
        var ids: std.ArrayList(i64) = .empty;
        defer ids.deinit(testing.allocator);
        try idsUnder(tree.object.get("root").?, false, &ids);
        // ul, two li, b and three Texts.
        try testing.expectEqual(@as(usize, 7), ids.items.len);
        if (stacks) for (ids.items) |id| {
            errdefer std.log.err("node {d}", .{id});
            const traces = try h.call("DOM.getNodeStackTraces", try std.fmt.allocPrint(h.arena(), "{{\"nodeId\":{d}}}", .{id}));
            const frames = (traces.object.get("creation") orelse return error.NoStack).object.get("callFrames").?.array.items;
            try testing.expect(frames.len >= 1);
            try testing.expectEqualStrings("makeList", frames[0].object.get("functionName").?.string);
        };
    }
}
