//! In a document in quirks mode a class and an ID match whatever the case of their ASCII letters is (Selectors 4 6.6, 6.7), and a page
//! that sends no doctype is one. A sheet's rules are filed under their class or ID as it is written, so such a document found none there,
//! and looked at every rule with a class or an ID for each element: a forum's front page took eight times Chrome's instructions for a
//! restyle (GitHub #1087). Blink lowers both sides, those of a quirks document's elements and sheets (Element::ClassAttributeChanged,
//! CSSSelectorParser::ConsumeClass); so do the buckets of such a document's sheets now, and the names that they are asked for
//! (style/sheet.zig `Contents.folds`).
//!
//! The engine counts the candidates that it looks at in a Debug build. The first test holds that count to the one of the same page with a
//! doctype. The second compares the styles of random rules and elements, written in any case, with those of the same page in lower case
//! and with a doctype, as classes and IDs come and go. The third is about a sheet that a document made in the one mode and has in the
//! other, and the fourth about names that are no ASCII letters and an element of very many classes.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn openWith(html: []const u8) !helpers.Page {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(html, .{ .base_url = "about:blank" });
    return .{ .browser = browser };
}

/// The candidate rules that the document's style engine has looked at.
fn candidates(page: helpers.Page) !usize {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    return rare.candidate_rules;
}

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

/// The candidates of thirty elements of three classes and an ID each, on a page of forty classes with six rules each. `mode` is what
/// the document has to say of itself.
fn candidatesIn(html: []const u8, comptime mode: []const u8) !usize {
    const page = try openWith(html);
    defer page.close();
    try check(page, "if (document.compatMode !== '" ++ mode ++ "') return document.compatMode;\n" ++
        \\// (The first walk of a page's styles makes what counts.)
        \\document.body.innerText;
        \\let sheet = '';
        \\for (let i = 0; i < 40; i++) sheet += `.Name${i} { order: ${i} } b.name${i}, .Other${i} .name${i}, .name${i}::before, #Id${i}, #id${i} .other${i} { widows: 3 }`;
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: sheet }));
        \\for (let n = 0; n < 30; n++) { const e = document.createElement('div'); e.id = 'Id' + n; for (let k = 0; k < 3; k++) e.classList.add('Name' + (n * 7 + k * 5) % 40); document.body.append(e); }
        \\// What the sheets are built with, and the elements around.
        \\getComputedStyle(document.body).order;
    );
    const before = try candidates(page);
    try check(page,
        \\for (const e of document.querySelectorAll('div')) { const most = Math.max(...[...e.classList].map((c) => +c.slice(4))); if (getComputedStyle(e).order !== String(most)) return e.id + ': ' + getComputedStyle(e).order + ', not ' + most; }
    );
    return try candidates(page) - before;
}

fn sameWork() !void {
    const plain = try candidatesIn("<!doctype html><body></body>", "CSS1Compat");
    const quirks = try candidatesIn("<html><body></body></html>", "BackCompat");
    // Each element has its three rules and its ID's at least.
    try testing.expect(plain >= 30 * 4);
    // Three rules more for each of its classes, whose names are in lower case there, and two of the user agent's for any element of
    // such a document.
    const more = 30 * (3 * 3 + 2) + 40;
    if (quirks > plain + more) std.debug.print("{d} candidates with no doctype, {d} with one\n", .{ quirks, plain });
    try testing.expect(quirks <= plain + more);
}

test "in a page with no doctype a class rule is looked at for the elements of its class" {
    try helpers.onFreshThread(sameWork);
}

