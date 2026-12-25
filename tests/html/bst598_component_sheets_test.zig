//! Lane bst598 (GitHub #1123, #1119): a shadow tree's sheets are its own.
//!
//! A page of components gives each instance a shadow tree with its own `<style>`, or with a constructed sheet that all of them adopt.
//! When one more came, the sheets of every tree of the document were made again at the next style read, each tree looked for among all
//! the others while that was done: 212 million instructions with 2,000 components there (Chrome 160: 0.72 million). And a root that had
//! adopted a sheet before its host came into the document kept none of it when a style had been read in between, for nothing told the
//! engine that the tree was there.
//!
//! Held here: whose sheets are made again, how many styles are resolved for it, and that each change of a tree's sheets, of a tree's
//! place and of the page's media gives the styles that the sheets say. A Debug build makes all sheets again each time and compares.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn engineOf(page: helpers.Page) !*dom.style.StyleEngine {
    return dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse error.NoStyleEngine;
}

/// How many times a shadow tree's sheets were made.
fn treesBuilt(page: helpers.Page) !usize {
    return ((try engineOf(page)).rare orelse return error.NoRareState).trees_built;
}

/// How many styles (elements and pseudo-elements) were resolved so far, in no order that matters.
fn stylesResolved(page: helpers.Page) u64 {
    return dom.animations.effect_stack.nextStyleSerial(page.browser.current_context.?.document_instance.?.ctx);
}

/// `make(kind, css, inner)`: a component whose shadow tree has `css`, as a sheet that it adopts or in a style element, and `inner`.
const setup =
    \\globalThis.color = (e) => getComputedStyle(e).color;
    \\globalThis.rgb = (n) => 'rgb(' + n + ', 0, 0)';
    \\globalThis.sheet = (text) => { const s = new CSSStyleSheet(); s.replaceSync(text); return s; };
    \\globalThis.make = (kind, text, inner = '<p>text</p>') => {
    \\  const host = document.createElement('div'), root = host.attachShadow({ mode: 'open' });
    \\  if (kind === 'adopt') { root.adoptedStyleSheets = [typeof text === 'string' ? sheet(text) : text]; root.innerHTML = inner; }
    \\  else if (kind === 'style') root.innerHTML = '<style>' + text + '</style>' + inner;
    \\  else root.innerHTML = inner;
    \\  return host;
    \\};
    \\globalThis.p = (host) => host.shadowRoot.querySelector('p');
    \\globalThis.is = (what, got, want) => { if (got !== want) throw new Error(what + ': ' + got + ', not ' + want); };
    \\document.head.innerHTML = '<style>div { display: block } p { color: rgb(200, 0, 0) } .doc { margin: 1px }</style>';
    \\document.body.innerHTML = '<main id="main"></main><section id="rest">' + '<div class="doc"><p>text</p></div>'.repeat(60) + '</section>';
    \\globalThis.main = document.getElementById('main');
    \\globalThis.shared = sheet('p { color: rgb(1, 0, 0) } .a { margin: 2px }');
    \\for (let i = 0; i < 40; i++) main.append(make('adopt', shared), make('style', 'p { color: rgb(2, 0, 0) } .a { margin: 2px }'), make('none'));
    \\is('the first', color(p(main.firstChild)), rgb(1)); is('the second', color(p(main.children[1])), rgb(2)); is('the third', color(p(main.children[2])), 'rgb(0, 0, 0)');
    \\for (const e of document.querySelectorAll('*')) color(e);
;

/// `source` with names of its own. (`Page.run` prints one that fails after the
/// reason, and the launcher shows the last lines.)
fn step(page: helpers.Page, comptime source: []const u8) !void {
    const context = page.browser.current_context orelse return error.NoPage;
    try context.runScript("{\n" ++ source ++ "\n}");
}

