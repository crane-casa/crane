//! A rule under an @media that does not match is no candidate of any element (GitHub #327). An atomic style sheet repeats a class for each
//! width of the window, and every copy was looked at for every element with the class, its media query asked each time: 7,000 rules an
//! element on one page, for the 8 classes it has. Blink files only the rules whose media query matches (RuleSet::AddChildRules,
//! MatchMediaForAddRules), and files them again when an answer is another. So does a compiled sheet now (style/sheet.zig
//! `Contents.fileFor`).
//!
//! The engine counts the candidates that it looks at in a Debug build. The first test holds that count to the one of the same page
//! without the copies; the second compares the styles of random rules, in random groups, with what matchMedia() says of their queries, as
//! the window's size goes up and down; the third is about the groups that ask of the element (@container) or of the tree (@scope), a
//! shadow tree's sheet, a pseudo-element, and a change that a rule out of use would have marked elements for.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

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

/// The candidates of thirty elements of eight classes each, on a page whose forty classes have `copies` rules under an @media for a
/// window wider than any.
fn candidatesWith(comptime copies: []const u8) !usize {
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\// (The first walk of a page's styles makes what counts.)
        \\document.body.innerText;
        \\let sheet = '';
        \\for (let i = 0; i < 40; i++) sheet += `.c${i} { order: ${i} }`;
        \\for (let k = 0; k <
    ++ copies ++
        \\; k++) { sheet += `@media (min-width: ${90000 + k}px) {`; for (let i = 0; i < 40; i++) sheet += `.c${i} { order: ${100 + i} } .c${i}::before { content: "x" }`; sheet += '}'; }
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: sheet }));
        \\for (let n = 0; n < 30; n++) { const e = document.createElement('div'); e.id = 'e' + n; for (let k = 0; k < 8; k++) e.classList.add('c' + (n * 7 + k * 5) % 40); document.body.append(e); }
        \\// What the sheets are built with, and the elements around.
        \\getComputedStyle(document.body).order;
    );
    const before = try candidates(page);
    try check(page,
        \\for (const e of document.querySelectorAll('div')) { const most = Math.max(...[...e.classList].map((c) => +c.slice(1))); if (getComputedStyle(e).order !== String(most)) return e.id + ': ' + getComputedStyle(e).order + ', not ' + most; }
    );
    return try candidates(page) - before;
}

fn sameWork() !void {
    const plain = try candidatesWith("0");
    const copied = try candidatesWith("6");
    // Each element has its eight rules at least.
    try testing.expect(plain >= 30 * 8);
    if (copied > plain) std.debug.print("{d} candidates, {d} without the rules for a window that is wider\n", .{ copied, plain });
    try testing.expect(copied <= plain);
}

test "a rule under an @media that does not match is not looked at" {
    try helpers.onFreshThread(sameWork);
}

