//! What a page leaves whose tab has gone to another one is freed between the tasks of the page that is there now (GitHub #2121).
//!
//! Once the collector has taken the realm of a page that was left, a task of the event loop ends it: its Window, its document and what else it
//! had. The end freed the document's tree with it, however many nodes that were - 42 million instructions for a list of 12,000 rows - while the
//! next page's answers waited. Now the tree stays with the agent's queue, and the loop frees it in slices: while nobody waits for the loop, and
//! beside a page that has always something to do in step with what that page makes, so that no more is held than before.
//!
//! Each test counts nodes turn by turn, and no time. The page that was left is a frame's, whose realm ends as a tab's does.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const engine = @import("engine");
const Weak = @import("html").user_input.Weak;
const h = @import("tl1_pending_timer_helpers.zig");

const rows = 4000;
/// A row's nodes: its li, a and b, and the text in each of the two.
const nodes = rows * 5;

/// A page with a frame, whose document makes the rows and then runs `more`.
fn pageHtml(comptime more: []const u8) []const u8 {
    return "<!doctype html><body><iframe id=frame srcdoc=\"<!doctype html><body><ul id=list></ul><script>" ++
        std.fmt.comptimePrint("document.getElementById('list').innerHTML = '<li><a href=#>row</a><b>1</b></li>'.repeat({d}); ", .{rows}) ++
        more ++ "document.title = 'made';</script></body>\"></iframe></body>";
}

/// How many nodes the Browser has. (Of its other objects each message makes some, and a collection takes them by the thousand.)
fn live(page: h.Page) usize {
    return dom.instance_bridge.entryCount(page.browser.scope);
}

/// One turn of the event loop, which waits for nothing.
fn turn(page: h.Page) !void {
    _ = try page.browser.runEventLoopBlocking(0);
}

/// The engine's own collection begins, if none runs, and goes on with the turns of the event loop: nobody asked for all that one can take.
fn collectSometime(page: h.Page) !void {
    engine.notifyMemoryPressure(page.browser.getAgent() orelse return error.NoAgent, .moderate);
}

/// A collection that somebody asked for, whole and now.
fn collectNow(page: h.Page) !void {
    const Collect = struct {
        fn steps(data: ?*anyopaque) void {
            engine.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
        }
    };
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    try engine.runInRealm(realm, Collect.steps, page.browser.getAgent() orelse return error.NoAgent);
}

/// The frame of `page` has gone from the rows to about:blank: the realm that it left, and the list that the rows are in as whoever remembers a
/// node without a hold has it, a pointer over it or a client's reference.
fn goAway(page: h.Page) !struct { runtime.Context, Weak } {
    try page.run(
        \\globalThis.state = 'pending';
        \\globalThis.poll = setInterval(() => {
        \\  if (document.getElementById('frame').contentDocument?.title === 'made') { state = 'loaded'; clearInterval(poll); }
        \\}, 5);
    );
    try page.waitForState("loaded");
    const context = page.browser.current_context orelse return error.NoPage;
    const document = context.document_instance orelse return error.NoDocument;
    const frame = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("frame"))) orelse return error.NoFrame;
    const of_the_rows = (try interfaces.HTMLIFrameElement.get_contentDocument(frame)) orelse return error.NoFrameDocument;
    const realm = of_the_rows.ctx;
    const list: Weak = .of((try interfaces.Document.call_getElementById(of_the_rows, runtime.DOMString.initInterned("list"))) orelse return error.NoList);
    try page.run(
        \\state = 'pending';
        \\{
        \\  const frame = document.getElementById('frame');
        \\  frame.onload = () => { state = 'left'; };
        \\  frame.removeAttribute('srcdoc');
        \\  frame.src = 'about:blank';
        \\}
    );
    try page.waitForState("left");
    return .{ realm, list };
}

/// `goAway`, and the collector has taken the realm that was left: its end waits as a task.
fn leaveTheRows(page: h.Page) !Weak {
    const realm, const list = try goAway(page);
    try testing.expect(realm.hasEngine());
    // The rows are all there until the realm has gone.
    const before = live(page);
    try testing.expect(before > nodes);
    const waiting: give_up.Deadline = .default();
    while (realm.hasEngine()) {
        if (!waiting.on("the engine's own collection takes the realm")) return error.RealmStays;
        try collectSometime(page);
        try turn(page);
    }
    try testing.expect(live(page) + rows > before);
    return list;
}

