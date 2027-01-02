//! Which of two rules for one property wins is said by where they stand (CSS Cascading 5 6.1), and by nothing of how their element came by them (GitHub #2669).
//!
//! An element whose classes are only put into another order has the rules that it had. What is kept of its last match, and what one like it has found, is the same then as what is found by its
//! classes as they stand now: a Debug build makes both.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(expected, got);
}

fn classesInAnotherOrder() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // Two rules for one property, and one of each other kind of place that a rule is found at: in the order of the sheet, in the other, in a layer, in a scope and with another weight.
    try page.run(
        \\document.head.innerHTML = `<style>@layer one, two; .a { color: rgb(1, 0, 0); opacity: 0.1 } .b { color: rgb(2, 0, 0) } p.c { color: rgb(3, 0, 0) } .d { color: rgb(4, 0, 0) }
        \\  @layer two { .a { left: 1px } } @layer one { .b { left: 2px } } @scope (div) { .a { top: 1px } .b { top: 2px } } .c { right: 1px !important } .a { right: 2px !important }</style>`;
        \\document.body.innerHTML = '<div><p id=e class="a b" style="--x: 1px">x</p></div>';
        \\globalThis.say = () => { const s = getComputedStyle(e); return [s.color, s.opacity, s.left, s.top, s.right, s.getPropertyValue('--x')].join('|') }; globalThis.n = 1;
        \\globalThis.turn = (classes) => { e.className = classes; const first = say(); e.style.setProperty('--x', ++n + 'px'); return first + ' ' + say() };
    );
    try expect(page, "say()", "rgb(2, 0, 0)|0.1|1px|2px|2px|1px");
    try expect(page, "turn('b a')", "rgb(2, 0, 0)|0.1|1px|2px|2px|1px rgb(2, 0, 0)|0.1|1px|2px|2px|2px");
    try expect(page, "turn('a b')", "rgb(2, 0, 0)|0.1|1px|2px|2px|2px rgb(2, 0, 0)|0.1|1px|2px|2px|3px");
    try expect(page, "turn('d c b a')", "rgb(3, 0, 0)|0.1|1px|2px|2px|3px rgb(3, 0, 0)|0.1|1px|2px|2px|4px");
    try expect(page, "turn('a c b d')", "rgb(3, 0, 0)|0.1|1px|2px|2px|4px rgb(3, 0, 0)|0.1|1px|2px|2px|5px");
    try expect(page, "turn('d b')", "rgb(4, 0, 0)|1|2px|2px|auto|5px rgb(4, 0, 0)|1|2px|2px|auto|6px");
}

test "an element whose classes are put into another order has its rules in one order by every way" {
    try helpers.onFreshThread(classesInAnotherOrder);
}
