//! Lane evt657 round 4 (GitHub #657, #665; [ruling evt657-21] A and B,
//! [ruling evt657-22]): whether a document is fully active is found once and
//! kept until something it is read from changes (BrowserScope.activity_epoch,
//! runtime.ActivityMemo, dom.document_activity), and a script listener's
//! realm is found once.
//!
//! The danger of a kept answer is a write that does not end it, so every
//! write site has a case here (the back/forward cache's is in tests/html/
//! nav4_bfcache_frames_test.zig): the answer is found and kept, the write is
//! made through the path the engine makes it by, and the next answer must be
//! the new one. Each fails with its one write's `activityChanged` left out.
//! A Debug build also finds every kept answer again where it is used.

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

const document_activity = dom.document_activity;
const Activity = document_activity.Activity;
const DispatchCounts = dom.event_listener_list.DispatchCounts;

fn generationOf(instance: *runtime.Instance) u64 {
    return runtime.SlabAllocator.generationOf(instance);
}

fn activityOf(instance: *runtime.Instance) Activity {
    return document_activity.activity(instance, generationOf(instance));
}

/// The callbacks run so far whose realm was known to be able to run one.
fn runnableKept(page: *fixture.Page) !u64 {
    if (comptime builtin.mode == .debug) return (try page.record()).read_path_counts.callback_runnable_kept;
    return 0;
}

/// `source`'s function, of `realm`: the caller releases it.
fn functionOf(realm: runtime.Context, source: []const u8) !engine.CallbackFunction {
    var reports: usize = 0;
    const ignored = struct {
        fn report(host: ?*anyopaque, _: *const engine.ErrorInfo) void {
            const count: *usize = @ptrCast(@alignCast(host.?));
            count.* += 1;
        }
    };
    const value = try engine.evaluateClassicScript(realm, .{ .utf8 = source }, "", null, .{ .report = ignored.report, .host = &reports });
    errdefer value.release();
    try testing.expectEqual(@as(usize, 0), reports);
    return .{ .function = value, .context = null };
}

/// WebIDL "invoke a callback function", from native code: OperationFailed
/// when its realm may not run one.
fn invoke(realm: runtime.Context, callback: *const engine.CallbackFunction) !void {
    switch (try engine.invokeCallbackFunction(realm, "", callback, .undefined, &.{}, .rethrow)) {
        .normal => |value| value.release(),
        .throw => |thrown| {
            thrown.release();
            return error.Threw;
        },
    }
}

/// `callback` runs in `realm`, the second time on a kept answer.
fn runsKept(page: *fixture.Page, realm: runtime.Context, callback: *const engine.CallbackFunction) !void {
    try invoke(realm, callback);
    const before = try runnableKept(page);
    try invoke(realm, callback);
    if (comptime builtin.mode == .debug) try testing.expect(try runnableKept(page) > before);
}

fn windowOf(realm: runtime.Context) !*runtime.Instance {
    const record = realm.getRealm() orelse return error.NoWindow;
    return @ptrCast(@alignCast(record.global_object orelse return error.NoWindow));
}

/// The page's Window and Document, both found fully active and kept.
const Kept = struct {
    window: *runtime.Instance,
    document: *runtime.Instance,

    fn of(page: *fixture.Page) !Kept {
        const record = page.realm.getRealm() orelse return error.NoWindow;
        const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return error.NoWindow));
        const document: *runtime.Instance = @ptrCast(@alignCast(page.context.getActiveDocument() orelse return error.NoDocument));
        try testing.expectEqual(Activity.fully_active, activityOf(window));
        try testing.expectEqual(Activity.fully_active, activityOf(document));
        // Kept: the same answers with nothing found again.
        const found = document_activity.Counts.read(page.browser, .found);
        try testing.expectEqual(Activity.fully_active, activityOf(window));
        try testing.expectEqual(Activity.fully_active, activityOf(document));
        try testing.expectEqual(found, document_activity.Counts.read(page.browser, .found));
        try testing.expectEqual(@as(?*runtime.Instance, window), document_activity.knownActiveWindow(page.realm));
        return .{ .window = window, .document = document };
    }
};

fn expectAfter(page: *fixture.Page, kept: Kept, window: Activity, document: Activity) !void {
    try testing.expect(document_activity.knownActiveWindow(page.realm) == null);
    try testing.expectEqual(window, activityOf(kept.window));
    try testing.expectEqual(document, activityOf(kept.document));
}