fn oneMore() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    inline for (.{ .{ "adopt", "shared", 1 }, .{ "adopt", "'p { color: rgb(3, 0, 0) }'", 3 }, .{ "style", "'p { color: rgb(4, 0, 0) }'", 4 } }) |kind| {
        const trees = try treesBuilt(page);
        const styles = stylesResolved(page);
        try page.run(std.fmt.comptimePrint(
            \\for (let i = 0; i < 10; i++) {{
            \\  const e = make('{s}', {s});
            \\  main.append(e); is('put in', color(p(e)), rgb({d}));
            \\  e.remove(); is('the others', color(p(main.firstChild)), rgb(1));
            \\}}
            \\for (const e of document.querySelectorAll('*')) color(e);
        , kind));
        const made = try treesBuilt(page) - trees;
        const resolved = stylesResolved(page) - styles;
        // The tree that came, and nothing where one left: 120 others are there. A component is a host, a style element and a p.
        if (made > 20 or resolved > 200) std.debug.print("{s}: {d} trees' sheets made, {d} styles resolved\n", .{ kind[0], made, resolved });
        try testing.expect(made <= 20);
        try testing.expect(resolved <= 200);
    }
}

test "bst598 component sheets: a component that comes or goes has its own tree's sheets made, and its own styles resolved" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try helpers.onFreshThread(oneMore);
}

fn placeOfATree() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    inline for (.{ "adopt", "style" }) |kind| {
        try page.run("globalThis.kind = '" ++ kind ++ "';");
        try step(page,
            \\  // Made, a style read, and then put in; taken out, a style read, and put in again.
            \\  const e = make(kind, 'p { color: rgb(5, 0, 0) } :host { margin: 5px }'); color(document.body); main.append(e);
            \\  is(kind + ' put in after a read', color(p(e)), rgb(5)); is(kind + ' host', getComputedStyle(e).marginTop, '5px');
            \\  e.remove(); color(document.body); is(kind + ' out', color(p(e)), ''); document.body.prepend(e); is(kind + ' put in again', color(p(e)), rgb(5));
            \\  // Below a node that comes and goes with it, and inside another component's tree.
            \\  const box = document.createElement('div'); box.append(e); color(document.body); main.prepend(box); is(kind + ' in a box', color(p(e)), rgb(5));
            \\  const outer = make('style', 'p { color: rgb(6, 0, 0) } div { color: rgb(7, 0, 0) }', '<p>text</p><div class="in"></div>'); main.append(outer);
            \\  outer.shadowRoot.querySelector('.in').append(box); is(kind + ' in a tree', color(p(e)), rgb(5)); is(kind + ' its host', color(e), rgb(7)); is('the outer', color(p(outer)), rgb(6));
            \\  outer.remove(); color(document.body); main.append(outer); is(kind + ' with the outer', color(p(e)), rgb(5)); is('the outer again', color(p(outer)), rgb(6));
            \\  main.append(box); outer.remove(); is(kind + ' without the outer', color(p(e)), rgb(5)); is(kind + ' its host then', color(e), 'rgb(0, 0, 0)');
            \\  if (main.moveBefore) { main.moveBefore(box, main.firstChild); is(kind + ' moved', color(p(e)), rgb(5)); }
            \\  // Another document has no part of a sheet that this one's constructor made, and all of a style element's.
            \\  const frame = document.body.appendChild(document.createElement('iframe')), other = frame.contentDocument;
            \\  other.body.append(e); const there = frame.contentWindow.getComputedStyle(p(e)).color;
            \\  is(kind + ' in another document', there, kind === 'adopt' ? 'rgb(0, 0, 0)' : rgb(5)); is(kind + ' its list', e.shadowRoot.adoptedStyleSheets.length, 0);
            \\  color(document.body); main.append(e); is(kind + ' back', color(p(e)), kind === 'adopt' ? 'rgb(0, 0, 0)' : rgb(5));
            \\  if (kind === 'adopt') {
            \\    // A template's contents are in a document of their own, which lets a tree keep its sheets; and a list that is emptied outside is empty inside.
            \\    const t = document.createElement('template'); e.shadowRoot.adoptedStyleSheets = [shared]; is('shared', color(p(e)), rgb(1)); t.content.append(e); color(document.body); main.append(e); is('through a template', color(p(e)), rgb(1));
            \\    e.remove(); e.shadowRoot.adoptedStyleSheets = []; color(document.body); main.append(e); is('emptied outside', color(p(e)), 'rgb(0, 0, 0)');
            \\    const inner = make('adopt', shared), around = make('adopt', 'p { color: rgb(15, 0, 0) }'); around.shadowRoot.append(inner); color(document.body); main.append(around); is('two at once', color(p(inner)) + color(p(around)), rgb(1) + rgb(15));
            \\    around.remove(); color(document.body); inner.remove(); main.append(inner); is('the inner alone', color(p(inner)), rgb(1)); inner.remove();
            \\  }
            \\  e.shadowRoot.adoptedStyleSheets = [sheet('p { color: rgb(8, 0, 0) }')]; is(kind + ' adopts there', color(p(e)), rgb(8));
            \\  frame.remove(); e.remove(); box.remove();
            \\for (let i = 0; i < main.children.length; i++) is('component ' + i, color(p(main.children[i])), i % 3 === 0 ? rgb(1) : i % 3 === 1 ? rgb(2) : 'rgb(0, 0, 0)');
        );
    }
    // Many that go for good, some while the engine knows of a change of theirs, and new ones where they were.
    try step(page,
        \\for (let round = 0; round < 6; round++) {
        \\  const some = Array.from({ length: 40 }, (_, i) => make(i & 1 ? 'adopt' : 'style', 'p { color: rgb(' + (10 + i) + ', 0, 0) }'));
        \\  main.append(...some); if (round & 1) color(p(some[3])); for (const e of some) e.remove(); some.length = 0; if (round & 2) color(document.body);
        \\  collectNow();
        \\  const e = make('adopt', 'p { color: rgb(9, 0, 0) }'), f = make('style', 'p { color: rgb(19, 0, 0) }'); main.append(e, f); is('after a collection', color(p(e)) + color(p(f)), rgb(9) + rgb(19)); e.remove(); f.remove();
        \\}
        \\for (let i = 0; i < main.children.length; i++) is('component ' + i, color(p(main.children[i])), i % 3 === 0 ? rgb(1) : i % 3 === 1 ? rgb(2) : 'rgb(0, 0, 0)');
    );
}

