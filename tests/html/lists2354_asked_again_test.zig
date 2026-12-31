//! A search that a page asks again with nothing changed between (GitHub #2354): its answer is remembered with the parsed selector, as long as the
//! document's version is the same, and the lists that are made of it share one array. A change of anything that the version counts, an
//! attribute, an element or a text, has the next search look again; and what an element is without a change of the tree - checked, focused,
//! the target - is never remembered.
//!
//! In a Debug build each remembered answer is compared with a search (selector_matching.zig), so every test of the engine is one of this.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// How many searches `script` makes in `page`.
fn searches(page: helpers.Page, script: []const u8) !u64 {
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    try page.run(script);
    return counts.searches;
}

const page_start =
    \\document.body.innerHTML = '<main id=main>' + '<section class="card a" data-kind="one two"><h2 title=Head>x</h2><p lang=en><b></b><i>y</i></p></section>'.repeat(60) + '</main><aside></aside>';
    \\globalThis.main = document.getElementById('main');
    \\globalThis.same = (a, b) => a.length === b.length && [...a].every((e, i) => e === b[i]);
    \\globalThis.must = (what, right) => { if (!right) throw new Error(what); };
;

/// What a page asks that is no look-up of a few elements.
const asked = [_][]const u8{
    "main.querySelectorAll('*')",
    "document.querySelectorAll('section p > i')",
    "document.querySelectorAll('[data-kind*=\"two\"]')",
    "document.querySelectorAll('[title=\"head\" i]')",
    "document.querySelectorAll('h2 ~ p')",
    "document.querySelectorAll('.card')",
    "document.querySelectorAll('section:nth-child(7n) b:empty')",
    "document.querySelectorAll('section:has(> h2) p')",
    "document.querySelectorAll('section:not(.a), i')",
    // The last section's: one find, and none.
    "document.querySelectorAll('section:last-child i')",
    "document.querySelectorAll('[data-kind$=\"three\"]')",
    "[document.querySelector('section:last-child b')]",
    "[document.querySelector('[data-kind$=\"four\"]')]",
};

