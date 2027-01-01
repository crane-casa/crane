//! In a @keyframes rule the last declaration counts, whether it is of a side by its name or by the direction of the text; in the keyframes of animate() the physical one does (GitHub #2499).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn ordered() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.wrong = []; const sheet = document.head.appendChild(document.createElement('style')); document.body.innerHTML = '<div id=e></div>';
        \\const row = (rule, want, style = '', name = 'height') => { sheet.textContent = `@keyframes k { ${rule} } #e { animation: k 10s -5s paused linear; height: 0px; width: 0px; margin: 0px }`; e.style.cssText = style; const is = getComputedStyle(e)[name]; if (is !== want) wrong.push(`${rule} ${style}: ${is}`); };
        \\row('to { height: 200px; block-size: 100px }', '50px'); row('to { block-size: 100px; height: 200px }', '100px'); row('from { height: 100px; block-size: 200px } to { block-size: 100px; height: 300px }', '250px');
        // The same property once more, in the block or in another one.
        \\row('to { height: 200px; block-size: 100px; height: 300px }', '150px'); row('to { height: 200px } to { block-size: 100px } to { height: 300px }', '150px');
        \\row('to { margin-left: 40px; margin: 20px }', '10px', '', 'marginLeft'); row('to { margin: 20px; margin-inline-start: 40px }', '20px', '', 'marginLeft');
        // By the direction of the text, whatever that was before.
        \\row('to { width: 300px; block-size: 200px }', '100px', 'writing-mode: vertical-rl', 'width'); row('to { width: 300px; block-size: 200px }', '150px', '', 'width');
        // A script's keyframes, where the physical property counts.
        \\sheet.textContent = '#e { height: 0px }'; e.style.cssText = ''; const one = e.animate([{}, { height: '200px', blockSize: '100px' }], 1000); one.pause(); one.currentTime = 500; if (getComputedStyle(e).height !== '100px') wrong.push('animate: ' + getComputedStyle(e).height);
    );
    const wrong = try page.evaluate("wrong.join('; ')");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "the last declaration of a side counts in a @keyframes rule (GitHub #2499)" {
    try helpers.onFreshThread(ordered);
}
