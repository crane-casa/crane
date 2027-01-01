//! GitHub #1929: a change that a `:has()` may read has the elements styled again that this `:has()` is for, and not those of every other one.
//!
//! A page's sheets are full of them now: the start page of a news site has 318 selectors with one of 56 arguments. A dozen begin with `:not(:has(.lead .picture))`,
//! which each element around what they are for is asked, the body and the root too; one argument in all of them is `> ol:first-child`, by which any insertion may
//! match otherwise. What is known of them was one thing for the page: any insertion then reached the anchors of every `:has()`, and in them all that any
//! rule with one is for. One element more had 8,285 elements styled again, and none but itself needed it.
//!
//! - Counted: the styles that are resolved by a change in a page of 1,200 elements.
//! - Guarded: that a change reaches each place that an argument looks from; and that on random pages, in the document and in shadow trees, with `:has()` in `:not()`, before a combinator, with `>`, `+` and `~` in its argument and for a
//!   subject that names nothing, every style after random changes is the one that a copy of the page has in another document.
const std = @import("std");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

fn stylesMade(page: helpers.Page) !u64 {
    return dom.animations.effect_stack.nextStyleSerial((page.browser.current_context.?.document_instance orelse return error.NoDocument).ctx);
}

const page_of_cards =
    \\document.head.innerHTML = `<style>
    \\  :not(:has(.lead .pic)) .info { top: 1px } :not(:has(.lead .pic)) .side .info::before { content: "x" } :not(:has(.whole)) > * { left: 1px }
    \\  .text:has(> ol:first-child) ol { top: 1px } .text:has(> p:last-child) { top: 2px } b:has(+ br) { top: 3px } .text:has(> .near) i { top: 4px }
    \\  .row:has(+ .rule) { top: 1px } .row:has(~ .end) .title { left: 2px } .card:has(.flag) .title { left: 1px } .card:not(:has(.flag)) .mark + i { left: 3px }
    \\  .form:has(:checked) .title { top: 5px } .list:has(> :empty) .title { top: 6px } .list:has(*) .mark { top: 7px }
    \\</style>`;
    \\document.body.innerHTML = '<div class="side"><p class="info">1</p></div><p class="info">2</p><main>' + '<div class="row"><div class="card"><b class="title">one</b> <i class="mark">two</i> <i>three</i></div></div>'.repeat(240) +
    \\  '</main><div class="text"><p>x</p><section><p>y</p></section></div><div class="form"><b class="title">t</b><input type="checkbox"></div><div class="list"><b class="title">t</b><p>z</p></div>';
    \\globalThis.q = (s) => document.querySelector(s); globalThis.card = q('main').children[100].firstChild; globalThis.put = (into, html, before = null) => { const t = document.createElement('template'); t.innerHTML = html; into.insertBefore(t.content, before); };
    \\globalThis.readAll = () => { for (const e of document.querySelectorAll('*')) getComputedStyle(e).top; document.body.offsetHeight; }; readAll();
;

const counted = [_]struct { what: []const u8, most: u64, script: []const u8 }{
    .{ .what = "an element that no argument names", .most = 6, .script = "put(card, '<u>x</u>')" },
    .{ .what = "it goes", .most = 6, .script = "q('u').remove()" },
    .{ .what = "a class that one argument names", .most = 12, .script = "card.lastChild.classList.add('flag')" },
    .{ .what = "it goes", .most = 12, .script = "card.lastChild.classList.remove('flag')" },
    // (The two of `.info` and a pseudo-element; and the elements around the change are asked.)
    .{ .what = "what every element around the other rules' subjects is asked for", .most = 24, .script = "put(card, '<p class=\"lead\"><i class=\"pic\">x</i></p>')" },
    .{ .what = "an element beside a row that its argument looks for", .most = 12, .script = "put(q('main'), '<p class=\"rule\"></p>', q('main').children[50])" },
    .{ .what = "a name that only the children of an element are asked for, further in it", .most = 6, .script = "q('section p').className = 'near'" },
    .{ .what = "the same, a child", .most = 8, .script = "q('.text p').className = 'near'" },
    .{ .what = "an element at the beginning of one whose argument asks for its first child", .most = 10, .script = "put(q('.text'), '<ol><li>x</li></ol>', q('.text').firstChild)" },
    .{ .what = "a state that an argument asks for", .most = 10, .script = "q('input').checked = true" },
    .{ .what = "a text that goes, by which an argument matches", .most = 10, .script = "q('.list p').firstChild.data = ''" },
};

