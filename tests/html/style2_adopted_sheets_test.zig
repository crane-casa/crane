//! GitHub #659: document.adoptedStyleSheets and a shadow root's
//! (CSSOM 6.2.3, an ObservableArray<CSSStyleSheet>) set, reordered, set to
//! the list they hold, pushed and popped - each with the cascade read after
//! it - and what a set that changes nothing costs.
//!
//! The attribute setter (WebIDL 4.5.10.10) converts its value to
//! sequence<CSSStyleSheet> through the value's iterator (3.2.21). The adapter
//! reads an Array whose iteration is the default one by index instead - what
//! that iterator does (tests/v8/style2_sequence_test.zig) - only while V8's
//! ArrayIteratorLookupChain protector holds, which it learns from the
//! isolate's use counter: v8 15.7.112.43 src/execution/protectors.cc
//! Protectors::Invalidate##name (lines 48-59) calls
//! isolate->CountUsage(kInvalidated##name##Protector), and
//! src/objects/lookup.cc LookupIterator::InternalUpdateProtector (lines
//! 296-355) invalidates ArrayIteratorLookupChain when an @@iterator is set on
//! any JSArray (Array.prototype included) or `next` on an array iterator or
//! %ArrayIteratorPrototype%, and src/objects/js-objects.cc line 1013 when one
//! of them is deleted. The route tests below patch each of those and assert
//! that the patched code runs: if a V8 update stops counting an
//! invalidation, they fail here instead of Crane ignoring the patch. RUN
//! THEM ON EVERY V8 UPDATE. Each runs in a Browser of its own on a thread of
//! its own: the protector is the isolate's, and once invalidated it stays so.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const runtime = @import("runtime");

fn onFreshThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,
        fn thread(self: *@This()) void {
            body() catch |err| {
                self.failure = err;
            };
        }
    };
    var r: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&r});
    thread.join();
    if (r.failure) |err| {
        std.debug.print("failed with {s}\n", .{@errorName(err)});
        return err;
    }
}

/// A Browser on a page with three constructed sheets (`s[0]`..`s[2]`, each
/// making #t a colour), a document sheet making it rgb(9, 9, 9), a shadow
/// root (`root`) with an element of its own, and `color()` / `inner()`
/// reading #t's and the shadow element's computed colour.
fn openPage() !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(
        \\<!doctype html><title>style2</title><style>#t, #u { color: rgb(9, 9, 9); }</style><div id=t></div><div id=host></div>
        \\<script>
        \\  globalThis.s = [0, 1, 2].map((i) => { const x = new CSSStyleSheet(); x.replaceSync('#t, #u { color: rgb(' + i + ', 0, 0); }'); return x; });
        \\  globalThis.root = document.getElementById('host').attachShadow({ mode: 'open' });
        \\  root.innerHTML = '<div id=u></div>';
        \\  globalThis.color = () => getComputedStyle(document.getElementById('t')).color;
        \\  globalThis.inner = () => getComputedStyle(root.getElementById('u')).color;
        \\</script>
    , .{ .base_url = "http://example.test/style2" });
    return browser;
}

fn expectEval(browser: *browser_mod.Browser, source: []const u8, expected: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const result = try page.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(result);
    if (!std.mem.eql(u8, expected, result)) std.debug.print("script: {s}\n", .{source});
    try testing.expectEqualStrings(expected, result);
}

fn engine(browser: *browser_mod.Browser) !*dom.style.engine.StyleEngine {
    const document = browser.current_context.?.document_instance orelse return error.NoDocument;
    return dom.style.engine.engineOf(document) orelse error.NoStyleEngine;
}

test "document.adoptedStyleSheets set, reordered, set again, pushed, popped and emptied: the cascade follows each" {
    try onFreshThread(struct {
        fn body() !void {
            const browser = try openPage();
            defer browser.deinit();
            try expectEval(browser, "color()", "rgb(9, 9, 9)");
            // The later sheet wins.
            try expectEval(browser, "document.adoptedStyleSheets = [s[0], s[1]]; color()", "rgb(1, 0, 0)");
            try expectEval(browser, "document.adoptedStyleSheets = [s[1], s[0]]; color()", "rgb(0, 0, 0)");
            // The list it holds, given again.
            try expectEval(browser, "document.adoptedStyleSheets = [s[1], s[0]]; color()", "rgb(0, 0, 0)");
            try expectEval(browser, "document.adoptedStyleSheets = document.adoptedStyleSheets; color()", "rgb(0, 0, 0)");
            try expectEval(browser, "document.adoptedStyleSheets.push(s[2]); color()", "rgb(2, 0, 0)");
            try expectEval(browser, "document.adoptedStyleSheets.pop(); color()", "rgb(0, 0, 0)");
            // A sheet listed twice: its later place is the one that counts.
            try expectEval(browser, "document.adoptedStyleSheets = [s[0], s[1], s[0]]; color()", "rgb(0, 0, 0)");
            try expectEval(browser, "document.adoptedStyleSheets = [s[0], s[1]]; color()", "rgb(1, 0, 0)");
            try expectEval(browser, "document.adoptedStyleSheets = []; color()", "rgb(9, 9, 9)");
            try expectEval(browser, "document.adoptedStyleSheets = []; color()", "rgb(9, 9, 9)");
            // A value that is no CSSStyleSheet throws, and the list stays
            // as it was.
            try expectEval(browser,
                \\document.adoptedStyleSheets = [s[2]];
                \\let thrown = 'none';
                \\try { document.adoptedStyleSheets = [s[2], s[2]]; document.adoptedStyleSheets = [s[2], { not: 'a sheet' }]; } catch (e) { thrown = e.name; }
                \\[thrown, document.adoptedStyleSheets.length, color()].join('|')
            , "TypeError|2|rgb(2, 0, 0)");
        }
    }.body);
}

