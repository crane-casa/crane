//! Lane ins653 (GitHub #653): the direct writers - an attribute or a class written or removed, a node put in, taken out or put
//! in the place of another, the text of an element replaced (engines/v8 direct_members.zig) - while a DevTools client has the
//! DOM and CSS agents open, as
//! every client that drives a page has for as long as it is attached. They tell the agents themselves, at the points where
//! "insert", "remove" and "handle attribute changes" do, so:
//!
//! - with DOM.enable and CSS.enable the writes stay direct, and the client is sent, byte for byte, what it is sent when each
//!   is made by the generic member: childNodeInserted, childNodeCountUpdated, childNodeRemoved, attributeModified,
//!   attributeRemoved, characterDataModified, distributedNodesUpdated, and the whole tree when it asks for it;
//! - and cloneNode and importNode stay direct (GitHub #758): what comes under a copy just made is told to nobody, for no
//!   client was given the copy;
//! - DOM.setNodeStackTracesEnabled has the script that made every node, and DOMSnapshot.enable the one that put it in.
//!
//! Through a page session with no transport (cdpd1_harness.zig).

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const browser_mod = @import("browser");
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

/// The adapter counts direct writes in a Debug build alone.
const counts = builtin.mode == .debug;

/// The page (cdpd1_harness `page`) as the client has it: <body><div id=a><span>x</span></div><p id=b></p></body>. A write
/// of each kind to a node the client has, to one it was told of since, and to one it never heard of.
const change =
    \\function change() {
    \\  const a = document.getElementById('a'), b = document.getElementById('b'), span = a.firstChild;
    \\  const names = ['class', 'title', 'data-x', 'aria-label', 'lang', 'id'];
    \\  const write = (e) => { for (const n of names) { e.setAttribute(n, n + '1'); e.setAttribute(n, n + '2'); e.setAttribute(n, n + '2'); e.removeAttribute(n); } e.id = 'i'; e.className = 'c d'; e.title = 't'; };
    \\  write(a);
    \\  const i = document.createElement('i'), away = document.createElement('section');
    \\  write(i); write(away);
    \\  a.appendChild(i); write(i);
    \\  const t = a.insertBefore(document.createTextNode('text'), i); t.data = 'more text';
    \\  a.insertBefore(document.createComment('note'), a.firstChild);
    \\  i.remove(); write(i); away.appendChild(i); write(i); away.removeChild(i); b.insertBefore(i, null);
    \\  const ul = b.appendChild(document.createElement('ul')), rows = [];
    \\  for (let n = 0; n < 4; n++) { const li = document.createElement('li'); ul.appendChild(li); li.textContent = 'row ' + n; rows.push(li); }
    \\  ul.removeChild(rows[1]); rows[2].remove(); rows[0].textContent = 'changed'; rows[1].textContent = 'gone';
    \\  const p = b.appendChild(document.createElement('p'));
    \\  p.textContent = 'one'; p.textContent = 'two'; const held = p.firstChild; p.textContent = 'three'; p.firstChild.data = 'four'; p.textContent = ''; p.textContent = 'five';
    \\  document.title = 'one'; document.title = 'two'; document.title = 'three';
    \\  const x = span.firstChild; span.textContent = 'y'; span.textContent = 'z'; held.data = 'nowhere'; x.data = 'nowhere';
    \\  const made = (name) => document.createElement(name), box = b.appendChild(made('div')), q = made('q'), s = made('s');
    \\  box.append(q); box.prepend(s); q.before(made('em')); q.after(document.createTextNode('after')); q.replaceWith(made('b')); box.replaceChild(q, s); q.append('in q'); q.remove();
    \\  const card = made('section'); card.append(made('h3')); card.firstChild.append('title'); card.append('body'); card.id = 'card';
    \\  box.append(card); card.remove(); box.prepend(card); card.replaceWith(q); s.replaceChildren(card); box.append(s); s.replaceChildren(made('u')); s.replaceChildren();
    \\  const pattern = made('template'); pattern.innerHTML = '<li class=k><a href=#x>Item</a> text</li><i></i>'; box.append(pattern.content.cloneNode(true)); box.append(document.importNode(pattern.content, true)); box.prepend(card.cloneNode(true)); box.firstChild.id = 'copy';
    \\  a.classList.add('on'); a.classList.toggle('on'); a.classList.toggle('x', true); a.classList.toggle('x', true); a.classList.remove('x'); card.classList.add('off');
    \\  const host = b.appendChild(document.createElement('div')), root = host.attachShadow({ mode: 'open' });
    \\  const slot = root.appendChild(document.createElement('slot')), named = document.createElement('slot'); named.name = 's'; root.insertBefore(named, slot);
    \\  const u = host.appendChild(document.createElement('u')); u.assignedSlot; u.slot = 's'; u.assignedSlot; u.remove(); slot.assignedNodes();
    \\  globalThis.host = host;
    \\}
    \\change();
