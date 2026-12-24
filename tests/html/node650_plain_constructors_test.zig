//! A constructor that is given nothing, or strings, integers and options objects that are plain data, is answered from the
//! call's own words (GitHub #650, #843; engines/v8 direct_members.zig `constructPlainly`, `construct`).
//!
//! `new Event('x')` was already (node650_direct_construct_test.zig). `new XMLSerializer()`, `new DOMRect(0, 0, w, h)` and
//! `new MouseEvent('click')` still entered the binding's bracket, asked for their realm, its context and `this` by handles,
//! and gave the constructor its defaults through the conversions: 510 instructions of the 3,400 that an object with nothing
//! in it cost.
//!
//! What this file pins:
//! - it engages, for each of the interfaces, from the realm's second on;
//! - whatever asks for more is the generic callback's, and answers what it answered;
//! - the object is the one the constructor steps make, to every read of it.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Of a hundred calls: a collection or a report may be owed at one, which the generic callback pays.
const nearly_all = 95;

const direct_calls = [_][]const u8{
    // Nothing given.
    "new XMLSerializer()",
    "new XPathEvaluator()",
    "new DOMParser()",
    "new TextEncoder()",
    "new TextDecoder()",
    "new EventTarget()",
    "new AbortController()",
    "new DataTransfer()",
    "new Headers()",
    "new FormData()",
    "new Path2D()",
    "new Range()",
    "new FileReader()",
    "new URLSearchParams()",
    "new DOMMatrix()",
    "new DOMMatrixReadOnly()",
    "new DOMRect()",
    "new DOMRectReadOnly()",
    "new DOMPoint()",
    "new DOMPointReadOnly()",
    // Numbers, for as many of the arguments as the call has.
    "new DOMRect(1, 2, 3, i)",
    "new DOMRectReadOnly(i)",
    "new DOMPoint(-i, 2)",
    "new DOMPointReadOnly(1, 2, 3, i)",
    "new DOMPoint(undefined, i)",
    "new DOMRect(1.5, -0, NaN, i)",
    "new DOMMatrix([1, 0, 0, 1, i, 6])",
    "new DOMMatrixReadOnly([i, 0.5, 0, 1, 0, 0])",
    // A text where one is taken among other things.
    "new URLSearchParams('a=b&c=' + i)",
    "new URLSearchParams('?a=b')",
    "new URLSearchParams(undefined)",
    // Strings, and options objects: nothing of the page's runs for them.
    "new TextDecoder('utf-16le')",
    "new TextDecoder('utf-8', { fatal: true, ignoreBOM: i > 5 })",
    "new StaticRange({ startContainer: document, startOffset: 0, endContainer: document.body, endOffset: i })",
    "new UIEvent('x', { detail: i, bubbles: true })",
    "new FocusEvent('focus', { relatedTarget: document.body })",
    "new MouseEvent('click', { bubbles: true, clientX: i, button: 1, relatedTarget: document })",
    "new WheelEvent('wheel', { deltaY: 1.5, deltaMode: 1 })",
    "new PointerEvent('pointerdown', { pressure: 0.5, pointerId: i })",
    "new KeyboardEvent('keydown', { repeat: true })",
    "new InputEvent('input', { cancelable: true })",
    "new ProgressEvent('progress', { loaded: i, total: 100, lengthComputable: true })",
    "new ByteLengthQueuingStrategy({ highWaterMark: 1 })",
    "new CountQueuingStrategy({ highWaterMark: i + 0.5 })",
    "new CSSStyleSheet()",
    "new CSSStyleSheet({ disabled: true })",
    // Short texts among their members.
    "new KeyboardEvent('keydown', { key: 'a', code: 'KeyA', bubbles: true })",
    "new InputEvent('input', { data: 'x', inputType: 'insertText' })",
    "new CompositionEvent('compositionupdate', { data: '' })",
    "new PointerEvent('pointerdown', { pointerType: 'mouse', isPrimary: true })",
    // An event's type.
    "new UIEvent('x')",
    "new FocusEvent('focus')",
    "new MouseEvent('click')",
    "new WheelEvent('wheel')",
    "new PointerEvent('pointerdown')",
    "new KeyboardEvent('keydown')",
    "new InputEvent('input')",
    "new CompositionEvent('compositionend')",
    "new ProgressEvent('type' + i)",
    "new KeyboardEvent('a type that is longer than twenty-three bytes')",
    // Nodes: V8's own object becomes the wrapper.
    "new DocumentFragment()",
    "new Comment('x' + i)",
    "new Text('x')",
};

