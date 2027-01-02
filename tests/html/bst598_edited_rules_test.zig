//! Lane bst598 (GitHub #1136): a rule that script inserts, deletes or writes to restyles what it names, and nothing else.
//!
//! Libraries that write CSS from script insert each rule into one sheet, often between two reads of a size. A sheet with other
//! contents than the last build saw made every style of the page anew, and the whole page was laid out again: 45.7 million
//! instructions with 1,000 rows there, where Chrome 160 takes 4.5 million.
//!
//! Held here: how many styles are resolved for a rule that comes, goes or has other declarations, in the document and in a shadow
//! tree, that no such change lays the page out as a whole, and that after any of them, in any order, every style is the one that a
//! page read for the first time has.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const own_seeds = @import("own_seeds.zig");

fn documentOf(page: helpers.Page) !*runtime.Instance {
    return page.browser.current_context.?.document_instance orelse error.NoDocument;
}

/// How many styles (elements and pseudo-elements) were resolved so far, in no order that matters.
fn stylesResolved(page: helpers.Page) !u64 {
    return dom.animations.effect_stack.nextStyleSerial((try documentOf(page)).ctx);
}

const setup =
    \\globalThis.color = (e, pseudo) => getComputedStyle(e, pseudo).color;
    \\globalThis.rgb = (n) => 'rgb(' + n + ', 0, 0)';
    \\globalThis.is = (what, got, want) => { if (got !== want) throw new Error(what + ': ' + got + ', not ' + want); };
    \\document.head.innerHTML = '<style>div { display: block } .row { margin: 1px } .row > b { font-weight: bold } .row i { color: rgb(4, 5, 6) }</style><style id="own">.none { color: red }</style>';
    \\document.body.innerHTML = '<main id="main">' + Array.from({ length: 200 }, (_, i) => '<div class="row r' + (i % 10) + '"><b>one</b> <i>two</i></div>').join('') + '</main><section id="after">text</section><div id="host"></div>';
    \\globalThis.main = document.getElementById('main'); globalThis.after = document.getElementById('after'); globalThis.own = document.getElementById('own').sheet;
    \\globalThis.root = document.getElementById('host').attachShadow({ mode: 'open' }); root.innerHTML = '<style>p { margin: 0 }</style>' + '<p class="line"><b>text</b></p>'.repeat(40);
    \\globalThis.inner = root.querySelector('style').sheet; globalThis.all = () => { for (const e of document.querySelectorAll('*')) color(e); for (const e of root.querySelectorAll('*')) color(e); };
    \\all(); all();
;

fn countOf(page: helpers.Page, comptime what: []const u8, comptime source: []const u8, most: u64) !void {
    const before = try stylesResolved(page);
    try page.run("{\n" ++ source ++ "\n}\nall();");
    const made = try stylesResolved(page) - before;
    if (made > most) std.debug.print("{s}: {d} styles resolved, {d} would do\n", .{ what, made, most });
    try testing.expect(made <= most);
}

