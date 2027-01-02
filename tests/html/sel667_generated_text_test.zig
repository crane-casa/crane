//! What CSS writes into a line has room in it: the value of a counter, the marks of a quotation, and the marker of a list item with
//! `list-style-position: inside`. The layout was handed the strings of a `content` alone, so a numbered heading, a `<q>` and a `<summary>`
//! began too far to the left (GitHub #1187).
//!
//! The first test holds what stands before the text to what Chrome 159 has there. The second makes random trees whose elements count, in one
//! another and beside one another, changes them, and holds each text to a model of CSS Lists 3 4.4 (sel667_counter_model.js, which says what
//! of it was compared with Chrome); in a Debug build the layout of each step is compared with a whole one as well. The others are the numbers
//! that HTML's attributes give, the language of quotation marks, and what a change of one counter has laid out again.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const own_seeds = @import("own_seeds.zig");

const model = @embedFile("sel667_counter_model.js");

fn platformOf(page: helpers.Page) !*platform.BrowserPlatform {
    return html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse error.NoBrowserPlatform;
}

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn room() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // How far the <b> stands from the left edge of its block, in Chrome 159 (macOS, Times New Roman, whose letters are as wide as Liberation
    // Serif's), and how much of a font's width it may be off: a tenth, as the fonts of two hosts are.
    try check(page,
        \\document.head.innerHTML = `<style>body { font: 16px "Times New Roman"; margin: 0; counter-reset: h } b { font-weight: normal } li { list-style-position: inside } .m { width: 400px }
        \\  h2 { counter-increment: h; font-size: 20px } h2::before { content: counter(h) ". " } .big { font-size: 20px } .open::before { content: open-quote } .shut::after { content: close-quote }
        \\  .string::before { content: "ab " } .attribute::before { content: attr(title) } .str li { list-style-type: "- " } .none li { list-style-type: none } .large li { font-size: 32px }
        \\  .strong li::marker { font-weight: bold } .cont li::marker { content: "x" } .path li::marker { content: counters(list-item, ".") " " } .off li::marker { content: none } .empty li::marker { content: "" }
        \\  .inline li { display: inline list-item; list-style-position: outside } .spaced li { letter-spacing: 2px; word-spacing: 3px; text-indent: 10px } .up li { text-transform: uppercase; list-style-type: "abc " }
        \\  .before li::before { content: "ab" } .roman li { list-style-type: upper-roman } .own li { list-style-type: own } @counter-style own { system: cyclic; symbols: "ab" "cde"; prefix: "("; suffix: ") " }
        \\  .sym li { list-style-type: symbols(cyclic "*" "**") } .circle li { list-style-type: circle } .square li { list-style-type: square } .triangle li { list-style-type: disclosure-open } .pre li { white-space: pre }
        \\  .plain li { display: block }</style>`;
        \\const cases = [
        \\  ['<h2><b>x</b></h2>', 20], ['<h2><b>x</b></h2><h2><b>x</b></h2>', 20], ['<p><q class=big><b>x</b></q></p>', 8.89, 20], ['<p class="open shut"><b>x</b></p>', 7.11],
        \\  ['<p class=string><b>x</b></p>', 19.11], ['<p class=attribute title="abc "><b>x</b></p>', 26.2],
        \\  ['<ul class=m><li><b>x</b></ul>', 22], ['<ul class=m><li> <b>x</b></ul>', 22], ['<ol class=m><li><b>x</b></ol>', 16], ['<ol class=m><li>\n  <b>x</b></ol>', 16],
        \\  ['<ul class="m str"><li><b>x</b></ul>', 9.33], ['<ul class="m str"><li> <b>x</b></ul>', 9.33], ['<ul class="m none"><li><b>x</b></ul>', 0], ['<ul class="m large"><li><b>x</b></ul>', 43, 32],
        \\  ['<ol class="m strong"><li><b>x</b></ol>', 16], ['<ol class="m cont"><li><b>x</b></ol>', 8], ['<ol class="m path"><li><b>x</b></ol>', 12], ['<ol class="m off"><li><b>x</b></ol>', 0],
        \\  ['<ol class="m empty"><li><b>x</b></ol>', 0], ['<ol class="m inline"><li><b>x</b></ol>', 16], ['<ol class="m spaced"><li><b>x</b></ol>', 35], ['<ul class="m spaced"><li><b>x</b></ul>', 32],
        \\  ['<ul class="m up"><li><b>x</b></ul>', 26.2], ['<ol class="m before"><li><b>x</b></ol>', 31.11], ['<ul class="m before"><li><b>x</b></ul>', 37.11], ['<ol class="m roman" start=88><li><b>x</b></ol>', 79.98],
        \\  ['<ol class="m own"><li>y</li><li><b>x</b></ol>', 36.86], ['<ol class="m sym"><li>y</li><li><b>x</b></ol>', 20], ['<ul class="m circle"><li><b>x</b></ul>', 22], ['<ul class="m square"><li><b>x</b></ul>', 22],
        \\  ['<ul class="m triangle"><li><b>x</b></ul>', 16.94], ['<ol class="m pre"><li> <b>x</b></ol>', 20], ['<ol class="m"><li><div><b>x</b></div></ol>', 0], ['<ol class="m" reversed><li>y<li>y<li><b>x</b></ol>', 16],
        \\  ['<ol class="m" start=99999><li><b>x</b></ol>', 48], ['<details class=m><summary><b>x</b></summary></details>', 16.94], ['<details class=m open><summary> <b>x</b></summary></details>', 16.94],
        \\  ['<ol class="m plain"><li><b>x</b></ol>', 0]];
        \\const off = [];
        \\for (const [source, want, size = 16] of cases) {
        \\  document.body.innerHTML = source; const b = document.querySelector('b'), at = b.getBoundingClientRect(), of = b.closest('h2, p, li, summary').getBoundingClientRect();
        \\  const is = at.left - of.left; if (Math.abs(is - want) > size / 10) off.push(source + ' ' + is.toFixed(2) + ' for ' + want);
        \\}
        \\if (off.length) return off.join('\n');
        // The marker of an item whose first box is a block has a line of its own.
        \\document.body.innerHTML = '<ol class=m><li><div>x</div></ol><ul class=m><li><div>x</div></ul><ul class="m none"><li><div>x</div></ul>'; const high = [...document.querySelectorAll('li')].map((li) => li.getBoundingClientRect().height);
        \\if (String(high) !== '36,36,18') return 'heights ' + high;
    );
    // Kept boxes: a marker, a counter and a mark that come, change and go.
    try check(page,
        \\document.head.innerHTML = '<style>body { font: 10px monospace; margin: 0 } b { font-weight: normal } ol { list-style: none; margin: 0; padding: 0 } .in { list-style: decimal inside } .str { list-style: "- " inside } .disc { list-style: disc inside } .q::before { content: open-quote } .q::after { content: close-quote } .own { quotes: "aaaa" "b" "cc" "d" }</style>';
        \\document.body.innerHTML = '<ol><li id=li><b>x</b></li></ol><p id=p><b>x</b></p>'; const one = document.createElement('span'); one.textContent = 'x'.repeat(100); document.body.append(one); const unit = one.getBoundingClientRect().width / 100; one.remove();
        \\const li = document.getElementById('li'), p = document.getElementById('p'), at = (e) => { const b = e.querySelector('b'); return Math.round((b.getBoundingClientRect().left - e.getBoundingClientRect().left) / unit * 10) / 10; };
        \\const off = [], step = (name, e, want) => { const is = at(e); if (is !== want) off.push(name + ' ' + is + ' for ' + want); };
        \\step('no marker', li, 0); li.className = 'in'; step('a number', li, 3); li.value = 12; step('twelve', li, 4); li.value = 9; step('nine', li, 3); li.className = 'str'; step('a string', li, 2); li.className = ''; step('and none', li, 0);
        \\li.className = 'in'; li.parentNode.start = 1000; li.removeAttribute('value'); step('from a thousand', li, 6); li.parentNode.removeAttribute('start'); step('from one', li, 3); li.parentNode.className = 'x'; step('the same', li, 3);
        \\p.className = 'q'; step('a mark', p, 1); p.className = 'q own'; step('its own', p, 4); p.style.quotes = 'none'; step('none', p, 0); p.style.quotes = '"xy" "z"'; step('others', p, 2); p.className = ''; step('and gone', p, 0);
        \\if (off.length) return off.join('\n');
    );
}

