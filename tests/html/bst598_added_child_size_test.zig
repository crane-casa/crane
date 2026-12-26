//! A child that is added to a video, a picture or a canvas takes nothing of its size away: nothing of the child is shown (GitHub #1640). A Debug build
//! compares each layout in part with a whole one, and ends where the two differ.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// The picture is 4 by 2.
fn addedChildren() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR42mP4z8AARwzIHABvqgf5aN2vpwAAAABJRU5ErkJggg==';
        \\document.head.innerHTML = '<style>input { padding: 0; border: 0; margin: 0 }</style>';
        \\document.body.innerHTML = `<video poster="${png}"></video><video poster="${png}"></video><img src="${png}"><input type=image src="${png}"><canvas></canvas><select><option>a</select>`;
        \\const all = [...document.body.children], label = all.pop(), size = (e) => e.offsetWidth + 'x' + e.offsetHeight, sizes = () => all.map(size).join(' ');
        \\globalThis.after = () => {
        \\  const said = [sizes()], width = label.offsetWidth;
        \\  ['source', 'track', 'b', 'b', 'b'].forEach((name, i) => all[i].append(document.createElement(name)));
        \\  said.push(sizes());
        \\  // The canvas is half as high as it is wide.
        \\  all[4].style.width = '60px';
        \\  said.push(size(all[4]));
        \\  // A select is as wide as the longest of its options, and that is measured again.
        \\  label.append(new Option('a longer one'));
        \\  said.push(label.offsetWidth > width);
        \\  return said.join('\n');
        \\};
    );
    try page.settle();
    const said = try page.evaluate("after()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\4x2 4x2 4x2 4x2 300x150
        \\4x2 4x2 4x2 4x2 300x150
        \\60x30
        \\true
    , said);
}

test "a child that is added to a video, a picture or a canvas takes nothing of its size away" {
    try helpers.onFreshThread(addedChildren);
}
