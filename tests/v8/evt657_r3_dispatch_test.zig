//! Lane evt657 round 3 (GitHub #657, #665): what is left of a listener call
//! and of a path visit, measured at 4.0k instructions a listener and about
//! 150 a visit to a target with no listener ([ruling evt657-9], -10):
//!
//! - invoke returns before currentTarget and inner invoke for a path item with
//!   no listener and no local step (change 6);
//! - inner invoke finds targetGlobal's window once per node document, and
//!   still asks whether it is fully active before every listener (change 3);
//! - an owned event type is told apart from the event's by its length and
//!   first word (change 4);
//! - the listener's call takes the realm inner invoke found as a hint the
//!   engine confirms (engine.CallbackInterface.realm), and leaves out the user
//!   callback entry point of Long Animation Frames that the event listener
//!   one already made for that realm (`timing_recorded`) (changes 1 and 2);
//! - the call enters no context it is already in (change 5).
//!
//! Each change only skips work. The tests pin what each must keep - the
//! [ruling evt657-9] and [ruling evt657-10] conditions - and count, in Debug
//! builds, that each fast path engaged (dom.event_listener_list.
//! DispatchCounts; protocol_agents.ReadPathCounts). The Long Animation Frames
//! pins are tests/html/evt657_r3_loaf_test.zig's: they need a real page and
//! its frames.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

const DispatchCounts = dom.event_listener_list.DispatchCounts;
const document_activity = dom.document_activity;

fn domCount(page: *fixture.Page, comptime counter: DispatchCounts.Counter) u64 {
    return DispatchCounts.read(page.browser, counter);
}

fn hints(page: *fixture.Page) !u64 {
    if (comptime builtin.mode == .debug) return (try page.record()).read_path_counts.callback_realm_hints;
    return 0;
}

fn timingSkips(page: *fixture.Page) !u64 {
    if (comptime builtin.mode == .debug) return (try page.record()).read_path_counts.callback_timing_skips;
    return 0;
}

fn reentriesSkipped(page: *fixture.Page) !u64 {
    if (comptime builtin.mode == .debug) return (try page.record()).read_path_counts.callback_context_reentries_skipped;
    return 0;
}

// ----------------------------------------------------------------------------
// Change 6: a path item with no listener
// ----------------------------------------------------------------------------

test "evt657 r3: a list-less checkbox and label keep their activation behaviour; listeners further along read their own phase and targets" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const label = document.body.appendChild(document.createElement('label'));
        \\const box = label.appendChild(document.createElement('input'));
        \\box.type = 'checkbox';
        \\const seen = [];
        \\document.addEventListener('click', (e) => seen.push('doc:' + [e.eventPhase, e.currentTarget === document].join(':')), true);
        \\document.body.addEventListener('click', (e) => seen.push('click:' + [e.eventPhase, e.currentTarget === document.body, e.target === box, box.checked].join(':')));
        \\document.body.addEventListener('input', (e) => seen.push('input:' + (e.target === box)));
        \\document.body.addEventListener('change', (e) => seen.push('change:' + (e.target === box)));
        \\const clicked = new MouseEvent('click', { bubbles: true, cancelable: true });
        \\const result = box.dispatchEvent(clicked);
        \\seen.push('after:' + [box.checked, result, clicked.eventPhase, clicked.currentTarget === null, clicked.target === box].join(':'));
        \\label.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
        \\seen.push('label:' + box.checked);
        \\seen.join(' ')
    , "doc:1:true click:3:true:true:true input:true change:true after:true:true:0:true:true " ++
        "doc:1:true click:3:true:false:true doc:1:true click:3:true:true:false input:true change:true label:false");
}

test "evt657 r3: a listener added during dispatch to a list-less target further along the path runs there" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const outer = document.body.appendChild(document.createElement('div'));
        \\const inner = outer.appendChild(document.createElement('div'));
        \\const seen = [];
        \\inner.addEventListener('grow', (e) => {
        \\  seen.push('inner:' + e.eventPhase);
        \\  outer.addEventListener('grow', (f) => seen.push('outer:' + [f.eventPhase, f.currentTarget === outer, f.target === inner].join(':')));
        \\  document.addEventListener('grow', (f) => seen.push('doc:' + f.eventPhase), true);
        \\});
        \\inner.dispatchEvent(new Event('grow', { bubbles: true }));
        \\seen.join(' ')
    , "inner:2 outer:3:true:true");
}