test "a counter, a quotation mark and an inside marker have the room in their line that Chrome gives them" {
    try helpers.onFreshThread(room);
}

fn randomTrees() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(model ++
        \\
        \\const css = document.createElement('style'); css.textContent = CSS; document.head.append(css);
        \\const tree = document.createElement('div'); tree.id = 'tree'; const ruler = document.createElement('span'); ruler.style.font = '10px monospace'; ruler.textContent = 'x'.repeat(50); document.body.append(tree, ruler);
        \\globalThis.unit = ruler.getBoundingClientRect().width / 50;
        \\globalThis.round = (seed, steps) => {
        \\  state = seed; made = 0; tree.textContent = ''; const lists = seed % 2 == 0; build(tree, 1, lists);
        \\  for (let step = 0; step <= steps; step++) { const first = wrong(tree, unit, itemsFirst); if (first) return 'seed ' + seed + ', step ' + step + ': ' + first + ' in ' + tree.innerHTML.replace(/<b><\/b>/g, '').slice(0, 1500); change(tree, lists); }
        \\  return '';
        \\};
    );
    const first = own_seeds.first(0xc0);
    for (first..first + 10) |seed| {
        const source = try std.fmt.allocPrint(testing.allocator, "const first = round({d}, 10); if (first) return first;", .{seed});
        defer testing.allocator.free(source);
        try check(page, source);
    }
}