fn askedAgain() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    var failed = false;
    inline for (asked) |ask| {
        const made = try searches(page, "{ const first = " ++ ask ++ "; for (let i = 0; i < 50; i++) { const next = " ++ ask ++ "; must('the same finds', same(first, next)); must('a list of its own', next !== first); } }");
        if (made != 1) {
            std.debug.print("{s}: {d} searches for 51 questions with nothing changed between\n", .{ ask, made });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "a search that is asked again with nothing changed between looks for nothing" {
    try helpers.onFreshThread(askedAgain);
}

/// A selector, what is changed after it was asked twice, and its number of finds before and after. `there` is what the page is made of first.
const Change = struct { selector: []const u8, there: []const u8, change: []const u8, before: u32, after: u32 };

const changes = [_]Change{
    .{ .selector = "[title]", .there = "", .change = "main.lastChild.title = 'x'", .before = 60, .after = 61 },
    .{ .selector = "[title=Head]", .there = "", .change = "main.querySelector('h2').title = 'y'", .before = 60, .after = 59 },
    .{ .selector = "[title^=He]", .there = "", .change = "main.querySelector('h2').removeAttribute('title')", .before = 60, .after = 59 },
    .{ .selector = ".a p", .there = "", .change = "main.firstChild.classList.remove('a')", .before = 60, .after = 59 },
    .{ .selector = ".a", .there = "", .change = "main.firstChild.className = 'b'", .before = 60, .after = 59 },
    .{ .selector = "#main i", .there = "", .change = "main.id = 'other'", .before = 60, .after = 0 },
    .{ .selector = "section i", .there = "", .change = "main.firstChild.remove()", .before = 60, .after = 59 },
    .{ .selector = "section i", .there = "", .change = "main.append(main.firstChild.cloneNode(true))", .before = 60, .after = 61 },
    .{ .selector = "section i", .there = "", .change = "main.firstChild.lastChild.innerHTML = '<i></i><i></i><i></i>'", .before = 60, .after = 62 },
    .{ .selector = "section:first-child, section:last-child", .there = "", .change = "document.querySelector('aside').append(main.firstChild)", .before = 2, .after = 3 },
    .{ .selector = "b:empty, i:empty", .there = "", .change = "main.querySelector('b').append('t')", .before = 60, .after = 59 },
    .{ .selector = "h2:empty", .there = "main.querySelectorAll('h2').forEach(e => e.firstChild.data = '')", .change = "main.querySelector('h2').firstChild.data = 'z'", .before = 60, .after = 59 },
    .{ .selector = "section:has(i[hidden]) b", .there = "", .change = "main.querySelector('i').hidden = true", .before = 0, .after = 1 },
    .{ .selector = "p:lang(de)", .there = "", .change = "main.querySelector('p').lang = 'de'", .before = 0, .after = 1 },
    .{ .selector = "p:dir(rtl)", .there = "", .change = "main.querySelector('p').dir = 'rtl'", .before = 0, .after = 1 },
    .{ .selector = "section:nth-child(even)", .there = "", .change = "main.prepend(document.createElement('hr'))", .before = 30, .after = 30 },
    // Nothing of the tree is another for these.
    .{ .selector = "input:checked", .there = "main.innerHTML = '<input type=checkbox>'.repeat(100)", .change = "main.firstChild.checked = true", .before = 0, .after = 1 },
    .{ .selector = "input:indeterminate", .there = "main.innerHTML = '<input type=checkbox>'.repeat(100)", .change = "main.firstChild.indeterminate = true", .before = 0, .after = 1 },
    .{ .selector = "option:checked", .there = "main.innerHTML = '<select><option>1<option>2</select>'.repeat(50)", .change = "main.firstChild.selectedIndex = -1", .before = 50, .after = 49 },
    .{ .selector = "input:invalid", .there = "main.innerHTML = '<input required>'.repeat(100)", .change = "main.firstChild.value = 'x'", .before = 100, .after = 99 },
    .{ .selector = "input:placeholder-shown", .there = "main.innerHTML = '<input placeholder=p>'.repeat(100)", .change = "main.firstChild.value = 'x'", .before = 100, .after = 99 },
    .{ .selector = "input:focus, p :focus-within", .there = "main.innerHTML = '<input>'.repeat(100)", .change = "main.firstChild.focus()", .before = 0, .after = 1 },
    .{ .selector = "section:target", .there = "main.firstChild.id = 'there'", .change = "location.hash = '#there'", .before = 0, .after = 1 },
    .{ .selector = "dialog:modal", .there = "main.innerHTML = '<dialog></dialog>'.repeat(80)", .change = "main.firstChild.showModal()", .before = 0, .after = 1 },
    .{ .selector = "div:popover-open", .there = "main.innerHTML = '<div popover></div>'.repeat(80)", .change = "main.firstChild.showPopover()", .before = 0, .after = 1 },
    .{ .selector = "x-state:state(on)", .there = "if (!customElements.get('x-state')) customElements.define('x-state', class extends HTMLElement { its = this.attachInternals(); }); main.innerHTML = '<x-state></x-state>'.repeat(80)", .change = "main.firstChild.its.states.add('on')", .before = 0, .after = 1 },
    .{ .selector = "button:disabled", .there = "main.innerHTML = '<fieldset><button></button></fieldset>'.repeat(80)", .change = "main.firstChild.disabled = true", .before = 0, .after = 1 },
};

fn changesAreSeen() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run(
        \\globalThis.everyWay = (selector, there, change, before, after) => {
        \\  for (const scope of [document, main]) {
        \\    document.body.innerHTML = kept; main = document.getElementById('main'); there(); location.hash = '';
        \\    const own = scope === document ? document : main;
        \\    const right = (n, when) => {
        \\      const want = [...own.getElementsByTagName('*')].filter((e) => e.matches(selector));
        \\      for (let i = 0; i < 3; i++) {
        \\        const found = own.querySelectorAll(selector);
        \\        must(`${selector} ${when}: ${found.length} of ${n}`, found.length === want.length && (own !== document || found.length === n));
        \\        must(`${selector} ${when}: other elements`, same(found, want));
        \\        must(`${selector} ${when}: another first`, own.querySelector(selector) === (want[0] ?? null));
        \\      }
        \\    };
        \\    right(before, 'before'); change(); right(after, 'after');
        \\  }
        \\};
        \\globalThis.kept = document.body.innerHTML;
    );
    inline for (changes) |row| {
        try page.run(std.fmt.comptimePrint("everyWay(`{s}`, () => {{ {s} }}, () => {{ {s} }}, {d}, {d});", .{ row.selector, row.there, row.change, row.before, row.after }));
    }
    // A definition is made once.
    try page.run("main.innerHTML = '<x-later></x-later>'.repeat(80); for (let i = 0; i < 3; i++) must('none is defined', document.querySelectorAll('x-later:defined').length === 0); customElements.define('x-later', class extends HTMLElement {}); must('all are defined', document.querySelectorAll('x-later:defined').length === 80);");
}

test "a search after a change finds what is there now, whatever it asks for" {
    try helpers.onFreshThread(changesAreSeen);
}

fn otherTrees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run(
        \\// A shadow tree has its own finds, and the document none of them.
        \\const host = document.querySelector('aside'), shadow = host.attachShadow({ mode: 'open' });
        \\shadow.innerHTML = '<p><u></u></p>'.repeat(90);
        \\for (let i = 0; i < 3; i++) { must('in the shadow', shadow.querySelectorAll('p > u').length === 90); must('outside', document.querySelectorAll('p > u').length === 0); }
        \\shadow.firstChild.remove(); must('one left the shadow', shadow.querySelectorAll('p > u').length === 89);
        \\// Below an element that is in no document, and then is; one that was, and is no more.
        \\const free = document.createElement('div'); free.innerHTML = '<s class=q></s>'.repeat(90);
        \\for (let i = 0; i < 3; i++) must('in no document', free.querySelectorAll('[class^=q]').length === 90);
        \\free.firstChild.remove(); must('one left', free.querySelectorAll('[class^=q]').length === 89);
        \\main.append(free); for (let i = 0; i < 3; i++) must('in the page', main.querySelectorAll('[class^=q]').length === 89);
        \\free.remove(); must('gone', main.querySelectorAll('[class^=q]').length === 0); must('still below it', free.querySelectorAll('[class^=q]').length === 89);
        \\// One text asked of many nodes in turn, each with its own answer.
        \\const rows = [...main.children]; rows.forEach((row, i) => { row.innerHTML = '<s class=q></s>'.repeat(i + 1); });
        \\for (let round = 0; round < 3; round++) rows.forEach((row, i) => { must('of the row', row.querySelectorAll('[class^=q]').length === i + 1); must('and again', row.querySelectorAll('[class^=q]').length === i + 1); });
        \\// Another document, whose elements come from this one.
        \\const other = document.implementation.createHTMLDocument(''); other.body.innerHTML = '<s class=q></s>'.repeat(90);
        \\for (let i = 0; i < 3; i++) must('of the other document', other.querySelectorAll('[class^=q]').length === 90);
        \\other.body.append(rows[4]); must('with those that came', other.querySelectorAll('[class^=q]').length === 95);
        \\// :scope is the node that is asked.
        \\main.innerHTML = '<div><div><div></div></div></div>'.repeat(40);
        \\for (let i = 0; i < 3; i++) { must(':scope of main', main.querySelectorAll(':scope > div').length === 40); must(':scope of a div', main.firstChild.querySelectorAll(':scope > div').length === 1); }
    );
}

