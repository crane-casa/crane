//! When the table goes by which a document's parsers share attribute blocks (dom.attribute_block_cache, GitHub #2343): once
//! the page has come to rest, or the system is short of memory, and not before; and what it costs a page that sets markup
//! again and again without a rest. That one block is shared, and that the document's end ends the cache:
//! nd2_document_attribute_cache_test.zig.
//!
//! No page sees any of it, so the tests ask the blocks of the elements that script kept, and the Browser's list of caches.
//! Nothing here waits for time to pass: a rest is a loop that is told that it has had nothing to do since long ago.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const blocks = dom.attribute_block_cache;

fn scopeOf(page: helpers.Page) !*runtime.BrowserScope {
    const context = page.browser.current_context orelse return error.NoPage;
    return runtime.BrowserScope.ofInstance(context.document_instance orelse return error.NoDocument);
}

/// The page comes to rest: its loop turns until it finds nothing to do, and is told that it has had nothing to do for long.
fn rest(page: helpers.Page) !void {
    const loop = page.browser.event_loop orelse return error.NoEventLoop;
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the page to rest")) {
        loop.memory_idle = .{ .idle_since_ns = 0 };
        _ = loop.runOnceBlocking(5);
        // (Work ends a rest, and it begins anew.)
        if (loop.memory_idle.idle_since_ns != null) return;
    }
    return error.TimedOut;
}

/// A page that comes to rest only where the test says so, however slow the machine is.
fn open() !helpers.Page {
    const page = try helpers.Page.open();
    if (page.browser.event_loop) |loop| loop.memory_idle = .{ .armed = false };
    return page;
}

fn blockOf(page: helpers.Page, source: []const u8) !*const dom.element_data.AttributeList {
    const held = try page.browser.evaluateScript(source);
    defer held.release();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const element = engine.convertToPlatformObject(realm, held.borrow()) orelse return error.NotAPlatformObject;
    return (dom.element_data.of(element) orelse return error.NotAnElement).data.attrs orelse error.NoAttributes;
}

fn everyDocumentsGoes() !void {
    const page = try open();
    defer page.close();
    // The page's, a frame's and one that DOMParser made. A document without an attribute has none.
    try page.run(
        \\const row = '<p class=row title=t></p>';
        \\document.body.innerHTML = '<iframe></iframe>' + row.repeat(3);
        \\frames[0].document.body.innerHTML = row.repeat(3);
        \\globalThis.parsed = new DOMParser().parseFromString(row.repeat(3), 'text/html');
        \\globalThis.plain = new DOMParser().parseFromString('<p>text</p>', 'text/html');
    );
    const scope = try scopeOf(page);
    try testing.expectEqual(3, blocks.count(scope));
    const block = try blockOf(page, "document.body.lastChild");
    try testing.expectEqual(4, block.holders);
    try rest(page);
    try testing.expectEqual(0, blocks.count(scope));
    // The block is its elements', which have what they had.
    try testing.expectEqual(3, block.holders);
    try page.run("if (document.querySelectorAll('p.row[title=t]').length !== 3 || parsed.body.lastChild.outerHTML !== '<p class=\"row\" title=\"t\"></p>') throw new Error('changed');");
    // The next parse begins again, and only its own document's.
    try page.run("document.body.lastChild.insertAdjacentHTML('afterend', row.repeat(1000));");
    try testing.expectEqual(1, blocks.count(scope));
    try testing.expect(try blockOf(page, "document.body.lastChild") == try blockOf(page, "document.body.lastChild.previousSibling"));
    try testing.expect(try blockOf(page, "document.body.lastChild") != block);
}

test "attribute blocks: when the page rests, the tables of all its documents go, and the next parse makes one" {
    try helpers.onFreshThread(everyDocumentsGoes);
}

fn shortOfMemory() !void {
    const page = try open();
    defer page.close();
    try page.run("document.body.innerHTML = '<p class=row title=t></p>'.repeat(3);");
    const scope = try scopeOf(page);
    try testing.expectEqual(1, blocks.count(scope));
    page.browser.notifyMemoryPressure(.critical);
    try page.settle();
    try testing.expectEqual(0, blocks.count(scope));
}

test "attribute blocks: a critical memory notice ends the tables" {
    try helpers.onFreshThread(shortOfMemory);
}

fn openParserKeepsItsTable() !void {
    const page = try open();
    defer page.close();
    try page.run("document.body.innerHTML = '<iframe></iframe><p class=row></p>'; globalThis.doc = frames[0].document; doc.open(); doc.write('<body><p class=row title=t></p>');");
    const scope = try scopeOf(page);
    try testing.expectEqual(2, blocks.count(scope));
    // The page rests in the middle of the frame's parse: the page's own goes, the parser's stays, and is found by what comes.
    try rest(page);
    try testing.expectEqual(1, blocks.count(scope));
    try page.run("doc.write('<p class=row title=t></p>');");
    try testing.expect(try blockOf(page, "doc.body.firstChild") == try blockOf(page, "doc.body.lastChild"));
    try testing.expectEqual(1, blocks.count(scope));
    // Its time was over: it goes with its run.
    try page.run("doc.close();");
    try testing.expectEqual(0, blocks.count(scope));
}

