//! [CEReactions] with nothing queued is a count; with something queued it is HTML 4.13.6 (lane bind621, GitHub #621).
//!
//! A [CEReactions] member counts its scope in its realm's reactions stack (runtime ce_reactions.zig) and the stack runs
//! only when an element has a reaction record. What must hold is what held: whenever the first reaction appears - in
//! script that ran inside the member itself, with no custom element defined when the member was called - it is in that
//! member's queue and runs before the member returns; a pending exception is set aside for it and thrown after; and the
//! count is 0 once script is done, whatever threw.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const html = @import("html");
const Browser = @import("browser").Browser;

const page_url = "http://bind621.test/reactions.html";
const page = "<!doctype html><html><head><title>reactions</title></head><body><div id=host></div></body></html>";

fn ignoreReport(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn openPage() !*Browser {
    return openPageAt(page_url);
}

fn openPageAt(url: []const u8) !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(page, .{ .base_url = url });
    return browser;
}

fn expectAnswer(realm: runtime.Context, expected: []const u8, source: []const u8) !void {
    const answer = try engine.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignoreReport });
    defer testing.allocator.free(answer);
    testing.expectEqualStrings(expected, answer) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

/// Script is done: no scope is open and no record waits.
fn expectQuiet(realm: runtime.Context) !void {
    const scopes = realm.reaction_scopes orelse return error.NoScopes;
    try testing.expectEqual(@as(usize, 0), scopes.depth);
    try testing.expect(!scopes.has_records);
}

test "a Window realm counts its scopes in its own window agent's stack" {
    const browser = try openPage();
    defer browser.deinit();
    const realm = browser.getRealm() orelse return error.NoRealm;
    const state = html.custom_elements.stateForRealm(realm) orelse return error.NoState;
    try testing.expectEqual(&state.queues.scopes, realm.reaction_scopes orelse return error.NoScopes);
    try expectQuiet(realm);
    // Members that return, that throw a DOMException, that throw script's own exception while an argument converts, and
    // that run inside each other: the count is back at 0.
    try expectAnswer(realm, "HierarchyRequestError,RangeError,TypeError",
        \\const host = document.getElementById('host');
        \\const threw = [];
        \\const tries = (f) => { try { f(); threw.push('none'); } catch (e) { threw.push(e.name); } };
        \\host.id = 'other'; host.title = 't'; host.appendChild(document.createElement('p')).remove();
        \\tries(() => host.appendChild(document));
        \\tries(() => host.setAttribute('a', { toString() { host.title = 'inside'; throw new RangeError('mine'); } }));
        \\tries(() => host.appendChild(null));
        \\host.id = 'host';
        \\threw.join()
    );
    try expectQuiet(realm);
}

test "a realm in no window agent of its own, an opaque origin's, counts its scopes in the engine agent's stack" {
    // html.agent_clusters.windowAgentKey: such a realm's key is 0 - it may share its origin with its creator - and its
    // custom element state is the engine agent's own (html AgentHost.custom_elements), which outlives it.
    const browser = try openPageAt("file:///bind621/reactions.html");
    defer browser.deinit();
    const realm = browser.getRealm() orelse return error.NoRealm;
    try testing.expectEqual(@as(u64, 0), realm.agent_cluster);
    const state = html.custom_elements.stateForRealm(realm) orelse return error.NoState;
    try testing.expectEqual(&state.queues.scopes, realm.reaction_scopes orelse return error.NoScopes);
    try expectQuiet(realm);
    // The first definition is made inside the member: its reaction runs before the member returns, here as in a Window
    // of a window agent.
    try expectAnswer(realm, "connected,after",
        \\const said = [];
        \\const host = document.getElementById('host');
        \\const late = document.createElement('x-opaque');
        \\const script = document.createElement('script');
        \\script.textContent = "customElements.define('x-opaque', class extends HTMLElement { connectedCallback() { said.push('connected'); } });";
        \\globalThis.said = said;
        \\host.appendChild(late);
        \\host.appendChild(script);
        \\said.push('after');
        \\said.join()
    );
    try expectQuiet(realm);
}