;

/// Run once the client knows every node, the slots of `host`'s shadow tree among them: what each has is told to it at the
/// page's next rendering update.
const slotted =
    \\host.appendChild(document.createElement('s')); host.append(document.createElement('em')); host.lastChild.slot = 's'; host.firstChild.id = 'light';
;

const Told = struct {
    /// The writes that were direct while the script ran, and the clones.
    direct: i64 = 0,
    clones: i64 = 0,
    /// Every DOM and CSS message, as sent, a line each.
    messages: std.ArrayList(u8) = .empty,

    fn deinit(self: *Told) void {
        self.messages.deinit(testing.allocator);
    }
};

/// The writes of `tab`'s agent that were direct so far, read in its page's realm.
fn directWrites(h: *Harness) !i64 {
    return counted(h, "direct_writes");
}

/// The adapter's diagnostics counter `name` of `tab`'s agent.
fn counted(h: *Harness, comptime name: []const u8) !i64 {
    if (!counts) return 0;
    const Read = struct {
        tab: u64,
        value: i64 = -1,
        fn run(context: ?*anyopaque, b: *browser_mod.Browser) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            const realm = b.traversableRealm(self.tab) orelse return;
            engine.runInRealm(realm, steps, self) catch return;
        }
        fn steps(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, name)) {
                self.value = c.value;
            };
        }
    };
    var read: Read = .{ .tab = h.tab };
    try h.host.call(&read, Read.run);
    if (read.value < 0) return error.NoSuchCounter;
    return read.value;
}

/// What the client is told of `change`, with the DOM and CSS agents open.
fn told(out: *Told) !void {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    _ = try h.call("CSS.enable", "{}");
    const from = h.seen.items.len;
    const before = try directWrites(&h);
    const clones = try counted(&h, "direct_makes");
    try h.run(change);
    out.direct = try directWrites(&h) - before;
    out.clones = try counted(&h, "direct_makes") - clones;
    try h.settle();
    // Every node the page has now, as the client asks for it; ids are the Browser's own.
    const tree = try h.call("DOM.getDocument", "{\"depth\":-1,\"pierce\":true}");
    try h.run(slotted);
    try h.settle();
    h.drain();
    for (h.seen.items[from..]) |parsed| {
        const method = parsed.value.object.get("method") orelse continue;
        if (!std.mem.startsWith(u8, method.string, "DOM.") and !std.mem.startsWith(u8, method.string, "CSS.")) continue;
        try out.messages.print(testing.allocator, "{f}\n", .{std.json.fmt(parsed.value, .{})});
    }
    try out.messages.print(testing.allocator, "{f}\n", .{std.json.fmt(tree, .{})});
    // A frame's id is the process's next one: another at each start.
    const frame_id = "\"frameId\":\"";
    var at: usize = 0;
    while (std.mem.findPos(u8, out.messages.items, at, frame_id)) |found| {
        at = found + frame_id.len;
        while (out.messages.items[at] != '"') : (at += 1) out.messages.items[at] = '0';
    }
}

test "a write stays direct with DOM.enable and CSS.enable on, and the client is sent byte for byte what the generic member sends" {
    var direct: Told = .{};
    defer direct.deinit();
    try told(&direct);
    var generic: Told = .{};
    defer generic.deinit();
    {
        // Closed before the Browser starts its thread and until that ended: the thread reads it.
        const closed = dom.node_steps.overrideDirectForTest(false);
        defer closed.restore();
        try told(&generic);
    }
    if (counts) {
        try testing.expectEqual(@as(i64, 0), generic.direct);
        // Five attributes written three times and removed, `id` and three more, of an element told of or not, five times over;
        // then the nodes and the texts.
        errdefer std.log.err("{d} direct writes, {d} direct clones", .{ direct.direct, direct.clones });
        try testing.expect(direct.direct > 165);
        try testing.expectEqual(@as(i64, 0), generic.clones);
        try testing.expectEqual(@as(i64, 3), direct.clones);
    }
    for ([_][]const u8{ "childNodeInserted", "childNodeCountUpdated", "childNodeRemoved", "attributeModified", "attributeRemoved", "characterDataModified", "distributedNodesUpdated" }) |event| {
        errdefer std.log.err("no {s}:\n{s}", .{ event, direct.messages.items });
        try testing.expect(std.mem.find(u8, direct.messages.items, event) != null);
    }
    try testing.expectEqualStrings(generic.messages.items, direct.messages.items);
}

