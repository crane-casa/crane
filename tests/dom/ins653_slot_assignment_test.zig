//! GitHub #653 (lane ins653): in a shadow tree whose slot assignment is "named" a slot's assigned
//! nodes are the children of the host that have its name, if it is the first slot of that name. So
//! a child keeps nothing for its slot, a change of either writes no list, and the list a reader
//! asks for is the one the standard's "assign slottables" would have written at once. What is
//! signaled, and when: tests/html/ins653_named_slots_test.zig.
const std = @import("std");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const algorithms = dom.shadow_dom_algorithms;
const slots = dom.slot_helpers;

const Fixture = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: *runtime.Instance,
    body: *runtime.Instance,
    host: *runtime.Instance,
    shadow: *runtime.Instance,

    fn init(self: *Fixture, allocator: std.mem.Allocator) !void {
        interfaces.process_hooks.startHooksForTest();
        // A Browser of its own, whose allocator the test counts.
        self.* = .{ .scope = runtime.BrowserScope.init(allocator), .ctx = try runtime.ContextData.init(allocator, .{}), .document = undefined, .body = undefined, .host = undefined, .shadow = undefined };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        const html = try self.element("html");
        try append(self.document, html);
        self.body = try self.element("body");
        try append(html, self.body);
        self.host = try self.element("div");
        try append(self.body, self.host);
        self.shadow = try interfaces.Element.call_attachShadow(self.host, .{ .mode = ._open_, .slotAssignment = null });
        try dom.node_document.set(self.shadow, self.document);
    }

    fn deinit(self: *Fixture) void {
        interfaces.Document.deinit(self.document);
        interfaces.ShadowRoot.deinit(self.shadow);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    fn element(self: *Fixture, name: []const u8) !*runtime.Instance {
        return interfaces.Document.call_createElement(self.document, runtime.DOMString.initInterned(name), .{ .was_passed = false, .value = undefined });
    }

    fn text(self: *Fixture, data: []const u8) !*runtime.Instance {
        return interfaces.Document.call_createTextNode(self.document, runtime.DOMString.initInterned(data));
    }

    fn slot(self: *Fixture, name: []const u8) !*runtime.Instance {
        const s = try self.element("slot");
        // A slot's lists, and the index of its tree's slots, come from the partition of the scope's heap that only node
        // memory is in. A test that counts them, or refuses them, hands the slot its own allocator before there is one.
        slots.ownSlotState(nodeOf(s)).?.satellite = self.scope.allocator;
        if (name.len > 0) try setAttribute(s, "name", name);
        return s;
    }
};

fn append(parent: *runtime.Instance, child: *runtime.Instance) !void {
    _ = try interfaces.Node.call_appendChild(parent, child);
}

fn remove(parent: *runtime.Instance, child: *runtime.Instance) !void {
    _ = try interfaces.Node.call_removeChild(parent, child);
}

fn setAttribute(target: *runtime.Instance, name: []const u8, value: []const u8) !void {
    try interfaces.Element.call_setAttribute(target, runtime.DOMString.initInterned(name), .{ .domstring = runtime.DOMString.initInterned(value) });
}

/// What "find slottables" finds for `s` by the standard's own words: every child of the host in tree
/// order, and for each the first slot of the shadow tree, by a walk, that has its name.
fn slottablesByTheBook(f: *Fixture, s: *runtime.Instance, found: *std.ArrayListUnmanaged(*runtime.Instance)) !void {
    var child = nodeOf(f.host).firstChild();
    while (child) |c| : (child = c.next_sibling) {
        if (!slots.isSlottable(c)) continue;
        if (slotByTheBook(nodeOf(f.shadow), textOf(c, "slot")) == nodeOf(s)) try found.append(std.testing.allocator, c.instance());
    }
}

/// The text of `node`'s attribute `name`, which names a slot or what a slot has; empty for none.
fn textOf(node: *dom.NodeBase, name: []const u8) []const u8 {
    const view = dom.element_data.of(node.instance()) orelse return "";
    return view.findValue(null, name) orelse "";
}