fn counted() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    // Of 600 elements in the document and 80 in the tree. A rule that names nothing that is there; one of 20 rows, whose two children inherit from
    // them; one element's; and the head, whose style element is written to.
    try countOf(page, "a rule for nothing", "own.insertRule('.k0 { color: rgb(1, 0, 0) }', 1);", 8);
    try countOf(page, "it goes", "own.deleteRule(1);", 8);
    try countOf(page, "a rule for a tenth", "own.insertRule('.r3 { color: rgb(2, 0, 0) }', own.cssRules.length); is('its rows', color(main.children[3]), rgb(2)); is('others', color(main.children[4]), 'rgb(0, 0, 0)');", 80);
    try countOf(page, "its declarations", "own.cssRules[1].style.color = 'rgb(3, 0, 0)'; is('its rows', color(main.children[13]), rgb(3)); is('their text', color(main.children[13].firstChild), rgb(3)); own.cssRules[1].style.setProperty('height', '7px');", 160);
    try countOf(page, "it goes, and is another then", "const gone = own.cssRules[1]; own.deleteRule(1); gone.selectorText = '.other'; gone.style.color = 'red'; is('its rows', color(main.children[3]), 'rgb(0, 0, 0)');", 80);
    try countOf(page, "inside a media rule", "own.insertRule('@media (min-width: 1px) { .r4 { color: rgb(5, 0, 0) } }', 1); is('its rows', color(main.children[4]), rgb(5)); own.cssRules[1].insertRule('.r5 { color: rgb(6, 0, 0) }', 0); is('the other rows', color(main.children[5]), rgb(6));", 160);
    try countOf(page, "a new element and its rule", "own.insertRule('.late { height: 9px }', 1); const e = document.createElement('div'); e.className = 'late'; main.append(e); is('its height', getComputedStyle(e).height, '9px'); e.remove(); own.deleteRule(1);", 12);
    try countOf(page, "a rule of a tree", "inner.insertRule('.line > b { color: rgb(7, 0, 0) }', 1); is('in the tree', color(root.querySelector('b')), rgb(7)); is('out of it', color(main.children[0].firstChild), 'rgb(0, 0, 0)');", 100);
    try countOf(page, "it goes", "inner.deleteRule(1); is('in the tree', color(root.querySelector('b')), 'rgb(0, 0, 0)');", 100);
    // The host of a tree, and what is in its slots, a slot of a tree around it among them.
    try page.run("root.innerHTML = '<style>:host { color: rgb(20, 0, 0) }</style><div class=\"in\"><b>text</b></div>' + '<p class=\"line\"><b>text</b></p>'.repeat(40); const box = root.querySelector('.in'), deep = box.attachShadow({ mode: 'open' }); deep.innerHTML = '<style>::slotted(b) { color: rgb(21, 0, 0) }</style><slot></slot>' + '<i>text</i>'.repeat(40); globalThis.host = document.getElementById('host'); globalThis.inner = root.styleSheets[0]; globalThis.deepest = deep.styleSheets[0]; globalThis.given = document.createElement('b'); host.append(given); box.append(document.createElement('slot')); globalThis.elements2 = () => { for (const e of deep.querySelectorAll('*')) color(e); all(); }; elements2(); elements2(); is('the host', color(host), rgb(20)); is('through two slots', color(given), rgb(21));");
    try countOf(page, "a rule for the host", "inner.insertRule(':host { font-style: italic }', 1); is('the host', getComputedStyle(host).fontStyle, 'italic'); elements2();", 200);
    try countOf(page, "a rule of a tree's own element", "inner.insertRule('.in { left: 1px }', 1); is('it', getComputedStyle(root.querySelector('.in')).left, '1px'); elements2();", 60);
    try countOf(page, "a rule for what is in the slots", "deepest.insertRule('::slotted(b) { left: 2px }', 1); is('through two slots', getComputedStyle(given).left, '2px'); is('its own child', getComputedStyle(root.querySelector('.in > b')).left, '2px'); elements2(); deepest.deleteRule(1); is('and not', getComputedStyle(given).left, 'auto'); elements2();", 60);
    // Two sheets of a tree change places, and one brings a layer before the other's.
    try page.run("const s = (t) => { const x = new CSSStyleSheet(); x.replaceSync(t); return x; }, a = s('.line { color: rgb(22, 0, 0) }'), b = s('.line { color: rgb(23, 0, 0) }'), line = root.querySelector('.line'); root.adoptedStyleSheets = [a, b]; is('b', color(line), rgb(23)); root.adoptedStyleSheets = [b, a]; is('a', color(line), rgb(22)); const x = s('@layer x { .line { color: rgb(24, 0, 0) } }'), y = s('@layer y { .line { color: rgb(25, 0, 0) } }'); root.adoptedStyleSheets = [x, y]; is('y', color(line), rgb(25)); root.adoptedStyleSheets = [s('@layer y;'), x, y]; is('x', color(line), rgb(24)); root.adoptedStyleSheets = [];");
    // What reaches further is every style's, as before.
    try page.run("own.insertRule('@property --bst598 { syntax: \"<length>\"; inherits: false; initial-value: 7px }', 1); is('registered', getComputedStyle(after).getPropertyValue('--bst598'), '7px'); own.deleteRule(1); is('no more', getComputedStyle(after).getPropertyValue('--bst598'), '');");
    try page.run("own.insertRule('.r1 { color: rgb(8, 0, 0) }', 1); is('r1', color(main.children[1]), rgb(8)); own.cssRules[1].selectorText = '.r2'; is('r1 then', color(main.children[1]), 'rgb(0, 0, 0)'); is('r2', color(main.children[2]), rgb(8)); own.deleteRule(1);");
    try page.run("own.insertRule('* { letter-spacing: 1px }', 1); is('all', getComputedStyle(after).letterSpacing, '1px'); own.deleteRule(1); is('none', getComputedStyle(after).letterSpacing, 'normal');");
    // The first of many: every rule behind it has another place in the sheet, and none another among the others.
    try page.run("document.getElementById('own').textContent = Array.from({ length: 1000 }, (_, i) => '.row.m' + i + ' { margin: ' + (i % 9) + 'px }').join(''); globalThis.many = document.getElementById('own').sheet; main.children[7].classList.add('m7', 'm500'); all(); is('the last of two', getComputedStyle(main.children[7]).marginTop, '5px');");
    try countOf(page, "before a thousand", "many.insertRule('.m500 { color: rgb(9, 0, 0); margin: 8px }', 0); is('its colour', color(main.children[7]), rgb(9)); is('the last of two still', getComputedStyle(main.children[7]).marginTop, '5px'); is('a thousand and one', many.cssRules.length, 1001);", 10);
    // Names and states that no rule had: a rule that brings the first makes no other element's style anew, and is heard of from then on.
    try countOf(page, "the first of a name", "many.insertRule('.r6[data-x] { color: rgb(10, 0, 0) }', 0); many.insertRule('.r6[data-x] + .r7 { color: rgb(11, 0, 0) }', 0);", 170);
    try countOf(page, "the name itself", "main.children[16].setAttribute('data-x', ''); is('it has it', color(main.children[16]), rgb(10)); is('the next', color(main.children[17]), rgb(11)); main.children[16].removeAttribute('data-x'); is('it has not', color(main.children[16]), 'rgb(0, 0, 0)');", 30);
    try countOf(page, "the first of a state", "many.insertRule('.r8:checked, .r8:hover { color: rgb(12, 0, 0) }', 0);", 80);
}

