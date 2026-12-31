//! Text that comes, goes and changes in a page that is laid out already: what a ::before with `display: contents` writes (GitHub #1874), the reading of a <ruby> (#1773), what a hyphenated line ends
//! with (#1295) and a marker with a `content` (#1712). Each page is asked behind every change, and then once more as it was written from nothing: both answers are the same, and the numbers are
//! those of Chrome 160, Firefox 162 and Safari 27.3 where a letter is 0.6em wide.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");
const platform = @import("platform");
const testing = std.testing;

fn changes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.documentElement.innerHTML = `<head></head><body style="margin: 0"><style>
        \\  p { font: 10px/20px monospace; margin: 0; display: inline-block } p[class]::before { display: contents; content: "abcd" } p.two::before { content: "xy" } p.none::before { display: none }
        \\  ul { list-style: none; margin: 0; padding: 0; font: 10px/20px monospace } ul.m li::marker { content: "abc" }
        \\  .h { width: 30px; font: 10px/20px monospace }
        \\</style><div id=w></div></body>`;
        \\globalThis.wrong = [];
        \\const letter = () => { const s = document.createElement('span'); s.style.cssText = 'position: absolute; font: 10px/20px monospace'; s.textContent = 'x'.repeat(100); document.body.append(s); const n = s.getBoundingClientRect().width / 100; s.remove(); return n; };
        \\const X = letter(), near = (a, b) => Math.abs(a - b) < 0.05;
        \\globalThis.steps = (html, ask, all) => {
        \\  w.innerHTML = html;
        \\  for (const [does, wanted] of all) {
        \\    does();
        \\    const now = ask(); const kept = w.innerHTML; w.innerHTML = ''; w.offsetHeight; w.innerHTML = kept; const again = ask();
        \\    if (!near(now, again)) wrong.push(`${does}: ${now}, and ${again} from nothing`);
        \\    if (!near(now, wanted)) wrong.push(`${does}: ${now}, and not ${wanted}`);
        \\  }
        \\};
        \\const p = () => w.querySelector('p');
        \\steps('<p><b>three</b></p>', () => p().getBoundingClientRect().width, [
        \\  [() => {}, 5 * X], [() => { p().className = 'one' }, 9 * X], [() => { p().className = 'two' }, 7 * X], [() => { p().className = 'none' }, 5 * X], [() => { p().className = 'one' }, 9 * X],
        \\  [() => { p().removeAttribute('class') }, 5 * X] ]);
        \\const after = () => w.querySelector('i').getBoundingClientRect().x, rt = () => w.querySelector('rt');
        \\steps('<p><ruby>ab<rt>x</rt></ruby><i>c</i></p>', after, [
        \\  [() => {}, 2 * X], [() => { rt().textContent = 'xxxx' }, 2 * X], [() => { rt().textContent = 'x' }, 2 * X], [() => { rt().style.fontSize = '10px' }, 2 * X], [() => { rt().remove() }, 2 * X] ]);
        \\const h = () => w.querySelector('.h');
        \\steps('<div class=h>abc&shy;def</div>', () => h().getBoundingClientRect().height, [
        \\  [() => {}, 40], [() => { h().style.width = '24.5px' }, 40], [() => { h().style.hyphenateCharacter = '"===="' }, 40], [() => { h().style.width = '80px' }, 20] ]);
        \\const u = () => w.querySelector('ul');
        \\steps('<ul><li></li></ul>', () => u().getBoundingClientRect().height, [
        \\  [() => {}, 0], [() => { u().className = 'm' }, 20], [() => { u().style.listStylePosition = 'inside' }, 20], [() => { u().className = '' }, 0] ]);
    );
    const said = try page.evaluate("wrong.join('\\n') || 'ok'");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("ok", said);
}

test "text that is written beside the page's own comes, goes and changes as if the page had been so from the start" {
    try helpers.onFreshThread(changes);
}
