//! Lane lean1 (GitHub #621): a simple member of a node interface - an
//! attribute whose result is a number, a boolean, an enumeration value, a
//! string or a node, an operation with no [CEReactions], no overloads and no
//! variadic argument - runs on the binding's lean path when its receiver is a
//! main-world node wrapper that implements the interface. Anything else - a
//! receiver that is no such wrapper, a failed brand check, an isolated world's
//! wrapper, a member whose steps need more (security check, [CEReactions],
//! [LegacyLenientThis], [Global], a promise) - takes the generic path,
//! unchanged.
//!
//! The lean path only skips work, so the first tests count that it engaged
//! and where it must not (docs/lessons/testing-a-fast-reject-that-only-skips-
//! work-needs-a-test-that-it-engaged.md): the adapter's Debug read-path
//! counter `lean_member_calls`, one per call the lean path answered. The rest
//! pin, in every build, the guarantees the lean path must keep: the brand
//! check's TypeError, the realm an error is made in, the DOM-algorithm
//! bracket around every binding call (refcount design 9), and an isolated
//! world's answers.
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

const page_url = "http://lean1.test/page.html";
const page =
    \\<!doctype html><title>lean members</title><body>
    \\<div id=a class=x><span>one</span></div><form><input name=f></form>
;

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
        // Every case reads `el` and `doc` from the global: reading them is
        // no binding call (a global property; `document` is a cached
        // accessor, GitHub #556).
        try fixture.expectOk(
            \\globalThis.el = document.getElementById('a');
            \\globalThis.doc = document;
            \\globalThis.nodeTypeGetter = Object.getOwnPropertyDescriptor(Node.prototype, 'nodeType').get;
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
        const answer = try engine.evaluateClassicScriptToString(target, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignoreReport });
        defer testing.allocator.free(answer);
        testing.expectEqualStrings("ok", answer) catch |err| {
            std.debug.print("script: {s}\n", .{source});
            return err;
        };
    }

    /// Run `source` in the page, which must answer "ok".
    fn expectOk(self: *Fixture, source: []const u8) !void {
        return expectOkIn(try self.realm(), source);
    }

    /// The adapter's diagnostics counter `name`, read in the page's realm.
    fn counter(self: *Fixture, comptime name: []const u8) !i64 {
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
        try engine.runInRealm(try self.realm(), Read.steps, &read);
        if (read.value < 0) return error.NoSuchCounter;
        return read.value;
    }

    /// The agent's binding entries so far (runtime.gc.TeardownProbe, a test
    /// build's count of `enterAlgorithm`: one per binding call).
    fn bindingEntries(self: *Fixture) !u64 {
        const agent = self.browser.getAgent() orelse return error.NoAgent;
        const queue = engine.deferredTeardownOf(agent) orelse return error.NoQueue;
        return queue.probe.binding_entries;
    }

    fn collect(self: *Fixture) !void {
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                engine.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        for (0..3) |_| try engine.runInRealm(try self.realm(), Collect.steps, self.browser.getAgent() orelse return error.NoAgent);
    }
};

fn ignoreReport(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

const counts = builtin.mode == .debug;

/// `body`, a statement that makes one member call and adds what it read to
/// `k`, run 100 times in a function of its own (each script of a test runs in
/// the same realm); the script answers "ok" once the loop ran.
fn loopOf(comptime body: []const u8) []const u8 {
    return "(() => {\nlet k = 0;\nfor (let i = 0; i < 100; i++) { " ++ body ++ " }\nreturn k >= 0 ? 'ok' : 'k=' + k;\n})()";
}

/// The members the lean path answers: each read or call is one count. One that
/// only reads its node - `nodeType`, `nodeName`, `namespaceURI`, `firstChild`, `body`,
/// `id`, `matches`, `children`, `querySelector`, `baseURI`, `isEqualNode` - is a direct
/// member since lane bind621 (bind621_direct_members_test.zig, bind621_state_members_test.zig,
/// bind621_object_reads_test.zig): no bracket, and no lean count.
const lean_members = [_][]const u8{
    "k += el.contentEditable.length;",
    "k += doc.lastModified.length;",
    "k += el.compareDocumentPosition(doc);",
    "if (el.translate) k++;",
};

test "each read or call of a simple node member is answered on the lean path, once" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (lean_members) |body| {
        const before = try fixture.counter("lean_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        const made = try fixture.counter("lean_member_calls") - before;
        testing.expectEqual(@as(i64, 100), made) catch |err| {
            std.debug.print("member: {s}\n", .{body});
            return err;
        };
    }
}

/// Members whose steps the generic path keeps: a [CEReactions] operation
/// (setAttribute), a variadic one (append, [CEReactions] too), a
/// [LegacyLenientThis] attribute, a [Global] interface's (Window's name),
/// Location's (its security check), and a getter called on a receiver that
/// fails the brand check.
const generic_members = [_][]const u8{
    "el.setAttribute('data-k', 'v' + (i & 1));",
    "el.append();",
    "if (el.onmouseenter === null) k++;",
    "k += window.name.length;",
    "k += location.href.length;",
    "try { nodeTypeGetter.call({}); } catch (e) { k++; }",
};

test "members whose steps need more than the lean path, and a failed brand check, never take it" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The counter exists (the engaged test above reads it too).
    const before = try fixture.counter("lean_member_calls");
    inline for (generic_members) |body| {
        try fixture.expectOk(comptime loopOf(body));
        testing.expectEqual(before, try fixture.counter("lean_member_calls")) catch |err| {
            std.debug.print("member: {s}\n", .{body});
            return err;
        };
    }
}

