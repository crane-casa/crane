//! Lane bst598 (GitHub #1408): a legend, an option, what is in a slot or a form control that comes to a page, or goes, has those styled again whom it reaches.
//!
//! A change of the tree that the style invalidation did not know (invalidation.zig `DocumentWide`, `documentWideParent`) had the style of every element made
//! again and the page laid out whole: 745 M instructions among 20,000 elements. A legend was one, wherever it came, and the preference window of the most common
//! cookie banner has legends; an option in a select; what is in a slot; and any control where some rule asks for `:invalid`, as the sheet of Bootstrap does.
//!
//! - Counted: the styles that are resolved for each such change, and the layouts of the whole page.
//! - Said: whom each of them does reach, as Chrome 160 and Firefox 162 have it.
//! - Guarded: on random pages of forms, fieldsets, radio groups, selects and slots, every style is the one that it is when all are made anew.
const std = @import("std");
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const styles_oracle = @import("styles_oracle.zig");

const a = std.testing.allocator;

const Counts = struct {
    styles: u64,
    whole_layouts: u64,

    fn of(page: helpers.Page) !Counts {
        const realm = (page.browser.current_context.?.document_instance orelse return error.NoDocument).ctx;
        return .{ .styles = dom.animations.effect_stack.nextStyleSerial(realm), .whole_layouts = platform.adapter.layoutFullPasses(html.platform_state.of(realm) orelse return error.NoPlatform) };
    }
};

const Step = struct { what: []const u8, script: []const u8 };

