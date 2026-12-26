//! A legacy colour that holds half of a surrogate pair is a colour, wherever a page writes it (GitHub #1761).
//!
//! "The rules for parsing a legacy color value" (HTML 2.3.6) take any string, and script writes any 16-bit unit into an attribute: `'\ud800'` alone is a
//! string that no UTF-8 can hold. Reading one ended the process, a release build as well: one line of a page, `document.body.bgColor = '\ud800'`, closed the
//! browser at the next question for a style. Each attribute that the rendering section maps by these rules is here, and each property of the document that
//! stands for one. The colours are what Chrome 160, Firefox 162 and Safari 27.3 answer.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\{ const strings = { '\ud800': 'rgb(0, 0, 0)', 'a\udc00b': 'rgb(10, 0, 11)', '#\ud800': 'rgb(0, 0, 0)', '#a\udfffc': 'rgb(10, 0, 12)', 'red\ud800': 'rgb(14, 208, 0)', 'a\ud83d\ude00': 'rgb(10, 0, 0)' };
    \\  const place = document.createElement('div'); document.body.append(place);
    \\  const made = (html) => { place.innerHTML = html; return place.firstElementChild; };
    \\  const own = (html, attribute, property, of = (e) => e) => (color) => { const e = of(made(html)); e.setAttribute(attribute, color); return getComputedStyle(e)[property]; };
    \\  const ofBody = (write, attribute, read) => (color) => { write(color); const said = read(); document.body.removeAttribute(attribute); return said; };
    \\  const back = () => getComputedStyle(document.body).backgroundColor, text = () => getComputedStyle(document.body).color;
    \\  const link = () => getComputedStyle(made(`<a href="never-seen-${Math.random()}">a</a>`)).color, set = (name) => (color) => document.body.setAttribute(name, color);
    \\  const table = '<table><tr><td>a</table>', ways = {
    \\    'body bgcolor': ofBody(set('bgcolor'), 'bgcolor', back), 'body text': ofBody(set('text'), 'text', text), 'body link': ofBody(set('link'), 'link', link),
    \\    'document.bgColor': ofBody((c) => document.bgColor = c, 'bgcolor', back), 'document.fgColor': ofBody((c) => document.fgColor = c, 'text', text),
    \\    'document.linkColor': ofBody((c) => document.linkColor = c, 'link', link),
    \\    'table bgcolor': own(table, 'bgcolor', 'backgroundColor'), 'tbody bgcolor': own(table, 'bgcolor', 'backgroundColor', (t) => t.tBodies[0]),
    \\    'tr bgcolor': own(table, 'bgcolor', 'backgroundColor', (t) => t.rows[0]), 'td bgcolor': own(table, 'bgcolor', 'backgroundColor', (t) => t.rows[0].cells[0]),
    \\    'table bordercolor': own('<table border=1><tr><td>a</table>', 'bordercolor', 'borderTopColor'), 'marquee bgcolor': own('<marquee>a</marquee>', 'bgcolor', 'backgroundColor'),
    \\    'font color': own('<font>a</font>', 'color', 'color'),
    \\    'the colour that a command reads': (color) => { const e = made('<p contenteditable><font>abc</font></p>'); e.firstChild.color = color; e.focus(); getSelection().selectAllChildren(e); return document.queryCommandValue('foreColor'); },
    \\  };
    \\  const wrong = [];
    \\  for (const name in ways) for (const color in strings) { const said = ways[name](color); if (said !== strings[color]) wrong.push(`${name} ${escape(color)}: ${said}`); }
    \\  // What a page may not read, but which is worked out all the same: the colours of a link that was visited, of one that is pressed, and of a rule.
    \\  for (const color in strings) { for (const name of ['vlink', 'alink']) { document.body.setAttribute(name, color); link(); document.body.removeAttribute(name); } document.vlinkColor = document.alinkColor = color; link(); own('<hr>', 'color', 'color')(color); }
    \\  // A command takes one, or says that it does not.
    \\  for (const color in strings) for (const command of ['foreColor', 'backColor', 'hiliteColor']) { const e = made('<p contenteditable>abc</p>'); e.focus(); getSelection().selectAllChildren(e); document.execCommand(command, false, color); if (e.textContent !== 'abc') wrong.push(command); }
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

test "half of a surrogate pair in a legacy colour is a character that is no digit" {
    try helpers.onFreshThread(run);
}
