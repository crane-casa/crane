//! Lane bind621 (GitHub #621): a callback argument is read where the call's frame keeps it (interface.zig frameCallback):
//! no handle is made for the call, so there is none to let go of, and whoever keeps the callback makes the first one. The
//! value says whose handle it is (runtime.HandleOwner), and what frees or empties a handle takes only one the binding made
//! (ffi.CallbackGlobal).
//!
//! What could go wrong is all about time: a callback kept as the frame's word would be read after the frame is gone, one
//! let go of would take a slot of V8's stack for a handle's, and one not kept would be collected. So each test collects
//! between a call and what it left behind.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

/// Everything script lets go of is collected, handles and all.
fn collect(page: *fixture.Page) void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    for (0..3) |_| ffi.v8_Isolate_RequestGarbageCollection(isolate);
}

fn liveHolds() u64 {
    var live: u64 = 0;
    ffi.v8_test_TracedHolds_Stats(ffi.v8_Isolate_GetCurrent().?, &live, null, null);
    return live;
}

fn count(page: *fixture.Page, comptime field: []const u8) !u64 {
    return if (builtin.mode == .debug) @field((try page.record()).read_path_counts, field) else 0;
}

test "bind621: a callback kept past its call is the keeper's own, whatever keeps it" {
    var page = try fixture.Page.make();
    defer page.end();
    const read = try count(&page, "callback_frame_reads");
    // A node's and an EventTarget's list trace the callback, a Window's and an observer's hold it (the observer's moves out
    // of a handle the binding made: a constructor's argument is converted that way): every function is
    // reachable through what keeps it only.
    try fixture.ok(page.realm,
        \\globalThis.log = [];
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\globalThis.own = new EventTarget();
        \\const add = (target, name) => target.addEventListener('ping', () => log.push(name));
        \\const addObject = (target, name) => target.addEventListener('ping', { handleEvent() { log.push(name + ' object'); } });
        \\for (const [target, name] of [[el, 'el'], [own, 'own'], [window, 'window']]) { add(target, name); addObject(target, name); }
        \\el.onclick = () => log.push('click');
        \\globalThis.observer = new MutationObserver(() => log.push('observed'));
        \\observer.observe(el, { attributes: true });
        \\'ok'
    );
    if (builtin.mode == .debug) try testing.expectEqual(read + 7, try count(&page, "callback_frame_reads"));
    collect(&page);
    try fixture.expect(page.realm,
        \\for (const target of [el, own, window]) target.dispatchEvent(new Event('ping'));
        \\el.click();
        \\log.join()
    , "el,el object,own,own object,window,window object,click");
    collect(&page);
    try fixture.expect(page.realm, "log.length = 0; el.dispatchEvent(new Event('ping')); el.onclick(); log.join()", "el,el object,click");
}

test "bind621: the same callback twice is one listener, and the second call keeps nothing" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.calls = 0;
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\globalThis.f = () => { calls++; };
        \\'ok'
    );
    const before = liveHolds();
    try fixture.ok(page.realm, "el.addEventListener('ping', f); 'ok'");
    try testing.expectEqual(before + 1, liveHolds());
    const incumbents = try count(&page, "callback_own_realms");
    try fixture.ok(page.realm, "for (let i = 0; i < 5; i++) el.addEventListener('ping', f); 'ok'");
    try testing.expectEqual(before + 1, liveHolds());
    try testing.expectEqual(incumbents, try count(&page, "callback_own_realms"));
    collect(&page);
    try fixture.expect(page.realm, "el.dispatchEvent(new Event('ping')); String(calls)", "1");
    // Another capture is another listener; each is removed once.
    try fixture.expect(page.realm,
        \\el.addEventListener('ping', f, true);
        \\el.dispatchEvent(new Event('ping'));
        \\el.removeEventListener('ping', f);
        \\el.removeEventListener('ping', f);
        \\el.dispatchEvent(new Event('ping'));
        \\String(calls)
    , "4");
    try fixture.ok(page.realm, "el.removeEventListener('ping', f, true); 'ok'");
    try testing.expectEqual(before, liveHolds());
}

