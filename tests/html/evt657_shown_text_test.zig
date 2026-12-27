//! A text under `text-transform` is laid out as it is shown, and its places are those of the DOM (GitHub #1512). The layout had capitals for the
//! letters of English alone: "подробнее о компании" was 169 px wide in capitals, and is 214.
//!
//! What is shown is said by the same function that `innerText` reads (GitHub #1513), so that each row here asks the page twice: how wide the text is
//! under its transformation, and how wide what `innerText` answers is when it is written there as it is.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

fn expectOk(page: helpers.Page, source: []const u8) !void {
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn widths() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try expectOk(page,
        \\(() => { const off = [], box = document.body.appendChild(document.createElement('div')); box.style.cssText = 'font: 100px Arial; white-space: pre; width: max-content';
        \\const wide = (html, how, lang) => { box.style.textTransform = how; box.lang = lang; box.innerHTML = html; return box.getBoundingClientRect().width; };
        \\const texts = [['uppercase', 'подробнее о компании'], ['uppercase', 'über uns, größe'], ['uppercase', 'więcej o żółtych'], ['uppercase', 'tiếng việt hôm nay'], ['uppercase', 'ŉ ǰ ΐ ẖ ﬃ ᾳ և'], ['lowercase', 'НОВОСТИ ДНЯ İ ẞ'],
        \\  ['uppercase', 'ελλάδα μάιος ή', 'el'], ['uppercase', 'ελλάδα μάιος ή', ''], ['uppercase', 'istanbul ılık', 'tr'], ['lowercase', 'ISPARTA İZMİR', 'tr'], ['lowercase', 'Ì Į́ J́ Ĩ', 'lt'],
        \\  ['capitalize', "“quoted” (word) don't été à", 'fr'], ['capitalize', 'ijsland', 'nl'], ['capitalize', 'd<span>on</span>\'t <span>w</span>ait b c<br>d <span>é</span>t<span>é</span>', ''], ['uppercase full-width', 'aß', '']];
        \\for (const [how, html, lang] of texts) { const is = wide(html, how, lang ?? ''), shown = box.innerText, want = wide(shown.replace(/\n/g, '<br>'), 'none', ''); if (Math.abs(is - want) > 0.05 || shown === html) off.push(`${how} ${lang ?? ''} ${html}: ${is.toFixed(2)}, and "${shown}" is ${want.toFixed(2)}`); }
        // Each letter of the alphabets that have two cases, by JavaScript's tables. (The two of them are Unicode's.) All stand in one page, each as wide as it is by itself: with a page
        // for each of them this took 38 s with the thread checker (GitHub #1894).
        \\const each = (letters, how) => { box.style.textTransform = how; box.lang = ''; box.innerHTML = letters.map(c => `<p style="margin: 0; width: max-content">${c}</p>`).join(''); return [...box.children].map(e => e.getBoundingClientRect().width); };
        \\const letters = []; for (const [a, b] of [[0xC0, 0x24F], [0x250, 0x2AF], [0x370, 0x52F], [0x531, 0x587], [0x1E00, 0x1FFF], [0xFB00, 0xFB17]]) for (let i = a; i <= b; i++) letters.push(String.fromCodePoint(i));
        \\for (const [how, to] of [['uppercase', 'toUpperCase'], ['lowercase', 'toLowerCase']]) { const some = letters.filter(c => c[to]() !== c), shown = some.map(c => c[to]()), is = each(some, how), want = each(shown, 'none'); if (some.length < 500) off.push(`${some.length} letters`); some.forEach((c, i) => { if (Math.abs(is[i] - want[i]) > 0.05) off.push(`${how} ${c}: ${is[i]}, and ${shown[i]} is ${want[i]}`); }); }
        \\return off.length ? off.length + ' off: ' + off.slice(0, 12).join('; ') : 'ok'; })()
    );
}

test "evt657 shown text: a text in other letters by CSS is as wide as those letters" {
    try helpers.onFreshThread(widths);
}

