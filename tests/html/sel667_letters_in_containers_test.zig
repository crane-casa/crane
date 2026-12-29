//! What a first letter looks like, and a first line, may be a container's to decide (CSS Conditional 5 5.1: `@container (width > 300px) { p::first-letter { … } }`), and nobody keeps those styles but the
//! layout: it reads them again when the container has another size, or its first.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn follows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const sheet = '.box { container-type: inline-size; width: 400px; font: 10px/1 Ahem } #a { width: 100px }'
        \\    + '@container (max-width: 300px) { #a::first-letter, #b p::first-letter { font-size: 50px } #c p::first-line { font-size: 40px } }';
        \\document.body.innerHTML = `<style>${sheet}</style><div class=box><div id=a class=box>XX</div></div><div id=b class=box><p>XX</p></div><div id=c class=box><p>XX</p></div>`;
        \\globalThis.said = [];
        \\const say = () => said.push([a, b.firstChild, c.firstChild].map((one) => one.offsetHeight).join());
        \\say();
        \\a.style.width = b.style.width = c.style.width = '400px'; say();
        \\a.style.width = '200px'; say();
        \\b.style.width = '200px'; say();
        \\c.style.width = '200px'; say();
        \\const other = document.createElement('div');
        \\other.className = 'box'; other.id = 'a'; other.style.width = '200px'; other.textContent = 'XX';
        \\a.replaceWith(other); say();
        \\a.style.width = '400px'; say();
    );
    const said = try page.evaluate("said.join(' ')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("50,10,10 10,10,10 50,10,10 50,50,10 50,50,40 50,50,40 10,50,40", said);
}

test "a first letter and a first line are read again when the container that decides them has another size" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(follows);
}
