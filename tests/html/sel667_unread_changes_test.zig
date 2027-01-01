//! Most of what a script writes between two reads of a style reaches no style: a class that no rule names, a data-* or an aria-*
//! attribute, a text, a tree that is not in the page yet.
//!
//! The rules' names are asked by number, in lower case, because a document in quirks mode compares classes and IDs so. A class with a
//! capital letter had no number, and a class more or less beside one was taken for one that a rule may name: `Button_root__x1` and
//! `MuiPaper-root` had each such element matched against every rule again (22,823 instructions where Chrome takes 9,022).
//!
//! And what a lone read proved (engine.ReadProof) stood only while nothing in the document had changed. It stands over the changes that
//! are known to reach no style, and the read after one looks at no ancestor.
//!
//! The first two tests count both in a Debug build, which also reads each style in full and fails where the two differ. The last one
//! holds what the rules set against matches() while names in any letters come and go in random pages, in both modes of a document.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const rules_in_one_read = @import("rules_in_one_read.zig");

const Rare = dom.style.engine.StyleEngine.Rare;

fn rareOf(page: helpers.Page) !*Rare {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const engine = dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    return engine.rare orelse error.NoRareState;
}

/// Runs `source` as a function body, which throws or answers what is wrong; nothing is right.
fn check(page: helpers.Page, source: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ try {{\n{s}\nreturn 'ok'; }} catch (e) {{ return String(e && e.stack || e); }} }})()", .{source});
    defer testing.allocator.free(script);
    const answer = try page.evaluate(script);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("ok", answer);
}

const list_page =
    \\document.head.innerHTML = '<style>.Item { color: rgb(1, 2, 3) } .Item.open { order: 2 } .shut b, #Main > p { order: 1 } .list > b { order: 3 }</style>';
    \\document.body.innerHTML = '<main><div class="List_root__Xy1">' + '<p class="Item Item_row__aB3">x</p>'.repeat(20) + '</div></main>';
    \\globalThis.rows = [...document.querySelectorAll('p')];
    \\globalThis.read = () => { for (const row of rows) { const color = getComputedStyle(row).color; if (color !== 'rgb(1, 2, 3)') throw new Error(color); } };
    \\read(); read();
;

fn capitalClasses() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try check(page, list_page);
    const rare = try rareOf(page);
    const before = rare.resolutions;
    try check(page, "for (const row of rows) row.classList.add('Is-Seen', 'js_x'); read(); for (const row of rows) row.classList.remove('Is-Seen'); read();");
    try check(page, "rows[3].id = 'Own-Id'; rows[5].parentNode.className += ' Other'; rows[6].className = 'Item_row__aB3 Item'; read();");
    if (rare.resolutions != before) std.debug.print("{d} styles were resolved again for names that no rule has\n", .{rare.resolutions - before});
    try testing.expectEqual(before, rare.resolutions);
    // One that a rule names, and one that is the same in other letters.
    try check(page,
        \\const order = () => getComputedStyle(rows[4]).order;
        \\rows[4].classList.add('open'); if (order() !== '2') return 'open: ' + order();
        \\rows[4].classList.add('Open'); if (order() !== '2') return 'open and Open: ' + order();
        \\rows[4].classList.remove('open'); if (order() !== '0') return 'Open: ' + order();
        \\rows[4].parentNode.id = 'main'; if (order() !== '0') return 'main: ' + order();
        \\rows[4].parentNode.id = 'Main'; if (order() !== '1') return 'Main: ' + order();
        \\rows[4].parentNode.id = ''; if (order() !== '0') return 'no ID: ' + order();
    );
}

test "a class that no rule names restyles no element, whatever letters its other classes have" {
    try helpers.onFreshThread(capitalClasses);
}

fn provenOver() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try check(page, list_page);
    const rare = try rareOf(page);
    const steps = [_][]const u8{
        "row.dataset.i = i;",
        "row.setAttribute('aria-label', i);",
        "row.classList.toggle('js_on');",
        "row.parentNode.classList.toggle('Js_on');",
        "rows[7].id = 'own' + i;",
        "row.firstChild.data = 'y' + i;",
        "row.textContent = 'z' + i;",
        "rows[8].textContent = 'z' + i;",
        "const loose = document.createElement('div'); loose.append(document.createElement('b'), 'text'); loose.firstChild.className = 'Item'; loose.lang = 'fr'; loose.lastChild.data = 'other';",
        "const fragment = document.createDocumentFragment(); fragment.append(document.createElement('b'), document.createElement('b')); fragment.replaceChildren();",
    };
    for (steps) |step| {
        const before = rare.proven_reads;
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 10; i++) {{ const row = rows[2]; {s} const color = getComputedStyle(row).color; if (color !== 'rgb(1, 2, 3)') return i + ': ' + color; }}", .{step});
        defer testing.allocator.free(source);
        try check(page, source);
        // (The first read may be of a tree that was never read since a change that a style reads.)
        if (rare.proven_reads - before < 9) std.debug.print("after {s} {d} of 10 reads were proven\n", .{ step, rare.proven_reads - before });
        try testing.expect(rare.proven_reads - before >= 9);
    }
    // And over none that a style may read.
    const told = [_][]const u8{
        "row.parentNode.classList.toggle('list');",
        "row.parentNode.classList.toggle('shut');",
        "row.append(document.createElement('b'));",
        "row.parentNode.prepend(document.createElement('i'));",
        "row.style.top = i + 'px';",
        "row.hidden = !(i & 1);",
        "row.title = i;",
    };
    for (told) |step| {
        const before = rare.proven_reads;
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 10; i++) {{ const row = rows[2]; {s} const color = getComputedStyle(row).color; if (color !== 'rgb(1, 2, 3)') return i + ': ' + color; }}", .{step});
        defer testing.allocator.free(source);
        try check(page, source);
        if (rare.proven_reads != before) std.debug.print("after {s} {d} of 10 reads were proven\n", .{ step, rare.proven_reads - before });
        try testing.expectEqual(before, rare.proven_reads);
    }
}

