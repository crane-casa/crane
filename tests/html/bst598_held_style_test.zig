//! Lane bst598 (GitHub #598): getComputedStyle's object of an element has no
//! native half. Everything it answers is its element's, read when it is asked
//! for, so the engine keeps the element's wrapper in the JavaScript object
//! itself (engines/v8 held_objects.zig; codegen's held_results.zig) and no
//! instance, State, wrapper record or finalizer is made. Making those was
//! 3,600 of the 5,300 instructions of a call, and collecting them 3,000 more.
//!
//! These tests hold that:
//! - such an object has no instance behind it, and making one allocates
//!   nothing; one of a pseudo-element, which keeps its name too, has one;
//! - script cannot tell the two apart: every member, every indexed property
//!   operation, every exception and every conversion before it;
//! - it is no object of another interface, and none of a serializer's;
//! - it keeps its element alive, and nothing keeps it.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const engine = @import("engine");
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

const base_url = "https://bst598-held.test/page.html";

const Page = struct {
    browser: *Browser,

    fn open(allocator: std.mem.Allocator, source: []const u8) !Page {
        const browser = try Browser.init(allocator, .{ .snapshot_path = "", .general_memory = .host, .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(source, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn run(self: Page, source: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        try context.runScript(source);
    }

    /// The completion of `source`, ToString'd.
    fn expectText(self: Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        const text = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(text);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, text);
    }

    /// How many calls the engine has answered with a held object and nothing
    /// else done (engines/v8 held_objects.returnedAtOnce). Debug builds.
    fn atOnce(self: Page) !i64 {
        const Read = struct {
            value: i64 = -1,
            fn steps(data: ?*anyopaque) void {
                const read: *@This() = @ptrCast(@alignCast(data.?));
                const counters = engine.diagnosticCounters(testing.allocator) catch return;
                defer testing.allocator.free(counters);
                for (counters) |counter| if (std.mem.eql(u8, counter.name, "held_at_once")) {
                    read.value = counter.value;
                };
            }
        };
        var read: Read = .{};
        try engine.runInRealm(self.browser.getRealm() orelse return error.NoRealm, Read.steps, &read);
        if (read.value < 0) return error.NoSuchCounter;
        return read.value;
    }

    /// Whether an instance is behind the object `source` evaluates to.
    fn hasInstance(self: Page, source: []const u8) !bool {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        return engine.convertToPlatformObject(realm, held.borrow()) != null;
    }
};

const markup =
    \\<!doctype html><style>
    \\#t { color: rgb(1, 2, 3); background-color: rgb(4, 5, 6); float: left; --own: x }
    \\#t.on { color: rgb(7, 8, 9) }
    \\#t::before { content: "b"; color: rgb(10, 11, 12) }
    \\</style><body><div id=t>text</div>
    \\<script>
    \\  const t = document.getElementById('t');
    \\  const thrown = (steps) => { try { steps(); return 'nothing'; } catch (e) { return e.name + (e instanceof DOMException ? ' DOMException' : ''); } };
    \\</script>
;

test "bst598: getComputedStyle's object of an element has no instance; one of a pseudo-element, or of none, has one" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    for ([_][]const u8{
        "getComputedStyle(t)",
        "getComputedStyle(t, null)",
        "getComputedStyle(t, undefined)",
        "getComputedStyle(t, '')",
        // No colon: not provided, for CSSOM 7.2 step 3.
        "getComputedStyle(t, 'before')",
        "window.getComputedStyle(document.createElement('p'))",
    }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expect(!try page.hasInstance(source));
    }
    for ([_][]const u8{ "getComputedStyle(t, '::before')", "getComputedStyle(t, ':before')", "getComputedStyle(t, '::nope')", "document.styleSheets[0].cssRules[0].style" }) |source| {
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expect(try page.hasInstance(source));
    }
}

test "bst598: a call with nothing to convert is answered at once, any other by the operation's own steps, and each makes the object its window makes" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    // The realms' first objects.
    try page.run("const frame = document.createElement('iframe'); document.body.append(frame); globalThis.w = frame.contentWindow; globalThis.inner = w.document.body; getComputedStyle(t); w.getComputedStyle(inner); globalThis.bound = getComputedStyle.bind(undefined);");
    const Case = struct { source: []const u8, at_once: i64, realm: []const u8 = "window" };
    for ([_]Case{
        .{ .source = "getComputedStyle(t)", .at_once = 1 },
        .{ .source = "window.getComputedStyle(t, null)", .at_once = 1 },
        .{ .source = "document.defaultView.getComputedStyle(t, undefined)", .at_once = 1 },
        .{ .source = "getComputedStyle.call(undefined, t, null, 'more')", .at_once = 1 },
        .{ .source = "Reflect.apply(getComputedStyle, null, [t])", .at_once = 1 },
        .{ .source = "bound(document.documentElement)", .at_once = 1 },
        .{ .source = "w.getComputedStyle(inner)", .at_once = 1, .realm = "w" },
        // Something is left to convert, or to look at.
        .{ .source = "getComputedStyle(t, '')", .at_once = 0 },
        .{ .source = "getComputedStyle(t, 'before')", .at_once = 0 },
        .{ .source = "getComputedStyle(t, '::before')", .at_once = 0 },
        .{ .source = "getComputedStyle(t, { toString() { return ''; } })", .at_once = 0 },
        // An element of another realm, a function of another, or a window of another.
        .{ .source = "getComputedStyle(inner)", .at_once = 0 },
        .{ .source = "w.getComputedStyle(t)", .at_once = 0, .realm = "w" },
        .{ .source = "getComputedStyle.call(w, t)", .at_once = 0, .realm = "w" },
        .{ .source = "getComputedStyle.call(w, inner)", .at_once = 0, .realm = "w" },
        .{ .source = "w.getComputedStyle.call(window, t)", .at_once = 0 },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.source});
        const before = if (counts) try page.atOnce() else 0;
        var buffer: [256]u8 = undefined;
        try page.expectText(try std.fmt.bufPrint(&buffer, "Object.getPrototypeOf({s}) === {s}.CSSStyleProperties.prototype", .{ case.source, case.realm }), "true");
        if (counts) try testing.expectEqual(before + case.at_once, try page.atOnce());
    }
    // What is no call of the operation throws, as before.
    for ([_][]const u8{ "getComputedStyle()", "getComputedStyle(null)", "getComputedStyle({})", "getComputedStyle(document)", "getComputedStyle(t.firstChild)", "getComputedStyle.call({}, t)", "getComputedStyle.call(t, t)", "getComputedStyle(t, Symbol())" }) |source| {
        var buffer: [256]u8 = undefined;
        errdefer std.debug.print("{s}\n", .{source});
        try page.expectText(try std.fmt.bufPrint(&buffer, "thrown(() => {s})", .{source}), "TypeError");
    }
    // A function whose window went on to another document answers by its own
    // steps: the frame's, kept over a navigation. (The first one keeps the
    // initial about:blank's Window; the second makes another.)
    for ([_][]const u8{ "first", "second" }) |document| {
        var buffer: [256]u8 = undefined;
        try page.run("globalThis.old = w.getComputedStyle; globalThis.oldBody = frame.contentDocument.body; globalThis.loaded = false; frame.onload = () => { loaded = true; };");
        try page.run(try std.fmt.bufPrint(&buffer, "frame.srcdoc = '<p>{s}</p>';", .{document}));
        const waiting: give_up.Deadline = .default();
        while (waiting.on("String(loaded)")) {
            const text = try (page.browser.current_context orelse return error.NoContext).evaluateScriptToString("String(loaded)", testing.allocator);
            defer testing.allocator.free(text);
            if (std.mem.eql(u8, text, "true")) break;
            try page.browser.runEventLoop(20);
        }
        try page.expectText("String(loaded) + ' ' + (frame.contentDocument.body !== oldBody)", "true true");
    }
    try page.expectText("String(old !== w.getComputedStyle)", "true");
    const before = if (counts) try page.atOnce() else 0;
    try page.run("for (const e of [t, oldBody, frame.contentDocument.body]) { try { old(e); } catch {} }");
    if (counts) try testing.expectEqual(before, try page.atOnce());
}