test "bst598 component sheets: a tree has its sheets wherever its host goes, whenever a style was read" {
    try helpers.onFreshThread(placeOfATree);
}

fn changesOfSheets() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try step(page,
        \\// A tree's own list: more sheets, another order, one out, the same twice.
        \\const e = main.children[0], root = e.shadowRoot, a = sheet('p { color: rgb(11, 0, 0) }'), b = sheet('p { color: rgb(12, 0, 0) }');
        \\root.adoptedStyleSheets = [a, b]; is('a, b', color(p(e)), rgb(12)); root.adoptedStyleSheets = [b, a]; is('b, a', color(p(e)), rgb(11));
        \\root.adoptedStyleSheets.push(b); is('b, a, b', color(p(e)), rgb(12)); root.adoptedStyleSheets.pop(); is('popped', color(p(e)), rgb(11));
        \\root.adoptedStyleSheets = []; is('none', color(p(e)), 'rgb(0, 0, 0)'); root.adoptedStyleSheets = [shared]; is('shared', color(p(e)), rgb(1));
        \\// Two that share a sheet: an edit of it, and its flag, reach both.
        \\const two = [main.children[3], main.children[6]]; for (const t of two) t.shadowRoot.adoptedStyleSheets = [a];
        \\is('two', two.map((t) => color(p(t))).join(), [rgb(11), rgb(11)].join());
        \\a.replaceSync('p { color: rgb(13, 0, 0) }'); is('two, edited', two.map((t) => color(p(t))).join(), [rgb(13), rgb(13)].join());
        \\a.insertRule('p { color: rgb(14, 0, 0) }', 1); is('two, a rule more', two.map((t) => color(p(t))).join(), [rgb(14), rgb(14)].join());
        \\a.disabled = true; is('two, off', two.map((t) => color(p(t))).join(), ['rgb(0, 0, 0)', 'rgb(0, 0, 0)'].join());
        \\main.append(make('adopt', a)); is('one more, off', color(p(main.lastChild)), 'rgb(0, 0, 0)'); a.disabled = false;
        \\is('on again', [...two, main.lastChild].map((t) => color(p(t))).join(), [rgb(14), rgb(14), rgb(14)].join()); main.lastChild.remove();
        \\for (const t of two) t.shadowRoot.adoptedStyleSheets = [shared];
    );
    try step(page,
        \\// A style element's text, flag and media, one more before and after it, its place in the tree, and its place in another tree.
        \\const e = main.children[1], root = e.shadowRoot, own = root.querySelector('style'), style = (text) => Object.assign(document.createElement('style'), { textContent: text });
        \\own.textContent = 'p { color: rgb(21, 0, 0) }'; is('text', color(p(e)), rgb(21)); own.sheet.insertRule('p { color: rgb(22, 0, 0) }', 1); is('rule', color(p(e)), rgb(22));
        \\own.sheet.cssRules[1].style.color = 'rgb(23, 0, 0)'; is('value', color(p(e)), rgb(23)); own.sheet.disabled = true; is('off', color(p(e)), 'rgb(0, 0, 0)'); own.sheet.disabled = false; is('on', color(p(e)), rgb(23));
        \\own.media = 'print'; is('print', color(p(e)), 'rgb(0, 0, 0)'); own.media = 'all'; is('all', color(p(e)), rgb(23));
        \\const more = style('p { color: rgb(24, 0, 0) }'); root.prepend(more); is('before', color(p(e)), rgb(23)); root.append(more); is('after', color(p(e)), rgb(24)); more.remove(); is('gone', color(p(e)), rgb(23));
        \\if (root.moveBefore) { root.append(more); root.moveBefore(more, own); is('moved before', color(p(e)), rgb(23)); root.moveBefore(own, more); is('moved back', color(p(e)), rgb(24)); more.remove(); }
        \\// Another tree has a sheet made of its text, without the edits.
        \\const f = main.children[4]; f.shadowRoot.append(own); is('its old tree', color(p(e)), 'rgb(0, 0, 0)'); is('its new tree', color(p(f)), rgb(21));
        \\document.head.append(own); is('the document', color(document.querySelector('#rest p')), rgb(21)); is('no tree', color(p(e)) + color(p(f)), 'rgb(0, 0, 0)' + rgb(2));
        \\root.append(own); is('home', color(p(e)), rgb(21)); is('the document has none', color(document.querySelector('#rest p')), rgb(200)); own.textContent = 'p { color: rgb(2, 0, 0) }';
        \\// Both kinds in one tree: what is adopted comes last.
        \\root.adoptedStyleSheets = [sheet('p { color: rgb(25, 0, 0) }')]; is('adopted last', color(p(e)), rgb(25)); own.sheet.insertRule('p { color: rgb(26, 0, 0) !important }', 1); is('important', color(p(e)), rgb(26));
        \\root.adoptedStyleSheets = []; own.textContent = 'p { color: rgb(2, 0, 0) }'; is('as before', color(p(e)), rgb(2));
    );
    try step(page,
        \\// Layers, a scope, a custom property that is registered, faces and keyframes, each in one tree.
        \\const layers = make('style', '@layer x, y; @layer y { p { color: rgb(31, 0, 0) } } @layer x { p { color: rgb(32, 0, 0) } }'); main.append(layers); is('layers', color(p(layers)), rgb(31));
        \\layers.shadowRoot.prepend(Object.assign(document.createElement('style'), { textContent: '@layer y, x;' })); is('layers turned', color(p(layers)), rgb(32));
        \\layers.shadowRoot.adoptedStyleSheets = [sheet('@layer x { p { color: rgb(33, 0, 0) } } @layer y { p { color: rgb(34, 0, 0) } }')]; is('layers of three sheets', color(p(layers)), rgb(33));
        \\layers.remove(); color(document.body); main.append(layers); is('layers again', color(p(layers)), rgb(33)); layers.remove();
        \\const scoped = make('adopt', '@scope (.s) to (.t) { p { color: rgb(35, 0, 0) } }', '<div class="s"><p>text</p><div class="t"><p>text</p></div></div>'); main.append(scoped);
        \\is('scope', [...scoped.shadowRoot.querySelectorAll('p')].map(color).join(), rgb(35) + ',rgb(0, 0, 0)'); scoped.remove();
        \\const registers = make('adopt', '@property --bst598-length { syntax: "<length>"; inherits: false; initial-value: 7px } p { margin: var(--bst598-length) }'); main.append(registers);
        \\is('registered', getComputedStyle(p(registers)).marginTop, '7px'); is('for all', getComputedStyle(main).getPropertyValue('--bst598-length'), '7px'); registers.remove();
        \\is('registered no more', getComputedStyle(main).getPropertyValue('--bst598-length'), ''); color(document.body); main.append(registers); is('registered again', getComputedStyle(p(registers)).marginTop, '7px'); registers.remove();
        \\const slotted = make('style', '::slotted(b) { color: rgb(36, 0, 0) } :host(.on) { color: rgb(37, 0, 0) } :host .q { color: rgb(38, 0, 0) }', '<slot></slot><i class="q">text</i><u>text</u>'), light = document.createElement('b'); slotted.append(light); main.append(slotted);
        \\is('slotted', color(light), rgb(36)); is('host off', color(slotted.shadowRoot.querySelector('u')), 'rgb(0, 0, 0)'); slotted.className = 'on'; is('host on', color(slotted.shadowRoot.querySelector('u')), rgb(37)); is('below the host', color(slotted.shadowRoot.querySelector('i')), rgb(38));
        \\slotted.shadowRoot.querySelector('style').remove(); is('without', color(light) + color(slotted), 'rgb(0, 0, 0)rgb(0, 0, 0)'); slotted.remove();
        \\for (let i = 0; i < main.children.length; i++) is('component ' + i, color(p(main.children[i])), i % 3 === 0 ? rgb(1) : i % 3 === 1 ? rgb(2) : 'rgb(0, 0, 0)');
    );
    // Sheets in another order, one of them edited since the last build: what it was is asked no more. So for the document's and for a tree's.
    try step(page,
        \\const e = main.children[0], one = sheet('.x1 { top: 1px } @media (min-width: 1px) { p::before { top: 1px } }'), two = sheet('.x2 { top: 2px }');
        \\for (const owner of [document, e.shadowRoot]) {
        \\  owner.adoptedStyleSheets = [one, two, shared]; is('three', color(p(e)), rgb(1)); one.insertRule('.x3 { top: 0 }', 0); owner.adoptedStyleSheets = [two, one, shared]; is('turned', color(p(e)), rgb(1));
        \\  two.deleteRule(0); owner.adoptedStyleSheets = owner === document ? [] : [shared]; is('one', color(p(e)), rgb(1)); two.insertRule('.x2 { top: 2px }', 0);
        \\}
    );
    // A class of the page's own that no sheet knew when it was read, changed while a tree's sheets are others.
    try step(page,
        \\document.head.firstChild.sheet.insertRule('.late { color: rgb(41, 0, 0) }', 0); const first = document.querySelector('#rest div'); is('before', color(first), 'rgb(0, 0, 0)');
        \\const e = make('adopt', '.late { color: rgb(42, 0, 0) } .late + p { color: rgb(43, 0, 0) }', '<i>text</i><p>text</p>'); main.append(e); first.className = 'late'; is('while another tree changed', color(first), rgb(41)); is('that tree', color(p(e)), 'rgb(0, 0, 0)');
        \\e.shadowRoot.firstChild.className = 'late'; is('in it', color(e.shadowRoot.firstChild) + color(p(e)), rgb(42) + rgb(43));
        \\e.shadowRoot.adoptedStyleSheets = [sheet('.later + p { color: rgb(44, 0, 0) }')]; e.shadowRoot.firstChild.className = 'later'; is('a name that came with the sheet', color(p(e)), rgb(44)); e.remove();
    );
}

