//! GitHub #2573: what a ::before or an ::after writes is no part of `innerText`, and stands in the line with the text: a space beside it is neither the line's first
//! nor its last. Crane collapsed it, so a button with an icon was written together with the link before it.
//!
//! Chrome 160, Firefox 162 and Safari 27.3 say each of these, and Chrome and Safari the same of a selection.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn beside() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>.i::before { content: ""; display: inline-block; width: 5px } .n::before { content: "" } .x::before { content: "x" } .a::after { content: ""; display: inline-block } .y::after { content: "y" }
        \\  .p::before { content: "q"; position: absolute } .f::before { content: "q"; float: left } .q::before { content: open-quote } .c::before { content: counter(z) } .h::before { content: "x"; visibility: hidden } .d::before { content: "x"; display: none }
        \\  .k::before { content: "x"; display: contents } .g::before { content: url("data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7") }</style>`;
        \\const shapes = { box: (k) => `<u>A</u><span class=${k} style="display: inline-block"> B </span><u>C</u>`, inline: (k) => `<u>A </u><span class=${k}> B </span> <u>C</u>`, block: (k) => `<div class=${k}> B <u>C</u></div>`,
        \\  deep: (k) => `<div class=${k}>\n <b>B</b>\n </div>`, empty: (k) => `<u>A </u><span class=${k}></span> <u>C</u>`, unseen: (k) => `<u>A</u><span class=${k} style="visibility: hidden"> B </span><u>C</u>`, word: (k) => `<div class=${k} style="text-transform: capitalize">bc</div>` };
        \\const inLine = { box: 'A BC', inline: 'A  B C', block: ' B C', deep: ' B', empty: 'A  C', word: 'Bc' }, behind = { box: 'AB C', inline: 'A B  C', block: 'B C', deep: 'B ', empty: 'A  C', word: 'Bc' }, none = { box: 'ABC', inline: 'A B C', block: 'B C', deep: 'B', empty: 'A C', word: 'Bc' };
        \\const right = { i: inLine, x: { ...inLine, word: 'bc' }, q: inLine, c: inLine, h: { ...inLine, word: 'bc' }, k: { ...inLine, word: 'bc' }, g: inLine, a: behind, y: behind, n: none, p: none, f: none, d: none, other: none };
        \\const wrong = []; for (let round = 0; round < 3; round++) for (const [k, said] of Object.entries(right)) for (const [shape, text] of Object.entries(said)) {
        \\  const d = document.createElement('div'); d.innerHTML = shapes[shape](k); document.body.append(d); for (const again of [1, 2, 3]) if (d.innerText !== text) wrong.push(`${k}, ${shape}, ${again}: ${JSON.stringify(d.innerText)} for ${JSON.stringify(text)}`);
        \\  getSelection().selectAllChildren(d); if (String(getSelection()) !== text) wrong.push(`${k}, ${shape}, selected: ${JSON.stringify(String(getSelection()))} for ${JSON.stringify(text)}`); d.remove();
        \\}
        \\if (wrong.length) throw new Error(wrong.join('\n'));
        \\// The same elements with another class: what was read before stands for nothing.
        \\const d = document.createElement('div'); d.innerHTML = '<u>A</u><span style="display: inline-block"> B </span>'; document.body.append(d); const said = []; for (const k of ['', 'x', 'n', 'i', '']) { d.lastChild.className = k; said.push(d.innerText, d.innerText, d.innerText); }
        \\const sheet = document.createElement('style'); sheet.textContent = 'span::before { content: "z" }'; document.head.append(sheet); said.push(d.innerText, d.innerText); sheet.textContent = ''; said.push(d.innerText);
        \\if (said.join() !== 'AB,AB,AB,A B,A B,A B,AB,AB,AB,A B,A B,A B,AB,AB,AB,A B,A B,AB') throw new Error(said.join());
    );
}

test "a space beside a ::before or an ::after is in innerText, and in the text of a selection" {
    try helpers.onFreshThread(beside);
}
