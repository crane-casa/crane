//! A DevTools client on a page of 32,768 elements in one another (GitHub #796). The commands that take a whole tree called
//! themselves for each level of it, on a thread with 16 MB of stack, so a client that asked for such a page's document ended
//! the process.
//! They are loops now. A node's description nests its children in it, which a client reads the same way: that stops at a
//! written depth, and what is under it comes when it is asked for.

const std = @import("std");
const ChurnAllocator = @import("root").poisoning.ChurnAllocator;
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

const testing = std.testing;
const levels = 32768;

/// For the commands that describe every node. A description has the node's pseudo-elements, so its style is asked for, which
/// climbs to the root in a Debug build: the square of the depth, a minute for 8,192. A level of the old descriptions was
/// kilobytes of stack, so that these overflow it too (seen with `max_nesting` of src/devtools/domains/dom.zig taken away).
const described_levels = 2048;

fn fmt(h: *Harness, comptime format: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(h.arena(), format, args);
}

/// `document.body` holds one element, which holds one, and so on for as many levels as it is given; the bottom one has an id.
const build =
    \\(() => {{
    \\  const top = document.createElement('div');
    \\  let bottom = top;
    \\  for (let depth = 1; depth < {d}; depth *= 2) {{
    \\    bottom.appendChild(top.cloneNode(true));
    \\    bottom = top.querySelector(':empty');
    \\  }}
    \\  bottom.id = 'bottom';
    \\  document.body.replaceChildren(top);
    \\}})()
;

const Deep = struct {
    h: Harness,
    /// So many nodes are many more blocks: the allocator that checks for leaks and records no stack at each.
    churn: ChurnAllocator,

    fn open(self: *Deep, comptime deep: usize) !void {
        self.churn = .init("a DevTools client on a deep page");
        errdefer self.churn.deinit() catch {};
        try self.h.init(self.churn.allocator());
        errdefer self.h.deinit();
        try self.h.load("data:text/html,<body></body>");
        try self.h.run(std.fmt.comptimePrint(build, .{deep}));
    }

    fn close(self: *Deep) void {
        self.h.deinit();
        self.churn.deinit() catch @panic("leaked");
    }

    /// The answer to a command. The harness waits ten seconds at a time; a Debug build on a busy host takes longer over so
    /// many nodes.
    fn call(self: *Deep, method: []const u8, params: []const u8) !std.json.Value {
        const id = try self.h.sendOn(0, method, params);
        for (0..12) |_| {
            return self.h.result(id) catch |err| if (err == error.Timeout) continue else return err;
        }
        return error.Timeout;
    }

    fn event(self: *Deep, method: []const u8, from: usize) !std.json.ObjectMap {
        for (0..12) |_| {
            const at = self.h.waitEvent(method, from) catch |err| if (err == error.Timeout) continue else return err;
            return self.h.seen.items[at].value.object.get("params").?.object;
        }
        return error.Timeout;
    }
};

/// The last child of the last child of `node`, as far as the answer nests them, and how many levels that is.
fn down(node: std.json.Value) struct { std.json.ObjectMap, usize } {
    var at = node.object;
    var nested: usize = 0;
    while (at.get("children")) |children| : (nested += 1) {
        const items = children.array.items;
        if (items.len == 0) break;
        at = items[items.len - 1].object;
    }
    return .{ at, nested };
}

test "DOM.getDocument describes a deep page as far as an answer nests, and DOM.requestChildNodes gives the rest" {
    var deep: Deep = undefined;
    try deep.open(described_levels);
    defer deep.close();
    _ = try deep.call("DOM.enable", "{}");
    const document = try deep.call("DOM.getDocument", "{\"depth\":-1}");
    var at, var depth = down(document.object.get("root").?);
    // Every page the parser can make is described whole.
    try testing.expect(depth > 512 and depth < 1024);
    var rounds: usize = 0;
    while (at.get("childNodeCount").?.integer != 0) : (rounds += 1) {
        const from = deep.h.seen.items.len;
        _ = try deep.call("DOM.requestChildNodes", try fmt(&deep.h, "{{\"nodeId\":{d},\"depth\":-1}}", .{at.get("nodeId").?.integer}));
        const pushed = try deep.event("DOM.setChildNodes", from);
        try testing.expectEqual(at.get("nodeId").?.integer, pushed.get("parentId").?.integer);
        at, const under = down(pushed.get("nodes").?.array.items[0]);
        depth += 1 + under;
    }
    // The document, html and body, and the page's own.
    try testing.expectEqual(described_levels + 2, depth);
    try testing.expectEqualStrings("bottom", at.get("attributes").?.array.items[1].string);
    try testing.expect(rounds > described_levels / 1024 and rounds <= described_levels / 512);
}

