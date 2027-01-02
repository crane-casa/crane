//! Two colors are one where nothing tells them apart, and a computed value's alpha says thousandths (CSS Color 4 15.2). The style engine took two whose alpha is less than a
//! thousandth apart for one, so a style kept the value that it had had before (GitHub #2649).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn saysItsOwn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<p>x</p><b>y</b>'; globalThis.wrong = []; const [e, fresh] = document.body.children;
        \\for (const [property, of] of [['color', (c) => c], ['backgroundColor', (c) => c], ['borderTopColor', (c) => c], ['outlineColor', (c) => c], ['boxShadow', (c) => '1px 1px ' + c]])
        \\  for (const [was, is] of [['rgba(0, 1, 0, 0.993)', 'rgba(0, 1, 0, 0.9924)'], ['rgb(0, 0, 0)', 'rgba(0, 0, 0, 0.9995)']]) {
        \\    e.style[property] = of(was); getComputedStyle(e)[property]; e.style[property] = of(is); fresh.style[property] = of(is);
        \\    const got = getComputedStyle(e)[property], want = getComputedStyle(fresh)[property];
        \\    if (got !== want) wrong.push(`${property} ${is} after ${was}: ${got}, and not ${want}`);
        \\    e.style[property] = fresh.style[property] = '';
        \\  }
    );
    const got = try page.evaluate("wrong.join('\\n')");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("", got);
}

test "a color that is less than a thousandth of alpha from the one before is the new one" {
    try helpers.onFreshThread(saysItsOwn);
}
