//! What an `any` argument is on the other side of the binding (GitHub #652): every kind of JavaScript value goes through a platform object
//! and comes back as it was, through a stream (enqueue(any), read()'s value) and through a promise (cancel(any)'s reason).

const protocol = @import("engine");
const rounds_lib = @import("handle_rounds.zig");

test "every kind of value passes through an any argument as it is" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-any-kind.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm,
        \\globalThis.told = [];
        \\globalThis.object = { a: 1 }; globalThis.symbol = Symbol('s'); globalThis.values = [
        \\  undefined, null, true, false, 0, -0, 1, -1, 1.5, NaN, Infinity, -Infinity, 2 ** 31, 2 ** 53, 5e-324,
        \\  '', 'text', '\u00e9', '\ud83d\ude00', '\ud800', 'x'.repeat(1000), 10n, symbol, object, new Number(1), new String('s'), new Boolean(false), () => {}, [1], document,
        \\];
        \\(async () => {
        \\  let controller; const reader = new ReadableStream({ start(c) { controller = c; } }).getReader();
        \\  for (const [i, value] of values.entries()) {
        \\    controller.enqueue(value);
        \\    const back = (await reader.read()).value;
        \\    if (!Object.is(back, value)) told.push('chunk ' + i + ' ' + typeof value + ' came back as ' + typeof back + ' ' + String(back));
        \\    let reason = 'none'; await new ReadableStream({ cancel(r) { reason = r; } }).cancel(value);
        \\    if (!Object.is(reason, value)) told.push('reason ' + i + ' ' + typeof value + ' came as ' + typeof reason + ' ' + String(reason));
        \\  }
        \\  told.push('done ' + values.length);
        \\})(); 'ok'
    , "ok");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "told.join('; ')", "done 30");
}