test "bst598 component sheets: a tree's sheets are added, edited, turned off and moved, and every other tree's stay" {
    try helpers.onFreshThread(changesOfSheets);
}

fn importsAndMedia() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    // An import inside a tree comes later, and the tree's own rules stand over it.
    try step(page,
        \\globalThis.imports = make('style', '@import url("data:text/css,p { color: rgb(51, 0, 0) } .a { margin: 3px }"); .a { margin: 4px }', '<p class="a">text</p>');
        \\main.append(imports); color(p(imports));
    );
    try page.settle();
    try step(page,
        \\is('import', color(p(imports)), rgb(51)); is('over it', getComputedStyle(p(imports)).marginTop, '4px');
        \\const e = make('adopt', 'p { color: rgb(52, 0, 0) }'); main.append(e); is('beside it', color(p(e)), rgb(52)); e.remove(); is('still', color(p(imports)), rgb(51));
        \\imports.remove(); color(document.body); is('the first', color(p(main.firstChild)), rgb(1));
    );
    // The page's size is other: every tree's sheets are asked again, and a tree that comes then has them by the new one.
    const tab = page.browser.hostTraversableId() orelse return error.NoTab;
    try browser_mod.viewport.setWindowBounds(page.browser.scope, tab, .{ .width = 1000, .height = 600 });
    try step(page,
        \\globalThis.narrow = '@media (max-width: 400px) { p { color: rgb(53, 0, 0) } }';
        \\globalThis.sized = [make('adopt', narrow), make('style', narrow), make('style', 'p { color: rgb(54, 0, 0) }')]; sized[2].shadowRoot.querySelector('style').media = '(max-width: 400px)';
        \\main.append(...sized); is('wide', sized.map((e) => color(p(e))).join(), ['rgb(0, 0, 0)', 'rgb(0, 0, 0)', 'rgb(0, 0, 0)'].join());
    );
    try browser_mod.viewport.setWindowBounds(page.browser.scope, tab, .{ .width = 300, .height = 600 });
    try step(page,
        \\is('narrow', sized.map((e) => color(p(e))).join(), [rgb(53), rgb(53), rgb(54)].join()); const e = make('adopt', narrow); main.append(e); is('one that comes', color(p(e)), rgb(53));
        \\is('the others', color(p(main.children[0])) + color(p(main.children[1])), rgb(1) + rgb(2)); e.remove();
    );
    try browser_mod.viewport.setWindowBounds(page.browser.scope, tab, .{ .width = 1000, .height = 600 });
    try step(page,
        \\const e = make('style', narrow); main.append(e); is('wide again', [...sized, e].map((x) => color(p(x))).join(), Array(4).fill('rgb(0, 0, 0)').join());
        \\for (const x of [...sized, e]) x.remove();
        \\for (let i = 0; i < main.children.length; i++) is('component ' + i, color(p(main.children[i])), i % 3 === 0 ? rgb(1) : i % 3 === 1 ? rgb(2) : 'rgb(0, 0, 0)');
    );
}