test "evt657 r3: a dispatch through targets with no listener visits none of them" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\let node = document.body.appendChild(document.createElement('div'));
        \\for (let d = 0; d < 9; d++) node = node.appendChild(document.createElement('div'));
        \\globalThis.deep = node;
        \\'ok'
    );
    const before = domCount(&page, .listless_visits);
    // Ten divs, body, html, the document and the window: 14 items, visited
    // in both passes, none with a listener.
    try fixture.expect(page.realm, "let all = true; for (let i = 0; i < 10; i++) all = deep.dispatchEvent(new Event('ping', { bubbles: true })) && all; String(all)", "true");
    // Since round 12 none of them is visited (evt657_r12_silent_path_test.zig).
    if (builtin.mode == .debug) try testing.expectEqual(before, domCount(&page, .listless_visits));
}

// ----------------------------------------------------------------------------
// Change 3: targetGlobal, asked for each listener off the node document
// ----------------------------------------------------------------------------

test "evt657 r3: inner invoke asks the target's node document's global before each listener, and the new one's after the target is adopted" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\globalThis.seen = [];
        \\for (let k = 0; k < 4; k++) el.addEventListener('ping', () => seen.push(k));
        \\el.addEventListener('warm', () => {});
        \\el.dispatchEvent(new Event('warm'));
        \\'ok'
    );
    // Round 4 keeps whether a realm's Window is fully active on the realm
    // (dom.document_activity), so a dispatch finds nothing at all where round
    // 3 looked the window up once per inner invoke.
    const found = document_activity.Counts.read(page.browser, .found);
    try fixture.expect(page.realm, "el.dispatchEvent(new Event('ping')); seen.join('')", "0123");
    try testing.expectEqual(found, document_activity.Counts.read(page.browser, .found));
    // A listener that adopts the target into another document: the next
    // listener's targetGlobal is the new node document's (DOM inner invoke
    // step 2.6, per listener). A document made by createHTMLDocument is the
    // page's realm's, whose Window's Document is fully active: they all run.
    try fixture.expect(page.realm,
        \\const other = document.implementation.createHTMLDocument('');
        \\const moved = document.body.appendChild(document.createElement('p'));
        \\const log = [];
        \\moved.addEventListener('ping', () => { log.push('a'); other.body.appendChild(moved); });
        \\moved.addEventListener('ping', () => log.push('b:' + (moved.ownerDocument === other)));
        \\moved.dispatchEvent(new Event('ping'));
        \\log.join(' ')
    , "a b:true");
    try testing.expectEqual(found, document_activity.Counts.read(page.browser, .found));
}

// ----------------------------------------------------------------------------
// Change 4: an owned type's length and first word, and before them its tag
// ----------------------------------------------------------------------------

test "evt657 r3: owned event types match by their whole string: same length, same first word and longer names" {
    var page = try fixture.Page.make();
    defer page.end();
    const before = domCount(&page, .types_compared);
    try fixture.expect(page.realm,
        \\const el = document.createElement('div');
        \\const seen = [];
        \\const types = ['ping', 'pinG', 'pin', 'pingx', 'custom-event-name-a', 'custom-event-name-b', 'custom-e', 'x'];
        \\for (const t of types) el.addEventListener(t, (e) => seen.push(t + '=' + e.type));
        \\for (const t of types) el.dispatchEvent(new Event(t));
        \\seen.join(' ')
    , "ping=ping pinG=pinG pin=pin pingx=pingx custom-event-name-a=custom-event-name-a custom-event-name-b=custom-event-name-b custom-e=custom-e x=x");
    // Each event was held against its own type alone, in each of the two passes: the eight have eight tags.
    if (builtin.mode == .debug) try testing.expectEqual(before + 8 * 2, domCount(&page, .types_compared));
}

// ----------------------------------------------------------------------------
// Changes 1 and 5: the realm hint, and a context already entered
// ----------------------------------------------------------------------------

