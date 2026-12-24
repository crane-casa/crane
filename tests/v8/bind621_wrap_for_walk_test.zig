//! engine.wrapForWalk (lane bind621, GitHub #621): the wrapper of an object that native code hands out again and again, which no other wrapper
//! leads to: a style sheet's rule, its declarations, its list of rules. A walk of the sheet names it to the collector
//! (dom.style.objects.traceSheet).
//!
//! - One that something was put on, by script or by the binding, is the same object after a young collection and after a full one, though nobody
//!   holds it. In a young collection V8 keeps it, as it is no unmodified API object any more; in a full one the walk does.
//! - One with nothing on it goes with the next young collection, and the next look makes another.
//! - One whose wrapper the collector took is handed out no more, though its end is still to come: the next look makes one, every look after it finds
//!   that one, and the end of the first takes nothing of it along.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

/// The ends of what the collections found dead.
fn safePoint(page: *const Page) void {
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
}

fn young(page: *const Page) void {
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 2);
    safePoint(page);
}

fn full(page: *const Page) void {
    ffi.v8_test_Isolate_CollectWithoutDrain(isolateOf(page));
    safePoint(page);
}

/// How many objects of the interface `name` there are.
fn live(page: *const Page, name: []const u8) usize {
    var count: usize = 0;
    var instances = page.browser.slab.iterateLive();
    while (instances.next()) |instance| if (std.mem.eql(u8, instance.vtable.name, name)) {
        count += 1;
    };
    return count;
}

const sheet = "globalThis.sheet = new CSSStyleSheet(); sheet.replaceSync('.a { top: 0 } .b { top: 1px } .c { top: 2px } .d { top: 3px }'); 'ok'";

test "what was put on an object that a walk names is on it after every collection, and one with nothing on it goes with the next young one" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, sheet);
    // By script on a rule and on another's declarations, by the binding on a third (its `styleMap` hangs from it), and nothing on the fourth.
    try ok(page.realm,
        \\(() => {
        \\  const [a, b, c, d] = sheet.cssRules;
        \\  a.mark = 'a'; b.style.mark = 'the style of b'; c.styleMap.mark = 'the map of c'; sheet.cssRules.mark = 'the list';
        \\  return [a, b, c, d].map((r) => r.style.length).join() === '1,1,1,1' ? 'ok' : 'the rules';
        \\})()
    );
    const marks = "[sheet.cssRules[0].mark, sheet.cssRules[1].style.mark, sheet.cssRules[2].styleMap.mark, sheet.cssRules.mark, sheet.cssRules[3].mark].join() === 'a,the style of b,the map of c,the list,' ? 'ok' : 'a mark is gone'";
    try testing.expectEqual(4, live(&page, "CSSStyleRule"));
    try testing.expectEqual(4, live(&page, "CSSStyleProperties"));
    for ([_]*const fn (*const Page) void{ young, young, full, young, full }) |collect| {
        // (The last look at them made each of the four rules' objects again, and a full collection keeps what is there.)
        young(&page);
        collect(&page);
        // The first rule, and the third, which its map keeps. Of the declarations' objects the second's.
        try testing.expectEqual(2, live(&page, "CSSStyleRule"));
        try testing.expectEqual(1, live(&page, "CSSStyleProperties"));
        try testing.expectEqual(1, live(&page, "CSSRuleList"));
        try ok(page.realm, marks);
    }
    // Nothing keeps them once the sheet is gone.
    try ok(page.realm, "sheet = null; 'ok'");
    full(&page);
    full(&page);
    for ([_][]const u8{ "CSSStyleRule", "CSSStyleProperties", "CSSRuleList", "StylePropertyMap", "CSSStyleSheet" }) |name| try testing.expectEqual(0, live(&page, name));
}

test "a full collection keeps what a walk names, with something on it or not" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, sheet);
    try ok(page.realm, "[...sheet.cssRules].length === 4 ? 'ok' : 'the rules'");
    full(&page);
    try testing.expectEqual(4, live(&page, "CSSStyleRule"));
    young(&page);
    // (They are old now: no young collection asks for them.)
    try ok(page.realm, "sheet.cssRules[0].mark = 1; 'ok'");
    full(&page);
    try ok(page.realm, "sheet.cssRules[0].mark === 1 ? 'ok' : 'the mark is gone'");
}

const Look = struct {
    page: *Page,
    result: anyerror!void = {},

    fn steps(raw: ?*anyopaque) void {
        const self: *Look = @ptrCast(@alignCast(raw.?));
        self.result = self.run();
    }

    fn run(self: *Look) !void {
        const realm = self.page.realm;
        const object = try page_mod.platformObject(realm, "sheet");
        const rule = (try dom.style.hooks.sheetRecordOf(object).?.rulesOf(object)).items[2];
        const first = try dom.style.objects.ruleObject(rule, realm);
        try testing.expect(engine.hasWrapper(first));
        try testing.expect(first == try dom.style.objects.ruleObject(rule, realm));
        // A young collection, and nobody ran the end of what it found dead.
        ffi.v8_test_Isolate_MinorGC(isolateOf(self.page), 2);
        try testing.expect(runtime.instance_lifecycle.isWrapperCollected(first));
        try testing.expectEqual(1, live(self.page, "CSSStyleRule"));
        const second = try dom.style.objects.ruleObject(rule, realm);
        const held = try engine.retainValue(realm, .{ .instance = second });
        defer held.release();
        try testing.expect(second != first and engine.hasWrapper(second));
        try testing.expect(second == try dom.style.objects.ruleObject(rule, realm));
        try testing.expectEqual(2, live(self.page, "CSSStyleRule"));
        safePoint(self.page);
        try testing.expectEqual(1, live(self.page, "CSSStyleRule"));
        try testing.expect(second == try dom.style.objects.ruleObject(rule, realm));
    }
};

test "an object whose wrapper the collector took is handed out no more, though its end is still to come" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, sheet);
    var look: Look = .{ .page = &page };
    try engine.runInRealm(page.realm, Look.steps, &look);
    try look.result;
    young(&page);
    try testing.expectEqual(0, live(&page, "CSSStyleRule"));
}
