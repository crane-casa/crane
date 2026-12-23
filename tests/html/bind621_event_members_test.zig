//! Lane bind621 (GitHub #621): what an event was initialized to - a key, an input's data, the element the pointer left, the button
//! that submitted - is answered from the event by the binding itself (bind621_field_members_test.zig has the attributes that are a
//! number or a boolean of the event's State).
//!
//! - each read is answered once, outside the DOM-algorithm bracket;
//! - each attribute is what the constructor was given, or its default, and an event the browser made says so of itself: rules in the
//!   page's own script, checked in Chrome 160 too.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.key = new KeyboardEvent('keydown', { key: 'a', code: 'KeyA', location: 1, ctrlKey: true, repeat: true, isComposing: true, keyCode: 65, charCode: 97 });
    \\globalThis.typed = new InputEvent('input', { data: 'x', inputType: 'insertText' }); globalThis.erased = new InputEvent('input');
    \\globalThis.pointed = new MouseEvent('mouseover', { relatedTarget: el }); globalThis.focused = new FocusEvent('focusin', { relatedTarget: span }); globalThis.alone = new FocusEvent('focusin');
    \\globalThis.hashed = new HashChangeEvent('hashchange', { oldURL: 'http://a/#1', newURL: 'http://a/#2' }); globalThis.composed = new CompositionEvent('compositionupdate', { data: 'xy' });
    \\globalThis.failed = new ErrorEvent('error', { message: 'no', filename: 'f.js', lineno: 3, colno: 4 }); globalThis.toggled = new ToggleEvent('toggle', { oldState: 'closed', newState: 'open' });
    \\globalThis.stored = new StorageEvent('storage', { key: 'k', oldValue: 'o', newValue: 'n', url: 'http://a/' }); globalThis.cleared = new StorageEvent('storage');
    \\globalThis.push = document.body.appendChild(document.createElement('button')); globalThis.submitted = new SubmitEvent('submit', { submitter: push }); globalThis.unsubmitted = new SubmitEvent('submit');
    \\globalThis.animated = new AnimationEvent('animationend', { animationName: 'spin', pseudoElement: '::before', elapsedTime: 1.5 }); globalThis.moved = new TransitionEvent('transitionend', { propertyName: 'color', pseudoElement: '::after', elapsedTime: 0.25 });
    \\globalThis.ended = new CloseEvent('close', { reason: 'bye', code: 1000, wasClean: true }); globalThis.progress = new ProgressEvent('progress', { lengthComputable: true, loaded: 3, total: 9 });
    \\globalThis.shown = new PageTransitionEvent('pageshow', { persisted: true }); globalThis.popped = new PopStateEvent('popstate'); 'ok'
;

const reads = [_][]const u8{
    "if (key.key === 'a') k++;",
    "if (key.code === 'KeyA') k++;",
    "if (key.location === 1) k++;",
    "if (key.ctrlKey) k++;",
    "if (!key.shiftKey) k++;",
    "if (!key.altKey) k++;",
    "if (!key.metaKey) k++;",
    "if (key.repeat) k++;",
    "if (key.isComposing) k++;",
    "if (key.keyCode === 65) k++;",
    "if (key.charCode === 97) k++;",
    "if (!key.isTrusted) k++;",
    "if (typed.data === 'x') k++;",
    "if (typed.inputType === 'insertText') k++;",
    "if (!typed.isComposing) k++;",
    "if (erased.data === null) k++;",
    "if (erased.inputType === '') k++;",
    "if (pointed.relatedTarget === el) k++;",
    "if (focused.relatedTarget === span) k++;",
    "if (alone.relatedTarget === null) k++;",
    "if (hashed.oldURL === 'http://a/#1') k++;",
    "if (hashed.newURL === 'http://a/#2') k++;",
    "if (composed.data === 'xy') k++;",
    "if (failed.message === 'no') k++;",
    "if (failed.filename === 'f.js') k++;",
    "if (failed.lineno === 3) k++;",
    "if (failed.colno === 4) k++;",
    "if (toggled.oldState === 'closed') k++;",
    "if (toggled.newState === 'open') k++;",
    "if (stored.key === 'k') k++;",
    "if (stored.oldValue === 'o') k++;",
    "if (stored.newValue === 'n') k++;",
    "if (stored.url === 'http://a/') k++;",
    "if (cleared.key === null) k++;",
    "if (cleared.storageArea === null) k++;",
    "if (submitted.submitter === push) k++;",
    "if (unsubmitted.submitter === null) k++;",
    "if (animated.animationName === 'spin') k++;",
    "if (animated.pseudoElement === '::before') k++;",
    "if (animated.elapsedTime === 1.5) k++;",
    "if (moved.propertyName === 'color') k++;",
    "if (moved.pseudoElement === '::after') k++;",
    "if (moved.elapsedTime === 0.25) k++;",
    "if (ended.reason === 'bye') k++;",
    "if (ended.code === 1000) k++;",
    "if (ended.wasClean) k++;",
    "if (progress.lengthComputable) k++;",
    "if (progress.loaded === 3) k++;",
    "if (progress.total === 9) k++;",
    "if (shown.persisted) k++;",
    "if (!popped.hasUAVisualTransition) k++;",
};

test "each read of what an event was initialized to is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (reads) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