test "evt657 r4: a navigable that shows another document ends the kept answer of the one it showed" {
    var page = try fixture.Page.make();
    defer page.end();
    const kept = try Kept.of(&page);
    const other = try fixture.platformObject(page.realm, "document");
    try testing.expectEqual(kept.document, other);
    try fixture.ok(page.realm, "globalThis.second = document.implementation.createHTMLDocument('second'); 'ok'");
    const second = try fixture.platformObject(page.realm, "second");
    // BrowsingContext.setActiveDocument: what a navigation's commit calls.
    page.context.setActiveDocument(second, kept.window);
    try testing.expect(document_activity.knownActiveWindow(page.realm) == null);
    try testing.expectEqual(Activity.inactive, activityOf(kept.document));
    page.context.setActiveDocument(kept.document, kept.window);
    try testing.expectEqual(Activity.fully_active, activityOf(kept.document));
}

test "evt657 r4: a navigable that takes another Window ends the kept answer of the one it had" {
    var page = try fixture.Page.make();
    defer page.end();
    const kept = try Kept.of(&page);
    const frame = try page.frameRealm();
    const frame_window: *runtime.Instance = @ptrCast(@alignCast((frame.getRealm() orelse return error.NoWindow).global_object orelse return error.NoWindow));
    page.context.setActiveWindow(frame_window);
    try expectAfter(&page, kept, .gone, .gone);
    page.context.setActiveWindow(kept.window);
    try testing.expectEqual(Activity.fully_active, activityOf(kept.window));
}

test "evt657 r4: a closed navigable's document is not fully active" {
    var page = try fixture.Page.make();
    defer page.end();
    const kept = try Kept.of(&page);
    page.context.close();
    try expectAfter(&page, kept, .gone, .gone);
}

test "evt657 r4: a Window's teardown ends its kept answer" {
    var page = try fixture.Page.make();
    defer page.end();
    const kept = try Kept.of(&page);
    const navigables = dom.browser_state.navigablesOf(page.realm) orelse return error.NoNavigables;
    navigables.forgetWindow(kept.window, kept.document);
    try expectAfter(&page, kept, .gone, .gone);
}

test "evt657 r4: a navigable discarded while a Window holds it, and one freed, end the kept answer" {
    {
        var page = try fixture.Page.make();
        defer page.end();
        const kept = try Kept.of(&page);
        // Discarded: closed, orphaned, and freed by the last Window's end.
        page.context.holdForWindow();
        try testing.expect(!page.context.discard());
        try expectAfter(&page, kept, .gone, .gone);
        // The page's own end lets go of a context of its own.
        const navigables = dom.browser_state.navigablesOf(page.realm) orelse return error.NoNavigables;
        try testing.expect(page.context.releaseFromWindow());
        page.context = try dom.browser_state.BrowsingContext.initTopLevel(testing.allocator, navigables);
    }
    {
        var page = try fixture.Page.make();
        defer page.end();
        const kept = try Kept.of(&page);
        const navigables = dom.browser_state.navigablesOf(page.realm) orelse return error.NoNavigables;
        page.context.releaseByOwner();
        try expectAfter(&page, kept, .gone, .gone);
        page.context = try dom.browser_state.BrowsingContext.initTopLevel(testing.allocator, navigables);
    }
}

test "evt657 r4: a destroyed document, and one its window let go, are not fully active" {
    {
        var page = try fixture.Page.make();
        defer page.end();
        const kept = try Kept.of(&page);
        dom.document_lifecycle.destroy(kept.document);
        try expectAfter(&page, kept, .gone, .gone);
    }
    {
        var page = try fixture.Page.make();
        defer page.end();
        const kept = try Kept.of(&page);
        dom.document_browsing_context.clearWindow(kept.document);
        try testing.expect(document_activity.knownActiveWindow(page.realm) == null);
        try testing.expectEqual(Activity.gone, activityOf(kept.document));
        dom.document_browsing_context.setWindow(kept.document, kept.window);
        try testing.expectEqual(Activity.fully_active, activityOf(kept.document));
    }
    {
        // Given to a window no navigable shows.
        var page = try fixture.Page.make();
        defer page.end();
        const kept = try Kept.of(&page);
        const frame = try page.frameRealm();
        dom.document_browsing_context.setWindow(kept.document, try windowOf(frame));
        try testing.expectEqual(Activity.gone, activityOf(kept.document));
        dom.document_browsing_context.setWindow(kept.document, kept.window);
        try testing.expectEqual(Activity.fully_active, activityOf(kept.document));
    }
}

