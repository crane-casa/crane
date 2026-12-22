//! Lane bind621 (GitHub #621): a Window member called on the current realm's own
//! global - `setTimeout(f)`, `innerWidth`, `addEventListener(...)`,
//! `frame.setTimeout(f)` - finds its realm in the context's embedder data
//! (engines/v8 context_manager.currentGlobal), where each made three Globals and
//! took the agents' lock twice to look the context up.
//!
//! That is step 1 of the Window-receiver rule (realm_global.receiverRealm) and no
//! new rule: the first tests count that it engaged (the adapter's Debug counter
//! `current_global_calls`) and that it did not for another realm's window or an
//! object that is no window; the rest pin whose timers, whose listeners and whose
//! TypeError each receiver gets, for a realm that ended and one a navigation left.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const browser_mod = @import("browser");

const Browser = browser_mod.Browser;
const isolated_worlds = browser_mod.isolated_worlds;

const page_url = "http://bind621.test/window.html";
const page = "<!doctype html><html><head><title>window receivers</title></head><body><p>one</p></body></html>";

const Fixture = struct {
    browser: *Browser,
    page: u64,

    fn start() !Fixture {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(page, .{ .base_url = page_url });
        var fixture: Fixture = .{ .browser = browser, .page = browser.hostTraversableId() orelse return error.NoPage };
        try fixture.expectOk(
            \\globalThis.bad = [];
            \\globalThis.is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + String(got) + ', not ' + String(want)); };
            \\globalThis.throwsIn = (what, type, f) => { try { f(); bad.push(what + ': no throw'); } catch (e) { if (!(e instanceof type)) bad.push(what + ': threw ' + e); } };
            \\globalThis.done = () => { const all = bad.join('; '); bad = []; return all || 'ok'; };
            \\globalThis.nop = () => {};
            \\'ok'
        );
        return fixture;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
    }

    fn realm(self: *Fixture) !runtime.Context {
        return self.browser.traversableRealm(self.page) orelse error.NoRealm;
    }

    fn expectOkIn(target: runtime.Context, source: []const u8) !void {
        const answer = try engine.evaluateClassicScriptToString(target, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
        defer testing.allocator.free(answer);
        testing.expectEqualStrings("ok", answer) catch |err| {
            std.debug.print("script: {s}\n", .{source});
            return err;
        };
    }

    fn expectOk(self: *Fixture, source: []const u8) !void {
        return expectOkIn(try self.realm(), source);
    }

    /// Turn the event loop until `condition` holds in the page.
    fn runUntil(self: *Fixture, condition: []const u8) !void {
        for (0..500) |_| {
            const answer = try engine.evaluateClassicScriptToString(try self.realm(), .{ .utf8 = condition }, "", null, testing.allocator, .{ .report = sayWhatWasThrown });
            defer testing.allocator.free(answer);
            if (std.mem.eql(u8, answer, "true")) return;
            try self.browser.runEventLoop(20);
        }
        std.debug.print("never held: {s}\n", .{condition});
        return error.TimedOut;
    }

    /// The adapter's diagnostics counter `name`, read in the page's realm.
    fn counter(self: *Fixture, comptime name: []const u8) !i64 {
        return counterIn(try self.realm(), name);
    }

    /// The same, read in `target`: the count is the agent's.
    fn counterIn(target: runtime.Context, comptime name: []const u8) !i64 {
        const Read = struct {
            value: i64 = -1,
            fn steps(data: ?*anyopaque) void {
                const read: *@This() = @ptrCast(@alignCast(data.?));
                const counters = engine.diagnosticCounters(testing.allocator) catch return;
                defer testing.allocator.free(counters);
                for (counters) |c| if (std.mem.eql(u8, c.name, name)) {
                    read.value = c.value;
                };
            }
        };
        var read: Read = .{};
        try engine.runInRealm(target, Read.steps, &read);
        if (read.value < 0) return error.NoSuchCounter;
        return read.value;
    }

    /// Run `source` and expect `calls` receivers found in their own context by it.
    fn expectCalls(self: *Fixture, calls: i64, source: []const u8) !void {
        const before = try self.counter("current_global_calls");
        try self.expectOk(source);
        const after = try self.counter("current_global_calls");
        testing.expectEqual(calls, after - before) catch |err| {
            std.debug.print("script: {s}\n", .{source});
            return err;
        };
    }
};

/// A script here is to throw nothing: what one threw is part of the failure's output.
fn sayWhatWasThrown(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}

/// The counters count in Debug alone.
const counts = builtin.mode == .debug;

