//! The table of the lists that a document remembers by what they were asked for (dom.kept_lists), against a model: which list a call
//! answers with, how many the document has, and how large its table is, while lists come and go and their roots change their document.
//!
//! Engine-free: a list a getter returns is the test's to free, as its wrapper's collection does (`runtime.gc.onObjectFreed`).
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const real_nodes = @import("real_nodes.zig");

const names = [_][]const u8{ "a", "b", "ab", "c", "row", "cell", "row cell", "sixteen letters.", "seventeen letters", "a name of more than thirty-two bytes", "*", "A" };
const spaces = [_]?[]const u8{ null, "", "a", "ab", "urn:x", "*" };

const Key = struct {
    document: u8,
    root: u8,
    kind: dom.kept_lists.Kind,
    name: u8,
    /// Of `spaces`, with "" as null (DOM 4.2.6 step 1).
    space: u8 = 0,
};

const Model = std.AutoHashMapUnmanaged(Key, *runtime.Instance);

const Page = struct {
    nodes: real_nodes.Nodes,
    documents: [2]*runtime.Instance,
    /// Which document each root is of.
    of: [roots]u8 = @splat(0),
    elements: [roots]*runtime.Instance,
    model: Model = .empty,

    const roots = 24;

    fn open(self: *Page) !void {
        try self.nodes.open(testing.allocator);
        errdefer self.nodes.close();
        self.of = @splat(0);
        self.model = .empty;
        for (&self.documents) |*document| {
            document.* = try self.nodes.document();
            try self.nodes.append(document.*, try self.nodes.element(document.*, "html"));
        }
        for (&self.elements) |*element| {
            element.* = try self.nodes.element(self.documents[0], "div");
            try self.nodes.append((try interfaces.Document.get_documentElement(self.documents[0])).?, element.*);
        }
    }

    fn close(self: *Page) void {
        var lists = self.model.valueIterator();
        while (lists.next()) |list| runtime.gc.onObjectFreed(list.*);
        self.model.deinit(testing.allocator);
        self.nodes.close();
    }

    /// What the page's call answers with for `key`, whose root is of its document now.
    fn ask(self: *Page, key: Key) !*runtime.Instance {
        const name = real_nodes.str(names[key.name]);
        const root = self.elements[key.root];
        const space: ?runtime.DOMString = if (spaces[key.space]) |text| real_nodes.str(text) else null;
        return switch (key.kind) {
            .class_names => interfaces.Element.call_getElementsByClassName(root, name),
            .qualified_name => interfaces.Element.call_getElementsByTagName(root, name),
            .namespace_local_name => interfaces.Element.call_getElementsByTagNameNS(root, space, name),
            .elements_by_name => interfaces.Document.call_getElementsByName(self.documents[key.document], name),
        };
    }

    /// Every list of the model is the one its call answers with; the documents have as many, in tables no larger than those need.
    fn check(self: *Page) !void {
        var alive: [2]usize = @splat(0);
        var entries = self.model.iterator();
        while (entries.next()) |entry| {
            alive[entry.key_ptr.document] += 1;
            // (A root that moved asks its new document.)
            if (entry.key_ptr.kind != .elements_by_name and self.of[entry.key_ptr.root] != entry.key_ptr.document) continue;
            try testing.expectEqual(entry.value_ptr.*, try self.ask(entry.key_ptr.*));
        }
        for (self.documents, alive) |document, count| try testing.expectEqual(count, dom.tree_ordered_map.cachedLiveCollections(document));
    }
};

