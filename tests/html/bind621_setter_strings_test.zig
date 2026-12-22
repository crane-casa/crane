//! Lane bind621 (GitHub #621): an attribute's string value that fits the
//! binding's buffer reaches the setter LENT from the binding's frame, with no
//! heap copy (interface.zig makeSetterCallback, conversions.borrowedArgument),
//! as an operation's argument does since lane qperf1
//! (qperf1_binding_string_args_test.zig says why that is sound: the binding
//! always freed the value when the setter returned, so a setter that keeps it
//! copies it).
//!
//! This holds EVERY writable string attribute a page can reach to that, not a
//! list of them: each is found on the prototypes of one object of each kind, set
//! on that object, read, then set on a second object of the same kind with
//! another value of the same length - the same setter, so the same frame and the
//! same buffer, overwritten - and only then read again. A kept borrow reads the
//! second value.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const engine = @import("engine");

const page_html = "<!doctype html><html><head></head><body></body></html>";

fn ignoreReport(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn answer(browser: *browser_mod.Browser, source: []const u8) ![]u8 {
    const realm = browser.getRealm() orelse return error.NoRealm;
    return engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignoreReport });
}

const script =
    \\(() => {
    \\const tags = 'a abbr area article aside audio b base blockquote body br button canvas caption cite code col data datalist dd del details dfn dialog div dl dt em embed fieldset figure font footer form frame frameset h1 head header hr html i iframe img input ins kbd label legend li link main map mark marquee menu meta meter nav noscript object ol optgroup option output p param picture pre progress q s samp script section select slot small source span strong style sub summary sup table tbody td template textarea tfoot th thead time title tr track u ul var video wbr'.split(' ');
    \\const make = {
    \\  svg: () => document.createElementNS('http://www.w3.org/2000/svg', 'text'),
    \\  svgAnchor: () => document.createElementNS('http://www.w3.org/2000/svg', 'a'),
    \\  text: () => document.createTextNode('t'), comment: () => document.createComment('c'),
    \\  attr: () => document.createAttribute('a'), fragment: () => document.createDocumentFragment(),
    \\  shadow: () => document.createElement('div').attachShadow({ mode: 'open' }),
    \\  document: () => document.implementation.createHTMLDocument('t'),
    \\  url: () => new URL('https://bind621.test/a?b#c'),
    \\  style: () => document.createElement('p').style,
    \\  tokens: () => document.createElement('p').classList,
    \\  media: () => { const s = document.createElement('style'); document.head.append(s); return s.sheet.media; },
    \\};
    \\for (const t of tags) make[t] = () => document.createElement(t);
    \\// The pairs of values: names, the values of enumerated attributes, numbers, URLs, colours, CSS.
    \\const pairs = [['value-aaaa', 'value-bbbb'], ['red', 'tan'], ['1234', '5678'], ['https://bind621.test/aaaa', 'https://bind621.test/bbbb'], ['margin: 1px', 'margin: 7px'], ['text', 'date'], ['é中x', 'è国y']];
    \\// Attributes that start a load or leave the page.
    \\const skip = new Set(['src', 'srcset', 'srcdoc', 'location', 'cookie', 'domain', 'poster']);
    \\let tried = 0, kept = 0;
    \\const bad = [];
    \\for (const kind in make) {
    \\  let sample;
    \\  try { sample = make[kind](); } catch (e) { bad.push('no ' + kind + ': ' + e); continue; }
    \\  const names = new Set();
    \\  for (let p = sample; p && p !== Object.prototype; p = Object.getPrototypeOf(p)) {
    \\    for (const [name, d] of Object.entries(Object.getOwnPropertyDescriptors(p))) if (d.get && d.set && !skip.has(name) && !name.startsWith('on')) names.add(name);
    \\  }
    \\  for (const name of names) {
    \\    for (const [first, second] of pairs) {
    \\      let a, b, now;
    \\      try { a = make[kind](); b = make[kind](); if (typeof a[name] !== 'string') break; } catch (e) { break; }
    \\      try { a[name] = first; now = a[name]; } catch (e) { continue; }
    \\      tried++;
    \\      try { b[name] = second; } catch (e) {}
    \\      const later = a[name];
    \\      if (later !== now) bad.push(kind + '.' + name + ': ' + JSON.stringify(now) + ', then ' + JSON.stringify(later));
    \\      if (now === first) kept++;
    \\    }
    \\  }
    \\}
    \\if (tried < 1000 || kept < 500) bad.push('only ' + tried + ' values set and ' + kept + ' kept as given');
    \\return bad.length ? bad.slice(0, 10).join('; ') : 'ok';
    \\})()
;

test "no string attribute's setter keeps the bytes it was lent" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(page_html, .{ .base_url = "about:blank" });
    const got = try answer(browser, script);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("ok", got);
}

test "a value that does not fit, or is no String, still reaches the setter whole" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(page_html, .{ .base_url = "about:blank" });
    const got = try answer(browser,
        \\(() => {
        \\const bad = [];
        \\const e = document.createElement('div'), t = document.createTextNode('');
        \\for (const n of [0, 1, 31, 32, 33, 127, 128, 129, 5000]) {
        \\  const s = 'x'.repeat(n);
        \\  e.id = s; if (e.id !== s) bad.push('id of ' + n);
        \\  t.data = s; if (t.data !== s) bad.push('data of ' + n);
        \\  e.innerHTML = s; if (e.innerHTML !== s) bad.push('innerHTML of ' + n);
        \\}
        \\e.id = 7; if (e.id !== '7') bad.push('a number');
        \\e.id = null; if (e.id !== 'null') bad.push('null');
        \\e.id = { toString: () => 'made' }; if (e.id !== 'made') bad.push('an object');
        \\t.data = null; if (t.data !== '') bad.push('null to the empty string');
        \\e.style.color = 'red'; e.style.color = null; if (e.style.color !== '') bad.push('a CSS property set to null');
        \\try { e.id = Symbol(); bad.push('a symbol'); } catch (x) { if (!(x instanceof TypeError)) bad.push('threw ' + x); }
        \\return bad.length ? bad.join('; ') : 'ok';
        \\})()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("ok", got);
}

test "a call whose steps make other calls keeps its own argument" {
    // attributeChangedCallback runs inside setAttribute, and inside the setter of `id`, and passes Strings of its own:
    // enough to take every slot of the argument table (string_caches.zig), and enough garbage for young collections. The
    // attribute's name and value are still what the outer call was given.
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(page_html, .{ .base_url = "about:blank" });
    const got = try answer(browser,
        \\(() => {
        \\const seen = [];
        \\class X extends HTMLElement {
        \\  static observedAttributes = ['data-watched', 'id'];
        \\  attributeChangedCallback(name, before, after) {
        \\    for (let i = 0; i < 600; i++) this.hasAttribute('other-' + i);
        \\    let junk; for (let i = 0; i < 40000; i++) junk = [i, i + 1, i + 2, i + 3, i + 4, i + 5, i + 6, i + 7];
        \\    seen.push(name + '=' + after);
        \\    if (seen.length % 3) this.setAttribute(name, after + '+');
        \\  }
        \\}
        \\customElements.define('x-watched', X);
        \\const x = document.createElement('x-watched');
        \\x.setAttribute('data-watched', 'first');
        \\x.id = 'second';
        \\const got = seen.join() + ' ' + x.getAttribute('data-watched') + ' ' + x.id;
        \\return got === 'data-watched=first,data-watched=first+,data-watched=first++,id=second,id=second+,id=second++ first++ second++' ? 'ok' : got;
        \\})()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("ok", got);
}