test "bst598 edited rules: a rule that comes, goes or is written to has the elements that it names resolved" {
    try helpers.onFreshThread(counted);
}

/// A rule goes in, then the element that it is for, and both stay: what CSS-in-JS libraries do for each new component. Nothing else changed since the
/// page's styles were read, so nobody has asked yet what the sheets' selectors name.
fn staying() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try countOf(page, "five rules, each with its element", "for (let i = 0; i < 5; i++) { own.insertRule('.stay' + i + ' { height: 9px }', 1); const e = document.createElement('div'); e.className = 'stay' + i; main.append(e); is('its height', getComputedStyle(e).height, '9px'); }", 30);
    const tree = try helpers.Page.open();
    defer tree.close();
    try tree.run(setup);
    // (Not a child of the root itself: whichever comes there has all of its children made anew.)
    try countOf(tree, "five of a tree", "for (let i = 0; i < 5; i++) { inner.insertRule('.stay' + i + ' { height: 9px; display: block }', 1); const e = document.createElement('i'); e.className = 'stay' + i; root.querySelector('p').append(e); is('its height', getComputedStyle(e).height, '9px'); }", 30);
}

test "bst598 edited rules: a rule and the element that it is for come one after another, and no other element is resolved" {
    try helpers.onFreshThread(staying);
}

