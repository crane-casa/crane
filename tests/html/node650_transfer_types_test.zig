//! `dataTransfer.types` is one array until what is dragged changes (GitHub #1062; HTML 6.11.3).
//!
//! "The types attribute must return this DataTransfer object's types array", which is made anew "when the contents of the DataTransfer
//! object's drag data store item list change, or when the DataTransfer object becomes no longer associated with a drag data store". A page
//! asks for it in every `dragover`: `if (e.dataTransfer.types.includes('Files'))`. Crane made an array at each read.
//!
//! Chrome 160 and Firefox 162 were asked each line of `steps`, and give the same array and a new one where this file has it; Safari 27.3
//! makes one at each read.
//!
//! What this file pins:
//! - which steps give a new array and which do not, and what it says;
//! - the array is the object's: through collections, in an event that is given the object, for an object that nothing else holds;
//! - in a drag operation each event's object has its own, and once the event is over an empty one;
//! - an isolated world has an array of its own; and reading it again and again is answered at once.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const html = @import("html");
const runtime = @import("runtime");
const bind621_page = @import("bind621_page.zig");
const harness = @import("editing4_harness.zig");
const helpers = @import("edges_node_holders_helpers.zig");
const kept_page = @import("node650_kept_page.zig");

const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

test "node650: the types array is the same one until the item list changes, and says what is in it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], made = () => { const d = new DataTransfer(); d.setData('text/plain', 'a'); return d; }, empty = () => new DataTransfer();
        \\  const withFile = () => { const d = made(); d.items.add(new File(['x'], 'n')); return d; };
        \\  // [what is done, whether the array is a new one after it, what it says then, what it is done to]
        \\  const steps = [
        \\    [(d) => {}, false, 'text/plain'], [(d) => {}, false, '', empty],
        \\    [(d) => d.setData('text/html', 'b'), true, 'text/plain,text/html'], [(d) => d.setData('text/plain', 'b'), true, 'text/plain'], [(d) => d.setData('text/plain', 'a'), true, 'text/plain'], [(d) => d.setData('TEXT', 'a'), true, 'text/plain'], [(d) => d.setData('text/plain', 'a'), true, 'text/plain', empty],
        \\    [(d) => d.clearData('text/plain'), true, ''], [(d) => d.clearData(), true, ''], [(d) => d.clearData('text/none'), false, 'text/plain'], [(d) => d.clearData(), false, '', empty], [(d) => d.clearData(), true, 'Files', withFile],
        \\    [(d) => d.items.add('x', 'text/x'), true, 'text/plain,text/x'], [(d) => { try { d.items.add('x', 'text/plain'); } catch {} }, false, 'text/plain'], [(d) => d.items.add(new File(['x'], 'n')), true, 'text/plain,Files'], [(d) => d.items.add(new File(['x'], 'm')), true, 'text/plain,Files', withFile],
        \\    [(d) => d.items.remove(0), true, ''], [(d) => d.items.remove(5), false, 'text/plain'], [(d) => d.items.clear(), true, ''], [(d) => d.items.clear(), false, '', empty], [(d) => d.items.remove(1), true, 'text/plain', withFile],
        \\    [(d) => [d.items.length, d.files.length, d.getData('text/plain'), d.items[0]], false, 'text/plain'], [(d) => { d.dropEffect = 'copy'; d.effectAllowed = 'all'; }, false, 'text/plain'], [(d) => d.setDragImage(document.body, 1, 2), false, 'text/plain'],
        \\  ];
        \\  for (const [step, changes, says, make = made] of steps) for (const reads of [1, 3]) {
        \\    const d = make(), what = String(step) + ' after ' + reads; let was; for (let i = 0; i < reads; i++) was = d.types; const said = was.join();
        \\    step(d); const now = d.types;
        \\    if (now !== was !== changes) bad.push(what + (changes ? ': the same array' : ': a new array'));
        \\    if (now !== d.types) bad.push(what + ': another at the next read');
        \\    if (now.join() !== says) bad.push(what + ': ' + now + ' for ' + says);
        \\    // The one before says what it said.
        \\    if (was.join() !== said || !Object.isFrozen(was) || !Object.isFrozen(now) || Object.getPrototypeOf(now) !== Array.prototype) bad.push(what + ': ' + was + ' for ' + said);
        \\  }
        \\  // Each object has its own.
        \\  const a = made(), b = made(); if (a.types === b.types) bad.push('one array for two');
        \\  return bad.slice(0, 10).join('\n') || 'ok';
        \\})()
    );
}