test "every counter of random trees that change is the one that CSS Lists gives the box" {
    try helpers.onFreshThread(randomTrees);
}

/// `source`, after which the layout asked of no more than `most` elements whether their style is another one to it.
fn asksOf(page: helpers.Page, source: []const u8, most: u64) !void {
    const adapter = try platformOf(page);
    const before = platform.adapter.layoutStyleRechecks(adapter);
    try check(page, source);
    const after = platform.adapter.layoutStyleRechecks(adapter);
    const count = after.full + after.skipped - before.full - before.skipped;
    if (count > most) std.debug.print("{s}\nasked about {d} elements\n", .{ source, count });
    try testing.expect(count <= most);
}

/// The page's own way to read a number: a counter style that writes a counter's value in as many letters.
const numbers =
    \\document.head.innerHTML = `<style>@counter-style ones { system: additive; additive-symbols: 1 "x", 0 "" }
    \\  body { font: 10px monospace; margin: 0; white-space: nowrap } ol, ul, menu { margin: 0; padding: 0 } li, .item { display: block list-item; list-style: none } li::before, .item::before { content: counter(list-item, ones) } b { font-weight: normal }</style>`;
    \\globalThis.unit = (() => { const one = document.createElement('span'); one.textContent = 'x'.repeat(50); document.body.append(one); const wide = one.getBoundingClientRect().width / 50; one.remove(); return wide; })();
    \\globalThis.valueOf = (li) => { const b = li.querySelector('b'), n = Math.round((b.getBoundingClientRect().left - li.getBoundingClientRect().left) / unit); return n > 230 ? 31 - n : n; };
    \\globalThis.values = (of = 'li, .item') => [...document.querySelectorAll(of)].map(valueOf).join(' ');
;

