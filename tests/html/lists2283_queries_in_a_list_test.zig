//! A page that listens on a list asks at each click which of its buttons it was: `list.querySelectorAll('.toggle')` (GitHub #2283). Once the
//! class has a list of its own (dom.query_index), the elements inside the one that asks are a part of it, one after another in the order of the
//! tree: they are taken as they stand, and the inside of the element is not walked.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

fn visited(page: helpers.Page) usize {
    return dom.tree_ordered_map.queryStats(page.browser.current_context.?.document_instance.?).visited;
}

const page_start =
    \\document.body.innerHTML = '<p class=toggle></p>' + '<div><b>x</b><i>y</i></div>'.repeat(1000) + '<ul id=list></ul><p class=destroy></p>';
    \\const list = document.getElementById('list');
    \\globalThis.make = (n) => { list.innerHTML = Array.from({ length: n }, (_, i) => `<li data-id=${i}><div class=view><input class=toggle type=checkbox><label>x</label><button class=destroy></button></div></li>`).join(''); };
    \\globalThis.asks = (n) => { for (const name of ['.toggle', '.destroy']) { const found = list.querySelectorAll(name); if (found.length !== n || found[0] !== list.querySelector(name) || found[n - 1].closest('li') !== list.lastChild) throw new Error(name + ' ' + found.length); } };
;

const clicks = [_]struct { what: []const u8, click: []const u8, asked: usize }{
    .{ .what = "nothing changes", .click = "", .asked = 100 },
    .{ .what = "a row is completed", .click = "list.querySelector(`[data-id=\"${i}\"]`).classList.add('completed');", .asked = 100 },
    .{ .what = "a row is taken out", .click = "list.querySelector(`[data-id=\"${i}\"]`).remove(); left--;", .asked = 100 },
};

fn listIsAsked() !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    var failed = false;
    for (clicks) |row| {
        // The lists are paid for by the first questions.
        try page.run("make(100); for (let i = 0; i < 60; i++) asks(100);");
        const before = visited(page);
        const source = try std.fmt.allocPrint(testing.allocator, "{{ let left = 100; for (let i = 0; i < 25; i++) {{ {s} asks(left); }} }}", .{row.click});
        defer testing.allocator.free(source);
        try page.run(source);
        const walked = visited(page) - before;
        // Two questions for all and two for the first a click, and one for the row by its number.
        if (walked <= 25 * 64 * 5) continue;
        std.debug.print("{s}: {d} elements were walked over in 25 clicks\n", .{ row.what, walked });
        failed = true;
    }
    try testing.expect(!failed);
}

test "a class that is asked for again inside a list is answered from the class's own list" {
    try helpers.onFreshThread(listIsAsked);
}

/// Where the finds stand to the element that asks: all of them inside, some before it and behind it, none, itself among them, in one another.
fn answersAreTheWalks() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const row = (n) => `<section><div class="a box"><p class=a></p><p class=b><i class=a></i></p></div></section>`.repeat(n);
        \\document.body.innerHTML = `<main>${row(30)}</main><main id=second class=a>${row(80)}</main><main id=none><p></p></main><main>${row(5)}</main>`;
        \\const scopes = [...document.querySelectorAll('main, main > section:nth-child(7n), .box:has(.b), #none p')];
        \\for (let round = 0; round < 40; round++) for (const name of ['.a', '.b', '.box.a', 'p.a', '[class~=a]', '[class]']) for (const scope of scopes.slice(0, round < 30 ? 4 : 60)) {
        \\  const got = [...scope.querySelectorAll(name)], first = scope.querySelector(name);
        \\  const want = [...scope.getElementsByTagName('*')].filter((e) => e.matches(name));
        \\  if (got.length !== want.length || got.some((e, i) => e !== want[i]) || first !== (want[0] ?? null)) throw new Error(`${name} in ${scope.localName}#${scope.id}: ${got.length}, not ${want.length}`);
        \\  if (round === 35 && scope.id === 'second') { scope.children[3].remove(); scope.prepend(scope.children[9]); }
        \\}
    );
}

test "the finds inside an element are the ones that a walk finds, wherever the class's others stand" {
    try helpers.onFreshThread(answersAreTheWalks);
}
