//! The class of a custom element is its definition's from the moment that the page gives it (GitHub #1652).
//!
//! The class and its callbacks are in holds that the collector finds through their owner (engine.TracedHold), and a full collection empties
//! each hold that it does not find, whoever else has the function. So one that came between the making of the holds and the moment that the
//! registry had the definition lost the class for good, and nobody made the page's elements from then on. V8 makes such a collection where
//! memory is asked for: each call here is made with one at every one of its places (every_allocation.zig, `everyPlace`).
//!
//! An observer's callback is such a hold, too, before the observer has its object. The adapter makes an object of its own with the first young
//! object after each collection (young_objects.zig `Names.arm`), and it was between the two: a page's second observer after a collection was
//! never called (GitHub #1671).

const std = @import("std");
const testing = std.testing;
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");
const every_allocation = @import("every_allocation.zig");
const Page = fixture.Page;

test "bst598 lost callback: a custom element's definition has its class, whatever place of define() a full collection comes at" {
    var page = try Page.make();
    defer page.end();
    try every_allocation.install(page.realm);
    // (This page has nobody who makes the elements of a definition.)
    try fixture.ok(page.realm,
        \\everyPlace({
        \\  make: (place) => ({ name: 'x-' + place, class: class extends HTMLElement { connectedCallback() {} } }),
        \\  call: (one) => customElements.define(one.name, one.class),
        \\  right: (one) => customElements.get(one.name) === one.class,
        \\  least: 1,
        \\})
    );
}

/// What comes right before each observer. Its constructor asks V8 for memory where it makes the first young object since a collection: which of these leaves that to it
/// goes by whether the full collection moved the map that the constructor is known by, and by what else makes one, so that one of the three has to have a place.
/// (The text that btoa() makes is no such object, and is where the collection comes.)
const befores = [_]struct { says: []const u8, script: []const u8 }{
    .{ .says = "after nothing", .script = "0" },
    // Where the map moved, the generic callback answers the first one, and leaves the young object to the second.
    .{ .says = "after a full collection and an observer", .script = "collectAt(1, true), btoa(kept.length), one()" },
    // The map is where it was.
    .{ .says = "after two observers and a young collection", .script = "one(), one(), collectAt(1, false), btoa(kept.length)" },
};

test "bst598 lost callback: no collection empties the hold of an observer that is being made" {
    // An observer has its callback before it has its object.
    var page = try Page.make();
    defer page.end();
    try every_allocation.install(page.realm);
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    var lost: usize = 0;
    for ([_][]const u8{ "MutationObserver", "IntersectionObserver", "ResizeObserver", "PerformanceObserver", "ReportingObserver" }) |name| for (befores, 0..) |before, i| {
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        var emptied: u64 = 0;
        ffi.v8_test_TracedHolds_Stats(isolate, null, null, &emptied);
        var buffer: [512]u8 = undefined;
        // Each observer stays, so that no hold is emptied because its owner is gone.
        try fixture.ok(page.realm, try std.fmt.bufPrint(&buffer,
            \\globalThis.kept = globalThis.kept ?? [];
            \\globalThis.one = () => {{ kept.push(new {s}(() => {{}})); return kept.at(-1); }};
            \\globalThis.answer = everyPlace({{ make: () => ({s}), call: one, right: (_, got) => got instanceof {s}, least: 0 }});
            \\globalThis.places = ({d} === 0 ? 0 : places) + everyPlace.came;
            \\answer
        , .{ name, before.script, name, i }));
        if (i == befores.len - 1) try fixture.ok(page.realm, "places > 0 ? 'ok' : 'V8 was asked for nothing in any of them'");
        var now: u64 = 0;
        ffi.v8_test_TracedHolds_Stats(isolate, null, null, &now);
        if (now == emptied) continue;
        std.debug.print("{s} {s}: {d} holds were emptied\n", .{ name, before.says, now - emptied });
        lost += now - emptied;
    };
    try testing.expectEqual(0, lost);
}
