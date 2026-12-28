//! Lane speedo1 (GitHub #1972): markup with a control or an image in it takes the fast fragment parser
//! (html_core.parser.fast_fragment) as other markup does, and a page cannot tell it from the parser's.
//!
//! One `<input>` in a row sent all of its markup through the tokenizer and the tree builder: what a list writes for each of its
//! rows - a checkbox, a label, a button - cost five times the same markup of other elements.
//!
//! Each sink is given markup twice: as it is, and with a comment after it, which the fast parser does not take and which goes
//! again before the two are compared. What script can read of the controls is compared too: the values, the checks, the form that
//! owns each, the names a form answers to. The forms were asked before, in a document and outside one, so an answer that is kept
//! and not dropped shows.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\globalThis.markups = [
    \\  '<li class="completed"><div class="view"><input class="toggle" type="checkbox" checked><label>Buy milk</label><button class="destroy"></button></div><input class="edit" value="Buy milk"></li>',
    \\  '<label for=a>One <input id=a name=user value="x &amp; y"></label><button name=go value=1>Go <b>now</b></button>',
    \\  '<input type=radio name=r value=1 checked><input type=radio name=r value=2 checked><input type=radio name=q value=3>',
    \\  '<p><input type=hidden name=h value=secret><input type=text value=" two  words "><input type=number value=abc><input type=email value=" a@b "></p>',
    \\  '<input value=first type=checkbox><input type=text value=v TYPE=button><input type=CheckBox CHECKED>',
    \\  '<img name=photo alt="a picture"><p><img id=second width=3 height=4></p>',
    \\  '<input type=image name=pic alt=x><input name=after>',
    \\  '<button><p>block</p><ul><li>in it</ul></button><button disabled type=reset>x</button>',
    \\  '<label>outer <label>inner</label></label><a href=#><button>in a link</button></a>',
    \\  '<b><button><i>x</i></button></b>',
    \\  '<input autofocus name=f1><button autofocus>x</button>',
    \\  '<table><tr><td><input name=cell><td><button>b</button></table>',
    \\];
    \\// Of an element, all that is asked of it here.
    \\globalThis.say = (e) => [e.localName, e.type, e.value, e.defaultValue, e.checked, e.indeterminate, e.disabled, e.name, e.form && e.form.id, e.control && e.control.name, e.willValidate, e.validity && e.validity.valid, e.labels && e.labels.length, e.width, e.complete].join();
    \\globalThis.all = (root) => root.innerHTML + '|' + [...root.querySelectorAll('*')].map(say).join(';');
    \\globalThis.held = (form) => [form.length, [...form.elements].map((e) => e.name).join(), ['user', 'r', 'h', 'photo', 'pic', 'cell', 'after'].map((n) => { const v = form[n]; return v === undefined ? '-' : v.length > 1 && !v.localName ? [...v].map((e) => e.value).join('+') : v.localName; }).join(), form.elements.r instanceof RadioNodeList ? form.elements.r.value : ''].join('|');
    \\globalThis.sinks = {
    \\  innerHTML: (box, m) => { box.innerHTML = m; },
    \\  outerHTML: (box, m) => { box.append(document.createElement('i')); box.lastChild.outerHTML = m; },
    \\  insertAdjacentHTML: (box, m) => { box.insertAdjacentHTML('beforeend', m); },
    \\  afterbegin: (box, m) => { box.insertAdjacentHTML('afterbegin', m); },
    \\  createContextualFragment: (box, m) => { const range = document.createRange(); range.selectNodeContents(box); box.append(range.createContextualFragment(m)); },
    \\  template: (box, m) => { const t = document.createElement('template'); t.innerHTML = m; box.append(t.content.cloneNode(true)); },
    \\};
    \\// The place a sink writes in: a form that was asked what it holds, with a control and a checked radio button of its own.
    \\globalThis.place = (where) => {
    \\  const form = document.createElement('form');
    \\  form.id = 'f';
    \\  form.innerHTML = '<fieldset name=set></fieldset><!---->';
    \\  form.append(Object.assign(document.createElement('input'), { type: 'radio', name: 'r', value: 'own' }), document.createElement('div'));
    \\  form.querySelector('input').checked = true;
    \\  if (where === 'document') document.body.append(form);
    \\  if (where === 'shadow') document.body.appendChild(document.createElement('section')).attachShadow({ mode: 'open' }).append(form);
    \\  held(form);
    \\  return form;
    \\};
    \\globalThis.compare = (where) => {
    \\  const wrong = [];
    \\  for (const [name, sink] of Object.entries(sinks)) for (const m of markups) {
    \\    const answers = [m, m + '<!--->'].map((markup) => {
    \\      const form = place(where), box = form.querySelector('div');
    \\      sink(box, markup);
    \\      for (const n of [...box.childNodes]) if (n.nodeType === 8) n.remove();
    \\      const said = [held(form), all(form)];
    \\      const first = box.querySelector('input,img,button');
    \\      if (first) { first.remove(); said.push(held(form)); }
    \\      const root = form.getRootNode();
    \\      form.remove(); if (root.host) root.host.remove();
    \\      return said.join('\n');
    \\    });
    \\    if (answers[0] !== answers[1]) wrong.push(name + ' ' + m + '\n' + answers.join('\n--- with a comment\n'));
    \\  }
    \\  return wrong.length ? wrong.slice(0, 3).join('\n\n') : 'ok';
    \\};
    \\'ok'
