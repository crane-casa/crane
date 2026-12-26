//! The live lists of an element say what is there wherever its tree is, and wherever that was when they were asked before (GitHub #1756).
//!
//! What a form and a fieldset hold is kept until a change that can touch it. A change in a tree that is in no document touches none of those that were asked in
//! one, so it is told only from the first on that was asked outside. That the page's root element went said nothing: a Document is not "connected" itself, and
//! the question asked that of the parent alone. So a form that went with the page kept its list for good. The other lists of an element have another watch, and
//! are here with it. Chrome 160, Firefox 162 and Safari 27.3 are right in each of these, and so was 0.1.0.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// Each list with the element that it is of, on its own, and what comes to that. `goes`: where the tree that they are in goes to. Every list is asked in between,
/// or none is.
const script =
    \\{ const lists = {
    \\    'form.length': ['<form><input><button>b</button></form>', (e) => e.length, 'input'], 'form.elements': ['<form><input><button>b</button></form>', (e) => e.elements.length, 'input'], 'the names on a form': ['<form><input name=i></form>', (e) => (e.i ? 2 : 0) + (e.k ? 1 : 0), 'input'],
    \\    'fieldset.elements': ['<fieldset><input><select></select></fieldset>', (e) => e.elements.length, 'input'], 'select.options': ['<select><option>1<option>2</select>', (e) => e.options.length, 'option'], 'select.length': ['<select><option>1<option>2</select>', (e) => e.length, 'option'],
    \\    'table.rows': ['<table><tr><td>1<tr><td>2</table>', (e) => e.rows.length, 'tr'], 'table.tBodies': ['<table><tbody></tbody><tbody></tbody></table>', (e) => e.tBodies.length, 'tbody'], 'tbody.rows': ['<table><tr><td>1<tr><td>2</table>', (e) => e.firstChild.rows.length, 'tr', (e) => e.firstChild], 'tr.cells': ['<table><tr><td>1<td>2</table>', (e) => e.rows[0].cells.length, 'td', (e) => e.querySelector('tr')],
    \\    'map.areas': ['<map><area><area></map>', (e) => e.areas.length, 'area'], 'datalist.options': ['<datalist><option><option></datalist>', (e) => e.options.length, 'option'], 'children': ['<ul><li><li></ul>', (e) => e.children.length, 'li'], 'childNodes': ['<ul><li></li><li></li></ul>', (e) => e.childNodes.length, 'li'],
    \\    'getElementsByTagName': ['<ul><li><li></ul>', (e) => e.getElementsByTagName('li').length, 'li'], 'getElementsByClassName': ['<ul><li class=x><li class=x></ul>', (e) => e.getElementsByClassName('x').length, 'li'], 'the radio group': ['<form><input type=radio name=r><input type=radio name=r></form>', (e) => e.elements.r?.length ?? 1, 'input'],
    \\  };
    \\  const goes = { 'document.replaceChildren()': () => document.replaceChildren(), 'documentElement.remove()': () => document.documentElement.remove(), 'another root': () => document.documentElement.replaceWith(document.createElement('html')),
    \\    'the root and back': () => { const e = document.documentElement; e.remove(); document.append(e); }, 'the body': () => document.body.remove(), 'what is around them': () => document.querySelector('main').remove(), 'each by itself': (all) => all.forEach((e) => e.remove()), 'nothing': () => {} };
    \\  const names = Object.keys(lists), wrong = [];
    \\  for (const where in goes) for (const asked of [true, false]) {
    \\    const html = document.createElement('html'), body = document.createElement('body'), main = document.createElement('main'); html.append(body); body.append(main); document.documentElement?.remove(); document.append(html); main.innerHTML = names.map((n) => lists[n][0]).join('');
    \\    const of = [...main.children], is = (what, right) => names.forEach((name, i) => { const n = lists[name][1](of[i]); if (n !== right) wrong.push(`${name}, ${where}${asked ? '' : ', not asked in between'}, ${what}: ${n} and not ${right}`); });
    \\    is('before', 2); goes[where](of); if (asked) is('gone', 2);
    \\    const came = names.map((n, i) => { const c = document.createElement(lists[n][2]); c.className = 'x'; if (n === 'the radio group') { c.type = 'radio'; c.name = 'r'; } else if (c.localName === 'input') c.name = 'k'; (lists[n][3]?.(of[i]) ?? of[i]).append(c); return c; });
    \\    is('one comes', 3); came.forEach((c) => c.remove()); is('it goes', 2);
    \\  }
    \\  globalThis.answer = wrong.slice(0, 20).join('\n') || 'right'; }
;

fn run() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const answer = try page.evaluate("answer");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("right", answer);
}

test "the lists of an element have what is there, once the page's root element is gone" {
    try helpers.onFreshThread(run);
}