/// Every node the direct writers make or put in, one of each by itself under a parent the page had: `b` takes a list, `a` a
/// Text, and the span's Text goes for another.
const make =
    \\function makeThem() {
    \\  const a = document.getElementById('a'), b = document.getElementById('b');
    \\  const ul = b.appendChild(document.createElement('ul'));
    \\  for (const text of ['one', 'two']) { const li = document.createElement('li'); ul.appendChild(li); li.textContent = text; }
    \\  ul.lastChild.textContent = 'three';
    \\  a.insertBefore(document.createTextNode('four'), a.firstChild);
    \\  globalThis.x = a.lastChild.firstChild; a.lastChild.textContent = 'five';
    \\}
    \\makeThem();
    \\//# sourceURL=made-by.js
;

/// The ids of every node of a DOM.getDocument answer with a script's text or in the list.
fn madeNodes(node: std.json.Value, inside: bool, ids: *std.ArrayList(i64)) !void {
    const object = node.object;
    const here = inside or std.mem.eql(u8, object.get("nodeName").?.string, "UL") or object.get("nodeType").?.integer == 3;
    if (here) try ids.append(testing.allocator, object.get("nodeId").?.integer);
    const children = object.get("children") orelse return;
    for (children.array.items) |child| try madeNodes(child, here, ids);
}

/// What the client is answered of the script of every node `make` made and put in.
fn recorded(out: *Told) !void {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    _ = try h.call("DOM.setNodeStackTracesEnabled", "{\"enable\":true}");
    _ = try h.call("DOMSnapshot.enable", "{}");
    const before = try directWrites(&h);
    const params = try std.fmt.allocPrint(h.arena(), "{f}", .{std.json.fmt(.{ .expression = @as([]const u8, make) }, .{})});
    _ = try h.call("Runtime.evaluate", params);
    out.direct = try directWrites(&h) - before;
    const tree = try h.call("DOM.getDocument", "{\"depth\":-1}");
    var ids: std.ArrayList(i64) = .empty;
    defer ids.deinit(testing.allocator);
    try madeNodes(tree.object.get("root").?, false, &ids);
    // The ul, two li with a Text each, and the Texts of the div and of its span.
    try testing.expectEqual(@as(usize, 7), ids.items.len);
    for (ids.items) |id| {
        errdefer std.log.err("node {d}", .{id});
        const traces = try h.call("DOM.getNodeStackTraces", try std.fmt.allocPrint(h.arena(), "{{\"nodeId\":{d}}}", .{id}));
        const frames = (traces.object.get("creation") orelse return error.NoStack).object.get("callFrames").?.array.items;
        try testing.expect(frames.len >= 1);
        try testing.expectEqualStrings("makeThem", frames[0].object.get("functionName").?.string);
        try out.messages.print(testing.allocator, "{d}:{d}:{d} ", .{ id, frames[0].object.get("lineNumber").?.integer, frames[0].object.get("columnNumber").?.integer });
    }
    // The snapshot marks a node with the script that put it in, unless its parent has the same mark: the ul, and two Texts.
    const snapshot = try h.call("DOMSnapshot.captureSnapshot", "{\"computedStyles\":[]}");
    const origins = snapshot.object.get("documents").?.array.items[0].object.get("nodes").?.object.get("originURL").?.object;
    try testing.expectEqual(@as(usize, 3), origins.get("index").?.array.items.len);
    const strings = snapshot.object.get("strings").?.array.items;
    for (origins.get("value").?.array.items) |at| try testing.expectEqualStrings("made-by.js", strings[@intCast(at.integer)].string);
}

test "with DOM.setNodeStackTracesEnabled and DOMSnapshot.enable on, every node a direct write makes or puts in has its script" {
    var direct: Told = .{};
    defer direct.deinit();
    try recorded(&direct);
    var generic: Told = .{};
    defer generic.deinit();
    {
        const closed = dom.node_steps.overrideDirectForTest(false);
        defer closed.restore();
        try recorded(&generic);
    }
    if (counts) {
        try testing.expectEqual(@as(i64, 0), generic.direct);
        // Three elements and a Text come, two texts to an empty element and one in the place of a Text that script holds.
        errdefer std.log.err("{d} direct writes", .{direct.direct});
        try testing.expect(direct.direct >= 7);
    }
    try testing.expectEqualStrings(generic.messages.items, direct.messages.items);
}
