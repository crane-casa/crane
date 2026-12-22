//! Lane sel667 (GitHub #667, [ruling sel667-9] R3-1): a walk's resolutions
//! run on lists its tree reader keeps - the matched declarations, the
//! candidate copies, the scoping spans and activations, the read's
//! flat-tree lineage - so a resolution allocates nothing but its style
//! (Blink's ElementRuleCollector and WebKit's keep the matched rules in
//! inline-capacity vectors, Stylo in a SmallVec: none puts per-element
//! matching on the heap). The lists are the reader's: a walk's, on its own
//! Browser's thread, freed with the reader.
//! - Debug builds count the resolutions that ran on lists an earlier read
//!   of the walk grew (the engine's Rare `kept_resolution_lists`), which
//!   must be above zero on a page built for it (lesson testing-a-fast-
//!   reject-that-only-skips-work-needs-a-test-that-it-engaged).
//! - A starting-style resolution inside a walk keeps a list of its own.
//! - A MutationObserver callback's reads, between walks, answer the
//!   current styles.
//! - Two Browsers walk their own documents on two threads at once, each
//!   allocating from a leak-checking DebugAllocator of its own.
const std = @import("std");
const builtin = @import("builtin");
const browser_mod = @import("browser");
const dom = @import("dom");
const engine = @import("engine");
const helpers = @import("edges_node_holders_helpers.zig");

fn keptLists(page: helpers.Page) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const style_engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
    const rare = style_engine.rare orelse return error.NoRareState;
    return if (builtin.mode == .debug) rare.kept_resolution_lists else 0;
}

fn walkKeepsLists() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.card { color: rgb(1, 2, 3) } .wrap span { margin-top: 1px } span.card:not(.x) { padding-top: 1px }</style>';
        \\let html = '<div class="wrap">';
        \\for (let i = 0; i < 100; i++) html += '<p><span class="card">' + i + '</span></p>';
        \\document.body.innerHTML = html + '</div>';
        \\document.body.innerText;
    );
    // innerText reads every element's style through the document's tree
    // reader: after its first resolution, each one runs on the lists the
    // reader kept.
    const kept = try keptLists(page);
    if (kept < 150) std.debug.print("resolutions on kept lists: {d}\n", .{kept});
    try std.testing.expect(kept >= 150);
}

test "a walk's resolutions run on the lists its tree reader keeps" {
    try helpers.onFreshThread(walkKeepsLists);
}

test "the kept-lists counter is compiled out of every build but Debug" {
    const Counter = @FieldType(dom.style.engine.StyleEngine.Rare, "kept_resolution_lists");
    try std.testing.expect(Counter == (if (builtin.mode == .debug) usize else void));
    if (builtin.mode != .debug) try std.testing.expectEqual(@as(usize, 0), @sizeOf(Counter));
}

fn startingStyleInWalk() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.x { transition: opacity 100s; opacity: 1; color: rgb(1, 2, 3) } @starting-style { .x { opacity: 0 } } .y { color: rgb(4, 5, 6) }</style>';
        \\let html = '';
        \\for (let i = 0; i < 20; i++) html += '<div class="x">' + i + '<span class="y">s</span></div>';
        \\document.body.innerHTML = html;
        \\const text = document.body.innerText;
        \\if (!text.includes('19')) throw new Error('innerText: ' + text.slice(0, 40));
        \\for (const div of document.querySelectorAll('.x')) {
        \\  // The after-change style's own values, from the walk's list; the
        \\  // starting style's cascade ran on a list of its own.
        \\  const style = getComputedStyle(div);
        \\  if (style.color !== 'rgb(1, 2, 3)') throw new Error('.x color: ' + style.color);
        \\  if (div.getAnimations().length !== 1) throw new Error('transitions: ' + div.getAnimations().length);
        \\  if (getComputedStyle(div.firstElementChild).color !== 'rgb(4, 5, 6)') throw new Error('.y color');
        \\}
    );
}

test "a starting-style resolution inside a walk keeps its own list, and the walk's answers stand" {
    try helpers.onFreshThread(startingStyleInWalk);
}