test "a shadow root's adoptedStyleSheets set, reordered, set again, pushed and popped: its tree's cascade follows each" {
    try onFreshThread(struct {
        fn body() !void {
            const browser = try openPage();
            defer browser.deinit();
            try expectEval(browser, "inner()", "rgb(0, 0, 0)");
            try expectEval(browser, "root.adoptedStyleSheets = [s[0], s[1]]; inner()", "rgb(1, 0, 0)");
            try expectEval(browser, "root.adoptedStyleSheets = [s[1], s[0]]; inner()", "rgb(0, 0, 0)");
            try expectEval(browser, "root.adoptedStyleSheets = [s[1], s[0]]; inner()", "rgb(0, 0, 0)");
            try expectEval(browser, "root.adoptedStyleSheets.push(s[2]); inner()", "rgb(2, 0, 0)");
            try expectEval(browser, "root.adoptedStyleSheets.pop(); inner()", "rgb(0, 0, 0)");
            // The document's adopted sheets reach no shadow tree.
            try expectEval(browser, "root.adoptedStyleSheets = []; document.adoptedStyleSheets = [s[2]]; [inner(), color()].join('|')", "rgb(0, 0, 0)|rgb(2, 0, 0)");
        }
    }.body);
}

test "setting adoptedStyleSheets to the list it holds changes no sheet: the document's sheets stay current" {
    try onFreshThread(struct {
        fn body() !void {
            const browser = try openPage();
            defer browser.deinit();
            try expectEval(browser, "document.adoptedStyleSheets = [s[0], s[1]]; color()", "rgb(1, 0, 0)");
            const e = try engine(browser);
            const before = e.sheets_version;
            try expectEval(browser, "document.adoptedStyleSheets = [s[0], s[1]]; document.adoptedStyleSheets.length", "2");
            try testing.expectEqual(before, e.sheets_version);
            try expectEval(browser, "document.adoptedStyleSheets = document.adoptedStyleSheets; color()", "rgb(1, 0, 0)");
            try testing.expectEqual(before, e.sheets_version);
            // A reorder is a change.
            try expectEval(browser, "document.adoptedStyleSheets = [s[1], s[0]]; color()", "rgb(0, 0, 0)");
            try testing.expect(e.sheets_version != before);
        }
    }.body);
}

test "a reorder of the document's adopted sheets keeps the generation: only what the moved sheets' rules reach resolves again" {
    try onFreshThread(struct {
        fn body() !void {
            const browser = try openPage();
            defer browser.deinit();
            try expectEval(browser, "document.adoptedStyleSheets = [s[0], s[1]]; [color(), inner()].join('|')", "rgb(1, 0, 0)|rgb(0, 0, 0)");
            const e = try engine(browser);
            const generation = e.generation;
            // Blink's CompareActiveStyleSheets invalidates the rule sets of
            // the sheets between the common prefix and suffix
            // (CommonEntriesMayHaveBeenReordered), never the whole document.
            try expectEval(browser, "document.adoptedStyleSheets = [s[1], s[0]]; color()", "rgb(0, 0, 0)");
            try testing.expectEqual(generation, e.generation);
            // A sheet put between them, then the first taken out and the
            // order turned again.
            try expectEval(browser, "document.adoptedStyleSheets = [s[1], s[2], s[0]]; color()", "rgb(0, 0, 0)");
            try expectEval(browser, "document.adoptedStyleSheets = [s[2], s[1]]; color()", "rgb(1, 0, 0)");
            try testing.expectEqual(generation, e.generation);
            try expectEval(browser, "inner()", "rgb(0, 0, 0)");
        }
    }.body);
}

