//! A style update of a page rejects a rule like `.menu .title a` for a link that has no `.menu` above it by a filter of the names that are
//! above the element (style/ancestor_filter.zig). A script that reads one element's style, getComputedStyle(el).color, had none: every such
//! rule walked up, half of what a page of 2,300 elements cost when each was read after its theme had changed (GitHub #1089). The engine
//! keeps a filter for such reads now, from one to the next while the document does not change (StyleEngine.readWalk). The rules of ::before,
//! ::after and ::marker are asked of it too.
//!
//! A Debug build counts the rules that are rejected so, and matches each of them all the same: one that does match ends the test. The first
//! test holds the count of single reads, with a change between them and without. The second holds it for an update of many elements here and
//! there, each with few below it, which had a filter only where a subtree was of 64 nodes; and an update of few candidates makes none. The
//! third reads random trees one element after another, in any order, as classes, IDs and elements move, and compares what the rules set with
//! what matches() says.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn rejections(page: helpers.Page) !usize {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    const rare = engine.rare orelse return error.NoRareState;
    return rare.ancestor_filter_rejections;
}

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

fn singleReads() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // 40 components with a rule for their links and one for what is before them, of which the page has the first.
    try check(page,
        \\// (The first walk of a page's styles makes what counts.)
        \\document.body.innerText;
        \\let sheet = '.walk * { flex-grow: 3 } .read { flex-shrink: 2 }';
        \\for (let i = 0; i < 40; i++) sheet += `.part${i} .title${i} a { order: ${i + 1} } .part${i} > div a::before { content: "x"; order: ${i + 1} }`;
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: sheet }));
        \\document.body.innerHTML = '<div class=part0><div class=title0><p><a>first</a></p></div></div>' + '<div class=box><div><p><a>x</a></p></div></div>'.repeat(30);
        \\globalThis.links = [...document.querySelectorAll('a')];
        \\globalThis.read = (a) => getComputedStyle(a).order + getComputedStyle(a, '::before').order + getComputedStyle(a).flexGrow;
        \\for (const a of links) read(a);
    );
    const before = try rejections(page);
    try check(page,
        \\document.documentElement.className = 'walk';
        \\const got = links.map(read);
        \\if (got[0] !== '113' || got.slice(1).some((s) => s !== '003')) return got.join(' ');
    );
    const after_one_change = try rejections(page) - before;
    // Of each link's 80 rules, all that name a part of the page that is not above it but the few that come before the filter does.
    const least = 30 * (80 - 2 * 12);
    if (after_one_change < least) std.debug.print("31 links read one by one: {d} rules rejected\n", .{after_one_change});
    try testing.expect(after_one_change >= least);

    // A change before each read: the filter is made anew, once so many rules would walk.
    const before_changes = try rejections(page);
    try check(page,
        \\for (const a of links) { a.className = 'read'; if (read(a) !== (a === links[0] ? '113' : '003')) return read(a); }
    );
    const after_changes = try rejections(page) - before_changes;
    const least_again = 30 * (40 - 12);
    if (after_changes < least_again) std.debug.print("31 links changed and read: {d} rules rejected\n", .{after_changes});
    try testing.expect(after_changes >= least_again);
}

test "reads of one element each reject the rules that name what is not above it" {
    try helpers.onFreshThread(singleReads);
}