/// The first slot named `name` below `at`, in tree order.
fn slotByTheBook(at: *dom.NodeBase, name: []const u8) ?*dom.NodeBase {
    var child = at.firstChild();
    while (child) |c| : (child = c.next_sibling) {
        if (slots.isSlot(c) and std.mem.eql(u8, textOf(c, "name"), name)) return c;
        if (slotByTheBook(c, name)) |below| return below;
    }
    return null;
}

fn nodeOf(instance: *runtime.Instance) *dom.NodeBase {
    return dom.instance_bridge.getNodeBase(instance).?;
}

/// A removal of `child` from the middle of `parent`'s children and its return there: what the pair
/// allocates.
fn allocationsOfOneChild(counting: *std.testing.FailingAllocator, parent: *runtime.Instance, child: *runtime.Instance, before: *runtime.Instance) !usize {
    const start = counting.allocations;
    try remove(parent, child);
    _ = try interfaces.Node.call_insertBefore(parent, child, before);
    return counting.allocations - start;
}

test "a child that leaves its shadow host and comes back writes no slot's whole list again" {
    var counting = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var f: Fixture = undefined;
    try f.init(counting.allocator());
    defer f.deinit();
    const s = try f.slot("");
    try append(f.shadow, s);
    const plain = try f.element("div");
    try append(f.body, plain);
    // More children than any scratch buffer of "assign slottables" holds.
    var hosted: [40]*runtime.Instance = undefined;
    var unhosted: [40]*runtime.Instance = undefined;
    for (&hosted, &unhosted) |*h, *u| {
        h.* = try f.element("p");
        try append(f.host, h.*);
        u.* = try f.element("p");
        try append(plain, u.*);
    }
    // The first pair makes what is made once (the slotchange's microtask, the child's state).
    _ = try allocationsOfOneChild(&counting, f.host, hosted[20], hosted[21]);
    _ = try allocationsOfOneChild(&counting, plain, unhosted[20], unhosted[21]);

    const of_plain = try allocationsOfOneChild(&counting, plain, unhosted[20], unhosted[21]);
    try std.testing.expectEqual(of_plain, try allocationsOfOneChild(&counting, f.host, hosted[20], hosted[21]));

    const assigned = try algorithms.assignedNodes(std.testing.allocator, s, false, false);
    defer std.testing.allocator.free(assigned);
    try std.testing.expectEqualSlices(*runtime.Instance, &hosted, assigned);
}

/// Every slot of `f`'s shadow tree has the assigned nodes the standard's "find slottables" finds,
/// and every child of the host the slot "find a slot" finds.
fn expectAsTheStandard(f: *Fixture, all_slots: []const *runtime.Instance, children: []const *runtime.Instance) !void {
    const allocator = std.testing.allocator;
    for (all_slots) |s| {
        var found: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
        defer found.deinit(allocator);
        try slottablesByTheBook(f, s, &found);
        const assigned = try algorithms.assignedNodes(allocator, s, false, false);
        defer allocator.free(assigned);
        try std.testing.expectEqualSlices(*runtime.Instance, found.items, assigned);
    }
    for (children) |child| {
        const in_host = nodeOf(child).parent_node == nodeOf(f.host);
        const expected: ?*runtime.Instance = if (!in_host) null else if (slotByTheBook(nodeOf(f.shadow), textOf(nodeOf(child), "slot"))) |s| s.instance() else null;
        try std.testing.expectEqual(expected, algorithms.assignedSlotOf(child));
        try std.testing.expectEqual(expected, if (algorithms.findSlot(nodeOf(child), false)) |s| s.registeredInstance() else null);
    }
}