/// The counters count in Debug builds alone.
const counts = builtin.mode == .debug;

/// Counts what the Browser's general memory allocates, forwarding everything
/// to std.testing.allocator. Atomic: more than one thread allocates.
const Counting = struct {
    allocations: std.atomic.Value(usize) = .init(0),

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(context));
        _ = self.allocations.fetchAdd(1, .acq_rel);
        return testing.allocator.rawAlloc(len, alignment, ret);
    }

    fn resize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) bool {
        return testing.allocator.rawResize(memory, alignment, new_len, ret);
    }

    fn remap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret: usize) ?[*]u8 {
        return testing.allocator.rawRemap(memory, alignment, new_len, ret);
    }

    fn free(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        testing.allocator.rawFree(memory, alignment, ret);
    }
};

fn makingOneAllocatesNothing() !void {
    var counting: Counting = .{};
    const page = try Page.open(counting.allocator(), markup);
    defer page.close();
    // The realm's first one makes the template and the prepared object.
    try page.run("let kept = new Array(500).fill(null); for (let i = 0; i < 3; i++) kept[i] = getComputedStyle(t); void kept[0].color;");
    const before = counting.allocations.load(.acquire);
    try page.run("for (let i = 0; i < 500; i++) kept[i] = getComputedStyle(t);");
    const made = counting.allocations.load(.acquire) - before;
    // The script's own compilation and task, whatever it loops over.
    const again = counting.allocations.load(.acquire);
    try page.run("for (let i = 0; i < 500; i++) kept[i] = undefined;");
    const other = counting.allocations.load(.acquire) - again;
    errdefer std.debug.print("500 computed styles: {d} allocations; a loop that makes none: {d}\n", .{ made, other });
    try testing.expect(made <= other + 20);
}

