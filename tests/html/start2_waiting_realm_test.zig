//! A tab's first document has a realm of the engine's where something asks for one (GitHub #1981). A tab is opened to go somewhere, and its first,
//! empty document is gone before a script or a client has asked for anything of its: its context and the global that stands in it were a quarter of what a page of
//! three lines took.
//!
//! - Guarded: a page that a program opens has one context made for it, its own.
//! - Guarded: whoever asks for a script in the first document finds the window, the document, the timers and the objects that were there before.
//! - Guarded: a tab whose first document nobody asked for anything goes without a leak, and so does one that was asked late.
//! - Guarded: such a document is there for as long as something holds it, whatever became of its tab.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const Browser = @import("browser").Browser;
const dom = @import("dom");
const runtime = @import("runtime");

fn contexts() !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |c| if (std.mem.eql(u8, c.name, "window_contexts_made")) return c.value;
    return error.CounterMissing;
}

test "a page that a program opens has one context made for it" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    try testing.expectEqual(0, try contexts());
    try browser.current_context.?.loadHTML("<!doctype html><p>text<script>1</script>", .{ .base_url = "https://example.test/" });
    try testing.expectEqual(1, try contexts());
    try browser.current_context.?.loadHTML("<!doctype html><p>text<script>1</script>", .{ .base_url = "https://example.test/next" });
    try testing.expectEqual(2, try contexts());
}

test "a tab that nobody asks for anything has no context" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    var tabs: [3]Browser.TabId = undefined;
    for (&tabs) |*tab| tab.* = try browser.createTab(.{});
    _ = try browser.runEventLoopUntilIdle(60_000);
    try testing.expectEqual(0, try contexts());
    // Nor does its end ask.
    for (tabs) |tab| try browser.closeTab(tab, .{});
    _ = try browser.runEventLoopUntilIdle(60_000);
    try testing.expectEqual(0, try contexts());
}

test "a script in a tab's first document finds what it finds in any other" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const page = browser.current_context.?;
    const said = try page.evaluateScriptToString(
        \\(() => {
        \\  globalThis.first = { document, customElements, performance, navigator, location, entry: performance.getEntriesByType('navigation')[0] };
        \\  const wrong = [];
        \\  const is = (what, got, wanted) => { if (got !== wanted) wrong.push(`${what} is ${got}`); };
        \\  is('the URL', document.URL, 'about:blank');
        \\  is('the window', window === globalThis && document.defaultView === window, true);
        \\  is('the body', document.body instanceof HTMLBodyElement, true);
        \\  is('the entry', first.entry?.name, 'about:blank');
        \\  is('a new element', document.createElement('p').ownerDocument === document, true);
        \\  setTimeout(() => { globalThis.ran = 'the timer ran'; });
        \\  return wrong.join('; ');
        \\})()
    , testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("", said);
    try testing.expectEqual(1, try contexts());

    // What was made before the context is an object like any other after it: the collector finds it from its owner.
    engine.requestGarbageCollection(browser.getAgent().?);
    _ = try browser.runEventLoopUntilIdle(60_000);
    const later = try page.evaluateScriptToString(
        \\[ran, first.document === document, first.customElements === customElements, first.performance === performance, first.navigator === navigator,
        \\ first.location === location, first.entry === performance.getEntriesByType('navigation')[0]].join()
    , testing.allocator);
    defer testing.allocator.free(later);
    try testing.expectEqualStrings("the timer ran,true,true,true,true,true,true", later);
}

test "a page after a first document that was asked for something is what it was" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const page = browser.current_context.?;
    const asked = try page.evaluateScriptToString("document.URL", testing.allocator);
    defer testing.allocator.free(asked);
    try testing.expectEqualStrings("about:blank", asked);
    try page.loadHTML("<!doctype html><p>text<script>globalThis.seen = document.querySelector('p').firstChild.data</script>", .{ .base_url = "https://example.test/" });
    const said = try page.evaluateScriptToString("seen + ' at ' + document.URL", testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("text at https://example.test/", said);
    try testing.expectEqual(2, try contexts());
}

test "a first document that something holds stays when its tab goes" {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const other = try browser.createTab(.{});
    const document = browser.traversableState(other).?.document.?;
    const instance: *runtime.Instance = @ptrCast(@alignCast(document));
    const generation = runtime.SlabAllocator.generationOf(instance);
    var held: dom.node_holds.CountedRef = .{};
    held.take(instance, dom.instance_bridge.getNodeBase(instance));
    try browser.closeTab(other, .{});
    _ = try browser.runEventLoopUntilIdle(60_000);
    try testing.expectEqual(generation, runtime.SlabAllocator.generationOf(instance));
    try testing.expect(!runtime.instance_lifecycle.isCleanupStarted(instance));
    held.release(instance);
    _ = try browser.runEventLoopUntilIdle(60_000);
    try testing.expect(runtime.SlabAllocator.generationOf(instance) != generation or runtime.instance_lifecycle.isCleanedUp(instance));
    try testing.expectEqual(0, try contexts());
}
