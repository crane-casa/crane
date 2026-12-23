//! An object and what it made die in one collection, and each has an end of its own (GitHub #986, #1002): whichever comes first, the
//! end of the one frees nothing that the other's still has to do.
//!
//! A collection finds the two in the order of their places in V8's heap, which no page and no test chooses: an ElementInternals freed
//! the FormData that is its value under that one's own end in 13 of 960 runs of a test. What waits for its end is told in one row
//! since a collection's dead go together, so what came first most of the time may come last now. Here is an owner of each kind with
//! what hangs from it, dropped together and one after the other, and every collection's dead end in an order that a number draws.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const fixture = @import("evt657_page.zig");
const ffi = @import("v8").ffi;

/// Each makes an owner, and answers it with what it made or was given.
const pairs =
    \\customElements.define('x-field', class extends HTMLElement {
    \\  static formAssociated = true;
    \\  constructor() { super(); this.internals = this.attachInternals(); }
    \\});
    \\globalThis.at = '';
    \\globalThis.data = () => { at = 'a FormData'; const data = new FormData(); data.append('name', 'value'); at = 'a File'; const file = new File(['text'], 'name.txt'); at = 'an entry'; data.append('file', file); return data; };
    \\globalThis.pairs = {
    \\  controller() { const c = new AbortController(); return [c, c.signal]; },
    \\  'aborted controller'() { const c = new AbortController(); c.signal.onabort = () => 0; c.abort(new Error('why')); return [c, c.signal, c.signal.reason]; },
    \\  'signal of signals'() { const a = new AbortController(), b = new AbortController(); return [a, b, a.signal, b.signal, AbortSignal.any([a.signal, b.signal])]; },
    \\  url() { const u = new URL('http://a.test/?x=1&y=2'); return [u, u.searchParams, u.searchParams.entries()]; },
    \\  request() { const r = new Request('http://a.test/', { method: 'POST', body: 'text' }); return [r, r.headers, r.signal, r.body]; },
    \\  response() { const r = new Response('text', { headers: { a: 'b' } }); return [r, r.headers, r.body, r.headers.entries()]; },
    \\  'cloned response'() { const r = new Response('text'); const c = r.clone(); return [r, c, r.body, c.body]; },
    \\  xhr() { const x = new XMLHttpRequest(); x.upload.onprogress = () => 0; return [x, x.upload]; },
    \\  channel() { const c = new MessageChannel(); return [c, c.port1, c.port2]; },
    \\  quad() { const q = new DOMQuad({ x: 1 }, { x: 2 }, { x: 3 }, { x: 4 }); return [q, q.p1, q.p3, q.getBounds()]; },
    \\  transfer() { const t = new DataTransfer(); t.items.add('text', 'text/plain'); return [t, t.items, t.files, t.items[0]]; },
    \\  internals() { const e = document.createElement('x-field'); const d = data(); at = 'the value'; e.internals.setFormValue(d, d); at = 'states'; const states = e.internals.states; at = 'validity'; const validity = e.internals.validity; at = 'labels'; return [e, e.internals, states, validity, e.internals.labels, d]; },
    \\  'internals of two values'() { const e = document.createElement('x-field'); const d = data(); e.internals.setFormValue(d); e.internals.setFormValue(data(), d); return [e.internals, d]; },
    \\  'mutation observer'() { const e = document.createElement('p'); const m = new MutationObserver(() => 0); m.observe(e, { attributes: true, childList: true }); e.title = 't'; e.append('x'); return [m, e, ...m.takeRecords()]; },
    \\  'resize observer'() { const e = document.createElement('p'); const r = new ResizeObserver(() => 0); r.observe(e); return [r, e]; },
    \\  'readable stream'() { const s = new ReadableStream({ start(c) { c.enqueue('x'); globalThis.kept = c; } }); const c = kept; kept = null; const r = s.getReader(); return [s, c, r]; },
    \\  'teed stream'() { const s = new ReadableStream(); const [a, b] = s.tee(); return [s, a, b]; },
    \\  'writable stream'() { const s = new WritableStream(); return [s, s.getWriter()]; },
    \\  'transform stream'() { const s = new TransformStream(); return [s, s.readable, s.writable]; },
    \\  sheet() { const s = new CSSStyleSheet(); s.replaceSync('p { color: red } @media print { b { color: blue } }'); return [s, s.cssRules, s.cssRules[0], s.cssRules[0].style, s.cssRules[1], s.cssRules[1].cssRules, s.media]; },
    \\  'document'() { const d = document.implementation.createHTMLDocument('t'); return [d, d.implementation, d.styleSheets, d.forms, d.body.children, d.createRange()]; },
    \\  controls() { const f = document.createElement('form'); f.innerHTML = '<input name=a><select name=b><option>c</select><output>o</output>'; return [f, f.elements, f.elements[0], f.elements[0].validity, f.elements[1].options, f.elements[1].selectedOptions, f.elements[2].htmlFor, f.elements[0].labels]; },
    \\  'shadow root'() { const e = document.createElement('div'); const r = e.attachShadow({ mode: 'open' }); r.innerHTML = '<style>p { color: red }</style><slot></slot>'; r.adoptedStyleSheets = [new CSSStyleSheet()]; return [e, r, r.adoptedStyleSheets[0], r.firstChild]; },
    \\  'element with its lists'() { const e = document.createElement('div'); e.className = 'a b'; e.style.color = 'red'; e.innerHTML = '<p class=c>1</p><p>2</p>'; return [e, e.classList, e.attributes, e.attributes[0], e.dataset, e.style, e.children, e.childNodes, e.getElementsByClassName('c'), e.getElementsByTagName('p'), e.querySelectorAll('p'), e.childNodes.values()]; },
    \\  'walker with a filter'() { const e = document.createElement('div'); e.innerHTML = '<p>1</p>'; const f = { acceptNode() { return 1; } }; return [e, f, document.createTreeWalker(e, 1, f), document.createNodeIterator(e, 1, f)]; },
    \\  'event of a target'() { const t = new EventTarget(); t.addEventListener('x', () => 0); const e = new CustomEvent('x', { detail: { t } }); t.dispatchEvent(e); return [t, e, e.detail]; },
    \\  'event of an element'() { const t = document.createElement('p'); const e = new MouseEvent('click', { relatedTarget: document.createElement('b') }); t.dispatchEvent(e); return [t, e, e.relatedTarget]; },
    \\  headers() { const h = new Headers([['a', 'b'], ['c', 'd']]); return [h, h.entries(), h.keys()]; },
    \\  'form data'() { const d = data(); return [d, d.get('file'), d.entries()]; },
    \\  file() { const f = new File(['text'], 'n.txt'); return [f, f.slice(1, 2), f.stream()]; },
    \\  matrix() { const m = new DOMMatrix([1, 0, 0, 1, 5, 6]); return [m, m.inverse(), m.transformPoint({ x: 1 })]; },
    \\  image() { const i = new Image(); i.src = 'data:,'; return [i, i.classList]; },
    \\};
