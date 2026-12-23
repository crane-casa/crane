//! parse2 (GitHub #651): a start tag whose attributes a document's parsers met before, word for word, gives its element
//! their list by the text it was written in (dom.element_data.SourceMemo): no name and no value is looked up, and no set
//! searched for. A list's rows repeat their attributes, and so does a list that is set again.
//!
//! - The second time a set is met its text is kept, the third time the list is taken by it. Red before: never.
//! - The element is what it was: its attributes in order, their steps - an event handler, an inline style, a hyperlink's
//!   URL, an ID, a nonce - and a change of one element's list is no other's.
//! - A set met once is not kept, and one with a name that always has a step is not either.
//!
//! A Debug build compares each list so taken with the attributes the scan found (Births.checkTaken), so the random markup
//! below asks it of each. The page is a real Browser's (native_read_page), on std.testing.allocator.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const native_read_page = @import("native_read_page.zig");

const Page = native_read_page.Page;

/// Red before: a list is looked up for every element.
const by_text = @hasDecl(dom.element_data, "SourceMemo");

fn takenByText(page: Page) !usize {
    if (!by_text) return 0;
    const state = dom.document_state.Registry.get(page.document) orelse return error.NoDocument;
    const shared = state.interaction_state orelse return 0;
    const cache = shared.attribute_blocks orelse return 0;
    return cache.blocks.texts_taken;
}

fn run(page: Page, source: []const u8) !void {
    const held = try page.browser.evaluateScript(source);
    held.release();
}

fn expectText(page: Page, expected: []const u8, source: []const u8) !void {
    const found = try page.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(found);
    try testing.expectEqualStrings(expected, found);
}

fn setAgain(page: Page) !void {
    try run(page,
        \\globalThis.box = document.body.appendChild(document.createElement('div'));
        \\globalThis.list = Array.from({ length: 30 }, (_, i) => '<li class="row r' + i % 5 + '" data-id="' + i + '"><a href="/item/' + i + '">Item ' + i + '</a> <span class="price">' + i + '</span></li>').join('');
    );
    const at_first = try takenByText(page);
    try run(page, "box.innerHTML = list");
    const once = try takenByText(page);
    // Of the thirty spans the first makes the list, the second finds it, and the rest take it by its text. Each row's own
    // two lists are met for the first time.
    try testing.expectEqual(@as(usize, 28), once - at_first);
    try run(page, "box.innerHTML = list");
    try run(page, "box.innerHTML = list");
    const twice = try takenByText(page);
    try run(page, "box.innerHTML = list");
    // Now all ninety have been met: but for a few whose texts share a place.
    try testing.expect(try takenByText(page) - twice >= 70);
    try expectText(page, "true,30,r4,29,/item/29,price", "[box.innerHTML === list, box.children.length, box.lastChild.classList[1], box.lastChild.dataset.id, box.lastChild.firstChild.getAttribute('href'), box.lastChild.lastChild.className].join()");
}

test "a list set again takes its rows' attributes by the text they were written in" {
    try native_read_page.onPage(setAgain);
}

fn itsSteps(page: Page) !void {
    try run(page,
        \\globalThis.box = document.body.appendChild(document.createElement('div'));
        \\globalThis.n = 0;
        \\globalThis.markup = '<a class="l" href="/x">a</a><b class="l" onclick="n++">b</b><p style="color: red">c</p><i id="named">d</i><q nonce="s3">e</q><u class="l"></u><em class="l">f</em><hr class="l">';
        \\for (let i = 0; i < 5; i++) box.innerHTML = markup;
    );
    try testing.expect(!by_text or try takenByText(page) > 0);
    try expectText(page, "true", "String(box.innerHTML === markup)");
    try expectText(page, "/x,1,red,true,s3,HR", "(box.children[1].click(), [new URL(box.firstChild.href, 'http://a.test/').pathname, n, box.children[2].style.color, document.getElementById('named') === box.children[3], box.children[4].nonce, box.lastChild.nodeName].join())");
    // What script does to one element's list is that element's.
    try run(page, "globalThis.first = box.firstChild; first.className = 'mine'; first.removeAttribute('href'); first.setAttribute('title', 't'); box.insertAdjacentHTML('beforeend', markup);");
    try expectText(page, "<a class=\"mine\" title=\"t\">a</a>,<a class=\"l\" href=\"/x\">a</a>", "[first.outerHTML, box.children[8].outerHTML].join()");
}

test "an element that took its list by its text has its attributes' steps, and its list to itself" {
    try native_read_page.onPage(itsSteps);
}

/// Markup of a few elements with attributes from a small pool, each set several times, beside what a document of its own
/// makes of it.
const random_markup =
    \\globalThis.box = document.body.appendChild(document.createElement('div'));
    \\globalThis.names = ['class', 'id', 'CLASS', 'data-x', 'href', 'title', 'nonce', 'style', 'onclick', 'headingoffset', 'dir', 'name', 'for', 'aria-label', 'x:y', 'hidden', 'data-a-name-that-is-long'];
    \\globalThis.values = ['', '="x"', "='y z'", '=plain', ' = "a &amp; b"', '="&lt;&quot;"', '="line\nbreak"', '="a value that is so long that nobody keeps the text it was written in, whatever comes"', '="é"'];
    \\globalThis.tags = ['p', 'a', 'span', 'div', 'P', 'li', 'b', 'h1'];
    \\globalThis.state = SEED;
    \\globalThis.below = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\globalThis.pick = (list) => list[below(list.length)];
    \\globalThis.tagOf = () => { let s = pick(tags); for (let k = below(4); k > 0; k--) s += pick([' ', '  ', '\n']) + pick(names) + pick(values); return s + pick(['', ' ']); };
    \\globalThis.pool = Array.from({ length: 24 }, tagOf);
    \\globalThis.shown = (root) => [...root.querySelectorAll('*')].map((e) => e.nodeName + [...e.attributes].map((a) => '|' + a.name + '=' + a.value + '/' + a.namespaceURI + '/' + a.prefix).join('')).join('\n');
    \\globalThis.rounds = () => {
    \\  for (let i = 0; i < 40; i++) {
    \\    let m = '';
    \\    for (let k = 1 + below(6); k > 0; k--) { const tag = pick(pool); m += '<' + tag + '>t</' + tag.split(/\s/)[0] + '>'; }
    \\    if (below(4) === 0) pool[below(pool.length)] = tagOf();
    \\    const expected = shown(new DOMParser().parseFromString('<body>' + m, 'text/html').body);
    \\    for (let again = 0; again < 3; again++) {
    \\      box.innerHTML = m;
    \\      if (shown(box) !== expected) return m + '\n' + shown(box) + '\n' + expected;
    \\      if (below(3) === 0 && box.firstElementChild) box.firstElementChild.setAttribute(pick(['class', 'title']), 'changed');
    \\    }
    \\  }
    \\  return 'same';
    \\};
;

fn randomMarkup(page: Page) !void {
    var seed: [16]u8 = undefined;
    const source = try std.mem.replaceOwned(u8, testing.allocator, random_markup, "SEED", try std.fmt.bufPrint(&seed, "{d}", .{testing.random_seed}));
    defer testing.allocator.free(source);
    try run(page, source);
    for (0..8) |_| try expectText(page, "same", "rounds()");
    try testing.expect(!by_text or try takenByText(page) > 200);
}

test "random start tags met again and again have the attributes a document of their own gives them" {
    try native_read_page.onPage(randomMarkup);
}
