//! Lane nl687 (GitHub #687; Refs #604): a live collection the document keeps
//! in a cache is never handed to script again once the collector took its
//! wrapper.
//!
//! getElementsByName, getElementsByTagName(NS), getElementsByClassName and the
//! named-property collections (document[name], window[name],
//! document.all[name]) hand out one collection per (root, argument) from the
//! document's caches (dom.tree_ordered_map: `cachedList`, `cachedCollection`),
//! held weakly. The collection's wrapper owns it: once script drops the
//! wrapper, a collection takes it, and the instance waits for its finalizer at
//! the agent's next safe point - a binding's exit. Between the two, the cache
//! still found the instance (its slot not yet freed), and the next call
//! handed the same instance to script with a NEW wrapper: script saw the
//! object without what the old wrapper carried, and a Debug build failed
//! loudly (isolate_templates.checkNotWrappedAgain: "a NodeList was wrapped
//! again after the collector took its wrapper (its teardown owed)").
//! tests/html/qperf1_name_list_test.zig hit it once in a seeded batch, under
//! the engine's own collection inside its 400-read loop.
//!
//! Each case reads a collection, gives it an expando (or not), drops it, and
//! has the engine collect BY ITSELF - script allocates until the engine has
//! run two full collections, with no binding call between that and the next
//! read, so the collected list's finalizer is still owed when the cache is
//! asked. TestUtils.gc() would not show it: a requested collection runs every
//! finalizer before it returns (finalizer_safe_point.zig), and the cache then
//! finds a freed slot. That case is a guard here too.
//!
//! The [SameObject] collections (children, childNodes, forms, a form's
//! elements, a select's options, labels, a table's rows) are kept by an edge
//! from their owner's wrapper, which the tree walk keeps while the document is
//! reachable: their expando and identity must survive the same collection.
//!
//! A dropped collection may be there still after the engine's own collections
//! (GitHub #2593): those take every word of the native stack for a reference
//! that looks like one (docs/lessons/debugging-cppgc-scans-the-stack-a-stale-
//! pointer-keeps-an-object-through-a-collection.md), and one that an earlier
//! call left there is enough. That is no fault: script then gets the very
//! object that it marked. So each case drops several, of different names, and
//! not all of them may be kept.
//!
//! tests/html is one executable: the engine may already be started.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const natural_collection = @import("natural_collection.zig");

const page_url = "http://nl687-cached-collections.test/page.html";

/// The page: elements every case's collection finds; `collectYoung()`, which
/// allocates small objects until the engine has run two young-generation
/// collections - calling only the probes, builtins that are no binding (they
/// run no finalizer) - and natural_collection.zig's `collectByAllocating()`
/// for full ones.
const page_html =
    \\<!doctype html><body>
    \\<form id=f name=f><input id=i1 name=a class=c><input id=i2 name=a class=c>
    \\<label for=i1>one</label><label for=i1>two</label>
    \\<select id=s><option>x</option><option>y</option></select></form>
    \\<img name=dup><img name=dup><p id=twin></p><p id=twin></p>
    \\<table id=t><tr><td>1</td></tr><tr><td>2</td></tr></table>
    \\<div id=many></div>
    \\<script>
    \\for (let k = 0; k < 8; k++)
    \\  many.innerHTML += `<x${k} name=a${k} class=c${k}></x${k}>`.repeat(2) + `<img name=dup${k}>`.repeat(2) + `<p id=twin${k}></p>`.repeat(2);
    \\globalThis.collectYoung = function () {
    \\  const start = minorCollections();
    \\  let junk = null;
    \\  for (let i = 0; i < 1000; i++) {
    \\    for (let j = 0; j < 10000; j++) junk = { i, j, next: junk && j % 64 ? junk : null };
    \\    if (minorCollections() >= start + 2) break;
    \\  }
    \\  junk = null;
    \\  return minorCollections() - start;
    \\};
++ natural_collection.script ++ "</script>";

/// A page with the probes: they are BORROWED by the realm until the Browser
/// ends, so the Page outlives `browser.deinit()`.
const Page = struct {
    browser: *browser_mod.Browser,
    probes: natural_collection.Probes = .{},

    fn open(self: *Page) !void {
        try self.browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = self.browser.current_context orelse return error.NoPage;
        try context.loadHTML(page_html, .{ .base_url = page_url });
        try loop_settle.settle(self.browser);
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        try self.probes.define(realm);
    }

    fn expect(self: *Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, expected, got)) std.debug.print("script: {s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }
};

