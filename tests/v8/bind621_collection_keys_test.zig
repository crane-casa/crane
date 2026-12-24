//! Every reader of a collection's keys, on collections that also hold script's own properties (lane bind621,
//! GitHub #741).
//!
//! RUN THIS FILE FIRST AT A V8 UPDATE. An HTMLCollection, a NamedNodeMap and an HTMLOptionsCollection answer
//! their keys through V8's interceptors, with no Proxy around them. WebIDL 3.9.6 [[OwnPropertyKeys]] puts the
//! supported property names BEFORE the object's own properties
//! (webidl/ecmascript-binding/legacy-platform-object/OwnPropertyKeys.html); V8 asks for them after its own
//! (15.7.112.43 src/objects/keys.cc KeyAccumulator::CollectOwnPropertyNames ends with CollectInterceptorKeys). So
//! the indexed enumerator answers the indices and then the names (interface.zig indexedPropertyEnumerator), and
//! that leans on what keys.cc does with an indexed enumerator's answer: FilterForEnumerableProperties asks the
//! query interceptor about each element in order, from the first, and CHECKs that each is a number - a name left
//! there ends the process. Each reader below reaches V8's key collection by its own way (a filter, a mode, a
//! conversion), so an update that changes one of them fails here first and by name.
//!
//! The readers are ES's (Reflect.ownKeys, Object.keys, for-in, Object.entries, Object.assign, spread,
//! JSON.stringify, Object.getOwnPropertyDescriptors and a Proxy whose target is the collection), HTML's
//! structuredClone and the inspector's Runtime.getProperties.
//!
//! The file shares tests/v8's process and makes its own agent per test.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const dom = @import("dom");
const test_process = @import("test_process.zig");

const Host = struct {
    fn window(r: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
        return interfaces.Window.init(testing.allocator, r) catch null;
    }
};

fn report(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

/// A realm with an HTML document, in an agent of the test's own, the helpers below run in it.
const Page = struct {
    own_runtime: test_process.OwnRuntime,
    browser: *runtime.BrowserScope,
    agent: *engine.Agent,
    realm: runtime.Context,

    fn make() !Page {
        test_process.start();
        const own_runtime = test_process.OwnRuntime.begin(testing.allocator);
        errdefer own_runtime.end();
        const browser = try testing.allocator.create(runtime.BrowserScope);
        errdefer testing.allocator.destroy(browser);
        browser.* = runtime.BrowserScope.init(testing.allocator);
        errdefer browser.deinit();
        const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .allocator = testing.allocator });
        errdefer engine.destroyAgent(agent);
        const realm = try engine.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = testing.allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://example.test",
            .browser_scope = browser,
            .create_global_object = Host.window,
        });
        const record = realm.getRealm() orelse return error.NoWindow;
        const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return error.NoWindow));
        const document = try interfaces.Document.init(testing.allocator, realm);
        try dom.document_internals.setDocumentType(document, .html);
        dom.window_globals.setDocument(window, document);
        dom.document_browsing_context.setWindow(document, window);
        const page: Page = .{ .own_runtime = own_runtime, .browser = browser, .agent = agent, .realm = realm };
        try page.expectOk(helpers);
        return page;
    }

    fn end(self: *Page) void {
        engine.destroyWindowRealm(self.realm, .global_detached);
        engine.destroyAgent(self.agent);
        self.browser.deinit();
        testing.allocator.destroy(self.browser);
        self.own_runtime.end();
    }

    fn expectOk(self: *const Page, source: []const u8) !void {
        const answer = try engine.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = report });
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings("ok", answer);
    }
};