test "evt657 r3: a page listener called from page script takes the confirmed realm hint, records one entry point and enters no context it is in" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, "globalThis.el = document.createElement('div'); globalThis.n = 0; el.addEventListener('ping', () => { n++; }); 'ok'");
    const hints_before = try hints(&page);
    const skips_before = try timingSkips(&page);
    const reentries_before = try reentriesSkipped(&page);
    try fixture.expect(page.realm, "for (let i = 0; i < 10; i++) el.dispatchEvent(new Event('ping')); String(n)", "10");
    if (builtin.mode == .debug) {
        // The first call confirms the hint; the later ones are of a listener
        // known to be that realm's script function (round 4), which has
        // nothing to confirm.
        const known = (try page.record()).read_path_counts.callback_script_functions;
        try testing.expect(try hints(&page) + known >= hints_before + 10);
        // The listener's global is a Window: inner invoke ran the event
        // listener entry point for the hint's realm, so the call leaves out
        // the user callback one.
        try testing.expect(try timingSkips(&page) >= skips_before + 10);
        try testing.expect(try reentriesSkipped(&page) >= reentries_before + 10);
    }
}

test "evt657 r3: a page listener dispatched from a frame's script enters the page's context: the frame's is the one entered" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(page.realm, "globalThis.el = document.createElement('div'); globalThis.n = 0; el.addEventListener('ping', () => { n++; }); 'ok'");
    const el = try fixture.global(page.realm, "el");
    defer ffi.v8_Global_Dispose(el);
    try fixture.setGlobal(frame, "parentEl", el);
    const reentries_before = try reentriesSkipped(&page);
    try fixture.ok(frame, "for (let i = 0; i < 5; i++) parentEl.dispatchEvent(new Event('ping')); 'ok'");
    try fixture.expect(page.realm, "String(n)", "5");
    if (builtin.mode == .debug) try testing.expectEqual(reentries_before, try reentriesSkipped(&page));
}

test "evt657 r3: a frame realm's listener on a page target still runs once that realm is destroyed with no document, as before" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(frame, "globalThis.frameListener = function () { this.setAttribute('data-ran', 'yes'); }; 'ok'");
    const listener = try fixture.global(frame, "frameListener");
    defer ffi.v8_Global_Dispose(listener);
    try fixture.setGlobal(page.realm, "frameListener", listener);
    try fixture.expect(page.realm,
        \\globalThis.target = document.body.appendChild(document.createElement('div'));
        \\target.addEventListener('x', frameListener);
        \\target.dispatchEvent(new Event('x'));
        \\const ran = target.getAttribute('data-ran');
        \\target.removeAttribute('data-ran');
        \\ran
    , "yes");
    // The fixture's frame realm has no navigable and no Document: none is
    // "not fully active", so neither inner invoke's steps 2.7-2.8 nor the
    // call's refusal skips it once destroyed - main before round 3 runs it
    // (red run 6767e5df0), and round 3 must too. A real frame's listener is
    // refused once its frame is removed: tests/html/evt657_r3_loaf_test.zig.
    engine.destroyWindowRealm(frame, .global_detached);
    page.frame = null;
    try fixture.expect(page.realm, "const ok = target.dispatchEvent(new Event('x')); [ok, target.getAttribute('data-ran')].join(':')", "true:yes");
}

test "evt657 r3: a frame's listener on a page target reports its throw to the frame's global, plain or bound in either realm" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(frame,
        \\globalThis.frameErrors = [];
        \\window.addEventListener('error', (e) => { frameErrors.push(e.message); e.preventDefault(); });
        \\globalThis.thrower = function thrower(e) { throw new Error(e.type); };
        \\globalThis.boundInFrame = thrower.bind(null);
        \\'ok'
    );
    const thrower = try fixture.global(frame, "thrower");
    defer ffi.v8_Global_Dispose(thrower);
    try fixture.setGlobal(page.realm, "frameThrower", thrower);
    const bound = try fixture.global(frame, "boundInFrame");
    defer ffi.v8_Global_Dispose(bound);
    try fixture.setGlobal(page.realm, "frameBound", bound);
    const hints_before = try hints(&page);
    try fixture.ok(page.realm,
        \\globalThis.pageErrors = [];
        \\window.addEventListener('error', (e) => { pageErrors.push(e.message); e.preventDefault(); });
        \\const t = document.body.appendChild(document.createElement('p'));
        \\t.addEventListener('plain', frameThrower);
        \\t.addEventListener('bound-in-frame', frameBound);
        \\t.addEventListener('bound-in-page', Function.prototype.bind.call(frameThrower, null));
        \\for (const type of ['plain', 'bound-in-frame', 'bound-in-page']) t.dispatchEvent(new Event(type));
        \\'ok'
    );
    try fixture.expect(frame, "frameErrors.join(' ')", "Error: plain Error: bound-in-frame Error: bound-in-page");
    try fixture.expect(page.realm, "pageErrors.join(' ')", "");
    // The plain function's hint is its creation context; the bound ones are
    // decided as before, whatever their creation context.
    if (builtin.mode == .debug) try testing.expect(try hints(&page) >= hints_before + 1);
}