test "node650: a constructor that is given nothing or plain data makes its object with no binding entry" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    var wrong: usize = 0;
    inline for (direct_calls) |made| {
        // The realm's first of the interface is the generic callback's, and says what the next ones need.
        try fixture.expectOk("(() => { const i = 0; return " ++ made ++ " ? 'ok' : 'none'; })()");
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf("if (" ++ made ++ ") k++;"));
        const answered = try fixture.counter("direct_member_calls") - direct;
        const entered = try fixture.bindingEntries() - entries;
        if (answered < nearly_all or entered != @as(u64, @intCast(100 - @min(100, answered)))) {
            std.debug.print("{s}: {d} of 100 direct, {d} binding entries\n", .{ made, answered, entered });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

/// Constructions that ask for more, or for something else, and what each must come to.
const generic_calls = [_][]const u8{
    "if (new DOMRect('5').x === 5) k++;",
    "if (new DOMRect({ valueOf() { return 7; } }).x === 7) k++;",
    "try { new DOMPoint(Symbol()); } catch (e) { if (e instanceof TypeError) k++; }",
    "if (new DOMMatrix([1, 0, 0, 1, '5', 6]).e === 5) k++;",
    "if (new DOMMatrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 3, 0, 0, 0, 0, 1]).m33 === 3) k++;",
    "try { new DOMMatrix([1, 0, 0, 1, 5]); } catch (e) { if (e instanceof TypeError) k++; }",
    "if (new Headers({ get a() { return 'b'; } }).get('a') === 'b') k++;",
    "try { new Headers(5); } catch (e) { if (e instanceof TypeError) k++; }",
    "if (new URLSearchParams([['a', 'h\\u00e9']]).get('a') === 'h\\u00e9') k++;",
    "if (new URLSearchParams({ a: 0.5 }).get('a') === '0.5') k++;",
    "if (new URLSearchParams(new URLSearchParams('a=b')).get('a') === 'b') k++;",
    "if (new URLSearchParams(5).has('5')) k++;",
    "if (new URLSearchParams(null).has('null')) k++;",
    "if (new URLSearchParams('a=\\ud800').get('a') === '\\ufffd') k++;",
    "if (new URLSearchParams('a=h\\u00e9').get('a') === 'h\\u00e9') k++;",
    "try { new URLSearchParams([['a']]); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { new TextDecoder('no such encoding'); } catch (e) { if (e instanceof RangeError) k++; }",
    "try { new FormData(5); } catch (e) { if (e instanceof TypeError) k++; }",
    "if (new Path2D('M0 0')) k++;",
    // An options object that a script may run for, or that gives what another conversion takes.
    "if (new MouseEvent('x', { get clientX() { return 5; } }).clientX === 5) k++;",
    "if (new MouseEvent('x', { view: window }).view === window) k++;",
    "if (new FocusEvent('x', { relatedTarget: performance }).relatedTarget === performance) k++;",
    "if (new KeyboardEvent('x', { key: 5 }).key === '5') k++;",
    "if (new KeyboardEvent('x', { key: null }).key === 'null') k++;",
    "if (new KeyboardEvent('x', { key: 'h\\u00e9' }).key === 'h\\u00e9') k++;",
    "if (new KeyboardEvent('x', { key: '\\u65e5' }).key === '\\u65e5') k++;",
    "if (new KeyboardEvent('x', { key: 'a'.repeat(41) }).key.length === 41) k++;",
    "if (new KeyboardEvent('x', { key: 'one part, and another ' + i }).key.endsWith(' ' + i)) k++;",
    "if (new InputEvent('x', { data: { toString: () => 'y' } }).data === 'y') k++;",
    "try { new KeyboardEvent('x', { key: Symbol() }); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { new CountQueuingStrategy({}); } catch (e) { if (e instanceof TypeError) k++; }",
    "if (new CountQueuingStrategy({ highWaterMark: '7' }).highWaterMark === 7) k++;",
    "if (new CSSStyleSheet({ media: 'print' }).media.mediaText === 'print') k++;",
    "try { new CSSStyleSheet({ baseURL: 'http://[' }); } catch (e) { if (e.name === 'NotAllowedError') k++; }",
    "try { new MouseEvent('x', { relatedTarget: {} }); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { new WheelEvent('x', { deltaX: NaN }); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { new StaticRange({ startContainer: document, startOffset: 0, endContainer: document }); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { new StaticRange({ startContainer: document.doctype ?? document.implementation.createDocumentType('a', '', ''), startOffset: 0, endContainer: document, endOffset: 0 }); } catch (e) { if (e.name === 'InvalidNodeTypeError') k++; }",
    "if (new MouseEvent({ toString: () => 'y' }).type === 'y') k++;",
    "try { new UIEvent(); } catch (e) { if (e instanceof TypeError) k++; }",
    "if (new Text().data === '') k++;",
    "if (new Comment({ toString: () => 'y' }).data === 'y') k++;",
    "{ class Mine extends DocumentFragment {} const f = new Mine(); f.append('a'); if (Object.getPrototypeOf(f) === Mine.prototype && f.textContent === 'a') k++; }",
    // Another NewTarget, or none.
    "{ class Mine extends EventTarget {} const t = new Mine(); if (Object.getPrototypeOf(t) === Mine.prototype) k++; }",
    "{ const t = Reflect.construct(DOMRect, [], class Other {}); if (!(t instanceof DOMRect) && Object.getOwnPropertyDescriptor(DOMRect.prototype, 'x').get.call(t) === 0) k++; }",
    "try { EventTarget(); } catch (e) { if (e instanceof TypeError) k++; }",
    "try { DOMMatrix.call(new DOMMatrix(), 1); } catch (e) { if (e instanceof TypeError) k++; }",
};

test "node650: a construction that asks for anything more is the generic callback's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("new DOMRect(); new DOMPoint(); new DOMMatrix(); new Headers(); new URLSearchParams(); new TextDecoder(); new FormData(); new Path2D(); new MouseEvent('x'); new KeyboardEvent('x'); new UIEvent('x'); new EventTarget(); new Text('x'); new Comment('x'); new DocumentFragment(); 'ok'");
    inline for (generic_calls) |body| {
        const before = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        const entries = try fixture.bindingEntries() - before;
        errdefer std.debug.print("call: {s}: {d} binding entries\n", .{ body, entries });
        if (counts) try testing.expect(entries >= 100);
    }
}

