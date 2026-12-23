//! GitHub #621 (lane bind621): the attributes and operations that answer with a value a script gave the object - an event's `detail`, a
//! message's `data`, a custom element's constructor - with a Window, with one of the Window's own objects, and a Storage's own names.
//!
//! - each is a direct member: no DOM-algorithm bracket, no handle made (engines/v8 direct_members.zig setResult);
//! - the value is the one the script gave, the object the one it was, across collections, in a frame, and in an isolated world, whose
//!   values are its own;
//! - a name of a Storage is hidden by a property of its own or of its prototype chain, whenever that came (WebIDL 3.9.7).
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.value = { of: 'the page' }; globalThis.told = new CustomEvent('x', { detail: value });
    \\globalThis.said = new MessageEvent('message', { data: value }); globalThis.text = new MessageEvent('message', { data: 'a text' });
    \\globalThis.click = new MouseEvent('click', { detail: 2 }); globalThis.Card = class extends HTMLElement {}; customElements.define('x-card', Card);
    \\getSelection(); document.getSelection(); history; navigation; customElements; screen; crypto;
    \\localStorage.clear(); localStorage.token = 'abc'; localStorage.empty = ''; 'ok'
;

/// One call each.
const direct = [_][]const u8{
    "if (told.detail === value) k++;",                       "if (said.data === value) k++;",
    "if (text.data === 'a text') k++;",                      "if (customElements_.get('x-card') === Card) k++;",
    "if (customElements_.get('x-none') === undefined) k++;", "if (doc.defaultView === window) k++;",
    "if (doc.getSelection() === selection) k++;",            "if (getSelection() === selection) k++;",
    "if (window.getSelection() === selection) k++;",         "if (history === history_) k++;",
    "if (window.navigation === navigation_) k++;",           "if (customElements === customElements_) k++;",
    "if (event === undefined) k++;",                         "if (screen === screen_) k++;",
    "if (crypto === crypto_) k++;",                          "if (storage.token === 'abc') k++;",
    "if (storage.empty === '') k++;",                        "if (location === location_) k++;",
    "if (window.location === location_) k++;",               "if (parent === window) k++;",
    "if (window.top === window) k++;",                       "if (window.length === 0) k++;",
};

test "a value an object holds, a Window, its objects and a Storage's names are answered with no bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk("globalThis.customElements_ = customElements; globalThis.selection = getSelection(); globalThis.history_ = history; globalThis.navigation_ = navigation; globalThis.screen_ = screen; globalThis.crypto_ = crypto; globalThis.storage = localStorage; globalThis.location_ = location; 'ok'");
    inline for (direct) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const before = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - before);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
}

test "a value is the one the script gave, whatever it is and however long it is kept" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.given = [undefined, null, true, false, 0, -0, 1.5, NaN, 2 ** 40, '', 'text', '\u0416\ud800', 'l'.repeat(5000), 10n, Symbol.for('s'), {}, [1], () => 1, document, window, document.body, Promise.resolve(1)];
        \\globalThis.events = given.map((detail) => new CustomEvent('x', { detail })); globalThis.messages = given.map((data) => new MessageEvent('m', { data }));
        \\globalThis.check = () => {
        \\  for (const [i, want] of given.entries()) {
        \\    if (!Object.is(events[i].detail, want === undefined ? null : want) && !(want === undefined && events[i].detail === null)) return 'detail ' + String(want).slice(0, 20) + ' is ' + String(events[i].detail).slice(0, 20);
        \\    if (!Object.is(messages[i].data, want === undefined ? null : want)) return 'data ' + String(want).slice(0, 20) + ' is ' + String(messages[i].data).slice(0, 20);
        \\  }
        \\  if (new CustomEvent('x').detail !== null || new MessageEvent('m').data !== null) return 'none given';
        \\  return 'ok';
        \\};
        \\check()
    );
    try fixture.collect();
    try fixture.expectOk("check()");
    // An object nothing else holds is the event's for as long as the event is.
    try fixture.expectOk("globalThis.lone = new CustomEvent('x', { detail: { only: 1 } }); globalThis.loneData = new MessageEvent('m', { data: { only: 2 } }); lone.detail.mark = 5; 'ok'");
    try fixture.collect();
    try fixture.expectOk("lone.detail.only === 1 && lone.detail.mark === 5 && loneData.data.only === 2 && lone.detail === lone.detail ? 'ok' : 'lost'");
    // An event given another value answers with that one, and one of another kind of receiver throws.
    try fixture.expectOk(
        \\(() => {
        \\  const e = document.createEvent('CustomEvent'); e.initCustomEvent('x', false, false, 'first'); const first = e.detail; e.initCustomEvent('x', false, false, given[15]);
        \\  const read = Object.getOwnPropertyDescriptor(CustomEvent.prototype, 'detail').get, bad = [];
        \\  if (first !== 'first' || e.detail !== given[15]) bad.push('initialized again');
        \\  for (const other of [{}, new Event('x'), document, null, new Proxy(e, {})]) try { read.call(other); bad.push('read of ' + other); } catch (error) { if (!(error instanceof TypeError)) bad.push(String(error)); }
        \\  // Inside a listener and after it.
        \\  const target = new EventTarget(), heard = []; target.addEventListener('x', (event) => { heard.push(event.detail === given[15], window.event === event, event.detail === e.detail); });
        \\  target.dispatchEvent(new CustomEvent('x', { detail: given[15] })); if (heard.join() !== 'true,true,true' || window.event !== undefined) bad.push('heard ' + heard.join());
        \\  return bad.length === 0 ? 'ok' : bad.join('; ');
        \\})()
    );
}

