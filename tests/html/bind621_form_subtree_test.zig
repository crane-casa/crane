//! Lane bind621 (GitHub #798): each form of a page is searched for its controls, not the page for each form.
//!
//! What a form holds is below it, but for a control that names it (`form=`) and one the parser gave it. Every form's first read - any
//! member's, for V8 asks the form for a control of that name - walked the whole document: 2.1 seconds for the 1,700 forms of a page of
//! 53,728 elements (Chrome 160: 3 ms; counted by lane sel667).
//!
//! - a form's first read, the first after a control was added to it, and each algorithm that asks what a form holds (checkValidity(),
//!   reset(), a FormData, a submission, :invalid, a radio button's group) are as long however large the page around the form is, though
//!   a control elsewhere names another form, and so in a tree that is in no document;
//! - and so when every form's own controls are elsewhere: a table with a form for each row, which no form can hold - the parser puts
//!   the form beside the cells and gives it their controls, or the controls name it. Such a row goes in as many steps, too;
//! - a control outside that comes to name a form is found, whichever way it comes: the rule is asked of every control in the page's own
//!   script, checked in Chrome 160 too. A Debug build compares what a form keeps with a walk of the whole document besides;
//! - a clone of a template's content, which changes documents as it is put into the page, is asked for controls as any other element is,
//!   and an element's ID matters only where a control names its form by it.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

const Page = enum {
    plain,
    /// A button after them all names the sixth form, which has it.
    named,
    /// In no document.
    loose,
    /// The forms are of a table's rows: the parser made each one an empty element beside the row's cells, and gave it their controls.
    rows,
    /// Each form is an empty element, and the controls beside it name it.
    cells,

    /// What makes the page: `made`, in no document but for `rows`, with `others` elements before sixty forms of three controls.
    fn html(page: Page) []const u8 {
        return switch (page) {
            .plain, .named, .loose => "() => '<form><input name=a value=v><b>x</b><input type=radio name=r><input type=radio name=r></form>'",
            .rows => "() => '<tr><form><td><input name=a value=v><td><input type=radio name=r><input type=radio name=r></form>'",
            .cells => "(i) => `<p><form id=f${i}></form><input name=a value=v form=f${i}><input type=radio name=r form=f${i}><input type=radio name=r form=f${i}></p>`",
        };
    }
};

/// The instructions of `source`, which answers "ok", in a page of `others` elements and sixty forms.
fn instructionsOf(page: Page, others: usize, source: []const u8) !u64 {
    var fixture = try Fixture.start();
    defer fixture.stop();
    var setup: [2048]u8 = undefined;
    try fixture.expectOk(try std.fmt.bufPrint(&setup,
        \\const page = '{t}', inside = '<p>text</p>'.repeat({d}) + (page === 'rows' ? '<table>' : '<div>') + Array.from({{ length: 60 }}, (_, i) => ({s})(i)).join('') + (page === 'rows' ? '</table>' : '</div>') + '<div></div>';
        \\globalThis.made = document.createElement('div');
        \\if (page === 'rows') {{ document.open(); document.write('<!doctype html><body><div>' + inside + '</div>'); document.close(); made = document.body.firstChild; }} else made.innerHTML = inside;
        \\globalThis.forms = [...made.querySelectorAll('form')]; globalThis.list = made.lastChild;
        \\globalThis.radios = forms.map((form) => [...form.querySelectorAll('input[type=radio]')]);
        \\if (page !== 'loose' && page !== 'rows') document.body.append(made);
        \\if (page === 'named') {{ made.append(document.createElement('button')); made.lastChild.setAttribute('form', 'sixth'); forms[5].id = 'sixth'; }}
        \\addEventListener('submit', (event) => event.preventDefault(), true);
        \\// The first form of all may walk the page.
        \\forms.length === 60 && forms[0].nodeType === 1 && forms[0].elements.length === 3 ? 'ok' : 'no form'
    , .{ page, others, page.html() }));
    try collected(&fixture, "forms.concat(...radios, list).every((element) => made.contains(element))");
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    try fixture.expectOk(source);
    return counter.read();
}

/// A collection, and then `look`, which gives the binding each element a count is about to be of, as an argument: that asks no form
/// for a name, as a read of a member would.
///
/// ThreadSanitizer cannot see how V8's threads hand this one what they did in a collection, so it holds the binding's next look at an
/// address of theirs for a race. It searches the other thread's trace for the place, and then says nothing, for the place is V8's
/// (tools/test_launcher/tsan_suppressions.txt). It does so once for an address, and only where such a thread, not this one, did that
/// part of the collection: 1.9 million instructions for each radio button, beside the 400,000 of the two calls that are counted.
fn collected(fixture: *Fixture, comptime look: []const u8) !void {
    try fixture.collect();
    try fixture.expectOk(look ++ " ? 'ok' : 'not there'");
}