test "node650: the object is the one the constructor steps make, to every read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The oracle is the same construction for a subclass, which is the generic callback's.
    try fixture.expectOk(
        \\const calls = [
        \\  [XMLSerializer], [XPathEvaluator], [DOMParser], [TextEncoder], [TextDecoder], [EventTarget], [AbortController], [DataTransfer], [Headers], [FormData], [Path2D], [Range], [FileReader],
        \\  [URLSearchParams], [URLSearchParams, ''], [URLSearchParams, '?'], [URLSearchParams, '??a=b'], [URLSearchParams, 'a=b&a=c&d'], [URLSearchParams, '%61+%2B=%zz&=&&x'], [URLSearchParams, { a: 1 }],
        \\  [DOMMatrix], [DOMMatrixReadOnly], [DOMRect], [DOMRectReadOnly], [DOMPoint], [DOMPointReadOnly],
        \\  [DOMRect, 1, 2, 3, 4], [DOMRect, -1], [DOMRectReadOnly, 1, 2, -3, -4], [DOMPoint, 5, 6], [DOMPointReadOnly, 5, 6, 7, 8], [DOMPoint, 2147483647, -2147483648],
        \\  [UIEvent, 'x'], [FocusEvent, 'x'], [MouseEvent, 'x'], [WheelEvent, 'x'], [PointerEvent, 'x'], [KeyboardEvent, 'x'], [InputEvent, 'x'], [CompositionEvent, 'x'], [ProgressEvent, 'x'],
        \\  [MouseEvent, ''], [KeyboardEvent, '\u65e5\u672c'], [KeyboardEvent, 'a type that is longer than twenty-three bytes'], [DocumentFragment], [Comment, 'x'], [Text, 'h\u00e9'], [Text, ''],
        \\  [DOMPoint, undefined, 3], [TextDecoder, 'latin1'], [TextDecoder, 'utf-8', { fatal: true }], [TextDecoder, undefined, { ignoreBOM: 1 }],
        \\  [StaticRange, { startContainer: document, startOffset: 1, endContainer: document.body, endOffset: 0 }],
        \\  [UIEvent, 'x', { detail: 4294967297, bubbles: 1, view: null }], [FocusEvent, 'x', { relatedTarget: document.body, composed: true }],
        \\  [MouseEvent, 'x', { screenX: -5, clientY: 7, ctrlKey: true, button: 2, buttons: 3, relatedTarget: document, cancelable: true, modifierCapsLock: true }],
        \\  [WheelEvent, 'x', { deltaX: 1.5, deltaZ: -2, deltaMode: 2, altKey: true }], [PointerEvent, 'x', { pointerId: 5, width: 2.5, pressure: 0.25, tiltX: 30, isPrimary: true }],
        \\  [KeyboardEvent, 'x', { location: 2, repeat: true, isComposing: true, shiftKey: 1 }], [InputEvent, 'x', { isComposing: true }], [CompositionEvent, 'x', { bubbles: true }],
        \\  [ProgressEvent, 'x', { lengthComputable: true, loaded: 5, total: 7 }], [MouseEvent, 'x', undefined], [MouseEvent, 'x', null], [UIEvent, 'x', {}],
        \\  [KeyboardEvent, 'x', { key: 'Enter', code: 'NumpadEnter' }], [KeyboardEvent, 'x', { key: 'h\u00e9', code: '' }], [InputEvent, 'x', { data: 'a', inputType: 'insertText' }], [InputEvent, 'x', { data: null }], [InputEvent, 'x', { data: '' }],
        \\  [CompositionEvent, 'x', { data: '\u65e5' }], [PointerEvent, 'x', { pointerType: 'pen' }], [PointerEvent, 'x', { pointerType: 'a kind of its own' }], [ByteLengthQueuingStrategy, { highWaterMark: 2.5 }], [CountQueuingStrategy, { highWaterMark: Infinity }],
        \\  [CSSStyleSheet], [CSSStyleSheet, { disabled: true }], [CSSStyleSheet, { disabled: 0 }], [CSSStyleSheet, { media: 'screen, print', baseURL: '/a/b' }],
        \\];
        \\const bad = [];
        \\const said = (value) => value === null ? 'null' : typeof value === 'object' ? value.constructor.name : typeof value + ' ' + (Object.is(value, -0) ? '-0' : String(value));
        \\const readsOf = (object) => {
        \\  const reads = {};
        \\  for (let at = object; at && at !== Object.prototype; at = Object.getPrototypeOf(at))
        \\    for (const [name, d] of Object.entries(Object.getOwnPropertyDescriptors(at))) if (d.get && name !== 'timeStamp') reads[name] = said(object[name]);
        \\  return reads;
        \\};
        \\for (const [Type, ...given] of calls) {
        \\  // Its first ones, which say what an object of it needs and what its options are, and one that is answered directly.
        \\  for (let i = 0; i < 3; i++) new Type(...given);
        \\  const got = new Type(...given), want = new (class extends Type {})(...given), what = Type.name + '(' + given.join() + ')';
        \\  if (Object.getPrototypeOf(got) !== Type.prototype) bad.push(what + ': another prototype');
        \\  if (Reflect.ownKeys(got).join() !== Reflect.ownKeys(want).join()) bad.push(what + ': another set of keys');
        \\  const a = readsOf(got), b = readsOf(want);
        \\  if (Type === URLSearchParams) { a.entries = JSON.stringify([...got]) + got; b.entries = JSON.stringify([...want]) + want; }
        \\  for (const name of Object.keys(b)) if (a[name] !== b[name]) bad.push(what + '.' + name + ': ' + a[name] + ' for ' + b[name]);
        \\  if ('timeStamp' in got && !(got.timeStamp > 0 && got.timeStamp <= want.timeStamp)) bad.push(what + ': time ' + got.timeStamp + ' for ' + want.timeStamp);
        \\}
        \\bad.length ? bad.slice(0, 10).join('; ') : 'ok'
    );
}

