//! Media and container queries that a page writes in a way of its own: a prefixed feature without a value, a screen's `scan`, and a ratio or a resolution below 0 (GitHub #1916).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const queries =
    \\globalThis.wrong = [];
    \\const row = (is, what, want) => { if (String(is) !== String(want)) wrong.push(`${what}: ${is}`); };
    \\const media = (query, want) => row(matchMedia(query).matches, query, want);
    \\// "Invalid and a syntax error" (Media Queries 5 2.4.4): no feature, so what is in parentheses is unknown, and what is beside it counts.
    \\row(matchMedia('(min-width)').media, 'media', '(min-width)');
    \\media('(min-width)', false); media('not (min-width)', false); media('(max-color) or (width)', true); media('(min-aspect-ratio), (height)', true);
    \\// No screen is scanned, and every browser knows that.
    \\for (const scan of ['scan', 'scan: progressive', 'scan: interlace']) { media(`(${scan})`, false); media(`not all and (${scan})`, true); media(`not (${scan})`, true); }
    \\for (const none of ['min-scan: interlace', 'scan: 1']) media(`not (${none})`, false);
    \\// There is no negative resolution and no negative ratio; what is calculated stops at 0.
    \\for (const feature of ['resolution: -3dpi', 'min-resolution: -3dpi', 'max-resolution: -1dppx', 'aspect-ratio > -1']) { media(`(${feature})`, false); media(`not (${feature})`, false); }
    \\media('(aspect-ratio > calc(-1))', true); media('not (aspect-ratio < calc(-1))', true); media('(min-resolution: calc(-1 * 3dpi))', true);
    \\document.body.innerHTML = '<div style="container-type: size; width: 100px; height: 50px"><p id=p></p></div>';
    \\const sheet = document.head.appendChild(document.createElement('style'));
    \\const container = (query, want) => { sheet.textContent = `@container ${query} { #p { order: 1 } }`; row(getComputedStyle(p).order === '1', '@container ' + query, want); };
    \\container('(aspect-ratio > calc(-1))', true); container('(min-aspect-ratio: calc(-1)/2)', true); container('not (max-aspect-ratio: calc(-1)/2)', true); container('not (aspect-ratio < calc(-1))', true);
    \\container('(aspect-ratio > -1)', false); container('not (aspect-ratio > -1)', false);
;

fn asked() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(queries);
    const wrong = try page.evaluate("wrong.join('; ')");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "a query with a prefix and no value, a scan and a value below 0 (GitHub #1916)" {
    try helpers.onFreshThread(asked);
}
