//! Lane sel667 round 6 (GitHub #689): matches() and closest() keep the parse
//! of their argument beside its text (dom.CallText.Known), so a page that
//! asks several selectors in turn hashes each once, not once a call.
//! - The parse is one document's: the same String asked of another document's
//!   element, whose cache has another stamp, is asked of that cache.
//! - A cache that frees a parse draws a new stamp, so a text never reads a
//!   freed one; nor one of a document that is gone.
//! - Debug builds compare every kept entry with the one the cache's table has
//!   (SelectorQueryCache.checkKept).
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
/// selector.SelectorQueryCache, by way of the module that gives a document's.
const SelectorQueryCache = std.meta.Child(std.meta.Child(@typeInfo(@TypeOf(dom.tree_ordered_map.selectorCache)).@"fn".return_type.?));
const helpers = @import("edges_node_holders_helpers.zig");

fn stats(page: helpers.Page) SelectorQueryCache.Stats {
    return dom.tree_ordered_map.selectorCache(page.browser.current_context.?.document_instance.?).?.stats();
}

const tree =
    \\document.body.innerHTML = '<section class="s"><p class="a" data-k="v"><i class="b">1</i></p><p class="c">2</p></section>';
    \\globalThis.i = document.querySelector('i');
    \\globalThis.p = document.querySelector('p');
    \\0
;

fn hashedOnce() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(tree);
    const before = stats(page);
    try page.run(
        \\{
        \\  const texts = ['.a', 'p[data-k]', 'section > p', '.none'];
        \\  let yes = 0, near = 0;
        \\  for (let n = 0; n < 400; n++) {
        \\    if (p.matches(texts[n % 4])) yes++;
        \\    if (i.closest(texts[(n + 1) % 4]) === p) near++;
        \\  }
        \\  if (yes !== 300 || near !== 300) throw new Error(yes + ' ' + near);
        \\}
        \\0
    );
    if (builtin.mode != .debug) return;
    const now = stats(page);
    try std.testing.expectEqual(@as(usize, 4), now.misses - before.misses);
    // Once each, and again after a collection emptied the texts; 800 calls.
    const hashed = now.hashes - before.hashes;
    if (hashed > 40) {
        std.debug.print("{d} selector texts hashed in 800 calls of 4 selectors\n", .{hashed});
        return error.TestUnexpectedResult;
    }
}

test "matches() and closest() hash a selector once, not once a call" {
    try helpers.onFreshThread(hashedOnce);
}

fn oneDocuments() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // The same Strings, asked of two documents in turn, one of them in quirks mode; then one of them goes.
    try page.run(
        \\{
        \\  const inner = '<section class="s"><p class="A"><i class="b"></i></p></section>';
        \\  document.body.innerHTML = inner;
        \\  const frame = document.createElement('iframe');
        \\  document.body.append(frame);
        \\  const other = frame.contentDocument;
        \\  if (other.compatMode !== 'BackCompat') throw new Error('the frame is not in quirks mode');
        \\  other.body.innerHTML = inner;
        \\  const mine = document.querySelector('p'), theirs = other.querySelector('p');
        \\  const texts = ['.a', '.A', 'p.a', 'section p'];
        \\  const want = [[false, true, false, true], [true, true, true, true]];
        \\  for (let round = 0; round < 3; round++) for (let t = 0; t < 4; t++) {
        \\    for (let n = 0; n < 2; n++) {
        \\      if (mine.matches(texts[t]) !== want[0][t]) throw new Error('this document ' + texts[t]);
        \\      if (theirs.matches(texts[t]) !== want[1][t]) throw new Error('the frame ' + texts[t]);
        \\      if ((mine.firstChild.closest(texts[t]) === mine) !== want[0][t]) throw new Error('closest here ' + texts[t]);
        \\      if ((theirs.firstChild.closest(texts[t]) === theirs) !== want[1][t]) throw new Error('closest there ' + texts[t]);
        \\    }
        \\  }
        \\  frame.remove();
        \\  for (let n = 0; n < 40; n++) {
        \\    const next = document.createElement('iframe');
        \\    document.body.append(next);
        \\    const q = next.contentDocument.createElement('p');
        \\    q.className = 'A';
        \\    for (let t = 0; t < 3; t++) if (!q.matches(texts[t])) throw new Error('a new frame ' + texts[t]);
        \\    next.remove();
        \\    if (n % 10 === 0) TestUtils.gc();
        \\  }
        \\}
        \\0
    );
}

test "a selector's kept parse is its own document's" {
    try helpers.onFreshThread(oneDocuments);
}

fn freed() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(tree);
    const evicted = stats(page).evictions;
    // More selectors than a document keeps, between two asks of each kept text: every parse is freed at least once.
    try page.run(
        \\{
        \\  const texts = ['.a', 'p.a', 'section > .a', '.a[data-k="v"]', '.c', '.s .a'];
        \\  const want = [true, true, true, true, false, true];
        \\  for (let round = 0; round < 4; round++) {
        \\    for (let t = 0; t < 6; t++) if (p.matches(texts[t]) !== want[t] || (i.closest(texts[t]) === p) !== want[t]) throw new Error(texts[t]);
        \\    for (let n = 0; n < 700; n++) {
        \\      p.matches('.x' + round + '-' + n);
        \\      if (n % 50 === 0) for (let t = 0; t < 6; t++) if (p.matches(texts[t]) !== want[t]) throw new Error(texts[t] + ' at ' + n);
        \\    }
        \\  }
        \\  try { p.matches('.a >'); throw new Error('no SyntaxError'); } catch (e) { if (e.name !== 'SyntaxError') throw e; }
        \\  try { p.matches('.a >'); throw new Error('no SyntaxError'); } catch (e) { if (e.name !== 'SyntaxError') throw e; }
        \\}
        \\0
    );
    if (builtin.mode == .debug) try std.testing.expect(stats(page).evictions - evicted > 1000);
}

test "a selector's kept parse is not read once its cache freed one" {
    try helpers.onFreshThread(freed);
}