fn listAttributes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(numbers);
    // HTML 15.3.7 and 4.4.8: what the attributes of a list and of its items say of the numbers.
    try check(page,
        \\document.head.firstChild.append('@counter-style ones { system: additive; additive-symbols: 1 "x", 0 ""; range: infinite infinite; negative: "' + '-'.repeat(231) + '" }'); const off = [];
        \\for (const [source, want] of [
        \\  ['<ol><li><b>x</b><li><b>x</b><li><b>x</b></ol>', '1 2 3'], ['<ol start=5><li><b>x</b><li><b>x</b></ol>', '5 6'], ['<ol start=-2><li><b>x</b><li><b>x</b><li><b>x</b><li><b>x</b></ol>', '-202 -201 0 1'],
        \\  ['<ol start=x><li><b>x</b></ol>', '1'], ['<ol><li><b>x</b><li value=7><b>x</b><li><b>x</b></ol>', '1 7 8'], ['<ol><li value="x"><b>x</b><li value=" 4z"><b>x</b></ol>', '1 4'],
        \\  ['<ol reversed><li><b>x</b><li><b>x</b><li><b>x</b></ol>', '3 2 1'], ['<ol reversed start=2><li><b>x</b><li><b>x</b><li><b>x</b><li><b>x</b></ol>', '2 1 0 -201'], ['<ol reversed><li><b>x</b><li value=7><b>x</b><li><b>x</b></ol>', '8 7 6'],
        \\  ['<ol><li><b>x</b><ol><li><b>x</b><li><b>x</b></ol><li><b>x</b></ol>', '1 1 2 2'], ['<ol><li><b>x</b></li><ol><li><b>x</b><li><b>x</b></ol><li><b>x</b></ol>', '1 1 2 2'], ['<ul><li><b>x</b><li><b>x</b></ul><ol><li><b>x</b></ol>', '1 2 1'],
        \\  ['<menu><li><b>x</b><li><b>x</b></menu><menu><li><b>x</b></menu>', '1 2 1'], ['<ol><li><b>x</b><li style="display: none"><b>x</b><li><b>x</b></ol>', '1 0 2'], ['<ol reversed><li><b>x</b><li style="display: none"><b>x</b><li><b>x</b></ol>', '2 0 1'],
        \\  ['<div class=item><b>x</b></div><div class=item><b>x</b></div>', '1 2'], ['<ol><li style="counter-increment: list-item 3"><b>x</b><li><b>x</b><li style="counter-increment: other"><b>x</b></ol>', '3 4 5'],
        \\  ['<ol><li style="counter-set: list-item 9"><b>x</b><li><b>x</b></ol>', '9 10'], ['<ol style="counter-reset: list-item 3"><li><b>x</b></ol>', '4'], ['<ol style="counter-reset: reversed(list-item)"><li><b>x</b><li><b>x</b></ol>', '2 1'],
        \\  ['<ol reversed><li><b>x</b><ol><li><b>x</b><li><b>x</b></ol><li><b>x</b></ol>', '2 1 2 1'], ['<ol reversed><li><b>x</b><ol reversed><li><b>x</b><li><b>x</b><li><b>x</b></ol><li><b>x</b></ol>', '2 3 2 1 1'],
        \\]) { document.body.innerHTML = source; const is = values(); if (is !== want) off.push(source + ' ' + is + ' for ' + want); }
        \\if (off.length) return off.join('\n');
    );
    try check(page,
        \\document.body.innerHTML = '<ol id=a><li id=i value=4><b>x</b></ol><ol id=r reversed start=3></ol><ol id=n reversed></ol><ol id=p></ol>'; const a = document.getElementById('a'), i = document.getElementById('i');
        \\const said = [getComputedStyle(i).counterSet, ...['a', 'r', 'n', 'p'].map((id) => getComputedStyle(document.getElementById(id)).counterReset)].join('; ');
        \\if (said !== 'list-item 4; list-item 0; reversed(list-item) 4; reversed(list-item); list-item 0') return said;
        \\a.start = 9; if (getComputedStyle(a).counterReset !== 'list-item 8' || valueOf(i) !== 4) return 'start'; i.removeAttribute('value'); if (getComputedStyle(i).counterSet !== 'none' || valueOf(i) !== 9) return 'value ' + valueOf(i);
        \\a.reversed = true; if (valueOf(i) !== 9) return 'reversed'; a.removeAttribute('start'); if (valueOf(i) !== 1) return 'one'; a.style.counterReset = 'list-item 30'; if (valueOf(i) !== 31) return 'style ' + valueOf(i);
    );
}