test "a child that a named slot has costs no memory and keeps nothing for it" {
    var counting = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var f: Fixture = undefined;
    try f.init(counting.allocator());
    defer f.deinit();
    const named = try f.slot("a");
    const default = try f.slot("");
    try append(f.shadow, named);
    try append(f.shadow, default);
    var children: [6]*runtime.Instance = undefined;
    for (&children, 0..) |*c, i| {
        c.* = if (i % 3 == 2) try f.text("t") else try f.element("p");
        if (i % 3 == 1) try setAttribute(c.*, "slot", "a");
    }
    const before = counting.allocations;
    for (children) |c| try append(f.host, c);
    try std.testing.expectEqual(before, counting.allocations);
    for (children) |c| try std.testing.expect(nodeOf(c).rare.block() == null);
    try std.testing.expectEqual(@as(?*runtime.Instance, named), algorithms.assignedSlotOf(children[1]));
    try std.testing.expectEqual(@as(?*runtime.Instance, default), algorithms.assignedSlotOf(children[2]));
}

test "a slot's list is made by the first read after a change, and kept until the next one" {
    var counting = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var f: Fixture = undefined;
    try f.init(counting.allocator());
    defer f.deinit();
    const named = try f.slot("a");
    const default = try f.slot("");
    try append(f.shadow, named);
    try append(f.shadow, default);
    var children: [6]*runtime.Instance = undefined;
    for (&children, 0..) |*c, i| {
        c.* = if (i % 3 == 2) try f.text("t") else try f.element("p");
        if (i % 3 == 1) try setAttribute(c.*, "slot", "a");
        try append(f.host, c.*);
    }
    try std.testing.expect(slots.ownSlotState(nodeOf(default)).?.stale and slots.ownSlotState(nodeOf(named)).?.stale);
    try std.testing.expectEqual(@as(usize, 4), slots.slotState(nodeOf(default)).?.assigned_nodes.items.len);
    try std.testing.expect(!slots.ownSlotState(nodeOf(default)).?.stale);
    try std.testing.expect(slots.ownSlotState(nodeOf(named)).?.stale);
    const made = counting.allocations;
    try std.testing.expectEqual(@as(usize, 4), slots.slotState(nodeOf(default)).?.assigned_nodes.items.len);
    try std.testing.expectEqual(made, counting.allocations);
    // One child's change makes one list stale.
    try remove(f.host, children[1]);
    try std.testing.expect(!slots.ownSlotState(nodeOf(default)).?.stale);
    try expectAsTheStandard(&f, &.{ named, default }, &children);
}

test "a slot below other elements, one inside another slot, and slots of a name that come before and after" {
    var f: Fixture = undefined;
    try f.init(std.testing.allocator);
    defer f.deinit();
    const child = try f.element("p");
    try append(f.host, child);
    const text = try f.text("t");
    try append(f.host, text);
    const children = [_]*runtime.Instance{ child, text };

    // A whole subtree of slots comes at once: the first of the name in tree order is the one below the section.
    const section = try f.element("section");
    const inner = try f.slot("");
    const nested = try f.slot("");
    const last = try f.slot("");
    try append(inner, nested);
    try append(section, inner);
    try append(section, last);
    try append(f.shadow, section);
    try expectAsTheStandard(&f, &.{ inner, nested, last }, &children);
    // One comes before it, and leaves again.
    const early = try f.slot("");
    _ = try interfaces.Node.call_insertBefore(f.shadow, early, section);
    try expectAsTheStandard(&f, &.{ early, inner, nested, last }, &children);
    try setAttribute(early, "name", "other");
    try expectAsTheStandard(&f, &.{ early, inner, nested, last }, &children);
    try remove(f.shadow, early);
    try expectAsTheStandard(&f, &.{ inner, nested, last }, &children);
    // The subtree goes with its slots: none of them has anything, and nothing has the children.
    try remove(f.shadow, section);
    for ([_]*runtime.Instance{ inner, nested, last }) |s| {
        try std.testing.expect(!slots.slotState(nodeOf(s)).?.hasAssignedNodes());
        try std.testing.expect(!slots.ownSlotState(nodeOf(s)).?.first);
    }
    try std.testing.expectEqual(@as(?*runtime.Instance, null), algorithms.assignedSlotOf(child));
    try append(f.shadow, section);
    try expectAsTheStandard(&f, &.{ inner, nested, last }, &children);
}