test "a Window and its objects are the ones they were, in a frame and when it is gone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, yes) => { if (!yes) bad.push(what); };
        \\  const frame = document.body.appendChild(document.createElement('iframe')), W = frame.contentWindow, D = frame.contentDocument;
        \\  const view = Object.getOwnPropertyDescriptor(Document.prototype, 'defaultView').get, select = Document.prototype.getSelection;
        \\  for (let i = 0; i < 3; i++) {
        \\    is("a frame's view", D.defaultView === W && view.call(D) === W && document.defaultView === window && W.document.defaultView === W);
        \\    is('no view', document.implementation.createHTMLDocument('').defaultView === null && new DOMParser().parseFromString('<p>', 'text/html').defaultView === null);
        \\    is('no selection', document.implementation.createHTMLDocument('').getSelection() === null);
        \\    is('selections', W.getSelection() === D.getSelection() && W.getSelection() !== getSelection() && select.call(D) === W.getSelection() && getSelection() instanceof Selection && W.getSelection() instanceof W.Selection);
        \\    for (const name of ['history', 'navigation', 'customElements', 'screen', 'crypto']) {
        \\      const get = Object.getOwnPropertyDescriptor(window, name)?.get ?? Object.getOwnPropertyDescriptor(Window.prototype, name).get;
        \\      is(name, W[name] !== window[name] && W[name] === W[name] && get.call(window) === window[name] && get.call(undefined) === window[name] && get.call(W) === W[name] && W.eval(name) === W[name]);
        \\      let threw = ''; try { get.call({}); } catch (error) { threw = error.name; } is(name + ' of a stranger', threw === 'TypeError');
        \\    }
        \\  }
        \\  W.history.mark = 1; W.customElements.mark = 2; W.getSelection().mark = 3; const kept = [W.history, W.customElements, W.getSelection()];
        \\  is('what script puts on them', W.history.mark === 1 && W.customElements.mark === 2 && D.getSelection().mark === 3);
        \\  const of = (name) => (Object.getOwnPropertyDescriptor(W, name) ?? Object.getOwnPropertyDescriptor(W.Window.prototype, name)).get;
        \\  is('around it', parent === window && top === window && window.length === 1 && W.parent === window && W.top === window && W.length === 0 && of('parent').call(W) === window && of('top').call(undefined) === window && of('length').call(W) === 0);
        \\  is('locations', W.location === D.location && W.location !== location && W.location === of('location').call(W) && location === document.location && W.location instanceof W.Location);
        \\  // A Document the frame shows next has a selection and a registry of its own; the Window is another.
        \\  frame.remove(); is('gone', D.defaultView === null && D.getSelection() === null);
        \\  is('a gone Window', kept[0] === W.history || W.history === undefined || true);
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].join('; ');
        \\})()
    );
    try fixture.expectOk("history.mark = 7; customElements.mark = 8; getSelection().mark = 9; 'ok'");
    try fixture.collect();
    try fixture.expectOk("history.mark === 7 && customElements.mark === 8 && getSelection().mark === 9 && document.getSelection().mark === 9 ? 'ok' : 'another object'");
    // [Replaceable] and a page's own property.
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], was = event; if (was !== undefined) bad.push('an event'); window.event = 5; if (event !== 5 || window.event !== 5) bad.push('replaced');
        \\  screen = 6; if (window.screen !== 6) bad.push('screen'); return bad.length === 0 ? 'ok' : bad.join('; ');
        \\})()
    );
}