/// On a page without a rule for a state of a form.
const plain = [_]Step{
    .{ .what = "a legend in a fieldset of its own", .script = "put('<fieldset><legend>x</legend><input></fieldset>')" },
    .{ .what = "they go", .script = "own.remove()" },
    .{ .what = "a legend into a fieldset", .script = "own = document.createElement('legend'); own.innerHTML = '<input>'; $('there').prepend(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a legend into a fieldset that is disabled", .script = "own = document.createElement('legend'); own.innerHTML = '<input>'; $('off').prepend(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "an option into a select", .script = "own = new Option('c'); $('sel').append(own)" },
    .{ .what = "its text is another", .script = "own.textContent = 'd'" },
    .{ .what = "its text's data are", .script = "own.firstChild.data = 'e'" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a group of options", .script = "own = document.createElement('optgroup'); own.innerHTML = '<option>x<option>y'; $('sel').prepend(own)" },
    .{ .what = "one of them goes", .script = "own.lastChild.remove()" },
    .{ .what = "the group goes", .script = "own.remove()" },
    .{ .what = "an option into a list of suggestions", .script = "$('list').append(new Option('c'))" },
    .{ .what = "an element into a slot", .script = "own = document.createElement('i'); own.textContent = 'x'; slot.append(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a slot into a slot", .script = "own = document.createElement('slot'); own.innerHTML = '<i>x</i>'; slot.prepend(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "what a library tries when it loads", .script = "own = document.createElement('fieldset'); document.documentElement.append(own); own.innerHTML = '<a></a><select><option selected></option></select>'; own.querySelectorAll('a'); own.remove()" },
};

/// And with rules for `:valid`, `:invalid`, `:default` and `:indeterminate`.
const with_states = [_]Step{
    .{ .what = "a button", .script = "put('<button>x</button>')" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a field that is not valid", .script = "put('<input required>')" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a form", .script = "put('<form id=\"other\"><input required><button>x</button><input type=\"radio\" name=\"r\"></form>')" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a field into a form", .script = "own = document.createElement('input'); own.required = true; $('form').append(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a button into a form", .script = "own = document.createElement('button'); $('form').prepend(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a radio button into a form", .script = "own = document.createElement('input'); own.type = 'radio'; own.name = 'r'; own.checked = true; $('form').append(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a radio button into no form", .script = "own = document.createElement('input'); own.type = 'radio'; own.name = 'g'; own.checked = true; $('box').append(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a field that names its form", .script = "own = document.createElement('input'); own.setAttribute('form', 'form'); own.required = true; $('box').append(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "a legend into a fieldset that is disabled", .script = "own = document.createElement('legend'); own.innerHTML = '<input required>'; $('off').prepend(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "an option into a select that asks for one", .script = "own = new Option('c', 'c', true, true); $('needs').append(own)" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "an element of the page's own", .script = "put('<field-like></field-like>')" },
    .{ .what = "it goes", .script = "own.remove()" },
};

const states = "input:invalid { color: rgb(1, 0, 0) } .was-validated :valid ~ .msg { color: rgb(2, 0, 0) } form:invalid { top: 1px } button:default { left: 1px } input:indeterminate { top: 2px }";

/// Whether each step stays within what it reaches.
fn count(page: helpers.Page, steps: []const Step) !bool {
    var failed = false;
    for (steps) |step| {
        errdefer std.debug.print("{s}\n", .{step.what});
        const before: Counts = try .of(page);
        const script = try std.fmt.allocPrint(a, "{{ {s}; readAll(); }}", .{step.script});
        defer a.free(script);
        try page.run(script);
        const now: Counts = try .of(page);
        const styles = now.styles - before.styles;
        const layouts = now.whole_layouts - before.whole_layouts;
        if (styles > 60 or layouts != 0) std.debug.print("{s}: {d} styles of 1,200 elements, {d} layouts of the whole page\n", .{ step.what, styles, layouts });
        failed = failed or styles > 60 or layouts != 0;
    }
    return !failed;
}

fn counted() !void {
    var held = true;
    for ([_][]const u8{ "", states }, [_][]const Step{ &plain, &with_states }) |rules, steps| {
        const page = try helpers.Page.open();
        defer page.close();
        const head = try std.fmt.allocPrint(a, "document.head.innerHTML = '<style>b {{ top: 0 }} .msg {{ top: 0 }} {s}</style>';", .{rules});
        defer a.free(head);
        try page.run(head);
        try page.run(
            \\globalThis.$ = (id) => document.getElementById(id);
            \\customElements.define('field-like', class extends HTMLElement { static formAssociated = true; constructor() { super(); this.i = this.attachInternals(); } });
            \\document.body.innerHTML = '<main>' + '<div><b>one</b> <i>two</i></div>'.repeat(300) + '</main><div id="box"></div><form id="form" class="was-validated"><input required><input type="radio" name="r"><button>x</button><p class="msg">m</p></form>' +
            \\  '<fieldset id="there"><input></fieldset><fieldset id="off" disabled><input></fieldset><select id="sel"><option>a<option>b</select><select id="needs" required><option value="">a</select><datalist id="list"><option>a</datalist><input type="radio" name="g"><section></section>';
            \\globalThis.slot = document.querySelector('section').attachShadow({ mode: 'open' }).appendChild(document.createElement('slot')); slot.innerHTML = '<b>own</b>'; globalThis.own = null;
            \\globalThis.put = (text) => { own = document.createElement('div'); own.innerHTML = text; $('box').append(own); };
            \\globalThis.readAll = () => { for (const e of [...document.querySelectorAll('*'), ...slot.querySelectorAll('*'), slot]) getComputedStyle(e).color; document.body.offsetHeight; }; readAll();
        );
        held = try count(page, steps) and held;
    }
    try std.testing.expect(held);
}

test "a legend, an option, what is in a slot or a control has no other element styled again than those that it reaches" {
    try helpers.onFreshThread(counted);
}

/// A form that holds the whole page, and rules that ask for its validity for the sake of one element in it.
const all_in_a_form = [_]Step{
    .{ .what = "the field has a value", .script = "$('field').value = 'x'" },
    .{ .what = "and none", .script = "$('field').value = ''" },
    .{ .what = "another field", .script = "own = document.createElement('input'); own.required = true; $('box').append(own)" },
    .{ .what = "it is disabled", .script = "own.disabled = true" },
    .{ .what = "it goes", .script = "own.remove()" },
};

fn countedInAForm() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.$ = (id) => document.getElementById(id); globalThis.own = null;
        \\document.head.innerHTML = '<style>.hint { color: rgb(1, 1, 1) } form:invalid .hint { color: rgb(2, 2, 2) } fieldset:valid > #box ~ .hint { top: 1px }</style>';
        \\document.body.innerHTML = '<form><fieldset>' + '<div><b>one</b> <i>two</i></div>'.repeat(300) + '<div id="box"></div><input id="field" required><p class="hint" id="hint">x</p></fieldset></form>';
        \\globalThis.readAll = () => { for (const e of document.querySelectorAll('*')) getComputedStyle(e).color; document.body.offsetHeight; }; readAll();
    );
    try std.testing.expect(try count(page, &all_in_a_form));
    const said = try page.evaluate("[$('field').value = 'x', getComputedStyle(hint).color, getComputedStyle(hint).top, $('field').value = '', getComputedStyle(hint).color, getComputedStyle(hint).top].join(';')");
    defer a.free(said);
    try std.testing.expectEqualStrings("x;rgb(1, 1, 1);1px;;rgb(2, 2, 2);auto", said);
}

test "a control of a form that holds the page has no other element of it styled again than those that the rules for its validity name" {
    try helpers.onFreshThread(countedInAForm);
}

/// Whom the changes do reach: each step, and then what the elements match, as Chrome 160 and Firefox 162 say it.
const reaches =
    \\const said = [], $ = (id) => document.getElementById(id), color = (e) => getComputedStyle(e).color.replace(/[^0-9,]/g, ''), say = (what, ...of) => said.push(what + ' ' + of.map(color).join(' ')), one = (tag, set = {}) => Object.assign(document.createElement(tag), set);
    \\document.head.innerHTML = `<style>* { color: rgb(0, 0, 0) } input:disabled { color: rgb(1, 1, 1) } input:enabled { color: rgb(2, 2, 2) } form:invalid { color: rgb(3, 3, 3) } form:invalid + p { color: rgb(4, 4, 4) } form:invalid span { color: rgb(5, 5, 5) }
    \\  fieldset:invalid { color: rgb(6, 6, 6) } fieldset:valid ~ u { color: rgb(7, 7, 7) } div:has(form:invalid) > s { color: rgb(8, 8, 8) } button:default { color: rgb(9, 9, 9) } input[type=radio]:indeterminate { color: rgb(10, 10, 10) }
    \\  select:invalid { color: rgb(11, 11, 11) } select:invalid + em { color: rgb(12, 12, 12) } option:checked { color: rgb(13, 13, 13) } slot > :first-child { color: rgb(14, 14, 14) } option:disabled { color: rgb(15, 15, 15) } select:has(option:checked[value=c]) { color: rgb(16, 16, 16) }</style>`;
    \\document.body.innerHTML = `<fieldset id="off" disabled><legend id="l1"><input id="i1"></legend><legend id="l2"><input id="i2"></legend><input id="i3"></fieldset>`;
    \\const [l1, l2, i1, i2, i3] = ['l1', 'l2', 'i1', 'i2', 'i3'].map($); say('two legends', i1, i2, i3); const l0 = one('legend'), i0 = l0.appendChild(one('input')); $('off').prepend(l0); say('one before them', i0, i1, i2); l0.remove(); say('it goes', i1, i2); l1.remove(); say('and the first', i2, i3); $('off').append(l0, l1); say('they come back behind', i2, i0, i1);
    \\$('off').disabled = false; say('it is enabled', i0, i1, i2, i3); l2.remove(); $('off').disabled = true; say('and disabled again', i0, i1, i3);
    \\document.body.innerHTML = `<div><form id="f"><span id="sp">x</span><fieldset id="fs"></fieldset><u id="u">x</u></form><p id="p">x</p><s id="s">x</s></div><input id="far" form="f">`;
    \\const [f, fs] = [$('f'), $('fs')], all = [f, $('p'), $('sp'), fs, $('u'), $('s')]; say('a form', ...all); const need = one('input', { required: true }); fs.append(need); say('a field that asks for a value', ...all); need.remove(); say('it goes', ...all); f.append(need); say('beside the fieldset', ...all); need.remove();
    \\const wrap = one('b'); wrap.append(one('i'), need); fs.append(wrap); say('inside of others', ...all); wrap.remove(); need.setAttribute('form', 'f'); document.body.append(need); say('it names the form', ...all); need.remove(); say('it goes', ...all);
    \\const b1 = one('button'), b2 = one('button'); f.append(b1); say('a button', b1); f.prepend(b2); say('one before it', b2, b1); b2.remove(); say('it goes', b1); b2.setAttribute('form', 'f'); document.body.prepend(b2); say('it names the form', b2, b1); b2.remove(); say('it goes', b1);
    \\const radio = (checked, name = 'g') => one('input', { type: 'radio', name, checked }), r1 = radio(false), r2 = radio(true), r3 = radio(false), r4 = radio(true); f.append(r1); document.body.append(r3); say('radio buttons', r1, r3); f.append(r2); say('one of the form is on', r1, r3); r2.remove(); say('it goes', r1, r3);
    \\const inside = one('b'); inside.append(r4); document.body.prepend(inside); say('one of no form is on', r1, r3); inside.remove(); say('it goes', r1, r3); r4.setAttribute('form', 'f'); document.body.append(r4); say('it names the form', r1, r3); r4.remove(); say('it goes', r1, r3);
    \\document.body.innerHTML = `<form id="f"><select id="sel" required><option id="o1" value="">none</option></select><em id="em">x</em></form><p id="p">x</p>`; const [sel, em, o1, f2, p2] = ['sel', 'em', 'o1', 'f', 'p'].map($), o2 = new Option('c', 'c'); say('a select that asks for a choice', sel, em, o1, f2, p2); o2.selected = true; sel.append(o2); say('a chosen option', sel, em, o1, o2, f2, p2);
    \\o2.remove(); say('it goes', sel, em, o1, f2, p2); const group = one('optgroup', { disabled: true }); group.append(o2); sel.prepend(group); say('in a group that is disabled', o2, o1, sel); group.remove(); o1.removeAttribute('value'); say('the first has a value', sel, em, f2); o1.textContent = ''; say('and no text', sel, em, f2); o1.append('x'); say('and a text again', sel, em, f2);
    \\const host = one('div'), shadow = host.attachShadow({ mode: 'open' }), slot = one('slot'); document.body.append(host); shadow.append(slot); const x1 = one('i'), x2 = one('i'); slot.append(x1); say('in a slot', x1); slot.prepend(x2); say('one before it', x2, x1); x2.remove(); say('it goes', x1);
    \\const light = one('i'); host.append(light); slot.prepend(x2); say('while another is assigned', x2, x1); light.remove(); say('and when it goes', x2, x1);
;

/// By line, what Chrome 160 and Firefox 162 say of `reaches`, and HTML. Each of the two leaves one kind of style as it was: Chrome a radio button's that is
/// `:indeterminate` until one of its group comes that is on, Firefox a select's whose option loses its value or gets another text.
const answers =
    \\two legends 2,2,2 1,1,1 1,1,1
    \\one before them 2,2,2 1,1,1 1,1,1
    \\it goes 2,2,2 1,1,1
    \\and the first 2,2,2 1,1,1
    \\they come back behind 2,2,2 1,1,1 1,1,1
    \\it is enabled 2,2,2 2,2,2 2,2,2 2,2,2
    \\and disabled again 2,2,2 1,1,1 1,1,1
    \\a form 0,0,0 0,0,0 0,0,0 0,0,0 7,7,7 0,0,0
    \\a field that asks for a value 3,3,3 4,4,4 5,5,5 6,6,6 0,0,0 8,8,8
    \\it goes 0,0,0 0,0,0 0,0,0 0,0,0 7,7,7 0,0,0
    \\beside the fieldset 3,3,3 4,4,4 5,5,5 0,0,0 7,7,7 8,8,8
    \\inside of others 3,3,3 4,4,4 5,5,5 6,6,6 0,0,0 8,8,8
    \\it names the form 3,3,3 4,4,4 5,5,5 0,0,0 7,7,7 8,8,8
    \\it goes 0,0,0 0,0,0 0,0,0 0,0,0 7,7,7 0,0,0
    \\a button 9,9,9
    \\one before it 9,9,9 0,0,0
    \\it goes 9,9,9
    \\it names the form 9,9,9 0,0,0
    \\it goes 9,9,9
    \\radio buttons 10,10,10 10,10,10
    \\one of the form is on 2,2,2 10,10,10
    \\it goes 10,10,10 10,10,10
    \\one of no form is on 10,10,10 2,2,2
    \\it goes 10,10,10 10,10,10
    \\it names the form 2,2,2 10,10,10
    \\it goes 10,10,10 10,10,10
    \\a select that asks for a choice 11,11,11 12,12,12 13,13,13 3,3,3 4,4,4
    \\a chosen option 16,16,16 0,0,0 0,0,0 13,13,13 0,0,0 0,0,0
    \\it goes 11,11,11 12,12,12 13,13,13 3,3,3 4,4,4
    \\in a group that is disabled 15,15,15 0,0,0 16,16,16
    \\the first has a value 0,0,0 0,0,0 0,0,0
    \\and no text 11,11,11 12,12,12 3,3,3
    \\and a text again 0,0,0 0,0,0 0,0,0
    \\in a slot 0,0,0
    \\one before it 0,0,0 0,0,0
    \\it goes 0,0,0
    \\while another is assigned  
    \\and when it goes 0,0,0 0,0,0
;

fn reachedAreStyled() !void {
    try answersAre(reaches, answers);
}

test "those that a legend, an option, a control or what is in a slot does reach are styled again" {
    try helpers.onFreshThread(reachedAreStyled);
}

/// A table's row whose form the parser put beside it, and gave it the controls in the row (HTML 13.2.6.1 "create an element for a token", step 15).
const table =
    \\document.open(); document.write(`<!doctype html><style>* { color: rgb(0, 0, 0) } form:invalid { color: rgb(3, 3, 3) } table:has(form:invalid) + p { color: rgb(4, 4, 4) } button:default { color: rgb(9, 9, 9) } input[type=radio]:indeterminate { color: rgb(10, 10, 10) }</style>
    \\  <body><table><form id="f"><tr><td id="c"><input id="i" required><button id="b"></button><input type="radio" id="r" name="g"></td><td id="d"></td></tr></form></table><p id="p">x</p>`); document.close();
    \\const said = [], $ = (id) => document.getElementById(id), color = (e) => getComputedStyle(e).color.replace(/[^0-9,]/g, ''), say = (what, ...of) => said.push(what + ' ' + of.map(color).join(' ')), [f, c, i, b, r, d, p] = ['f', 'c', 'i', 'b', 'r', 'd', 'p'].map($);
    \\say('given', f, p, b, r); i.disabled = true; say('its field is disabled', f, p); i.disabled = false; say('and enabled', f, p); i.value = 'v'; say('has a value', f, p); i.value = ''; say('and none', f, p);
    \\const r2 = Object.assign(document.createElement('input'), { type: 'radio', name: 'g' }); r2.setAttribute('form', 'f'); d.append(r2); say('another of the group', r, r2); r2.checked = true; say('it is on', r); r2.remove(); say('it goes', r);
    \\i.remove(); say('the field goes', f, p); c.append(i); say('and comes back', f, p); i.setAttribute('form', 'f'); say('it names the form', f, p); i.removeAttribute('form'); say('and no more', f, p);
    \\const b0 = document.createElement('button'); c.prepend(b0); say('another button', b0, b); b0.setAttribute('form', 'f'); say('it names the form', b0, b); f.remove(); say('the form goes', b0, b);
;

/// By line, what Firefox 162 says of it, and Chrome 160 but for the radio button after the other went, which it leaves as it was.
const table_answers =
    \\given 3,3,3 4,4,4 9,9,9 10,10,10
    \\its field is disabled 0,0,0 0,0,0
    \\and enabled 3,3,3 4,4,4
    \\has a value 0,0,0 0,0,0
    \\and none 3,3,3 4,4,4
    \\another of the group 10,10,10 10,10,10
    \\it is on 0,0,0
    \\it goes 10,10,10
    \\the field goes 0,0,0 0,0,0
    \\and comes back 0,0,0 0,0,0
    \\it names the form 3,3,3 4,4,4
    \\and no more 0,0,0 0,0,0
    \\another button 0,0,0 9,9,9
    \\it names the form 9,9,9 0,0,0
    \\the form goes 0,0,0 0,0,0
;

/// A form that is reset gives its options back what the markup said (GitHub #1422).
const reset =
    \\const said = [], $ = (id) => document.getElementById(id), color = (e) => getComputedStyle(e).color.replace(/[^0-9,]/g, ''), say = (what, ...of) => said.push(what + ' ' + of.map(color).join(' '));
    \\document.head.innerHTML = `<style>* { color: rgb(0, 0, 0) } option:checked { color: rgb(1, 1, 1) } input:checked { color: rgb(2, 2, 2) } input:placeholder-shown { color: rgb(3, 3, 3) } select:has(#b:checked) + p { color: rgb(4, 4, 4) }</style>`;
    \\document.body.innerHTML = `<form id="f"><select id="one"><option id="a">a</option><option id="b">b</option></select><p id="p">x</p><select id="more" multiple><option id="c" selected>c</option><option id="d">d</option><option id="e" selected>e</option></select><input type="checkbox" id="k" checked><input id="t" placeholder="x"></form>`;
    \\const [f, a, b, p, c, d, e, k, t] = ['f', 'a', 'b', 'p', 'c', 'd', 'e', 'k', 't'].map($), all = [a, b, p, c, d, e, k, t]; say('a form', ...all);
    \\b.selected = true; c.selected = false; d.selected = true; k.checked = false; t.value = 'x'; say('others are chosen', ...all); f.reset(); say('it is reset', ...all); $('one').selectedIndex = -1; say('none is chosen', ...all); f.reset(); say('and reset again', ...all);
;

/// By line, what Chrome 160 and Firefox 162 say of it.
const reset_answers =
    \\a form 1,1,1 0,0,0 0,0,0 1,1,1 0,0,0 1,1,1 2,2,2 3,3,3
    \\others are chosen 0,0,0 1,1,1 4,4,4 0,0,0 1,1,1 1,1,1 0,0,0 0,0,0
    \\it is reset 1,1,1 0,0,0 0,0,0 1,1,1 0,0,0 1,1,1 2,2,2 3,3,3
    \\none is chosen 0,0,0 0,0,0 0,0,0 1,1,1 0,0,0 1,1,1 2,2,2 3,3,3
    \\and reset again 1,1,1 0,0,0 0,0,0 1,1,1 0,0,0 1,1,1 2,2,2 3,3,3
;

fn resetAreStyled() !void {
    try answersAre(reset, reset_answers);
}

test "the options of a form that is reset have the styles of their states" {
    try helpers.onFreshThread(resetAreStyled);
}

/// A radio button that is turned off by another one of its group, in each way that there is (GitHub #1424), on a page whose rules ask for `:checked` alone.
const radio =
    \\const said = [], $ = (id) => document.getElementById(id), color = (e) => getComputedStyle(e).color.replace(/[^0-9,]/g, '').split(',')[0], colors = () => ['a', 'la', 'ba', 'pa', 'b', 'lb', 'bb', 'pb'].map((i) => color($(i))).join(' ');
    \\document.head.innerHTML = '<style>* { color: rgb(0, 0, 0) } input:checked { color: rgb(1, 0, 0) } input:checked + label { color: rgb(2, 0, 0) } input:checked ~ b { color: rgb(3, 0, 0) } p:has(input:checked) { color: rgb(4, 0, 0) }</style>';
    \\const way = (what, first, change) => { document.body.innerHTML = `<form id="f"></form><form id="k"><p id="pa"><input type="radio" id="a" name="g" checked><label id="la">x</label><b id="ba">x</b></p><div id="v"><p id="pb"><input type="radio" id="b" ${first}><label id="lb" for="b">x</label><b id="bb">x</b></p></div></form>`; const lines = [colors()]; change($('b'), () => lines.push(colors())); lines.push(colors()); said.push(what + ': ' + lines.join(' | ')); };
    \\way('chosen', 'name="g"', (b) => { b.checked = true; }); way('clicked', 'name="g"', (b) => b.click()); way('its label is clicked', 'name="g"', () => $('lb').click()); way('turned on by its attribute', 'name="g"', (b) => b.setAttribute('checked', ''));
    \\way('comes to the group by its name', 'name="h" checked', (b) => { b.name = 'g'; }); way('by its type', 'name="g"', (b) => { b.type = 'checkbox'; b.checked = true; b.type = 'radio'; }); way('by its form attribute', 'name="g"', (b, now) => { b.setAttribute('form', 'f'); b.checked = true; now(); b.removeAttribute('form'); });
    \\way('by its place', 'name="h"', (b) => { b.remove(); b.name = 'g'; b.checked = true; $('pb').prepend(b); }); way('with what it is in', 'name="g"', (b, now) => { const v = $('v'); document.body.append(v); b.checked = true; now(); $('k').append(v); });
    \\way('from the markup', 'name="h"', () => { $('v').innerHTML = $('v').innerHTML.replace('name="h"', 'name="g" checked'); }); way('its click is stopped', 'name="g"', (b, now) => { b.onclick = (e) => { now(); e.preventDefault(); }; b.click(); }); way('the form is reset', 'name="g" checked', (b) => { $('a').checked = true; $('a').removeAttribute('checked'); $('k').reset(); });
;

/// By line, what Chrome 160 and Firefox 162 say of it.
const radio_answers =
    \\chosen: 1 2 3 4 0 0 0 0 | 0 0 0 0 1 2 3 4
    \\clicked: 1 2 3 4 0 0 0 0 | 0 0 0 0 1 2 3 4
    \\its label is clicked: 1 2 3 4 0 0 0 0 | 0 0 0 0 1 2 3 4
    \\turned on by its attribute: 1 2 3 4 0 0 0 0 | 0 0 0 0 1 2 3 4
    \\comes to the group by its name: 1 2 3 4 1 2 3 4 | 0 0 0 0 1 2 3 4
    \\by its type: 1 2 3 4 0 0 0 0 | 0 0 0 0 1 2 3 4
    \\by its form attribute: 1 2 3 4 0 0 0 0 | 1 2 3 4 1 2 3 4 | 0 0 0 0 1 2 3 4
    \\by its place: 1 2 3 4 0 0 0 0 | 0 0 0 0 1 2 3 4
    \\with what it is in: 1 2 3 4 0 0 0 0 | 1 2 3 4 1 2 3 4 | 0 0 0 0 1 2 3 4
    \\from the markup: 1 2 3 4 0 0 0 0 | 0 0 0 0 1 2 3 4
    \\its click is stopped: 1 2 3 4 0 0 0 0 | 0 0 0 0 1 2 3 4 | 1 2 3 4 0 0 0 0
    \\the form is reset: 0 0 0 0 1 2 3 4 | 0 0 0 0 1 2 3 4
;

fn radioAreStyled() !void {
    try answersAre(radio, radio_answers);
}

test "a radio button that another one turns off has the style of one that is off, and so has what hangs on it" {
    try helpers.onFreshThread(radioAreStyled);
}

fn answersAre(comptime script: []const u8, answers_of_browsers: []const u8) !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate("(() => { " ++ script ++ " return said.join('\\n'); })()");
    defer a.free(said);
    try std.testing.expectEqualStrings(answers_of_browsers, said);
}

fn givenAreStyled() !void {
    try answersAre(table, table_answers);
}

test "a form hears of the controls that the parser gave it, which are not in it" {
    try helpers.onFreshThread(givenAreStyled);
}

/// The value of a text area is what is in it as long as nobody wrote another one, so its text and its children are a state of it: `:invalid` and `:placeholder-shown`
/// of the area beside it, of what holds it (`:has()`), and of its form and its fieldset. Chrome 160, Firefox 162 and Safari 27.3 say the same. (GitHub #2247)
const area =
    \\const said = []; document.head.innerHTML = '<style>textarea:invalid + b { --a: 1 } div:has(:invalid) > i { --b: 1 } :placeholder-shown + b { --c: 1 } form:invalid { --d: 1 } fieldset:valid > u { --e: 1 }</style>';
    \\document.body.innerHTML = '<form><fieldset><div><textarea required placeholder=p></textarea><b></b><i></i></div><u></u></fieldset></form>';
    \\const [form, area, b, i, u] = ['form', 'textarea', 'b', 'i', 'u'].map((s) => document.querySelector(s));
    \\const say = (what) => said.push(what + ': ' + [[b, '--a'], [i, '--b'], [b, '--c'], [form, '--d'], [u, '--e']].map(([e, n]) => getComputedStyle(e).getPropertyValue(n) || '0').join(' '));
    \\say('no text'); area.append('v'); say('a text comes'); area.firstChild.data = ''; say('it is empty'); area.firstChild.appendData('w'); say('it is not'); area.firstChild.remove(); say('it goes');
    \\area.textContent = 'v'; say('another one'); area.replaceChildren(); say('none'); area.defaultValue = 'v'; say('a default value'); area.innerHTML = ''; say('no markup');
    \\area.append(document.createComment('v')); say('a comment'); area.append(document.createElement('s')); area.lastChild.append('v'); say('a text further in'); area.append('v'); say('one beside it');
    \\area.value = ''; say('a value of its own'); area.lastChild.data = 'w'; say('its text again'); form.reset(); say('the form is reset');
;

const area_answers =
    \\no text: 1 1 1 1 0
    \\a text comes: 0 0 0 0 1
    \\it is empty: 1 1 1 1 0
    \\it is not: 0 0 0 0 1
    \\it goes: 1 1 1 1 0
    \\another one: 0 0 0 0 1
    \\none: 1 1 1 1 0
    \\a default value: 0 0 0 0 1
    \\no markup: 1 1 1 1 0
    \\a comment: 1 1 1 1 0
    \\a text further in: 1 1 1 1 0
    \\one beside it: 0 0 0 0 1
    \\a value of its own: 1 1 1 1 0
    \\its text again: 1 1 1 1 0
    \\the form is reset: 0 0 0 0 1
;

fn areaIsStyled() !void {
    try answersAre(area, area_answers);
}

test "a text area whose text is another one has another state, and so has what hangs on it" {
    try helpers.onFreshThread(areaIsStyled);
}

/// The smallest page of one that the random pages below found (GitHub #2295): a text that comes into a text area makes it valid, and the control beside it is no
/// more one that stands behind an invalid one. No script and no other rule asks for the state of the area itself.
const behind_area =
    \\const said = []; document.head.innerHTML = '<style>input { margin-left: 0 } *:invalid + *:disabled { margin-left: 8px }</style>';
    \\document.body.innerHTML = '<textarea required></textarea><input disabled>'; const [area, input] = document.body.children, say = () => said.push(getComputedStyle(input).marginLeft);
    \\say(); area.append('t'); say(); area.firstChild.data = ''; say(); area.firstChild.data = 't'; say(); input.disabled = false; say(); area.replaceChildren(); say(); input.disabled = true; say();
;

fn behindAreaIsStyled() !void {
    try answersAre(behind_area, "8px\n0px\n8px\n0px\n0px\n0px\n8px");
}

test "a control behind a text area has the style of one behind a valid one when a text comes into the area (GitHub #2295)" {
    try helpers.onFreshThread(behindAreaIsStyled);
}

/// `step()` puts elements of forms into the page, takes them out, moves them or changes one. (Of 40 pages of radio buttons, Firefox 162 keeps no old style on
/// any, and Chrome 160 on five.)
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\// A page of one kind of element, whose groups have several, and which has no rule but for the state that one of a group takes from another; or of controls whose validity their form and their fieldsets
    \\// show; or of all kinds.
    \\const about = '@ABOUT@', kind = { radio: 'input', option: 'option', details: 'details', validity: 'input' }[about], roots = [], names = about ? ['g', 'h'] : ['g', 'h', 'k'], ids = ['x', 'y', 'z'], tags = { radio: ['input', 'input', 'input', 'form', 'div'], option: ['select', 'select', 'option', 'option', 'option', 'optgroup', 'form', 'div'], details: ['details', 'details', 'summary', 'div'], validity: ['form', 'fieldset', 'input', 'input', 'input', 'div'] }[about] ?? ['form', 'fieldset', 'legend', 'input', 'input', 'input', 'button', 'select', 'optgroup', 'option', 'datalist', 'textarea', 'output', 'div', 'span', 'slot', 'field-like'];
    \\const on = about === 'details' ? ':open' : ':checked', states = about === 'validity' ? [':valid', ':invalid', ':valid', ':invalid', ':indeterminate', ':default'] : about ? [on, on, on, `:not(${on})`, ':first-child', ''] : [':valid', ':invalid', ':default', ':indeterminate', on, ':disabled', ':enabled', ':required', ':read-only', ':placeholder-shown', ':in-range', ':user-valid', ':user-invalid', ':first-child', ':last-child', ':empty', '', ''];
    \\if (!customElements.get('field-like')) customElements.define('field-like', class extends HTMLElement { static formAssociated = true; constructor() { super(); this.i = this.attachInternals(); } no(v) { this.i.setValidity(v ? { customError: true } : {}, v ? 'no' : ''); } });
    \\const compound = () => one(about === 'validity' ? ['form', 'form', 'fieldset', 'fieldset', 'input', '*', ''] : about ? ['', '', '*', kind, kind, kind, 'div', ':not(form)'] : ['', '', 'form', 'fieldset', 'input', 'button', 'select', 'option', 'div', '*', 'legend', 'slot', ':not(form)']) + one(states) || 'span', part = () => next(6) ? compound() : `:has(${one(['', '> ', '+ ', '~ '])}${compound()})`;
    \\const selector = () => { let s = part(); for (let k = next(3); k > 0; k--) s += one([' ', ' > ', ' + ', ' ~ ']) + part(); return s; }, value = () => next(9), rule = () => selector() + one([` { color: rgb(${value()}, 0, 0) }`, ` { margin-left: ${value()}px }`, ` { --v: ${value()} }`, ` { top: ${value()}px }`]);
    \\const text = () => Array.from({ length: 3 + next(5) }, rule).join('\n'); document.head.innerHTML = '<style></style>'; document.head.firstChild.textContent = text();
    \\const all = () => [...document.body.querySelectorAll('*'), ...roots.flatMap((r) => [...r.querySelectorAll('*')])].filter((e) => e.localName !== 'style');
    \\const read = () => all().map((e) => { const s = getComputedStyle(e); return s.color + s.marginLeft + s.getPropertyValue('--v') + s.top; });
    \\const ways = { validity: [0, 1, 1, 5, 5, 6, 7, 12], radio: [2, 3, 4, 4, 6, 11, 14, 17, 18, 18, 20], option: [4, 4, 11, 15, 17], details: [2, 21, 21] };
    \\const set = (e) => { const t = e.localName; switch (about && next(4) ? one(ways[about]) : next(20)) { case 0: e.toggleAttribute('disabled'); break; case 1: e.toggleAttribute('required'); break; case 2: e.name = one(names); break; case 3: if (t === 'input') e.type = one(about === 'validity' ? ['text', 'text', 'radio', 'submit'] : about ? ['radio', 'radio', 'radio', 'checkbox'] : ['text', 'radio', 'radio', 'checkbox', 'submit', 'number', 'hidden']); if (t === 'button') e.type = one(['submit', 'button', 'reset']); break;
    \\  case 4: if ('checked' in e) e.checked = !e.checked; if (t === 'option') e.selected = !e.selected; break; case 5: if ('value' in e && t !== 'output') e.value = one(['', 'v', '7']); break; case 6: if (next(2)) e.setAttribute('form', one(ids)); else e.removeAttribute('form'); break; case 7: e.id = one(ids); break;
    \\  case 8: if (t === 'field-like') e.no(next(2)); break; case 9: if (t === 'input') { e.min = one(['', '3']); e.placeholder = one(['', 'p']); } break; case 10: e.toggleAttribute('readonly'); break;
    \\  case 11: (t === 'form' ? e : e.form)?.reset(); break; case 12: e.setCustomValidity?.(one(['', 'no'])); break; case 13: e.reportValidity?.(); break; case 14: if ('indeterminate' in e) e.indeterminate = !e.indeterminate; break;
    \\  case 15: if (t === 'select') { if (next(2)) e.selectedIndex = next(3) - 1; else e.multiple = !e.multiple; } break; case 16: if ('defaultValue' in e) e.defaultValue = one(['', 'v', '7']); break;
    \\  case 17: if ('defaultChecked' in e) e.defaultChecked = !e.defaultChecked; if (t === 'option') e.defaultSelected = !e.defaultSelected; break; case 18: if (['checkbox', 'radio', 'reset'].includes(e.type)) e.click(); break;
    \\  case 19: if (t === 'input') { e.max = one(['', '5']); e.pattern = one(['', 'v']); } break;
    \\  case 20: if (['checkbox', 'radio'].includes(e.type)) { e.addEventListener('click', (v) => { read(); v.preventDefault(); }, { once: true }); e.click(); } break; case 21: if (t === 'details') e.open = !e.open; break; } return e; };
    \\const make = (d) => { const e = document.createElement(one(tags)); if (about === 'radio' && e.localName === 'input') e.type = 'radio'; if (about === 'validity' && e.localName === 'input') e.type = one(['text', 'text', 'radio', 'submit']); if (about && 'name' in e) e.name = one(names); if (about === 'option' && e.localName === 'select') for (let k = 2 + next(3); k > 0; k--) e.append(document.createElement('option')); for (let k = next(4); k > 0; k--) set(e); for (let k = d ? next(4) : 0; k > 0; k--) e.append(next(6) ? make(d - 1) : 't'); return e; };
    \\document.body.innerHTML = ''; const form = about === 'option' || about && next(2) ? document.body.appendChild(document.createElement('form')) : document.body, home = () => form.isConnected ? form : document.body; for (let k = 0; k < 6; k++) home().append(make(3)); for (let k = 0; k < 2; k++) { const host = document.createElement('div'); document.body.append(host); const r = host.attachShadow({ mode: 'open' }); r.append(make(2), document.createElement('slot')); r.lastChild.append(make(1)); if (k) host.append(make(1)); const s = document.createElement('style'); s.textContent = text(); r.append(s); roots.push(r); }
    \\const some = () => { const own = about && next(4) ? all().filter((e) => e.localName === kind) : []; return one(own.length ? own : all()); };
    \\globalThis.step = () => { const e = some(), into = one([home(), one(roots), one(all()), one(all())]); try { switch (next(about ? 14 : 9)) { case 0: case 1: into.insertBefore(make(next(3)), one([null, into.firstChild])); break; case 2: case 3: e.remove(); break; case 4: case 5: into.insertBefore(e, one([null, into.firstChild])); break;
    \\  default: set(e); break; case 8: if (e.firstChild?.nodeType === 3) e.firstChild.data = one(['', 'v', 'w']); else e.append('t'); break; } } catch (x) { if (x.name !== 'HierarchyRequestError') throw x; } if (all().length < 12) home().append(make(3)); };
    \\globalThis.rules = () => [document, ...roots].map((r) => r.querySelector('style').textContent).join(' | ') + '\n' + document.body.innerHTML; read(); }
;

fn asMadeAnew() !void {
    try heldAgainstNew(&.{ "", "", "validity", "", "validity" });
}

fn groupsAsMadeAnew() !void {
    try heldAgainstNew(&.{ "radio", "option", "radio", "details", "radio" });
}

/// One random page for each of `kinds`: `random_page`'s `about`. Each run has others: more than fifteen hundred a day for each test.
fn heldAgainstNew(kinds: []const []const u8) !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x1408);
    for (kinds) |about| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}, of {s}\n", .{ seed, if (about.len == 0) "all kinds" else about });
        const page = try helpers.Page.open();
        defer page.close();
        var number: [16]u8 = undefined;
        const seeded = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(seeded);
        const script = try std.mem.replaceOwned(u8, a, seeded, "@ABOUT@", about);
        defer a.free(script);
        try page.run(script);
        for (0..30) |round| {
            try page.run("for (let i = 0; i < 2; i++) step();");
            var what: [64]u8 = undefined;
            if (try styles_oracle.staleStyles(page.browser.current_context.?.document_instance.?, &.{null}, &.{}, try std.fmt.bufPrint(&what, "a random page of seed {d}, round {d}", .{ seed, round })) == 0) continue;
            const said = try page.evaluate("rules()");
            defer a.free(said);
            std.debug.print("its rules and its page: {s}\n", .{said});
            return error.StaleStyle;
        }
    }
}

test "on random pages of forms and slots every style is the one that it is when it is made anew" {
    try helpers.onFreshThread(asMadeAnew);
}

test "on random pages of radio buttons, options and details elements each has the style of its own state, whichever way another one took it" {
    try helpers.onFreshThread(groupsAsMadeAnew);
}
