//! What making a computed declaration allocates (GitHub #598 round 3): its
//! element is held in the declaration's own State, so a getComputedStyle with
//! no pseudo-element makes no block beside it. It made one of 160 bytes and
//! freed it at its end - about 1,400 instructions of the 13,500 a call costs.
//! Blink's CSSComputedStyleDeclaration is one object, its element and pseudo
//! id in it (core/css/css_computed_style_declaration.h). A pseudo-element's
//! name is the rare part: one block, made when first needed. (Script's own
//! getComputedStyle of an element makes no declaration at all: engines/v8
//! held_objects.zig, tests/html/bst598_held_style_test.zig.)
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const Page = struct {
    scope: runtime.BrowserScope,
    context: runtime.ContextData,
    window: *runtime.Instance = undefined,
    target: *runtime.Instance = undefined,

    fn init(self: *Page) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = .init(testing.allocator), .context = try runtime.ContextData.init(testing.allocator, .{}) };
        errdefer self.context.deinit();
        errdefer self.scope.deinit();
        self.context.browser_scope = &self.scope;
        self.window = try interfaces.Window.init(testing.allocator, &self.context);
        errdefer runtime.Instance.deinit(self.window);
        const document = try interfaces.Document.init(testing.allocator, &self.context);
        try dom.document_internals.setContentType(document, "text/html");
        try dom.document_internals.setDocumentType(document, .html);
        dom.window_globals.setDocument(self.window, document);
        dom.document_browsing_context.setWindow(document, self.window);
        const root = try interfaces.Document.call_createElement(document, .initInterned("html"), .notPassed());
        _ = try interfaces.Node.call_appendChild(document, root);
        self.target = try interfaces.Document.call_createElement(document, .initInterned("div"), .notPassed());
        _ = try interfaces.Node.call_appendChild(root, self.target);
    }

    fn deinit(self: *Page) void {
        runtime.Instance.deinit(self.window);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.context.deinit();
    }

    /// The allocations making a declaration with `args` takes from the
    /// allocator it is given.
    fn allocationsOf(self: *Page, args: anytype) !usize {
        var counting = testing.FailingAllocator.init(testing.allocator, .{});
        // The realm's allocator is the declaration's.
        const realm_allocator = self.context.allocator;
        self.context.allocator = counting.allocator();
        defer self.context.allocator = realm_allocator;
        const style = try interfaces.CSSStyleProperties.initWith(counting.allocator(), &self.context, args);
        const made = counting.allocations;
        runtime.Instance.deinit(style);
        try testing.expectEqual(counting.allocations, counting.deallocations);
        return made;
    }
};

test "bst598: a computed declaration of an element allocates nothing an inline one does not" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const inline_style = try page.allocationsOf(.{ .inline_owner = page.target });
    const plain = try page.allocationsOf(.{ .computed_for = dom.style.ComputedFor{ .element = page.target } });
    try testing.expectEqual(inline_style, plain);
}

test "bst598: a computed declaration of a pseudo-element, or of none, makes its one rare block" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    const plain = try page.allocationsOf(.{ .inline_owner = page.target });
    const none = try page.allocationsOf(.{ .computed_for = dom.style.ComputedFor{ .element = page.target, .no_object = true } });
    const before = try page.allocationsOf(.{ .computed_for = dom.style.ComputedFor{ .element = page.target, .pseudo = "::before" } });
    try testing.expectEqual(plain + 1, none);
    // The block and the name's copy.
    try testing.expectEqual(plain + 2, before);
}

/// An allocator that knows its own blocks: `foreign` counts the frees of a
/// block another one made. All of them come from testing.allocator, so such a
/// free is counted here rather than a crash.
const Owned = struct {
    live: std.AutoHashMapUnmanaged(usize, void) = .empty,
    foreign: usize = 0,

    fn allocator(self: *Owned) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, return_address: usize) ?[*]u8 {
        const self: *Owned = @ptrCast(@alignCast(context));
        self.live.ensureUnusedCapacity(testing.allocator, 1) catch return null;
        const block = testing.allocator.rawAlloc(len, alignment, return_address) orelse return null;
        self.live.putAssumeCapacity(@intFromPtr(block), {});
        return block;
    }

    // A list that grows moves to a new block.
    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(context: *anyopaque, block: []u8, alignment: std.mem.Alignment, return_address: usize) void {
        const self: *Owned = @ptrCast(@alignCast(context));
        if (!self.live.remove(@intFromPtr(block.ptr))) self.foreign += 1;
        testing.allocator.rawFree(block, alignment, return_address);
    }
};

test "bst598: a declaration whose block has another allocator than its realm frees what the block wrote with the block's" {
    var page: Page = undefined;
    try page.init();
    defer page.deinit();
    // The element's inline block is made here, with the page's allocator.
    const first = try interfaces.HTMLElement.get_style(page.target);
    try interfaces.CSSStyleDeclaration.set_cssText(first, .initInterned("color: red; --a: 1; margin-left: 2px"));

    var owned: Owned = .{};
    defer owned.live.deinit(testing.allocator);
    const page_allocator = page.context.allocator;
    page.context.allocator = owned.allocator();
    defer page.context.allocator = page_allocator;
    // A second declaration over the same block, made while the realm's
    // allocator is another one.
    const style = try interfaces.CSSStyleProperties.initWith(page.context.allocator, &page.context, .{ .inline_owner = page.target });
    defer runtime.Instance.deinit(style);

    // The foreign frees of each, counted apart.
    var foreign: [3]usize = undefined;
    var text = try interfaces.CSSStyleDeclaration.get_cssText(style);
    try testing.expectEqualStrings("color: red; --a: 1; margin-left: 2px;", text.asSlice());
    text.deinit(page.context.allocator);
    foreign[0] = owned.foreign;
    var value = try interfaces.CSSStyleDeclaration.call_getPropertyValue(style, .initInterned("margin-left"));
    try testing.expectEqualStrings("2px", value.asSlice());
    value.deinit(page.context.allocator);
    foreign[1] = owned.foreign - foreign[0];
    var old = try interfaces.CSSStyleDeclaration.call_removeProperty(style, .initInterned("margin-left"));
    try testing.expectEqualStrings("2px", old.asSlice());
    old.deinit(page.context.allocator);
    foreign[2] = owned.foreign - foreign[0] - foreign[1];
    try testing.expectEqualSlices(usize, &.{ 0, 0, 0 }, &foreign);
}