test "bst598: making getComputedStyle's object of an element allocates nothing outside the engine's heap" {
    try helpers.onFreshThread(makingOneAllocatesNothing);
}

fn readingAValueAllocatesNothing() !void {
    var counting: Counting = .{};
    const page = try Page.open(counting.allocator(), markup);
    defer page.close();
    try page.run("globalThis.cs = getComputedStyle(t); globalThis.names = ['color', 'background-color', 'display', 'margin-left', 'font-weight', '--own']; t.style.paddingLeft = '3px'; for (let i = 0; i < 40; i++) { cs.getPropertyValue(names[i % 6]); t.style.paddingLeft; }");
    const before = counting.allocations.load(.acquire);
    try page.run("for (let i = 0; i < 600; i++) { cs.getPropertyValue(names[i % 6]); cs.color; t.style.paddingLeft; }");
    const read = counting.allocations.load(.acquire) - before;
    const again = counting.allocations.load(.acquire);
    try page.run("for (let i = 0; i < 600; i++) { names[i % 6]; }");
    const other = counting.allocations.load(.acquire) - again;
    errdefer std.debug.print("1,800 reads: {d} allocations; a loop that reads nothing: {d}\n", .{ read, other });
    try testing.expect(read <= other + 20);
}

test "bst598: reading a computed or an inline value allocates nothing once the realm's buffer has room for it" {
    try helpers.onFreshThread(readingAValueAllocatesNothing);
}