const random_page =
    \\globalThis.pseudo = ['', '::before', '::after'];
    \\globalThis.build = (next) => {
    \\  document.body.innerHTML = ''; const frame = document.body.appendChild(document.createElement('iframe')); frame.width = 500; frame.height = 300;
    \\  const inner = frame.contentDocument, win = frame.contentWindow, rules = []; let sheet = '', count = 0;
    \\  const query = () => { const w = 100 * (1 + next(9)); return [`(min-width: ${w}px)`, `(max-width: ${w}px)`, `(width > ${w}px)`, `not all and (min-width: ${w}px)`, `print`, `screen and (min-height: ${w}px)`, `(min-width: ${w}px) and (max-width: ${w + 300}px)`, `(max-width: ${w}px), print`, `(orientation: landscape)`][next(9)]; };
    \\  // Groups in one another: what holds is that every query around a rule matches.
    \\  const group = (around, depth) => {
    \\    let text = '';
    \\    for (let i = 1 + next(3); i > 0; i--) switch (next(depth > 3 ? 2 : 7)) {
    \\      case 0: case 1: case 2: { const k = count++, where = pseudo[next(3)]; rules.push({ k, where, around }); text += `.t${k % 12}${where} { --r${k}: on; ${where ? 'content: "x";' : ''} }`; break; }
    \\      case 3: { const q = query(); text += `@media ${q} { ${group([...around, q], depth + 1)} }`; break; }
    \\      case 4: { const q = query(); text += `@layer l${next(3)} { @media ${q} { ${group([...around, q], depth + 1)} } }`; break; }
    \\      case 5: { const q = query(); text += `@supports (order: 1) { @media ${q} { ${group([...around, q], depth + 1)} } }`; break; }
    \\      case 6: { const q = query(), k = count++; rules.push({ k, where: '', around }); rules.push({ k: count, where: '', around: [...around, q] }); text += `.t${k % 12} { --r${k}: on; @media ${q} { --r${count++}: on } }`.replace(`.t${k % 12}`, `.t${k % 12}, .t${(k + 1) % 12}`); break; }
    \\    }
    \\    return text;
    \\  };
    \\  for (let i = 0; i < 12; i++) sheet += group([], 0);
    \\  inner.head.append(Object.assign(inner.createElement('style'), { textContent: sheet }));
    \\  for (let i = 0; i < 12; i++) { const e = inner.createElement('p'); e.className = 't' + i; inner.body.append(e); }
    \\  return { frame, inner, win, rules, sheet };
    \\};
    \\globalThis.wrong = ({ inner, win, rules }) => {
    \\  for (const { k, where, around } of rules) {
    \\    const holds = around.every((q) => win.matchMedia(q).matches), e = inner.querySelector('.t' + k % 12);
    \\    const has = win.getComputedStyle(e, where || null).getPropertyValue('--r' + k).trim() === 'on';
    \\    if (has !== holds) return `rule ${k} of ${rules.length}, ${where || 'the element'}, under ${around.join(' | ')}: ${has} at ${win.innerWidth} by ${win.innerHeight}`;
    \\  }
    \\  return '';
    \\};
;

fn randomGroups() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_page);
    var buffer: [1024]u8 = undefined;
    for (0..6) |round| {
        try check(page, try std.fmt.bufPrint(&buffer,
            \\let seed = {d}; const next = (n) => (seed = (seed * 1103515245 + 12345) % 2147483648) % n;
            \\const built = build(next); let bad = wrong(built); if (bad) return 'at first: ' + bad;
            \\for (let i = 0; i < 12; i++) {{
            \\  built.frame.width = 50 + next(950); if (next(3) === 0) built.frame.height = 50 + next(950);
            \\  bad = wrong(built); if (bad) return i + ': ' + bad + '\n' + built.sheet;
            \\}}
        , .{testing.random_seed % 1_000_000 + round * 7919 + 1}));
    }
}

test "rules in groups of every kind apply while each media query around them matches, as the window changes" {
    try helpers.onFreshThread(randomGroups);
}