/// Each of the page's forms but the first and the sixth, which a control elsewhere may name.
fn each(comptime what: []const u8) []const u8 {
    return "let k = 0; for (let i = 6; i < 60; i++) { const f = forms[i]; if (" ++ what ++ ") k++; } k === 54 ? 'ok' : 'k=' + k";
}

test "what a form holds is found as fast in a large page as in a small one" {
    const cases = [_]struct { Page, []const u8 }{
        .{ .plain, each("f.nodeType === 1") },
        .{ .named, each("f.nodeType === 1") },
        .{ .loose, each("f.nodeType === 1") },
        .{ .plain, each("f.elements.length === 3") },
        .{ .plain, each("f.checkValidity()") },
        .{ .plain, each("f.reset() === undefined") },
        .{ .plain, each("[...new FormData(f)].length === 1") },
        .{ .plain, each("f.requestSubmit() === undefined") },
        .{ .plain, each("!f.matches(':invalid')") },
        .{ .plain, each("(radios[i][0].checked = true) && (radios[i][1].checked = true) && !radios[i][0].checked") },
        .{ .rows, each("f.nodeType === 1") },
        .{ .rows, each("f.elements.length === 3") },
        .{ .rows, each("f.checkValidity()") },
        .{ .rows, each("[...new FormData(f)].length === 1") },
        .{ .cells, each("f.nodeType === 1") },
        .{ .cells, each("f.elements.length === 3") },
        .{ .cells, each("f.requestSubmit() === undefined") },
        // One more form with a control each time, as a list of rows is built.
        .{ .plain, "let k = 0; for (let i = 0; i < 54; i++) { const f = document.createElement('form'), c = document.createElement('input'); c.name = 'n'; f.append(c); list.append(f); if (f.n === c) k++; } k === 54 ? 'ok' : 'k=' + k" },
    };
    inline for (cases) |case| {
        // Both past the size where a Debug build compares what a form keeps with a walk of the page (dom.refcount.comparesForms). Each
        // is the least of up to three: what the collector left to its threads this one may have to do, on a machine that is busy.
        var least: [2]u64 = @splat(std.math.maxInt(u64));
        const as_long = for (0..3) |_| {
            for ([_]usize{ 3_000, 12_000 }, &least) |others, *count| count.* = @min(count.*, try instructionsOf(case[0], others, case[1]));
            if (least[1] < least[0] * 3 / 2) break true;
        } else false;
        errdefer std.debug.print("{t}: {s}\n{d} instructions among 3,000 other elements, {d} among 12,000\n", .{ case[0], case[1], least[0], least[1] });
        try testing.expect(as_long);
    }
}

/// The instructions of each row that goes, of a table of `count` rows as `Page.rows` has.
fn leaving(count: usize) !u64 {
    var fixture = try Fixture.start();
    defer fixture.stop();
    var setup: [512]u8 = undefined;
    try fixture.expectOk(try std.fmt.bufPrint(&setup,
        \\document.open(); document.write('<!doctype html><table>' + ({s})().repeat({d}) + '</table>'); document.close();
        \\globalThis.going = [...document.querySelectorAll('tr')].slice(20, 60); going.length === 40 ? 'ok' : 'no rows'
    , .{ Page.rows.html(), count }));
    try collected(&fixture, "going.every((row) => document.contains(row))");
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    try fixture.expectOk("for (const one of going) one.remove(); going[39].isConnected ? 'still there' : 'ok'");
    return counter.read() / 40;
}

test "a row goes with its form and its controls in as many steps, however many rows there are" {
    const few = try leaving(100);
    const many = try leaving(1_000);
    errdefer std.debug.print("{d} instructions a row of 100, {d} a row of 1,000\n", .{ few, many });
    try testing.expect(many < few * 3 / 2);
}

