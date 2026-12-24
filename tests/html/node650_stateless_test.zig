//! An object of an interface with no state is the JavaScript object and nothing beside it (GitHub #1013; engines/v8
//! stateless_objects.zig): a DOMParser, an XMLSerializer, an XPathEvaluator, a TextEncoder, and in a worker a FileReaderSync.
//!
//! The constructor steps of the five do nothing, and their members ask nothing of the object but its realm. A page makes one for
//! each use, and paid for a State, a wrapper's record and an anchor each time: 2,480 instructions for `new XMLSerializer()`, twice
//! what Chrome takes.
//!
//! What this file pins:
//! - it engages: such an object has no instance, from the realm's second on;
//! - to script it is what it was. The oracle is an object of a subclass, which has an instance as every other platform object:
//!   each member on each receiver, the object as a value, as an argument, cloned, frozen, collected;
//! - each realm's are its own: a frame's, a removed frame's, an isolated world's, a worker's.
//!
//! The debugger's side: tests/v8/node650_prepared_object_test.zig.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const engine = @import("engine");
const kept_page = @import("node650_kept_page.zig");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = kept_page.Page;
const expectIn = kept_page.expectIn;

/// Those that a window has.
const kinds = [_][]const u8{ "DOMParser", "XMLSerializer", "XPathEvaluator", "TextEncoder" };

const markup =
    \\<!doctype html><title>stateless</title><body><p id=p>text</p>
    \\<script>
    \\  const T = { DOMParser, XMLSerializer, XPathEvaluator, TextEncoder };
    \\  // What a step comes to: its answer, or the error it threw.
    \\  const told = (step, ...given) => { try { return String(step(...given)); } catch (e) { return e.constructor.name + ' ' + e.name + ': ' + e.message; } };
    \\  // An object of `Type` made the short way, and one that has an instance.
    \\  const pair = (Type) => { new Type(); new Type(); return [new Type(), new (class extends Type {})()]; };
    \\  const members = {
    \\    DOMParser: [
    \\      (o) => o.parseFromString('<p>x</p><b>', 'text/html').body.innerHTML, (o) => o.parseFromString('<a b="c"/>', 'text/xml').documentElement.outerHTML,
    \\      (o) => o.parseFromString('<a>', 'application/xml').querySelector('parsererror') !== null, (o) => o.parseFromString('', 'text/html').URL,
    \\      (o) => Object.getPrototypeOf(o.parseFromString('', 'text/html')) === Object.getPrototypeOf(document), (o) => o.parseFromString('', 'no/type'), (o) => o.parseFromString(''), (o) => o.parseFromString({ toString() { throw new RangeError('mine'); } }, 'text/html'),
    \\    ],
    \\    XMLSerializer: [(o) => o.serializeToString(p), (o) => o.serializeToString(document.createComment('x')), (o) => o.serializeToString(5), (o) => o.serializeToString()],
    \\    XPathEvaluator: [
    \\      (o) => o.evaluate('count(//p)', document, null, 1).numberValue, (o) => o.createExpression('//p').evaluate(document).iterateNext().id, (o) => o.createNSResolver(document) === document,
    \\      (o) => o.evaluate('(', document), (o) => o.evaluate('//p', 5), (o) => o.createExpression(),
    \\    ],
    \\    TextEncoder: [
    \\      (o) => o.encoding, (o) => [...o.encode('h\u00e9\u20ac')], (o) => o.encode().length, (o) => JSON.stringify(o.encodeInto('h\u00e9', new Uint8Array(2))), (o) => o.encodeInto('a', 5),
    \\      (o) => { o.encoding = 5; return o.encoding; }, (o) => { 'use strict'; o.encoding = 5; }, (o) => o.encode('a').constructor === Uint8Array,
    \\    ],
    \\  };
    \\  // The object as any script takes one.
    \\  const uses = [
    \\    (o) => Object.prototype.toString.call(o), (o) => Reflect.ownKeys(o).length, (o) => { o.mine = 1; o[0] = 2; return Reflect.ownKeys(o) + ' ' + o.mine + o[0]; }, (o, Type) => o instanceof Type,
    \\    (o) => JSON.stringify(o), (o) => Object.isExtensible(o), (o) => { const map = new WeakMap([[o, 1]]); return map.get(o) + String(map.get({})); }, (o) => Object.assign({}, o) !== o,
    \\    (o) => structuredClone(o), (o) => structuredClone({ in: [o] }), (o) => structuredClone(5, { transfer: [o] }), (o) => new MessageChannel().port1.postMessage(o), (o) => history.replaceState(o, ''),
    \\    // A value that the platform keeps for script is the object itself.
    \\    (o) => new CustomEvent('x', { detail: o }).detail === o, (o) => new MessageEvent('x', { data: o }).data === o, (o) => { const c = new AbortController(); c.abort(o); return c.signal.reason === o; },
    \\    (o) => new ErrorEvent('x', { error: o }).error === o, (o) => { let read; new ReadableStream({ start(c) { c.enqueue(o); read = c.desiredSize; } }); return read; },
    \\    // An argument: no interface is what this one is, and a string is what it says.
    \\    (o) => document.body.appendChild(o), (o) => new MouseEvent('x', { relatedTarget: o }), (o) => document.body.contains(o), (o) => { p.append(o); const text = p.lastChild.data; p.lastChild.remove(); return text; },
    \\    (o) => new Event('x', o).bubbles, (o) => new Headers(o).get('a'), (o) => new URLSearchParams(o).size, (o) => { p.title = o; const text = p.title; p.removeAttribute('title'); return text; }, (o) => new Blob([o]).size,
    \\    // A receiver of others' members.
    \\    (o) => EventTarget.prototype.addEventListener.call(o, 'x', null), (o) => Object.getOwnPropertyDescriptor(Node.prototype, 'nodeType').get.call(o), (o) => AbortController.prototype.abort.call(o),
    \\    (o) => { Object.freeze(o); o.late = 1; return o.late; },
    \\  ];
    \\  const compare = (what, steps, Type, a, b) => steps.map((step) => [told(step, a, Type), told(step, b, Type), what + ' ' + step]).filter(([x, y]) => x !== y).map(([x, y, step]) => `${step}: ${x} for ${y}`);
    \\</script>