/// `readers(list, want)` reads the keys of `list` in every way and answers what was wrong, "" for nothing.
/// `want`: `indices` how many; `names` its supported property names in order; `own` and `hidden` its own
/// enumerable and non-enumerable string keys, `symbols` its own symbols.
const helpers =
    \\document.appendChild(document.createElement('html'));
    \\globalThis.make = (tag, attributes = {}, ...children) => {
    \\  const e = document.createElement(tag);
    \\  for (const name in attributes) e.setAttribute(name, attributes[name]);
    \\  e.append(...children);
    \\  return e;
    \\};
    \\globalThis.show = keys => keys.map(String).join(' ');
    \\globalThis.dress = list => {
    \\  const symbol = Symbol('s');
    \\  list.own = 'mine';
    \\  list[symbol] = 'by symbol';
    \\  Object.defineProperty(list, 'hidden', { value: 'not listed', configurable: true });
    \\  list.last = 'mine too';
    \\  return symbol;
    \\};
    \\globalThis.readers = (list, want) => {
    \\  const failures = [];
    \\  const same = (name, got, expected) => { if (show(got) !== show(expected)) failures.push(name + ': [' + show(got) + '] is not [' + show(expected) + ']'); };
    \\  const indices = Array.from({ length: want.indices }, (_, i) => String(i));
    \\  const strings = [...indices, ...want.names, ...want.strings];
    \\  const listed = [...indices, ...want.strings.filter(k => !want.hidden.includes(k))];
    \\  const all = [...strings, ...want.symbols];
    \\  same('Reflect.ownKeys', Reflect.ownKeys(list), all);
    \\  same('Object.getOwnPropertyNames', Object.getOwnPropertyNames(list), strings);
    \\  same('Object.getOwnPropertySymbols', Object.getOwnPropertySymbols(list), want.symbols);
    \\  same('Object.keys', Object.keys(list), listed);
    \\  const seen = [];
    \\  for (const key in list) seen.push(key);
    \\  same('for-in', seen.slice(0, listed.length), listed);
    \\  same('for-in twice or hidden', seen.filter((k, i) => seen.indexOf(k) !== i || want.names.includes(k) || want.hidden.includes(k)), []);
    \\  const heir = Object.create(list), inherited = [];
    \\  heir.first = 1;
    \\  for (const key in heir) inherited.push(key);
    \\  same('for-in of an heir', inherited.slice(0, listed.length + 1), ['first', ...listed]);
    \\  same('Object.entries', Object.entries(list).map(([k, v]) => k + (v === list[k])), listed.map(k => k + 'true'));
    \\  same('Object.values', Object.values(list).map((v, i) => v === list[listed[i]]), listed.map(() => true));
    \\  same('Object.assign', Reflect.ownKeys(Object.assign({}, list)), [...listed, ...want.symbols]);
    \\  same('spread', Reflect.ownKeys({ ...list }), [...listed, ...want.symbols]);
    \\  const { ...rest } = list;
    \\  same('rest', Reflect.ownKeys(rest), [...listed, ...want.symbols]);
    \\  same('JSON.stringify', Object.keys(JSON.parse(JSON.stringify(list))), listed);
    \\  same('JSON.stringify inside', Object.keys(JSON.parse(JSON.stringify({ list, again: list })).again), listed);
    \\  const descriptors = Object.getOwnPropertyDescriptors(list);
    \\  same('Object.getOwnPropertyDescriptors', Reflect.ownKeys(descriptors), all);
    \\  for (const key of all) {
    \\    const d = descriptors[key];
    \\    if (d.value !== list[key]) failures.push('the descriptor of ' + String(key) + ' has another value');
    \\    if (d.enumerable !== (listed.includes(key) || want.symbols.includes(key))) failures.push('enumerable of ' + String(key) + ' is ' + d.enumerable);
    \\  }
    \\  let thrown = 'nothing';
    \\  try { structuredClone(list); } catch (e) { thrown = e.name; }
    \\  same('structuredClone', [thrown], ['DataCloneError']);
    \\  same('structuredClone of an heir', Reflect.ownKeys(structuredClone(heir)), ['first']);
    \\  const proxy = new Proxy(list, {});
    \\  same('ownKeys of a Proxy', Reflect.ownKeys(proxy), all);
    \\  same('Object.keys of a Proxy', Object.keys(proxy), listed);
    \\  same('spread of a Proxy', Reflect.ownKeys({ ...proxy }), [...listed, ...want.symbols]);
    \\  same('a Proxy with the trap', Reflect.ownKeys(new Proxy(list, { ownKeys: target => Reflect.ownKeys(target) })), all);
    \\  const through = [];
    \\  for (const key in proxy) through.push(key);
    \\  same('for-in of a Proxy', through.slice(0, listed.length), listed);
    \\  return failures.join('; ');
    \\};
    \\'ok'