test "a Window member called on its own realm's global finds the realm in the context, once a call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The timers are natively bound (page_realm.zig); the others are generated.
    try fixture.expectCalls(2, "clearTimeout(setTimeout(nop, 1000)); 'ok'");
    try fixture.expectCalls(2, "window.clearTimeout(window.setTimeout(nop, 1000)); 'ok'");
    try fixture.expectCalls(1, "typeof innerWidth === 'number' ? 'ok' : 'no'");
    try fixture.expectCalls(2, "name = 'x'; name === 'x' ? 'ok' : 'no'");
    try fixture.expectCalls(2, "addEventListener('bind621', nop); removeEventListener('bind621', nop); 'ok'");
    // A method taken from the global and called with no receiver: undefined
    // becomes the function's own global.
    try fixture.expectCalls(1, "{ const clear = clearTimeout; clear(1); 'ok' }");
}

test "another realm's window, and an object that is no window, are not found in the context" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.f = document.body.appendChild(document.createElement('iframe'));
        \\globalThis.w = f.contentWindow;
        \\globalThis.theirSet = w.setTimeout;
        \\globalThis.theirAdd = w.addEventListener;
        \\globalThis.ourSet = setTimeout;
        \\globalThis.ourAdd = addEventListener;
        \\'ok'
    );
    // `w.setTimeout` runs in w's realm, on w: its own global.
    try fixture.expectCalls(2, "w.clearTimeout(w.setTimeout(nop, 1000)); 'ok'");
    try fixture.expectCalls(0, "theirSet.call(window, nop, 1000); ourSet.call(w, nop, 1000); theirAdd.call(window, 'x', nop); ourAdd.call(w, 'x', nop); 'ok'");
    try fixture.expectCalls(0,
        \\throwsIn('a plain object', TypeError, () => ourSet.call({}, nop));
        \\throwsIn('the prototype', TypeError, () => ourSet.call(Window.prototype, nop));
        \\throwsIn('an object that inherits a window', TypeError, () => Object.create(window).setTimeout(nop));
        \\throwsIn('a node', TypeError, () => ourSet.call(document, nop));
        \\done()
    );
    // A node's own addEventListener asks for no window at all.
    try fixture.expectCalls(0, "document.addEventListener('x', nop); document.body.addEventListener('x', nop); 'ok'");
}

test "each receiver's timers and listeners are its own window's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const f = document.body.appendChild(document.createElement('iframe'));
        \\const w = f.contentWindow;
        \\// A listener is found on the window it was added to, whichever realm's method added it.
        \\let ours = 0, theirs = 0;
        \\w.addEventListener.call(window, 'one', () => ours++);
        \\addEventListener.call(w, 'one', () => theirs++);
        \\addEventListener('two', () => ours++);
        \\w.addEventListener('two', () => theirs++);
        \\for (const type of ['one', 'two']) { dispatchEvent(new Event(type)); }
        \\is('our listeners', ours, 2);
        \\is('their listeners before their events', theirs, 0);
        \\for (const type of ['one', 'two']) { w.dispatchEvent(new w.Event(type)); }
        \\is('their listeners', theirs, 2);
        \\is('our listeners after their events', ours, 2);
        \\// Attributes: a getter and a setter on each window.
        \\const inner = Object.getOwnPropertyDescriptor(window, 'name') || Object.getOwnPropertyDescriptor(Window.prototype, 'name');
        \\w.name = 'theirs'; name = 'ours';
        \\is('their name by our getter', inner.get.call(w), 'theirs');
        \\is('our name by our getter', inner.get.call(window), 'ours');
        \\is('our name by our getter with no receiver', inner.get.call(undefined), 'ours');
        \\inner.set.call(w, 'set'); is('their name after our setter', w.name, 'set'); is('our name after it', name, 'ours');
        \\throwsIn('our getter on an object', TypeError, () => inner.get.call({}));
        \\throwsIn('our setter on an object', TypeError, () => inner.set.call({}, 'x'));
        \\throwsIn('their operation on an object', w.TypeError, () => w.setTimeout.call({}, nop));
        \\f.remove();
        \\done()
    );
}

