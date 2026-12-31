//! The document of a frame that reads a style again and again while the page around it stands still (GitHub #2292): what a media query is matched against is asked
//! of the frame's element, whose style nobody makes ready again for that, and every change of the page around is there at the next read.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// How often the page around made its styles ready for a read, but for the reads by which a Debug build checks an answer that was given without.
fn madeReady(page: helpers.Page) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const rare = dom.style.engine.engineOf(document).?.rare orelse return 0;
    return rare.prepares - rare.unprepared_reads;
}

const page_start =
    \\document.head.appendChild(document.createElement('style')).textContent = 'iframe { width: 300px; height: 100px; border: 0 } .dark { color-scheme: dark } .wide { width: 500px }';
    \\globalThis.frame = document.body.appendChild(document.createElement('iframe'));
    \\globalThis.inner = frame.contentDocument;
    \\inner.head.appendChild(inner.createElement('style')).textContent = 'p { top: 1px; left: 1px } @media (min-width: 400px) { p { top: 2px } } @media (prefers-color-scheme: dark) { p { left: 2px } }';
    \\globalThis.p = inner.body.appendChild(inner.createElement('p'));
    \\globalThis.canvas = inner.body.appendChild(inner.createElement('canvas')); globalThis.context = canvas.getContext('2d'); context.textAlign = 'start';
    \\globalThis.draw = (n) => { for (let i = 0; i < n; i++) { canvas.setAttribute('title', i); context.measureText('one'); context.fillText('one', 0, 10); } };
    \\globalThis.seen = () => { const s = frame.contentWindow.getComputedStyle(p); return s.top + ' ' + s.left; };
;

fn readsAgain() !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    // The first reads find out what stands.
    try page.run("seen(); draw(5);");
    const before = try madeReady(page);
    try page.run("draw(100);");
    const made = try madeReady(page) - before;
    errdefer std.debug.print("the page around made its styles ready {d} times\n", .{made});
    try testing.expect(made <= 4);
}

test "a document in a frame does not have the page around it make its styles ready at each read" {
    try helpers.onFreshThread(readsAgain);
}

/// A canvas asks for the direction of its text at each text that begins or ends somewhere (`textAlign` start).
fn textsAgain() !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.canvas = document.body.appendChild(document.createElement('canvas')); globalThis.context = canvas.getContext('2d'); context.textAlign = 'start';
        \\globalThis.draw = (n) => { for (let i = 0; i < n; i++) { context.measureText('one'); context.fillText('one', 0, 10); } };
        \\draw(5);
    );
    const before = try madeReady(page);
    try page.run("draw(100);");
    const made = try madeReady(page) - before;
    errdefer std.debug.print("the page made its styles ready {d} times\n", .{made});
    try testing.expect(made <= 4);
}

test "a canvas does not have its page make the styles ready for each text" {
    try helpers.onFreshThread(textsAgain);
}

fn changesAreSeen() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    const steps = [_]struct { change: []const u8, seen: []const u8 }{
        .{ .change = "", .seen = "1px 1px" },
        .{ .change = "frame.className = 'dark'", .seen = "1px 2px" },
        .{ .change = "frame.className = 'dark wide'", .seen = "2px 2px" },
        .{ .change = "frame.className = ''", .seen = "1px 1px" },
        .{ .change = "frame.style.width = '450px'", .seen = "2px 1px" },
        .{ .change = "frame.style.width = ''; document.styleSheets[0].insertRule('iframe { color-scheme: dark; min-width: 420px }', 0)", .seen = "2px 2px" },
        .{ .change = "document.styleSheets[0].deleteRule(0)", .seen = "1px 1px" },
        .{ .change = "document.body.style.colorScheme = 'dark'", .seen = "1px 2px" },
        .{ .change = "document.body.style.colorScheme = ''; globalThis.moving = frame.animate({ width: ['450px', '450px'] }, { duration: 1e6, fill: 'both' })", .seen = "2px 1px" },
        .{ .change = "moving.cancel()", .seen = "1px 1px" },
        .{ .change = "frame.className = 'dark wide'; frame.style.display = 'none'", .seen = " " },
        .{ .change = "frame.style.display = ''", .seen = "2px 2px" },
    };
    for (steps) |step| {
        errdefer std.debug.print("after: {s}\n", .{step.change});
        try page.run(step.change);
        const seen = try page.evaluate("seen()");
        defer testing.allocator.free(seen);
        try testing.expectEqualStrings(step.seen, seen);
        // Reads that find out what stands, before the next change.
        try page.run("draw(3); seen();");
    }
}

test "a frame's document sees each change of its frame at the next read" {
    try helpers.onFreshThread(changesAreSeen);
}

/// The same through a frame in the frame, whose color scheme comes from the innermost frame's element, and that one's page's from the next.
fn framesInFrames() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run(
        \\globalThis.second = inner.body.appendChild(inner.createElement('iframe')); second.style.cssText = 'width: 50%; border: 0; color-scheme: light dark';
        \\const innermost = second.contentDocument; innermost.head.appendChild(innermost.createElement('style')).textContent = 'p { top: 1px; left: 1px } @media (min-width: 200px) { p { top: 2px } } @media (prefers-color-scheme: dark) { p { left: 2px } }';
        \\inner.body.style.margin = 0;
        \\const q = innermost.body.appendChild(innermost.createElement('p'));
        \\globalThis.innermostSeen = () => { const s = second.contentWindow.getComputedStyle(q); return s.top + ' ' + s.left; };
    );
    for ([_][2][]const u8{ .{ "", "1px 1px" }, .{ "frame.className = 'wide'", "2px 1px" }, .{ "frame.className = 'dark'", "1px 2px" }, .{ "second.style.colorScheme = 'light'", "1px 1px" }, .{ "frame.className = ''; second.style.colorScheme = 'light dark'", "1px 1px" } }) |step| {
        errdefer std.debug.print("after: {s}\n", .{step[0]});
        try page.run(step[0]);
        for (0..3) |_| {
            const seen = try page.evaluate("innermostSeen()");
            defer testing.allocator.free(seen);
            try testing.expectEqualStrings(step[1], seen);
        }
    }
}

test "a frame in a frame sees what changes around both" {
    try helpers.onFreshThread(framesInFrames);
}