fn countStyles() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_of_cards);
    var failed = false;
    for (counted) |step| {
        errdefer std.debug.print("{s}\n", .{step.what});
        const before = try stylesMade(page);
        const script = try std.fmt.allocPrint(a, "{{ {s}; readAll(); }}", .{step.script});
        defer a.free(script);
        try page.run(script);
        const styles = try stylesMade(page) - before;
        if (styles > step.most) std.debug.print("{s}: {d} styles of 1,200 elements, at most {d} are other ones\n", .{ step.what, styles, step.most });
        failed = failed or styles > step.most;
    }
    try std.testing.expect(!failed);
    // What it does have to reach: every child of every element around a change that `:not(:has(.whole))` reads.
    const before = try stylesMade(page);
    try page.run("card.className += ' whole'; readAll(); if (getComputedStyle(q('main')).left !== 'auto' || getComputedStyle(card.firstChild).left !== '1px') throw new Error('what is in an element with a .whole');");
    try std.testing.expect(try stylesMade(page) - before >= 240);
}

test "a change that one :has() reads has no element styled again that another one is for" {
    try helpers.onFreshThread(countStyles);
}

/// Two frames: `own` has a page, and `holds()` has a copy of its whole document put into the other one and compares every style. The copy's elements are new
/// ones, so none of its styles was there before a change.
const two_frames =
    \\const frame = () => { const f = document.createElement('iframe'); f.style.width = '600px'; document.body.append(f); return f.contentWindow; };
    \\const own = frame(), other = frame(), doc = own.document;
    \\const all = (of) => { const found = []; const walk = (e) => { if (e.localName !== 'style') found.push(e); if (e.shadowRoot) for (const c of e.shadowRoot.children) walk(c); for (const c of e.children) walk(c); }; walk(of.documentElement); return found; };
    \\const read = (view) => all(view.document).map((e) => { const s = view.getComputedStyle(e); return [e.localName, s.color, s.marginLeft, s.getPropertyValue('--v'), view.getComputedStyle(e, '::before').content, view.getComputedStyle(e, '::after').content].join(); });
    \\globalThis.holds = () => { const kept = read(own), copy = doc.documentElement.cloneNode(true), to = other.document; to.replaceChild(copy, to.documentElement); const anew = read(other);
    \\  if (kept.length !== anew.length) return `${kept.length} elements, and ${anew.length} in the copy`; const at = kept.findIndex((k, i) => k !== anew[i]); return at < 0 ? 'ok' : `${at}: ${kept[at]} FOR ${anew[at]} IN ${doc.body.outerHTML.slice(0, 1500)}`; };
    \\
;

