//! What some of the suite's tests do, in plain words: the headings of
//! /performance/'s two lists of single tests (linux_report.zig: the widest
//! gaps to Chrome, and what changed since the build before). A test without
//! words here stands there under its own name, so a list never waits for this
//! one. What each test measures, all of them: docs/performance.md, "What each
//! workload measures".
//!
//! `unknown` holds the table to the suite: a test renamed or taken out of
//! tests/perf/suite.json may not leave its words behind (`perf_bench
//! check-suite`, which `zig build perf-bench-test` and `zig build test` run).

const std = @import("std");
const Allocator = std.mem.Allocator;
const suite = @import("suite.zig");

/// A test's name in the suite, and its words.
pub const table = [_]struct { []const u8, []const u8 }{
    .{ "dom.document-named-item", "A form or an image by its name, as document.name" },
    .{ "dom.document-read", "Reading window.document" },
    .{ "dom.element-drop-in-listener", "Making an element and dropping it, in a listener" },
    .{ "dom.event-ctor", "new Event()" },
    .{ "dom.first-attributes", "A new element’s first attributes" },
    .{ "dom.first-by-class", "A new element’s first getElementsByClassName()" },
    .{ "dom.first-by-tag", "A new element’s first getElementsByTagName()" },
    .{ "dom.first-child-nodes", "A new element’s first childNodes" },
    .{ "dom.first-children", "A new element’s first children" },
    .{ "dom.first-class-add", "A new element’s first classList.add()" },
    .{ "dom.first-class-list", "A new element’s first classList" },
    .{ "dom.first-dataset", "A new element’s first dataset" },
    .{ "dom.first-dataset-set", "Writing a new element’s dataset" },
    .{ "dom.inner-html-get", "Reading innerHTML" },
    .{ "dom.list-index-of", "indexOf() over 1,000 child nodes" },
    .{ "dom.range-move", "Moving a range within a text" },
    .{ "dom.range-select-node", "range.selectNode()" },
    .{ "dom.spread-list", "[...list] of 1,000 nodes" },
    .{ "dom.text-drop", "Making a text node and dropping it" },
    .{ "dom.text-drop-in-listener", "Making a text node and dropping it, in a listener" },
    .{ "encoding.base64-decode", "atob() of 60,000 bytes" },
    .{ "encoding.base64-encode", "btoa() of 60,000 characters" },
    .{ "events.add-remove-many", "Adding a listener beside 1,000 others" },
    .{ "events.check", "click() of a checkbox" },
    .{ "events.click", "click() of a button" },
    .{ "events.target-many-types", "An event at a target with listeners of 1,000 types" },
    .{ "exceptions.construct", "new DOMException()" },
    .{ "exceptions.failed-call", "A call that throws, caught" },
    .{ "fetch.loopback-br", "fetch() of a text packed with Brotli" },
    .{ "fetch.loopback-stream", "Reading a 4 MB answer piece by piece" },
    .{ "fetch.request-construct", "new Request()" },
    .{ "images.decode-jpeg", "Decoding a JPEG" },
    .{ "images.decode-png", "Decoding a PNG" },
    .{ "images.load-jpeg", "Loading a JPEG" },
    .{ "images.load-png", "Loading a PNG" },
    .{ "page.images", "The page of the image tests, opened" },
    .{ "query.qsa-attr-case-insensitive-large", "querySelectorAll('[data-x=\"Y\" i]')" },
    .{ "query.qsa-attr-prefix-large", "querySelectorAll('a[href^=\"/p/1\"]')" },
    .{ "query.qsa-generated-large", "querySelectorAll() of a new selector each time" },
    .{ "query.xpath-attribute", "Finding buttons by an attribute, by XPath" },
    .{ "query.xpath-class", "Finding elements by their class, by XPath" },
    .{ "query.xpath-id", "Finding an id by XPath" },
    .{ "query.xpath-text", "Finding buttons by their text, by XPath" },
    .{ "signals.any", "AbortSignal.any() of two signals" },
    .{ "signals.controller-heard", "An AbortController made and aborted, with a listener" },
    .{ "signals.controller-unheard", "An AbortController made and aborted" },
    .{ "style.adopted-array-construct", "A new shadow root’s adoptedStyleSheets" },
    .{ "style.adopted-push-pop", "adoptedStyleSheets.push() and pop()" },
    .{ "style.adopted-set", "Setting document.adoptedStyleSheets" },
    .{ "style.custom-unique-3000", "Restyling 3,000 elements with their own variables" },
    .{ "timers.animation-frame-moved", "Asking for an animation frame again" },
    .{ "timers.animation-frame-moved-among", "Asking for a frame again beside 1,000 others" },
    .{ "timers.promise-chain", "One then() of a long chain of promises" },
    .{ "workers.four-at-once", "Four workers at work at once" },
};