test "a timer's arguments convert as WebIDL's long, a Smi or not" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // HTML 8.7 "The setTimeout(handler, timeout, ...arguments) method steps": `optional long timeout = 0`, and
    // clearTimeout's `optional long id = 0`. A conversion that throws throws; one that runs script runs it once.
    try fixture.expectOk(
        \\const a = setTimeout(nop, 1000);
        \\is('an id', Number.isInteger(a) && a > 0, true);
        \\for (const t of [0, -1, 1.5, '7', null, undefined, NaN, Infinity, 2 ** 31, 2 ** 30, -(2 ** 30) - 1, true, new Date(5)]) {
        \\  const id = setTimeout(nop, t);
        \\  is('an id for ' + String(t), Number.isInteger(id) && id > a, true);
        \\  clearTimeout(id);
        \\}
        \\let ran = 0;
        \\clearTimeout(setTimeout(nop, { valueOf() { ran++; return 5; } }));
        \\clearTimeout({ valueOf() { ran++; return a; } });
        \\is('valueOf runs', ran, 2);
        \\for (const f of [setTimeout, setInterval]) {
        \\  throwsIn('a throwing timeout', RangeError, () => f(nop, { valueOf() { throw new RangeError(); } }));
        \\  throwsIn('a symbol', TypeError, () => f(nop, Symbol()));
        \\  throwsIn('a BigInt', TypeError, () => f(nop, 1n));
        \\}
        \\throwsIn('a throwing id', RangeError, () => clearTimeout({ valueOf() { throw new RangeError(); } }));
        \\throwsIn('a BigInt id', TypeError, () => clearTimeout(1n));
        \\is('no id', clearTimeout(), undefined);
        \\is('undefined', clearTimeout(undefined), undefined);
        \\is('a string id', clearTimeout('5'), undefined);
        \\throwsIn('no handler', TypeError, () => setTimeout());
        \\done()
    );
}

test "a removed frame's realm lives while script holds it: its functions are callable and find its own window" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const f = document.body.appendChild(document.createElement('iframe'));
        \\globalThis.gone = f.contentWindow;
        \\globalThis.goneSet = gone.setTimeout;
        \\globalThis.goneClear = gone.clearTimeout;
        \\globalThis.goneAdd = gone.addEventListener;
        \\globalThis.goneNop = gone.Function('');
        \\globalThis.goneCall = gone.Function('f', 'a', 'b', 'return f(a, b)');
        \\f.remove();
        \\'ok'
    );
    try fixture.browser.runEventLoop(20);
    const before = if (counts) try fixture.counter("current_global_calls") else 0;
    try fixture.expectOk(
        \\let threw = '';
        \\for (const [what, call] of [
        \\  ['set', () => goneCall(goneSet, goneNop, 0)],
        \\  ['clear', () => goneCall(goneClear, 1)],
        \\  ['clear, no receiver', () => goneClear(1)],
        \\]) { try { call(); } catch (e) { threw += what + ' threw ' + e + '; '; } }
        \\is('threw', threw, '');
        \\// Our own functions and theirs still answer for our window.
        \\const id = goneSet.call(window, nop, 1000);
        \\is('an id in our window', Number.isInteger(id) && id > 0, true);
        \\clearTimeout(id);
        \\done()
    );
    // Three in the frame's realm, and `clearTimeout(id)` in ours; `goneSet.call(window)` names another realm's window.
    if (counts) try testing.expectEqual(before + 4, try fixture.counter("current_global_calls"));
}

test "a realm that ended: its functions make no timer, and are not answered from its record" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // A popup keeps its opener's functions; the opener's page is then navigated away. No realm is that page's
    // parent, so its realm ends with the navigation and its Window is freed, while the popup's script can still call.
    //
    // V8 refuses each call before the binding sees it: a function called with no receiver gets its realm's global proxy, which
    // the navigation detached, and the access check of a detached one is a TypeError, "no access" (Isolate::ReportFailedAccessCheck,
    // V8 15.7). GitHub #749 is that check where no browser makes it, so what is asked here holds with the check and without it.
    try fixture.expectOk(
        \\const popup = open('about:blank');
        \\popup.goneSet = setTimeout;
        \\popup.goneClear = clearTimeout;
        \\popup.goneAdd = addEventListener;
        \\popup.goneNop = Function('');
        \\popup.goneCall = Function('f', 'a', 'b', 'return f(a, b)');
        \\'ok'
    );
    try fixture.browser.runEventLoop(20);
    var ids: [4]u64 = undefined;
    const open_pages = fixture.browser.traversableIds(&ids);
    try testing.expectEqual(@as(usize, 2), open_pages);
    const popup = if (ids[0] == fixture.page) ids[1] else ids[0];
    const next_url = "http://window-receivers.test/next.html";
    try fixture.browser.navigateWithOptions(next_url, .window, .{ .skip_load = true });
    const next = fixture.browser.current_context orelse return error.NoPage;
    try next.loadHTML(page, .{ .base_url = next_url });
    for (0..5) |_| try fixture.browser.runEventLoop(20);
    // The host's navigation gave the browser another page id: the popup is the page of the two that has a realm still.
    const popup_realm = fixture.browser.traversableRealm(popup) orelse return error.NoRealm;
    const before = if (counts) try Fixture.counterIn(popup_realm, "current_global_calls") else 0;
    try Fixture.expectOkIn(popup_realm,
        \\let wrong = '';
        \\for (const [what, call] of [
        \\  ['set', () => goneCall(goneSet, goneNop, 0)],
        \\  ['clear', () => goneCall(goneClear, 1)],
        \\  ['clear, no receiver', () => goneClear(1)],
        \\]) {
        \\  let got;
        \\  try { got = call(); } catch (e) { if (e.message !== 'no access') wrong += what + ' threw ' + e + '; '; }
        \\  if (got) wrong += what + ' gave ' + got + '; ';
        \\}
        \\const id = setTimeout(() => {}, 1000);
        \\if (!(Number.isInteger(id) && id > 0)) wrong += 'no id in the popup: ' + id;
        \\clearTimeout(id);
        \\wrong || 'ok'
    );
    // Not one of them was answered from the ended realm's record; the popup's own two calls were, from its own. They are
    // its own functions': goneSet.call(window) is stopped before the binding, by the engine's access check, with a
    // SecurityError no browser throws (GitHub #749).
    if (counts) try testing.expectEqual(before + 2, try Fixture.counterIn(popup_realm, "current_global_calls"));
}