/// Members, read of an element's object and of a pseudo-element's, whose
/// answers do not depend on which: `cs` is the object.
const same_answers = [_]struct { []const u8, []const u8 }{
    .{ "Object.prototype.toString.call(cs)", "[object CSSStyleProperties]" },
    .{ "cs instanceof CSSStyleProperties && cs instanceof CSSStyleDeclaration", "true" },
    .{ "Object.getPrototypeOf(cs) === CSSStyleProperties.prototype", "true" },
    .{ "cs.constructor === CSSStyleProperties", "true" },
    .{ "typeof cs", "object" },
    .{ "Object.getOwnPropertyNames(cs).length === cs.length", "true" },
    .{ "cs.length > 300 && cs.length === [...cs].length && cs.length === Array.from(cs).length", "true" },
    .{ "cs[0] + ' ' + cs.item(0) + ' ' + cs['0']", "accent-color accent-color accent-color" },
    .{ "String(cs[cs.length]) + ' [' + cs.item(cs.length) + ']' + ' [' + cs.item(-1) + ']'", "undefined [] []" },
    .{ "[0 in cs, cs.length in cs, 'length' in cs, 'color' in cs, 'nope' in cs].join()", "true,false,true,true,false" },
    .{ "Object.keys(cs).length === cs.length && Object.keys(cs)[1] === '1'", "true" },
    .{ "JSON.stringify(Object.getOwnPropertyDescriptor(cs, 0))", "{\"value\":\"accent-color\",\"writable\":false,\"enumerable\":true,\"configurable\":true}" },
    .{ "String(Object.getOwnPropertyDescriptor(cs, 'color'))", "undefined" },
    .{ "cs[0] = 'x'; cs[0]", "accent-color" },
    .{ "thrown(() => { 'use strict'; cs[0] = 'x'; })", "TypeError" },
    .{ "thrown(() => { 'use strict'; cs[9999] = 'x'; })", "TypeError" },
    .{ "String(delete cs[0]) + String(delete cs[9999])", "falsetrue" },
    .{ "thrown(() => { 'use strict'; delete cs[0]; })", "TypeError" },
    .{ "thrown(() => Object.defineProperty(cs, 0, { value: 1 }))", "TypeError" },
    .{ "String(Reflect.defineProperty(cs, 0, { value: 1 }))", "false" },
    .{ "'[' + cs.cssText + '] ' + cs.parentRule + ' [' + cs.getPropertyPriority('color') + ']'", "[] null []" },
    .{ "'[' + cs.getPropertyValue('nope') + '] ' + cs.nope", "[] undefined" },
    .{ "cs.length = 5; cs.length > 300", "true" },
    // Read-only: every change throws, its value converted first.
    .{ "thrown(() => { cs.color = 'red'; })", "NoModificationAllowedError DOMException" },
    .{ "thrown(() => { cs['background-color'] = 'red'; })", "NoModificationAllowedError DOMException" },
    .{ "thrown(() => { cs.cssText = ''; })", "NoModificationAllowedError DOMException" },
    .{ "thrown(() => { cs.cssFloat = 'none'; })", "NoModificationAllowedError DOMException" },
    .{ "thrown(() => cs.setProperty('color', 'red'))", "NoModificationAllowedError DOMException" },
    .{ "thrown(() => cs.removeProperty('color'))", "NoModificationAllowedError DOMException" },
    .{ "(() => { const log = []; const v = { toString() { log.push('read'); return 'red'; } }; log.push(thrown(() => { cs.color = v; }), thrown(() => cs.setProperty(v, v))); return log.join(); })()", "read,read,read,NoModificationAllowedError DOMException,NoModificationAllowedError DOMException" },
    .{ "thrown(() => { cs.color = { toString() { throw new RangeError; } }; })", "RangeError" },
    .{ "thrown(() => cs.getPropertyValue())", "TypeError" },
    .{ "thrown(() => cs.setProperty('color'))", "TypeError" },
    .{ "thrown(() => cs.item())", "TypeError" },
    .{ "thrown(() => cs.getPropertyValue(Symbol()))", "TypeError" },
    // Its own properties are script's.
    .{ "cs.mine = 1; cs.mine + ' ' + Object.keys(cs).at(-1) + ' ' + (delete cs.mine) + ' ' + cs.mine", "1 mine true undefined" },
    .{ "Object.create(cs)[0]", "accent-color" },
    .{ "thrown(() => Object.create(cs).length)", "TypeError" },
    // No other interface's, and no serializer's.
    .{ "thrown(() => Element.prototype.getAttribute.call(cs, 'id'))", "TypeError" },
    .{ "thrown(() => Object.getOwnPropertyDescriptor(Node.prototype, 'nodeType').get.call(cs))", "TypeError" },
    .{ "thrown(() => document.body.appendChild(cs))", "TypeError" },
    .{ "thrown(() => document.body.contains(cs))", "TypeError" },
    .{ "thrown(() => getComputedStyle(cs))", "TypeError" },
    .{ "thrown(() => new MutationObserver(() => {}).observe(cs, { childList: true }))", "TypeError" },
    .{ "thrown(() => structuredClone(cs))", "DataCloneError DOMException" },
    .{ "thrown(() => structuredClone({ a: [cs] }))", "DataCloneError DOMException" },
};

test "bst598: script cannot tell an element's computed style object from one with an instance" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    for ([_][]const u8{ "getComputedStyle(t)", "getComputedStyle(t, '::before')" }) |made| {
        var buffer: [128]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "globalThis.cs = {s};", .{made}));
        errdefer std.debug.print("of {s}:\n", .{made});
        for (same_answers) |row| try page.expectText(row[0], row[1]);
    }
}

test "bst598: an element's computed style object reads its element's resolved values, live, and each call makes another" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    try page.run("globalThis.cs = getComputedStyle(t);");
    try page.expectText("[cs.color, cs.backgroundColor, cs['background-color'], cs.getPropertyValue('color'), cs.cssFloat, cs.float, cs.getPropertyValue('--own')].join('|')", "rgb(1, 2, 3)|rgb(4, 5, 6)|rgb(4, 5, 6)|rgb(1, 2, 3)|left|left|x");
    try page.expectText("cs[cs.length - 1]", "--own");
    try page.expectText("getComputedStyle(t) === cs", "false");
    try page.run("t.className = 'on'");
    try page.expectText("cs.color", "rgb(7, 8, 9)");
    try page.run("t.style.color = 'rgb(13, 14, 15)'");
    try page.expectText("cs.color + ' ' + getComputedStyle(t).color", "rgb(13, 14, 15) rgb(13, 14, 15)");
    // Out of the document it has no declarations; back in, them again.
    try page.run("const parent = t.parentNode; t.remove()");
    try page.expectText("'[' + cs.color + '] ' + cs.length + ' [' + cs.item(0) + '] ' + cs[0]", "[] 0 [] undefined");
    try page.run("parent.append(t)");
    try page.expectText("cs.color + ' ' + (cs.length > 300)", "rgb(13, 14, 15) true");
}

