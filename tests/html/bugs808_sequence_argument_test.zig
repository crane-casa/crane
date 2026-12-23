//! A sequence argument, element by element (WebIDL 3.2.21.1): each is converted to its type before the iterator is asked for the next,
//! so the one that is refused is the last one that script gives (GitHub #607). And its @@iterator is got once, by the overload
//! resolution that looks for it (3.6, steps 12.10 and 14; GitHub #608).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

/// `given(items)` is an iterable of `items` that counts what is asked of it.
const setup =
    \\globalThis.given = items => ({ steps: 0, gets: 0, get [Symbol.iterator]() { this.gets++; const all = this; return () => { const inner = items[Symbol.iterator](); return { next() { all.steps++; return inner.next(); } }; }; } });
    \\globalThis.port = new MessageChannel().port1;
    \\globalThis.calls = {
    \\  'MessagePort.postMessage': o => port.postMessage(1, o),
    \\  'MessagePort.postMessage, options': o => port.postMessage(1, { transfer: o }),
    \\  'Window.postMessage': o => postMessage(1, '*', o),
    \\  'Window.postMessage, options': o => postMessage(1, { transfer: o }),
    \\  'structuredClone': o => structuredClone(1, { transfer: o }),
    \\};
    \\globalThis.answers = list => Object.keys(calls).map(name => { const o = given(list()); let said = 'taken'; try { calls[name](o); } catch (e) { said = e.name; } return `${name}: ${said}, ${o.gets} iterator, ${o.steps} steps`; }).join('\n');
;

fn elements() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    const refused = try page.evaluate("answers(() => [new ArrayBuffer(1), 1, new ArrayBuffer(1), new ArrayBuffer(1)])");
    defer testing.allocator.free(refused);
    try testing.expectEqualStrings(
        \\MessagePort.postMessage: TypeError, 1 iterator, 2 steps
        \\MessagePort.postMessage, options: TypeError, 1 iterator, 2 steps
        \\Window.postMessage: TypeError, 1 iterator, 2 steps
        \\Window.postMessage, options: TypeError, 1 iterator, 2 steps
        \\structuredClone: TypeError, 1 iterator, 2 steps
    , refused);
    // A Symbol is no object either, and what is thrown between two elements is thrown.
    const symbol = try page.evaluate("answers(() => [Symbol('s'), {}])");
    defer testing.allocator.free(symbol);
    try testing.expect(std.mem.indexOf(u8, symbol, "MessagePort.postMessage: TypeError, 1 iterator, 1 steps\n") != null);
    const taken = try page.evaluate("answers(() => [new ArrayBuffer(1), new ArrayBuffer(1)])");
    defer testing.allocator.free(taken);
    try testing.expectEqualStrings(
        \\MessagePort.postMessage: taken, 1 iterator, 3 steps
        \\MessagePort.postMessage, options: taken, 1 iterator, 3 steps
        \\Window.postMessage: taken, 1 iterator, 3 steps
        \\Window.postMessage, options: taken, 1 iterator, 3 steps
        \\structuredClone: taken, 1 iterator, 3 steps
    , taken);
}

test "a sequence argument's element that is no object is refused before the next one is asked for, and its iterator is got once (GitHub #607, #608)" {
    try helpers.onFreshThread(elements);
}

fn theMethodThatWasFound() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    // The second get would answer another method, which nobody asks for.
    const got = try page.evaluate(
        \\(() => { const log = []; let gets = 0;
        \\const transfer = { get [Symbol.iterator]() { gets++; const mine = gets; return function () { log.push('method ' + mine + (this === transfer ? '' : ', another this')); return [][Symbol.iterator](); }; } };
        \\port.postMessage(1, transfer); postMessage(1, '*', transfer);
        \\// An @@iterator that is null or undefined is no sequence, one that cannot be called is refused.
        \\for (const method of [undefined, null, 5]) { const o = { [Symbol.iterator]: method, transfer: [] }; try { port.postMessage(1, o); log.push('options'); } catch (e) { log.push(e.name); } }
        \\return log.join(' | ') + ' of ' + gets; })()
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("method 1 | method 2 | options | options | TypeError of 2", got);
}

test "the overload that takes a sequence iterates by the method that chose it (GitHub #608)" {
    try helpers.onFreshThread(theMethodThatWasFound);
}
