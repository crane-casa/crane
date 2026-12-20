//! A platform object native code hands to script stays that object - wrapper,
//! expandos and the values it keeps on traced edges - for as long as the
//! native frame that handed it out goes on using it (GitHub #604, lane wedge1,
//! [rulings wedge1-2, wedge1-4]).
//!
//! A natively fired event is the plainest case: the dispatcher keeps the event
//! from its first listener to its last, and runs script in between. Each
//! listener call roots the event while it runs (its argument), but between two
//! listeners nothing script can reach names it. A first listener that throws
//! has its exception reported once its call is over (WebIDL "call a user
//! object's operation" 15.1-15.4.2: clean up, then report), so the window's
//! `error` listeners run there, with the event in no JavaScript frame. A
//! collection they cause - TestUtils.gc(), or allocation until the engine
//! collects by itself - takes the event's wrapper and everything traced from
//! it, while the dispatcher still holds the event and calls the next listener.
//!
//! Blink keeps it from the C++ stack (Oilpan scans it; `Event::Trace` reaches
//! the values and `ScriptWrappable::Trace` the wrapper), Gecko by a counted
//! reference that keeps its JS holders traced, and WebKit's dispatcher holds a
//! `Ref<Event>` whose wrapper its EventPath keeps. In all three the second
//! listener sees the first listener's event: the same object, its expando, its
//! data.
//!
//! Every case runs twice: FORCED - the error listener calls TestUtils.gc() -
//! and NATURAL - it allocates until the engine has run two full collections of
//! its own, counted by `fullCollections()` (a probe of the engine's diagnostic
//! counters); the natural case checks that the collections happened.
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const runtime = @import("runtime");
const engine = @import("engine");
const loop_settle = @import("loop_settle.zig");

const page_url = "http://wedge1-handoff.test/page.html";

/// The page's script: `collectByAllocating()` allocates until the engine has
/// run two full collections by itself and leaves the number it saw in
/// `collectedHere` (tests/html/seq1_converted_object_gc_test.zig's probe).
const page_html =
    \\<!doctype html><body><script>
    \\globalThis.collectedHere = 0;
    \\globalThis.collectByAllocating = function () {
    \\  const start = fullCollections();
    \\  let junk = null;
    \\  for (let i = 0; i < 100000 && fullCollections() < start + 2; i++) junk = [new ArrayBuffer(1 << 20), { i }];
    \\  junk = null;
    \\  collectedHere = fullCollections() - start;
    \\};
    \\</script>
;

/// The engine's full collections so far, for the page (`fullCollections()`).
fn fullCollections(_: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
    const counters = engine.diagnosticCounters(testing.allocator) catch return error.OutOfMemory;
    defer testing.allocator.free(counters);
    for (counters) |counter| {
        if (std.mem.eql(u8, counter.name, "full_gc_count")) return runtime.JSValue.fromNumber(@floatFromInt(counter.value));
    }
    return error.OperationFailed;
}

/// What the error listener runs between the two listeners.
const Collection = enum {
    /// TestUtils.gc(): a collection asked for.
    forced,
    /// Allocation until the engine has collected twice by itself.
    natural,

    fn script(self: Collection) []const u8 {
        return switch (self) {
            .forced => "TestUtils.gc();",
            .natural => "collectByAllocating();",
        };
    }

    /// Script that reads whether the collections happened.
    fn happened(self: Collection) []const u8 {
        return switch (self) {
            .forced => "true",
            .natural => "collectedHere >= 2",
        };
    }
};

