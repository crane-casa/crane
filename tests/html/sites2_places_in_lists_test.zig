//! The styles of a long list whose rules ask for the place of an element in it - `li:nth-child(even)` - take work that grows with the list, not with its square
//! (GitHub #2258).
//!
//! An element's place was counted from the end of the list for each element and each rule: 2,458 of 2,667 million instructions for the styles of 3,000 paragraphs
//! with 60 such rules. A walk of the page goes in the order of the tree, so the place of the last one that was asked for is beside it. What is counted is the
//! elements that are asked for the one beside them.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const sheet =
    ".list > :nth-child(3n + 1) { --a: 1 } .list > :nth-child(even) { --b: 1 } .list > :nth-last-child(3n + 1) { --c: 1 } .list > :nth-of-type(3n + 2) { --d: 1 } .list > :nth-last-of-type(odd) { --e: 1 } " ++
    ".list > :first-of-type { --f: 1 } .list > :last-of-type { --g: 1 } .list > :only-of-type { --h: 1 } .list > :nth-child(n + 20) { --i: 1 } .mark { --z: 1 }";

const helper =
    \\const kinds = { a: ':nth-child(3n + 1)', b: ':nth-child(even)', c: ':nth-last-child(3n + 1)', d: ':nth-of-type(3n + 2)', e: ':nth-last-of-type(odd)', f: ':first-of-type', g: ':last-of-type', h: ':only-of-type', i: ':nth-child(n + 20)' };
    \\// What the styles say beside what a query says, which finds the places another way.
    \\globalThis.check = (when) => {
    \\  const asked = Object.entries(kinds).map(([name, selector]) => ['--' + name, selector, new Set(document.querySelectorAll('.list > ' + selector))]);
    \\  for (const e of document.querySelectorAll('.list > *')) {
    \\    const style = getComputedStyle(e);
    \\    for (const [name, selector, found] of asked) if ((style.getPropertyValue(name) === '1') !== found.has(e)) throw new Error(`${when}: ${selector} of the ${[...e.parentNode.children].indexOf(e) + 1}th of ${e.parentNode.children.length}, a ${e.localName}`);
    \\  }
    \\};
;

fn openPage() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    // (No custom property is inherited, so that a list in a list says its own.)
    try page.run("for (const name of 'abcdefghi') CSS.registerProperty({ name: '--' + name, syntax: '*', inherits: false }); document.head.innerHTML = '<style>" ++ sheet ++ "</style>';" ++ helper);
    return page;
}

/// The elements that are asked for the one beside them while `items` elements get their first style: every third a `p`, with three paragraphs of its own.
fn countedOf(comptime items: []const u8) !u64 {
    const page = try openPage();
    defer page.close();
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run("document.body.innerHTML = '<div class=list>' + Array.from({ length: " ++ items ++ " }, (_, i) => i % 3 ? '<div class=list><p>x</p><p>x</p><p>x</p></div>' : '<p>x</p>').join('') + '</div>'; document.body.offsetHeight;");
    }
    try page.run("check('at first')");
    return counts.siblings_counted;
}

fn growsWithTheList() !void {
    const short = try countedOf("400");
    const long = try countedOf("1600");
    if (long > 5 * short or long > 1600 * 9 * 20) std.debug.print("{d} elements asked for the one beside them in a list of 400, {d} in one of 1,600\n", .{ short, long });
    try testing.expect(long <= 5 * short);
    try testing.expect(long <= 1600 * 9 * 20);
}

/// One element of a long list that changes counts no more than its own place, for each of the rules, from the end that each counts from.
fn oneThatChanges() !void {
    const page = try openPage();
    defer page.close();
    try page.run("document.body.innerHTML = '<div class=list>' + '<p>x</p>'.repeat(1000) + '</div>'; document.body.offsetHeight; document.styleSheets[0].insertRule('.on { --z: 1 }', 0); document.body.offsetHeight; globalThis.one = document.querySelectorAll('p')[499];");
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run("one.className = 'on'; document.body.offsetHeight;");
    }
    // Six rules count: each at most the 500 to its end.
    if (counts.siblings_counted > 6 * 502 + 10) std.debug.print("{d} elements asked for the one beside them for the 500th of 1,000\n", .{counts.siblings_counted});
    try testing.expect(counts.siblings_counted <= 6 * 502 + 10);
    try page.run("check('one changed')");
}

/// Lists in lists, changed at random.
fn changes() !void {
    const page = try openPage();
    defer page.close();
    var numbers = std.Random.DefaultPrng.init(testing.random_seed);
    // (Others in each run: a thousand a day.)
    for (0..3) |_| {
        var buffer: [64]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "globalThis.seed = {d};", .{numbers.random().int(u31)}));
        try page.run(
            \\{
            \\  let s = seed;
            \\  const r = (n) => { s = (Math.imul(s, 1103515245) + 12345) >>> 0; return (s >>> 8) % n; };
            \\  const item = (deep) => { const e = document.createElement(['p', 'div', 'span', 'dl'][r(4)]); if (deep && !r(7)) fill(e, deep - 1); else e.textContent = 'x'; return e; };
            \\  const fill = (e, deep) => { e.className = 'list'; for (let i = r(2) ? r(60) : r(8); i > 0; i--) { e.append(item(deep)); if (!r(3)) e.append(' '); } };
            \\  document.body.textContent = ''; for (let i = 0; i < 3; i++) { const list = document.createElement('div'); fill(list, 3); document.body.append(list); }
            \\  check(`list ${seed}, at first`);
            \\  for (let i = 0; i < 5; i++) {
            \\    for (let k = 1 + r(3); k > 0; k--) {
            \\      const all = document.querySelectorAll('.list > *'), e = all[r(all.length)];
            \\      if (!e) continue;
            \\      switch (r(6)) { case 0: e.remove(); break; case 1: e.after(item(1)); break; case 2: e.parentNode.prepend(e); break; case 3: e.style.color = 'red'; break; case 4: e.parentNode.classList.toggle('other'); break;
            \\        // Some of one list, far from one another, have their rules looked for again, and their places with them.
            \\        case 5: for (let n = 2 + r(3), beside = e.parentNode.children; n > 0; n--) beside[r(beside.length)].classList.toggle('mark'); break; }
            \\    }
            \\    // (An update makes the styles of all that changed in one walk; a script's reads make each by itself.)
            \\    if (r(2)) document.body.offsetHeight;
            \\    check(`list ${seed}, change ${i}`);
            \\  }
            \\}
        );
    }
}

test "the elements that are counted for :nth-child() and those like it grow with the list, not with its square" {
    try helpers.onFreshThread(growsWithTheList);
}

test "one element of a long list that changes counts no more than its own place" {
    try helpers.onFreshThread(oneThatChanges);
}

test "elements of lists that change have the rules of their places" {
    try helpers.onFreshThread(changes);
}
