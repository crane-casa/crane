//! The page of tests/html/node650_kept_children_test.zig and node650_kept_interface_test.zig: a few elements, and what a
//! script answers in the page or in an isolated world of it.

const std = @import("std");
const testing = std.testing;
const Browser = @import("browser").Browser;
const dom = @import("dom");
const engine = @import("engine");
const runtime = @import("runtime");
const loop_settle = @import("loop_settle.zig");

const base_url = "https://node650-kept.test/page.html";

pub const Page = struct {
    browser: *Browser,

    pub fn open(source: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .general_memory = .host, .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(source, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    pub fn close(self: Page) void {
        self.browser.deinit();
    }

    pub fn realm(self: Page) !runtime.Context {
        return self.browser.getRealm() orelse error.NoRealm;
    }

    pub fn run(self: Page, source: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        try context.runScript(source);
    }

    /// The completion of `source`, ToString'd.
    pub fn expectText(self: Page, source: []const u8, expected: []const u8) !void {
        return expectIn(try self.realm(), source, expected);
    }

    pub fn hasInstance(self: Page, source: []const u8) !bool {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        return engine.convertToPlatformObject(try self.realm(), held.borrow()) != null;
    }

    /// The bytes of the rare block of the element that `source` evaluates to.
    pub fn blockBytes(self: Page, source: []const u8) !usize {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        const element = engine.convertToPlatformObject(try self.realm(), held.borrow()) orelse return error.NoElement;
        return (dom.instance_bridge.getNodeBase(element) orelse return error.NoElement).rare.blockBytes();
    }

    pub fn collect(self: Page) !void {
        try self.run("TestUtils.gc();");
        try loop_settle.settle(self.browser);
    }
};

fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

/// The completion of `source` in `realm` - the page's, or an isolated world's - ToString'd.
pub fn expectIn(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
    const text = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
    defer testing.allocator.free(text);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(expected, text);
}

/// `ask(html, attribute, steps)`: what `steps` answers of a new element's object and of the element, or what they threw.
/// `list(steps)`: of the token list `which`, on an element that says `a b` in the attribute behind it, with that attribute in the
/// place of the element's class wherever the steps ask the element for it.
pub const markup =
    \\<!doctype html><body><p id=p class="a b" title=t data-x=1>text</p><svg><g id=g class=a data-x=2></g></svg><math><mi id=m class=a data-x=3></mi></math>
    \\<script>
    \\  const S = Symbol('s');
    \\  const say = (v) => v instanceof Attr ? `Attr(${v.name}=${v.value})` : v === undefined ? 'undefined'
    \\    : Array.isArray(v) ? `[${v.map(say)}]` : typeof v === 'object' && v !== null ? JSON.stringify(v, (k, x) => x instanceof Attr ? say(x) : x) : String(v);
    \\  const el = (html) => { const t = document.createElement('div'); t.innerHTML = html; return t.firstElementChild; };
    \\  const ask = (html, attribute, steps) => {
    \\    const e = el(html);
    \\    try { return say(steps(e[attribute], e)); } catch (x) { return x.name + (x instanceof DOMException ? ' DOMException' : ''); }
    \\  };
    \\  const data = (steps) => ask('<i data-x=1 id=i></i>', 'dataset', steps);
    \\  const attrs = (steps) => ask('<i id=i title=t></i>', 'attributes', steps);
    \\  const LISTS = { classList: ['i', 'class'], relList: ['a', 'rel'], part: ['i', 'part'] };
    \\  let which = 'classList';
    \\  const list = (steps) => {
    \\    const [tag, name] = LISTS[which], own = Object.getOwnPropertyDescriptor(Element.prototype, 'outerHTML').get;
    \\    return ask(`<${tag} ${name}="a b"></${tag}>`, which, (c, e) => steps(c, which === 'classList' ? e : Object.defineProperties(e, {
    \\      classList: { get: () => e[which], set: (v) => { e[which] = v; } },
    \\      className: { get: () => e.getAttribute(name) ?? '', set: (v) => { e.setAttribute(name, v); } },
    \\      removeAttribute: { value: (n) => Element.prototype.removeAttribute.call(e, n === 'class' ? name : n) },
    \\      outerHTML: { get: () => own.call(e).replace(`<${tag}`, '<i').replace(`</${tag}`, '</i').replace(` ${name}=`, ' class=') },
    \\    })));
    \\  };
    \\</script>
;
