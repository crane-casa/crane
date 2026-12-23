//! Lazy loading and the user's live-reloader point ([ruling survey1-21], the
//! user 2026-12-10: "images and iframes have capabilities beyond rendering.
//! For example, Phoenix uses an iframe to manage its live reloader."). Since
//! the emulated layout, a loading=lazy iframe loads as Chrome loads it - by
//! its box's distance from the viewport ([rulings lazy635-2, lazy635-3]; the
//! user: "match chrome"), which supersedes survey1-21 for lazy elements; an
//! iframe with no loading attribute - the live-reload shape - always loads,
//! hidden or not, and never waits on geometry. A loading=lazy img loads by
//! the same distance, and one with no box never does ([ruling lazy635-7]).
//! IntersectionObserver answers script with the renderer's boxes ([ruling
//! survey1-23]): a target with no box (display:none, display:contents,
//! disconnected) does not intersect (GitHub #320).
const std = @import("std");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const lazy_page = @import("lazy635_http_page.zig");

fn pumpUntil(page: anytype, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        _ = try page.browser.runEventLoopBlocking(5);
        const value = try page.evaluate(condition);
        defer std.testing.allocator.free(value);
        if (std.mem.eql(u8, value, "true")) return;
    }
    const value = try page.evaluate(condition);
    defer std.testing.allocator.free(value);
    std.debug.print("condition never held: {s} -> {s}\n", .{ condition, value });
    return error.ConditionNeverHeld;
}

fn expectValue(page: anytype, source: []const u8, expected: []const u8) !void {
    const value = try page.evaluate(source);
    defer std.testing.allocator.free(value);
    try std.testing.expectEqualStrings(expected, value);
}

fn renderedLazyFrameLoads() !void {
    const page = try lazy_page.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.loads = 0;
        \\globalThis.entries = [];
        \\globalThis.frame = document.createElement('iframe');
        \\frame.loading = 'lazy';
        \\frame.src = '/frame.html';
        \\frame.onload = () => loads++;
        \\document.body.appendChild(frame);
        \\new IntersectionObserver(list => entries.push(...list)).observe(frame);
    );
    try pumpUntil(page, "loads === 1 && frame.contentDocument.getElementById('p') !== null && entries.length === 1");
    // The frame, in the viewport, loaded, and the script's observer sees it
    // intersecting.
    try expectValue(page, "String(entries[0].isIntersecting) + ' ' + entries[0].intersectionRatio", "true 1");
}

test "a loading=lazy iframe in the viewport loads, and IntersectionObserver reports it intersecting" {
    try helpers.onFreshThread(renderedLazyFrameLoads);
}

const one_pixel_png = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";

fn lazyImagesByBox() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.loaded = [];
        \\for (const [id, style] of [['shown', ''], ['none', 'display:none']]) {
        \\  const img = document.createElement('img');
        \\  img.id = id;
        \\  img.loading = 'lazy';
        \\  img.style.cssText = style;
        \\  img.onload = () => loaded.push(id);
        \\  img.onerror = () => loaded.push(id + '-error');
        \\  img.src = '
    ++ one_pixel_png ++
        \\';
        \\  document.body.appendChild(img);
        \\}
    );
    // The one in the viewport loads; the display:none one has no box and
    // is never fetched, as Chrome, Firefox and Safari leave it ([rulings
    // lazy635-2, lazy635-7]; this test pinned survey1-21's "img loads at
    // once" until then).
    try pumpUntil(page, "loaded.includes('shown')");
    var turn: usize = 0;
    while (turn < 40) : (turn += 1) _ = try page.browser.runEventLoopBlocking(5);
    try expectValue(page, "loaded.join()", "shown");
}

test "a loading=lazy img in the viewport loads, and a display:none one is never fetched" {
    try helpers.onFreshThread(lazyImagesByBox);
}

fn unrenderedLazyFramesWait() !void {
    const page = try lazy_page.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.loads = { none: 0, hidden: 0 };
        \\globalThis.frames_ = {};
        \\for (const id of ['none', 'hidden']) {
        \\  const frame = document.createElement('iframe');
        \\  frame.loading = 'lazy';
        \\  if (id === 'none') frame.style.display = 'none'; else frame.hidden = true;
        \\  frame.src = '/frame.html';
        \\  frame.onload = () => loads[id]++;
        \\  frames_[id] = frame;
        \\  document.body.appendChild(frame);
        \\}
    );
    var turn: usize = 0;
    while (turn < 40) : (turn += 1) _ = try page.browser.runEventLoopBlocking(5);
    try expectValue(page, "loads.none + ' ' + loads.hidden", "0 0");
    try expectValue(page, "String(frames_.none.contentDocument.getElementById('p')) + ' ' + String(frames_.hidden.contentDocument.getElementById('p'))", "null null");
    try std.testing.expectEqual(@as(u32, 0), page.frameRequests());
}

// [ruling survey1-22]: a display:none or hidden loading=lazy iframe has no
// box, so it waits (lane ifr1) - as Chrome 157, Firefox 161 and
// Safari 27.0 all leave it unloaded (probe 2026-12-10,
// wpt-results/lanes/survey1-d/repro/probe-lazy-browsers-crane-82b20a82a.jsonl).
test "a display:none or hidden loading=lazy iframe waits, as all three browsers leave it" {
    try helpers.onFreshThread(unrenderedLazyFramesWait);
}

fn hiddenEagerFrameRunsItsScript() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.messages = [];
        \\addEventListener('message', event => messages.push(event.data));
        \\globalThis.loads = 0;
        \\const frame = document.createElement('iframe');
        \\frame.hidden = true;
        \\frame.width = '0';
        \\frame.height = '0';
        \\frame.onload = () => loads++;
        \\frame.src = 'data:text/html,<script>parent.postMessage("ran", "*")<\/script>';
        \\document.body.appendChild(frame);
    );
    try pumpUntil(page, "loads === 1 && messages.includes('ran')");
}

// The user's point ([ruling survey1-21]): Phoenix's live reloader is a hidden,
// zero-size iframe with no loading attribute - it loads and runs its script,
// geometry or not ([ruling lazy635-2]: a non-lazy iframe never waits on it).
test "a hidden zero-size iframe with no loading attribute loads and runs its script (the live-reload shape)" {
    try helpers.onFreshThread(hiddenEagerFrameRunsItsScript);
}
