//! Lane bind621 (GitHub #621): V8's optimized code calls a member that always has a number or a boolean for its object -
//! `nodeType`, `isConnected`, `hasChildNodes()`, `childElementCount`, `event.bubbles`, the length of a NodeList whatever it is a
//! list of, though the list has to be filled first - with no binding callback: a function
//! that takes the receiver and gives the answer in a register (v8-fast-api-calls.h; engines/v8 direct_members.fastOf).
//! (An HTMLCollection's length has the function too, and V8 does not call it: an object with a named interceptor is read by its
//! inline cache, compiled code or not.)
//!
//! Only optimized code makes that call, so each test runs its reads until V8 has optimized them - counted in a build that
//! counts (`fast_member_calls`), a fixed number of rounds in one that does not. The answers are compared with ones that are not
//! read so: from the tree, and from the interpreter.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;

/// `hot(name, times)`: `times` reads of the member by one loop of its own, and how many gave what the interpreter gives.
const readers =
    \\globalThis.greeting = new CustomEvent('hello', { bubbles: true });
    \\globalThis.stays = new Event('x', { cancelable: true, composed: true });
    \\globalThis.controller = new AbortController();
    \\// Each reader is a function of its own source: its loop is compiled for its member alone.
    \\globalThis.make = (read) => new Function('o', 'want', 'times', `let k = 0; for (let i = 0; i < times; i++) if (${read} === want) k++; return k;`);
    \\globalThis.members = {
    \\  nodeType: [make('o.nodeType'), el, 1],
    \\  'a document\'s nodeType': [make('o.nodeType'), doc, 9],
    \\  isConnected: [make('o.isConnected'), el, true],
    \\  'a loose isConnected': [make('o.isConnected'), loose, false],
    \\  hasChildNodes: [make('o.hasChildNodes()'), el, true],
    \\  'a Text\'s hasChildNodes': [make('o.hasChildNodes()'), text, false],
    \\  childElementCount: [make('o.childElementCount'), el, 2],
    \\  bubbles: [make('o.bubbles'), greeting, true],
    \\  cancelable: [make('o.cancelable'), greeting, false],
    \\  composed: [make('o.composed'), stays, true],
    \\  eventPhase: [make('o.eventPhase'), greeting, 0],
    \\  cancelBubble: [make('o.cancelBubble'), greeting, false],
    \\  returnValue: [make('o.returnValue'), greeting, true],
    \\  defaultPrevented: [make('o.defaultPrevented'), greeting, false],
    \\  aborted: [make('o.aborted'), controller.signal, false],
    \\  'childNodes.length': [make('o.length'), el.childNodes, 3],
    \\  'the length of a static list': [make('o.length'), el.querySelectorAll('span, b'), 2],
    \\  'the length of a list by name': [make('o.length'), doc.getElementsByName('none'), 0],
    \\};
    \\globalThis.hot = (name, times) => { const [read, object, want] = members[name]; return read(object, want, times); };
    \\'ok'
;

const names = [_][]const u8{
    "nodeType",                 "a document\\'s nodeType",     "isConnected",                  "a loose isConnected", "hasChildNodes",
    "a Text\\'s hasChildNodes", "childElementCount",           "bubbles",                      "cancelable",          "composed",
    "eventPhase",               "cancelBubble",                "returnValue",                  "defaultPrevented",    "aborted",
    "childNodes.length",        "the length of a static list", "the length of a list by name",
};

/// The reads of a round. Short ones: until a loop is compiled each of them goes the long way, and a round that began before the end of the compiler does to its end.
const reads = 500;
const reads_text = std.fmt.comptimePrint("{d}", .{reads});
/// How many rounds V8 is given to compile a loop in: it compiles on threads of its own, which a busy machine gives little time.
const patience = 200_000;

/// Read `name` until V8's optimized code makes the call itself. V8 compiles on another thread and may take its time.
fn heat(fixture: *Fixture, comptime name: []const u8) !void {
    return heatIn(fixture, try fixture.realm(), name);
}

/// `heat` in `realm`, one of the page's or an isolated world's.
fn heatIn(fixture: *Fixture, realm: runtime.Context, comptime name: []const u8) !void {
    for (0..patience) |_| {
        const before = if (counts) try fixture.counter("fast_member_calls") else 0;
        try Fixture.expectOkIn(realm, "hot('" ++ name ++ "', " ++ reads_text ++ ") === " ++ reads_text ++ " ? 'ok' : 'wrong'");
        if (!counts) continue;
        // Every read of the round: the loop was entered optimized.
        if (try fixture.counter("fast_member_calls") - before == reads) return;
    }
    if (counts) return error.NeverOptimized;
}