;

test "node650: an object of an interface with no state has no instance, but for a realm's first and a class's" {
    const page = try Page.open(markup);
    defer page.close();
    inline for (kinds) |kind| {
        errdefer std.debug.print("{s}\n", .{kind});
        try page.run("new " ++ kind ++ "();");
        try testing.expect(!try page.hasInstance("new " ++ kind ++ "()"));
        try testing.expect(!try page.hasInstance("Reflect.construct(" ++ kind ++ ", [5, 6])"));
        // It was asked for its members.
        try testing.expect(!try page.hasInstance("(() => { const [o] = pair(" ++ kind ++ "); members." ++ kind ++ ".forEach((step) => told(step, o)); return o; })()"));
        try testing.expect(try page.hasInstance("new (class extends " ++ kind ++ " {})()"));
        try testing.expect(try page.hasInstance("Reflect.construct(" ++ kind ++ ", [], Object)"));
    }
}

test "node650: an object of an interface with no state answers what one with an instance does" {
    const page = try Page.open(markup);
    defer page.close();
    try page.expectText(
        \\(() => {
        \\  const bad = [];
        \\  for (const [name, Type] of Object.entries(T)) {
        \\    for (let round = 0; round < 3; round++) bad.push(...compare(name, members[name], Type, ...pair(Type)));
        \\    bad.push(...compare(name, uses, Type, ...pair(Type)));
        \\    // After what the uses did to it.
        \\    const [used] = pair(Type); uses.forEach((step) => told(step, used, Type)); bad.push(...compare(name + ', used', members[name], Type, used, pair(Type)[1]));
        \\  }
        \\  return bad.join('\n') || 'the same';
        \\})()
    , "the same");
    // Its members on what is no such object, and on one of the others.
    try page.expectText(
        \\(() => {
        \\  const calls = [['DOMParser', 'parseFromString', '', 'text/html'], ['XMLSerializer', 'serializeToString', document], ['XPathEvaluator', 'evaluate', '1', document], ['TextEncoder', 'encode', '']];
        \\  const bad = [];
        \\  for (const [name, member, ...given] of calls) {
        \\    const f = T[name].prototype[member], [own] = pair(T[name]);
        \\    if (told(() => f.apply(own, given)).startsWith('TypeError')) bad.push(name + ' refuses its own');
        \\    const wrong = [undefined, null, 5, {}, window, document, T[name].prototype, Object.create(own), new Proxy(own, {}), ...calls.filter(([n]) => n !== name).map(([n]) => pair(T[n])[0])];
        \\    wrong.forEach((o, i) => { if (!told(() => f.apply(o, given)).startsWith('TypeError TypeError')) bad.push(name + ' took ' + i); });
        \\  }
        \\  return bad.join() || 'refused';
        \\})()
    , "refused");
    try page.expectText("(() => { const [o] = pair(TextEncoder), get = Object.getOwnPropertyDescriptor(TextEncoder.prototype, 'encoding').get; return [get.call(o), told(() => get.call(new DOMParser())), told(() => get.call(Object.create(o)))].map((s) => s.slice(0, 9)).join(); })()", "utf-8,TypeError,TypeError");
    try page.expectText("Object.values(T).map((Type) => told(() => Type())).every((s) => s.startsWith('TypeError'))", "true");
}

