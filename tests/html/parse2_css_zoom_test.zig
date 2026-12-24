//! Element.currentCSSZoom (CSSOM View 7: "the effective zoom of the element, or 1.0 if the element isn't being rendered"), which answered 1
//! whatever `zoom` said (GitHub #223). Chrome 159, Firefox 162 and Safari 27.3 pass css/cssom-view/Element-currentCSSZoom.html.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn zooms() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  document.body.innerHTML = '<div id=plain><p id=child></p></div><div id=outer style="zoom: 2"><div id=inner style="zoom: 150%"><p id=deep></p><p id=gone style="display: none"></p><p id=back style="zoom: normal"></p></div><div id=host><i id=slotted></i></div></div><svg style="zoom: 3"><g><path id=shape /></g></svg>';
        \\  const root = host.attachShadow({ mode: 'open' }); root.innerHTML = '<div style="zoom: 4"><slot></slot></div>';
        \\  const said = [plain, child, outer, inner, deep, gone, back, host, root.firstChild, slotted, shape, document.createElement('p'), document.documentElement].map(e => e.currentCSSZoom);
        \\  plain.style.zoom = .5; said.push(plain.currentCSSZoom, child.currentCSSZoom); plain.style.zoom = 0; said.push(child.currentCSSZoom);
        \\  document.documentElement.style.zoom = 2; said.push(child.currentCSSZoom, deep.currentCSSZoom);
        \\  return said.join();
        \\})()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("1,1,2,3,3,1,3,2,8,8,3,1,1,0.5,0.5,1,2,6", said);
}

test "currentCSSZoom is what the zoom of an element and of those around it come to (GitHub #223)" {
    try helpers.onFreshThread(zooms);
}