test "bst598 component sheets: an import comes into one tree, and the media are asked of all" {
    try helpers.onFreshThread(importsAndMedia);
}

fn measured() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run("globalThis.tall = (n) => sheet('p { height: ' + n + 'px; margin: 0 }'); globalThis.shape = tall(33); main.style.padding = '1px'; globalThis.high = main.offsetHeight;");
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const bp = html.platform_state.of(realm) orelse return error.NoBrowserPlatform;
    const whole = platform.adapter.layoutFullPasses(bp);
    const passes = platform.adapter.layoutPasses(bp);
    const checked = platform.adapter.layoutVerifications(bp);
    inline for (.{ .{ "adopt", "shape" }, .{ "adopt", "tall(33)" }, .{ "style", "'p { height: 33px; margin: 0 }'" } }) |kind| {
        try step(page, std.fmt.comptimePrint(
            \\for (let i = 0; i < 5; i++) {{
            \\  const e = make('{s}', {s}); main.append(e); is('its height', e.offsetHeight, 33); is('the page', main.offsetHeight, high + 33);
            \\  e.remove(); is('the page then', main.offsetHeight, high);
            \\}}
        , kind));
    }
    try testing.expect(platform.adapter.layoutPasses(bp) >= passes + 30);
    // One that stays, whose sheets are others: the first question after it has the new boxes.
    try step(page,
        \\const e = make('adopt', shape); main.prepend(e); is('one that stays', e.offsetHeight, 33); e.shadowRoot.adoptedStyleSheets = [tall(44)]; is('other sheets', e.offsetHeight, 44); is('the page', main.offsetHeight, high + 44);
        \\e.shadowRoot.adoptedStyleSheets.push(tall(55)); is('one more', main.offsetHeight, high + 55); const own = document.createElement('style'); own.textContent = 'p { height: 66px !important }'; e.shadowRoot.append(own); is('a style element', e.offsetHeight, 66);
        \\own.remove(); is('without it', e.offsetHeight, 55); is('without it, the page', main.offsetHeight, high + 55); e.remove(); is('the page at the end', main.offsetHeight, high);
    );
    // None of them laid out the page: 121 components, and 60 paragraphs beside them. (A Debug build lays it out beside each pass, and compares.)
    const again = platform.adapter.layoutFullPasses(bp) - whole;
    if (again != 0) std.debug.print("{d} layouts of the whole page in {d} passes\n", .{ again, platform.adapter.layoutPasses(bp) - passes });
    try testing.expectEqual(@as(u64, 0), again);
    if (builtin.mode == .debug) try testing.expect(platform.adapter.layoutVerifications(bp) >= checked + 30);
}

test "bst598 component sheets: a component that is measured lays out its own boxes, not the page's" {
    try helpers.onFreshThread(measured);
}
