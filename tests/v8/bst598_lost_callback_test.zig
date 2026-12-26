//! The class of a custom element is its definition's from the moment that the page gives it (GitHub #1652).
//!
//! The class and its callbacks are in holds that the collector finds through their owner (engine.TracedHold), and a full collection empties
//! each hold that it does not find, whoever else has the function. So one that came between the making of the holds and the moment that the
//! registry had the definition lost the class for good, and nobody made the page's elements from then on. V8 makes such a collection where
//! memory is asked for: each call here is made with one at every one of its places (every_allocation.zig, `everyPlace`).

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

test "bst598 lost callback: no collection empties the hold of an observer that is being made" {
    // An observer has its callback before it has its object, and nothing between the two asks for memory.
    var page = try Page.make();
    defer page.end();
    try every_allocation.install(page.realm);
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    for ([_][]const u8{ "MutationObserver", "IntersectionObserver", "ResizeObserver", "PerformanceObserver", "ReportingObserver" }) |name| {
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        var before: u64 = 0;
        ffi.v8_test_TracedHolds_Stats(isolate, null, null, &before);
        var buffer: [512]u8 = undefined;
        // Each observer stays, so that no hold is emptied because its owner is gone.
        try fixture.ok(page.realm, try std.fmt.bufPrint(&buffer,
            \\globalThis.kept = globalThis.kept ?? [];
            \\everyPlace({{ make: () => null, call: () => {{ kept.push(new {s}(() => {{}})); return kept.at(-1); }}, right: (_, got) => got instanceof {s}, least: 1 }})
        , .{ name, name }));
        var after: u64 = 0;
        ffi.v8_test_TracedHolds_Stats(isolate, null, null, &after);
        errdefer std.debug.print("{s}: {d} holds were emptied\n", .{ name, after - before });
        try testing.expectEqual(before, after);
    }
}