test "the attributes of a list and of its items give the numbers of the items" {
    try helpers.onFreshThread(listAttributes);
}

fn changes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(numbers);
    try check(page,
        \\document.head.firstChild.append('.q::before { content: open-quote } .q::after { content: close-quote } .c::before { content: counter(c, ones) } .up { counter-increment: c } .far .q { quotes: "aa" "b" "c" "d" } #late { color: red }');
        \\document.body.innerHTML = '<ol>' + '<li><b>x</b></li>'.repeat(200) + '</ol><section>' + '<p><i>x</i></p>'.repeat(200) + '</section><p id=quote class=q><b>x</b></p><p id=late class=c><b>x</b></p>'; globalThis.list = document.querySelector('ol'); globalThis.at = (e) => e.getBoundingClientRect();
        \\const is = values('li'); if (is !== Array.from({ length: 200 }, (_, i) => i + 1).join(' ')) return is;
    );
    // Nothing that is counted: what the change itself is about.
    try asksOf(page, "const p = document.createElement('p'); p.textContent = 'x'; document.querySelector('section').append(p); if (!(at(late).top > 0)) return 'section';", 4);
    try asksOf(page, "document.querySelector('section').children[7].style.paddingLeft = '3px'; at(late); document.querySelector('section').children[7].remove(); at(late);", 6);
    // One more item near the end: the ones after it.
    try asksOf(page, "const li = document.createElement('li'); li.innerHTML = '<b>x</b>'; list.children[190].before(li); if (valueOf(li) !== 191 || valueOf(list.children[191]) !== 192 || valueOf(list.children[189]) !== 190 || valueOf(list.lastChild) !== 201) return values('li');", 30);
    try asksOf(page, "list.children[190].remove(); if (valueOf(list.lastChild) !== 200) return 'back';", 30);
    // A counter that one text shows.
    try asksOf(page, "document.querySelector('section').className = 'up'; if (valueOf(late) !== 1) return 'up ' + valueOf(late); document.querySelector('section').children[3].className = 'up'; if (valueOf(late) !== 2) return 'in it ' + valueOf(late);", 12);
    try asksOf(page, "document.body.style.counterReset = 'c 5'; if (valueOf(late) !== 7) return 'reset ' + valueOf(late); document.querySelector('section').style.display = 'none'; if (valueOf(late) !== 5) return 'hidden ' + valueOf(late); document.querySelector('section').style.display = ''; if (valueOf(late) !== 7) return 'shown';", 480);
    // The language of a text is the marks' of its quotations.
    try check(page,
        \\const left = () => at(quote.querySelector('b')).left, width = () => Math.round(left() / unit); if (width() !== 1) return 'english ' + width();
        \\document.documentElement.lang = 'ja'; if (left() !== 10) return 'japanese ' + left(); quote.lang = 'en'; if (left() !== 10) return 'its own language is not around it'; document.documentElement.lang = ''; if (width() !== 1 || left() === 10) return 'and back';
        \\document.body.className = 'far'; if (width() !== 2) return 'quotes ' + width(); const q = document.createElement('p'); q.className = 'q'; q.innerHTML = '<span class=q></span>'; q.style.quotes = '"" "" "" ""'; document.body.prepend(q); if (width() !== 2) return 'closed ' + width();
        \\const open = document.createElement('style'); open.textContent = 'p.q::after { content: no-open-quote }'; document.head.append(open); if (width() !== 1) return 'deeper ' + width(); open.remove(); q.remove(); if (width() !== 2) return 'last ' + width();
    );
}

test "a change of what is counted lays out the boxes again that show it, and no others" {
    try helpers.onFreshThread(changes);
}

