//! A ::before, an ::after or a ::marker takes the rules that an earlier one of an element like its own matched, as elements do of one another (style/match_sharing.zig; GitHub
//! #2252): a page of a thousand like rows with a rule for ::before matched it a thousand times.
//!
//! Debug builds match each that takes them in full as well, and panic where another declaration, or a state that was not read, comes of it.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn rareOf(page: helpers.Page) !*dom.style.engine.StyleEngine.Rare {
    return (dom.style.engine.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine).rare orelse error.NoRareState;
}

fn thousandRows() !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = `<style>li::before { content: 'a' } .row::after { content: 'b'; color: rgb(1, 2, 3) } .list .row::before { color: rgb(4, 5, 6) } li::marker { color: red }</style>`;
        \\document.body.innerHTML = '<ul class=list>' + '<li class=row>x</li>'.repeat(1000) + '</ul>';
        \\document.body.offsetHeight;
    );
    try page.settle();
    const rare = try rareOf(page);
    errdefer std.debug.print("of 1,000 rows {d} pseudo-elements were matched in full, and {d} took the answers\n", .{ rare.pseudo_matches, rare.shared_pseudo_matches });
    try testing.expect(rare.pseudo_matches <= 3 * 40);
    try testing.expect(rare.shared_pseudo_matches >= 2 * 900);
}

test "the pseudo-elements of a thousand like rows are matched for a few of them" {
    try helpers.onFreshThread(thousandRows);
}

/// Rules that say something of one row which its path does not: each is asked again.
const pages = [_]struct { what: []const u8, css: []const u8, body: []const u8 = "'<ul>' + '<li class=row>x</li>'.repeat(40) + '</ul>'", change: []const u8 = "", want: []const u8 }{
    .{ .what = "its place", .css = ".row:nth-child(odd)::before { content: 'odd' } .row:last-child::before { content: 'last' }", .want = "19 none, 20 \"odd\", 1 \"last\"" },
    .{ .what = "its sibling", .css = ".row::before { content: 'a' } .row + .on + .row::before { content: 'behind' }", .change = "rows[7].classList.add('on');", .want = "39 \"a\", 1 \"behind\"" },
    .{ .what = "a state of its own", .css = ".row::before { content: 'a' } .row:focus::before { content: 'focus' }", .change = "rows[9].tabIndex = 0; rows[9].focus();", .want = "39 \"a\", 1 \"focus\"" },
    .{ .what = "what is in it", .css = ".row::before { content: 'a' } .row:has(b)::before { content: 'has' }", .change = "rows[3].innerHTML = '<b>y</b>';", .want = "39 \"a\", 1 \"has\"" },
    .{ .what = "an attribute's value", .css = ".row::before { content: 'a' } .row[title='t5']::before { content: 'five' }", .change = "rows.forEach((row, i) => { row.title = 't' + i; });", .want = "39 \"a\", 1 \"five\"" },
    .{ .what = "a style attribute, which is none of theirs", .css = ".row::before { content: 'a'; color: inherit }", .change = "rows.forEach((row, i) => { row.style.order = i; });", .want = "40 \"a\"" },
    .{ .what = "the size of a container", .css = ".box { container-type: inline-size; width: 100px } .wide { width: 900px } .row::before { content: 'a' } @container (min-width: 500px) { .row::before { content: 'wide' } }", .body = "'<div class=box><p class=row>x</p></div>'.repeat(20) + '<div class=\"box wide\"><p class=row>x</p></div>'.repeat(20)", .want = "20 \"a\", 20 \"wide\"" },
    .{ .what = "a scope", .css = ".row::before { content: 'a' } @scope (.on) { .row::before { content: 'scoped' } }", .body = "'<div><p class=row>x</p></div>'.repeat(20) + '<div class=on><p class=row>x</p></div>'.repeat(20)", .want = "20 \"a\", 20 \"scoped\"" },
    .{ .what = "a rule that goes", .css = ".row::before { content: 'a' } .row::before { content: 'b' }", .change = "document.styleSheets[0].deleteRule(1);", .want = "40 \"a\"" },
};

fn eachItsOwn() !void {
    for (pages) |row| {
        errdefer std.debug.print("{s}\n", .{row.what});
        const page = try helpers.Page.open();
        defer page.close();
        const source = try std.fmt.allocPrint(testing.allocator,
            \\(() => {{
            \\  document.head.innerHTML = `<style>{s}</style>`; document.body.innerHTML = {s};
            \\  const rows = [...document.querySelectorAll('.row')];
            \\  const said = () => {{ document.body.offsetHeight; const seen = new Map(); for (const row of rows) {{ const c = getComputedStyle(row, '::before').content; seen.set(c, (seen.get(c) ?? 0) + 1); }} return [...seen].map(([c, n]) => `${{n}} ${{c}}`).sort((a, b) => 0).join(', '); }};
            \\  said(); {s} said(); return said();
            \\}})()
        , .{ row.css, row.body, row.change });
        defer testing.allocator.free(source);
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        var parts = std.mem.splitSequence(u8, row.want, ", ");
        while (parts.next()) |part| {
            if (std.mem.indexOf(u8, got, part) == null) {
                std.debug.print("{s}, not {s}\n", .{ got, row.want });
                return error.OtherPseudoElements;
            }
        }
        try testing.expectEqual(std.mem.count(u8, row.want, ", "), std.mem.count(u8, got, ", "));
    }
}

test "a pseudo-element that takes another one's rules is asked again what its element's path does not say" {
    try helpers.onFreshThread(eachItsOwn);
}

/// The rules of other trees say what they say of one element, and come after those that are taken.
fn otherTrees() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const got = try page.evaluate(
        \\(() => {
        \\  document.head.innerHTML = `<style>x-row::before { content: 'page' } x-row::part(end)::after { content: 'part' } .in::before { content: 'light' }</style>`;
        \\  document.body.innerHTML = '<x-row><i class=in>x</i></x-row>'.repeat(30);
        \\  const hosts = [...document.querySelectorAll('x-row')], shadows = hosts.map((host, i) => { const s = host.attachShadow({ mode: 'open' }); s.innerHTML = `<style>:host::before { content: 'host'; order: 3 } ::slotted(.in)::before { content: 'slotted'; order: 4 } b::after { content: 'own' }</style><b part=${i % 2 ? 'end' : 'other'}>y</b><slot></slot>`; return s; });
        \\  document.body.offsetHeight;
        \\  const all = (list, part) => [...new Set(list.map((e) => { const s = getComputedStyle(e, part); return s.content + s.order; }))].sort().join();
        \\  return [all(hosts, '::before'), all([...document.querySelectorAll('.in')], '::before'), all(shadows.map((s) => s.querySelector('b')), '::after')].join(' | ');
        \\})()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("\"page\"3 | \"light\"4 | \"own\"0,\"part\"0", got);
}

test "the rules of other trees are matched for each pseudo-element" {
    try helpers.onFreshThread(otherTrees);
}