test "evt657 r4: a page's realm that another replaces after its document ended runs no callback more" {
    var page = try fixture.Page.make();
    defer page.end();
    const callback = try functionOf(page.realm, "(() => () => {})()");
    defer callback.function.release();
    // A page's own realm is stopped by its end or its detaching, not by its
    // document's state: it still runs one, and that answer is kept.
    page.context.close();
    try runsKept(&page, page.realm, &callback);
    // The realm a navigation makes: this one is its child from now on, and a
    // child's callbacks end with its document.
    const next = try page.replace();
    try testing.expectError(error.OperationFailed, invoke(next, &callback));
}

test "evt657 r4: a frame's realm that is detached runs no callback more, and one the collector takes has no active document" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.childRealm();
    const navigables = dom.browser_state.navigablesOf(page.realm) orelse return error.NoNavigables;
    const context = try dom.browser_state.BrowsingContext.initTopLevel(testing.allocator, navigables);
    defer context.releaseByOwner();
    const window = try windowOf(frame);
    context.setActiveWindow(window);
    {
        const callback = try functionOf(frame, "(() => () => {})()");
        defer callback.function.release();
        try runsKept(&page, frame, &callback);
        engine.destroyWindowRealm(frame, .navigable_destroyed);
        try testing.expect(frame.hasEngine());
        try testing.expectError(error.OperationFailed, invoke(page.realm, &callback));
    }
    // Detached, and its navigable - which this test leaves as it is - still
    // shows its Window: fully active, and kept.
    try testing.expectEqual(Activity.fully_active, activityOf(window));
    try testing.expectEqual(@as(?*runtime.Instance, window), document_activity.knownActiveWindow(frame));
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    var rounds: usize = 0;
    while (frame.hasEngine() and rounds < 8) : (rounds += 1) ffi.v8_Isolate_RequestGarbageCollection(isolate);
    try testing.expect(!frame.hasEngine());
    try testing.expect(document_activity.knownActiveWindow(frame) == null);
    try testing.expectEqual(Activity.gone, activityOf(window));
}

test "evt657 r4: a page's dispatches find its activity and its listeners' realms once, whatever their number" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm,
        \\globalThis.el = document.body.appendChild(document.createElement('div'));
        \\globalThis.n = 0;
        \\for (let k = 0; k < 4; k++) el.addEventListener('ping', () => { n++; });
        \\el.dispatchEvent(new Event('ping'));
        \\'ok'
    );
    const found = document_activity.Counts.read(page.browser, .found);
    const looked_up = DispatchCounts.read(page.browser, .listener_realm_lookups);
    // Each was known for a page function as it was added: no call asks.
    try testing.expectEqual(@as(u64, 0), looked_up);
    const runnable = try runnableKept(&page);
    try fixture.expect(page.realm, "for (let i = 0; i < 10; i++) el.dispatchEvent(new Event('ping')); String(n)", "44");
    if (builtin.mode == .debug) try testing.expectEqual(runnable + 40, try runnableKept(&page));
    try testing.expectEqual(found, document_activity.Counts.read(page.browser, .found));
    try testing.expectEqual(looked_up, DispatchCounts.read(page.browser, .listener_realm_lookups));
    // A callback that is no script function of its context's realm is asked
    // about at every call: a bound function, a callable proxy, a built-in
    // function. Not an object with a handleEvent, whose realm is as fixed as a
    // function's (round 12, evt657_r12_object_listener_test.zig).
    try fixture.ok(page.realm,
        \\globalThis.other = document.createElement('p');
        \\const f = function () { n++; };
        \\other.addEventListener('ping', { handleEvent() { n++; } });
        \\other.addEventListener('ping', f.bind(null));
        \\other.addEventListener('ping', new Proxy(f, {}));
        \\other.addEventListener('ping', Math.max);
        \\other.dispatchEvent(new Event('ping'));
        \\'ok'
    );
    const before = DispatchCounts.read(page.browser, .listener_realm_lookups);
    try fixture.expect(page.realm, "n = 0; for (let i = 0; i < 10; i++) other.dispatchEvent(new Event('ping')); String(n)", "30");
    if (builtin.mode == .debug) try testing.expectEqual(before + 30, DispatchCounts.read(page.browser, .listener_realm_lookups));
}