test "DOM.getFlattenedDocument lists every node of a deep page once" {
    var deep: Deep = undefined;
    try deep.open(described_levels);
    defer deep.close();
    _ = try deep.call("DOM.enable", "{}");
    const flat = try deep.call("DOM.getFlattenedDocument", "{\"depth\":-1}");
    const nodes = flat.object.get("nodes").?.array.items;
    // The document, html, head and body, and the page's own.
    try testing.expectEqual(described_levels + 4, nodes.len);
    var ids: std.AutoHashMapUnmanaged(i64, i64) = .empty;
    defer ids.deinit(testing.allocator);
    var bottom: i64 = 0;
    for (nodes) |node| {
        const parent = if (node.object.get("parentId")) |id| id.integer else 0;
        try ids.putNoClobber(testing.allocator, node.object.get("nodeId").?.integer, parent);
        if (node.object.get("attributes")) |attributes| if (attributes.array.items.len != 0) {
            bottom = node.object.get("nodeId").?.integer;
        };
    }
    // From the bottom one up, each node's parent is in the list.
    var depth: usize = 0;
    while (ids.get(bottom)) |parent| : (depth += 1) bottom = parent;
    try testing.expectEqual(described_levels + 3, depth);
}

test "DOM.requestChildNodes with depth -1 goes down a deep page whose nodes the client has already" {
    var deep: Deep = undefined;
    try deep.open(described_levels);
    defer deep.close();
    _ = try deep.call("DOM.enable", "{}");
    // The flat list hands out every node, so the command has nothing to push but goes to the bottom to know it.
    const flat = try deep.call("DOM.getFlattenedDocument", "{\"depth\":-1}");
    const nodes = flat.object.get("nodes").?.array.items;
    const root = nodes[nodes.len - 1].object;
    try testing.expectEqualStrings("#document", root.get("nodeName").?.string);
    const from = deep.h.seen.items.len;
    _ = try deep.call("DOM.requestChildNodes", try fmt(&deep.h, "{{\"nodeId\":{d},\"depth\":-1}}", .{root.get("nodeId").?.integer}));
    for (deep.h.seen.items[from..]) |message| {
        const method = message.value.object.get("method") orelse continue;
        try testing.expect(!std.mem.startsWith(u8, method.string, "DOM."));
    }
}

test "DOM.setOuterHTML replaces a deep tree" {
    var deep: Deep = undefined;
    try deep.open(levels);
    defer deep.close();
    _ = try deep.call("DOM.enable", "{}");
    const document = try deep.call("DOM.getDocument", "{\"depth\":3}");
    const top, _ = down(document.object.get("root").?);
    _ = try deep.call("DOM.setOuterHTML", try fmt(&deep.h, "{{\"nodeId\":{d},\"outerHTML\":\"<p>new</p>\"}}", .{top.get("nodeId").?.integer}));
    const now = try deep.call("Runtime.evaluate", "{\"expression\":\"document.body.outerHTML\"}");
    try testing.expectEqualStrings("<body><p>new</p></body>", now.object.get("result").?.object.get("value").?.string);
}

test "DOM.getOuterHTML with the shadow trees of a deep page" {
    var deep: Deep = undefined;
    try deep.open(levels);
    defer deep.close();
    try deep.h.run("bottom.attachShadow({ mode: 'closed' }).innerHTML = '<b>in the shadow</b>'");
    _ = try deep.call("DOM.enable", "{}");
    const document = try deep.call("DOM.getDocument", "{\"depth\":0}");
    const markup = try deep.call("DOM.getOuterHTML", try fmt(&deep.h, "{{\"nodeId\":{d},\"includeShadowDOM\":true}}", .{document.object.get("root").?.object.get("nodeId").?.integer}));
    const text = markup.object.get("outerHTML").?.string;
    try testing.expect(std.mem.indexOf(u8, text, "<div id=\"bottom\"><template shadowrootmode=\"closed\"><b>in the shadow</b></template></div>") != null);
    try testing.expectEqual(levels, std.mem.count(u8, text, "<div"));
}

test "DOMDebugger.getEventListeners finds the listener at the bottom of a deep page" {
    var deep: Deep = undefined;
    try deep.open(levels);
    defer deep.close();
    const body = try deep.call("Runtime.evaluate", "{\"expression\":\"bottom.addEventListener('ping', () => {}); document.body\"}");
    const id = body.object.get("result").?.object.get("objectId").?.string;
    const found = try deep.call("DOMDebugger.getEventListeners", try fmt(&deep.h, "{{\"objectId\":\"{s}\",\"depth\":-1}}", .{id}));
    const listeners = found.object.get("listeners").?.array.items;
    try testing.expectEqual(1, listeners.len);
    try testing.expectEqualStrings("ping", listeners[0].object.get("type").?.string);
}

test "Accessibility.getFullAXTree of a deep page has what is within 1,024 levels" {
    var deep: Deep = undefined;
    try deep.open(described_levels);
    defer deep.close();
    try deep.h.run("let at = document.body; for (let i = 0; i < 500; i++) at = at.firstChild; at.append(Object.assign(document.createElement('button'), { textContent: 'near' })); bottom.append(Object.assign(document.createElement('button'), { textContent: 'far' }))");
    _ = try deep.call("Accessibility.enable", "{}");
    const tree = try deep.call("Accessibility.getFullAXTree", "{}");
    var buttons: usize = 0;
    for (tree.object.get("nodes").?.array.items) |node| {
        const role = (node.object.get("role") orelse continue).object.get("value").?.string;
        if (!std.mem.eql(u8, role, "button")) continue;
        buttons += 1;
        try testing.expectEqualStrings("near", node.object.get("name").?.object.get("value").?.string);
    }
    try testing.expectEqual(1, buttons);
}