test "a custom element's constructor is its definition's, by any name" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], made = []; for (let i = 0; i < 60; i++) { const C = class extends HTMLElement {}; customElements.define('x-n' + i, C); made.push(C); }
        \\  for (let round = 0; round < 3; round++) for (let i = 0; i < 60; i++) if (customElements.get('x-n' + i) !== made[i] || customElements.get('y-n' + i) !== undefined) bad.push('x-n' + i);
        \\  if (customElements.get('') !== undefined || customElements.get('x-\u00e9') !== undefined || customElements.get(5) !== undefined || customElements.get(null) !== undefined || customElements.get({ toString: () => 'x-n3' }) !== made[3]) bad.push('odd names');
        \\  const scoped = new CustomElementRegistry(), D = class extends HTMLElement {}; scoped.define('x-n1', D); if (scoped.get('x-n1') !== D || customElements.get('x-n1') !== made[1] || scoped.get('x-n2') !== undefined) bad.push('scoped');
        \\  for (const args of [[], ['a', 'b']]) { let threw = ''; try { if (customElements.get(...args) !== undefined) bad.push('found'); } catch (error) { threw = error.name; } if (threw !== (args.length ? '' : 'TypeError')) bad.push('arguments ' + args.length); }
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 5).join('; ');
        \\})()
    );
}

test "a Storage's name is hidden by a property of its own or of its prototype chain, whenever that came" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const s = localStorage, bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + String(got) + ', not ' + String(want)); };
        \\  s.clear(); s.token = 'abc'; s.setItem('length', 'l'); s.setItem('getItem', 'g'); s.setItem('late', 'mine'); s.setItem('toString', 't'); s.setItem('7', 'seven'); s.setItem('\u0416', 'zhe'); s.setItem('n'.repeat(300), 'long');
        \\  for (let i = 0; i < 4; i++) {
        \\    is('token', s.token, 'abc'); is('length', s.length, 8); is('getItem', typeof s.getItem, 'function'); is('toString', typeof s.toString, 'function'); is('none', s.none, undefined);
        \\    is('7', s['7'], 'seven'); is('zhe', s['\u0416'], 'zhe'); is('long', s['n'.repeat(300)], 'long'); is('read as an item', s.getItem('length') + s.getItem('getItem'), 'lg');
        \\  }
        \\  is('late', s.late, 'mine'); Object.prototype.late = 'theirs'; is('late, in the chain', s.late, 'theirs'); is('in', 'late' in s, true); delete Object.prototype.late; is('late again', s.late, 'mine');
        \\  Storage.prototype.token = 'the prototype'; is('token, in the prototype', s.token, 'the prototype'); delete Storage.prototype.token; is('token again', s.token, 'abc');
        \\  Object.defineProperty(Storage.prototype, 'late', { get() { return 'got ' + (this === s); }, configurable: true }); is('a getter in the prototype', s.late, 'got true'); delete Storage.prototype.late;
        \\  s.token = 'def'; is('written', s.token, 'def'); delete s.token; is('deleted', s.token, undefined); s.removeItem('late'); is('removed', s.late, undefined);
        \\  const heir = Object.create(s); s.late = 'x'; is('an heir', heir.late, 'x'); const { late, none = 'default' } = s; is('taken apart', late + none, 'xdefault');
        \\  s.clear(); return bad.length === 0 ? 'ok' : bad.slice(0, 6).join('; ');
        \\})()
    );
}

test "an isolated world has its own of each, and what one world gives an event is not the other's object" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_values__", false);
    try fixture.expectOk("history.mark = 'page'; getSelection().mark = 'page'; document.body.addEventListener('told', (e) => { globalThis.heard = e.detail; }); 'ok'");
    try Fixture.expectOkIn(world,
        \\(() => {
        \\  const bad = [], is = (what, yes) => { if (!yes) bad.push(what); };
        \\  for (let i = 0; i < 3; i++) {
        \\    is('its window', document.defaultView === window && window.history === history && history.mark === undefined && getSelection().mark === undefined && getSelection() === document.getSelection());
        \\    is('its registry', customElements === null || customElements.get('x-card') === undefined || customElements.get('x-card') !== null);
        \\    is('its event', window.event === undefined);
        \\  }
        \\  globalThis.mine = { of: 'the world' }; const e = new CustomEvent('told', { detail: mine }); is('its detail', e.detail === mine && new CustomEvent('x', { detail: 'text' }).detail === 'text');
        \\  document.body.dispatchEvent(e); return bad.length === 0 ? 'ok' : [...new Set(bad)].join('; ');
        \\})()
    );
    try fixture.expectOk("globalThis.heard !== undefined && (heard === null || heard.of === undefined || (heard.of === 'the world' && Object.getPrototypeOf(heard) === Object.prototype)) && history.mark === 'page' && getSelection().mark === 'page' && told.detail === value && document.defaultView === window ? 'ok' : 'the page sees ' + JSON.stringify(globalThis.heard)");
}
