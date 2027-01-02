//! A page that makes and drops elements has young collections after its first full one, as before it (GitHub #837).
//!
//! From its first full collection on it had none. V8's next limit after one is what lives, 8 MB, and the capacity of its young
//! generation; the elements of one young round were told to V8 as they were made, reached that limit, and turned the young
//! collection that would have freed them into a full one, which set the same limit. 1,200,000 elements ran 26 full
//! collections and no young one, and cost 2,114 instructions each instead of 1,480. Every page people have open has had a full
//! collection. What this file pins, on a real page (the figure itself: tests/runtime/node650_untold_memory_test.zig):
//! - the same loop has as many young collections after a full one as before it, and no more full ones than one;
//! - so has a loop of any other node script makes by itself, and of objects that are no nodes (GitHub #650): what those hold
//!   was told as each was made, and told until the next full collection whoever took them;
//! - what a page KEEPS is told: at a collection, or as soon as more than ExternalMemory.untold_most waits - in one long
//!   callback too, which has no safe point but the returns of its own bindings.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;
const engine = h.engine;
const Probes = @import("natural_collection.zig").Probes;
const ExternalMemory = runtime.gc.ExternalMemory;

fn number(page: h.Page, source: []const u8) !usize {
    const said = try h.engine.evaluateClassicScriptToString(page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignore });
    defer testing.allocator.free(said);
    return std.fmt.parseInt(usize, said, 10) catch {
        std.debug.print("{s}\n", .{said});
        return error.NotANumber;
    };
}

fn ignore(_: ?*anyopaque, _: *const h.engine.ErrorInfo) void {}

const churn =
    \\globalThis.churn = function (n) {
    \\  const full = fullCollections(), young = minorCollections();
    \\  for (let i = 0; i < n; i++) document.createElement('div');
    \\  globalThis.full = fullCollections() - full;
    \\  globalThis.young = minorCollections() - young;
    \\};
;

/// Three young rounds: the young generation holds 65,000 of their wrappers while nothing survives.
const three_rounds = "churn(200000);";

fn youngAgain() !void {
    if (engine.capabilities.external_memory == .unsupported) return error.SkipZigTest;
    const page = try h.Page.open();
    defer page.close();
    var probes: Probes = .{};
    try probes.define(page.browser.getRealm() orelse return error.NoRealm);
    try page.run(churn ++ three_rounds);
    const young = try number(page, "String(young)");
    try testing.expect(young >= 2);
    try page.run("TestUtils.gc(); TestUtils.gc();");
    try page.run(three_rounds);
    const after = try number(page, "String(young)");
    const full = try number(page, "String(full)");
    if (after + 1 < young or full > 1) {
        std.debug.print("before a full collection {d} young ones; after it {d} young and {d} full\n", .{ young, after, full });
        return error.TestUnexpectedResult;
    }
}

test "gh837: a page that makes and drops elements has young collections after a full one, as before it" {
    try h.onFreshThread(youngAgain);
}

/// Objects that are no nodes, made and dropped: what each holds is as young as its wrapper, and V8 is told of what lives.
const dropped_objects = .{
    "new Event('x')",
    "new CustomEvent('x', { detail: { i } })",
    "new MouseEvent('x', { clientX: i })",
    "new URLSearchParams('a=b')",
    "new AbortController()",
};

fn droppedObjectsToo() !void {
    if (engine.capabilities.external_memory == .unsupported) return error.SkipZigTest;
    const page = try h.Page.open();
    defer page.close();
    var probes: Probes = .{};
    try probes.define(page.browser.getRealm() orelse return error.NoRealm);
    var wrong = false;
    inline for (dropped_objects) |made| {
        try page.run("TestUtils.gc(); TestUtils.gc();");
        try page.run("{ const full = fullCollections(), young = minorCollections(); for (let i = 0; i < 200000; i++) { " ++ made ++ "; } globalThis.full = fullCollections() - full; globalThis.young = minorCollections() - young; }");
        const young = try number(page, "String(young)");
        const full = try number(page, "String(full)");
        // 80 MB and more of what they hold: three full collections and more, before. V8 may owe one to what else the page holds.
        if (young < 2 or full > 1) {
            std.debug.print("{s}: {d} young and {d} full collections in 200,000\n", .{ made, young, full });
            wrong = true;
        }
    }
    try testing.expect(!wrong);
}