test "a slot moves between a named tree and one whose assignment is HTML's assign()" {
    var f: Fixture = undefined;
    try f.init(std.testing.allocator);
    defer f.deinit();
    const s = try f.slot("");
    try append(f.shadow, s);
    const child = try f.element("p");
    try append(f.host, child);

    const other = try f.element("div");
    try append(f.body, other);
    const manual = try interfaces.Element.call_attachShadow(other, .{ .mode = ._open_, .slotAssignment = ._manual_ });
    const given = try f.element("i");
    try append(other, given);
    try append(manual, s);
    try std.testing.expect(!slots.slotState(nodeOf(s)).?.hasAssignedNodes());
    try std.testing.expectEqual(@as(?*runtime.Instance, null), algorithms.assignedSlotOf(child));
    try std.testing.expectEqual(@as(?*runtime.Instance, null), algorithms.assignedSlotOf(given));
    try algorithms.assign(std.testing.allocator, s, &.{given});
    try std.testing.expectEqual(@as(?*runtime.Instance, s), algorithms.assignedSlotOf(given));
    // And back: it has the first host's child again, and the other's no more.
    try append(f.shadow, s);
    try std.testing.expectEqual(@as(?*runtime.Instance, null), algorithms.assignedSlotOf(given));
    try expectAsTheStandard(&f, &.{s}, &.{child});
    try append(manual, s);
    try std.testing.expectEqual(@as(?*runtime.Instance, s), algorithms.assignedSlotOf(given));
}

test "after any run of changes each slot has the nodes the standard finds, in tree order" {
    // Two slots for each name: the first of a name in tree order has its nodes.
    try anyRunOfChanges(std.testing.allocator, &.{ "", "a", "b" }, 6, 12, 400);
}

test "and so it is in a tree that there is no memory for an index of" {
    var refusing: Refusing = .{ .bytes = @sizeOf(slots.RootSlots.Index) };
    try anyRunOfChanges(refusing.allocator(), &.{ "", "a", "b" }, 6, 12, 200);
    // Each change of a slot asks for it once more.
    try std.testing.expect(refusing.refused > 50);
}

/// The testing allocator, with no memory for a block of `bytes`.
const Refusing = struct {
    bytes: usize,
    refused: usize = 0,

    fn allocator(self: *Refusing) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn alloc(raw: *anyopaque, len: usize, alignment: std.mem.Alignment, address: usize) ?[*]u8 {
        const self: *Refusing = @ptrCast(@alignCast(raw));
        if (len == self.bytes) {
            self.refused += 1;
            return null;
        }
        return std.testing.allocator.rawAlloc(len, alignment, address);
    }
    fn resize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, address: usize) bool {
        return std.testing.allocator.rawResize(memory, alignment, len, address);
    }
    fn remap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, address: usize) ?[*]u8 {
        return std.testing.allocator.rawRemap(memory, alignment, len, address);
    }
    fn free(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, address: usize) void {
        std.testing.allocator.rawFree(memory, alignment, address);
    }
};

test "and so it is in a tree with more names than one bucket of the index holds" {
    @setEvalBranchQuota(20_000);
    comptime var names: []const []const u8 = &.{ "", "a", "b" };
    inline for (3..30) |i| names = names ++ &[_][]const u8{std.fmt.comptimePrint("n{d}", .{i})};
    try anyRunOfChanges(std.testing.allocator, names, 40, 45, 150);
}