fn smallSubtrees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try check(page,
        \\let sheet = '.on { flex-grow: 3 } .box { transition: opacity 0.2s }';
        \\for (let i = 0; i < 40; i++) sheet += `.part${i} .title${i} a { order: ${i + 1} }`;
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: sheet }));
        \\document.body.innerHTML = '<div class=part0><div class=title0><p class=box><a>first</a></p></div></div>' + '<div class=x><p class=box><a>x</a></p></div>'.repeat(30);
        \\globalThis.boxes = [...document.querySelectorAll('.box')];
        \\document.body.clientHeight;
    );
    // Each paragraph is marked, and its link inherits from it: 31 subtrees of three nodes in one update.
    const before = try rejections(page);
    try check(page,
        \\for (const box of boxes) { box.style.color = 'rgb(1, 2, 3)'; } document.body.clientHeight;
        \\const got = boxes.map((box) => getComputedStyle(box.firstChild).order + getComputedStyle(box.firstChild).color);
        \\if (got[0] !== '1rgb(1, 2, 3)' || got.slice(1).some((s) => s !== '0rgb(1, 2, 3)')) return got.join(' ');
    );
    const many = try rejections(page) - before;
    const least = 30 * 40 - 100;
    if (many < least) std.debug.print("31 links under 31 marked paragraphs: {d} rules rejected\n", .{many});
    try testing.expect(many >= least);

    // One link that few rules are for: the names above it are not worth collecting.
    try check(page,
        \\document.head.innerHTML = '<style>.box { transition: opacity 0.2s } .part1 a { order: 2 } .part2 a { order: 3 }</style>'; document.body.clientHeight;
    );
    const pushed = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?).?.rare.?.ancestor_filter_pushes;
    try check(page,
        \\for (let i = 0; i < 20; i++) { boxes[i].style.color = `rgb(${i}, 0, 0)`; document.body.clientHeight; if (getComputedStyle(boxes[i].firstChild).color !== `rgb(${i}, 0, 0)`) return 'link ' + i; }
    );
    try testing.expectEqual(pushed, dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?).?.rare.?.ancestor_filter_pushes);
}

test "an update of many small subtrees rejects them too, and one of few rules makes no filter" {
    try helpers.onFreshThread(smallSubtrees);
}

const random_page =
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  const names = ['a', 'b', 'c', 'd', 'e', 'f'], tags = ['i', 'b', 'p', 'u'];
    \\  const compound = () => ['.' + names[next(6)], '.' + names[next(6)], '#' + names[next(6)], tags[next(4)], tags[next(4)] + '.' + names[next(6)], '.' + names[next(6)] + '.' + names[next(6)]][next(6)];
    \\  const selectors = Array.from({ length: 60 }, () => { let s = compound(); for (let i = 1 + next(3); i > 0; i--) s += [' ', ' ', ' > ', ' + ', ' ~ '][next(5)] + compound(); return s; });
    \\  const sheet = document.createElement('style'), root = document.createElement('main');
    \\  sheet.textContent = selectors.map((s, k) => `${s} { --r${k}: on } ${s}::before { content: "x"; --r${k}: on }`).join('\n');
    \\  const all = [root]; const dress = (e) => { e.className = Array.from({ length: next(3) }, () => names[next(6)]).join(' '); if (next(4)) e.removeAttribute('id'); else e.id = names[next(6)]; };
    \\  for (let i = 0; i < 45; i++) { const e = document.createElement(tags[next(4)]); dress(e); all[Math.max(0, all.length - 1 - next(6))].append(e); all.push(e); }
    \\  document.body.replaceChildren(sheet, root);
    \\  const wrong = (e, when) => {
    \\    const style = getComputedStyle(e), before = getComputedStyle(e, '::before');
    \\    for (let k = 0; k < selectors.length; k++) { const wanted = e.matches(selectors[k]);
    \\      if ((style.getPropertyValue('--r' + k) === 'on') !== wanted) return `${when}: ${selectors[k]} is not ${wanted}`;
    \\      if ((before.getPropertyValue('--r' + k) === 'on') !== wanted) return `${when}: ${selectors[k]}::before is not ${wanted}`; }
    \\    return '';
    \\  };
    \\  for (let step = 0; step < 60; step++) {
    \\    for (let reads = next(5); reads > 0; reads--) { const bad = wrong(all[next(all.length)], 'step ' + step); if (bad) return bad; }
    \\    const e = all[1 + next(all.length - 1)], to = all[next(all.length)];
    \\    switch (next(5)) { case 0: case 1: dress(e); break; case 2: if (!e.contains(to)) to.append(e); break; case 3: document.documentElement.classList.toggle(names[next(6)]); break; case 4: if (next(3) === 0) document.body.innerText; break; }
    \\  }
    \\  document.documentElement.removeAttribute('class');
    \\  return '';
    \\};
    \\for (let k = 0; k < 60; k++) CSS.registerProperty({ name: '--r' + k, syntax: '*', inherits: false });
;

fn randomReads() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(random_page);
    try check(page, "for (let seed = 1; seed <= 24; seed++) { const bad = random(seed * 7919); if (bad) return 'page ' + seed + ', ' + bad; }");
}

test "single reads in any order, while classes, IDs and elements move, have the rules that match" {
    try helpers.onFreshThread(randomReads);
}
