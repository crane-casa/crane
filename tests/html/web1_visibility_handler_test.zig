//! `oncontentvisibilityautostatechange`, the property and the attribute, on an HTML and on an SVG element. (upstream: css/css-contain/content-visibility/
//! content-visibility-auto-state-changed.html)
const std = @import("std");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, expected: []const u8, expression: []const u8) !void {
    const said = try page.evaluate(expression);
    defer std.testing.allocator.free(said);
    try std.testing.expectEqualStrings(expected, said);
}

fn handlers() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.heard = [];
        \\document.body.innerHTML = '<div id=attribute oncontentvisibilityautostatechange="heard.push(`attribute ${event.skipped}`)"></div>'
        \\  + '<svg id=drawing oncontentvisibilityautostatechange="heard.push(`drawing ${event.skipped}`)"></svg><div id=property></div>';
        \\property.oncontentvisibilityautostatechange = (e) => heard.push(`property ${e.skipped}`);
    );
    try expect(page, "function function function object", "[attribute, drawing, property].map((e) => typeof e.oncontentvisibilityautostatechange).join(' ') + ' ' + typeof document.body.oncontentvisibilityautostatechange");
    if (platform.capabilities.layout == .unsupported) return;
    try page.run("for (const e of [attribute, drawing, property]) e.style.contentVisibility = 'auto'");
    try page.settle();
    try expect(page, "attribute false,drawing false,property false", "heard.sort().join()");
}

test "oncontentvisibilityautostatechange is a handler of every element" {
    try helpers.onFreshThread(handlers);
}