/// The page has always a task that waits: a message that is posted again as it comes.
const busy =
    \\{
    \\  const { port1, port2 } = new MessageChannel();
    \\  globalThis.beats = 0;
    \\  port1.onmessage = () => { beats++; beat?.(); port2.postMessage(0); };
    \\  globalThis.beat = null;
    \\  port2.postMessage(0);
    \\}
;

fn besideBusyPage() !void {
    const page = try h.Page.open(comptime pageHtml(""), "http://127.0.0.1:65533/start");
    defer page.close();
    const list = try leaveTheRows(page);
    try page.run(busy);
    // No turn holds the page's messages up for more than a small part of the rows, and they all go though the page never rests.
    const start = live(page);
    var last = start;
    var most: usize = 0;
    var turns: usize = 0;
    const waiting: give_up.Deadline = .default();
    while (last + nodes > start) : (turns += 1) {
        if (!waiting.on("the rows are freed beside a page that always has something to do")) return error.RowsStay;
        try turn(page);
        const now = live(page);
        most = @max(most, last -| now);
        last = now;
        // Whoever remembers a node of it finds nothing from the first one on that goes: the list is there, and lacks some of its rows.
        if (now + rows < start) try testing.expectEqual(null, list.get());
    }
    errdefer std.debug.print("\n{d} nodes went in one of {d} turns, of {d}\n", .{ most, turns, nodes });
    try testing.expect(most < nodes / 20);
}

fn besideWhatIsMade() !void {
    const page = try h.Page.open(comptime pageHtml(""), "http://127.0.0.1:65533/start");
    defer page.close();
    _ = try leaveTheRows(page);
    // Each message makes 500 nodes that the page keeps.
    try page.run(busy ++ "globalThis.beat = () => { const list = document.createElement('ul'); list.innerHTML = '<li>x</li>'.repeat(250); document.body.append(list); };");
    // What the page has made and what is left of the rows are together never more than the rows and what a few messages make.
    const start = live(page);
    var most = start;
    const waiting: give_up.Deadline = .default();
    while (true) {
        if (!waiting.on("as many nodes as the rows were are made")) return error.NothingMade;
        try turn(page);
        // As much as the rows were has been made: they have gone long ago.
        const beats = try page.browser.current_context.?.evaluateScriptToString("String(beats)", testing.allocator);
        defer testing.allocator.free(beats);
        if (try std.fmt.parseInt(usize, beats, 10) >= nodes / 500) break;
        most = @max(most, live(page));
    }
    errdefer std.debug.print("\n{d} nodes at the start, {d} at the most\n", .{ start, most });
    try testing.expect(most < start + nodes / 5);
}

fn beforeACallThatMakesAPage() !void {
    const page = try h.Page.open(comptime pageHtml(""), "http://127.0.0.1:65533/start");
    defer page.close();
    _ = try leaveTheRows(page);
    try page.run(busy);
    const start = live(page);
    // The realm that was left has ended, and a few of its nodes have gone.
    while (live(page) >= start) try turn(page);
    // One call makes as many nodes as the rows were: the two are never there together, though no turn of the event loop is between them.
    try page.run(std.fmt.comptimePrint("document.body.append(document.createElement('ul')); document.body.lastChild.innerHTML = '<li><a href=#>row</a><b>1</b></li>'.repeat({d});", .{rows}));
    errdefer std.debug.print("\n{d} nodes at the start, {d} behind the call\n", .{ start, live(page) });
    try testing.expect(live(page) < start + nodes / 5);
}

fn besideAScriptThatMakesAPage() !void {
    const page = try h.Page.open(comptime pageHtml(""), "http://127.0.0.1:65533/start");
    defer page.close();
    _ = try leaveTheRows(page);
    try page.run(busy);
    const start = live(page);
    while (live(page) >= start) try turn(page);
    // One script makes as many nodes, one by one, and has not come back to the event loop. They are so young that the engine is told of none of
    // them before its next collection, and fewer than bring it.
    try page.run(std.fmt.comptimePrint("globalThis.list = document.createElement('ul'); document.body.append(list); for (let i = 0; i < {d}; i++) list.append(document.createElement('li'));", .{nodes}));
    errdefer std.debug.print("\n{d} nodes at the start, {d} behind the script\n", .{ start, live(page) });
    try testing.expect(live(page) < start + nodes / 5);
}

