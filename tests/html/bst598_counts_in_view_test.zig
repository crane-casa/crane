//! Lane bst598 (GitHub #1396, #1403): the counters, the quotation marks and the numbers of list items in what has a box only at times. The count of a page's generated texts leaves out what has
//! none, so it has to be made again
//! - when an element whose `content-visibility` says `auto` comes into view, or goes out of it. It was not, and a development build, which counts beside it (generated_text.zig `check`),
//!   ended while a page of such sections was scrolled. What a section shows is held to a copy of it that is always there: Chrome 160 and Firefox 162 give each pair the same sizes.
//! - when a select shows its options in a list, or does no more: they were counted still. Chrome 160 and Firefox 162 count them in a list box alone, Safari 27.3 never.
//!
//! The second test was right before: it holds what the first one's repair could have made wrong.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// `look(n)`: section `n` comes to the top of the window, and what is in it is as wide as in a copy that nothing is skipped of. `walk`: sections in some order, and a change of the page
/// between them.
const library =
    \\globalThis.sections = (count, inside, css) => {
    \\  document.head.innerHTML = `<style>body { margin: 0; font: 16px monospace } section { content-visibility: auto; height: ${tall()}px } section > * { width: max-content } ${css}</style>`;
    \\  document.body.innerHTML = `<section>${inside}</section>`.repeat(count); wrong.length = 0; looks = 0;
    \\};
    \\const tall = () => Math.round(innerHeight * 1.2), wrong = [], frames = async n => { while (n--) await new Promise(r => requestAnimationFrame(() => setTimeout(r))); };
    \\let looks = 0; const wide = s => [...s.children].map(e => e.offsetWidth).join(' ');
    \\const copy = s => { const c = document.createElement('section'); c.style.cssText = 'content-visibility: visible; contain: strict'; c.innerHTML = s.innerHTML; document.body.append(c); const w = wide(c); c.remove(); return w; };
    \\globalThis.look = async (n, held = true) => { const s = document.querySelectorAll('section')[n]; scrollTo(0, tall() * n); await frames(2); const w = wide(s); looks++; if (held) { const c = copy(s); if (w !== c) wrong.push(`section ${n}: ${w}, and its copy ${c}`); } };
    \\globalThis.walk = async (order, changes = []) => { for (const [i, n] of order.entries()) { await look(n); changes[i]?.(); } };
    \\globalThis.answer = () => wrong.length ? wrong.slice(0, 5).join('; ') : looks ? 'the same' : 'none was looked at';
;

fn expectRight(page: helpers.Page, comptime source: []const u8) !void {
    try page.run("globalThis.said = 'nothing'; (async () => { " ++ source ++ " })().then(() => { said = answer(); }, (e) => { said = 'threw ' + e.stack; });");
    try page.settle();
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("the same", said);
}

fn numbers() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    // The least that it takes: the second section is read, and the third, when the first is not near any more.
    try expectRight(page, "sections(3, '<h2>x</h2>', 'h2::before { content: counter(c) }'); await frames(2); await look(1, false); await look(2, false);");
    try expectRight(page, "sections(6, '<h2>x</h2>', 'h2::before { counter-increment: c 95; content: counter(c) }'); await walk([0, 1, 2, 3, 4, 5, 4, 3, 2, 1, 0, 5, 0, 3]);");
    try expectRight(page, "sections(5, '<q>two <q>three</q></q>', 'q { quotes: \"<<\" \">>\" \"<\" \">\" }'); await walk([0, 2, 4, 1, 3, 0]);");
    try expectRight(page, "sections(5, '<ol><li>one<li>two</ol>', 'ol { list-style-position: inside; padding: 0 }'); await walk([0, 1, 2, 3, 4, 0, 4]);");
}

fn changes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    try expectRight(page,
        \\sections(6, '<h2>x</h2><q>two</q><ol><li>one<li>two</ol>', 'h2::before { counter-increment: c; content: counter(c) ". " } .other h2::before { content: "Part " counter(c, upper-roman) } ol { list-style-position: inside; padding: 0 }');
        \\const all = document.querySelectorAll('section'), sheet = document.styleSheets[0], seen = v => () => { for (const s of all) s.style.contentVisibility = v; };
        \\await walk([0, 1, 5, 2, 4, 1, 3, 0, 5, 2, 3, 1, 4, 0], [
        \\  () => { document.body.className = 'other'; }, () => { all[5].querySelector('h2').textContent = 'a longer one'; }, () => { document.body.className = ''; }, () => { all[4].querySelector('ol').innerHTML = '<li>one'; },
        \\  () => { sheet.insertRule('h2::before { counter-increment: c 500 }', sheet.cssRules.length); }, seen('visible'), seen(''), () => { all[5].querySelector('ol').start = 1000; }, () => { all[2].querySelector('q').remove(); },
        \\  seen('hidden'), seen('visible'), seen('auto'), () => { all[0].querySelector('h2').after(document.createElement('q')); }]);
    );
}

fn options() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { font: 16px monospace; counter-reset: n } option { counter-increment: n } p { width: max-content } #p::before { content: "n is " counter(n) }</style>';
        \\document.body.innerHTML = '<select id=s>' + '<option>x</option>'.repeat(12) + '<optgroup label=g><option>x</option></optgroup></select><p id=p></p>';
        \\const s = document.getElementById('s'), wide = e => e.getBoundingClientRect().width, plain = n => { const e = document.createElement('p'); e.textContent = 'n is ' + n; document.body.append(e); const w = wide(e); e.remove(); return w; };
        \\const counted = () => [0, 13].filter(n => Math.abs(wide(document.getElementById('p')) - plain(n)) < 0.01).join();
        \\const steps = { 'a drop-down box': () => {}, 'multiple': () => { s.multiple = true; }, 'not multiple': () => { s.multiple = false; }, 'three rows': () => { s.size = 3; }, 'no rows': () => { s.removeAttribute('size'); }, 'four': () => { s.size = 4; }, 'one row': () => { s.size = 1; } };
        \\globalThis.said = Object.entries(steps).map(([name, step]) => { step(); return name + ' ' + counted(); }).join(', ');
    );
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("a drop-down box 0, multiple 13, not multiple 0, three rows 13, no rows 0, four 13, one row 0", said);
}

test "the texts that a page counts are counted again when a section of it with `content-visibility: auto` comes into view or goes out of it" {
    try helpers.onFreshThread(numbers);
}

test "the texts of such sections are right after changes of what is not in view" {
    try helpers.onFreshThread(changes);
}

test "the options of a select are counted while it shows them in a list" {
    try helpers.onFreshThread(options);
}