fn anyRunOfChanges(allocator: std.mem.Allocator, comptime names: []const []const u8, comptime slot_count: usize, comptime child_count: usize, changes: usize) !void {
    var f: Fixture = undefined;
    try f.init(allocator);
    defer f.deinit();

    var all_slots: [slot_count]*runtime.Instance = undefined;
    for (&all_slots, 0..) |*s, i| {
        s.* = try f.slot(names[i % names.len]);
        try append(f.shadow, s.*);
    }
    var children: [child_count]*runtime.Instance = undefined;
    for (&children, 0..) |*c, i| {
        c.* = if (i % 4 == 3) try f.text("t") else try f.element("span");
        try append(f.host, c.*);
    }
    try expectAsTheStandard(&f, &all_slots, &children);

    var prng = std.Random.DefaultPrng.init(653);
    const random = prng.random();
    for (0..changes) |_| {
        const child = children[random.uintLessThan(usize, children.len)];
        const s = all_slots[random.uintLessThan(usize, all_slots.len)];
        const before = if (random.boolean()) (try interfaces.Node.get_firstChild(f.host)) else null;
        switch (random.uintLessThan(u8, 6)) {
            // A child moves among the host's children, or joins them.
            0, 1 => if (before != child) {
                _ = try interfaces.Node.call_insertBefore(f.host, child, before);
            },
            // It leaves the host.
            2 => try append(f.body, child),
            // It takes another name (or the one it has).
            3 => if (nodeOf(child).node_type == dom.NodeBase.ELEMENT_NODE) {
                try setAttribute(child, "slot", names[random.uintLessThan(usize, names.len)]);
            },
            // A slot takes another name.
            4 => try setAttribute(s, "name", names[random.uintLessThan(usize, names.len)]),
            // A slot leaves the shadow tree and comes back as its first or last slot.
            else => {
                if (try interfaces.Node.get_parentNode(s)) |parent| try remove(parent, s);
                try expectAsTheStandard(&f, &all_slots, &children);
                const first = if (random.boolean()) (try interfaces.Node.get_firstChild(f.shadow)) else null;
                _ = try interfaces.Node.call_insertBefore(f.shadow, s, first);
            },
        }
        try expectAsTheStandard(&f, &all_slots, &children);
    }

    // Several children in one insertion: a fragment's, given to the host at once.
    const fragment = try interfaces.Document.call_createDocumentFragment(f.document);
    for (children) |child| try append(fragment, child);
    try expectAsTheStandard(&f, &all_slots, &children);
    try append(f.host, fragment);
    try expectAsTheStandard(&f, &all_slots, &children);
}

test "a slot whose list there was no memory for is read again whole" {
    var f: Fixture = undefined;
    try f.init(std.testing.allocator);
    defer f.deinit();
    const s = try f.slot("");
    try append(f.shadow, s);
    var children: [20]*runtime.Instance = undefined;
    for (&children) |*c| {
        c.* = try f.element("span");
        try append(f.host, c.*);
    }
    try std.testing.expectEqual(children.len, slots.slotState(nodeOf(s)).?.assigned_nodes.items.len);

    // Another slot with its name comes before it: the insertion needs no memory for either list,
    // and a read with none sees no node.
    const first = try f.slot("");
    const state = slots.ownSlotState(nodeOf(first)).?;
    const satellite = state.satellite;
    state.satellite = std.testing.failing_allocator;
    _ = try interfaces.Node.call_insertBefore(f.shadow, first, s);
    try std.testing.expectEqual(@as(?*runtime.Instance, first), algorithms.assignedSlotOf(children[0]));
    try std.testing.expect(!slots.slotState(nodeOf(first)).?.hasAssignedNodes());
    try std.testing.expect(state.stale);
    state.satellite = satellite;
    try expectAsTheStandard(&f, &.{ first, s }, &children);
}