/// `random(seed)`: a page in two documents of this one, the first in quirks mode with every name in a case of its own, the second with a
/// doctype and all of them in lower case. Whatever a rule matches in the one it matches in the other.
const random_pages =
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  const names = ['alpha', 'beta', 'gamma', 'delta', 'one', 'two', 'x', 'long-name-of-a-part', 'e1'];
    \\  const odd = (name) => [...name].map((c) => next(3) ? c : c.toUpperCase()).join('');
    \\  // A piece of text in both ways of writing.
    \\  const both = (make) => { const at = state, a = make(odd); const after = state; state = at; const b = make((name) => { odd(name); return name; }); state = after; return [a, b]; };
    \\  const compound = (w, depth) => { switch (next(depth > 1 ? 6 : 10)) {
    \\    case 0: case 1: case 2: return '.' + w(names[next(9)]);
    \\    case 3: return '.' + w(names[next(9)]) + '.' + w(names[next(9)]);
    \\    case 4: return '#' + w(names[next(9)]);
    \\    case 5: return ['i', 'b', 'p', '*'][next(4)] + '.' + w(names[next(9)]);
    \\    case 6: return ':is(' + compound(w, depth + 1) + ', ' + compound(w, depth + 1) + ')';
    \\    case 7: return ':not(' + compound(w, depth + 1) + ')';
    \\    case 8: return ':where(.' + w(names[next(9)]) + '.' + w(names[next(9)]) + ', p.' + w(names[next(9)]) + ')';
    \\    case 9: return ':has(' + compound(w, depth + 1) + ')'; } };
    \\  const selector = (w) => { let s = compound(w, 0); for (let i = next(3); i > 0; i--) s += [' ', ' > ', ' + ', ' ~ '][next(4)] + compound(w, 0); return s; };
    \\  const [sheetA, sheetB] = both((w) => { let s = ''; for (let k = 0; k < 40; k++) s += next(6) ? `${selector(w)} { --r${k}: on }\n` : `${selector(w)}::before { content: "x"; --r${k}: on }\n`; return s; });
    \\  const classes = (w) => { let s = ''; for (let i = next(4); i > 0; i--) s += (s ? ' ' : '') + w(names[next(9)]); return s; };
    \\  const [bodyA, bodyB] = both((w) => { let s = '', open = []; for (let i = 0; i < 30; i++) { const t = ['i', 'b', 'p'][next(3)]; if (t === 'p') { while (open.length) s += `</${open.pop()}>`; } s += `<${t} class="${classes(w)}"${next(4) ? '' : ` id="${w(names[next(9)])}"`}>`; open.push(t); while (open.length && next(2)) s += `</${open.pop()}>`; } while (open.length) s += `</${open.pop()}>`; return s; });
    \\  const frames = [['', sheetA, bodyA], ['<!doctype html>', sheetB, bodyB]].map(([type, sheet, body]) => {
    \\    const frame = document.body.appendChild(document.createElement('iframe')), inner = frame.contentDocument;
    \\    inner.open(); inner.write(`${type}<style>${sheet}</style><body>${body}</body>`); inner.close();
    \\    // (What a rule sets is the element's own: no child has it too.)
    \\    for (let k = 0; k < 40; k++) frame.contentWindow.CSS.registerProperty({ name: '--r' + k, syntax: '*', inherits: false });
    \\    return { frame, inner, view: frame.contentWindow, all: [...inner.body.querySelectorAll('*')] };
    \\  });
    \\  const [quirks, plain] = frames;
    \\  if (quirks.inner.compatMode !== 'BackCompat' || plain.inner.compatMode !== 'CSS1Compat') return quirks.inner.compatMode + ' ' + plain.inner.compatMode;
    \\  if (quirks.all.length !== plain.all.length) return 'two trees';
    \\  const read = ({ view, all }) => all.map((e) => { let s = ''; for (const where of ['', '::before']) { const style = view.getComputedStyle(e, where || null); for (let k = 0; k < 40; k++) if (style.getPropertyValue('--r' + k)) s += where + k + ' '; } return s; });
    \\  const compare = (when) => { const a = read(quirks), b = read(plain); for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return `${when}: element ${i} of class "${quirks.all[i].className}" and ID "${quirks.all[i].id}" has the rules ${a[i]}| with a doctype ${b[i]}\n${sheetA}`; return ''; };
    \\  let wrong = compare('at first');
    \\  for (let step = 0; step < 12 && !wrong; step++) {
    \\    const i = next(quirks.all.length), kind = next(4), [a, b] = both((w) => kind === 3 ? w(names[next(9)]) : classes(w));
    \\    for (const [{ all }, name] of [[quirks, a], [plain, b]]) { const e = all[i]; if (kind === 3) e.id = name; else if (kind === 2) e.removeAttribute('class'); else e.className = name; }
    \\    wrong = compare('after step ' + step);
    \\  }
    \\  for (const { frame } of frames) frame.remove();
    \\  return wrong;
    \\};
