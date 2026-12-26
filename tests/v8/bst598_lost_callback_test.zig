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

/// What comes right before each observer, and how many places its constructor has then at the least. It has one after a collection alone, where it makes the first
/// young object since.
const befores = [_]struct { says: []const u8, script: []const u8, least: u8 }{
    .{ .says = "after nothing", .script = "0", .least = 0 },
    // The generic callback answers the first one where the collection moved the map that the constructor is known by.
    .{ .says = "after a full collection and an observer", .script = "collectAt(1, true), document.createElement('i'), one()", .least = 0 },
    .{ .says = "after two observers and a young collection", .script = "one(), one(), collectAt(1, false), document.createElement('i')", .least = 1 },
};

test "bst598 lost callback: no collection empties the hold of an observer that is being made" {
    // An observer has its callback before it has its object.
    var page = try Page.make();
    defer page.end();
    try every_allocation.install(page.realm);
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    var lost: usize = 0;
    for (befores) |before| for ([_][]const u8{ "MutationObserver", "IntersectionObserver", "ResizeObserver", "PerformanceObserver", "ReportingObserver" }) |name| {
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        var emptied: u64 = 0;
        ffi.v8_test_TracedHolds_Stats(isolate, null, null, &emptied);
        var buffer: [512]u8 = undefined;
        // Each observer stays, so that no hold is emptied because its owner is gone.
        try fixture.ok(page.realm, try std.fmt.bufPrint(&buffer,
            \\globalThis.kept = globalThis.kept ?? [];
            \\globalThis.one = () => {{ kept.push(new {s}(() => {{}})); return kept.at(-1); }};
            \\everyPlace({{ make: () => ({s}), call: one, right: (_, got) => got instanceof {s}, least: {d} }})
        , .{ name, before.script, name, before.least }));
        var now: u64 = 0;
        ffi.v8_test_TracedHolds_Stats(isolate, null, null, &now);
        if (now == emptied) continue;
        std.debug.print("{s} {s}: {d} holds were emptied\n", .{ name, before.says, now - emptied });
        lost += now - emptied;
    };
    try testing.expectEqual(0, lost);
}