/// A place in the text, by its offset and by a point, where one letter is shown as two, three or none.
fn places() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try expectOk(page,
        \\(() => { const off = [], box = document.body.appendChild(document.createElement('div')); box.style.cssText = 'font: 40px/50px Arial; position: absolute; left: 0; top: 0; white-space: pre';
        \\for (const [how, lang, text] of [['uppercase', '', 'aßb ŉc ﬃx'], ['uppercase', 'el', 'μα\u0301ιος ᾳβ'], ['lowercase', 'tr', 'IİI'], ['uppercase', '', 'plain words'], ['capitalize', '', "don't été"]]) {
        \\  box.style.textTransform = 'none'; const span = (t) => { box.textContent = t; return box.getBoundingClientRect().width; };
        \\  box.lang = lang; box.style.textTransform = how; box.textContent = text; const node = box.firstChild, all = box.innerText;
        // Where each letter ends: as wide as what innerText has for the text until there. (A capital goes by what is after it, too: the final sigma, a diphthong.)
        \\  const ends = [0]; for (let i = 1; i <= text.length; i++) { const range = new Range(); range.setStart(node, 0); range.setEnd(node, i); ends.push(range.getBoundingClientRect().width); }
        \\  if (Math.abs(ends.at(-1) - box.getBoundingClientRect().width) > 0.05) off.push(`${text}: the last letter ends at ${ends.at(-1)}, and the box at ${box.getBoundingClientRect().width}`);
        \\  for (let i = 1; i <= text.length; i++) if (ends[i] < ends[i - 1] - 0.01) off.push(`${text}: letter ${i} goes back`);
        // A point a third into a letter is before it, one at two thirds behind it. (No caret stands between a letter and its mark.)
        \\  for (let i = 0; i < text.length; i++) { const from = ends[i], to = ends[i + 1]; if (to - from < 3) continue; for (const [part, want] of [[1 / 3, i], [2 / 3, i + 1]]) { const at = document.caretPositionFromPoint(from + (to - from) * part, 25); if (at.offsetNode !== node || ends[at.offset] !== ends[want]) off.push(`${how} ${text}: ${part.toFixed(2)} into letter ${i} is ${at.offset}, not ${want}`); } }
        \\  if (how === 'uppercase' && text.includes('ß')) { const one = ends[2] - ends[1], s = (() => { box.style.textTransform = 'none'; box.textContent = 'SS'; return box.getBoundingClientRect().width; })(); if (Math.abs(one - s) > 0.05) off.push(`ß is ${one} wide, and SS ${s}`); } }
        \\return off.length ? off.length + ' off: ' + off.slice(0, 12).join('; ') : 'ok'; })()
    );
}

test "evt657 shown text: a range and a point are in the letters that are shown, and their offsets in the text" {
    try helpers.onFreshThread(places);
}

/// A field that shows its value in capitals, a select, a button, generated text, a drawing's text, and a language that is told later.
fn elsewhere() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try expectOk(page,
        \\(() => { const off = [], sheet = document.head.appendChild(document.createElement('style')); sheet.textContent = '* { font: 20px Arial } .u { text-transform: uppercase } .g::before { content: "größe" } .h::before { content: "GRÖSSE" }';
        \\const wide = (html) => { const box = document.body.appendChild(document.createElement('div')); box.style.cssText = 'width: max-content'; box.innerHTML = html; const is = box.firstElementChild.getBoundingClientRect().width; box.remove(); return is; };
        \\const same = (what, shown, plain, written) => { const x = wide(shown), y = wide(written); if (Math.abs(x - y) > 0.05 || x === wide(plain)) off.push(`${what}: ${x} and ${y}`); };
        \\same('button', '<input type=button class=u value="größe">', '<input type=button value="größe">', '<input type=button value="GRÖSSE">');
        \\same('select', '<select class=u><option>größe<option>x</select>', '<select><option>größe<option>x</select>', '<select><option>GRÖSSE<option>X</select>');
        \\same('generated', '<span class="u g"></span>', '<span class=g></span>', '<span class=h></span>');
        \\const drawn = (attributes, text) => { const box = document.body.appendChild(document.createElement('div')); box.innerHTML = `<svg width=500 height=50><text y=30 ${attributes}>${text}</text></svg>`; const t = box.querySelector('text'), is = [t.getComputedTextLength(), t.getNumberOfChars()]; box.remove(); return is; };
        \\const [a, n] = drawn('style="text-transform: uppercase"', 'größe'), [b] = drawn('', 'GRÖSSE'); if (Math.abs(a - b) > 0.05 || n !== 5) off.push(`a drawing's text is ${a} long, of ${n} letters, and ${b}`);
        // The language is told once the text is laid out.
        \\const greek = document.body.appendChild(document.createElement('span')); greek.className = 'u'; greek.textContent = 'ίιίι'; const was = greek.getBoundingClientRect().width; greek.lang = 'el'; const is = greek.getBoundingClientRect().width; greek.lang = ''; const again = greek.getBoundingClientRect().width;
        \\greek.lang = 'el'; const shown = greek.innerText; greek.className = ''; greek.textContent = shown; const want = greek.getBoundingClientRect().width; if (shown !== 'ΙΪΙΪ' || Math.abs(is - want) > 0.05 || again !== was) off.push(`in Greek: ${was}, ${is}, ${again}, and ${shown} is ${want}`);
        \\return off.length ? off.length + ' off: ' + off.slice(0, 12).join('; ') : 'ok'; })()
    );
}

