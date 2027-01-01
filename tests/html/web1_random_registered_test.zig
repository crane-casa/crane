//! random() in a registered custom property: a value of its syntax, one for the document or for each element as its key says (Values 5 9.4; GitHub #2498).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn drawn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.wrong = []; document.body.innerHTML = '<p id=one></p><p id=two></p>'; const sheet = document.head.appendChild(document.createElement('style'));
        \\const registered = '@property --n { syntax: "<number>"; inherits: false; initial-value: 7 } @property --l { syntax: "<length>+"; inherits: true; initial-value: 0px } ';
        \\const read = (rules, name = '--n') => { sheet.textContent = registered + rules; return [one, two].map((e) => getComputedStyle(e).getPropertyValue(name)); };
        \\const row = (what, is) => { if (!is) wrong.push(what); };
        // "If the maximum value is less than the minimum value, it behaves as if it were the same as the minimum."
        \\row('the least', String(read('p { --n: random(300, 100) }')) === '300,300');
        \\const [a, b] = read('p { --n: random(1000, 1000000) }').map(Number); row(`within: ${a}`, a >= 1000 && a <= 1000000); row('one for each element', a !== b); row('and it stays', String(read('p { --n: random(1000, 1000000) } q {}')) === String([a, b]));
        \\const [x, y] = read('p { --n: random(--name, 0, 1000000) }'); row('one for all by its name', x === y && x !== '7');
        \\const [c, d] = read('p { --n: random(element-scoped, 0, 1000000) }'); row('for each element', c !== d && c !== '7');
        \\const [e] = read('p { --l: random(0px, 100000px) random(0px, 100000px) }', '--l'); row(`two: ${e}`, /^[\d.]+px [\d.]+px$/.test(e) && e.split(' ')[0] !== e.split(' ')[1]);
        \\row('by a var()', String(read('p { --n: var(--m); --m: random(300, 100) }')) === '300,300'); row('of another type', String(read('p { --n: random(300px, 100px) }')) === '7,7');
        // An animation to it.
        \\sheet.textContent = registered; const half = one.animate({ '--n': ['100', 'random(300, 100)'] }, 1000); half.pause(); half.currentTime = 500; row('half way', getComputedStyle(one).getPropertyValue('--n') === '200');
    );
    const wrong = try page.evaluate("wrong.join('; ')");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "random() in a registered custom property has a value (GitHub #2498)" {
    try helpers.onFreshThread(drawn);
}