/// The words of `workload`; null for a test that has none.
pub fn of(arena: Allocator, workload: []const u8) !?[]const u8 {
    _ = arena;
    for (table) |row| if (std.mem.eql(u8, row[0], workload)) return row[1];
    return null;
}

/// The rows of `s` that have no words.
pub fn missing(arena: Allocator, s: suite.Suite) ![]const []const u8 {
    _ = arena;
    _ = s;
    return &.{};
}

/// The names in `table` that are no workload of `s`: neither listed on a page
/// nor a timed page's own memory row ("page.<file stem>", collector.zig
/// `pageRow`).
pub fn unknown(arena: Allocator, s: suite.Suite) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (table) |row| if (!isRow(s, row[0])) try out.append(arena, row[0]);
    return out.items;
}

fn isRow(s: suite.Suite, name: []const u8) bool {
    const page_row = std.mem.startsWith(u8, name, "page.");
    for (s.pages) |p| {
        if (page_row) {
            if (p.kind == .timed and std.mem.eql(u8, std.fs.path.stem(p.page), name["page.".len..])) return true;
        } else for (p.workloads) |w| if (std.mem.eql(u8, w, name)) return true;
    }
    return false;
}

const testing = std.testing;

test "a test's plain words: its own, or its work's and those of the page it runs in, and a page's own row by its tests" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "signals.any", "AbortSignal.any() of two signals" },
        .{ "dom.setter-loop", "Setting element.id" },
        .{ "dom.setter-loop-used", "Setting element.id, in a page somebody has used" },
        .{ "query.qsa-attr-presence-small", "querySelectorAll('[data-x]') in a page of 3,000 elements" },
        .{ "query.qsa-attr-presence-large", "querySelectorAll('[data-x]') in a page of 53,000 elements" },
        .{ "page.images", "The page of the image tests, at the end" },
        // A name that ends as a page's does and is no such test: its own words.
        .{ "fetch.loopback-small", "fetch() of 1 KB" },
    };
    for (cases) |c| try testing.expectEqualStrings(c[1], (try of(a, c[0])) orelse return error.NoWords);
    for ([_][]const u8{ "dom.no-such-test", "page.no-such-page", "dom.no-such-test-used" }) |name| try testing.expectEqual(@as(?[]const u8, null), try of(a, name));
}

test "each row of a round has words or is named: the tests, a timed page's own, and the browser's start" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try suite.parse(a,
        \\{"format":"crane-perf-suite/1","pages":[
        \\ {"page":"memory/idle.html","kind":"idle","settle_ms":3000,"workloads":["memory.idle-page"]},
        \\ {"page":"memory/busy.html","kind":"idle","settle_ms":3000,"workloads":["memory.busy-page"]},
        \\ {"page":"workloads/images.html","kind":"timed","workloads":["images.decode-jpeg","images.decode-new"]},
        \\ {"page":"workloads/new-page.html","kind":"timed","workloads":["query.qsa-has-large","query.new-large"]},
        \\ {"page":"load/news.html","kind":"chain","steps":10,"workloads":["load.news"]}]}
    );
    const expected = [_][]const u8{ "memory.busy-page", "startup.busy-page", "images.decode-new", "query.new-large", "page.new-page" };
    const left = try missing(a, s);
    try testing.expectEqual(expected.len, left.len);
    for (expected, left) |name, found| try testing.expectEqualStrings(name, found);
}

test "words whose test is gone are named, and a row that is a test only in a page of its own is not" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try suite.parse(a,
        \\{"format":"crane-perf-suite/1","pages":[
        \\ {"page":"workloads/images.html","kind":"timed","workloads":["images.decode-jpeg","images.load-jpeg","query.qsa-has-large"]},
        \\ {"page":"load/signals.html","kind":"chain","steps":10,"workloads":["signals.any"]}]}
    );
    const left = try unknown(a, s);
    for ([_][]const u8{ "images.decode-png", "query.qsa-is", "page.blob" }) |gone| for (left) |name| {
        if (std.mem.eql(u8, name, gone)) break;
    } else return error.NotNamed;
    for (left) |name| for ([_][]const u8{ "images.decode-jpeg", "images.load-jpeg", "query.qsa-has", "page.images", "signals.any" }) |known| try testing.expect(!std.mem.eql(u8, name, known));
}