test "a page that makes and drops events and other objects has short collections, and no full one for them" {
    try h.onFreshThread(droppedObjectsToo);
}

/// What else script makes by itself, each with a wrapper that is as young as the node.
const other_nodes = .{
    "document.createTextNode('x')",
    "document.createComment('x')",
    "document.createDocumentFragment()",
    "document.createElementNS('http://www.w3.org/2000/svg', 'g')",
    "document.createElement('unknown-element')",
    "row.cloneNode(false)",
    "text.cloneNode(false)",
};

fn otherNodesToo() !void {
    if (engine.capabilities.external_memory == .unsupported) return error.SkipZigTest;
    const page = try h.Page.open();
    defer page.close();
    var probes: Probes = .{};
    try probes.define(page.browser.getRealm() orelse return error.NoRealm);
    try page.run("globalThis.row = document.createElement('div'); row.id = 'row'; globalThis.text = document.createTextNode('text');");
    var wrong = false;
    inline for (other_nodes) |made| {
        try page.run("TestUtils.gc(); TestUtils.gc();");
        try page.run("{ const full = fullCollections(), young = minorCollections(); for (let i = 0; i < 75000; i++) { " ++ made ++ "; } globalThis.full = fullCollections() - full; globalThis.young = minorCollections() - young; }");
        const young = try number(page, "String(young)");
        const full = try number(page, "String(full)");
        // One young round, of 65,536 wrappers; V8 may owe one full one to what else the page holds.
        if (young == 0 or full > 1) {
            std.debug.print("{s}: {d} young and {d} full collections in 75,000\n", .{ made, young, full });
            wrong = true;
        }
    }
    try testing.expect(!wrong);
}

test "gh837: so has one that makes texts, comments, fragments, copies and elements of any kind" {
    try h.onFreshThread(otherNodesToo);
}

/// How far what the engine was told of the DOM is below what is alive of it.
const Untold = struct {
    memory: *ExternalMemory,
    agent: *engine.Agent,
    /// The engine's external memory that is not the DOM's, when nothing waited.
    others: usize = 0,
    function: engine.BuiltinFunction = undefined,

    fn now(self: *const Untold) usize {
        return (self.memory.live + self.others) -| engine.heapStatistics(self.agent).external;
    }

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *const Untold = @ptrCast(@alignCast(data.?));
        return runtime.JSValue.fromNumber(@floatFromInt(self.now()));
    }
};

fn keptIsTold() !void {
    if (engine.capabilities.external_memory == .unsupported or engine.capabilities.heap_statistics == .unsupported) return error.SkipZigTest;
    const page = try h.Page.open();
    defer page.close();
    try page.run("TestUtils.gc(); TestUtils.gc();");
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    var untold: Untold = .{ .memory = &page.browser.scope.dom_memory, .agent = page.browser.getAgent() orelse return error.NoAgent };
    untold.others = engine.heapStatistics(untold.agent).external -| untold.memory.live;
    untold.function = .{ .steps = Untold.steps, .data = &untold };
    try engine.defineBuiltinFunction(realm, "untold", 0, &untold.function);
    // One listener's call makes and keeps them all: no binding in it returns to script at the outermost level.
    try page.run(
        \\globalThis.kept = []; globalThis.most = 0;
        \\addEventListener('go', () => {
        \\  for (let i = 0; i < 200000; i++) {
        \\    kept.push(document.createElement('div'));
        \\    if (i % 1000 === 0) most = Math.max(most, untold());
        \\  }
        \\}, { once: true });
        \\dispatchEvent(new Event('go'));
    );
    const live = untold.memory.live;
    const most = try number(page, "String(most)");
    // And a collection leaves nothing untold: the next member that returns to script tells it (TestUtils.gc() is a namespace's
    // function, which is no such return).
    try page.run("TestUtils.gc(); document.createElement('i');");
    const after = untold.memory.live;
    const waits = untold.now();
    errdefer std.debug.print("{d} B of elements kept, at most {d} B of them untold on the way; {d} B and {d} B after a collection\n", .{ live, most, after, waits });
    try testing.expect(live >= 200_000 * 144);
    try testing.expect(most <= ExternalMemory.untold_most + 2 * ExternalMemory.report_step);
    try testing.expect(after >= live - live / 100);
    try testing.expect(waits <= 4 * ExternalMemory.report_step);
}

test "gh837: what a page keeps is told in time, in one long callback too" {
    try h.onFreshThread(keptIsTold);
}