test "node650: each object of an interface with no state is one of its own, and is collected as any object is" {
    const page = try Page.open(markup);
    defer page.close();
    try page.run(
        \\globalThis.kept = []; globalThis.dropped = [];
        \\for (const [name, Type] of Object.entries(T)) for (let i = 0; i < 3000; i++) {
        \\  const o = new Type(); o.mine = name + i;
        \\  if (i % 3 === 0) kept.push([o, name + i, name]); else if (i % 3 === 1) dropped.push(new WeakRef(o));
        \\}
    );
    try page.collect();
    try page.expectText("kept.filter(([o, mine, name]) => o.mine !== mine || Object.getPrototypeOf(o) !== T[name].prototype).length + ' ' + new Set(kept.map(([o]) => o)).size", "0 4000");
    try page.expectText("dropped.filter((ref) => ref.deref()).length < 40", "true");
    try page.expectText("kept.every(([o, , name]) => !told(members[name][0], o).startsWith('TypeError'))", "true");
    try page.run("kept = dropped = null;");
    try page.collect();
    try page.expectText("[new DOMParser().parseFromString('<p>after', 'text/html').body.textContent, new TextEncoder().encode('ab').length, new XMLSerializer().serializeToString(p), new XPathEvaluator().evaluate('1+1', p).numberValue].join()", "after,2,<p xmlns=\"http://www.w3.org/1999/xhtml\" id=\"p\">text</p>,2");
}

test "node650: a frame's objects with no state are the frame's, and answer after its end what one with an instance does" {
    const page = try Page.open(markup);
    defer page.close();
    try page.run(
        \\const frame = document.body.appendChild(document.createElement('iframe')), W = frame.contentWindow;
        \\W.document.title = 'theirs';
        \\const theirs = Object.fromEntries(Object.keys(T).map((name) => { const Type = W[name]; new Type(); new Type(); return [name, [new Type(), new (W.eval('(class extends ' + name + ' {})'))()]]; }));
        \\const parsed = (parser, parse = parser.parseFromString) => { const d = parse.call(parser, '<p>x', 'text/html'); return [d.URL, Object.getPrototypeOf(d) === W.HTMLDocument.prototype, Object.getPrototypeOf(d) === HTMLDocument.prototype, d.body.textContent].join(); };
        \\const encoded = (encoder, encode = encoder.encode) => { const a = encode.call(encoder, 'ab'); return [a instanceof Uint8Array, a instanceof W.Uint8Array, a.length].join(); };
        \\const asked = () => theirs.DOMParser.concat(theirs.TextEncoder).map((o, i) => i < 2 ? [told(parsed, o), told(parsed, o, DOMParser.prototype.parseFromString)].join('|') : [told(encoded, o), told(encoded, o, TextEncoder.prototype.encode)].join('|'));
    );
    try page.expectText("Object.keys(T).every((name) => Object.getPrototypeOf(theirs[name][0]) === W[name].prototype && !(theirs[name][0] instanceof T[name]))", "true");
    for ([_][]const u8{ "", "frame.src = 'about:blank#again';", "frame.remove();" }, 0..) |step, round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try page.run(step);
        if (round != 0) try page.collect();
        try page.expectText("(() => { const [a, b, c, d] = asked(); return a === b && c === d ? 'the same' : [a, b, c, d].join('\\n'); })()", "the same");
        try page.expectText("(() => { const bad = []; for (const name of Object.keys(T)) bad.push(...compare(name, members[name], W[name], ...theirs[name])); return bad.join('\\n') || 'the same'; })()", "the same");
    }
    // Ours, called by a function of the frame's that is gone.
    try page.expectText("(() => { const [a, b] = pair(DOMParser); return told(parsed, a, W.DOMParser.prototype.parseFromString) === told(parsed, b, W.DOMParser.prototype.parseFromString); })()", "true");
}