fn beforeAPageThatArrivesWhole() !void {
    const page = try h.Page.open(comptime pageHtml(""), "http://127.0.0.1:65533/start");
    defer page.close();
    _ = try leaveTheRows(page);
    try page.run(busy);
    const start = live(page);
    while (live(page) >= start) try turn(page);
    // A frame's document, all of whose markup is there: its parser makes it in one task.
    try page.run(std.fmt.comptimePrint("{{ state = 'pending'; const f = document.createElement('iframe'); f.srcdoc = '<!doctype html><ul>' + '<li><a href=#>row</a><b>1</b></li>'.repeat({d}) + '</ul>'; f.onload = () => {{ state = 'whole'; }}; document.body.append(f); }}", .{rows}));
    var most = start;
    const waiting: give_up.Deadline = .default();
    while (true) {
        if (!waiting.on("the frame's page is there")) return error.NoPage;
        try turn(page);
        most = @max(most, live(page));
        const state = try page.browser.current_context.?.evaluateScriptToString("state", testing.allocator);
        defer testing.allocator.free(state);
        if (std.mem.eql(u8, state, "whole")) break;
    }
    errdefer std.debug.print("\n{d} nodes at the start, {d} at the most\n", .{ start, most });
    try testing.expect(most < start + nodes / 5);
}

fn onceNobodyWaits() !void {
    const page = try h.Page.open(comptime pageHtml(""), "http://127.0.0.1:65533/start");
    defer page.close();
    _ = try leaveTheRows(page);
    const start = live(page);
    // An event loop that has nothing else to do goes on turning until they are gone, though each call waits for nothing.
    const waiting: give_up.Deadline = .default();
    while (live(page) + nodes > start) {
        if (!waiting.on("the rows are freed while nobody waits")) return error.RowsStay;
        const before = live(page);
        try testing.expect(try page.browser.runEventLoopBlocking(0) or live(page) < before);
    }
}

/// Everything that a document knows its nodes by, and that knows its document: what the end of a document takes off them before they go.
const everything =
    "const at = (html) => { const e = document.createElement('div'); e.innerHTML = html; document.body.append(e); return e; };" ++
    "const s = at('<style>b { color: red }</style><form id=f name=f><input name=n id=i autofocus><select><option>1</select><output></output></form><map name=m><area></map><img usemap=#m><video></video><details open><summary>s</summary></details><dialog id=d>x</dialog><template><p>in it<template><i>deep</i></template></template><table><tr><td>1</table>');" ++
    "for (let i = 0; i < 50; i++) { const c = at('<b>host</b>'); c.attachShadow({ mode: 'open' }).innerHTML = '<style>:host { color: red }</style><slot></slot><i>in the shadow</i>'; }" ++
    "customElements.define('x-e', class extends HTMLElement { connectedCallback() { this.internals = this.attachInternals(); } disconnectedCallback() { throw 1; } }); at('<x-e>1</x-e><x-e>2</x-e>');" ++
    "d.showModal(); i.focus(); getSelection().selectAllChildren(list); getComputedStyle(list.firstChild).color;" ++
    "globalThis.held = [document.createRange(), document.createTreeWalker(document), document.createNodeIterator(document), document.forms, document.all, document.getElementsByTagName('b'), list.children, document.querySelectorAll('i'), new MutationObserver(() => {}), new IntersectionObserver(() => {})];" ++
    "held[0].selectNodeContents(list); held[2].nextNode(); held[8].observe(document, { subtree: true, childList: true, attributes: true }); held[9].observe(list); list.firstChild.animate([{ opacity: 0 }, { opacity: 1 }], 1e6);" ++
    "const inner = document.createElement('iframe'); inner.srcdoc = '<p>a frame in the frame</p>'; document.body.append(inner);" ++
    "const loose = document.createElement('ul'); loose.append(document.createElement('li')); held.push(loose); at('x').remove();";

