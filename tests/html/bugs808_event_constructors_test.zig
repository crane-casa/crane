//! DOM 2.4, "constructing events", for every event interface that the global
//! exposes (GitHub #808): the object has the type it was given, is not
//! trusted, and reaches a listener. Seventeen constructors did nothing: the
//! event had no type, and dispatchEvent() of it threw.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn everyConstructor() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const isEvent = v => typeof v === 'function' && v.prototype && (v === Event || v.prototype instanceof Event);
        \\const names = Object.getOwnPropertyNames(globalThis).filter(n => /Event$/.test(n) && isEvent(globalThis[n])).sort();
        \\const wrong = [], wanting = [], none = [];
        \\let made = 0;
        \\for (const name of names) {
        \\  let e;
        \\  // What wants a dictionary, or has no constructor at all, throws a TypeError here.
        \\  try { e = new globalThis[name]('x'); } catch (error) { (/^Illegal constructor/.test(error.message) ? none : wanting).push(name); continue; }
        \\  made++;
        \\  const faults = [];
        \\  if (e.type !== 'x') faults.push('type ' + JSON.stringify(e.type));
        \\  if (e.isTrusted !== false) faults.push('isTrusted ' + e.isTrusted);
        \\  if (!(e.timeStamp > 0)) faults.push('timeStamp ' + e.timeStamp);
        \\  if (e.bubbles || e.cancelable || e.composed) faults.push('flags');
        \\  let heard = null;
        \\  const target = new EventTarget();
        \\  target.addEventListener('x', got => heard = got);
        \\  try { target.dispatchEvent(e); } catch (error) { faults.push('dispatch: ' + error.name); }
        \\  if (heard !== e) faults.push('no listener heard it');
        \\  if (faults.length) wrong.push(name + ': ' + faults.join(', '));
        \\}
        \\// Short, because the launcher prints only the end of a long failure.
        \\const list = (what, of) => what + ' ' + of.length + ': ' + of.join(' ');
        \\globalThis.report = [names.length + ' event interfaces, ' + made + ' made with a type alone', list('NO CONSTRUCTOR', none), list('WANTS A DICTIONARY', wanting), list('WRONG', wrong.map(w => w.split(':')[0])), 'the first: ' + (wrong[0] || 'none')].join('\n');
    );
    const text = try page.evaluate("report");
    defer std.testing.allocator.free(text);
    if (std.mem.indexOf(u8, text, "\nWRONG 0: \n") == null) {
        std.debug.print("{s}\n", .{text});
        return error.EventConstructorDoesNothing;
    }
}

test "every event interface the global exposes makes an event of the type it is given, which reaches a listener" {
    try helpers.onFreshThread(everyConstructor);
}
