//! Lane bst598 (GitHub #1086): how many computed styles a page's cache keeps for when the page comes back to them.
//!
//! The cache of computed styles by matched rules (dom.style.matched_properties_cache) begins with room for 500 and gets twice as much when what
//! it let go of is asked for again, up to 8,000: a page that goes from one state to another and back finds the styles of the first. It read that
//! in a style's key, which has the parent's custom properties and inherited values by address, and the page's allocator gives an address out
//! again. So a page whose values never came back seemed to ask for the same styles again and again: two elements and one custom property that
//! moves had the cache at its full 8,000, ten megabytes.
//!
//! Held here: values that never come back leave the room as it was, whatever they are values of; and ones that do come back get it, but not
//! more than a few times what the page asks for at once.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Cache = dom.style.matched_properties_cache.MatchedPropertiesCache;

fn cacheOf(page: helpers.Page) !*Cache {
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    return engine.matched_properties orelse error.NoCache;
}

/// `#box` with `below` children that read what it declares, each by a rule of its own, and `turn(value)`, which has the box declare a value and
/// measures the last child.
fn boxOf(page: helpers.Page, below: usize) !void {
    var source: [1200]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&source,
        \\const below = {d}; let sheet = '#box > i {{ display: block; --d: calc(var(--i, 0px) * 2); padding-left: var(--d) }}';
        \\for (let i = 0; i < below; i++) sheet += `#box > .i${{i}} {{ margin-left: ${{i}}px }}`;
        \\document.head.append(Object.assign(document.createElement('style'), {{ textContent: sheet }}));
        \\document.body.innerHTML = '<div id="box">' + Array.from({{ length: below }}, (_, i) => `<i class="i${{i}}"></i>`).join('') + '</div>';
        \\const box = document.getElementById('box'), last = box.lastChild;
        \\globalThis.turn = (property, value, width) => {{ box.style.setProperty(property, value); if (last.offsetWidth !== width) throw new Error(`${{property}} ${{value}}: ${{last.offsetWidth}}, not ${{width}}`); }};
        \\globalThis.whole = last.offsetWidth;
    , .{below}));
}

fn valuesThatNeverComeBack() !void {
    // Some 2,000 styles each: of two elements asked for at once, and of more than a quarter of the cache's first room.
    for ([_][2]usize{ .{ 1, 1000 }, .{ 200, 12 } }) |case| {
        const page = try helpers.Page.open();
        defer page.close();
        try boxOf(page, case[0]);
        // A custom property, and an inherited value: each turn makes a record, or a group of values, that no turn had before.
        for ([_][]const u8{ "turn('--i', i / 1000 + 'px', whole)", "turn('font-size', 10 + i / 1000 + 'px', whole)" }) |turn| {
            var source: [160]u8 = undefined;
            try page.run(try std.fmt.bufPrint(&source, "for (let i = 1; i <= {d}; i++) {s};", .{ case[1], turn }));
            const room = (try cacheOf(page)).room;
            if (room != Cache.limit) std.debug.print("{d} children, {s}: room for {d} styles\n", .{ case[0], turn, room });
            try testing.expectEqual(Cache.limit, room);
        }
    }
}

test "bst598 cache room: values that never come back leave the cache its first room" {
    try helpers.onFreshThread(valuesThatNeverComeBack);
}

fn valuesThatComeBack() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Two elements and 700 values, round after round: no page of two elements is worth 1,400 styles.
    try boxOf(page, 1);
    try page.run("for (let k = 0; k < 3; k++) for (let i = 1; i <= 700; i++) turn('--i', i / 1000 + 'px', whole);");
    try testing.expectEqual(Cache.limit, (try cacheOf(page)).room);
}

test "bst598 cache room: a page has no more styles kept than a few times what it asks for at once" {
    try helpers.onFreshThread(valuesThatComeBack);
}

fn twoStates() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // 700 elements, each with a rule of its own, in two states: 1,400 styles, all of them kept.
    try page.run(
        \\let sheet = 'b { display: block }'; for (let i = 0; i < 700; i++) sheet += `.b${i} { margin-left: ${i % 9}px; order: ${i} } .on .b${i} { padding-left: ${i % 7}px }`;
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: sheet }));
        \\document.body.innerHTML = '<div id="all">' + Array.from({ length: 700 }, (_, i) => `<b class="b${i}"></b>`).join('') + '</div>';
        \\const all = document.getElementById('all'), last = all.lastChild;
        \\globalThis.go = (times) => { for (let i = 0; i < times; i++) { all.classList.toggle('on'); void last.offsetWidth; } };
        \\go(8);
    );
    const cache = try cacheOf(page);
    try testing.expect(cache.room > Cache.limit);
    const misses = cache.misses;
    try page.run("go(6);");
    // (Two rounds that the cache had no room for were 1,400 each.)
    if (cache.misses - misses > 100) std.debug.print("{d} styles of 4,200 were not there\n", .{cache.misses - misses});
    try testing.expect(cache.misses - misses <= 100);
}

test "bst598 cache room: a page that comes back to a state finds its styles" {
    try helpers.onFreshThread(twoStates);
}