test "node650: an object made so is whole, whatever is done with it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const bad = [];
        \\const same = (what, got, want) => { if (!Object.is(got, want)) bad.push(what + ': ' + String(got) + ' for ' + String(want)); };
        \\for (let round = 0; round < 3; round++) {
        \\  const target = new EventTarget(); let heard = 0; target.addEventListener('x', () => heard++); target.dispatchEvent(new MouseEvent('x')); same('heard', heard, 1);
        \\  const controller = new AbortController(), signal = controller.signal; let why; signal.onabort = () => { why = signal.reason; };
        \\  controller.abort('so'); same('one signal', controller.signal, signal); same('reason', why, 'so'); same('aborted', signal.aborted, true);
        \\  const late = new AbortController(); late.abort(5); same('aborted before anybody asked', late.signal.reason, 5);
        \\  const headers = new Headers(); headers.append('a', 'b'); headers.append('a', 'c'); same('headers', headers.get('a'), 'b, c');
        \\  const data = new FormData(); data.append('a', 'b'); data.append('f', new Blob(['x']), 'n'); same('entries', [...data].length, 2); same('has', data.has('a') && !data.has('b'), true); same('file', data.get('f').name, 'n');
        \\  same('decoded', new TextDecoder().decode(new TextEncoder().encode('h\u00e9')), 'h\u00e9');
        \\  same('parsed', new XMLSerializer().serializeToString(new DOMParser().parseFromString('<a/>', 'text/xml')), '<a/>');
        \\  const rect = new DOMRect(1, 2, 3, 4); rect.x = 5; same('rect', rect.right, 8);
        \\  const point = new DOMPoint(1, 2).matrixTransform(new DOMMatrix().translate(3, 4)); same('point', point.x + point.y, 10);
        \\  same('found', new XPathEvaluator().evaluate('count(//p)', document, null, XPathResult.NUMBER_TYPE).numberValue, 2);
        \\  const fragment = new DocumentFragment(), comment = new Comment('c' + round); fragment.append(new Text('a'), comment, 'b'); fragment.mine = comment.mine = round;
        \\  document.body.append(fragment); same('moved', document.body.lastChild.data + document.body.lastChild.previousSibling.data, 'bc' + round); same('kept', comment.mine + fragment.mine, 2 * round); same('the document', comment.ownerDocument, document);
        \\  document.body.lastChild.remove(); comment.previousSibling.remove(); comment.remove(); same('out', comment.parentNode, null);
        \\  const key = new KeyboardEvent('keydown'); key.initKeyboardEvent('keyup', false, false, null, 'Enter'); same('key', key.key, 'Enter');
        \\  // Its texts are its own, whatever the next call is given.
        \\  const keys = ['a', 'Shift', 'ArrowLeft'].map((k) => new KeyboardEvent('keydown', { key: k, code: k + k })); same('keys', keys.map((e) => e.key + e.code).join(), 'aaa,ShiftShiftShift,ArrowLeftArrowLeftArrowLeft');
        \\}
        \\bad.length ? bad.slice(0, 10).join('; ') : 'ok'
    );
}