fn observerReadsBetweenWalks() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.on { color: rgb(9, 8, 7) } .on .leaf { margin-left: 3px } .leaf { color: rgb(1, 1, 1) }</style>';
        \\let html = '';
        \\for (let i = 0; i < 30; i++) html += '<section><b class="leaf">' + i + '</b></section>';
        \\document.body.innerHTML = html;
        \\globalThis.seen = [];
        \\new MutationObserver((records) => {
        \\  for (const r of records) seen.push(getComputedStyle(r.target).color + '|' + getComputedStyle(r.target.firstElementChild).marginLeft);
        \\  seen.push('text:' + document.body.innerText.length);
        \\}).observe(document.body, { attributes: true, subtree: true });
        \\document.body.innerText;
        \\for (const s of document.querySelectorAll('section')) s.className = 'on';
    );
    try page.run(
        \\if (seen.length !== 31) throw new Error('records: ' + seen.length);
        \\for (let i = 0; i < 30; i++) if (seen[i] !== 'rgb(9, 8, 7)|3px') throw new Error('read ' + i + ': ' + seen[i]);
        \\for (const s of document.querySelectorAll('section')) s.className = '';
        \\const text = document.body.innerText;
        \\for (const b of document.querySelectorAll('.leaf')) if (getComputedStyle(b).marginLeft !== '0px') throw new Error('stale margin');
    );
}

test "a MutationObserver callback's reads between walks answer the current styles" {
    try helpers.onFreshThread(observerReadsBetweenWalks);
}

const walk_page =
    \\<!doctype html><html><head><style>.restyled * { outline-offset: 0px } .k .v { color: rgb(2, 4, 6) } li:nth-child(odd) { padding-top: 1px }</style></head><body></body></html>
;

const walk_round =
    \\(() => {
    \\  if (!globalThis.built) {
    \\    let html = '<div class="k">';
    \\    for (let i = 0; i < 200; i++) html += '<ul><li class="v">' + i + '</li><li>x</li></ul>';
    \\    document.body.innerHTML = html + '</div>';
    \\    globalThis.built = true;
    \\  }
    \\  for (let i = 0; i < 10; i++) {
    \\    document.documentElement.classList.toggle('restyled');
    \\    if (!document.body.innerText.includes('199')) return false;
    \\    if (getComputedStyle(document.querySelector('.v')).color !== 'rgb(2, 4, 6)') return false;
    \\  }
    \\  return true;
    \\})()
;

const Side = struct {
    failure: ?anyerror = null,
    debug_allocator: @import("root").poisoning.DebugAllocator(.{ .stack_trace_frames = 0 }) = .init,

    fn run(self: *Side) void {
        self.steps() catch |err| {
            self.failure = err;
        };
        if (self.debug_allocator.deinit() == .leak and self.failure == null) self.failure = error.Leaked;
    }

    fn steps(self: *Side) !void {
        const browser = try browser_mod.Browser.init(self.debug_allocator.allocator(), .{ .snapshot_path = "" });
        defer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(walk_page, .{ .base_url = "about:blank" });
        for (0..5) |_| {
            const held = try browser.evaluateScript(walk_round);
            defer held.release();
            const realm = browser.getRealm() orelse return error.NoRealm;
            if (!engine.toBoolean(realm, held.borrow())) return error.WalkAnsweredWrong;
        }
    }
};

test "two Browsers walk their own documents on two threads at once, each on its own lists" {
    var sides = [_]Side{ .{}, .{} };
    var threads: [2]std.Thread = undefined;
    for (&threads, &sides) |*thread, *side| thread.* = try std.Thread.spawn(.{}, Side.run, .{side});
    for (threads) |thread| thread.join();
    for (sides) |side| if (side.failure) |err| return err;
}

fn pointerChecks(page: helpers.Page) !usize {
    const document = page.browser.current_context.?.document_instance.?;
    const style_engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
    const rare = style_engine.rare orelse return error.NoRareState;
    return if (builtin.mode == .debug) rare.reader_pointer_misses else 0;
}

fn restyleChecksEachElementOnce() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.restyled * { outline-offset: 0px } .card { color: rgb(1, 2, 3) }</style>';
        \\let html = '<div>';
        \\for (let i = 0; i < 100; i++) html += '<p><span class="card">' + i + '</span></p>';
        \\document.body.innerHTML = html + '</div>';
        \\document.body.innerText;
        \\globalThis.elements = document.getElementsByTagName('*').length;
    );
    const before = try pointerChecks(page);
    // The root's class flips: every element's cached style is stale, and the
    // walk resolves each one again.
    try page.run(
        \\document.documentElement.classList.toggle('restyled');
        \\document.body.innerText;
    );
    const checks = (try pointerChecks(page)) - before;
    // [ruling sel667-9] R3-5: a walk's read of an element whose cache fails
    // fails one check - the walk's own, not again in walkStyle and in the
    // full read (three failed checks an element before). About 204 elements.
    if (checks > 260) std.debug.print("failed pointer checks in the restyle walk: {d}\n", .{checks});
    try std.testing.expect(checks <= 260);
}

test "a restyle walk checks each element's cached style once" {
    try helpers.onFreshThread(restyleChecksEachElementOnce);
}
