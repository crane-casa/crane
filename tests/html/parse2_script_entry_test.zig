//! parse2 (GitHub #187): a script entry point is over when its invocation is (dom.script_timing `leave`).
//!
//! Long Animation Frames 3.2.2 finishes a pending script at a microtask checkpoint, the one that "clean up after running
//! script" ends with. An invocation that is refused before any script runs - its realm is gone, its agent was killed - has no
//! clean up and so no checkpoint: its entry point stayed pending, every later one of the realm was taken for a nested one, and
//! a frame that ends so has "script" on its style and layout stack, which "queue a long animation frame entry" step 1 rules
//! out. No page gets there: a refused agent runs nothing more, and dom.script_timing says of each way out why. So the
//! contract is held here, at the functions.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = struct {
    browser: *browser_mod.Browser,
    realm: runtime.Context,
    document: *runtime.Instance,

    fn open() !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML("<!doctype html><p>a</p>", .{ .base_url = "http://parse2-entry.test/" });
        try loop_settle.settle(browser);
        return .{ .browser = browser, .realm = browser.getRealm() orelse return error.NoRealm, .document = context.document_instance orelse return error.NoDocument };
    }

    fn pending(self: Page) bool {
        const found = dom.frame_timing.relevantFrameTimingInfo(self.document) orelse return false;
        return found.info().pending_script != null;
    }

    fn scriptOnStack(self: Page) bool {
        const found = dom.frame_timing.relevantFrameTimingInfo(self.document) orelse return false;
        return std.mem.indexOfScalar(dom.frame_timing.StackItem, found.info().style_and_layout_stack.items, .script) != null;
    }
};

fn refusedInvocation() !void {
    const page = try Page.open();
    defer page.browser.deinit();
    for (0..3) |round| {
        errdefer std.log.err("round {d}", .{round});
        // A script's entry point, and nothing of the script runs: the engine could not prepare to.
        const entered = dom.script_timing.recordClassicScriptCreationTime(page.realm, null, false) orelse return error.TakenForANestedOne;
        try testing.expect(page.pending() and page.scriptOnStack());
        dom.script_timing.leave(entered);
        try testing.expect(!page.pending() and !page.scriptOnStack());
        // Left twice is left.
        dom.script_timing.leave(entered);
    }
}

test "an entry point whose invocation ran no script is over when it is left, and the next one is its own" {
    try helpers.onFreshThread(refusedInvocation);
}

/// An entry point opened and left by a native function that script calls: what a listener's is, of an event that script fires
/// in another window's realm.
const Nested = struct {
    page: Page,
    left_pending: bool = false,

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Nested = @ptrCast(@alignCast(data.?));
        const entered = dom.script_timing.recordClassicScriptCreationTime(self.page.realm, null, false);
        dom.script_timing.leave(entered);
        self.left_pending = entered != null and self.page.pending();
        return .undefined;
    }
};

fn belowScript() !void {
    const page = try Page.open();
    defer page.browser.deinit();
    var nested: Nested = .{ .page = page };
    const function: engine.BuiltinFunction = .{ .steps = Nested.steps, .data = &nested };
    try engine.defineBuiltinFunction(page.realm, "enter", 0, &function);
    // The host's own script opens none, so the function's is the outermost; the script goes on when it is left.
    const held = try page.browser.evaluateScript("enter(); enter; 0");
    held.release();
    try testing.expect(nested.left_pending);
    // The checkpoint the host's script ended with finished it.
    try testing.expect(!page.pending() and !page.scriptOnStack());
}

test "an entry point left while script goes on stays until that script's checkpoint" {
    try helpers.onFreshThread(belowScript);
}