test "a slot that leaves its shadow tree and comes back makes no list of the nodes it finds" {
    var counting = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var f: Fixture = undefined;
    try f.init(counting.allocator());
    defer f.deinit();
    const names = [_][]const u8{ "", "a", "b" };
    var all_slots: [3]*runtime.Instance = undefined;
    for (&all_slots, names) |*s, name| {
        s.* = try f.slot(name);
        try append(f.shadow, s.*);
    }
    // More children than a scratch buffer held (16), most of them the default slot's.
    var children: [40]*runtime.Instance = undefined;
    for (&children, 0..) |*c, i| {
        c.* = try f.element("p");
        if (i % 8 == 7) try setAttribute(c.*, "slot", names[1 + i / 8 % 2]);
        try append(f.host, c.*);
    }
    // The first pair makes what is made once.
    try remove(f.shadow, all_slots[0]);
    try append(f.shadow, all_slots[0]);

    const before = counting.allocations;
    try remove(f.shadow, all_slots[0]);
    try append(f.shadow, all_slots[0]);
    try std.testing.expectEqual(before, counting.allocations);
    try expectAsTheStandard(&f, &all_slots, &children);
}

/// What six changes look at, among the slots and the nodes of the shadow tree, to find who has whom: a child comes to the
/// host, takes another name and leaves it; a slot leaves the tree, takes another name and comes back.
fn looksOfChanges(f: *Fixture, child: *runtime.Instance, s: *runtime.Instance) ![6]u64 {
    var count: u64 = 0;
    const counting = slots.looks.overrideForTest(&count);
    defer counting.restore();
    var found: [6]u64 = undefined;
    const parent = (try interfaces.Node.get_parentNode(s)).?;
    try append(f.host, child);
    found[0] = count;
    try setAttribute(child, "slot", "n2");
    found[1] = count - found[0];
    try remove(f.host, child);
    found[2] = count - found[0] - found[1];
    count = 0;
    try remove(parent, s);
    found[3] = count;
    count = 0;
    try setAttribute(s, "name", "another");
    found[4] = count;
    count = 0;
    try append(parent, s);
    found[5] = count;
    return found;
}

test "a child, and a slot, that comes, goes or takes another name costs no walk of a tree with many slots" {
    var f: Fixture = undefined;
    try f.init(std.testing.allocator);
    defer f.deinit();
    // A grid: a row an element, a cell a slot of its own, for a child of the host each.
    var name_buffer: [16]u8 = undefined;
    var last: *runtime.Instance = undefined;
    for (0..40) |r| {
        const row = try f.element("p");
        for (0..10) |c| {
            const name = try std.fmt.bufPrint(&name_buffer, "n{d}", .{r * 10 + c});
            last = try f.slot(name);
            try append(row, last);
            const cell = try f.element("i");
            try setAttribute(cell, "slot", name);
            try append(f.host, cell);
        }
        try append(f.shadow, row);
    }
    const child = try f.element("b");
    try setAttribute(child, "slot", "n1");
    const looked_at = try looksOfChanges(&f, child, last);
    errdefer std.debug.print("looked at {any}\n", .{looked_at});
    for (looked_at) |count| try std.testing.expect(count <= 24);
}

test "a shadow root keeps one word for its slots, and the first of them makes one block for all" {
    // An index of 72 bytes was in the state of every shadow root, and thousands are made for a page's styles alone (GitHub #876).
    try std.testing.expectEqual(@sizeOf(usize), @sizeOf(slots.RootSlots));
    // The whole state of a root with no slot: 456 bytes before. (Eight are the number its tree's getElementById() answers are kept
    // by, dom.tree_ordered_map.)
    try std.testing.expect(@sizeOf(interfaces.ShadowRoot.State) <= 392);
    var counting = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var f: Fixture = undefined;
    try f.init(counting.allocator());
    defer f.deinit();
    // The first child makes what a tree's first change makes.
    try append(f.shadow, try f.element("p"));
    const children = [_]*runtime.Instance{ try f.element("p"), try f.slot("a"), try f.slot("b"), try f.slot("a"), try f.element("p") };
    var made: [children.len]usize = undefined;
    for (children, &made) |child, *count| {
        const before = counting.allocations;
        try append(f.shadow, child);
        count.* = counting.allocations - before;
    }
    try std.testing.expectEqual([_]usize{ 0, 1, 0, 0, 0 }, made);
}

