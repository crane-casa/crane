//! An object that is no node and holds nothing ends with nothing run for it, whatever its interface (GitHub #650;
//! runtime.VTable.ends_plainly).
//!
//! An Event and an observer did already (tests/v8/node650_object_end_test.zig). Every other small object a page makes and
//! drops - a DOMRect, a TextEncoder, an EventTarget, a MouseEvent - still ran its destruction chain, which found out word by
//! word that there was nothing to end: a third of what `new XMLSerializer()` cost with the object's death. And most of them
//! kept the few words of their impl in a block of their own, made and freed with them.
//!
//! What this file pins:
//! - an object of each of the interfaces, made with what a page gives it most often, ends plainly;
//! - so does one whose only tie is a reference on a node - an event that was dispatched, a range - and it lets go of the node;
//! - one that holds something - a listener, a list with entries, a node, a text too long to keep in place - has its whole
//!   end: a Debug build runs the destruction chain beside every plain end, and stops at one that gives anything back.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Of a hundred objects: a word of an old frame may still name one or two.
const nearly_all = 95;

/// Expressions that make an object with nothing to end. `i` is the loop's own.
const holds_nothing = [_][]const u8{
    // Values alone, or nothing at all: a class's, where the interface's own objects have no instance to end
    // (node650_stateless_test.zig).
    "new (class extends XMLSerializer {})()",
    "new (class extends XPathEvaluator {})()",
    "new (class extends DOMParser {})()",
    "new (class extends TextEncoder {})()",
    // (Those of the interface's own constructor have none either: node650_number_objects_test.zig, node650_matrices_test.zig.)
    "new (class extends DOMRect {})(1, 2, 3, i)",
    "new (class extends DOMRectReadOnly {})(1, 2, 3, i)",
    "new (class extends DOMPoint {})(1, i)",
    "new (class extends DOMPointReadOnly {})(1, i)",
    "new (class extends DOMMatrix {})()",
    "new (class extends DOMMatrixReadOnly {})([1, 0, 0, 1, i, 0])",
    "new DOMMatrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, i + 2, 0, 0, 0, 0, 1])",
    "new ByteLengthQueuingStrategy({ highWaterMark: i })",
    "new CountQueuingStrategy({ highWaterMark: i })",
    // A list, a buffer or an object that is made when it is needed.
    "new EventTarget()",
    "new AbortController()",
    "new AbortController().signal",
    "new DataTransfer()",
    "new Headers()",
    "new FormData()",
    "new Path2D()",
    "new TextDecoder()",
    "new FileReader()",
    "new URLSearchParams()",
    "(() => { const p = new URLSearchParams(''); return p.size === 0 && !p.has('a') && p; })()",
    "new PerformanceObserver(() => {})",
    // A style sheet that nobody asked for a rule: its words go with it.
    "new CSSStyleSheet()",
    "new CSSStyleSheet({ disabled: true, media: 'print and (min-width: ' + i + 'px)', baseURL: 'https://other.example/' + i })",
    // Events above Event.
    "new UIEvent('x', { detail: i })",
    "new FocusEvent('x')",
    "new MouseEvent('x', { clientX: i, ctrlKey: true })",
    "new WheelEvent('x', { deltaY: i })",
    "new PointerEvent('x', { pointerType: 'mouse' })",
    "new KeyboardEvent('x', { key: 'a', code: 'KeyA' })",
    "new InputEvent('x', { data: 'a', inputType: 'insertText' })",
    "new CompositionEvent('x', { data: 'a' })",
    "new ProgressEvent('x', { loaded: i })",
};