;

test "a sink's controls are the ones the full parser makes, in a form that was asked before" {
    inline for (.{ "document", "nowhere", "shadow" }) |where| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("in {s}\n", .{where});
        try fixture.expectOk(page);
        try fixture.expectOk("compare('" ++ where ++ "')");
    }
}

test "a row with its controls is made as a list: each of its nodes is linked by a clone's own append" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk("globalThis.box = document.createElement('div'); 'ok'");
    var links: u64 = 0;
    const counting = dom.mutation.cloned_appends.overrideForTest(&links);
    defer counting.restore();
    // li, div, input, label, its text, button and the second input.
    try fixture.expectOk("box.innerHTML = markups[0]; box.firstChild ? 'ok' : 'nothing'");
    try testing.expectEqual(@as(u64, 7), links);
    // p and the two images.
    links = 0;
    try fixture.expectOk("box.innerHTML = markups[5]; box.childNodes.length === 2 ? 'ok' : 'nothing'");
    try testing.expectEqual(@as(u64, 3), links);
}

test "a radio button of a list takes the check of its group where it is inserted" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const out = [];
        \\  for (const where of ['document', 'nowhere']) {
        \\    const form = place(where), own = form.querySelector('input'), box = form.querySelector('div');
        \\    box.innerHTML = '<p>one <input type=radio name=r value=new checked></p>';
        \\    out.push(own.checked, form.elements.r.value);
        \\    box.innerHTML = '<input type=radio name=r value=again>';
        \\    out.push(form.elements.r.value);
        \\    form.remove();
        \\  }
        \\  const said = out.join();
        \\  return said === 'false,new,,false,new,' ? 'ok' : said;
        \\})()
    );
}

test "a document's controls are what its markup says, with a form and without one" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // One read is made of each document that is parsed, or written: the one of a run, and the one of its tokens, which an observer
    // of the page's insertions has it hear one by one.
    try fixture.expectOk(
        \\(() => {
        \\  const wrong = [], rows = markups.concat(['<input type=radio name=z checked value=1><p><input type=radio name=z checked value=2></p>', '<label><input type=checkbox checked> x</label><button form=late>b</button><form id=late></form>']);
        \\  const written = (markup, hear) => {
        \\    const frame = document.body.appendChild(document.createElement('iframe')), d = frame.contentDocument;
        \\    d.open(); d.write('<!doctype html><body>');
        \\    const observer = new MutationObserver(() => {});
        \\    if (hear) observer.observe(d, { childList: true, subtree: true });
        \\    d.write(markup); d.close(); observer.disconnect();
        \\    const said = all(d.body); frame.remove(); return said;
        \\  };
        \\  for (const m of rows) for (const markup of [m, '<form id=f>' + m + '</form>' + m, '<template><form>' + m + '</form></template>' + m]) {
        \\    const parsed = all(new DOMParser().parseFromString('<!doctype html><body>' + markup, 'text/html').body), answers = [written(markup, true), written(markup, false)];
        \\    if (answers[0] !== answers[1]) wrong.push('written ' + markup + '\n' + answers.join('\n'));
        \\    // (A document with no window loads no image, and says so.)
        \\    if (!/<img|type=image/.test(markup) && parsed !== answers[0]) wrong.push('parsed ' + markup + '\n' + parsed + '\n' + answers[0]);
        \\  }
        \\  return wrong.length ? wrong.slice(0, 2).join('\n\n') : 'ok';
        \\})()
    );
}

test "a list's image starts its request, and its load is heard" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // The state of a request that was not made is "unavailable", which is complete; one that was started is not.
    try fixture.expectOk(
        \\(() => {
        \\  const box = document.createElement('div'), said = [];
        \\  for (const m of ['<img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=">', '<img>', '<img src="">', '<img srcset="data:, 2x">']) {
        \\    box.innerHTML = m; const quick = box.firstChild.complete;
        \\    box.innerHTML = m + '<!---->'; const slow = box.firstChild.complete;
        \\    said.push(quick === slow, box.firstChild.currentSrc);
        \\  }
        \\  return said.join() === 'true,,true,,true,,true,' ? 'ok' : said.join();
        \\})()
    );
}