test "evt657 shown text: a button, a select, generated text and a drawing show the same letters, in the language that is told" {
    try helpers.onFreshThread(elsewhere);
}

/// The words of `capitalize` (GitHub #1513), as innerText and the accessibility tree have them.
fn words() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try expectOk(page,
        \\(() => { const off = [], box = document.body.appendChild(document.createElement('h2')); box.style.textTransform = 'capitalize';
        \\for (const [html, want] of [["today's deals: don't miss it’s o'neill", "Today's Deals: Don't Miss It’s O'neill"], ["l'été foo·bar state-of-the-art e.g. 3'b", "L'été Foo·bar State-Of-The-Art E.G. 3'B"], ['mixed中文word', 'Mixed中文Word'],
        \\  ["do<b>n</b><i>'</i>t <b>h</b>ello wor<i>ld</i>", "Don't Hello World"], ['a<img>b c<button>d</button>e', 'AB CdE'], ['a<span style="float: left">x</span>b', null], ['straße ǆ', 'Straße ǅ']]) {
        \\  box.innerHTML = html; const is = box.innerText.replace(/\n/g, ''); if (want !== null && is !== want) off.push(`${html}: ${is}, not ${want}`); }
        \\return off.length ? off.length + ' off: ' + off.join('; ') : 'ok'; })()
    );
}

test "evt657 shown text: capitalize makes no word of what follows an apostrophe" {
    try helpers.onFreshThread(words);
}

/// The accessible name has the letters in the case that they are shown in, and the small kana as they are written: 「びょういん」 is a hospital and 「びよういん」 a beauty
/// parlor (accname's comp_name_from_content.html; Firefox 162 and Safari 27.3 answer so, and Chrome 160 has no `full-size-kana`).
fn names() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    for ([_][3][]const u8{
        .{ "uppercase", "Call us", "CALL US" },
        .{ "capitalize", "call us", "Call Us" },
        .{ "full-size-kana", "びょういんのかんじゃサービス", "びょういんのかんじゃサービス" },
        .{ "uppercase full-width full-size-kana", "call ゃ", "CALL ゃ" },
        .{ "none", "Call us", "Call us" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const script = try std.fmt.allocPrint(testing.allocator, "document.body.innerHTML = '<h1 id=h lang=ja style=\"text-transform: {s}\">{s}</h1>';", .{ row[0], row[1] });
        defer testing.allocator.free(script);
        try page.run(script);
        const heading = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("h"))) orelse return error.NoHeading;
        const name = try dom.accessibility.computedName(testing.allocator, heading, .{ .is_focusable = &isFocusable });
        defer testing.allocator.free(name);
        try testing.expectEqualStrings(row[2], name);
    }
}

fn isFocusable(_: *runtime.Instance) bool {
    return false;
}

test "evt657 shown text: a name for who hears a page has the case of its letters and none of their other forms" {
    try helpers.onFreshThread(names);
}
