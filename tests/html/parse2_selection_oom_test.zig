//! A selection keeps its ranges from the collector, and for want of memory it may not be able to (GitHub #1294, engine.traceChildChecked): the
//! step fails then. The selection has the ends that it had, or the page's place where the user's in a shadow tree is the one that could not be
//! kept, and whatever was made for it is freed: the Browser's memory is a DebugAllocator's, which says so of a range that nothing keeps.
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

/// Steps of the user's selection, from `ends[0]` to `ends[1]` and back, with no memory from the first on: what a range is kept by takes some
/// for every so many ranges, so that one of the steps fails.
const Run = struct {
    selection: *Instance,
    ends: [2]Ends,
    failing: *std.testing.FailingAllocator,
    /// How many steps were taken before the one that failed, and where that left the selection.
    taken: ?usize = null,
    left: ?Ends = null,

    fn steps(data: ?*anyopaque) void {
        const self: *Run = @ptrCast(@alignCast(data.?));
        dom.selection.setEnds(self.selection, self.ends[1].anchor, self.ends[1].focus) catch return;
        oom_round.arm(self.failing, 0);
        defer _ = oom_round.disarm(self.failing);
        for (0..5000) |n| {
            const to = self.ends[n % 2];
            dom.selection.setEnds(self.selection, to.anchor, to.focus) catch {
                self.taken = n;
                self.left = dom.selection.endsOf(self.selection);
                return;
            };
        }
    }
};

fn untilOneFails(browser: *Browser, failing: *std.testing.FailingAllocator, selection: *Instance, ends: [2]Ends, place: End) !void {
    var run: Run = .{ .selection = selection, .ends = ends, .failing = failing };
    try engine.runInRealm(browser.getRealm() orelse return error.NoRealm, Run.steps, &run);
    const taken = run.taken orelse return error.NothingFailed;
    const left = run.left orelse return error.NoSelection;
    errdefer std.debug.print("the step after {d}\n", .{taken});
    // The step before the first is to `ends[1]`.
    const before = ends[(taken + 1) % 2];
    if (!std.meta.eql(left, before)) try testing.expectEqual(Ends{ .anchor = place, .focus = place }, left);
    try loop_settle.settle(browser);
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
    const in_page_too: Ends = .{ .anchor = .{ .node = light, .offset = 0 }, .focus = .{ .node = light, .offset = 5 } };
    const in_tree: Ends = .{ .anchor = .{ .node = dark, .offset = 2 }, .focus = .{ .node = dark, .offset = 5 } };
    const place: End = .{ .node = (try interfaces.Node.get_parentNode(host)) orelse return error.NoBody, .offset = 1 };
    const further: Ends = .{ .anchor = .{ .node = dark, .offset = 0 }, .focus = .{ .node = dark, .offset = 1 } };
    // Before a script has seen the selection, and after; and with one range more each time, for the memory may run out at the page's range or at
    // the user's.
    for ([_][]const u8{ "0", "globalThis.seen = [getSelection(), getSelection().getRangeAt(0)], 0", "seen.push(new Range()), 0", "seen.push(new Range(), new Range()), 0" }) |source| {
        const result = try browser.evaluateScript(source);
        result.release();
        try untilOneFails(browser, failing, selection, .{ in_tree, in_page }, place);
        try untilOneFails(browser, failing, selection, .{ in_tree, further }, place);
        try untilOneFails(browser, failing, selection, .{ in_page, in_page_too }, place);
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