/// `of`: the element that has another style by the change. Where the argument looks for what: for a child alone, for one beside it, for a place among them.
const places = [_]struct { rule: []const u8, page: []const u8, change: []const u8, of: []const u8 }{
    .{ .rule = "p:has(~ :nth-child(3))", .page = "<p id=x></p><b></b>", .change = "body.prepend(doc.createElement('i'))", .of = "x" },
    .{ .rule = "p:has(~ :nth-child(3))", .page = "<i></i><p id=x></p><b></b>", .change = "body.firstChild.remove()", .of = "x" },
    .{ .rule = "p:has(+ :last-child)", .page = "<p id=x></p><b></b>", .change = "body.append(doc.createElement('i'))", .of = "x" },
    .{ .rule = "p:has(+ b:first-of-type) + b", .page = "<i></i><p></p><b id=x></b>", .change = "body.prepend(doc.createElement('b'))", .of = "x" },
    .{ .rule = "p:has(~ :nth-child(2 of .a))", .page = "<i></i><p id=x></p><b class=a></b>", .change = "body.firstChild.className = 'a'", .of = "x" },
    .{ .rule = "p:has(+ .a)", .page = "<p id=x></p><b class=a></b>", .change = "body.insertBefore(doc.createElement('i'), body.lastChild)", .of = "x" },
    .{ .rule = "p:has(+ .a + .b)", .page = "<p id=x></p><b class=a></b><b class=b></b>", .change = "body.insertBefore(doc.createElement('i'), body.lastChild)", .of = "x" },
    .{ .rule = "p:has(+ .a + .b)", .page = "<p id=x></p><b class=a></b><b></b>", .change = "body.lastChild.className = 'b'", .of = "x" },
    .{ .rule = "p:has(+ div .a) b", .page = "<p><b id=x></b></p><div><i><u></u></i></div>", .change = "doc.querySelector('u').className = 'a'", .of = "x" },
    .{ .rule = "p:has(~ div > .a) b", .page = "<p><b id=x></b></p><i></i><div><u></u></div>", .change = "doc.querySelector('u').className = 'a'", .of = "x" },
    .{ .rule = "p:has(~ .a) b", .page = "<p><b id=x></b></p><p><b></b></p><p><b></b></p><u></u>", .change = "doc.querySelector('u').className = 'a'", .of = "x" },
    .{ .rule = "p:has(+ div:empty)", .page = "<p id=x></p><div></div>", .change = "body.lastChild.append('x')", .of = "x" },
    .{ .rule = "p:has(+ div:empty)", .page = "<p id=x></p><div><u></u></div>", .change = "doc.querySelector('u').remove()", .of = "x" },
    .{ .rule = "div:has(> p:empty) b", .page = "<div><p><u></u></p><i><b id=x></b></i></div>", .change = "doc.querySelector('u').remove()", .of = "x" },
    .{ .rule = "div:has(> .a .b) b", .page = "<div><p class=a><u><i></i></u></p><b id=x></b></div>", .change = "doc.querySelector('i').className = 'b'", .of = "x" },
    .{ .rule = "div:has(> .a ~ .b)", .page = "<div id=x><p class=a></p><u></u><i></i></div>", .change = "doc.querySelector('i').className = 'b'", .of = "x" },
    .{ .rule = "b:nth-child(1 of :has(.a))", .page = "<b><i></i></b><b id=x><i class=a></i></b>", .change = "doc.querySelector('i').className = 'a'", .of = "x" },
    .{ .rule = ".b:not(:nth-child(1 of :has(.a)))", .page = "<u><i></i></u><b id=x class=b><i class=a></i></b>", .change = "doc.querySelector('i').className = 'a'", .of = "x" },
    // What changes is itself beside the one whose index moves by it.
    .{ .rule = "i:nth-last-child(odd of :not(:has(.a))) + b u", .page = "<i></i><b><u id=x></u><s></s></b>", .change = "doc.querySelector('s').className = 'a'", .of = "x" },
    .{ .rule = "i:nth-last-child(odd of :not(.a)) + b u", .page = "<i></i><b><u id=x></u></b>", .change = "doc.querySelector('b').className = 'a'", .of = "x" },
    .{ .rule = "i:nth-last-child(odd of :not(.a)) ~ b > u", .page = "<i></i><p></p><b class=a><u id=x></u></b>", .change = "doc.querySelector('b').className = ''", .of = "x" },
    .{ .rule = ":not(:has(.a)) > *", .page = "<div><i></i><b id=x></b></div>", .change = "doc.querySelector('i').className = 'a'", .of = "x" },
    .{ .rule = "div:has(:is(section .a))", .page = "<div id=x><i class=a></i></div>", .change = "const s = doc.createElement('section'); body.append(s); s.append(body.firstChild)", .of = "x" },
    .{ .rule = ".s div:has(:is(.t .a)) + p", .page = "<section class=s><div><i class=a></i></div><p id=x></p></section>", .change = "body.firstChild.className = 's t'", .of = "x" },
    .{ .rule = "p:has(> :checked) b", .page = "<p><input type=checkbox><u><b id=x></b></u></p>", .change = "doc.querySelector('input').checked = true; doc.querySelector('input').setAttribute('checked', '')", .of = "x" },
    // In a boundary of a scope: the root, what is in it, and what is in it no more. (The sheet's end closes the scope.)
    .{ .rule = "@scope (div:has(.a)) { b", .page = "<div><p><i></i></p><u><b id=x></b></u></div>", .change = "doc.querySelector('i').className = 'a'", .of = "x" },
    .{ .rule = "@scope (div:has(.a)) { :scope", .page = "<div id=x><p><i></i></p></div>", .change = "doc.querySelector('i').className = 'a'", .of = "x" },
    .{ .rule = "@scope (div:has(> u)) { b", .page = "<div><p><b id=x></b></p></div>", .change = "body.firstChild.prepend(doc.createElement('u'))", .of = "x" },
    .{ .rule = "@scope (div:not(:has(u))) { b", .page = "<div><p><b id=x></b></p><u></u></div>", .change = "doc.querySelector('u').remove()", .of = "x" },
    .{ .rule = "@scope (body) to (p:has(.a)) { b", .page = "<p><i></i><u><b id=x></b></u></p>", .change = "doc.querySelector('i').className = 'a'", .of = "x" },
    .{ .rule = "@scope (body) to (:scope > p:has(u)) { b", .page = "<p><i><b id=x></b></i></p>", .change = "body.firstChild.append(doc.createElement('u'))", .of = "x" },
    .{ .rule = "@scope (p:has(.a) + div) { b", .page = "<p><i></i></p><div><u><b id=x></b></u></div>", .change = "doc.querySelector('i').className = 'a'", .of = "x" },
    .{ .rule = "@scope (div:has(+ .a)) { b", .page = "<div><u><b id=x></b></u></div><p></p>", .change = "doc.querySelector('p').className = 'a'", .of = "x" },
    .{ .rule = "@scope (section) { @scope (div:has(.a)) { b", .page = "<section><div><i></i><u><b id=x></b></u></div></section>", .change = "doc.querySelector('i').className = 'a'", .of = "x" },
    .{ .rule = "@scope (div) to (:scope:has(u)) { b", .page = "<div><p><b id=x></b></p></div>", .change = "body.firstChild.append(doc.createElement('u'))", .of = "x" },
    .{ .rule = "p:has(> :lang(de)) b", .page = "<section><p><i></i><b id=x></b></p></section>", .change = "body.firstChild.lang = 'de'", .of = "x" },
};