/// How many of the hundred objects each of `expressions` makes in a loop did not end plainly, said by name.
fn expectPlainEnds(fixture: *Fixture, comptime expressions: []const []const u8) !void {
    var wrong: usize = 0;
    inline for (expressions) |made| {
        // The interface's first of the realm leaves what the realm keeps of it.
        try fixture.expectOk("(() => { const i = 0; return " ++ made ++ " ? 'ok' : 'none'; })()");
        try fixture.collect();
        const before = try fixture.counter("plain_object_ends");
        try fixture.expectOk(comptime loopOf("if (" ++ made ++ ") k++;"));
        try fixture.collect();
        const ended = try fixture.counter("plain_object_ends") - before;
        // A signal is an object beside its controller.
        const each = if (comptime std.mem.endsWith(u8, made, ".signal")) 2 else 1;
        if (ended < each * nearly_all) {
            std.debug.print("{s}: {d} of {d} ended plainly\n", .{ made, ended, each * 100 });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "node650: an object that holds nothing ends with nothing run for it, whatever its interface" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try expectPlainEnds(&fixture, &holds_nothing);
}

/// Expressions that make an object whose tie to a node is all it has, `node` being the node.
const holds_a_node = [_][]const u8{
    "(() => { const e = new Event('x'); node.dispatchEvent(e); return e; })()",
    "(() => { const e = new CustomEvent('x', { detail: i, bubbles: true }); node.dispatchEvent(e); return e; })()",
    "(() => { const e = new MouseEvent('x', { bubbles: true }); node.dispatchEvent(e); return e; })()",
    "new Range()",
    "(() => { const r = document.createRange(); r.selectNodeContents(node); return r; })()",
    "new StaticRange({ startContainer: node, startOffset: 0, endContainer: node, endOffset: 0 })",
};

test "node650: an object whose only tie is a reference on a node lets go of it and ends plainly" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.node = el; 'ok'");
    try expectPlainEnds(&fixture, &holds_a_node);
    // A target that is no node.
    try expectPlainEnds(&fixture, &.{"(() => { const e = new Event('x'); window.dispatchEvent(e); return e; })()"});
}

test "node650: a node that dead objects held is let go of with them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const scope = (try fixture.realm()).browserScope() orelse return error.NoBrowserScope;
    inline for (holds_a_node) |made| {
        // Each of the hundred has a tree of three nodes of its own.
        const body = comptime loopOf("{ const node = document.createElement('p'); node.append('a', 'b'); if (" ++ made ++ ") k++; }");
        try fixture.expectOk(body);
        try fixture.collect();
        const before = scope.slab.stats().currently_allocated;
        for (0..3) |_| {
            try fixture.expectOk(body);
            try fixture.collect();
        }
        const left = scope.slab.stats().currently_allocated -| before;
        errdefer std.debug.print("{s}: {d} objects are left of 1,200\n", .{ made, left });
        try testing.expect(left <= 20);
    }
}