test "each tree and each node has its own answer" {
    try helpers.onFreshThread(otherTrees);
}

/// The lists of one answer, after what they name has left.
fn listsStand() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run(
        \\const lists = []; for (let i = 0; i < 6; i++) lists.push(main.querySelectorAll('section > *'));
        \\const named = [...lists[0]]; must('120 finds', named.length === 120);
        \\main.firstChild.remove(); collectNow();
        \\for (const list of lists) must('a list is what was found', same(list, named) && list.item(1).localName === 'p' && list[120] === undefined);
        \\lists.length = 2; lists.push(main.querySelectorAll('section > *')); must('118 now', lists[2].length === 118);
        \\main.textContent = ''; collectNow();
        \\must('what was found stands', same(lists[0], named) && same(lists[1], named) && lists[2][0].parentNode.localName === 'section' && [...lists[2].values()].every((e) => e.isConnected === false));
        \\must('nothing is left', main.querySelectorAll('section > *').length === 0);
    );
}

test "the lists that share an answer keep what was found when it leaves the page" {
    try helpers.onFreshThread(listsStand);
}

/// An answer that nobody has a list of keeps no node: its elements end with the page's last word of them.
fn answersKeepNothing() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run(
        \\globalThis.gone = [];
        \\(() => { for (let i = 0; i < 4; i++) { main.querySelectorAll('section > *'); main.querySelector('section:last-child i'); main.querySelectorAll('section:last-child i'); } gone.push(new WeakRef(main.lastChild.lastChild.lastChild), new WeakRef(main.lastChild)); main.remove(); globalThis.main = null; })();
    );
    try page.turn();
    try page.run("TestUtils.gc(); TestUtils.gc(); must('an element that left the page is kept', gone.every((ref) => ref.deref() === undefined));");
}

test "a remembered answer keeps no element of a page that has left" {
    try helpers.onFreshThread(answersKeepNothing);
}

/// A page that changes between two searches makes each of them, once.
fn changedBetween() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    const made = try searches(page, "for (let i = 0; i < 50; i++) { main.title = i; must('60', main.querySelectorAll('section p > i').length === 60); }");
    try testing.expectEqual(@as(u64, 50), made);
}

test "a page that changes between two searches makes each of them once" {
    try helpers.onFreshThread(changedBetween);
}

/// What is remembered takes no more than the document's size allows, and nothing once the page rests.
fn withinTheBound() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    const document = page.browser.current_context.?.document_instance.?;
    try page.run("globalThis.kept = []; for (let i = 0; i < 40; i++) for (let j = 0; j < 2; j++) kept.push(document.querySelectorAll('*:not(.q' + i + ')')); must('all', kept[79].length > 300);");
    const words = dom.tree_ordered_map.answerWords(document);
    const nodes = dom.refcount.documentCounts(document).?.referencing_nodes;
    try testing.expect(words > 300 and words <= dom.query_index.Index.most_held * nodes);
    dom.query_index.releaseAll(@import("runtime").BrowserScope.ofInstance(document));
    try testing.expectEqual(@as(usize, 0), dom.tree_ordered_map.answerWords(document));
    try page.run("for (const list of kept) must('its own finds', same(list, kept[0])); must('found again', same(kept[0], document.querySelectorAll('*:not(.q0)'))); kept.length = 0; collectNow();");
}

test "what is remembered of a page is bounded by its size, and gone when the page rests" {
    try helpers.onFreshThread(withinTheBound);
}
