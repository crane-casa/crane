//! The style sheets of a document have its base URL in common (GitHub #1014; dom.kept_url).
//!
//! `new CSSStyleSheet()` took a block of the Browser's heap for the record of the sheet and another one for a copy of the document's base URL,
//! which is its location and its base for good; so did each `<style>`. A block costs 800 to 950 instructions over its life, a quarter of what
//! the sheet took, and a page whose components each have a sheet has hundreds of them.
//!
//! What this file pins:
//! - what a sheet keeps does not grow with the document's base URL, for one that a page makes itself and for a `<style>`;
//! - a sheet keeps the base URL that it was made with, when the document has another one since, and when the document is gone;
//! - one with a base URL of its own has that.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// Every byte of the blocks that the Browser's heap holds now (what a free gave back, quarantined or cached, is not held).
fn heldNow(page: helpers.Page) !usize {
    const heap_engine = page.browser.scope.existingHeapEngine() orelse return error.NoEngine;
    const s = heap_engine.stats();
    return s.node.live_bytes + s.satellite.live_bytes + s.objects.live_bytes + s.general_objects.live_bytes + s.bytes.live_bytes;
}

/// How many bytes of the heap each object of `maker`'s keeps, by two counts: what the first ones set up once is not counted.
fn keptBytes(page: helpers.Page, comptime maker: []const u8) !usize {
    try page.run("globalThis.keep = []; globalThis.make = (n) => { for (let i = 0; i < n; i++) keep.push(" ++ maker ++ "); }; make(50);");
    const before = try heldNow(page);
    try page.run("make(200);");
    const after = try heldNow(page);
    try page.run("keep.length = 0; for (const s of document.querySelectorAll('style')) s.remove();");
    for (0..2) |_| {
        try page.run("collectNow();");
        try page.settle();
    }
    return (after -| before) / 200;
}

const setup =
    \\globalThis.base = document.head.appendChild(document.createElement('base'));
    \\globalThis.baseOf = (length) => { base.href = 'http://a.test/' + 'x'.repeat(length) + '/'; };
;

fn oneUrlForAll() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    var wrong: usize = 0;
    inline for (.{ "new CSSStyleSheet()", "new CSSStyleSheet({ media: 'print', disabled: true })", "document.head.appendChild(Object.assign(document.createElement('style'), { textContent: 'p { color: red }' }))" }) |maker| {
        try page.run("baseOf(5);");
        const short = try keptBytes(page, maker);
        try page.run("baseOf(4000);");
        const long = try keptBytes(page, maker);
        if (long > short + 400) {
            std.debug.print("{s}: {d} bytes each with a base URL of 20 characters, {d} with one of 4,000\n", .{ maker, short, long });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "node650: what a style sheet keeps does not grow with its document's base URL" {
    try helpers.onFreshThread(oneUrlForAll);
}

fn eachKeepsItsOwn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    const said = try page.evaluate(
        \\(() => {
        \\  const p = document.body.appendChild(document.createElement('p'));
        \\  baseOf(3);
        \\  const first = new CSSStyleSheet(), again = new CSSStyleSheet();
        \\  base.href = 'http://b.test/two/';
        \\  const second = new CSSStyleSheet(), own = new CSSStyleSheet({ baseURL: 'its/own/' });
        \\  baseOf(3);
        \\  const third = new CSSStyleSheet();
        \\  const said = [first, again, second, own, third].map((sheet) => {
        \\    sheet.replaceSync('p { background-image: url(i.png) }');
        \\    document.adoptedStyleSheets = [sheet];
        \\    return getComputedStyle(p).backgroundImage;
        \\  });
        \\  document.adoptedStyleSheets = [];
        \\  // A frame that is gone, whose sheets stay.
        \\  const frame = document.body.appendChild(document.createElement('iframe')), inner = frame.contentWindow, made = new inner.CSSStyleSheet();
        \\  const style = inner.document.head.appendChild(inner.document.createElement('style')); style.textContent = 'a { color: red } b { color: red }';
        \\  globalThis.left = [made, style.sheet]; frame.remove();
        \\  return said.join(' ');
        \\})()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("url(\"http://a.test/xxx/i.png\") url(\"http://a.test/xxx/i.png\") url(\"http://b.test/two/i.png\") url(\"http://b.test/two/its/own/i.png\") url(\"http://a.test/xxx/i.png\")", said);
    for (0..3) |_| {
        try page.run("collectNow();");
        try page.settle();
    }
    const rules = try page.evaluate("left[0].replaceSync('i { color: red }'); left.map((sheet) => sheet.cssRules.length).join()");
    defer testing.allocator.free(rules);
    try testing.expectEqualStrings("1,2", rules);
}

test "node650: a style sheet keeps the base URL that it was made with, whatever becomes of the document's" {
    try helpers.onFreshThread(eachKeepsItsOwn);
}