fn whereItLooks() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("{" ++ two_frames ++ "globalThis.doc = doc; globalThis.own = own; globalThis.body = null; }");
    for (places) |of| {
        errdefer std.debug.print("{s}: {s}, {s}\n", .{ of.rule, of.page, of.change });
        const script = try std.fmt.allocPrint(a,
            \\{{ const e = doc.createElement('html'); e.innerHTML = `<head><style>{s} {{ color: rgb(1, 2, 3) }}</style></head><body>{s}</body>`; doc.replaceChild(e, doc.documentElement); body = doc.body;
            \\  const x = doc.getElementById('{s}'), was = own.getComputedStyle(x).color; if (holds() !== 'ok') throw new Error('before'); {{ {s}; }} if (own.getComputedStyle(x).color === was) throw new Error('it has the color that it had, ' + was); }}
        , .{ of.rule, of.page, of.of, of.change });
        defer a.free(script);
        try page.run(script);
        const said = try page.evaluate("holds()");
        defer a.free(said);
        try std.testing.expectEqualStrings("ok", said);
    }
}

test "a change reaches the elements whose :has() looks where it is" {
    try helpers.onFreshThread(whereItLooks);
}

/// A state that no attribute says, or that a text does: `x` is what the rule is for while `on` has been, and is not before that and after `off`.
const states = [_]struct { rule: []const u8, page: []const u8, on: []const u8, off: []const u8 }{
    .{ .rule = ":has(:checked) b", .page = "<p><input type=checkbox><b id=x></b></p>", .on = "q('input').checked = true", .off = "q('input').checked = false" },
    .{ .rule = ":has(:indeterminate) b", .page = "<p><input type=checkbox><b id=x></b></p>", .on = "q('input').indeterminate = true", .off = "q('input').indeterminate = false" },
    .{ .rule = ":has(:placeholder-shown) b", .page = "<p><input placeholder=a value=b><b id=x></b></p>", .on = "q('input').value = ''", .off = "q('input').value = 'c'" },
    .{ .rule = ":has(> :invalid) b", .page = "<p><input required value=a><b id=x></b></p>", .on = "q('input').value = ''", .off = "q('input').value = 'c'" },
    .{ .rule = "div:has(form:invalid) b", .page = "<div><form><input required value=a></form><b id=x></b></div>", .on = "q('input').value = ''", .off = "q('input').value = 'c'" },
    .{ .rule = "div:has(> :disabled) b", .page = "<div><fieldset><input></fieldset><b id=x></b></div>", .on = "q('fieldset').disabled = true", .off = "q('fieldset').disabled = false" },
    .{ .rule = ":has(:popover-open) b", .page = "<p><i popover>x</i><b id=x></b></p>", .on = "q('i').showPopover()", .off = "q('i').hidePopover()" },
    .{ .rule = ":has(:modal) b", .page = "<div><dialog>x</dialog><b id=x></b></div>", .on = "q('dialog').showModal()", .off = "q('dialog').close()" },
    .{ .rule = ":has(:open) b", .page = "<div><details>x</details><b id=x></b></div>", .on = "q('details').open = true", .off = "q('details').open = false" },
    .{ .rule = ":has(:focus-visible) b", .page = "<p><input><b id=x></b></p>", .on = "q('input').focus()", .off = "q('input').blur()" },
    .{ .rule = ":has(> :focus-within) b", .page = "<div><p><input></p><b id=x></b></div>", .on = "q('input').focus()", .off = "q('input').blur()" },
    .{ .rule = "div:has(:empty) b", .page = "<div><i>x</i><b id=x>y</b></div>", .on = "q('i').firstChild.remove()", .off = "q('i').append('z')" },
    .{ .rule = "div:has(> i:empty) b", .page = "<div><i>x</i><b id=x>y</b></div>", .on = "q('i').firstChild.data = ''", .off = "q('i').firstChild.data = 'z'" },
    .{ .rule = ":has(:dir(rtl)) b", .page = "<div><i>x</i><b id=x>y</b></div>", .on = "q('i').dir = 'rtl'", .off = "q('i').dir = 'ltr'" },
    // By a text in an element with dir=auto: its own direction, and that of an element in it.
    .{ .rule = "div:has(> i:dir(rtl)) b", .page = "<div><i dir=auto>x</i><b id=x>y</b></div>", .on = "q('i').firstChild.data = '\\u05d0'", .off = "q('i').textContent = 'z'" },
    .{ .rule = "div:has(> p > i:dir(rtl)) b", .page = "<div><p dir=auto><i>x</i></p><b id=x dir=ltr>y</b></div>", .on = "q('i').textContent = '\\u05d0'", .off = "q('i').firstChild.data = 'z'" },
    .{ .rule = "p:has(> i:dir(rtl)) b", .page = "<p dir=auto><i>x</i><b id=x dir=ltr></b></p>", .on = "q('i').textContent = '\\u05d0'", .off = "q('i').firstChild.data = 'z'" },
    .{ .rule = "i:dir(rtl) + b", .page = "<div><i dir=auto>x</i><b id=x>y</b></div>", .on = "q('i').firstChild.data = '\\u05d0'", .off = "q('i').textContent = 'z'" },
    .{ .rule = ":has(:state(a)) b", .page = "<p><x-s></x-s><b id=x></b></p>", .on = "q('x-s').i.states.add('a')", .off = "q('x-s').i.states.delete('a')" },
    .{ .rule = ":has(:lang(de)) b", .page = "<div><section><i></i></section><b id=x></b></div>", .on = "q('section').lang = 'de'", .off = "q('section').lang = 'en'" },
    .{ .rule = ":has(:in-range) b", .page = "<p><input type=number max=3 value=5><b id=x></b></p>", .on = "q('input').value = 2", .off = "q('input').value = 9" },
    .{ .rule = ":has(:link) b", .page = "<p><a>x</a><b id=x></b></p>", .on = "q('a').href = 'x:y'", .off = "q('a').removeAttribute('href')" },
};