test "bind621: a listener that removes itself while it runs, and adds itself again, is called to its end" {
    var page = try fixture.Page.make();
    defer page.end();
    const before = liveHolds();
    try fixture.ok(page.realm,
        \\globalThis.log = [];
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\el.addEventListener('ping', function self() {
        \\    el.removeEventListener('ping', self);
        \\    TestUtils.gc();
        \\    log.push(typeof self);
        \\    if (log.length < 3) el.addEventListener('ping', self);
        \\    TestUtils.gc();
        \\    log.push('end');
        \\});
        \\'ok'
    );
    collect(&page);
    try fixture.expect(page.realm, "for (let i = 0; i < 4; i++) el.dispatchEvent(new Event('ping')); log.join()", "function,end,function,end");
    collect(&page);
    try testing.expectEqual(before, liveHolds());
}

test "bind621: an argument that is no callback is a TypeError, and null is none where the type is nullable" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.expect(page.realm,
        \\const el = document.createElement('div');
        \\const thrown = (steps) => { try { steps(); return 'none'; } catch (error) { return error.name; } };
        \\[
        \\    thrown(() => el.addEventListener('ping', 5)),
        \\    thrown(() => el.addEventListener('ping', 'text')),
        \\    thrown(() => el.addEventListener('ping', Symbol())),
        \\    thrown(() => el.addEventListener('ping')),
        \\    thrown(() => el.addEventListener('ping', null)),
        \\    thrown(() => el.addEventListener('ping', undefined)),
        \\    thrown(() => el.addEventListener('ping', {})),
        \\    thrown(() => el.removeEventListener('ping', 5)),
        \\    thrown(() => el.removeEventListener('ping', null)),
        \\    thrown(() => new MutationObserver({})),
        \\    thrown(() => { el.onclick = 5; }) + ' ' + el.onclick,
        \\    thrown(() => { el.onclick = {}; }) + ' ' + typeof el.onclick,
        \\].join()
    , "TypeError,TypeError,TypeError,TypeError,none,none,none,TypeError,none,TypeError,none null,none object");
}

test "bind621: another realm's function runs in its own realm, and an object's handleEvent sees who added it" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(frame, "globalThis.log = []; globalThis.frameListener = function () { log.push(this === undefined ? 'none' : typeof this); }; 'ok'");
    const listener = try fixture.global(frame, "frameListener");
    defer ffi.v8_Global_Dispose(listener);
    try fixture.setGlobal(page.realm, "frameListener", listener);
    const own = try count(&page, "callback_own_realms");
    try fixture.ok(page.realm,
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\el.addEventListener('ping', frameListener);
        \\el.addEventListener('ping', { handleEvent: frameListener });
        \\el.addEventListener('ping', frameListener.bind(null));
        \\'ok'
    );
    // The function's realm is recorded for the function alone; the other two ask who is running.
    if (builtin.mode == .debug) try testing.expectEqual(own + 1, try count(&page, "callback_own_realms"));
    collect(&page);
    try fixture.ok(page.realm, "el.dispatchEvent(new Event('ping')); 'ok'");
    try fixture.expect(frame, "log.join()", "object,object,object");
}

/// A record an interface might keep: what a borrowed callback may not be in.
const Keeps = struct { id: u32, callback: ?runtime.BorrowedCallbackFunction = null };
const KeepsDeep = struct { list: [2]union(enum) { none, some: struct { object: runtime.BorrowedCallbackInterface } } };
const Lends = struct { id: u32, callback: *const runtime.BorrowedCallbackFunction };

test "bind621: a record that would keep a borrowed callback is told from one that does not" {
    try testing.expect(runtime.holdsBorrowedCallback(Keeps));
    try testing.expect(runtime.holdsBorrowedCallback(KeepsDeep));
    try testing.expect(runtime.holdsBorrowedCallback(runtime.BorrowedCallbackInterface));
    try testing.expect(!runtime.holdsBorrowedCallback(Lends));
    try testing.expect(!runtime.holdsBorrowedCallback(@import("engine").CallbackFunction));
    try testing.expect(!runtime.holdsBorrowedCallback(@import("engine").TracedCallback));
}