/// `source`, for which the document's texts were counted again by going to no more than `most` elements.
fn visitsOf(page: helpers.Page, source: []const u8, least: usize, most: usize) !void {
    const document = page.browser.current_context.?.document_instance.?;
    const before = dom.style.generated_text.visitsOf(document);
    try check(page, source);
    const count = dom.style.generated_text.visitsOf(document) - before;
    if (count < least or count > most) std.debug.print("{s}\nwent to {d} elements\n", .{ source, count });
    try testing.expect(count >= least and count <= most);
}

fn bigPage() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    // (A Debug build counts everything again for a page that is small, to compare.)
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(numbers);
    // 6,000 elements that count nothing, a list of ten items, and one heading that shows a counter.
    try check(page,
        \\document.head.firstChild.append('body { counter-reset: h } h2 { counter-increment: h; font: inherit } h2::before { content: counter(h, ones) } .more { counter-increment: h }');
        \\document.body.innerHTML = '<main>' + ('<section>' + '<p><i>x</i></p>'.repeat(30) + '</section>').repeat(98) + '</main><ol>' + '<li><b>x</b></li>'.repeat(10) + '</ol><h2 id=last><b>x</b></h2>'; globalThis.last = document.getElementById('last'); globalThis.main = document.querySelector('main');
        \\if (valueOf(last) !== 1) return 'first ' + valueOf(last);
    );
    // What comes and does not count costs the way to it: its siblings and those of the elements that it is in.
    try visitsOf(page, "const p = document.createElement('p'); p.innerHTML = '<i>x</i>'; main.children[40].append(p); if (valueOf(last) !== 1) return 'p';", 3, 40);
    try visitsOf(page, "main.children[40].lastChild.remove(); if (valueOf(last) !== 1) return 'removed';", 2, 40);
    try visitsOf(page, "main.children[7].style.paddingLeft = '3px'; if (valueOf(last) !== 1) return 'style';", 0, 0);
    // What comes and counts is found, wherever it is, and what counts then is passed by no more.
    try visitsOf(page, "const h = document.createElement('h2'); h.textContent = 'x'; main.children[50].children[3].append(h); if (valueOf(last) !== 2) return 'h2 ' + valueOf(last);", 4, 60);
    try visitsOf(page, "main.children[3].children[4].firstChild.className = 'more'; if (valueOf(last) !== 3) return 'more ' + valueOf(last);", 4, 80);
    try visitsOf(page, "main.children[50].remove(); if (valueOf(last) !== 2) return 'less ' + valueOf(last); main.children[3].children[4].firstChild.className = ''; if (valueOf(last) !== 1) return 'none ' + valueOf(last);", 4, 120);
    // One that was hidden, changed out of sight or was out of the document meanwhile.
    try check(page,
        \\const s = main.children[20]; s.style.display = 'none'; if (valueOf(last) !== 1) return 'hidden'; s.children[2].firstChild.className = 'more'; if (valueOf(last) !== 1) return 'out of sight'; s.style.display = ''; if (valueOf(last) !== 2) return 'shown ' + valueOf(last);
        \\s.remove(); if (valueOf(last) !== 1) return 'out'; const h = document.createElement('h2'); s.children[9].append(h); s.children[2].firstChild.className = ''; main.append(s); if (valueOf(last) !== 2) return 'and in ' + valueOf(last); h.remove(); if (valueOf(last) !== 1) return 'and without';
    );
}

test "a count passes by what counts nothing" {
    try helpers.onFreshThread(bigPage);
}

