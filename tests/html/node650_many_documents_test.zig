//! A page of many documents pays for none of them when another one's elements die (GitHub #650; dom.prepared_elements).
//!
//! A document keeps what its next elements are made from, and the storage of its dead ones. The safe point that frees dead
//! elements asked the storage of every document of the Browser, once for each document among the dead: a page that made and
//! removed frames spent 1,000,000 instructions a frame on storages that had never held anything. What this file pins:
//! - a safe point has to do with the documents that made elements since the last one or keep some storage, and with no other;
//! - a document that dies among the dead asks nothing of the rest;
//! - a frame's first document, whose html, head and body the browser makes, prepares nothing: it has one of each.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const prepared_elements = dom.prepared_elements;

fn scopeOf(page: h.Page) !*runtime.BrowserScope {
    return runtime.BrowserScope.ofInstance((try page.node("document")).instance());
}

const documents = 200;

fn asksTheOnesThatMade() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = try scopeOf(page);
    // Each prepared a div and a paragraph, and makes no more.
    try page.run("globalThis.all = [document]; for (let i = 0; i < 200; i++) all.push(document.implementation.createHTMLDocument('')); for (const d of all) for (const name of ['div', 'p']) { d.createElement(name); d.createElement(name); }");
    try page.run("TestUtils.gc(); TestUtils.gc();");
    const before = prepared_elements.opened(scope);
    for (0..5) |_| {
        try page.run("(function () { for (let i = 0; i < 3000; i++) document.createElement('div'); })();");
        try page.run("TestUtils.gc();");
        // Most of them wait for the next ones: this document's storage is opened, and works.
        try testing.expect(prepared_elements.resting(scope) >= 2000);
    }
    const asked = prepared_elements.opened(scope) - before;
    try testing.expect(asked >= 5 and asked < documents / 2);
    // One that begins again is asked again.
    try page.run("(function () { for (let i = 0; i < 3000; i++) all[7].createElement('p'); })(); TestUtils.gc();");
    try testing.expect(prepared_elements.resting(scope) >= 2000);
    // Nobody took one: they go at the next safe point that frees more than an eighth as many, whichever document's those are. (These are
    // too few to leave any.)
    try page.run("(function () { for (let i = 0; i < 800; i++) document.createElement('b'); })(); TestUtils.gc();");
    try testing.expectEqual(@as(usize, 0), prepared_elements.resting(scope));
}

test "node650: a safe point opens the storage of the documents that made elements since the last one, and of no other" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    try h.onFreshThread(asksTheOnesThatMade);
}

fn documentsDie() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = try scopeOf(page);
    try page.run("(function () { for (let i = 0; i < 40; i++) { const d = document.implementation.createHTMLDocument(''); for (const name of ['div', 'p', 'span']) { d.createElement(name); d.createElement(name); } } })();");
    const before = prepared_elements.opened(scope);
    try page.run("TestUtils.gc(); TestUtils.gc();");
    // Each document made some since the last safe point: it is opened with the first of the dead, and closed with nothing in it.
    try testing.expect(prepared_elements.opened(scope) - before <= 40 * 3 + 40);
}

test "node650: a document that dies has the storage of no other opened" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    try h.onFreshThread(documentsDie);
}

fn aFramesFirstDocument() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run("globalThis.frame = document.createElement('iframe'); document.body.append(frame);");
    const node = try page.node("frame.contentDocument");
    try testing.expectEqual(null, prepared_elements.of(node));
    // Made by script or by the browser: a document has one of each.
    try page.run("for (const name of ['html', 'head', 'body', 'title']) frame.contentDocument.createElement(name);");
    try testing.expectEqual(null, prepared_elements.of(node));
    try page.run("frame.contentDocument.createElement('div');");
    try testing.expect(prepared_elements.of(node) != null);
}

test "node650: a frame's first document prepares nothing until an element of some other name is made in it" {
    try h.onFreshThread(aFramesFirstDocument);
}