;

const Test = struct {
    queue: runtime.gc.DeferredTeardown,
    page: fixture.Page,
    collect: engine.BuiltinFunction = undefined,
    /// The next draw.
    seed: u64 = 1,

    /// `collect(young)`: a collection, whose dead end in an order that the next number draws, at the safe points after it. It looks at
    /// no word of the machine's stack.
    fn collectSteps(data: ?*anyopaque, arguments: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Test = @ptrCast(@alignCast(data.?));
        const isolate: *ffi.Isolate = @ptrCast(self.page.agent);
        if (arguments.len > 0 and arguments[0] == .boolean and arguments[0].boolean) ffi.v8_test_Isolate_MinorGC(isolate, 2) else ffi.v8_test_Isolate_CollectWithoutDrain(isolate);
        self.seed = self.seed *% 6364136223846793005 +% 1442695040888963407;
        ffi.v8_test_ShuffleFinalizers(isolate, self.seed | 1);
        return .undefined;
    }

    fn begin(self: *Test) !void {
        self.* = .{ .queue = .init(testing.allocator), .page = undefined };
        errdefer self.queue.deinit();
        self.page = try fixture.Page.makeWithQueue(.{}, &self.queue);
        errdefer self.page.end();
        self.collect = .{ .steps = collectSteps, .data = self };
        try engine.defineBuiltinFunction(self.page.realm, "collect", 1, &self.collect);
        try fixture.ok(self.page.realm, pairs ++ "'ok'");
        // However long the ends take, all of them go at the safe points here.
        ffi.v8_test_SetFinalizerSlicing(@ptrCast(self.page.agent), &.{ .in_script_ns = hour_ns, .task_ns = hour_ns, .gap_ns = 0, .skip_exits = 0 });
    }

    fn end(self: *Test) void {
        self.page.end();
        self.queue.deinit();
    }

    /// `count` of each, held as `shape` says, and let go of.
    fn round(self: *Test, shape: []const u8, young: bool) !void {
        var source: [1024]u8 = undefined;
        try fixture.ok(self.page.realm, try std.fmt.bufPrint(&source,
            \\(() => {{
            \\  let held = [], wrong = [];
            \\  for (let i = 0; i < 6; i++) for (const name in pairs) {{
            \\    let all;
            \\    at = '';
            \\    try {{ all = pairs[name](); }} catch (e) {{ if (i === 0) wrong.push(name + (at && ' at ' + at) + ': ' + e); continue; }}
            \\    held.push({s});
            \\  }}
            \\  collect({}); document.createTextNode('');
            \\  held = null;
            \\  collect({}); document.createTextNode('');
            \\  collect(false); document.createTextNode('');
            \\  return wrong.join('; ') || 'ok';
            \\}})()
        , .{ shape, young, young }));
        self.queue.drainAll();
    }
};

const hour_ns: i64 = 3600 * std.time.ns_per_s;

/// What of an owner and the others is held until the second collection.
const shapes = [_][]const u8{
    // Nothing: they all die together.
    "0",
    // The owner, and what it made is asked for again after that.
    "all[0]",
    // What it made, whose owner is gone by then.
    "all.slice(1)",
    // One of them.
    "all[1 + i % (all.length - 1)]",
    // All of them, for the second one to find.
    "all",
};

test "an owner and what it made end in any order, each once" {
    var self: Test = undefined;
    try self.begin();
    defer self.end();
    // The first of each kind makes what stands for good: the interfaces, the first copies.
    for (shapes) |shape| {
        errdefer std.debug.print("the first of each kind, held: {s}\n", .{shape});
        try self.round(shape, false);
    }
    const first = self.page.browser.slab.stats().currently_allocated;
    for (0..4) |_| for (shapes) |shape| {
        errdefer std.debug.print("held: {s}, at draw {x}\n", .{ shape, self.seed });
        try self.round(shape, true);
        try self.round(shape, false);
    };
    const after = self.page.browser.slab.stats().currently_allocated;
    errdefer std.debug.print("{d} objects stand after a round of each shape, {d} after eight more\n", .{ first, after });
    try testing.expect(after <= first + 32);
}