fn otherGroups() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\const frame = document.body.appendChild(document.createElement('iframe')); frame.width = 500; frame.height = 300;
        \\const inner = frame.contentDocument, win = frame.contentWindow, style = (e, p) => win.getComputedStyle(e, p ?? null);
        \\const expect = (what, got, want) => { if (String(got) !== String(want)) throw new Error(what + ': ' + got + ', not ' + want); };
        \\inner.head.innerHTML = `<style>
        \\  #box { --size: some }
        \\  @media (min-width: 600px) { @container not style(--size: none) { .in { order: 1 } } @container style(--size: more) { .in { order: 2 } } }
        \\  @container not style(--size: none) { @media (max-width: 599px) { .in { order: 3 } } }
        \\  @media (min-width: 600px) { @scope (.from) to (.to) { :scope { order: 4 } b { order: 5 } } }
        \\  @media (min-width: 600px) { * { flex-grow: 7 } :root { flex-shrink: 8 } a:any-link { order: 9 } #id { order: 10 } [data-x] { order: 11 } h2:heading { order: 12 } }
        \\  @media (min-width: 600px) { .grid + .after { order: 13 } .above:has(.below) { order: 14 } }
        \\</style>`;
        \\inner.body.innerHTML = '<div id=box><p class=in></p></div><section class=from><b></b><i class=to><b></b></i></section><a href=#x></a><u id=id></u><u data-x></u><h2></h2><u class=grid></u><u class=after></u><section class=above><u></u></section><div id=host></div>';
        \\const $ = (s) => inner.querySelector(s), host = $('#host'), root = host.attachShadow({ mode: 'open' });
        \\root.innerHTML = '<style>@media (min-width: 600px) { :host { order: 20 } ::slotted(u) { order: 21 } .s { order: 22 } .s::before { content: "s" } } @media (max-width: 599px) { :host { order: 23 } .s { order: 24 } }</style><slot></slot><p class=s></p>';
        \\host.innerHTML = '<u></u>';
        \\const all = () => [style($('.in')).order, style($('.from')).order, style($('.from > b')).order, style($('.to > b')).order, style($('a')).flexGrow, style(inner.documentElement).flexShrink, style($('a')).order, style($('#id')).order, style($('[data-x]')).order, style($('h2')).order, style($('.after')).order, style($('.above')).order, style(host).order, style(host.firstChild).order, style(root.querySelector('.s')).order, style(root.querySelector('.s'), '::before').content].join(' ');
        \\const narrow = '3 0 0 0 0 1 0 0 0 0 0 0 23 0 24 none', wide = '1 4 5 0 7 8 9 10 11 12 13 0 20 21 22 "s"';
        \\expect('narrow', all(), narrow);
        \\frame.width = 700; expect('wide', all(), wide);
        \\// A change that a rule in use reads, and one that only a rule out of use did before.
        \\$('.above').firstChild.className = 'below'; expect('a class that :has() reads', style($('.above')).order, 14);
        \\$('.grid').className = ''; expect('a class that a sibling reads', style($('.after')).order, 0);
        \\frame.width = 500; $('.above').firstChild.className = ''; expect('narrow again', all(), narrow);
        \\$('#box').style.setProperty('--size', 'none'); expect('a container of another value', style($('.in')).order, 0);
        \\$('.after').previousElementSibling.className = 'grid'; $('.above').firstChild.className = 'below';
        \\frame.width = 800; $('#box').style.setProperty('--size', 'more'); expect('wide again', all(), wide.replace('1 4', '2 4').replace('13 0', '13 14'));
        \\// A sheet that is changed while one of its groups is out of use, and one that comes then.
        \\frame.width = 500; const sheet = inner.styleSheets[0]; style(host).order;
        \\sheet.insertRule('@media (min-width: 600px) { #id { order: 30 } }', sheet.cssRules.length); expect('a rule that came', style($('#id')).order, 0);
        \\inner.head.append(Object.assign(inner.createElement('style'), { textContent: '@media (min-width: 600px) { a { order: 31 !important } } @media (max-width: 599px) { a { order: 32 } }' }));
        \\expect('a sheet that came', style($('a')).order, 32);
        \\frame.width = 700; expect('both in use', style($('#id')).order + ' ' + style($('a')).order, '30 31');
        \\sheet.cssRules[sheet.cssRules.length - 1].media.mediaText = '(max-width: 1px)'; expect('a query that is written anew', style($('#id')).order, 10);
        \\sheet.cssRules[sheet.cssRules.length - 1].media.appendMedium('all'); expect('and one more', style($('#id')).order, 30);
    );
}

test "groups that ask of the element, a shadow tree's sheet, and sheets that change stand beside a media query that does not match" {
    try helpers.onFreshThread(otherGroups);
}
