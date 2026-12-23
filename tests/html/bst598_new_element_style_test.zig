//! Lane bst598 (GitHub #766): what the first property that script gives a new element's style takes. The element has no
//! style attribute and no style state yet: its state is made with the place of the first declaration beside it, and its
//! attribute list, which says that it has a style attribute whose text nobody has read, is one for all such elements
//! (dom.element_data `AttributeList.styled`). Script sees each element's own attribute, whatever becomes of the others'.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const engine = @import("engine");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const base_url = "https://bst598-new-element.test/page.html";

const Page = struct {
    browser: *Browser,

    fn open(allocator: std.mem.Allocator) !Page {
        const browser = try Browser.init(allocator, .{ .snapshot_path = "", .general_memory = .host, .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(
            \\<!doctype html><body><main id=main></main>
            \\<script>
            \\  const made = (steps, name = 'i') => { const e = document.createElement(name); steps(e.style, e); return e; };
            \\  const red = (s) => { s.color = 'red'; };
            \\  const text = (...elements) => elements.map((e) => e.outerHTML).join('');
            \\</script>
        , .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn run(self: Page, source: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        try context.runScript(source);
    }

    /// The completion of `source`, a block of its own, ToString'd.
    fn expectText(self: Page, source: []const u8, expected: []const u8) !void {
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        const block = try std.fmt.allocPrint(testing.allocator, "{{ {s} }}", .{source});
        defer testing.allocator.free(block);
        const text = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = block }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
        defer testing.allocator.free(text);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, text);
    }

    /// The style state of the element `source` evaluates to; null for none.
    fn styleOf(self: Page, source: []const u8) !?*const dom.style.ElementStyle {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        return dom.style.element_style.existingOf(engine.convertToPlatformObject(self.browser.getRealm() orelse return error.NoRealm, held.borrow()) orelse return error.NoElement);
    }

    /// The attribute list of the element `source` evaluates to; null for none.
    fn listOf(self: Page, source: []const u8) !?*const dom.element_data.AttributeList {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        const element = engine.convertToPlatformObject(self.browser.getRealm() orelse return error.NoRealm, held.borrow()) orelse return error.NoElement;
        return (dom.element_data.of(element) orelse return error.NoElement).data.attrs;
    }
};

fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

test "bst598 new element: those that CSSOM alone gave a style attribute have one list, until somebody reads or changes theirs" {
    const page = try Page.open(testing.allocator);
    defer page.close();
    try page.run("globalThis.es = [made(red), made((s) => { s.left = '1px'; }, 'p'), made((s) => { s.setProperty('--x', 'y'); }), made(red), made(red), made(red), made(red), made((s, e) => { e.className = 'c'; s.top = '2px'; })];");
    const list = (try page.listOf("es[0]")) orelse return error.NoList;
    for ([_][]const u8{ "es[1]", "es[2]", "es[3]", "es[4]", "es[5]", "es[6]" }) |element| {
        errdefer std.debug.print("{s}\n", .{element});
        try testing.expectEqual(list, (try page.listOf(element)) orelse return error.NoList);
    }
    // One with an attribute already has its own.
    try testing.expect((try page.listOf("es[7]")).? != list);
    // A reader, a new attribute, the attribute's change and its removal each concern one element.
    try page.expectText("es[0].getAttribute('style')", "color: red;");
    try page.run("es[1].title = 't'; es[3].setAttribute('style', 'top: 3px'); es[4].removeAttribute('style'); es[5].style.color = 'blue';");
    try testing.expect((try page.listOf("es[0]")).? != list);
    try testing.expect((try page.listOf("es[1]")).? != list);
    try testing.expect((try page.listOf("es[3]")).? != list);
    try testing.expectEqual(null, try page.listOf("es[4]"));
    try testing.expectEqual(list, (try page.listOf("es[5]")).?);
    try testing.expectEqual(list, (try page.listOf("es[2]")).?);
    try page.expectText("text(...es)", "<i style=\"color: red;\"></i><p style=\"left: 1px;\" title=\"t\"></p><i style=\"--x: y;\"></i><i style=\"top: 3px\"></i><i></i><i style=\"color: blue;\"></i><i style=\"color: red;\"></i><i class=\"c\" style=\"top: 2px;\"></i>");
    try page.run("es[4].style.color = 'green';");
    try testing.expectEqual(list, (try page.listOf("es[4]")).?);
    try page.expectText("text(es[4])", "<i style=\"color: green;\"></i>");
}

test "bst598 new element: copies, adoption, the Attr and a second declaration are each element's own" {
    const page = try Page.open(testing.allocator);
    defer page.close();
    for ([_][2][]const u8{
        .{ "const a = made(red), b = a.cloneNode(), c = a.cloneNode(); a.style.color = 'blue'; b.style.left = '1px'; text(a, b, c)", "<i style=\"color: blue;\"></i><i style=\"color: red; left: 1px;\"></i><i style=\"color: red;\"></i>" },
        .{ "const a = made(red), b = made(red); a.isEqualNode(b) + ',' + a.isEqualNode(made((s) => { s.color = 'blue'; }))", "true,false" },
        .{ "const a = made(red), b = made(red); const node = a.removeAttributeNode(a.getAttributeNode('style')); node.value += ' left: 1px'; b.setAttributeNode(node); text(a, b) + b.style.left", "<i></i><i style=\"color: red; left: 1px\"></i>1px" },
        .{ "const a = made(red); const other = document.implementation.createHTMLDocument(''); other.body.append(other.importNode(a), other.adoptNode(a)); other.body.innerHTML", "<i style=\"color: red;\"></i><i style=\"color: red;\"></i>" },
        .{ "const a = made((s) => { s.color = 'red'; s.left = '1px'; s.margin = '1px 2px'; s.color = 'blue'; s.removeProperty('left'); }); text(a) + a.style.length", "<i style=\"color: blue; margin: 1px 2px;\"></i>5" },
        .{ "const a = made((s) => { s.cssText = 'top: 1px; left: 2px'; s.color = 'red'; }); a.style.cssText = ''; a.style.color = 'red'; text(a, made((s) => { s.cssText = 'top: 1px'; }))", "<i style=\"color: red;\"></i><i style=\"top: 1px;\"></i>" },
        .{ "const a = made(red); a.style.color = ''; a.style.color = 'red'; a.style.color = 'nonsense'; const b = made((s) => { s.color = 'nonsense'; }); text(a, b) + b.style.length + b.hasAttribute('style')", "<i style=\"color: red;\"></i><i></i>0false" },
        .{ "const a = made((s) => { s.setProperty('--a', '1'); s.setProperty('--b', '2'); s.setProperty('--a', '3', 'important'); }); text(a) + a.style[1]", "<i style=\"--a: 3 !important; --b: 2;\"></i>--b" },
        .{ "const a = made(red), b = made((s) => { s.left = '3px'; }); main.append(a, b); const answer = [getComputedStyle(a).color, getComputedStyle(b).left, main.querySelectorAll('[style]').length, main.querySelectorAll('[style*=red]').length, a.matches('[style=\"color: red;\"]'), b.getAttributeNames()].join('|'); main.textContent = ''; answer", "rgb(255, 0, 0)|3px|2|1|true|style" },
    }) |row| try page.expectText(row[0], row[1]);
}

/// How many blocks of the Browser's general memory `source` takes for the 400 elements it makes: the lists and texts of their
/// styles. A node, its style state and its attribute list are of the node heap, which is not counted here.
fn allocationsOf(page: Page, counting: *const Counting, comptime source: []const u8) !usize {
    const script = "(() => { globalThis.kept = []; for (let i = 0; i < 400; i++) { const e = document.createElement('i'); " ++ source ++ " kept.push(e); } })();";
    try page.run(script);
    const before = counting.allocations.load(.acquire);
    try page.run(script);
    return counting.allocations.load(.acquire) - before;
}

fn noListForOneDeclaration() !void {
    var counting: Counting = .{};
    const page = try Page.open(counting.allocator());
    defer page.close();
    const read = try allocationsOf(page, &counting, "e.style;");
    for ([_]usize{
        try allocationsOf(page, &counting, "e.style.color = 'red';"),
        try allocationsOf(page, &counting, "e.style.left = '1px';"),
        try allocationsOf(page, &counting, "e.style.display = 'none';"),
    }, 0..) |written, row| {
        errdefer std.debug.print("row {d}: 400 elements with a style object: {d} allocations; with a property as well: {d}\n", .{ row, read, written });
        // The first declaration is in the element's style state.
        try testing.expect(written <= read + 40);
    }
}

test "bst598 new element: its first style property takes no list for one declaration" {
    try helpers.onFreshThread(noListForOneDeclaration);
}

fn noListForAnAttributesOneDeclaration() !void {
    var counting: Counting = .{};
    const page = try Page.open(counting.allocator());
    defer page.close();
    const set = try allocationsOf(page, &counting, "e.setAttribute('style', 'color: red');");
    const read = try allocationsOf(page, &counting, "e.setAttribute('style', 'color: red'); globalThis.k = e.style.color;");
    const resolved = try allocationsOf(page, &counting, "e.setAttribute('style', 'color: red'); main.append(e); globalThis.k = getComputedStyle(e).color;");
    const unstyled = try allocationsOf(page, &counting, "e.title = 'x'; main.append(e); globalThis.k = getComputedStyle(e).color;");
    const both = try allocationsOf(page, &counting, "e.setAttribute('style', 'color: red'); main.append(e); globalThis.k = getComputedStyle(e).color + e.style.color;");
    errdefer std.debug.print("400 elements with a style attribute: {d} allocations; its declarations read: {d}; its style resolved: {d}, {d} without the attribute; both: {d}\n", .{ set, read, resolved, unstyled, both });
    // The one declaration is in the element's style state.
    try testing.expect(read <= set + 40);
    try testing.expect(both <= resolved + 40);
}

test "bst598 new element: the declaration of its style attribute takes no list either" {
    try helpers.onFreshThread(noListForAnAttributesOneDeclaration);
}

test "bst598 new element: its style object read with nothing declared makes no style state" {
    const page = try Page.open(testing.allocator);
    defer page.close();
    try page.expectText("globalThis.e = document.createElement('i'); const s = e.style; [s.color, s.cssText, s.length, s[0], s.item(0), s.getPropertyValue('left'), s.getPropertyPriority('left'), s['margin-left'], s.cssFloat].join('|')", "||0||||||");
    try testing.expectEqual(null, try page.styleOf("e"));
    // ... and one with declarations, or that is written, has one.
    try page.expectText("e.setAttribute('style', 'left: 1px'); e.style.left", "1px");
    try testing.expect(try page.styleOf("e") != null);
    try page.expectText("e = document.createElement('i'); e.style.color = 'red'; e.style.color", "red");
    try testing.expect(try page.styleOf("e") != null);
}

/// An allocator that counts what it is asked for, over the C one.
const Counting = struct {
    allocations: std.atomic.Value(usize) = .init(0),

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, address: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(context));
        _ = self.allocations.fetchAdd(1, .acq_rel);
        return testing.allocator.rawAlloc(len, alignment, address);
    }

    fn resize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, address: usize) bool {
        return testing.allocator.rawResize(memory, alignment, len, address);
    }

    fn remap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, address: usize) ?[*]u8 {
        return testing.allocator.rawRemap(memory, alignment, len, address);
    }

    fn free(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, address: usize) void {
        testing.allocator.rawFree(memory, alignment, address);
    }
};