/// What sends `node` through its destruction chain, for a node that its creator holds.
fn chainOf(node: *runtime.Instance) dom.plain_teardown.Words {
    return dom.plain_teardown.refusedBy(nodeOf(node));
}

test "a slot owns nothing until its nodes are asked for, and is freed as any element is" {
    var f: Fixture = undefined;
    try f.init(std.testing.allocator);
    defer f.deinit();
    const plain = try f.element("p");
    const s = try f.slot("a");
    try std.testing.expect(chainOf(s).eql(chainOf(plain)));
    // In a shadow tree, named, renamed and with a node of the host's.
    try append(f.shadow, plain);
    try append(f.shadow, s);
    const child = try f.element("span");
    try setAttribute(child, "slot", "b");
    try append(f.host, child);
    try setAttribute(s, "name", "b");
    try std.testing.expectEqual(@as(?*runtime.Instance, s), algorithms.assignedSlotOf(child));
    try std.testing.expect(chainOf(s).eql(chainOf(plain)));
    // A read of its nodes makes its list.
    try std.testing.expectEqual(@as(usize, 1), slots.slotState(nodeOf(s)).?.assigned_nodes.items.len);
    try std.testing.expect(chainOf(s).contains(.object) and !chainOf(plain).contains(.object));

    // So does assign(), in whatever tree the slot is.
    const given = try f.slot("");
    try append(f.shadow, given);
    try std.testing.expect(chainOf(given).eql(chainOf(plain)));
    try algorithms.assign(std.testing.allocator, given, &.{});
    try std.testing.expect(chainOf(given).eql(chainOf(plain)));
    try algorithms.assign(std.testing.allocator, given, &.{child});
    try std.testing.expect(chainOf(given).contains(.object));
}

test "a slot's copy is born with its source's name, and nothing else of its state" {
    var f: Fixture = undefined;
    try f.init(std.testing.allocator);
    defer f.deinit();
    const from = try f.element("div");
    const named = try f.slot("a");
    const default = try f.slot("");
    try append(from, named);
    try append(from, default);
    // Renamed since it was made, and assigned a node.
    try setAttribute(named, "name", "title");
    const other = try f.element("i");
    try append(f.body, other);
    try algorithms.assign(std.testing.allocator, named, &.{other});

    const copy = try interfaces.Node.call_cloneNode(from, .{ .was_passed = true, .value = true });
    const named_copy = (try interfaces.Node.get_firstChild(copy)).?;
    const default_copy = (try interfaces.Node.get_lastChild(copy)).?;
    try std.testing.expectEqual(slots.ownSlotState(nodeOf(named)).?.name, slots.ownSlotState(nodeOf(named_copy)).?.name);
    try std.testing.expect(slots.ownSlotState(nodeOf(named_copy)).?.name != .empty);
    try std.testing.expectEqual(.empty, slots.ownSlotState(nodeOf(default_copy)).?.name);
    try std.testing.expectEqual(@as(usize, 0), slots.ownSlotState(nodeOf(named_copy)).?.manually_assigned_nodes.items.len);

    // Found by it in a shadow tree, and by another once it has one.
    const title = try f.element("h2");
    try setAttribute(title, "slot", "title");
    try append(f.host, title);
    try append(f.host, try f.text("t"));
    try append(f.shadow, copy);
    try std.testing.expectEqual(@as(?*runtime.Instance, named_copy), algorithms.assignedSlotOf(title));
    try std.testing.expectEqual(@as(?*runtime.Instance, default_copy), algorithms.assignedSlotOf((try interfaces.Node.get_lastChild(f.host)).?));
    try setAttribute(named_copy, "name", "other");
    try std.testing.expectEqual(@as(?*runtime.Instance, null), algorithms.assignedSlotOf(title));
}
