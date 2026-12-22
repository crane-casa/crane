//! A tree scope's ID and name maps are keyed by the number of a value's record (dom.attribute_values), and a reader that
//! asks for one text again and again keeps the number it was given: dom.CallText for a String a script passes,
//! selector.cache.Narrowing for a selector's ID (lane sel667 round 7, GitHub #595, #668).
//!
//! Neither counts a reference to the record. A record can go and its number be another value's before the map or the reader
//! is asked again, so what these tests free and make again is a record between two look-ups of its number. A Debug build
//! stamps a number with 8 bits that move each time its slot is freed: the number comes round after 256 frees, which
//! `Page.spend` makes, so that these tests see in a Debug build what any other build sees at the first.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const testing = std.testing;
const map = dom.tree_ordered_map;

const html_ns = "http://www.w3.org/1999/xhtml";

fn str(value: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(value);
}

/// A value too long to wait for its next use once no attribute has it (attribute_values.Table's ring takes records of 256
/// bytes at most): its record is freed at its last release, and its number is the next one given out.
fn long(comptime letter: u8) []const u8 {
    return &struct {
        const text: [300]u8 = @splat(letter);
    }.text;
}

/// A text as a direct member is given it, with room for `long`'s.
const Kept = dom.CallText.Kept(300);

const Page = struct {
    ctx: runtime.ContextData,
    document: *runtime.Instance,
    body: *runtime.Instance,

    fn init(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        runtime.initializeRuntime(testing.allocator);
        self.ctx = try runtime.ContextData.init(testing.allocator, .{});
        self.document = try interfaces.Document.init(testing.allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        const html = try self.make("html");
        _ = try interfaces.Node.call_appendChild(self.document, html);
        self.body = try self.make("body");
        _ = try interfaces.Node.call_appendChild(html, self.body);
    }

    fn deinit(self: *Page) void {
        interfaces.Document.deinit(self.document);
        self.ctx.deinit();
        runtime.deinitializeRuntime();
    }

    fn make(self: *Page, tag: []const u8) !*runtime.Instance {
        return interfaces.Document.call_createElementNS(self.document, str(html_ns), str(tag), .notPassed());
    }

    fn add(self: *Page, tag: []const u8) !*runtime.Instance {
        const element = try self.make(tag);
        _ = try interfaces.Node.call_appendChild(self.body, element);
        return element;
    }

    fn values(self: *Page) *const dom.attribute_values.Table {
        return dom.attribute_values.tableOf(runtime.BrowserScope.ofInstance(self.document)).?;
    }

    fn byId(self: *Page, id: []const u8) !?*runtime.Instance {
        return interfaces.Document.call_getElementById(self.document, str(id));
    }

    /// What a direct member answers of `text` (NonElementParentNode's direct_getElementById).
    fn known(self: *Page, text: *dom.CallText) !?*runtime.Instance {
        const node = try map.knownElementById(dom.instance_bridge.getNodeBase(self.document).?, text) orelse return null;
        return node.instance();
    }

    /// Give the number freed last to 255 values, one after another, which each free it again: what is left of the turn a
    /// Debug build's stamp makes.
    fn spend(self: *Page) !void {
        const other = try self.make("p");
        defer dom.node_creation.destroyUninserted(other);
        for (0..255) |_| {
            try set(other, "data-x", long('x'));
            try unset(other, "data-x");
        }
    }
};

fn set(element: *runtime.Instance, name: []const u8, value: []const u8) !void {
    try interfaces.Element.call_setAttribute(element, str(name), .{ .domstring = str(value) });
}

fn unset(element: *runtime.Instance, name: []const u8) !void {
    try interfaces.Element.call_removeAttribute(element, str(name));
}

/// The number of `element`'s value of `name`.
fn number(element: *runtime.Instance, name: []const u8) u32 {
    return @backingInt(dom.element_data.of(element).?.findValueId(null, name).?);
}

const Counting = struct {
    inner: std.mem.Allocator,
    made: usize = 0,

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.made += 1;
        return self.inner.rawAlloc(len, alignment, ra);
    }
    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        return self.inner.rawResize(memory, alignment, new_len, ra);
    }
    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        return self.inner.rawRemap(memory, alignment, new_len, ra);
    }
    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.inner.rawFree(memory, alignment, ra);
    }
};

test "an ID the document never had takes no copy of its text" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    var counting: Counting = .{ .inner = testing.allocator };
    map.useAllocatorForTest(page.document, counting.allocator());
    const element = try page.add("div");
    var buffer: [16]u8 = undefined;
    for (0..200) |n| try set(element, "id", try std.fmt.bufPrint(&buffer, "id-{d}", .{n}));
    try testing.expectEqual(element, try page.byId("id-199"));
    try testing.expectEqual(null, try page.byId("id-198"));
    // The table's own growth to the 65 keys it keeps at most, and nothing a key.
    if (counting.made > 8) {
        std.debug.print("200 new IDs made {d} allocations in the map\n", .{counting.made});
        return error.AnAllocationForEachKey;
    }
}