test "attribute blocks: a parser that is still open keeps its table over a rest, and no longer" {
    try helpers.onFreshThread(openParserKeepsItsTable);
}

fn againAndAgain() !void {
    const page = try open();
    defer page.close();
    // A list that is set anew two thousand times, some of whose attributes are the same each time and some never. The page has no
    // rest: no loop turns in between. What it dropped is collected now and then, as on any page.
    try page.run(
        \\globalThis.host = document.body.appendChild(document.createElement('div')); globalThis.round = 0;
        \\globalThis.set = () => { round++; host.innerHTML = Array.from({ length: 20 }, (_, i) => `<p class=row title=t></p><p id=r${round}-${i}></p>`).join(''); };
        \\set(); globalThis.first = host.firstChild;
    );
    const block = try blockOf(page, "first");
    const document = page.browser.current_context.?.document_instance.?;
    const shared = dom.document_state.Registry.get(document).?.interaction_state.?;
    var most: usize = 0;
    for (0..200) |_| {
        try page.run("for (let i = 0; i < 10; i++) set(); TestUtils.gc();");
        most = @max(most, (shared.attribute_blocks orelse return error.NoCache).blocks.heap_slots.len);
        // The row's block is found every time: the first round's is the last one's.
        try testing.expect(try blockOf(page, "host.lastChild.previousSibling") == block);
    }
    // 40,000 other blocks came and went. Those of ten rounds are 200, and a table for them is 1,024 places at the most.
    if (most > 1024) std.debug.print("{d} places\n", .{most});
    try testing.expect(most <= 1024);
}

test "attribute blocks: markup that is set again and again finds its blocks, and the table does not grow by it" {
    try helpers.onFreshThread(againAndAgain);
}

/// One turn of a page that is never at rest: a turn with nothing to do does not begin one.
fn busyTurn(page: helpers.Page) !void {
    const loop = page.browser.event_loop orelse return error.NoEventLoop;
    loop.memory_idle = .{ .armed = false };
    _ = loop.runOnceBlocking(0);
}

fn neverAtRest() !void {
    const page = try open();
    defer page.close();
    // A large list whose rows are all different is shown and goes. After it the page draws something at every frame, and sets no markup.
    try page.run(
        \\const list = (count, tag) => Array.from({ length: count }, (_, i) => `<p id=${tag}${i} title=t></p>`).join('');
        \\globalThis.kept = document.body.appendChild(document.createElement('div')); kept.innerHTML = list(500, 'kept');
        \\globalThis.host = document.body.appendChild(document.createElement('div')); host.innerHTML = list(5000, 'gone');
    );
    const document = page.browser.current_context.?.document_instance.?;
    const shared = dom.document_state.Registry.get(document).?.interaction_state.?;
    const cache = shared.attribute_blocks orelse return error.NoCache;
    try testing.expectEqual(5500, cache.blocks.count);
    const block = try blockOf(page, "kept.firstChild");
    try page.run("host.replaceChildren();");
    // Collections come as the page works. What each found dead ends in the turns behind it.
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the blocks that no element holds to go")) {
        if (cache.blocks.count == 500) break;
        try page.run("TestUtils.gc();");
        try busyTurn(page);
    } else return error.TheBlocksAreKept;
    // The table is the same one, no longer than the blocks in use need, and finds them.
    try testing.expectEqual(cache, shared.attribute_blocks);
    try testing.expect(cache.blocks.heap_slots.len <= 1024);
    try page.run("host.innerHTML = '<p id=kept0 title=t></p>';");
    try testing.expectEqual(block, try blockOf(page, "host.firstChild"));
    // Its blocks are in use, so it is looked through ever less often: from here on a pass over it is for nothing.
    var passes: usize = 0;
    var collections: usize = 0;
    while (collections < 200) : (collections += 1) {
        const left = cache.left;
        blocks.collectionOver(try scopeOf(page));
        passes += @intFromBool(cache.left >= left);
    }
    try testing.expect(passes <= 12);
    try testing.expectEqual(500, cache.blocks.count);
    // A small table is left as it is: its blocks may be asked for again.
    try page.run("kept.replaceChildren();");
    const few = blocks.DocumentCache.small;
    while (waiting.on("the last blocks to go")) {
        if (cache.blocks.count <= few) break;
        try page.run("TestUtils.gc();");
        try busyTurn(page);
    } else return error.TheBlocksAreKept;
}

test "attribute blocks: on a page that is never at rest a large table lets go of the blocks that no element holds any more" {
    try helpers.onFreshThread(neverAtRest);
}
