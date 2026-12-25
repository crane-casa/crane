//! What a host has in it is in no flat tree from the moment that the host has a shadow root, and has no computed style then, until a slot takes it
//! (CSSOM 7.2, CSS Scoping 3.4; GitHub #1425). A style that had been read a few times stayed as it was: nothing told the reads that are answered from the last one.
//! Chrome 159 and Firefox 162 say what is written here (wpt-results/lanes/parse2/evidence/attach-shadow-styles.html).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, source: []const u8, expected: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn attached() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=host><p><b>1</b></p></div><section id=beside><i>2</i></section>';
        \\globalThis.styles = ['p', 'b', 'i'].map((name) => getComputedStyle(document.querySelector(name)));
        \\globalThis.read = () => styles.map((style) => style.display + ' ' + style.fontStyle).join();
    );
    const all = "block normal,inline normal,inline italic";
    for (0..4) |_| try expect(page, "read()", all);
    try page.run("host.attachShadow({ mode: 'open' })");
    for (0..3) |_| try expect(page, "read()", " , ,inline italic");
    // A slot has them again.
    try page.run("host.shadowRoot.innerHTML = '<em><slot></slot></em>'");
    for (0..3) |_| try expect(page, "read()", "block italic,inline italic,inline italic");
    // A closed root is one too.
    try page.run("beside.attachShadow({ mode: 'closed' })");
    for (0..3) |_| try expect(page, "read()", "block italic,inline italic, ");
}

test "parse2_attached_root_styles: what a host has in it has no computed style once the host has a shadow root (GitHub #1425)" {
    try helpers.onFreshThread(attached);
}