test "a lean call is a binding call: it enters the DOM-algorithm bracket once, as the generic path does" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (lean_members) |body| {
        const before = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        testing.expectEqual(@as(u64, 100), try fixture.bindingEntries() - before) catch |err| {
            std.debug.print("member: {s}\n", .{body});
            return err;
        };
    }
}

test "a receiver that is not a platform object implementing the interface is a TypeError; one that is answers" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // WebIDL 3.7.6, the attribute getter's step 1.2 and the operation's step
    // 2.4: "If O does not implement the interface, throw a TypeError". A
    // script's Proxy of a node is no platform object.
    try fixture.expectOk(
        \\const text = doc.createTextNode('t');
        \\const throws = (f) => { try { f(); return false; } catch (e) { return e instanceof TypeError && /Illegal invocation/.test(e.message); } };
        \\const get = (proto, name) => Object.getOwnPropertyDescriptor(proto, name).get;
        \\const wrong = [{}, Node.prototype, Element.prototype, new EventTarget(), new Proxy(el, {})];
        \\let bad = [];
        \\for (const r of wrong) {
        \\  if (!throws(() => get(Node.prototype, 'nodeType').call(r))) bad.push('nodeType ' + r);
        \\  if (!throws(() => get(Node.prototype, 'firstChild').call(r))) bad.push('firstChild ' + r);
        \\  if (!throws(() => get(Element.prototype, 'id').call(r))) bad.push('id ' + r);
        \\  if (!throws(() => Element.prototype.matches.call(r, 'div'))) bad.push('matches ' + r);
        \\  if (!throws(() => Document.prototype.getElementById.call(r, 'a'))) bad.push('getElementById ' + r);
        \\}
        \\// A Text is a Node but no Element.
        \\if (!throws(() => get(Element.prototype, 'id').call(text))) bad.push('id on a Text');
        \\if (!throws(() => Element.prototype.matches.call(text, 'div'))) bad.push('matches on a Text');
        \\// The right receivers answer.
        \\if (get(Node.prototype, 'nodeType').call(text) !== 3) bad.push('nodeType of a Text');
        \\if (get(Node.prototype, 'nodeType').call(el) !== 1) bad.push('nodeType of an element');
        \\if (get(Element.prototype, 'id').call(el) !== 'a') bad.push('id');
        \\if (get(Node.prototype, 'firstChild').call(el).localName !== 'span') bad.push('firstChild');
        \\if (Document.prototype.getElementById.call(doc, 'a') !== el) bad.push('getElementById');
        \\bad.length === 0 ? 'ok' : bad.join('; ')
    );
}

test "a member's errors are made in the member's realm, whichever realm's node it acts on" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // WebIDL: "throw a TypeError using the function's realm"; an operation's
    // DOMException (matches' SyntaxError) is the current realm's, the
    // function's for a call of it.
    try fixture.expectOk(
        \\const f = doc.createElement('iframe');
        \\doc.body.append(f);
        \\const w = f.contentWindow;
        \\const getter = Object.getOwnPropertyDescriptor(w.Node.prototype, 'nodeType').get;
        \\let bad = [];
        \\try { getter.call({}); bad.push('no throw'); } catch (e) {
        \\  if (!(e instanceof w.TypeError) || e instanceof TypeError) bad.push('getter TypeError realm');
        \\}
        \\// Another realm's getter on this realm's node answers.
        \\if (getter.call(el) !== 1) bad.push('cross-realm getter');
        \\try { w.Element.prototype.matches.call(el, '['); bad.push('no SyntaxError'); } catch (e) {
        \\  if (!(e instanceof w.DOMException) || e instanceof DOMException || e.name !== 'SyntaxError') bad.push('matches error realm');
        \\}
        \\try { el.matches('['); bad.push('no SyntaxError here'); } catch (e) {
        \\  if (!(e instanceof DOMException) || e.name !== 'SyntaxError') bad.push('matches error realm here');
        \\}
        \\f.remove();
        \\bad.length === 0 ? 'ok' : bad.join('; ')
    );
}

