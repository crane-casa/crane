//! `document.body.innerText` after a script has changed the styles of the page makes the style of each element while it puts the text together. Each of them was a
//! style recalculation of its own in the timing of the script (Long Animation Frames 3.2.3): 7,230 in one read of a documentation page, with two reads of the clock
//! each, 15 % of the read (GitHub #2528). The styles that a walk makes one after another are one now, which ends where the walk comes to a style that stands.
//!
//! - Counted: the recalculations of a read, by which elements have to have their styles made.
//! - Guarded: their time is the script's.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

const setup =
    \\document.head.innerHTML = '<style>.r { color: red } .n { display: none } .b::before { content: "before" }</style>';
    \\document.body.innerHTML = '<div id=d>' + '<p>a word <b>and</b> <i>another</i></p>'.repeat(100) + '</div>';
    \\globalThis.rows = [...d.children]; globalThis.text = document.body.innerText; globalThis.done = 0;
    \\globalThis.inTask = (f) => setTimeout(function reads() { f(); done++; });
;

const Case = struct { what: []const u8, task: []const u8, recalculations: [2]usize };

const cases = [_]Case{
    // (The root's own comes first, and may be one by itself: whether it is shown is asked before the walk.)
    .{ .what = "every style is made", .task = "document.body.className = 'r'; document.body.innerText", .recalculations = .{ 1, 2 } },
    .{ .what = "none is: they stand", .task = "document.body.innerText", .recalculations = .{ 0, 0 } },
    .{ .what = "two reads, and both make every style", .task = "document.body.className = ''; document.body.innerText; document.body.className = 'r'; document.body.innerText", .recalculations = .{ 2, 4 } },
    .{ .what = "one row's are made", .task = "rows[50].className = 'r'; document.body.innerText", .recalculations = .{ 1, 2 } },
    .{ .what = "ten rows', each between others that stand", .task = "for (let i = 5; i < 100; i += 10) rows[i].className = 'r'; document.body.innerText", .recalculations = .{ 10, 11 } },
    .{ .what = "and some of them are shown no more", .task = "for (const r of rows) r.className = 'n'; document.body.innerText", .recalculations = .{ 1, 2 } },
    .{ .what = "they come back with something before them", .task = "for (const r of rows) r.className = 'b'; document.body.innerText", .recalculations = .{ 1, 2 } },
    .{ .what = "a computed style is one by itself", .task = "rows[3].className = 'r'; getComputedStyle(rows[3]).color; rows[4].className = 'r'; getComputedStyle(rows[4]).color", .recalculations = .{ 2, 2 } },
};

fn counted() !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.settle();
    const document = page.browser.current_context.?.document_instance orelse return error.NoDocument;
    const engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    var failed = false;
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.what});
        const before = rare.forced_recalculations;
        const script = try std.fmt.allocPrint(a, "inTask(() => {{ {s}; }})", .{case.task});
        defer a.free(script);
        try page.run(script);
        try page.settle();
        const count = rare.forced_recalculations - before;
        const right = count >= case.recalculations[0] and count <= case.recalculations[1];
        if (!right) std.debug.print("{s}: {d} style recalculations, {d} to {d} should be\n", .{ case.what, count, case.recalculations[0], case.recalculations[1] });
        failed = failed or !right;
    }
    const done = try page.evaluate("String(done)");
    defer a.free(done);
    try std.testing.expectEqualStrings(std.fmt.comptimePrint("{d}", .{cases.len}), done);
    try std.testing.expect(!failed);
}

test "the styles that a read of a page's text makes one after another are one style recalculation" {
    try helpers.onFreshThread(counted);
}

fn timed() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.settle();
    const document = page.browser.current_context.?.document_instance orelse return error.NoDocument;
    const frames = dom.frame_timing.completedFrames(document).len;
    // wall-clock: lower bound: a frame is reported when it took 50 ms (Long Animation Frames 3.2.1), so this one takes them
    try page.run("inTask(() => { document.body.className = 'r'; document.body.innerText; for (const start = performance.now(); performance.now() - start < 60;) {} })");
    try page.settle();
    for (dom.frame_timing.completedFrames(document)[frames..]) |frame| for (frame.scripts) |script| {
        if (script.forced_style_duration_ms > 0) return;
    };
    return error.NoForcedStyle;
}

test "and their time is the script's" {
    try helpers.onFreshThread(timed);
}
