//! What elementsFromPoint() says where a text is at the point that a slot shows (CSSOM View 5; GitHub #1677): "for each box in the viewport,
//! in paint order, starting with the topmost box (...), append the associated element". The topmost box of an element there is that of the
//! button or the link in the shadow tree. The component, which the text is a child of, is around that, and comes after all that is in it.
//! Playwright asks the shadow root for the elements at the middle of what it is about to click, and clicks nothing whose list begins with
//! something else.
//!
//! Chrome 160 and Firefox 162 begin with the button too, and WebKit 27.2 with the slot (wpt-results/lanes/cmds1/evidence/slotted/).
//! elementFromPoint() keeps to the element that the text is a child of: WPT shadow-dom/DocumentOrShadowRoot-prototype-elementFromPoint.html.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// show(markup, shadow): `markup` at the corner of the page, with a shadow tree of `shadow` in #h; what the document has at a point of its
/// text, and what the shadow root has: elementFromPoint(), and then elementsFromPoint(), topmost first. all(root): the latter alone.
const script =
    \\document.body.style = 'margin:0;font:10px/20px monospace';
    \\const called = e => e ? e.id || e.localName : 'null';
    \\const all = root => root.elementsFromPoint(20, 10).map(called).join('>');
    \\const at = root => called(root.elementFromPoint(20, 10)) + ' ' + all(root);
    \\const grow = (host, markup) => { const root = host.attachShadow({ mode: 'open' }); root.innerHTML = markup; return root; };
    \\const show = (markup, shadow) => { document.body.innerHTML = markup; const root = grow(document.getElementById('h'), shadow); return at(document) + ' | ' + at(root); };
    \\const plain = 'font:inherit;margin:0;padding:0;border:0';
;

const Case = struct { source: []const u8, expected: []const u8 };

const cases = [_]Case{
    .{ .source = "show('<div id=h>Text of it</div>', '<a id=b href=#><slot id=q></slot></a>')", .expected = "h h>body>html | h b>h>body>html" },
    .{ .source = "show('<div id=h>Text of it</div>', `<button id=b style=\"${plain}\"><slot id=q></slot></button>`)", .expected = "h h>body>html | h b>h>body>html" },
    .{ .source = "show('<div id=h>Text of it</div>', `<button id=b style=\"${plain}\"><span id=s><slot id=q></slot></span></button>`)", .expected = "h h>body>html | h s>b>h>body>html" },
    // The component has no box: it has its place all the same, as an element of the page has whose own text is there (GitHub #1271).
    .{ .source = "show('<div id=o><div id=h style=\"display:contents\">Text of it</div></div>', '<a id=b href=#><slot id=q></slot></a>')", .expected = "h h>o>body>html | h b>h>o>body>html" },
    .{ .source = "show('<div id=o><div id=h style=\"display:contents\">Text of it</div></div>', '<slot id=q></slot>')", .expected = "h h>o>body>html | h h>o>body>html" },
    // Of a component in a component: to the outer one's root what is in the inner one is that itself.
    .{ .source = "show('<div id=h>Text of it</div>', '<div id=i><slot id=p></slot></div>')", .expected = "h h>body>html | h i>h>body>html" },
    .{ .source = "const inner = grow(h.shadowRoot.getElementById('i'), '<a id=b href=#><slot id=q></slot></a>'); [document, h.shadowRoot, inner].map(all).join(' | ')", .expected = "h>body>html | i>h>body>html | b>i>h>body>html" },
    // A slot with a box, a slotted element, the text that a slot has of its own, and that of the root and of an element that has no box.
    .{ .source = "show('<div id=h>Text of it</div>', '<a id=b href=#><slot id=q style=\"display:inline-block\"></slot></a>').split(' | ')[1].split(' ')[1]", .expected = "q>b>h>body>html" },
    .{ .source = "show('<div id=h><span id=s>Text of it</span></div>', '<a id=b href=#><slot id=q></slot></a>')", .expected = "s s>h>body>html | s s>b>h>body>html" },
    .{ .source = "show('<div id=h></div>', '<a id=b href=#><slot id=q>Text of it</slot></a>')", .expected = "h h>body>html | q q>b>h>body>html" },
    .{ .source = "show('<div id=h></div>', 'Text of it')", .expected = "h h>body>html | h h>body>html" },
    .{ .source = "show('<div id=h></div>', '<div id=b><a id=l style=\"display:contents\">Text of it</a></div>')", .expected = "h h>body>html | l l>b>h>body>html" },
};

fn points() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var expected: std.ArrayList(u8) = .empty;
    defer expected.deinit(testing.allocator);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    for (cases) |case| {
        const value = try page.evaluate(case.source);
        defer testing.allocator.free(value);
        try expected.print(testing.allocator, "{s}: {s}\n", .{ case.source, case.expected });
        try got.print(testing.allocator, "{s}: {s}\n", .{ case.source, value });
    }
    try testing.expectEqualStrings(expected.items, got.items);
}

test "the elements at a slotted text are what has a box around it in the shadow tree, before the component itself" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(points);
}
