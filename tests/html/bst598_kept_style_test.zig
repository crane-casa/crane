//! Lane bst598 (GitHub #764): `element.style`'s object has no native half. Its declarations are its element's inline block,
//! so the engine keeps the element's wrapper in the JavaScript object, and the element the object (engines/v8
//! held_objects.zig "Kept objects"; codegen's held_results.zig). What script sees is held here: every member against the
//! element's attribute, the custom element reactions of the members that change it, [SameObject] over documents and frames,
//! and isolated worlds, whose object has an instance as before. The collector's side: tests/v8/bst598_kept_objects_test.zig.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const dom = @import("dom");
const engine = @import("engine");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

const base_url = "https://bst598-kept.test/page.html";

/// The counters count in Debug builds alone.
const counts = builtin.mode == .debug;

const Page = struct {
    browser: *Browser,

    fn open(source: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .general_memory = .host, .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(source, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn realm(self: Page) !runtime.Context {
        return self.browser.getRealm() orelse error.NoRealm;
    }

    fn run(self: Page, source: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        try context.runScript(source);
    }

    /// The completion of `source`, ToString'd.
    fn expectText(self: Page, source: []const u8, expected: []const u8) !void {
        return expectIn(try self.realm(), source, expected);
    }

    fn hasInstance(self: Page, source: []const u8) !bool {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        return engine.convertToPlatformObject(try self.realm(), held.borrow()) != null;
    }

    /// The engine's counter `name` (engine.diagnosticCounters).
    fn counter(self: Page, comptime name: []const u8) !i64 {
        const Read = struct {
            value: i64 = -1,
            fn steps(data: ?*anyopaque) void {
                const read: *@This() = @ptrCast(@alignCast(data.?));
                const counters = engine.diagnosticCounters(testing.allocator) catch return;
                defer testing.allocator.free(counters);
                for (counters) |each| if (std.mem.eql(u8, each.name, name)) {
                    read.value = each.value;
                };
            }
        };
        var read: Read = .{};
        try engine.runInRealm(try self.realm(), Read.steps, &read);
        if (read.value < 0) return error.NoSuchCounter;
        return read.value;
    }
};

fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

/// The completion of `source` in `realm` - the page's, or an isolated world's - ToString'd.
fn expectIn(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
    const text = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
    defer testing.allocator.free(text);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(expected, text);
}

const markup =
    \\<!doctype html><body><p id=p style="color: red; margin-left: 2px !important">text</p>
    \\<svg><g id=g></g></svg><math><mi id=m></mi></math>
    \\<script>
    \\  const thrown = (steps) => { try { steps(); return 'nothing'; } catch (e) { return e.name + (e instanceof DOMException ? ' DOMException' : ''); } };
    \\</script>
;

test "bst598 kept: element.style has no instance; a rule's, a font face's and a pseudo-element's have one" {
    const page = try Page.open(markup);
    defer page.close();
    for ([_][]const u8{ "p.style", "g.style", "m.style", "document.createElement('x-y').style", "document.documentElement.style" }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expect(!try page.hasInstance(source));
    }
    try page.run("const sheet = document.head.appendChild(document.createElement('style')); sheet.textContent = 'p { color: blue }'; globalThis.rule = sheet.sheet.cssRules[0];");
    for ([_][]const u8{ "rule.style", "getComputedStyle(p, '::before')", "p", "p.attributeStyleMap" }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expect(try page.hasInstance(source));
    }
}

test "bst598 kept: every member reads and changes the element's inline declarations" {
    const page = try Page.open(markup);
    defer page.close();
    try page.run("const s = p.style;");
    for ([_]struct { []const u8, []const u8 }{
        .{ "Object.prototype.toString.call(s) + ' ' + (s instanceof CSSStyleDeclaration) + ' ' + (s.constructor === CSSStyleProperties)", "[object CSSStyleProperties] true true" },
        .{ "s === p.style && s === document.getElementById('p').style", "true" },
        .{ "s.cssText + ' | ' + s.length + ' | ' + [...s] + ' | ' + s.parentRule", "color: red; margin-left: 2px !important; | 2 | color,margin-left | null" },
        .{ "[s[0], s[2], s.item(1), '[' + s.item(2) + ']', 1 in s, 2 in s, Object.keys(s)].join()", "color,,margin-left,[],true,false,0,1" },
        .{ "[s.color, s.getPropertyValue('margin-left'), s.marginLeft, s['margin-left'], s.getPropertyPriority('margin-left'), '[' + s.getPropertyPriority('color') + ']'].join()", "red,2px,2px,2px,important,[]" },
        .{ "s.color = 'blue'; p.getAttribute('style')", "color: blue; margin-left: 2px !important;" },
        .{ "s.setProperty('margin-top', '3px', 'important'); s.setProperty('--x', ' y '); p.getAttribute('style')", "color: blue; margin-left: 2px !important; margin-top: 3px !important; --x: y;" },
        .{ "s.removeProperty('color') + ' [' + s.removeProperty('color') + '] ' + p.getAttribute('style')", "blue [] margin-left: 2px !important; margin-top: 3px !important; --x: y;" },
        .{ "s.cssFloat = 'left'; [s.cssFloat, s.float, s.getPropertyValue('float')].join()", "left,left,left" },
        .{ "s.cssText = 'top: 1px; nope: 2'; p.getAttribute('style') + ' ' + s.length", "top: 1px; 1" },
        .{ "s.color = 'not a color'; s.color = null; s.top = ''; '[' + p.getAttribute('style') + ']'", "[]" },
        .{ "p.setAttribute('style', 'left: 4px'); s.left + ' ' + s.cssText", "4px left: 4px;" },
        .{ "p.removeAttribute('style'); '[' + s.cssText + '] ' + s.length", "[] 0" },
        // [PutForwards=cssText].
        .{ "p.style = 'color: green'; [p.style === s, s.color, p.getAttribute('style')].join()", "true,green,color: green;" },
        // Conversions and errors.
        .{ "[thrown(() => { s.color = { toString() { throw new RangeError; } }; }), thrown(() => s.setProperty('color')), thrown(() => s.item()), thrown(() => s.getPropertyValue(Symbol()))].join()", "RangeError,TypeError,TypeError,TypeError" },
        .{ "[thrown(() => { 'use strict'; s[0] = 'x'; }), thrown(() => { 'use strict'; delete s[0]; }), String(delete s[9])].join()", "TypeError,TypeError,true" },
        .{ "JSON.stringify(Object.getOwnPropertyDescriptor(s, 0)) + Object.getOwnPropertyDescriptor(s, 'color')", "{\"value\":\"color\",\"writable\":false,\"enumerable\":true,\"configurable\":true}undefined" },
        .{ "[thrown(() => Element.prototype.getAttribute.call(s, 'id')), thrown(() => document.body.append(s) || document.body.lastChild.data), thrown(() => structuredClone(s)), thrown(() => getComputedStyle(s))].join()", "TypeError,nothing,DataCloneError DOMException,TypeError" },
        // A member of the page's interface serves an object with an instance too, and the other way.
        .{ "CSSStyleDeclaration.prototype.getPropertyValue.call(s, 'color') + ' ' + Object.getOwnPropertyDescriptor(CSSStyleProperties.prototype, 'color').get.call(getComputedStyle(p, '::before'))", "green rgb(0, 128, 0)" },
        .{ "[thrown(() => CSSStyleDeclaration.prototype.getPropertyValue.call(p, 'color')), thrown(() => Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'style').get.call(s)), thrown(() => Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'style').get.call(g)), thrown(() => Object.getOwnPropertyDescriptor(SVGElement.prototype, 'style').get.call(p))].join()", "TypeError,TypeError,TypeError,TypeError" },
        // The other two families' attribute.
        .{ "g.style.fill = 'red'; m.style = 'color: blue'; [g.getAttribute('style'), g.style === g.style, m.style.color, m.style === m.style].join()", "fill: red;,true,blue,true" },
    }) |row| try page.expectText(row[0], row[1]);
}

test "bst598 kept: a member that changes the declarations runs its element's reactions before it returns" {
    const page = try Page.open(markup);
    defer page.close();
    try page.run(
        \\globalThis.log = [];
        \\customElements.define('x-e', class extends HTMLElement {
        \\  static observedAttributes = ['style'];
        \\  attributeChangedCallback(name, before, after) { log.push(after); }
        \\});
        \\globalThis.x = document.createElement('x-e');
        \\globalThis.after = (steps) => { log.length = 0; steps(); const seen = log.join('/'); return '[' + seen + ']'; };
    );
    for ([_]struct { []const u8, []const u8 }{
        .{ "after(() => { x.style.color = 'red'; })", "[color: red;]" },
        .{ "after(() => { x.style.cssText = 'top: 1px'; })", "[top: 1px;]" },
        .{ "after(() => x.style.setProperty('left', '2px'))", "[top: 1px; left: 2px;]" },
        .{ "after(() => x.style.removeProperty('top'))", "[left: 2px;]" },
        .{ "after(() => { x.style.cssFloat = 'left'; })", "[left: 2px; float: left;]" },
        .{ "after(() => { x.style = ''; })", "[]" },
        .{ "after(() => { x.style.color; x.style.length; x.style.getPropertyValue('left'); })", "[]" },
    }) |row| try page.expectText(row[0], row[1]);
    // A reaction that changes the style again is run in the same bracket's turn.
    try page.expectText("customElements.define('x-f', class extends HTMLElement { static observedAttributes = ['style']; attributeChangedCallback() { if (this.style.length < 2) this.style.top = '1px'; } }); const f = document.createElement('x-f'); f.style.color = 'red'; f.getAttribute('style')", "color: red; top: 1px;");
}

test "bst598 kept: a read is answered from the element's own word, and only the page's" {
    if (!counts) return error.SkipZigTest;
    const page = try Page.open(markup);
    defer page.close();
    try page.run("globalThis.first = document.createElement('i').style;");
    const made = try page.counter("kept_objects_made");
    const reads = try page.counter("kept_reads");
    try page.run("const e = document.createElement('i'); globalThis.kept = e.style; for (let i = 0; i < 10; i++) if (e.style !== kept) throw new Error('another');");
    try testing.expectEqual(made + 1, try page.counter("kept_objects_made"));
    try testing.expectEqual(reads + 10, try page.counter("kept_reads"));
}

fn staysOverDocumentsAndFrames() !void {
    const page = try Page.open(markup);
    defer page.close();
    try page.run(
        \\const frame = document.body.appendChild(document.createElement('iframe'));
        \\globalThis.w = frame.contentWindow;
        \\// Read here, moved there: the same object, still of this page's interface.
        \\globalThis.moved = document.createElement('i'); globalThis.s = moved.style; s.mine = 1;
        \\w.document.body.append(moved);
        \\// Made there: of the frame's.
        \\globalThis.inner = w.document.createElement('i'); w.document.body.append(inner); globalThis.t = inner.style; t.mine = 2;
        \\globalThis.unread = w.document.createElement('i'); w.document.body.append(unread);
    );
    try page.expectText("[moved.style === s, s instanceof CSSStyleProperties, t instanceof w.CSSStyleProperties, t instanceof CSSStyleProperties].join()", "true,true,true,false");
    // This page's getter on the frame's element, and the other way.
    try page.expectText("const style = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'style').get; [style.call(inner) === t, Object.getOwnPropertyDescriptor(w.HTMLElement.prototype, 'style').get.call(document.body) === document.body.style].join()", "true,true");
    try page.run("frame.remove();");
    try loop_settle.settle(page.browser);
    try page.run("TestUtils.gc();");
    try loop_settle.settle(page.browser);
    // The frame gone, its elements and their objects are what they were, and one read first now has one that stays.
    try page.expectText("[moved.style === s && s.mine, inner.style === t && t.mine, unread.style === unread.style].join()", "1,2,true");
    try page.expectText("inner.style.color = 'red'; unread.style.color = 'blue'; unread.style.mine = 3; [inner.getAttribute('style'), unread.getAttribute('style')].join()", "color: red;,color: blue;");
    try page.run("TestUtils.gc();");
    try loop_settle.settle(page.browser);
    try page.expectText("[inner.style.mine, unread.style.mine, s.cssText].join()", "2,3,");
}

test "bst598 kept: the first read of an element's style takes no block, and the object goes into the one that another field makes" {
    const page = try Page.open(markup);
    defer page.close();
    try page.run("globalThis.e = document.createElement('i'); globalThis.kept = e.style; if (e.style !== kept) throw new Error('another');");
    const held = try page.browser.evaluateScript("e");
    defer held.release();
    const element = engine.convertToPlatformObject(try page.realm(), held.borrow()) orelse return error.NoElement;
    const node = dom.instance_bridge.getNodeBase(element) orelse return error.NoElement;
    try testing.expectEqual(@as(usize, 0), node.rare.blockBytes());
    // Its classList is a field of the block: the object is the same one there.
    try page.run("globalThis.list = e.classList; if (e.style !== kept || e.classList !== list) throw new Error('another');");
    try testing.expect(node.rare.blockBytes() > 0);
    // And an element whose block came first keeps its object in it.
    try page.run("const f = document.createElement('i'); const l = f.classList, s = f.style; s.color = 'red'; if (f.style !== s || f.classList !== l || f.style.color !== 'red') throw new Error('another');");
}

test "bst598 kept: an element's object is the same one in another document, and after its frame is gone" {
    try helpers.onFreshThread(staysOverDocumentsAndFrames);
}

fn aWorldHasItsOwn() !void {
    const page = try Page.open(markup);
    defer page.close();
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__bst598_kept__", false);
    try page.run("p.style.mine = 'page';");
    try expectIn(world, "globalThis.q = document.getElementById('p'); globalThis.s = q.style; s.mine = 'world'; [s === q.style, s instanceof CSSStyleProperties, s.color].join()", "true,true,red");
    // One block behind both, two objects.
    try expectIn(world, "s.color = 'blue'; q.getAttribute('style')", "color: blue; margin-left: 2px !important;");
    try page.expectText("p.style.color + ' ' + p.style.mine", "blue page");
    try page.run("p.style.color = 'green'; TestUtils.gc();");
    try loop_settle.settle(page.browser);
    try expectIn(world, "s.color + ' ' + q.style.mine", "green world");
    // An element the world reads first, and the page after.
    try expectIn(world, "document.getElementById('g').style.fill = 'red'; document.getElementById('g').style.mine = 1; 'ok'", "ok");
    try page.expectText("[g.style.fill, g.style.mine, g.style === g.style].join()", "red,,true");
    // The page's object in the world's script is the world's own of the element.
    try expectIn(world, "q.addEventListener('hand', (e) => { globalThis.got = e.detail; }); 'ok'", "ok");
    try page.run("p.dispatchEvent(new CustomEvent('hand', { detail: p.style }));");
    try expectIn(world, "[got === s, got.mine].join()", "true,world");
}

test "bst598 kept: an isolated world's element.style is an object of its own over the same declarations" {
    try helpers.onFreshThread(aWorldHasItsOwn);
}