test "an event's attributes are what its constructor was given, or their defaults" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], area = document.body.appendChild(document.createElement('iframe'));
        \\  const cases = [
        \\    // An interface, its members' defaults, and other values.
        \\    [KeyboardEvent, { key: '', code: '', location: 0, ctrlKey: false, shiftKey: false, altKey: false, metaKey: false, repeat: false, isComposing: false, keyCode: 0, charCode: 0 }, { key: '\u00e9', code: 'x'.repeat(300), location: 4294967295, shiftKey: true, altKey: true, metaKey: true, keyCode: 13, charCode: 13 }],
        \\    [InputEvent, { data: null, inputType: '', isComposing: false }, { data: '', inputType: 'deleteContentBackward', isComposing: true }], [InputEvent, {}, { data: '\u{1f600}\ud800' }],
        \\    [MouseEvent, { relatedTarget: null, isTrusted: false }, { relatedTarget: document }], [MouseEvent, {}, { relatedTarget: window }], [FocusEvent, { relatedTarget: null }, { relatedTarget: new EventTarget() }],
        \\    [HashChangeEvent, { oldURL: '', newURL: '' }, { oldURL: 'a', newURL: '\u00e9' }], [CompositionEvent, { data: '' }, { data: '\u00e9' }],
        \\    [ErrorEvent, { message: '', filename: '', lineno: 0, colno: 0 }, { message: 'm\u00e9', filename: 'g', lineno: 4294967295, colno: 7 }], [ToggleEvent, { oldState: '', newState: '' }, { oldState: 'open', newState: 'closed' }],
        \\    [StorageEvent, { key: null, oldValue: null, newValue: null, url: '', storageArea: null }, { key: '', oldValue: '', newValue: '\u00e9', url: 'u' }],
        \\    [SubmitEvent, { submitter: null }, { submitter: document.createElement('input') }], [AnimationEvent, { animationName: '', elapsedTime: 0, pseudoElement: '' }, { animationName: 'n', elapsedTime: -1, pseudoElement: 'p' }],
        \\    [TransitionEvent, { propertyName: '', elapsedTime: 0, pseudoElement: '' }, { propertyName: 'n', elapsedTime: 2, pseudoElement: 'p' }], [CloseEvent, { wasClean: false, code: 0, reason: '' }, { wasClean: true, code: 4999, reason: '\u00e9' }],
        \\    [ProgressEvent, { lengthComputable: false, loaded: 0, total: 0 }, { lengthComputable: true, loaded: 5, total: 7 }], [PageTransitionEvent, { persisted: false }, { persisted: true }], [PopStateEvent, { hasUAVisualTransition: false }, { hasUAVisualTransition: true }],
        \\  ];
        \\  for (const [Type, defaults, given] of cases) {
        \\    const plain = new Type('t'), event = new Type('t', given), names = Object.keys({ ...defaults, ...given });
        \\    for (let i = 0; i < 2; i++) for (const name of names) {
        \\      if (name in defaults && plain[name] !== defaults[name]) bad.push(Type.name + '.' + name + ': ' + plain[name]);
        \\      if (event[name] !== (name in given ? given[name] : defaults[name])) bad.push(Type.name + '.' + name + ' given: ' + event[name]);
        \\    }
        \\    if (event.isTrusted !== false) bad.push(Type.name + ' is trusted');
        \\  }
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}

test "a related target is seen from the listener's tree, and an event the browser made is trusted" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], host = document.body.appendChild(document.createElement('div')), shadow = host.attachShadow({ mode: 'open' }), a = shadow.appendChild(document.createElement('input')), b = document.body.appendChild(document.createElement('input'));
        \\  const seen = []; for (const [where, target] of [['b', b], ['host', host], ['a', a], ['document', document]]) target.addEventListener('focusin', (e) => seen.push([where, e.relatedTarget, e.isTrusted, e.target]));
        \\  a.focus(); seen.length = 0; b.focus();
        \\  if (seen.length === 0 || !seen.every(([, related, trusted, target]) => related === host && trusted === true && target === b)) bad.push('from a shadow tree: ' + seen.map(([where, related]) => where + ' ' + (related && related.localName)));
        \\  seen.length = 0; a.focus(); const inside = seen.find(([where]) => where === 'a'), outside = seen.find(([where]) => where === 'document');
        \\  if (!inside || inside[1] !== b || !outside || outside[1] !== b || outside[3] !== host) bad.push('into a shadow tree');
        \\  // Kept past its dispatch, an event has no target of a shadow tree's (DOM 2.9 step 11, "clear targets").
        \\  let kept = null; shadow.addEventListener('over', (e) => { kept = e; }, { once: true }); const inner = shadow.appendChild(document.createElement('i')), inner2 = shadow.appendChild(document.createElement('b'));
        \\  inner.dispatchEvent(new MouseEvent('over', { relatedTarget: b, bubbles: true })); if (!kept || kept.target !== null || kept.relatedTarget !== null) bad.push('a kept event');
        \\  const click = []; b.addEventListener('click', (e) => click.push(e.isTrusted)); b.click(); b.dispatchEvent(new MouseEvent('click')); if (click.join() !== 'false,false') bad.push('click() is not a user: ' + click);
        \\  // The members of an event that is gone but for its wrapper.
        \\  const old = new KeyboardEvent('k', { key: 'x' }); for (let i = 0; i < 100; i++) new KeyboardEvent('k'); if (old.key !== 'x' || Object.getOwnPropertyDescriptor(KeyboardEvent.prototype, 'key').get.call(old) !== 'x') bad.push('an old one');
        \\  for (const [Type, name] of [[KeyboardEvent, 'key'], [MouseEvent, 'relatedTarget'], [SubmitEvent, 'submitter'], [StorageEvent, 'url']]) if (throwsIn(TypeError, () => Object.getOwnPropertyDescriptor(Type.prototype, name).get.call(new Event('e'))) !== '') bad.push(name + ' of a plain event');
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 5).join('; ');
        \\})()
    );
}