test "V8's optimized code reads a number or a boolean of an object with no callback, one call a read" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(readers);
    inline for (names) |name| {
        errdefer std.debug.print("member: {s}\n", .{name});
        try heat(&fixture, name);
        const fast = try fixture.counter("fast_member_calls");
        const direct = try fixture.counter("direct_member_calls");
        try fixture.expectOk("hot('" ++ name ++ "', 5000) === 5000 ? 'ok' : 'wrong'");
        try testing.expectEqual(@as(i64, 5000), try fixture.counter("fast_member_calls") - fast);
        try testing.expectEqual(@as(i64, 5000), try fixture.counter("direct_member_calls") - direct);
    }
}

test "a walk over eight kinds of elements is compiled for each of them" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(readers);
    // Each kind of element is a shape of its own to V8 (snapshot_loader.zig, --max-valid-polymorphic-map-count).
    try fixture.expectOk(
        \\globalThis.kinds = ['div', 'span', 'p', 'a', 'ul', 'li', 'h1', 'button'].map((name) => doc.createElement(name));
        \\globalThis.walkRead = new Function('nodes', 'times', 'let k = 0; for (let i = 0; i < times; i++) if (nodes[i & 7].nodeType === 1) k++; return k;');
        \\'ok'
    );
    for (0..patience) |_| {
        const before = try fixture.counter("fast_member_calls");
        try fixture.expectOk("walkRead(kinds, " ++ reads_text ++ ") === " ++ reads_text ++ " ? 'ok' : 'wrong'");
        if (try fixture.counter("fast_member_calls") - before == reads) return;
    }
    return error.NeverOptimized;
}

test "what optimized code reads follows the object, change by change and across collections" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(readers);
    inline for (.{ "nodeType", "isConnected", "hasChildNodes", "childElementCount", "childNodes.length", "the length of a list by name" }) |name| try heat(&fixture, name);
    try fixture.expectOk(
        \\globalThis.grow = doc.createElement('div');
        \\globalThis.follow = (rounds) => {
        \\  const connected = members.isConnected[0], children = members.hasChildNodes[0], count = members.childElementCount[0], type = members.nodeType[0];
        \\  const length = members['childNodes.length'][0], byName = members['the length of a list by name'][0], lists = [grow.childNodes, grow.children, grow.getElementsByTagName('b'), doc.getElementsByName('grown')];
        \\  let elements = 0, nodes = 0;
        \\  grow.textContent = '';
        \\  for (let i = 0; i < rounds; i++) {
        \\    if (i % 3 === 0) { const b = doc.createElement('b'); b.setAttribute('name', 'grown'); grow.append(b); elements++; nodes++; } else if (i % 3 === 1) { grow.append('t'); nodes++; } else if (i % 7 === 0) { grow.textContent = ''; elements = nodes = 0; }
        \\    if (i % 5 === 0) doc.body.append(grow); else if (i % 5 === 3) grow.remove();
        \\    const root = grow.getRootNode() === doc, first = grow.firstChild !== null;
        \\    if (connected(grow, root, 50) !== 50) return 'isConnected in round ' + i;
        \\    if (children(grow, first, 50) !== 50) return 'hasChildNodes in round ' + i;
        \\    if (count(grow, elements, 50) !== 50) return 'childElementCount in round ' + i + ', not ' + elements;
        \\    if (length(lists[0], nodes, 50) !== 50 || length(lists[1], elements, 50) !== 50 || length(lists[2], elements, 50) !== 50) return 'a length in round ' + i;
        \\    if (byName(lists[3], root ? elements : 0, 50) !== 50) return 'the length of the list by name in round ' + i;
        \\    if (type(grow, 1, 50) !== 50 || type(grow.firstChild ?? doc, grow.firstChild ? grow.firstChild.nodeType : 9, 50) !== 50) return 'nodeType in round ' + i;
        \\  }
        \\  return 'ok';
        \\};
        \\follow(300)
    );
    for (0..4) |_| {
        try fixture.collect();
        try fixture.expectOk("follow(60)");
        // What the loop makes and drops is collected while its optimized code runs.
        try fixture.expectOk("(() => { let n = 0; for (let i = 0; i < 30000; i++) { const node = doc.createElement('p'); n += members.nodeType[0](node, 1, 2); } return n === 60000 ? 'ok' : 'read ' + n; })()");
    }
}

