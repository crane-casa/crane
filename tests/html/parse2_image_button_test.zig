//! How large an image button is (HTML 4.10.5.1.19, 15.5.12): as its picture where nothing says another size, which was nothing at all, and what
//! its width and height attributes answer.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// The picture is 4 by 2. The last two have none, and show their text (GitHub #1505): one at once, and one when its picture did not come.
fn sizes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const png = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAIAAADwyuo0AAAAEElEQVR42mP4z8AARwzIHABvqgf5aN2vpwAAAABJRU5ErkJggg==';
        \\const given = ['', 'width=10', 'height=10', 'width=10 height=20', 'width=abc', 'style="display: none"', 'style="display: none" width=7', 'style="display: none" width=-7 height=5px', 'style="padding: 3px; border: 1px solid"'];
        \\document.head.innerHTML = '<style>input { padding: 0; border: 0; margin: 0 }</style>';
        \\document.body.innerHTML = '<form>' + given.map(a => `<input type=image src="${png}" ${a}>`).join('') + `<input type=text src="${png}"><input type=image width=9><input type=image src="data:,nothing"></form>`;
        \\const all = [...document.querySelectorAll('input')], size = e => e.width + ' ' + e.height;
        \\globalThis.before = all.map(size).join('; ');
        \\globalThis.after = () => {
        \\  const said = [all.map(size).join('; '), all[0].offsetWidth + ' ' + all[0].offsetHeight, all[8].offsetWidth + ' ' + all[8].offsetHeight];
        \\  // The coordinate of a click is one of the picture's.
        \\  let sent; all[0].form.addEventListener('submit', e => { e.preventDefault(); sent = [...new FormData(e.target, e.submitter)].filter(([name]) => name === 'x' || name === 'y').join(' '); });
        \\  const box = all[0].getBoundingClientRect(); all[0].dispatchEvent(new MouseEvent('click', { clientX: box.x + 3, clientY: box.y + 1 }));
        \\  // One that is no image button any more shows no picture.
        \\  all[0].type = 'text';
        \\  return [...said, sent, size(all[0])].join('\n');
        \\};
    );
    try page.settle();
    const said = try page.evaluate("before + '\\n' + after()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\0 0; 10 0; 0 10; 10 20; 0 0; 0 0; 7 0; 0 5; 0 0; 0 0; 9 31; 0 0
        \\4 2; 10 5; 20 10; 10 20; 4 2; 4 2; 7 2; 4 5; 4 2; 0 0; 9 31; 57 16
        \\4 2
        \\12 10
        \\x,3 y,1
        \\0 0
    , said);
}

test "an image button is as large as its picture" {
    try helpers.onFreshThread(sizes);
}
