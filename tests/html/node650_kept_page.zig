//! The page of tests/html/node650_kept_children_test.zig and node650_kept_interface_test.zig: a few elements, and what a
//! script answers in the page or in an isolated world of it.

const std = @import("std");
const testing = std.testing;
const Browser = @import("browser").Browser;
const dom = @import("dom");
const engine = @import("engine");
const runtime = @import("runtime");
const loop_settle = @import("loop_settle.zig");

const base_url = "https://node650-kept.test/page.html";

pub const Page = struct {
    browser: *Browser,

    pub fn open(source: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .general_memory = .host, .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(source, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    pub fn close(self: Page) void {
        self.browser.deinit();
    }

    pub fn realm(self: Page) !runtime.Context {
        return self.browser.getRealm() orelse error.NoRealm;
    }

    pub fn run(self: Page, source: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoContext;
        try context.runScript(source);
    }

    /// The completion of `source`, ToString'd.
    pub fn expectText(self: Page, source: []const u8, expected: []const u8) !void {
        return expectIn(try self.realm(), source, expected);
    }

    pub fn hasInstance(self: Page, source: []const u8) !bool {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        return engine.convertToPlatformObject(try self.realm(), held.borrow()) != null;
    }

    /// The bytes of the rare block of the element that `source` evaluates to.
    pub fn blockBytes(self: Page, source: []const u8) !usize {
        const held = try self.browser.evaluateScript(source);
        defer held.release();
        const element = engine.convertToPlatformObject(try self.realm(), held.borrow()) orelse return error.NoElement;
        return (dom.instance_bridge.getNodeBase(element) orelse return error.NoElement).rare.blockBytes();
    }

    pub fn collect(self: Page) !void {
        try self.run("TestUtils.gc();");
        try loop_settle.settle(self.browser);
    }
};

fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

/// The completion of `source` in `realm` - the page's, or an isolated world's - ToString'd.
pub fn expectIn(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
    const text = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
    defer testing.allocator.free(text);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(expected, text);
}

/// `ask(html, attribute, steps)`: what `steps` answers of a new element's object and of the element, or what they threw.
/// `list(steps)`: of the token list `which`, on an element that says `a b` in the attribute behind it, with that attribute in the
/// place of the element's class wherever the steps ask the element for it.
pub const markup =
    \\<!doctype html><body><p id=p class="a b" title=t data-x=1>text</p><svg><g id=g class=a data-x=2></g></svg><math><mi id=m class=a data-x=3></mi></math>
    \\<script>
    \\  const S = Symbol('s');
    \\  const say = (v) => v instanceof Attr ? `Attr(${v.name}=${v.value})` : v === undefined ? 'undefined'
    \\    : Array.isArray(v) ? `[${v.map(say)}]` : typeof v === 'object' && v !== null ? JSON.stringify(v, (k, x) => x instanceof Attr ? say(x) : x) : String(v);
    \\  const el = (html) => { const t = document.createElement('div'); t.innerHTML = html; return t.firstElementChild; };
    \\  const ask = (html, attribute, steps) => {
    \\    const e = el(html);
    \\    try { return say(steps(e[attribute], e)); } catch (x) { return x.name + (x instanceof DOMException ? ' DOMException' : ''); }
    \\  };
    \\  const data = (steps) => ask('<i data-x=1 id=i></i>', 'dataset', steps);
    \\  const attrs = (steps) => ask('<i id=i title=t></i>', 'attributes', steps);
    \\  const LISTS = { classList: ['i', 'class'], relList: ['a', 'rel'], part: ['i', 'part'] };
    \\  let which = 'classList';
    \\  const list = (steps) => {
    \\    const [tag, name] = LISTS[which], own = Object.getOwnPropertyDescriptor(Element.prototype, 'outerHTML').get;
    \\    return ask(`<${tag} ${name}="a b"></${tag}>`, which, (c, e) => steps(c, which === 'classList' ? e : Object.defineProperties(e, {
    \\      classList: { get: () => e[which], set: (v) => { e[which] = v; } },
    \\      className: { get: () => e.getAttribute(name) ?? '', set: (v) => { e.setAttribute(name, v); } },
    \\      removeAttribute: { value: (n) => Element.prototype.removeAttribute.call(e, n === 'class' ? name : n) },
    \\      outerHTML: { get: () => own.call(e).replace(`<${tag}`, '<i').replace(`</${tag}`, '</i').replace(` ${name}=`, ' class=') },
    \\    })));
    \\  };
    \\</script>
;

/// Elements in three documents and out of them, and what script can tell each of their objects by: a property on it, a key in a
/// WeakMap, a WeakRef, the object itself. `step(n)` makes `n` random changes and asks everything after each of them.
pub const model =
    \\let seed = 0, trail = [];
    \\const rnd = (n) => { let t = (seed = (seed + 0x6D2B79F5) | 0); t = Math.imul(t ^ t >>> 15, t | 1); t ^= t + Math.imul(t ^ t >>> 7, t | 61); return ((t ^ t >>> 14) >>> 0) % n; };
    \\const pick = (list) => list[rnd(list.length)];
    \\const MARK = Symbol('mark'), KINDS = ['classList', 'attributes', 'dataset', 'style', 'part', 'relList'], keys = new WeakMap(), all = new Map();
    \\const kindsOf = (e) => 'relList' in e ? KINDS : KINDS.slice(0, 5);
    \\const make = [(d) => d.createElement('i'), (d) => d.createElement('a'), (d) => d.createElementNS('http://www.w3.org/2000/svg', 'g'), (d) => d.createElementNS('http://www.w3.org/1998/Math/MathML', 'mi')];
    \\const frames = [], places = [document, document.implementation.createHTMLDocument('')];
    \\for (let i = 0; i < 2; i++) { const f = document.body.appendChild(document.createElement('iframe')); frames.push(f); places.push(f.contentDocument); }
    \\let next = 1, clock = 0;
    \\// The element is kept by its document, or by the test alone.
    \\const find = (id) => all.get(id).element ?? all.get(id).doc.getElementById('e' + id);
    \\const wrong = (id, kind, why) => { throw new Error(`element ${id}, ${kind}: ${why}; the last steps: ${trail.slice(-12).join(' ')}`); };
    \\const check = (id, kind) => {
    \\  const r = all.get(id), e = find(id);
    \\  if (!e) wrong(id, kind, 'no element');
    \\  const o = e[kind];
    \\  if (e[kind] !== o) wrong(id, kind, 'another at the second read');
    \\  if (o[MARK] !== r.marks[kind]) wrong(id, kind, `the property is ${o[MARK]}, was ${r.marks[kind]}`);
    \\  if (keys.get(o) !== r.keys[kind]) wrong(id, kind, `the key's value is ${keys.get(o)}, was ${r.keys[kind]}`);
    \\  if (r.held[kind] && r.held[kind] !== o) wrong(id, kind, 'not the one that is held');
    \\  if (r.weak[kind]) { const was = r.weak[kind].deref(); if (was !== undefined && was !== o) wrong(id, kind, 'not the one of the WeakRef'); }
    \\  if (r.bare[kind] && Object.getPrototypeOf(o) !== null) wrong(id, kind, 'its prototype is back');
    \\};
    \\const checkAll = () => {
    \\  for (const [id, r] of all) {
    \\    for (const kind of KINDS) if (kind in r.marks || kind in r.keys || r.held[kind] || r.weak[kind] || r.bare[kind]) check(id, kind);
    \\    const e = find(id);
    \\    if ((e.getAttribute('class') ?? '') !== r.tokens.join(' ')) wrong(id, 'class', e.getAttribute('class'));
    \\    if ((e.getAttribute('data-n') ?? undefined) !== r.data) wrong(id, 'data-n', e.getAttribute('data-n'));
    \\  }
    \\};
    \\const ops = {
    \\  make() { const id = next++, doc = pick(places), e = pick(make)(doc); e.setAttribute('id', 'e' + id); const r = { doc, element: null, marks: {}, keys: {}, held: {}, weak: {}, bare: {}, tokens: [], data: undefined }; if (rnd(3)) doc.body.append(e); else r.element = e; all.set(id, r); return id; },
    \\  read(id, r, e, kind) { check(id, kind); },
    \\  mark(id, r, e, kind) { e[kind][MARK] = r.marks[kind] = ++clock; },
    \\  unmark(id, r, e, kind) { delete e[kind][MARK]; delete r.marks[kind]; },
    \\  key(id, r, e, kind) { keys.set(e[kind], r.keys[kind] = ++clock); },
    \\  weak(id, r, e, kind) { r.weak[kind] = new WeakRef(e[kind]); },
    \\  hold(id, r, e, kind) { r.held[kind] = e[kind]; },
    \\  release(id, r) { r.held = {}; },
    \\  bare(id, r, e, kind) { if (kind !== 'style') { Object.setPrototypeOf(e[kind], null); r.bare[kind] = true; } },
    \\  token(id, r, e) { if (r.bare.classList) return; const t = 't' + rnd(4), at = r.tokens.indexOf(t); e.classList.toggle(t); if (at < 0) r.tokens.push(t); else r.tokens.splice(at, 1); if (e.classList.length !== r.tokens.length) wrong(id, 'classList', 'length'); if (!r.tokens.length) { r.tokens = []; } },
    \\  datum(id, r, e) { if (rnd(3)) e.dataset.n = r.data = String(++clock); else { delete e.dataset.n; r.data = undefined; } if (e.dataset.n !== r.data) wrong(id, 'dataset', 'n'); },
    \\  attribute(id, r, e) { const n = e.ownerDocument.createAttribute('n'); if (r.bare.attributes) return; e.attributes.setNamedItem(n); if (e.attributes.n !== n) wrong(id, 'attributes', 'n'); e.attributes.removeNamedItem('n'); },
    \\  listener(id, r, e) { e.addEventListener('x', () => {}); },
    \\  clone(id, r, e, kind) { const c = e.cloneNode(true); if (c[kind][MARK] !== undefined || c[kind] === e[kind]) wrong(id, kind, 'the copy has it'); },
    \\  move(id, r, e) { r.doc = pick(places); r.element = null; r.doc.body.append(e); },
    \\  detach(id, r, e) { r.element = e; e.remove(); },
    \\  drop(id, r, e) { e.remove(); all.delete(id); },
    \\};
    \\const names = [...Object.keys(ops), 'make', 'make', 'mark', 'mark', 'move', 'read'];
    \\globalThis.start = (s) => { seed = s; };
    \\globalThis.step = (n) => {
    \\  for (let i = 0; i < n; i++) {
    \\    const name = all.size < 8 ? 'make' : pick(names);
    \\    if (name === 'make') { trail.push('make:' + ops.make()); continue; }
    \\    const id = pick([...all.keys()]), kind = pick(kindsOf(find(id))); trail.push(name + ':' + id + (ops[name].length > 3 ? '.' + kind : ''));
    \\    ops[name](id, all.get(id), find(id), kind);
    \\  }
    \\  checkAll();
    \\};
    \\// A frame ends: some of its elements go elsewhere before, some are kept by the test, the others go with it.
    \\globalThis.end = () => {
    \\  const frame = frames.pop(); if (!frame) return;
    \\  const doc = frame.contentDocument; places.splice(places.indexOf(doc), 1); trail.push('end');
    \\  for (const [id, r] of [...all]) if (r.doc === doc && !r.element) { const e = find(id); switch (rnd(3)) { case 0: r.element = e; break; case 1: r.doc = document; document.body.append(e); break; default: all.delete(id); } }
    \\  frame.remove();
    \\};
    \\globalThis.many = () => { globalThis.last = []; for (let i = 0; i < 700000; i++) last = [last.length, i]; };
    \\globalThis.dropAll = () => { for (const [, r] of all) if (r.element === null) find([...all].find(([, x]) => x === r)[0])?.remove(); all.clear(); };
;