test "optimized code still refuses an object of another kind, and still answers after it did" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(readers);
    try heat(&fixture, "nodeType");
    try heat(&fixture, "bubbles");
    try fixture.expectOk(
        \\(() => {
        \\  const type = members.nodeType[0], bubbles = members.bubbles[0], call = (f, o) => f.call(o);
        \\  const getType = get(Node.prototype, 'nodeType'), getBubbles = get(Event.prototype, 'bubbles');
        \\  for (let i = 0; i < 40000; i++) if (call(getType, el) !== 1 || call(getBubbles, greeting) !== true) return 'by call()';
        \\  const heir = Object.create(el), proxy = new Proxy(el, {});
        \\  for (const other of [{}, heir, greeting, new Map(), Node.prototype, proxy]) {
        \\    if (throwsIn(TypeError, () => call(getType, other))) return 'nodeType of a stranger';
        \\    if (other !== greeting && throwsIn(TypeError, () => call(getBubbles, other))) return 'bubbles of a stranger';
        \\  }
        \\  if (throwsIn(TypeError, () => type(heir, 1, 10))) return 'nodeType of an heir';
        \\  // An own property of the page's hides the member, for the code that was compiled without one.
        \\  const own = doc.createElement('p');
        \\  if (type(own, 1, 1000) !== 1000) return 'a node before';
        \\  Object.defineProperty(own, 'nodeType', { value: 42 });
        \\  if (type(own, 42, 1000) !== 1000) return 'an own property';
        \\  // And a member of the page's in the place of the interface's.
        \\  const was = Object.getOwnPropertyDescriptor(Node.prototype, 'nodeType');
        \\  Object.defineProperty(Node.prototype, 'nodeType', { get() { return -1; }, configurable: true });
        \\  const replaced = type(el, -1, 1000);
        \\  Object.defineProperty(Node.prototype, 'nodeType', was);
        \\  if (replaced !== 1000) return 'the page\'s getter';
        \\  return type(el, 1, 40000) === 40000 && bubbles(greeting, true, 40000) === 40000 ? 'ok' : 'after them all';
        \\})()
    );
}

test "optimized code reads another realm's objects, and ones whose realm is gone" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(readers);
    try heat(&fixture, "nodeType");
    try heat(&fixture, "isConnected");
    try fixture.expectOk(
        \\{
        \\const f = doc.createElement('iframe'); doc.body.append(f);
        \\globalThis.theirs = f.contentDocument.body;
        \\globalThis.theirRead = f.contentWindow.Function('n', 'times', 'let k = 0; for (let i = 0; i < times; i++) k += n.nodeType; return k;');
        \\globalThis.frame = f;
        \\}
        \\members.nodeType[0](theirs, 1, 30000) === 30000 && members.isConnected[0](theirs, true, 30000) === 30000 && theirRead(el, 30000) === 30000 && theirRead(theirs, 30000) === 30000 ? 'ok' : 'across realms'
    );
    try fixture.expectOk("frame.remove(); members.nodeType[0](theirs, 1, 30000) === 30000 && members.isConnected[0](theirs, true, 30000) === 30000 && theirRead(el, 30000) === 30000 ? 'ok' : 'a frame removed'");
    try fixture.collect();
    try fixture.expectOk("members.nodeType[0](theirs, 1, 30000) === 30000 && theirRead(theirs, 30000) === 30000 && theirRead(el, 30000) === 30000 ? 'ok' : 'after a collection'");
}

test "optimized code of an isolated world reads the page's nodes, by the wrappers it has of them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_fast__", false);
    // What the page's fixture has, each by the world's own wrapper.
    try Fixture.expectOkIn(world,
        \\globalThis.doc = document;
        \\globalThis.el = document.getElementById('a');
        \\globalThis.text = el.firstChild.firstChild;
        \\globalThis.loose = document.createDocumentFragment();
        \\'ok'
    );
    try Fixture.expectOkIn(world, readers);
    inline for (names) |name| {
        errdefer std.debug.print("member: {s}\n", .{name});
        try heatIn(&fixture, world, name);
        try Fixture.expectOkIn(world, "hot('" ++ name ++ "', 5000) === 5000 ? 'ok' : 'wrong'");
    }
    // A change the page makes, and a collection: the world's wrapper is its own, the node is the page's.
    try fixture.expectOk("el.append(doc.createElement('u')); el.remove(); 'ok'");
    try fixture.collect();
    try Fixture.expectOkIn(world, "members.isConnected[0](el, false, 30000) === 30000 && members.childElementCount[0](el, 3, 30000) === 30000 && members.nodeType[0](el, 1, 30000) === 30000 ? 'ok' : 'after the page\\'s change'");
}