test "bst598: a member taken from the prototype throws for what is no style object, as before" {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    for ([_][]const u8{ "{}", "document.body", "t", "Object.create(CSSStyleProperties.prototype)", "CSSStyleProperties.prototype", "window", "document", "document.childNodes", "localStorage", "new Proxy(getComputedStyle(t), {})", "[]", "() => {}" }) |receiver| {
        var buffer: [256]u8 = undefined;
        for ([_][]const u8{
            "CSSStyleDeclaration.prototype.getPropertyValue.call(({s}), 'color')",
            "Object.getOwnPropertyDescriptor(CSSStyleDeclaration.prototype, 'length').get.call({s})",
            "Object.getOwnPropertyDescriptor(CSSStyleProperties.prototype, 'color').get.call({s})",
            "Object.getOwnPropertyDescriptor(CSSStyleProperties.prototype, 'color').set.call({s}, 'red')",
            "Object.getOwnPropertyDescriptor(CSSStyleProperties.prototype, 'cssFloat').get.call({s})",
        }) |member| {
            const at = std.mem.indexOf(u8, member, "{s}").?;
            const source = try std.fmt.bufPrint(&buffer, "thrown(() => {s}{s}{s})", .{ member[0..at], receiver, member[at + 3 ..] });
            try page.expectText(source, "TypeError");
        }
    }
}

fn anObjectKeepsItsElement() !void {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    try page.run(
        \\(() => { const e = document.createElement('p'); globalThis.weak = new WeakRef(e); globalThis.cs = getComputedStyle(e); globalThis.weakStyle = new WeakRef(cs); })();
    );
    try loop_settle.settle(page.browser);
    try page.run("TestUtils.gc(); TestUtils.gc();");
    try loop_settle.settle(page.browser);
    try page.expectText("String(weak.deref() instanceof HTMLParagraphElement) + ' ' + (weakStyle.deref() === cs) + ' [' + cs.color + ']'", "true true []");
    try loop_settle.settle(page.browser);
    try page.run("delete globalThis.cs;");
    try loop_settle.settle(page.browser);
    try page.run("TestUtils.gc(); TestUtils.gc();");
    try loop_settle.settle(page.browser);
    try page.run("TestUtils.gc();");
    try loop_settle.settle(page.browser);
    try page.expectText("String(weak.deref()) + ' ' + weakStyle.deref()", "undefined undefined");
}

test "bst598: an element's computed style object keeps its element alive, and goes with the last reference to it" {
    try helpers.onFreshThread(anObjectKeepsItsElement);
}

fn anotherRealmsFunctionMakesItsOwn() !void {
    const page = try Page.open(testing.allocator, markup);
    defer page.close();
    try page.run("const frame = document.createElement('iframe'); document.body.append(frame); globalThis.w = frame.contentWindow; globalThis.cs = w.getComputedStyle(t);");
    try page.expectText("[Object.getPrototypeOf(cs) === w.CSSStyleProperties.prototype, cs instanceof CSSStyleProperties, cs.color].join()", "true,false,rgb(1, 2, 3)");
    // A member of either realm serves an object of the other.
    try page.expectText("CSSStyleDeclaration.prototype.getPropertyValue.call(cs, 'color') + ' ' + w.CSSStyleDeclaration.prototype.getPropertyValue.call(getComputedStyle(t), 'color')", "rgb(1, 2, 3) rgb(1, 2, 3)");
    // An element of the frame's document, read with the page's function.
    try page.run("w.document.body.style.color = 'rgb(20, 21, 22)'; globalThis.inner = getComputedStyle(w.document.body);");
    try page.expectText("inner.color + ' ' + (inner instanceof CSSStyleProperties)", "rgb(20, 21, 22) true");
    try page.run("frame.remove();");
    try loop_settle.settle(page.browser);
    try page.run("TestUtils.gc();");
    try loop_settle.settle(page.browser);
    // The frame's document is no more rendered; the page's is.
    try page.expectText("'[' + inner.color + '] ' + inner.length", "[] 0");
    try page.expectText("cs.color", "rgb(1, 2, 3)");
}

test "bst598: a computed style object is of the realm whose function made it, and outlives a frame" {
    try helpers.onFreshThread(anotherRealmsFunctionMakesItsOwn);
}