/// `check(when)`: every form of the page holds what its controls say it does, asked twice.
const rules =
    \\globalThis.bad = [];
    \\globalThis.check = (when, root = document) => {
    \\  const listed = [...root.querySelectorAll('button, fieldset, input, object, output, select, textarea, x-control, x-later')].filter((e) => 'form' in e && e.type !== 'image');
    \\  for (const f of root.querySelectorAll('form')) for (let i = 0; i < 2; i++) {
    \\    const want = listed.filter((e) => e.form === f), got = [...f.elements];
    \\    if (want.length !== got.length || want.some((e, n) => e !== got[n])) { bad.push(when + ': ' + f.id + ' holds ' + got.map((e) => e.id || e.localName) + ', not ' + want.map((e) => e.id || e.localName)); break; }
    \\    for (const e of want) if (e.name && f[e.name] === undefined) bad.push(when + ': ' + f.id + ' has no ' + e.name);
    \\  }
    \\};
    \\globalThis.said = () => bad.length === 0 ? 'ok' : bad.slice(0, 5).join('; ');
    \\globalThis.begin = () => {
    \\  bad = [];
    \\  document.body.innerHTML = '<form id=f><input id=one name=one></form><form id=g><p><select id=two name=two></select></p></form><div id=out></div><input id=free name=free>';
    \\  for (const id of ['f', 'g', 'one', 'two', 'out', 'free']) globalThis[id] = document.getElementById(id);
    \\  check('at first');
    \\};
    \\globalThis.rows = () => {
    \\  bad = [];
    \\  const row = (id) => `<tr id=row-${id}><form id=${id}><td><input id=${id}1 name=one><td><select id=${id}2 name=two></select></form>`;
    \\  document.open(); document.write('<!doctype html><table id=t>' + row('a') + row('b') + row('c') + row('d') + '</table><div id=out></div><input id=free name=free form=c>'); document.close();
    \\  const kept = {}; for (const e of document.querySelectorAll('[id]')) kept[e.id] = e;
    \\  globalThis.$ = (id) => kept[id];
    \\  check('parsed'); if ($('b').elements.length !== 2 || $('b').firstChild !== null || $('c').elements.length !== 3) bad.push('the table is not as it was meant');
    \\};
    \\// The form of each of the page's own controls, by one letter of its ID.
    \\globalThis.owned = (want) => { const got = ['a1', 'a2', 'b1', 'b2', 'c1', 'c2', 'd1', 'd2', 'free'].map((id) => $(id).form ? $(id).form.id : '-').join(''); if (got !== want) bad.push('owned by ' + got + ', not ' + want); };
    \\globalThis.control = (name) => customElements.define(name, class extends HTMLElement { static formAssociated = true; #of = this.attachInternals(); get form() { return this.#of.form; } get name() { return this.getAttribute('name'); } });
    \\'ok'
;

/// Each makes a control that is not below its form that form's, or ends one, in a page whose forms were searched alone.
const ways = [_][]const u8{
    "free.setAttribute('form', 'f')",
    "free.setAttribute('form', 'f'); check('named'); free.removeAttribute('form')",
    "free.setAttributeNode(Object.assign(document.createAttribute('form'), { value: 'g' }))",
    "free.toggleAttribute('form'); check('of no form'); free.setAttribute('form', 'g')",
    "out.innerHTML = '<p><input id=three name=three form=f></p>'",
    "out.innerHTML = '<p><input id=plain name=plain><button id=four name=four></button><b><input id=three name=three form=g></b></p>'",
    "out.insertAdjacentHTML('beforebegin', '<textarea id=three name=three form=f></textarea>')",
    "const e = document.createElement('output'); e.setAttribute('form', 'f'); e.name = 'three'; check('loose'); out.append(e)",
    "const e = document.createElement('div'); e.innerHTML = '<input form=f name=three>'; out.replaceWith(e)",
    "const t = document.createElement('template'); t.innerHTML = '<div><input form=g name=three></div>'; out.append(t.content.cloneNode(true))",
    "const t = document.createElement('template'); t.innerHTML = '<div><input form=g name=three></div>'; out.append(t.content)",
    "const e = document.createElement('input'); e.setAttribute('form', 'f'); e.name = 'three'; for (let i = 0; i < 3; i++) out.append(e.cloneNode())",
    "out.innerHTML = '<input id=three type=image form=f name=three>'; check('an image button'); document.getElementById('three').type = 'text'",
    "free.setAttribute('form', 'h'); check('of no form'); g.id = 'h'",
    "free.setAttribute('form', 'f'); check('named'); out.id = 'f'; check('another before it'); document.body.prepend(out)",
    "f.append(g.firstChild); check('moved'); g.append(one); check('and back')",
    "document.body.moveBefore ? f.moveBefore(two.parentNode, one) : 0",
    "f.append(free); check('inside'); free.setAttribute('form', 'g')",
    "control('x-control'); out.innerHTML = '<x-control form=f name=three></x-control>'",
    "out.innerHTML = '<x-later form=f name=three></x-later>'; check('no control yet'); control('x-later')",
    "const s = out.attachShadow({ mode: 'open' }); s.innerHTML = '<form id=f><input name=in></form><input form=f name=beside>'; check('in a shadow tree', s); free.setAttribute('form', 'f'); check('in a shadow tree', s)",
    "const e = document.createElement('form'); e.id = 'k'; e.innerHTML = '<input name=five>'; check('loose'); out.append(e); check('a third form'); free.setAttribute('form', 'k'); check('it is named'); e.remove()",
    "free.setAttribute('form', 'f'); check('named'); out.innerHTML = '<p id=other>x</p><i id=another>y</i>'; check('other IDs'); out.innerHTML = '<p id=f>x</p>'; check('after it'); document.body.prepend(out); check('before it'); out.innerHTML = ''",
    "free.setAttribute('form', 'late'); check('of no form'); const e = document.createElement('div'); e.innerHTML = '<form id=late><input name=own></form>'; out.append(e); check('it came'); e.firstChild.id = 'x'; check('and has another ID'); e.firstChild.id = 'late'",
    "free.setAttribute('form', 'f'); check('named'); const s = out.attachShadow({ mode: 'open' }); s.innerHTML = '<form id=in><input name=one></form><input form=in name=beside>'; check('in a shadow tree', s); out.remove(); check('in no document', s); document.body.append(out); check('and back', s)",
    "one.setAttribute('form', 'g'); check('below f, of g'); g.append(one); check('below g'); f.append(one); check('below f again'); g.remove(); check('g is gone'); document.body.append(g)",
    "const e = document.createElement('div'); e.innerHTML = '<form id=f><input name=a><input name=b form=f></form><input name=c form=f>'; check('loose', e); document.body.prepend(e); check('two forms of one ID'); e.remove(); check('loose again', e)",
};

test "a control outside its form is found, whichever way it came to name it" {
    inline for (ways) |way| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("way: {s}\n", .{way});
        try fixture.expectOk(rules);
        try fixture.expectOk("begin(); { " ++ way ++ "; } check('after it'); said()");
        // And everything after that, too.
        try fixture.expectOk("free.removeAttribute('form'); check('without'); g.append(document.createElement('input')); check('one more'); free.setAttribute('form', 'g'); check('named again'); said()");
    }
}

/// Each changes a table of four rows, `a` to `d`, whose forms the parser put beside the cells and gave the cells' controls.
const given = [_][]const u8{
    "$('row-b').remove(); check('a row gone'); $('t').tBodies[0].append($('row-b')); check('and back, the last'); owned('aabbccddc')",
    "$('t').tBodies[0].prepend($('row-d')); check('the last row first'); owned('aabbccddc')",
    "$('t').tBodies[0].moveBefore($('row-a'), $('row-d')); check('the first row moved'); owned('aabbccddc')",
    "$('b1').remove(); check('a control gone'); $('b2').parentNode.append($('b1')); check('and back, of no form'); owned('aa-bccddc')",
    "$('b1').parentNode.remove(); check('a cell gone'); $('row-b').append($('b1').parentNode); owned('aa-bccddc')",
    "$('b').remove(); check('a form gone'); $('row-b').prepend($('b')); check('and back, with nothing'); owned('aa--ccddc')",
    "$('a').append($('b1')); check('a control put below another form'); owned('aaabccddc')",
    "$('a').moveBefore($('b1'), null); check('a control moved below another form')",
    "$('a').moveBefore($('b1'), null); check('a control moved below another form'); $('a').remove(); check('which went'); owned('--abccddc')",
    "$('c').append($('c1')); check('a control put below its own form'); $('c').moveBefore($('c2'), $('c1')); check('and the other moved'); owned('aabbccddc')",
    "$('b1').setAttribute('form', 'c'); check('it names another'); $('b1').removeAttribute('form'); check('and none'); owned('aa-bccddc')",
    "$('b1').setAttribute('form', 'd'); check('it names a later one'); $('d').id = 'x'; check('which has another ID'); $('row-b').remove(); check('its own row gone'); owned('aa-bccxxc')",
    "$('b1').type = 'image'; check('an image button'); $('b1').name = 'x'; $('b2').id = 'y'; check('other names'); owned('aabbccddc')",
    "$('out').append($('t')); check('the table moved'); document.body.prepend($('out')); check('and to the front'); owned('aabbccddc')",
    "$('out').append($('row-b').cloneNode(true)); check('a copy of a row'); owned('aabbccddc')",
    "$('t').tBodies[0].innerHTML = ''; check('no rows'); $('out').innerHTML = '<form id=e><input name=one></form>'; check('and a form elsewhere'); owned('aabbccdd-')",
    "$('t').tBodies[0].append(...[...$('t').rows].reverse()); check('the rows the other way'); owned('aabbccddc')",
    "const more = document.createElement('input'); more.name = 'three'; $('c2').after(more); check('one the script made'); more.setAttribute('form', 'c'); check('which names the form'); owned('aabbccddc')",
    "$('row-a').replaceWith(...$('row-a').children); check('no row'); $('row-c').remove(); check('and a row gone'); owned('--bbccdd-')",
    "const host = $('out'), s = host.attachShadow({ mode: 'open' }); s.append($('t')); check('in a shadow tree', s); document.body.append(s.firstChild); check('and back'); owned('aabbccddc')",
};

test "what the parser gave the form of a row is the form's, whichever way the row, the form or the control goes" {
    inline for (given) |way| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("way: {s}\n", .{way});
        try fixture.expectOk(rules);
        try fixture.expectOk("rows(); { " ++ way ++ "; } check('after it'); said()");
        // And everything after that, too.
        try fixture.expectOk("$('free').remove(); check('without the last'); $('out').append($('free')); check('and back'); $('d2').remove(); check('one less'); said()");
    }
}