;

test "a collection's names come after its indices and before script's own properties, for every reader of keys" {
    var page = try Page.make();
    defer page.end();
    try page.expectOk(
        \\(() => {
        \\  const failures = [];
        \\  const kinds = {
        \\    children: () => [make('div', {}, make('p', { id: 'a' }), make('p', { id: 'b' })).children, 2, ['a', 'b']],
        \\    getElementsByTagName: () => [make('div', {}, make('p', { id: 'a' }), make('p')).getElementsByTagName('p'), 2, ['a']],
        \\    attributes: () => [make('div', { id: 'foo', class: 'bar' }).attributes, 2, ['id', 'class']],
        \\    elements: () => [make('form', {}, make('input', { name: 'q' }), make('input', { id: 'r' })).elements, 2, ['q', 'r']],
        \\    options: () => [make('select', {}, make('option', { id: 'one' }), make('option', { id: 'two' })).options, 2, ['one', 'two']],
        \\  };
        \\  for (const kind in kinds) {
        \\    let [list, indices, names] = kinds[kind]();
        \\    let wrong = readers(list, { indices, names, strings: [], hidden: [], symbols: [] });
        \\    if (wrong) failures.push(kind + ' with nothing of its own - ' + wrong);
        \\    const symbol = dress(list);
        \\    const want = { indices, names, strings: ['own', 'hidden', 'last'], hidden: ['hidden'], symbols: [symbol] };
        \\    wrong = readers(list, want);
        \\    if (wrong) failures.push(kind + ' - ' + wrong);
        \\    wrong = readers(list, want);
        \\    if (wrong) failures.push(kind + ' read again - ' + wrong);
        \\  }
        \\  return failures.join('\n') || 'ok';
        \\})()
    );
}

test "a collection with a symbol alone, with one property deleted again, and with many of them" {
    var page = try Page.make();
    defer page.end();
    try page.expectOk(
        \\(() => {
        \\  const failures = [];
        \\  const fresh = () => make('div', {}, make('p', { id: 'a' }), make('p', { id: 'b' })).children;
        \\  const check = (name, list, want) => { const wrong = readers(list, { indices: 2, names: ['a', 'b'], strings: [], hidden: [], symbols: [], ...want }); if (wrong) failures.push(name + ' - ' + wrong); };
        \\  let list = fresh();
        \\  const symbol = Symbol('only');
        \\  list[symbol] = 1;
        \\  check('a symbol alone', list, { symbols: [symbol] });
        \\  list = fresh();
        \\  list.own = 1;
        \\  delete list.own;
        \\  check('deleted again', list, {});
        \\  list = fresh();
        \\  // Past V8's fast properties: a dictionary's keys are collected by another function.
        \\  const many = Array.from({ length: 2000 }, (_, i) => 'k' + i);
        \\  for (const key of many) list[key] = 1;
        \\  check('many', list, { strings: many });
        \\  return failures.join('\n') || 'ok';
        \\})()
    );
}

test "a collection with no index lists script's own properties alone, and is no worse for the one read before it" {
    // The names go into the indexed list only behind an index: with none, V8 would ask about a name first.
    var page = try Page.make();
    defer page.end();
    try page.expectOk(
        \\(() => {
        \\  const failures = [];
        \\  const check = (name, list, want) => { const wrong = readers(list, { indices: 0, names: [], strings: [], hidden: [], symbols: [], ...want }); if (wrong) failures.push(name + ' - ' + wrong); };
        \\  check('children, nothing', make('div').children, {});
        \\  check('attributes, nothing', make('div').attributes, {});
        \\  for (const list of [make('div').children, make('div').attributes, make('form').elements, make('select').options]) {
        \\    const full = make('div', {}, make('p', { id: 'a' })).children;
        \\    full.own = 1;
        \\    Reflect.ownKeys(full);
        \\    const symbol = dress(list);
        \\    check(list.constructor.name, list, { strings: ['own', 'hidden', 'last'], hidden: ['hidden'], symbols: [symbol] });
        \\    // A read of the keys leaves nothing behind for the next question about an index.
        \\    if (!(0 in full) || 0 in list) failures.push('0 in list');
        \\    if (show(Object.keys(full)) !== '0 own') failures.push('Object.keys after ' + show(Object.keys(full)));
        \\  }
        \\  return failures.join('\n') || 'ok';
        \\})()
    );
}

