//! Half of a surrogate pair is a character of a string like any other, wherever a page hands one on (GitHub #1761).
//!
//! Script writes any 16-bit unit into a string, and `'\ud800'` is one that no UTF-8 can hold. Where Crane reads the characters of a string, a reader that is
//! for valid UTF-8 ends the process or makes up an answer. Each way here is asked for what comes back, `escape()`d; Chrome 160, Firefox 162 and Safari 27.3
//! give the same for every one of them. Where they differ from one another, the way is not here.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\{ const s = 'a\ud800b', H = '\ud800', el = (n, t) => { const e = document.createElement(n); if (t !== undefined) e.textContent = t; document.body.append(e); return e; };
    \\  const edited = (text, act) => { const e = el('p', text); e.contentEditable = 'true'; e.focus(); getSelection().selectAllChildren(e); act(e); return e.innerHTML; };
    \\  const ways = {
    \\    // Text, and how it is asked for.
    \\    'textContent': [() => el('p', s).textContent, 'a%uD800b'], 'innerText': [() => { const e = el('p', s); e.style.textTransform = 'uppercase'; return e.innerText; }, 'A%uD800B'],
    \\    'innerText set': [() => { const e = el('p'); e.innerText = s + '\n' + H; return e.innerHTML; }, 'a%uD800b%3Cbr%3E%uD800'], 'outerHTML': [() => { const e = el('p', s); e.title = s; return e.outerHTML; }, '%3Cp%20title%3D%22a%uD800b%22%3Ea%uD800b%3C/p%3E'],
    \\    'XMLSerializer': [() => new XMLSerializer().serializeToString(el('i', s)).slice(-8), '%3Ea%uD800b%3C/i%3E'], 'a range': [() => { const e = el('p', s), r = document.createRange(); r.selectNodeContents(e); return r.toString(); }, 'a%uD800b'],
    \\    'the selection': [() => { getSelection().selectAllChildren(el('p', s)); return getSelection().toString(); }, 'a%uD800b'], 'a pair in two': [() => { const e = el('p', '\ud83d\ude00'); e.firstChild.splitText(1); const cut = e.firstChild.data; e.normalize(); return cut + e.firstChild.data + e.firstChild.length; }, '%uD83D%uD83D%uDE002'],
    \\    'a comment': [() => document.createComment(s).data, 'a%uD800b'], 'the title': [() => { document.title = ' ' + s; return document.title; }, 'a%uD800b'],
    \\    // Markup from script.
    \\    'innerHTML': [() => { const e = el('div'); e.innerHTML = `<p title="${s}">${s}</p>`; return e.firstChild.title + e.textContent; }, 'a%uD800ba%uD800b'], 'insertAdjacentHTML': [() => { const e = el('div'); e.insertAdjacentHTML('beforeend', s); return e.textContent; }, 'a%uD800b'],
    \\    'a fragment': [() => document.createRange().createContextualFragment(s).textContent, 'a%uD800b'], 'setHTMLUnsafe': [() => { const e = el('div'); e.setHTMLUnsafe(s); return e.textContent; }, 'a%uD800b'],
    \\    'XML': [() => new DOMParser().parseFromString(`<a>${s}</a>`, 'text/xml').documentElement.textContent, 'a%uFFFDb'],
    \\    // Names and values.
    \\    'an id': [() => { const e = el('b'); e.id = 'q' + s; return document.getElementById('q' + s) === e; }, 'true'], 'a name': [() => { const e = el('img'); e.name = 'w' + s; return document['w' + s] === e; }, 'true'], 'classList': [() => { const e = el('p'); e.classList.add(s, H); return e.className; }, 'a%uD800b%20%uD800'],
    \\    'dataset': [() => { const e = document.createElement('p'); e.dataset[s] = s; return e.outerHTML; }, '%3Cp%20data-a%uD800b%3D%22a%uD800b%22%3E%3C/p%3E'], 'setAttribute': [() => { const e = document.createElement('p'); e.setAttribute(s, '1'); return e.outerHTML; }, '%3Cp%20a%uD800b%3D%221%22%3E%3C/p%3E'],
    \\    'createElement': [() => document.createElement(s).localName, 'a%uD800b'], 'an event': [() => { let said; addEventListener(s, (e) => said = e.type, { once: true }); dispatchEvent(new Event(s)); return said; }, 'a%uD800b'], 'aria': [() => { const e = el('button'); e.ariaLabel = s; return e.getAttribute('aria-label'); }, 'a%uD800b'],
    \\    // Controls.
    \\    'a text area': [() => { const e = el('textarea', s); return e.value + e.textLength; }, 'a%uD800b3'], 'a pattern': [() => { const e = el('input'); e.pattern = 'a.b'; e.value = s; return e.checkValidity(); }, 'true'], 'two halves in a value': [() => { const e = el('textarea', '\ud83d'); e.value += '\ude00'; return e.value + e.value.length; }, '%uD83D%uDE002'],
    \\    'an option': [() => { const e = el('select'); e.append(new Option(' ' + s + ' ')); return e.value + e.options[0].text; }, 'a%uD800ba%uD800b'], 'text typed': [() => edited('x', () => document.execCommand('insertText', false, s)), 'a%uD800b'],
    \\    // Style.
    \\    'a selector': [() => { const e = el('style', `.${s} { color: red }`); return e.sheet.cssRules[0].selectorText; }, '.a%uFFFDb'], 'what it matches': [() => { el('style', `.${s} { color: rgb(1, 2, 3) }`); const e = el('p'), f = el('p'); e.className = s; f.className = 'a\ufffdb'; return getComputedStyle(e).color + getComputedStyle(f).color; }, 'rgb%280%2C%200%2C%200%29rgb%281%2C%202%2C%203%29'],
    \\    'querySelector': [() => { const e = el('p'); e.title = s; return document.querySelector(`[title="${s}"]`) === e; }, 'false'], 'CSS.escape': [() => CSS.escape(s + '"'), 'a%uD800b%5C%22'], 'a layer': [() => el('style', `@layer ${s} { }`).sheet.cssRules[0].name, 'a%uFFFDb'],
    \\    'its width': [() => el('span', H).offsetWidth > 0, 'true'], 'its width in a canvas': [() => { const c = el('canvas').getContext('2d'); return c ? c.measureText(H).width > 0 : true; }, 'true'], 'lines': [() => { const e = el('p', `a${H} b `.repeat(60)); e.style.width = '90px'; return e.offsetHeight > 30; }, 'true'],
    \\    // What counts characters.
    \\    'string-length()': [() => document.evaluate('string-length(.)', el('p', s), null, 1, null).numberValue, '3'], 'contains()': [() => document.evaluate(`contains(., "${H}")`, el('p', s), null, 3, null).booleanValue, 'true'], 'words': [() => [...new Intl.Segmenter('en', { granularity: 'word' }).segment('a' + H + ' b')].length, '4'],
    \\    // Where it leaves script.
    \\    'a clone': [() => structuredClone({ [s]: s })[s], 'a%uD800b'], 'an address': [() => new URL('http://a.test/#' + s).hash, '%23a%25EF%25BF%25BDb'], 'bytes': [() => String(new TextEncoder().encode(H)), '239%2C191%2C189'], 'history': [() => { history.replaceState(s, ''); return history.state; }, 'a%uD800b'],
    \\  };
    \\  const wrong = [];
    \\  for (const [name, [way, right]] of Object.entries(ways)) { let said; try { said = escape(String(way())); } catch (e) { said = 'threw ' + e; } if (said !== right) wrong.push(`${name}: ${said}, and not ${right}`); }
    \\  globalThis.answer = wrong.join('\n') || 'right'; }
;

fn run() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    const answer = try page.evaluate("answer");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("right", answer);
}

test "half of a surrogate pair comes back as it is said, whatever a page does with it" {
    try helpers.onFreshThread(run);
}