test "what the parser gave a form is the form's, and other forms of the page are searched alone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(rules);
    try fixture.expectOk(
        \\{
        \\  const doc = document.body.appendChild(document.createElement('iframe')).contentDocument; // Chrome 160 keeps none of these for a DOMParser's document.
        \\  doc.open(); doc.write('<!doctype html><table><form id=f><tr><td><input id=one name=one><input id=two name=two form=g></table></form><form id=g><input id=three name=three></form>'); doc.close();
        \\  const f = doc.getElementById('f'), one = doc.getElementById('one');
        \\  check('parsed', doc); if (one.form !== f || f.contains(one) || f.elements.length !== 1) bad.push('the table is not as it was meant');
        \\  doc.getElementById('two').removeAttribute('form'); check('one that named another', doc);
        \\  doc.getElementById('g').append(doc.createElement('button')); check('a control more', doc);
        \\  one.remove(); check('one taken out', doc); f.append(one); check('and put into its form', doc);
        \\}
        \\said()
    );
}

fn formsVersion(fixture: *Fixture) !u32 {
    const context = fixture.browser.current_context orelse return error.NoPage;
    return dom.refcount.formsVersion(context.document_instance orelse return error.NoDocument) orelse error.NoCounts;
}

test "what a template gives the page leaves the forms as they are, unless it is a control" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(rules);
    try fixture.expectOk("begin(); said()");
    const before = try formsVersion(&fixture);
    try fixture.expectOk("globalThis.t = document.createElement('template'); t.innerHTML = '<div class=row id=r><b>x</b><span name=one>y</span></div>'; for (let i = 0; i < 3; i++) { out.append(t.content.cloneNode(true)); check('a row more'); } said()");
    try testing.expectEqual(before, try formsVersion(&fixture));
    try fixture.expectOk("t.innerHTML = '<div><input name=in></div>'; g.append(t.content.cloneNode(true)); check('a control'); g.in !== undefined ? said() : 'not found'");
    try testing.expect(before != try formsVersion(&fixture));
}

test "an ID matters to the forms where a control names one by it, and no other does" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(rules);
    try fixture.expectOk("begin(); free.setAttribute('form', 'f'); check('named'); said()");
    // The document keeps a bit of each ID that is named, so another ID may be taken for it: few are.
    var taken: usize = 0;
    for (0..10) |i| {
        const last = try formsVersion(&fixture);
        var source: [160]u8 = undefined;
        try fixture.expectOk(try std.fmt.bufPrint(&source, "out.innerHTML = '<b id=row{d}>x</b><i>y</i>'; out.firstChild.id += '-1'; check('a row'); said()", .{i}));
        if (last != try formsVersion(&fixture)) taken += 1;
    }
    try testing.expect(taken < 5);
    const before = try formsVersion(&fixture);
    try fixture.expectOk("out.innerHTML = '<b id=x>x</b>'; check('another'); document.body.prepend(out); out.firstChild.id = 'f'; free.form === null ? (check('it stands before the form'), said()) : 'of a form'");
    try testing.expect(before != try formsVersion(&fixture));
}