fn measured() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run("globalThis.high = main.offsetHeight; globalThis.top0 = after.offsetTop;");
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const bp = html.platform_state.of(realm) orelse return error.NoBrowserPlatform;
    const whole = platform.adapter.layoutFullPasses(bp);
    const passes = platform.adapter.layoutPasses(bp);
    try page.run(
        \\for (let i = 0; i < 5; i++) {
        \\  own.insertRule('.k' + i + ' { height: 20px; margin: 0 }', 1); is('nothing named', main.offsetHeight, high); const e = document.createElement('div'); e.className = 'k' + i; main.append(e); is('its height', e.offsetHeight, 20);
        \\  own.cssRules[1].style.height = '30px'; is('another height', e.offsetHeight, 30); is('below it', after.offsetTop > top0, true); own.deleteRule(1); is('none', e.offsetHeight, 0); e.remove(); is('the page then', main.offsetHeight, high);
        \\  inner.insertRule('.line { height: 21px }', 1); is('in the tree', root.querySelector('p').offsetHeight, 21); inner.deleteRule(1);
        \\}
    );
    const again = platform.adapter.layoutFullPasses(bp) - whole;
    if (again != 0) std.debug.print("{d} layouts of the whole page in {d} passes\n", .{ again, platform.adapter.layoutPasses(bp) - passes });
    try testing.expectEqual(@as(u64, 0), again);
}

/// `staying`, measured.
fn stayingMeasured() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    try page.run("main.style.padding = '1px'; globalThis.high = main.offsetHeight;");
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const bp = html.platform_state.of(realm) orelse return error.NoBrowserPlatform;
    const whole = platform.adapter.layoutFullPasses(bp);
    try page.run("for (let i = 1; i < 6; i++) { own.insertRule('.stay' + i + ' { height: 20px }', 1); const e = document.createElement('div'); e.className = 'stay' + i; main.append(e); is('its height', e.offsetHeight, 20); is('the page', main.offsetHeight, high + 20 * i); }");
    try testing.expectEqual(@as(u64, 0), platform.adapter.layoutFullPasses(bp) - whole);
}

test "bst598 edited rules: a rule and the element that it is for are laid out with no other box" {
    try helpers.onFreshThread(stayingMeasured);
}

test "bst598 edited rules: the layout after an edit is of the boxes that it reaches" {
    try helpers.onFreshThread(measured);
}