test "a text and a selector asked for again are looked up by their bytes once" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const element = try page.add("div");
    try set(element, "id", "app");
    var kept: Kept = .of("app");
    const text = &kept.text;
    const before = page.values().finds;
    for (0..5) |_| try testing.expectEqual(element, try page.known(text));
    try testing.expectEqual(1, page.values().finds - before);

    _ = try interfaces.Document.call_querySelector(page.document, str("#app > b"));
    const asked = page.values().finds;
    for (0..5) |_| try testing.expectEqual(null, try interfaces.Document.call_querySelector(page.document, str("#app > b")));
    try testing.expectEqual(asked, page.values().finds);

    // Set to the value it has, the element stays where the maps have it, first in its order.
    try set(element, "id", "app");
    try testing.expectEqual(element, try page.known(text));
}

test "a number given to another value between two look-ups answers for the value that has it now" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const a = try page.add("div");
    const b = try page.add("div");
    try set(a, "id", long('a'));
    const was = number(a, "id");

    // A String's kept number, a selector's, and the map's own key: each has it now.
    var kept: Kept = .of(long('a'));
    const text = &kept.text;
    try testing.expectEqual(a, try page.known(text));
    const selector = comptime "#" ++ long('a');
    try testing.expectEqual(a, try interfaces.Document.call_querySelector(page.document, str(selector)));

    try unset(a, "id");
    try testing.expectEqual(null, try page.known(text));
    try page.spend();
    try set(b, "id", long('b'));
    // The very number, or this test shows nothing.
    try testing.expectEqual(was, number(b, "id"));

    try testing.expectEqual(null, try page.known(text));
    try testing.expectEqual(null, try interfaces.Document.call_querySelector(page.document, str(selector)));
    try testing.expectEqual(null, try page.byId(long('a')));
    // The map kept an emptied place under the number: it is the new value's, with its one element.
    try testing.expectEqual(b, try page.byId(long('b')));
    try testing.expectEqual(1, map.inspect(page.document, .id, long('b')).?.count);
    try testing.expectEqual(0, map.inspect(page.document, .id, long('a')).?.count);

    // And the first value again, under a number of its own, for the String that keeps the old one.
    try set(a, "id", long('a'));
    try testing.expect(number(a, "id") != was);
    try testing.expectEqual(a, try page.byId(long('a')));
    try testing.expectEqual(a, try page.known(text));
    try testing.expectEqual(b, try page.byId(long('b')));
}

test "an element renamed while it is another's namesake leaves the maps by the value it had" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const first = try page.add("img");
    const second = try page.add("img");
    // The old value's record has no other holder when the change steps read it.
    try set(first, "name", long('n'));
    try set(second, "name", long('n'));
    try testing.expectEqual(2, map.named(page.document, .document, long('n')).count);
    try set(first, "name", long('m'));
    try testing.expectEqual(second, map.named(page.document, .document, long('n')).first);
    try set(second, "name", long('m'));
    try testing.expect(!map.isNamed(page.document, .document, long('n')));
    try testing.expectEqual(2, map.named(page.document, .document, long('m')).count);
    try testing.expect(!map.inspect(page.document, .document_named, long('m')).?.degraded);
    // An image's ID names it while it has a name: both in one map, under two numbers, or under one.
    try set(first, "id", long('i'));
    try testing.expectEqual(first, map.named(page.document, .document, long('i')).first);
    try set(first, "id", long('m'));
    try testing.expectEqual(2, map.named(page.document, .document, long('m')).count);
    try testing.expect(!map.isNamed(page.document, .document, long('i')));
    try unset(first, "name");
    try testing.expectEqual(second, map.named(page.document, .document, long('m')).first);
    try testing.expectEqual(first, try page.byId(long('m')));
}

test "randomized: values that are freed at once and numbers that come round answer as a list of who has what" {
    for ([_]u64{ 1, 7, 0xdecaf }) |seed| try randomized(seed);
}

fn randomized(seed: u64) !void {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const texts = [_][]const u8{ long('a'), long('b'), long('c'), long('d'), "short" };
    var known: [texts.len]Kept = undefined;
    for (&known, texts) |*kept, text| kept.* = .of(text);
    var elements: [3]*runtime.Instance = undefined;
    for (&elements) |*element| element.* = try page.add("div");
    var has: [elements.len]?usize = @splat(null);
    var prng = std.Random.DefaultPrng.init(seed);
    const random = prng.random();
    for (0..3000) |step| {
        const at = random.uintLessThan(usize, elements.len);
        if (random.uintLessThan(u8, 3) == 0) {
            if (has[at] != null) try unset(elements[at], "id");
            has[at] = null;
        } else {
            const value = random.uintLessThan(usize, texts.len);
            try set(elements[at], "id", texts[value]);
            has[at] = value;
        }
        for (texts, &known, 0..) |text, *kept, value| {
            const wanted: ?*runtime.Instance = for (has, elements) |id, element| {
                if (id == value) break element;
            } else null;
            // A direct member asks the generic one for a first element nobody has looked for yet.
            const direct = page.known(&kept.text) catch wanted;
            const generic = try page.byId(text);
            if (direct != wanted or generic != wanted) {
                std.debug.print("step {d}, value {d} (seed {d}): direct {?*}, generic {?*}, wanted {?*}\n", .{ step, value, seed, direct, generic, wanted });
                return error.AnotherValuesElement;
            }
        }
    }
    try testing.expect(!map.inspect(page.document, .id, "short").?.degraded);
}