/// How the collection is taken between the two reads.
const Collection = enum {
    /// The engine's own full collections (`collectByAllocating()`), with no
    /// binding call before the next read: the dropped collection's finalizer is owed.
    natural,
    /// TestUtils.gc(): every finalizer runs before it returns.
    forced,
    /// The engine's own young-generation collections (`collectYoung()`),
    /// with no binding call before the next read, and no expando on the
    /// collection: an unmodified wrapper, as the 400 reads of
    /// tests/html/qperf1_name_list_test.zig leave theirs.
    young,
};

/// What the second read must give.
const After = enum {
    /// A cache the collection's wrapper owns: once script dropped it, a new
    /// collection - no expando - never the dropped one wrapped again.
    new_object,
    /// A [SameObject] attribute: the same object, its expando kept by the
    /// owner's edge.
    same_object,
};

/// `root` is an expression for the object the collection is read from, held
/// across the collection; `read` an expression over `root` giving the
/// collection, with no other binding call - a binding's exit runs the owed
/// finalizers, and the cache would then find the dropped collection freed;
/// `shape` an expression over `l` that is true when the collection reads
/// what the page holds. The first read marks the collection with an expando
/// and drops it; after the collection, the second read must read right and
/// carry the mark only for a [SameObject] attribute.
fn droppedAcrossCollection(comptime root: []const u8, comptime read: []const u8, comptime shape: []const u8, collection: Collection, after: After) !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    var page: Page = .{ .browser = browser };
    defer browser.deinit();
    try page.open();
    const collect = switch (collection) {
        .natural => "collectByAllocating()",
        .forced => "(TestUtils.gc(), 2)",
        .young => "collectYoung()",
    };
    const mark = if (collection == .young) "" else "l.mark = 'kept';";
    const source = try std.fmt.allocPrint(testing.allocator,
        \\(() => {{
        \\  const root = {s};
        \\  const read = () => {s};
        \\  const ok = (l) => {s};
        \\  (() => {{ const l = read(); if (!ok(l)) throw new Error('first read'); {s} }})();
        \\  const collected = {s};
        \\  const l = read();
        \\  return (collected >= 2) + ':' + ok(l) + ':' + l.mark;
        \\}})()
    , .{ root, read, shape, mark, collect });
    defer testing.allocator.free(source);
    try page.expect(source, switch (after) {
        .new_object => "true:true:undefined",
        .same_object => if (collection == .young) "true:true:undefined" else "true:true:kept",
    });
}

/// The same for eight collections, each of a name of its own, which a cache
/// owns weakly: `read` gives the one for `k`, of two elements. Each is a new
/// one afterwards, without the mark of the dropped one, or that very object
/// (the comment at the top says why) - and not all of them are that.
fn droppedTogether(comptime root: []const u8, comptime read: []const u8) !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    var page: Page = .{ .browser = browser };
    defer browser.deinit();
    try page.open();
    try page.expect("(() => { const root = " ++ root ++ ", read = (k) => " ++ read ++ ";" ++
        \\
        \\  const names = [0, 1, 2, 3, 4, 5, 6, 7], ok = (l) => l.length === 2 && l[0] !== l[1] && l.item(1) === l[1];
        \\  (() => { for (const k of names) { const l = read(k); if (!ok(l)) throw new Error('first read'); l.mark = 'kept ' + k; } })();
        \\  const collected = collectByAllocating();
        \\  const after = names.map((k) => { const l = read(k); return !ok(l) ? 'wrong' : l.mark === undefined ? 'new' : l.mark === 'kept ' + k ? 'kept' : 'of another: ' + l.mark; });
        \\  const others = after.filter((one) => one !== 'new' && one !== 'kept');
        \\  return [collected >= 2, after.includes('new') ? 'some are new' : 'all are kept', ...others].join();
        \\})()
    , "true,some are new");
}

// ---------------------------------------------------------------------------
// The document's weak caches (dom.tree_ordered_map)
// ---------------------------------------------------------------------------

const by_name = "root.getElementsByName('a')";
const by_name_shape = "l.length === 2 && l[0].id === 'i1' && l.item(1).id === 'i2'";