fn aWorldHasItsOwn() !void {
    const page = try Page.open(markup);
    defer page.close();
    const world = try browser_mod.isolated_worlds.createIsolatedWorld(try page.realm(), 1, "__node650_stateless__", false);
    try expectIn(world, "globalThis.T = { DOMParser, XMLSerializer, XPathEvaluator, TextEncoder }; for (const Type of Object.values(T)) for (let i = 0; i < 3; i++) new Type(); 'ok'", "ok");
    try expectIn(world, "[new DOMParser().parseFromString('<p>w', 'text/html').body.textContent, new XMLSerializer().serializeToString(document.createComment('w')), new XPathEvaluator().evaluate('2', document).numberValue, new TextEncoder().encode('w').length].join()", "w,<!--w-->,2,1");
    // One of the page's in the world's script is an object of the world's, with nothing that the page put on it.
    try expectIn(world, "globalThis.got = []; document.addEventListener('hand', (e) => { got.push(e.detail); }); 'ok'", "ok");
    try page.run("for (const Type of Object.values(T)) { const [o] = pair(Type); o.mine = 'page'; document.dispatchEvent(new CustomEvent('hand', { detail: o })); globalThis.handed = o; }");
    try expectIn(world, "got.map((o, i) => Object.getPrototypeOf(o) === Object.values(T)[i].prototype && o.mine === undefined).join()", "true,true,true,true");
    try expectIn(world, "[got[0].parseFromString('<p>h', 'text/html').body.textContent, got[1].serializeToString(document.createComment('h')), got[2].evaluate('3', document).numberValue, got[3].encode('hh').length].join()", "h,<!--h-->,3,2");
    try expectIn(world, "for (const o of got) o.mine = 'world'; got.length", "4");
    try page.collect();
    try expectIn(world, "got.map((o) => o.mine).join() + got[3].encoding", "world,world,world,worldutf-8");
    try page.expectText("handed.mine + handed.encoding", "pageutf-8");
}

test "node650: an isolated world has objects with no state of its own, and one of the page's becomes one there" {
    try helpers.onFreshThread(aWorldHasItsOwn);
}

const worker_script =
    \\const bad = [];
    \\const same = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ' for ' + want); };
    \\const told = (step) => { try { return String(step()); } catch (e) { return e.name; } };
    \\for (let i = 0; i < 4; i++) {
    \\  const reader = new FileReaderSync(), other = new (class extends FileReaderSync {})(), blob = new Blob(['h\u00e9' + i], { type: 'text/plain' });
    \\  reader.mine = i;
    \\  for (const read of [(r) => r.readAsText(blob), (r) => r.readAsText(blob, 'latin1'), (r) => r.readAsDataURL(blob), (r) => r.readAsBinaryString(blob), (r) => new Uint8Array(r.readAsArrayBuffer(blob)).join(), (r) => r.readAsText(5), (r) => r.readAsText()])
    \\    same(String(read), told(() => read(reader)), told(() => read(other)));
    \\  same('text', reader.readAsText(blob), 'h\u00e9' + i); same('mine', reader.mine, i);
    \\  same('encoded', new TextEncoder().encode('ab').length, 2);
    \\  same('another receiver', told(() => FileReaderSync.prototype.readAsText.call(new TextEncoder(), blob)), 'TypeError');
    \\}
    \\postMessage(bad.join('; ') || 'ok');
;

test "node650: a worker's FileReaderSync and TextEncoder answer what one with an instance does" {
    const page = try Page.open(markup);
    defer page.close();
    try page.run("globalThis.said = 'nothing yet'; const worker = new Worker('data:text/javascript,' + encodeURIComponent(`" ++ worker_script ++ "`)); worker.onmessage = (e) => { said = e.data; worker.terminate(); }; worker.onerror = (e) => { said = 'an error: ' + e.message; };");
    const waiting = give_up.Deadline.default();
    while (waiting.on("the worker's answer")) {
        _ = try page.browser.runEventLoopBlocking(10);
        const said = try engine.evaluateClassicScriptToString(try page.realm(), .{ .utf8 = "said" }, "", null, testing.allocator, .{ .report = say });
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, "nothing yet")) continue;
        return testing.expectEqualStrings("ok", said);
    }
    return error.NoAnswer;
}

fn say(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("line {d}: {s}\n", .{ info.lineno, info.message });
}
