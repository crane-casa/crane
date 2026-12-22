//! GitHub #653 (lane ins653 D13): one child joining, leaving or renamed in a shadow host changes
//! its slot's assigned nodes by itself alone - the list the standard's "assign slottables" writes,
//! without writing it again from every child of the host.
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
        var found: std.ArrayListUnmanaged(slots.NodeRef) = .empty;
        defer found.deinit(allocator);
        try algorithms.findSlottables(allocator, nodeOf(s), &found);
        const assigned = try algorithms.assignedNodes(allocator, s, false, false);
        defer allocator.free(assigned);
        try std.testing.expectEqual(found.items.len, assigned.len);
        for (found.items, assigned) |ref, node| try std.testing.expectEqual(ref.instance, node);
    }
    for (children) |child| {
        const expected: ?*runtime.Instance = if (algorithms.findSlot(nodeOf(child), false)) |s| s.registeredInstance() else null;
        try std.testing.expectEqual(expected, algorithms.assignedSlotOf(child));
    }
    _ = f;
}

test "after any run of changes each slot has the nodes the standard finds, in tree order" {
    var f: Fixture = undefined;
    try f.init(std.testing.allocator);
    defer f.deinit();
    const names = [_][]const u8{ "", "a", "b" };

    // Two slots for each name: the first of a name in tree order has its nodes.
    var all_slots: [6]*runtime.Instance = undefined;
    for (&all_slots, 0..) |*s, i| {
        s.* = try f.slot(names[i % 3]);
        try append(f.shadow, s.*);
    }
    var children: [12]*runtime.Instance = undefined;
    for (&children, 0..) |*c, i| {
        c.* = if (i % 4 == 3) try f.text("t") else try f.element("span");
        try append(f.host, c.*);
    }
    try expectAsTheStandard(&f, &all_slots, &children);

    var prng = std.Random.DefaultPrng.init(653);
    const random = prng.random();
    for (0..400) |_| {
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

test "a slot that ran out of memory is given the standard's steps when it next changes" {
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
    const state = slots.slotState(nodeOf(s)).?;
    try std.testing.expect(state.exact);

    // The whole list past its scratch buffer, with no memory: nothing changes, and the list is no
    // longer known to be exact.
    try std.testing.expectError(error.OutOfMemory, algorithms.assignSlottables(std.testing.failing_allocator, nodeOf(s)));
    try std.testing.expect(!state.exact);
    try expectAsTheStandard(&f, &.{s}, &children);

    // The next change writes the whole list.
    try remove(f.host, children[3]);
    try std.testing.expect(state.exact);
    try expectAsTheStandard(&f, &.{s}, &children);
    try append(f.body, children[3]);
}