fn withEverythingInIt() !void {
    const page = try h.Page.open(comptime pageHtml(everything), "http://127.0.0.1:65533/start");
    defer page.close();
    _ = try leaveTheRows(page);
    try page.run(busy);
    const start = live(page);
    const waiting: give_up.Deadline = .default();
    while (live(page) + nodes > start) {
        if (!waiting.on("a page of everything is freed")) return error.PageStays;
        try turn(page);
        // The collector looks at what is there while a part of the page has gone.
        try collectSometime(page);
    }
}

/// A page that is at work when its tab leaves it: a worker and a frame of its own tell it something all the time, and it changes its rows.
const running =
    "globalThis.told = 0; globalThis.worker = new Worker(URL.createObjectURL(new Blob(['setInterval(() => postMessage(1), 0)'], { type: 'text/javascript' }))); worker.onmessage = () => { told++; list.lastChild.title = told; };" ++
    "const inner = document.createElement('iframe'); inner.srcdoc = '<p>a frame in the frame<script>setInterval(() => parent.postMessage(1, String.fromCharCode(42)), 0)<\\/script>'; document.body.append(inner);" ++
    "onmessage = () => { told++; list.append(list.firstChild); }; setInterval(() => { list.firstChild.replaceWith(document.createElement('li')); }, 0); (function frame() { requestAnimationFrame(frame); })();";

fn leftAtWork() !void {
    const page = try h.Page.open(comptime pageHtml(running), "http://127.0.0.1:65533/start");
    defer page.close();
    _ = try goAway(page);
    try page.run(busy);
    const start = live(page);
    const waiting: give_up.Deadline = .default();
    // Its worker ends on a thread of its own, and its frame's realm by itself: the collector takes the page's when both have.
    while (live(page) + nodes > start) {
        if (!waiting.on("a page that was at work is freed")) return error.PageStays;
        try turn(page);
        try collectSometime(page);
    }
}

fn withACollectionThatWasAskedFor() !void {
    const page = try h.Page.open(comptime pageHtml(""), "http://127.0.0.1:65533/start");
    defer page.close();
    // It takes the realm that was left: what the realm had goes with its end, one task, for whoever asked may count next what is there still.
    const realm, _ = try goAway(page);
    try page.run(busy);
    const start = live(page);
    const waiting: give_up.Deadline = .default();
    while (realm.hasEngine()) {
        if (!waiting.on("the collection takes the realm")) return error.RealmStays;
        try collectNow(page);
    }
    while (live(page) + rows > start) {
        if (!waiting.on("the realm's end")) return error.RealmStays;
        try turn(page);
    }
    try testing.expect(live(page) + nodes < start + rows);
}

fn closedWhileItGoes() !void {
    const page = try h.Page.open(comptime pageHtml(everything), "http://127.0.0.1:65533/start");
    // The Browser ends with the rows half gone: its allocator says that nothing of them stays.
    defer page.close();
    _ = try leaveTheRows(page);
    try page.run(busy);
    for (0..8) |_| try turn(page);
}

test "bst598: the nodes of a page that was left go between the tasks of the page that is there" {
    try h.onFreshThread(besideBusyPage);
}

test "bst598: a page that was left goes in step with what the next one makes" {
    try h.onFreshThread(besideWhatIsMade);
}

test "bst598: a page that was left goes before a call that makes another one as large" {
    try h.onFreshThread(beforeACallThatMakesAPage);
}

test "bst598: a page that was left goes in step with a script that makes another one as large, node by node" {
    try h.onFreshThread(besideAScriptThatMakesAPage);
}

test "bst598: a page that was left goes before the parser makes another one that has arrived whole" {
    try h.onFreshThread(beforeAPageThatArrivesWhole);
}

test "bst598: a page that was left goes while nobody waits for the event loop" {
    try h.onFreshThread(onceNobodyWaits);
}

test "bst598: a page that was left goes in parts whatever its document knows its nodes by" {
    try h.onFreshThread(withEverythingInIt);
}

test "bst598: a page that is left while its worker, its frame and its timers run goes in parts" {
    try h.onFreshThread(leftAtWork);
}

test "bst598: a page that was left is gone behind a collection that somebody asked for" {
    try h.onFreshThread(withACollectionThatWasAskedFor);
}

test "bst598: a Browser that ends while a page that was left is going frees the rest of it" {
    try h.onFreshThread(closedWhileItGoes);
}