test "a realm a navigation left: its contextual calls are its own, its WindowProxy the new window's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.f = document.createElement('iframe');
        \\f.srcdoc = '<p>old</p>';
        \\document.body.append(f);
        \\'ok'
    );
    try fixture.runUntil("f.contentDocument.body?.textContent === 'old'");
    try fixture.expectOk(
        \\is('the old document', f.contentDocument.body.textContent, 'old');
        \\globalThis.oldWindow = f.contentWindow;
        \\globalThis.oldFunction = f.contentWindow.Function;
        \\globalThis.oldAdd = f.contentWindow.addEventListener;
        \\globalThis.oldName = oldFunction('return document.body.textContent');
        \\globalThis.oldListen = oldFunction('type', 'f', 'addEventListener(type, f)');
        \\f.srcdoc = '<p>new</p>';
        \\done()
    );
    try fixture.runUntil("f.contentDocument.body?.textContent === 'new'");
    try fixture.expectOk(
        \\is('the new document', f.contentDocument.body.textContent, 'new');
        \\is('one WindowProxy', f.contentWindow, oldWindow);
        \\is('the old realm\'s document', oldName(), 'old');
        \\// A contextual call in the old realm listens on the old window: the new one's event does not reach it.
        \\let heard = 0;
        \\oldListen('bind621', () => heard++);
        \\f.contentWindow.dispatchEvent(new f.contentWindow.Event('bind621'));
        \\is('the old window\'s listener', heard, 0);
        \\f.contentWindow.addEventListener('bind621', () => heard++);
        \\f.contentWindow.dispatchEvent(new f.contentWindow.Event('bind621'));
        \\is('the new window\'s listener', heard, 1);
        \\addEventListener.call(f.contentWindow, 'bind621', () => heard++);
        \\f.contentWindow.dispatchEvent(new f.contentWindow.Event('bind621'));
        \\is('and one our method added', heard, 3);
        \\done()
    );
}

test "an isolated world's own global: its timers, and its members' answers" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_window_world__", false);
    try Fixture.expectOkIn(world,
        \\{
        \\const bad = [];
        \\const id = setTimeout(() => {}, 1000);
        \\if (!Number.isInteger(id) || id <= 0) bad.push('id ' + id);
        \\clearTimeout(id);
        \\window.clearTimeout(window.setTimeout(() => {}, 1000));
        \\if (typeof innerWidth !== 'number') bad.push('innerWidth');
        \\let heard = 0;
        \\addEventListener('bind621', () => heard++);
        \\dispatchEvent(new Event('bind621'));
        \\if (heard !== 1) bad.push('heard ' + heard);
        \\for (const f of [() => setTimeout.call({}, () => {}), () => addEventListener.call({}, 'x', () => {})]) {
        \\  try { f(); bad.push('no throw'); } catch (e) { if (!(e instanceof TypeError)) bad.push('threw ' + e); }
        \\}
        \\bad.length ? bad.join('; ') : 'ok';
        \\}
    );
    // Its listener is on the page's own window: one Window, whatever world listens.
    try fixture.expectOk("clearTimeout(setTimeout(nop, 1000)); 'ok'");
}
