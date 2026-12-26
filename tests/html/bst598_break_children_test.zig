//! What a script puts into a `<br>` or a `<wbr>` shows nowhere and has no box, and asking about it ends nothing (GitHub #1642): a line break holds
//! nothing, in Chrome, Firefox and Safari too.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn breakChildren() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  const said = [], el = (name, css, ...children) => { const e = document.createElement(name); if (css) e.style.cssText = css; e.append(...children); return e; };
        \\  for (const name of ['br', 'wbr']) for (const css of ['direction: rtl; overflow: hidden', 'display: flex; flex-direction: column-reverse; overflow: auto']) {
        \\    const at = el(name), main = el('div', 'width: 100px; line-height: 10px', 'a', at, 'b'); document.body.replaceChildren(main); const high = main.offsetHeight;
        \\    const child = el('div', css, el('p', '', 'inside')); at.append(child, 'a text');
        \\    const now = () => [child.scrollWidth, child.scrollHeight, child.offsetWidth, child.offsetHeight, child.getClientRects().length, child.firstChild.getClientRects().length].join(' ');
        \\    const come = now(); child.style.width = '50px'; child.firstChild.append('more'); const changed = now(); const text = main.innerText; child.remove();
        \\    said.push(`${name}: ${come}, ${changed}, ${JSON.stringify(text)}, ${main.offsetHeight === high}`);
        \\  }
        \\  return said.join('\n');
        \\})()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(
        \\br: 0 0 0 0 0 0, 0 0 0 0 0 0, "a\nb", true
        \\br: 0 0 0 0 0 0, 0 0 0 0 0 0, "a\nb", true
        \\wbr: 0 0 0 0 0 0, 0 0 0 0 0 0, "ab", true
        \\wbr: 0 0 0 0 0 0, 0 0 0 0 0 0, "ab", true
    , said);
}

test "what a script puts into a line break has no box, and asking how far it scrolls ends nothing" {
    try helpers.onFreshThread(breakChildren);
}