test "getElementsByName after the engine collected the list script dropped: a new list, never the dropped one wrapped again" {
    try droppedTogether("document", "root.getElementsByName('a' + k)");
}

test "getElementsByName after TestUtils.gc() took the list script dropped: a new list" {
    try droppedAcrossCollection("document", by_name, by_name_shape, .forced, .new_object);
}

test "getElementsByName after the engine's young-generation collections took the unmodified list script dropped: a list that reads right" {
    try droppedAcrossCollection("document", by_name, by_name_shape, .young, .new_object);
}

test "getElementsByTagName after the engine's young-generation collections took the unmodified collection script dropped: a collection that reads right" {
    try droppedAcrossCollection("document", "root.getElementsByTagName('input')", "l.length === 2 && l[1].id === 'i2'", .young, .new_object);
}

test "getElementsByTagName after the engine collected the collection script dropped: a new collection, never the dropped one wrapped again" {
    try droppedTogether("document", "root.getElementsByTagName('x' + k)");
}

test "an element's getElementsByTagName after the engine collected the collection script dropped: a new collection" {
    try droppedTogether("document.getElementById('many')", "root.getElementsByTagName('x' + k)");
}

test "getElementsByTagNameNS after the engine collected the collection script dropped: a new collection" {
    try droppedTogether("document", "root.getElementsByTagNameNS('http://www.w3.org/1999/xhtml', 'x' + k)");
}

test "getElementsByClassName after the engine collected the collection script dropped: a new collection" {
    try droppedTogether("document", "root.getElementsByClassName('c' + k)");
}

test "a document's named collection after the engine collected the one script dropped: a new collection" {
    try droppedTogether("document", "root['dup' + k]");
}

test "a window's named collection after the engine collected the one script dropped: a new collection" {
    try droppedTogether("window", "root['twin' + k]");
}

test "document.all's named collection after the engine collected the one script dropped: a new collection" {
    try droppedTogether("document.all", "root.namedItem('dup' + k)");
}

/// A list script still holds is the same object across the collection, its
/// expando with it: only a dropped list is made again.
fn heldAcrossCollection() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    var page: Page = .{ .browser = browser };
    defer browser.deinit();
    try page.open();
    try page.expect(
        \\(() => {
        \\  globalThis.heldList = document.getElementsByName('a');
        \\  heldList.mark = 'kept';
        \\  const collected = collectByAllocating();
        \\  const l = document.getElementsByName('a');
        \\  return (collected >= 2) + ':' + (l === heldList) + ':' + l.mark + ':' + l.length;
        \\})()
    , "true:true:kept:2");
}

test "a getElementsByName list script holds is the same object, expando and all, after the engine's own collections" {
    try heldAcrossCollection();
}

// ---------------------------------------------------------------------------
// [SameObject] collections: kept by their owner
// ---------------------------------------------------------------------------

test "an element's children is the same object, expando and all, after the engine's own collections" {
    try droppedAcrossCollection("document.getElementById('f')", "root.children", "l.length === 5", .natural, .same_object);
}

test "a node's childNodes is the same object, expando and all, after the engine's own collections" {
    try droppedAcrossCollection("document.getElementById('s')", "root.childNodes", "l.length === 2", .natural, .same_object);
}

test "document.forms is the same object, expando and all, after the engine's own collections" {
    try droppedAcrossCollection("document", "root.forms", "l.length === 1 && l.f.id === 'f'", .natural, .same_object);
}

test "a form's elements is the same object, expando and all, after the engine's own collections" {
    try droppedAcrossCollection("document.getElementById('f')", "root.elements", "l.length === 3", .natural, .same_object);
}

test "a select's options is the same object, expando and all, after the engine's own collections" {
    try droppedAcrossCollection("document.getElementById('s')", "root.options", "l.length === 2", .natural, .same_object);
}

test "an input's labels is the same object, expando and all, after the engine's own collections" {
    try droppedAcrossCollection("document.getElementById('i1')", "root.labels", "l.length === 2", .natural, .same_object);
}

test "a table's rows is the same object, expando and all, after the engine's own collections" {
    try droppedAcrossCollection("document.getElementById('t')", "root.rows", "l.length === 2", .natural, .same_object);
}

test "document.all is the same object, expando and all, after the engine's own collections" {
    try droppedAcrossCollection("document", "root.all", "l.length > 10", .natural, .same_object);
}
