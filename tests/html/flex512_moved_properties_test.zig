//! What a style change looks at to begin transitions (CSS Transitions 1 3): the properties that have another value or a transition that runs, and
//! no other. A row with `transition: all` was asked for each of 300 longhands and each custom property that a page registers, when it got another
//! color (GitHub #1983).
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn movedAlone() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<style>p { transition: all 9s } .a { color: rgb(9, 9, 9); opacity: 0.5; display: flex } .b { transition: none; color: red }</style><p>one</p>';
        \\globalThis.p = document.querySelector('p');
        \\getComputedStyle(p).color;
    );
    const registry = dom.animations.registry.of(page.browser.current_context.?.document_instance.?.ctx) orelse return error.NoRegistry;
    const before = registry.properties_asked;
    try page.run(
        \\p.className = 'a';
        \\getComputedStyle(p).color;
        \\const moved = document.getAnimations().map((a) => a.transitionProperty).sort().join();
        \\// (What a color without a value of its own has is the color.)
        \\if (!moved.includes('opacity') || !/\bcolor\b/.test(moved) || moved.includes('display')) throw new Error(moved);
    );
    const first = registry.properties_asked - before;
    // Not each of 300 properties: those that have another value.
    if (first == 0 or first >= 60) std.debug.print("asked: {d}\n", .{first});
    try testing.expect(first > 0 and first < 60);
    // One whose transitions run is asked for those too, and for no other that is as it was.
    const second = registry.properties_asked;
    try page.run("p.style.width = '9px'; getComputedStyle(p).width");
    if (registry.properties_asked - second >= 60) std.debug.print("asked while some run: {d}\n", .{registry.properties_asked - second});
    try testing.expect(registry.properties_asked - second < 60);
    try page.run("p.className = 'b'; getComputedStyle(p).color; if (document.getAnimations().length !== 0) throw new Error(document.getAnimations().length)");
}

test "a style change looks at the properties that moved, and at those that move already, alone" {
    try helpers.onFreshThread(movedAlone);
}

fn customsAlone() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // Sixty registered custom properties, as a page of utility classes has: one of them moves, and one that no style names and that has another value then.
    try page.run(
        \\for (let i = 0; i < 60; i++) CSS.registerProperty({ name: '--r' + i, syntax: '<length>', inherits: false, initialValue: i + 'px' });
        \\CSS.registerProperty({ name: '--down', syntax: '<length>', inherits: true, initialValue: '1px' });
        \\document.body.innerHTML = '<style>p { transition: all 9s; --r3: 5px; --free: a } .a { --r3: 8px; --r7: 9px; --free: b } .up { --down: 2px }</style><div><p>one</p></div>';
        \\globalThis.p = document.querySelector('p');
        \\getComputedStyle(p).color;
    );
    const registry = dom.animations.registry.of(page.browser.current_context.?.document_instance.?.ctx) orelse return error.NoRegistry;
    var before = registry.properties_asked;
    try page.run(
        \\p.className = 'a';
        \\getComputedStyle(p).color;
        \\globalThis.moved = () => document.getAnimations().map((a) => a.transitionProperty).sort().join();
        \\if (moved() !== '--r3,--r7') throw new Error(moved());
    );
    if (registry.properties_asked - before > 6) std.debug.print("asked: {d}\n", .{registry.properties_asked - before});
    try testing.expect(registry.properties_asked - before <= 6);
    // One that comes from above, in an element in which nothing runs any more.
    try page.run("for (const a of document.getAnimations()) a.cancel(); p.className = ''; getComputedStyle(p).color; for (const a of document.getAnimations()) a.cancel(); getComputedStyle(p).color");
    before = registry.properties_asked;
    try page.run("p.parentNode.className = 'up'; getComputedStyle(p).color; if (moved() !== '--down') throw new Error(moved())");
    try testing.expect(registry.properties_asked > before);
}

test "a style change looks at the custom properties that differ alone, whatever is registered" {
    try helpers.onFreshThread(customsAlone);
}