/// A page with the probe: `probe` is BORROWED by the realm until the Browser
/// ends, so the Page outlives `browser.deinit()`.
const Page = struct {
    browser: *browser_mod.Browser,
    probe: engine.BuiltinFunction = .{ .steps = fullCollections, .data = null },

    fn open(self: *Page) !void {
        try self.browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = self.browser.current_context orelse return error.NoPage;
        try context.loadHTML(page_html, .{ .base_url = page_url });
        try loop_settle.settle(self.browser);
        // After the load: it gave the page the realm script runs in.
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        try engine.defineBuiltinFunction(realm, "fullCollections", 0, &self.probe);
    }

    /// `text` with each `$GC` replaced by `collection`'s script and each
    /// `$HAPPENED` by its check. OWNED by the caller.
    fn substitute(comptime text: []const u8, collection: Collection) ![]u8 {
        const with_gc = try std.mem.replaceOwned(u8, testing.allocator, text, "$GC", collection.script());
        defer testing.allocator.free(with_gc);
        return std.mem.replaceOwned(u8, testing.allocator, with_gc, "$HAPPENED", collection.happened());
    }

    /// Run `setup`, let the event loop run what it queued, then evaluate
    /// `result` and compare its string with `expected`.
    fn expectAfterTasks(self: *Page, comptime setup: []const u8, comptime result: []const u8, collection: Collection, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const setup_source = try substitute(setup, collection);
        defer testing.allocator.free(setup_source);
        try context.runScript(setup_source);
        try loop_settle.settle(self.browser);
        const result_source = try substitute(result, collection);
        defer testing.allocator.free(result_source);
        const got = try context.evaluateScriptToString(result_source, testing.allocator);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

/// window.postMessage queues a task that fires a MessageEvent at the window
/// (HTML "window post message steps" 8): a native dispatch from a task, with
/// no binding call below it. The first listener marks the event (an
/// expando on its wrapper) and throws; the window's error listener collects;
/// the second listener reads the mark and the event's data - a value the
/// event keeps on a traced edge from its wrapper.
fn messageEventAcrossErrorReport(collection: Collection) !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    var page: Page = .{ .browser = browser };
    defer browser.deinit();
    try page.open();
    try page.expectAfterTasks(
        \\globalThis.seen = 'not run';
        \\addEventListener('error', (e) => { e.preventDefault(); $GC });
        \\addEventListener('message', (e) => { e.mark = 'marked'; throw new Error('first listener'); });
        \\addEventListener('message', (e) => { seen = e.mark + ':' + (e.data && e.data.x); });
        \\postMessage({ x: 42 }, '*');
    , "seen + ':' + ($HAPPENED)", collection, "marked:42:true");
}

test "a message event's data and expando survive a collection the first listener's error report runs before the second listener" {
    try messageEventAcrossErrorReport(.forced);
}

test "a message event's data and expando survive the engine's own collections in the first listener's error report before the second listener" {
    try messageEventAcrossErrorReport(.natural);
}

/// new FormData(form) constructs the entry list (HTML "constructing the
/// entry list" step 7): it fires a formdata event at the form whose formData
/// is a new FormData - a child the event keeps on a traced edge from its
/// wrapper (FormDataEvent's same_object.Traced) - and reads that FormData's
/// entries after the dispatch (step 9). The first listener appends an entry
/// and throws; the window's error listener collects; the second listener
/// keeps the event. After the constructor, the kept event's formData must be
/// the FormData the listeners wrote to.
fn formDataEventAcrossErrorReport(collection: Collection) !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    var page: Page = .{ .browser = browser };
    defer browser.deinit();
    try page.open();
    try page.expectAfterTasks(
        \\document.body.innerHTML = '<form id=f><input name=a value=1></form>';
        \\const form = document.getElementById('f');
        \\addEventListener('error', (e) => { e.preventDefault(); $GC });
        \\form.addEventListener('formdata', (e) => { e.formData.append('b', '2'); throw new Error('first listener'); });
        \\form.addEventListener('formdata', (e) => { globalThis.saved = e; });
        \\globalThis.constructed = new FormData(form);
        \\TestUtils.gc();
    , "constructed.get('a') + ':' + constructed.get('b') + ':' + saved.formData.get('a') + ':' + saved.formData.get('b') + ':' + ($HAPPENED)", collection, "1:2:1:2:true");
}

test "a formdata event a listener kept still has the FormData its listeners wrote to after a collection its first listener's error report ran" {
    try formDataEventAcrossErrorReport(.forced);
}

test "a formdata event a listener kept still has the FormData its listeners wrote to after the engine's own collections in its first listener's error report" {
    try formDataEventAcrossErrorReport(.natural);
}

/// A dispatch longer than the hand-offs the call roots remember
/// (isolate_templates.CallRoots.recent_len, 16; [ruling wedge1-13]): forty
/// nested targets, each with a capture and a bubble listener - eighty calls,
/// whose `this` changes along the path and whose event is the same object
/// throughout. A later call passes the Global the roots keep of an object a
/// remembered hand-off kept, and an evicted or never remembered one gets a
/// Global of its own: every listener must see its own target as `this` (the
/// expando its wrapper carries) and the event the first listener marked.
/// Every seventh listener throws, and the window's error listener collects
/// there, between two listeners: nothing is lost. The natural case counts
/// the engine's full collections over all eleven reports, which run under
/// the click's call: one report's allocation can end with fewer than two of
/// its own (a flake of the first version, alone pass pass), and what the
/// test needs is that collections ran between listeners at all.
fn longPathAcrossErrorReports(collection: Collection) !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    var page: Page = .{ .browser = browser };
    defer browser.deinit();
    try page.open();
    try page.expectAfterTasks(
        \\globalThis.longPath = { calls: 0, bad: [], collections: 0 };
        \\addEventListener('error', (e) => { e.preventDefault(); $GC longPath.collections += collectedHere; });
        \\(() => {
        \\  let node = document.body.appendChild(document.createElement('section'));
        \\  for (let i = 0; i < 40; i++) {
        \\    node = node.appendChild(document.createElement('div'));
        \\    node.mark = 'n' + i;
        \\    const expected = 'n' + i;
        \\    const check = function (e, phase) {
        \\      longPath.calls++;
        \\      if (this.mark !== expected) longPath.bad.push(phase + expected + ' this=' + this.mark);
        \\      if (longPath.calls === 1) e.mark = 'the event';
        \\      else if (e.mark !== 'the event') longPath.bad.push(phase + expected + ' event=' + e.mark);
        \\      if (longPath.calls % 7 === 0) throw new Error('a collection between listeners');
        \\    };
        \\    node.addEventListener('click', function (e) { check.call(this, e, 'capture '); }, true);
        \\    node.addEventListener('click', function (e) { check.call(this, e, 'bubble '); });
        \\  }
        \\  node.id = 'deepest';
        \\})();
        \\document.getElementById('deepest').click();
    , "longPath.calls + ':' + longPath.bad.length + ':' + longPath.bad.slice(0, 3).join('|') + ':' + (longPath.collections >= 2 || ($HAPPENED))", collection, "80:0::true");
}

test "a dispatch through forty targets hands every listener its own target and the one event, past the hand-offs the call roots remember and across collections between listeners" {
    try longPathAcrossErrorReports(.forced);
}

test "a dispatch through forty targets hands every listener its own target and the one event, past the hand-offs the call roots remember and across the engine's own collections between listeners" {
    try longPathAcrossErrorReports(.natural);
}