fn hiddenAndShadowed() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(numbers);
    // The flat tree's order, and the counter styles of the tree that asks.
    try check(page,
        \\document.head.firstChild.append('.c { counter-increment: c } .c::before { content: counter(c, ones) } .own::before { content: counter(c, pairs) } @counter-style pairs { system: additive; additive-symbols: 1 "yy" } body { counter-reset: c }');
        \\document.body.innerHTML = '<div id=host><p slot=two class=c><b>x</b></p><p slot=one class=c><b>x</b></p></div><p id=after class=c><b>x</b></p>'; const [two, one] = host.children;
        \\const shadow = host.attachShadow({ mode: 'open' }); shadow.innerHTML = '<style>@counter-style pairs { system: additive; additive-symbols: 1 "zzz" } .in::before { content: counter(c, pairs) } .in { counter-increment: c }</style><slot name=one></slot><p class=in id=in><b>x</b></p><slot name=two></slot>';
        \\const inner = shadow.getElementById('in'), all = () => [valueOf(one), valueOf(inner), valueOf(two), valueOf(after)].join(' '); if (all() !== '1 6 3 4') return 'slots ' + all();
        \\one.slot = 'two'; if (all() !== '3 3 2 4') return 'moved ' + all(); after.className = 'c own'; if (all() !== '3 3 2 8') return 'the page\'s own style ' + all(); one.slot = 'one'; two.slot = 'none'; if (valueOf(after) !== 6) return 'unslotted ' + valueOf(after);
        \\inner.className = ''; if (valueOf(after) !== 4) return 'less';
    );
    // What a closed details has in it counts nothing outside, and is counted for who asks what is in it.
    try check(page,
        \\document.body.innerHTML = '<p class=c><b>x</b></p><details><summary class=c><b>x</b></summary><p class=c><b>x</b></p><p class=c id=second><b>x</b></p></details><p class=c id=last><b>x</b></p>'; const details = document.querySelector('details'), last = document.getElementById('last');
        \\if (valueOf(last) !== 3) return 'closed ' + valueOf(last); if (valueOf(second) !== 2) return 'in it ' + valueOf(second); if (valueOf(last) !== 3) return 'and after ' + valueOf(last);
        \\details.open = true; if (valueOf(second) !== 4 || valueOf(last) !== 5) return 'open ' + valueOf(second) + ' ' + valueOf(last); details.open = false; if (valueOf(last) !== 3) return 'closed again ' + valueOf(last);
        \\details.style.contentVisibility = 'hidden'; if (valueOf(last) !== 2) return 'hidden ' + valueOf(last); details.style.contentVisibility = ''; if (valueOf(last) !== 3) return 'and shown';
    );
}

test "counters go by the flat tree, and what is not shown counts nothing outside of it" {
    try helpers.onFreshThread(hiddenAndShadowed);
}

fn amongTexts() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(numbers);
    // The layout is told of a child list until it says that it reads the whole of it again, and of no change after that one: here two texts go
    // before the item does.
    try check(page,
        \\document.body.innerHTML = '<ol id=list>a<!-- -->b<li><b>x</b></li><li><b>x</b></li><li id=last><b>x</b></li></ol>'; const list = document.getElementById('list'), last = document.getElementById('last');
        \\if (valueOf(last) !== 3) return 'first ' + valueOf(last); list.firstChild.remove(); list.firstChild.remove(); list.firstChild.remove(); list.firstChild.remove(); if (valueOf(last) !== 2) return 'less ' + valueOf(last);
        \\list.prepend('c'); list.prepend('d'); list.lastChild.previousSibling.remove(); if (valueOf(last) !== 1) return 'and less ' + valueOf(last);
    );
    // Texts, comments and items that come and go in any order, some of them in an element that counts nothing itself.
    try page.run(
        \\globalThis.shuffle = (seed) => {
        \\  let state = seed; const random = (n) => { state = (state + 0x6D2B79F5) | 0; let t = Math.imul(state ^ state >>> 15, 1 | state); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) % n; };
        \\  document.body.innerHTML = '<ol id=list><div>a</div><div>b</div></ol><p>c</p>'; const list = document.getElementById('list'), items = () => [...list.querySelectorAll('li')];
        \\  const makes = [() => document.createTextNode('t'), () => document.createComment('c'), () => document.createElement('i'), () => { const li = document.createElement('li'); li.innerHTML = '<b>x</b>'; return li; }];
        \\  for (let step = 0; step < 40; step++) {
        \\    const is = items().map(valueOf).join(' '), want = items().map((_, i) => i + 1).join(' '); if (is !== want) return 'seed ' + seed + ', step ' + step + ': ' + is + ' for ' + want;
        \\    for (let n = random(6); n >= 0; n--) { const parent = [list, list.querySelector('div'), list.querySelector('div:last-of-type')][random(3)], at = parent.childNodes[random(parent.childNodes.length + 1)] ?? null;
        \\      if (random(2)) parent.insertBefore(makes[random(4)](), at); else if (at && at.nodeName !== 'DIV') at.remove(); }
        \\  }
        \\  return '';
        \\};
    );
    const first = own_seeds.first(0x5f);
    for (first..first + 6) |seed| {
        const source = try std.fmt.allocPrint(testing.allocator, "const first = shuffle({d}); if (first) return first;", .{seed});
        defer testing.allocator.free(source);
        try check(page, source);
    }
}

