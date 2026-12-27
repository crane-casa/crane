//! The wrapper of an element whose class the page wrote (GitHub #1417): the object that V8 made for the class's construct call, which
//! `document.createElement('x-own')` leads to as `new Own()` does.
//!
//! It is young like the wrapper of any other node, though V8 takes it for an object that script has changed, for its class's prototype is not the
//! interface's. What this file pins, in a page whose classes run (tests/v8/node650_young_nodes_test.zig has the rest; its page has no custom
//! elements):
//! - it is linked with its element in one step - and by V8 itself while V8 marks for a full collection: a thread of its own may come to that
//!   object before it sees what the short way writes there;
//! - it goes with its element in the next young collection, with all that the class has put on it, when nothing else holds that.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const bind621_page = @import("bind621_page.zig");
const Probes = @import("natural_collection.zig").Probes;
const Fixture = bind621_page.Fixture;

const classes =
    \\globalThis.Own = class extends HTMLElement { constructor() { super(); this.own = { i: 1 }; } };
    \\customElements.define('x-own', Own);
    \\globalThis.ours = (e) => e instanceof Own && e.own.i === 1 && e.localName === 'x-own';
    \\
;

test "the object of a class's construct call is linked with its element in one step, and by V8 itself while V8 marks for a full collection" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    if (try fixture.counter("young_wrappers") == 0) return error.SkipZigTest;
    // (V8's marking has work left while a round runs.)
    try fixture.expectOk(classes ++
        \\globalThis.ballast = Array.from({ length: 200000 }, (_, i) => ({ i }));
        \\globalThis.make = () => { globalThis.kept = []; for (let i = 0; i < 100; i++) kept.push(new Own(), document.createElement('x-own')); };
        \\globalThis.all = () => kept.length === 200 && kept.every(ours) ? 'ok' : 'they are others now';
        \\globalThis.texts = () => { globalThis.keptTexts = []; for (let i = 0; i < 20; i++) keptTexts.push(new Text('t')); return 'ok'; };
        \\make(); texts(); all()
    );
    const by_calls = "node_wraps_by_calls";
    var marked: usize = 0;
    for (0..6) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try fixture.collect();
        const calm = try fixture.counter(by_calls);
        try fixture.expectOk("make(); all()");
        const calmly = try fixture.counter(by_calls) - calm;
        errdefer std.debug.print("{d} of 200 were linked by V8, which marked nothing\n", .{calmly});
        // One for each time that the anchors have run out, and when V8's block for new objects has no room for one more.
        try testing.expect(calmly <= 20);

        engine.notifyMemoryPressure(fixture.browser.getAgent() orelse return error.NoAgent, .moderate);
        // V8 links the objects of these, too, while it marks (tests/v8/node650_young_nodes_test.zig): so they tell whether it does.
        const first = try fixture.counter(by_calls);
        try fixture.expectOk("texts()");
        const before = try fixture.counter(by_calls);
        try fixture.expectOk("make(); all()");
        const after = try fixture.counter(by_calls);
        try fixture.expectOk("texts()");
        const last = try fixture.counter(by_calls);
        if (before - first >= 20 and last - after >= 20) {
            marked += 1;
            errdefer std.debug.print("{d} of 200 were linked by V8, which marked\n", .{after - before});
            try testing.expect(after - before >= 200);
        }
        try fixture.expectOk("all()");
        try fixture.collect();
        try fixture.expectOk("all()");
    }
    // (V8 may have ended it by itself each time.)
    if (marked == 0) return error.Inconclusive;
}

test "an element of a class that the page wrote goes in the next young collection with all that the class has put on it, when nothing but its wrapper holds it" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // (Without young wrappers V8 judges each by its handle, and one that script has changed waits for a full collection.)
    if (try fixture.counter("young_wrappers") == 0) return error.SkipZigTest;
    var probes: Probes = .{};
    try probes.define(try fixture.realm());
    try fixture.expectOk(classes ++
        \\globalThis.young = () => { const before = minorCollections(); for (let i = 0; i < 1e5 && minorCollections() === before; i++) globalThis.junk = new Array(1000).fill(i); return minorCollections() > before ? 'ok' : 'none came'; };
        \\young()
    );
    for ([_][]const u8{
        "new Own()",
        "document.createElement('x-own')",
        "Object.assign(document.createElement('x-own'), { mine: 1 })",
        "document.createElement('x-own').append('one', 'two')",
    }) |make| {
        errdefer std.debug.print("{s}\n", .{make});
        var source: [512]u8 = undefined;
        // (What the agent and the realm keep from the first of a kind on is there after the first.)
        try fixture.expectOk(try std.fmt.bufPrint(&source, "{s}; ours(new Own()) && ours(document.createElement('x-own')) ? 'ok' : 'the class has not run'", .{make}));
        try fixture.collect();
        const before = try fixture.counter("node_wrappers");
        try fixture.expectOk(try std.fmt.bufPrint(&source, "for (let i = 0; i < 100; i++) {s}; 'ok'", .{make}));
        const wrapped = try fixture.counter("node_wrappers") - before;
        const full = try fixture.counter("full_gc_count");
        try fixture.expectOk("young()");
        try testing.expectEqual(full, try fixture.counter("full_gc_count"));
        const left = try fixture.counter("node_wrappers") - before;
        errdefer std.debug.print("of {d} wrappers {d} lived through a young collection\n", .{ wrapped, left });
        try testing.expect(wrapped >= 100 and left <= 8);
    }
}