/// Statements that make an object of one of those interfaces and give it something its end has to let go of, or that
/// somebody has to be told of.
const holds_something = [_][]const u8{
    "{ const t = new EventTarget(); t.addEventListener('x', () => i); k++; }",
    "{ const t = new EventTarget(); const f = () => i; t.addEventListener('x', f); t.removeEventListener('x', f); k++; }",
    "{ const c = new AbortController(); if (!c.signal.aborted) k++; }",
    "{ const c = new AbortController(); c.signal.addEventListener('abort', () => i); if (c.signal === c.signal) k++; }",
    "{ const c = new AbortController(); c.abort(); if (c.signal.aborted && c.signal.reason.name === 'AbortError') k++; }",
    "{ const c = new AbortController(); c.abort({ i }); if (c.signal.reason.i === i) k++; }",
    "{ const c = new AbortController(); const s = AbortSignal.any([c.signal]); c.abort(i); if (s.reason === i) k++; }",
    "if (new Headers([['a', 'b' + i]]).get('a') === 'b' + i) k++;",
    "{ const h = new Headers(); h.append('a', 'b'); h.delete('a'); if ([...h].length === 0) k++; }",
    "if (new URLSearchParams('a=' + i).get('a') === String(i)) k++;",
    "{ const p = new URLSearchParams(); p.append('a', 'b'); if ([...p].length === 1) k++; }",
    "{ const p = new URLSearchParams('a=1&b=2&c=3&d=4&e=5'); for (const n of ['a', 'b', 'c', 'd', 'e']) p.delete(n); if (p.size === 0) k++; }",
    "{ const u = new URL('https://a.example/'); if (u.searchParams.size === 0 && u.searchParams === u.searchParams) k++; }",
    "{ const f = new FormData(); f.append('a', 'b' + i); if (f.get('a') === 'b' + i) k++; }",
    "{ const f = new FormData(); f.append('a', new Blob(['b']), 'c'); if ([...f][0][1].name === 'c') k++; }",
    "{ const p = new Path2D('M 0 0 L ' + i + ' 1'); p.lineTo(2, 3); k++; }",
    "{ const d = new DataTransfer(); d.setData('text/plain', 'x' + i); if (d.getData('text') === 'x' + i && d.items.length === 1 && d.files.length === 0) k++; }",
    "{ const d = new DataTransfer(); d.items.add(new File(['x'], 'n' + i)); if (d.files[0].name === 'n' + i && d.types[0] === 'Files') k++; }",
    "{ const d = new DataTransfer(), files = d.files; d.items.add(new File(['x'], 'n')); d.setData('a/b', 'c'); d.clearData(); if (files === d.files && files.length === 1 && d.items.length === 1) k++; }",
    "{ const d = new TextDecoder('utf-16le'); if (d.decode(new Uint8Array([65, 0, 66]), { stream: true }) === 'A') k++; }",
    "{ const o = new PerformanceObserver(() => i); o.observe({ entryTypes: ['mark'] }); if (o.takeRecords().length === 0) k++; o.disconnect(); }",
    "{ const s = new CSSStyleSheet(); s.replaceSync('p { order: ' + i + ' }'); if (s.cssRules.length === 1 && s.cssRules[0].style.order === String(i)) k++; }",
    "{ const s = new CSSStyleSheet(); s.insertRule('p { order: 1 }'); s.deleteRule(0); if (s.rules.length === 0) k++; }",
    "{ const s = new CSSStyleSheet({ media: 'print' }); s.media.mediaText = 'screen'; s.media.appendMedium('tv'); if (s.media.mediaText === 'screen, tv') k++; }",
    "{ const s = new CSSStyleSheet(); if (s.media.length === 0) k++; }",
    "{ const s = new CSSStyleSheet(); document.adoptedStyleSheets = [s]; if (document.adoptedStyleSheets[0] === s) k++; document.adoptedStyleSheets = []; }",
    "{ const s = new CSSStyleSheet(); document.adoptedStyleSheets = [s]; getComputedStyle(el).order; document.adoptedStyleSheets = []; k++; }",
    "{ const e = new UIEvent('x', { view: window }); if (e.view === window) k++; }",
    "{ const e = new FocusEvent('x', { relatedTarget: el }); if (e.relatedTarget === el) k++; }",
    "{ const e = new MouseEvent('x', { relatedTarget: el, modifierCapsLock: true }); if (e.relatedTarget === el && e.getModifierState('CapsLock')) k++; }",
    "{ const e = new PointerEvent('x', { pointerType: 'a pointer type that is longer than any there is ' + i }); if (e.pointerType.endsWith(String(i))) k++; }",
    "{ const e = new KeyboardEvent('x', { key: 'a key that is longer than any there is ' + i, code: 'and so is the code of it ' + i }); if (e.key.endsWith(String(i)) && e.code.endsWith(String(i))) k++; }",
    "{ const e = new InputEvent('x', { data: 'what an input method gave, a sentence at once ' + i, inputType: 'and a type of input that nobody has ' + i }); if (e.data.endsWith(String(i)) && e.inputType.endsWith(String(i))) k++; }",
    "{ const e = new InputEvent('x', { targetRanges: [new StaticRange({ startContainer: el, startOffset: 0, endContainer: el, endOffset: 1 })] }); if (e.getTargetRanges()[0].startContainer === el) k++; }",
    "{ const e = new CompositionEvent('x', { data: 'a composition that is longer than any there is ' + i }); if (e.data.endsWith(String(i))) k++; }",
    "{ const e = new ProgressEvent('a progress event of a type that is longer than any ' + i); if (e.type.endsWith(String(i))) k++; }",
    "{ const e = new MouseEvent('x', { bubbles: true }); el.dispatchEvent(e); if (e.target === el) k++; }",
};

test "node650: an object of one of those interfaces that holds something has its whole end" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (holds_something) |made| {
        // Twice: what the second hundred is made in may be what the first left.
        for (0..2) |_| {
            try fixture.expectOk(comptime loopOf(made));
            try fixture.collect();
        }
    }
}