fn skippedAndBehind() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(numbers);
    // What is skipped counts for itself while the layout asks what is in it, and what comes behind goes on where it was: whether the element has a box or
    // not, and its own ::after too, which is none of its contents. Asked before and after the numbers behind it are.
    try check(page,
        \\document.head.firstChild.append('.c { counter-increment: c } .c::before, .end::after { content: counter(c, ones) } .end::after { counter-increment: c } body { counter-reset: c } summary { list-style: none; display: block } .end { width: max-content }'); const off = [];
        \\const c = (more = '') => '<p class=c ' + more + '><b>x</b></p>', q = '<p class=q><b>x</b></p>';
        \\for (const display of ['block', 'contents']) for (const contain of ['none', 'style']) for (const first of [false, true]) {
        \\  document.body.innerHTML = c() + '<details class=end style="display: ' + display + '; contain: ' + contain + '"><summary><b>x</b></summary>' + c('id=inner') + c() + '</details>' + c('id=behind') + c('id=last');
        \\  if (first) valueOf(inner); const its = contain == 'style' && display == 'block' ? 0 : 1, is = [valueOf(behind), valueOf(last), valueOf(inner), valueOf(behind), valueOf(last)].join(' '), want = [2 + its, 3 + its, 1, 2 + its, 3 + its].join(' ');
        \\  if (is !== want) off.push(display + ', ' + contain + (first ? ', its contents first: ' : ': ') + is + ' for ' + want);
        \\}
        \\if (off.length) return off.join('\n');
    );
    // (A quotation that is open in there is open there alone.)
    try check(page,
        \\document.head.firstChild.append('.q::before { content: open-quote } body { quotes: "a" "b" "bbbb" "c" }'); const q = '<p class=q><b>x</b></p>';
        \\document.body.innerHTML = '<details style="display: contents"><summary><b>x</b></summary>' + q + '</details>' + q; const [inner, behind] = document.querySelectorAll('.q'); if (valueOf(inner) !== 1) return 'in it ' + valueOf(inner); if (valueOf(behind) !== 1) return 'behind ' + valueOf(behind);
    );
    // In an open one what counts from now on is found, one after another, and what counts no more.
    try check(page,
        \\document.body.innerHTML = '<details open><summary>x</summary><p><i>x</i></p><p><i>x</i></p><p><i>x</i></p></details>' + '<p class=c id=last><b>x</b></p>'; const all = document.querySelectorAll('details > p'), last = document.getElementById('last'); if (valueOf(last) !== 1) return 'first ' + valueOf(last);
        \\let n = 1; for (const e of all) { e.className = 'c'; if (valueOf(last) !== ++n) return 'with ' + n + ' ' + valueOf(last); } for (const e of all) { e.className = ''; if (valueOf(last) !== --n) return 'and with ' + n + ' ' + valueOf(last); }
        \\for (const e of all) { e.firstChild.className = 'c'; if (valueOf(last) !== ++n) return 'in one of ' + n + ' ' + valueOf(last); e.firstChild.className = ''; if (valueOf(last) !== --n) return 'and in none ' + valueOf(last); }
    );
}

test "what is skipped counts for itself, and what is behind it goes on where it was" {
    try helpers.onFreshThread(skippedAndBehind);
}

test "an item that comes or goes after a text did changes the numbers of the others" {
    try helpers.onFreshThread(amongTexts);
}