fn whatStatesReach() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\customElements.define('x-s', class extends HTMLElement { constructor() { super(); this.i = this.attachInternals(); } }); globalThis.q = (s) => document.querySelector(s);
        \\globalThis.is = (want, when) => { document.body.offsetHeight; const got = getComputedStyle(q('#x')).color === 'rgb(1, 2, 3)'; if (got !== want || got !== q('#x').matches(rule)) throw new Error(`${when}: the rule is for it: ${want}, its style: ${got}`); };
    );
    var wrong: usize = 0;
    for (states) |of| {
        const script = try std.fmt.allocPrint(a, "rule = `{s}`; document.head.innerHTML = `<style>${{rule}} {{ color: rgb(1, 2, 3) }}</style>`; document.body.innerHTML = `{s}`; is(false, 'at first'); {s}; is(true, 'with it'); {s}; is(false, 'without it');", .{ of.rule, of.page, of.on, of.off });
        defer a.free(script);
        page.run(script) catch {
            wrong += 1;
        };
    }
    try std.testing.expectEqual(@as(usize, 0), wrong);
}

test "a state that a :has() asks for reaches an element without a name that is asked, whoever says it" {
    try helpers.onFreshThread(whatStatesReach);
}

/// More arguments than are known apart: 200, of which each has its element, and what is in it.
fn manyArguments() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\{ let css = '', html = ''; for (let i = 0; i < 200; i++) { css += `.c${i}:has(> .d${i}) b { top: ${i + 1}px } `; html += `<p class=c${i}><i></i><b></b></p>`; } document.head.innerHTML = `<style>${css}</style>`; document.body.innerHTML = html; }
        \\globalThis.tops = () => [...document.querySelectorAll('b')].map((b) => getComputedStyle(b).top); tops();
        \\for (let i = 0; i < 200; i++) { document.querySelectorAll('i')[i].className = 'd' + i; const at = tops()[i]; if (at !== i + 1 + 'px') throw new Error(`the ${i}th: ${at}`); }
        \\document.querySelectorAll('i').forEach((i) => i.remove()); if (tops().some((t) => t !== 'auto')) throw new Error('without them: ' + tops());
    );
}