test "a call answers with the list that was made for the same words while it lives, and with a new one after it" {
    var random: std.Random.DefaultPrng = .init(testing.random_seed);
    const pick = random.random();
    var page: Page = undefined;
    try page.open();
    defer page.close();
    var most: usize = 0;
    for (0..12_000) |step| {
        // Times in which much is kept, and times in which nearly nothing is.
        const drops: u8 = if (step / 1500 % 2 == 0) 30 else 85;
        switch (pick.uintLessThan(u8, 100)) {
            // A root goes to the other document, and its lists stay with it: asked again, it starts over there.
            0 => {
                const root = pick.uintLessThan(u8, Page.roots);
                page.of[root] ^= 1;
                _ = try interfaces.Document.call_adoptNode(page.documents[page.of[root]], page.elements[root]);
            },
            else => |of| if (of < drops) {
                // One of them ends.
                const count = page.model.count();
                if (count == 0) continue;
                var keys = page.model.keyIterator();
                for (0..pick.uintLessThan(u32, count)) |_| _ = keys.next();
                const key = keys.next().?.*;
                runtime.gc.onObjectFreed(page.model.fetchRemove(key).?.value);
            } else {
                const root = pick.uintLessThan(u8, Page.roots);
                const kind = pick.enumValue(dom.kept_lists.Kind);
                var key: Key = .{ .document = page.of[root], .root = root, .kind = kind, .name = pick.uintLessThan(u8, names.len) };
                if (kind == .elements_by_name) {
                    key.root = 0;
                    key.document = pick.uintLessThan(u8, 2);
                }
                if (kind == .namespace_local_name) key.space = pick.uintLessThan(u8, spaces.len);
                const list = try page.ask(key);
                // "" is null.
                if (key.space == 1) key.space = 0;
                const known = try page.model.getOrPut(testing.allocator, key);
                if (known.found_existing) try testing.expectEqual(known.value_ptr.*, list) else {
                    // No other key has it.
                    var others = page.model.iterator();
                    while (others.next()) |other| if (other.value_ptr != known.value_ptr) try testing.expect(other.value_ptr.* != list);
                    known.value_ptr.* = list;
                }
            },
        }
        most = @max(most, page.model.count());
        if (step % 500 == 0) try page.check();
    }
    try page.check();
    try testing.expect(most > 100);
    // Whatever was in it, a table that is asked for a few at a time becomes small again.
    for (0..20_000) |i| {
        var buffer: [24]u8 = undefined;
        for (0..2) |document| {
            const list = try interfaces.Document.call_getElementsByName(page.documents[document], real_nodes.str(try std.fmt.bufPrint(&buffer, "n{d}", .{i})));
            runtime.gc.onObjectFreed(list);
        }
    }
    try page.check();
    for (page.documents) |document| {
        const places = dom.tree_ordered_map.listPlaces(document);
        try testing.expect(places.capacity <= 8 * (dom.tree_ordered_map.cachedLiveCollections(document) + 4));
    }
}

test "with no memory to remember it, a list is made all the same, and the next call makes another" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(failing.allocator());
    defer nodes.close();
    const document = try nodes.document();
    try nodes.append(document, try nodes.element(document, "html"));
    var kept: [40]*runtime.Instance = undefined;
    var buffer: [24]u8 = undefined;
    // Whatever allocation fails, what is made is whole, and what is remembered is the list that was made for the name.
    for (0..12) |fails| {
        for (&kept, 0..) |*list, i| {
            const name = try std.fmt.bufPrint(&buffer, "n{d}-{d}", .{ fails, i });
            failing.fail_index = if (i == 11 + fails) failing.alloc_index else std.math.maxInt(usize);
            const made = interfaces.Document.call_getElementsByName(document, real_nodes.str(name));
            failing.fail_index = std.math.maxInt(usize);
            list.* = made catch try interfaces.Document.call_getElementsByName(document, real_nodes.str(name));
            try testing.expectEqual(@as(u32, 0), try interfaces.NodeList.get_length(list.*));
        }
        for (&kept, 0..) |*list, i| {
            const name = try std.fmt.bufPrint(&buffer, "n{d}-{d}", .{ fails, i });
            const again = try interfaces.Document.call_getElementsByName(document, real_nodes.str(name));
            if (again != list.*) runtime.gc.onObjectFreed(again);
        }
        for (kept) |list| runtime.gc.onObjectFreed(list);
    }
}
