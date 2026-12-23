//! When text(), json(), arrayBuffer(), bytes(), blob() and formData() settle
//! (lane str652, GitHub #772): in a fetch task of the object's global.
//!
//! Fetch "fully read a body" steps 2-3 queue a fetch task for the steps that
//! resolve or reject the method's promise, whatever the body is made of;
//! "consume body" step 5 runs them at once for a null body, and step 1's
//! rejection is the call's own. Blink posts a task (core/fetch/body.cc
//! BodyConsumerBase::ResolveLater), Gecko dispatches one to begin the read
//! (dom/base/BodyConsumer.cpp), and WebKit settles a body in memory inside
//! the call (FetchBody::consumeText). Crane settled three microtasks after
//! the call for a body in memory, an accident of its read loop.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const probe = @import("refcount_probe.zig");
const Page = probe.Page;

/// Run the loop until script sets `done`.
fn finish(page: Page) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("String(globalThis.done === true)")) {
        _ = try page.browser.runEventLoopBlocking(5);
        const done = try page.evaluate("String(globalThis.done === true)");
        defer testing.allocator.free(done);
        if (std.mem.eql(u8, done, "true")) return;
    }
    return error.NeverDone;
}

/// Each read beside a microtask, a chain of 64 turns and a message, all
/// queued in the script that calls the method: the log of what ran, in order.
fn orders() !void {
    const page = try Page.open("");
    defer page.close();
    try page.run(
        \\globalThis.out = [];
        \\const order = async (make) => {
        \\  const log = [], { port1, port2 } = new MessageChannel();
        \\  const posted = new Promise((end) => { port1.onmessage = () => { log.push('posted'); end(); }; });
        \\  queueMicrotask(() => log.push('microtask'));
        \\  (async () => { for (let i = 0; i < 64; i++) await null; log.push('chain'); })();
        \\  const read = make().then((v) => log.push('read ' + (v.byteLength ?? v.size ?? v)), (e) => log.push('refused ' + e.name));
        \\  port2.postMessage(0);
        \\  await Promise.all([read, posted]);
        \\  port1.close();
        \\  // Which of two task sources goes first is the user agent's choice.
        \\  return log.filter((entry) => entry !== 'posted').join(', ');
        \\};
        \\const stream = (start) => new Response(new ReadableStream({ start }));
        \\const form = new URLSearchParams('a=1');
        \\const cases = {
        \\  text: () => new Response('abc').text(),
        \\  json: () => new Response('12').json(),
        \\  arrayBuffer: () => new Response('abc').arrayBuffer(),
        \\  bytes: () => new Response('abc').bytes(),
        \\  blob: () => new Response('abc').blob(),
        \\  formData: () => new Response(form).formData().then((data) => data.get('a')),
        \\  empty: () => new Response('').text(),
        \\  request: () => new Request('http://a.example/', { method: 'POST', body: 'abc' }).text(),
        \\  'file parts': () => new Response(new Blob(['ab', 'c'])).text(),
        \\  stream: () => stream((c) => { c.enqueue(new Uint8Array([97])); c.enqueue(new Uint8Array([98])); c.close(); }).text(),
        \\  'closed stream': () => stream((c) => c.close()).text(),
        \\  'bad json': () => new Response('{').json(),
        \\  'bad form': () => new Response('abc').formData(),
        \\  'errored stream': () => stream((c) => c.error(new RangeError('gone'))).text(),
        \\  'bad chunk': () => stream((c) => c.enqueue('abc')).text(),
        \\  'null body': () => new Response().text(),
        \\  'null body, bad json': () => new Response().json(),
        \\  used: () => { const r = new Response('abc'); r.text(); return r.text(); },
        \\};
        \\(async () => { for (const name in cases) out.push(name + ': ' + await order(cases[name])); globalThis.done = true; })();
    );
    try finish(page);
    try page.expect("out.join('\\n')",
        \\text: microtask, chain, read abc
        \\json: microtask, chain, read 12
        \\arrayBuffer: microtask, chain, read 3
        \\bytes: microtask, chain, read 3
        \\blob: microtask, chain, read 3
        \\formData: microtask, chain, read 1
        \\empty: microtask, chain, read 
        \\request: microtask, chain, read abc
        \\file parts: microtask, chain, read abc
        \\stream: microtask, chain, read ab
        \\closed stream: microtask, chain, read 
        \\bad json: microtask, chain, refused SyntaxError
        \\bad form: microtask, chain, refused TypeError
        \\errored stream: microtask, chain, refused RangeError
        \\bad chunk: microtask, chain, refused TypeError
        \\null body: microtask, read , chain
        \\null body, bad json: microtask, refused SyntaxError, chain
        \\used: microtask, refused TypeError, chain
    );
}

test "a body read settles in a fetch task, and a null body's in the call" {
    try probe.onFreshThread(orders);
}

/// A task for each read, in the order of the calls: what the first one's
/// reaction starts in microtasks is over before the second one settles.
fn oneTaskEach() !void {
    const page = try Page.open("");
    defer page.close();
    try page.run(
        \\globalThis.log = [];
        \\const chain = async (name) => { log.push(name); for (let i = 0; i < 64; i++) await null; log.push(name + ' chain'); };
        \\Promise.all([
        \\  new Response('1').text().then(() => chain('first')),
        \\  new Response('{').json().catch(() => chain('second')),
        \\  new Response('3').arrayBuffer().then(() => chain('third')),
        \\]).then(() => { globalThis.done = true; });
        \\log.push('called');
    );
    try finish(page);
    try page.expect("log.join(', ')", "called, first, first chain, second, second chain, third, third chain");
}

test "each body read settles in a task of its own, in the order of the calls" {
    try probe.onFreshThread(oneTaskEach);
}

/// The task is the object's relevant global's, and an answer: it runs though
/// the frame is gone, and gives an error of the frame's realm too (GitHub
/// #156, docs/deviations.md; before, it was dropped with the frame, as HTML
/// has it). A page closed with reads waiting frees them.
fn endedRealms() !void {
    const page = try Page.open("<iframe></iframe>");
    defer page.close();
    try page.run(
        \\const frame = document.querySelector('iframe'), inner = frame.contentWindow;
        \\globalThis.log = [];
        \\const tell = (name) => [(v) => log.push(name + ' ' + v), (e) => log.push(name + ' ' + e.name)];
        \\const errored = new inner.ReadableStream({ start(c) { c.error(new inner.Error('gone')); } });
        \\new inner.Response('abc').text().then(...tell('frame text'));
        \\new inner.Response(errored).text().then(...tell('frame errored'));
        \\// Borrowed: the task is the object's global's, not the function's, so a page that is left has its own.
        \\inner.Response.prototype.text.call(new Response('abc')).then(...tell('borrowed'));
        \\Response.prototype.text.call(new inner.Response('abc')).then(...tell('frame borrowed'));
        \\frame.remove();
        \\setTimeout(() => { globalThis.done = true; }, 5);
    );
    try finish(page);
    try page.expect("log.join(', ')", "frame text abc, frame errored Error, borrowed abc, frame borrowed abc");
    try page.run(
        \\globalThis.waiting = [new Response('abc').text(), new Response('{').json(), new Response(new ReadableStream({ start(c) { c.error({ page: globalThis }); } })).text()];
        \\waiting.forEach((p) => p.catch(() => {}));
    );
}

test "a removed frame's body reads are answered, and a closed page's are freed" {
    try probe.onFreshThread(endedRealms);
}