test "a page with more :has() arguments than are known apart has each of them reach its elements" {
    try helpers.onFreshThread(manyArguments);
}

/// In the first of the frames `step()` changes the elements, their names, texts and sheets, and reads a style or a size now and then. The sheets' arguments are
/// few, so that one stands in several rules, at several places. Most pages have a rule or two, for
/// elements with a name: where many are, one of them restyles what another one forgets, and no page says so.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\
++ two_frames ++
    \\const tags = ['div', 'p', 'b', 'i'], classes = ['a', 'b', 'c', 'd'], sheets = [];
    \\const few = next(4), named = () => one(['.a', '.b', '.c', '.d', '[data-q]', 'p', 'b', 'i', 'div', 'p.c', ':is(.a, .d)']), simple = () => few && next(5) ? named() : one(['.a', '.b', '.c', '.d', '[data-q]', 'p', 'b', 'i', '*', ':first-child', ':last-child', ':empty', ':not(.a)', ':nth-child(2)', '.a.b', 'p.c', ':is(.a, .d)', ':only-child', 'b:not(:empty)', 'div', ':checked', ':first-of-type', '[data-q="2"]']);
    \\const relative = () => one(['', '', '> ', '> ', '+ ', '~ ', '~ ']) + simple() + (next(3) ? '' : one([' ', ' > ', ' + ', ' ~ ']) + simple());
    \\const args = Array.from({ length: few ? 2 : 5 }, () => relative() + (next(4) ? '' : ', ' + relative()));
    \\const has = () => { const h = `:has(${one(args)})`; return one([h, h, h, `:not(${h})`, `:not(${h})`, `:is(${h}, .d)`, `:where(:not(${h}))`, `:nth-child(1 of ${h})`, `:nth-last-child(odd of :not(${h}))`, h + `:not(:has(${one(args)}))`]); };
    \\const nth = () => one(['', named()]) + `:nth-${one(['', 'last-'])}child(${one(['1', '2', 'odd', 'even'])} of ${one([named(), `:not(${named()})`, has(), `:not(${has()})`])})`;
    \\const compound = () => next(3) ? simple() : (next(2) ? simple() : '') + has();
    \\const selector = (shadow) => { let s; if (!shadow && !next(4)) return nth() + one([' ', ' > ', ' + ', ' ~ ']) + named() + one(['', ' ', ' > ']).replace(/.+/, (c) => c + named()); if (!shadow && next(2)) return simple() + has() + one([' ', ' ', ' > ', ' + ', ' ~ ']) + simple(); do { s = compound(); for (let k = next(3); k > 0; k--) s += one([' ', ' ', ' > ', ' + ', ' ~ ']) + compound(); } while (!s.includes(':has')); if (shadow) { const at = next(6); if (at === 0) return `:host(${has()})`; if (at === 1) return `:host(${has()}) ${simple()}`; if (at === 2) return `::slotted(${has()})`; if (at === 3) return `:host:has(${one(args)}) ${simple()}`; if (at === 4) return `:host:has(${one(args)})`; } return s + one(['', '', '', '', '::before', '::after']); };
    \\// Some pages have rules in scopes that begin and end by a :has(). (Any other name in a boundary is the whole document's.)
    \\const scoped = !next(3), bound = () => { const h = `:has(${one(args)})`; return one(['', '', 'p', 'b', 'div']) + one([h, h, `:not(${h})`]) + one(['', '', '', ' > *', ' + *', ' ~ *', ' b']); };
    \\const inScope = () => `@scope (${bound()})${next(2) ? '' : ` to (${bound()})`} { ${one([':scope', simple(), simple(), '> ' + simple(), simple() + '::before'])} { ${one(['color: rgb(1, 1, 1)', 'margin-left: 11px', "content: 's'"])} } }`;
    \\const value = () => next(9), rule = (shadow) => { if (scoped && !shadow && next(2)) return inScope(); const s = selector(shadow); return s + (s.endsWith('::before') || s.endsWith('::after') ? ` { content: '${value()}' }` : one([` { color: rgb(${value()}, 0, 0) }`, ` { margin-left: ${value()}px }`, ` { --v: ${value()} }`, ` { margin-left: ${value()}px }`])); };
    \\const text = (shadow) => Array.from({ length: few ? 1 : 1 + next(3) }, () => rule(shadow)).join(' ');
    \\const name = (e) => { e.className = next(4) ? one(classes) + (next(3) ? '' : ' ' + one(classes)) : ''; };
    \\const tree = (d) => { if (!next(12)) { const i = doc.createElement('input'); i.type = 'checkbox'; if (next(2)) i.setAttribute('checked', ''); return i; } const e = doc.createElement(one(tags)); if (next(2)) name(e); if (!next(5)) e.dataset.q = 1 + next(2); if (!next(3)) e.append('x'); for (let k = d ? next(6) : 0; k > 0; k--) e.append(tree(d - 1)); return e; };
    \\const put = (into, shadow) => { const s = doc.createElement('style'); s.textContent = text(shadow); into.append(s); sheets.push(s); };
    \\doc.head.append(doc.createElement('style')); doc.head.firstChild.textContent = 'div { display: block }' + (next(2) ? ' p { transition: opacity 1s }' : ''); for (let k = 0; k < (few ? 1 + next(2) : 3); k++) put(doc.head, false);
    \\for (let k = 0; k < 6; k++) doc.body.append(tree(2));
    \\for (const e of [...doc.body.children].slice(0, 3)) if (e.localName === 'div' || e.localName === 'p') { const r = e.attachShadow({ mode: 'open', clonable: true }); r.append(tree(2), doc.createElement('slot'), tree(2)); put(r, true); }
    \\const some = () => { const list = all(doc).filter((e) => e.localName !== 'html' && e.localName !== 'head' && e.localName !== 'input' && e.localName !== 'slot'); return one(list); };
    \\const change = [ (e) => name(e), (e) => name(e), (e) => name(e), (e) => e.classList.toggle(one(classes)), (e) => { if (e.dataset.q) delete e.dataset.q; else e.dataset.q = 1 + next(2); }, (e) => e.append(tree(1)), (e) => e.insertBefore(tree(2), e.firstChild), (e) => e.insertBefore(tree(0), one([null, ...e.childNodes])),
    \\  (e) => { if (e !== doc.body && !e.shadowRoot) e.remove(); }, (e) => { if (e !== doc.body && !e.shadowRoot) e.remove(); }, (e) => { const into = some(); if (e !== doc.body && !e.contains(into) && !e.shadowRoot) into.append(e); }, (e) => { if (e !== doc.body) e.textContent = one(['', '', 'y']); }, (e) => { const t = [...e.childNodes].find((n) => n.nodeType === 3); if (t) t.data = one(['', 'z']); else e.prepend('w'); },
    \\  () => { const list = all(doc).filter((e) => e.localName === 'input'); if (list.length) { const i = one(list); i.checked = !i.checked; i.toggleAttribute('checked', i.checked); } }, () => { if (!next(3)) { const s = one(sheets); if (s.isConnected) s.textContent = text(s.getRootNode() !== doc); } }, () => { if (!few && !next(4)) put(doc.head, false); } ];
    \\globalThis.last = []; globalThis.step = () => { last = []; for (let k = 1 + next(3); k > 0; k--) { const at = next(change.length); last.push(at); change[at](some()); switch (next(6)) { case 0: own.getComputedStyle(some()).color; break; case 1: doc.body.offsetHeight; break; case 2: own.getComputedStyle(some(), '::before').content; break; } } };
    \\globalThis.sheetsNow = () => sheets.filter((x) => x.isConnected).map((x) => (x.getRootNode() === doc ? '' : 'in a tree ') + x.textContent).join(' | '); globalThis.size = () => { if (next(2)) doc.body.offsetHeight; }; read(own); }
;

fn asInACopy() !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x1929);
    for (0..8) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}\n", .{seed});
        const page = try helpers.Page.open();
        defer page.close();
        var number: [16]u8 = undefined;
        const script = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(script);
        try page.run(script);
        for (0..20) |round| {
            errdefer std.debug.print("round {d}\n", .{round});
            try page.run("step(); size();");
            const said = try page.evaluate("(() => { const said = holds(); return said === 'ok' ? said : `${said} after ${last} with ${sheetsNow()}`; })()");
            defer a.free(said);
            try std.testing.expectEqualStrings("ok", said);
        }
    }
}

test "on random pages with :has() of each shape every style after a change is the one that a copy of the page has" {
    try helpers.onFreshThread(asInACopy);
}