;

fn randomPages() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_pages);
    // (24 pages took half a minute, and on a full machine the five that the launcher gives a test.)
    try check(page, "for (let seed = 1; seed <= 8; seed++) { const wrong = random(seed * 7919); if (wrong) return 'page ' + seed + ', ' + wrong; }");
}

test "random rules match in quirks mode what they match in lower case with a doctype" {
    try helpers.onFreshThread(randomPages);
}

fn sheetOfTheOtherMode() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\const text = '.Foo { order: 1 } .bar { order: 2 } #Mark { order: 3 } .Foo::before { content: "x"; order: 4 }';
        \\const body = '<body><i class="Foo"></i><i class="foo"></i><i class="BAR"></i><i id="mark"></i><i id="Mark"></i></body>';
        \\const both = [['', '<!doctype html>', 'BackCompat', 'CSS1Compat', '1 4,0 0,0 0,0 0,3 0'], ['<!doctype html>', '', 'CSS1Compat', 'BackCompat', '1 4,1 4,2 0,3 0,3 0']];
        \\for (const [first, second, was, is, wanted] of both) {
        \\  const frame = document.body.appendChild(document.createElement('iframe')), inner = frame.contentDocument;
        \\  inner.open(); inner.write(first + '<body></body>'); inner.close();
        \\  if (inner.compatMode !== was) return 'at first ' + inner.compatMode;
        \\  const sheet = new frame.contentWindow.CSSStyleSheet();
        \\  sheet.replaceSync(text);
        \\  // The document stays, and gets another mode.
        \\  inner.open(); inner.write(second + body); inner.close();
        \\  if (inner.compatMode !== is) return 'then ' + inner.compatMode;
        \\  inner.adoptedStyleSheets = [sheet];
        \\  const got = [...inner.querySelectorAll('i')].map((e) => frame.contentWindow.getComputedStyle(e).order + ' ' + frame.contentWindow.getComputedStyle(e, '::before').order).join();
        \\  if (got !== wanted) return `a sheet made in ${was}, in ${is}: ${got}, not ${wanted}`;
        \\  frame.remove();
        \\}
    );
}

test "a sheet that was made in the document's other mode matches as the document's mode says" {
    try helpers.onFreshThread(sheetOfTheOtherMode);
}

fn otherNames() !void {
    const page = try openWith("<html><body></body></html>");
    defer page.close();
    try check(page,
        \\if (document.compatMode !== 'BackCompat') return document.compatMode;
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: '.\u00c9t\u00e9 { order: 1 } .K { order: 2 } .last-of-many { order: 3 } #\u00c9T { order: 4 } .many68::before { content: "x"; order: 5 }' }));
        \\const many = Array.from({ length: 80 }, (_, i) => 'Many' + i).join(' ') + ' Last-Of-Many';
        \\const cases = [['\u00c9T\u00e9', '', '1'], ['\u00e9t\u00e9', '', '0'], ['k', '', '2'], ['\u212a', '', '0'], [many, '', '3'], ['', '\u00c9t', '4'], ['', '\u00e9t', '0'], [' K \t k  K ', '', '2']];
        \\for (const [name, id, wanted] of cases) {
        \\  const e = document.body.appendChild(document.createElement('i')); if (name) e.className = name; if (id) e.id = id;
        \\  const got = getComputedStyle(e).order;
        \\  if (got !== wanted) return `class "${name.slice(0, 20)}", ID "${id}": ${got}, not ${wanted}`;
        \\  if (name === many && getComputedStyle(e, '::before').order !== '5') return 'the ::before of one of many classes';
        \\}
    );
}

test "in quirks mode ASCII letters alone are of no case, and an element may have any number of classes" {
    try helpers.onFreshThread(otherNames);
}