test "evt657 r4: a listener replaced, removed or added while others run keeps the walk and the realms right" {
    var page = try fixture.Page.make();
    defer page.end();
    // A frame's function on the page's target: its realm is not the page's
    // context it was added from, so it is never taken for a page function.
    const frame = try page.frameRealm();
    const frame_function = blk: {
        try fixture.ok(frame, "globalThis.f = function (e) { globalThis.mine = (globalThis.mine || 0) + 1; return e.currentTarget; }; 'ok'");
        break :blk try fixture.global(frame, "f");
    };
    defer ffi.v8_Global_Dispose(frame_function);
    try fixture.setGlobal(page.realm, "frameF", frame_function);
    try fixture.expect(page.realm,
        \\const el = document.body.appendChild(document.createElement('div'));
        \\const log = [];
        \\const b = () => log.push('b');
        \\const late = () => log.push('late');
        \\const once = () => log.push('once');
        \\el.addEventListener('ping', () => { log.push('a'); });
        \\el.addEventListener('ping', once, { once: true });
        \\el.addEventListener('ping', () => { log.push('r'); el.removeEventListener('ping', b); el.addEventListener('ping', late); });
        \\el.addEventListener('ping', b);
        \\el.addEventListener('ping', frameF);
        \\el.addEventListener('ping', () => log.push('z'));
        \\for (let i = 0; i < 3; i++) { el.dispatchEvent(new Event('ping')); log.push('|'); }
        \\log.join(' ')
    , "a once r z | a r z late | a r z late |");
    try fixture.expect(frame, "String(mine)", "3");
}

test "evt657 r4: a script function is one whose code is script, and nothing else is" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(page.realm,
        \\globalThis.script = [function () {}, () => {}, async () => {}, function* () {}, class {}, new Function('return 1'), { m() {} }.m, eval('(function () {})')];
        \\globalThis.others = [(function () {}).bind(null), new Proxy(function () {}, {}), eval, Math.max, Function, dispatchEvent, addEventListener, Event, Node.prototype.appendChild, {}, { handleEvent() {} }];
        \\for (let i = 0; i < script.length; i++) globalThis['s' + i] = script[i];
        \\for (let i = 0; i < others.length; i++) globalThis['o' + i] = others[i];
        \\'ok'
    );
    var name: [8]u8 = undefined;
    for (0..8) |i| {
        const value = try fixture.global(page.realm, try std.fmt.bufPrint(&name, "s{d}", .{i}));
        defer ffi.v8_Global_Dispose(value);
        try testing.expect(engine.isScriptFunction(runtime.JSValue.fromHandle(@ptrCast(value))));
    }
    for (0..11) |i| {
        const value = try fixture.global(page.realm, try std.fmt.bufPrint(&name, "o{d}", .{i}));
        defer ffi.v8_Global_Dispose(value);
        try testing.expect(!engine.isScriptFunction(runtime.JSValue.fromHandle(@ptrCast(value))));
    }
    // Another window's operation: a platform object's, of another realm.
    const operation = try fixture.global(frame, "postMessage");
    defer ffi.v8_Global_Dispose(operation);
    try testing.expect(!engine.isScriptFunction(runtime.JSValue.fromHandle(@ptrCast(operation))));
    try testing.expect(!engine.isScriptFunction(.{ .number = 1 }));
}

// Round 3's "still runs once that realm is destroyed with no document, as
// before", with both realms' answers kept when it is destroyed: the fixture's
// frame has no navigable and no Document to be inactive. A real frame's is
// refused: tests/html/evt657_r4_activity_test.zig.
test "evt657 r4: a frame realm's listener that ran just before that realm was destroyed with no document runs as an unasked one does" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(frame, "globalThis.f = (e) => { e.currentTarget.ran = (e.currentTarget.ran || 0) + 1; }; 'ok'");
    const listener = try fixture.global(frame, "f");
    defer ffi.v8_Global_Dispose(listener);
    try fixture.setGlobal(page.realm, "frameF", listener);
    try fixture.expect(page.realm,
        \\globalThis.el = document.createElement('div');
        \\globalThis.after = 0;
        \\el.addEventListener('ping', frameF);
        \\el.addEventListener('ping', () => { after++; });
        \\el.dispatchEvent(new Event('ping'));
        \\el.dispatchEvent(new Event('ping'));
        \\el.ran + ' ' + after
    , "2 2");
    engine.destroyWindowRealm(frame, .global_detached);
    page.frame = null;
    try fixture.expect(page.realm, "el.dispatchEvent(new Event('ping')); el.ran + ' ' + after", "3 3");
}