// ----------------------------------------------------------------------------
// [ruling evt657-12]: a hint the call does not confirm, and a context entered
// but not current
// ----------------------------------------------------------------------------

const Captured = struct {
    reports: usize = 0,
    realm: ?runtime.Context = null,

    fn report(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
        const self: *Captured = @ptrCast(@alignCast(host.?));
        self.reports += 1;
        self.realm = info.realm;
    }
};

test "evt657 r3: a realm hint that names the wrong realm is not used: the callback runs once, in its creation context" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(page.realm,
        \\globalThis.calls = 0;
        \\globalThis.pageThrower = function () { calls++; throw new Error('wrong hint'); };
        \\globalThis.target = document.createElement('div');
        \\globalThis.ev = new Event('ping');
        \\'ok'
    );
    const function = try fixture.global(page.realm, "pageThrower");
    defer ffi.v8_Global_Dispose(function);
    const target = try fixture.platformObject(page.realm, "target");
    const event = try fixture.platformObject(page.realm, "ev");
    const hints_before = try hints(&page);
    const skips_before = try timingSkips(&page);
    // The page's function, with the frame's realm as its hint - as inner
    // invoke would never pass it, and a bound function or a proxy can.
    const callback: engine.CallbackInterface = .{
        .object = .{ .value = runtime.JSValue.fromHandle(@ptrCast(function)) },
        .context = page.realm,
        .realm = frame,
        .timing_recorded = true,
    };
    var captured: Captured = .{};
    const returned = try interfaces.EventListener.invoke_handleEvent(page.realm, &callback, .{ .value = .{ .instance = target } }, event, .{
        .report = .{ .report = Captured.report, .host = &captured },
    }, testing.allocator);
    switch (returned) {
        .throw => |thrown| thrown.release(),
        .normal => |value| value.release(testing.allocator),
    }
    try fixture.expect(page.realm, "String(calls)", "1");
    // Reported for the function's own realm: the page's, not the hint's.
    try testing.expectEqual(@as(usize, 1), captured.reports);
    try testing.expect(captured.realm == page.realm);
    if (builtin.mode == .debug) {
        try testing.expectEqual(hints_before, try hints(&page));
        try testing.expectEqual(skips_before, try timingSkips(&page));
    }
}

test "evt657 r3: a page listener called while a frame's function runs under page script still enters the page's context" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(frame, "globalThis.frameDispatch = EventTarget.prototype.dispatchEvent; 'ok'");
    const dispatch = try fixture.global(frame, "frameDispatch");
    defer ffi.v8_Global_Dispose(dispatch);
    try fixture.setGlobal(page.realm, "frameDispatch", dispatch);
    try fixture.ok(page.realm,
        \\globalThis.el = document.createElement('div');
        \\globalThis.seen = [];
        \\el.addEventListener('ping', function (e) { seen.push([this === el, e.currentTarget === el, typeof document.title].join(':')); });
        \\'ok'
    );
    const reentries_before = try reentriesSkipped(&page);
    // Page script is the entered realm; the frame's dispatchEvent the current
    // one while the page's listener is called: the call enters the page's
    // context, though it is the entered one.
    try fixture.expect(page.realm, "frameDispatch.call(el, new Event('ping')); seen.join(' ')", "true:true:string");
    if (builtin.mode == .debug) try testing.expectEqual(reentries_before, try reentriesSkipped(&page));
}