test "a script property a supported name later covers is listed once, as the name" {
    // WebIDL 3.9.6 step 3 lists a VISIBLE name, and an own property hides a name (3.9.7 step 3, no
    // [LegacyOverrideBuiltIns]): `a` set before an element of that id came is script's property still.
    var page = try Page.make();
    defer page.end();
    try page.expectOk(
        \\(() => {
        \\  const parent = make('div', {}, make('p', { id: 'b' }));
        \\  const list = parent.children;
        \\  list.a = 'mine';
        \\  list.z = 'mine';
        \\  parent.append(make('p', { id: 'a' }), make('p', { id: 'length' }));
        \\  if (list.a !== 'mine') return 'a is ' + list.a;
        \\  // "length" is the prototype's: not visible either.
        \\  return readers(list, { indices: 3, names: ['b'], strings: ['a', 'z'], hidden: [], symbols: [] }) || 'ok';
        \\})()
    );
}

test "a name that is a number is listed once, and not at all where it is an index of the collection" {
    // WebIDL 3.9.6 step 3 lists the visible names, and an index of the collection is an own property of it, which hides a name
    // (3.9.7 step 2). V8 takes a name that is an array index for a number in the indexed enumerator's answer, and for a string
    // in the named one's: two keys of the one name (GitHub #966). Chrome 160 lists "7" once and "0" twice.
    var page = try Page.make();
    defer page.end();
    try page.expectOk(
        \\(() => {
        \\  const failures = [], box = make('div');
        \\  // An attribute with such a name is the parser's to make.
        \\  box.innerHTML = '<p id=d 7=x a=y 0=z 07=v 4294967294=t 4294967295=u></p>';
        \\  const paragraphs = ids => make('div', {}, ...ids.map(id => make('p', { id }))).children;
        \\  const kinds = {
        \\    attributes: [box.firstChild.attributes, 7, ['id', '7', 'a', '07', '4294967294', '4294967295']],
        \\    children: [paragraphs(['7', 'a', '0', '07', '2']), 5, ['7', 'a', '07']],
        \\    // A text with half a surrogate pair sends the names the other way.
        \\    'half a pair': [paragraphs(['7', '\ud800', '0', '2']), 4, ['7', '\ud800']],
        \\    'one index alone': [paragraphs(['0']), 1, []],
        \\    'one name alone': [paragraphs(['1']), 1, ['1']],
        \\    elements: [make('form', {}, make('input', { name: '9' }), make('input', { id: '1' })).elements, 2, ['9']],
        \\    options: [make('select', {}, make('option', { id: '5' })).options, 1, ['5']],
        \\  };
        \\  for (const kind in kinds) {
        \\    const [list, count, names] = kinds[kind], indices = Array.from({ length: count }, (_, i) => String(i));
        \\    const check = (own, symbols) => {
        \\      const same = (what, got, want) => { if (show(got) !== show(want)) failures.push(kind + ', ' + what + ': [' + show(got) + '] is not [' + show(want) + ']'); };
        \\      const seen = [];
        \\      for (const key in list) seen.push(key);
        \\      same('Reflect.ownKeys', Reflect.ownKeys(list), [...indices, ...names, ...own, ...symbols]);
        \\      same('Object.getOwnPropertyNames', Object.getOwnPropertyNames(list), [...indices, ...names, ...own]);
        \\      same('Object.keys', Object.keys(list), [...indices, ...own.filter(k => k !== 'hidden')]);
        \\      same('for-in', seen.filter(k => !(k in Object.getPrototypeOf(list))), [...indices, ...own.filter(k => k !== 'hidden')]);
        \\      same('ownKeys of a Proxy', Reflect.ownKeys(new Proxy(list, {})), [...indices, ...names, ...own, ...symbols]);
        \\    };
        \\    check([], []);
        \\    const symbol = dress(list);
        \\    check(['own', 'hidden', 'last'], [symbol]);
        \\    // A read of another collection between two of this one.
        \\    Object.keys(kinds.children[0]);
        \\    check(['own', 'hidden', 'last'], [symbol]);
        \\  }
        \\  return failures.join('\n') || 'ok';
        \\})()
    );
}

