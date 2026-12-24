//! Which interface prototype objects take another prototype (GitHub #1099). Web IDL 3.7.3 makes one an ordinary object, unless its interface
//! is on the prototype chain of a global object: those refuse, as the global does (3.8), a window's named properties object (3.7.4) and
//! %Object.prototype%. The values are those of Chrome 159, Firefox 161 and Safari 27.3 but where a case says.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// takes(names): for each name whether that object takes a prototype between it and its own, which is taken out again; chain(): what is on
/// the global's prototype chain. In a page, in a frame of it, whose element has the id `inner`, and in a worker.
const script =
    \\const source = `globalThis.takes = names => names.split(' ').map(name => {
    \\  const object = name === 'global' ? globalThis : name === 'names' ? Object.getPrototypeOf(Window.prototype) : globalThis[name].prototype, own = Object.getPrototypeOf(object);
    \\  const took = Reflect.setPrototypeOf(object, Object.create(own)); if (took) Reflect.setPrototypeOf(object, own);
    \\  return Object.getPrototypeOf(object) !== own ? 'changed' : took;
    \\}).join(' ');
    \\globalThis.chain = () => { const names = []; for (let o = Object.getPrototypeOf(globalThis); o; o = Object.getPrototypeOf(o)) names.push(Object.hasOwn(o, 'constructor') ? o.constructor.name : o[Symbol.toStringTag]); return names.join(' '); };`;
    \\(0, eval)(source); document.body.innerHTML = '<p id=outer>a</p><iframe></iframe>'; globalThis.frame = document.querySelector('iframe').contentWindow; frame.eval(source); frame.document.body.innerHTML = '<b id=inner>b</b>';
    \\globalThis.inWorker = {}; let answers = 0; const worker = new Worker(URL.createObjectURL(new Blob([source + 'onmessage = e => postMessage([e.data, e.data ? takes(e.data) : chain()])'], { type: 'text/javascript' })));
    \\worker.onmessage = e => { inWorker[e.data[0]] = e.data[1]; if (++answers === 3) worker.terminate(); }; for (const names of ['', 'global DedicatedWorkerGlobalScope WorkerGlobalScope EventTarget Object', 'Event Blob Headers URL DOMException WorkerLocation MessagePort']) worker.postMessage(names);
    \\globalThis.between = (type, parent, run) => { const own = Object.getPrototypeOf(type), put = Object.create(own, { note: { get() { return `${this.localName}!`; }, configurable: true } }); Object.setPrototypeOf(type, put); const during = run(); Object.setPrototypeOf(type, own); return [...during, '|', ...run()].join(' '); };
    \\globalThis.names = Object.getPrototypeOf(Window.prototype); globalThis.innerNames = frame.Object.getPrototypeOf(frame.Window.prototype);
;

const Case = struct { []const u8, []const u8 };
const cases = [_]Case{
    .{ "takes('global Window names EventTarget Object')", "false false false false false" },
    .{ "frame.takes('global Window names EventTarget Object')", "false false false false false" },
    .{ "inWorker['global DedicatedWorkerGlobalScope WorkerGlobalScope EventTarget Object']", "false false false false false" },
    .{ "takes('Event MouseEvent CustomEvent Node Element HTMLElement HTMLDivElement Document NodeList NamedNodeMap')", "true true true true true true true true true true" },
    // Chrome 159 has Location.prototype refuse.
    .{ "takes('DOMMatrix DOMRect Headers URL Blob DOMException History Navigator Location CSSStyleDeclaration MessagePort')", "true true true true true true true true true true true" },
    .{ "frame.takes('Event Node HTMLElement DOMException')", "true true true true" },
    .{ "inWorker['Event Blob Headers URL DOMException WorkerLocation MessagePort']", "true true true true true true true" },
    .{ "[chain(), frame.chain(), inWorker['']].join(' / ')", "Window WindowProperties EventTarget Object / Window WindowProperties EventTarget Object / DedicatedWorkerGlobalScope WorkerGlobalScope EventTarget Object" },
    // An object between two prototypes: its member is found on what is below, and on nothing once it is taken out.
    .{ "between(HTMLElement.prototype, 0, () => [document.body.note, document.createElement('i').note, 'note' in document, document.body.nodeType, document.body.id, document.body instanceof Element])", "body! i! false 1  true |   false 1  true" },
    .{ "between(Element.prototype, 0, () => [document.body.note, document.createElementNS('u', 'v').note, 'note' in document.createTextNode(''), document.body.firstChild.textContent])", "body! v! false a |   false a" },
    .{ "between(Event.prototype, 0, () => ['note' in new Event('x'), 'note' in new MouseEvent('x'), new MouseEvent('x').type, 'note' in document])", "true true x false | false false x false" },
    // The named properties object: the names of its window's elements, and of its own @@toStringTag alone.
    .{ "[String(names), names.outer === document.getElementById('outer'), 'outer' in names, outer.id, Reflect.ownKeys(names).map(String), names.constructor === EventTarget, Object.getPrototypeOf(names) === EventTarget.prototype].join(' ')", "[object WindowProperties] true true outer Symbol(Symbol.toStringTag) true true" },
    .{ "[innerNames === names, 'outer' in innerNames, innerNames.inner.localName, frame.inner.id, 'inner' in window, frame.Reflect.ownKeys(innerNames).length, frame.Object.getPrototypeOf(innerNames) === frame.EventTarget.prototype].join(' ')", "false false b inner false 1 true" },
    // Chrome 159 has two constants on Window.prototype too.
    .{ "[Object.getPrototypeOf(window) === Window.prototype, Object.getPrototypeOf(Window) === EventTarget, Object.getOwnPropertyNames(Window.prototype), window instanceof EventTarget, frame instanceof frame.EventTarget].join(' ')", "true true constructor true true" },
};

fn prototypes() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.settle();
    var failures: usize = 0;
    for (cases) |case| {
        const got = try page.evaluate(case[0]);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, case[1], got)) continue;
        failures += 1;
        std.debug.print("\n{s}\n  expected {s}\n  got      {s}\n", .{ case[0], case[1], got });
    }
    try testing.expectEqual(@as(usize, 0), failures);
}

test "an interface's prototype object takes another prototype, but for those of a global object's chain (GitHub #1099)" {
    try helpers.onFreshThread(prototypes);
}