/// Edits of every kind in an order of chance, each followed by a read of some styles or none. `state()` says what every element's style is.
const chance =
    \\let seed = @SEED@; globalThis.pick = (n) => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 8) % n; };
    \\const names = ['a', 'b', 'c', 'd'], one = () => '.' + names[pick(4)];
    \\globalThis.selector = () => { switch (pick(16)) {
    \\  case 0: return one() + ' ' + one(); case 1: return one() + ' > ' + one(); case 2: return one() + ' + ' + one(); case 3: return one() + ' ~ i'; case 4: return one() + ':first-child'; case 5: return '#x' + pick(5);
    \\  case 6: return '[data-q]'; case 7: return ':is(' + one() + ', ' + one() + ') i'; case 8: return one() + ':not(' + one() + ')'; case 9: return ':has(' + one() + ')'; case 10: return one() + '::before'; case 11: return 'i';
    \\  case 12: return ':host ' + one(); case 13: return one() + ', ' + one() + ' b'; case 14: return 'div:nth-child(2n) ' + one(); default: return one(); } };
    \\let count = 0; globalThis.declarations = () => ['color: rgb(' + (++count % 250) + ', 1, 2)', 'margin-top: ' + (count % 40) + 'px', '--v: ' + count, 'height: ' + (count % 30) + 'px !important', 'color: var(--v, rgb(9, 9, 9)); content: "' + count + '"'][pick(5)];
    \\globalThis.rule = () => { const plain = selector() + ' { ' + declarations() + ' }'; switch (pick(12)) {
    \\  case 0: return '@media (min-width: 1px) { ' + plain + ' }'; case 1: return '@media print { ' + plain + ' }'; case 2: return '@supports (display: block) { ' + plain + one() + ' { ' + declarations() + ' } }';
    \\  case 3: return '@layer l' + pick(2) + ' { ' + plain + ' }'; case 4: return one() + ' { ' + declarations() + '; & b { ' + declarations() + ' } }'; case 5: return '@keyframes k' + pick(2) + ' { to { top: 1px } }'; default: return plain; } };
    \\document.head.innerHTML = '<style id="s0">.a { color: rgb(1, 1, 1) } b { font-weight: bold }</style><style id="s1">.b { margin-top: 1px }</style>';
    \\const nodes = () => Array.from({ length: 8 }, (_, i) => '<div class="' + names[i % 4] + '" id="x' + i + '"><b class="' + names[(i + 1) % 4] + '">t</b><i data-q class="' + names[(i + 2) % 4] + ' ' + names[i % 3] + '">t<i>u</i></i></div>').join('');
    \\document.body.innerHTML = '<main id="main">' + nodes() + '</main><div id="host"></div>'; globalThis.root = document.getElementById('host').attachShadow({ mode: 'open' }); root.innerHTML = '<style>.c { color: rgb(3, 3, 3) }</style>' + nodes();
    \\globalThis.sheets = [document.styleSheets[0], document.styleSheets[1], root.styleSheets[0]]; const extra = new CSSStyleSheet(), second = new CSSStyleSheet(); extra.replaceSync('.d { color: rgb(5, 5, 5) }'); second.replaceSync('.d, i { color: rgb(6, 6, 6) } @layer l1, l0;'); document.adoptedStyleSheets = [extra]; root.adoptedStyleSheets = [extra]; sheets.push(extra);
    \\globalThis.elements = () => [...document.querySelectorAll('body, body *'), ...root.querySelectorAll('div, b, i')];
    \\globalThis.say = (e) => { const s = getComputedStyle(e), p = getComputedStyle(e, '::before'); return [s.color, s.marginTop, s.height, s.getPropertyValue('--v'), p.content, p.color].join(); };
    \\globalThis.state = () => elements().map(say).join('\n');
    \\globalThis.edit = () => { const sheet = sheets[pick(4)], rules = sheet.cssRules, at = pick(rules.length || 1); switch (pick(16)) {
    \\  case 0: case 1: case 2: sheet.insertRule(rule(), pick(rules.length + 1)); break; case 3: case 4: if (rules.length > 1) sheet.deleteRule(at); break;
    \\  case 5: case 6: { const r = rules[at]; if (r && r.style) r.style.cssText = declarations(); break; } case 7: { const r = rules[at]; if (r && r.cssRules && r.insertRule && !(r instanceof CSSStyleRule)) { if (r.cssRules.length > 1) r.deleteRule(0); else r.insertRule(rule().replace(/^@layer.*/, '.a { color: rgb(7, 7, 7) }'), 0); } break; }
    \\  case 8: { const r = rules[at]; if (r && 'selectorText' in r) r.selectorText = selector(); break; } case 9: sheet.disabled = !sheet.disabled; break;
    \\  case 10: { const list = elements(), e = list[1 + pick(list.length - 1)]; e.classList.toggle(names[pick(4)]); break; }
    \\  case 11: (pick(2) ? root : document).adoptedStyleSheets = [[extra], [extra, second], [second, extra], [], [second]][pick(5)]; break; case 12: { const h = root.host; h.remove(); if (pick(2)) say(document.body); document.body.append(h); break; }
    \\  case 13: { const where = pick(2) ? root : document.head, own = where.querySelectorAll('style'); if (own.length > 3) own[pick(own.length)].remove(); else where.prepend(Object.assign(document.createElement('style'), { textContent: rule() + ' ' + rule() })); break; }
    \\  default: { const list = elements(), e = list[1 + pick(list.length - 1)]; if (pick(2) && e.tagName === 'B') e.remove(); else e.append(document.createElement('b')); } } };
    \\globalThis.turn = () => { const n = 1 + pick(3); for (let i = 0; i < n; i++) try { edit(); } catch (e) { if (!(e instanceof DOMException)) throw e; } const list = elements(); for (let i = pick(4); i > 0; i--) say(list[pick(list.length)]); };
    \\state();