test "a node read through an isolated world's wrapper takes the generic path and answers the same" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__lean1_world__", false);
    const before = if (counts) try fixture.counter("lean_member_calls") else 0;
    try Fixture.expectOkIn(world,
        \\const e = document.getElementById('a');
        \\let k = 0;
        \\for (let i = 0; i < 100; i++) {
        \\  k += e.nodeType + e.id.length + (e.firstChild.localName === 'span' ? 1 : 0) + (e.matches('div') ? 1 : 0);
        \\}
        \\k === 400 ? 'ok' : 'k=' + k
    );
    // The world's own getElementById call has a world wrapper's receiver as
    // well: none of these is the lean path's.
    if (counts) try testing.expectEqual(before, try fixture.counter("lean_member_calls"));
}

test "a node removed from its document, and one whose document is gone, still answer" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const d = doc.createElement('div');
        \\d.id = 'gone';
        \\d.appendChild(doc.createElement('b'));
        \\doc.body.append(d);
        \\d.remove();
        \\const f = doc.createElement('iframe');
        \\doc.body.append(f);
        \\const other = f.contentDocument.createElement('p');
        \\other.id = 'other';
        \\f.remove();
        \\globalThis.orphan = other;
        \\d.nodeType === 1 && d.id === 'gone' && d.firstChild.localName === 'b' && !d.isConnected && d.matches('div') ? 'ok' : 'wrong'
    );
    try fixture.collect();
    try fixture.expectOk("orphan.nodeType === 1 && orphan.id === 'other' && orphan.matches('p') && orphan.firstChild === null ? 'ok' : 'wrong'");
}

/// [SameObject] attributes of a node owner and of a non-node one (GitHub
/// #620): the owner hands out one child for its life, and the binding ties
/// the child's wrapper to the owner's both ways (binding_plumbing.
/// recordSameObjectEdge). Once tied, a read has nothing to tie.
const same_object_reads = [_]struct { []const u8, i64 }{
    // A node's lists of its children are named to the collector by the walk of its tree, and tied to nothing (lane
    // ins653; dom.same_object_cache keepByWalk).
    .{ "owner.children", 0 },
    .{ "owner.childNodes", 0 },
    // An element's own views of its attributes have no instance, and are tied to nothing: the element holds them (GitHub #764, #945).
    .{ "owner.classList", 0 },
    .{ "owner.attributes", 0 },
    .{ "owner.dataset", 0 },
    .{ "owner.attributeStyleMap", 1 },
    // Kept in a place of the controller's wrapper, and by no edge of either's (GitHub #927).
    .{ "ctl.signal", 0 },
};

test "a [SameObject] attribute read 100 times ties its child to its owner once, and answers the same child" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.owner = doc.createElement('div');
        \\owner.appendChild(doc.createElement('p'));
        \\globalThis.ctl = new AbortController();
        \\'ok'
    );
    inline for (same_object_reads) |case| {
        const read, const ties = case;
        const before = if (counts) try fixture.counter("same_object_links") else 0;
        try fixture.expectOk("(() => {\nconst first = " ++ read ++ ";\nlet same = true;\nfor (let i = 0; i < 100; i++) if (" ++ read ++ " !== first) same = false;\nreturn same ? 'ok' : 'a different object';\n})()");
        if (counts) {
            testing.expectEqual(ties, try fixture.counter("same_object_links") - before) catch |err| {
                std.debug.print("read: {s}\n", .{read});
                return err;
            };
        }
    }
}

test "after 100 reads and a collection, a child script keeps alone keeps its owner, and an owner keeps its child" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.kids = (() => { const d = doc.createElement('div'); d.appendChild(doc.createElement('p')); let c; for (let i = 0; i < 100; i++) c = d.children; c.mark = 5; return c; })();
        \\globalThis.owner2 = (() => { const d = doc.createElement('div'); for (let i = 0; i < 100; i++) d.classList.mark = 6; return d; })();
        \\globalThis.sig = (() => { const c = new AbortController(); let s; for (let i = 0; i < 100; i++) s = c.signal; s.mark = 7; return s; })();
        \\globalThis.ctl2 = (() => { const c = new AbortController(); for (let i = 0; i < 100; i++) c.signal.mark = 8; return c; })();
        \\'ok'
    );
    try fixture.collect();
    try fixture.expectOk(
        \\kids.mark === 5 && kids.length === 1 && kids[0].localName === 'p' &&
        \\owner2.classList.mark === 6 && sig.mark === 7 && sig.aborted === false &&
        \\ctl2.signal.mark === 8 ? 'ok' : 'lost: ' + [kids.mark, kids.length, owner2.classList.mark, sig.mark, ctl2.signal.mark].join()
    );
}