test "what a read proved stands over the changes that no style reads, and over no other" {
    try helpers.onFreshThread(provenOver);
}

const random_page =
    \\globalThis.random = (seed) => {
    \\  let state = seed; const next = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
    \\  const names = ['row', 'Row', 'ROW', 'cell_X1', 'cell_x1', 'Card', 'card', 'on', 'On', 'free', 'Free-1', 'other'], name = () => names[next(names.length)];
    \\  const compound = () => ['.' + name(), '#' + name(), `[data-${name().toLowerCase()}]`, `[data-k=${name()}]`, '.' + name() + ':not(.' + name() + ')', 'b:empty', ':is(.' + name() + ', #' + name() + ')'][next(7)];
    \\  const selector = () => { let s = compound(); for (let i = next(3); i > 0; i--) s += [' ', ' > ', ' + ', ' ~ '][next(4)] + compound(); return s; };
    \\  const selectors = Array.from({ length: 14 }, selector), sheet = document.createElement('style'), root = document.createElement('main');
    \\  sheet.textContent = selectors.map((s, k) => `${s} { --r${k}: ${k} }`).join('\n') + allRules(14);
    \\  const dress = (e) => { switch (next(7)) {
    \\    case 0: e.classList.toggle(name()); break; case 1: e.classList.toggle(name()); break; case 2: e.className = name() + ' ' + name(); break;
    \\    case 3: e.id = next(3) ? name() : ''; break; case 4: e.setAttribute('data-' + name(), next(3)); break; case 5: e.dataset.k = name(); break; case 6: e.setAttribute('aria-label', next(4)); break; } };
    \\  const make = () => { const e = document.createElement(['b', 'p', 'i'][next(3)]); for (let i = next(3); i > 0; i--) dress(e); if (next(2)) e.append(document.createElement('b')); if (next(2)) e.append('text'); return e; };
    \\  const all = [root]; for (let i = 0; i < 24; i++) { const e = make(); all[next(all.length)].append(e); all.push(e); }
    \\  document.body.replaceChildren(sheet, root); let loose = make();
    \\  const wrong = (e, when) => { const has = rulesOf(getComputedStyle(e)); for (let k = 0; k < selectors.length; k++) { const wanted = e.matches(selectors[k]); if (has.has(k) !== wanted) return `${when}: ${selectors[k]} is not ${wanted} of ${e.outerHTML.slice(0, 90)}`; } return ''; };
    \\  const last = () => all[next(all.length)]; let read = last();
    \\  for (let step = 0; step < 140; step++) {
    \\    const e = next(3) ? last() : read, text = [...e.childNodes].find((n) => n.nodeType === 3);
    \\    switch (next(9)) {
    \\      case 0: case 1: case 2: dress(e); break;
    \\      case 3: if (text) text.data = ['', 'a', 'other'][next(3)]; break;
    \\      case 4: if (text && e.childNodes.length === 1) e.textContent = ['', 'b'][next(2)]; break;
    \\      case 5: dress(loose); loose.append(make()); loose.firstChild.remove(); break;
    \\      case 6: if (all.length < 60) { e.append(loose); all.push(loose, ...loose.querySelectorAll('*')); loose = make(); } break;
    \\      case 7: e.append(document.createComment(step)); e.lastChild.data = 'c'; break;
    \\      case 8: read = last(); break;
    \\    }
    \\    for (const each of [read, next(3) ? read : last()]) { const bad = wrong(each, 'step ' + step); if (bad) return bad; }
    \\    if (next(20) === 0) for (const each of all) { const bad = wrong(each, 'all ' + step); if (bad) return bad; }
    \\  }
    \\  return '';
    \\};
    \\tellRules(14);
    \\globalThis.pages = () => { for (let seed = 1; seed <= 25; seed++) { const bad = random(seed * 7919); if (bad) return document.compatMode + ', page ' + seed + ', ' + bad; } return ''; };
;

fn randomChanges() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(rules_in_one_read.script ++ "\n" ++ random_page);
    try check(page, "return pages() || 'ok';");
}

test "names in any letters come and go, and each element has the rules that match it" {
    try helpers.onFreshThread(randomChanges);
}

fn randomChangesInQuirks() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    const page: helpers.Page = .{ .browser = browser };
    defer page.close();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML("<html><body></body></html>", .{ .base_url = "about:blank" });
    try page.run(rules_in_one_read.script ++ "\n" ++ random_page);
    try check(page, "if (document.compatMode !== 'BackCompat') return 'no quirks'; return pages() || 'ok';");
}

test "names in any letters come and go in a document in quirks mode" {
    try helpers.onFreshThread(randomChangesInQuirks);
}