/// What a session's channel received, in order.
const Received = struct {
    messages: std.ArrayListUnmanaged([]u8) = .empty,

    fn send(host: ?*anyopaque, message: []const u8) void {
        const self: *Received = @ptrCast(@alignCast(host.?));
        const copy = testing.allocator.dupe(u8, message) catch return;
        self.messages.append(testing.allocator, copy) catch testing.allocator.free(copy);
    }

    fn deinit(self: *Received) void {
        for (self.messages.items) |m| testing.allocator.free(m);
        self.messages.deinit(testing.allocator);
    }

    /// The answer to the command `id`.
    fn answer(self: *const Received, comptime id: []const u8) ![]const u8 {
        for (self.messages.items) |m| if (std.mem.startsWith(u8, m, "{\"id\":" ++ id ++ ",")) return m;
        std.debug.print("no answer to {s}\n", .{id});
        return error.NoAnswer;
    }
};

fn inspected() !void {
    var page = try Page.make();
    defer page.end();
    var received: Received = .{};
    defer received.deinit();
    const session = try engine.inspectorConnect(page.agent, 1, .{ .context = &received, .send = Received.send });
    defer engine.inspectorDisconnect(session);
    _ = try engine.inspectorContextCreated(&.{ .realm = page.realm, .group = 1, .origin = "https://example.test", .aux_data = "{\"isDefault\":true}", .is_default = true });

    try page.expectOk("globalThis.list = make('div', {}, make('p', { id: 'a' }), make('p', { id: 'b' })).children; dress(list); 'ok'");
    engine.inspectorDispatch(session, "{\"id\":2,\"method\":\"Runtime.evaluate\",\"params\":{\"expression\":\"list\"}}");
    const evaluated = try received.answer("2");
    const field = "\"objectId\":\"";
    const at = (std.mem.indexOf(u8, evaluated, field) orelse return error.NoObject) + field.len;
    const object_id = evaluated[at..][0 .. std.mem.indexOfScalar(u8, evaluated[at..], '"') orelse return error.NoObject];

    var command: [512]u8 = undefined;
    engine.inspectorDispatch(session, try std.fmt.bufPrint(&command, "{{\"id\":3,\"method\":\"Runtime.getProperties\",\"params\":{{\"objectId\":\"{s}\",\"ownProperties\":true}}}}", .{object_id}));
    const properties = try received.answer("3");
    // Each key once, whatever order V8's debug::PropertyIterator goes in.
    for ([_][]const u8{ "0", "1", "a", "b", "own", "hidden", "last", "Symbol(s)" }) |key| {
        var needle: [64]u8 = undefined;
        const name = try std.fmt.bufPrint(&needle, "\"name\":\"{s}\"", .{key});
        testing.expectEqual(@as(usize, 1), std.mem.count(u8, properties, name)) catch |err| {
            std.debug.print("{s} in {s}\n", .{ name, properties });
            return err;
        };
    }
    // And a preview, which reads the keys with a filter of its own.
    engine.inspectorDispatch(session, "{\"id\":4,\"method\":\"Runtime.evaluate\",\"params\":{\"expression\":\"list\",\"generatePreview\":true}}");
    const preview = try received.answer("4");
    try testing.expect(std.mem.indexOf(u8, preview, "\"preview\"") != null);
}

test "the inspector's Runtime.getProperties lists each key once" {
    if (engine.capabilities.inspector_protocol == .unsupported) return error.SkipZigTest;
    try inspected();
}
