//! A selection keeps its ranges from the collector, and for want of memory it may not be able to (GitHub #1294, engine.traceChildChecked): the
//! step fails then. The selection has the ends that it had, or the page's place where the user's in a shadow tree is the one that could not be
//! kept, and whatever was made for it is freed: the Browser's memory is a DebugAllocator's, which says so of a range that nothing keeps.
//!
//! Each round fails the i-th allocation of the step, and every one after it.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const interfaces = @import("interfaces");
const Browser = @import("browser").Browser;
const loop_settle = @import("loop_settle.zig");
const oom_round = @import("oom_round.zig");
const AgentThreadFailures = @import("agent_thread_failures.zig").AgentThreadFailures;

const Instance = runtime.Instance;
const End = dom.selection.End;
const Ends = dom.selection.Ends;

const page_url = "https://parse2-selection.test/";
const page = "<!doctype html><body><p id=a>one two</p><div id=host></div><script>host.attachShadow({ mode: 'open' }).innerHTML = '<p>three four</p>';</script>";

const Round = struct {
    selection: *Instance,
    from: Ends,
    to: Ends,
    failing: *std.testing.FailingAllocator,
    index: usize,
    /// Where the step left the user's selection, and what it answered.
    left: ?Ends = null,
    failed: bool = false,
    induced: bool = false,

    fn steps(data: ?*anyopaque) void {
        const self: *Round = @ptrCast(@alignCast(data.?));
        dom.selection.setEnds(self.selection, self.from.anchor, self.from.focus) catch return;
        oom_round.arm(self.failing, self.index);
        dom.selection.setEnds(self.selection, self.to.anchor, self.to.focus) catch {
            self.failed = true;
        };
        self.induced = oom_round.disarm(self.failing);
        self.left = dom.selection.endsOf(self.selection);
    }
};

fn sweep(browser: *Browser, failing: *std.testing.FailingAllocator, selection: *Instance, from: Ends, to: Ends, place: End) !void {
    const realm = browser.getRealm() orelse return error.NoRealm;
    var failures: usize = 0;
    // counted wait: a round for each allocation that fails.
    for (0..200) |index| {
        var round: Round = .{ .selection = selection, .from = from, .to = to, .failing = failing, .index = index };
        try engine.runInRealm(realm, Round.steps, &round);
        const left = round.left orelse return error.NoSelection;
        errdefer std.debug.print("round {d}, which {s}\n", .{ index, if (round.failed) "failed" else "did not fail" });
        if (!round.failed) {
            try testing.expectEqual(to, left);
        } else {
            failures += 1;
            if (!std.meta.eql(left, from)) try testing.expectEqual(Ends{ .anchor = place, .focus = place }, left);
        }
        try loop_settle.settle(browser);
        if (round.induced) continue;
        return if (failures == 0) error.SweepFailedNothing else {};
    }
    return error.SweepDidNotEnd;
}

fn sweeps(browser: *Browser, failing: *std.testing.FailingAllocator) !void {
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(page, .{ .base_url = page_url });
    try loop_settle.settle(browser);
    const document = context.document_instance orelse return error.NoDocument;
    const selection = (try interfaces.Document.call_getSelection(document)) orelse return error.NoSelection;
    const paragraph = (try interfaces.Document.call_getElementById(document, .initInterned("a"))) orelse return error.NoElement;
    const host = (try interfaces.Document.call_getElementById(document, .initInterned("host"))) orelse return error.NoElement;
    const root = (try interfaces.Element.get_shadowRoot(host)) orelse return error.NoRoot;
    const light = (try interfaces.Node.get_firstChild(paragraph)) orelse return error.NoText;
    const dark = (try interfaces.Node.get_firstChild((try interfaces.Node.get_firstChild(root)) orelse return error.NoElement)) orelse return error.NoText;
    const in_page: Ends = .{ .anchor = .{ .node = light, .offset = 1 }, .focus = .{ .node = light, .offset = 3 } };
    const in_tree: Ends = .{ .anchor = .{ .node = dark, .offset = 2 }, .focus = .{ .node = dark, .offset = 5 } };
    const place: End = .{ .node = (try interfaces.Node.get_parentNode(host)) orelse return error.NoBody, .offset = 1 };
    const further: Ends = .{ .anchor = .{ .node = dark, .offset = 0 }, .focus = .{ .node = dark, .offset = 1 } };
    // Before a script has seen the selection, and after.
    for ([_][]const u8{ "0", "globalThis.seen = [getSelection(), getSelection().getRangeAt(0)], 0" }) |source| {
        const result = try browser.evaluateScript(source);
        result.release();
        try sweep(browser, failing, selection, in_page, in_tree, place);
        try sweep(browser, failing, selection, in_tree, in_page, place);
        try sweep(browser, failing, selection, in_tree, further, place);
    }
}

test "a selection that cannot keep its range has the one that it had, and frees the other" {
    var debug: @import("root").poisoning.DebugAllocator(.{ .stack_trace_frames = 0 }) = .init;
    {
        var memory: AgentThreadFailures = .init(debug.allocator(), .{});
        const browser = try Browser.init(memory.allocator(), .{ .snapshot_path = "", .general_memory = .host });
        defer browser.deinit();
        try sweeps(browser, &memory.failing);
    }
    try testing.expect(debug.deinit() == .ok);
}