test "script inside a member defines the first custom element: what it queues is this member's, and runs before it returns" {
    const browser = try openPage();
    defer browser.deinit();
    const realm = browser.getRealm() orelse return error.NoRealm;
    // HTML 4.13.6 "enqueue an element on the appropriate element queue": the current element queue. The script runs in
    // appendChild's own insertion, when no definition exists yet. It defines x-late and clicks a reset button, whose
    // activation behaviour resets its form outside any [CEReactions] member, so formResetCallback goes to appendChild's
    // queue: after the script, before appendChild returns, not at a microtask checkpoint.
    try expectAnswer(realm, "script,constructed,connected,script end,reset,returned",
        \\globalThis.log = [];
        \\const fragment = document.createDocumentFragment();
        \\const script = document.createElement('script');
        \\script.textContent = `
        \\  log.push('script');
        \\  customElements.define('x-late', class extends HTMLElement {
        \\    static formAssociated = true;
        \\    constructor() { super(); log.push('constructed'); }
        \\    connectedCallback() { log.push('connected'); }
        \\    formResetCallback() { log.push('reset'); }
        \\  });
        \\  document.getElementById('b').click();
        \\  log.push('script end');`;
        \\const form = document.createElement('form');
        \\form.append(document.createElement('x-late'), Object.assign(document.createElement('button'), { type: 'reset', id: 'b' }));
        \\fragment.append(script, form);
        \\document.body.appendChild(fragment);
        \\log.push('returned');
        \\log.join()
    );
    try expectQuiet(realm);
}

test "a member's steps queue a reaction and then throw: the reaction runs first, and the exception is the one thrown" {
    const browser = try openPage();
    defer browser.deinit();
    const realm = browser.getRealm() orelse return error.NoRealm;
    // The member is innerHTML's setter; what throws in it is a default Trusted Types policy, made by a script that also
    // defines the first custom element, and called while the setter converts its string. Its click() resets a form.
    try expectAnswer(realm, "policy,policy end,reset,caught mine,after",
        \\globalThis.log = [];
        \\const meta = document.createElement('meta');
        \\meta.httpEquiv = 'Content-Security-Policy';
        \\meta.content = "require-trusted-types-for 'script'";
        \\document.head.append(meta);
        \\class Late extends HTMLElement {
        \\  static formAssociated = true;
        \\  formResetCallback() { log.push('reset'); try { document.body.appendChild(null); } catch {} }
        \\}
        \\customElements.define('x-late', Late);
        \\const form = document.createElement('form');
        \\const button = Object.assign(document.createElement('button'), { type: 'reset' });
        \\form.append(document.createElement('x-late'), button);
        \\document.body.append(form);
        \\const mine = new Error('mine');
        \\trustedTypes.createPolicy('default', { createHTML() { log.push('policy'); button.click(); log.push('policy end'); throw mine; } });
        \\try { document.getElementById('host').innerHTML = '<b></b>'; log.push('no throw'); }
        \\catch (e) { log.push('caught ' + (e === mine ? 'mine' : e)); }
        \\log.push('after');
        \\log.join()
    );
    try expectQuiet(realm);
}

test "a frame's members count in the frame's window agent, and a realm whose Window ended names no stack" {
    const browser = try openPage();
    defer browser.deinit();
    const realm = browser.getRealm() orelse return error.NoRealm;
    try expectAnswer(realm, "connected,returned",
        \\globalThis.log = [];
        \\const frame = document.body.appendChild(document.createElement('iframe'));
        \\const view = frame.contentWindow, inner = view.document;
        \\view.customElements.define('x-in', class extends view.HTMLElement { connectedCallback() { log.push('connected'); } });
        \\inner.body.appendChild(inner.createElement('x-in'));
        \\log.push('returned');
        \\globalThis.kept = inner.body;
        \\frame.remove();
        \\log.join()
    );
    for (0..4) |_| try browser.runEventLoop(20);
    // The kept nodes' realm may have no Window by now; its members still count their scopes.
    try expectAnswer(realm, "ok",
        \\kept.id = 'after'; kept.appendChild(kept.ownerDocument.createElement('p'));
        \\kept.id === 'after' && kept.lastChild.localName === 'p' ? 'ok' : 'lost'
    );
    try expectQuiet(realm);
}