/// The iteration routes: each patched, then the setter given a plain Array of
/// sheets. `patch` patches and defines `globalThis.calls`; `expected` is
/// what `[calls, list length, color()]` must read after the set.
fn expectRoute(comptime patch: []const u8, comptime expected: []const u8) !void {
    const browser = try openPage();
    defer browser.deinit();
    // The fast path's own case first, unpatched: the setter works.
    try expectEval(browser, "document.adoptedStyleSheets = [s[0]]; color()", "rgb(0, 0, 0)");
    try expectEval(browser, "globalThis.calls = 0; " ++ patch ++ "; 'patched'", "patched");
    try expectEval(browser, "let r; try { document.adoptedStyleSheets = [s[0], s[1]]; r = [calls, document.adoptedStyleSheets.length, color()].join('|'); } catch (e) { r = e.name + '|' + calls; } r", expected);
}

test "route: a patched Array.prototype[@@iterator] is called by the setter" {
    try onFreshThread(struct {
        fn body() !void {
            try expectRoute("const values = Array.prototype[Symbol.iterator]; Array.prototype[Symbol.iterator] = function () { calls++; return values.call([s[2]]); }", "1|1|rgb(2, 0, 0)");
        }
    }.body);
}

test "route: a patched %ArrayIteratorPrototype%.next is called by the setter" {
    try onFreshThread(struct {
        fn body() !void {
            try expectRoute("const proto = Object.getPrototypeOf([][Symbol.iterator]()); const next = proto.next; proto.next = function () { calls++; return next.call(this); }", "3|2|rgb(1, 0, 0)");
        }
    }.body);
}

test "route: an own @@iterator of the Array is called by the setter" {
    try onFreshThread(struct {
        fn body() !void {
            const browser = try openPage();
            defer browser.deinit();
            try expectEval(browser, "document.adoptedStyleSheets = [s[0]]; color()", "rgb(0, 0, 0)");
            try expectEval(browser, "let calls = 0; const a = [s[0], s[1]]; a[Symbol.iterator] = function* () { calls++; yield s[2]; }; document.adoptedStyleSheets = a; [calls, document.adoptedStyleSheets.length, color()].join('|')", "1|1|rgb(2, 0, 0)");
            // Deleted again: the Array's own iteration is the default one.
            try expectEval(browser, "const b = [s[1], s[0]]; b[Symbol.iterator] = function* () { yield s[2]; }; delete b[Symbol.iterator]; document.adoptedStyleSheets = b; [document.adoptedStyleSheets.length, color()].join('|')", "2|rgb(0, 0, 0)");
        }
    }.body);
}

test "route: Array.prototype[@@iterator] deleted, and one put on Object.prototype, is the one the setter calls" {
    try onFreshThread(struct {
        fn body() !void {
            try expectRoute("const values = Array.prototype[Symbol.iterator]; delete Array.prototype[Symbol.iterator]; Object.prototype[Symbol.iterator] = function () { calls++; return values.call([s[2]]); }", "1|1|rgb(2, 0, 0)");
        }
    }.body);
}

test "route: Array.prototype[@@iterator] deleted with none left is a TypeError from the setter" {
    try onFreshThread(struct {
        fn body() !void {
            try expectRoute("delete Array.prototype[Symbol.iterator]", "TypeError|0");
        }
    }.body);
}

test "route: %ArrayIteratorPrototype%.next deleted, and one put on %IteratorPrototype%, is the one the setter calls" {
    try onFreshThread(struct {
        fn body() !void {
            try expectRoute("const proto = Object.getPrototypeOf([][Symbol.iterator]()); const next = proto.next; delete proto.next; Object.getPrototypeOf(proto).next = function () { calls++; return next.call(this); }", "3|2|rgb(1, 0, 0)");
        }
    }.body);
}

test "route: an Array whose prototype is another object with its own @@iterator walks that iterator" {
    try onFreshThread(struct {
        fn body() !void {
            const browser = try openPage();
            defer browser.deinit();
            try expectEval(browser, "let calls = 0; const a = Object.setPrototypeOf([s[0], s[1]], { *[Symbol.iterator]() { calls++; yield s[2]; } }); document.adoptedStyleSheets = a; [calls, document.adoptedStyleSheets.length, color()].join('|')", "1|1|rgb(2, 0, 0)");
        }
    }.body);
}

test "a holey Array reads its holes through the prototype chain, once each" {
    try onFreshThread(struct {
        fn body() !void {
            const browser = try openPage();
            defer browser.deinit();
            try expectEval(browser,
                \\let gets = 0;
                \\Object.defineProperty(Array.prototype, 1, { get() { gets++; return s[2]; }, configurable: true });
                \\document.adoptedStyleSheets = [s[0], , s[1]];
                \\delete Array.prototype[1];
                \\[gets, document.adoptedStyleSheets.length, color()].join('|')
            , "1|3|rgb(1, 0, 0)");
        }
    }.body);
}