test "node650: an object keeps its types array, whoever asks for it and whatever is collected" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.kept = Array.from({ length: 200 }, (_, i) => { const d = new DataTransfer(); d.setData('text/x-' + i, 'v'); d.types; return d; });
        \\// An own property of a frozen array there is none: a WeakMap says which it is.
        \\globalThis.seen = new WeakMap(kept.map((d, i) => [d.types, i])); 'ok'
    );
    for (0..3) |_| {
        try fixture.collect();
        try fixture.expectOk("kept.every((d, i) => seen.get(d.types) === i && d.types[0] === 'text/x-' + i) ? 'ok' : 'another array'");
    }
    // Events that are given one, and an array that outlives its object.
    try fixture.expectOk(
        \\(() => {
        \\  const d = kept[7], t = d.types, target = new EventTarget(); let heard = 0;
        \\  target.addEventListener('drop', (e) => { if (e.dataTransfer === d && e.dataTransfer.types === t) heard++; });
        \\  target.dispatchEvent(new DragEvent('drop', { dataTransfer: d })); if (new ClipboardEvent('paste', { clipboardData: d }).clipboardData.types !== t) return 'a paste has another';
        \\  globalThis.array = kept[8].types; kept[8] = null; return heard === 1 ? 'ok' : 'a drop has another';
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("array[0] === 'text/x-8' && seen.get(array) === 8 ? 'ok' : 'it went with its object'");
    // Those that are dropped take theirs along, a listener of an array's own object or none.
    try fixture.expectOk("globalThis.gone = Array.from({ length: 50 }, () => { const d = new DataTransfer(); d.setData('text/plain', 'a'); return new WeakRef(d.types); }); kept = array = null; 'ok'");
    for (0..3) |_| try fixture.collect();
    try fixture.expectOk("gone.filter((r) => r.deref()).length <= 2 ? 'ok' : gone.filter((r) => r.deref()).length + ' arrays are left'");
}

test "node650: a page that asks for the types again and again is answered at once" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.d = new DataTransfer(); d.setData('text/plain', 'a'); d.items.add(new File(['x'], 'n')); globalThis.none = new DataTransfer(); d.types; none.types; 'ok'");
    inline for (.{ "if (d.types.length === 2) k++;", "if (d.types.includes('Files')) k++;", "if (none.types.length === 0) k++;" }) |body| {
        const before = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        const entries = try fixture.bindingEntries() - before;
        errdefer std.debug.print("{s}: {d} binding entries\n", .{ body, entries });
        try testing.expect(entries <= 5);
    }
}

fn element(page: helpers.Page, selector: []const u8) !*runtime.Instance {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    return (try dom.selector_matching.querySelector(document, selector)) orelse error.NoElement;
}

fn inADrag() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<span id=src draggable=true>src</span><div id=over>over</div><div id=host>host</div>';
        \\globalThis.notes = new Set(); globalThis.held = [];
        \\globalThis.look = (e) => {
        \\  const t = e.dataTransfer.types; notes.add([e.type, t.join('+'), t === e.dataTransfer.types, held.some(([, other]) => other === t)].join(' '));
        \\  held.push([e.dataTransfer, t]);
        \\};
        \\src.ondragstart = (e) => {
        \\  const before = e.dataTransfer.types; e.dataTransfer.setData('text/plain', 'XY'); if (e.dataTransfer.types === before) notes.add('the same after setData');
        \\  e.dataTransfer.items.add(new File(['abc'], 'a.txt', { type: 'text/plain' })); look(e);
        \\};
        \\for (const node of [over, host]) { node.ondragenter = node.ondragover = (e) => { e.preventDefault(); look(e); }; node.ondragleave = look; node.ondrop = (e) => { e.preventDefault(); look(e); }; }
    );
    var pointer = html.user_input.Pointer{};
    html.user_input.pointerMove(&pointer, try element(page, "#src"), .{});
    html.user_input.pointerDown(&pointer, 0, .{});
    html.user_input.pointerMove(&pointer, try element(page, "#over"), .{});
    html.user_input.pointerMove(&pointer, try element(page, "#host"), .{});
    html.user_input.pointerMove(&pointer, try element(page, "#host"), .{});
    html.user_input.pointerUp(&pointer, 0, .{});
    html.user_input.pointerGone(&pointer);
    try page.turn();
    // Each event's object has an array of its own, the same one each time it is asked, protected or not.
    try harness.expectEval(page, "[...notes].sort().join()", "dragenter text/plain+Files true false,dragleave text/plain+Files true false,dragover text/plain+Files true false," ++
        "dragstart text/plain+Files true false,drop text/plain+Files true false");
    // The events are over: each object has an empty one, and the array that a listener kept says what it said.
    try harness.expectEval(page, "held.length > 4 && held.every(([d, t]) => d.types !== t && d.types.length === 0 && d.types === d.types && t.join('+') === 'text/plain+Files')", "true");
}

test "node650: each event of a drag has a types array of its own, and its object an empty one once it is over" {
    try helpers.onFreshThread(inADrag);
}

fn aWorldHasItsOwn() !void {
    const page = try kept_page.Page.open(kept_page.markup);
    defer page.close();
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__node650_types__", false);
    try page.run("globalThis.d = new DataTransfer(); d.setData('text/plain', 'a'); globalThis.t = d.types;");
    try kept_page.expectIn(world, "document.addEventListener('drop', (e) => { globalThis.theirs = e.dataTransfer; globalThis.first = theirs.types; }); 'ok'", "ok");
    try page.run("document.dispatchEvent(new DragEvent('drop', { dataTransfer: d }));");
    try kept_page.expectIn(world, "[first === theirs.types, first instanceof Array, Object.isFrozen(first), first.join()].join(' ')", "true true true text/plain");
    try page.expectText("d.types === t && t instanceof Array", "true");
    try page.run("d.setData('text/html', 'b');");
    try kept_page.expectIn(world, "[first === theirs.types, theirs.types === theirs.types, theirs.types.join()].join(' ')", "false true text/plain,text/html");
}

test "node650: an isolated world has a types array of its own, and a new one when the page's is" {
    try helpers.onFreshThread(aWorldHasItsOwn);
}
