//! An item of a `-webkit-box` shrinks below what it holds, in both directions (GitHub #2494).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn shrunk() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.wrong = []; document.head.appendChild(document.createElement('style')).textContent = '.b { display: -webkit-box; width: 50px; height: 50px } .b > * { display: block; border: 0; padding: 0; margin: 0; font: 20px/1 monospace; -webkit-box-flex: 1 } .down { -webkit-box-orient: vertical } .stays > * { -webkit-box-flex: 0 } .f { display: flex }';
        \\const size = (markup, name, down) => { document.body.innerHTML = `<div class="${name}">${markup}</div>`; const r = document.body.firstChild.firstChild.getBoundingClientRect(); return down ? r.height : r.width; };
        \\const items = ['<input>', '<input type=button value=XXXXXXXXXXXX>', '<select><option>XXXXXXXXXXXX</select>', '<button>XXXXXXXXXXXX</button>', '<iframe></iframe>', '<canvas width=300 height=100></canvas>', '<div>XXXXXXXXXXXX</div>', '<div style="width: 200px; height: 200px"></div>'];
        \\for (const markup of items) {
        \\  if (size(markup, 'b') !== 50) wrong.push(`${markup}: ${size(markup, 'b')} wide`);
        // One that says no flex, and one that says a minimum, stay as they are; and so does an item of a flex container.
        \\  if (size(markup, 'b stays') < 60 && !markup.startsWith('<div>')) wrong.push(`${markup}: ${size(markup, 'b stays')} wide without flex`);
        \\}
        \\for (const markup of ['<iframe></iframe>', '<canvas width=300 height=300></canvas>', '<div style="height: 200px">X</div>', '<input style="height: 90px">']) if (size(markup, 'b down', true) !== 50) wrong.push(`${markup}: ${size(markup, 'b down', true)} high`);
        // A clamped box (`-webkit-line-clamp`) is one too, and its items say no flex.
        \\document.body.innerHTML = '<div style="display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; overflow: hidden; width: 50px; font: 20px/20px monospace"><div>aaa bbb ccc ddd</div></div><div style="display: -webkit-box; -webkit-box-orient: vertical; width: 50px; height: 20px; font: 20px/20px monospace"><p style="margin: 0">aaa bbb ccc</p></div>';
        \\const [clamped, low] = document.body.children; if (clamped.getBoundingClientRect().height !== 40) wrong.push(`clamped: ${clamped.getBoundingClientRect().height}`); if (low.firstChild.getBoundingClientRect().height !== 60) wrong.push(`without flex: ${low.firstChild.getBoundingClientRect().height} high`);
        \\if (size('<div style="min-width: 70px">XXXXXXXXXXXX</div>', 'b') !== 70) wrong.push('min-width'); document.body.innerHTML = '<div class=f style="width: 50px"><div>XXXXXXXXXXXX</div></div>'; if (document.body.firstChild.firstChild.getBoundingClientRect().width < 60) wrong.push('a flex container');
    );
    const wrong = try page.evaluate("wrong.join('; ')");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "an item of a -webkit-box has no automatic minimum size (GitHub #2494)" {
    try helpers.onFreshThread(shrunk);
}
