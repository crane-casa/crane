//! What a document keeps of the searches that a page has made (GitHub #2424): nothing but what the page keeps the lists of. The answer
//! of a search is remembered beside its text's parse for as long as a list of it lives, and no longer: a thousand different searches
//! left the document with arrays that nobody asked for again. And the document's book of the static lists that count on a tree of it,
//! which grew with every list of a loop that asks the same again, is as long as the lists that stand.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

/// How many searches `script` makes in `page`.
fn searches(page: helpers.Page, script: []const u8) !u64 {
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    try page.run(script);
    return counts.searches;
}

const page_start =
    \\document.body.innerHTML = '<p></p>'.repeat(20);
    \\globalThis.must = (what, right) => { if (!right) throw new Error(what); };
    \\globalThis.ask = (i) => document.querySelectorAll(`p:not(.x${i})`);
;

fn differentSearches() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    try page.run("(() => { for (let i = 0; i < 1000; i++) ask(i); })()");
    try page.run("collectNow()");
    // The last of them have their parses still.
    try testing.expectEqual(@as(u64, 100), try searches(page, "for (let i = 900; i < 1000; i++) must('all', ask(i).length === 20);"));
    // The list of one is kept: that one is answered, however often the engine collects, and by the list of the answer too.
    try page.run("globalThis.kept = ask(999); collectNow();");
    try testing.expectEqual(@as(u64, 0), try searches(page, "must('one of its own', ask(999) !== kept); kept = ask(999); must('all', kept.length === 20);"));
    try page.run("collectNow()");
    try testing.expectEqual(@as(u64, 0), try searches(page, "must('all', ask(999).length === 20)"));
    try page.run("kept = null; collectNow();");
    try testing.expectEqual(@as(u64, 1), try searches(page, "must('all', ask(999).length === 20)"));
}

test "an answer is kept as long as a list of it, and no longer" {
    try helpers.onFreshThread(differentSearches);
}

fn sameSearch() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    const document = page.browser.current_context.?.document_instance.?;
    const book = dom.tree_ordered_map.treeLists(document).?;
    try page.run("(() => { for (let i = 0; i < 4000; i++) ask(0); })(); globalThis.kept = [ask(0), ask(1)];");
    try testing.expect(book.entries.items.len > 4000);
    // The engine collects, and the event loop turns.
    try page.run("collectNow()");
    try page.turn();
    try testing.expect(book.entries.items.len >= 2 and book.entries.items.len < 16);
    try testing.expect(book.entries.capacity <= 64);
    // Or the page rests.
    try page.run("(() => { for (let i = 0; i < 4000; i++) ask(0); })(); collectNow();");
    try testing.expect(book.entries.capacity > 4000);
    dom.query_index.releaseAll(runtime.BrowserScope.ofInstance(document));
    try testing.expect(book.entries.items.len >= 2 and book.entries.items.len < 16);
    try testing.expect(book.entries.capacity <= 64);
    // Those that stand are in it still: each holds its elements once one of them leaves.
    try page.run("const named = [...kept[0]]; document.body.firstChild.remove(); collectNow(); for (const list of kept) must('what was found', list.length === 20 && named.every((e, i) => list[i] === e)); must('19', ask(0).length === 19);");
}

test "the book of the static lists of a document is as long as the lists that stand" {
    try helpers.onFreshThread(sameSearch);
}

/// A page that asks the same again and again drops every list, and the engine collects in the middle of it (GitHub #2479).
fn askedAcrossCollections() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_start);
    const scope = runtime.BrowserScope.ofInstance(page.browser.current_context.?.document_instance.?);
    try testing.expectEqual(@as(u64, 2), try searches(page, "(() => { for (let i = 0; i < 6; i++) ask(i % 2); })()"));
    for (0..3) |_| {
        try page.run("collectNow()");
        dom.query_index.collectionOver(scope);
        try testing.expectEqual(@as(u64, 0), try searches(page, "(() => { must('all', ask(0).length === 20 && ask(1).length === 20); })()"));
    }
}

test "a page that asks the same again after a collection is answered at once" {
    try helpers.onFreshThread(askedAcrossCollections);
}