;

fn anyOrder() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const seed = own_seeds.first(0x598);
    errdefer std.debug.print("the page of seed {d}\n", .{seed});
    var number: [16]u8 = undefined;
    const seeded = try std.mem.replaceOwned(u8, testing.allocator, "{" ++ chance ++ "}", "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
    defer testing.allocator.free(seeded);
    try page.run(seeded);
    const style_engine = dom.style.engine.engineOf(try documentOf(page)) orelse return error.NoStyleEngine;
    // (Each run has a page of its own: 17,000 turns a day.)
    for (0..if (builtin.mode == .debug) 50 else 200) |turn| {
        try page.run("turn()");
        const kept = try page.evaluate("state()");
        defer testing.allocator.free(kept);
        // Every style of the document is stale from here on.
        style_engine.animatedOverrideStyleChanged();
        const made = try page.evaluate("state()");
        defer testing.allocator.free(made);
        errdefer std.debug.print("turn {d}\n", .{turn});
        try testing.expectEqualStrings(made, kept);
    }
}

test "bst598 edited rules: after edits of every kind in any order each style is what a first read makes" {
    try helpers.onFreshThread(anyOrder);
}

/// The colour of the shape that the first use element of the page shows.
fn instanceColor(page: helpers.Page, out: []u8) ![]const u8 {
    const held = try page.browser.evaluateScript("document.querySelector('use')");
    defer held.release();
    const use = engine.convertToPlatformObject(page.browser.getRealm() orelse return error.NoRealm, held.borrow()) orelse return error.NoUseElement;
    const host = dom.instance_bridge.getNodeBase(use) orelse return error.NoNode;
    var node = (dom.tree_helpers.shadowRootForHost(host) orelse return error.NoInstances).firstChild() orelse return error.NoInstances;
    while (node.firstChild()) |below| node = below;
    const style = (try dom.style.computedStyle(node.registeredInstance().?, null)) orelse return error.NoStyle;
    defer style.release();
    const color = style.style.get(.color);
    if (color != .color) return error.NoColor;
    return std.fmt.bufPrint(out, "{any}", .{color.color});
}

fn instances() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style id="own">.none { color: red }</style>'; globalThis.own = document.getElementById('own').sheet;
        \\document.body.innerHTML = '<svg><symbol id="s"><g><path class="k" d="M0 0h1"/></g></symbol><use href="#s"/></svg><p class="k">text</p>'; globalThis.p = document.querySelector('p'); getComputedStyle(p).color;
    );
    try page.settle();
    var buffers: [3][256]u8 = undefined;
    const before = try instanceColor(page, &buffers[0]);
    try page.run("own.insertRule('.k { color: rgb(1, 2, 3) }', 0); if (getComputedStyle(p).color !== 'rgb(1, 2, 3)') throw new Error('p');");
    const with = try instanceColor(page, &buffers[1]);
    try testing.expect(!std.mem.eql(u8, before, with));
    try page.run("own.deleteRule(0); if (getComputedStyle(p).color !== 'rgb(0, 0, 0)') throw new Error('p');");
    try testing.expectEqualStrings(before, try instanceColor(page, &buffers[2]));
}

test "bst598 edited rules: what a use element shows is styled by a rule of the page that comes or goes" {
    try helpers.onFreshThread(instances);
}
