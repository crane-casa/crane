//! The promises script reads off a reader and a writer - `closed`, `ready`
//! (lane str652, GitHub #652, round 3).
//!
//! Most are never read: a pipe's reader and writer are the pipe's own, a loop
//! of read() asks for no `closed`. The engine's promise is made when script
//! first reads the attribute (streams_js.LazyPromise), in the state the
//! specification's slot has by then. Script must not be able to tell: the same
//! object at every read, settled in the same turn, replaced where the
//! specification sets the slot to a new promise.
//!
//! The logs were recorded on the code that made each promise with its reader
//! or writer, and these tests pass on both. What the change saves is
//! streams_settled_promise_handles_test.zig's to count.

const std = @import("std");
const rounds_lib = @import("handle_rounds.zig");
const collect = @import("collect_now.zig");
const protocol = @import("engine");
const expectLogs = @import("turn_logs.zig").expect;

fn expectAnswers(source: []const u8, expected: []const u8) !void {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try collect.install(&page);
    defer collect.watched = null;
    try rounds_lib.expectEval(page.realm, "globalThis.answers = []; globalThis.say = (name, is) => answers.push(name + (is ? '' : ' NOT')); 'ok'", "ok");
    try rounds_lib.expectEval(page.realm, source, "ok");
    for (0..8) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "answers.join(', ')", expected);
}

test "an attribute's promise is one object until the stream replaces it" {
    try expectAnswers(
        \\(async () => {
        \\  let c; const r = new ReadableStream({ start(k) { c = k; } }).getReader();
        \\  const pending = r.closed;
        \\  collectNow();
        \\  say('a pending closed', r.closed === pending && pending instanceof Promise);
        \\  c.close();
        \\  collectNow();
        \\  say('settled', r.closed === pending);
        \\  await pending;
        \\  r.releaseLock();
        \\  say('replaced by a release after the close', r.closed !== pending && r.closed === r.closed);
        \\  const q = new ReadableStream().getReader(), open = q.closed;
        \\  q.releaseLock();
        \\  say('rejected in place by a release before it', q.closed === open);
        \\  await open.catch(() => {});
        \\  const late = new ReadableStream({ start(k) { k.close(); } }).getReader();
        \\  const first = late.closed; collectNow();
        \\  say('first read after the close', late.closed === first);
        \\  const failed = new ReadableStream({ start(k) { k.error(1); } }).getReader();
        \\  const no = failed.closed; collectNow();
        \\  say('first read after an error', failed.closed === no);
        \\  await no.catch(() => {});
        \\  let go; const w = new WritableStream({ write() { return new Promise((yes) => { go = yes; }); } }).getWriter();
        \\  const ready0 = w.ready; collectNow();
        \\  say('ready', w.ready === ready0);
        \\  const wrote = w.write(1), ready1 = w.ready;
        \\  say('a new one under backpressure', ready1 !== ready0 && w.ready === ready1);
        \\  await ready0; await Promise.resolve();
        \\  go(); await wrote; collectNow();
        \\  say('resolved in place', w.ready === ready1);
        \\  await ready1;
        \\  const closed = w.closed; await w.close();
        \\  say('a writer closed', w.closed === closed);
        \\  w.releaseLock();
        \\  say('both new after a release', w.closed !== closed && w.ready !== ready1);
        \\  await w.closed.catch(() => {}); await w.ready.catch(() => {});
        \\})();
        \\'ok'
    , "a pending closed, settled, replaced by a release after the close, rejected in place by a release before it, first read after the close, first read after an error, ready, a new one under backpressure, resolved in place, a writer closed, both new after a release");
}

test "a rejection first read later has its reason, and a collection takes none of it" {
    try expectAnswers(
        \\{
        \\  const reason = { name: 'why' };
        \\  let c; const r = new ReadableStream({ start(k) { c = k; } }).getReader();
        \\  c.error(reason);
        \\  const b = new ReadableStream({ type: 'bytes', start(k) { k.error({ name: 'bytes' }); } }).getReader({ mode: 'byob' });
        \\  const w = new WritableStream({ start(k) { k.error({ name: 'sink' }); } }).getWriter();
        \\  const lost = new ReadableStream().getReader(); lost.releaseLock();
        \\  const left = new WritableStream().getWriter(); left.releaseLock();
        \\  collectNow(); collectNow();
        \\  Promise.resolve().then(() => {}).then(() => {
        \\    collectNow();
        \\    r.closed.catch((e) => say('the reason itself', e === reason));
        \\    b.closed.catch((e) => say(e.name, true));
        \\    w.closed.catch((e) => say(e.name + ' closed', true));
        \\    w.ready.catch((e) => say(e.name + ' ready', true));
        \\    lost.closed.catch((e) => say('reader ' + e.name, true));
        \\    left.closed.catch((e) => say('closed ' + e.name, true));
        \\    left.ready.catch((e) => say('ready ' + e.name, true));
        \\  });
        \\}
        \\'ok'
    , "the reason itself, bytes, sink closed, sink ready, reader TypeError, closed TypeError, ready TypeError");
}

test "the turns of a reader's closed" {
    try expectLogs(&.{
        .{
            .name = "read before and after the close",
            .source =
            \\turn('a', 5);
            \\let c; const r = new ReadableStream({ start(k) { c = k; } }).getReader();
            \\told('early', r.closed); told('r', r.read());
            \\c.close();
            \\told('late', r.closed); Promise.resolve().then(() => told('later', r.closed));
            \\turn('b', 5);
            ,
            .expected = "a5,early,r end,late,b5,a4,later,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "first read after the close",
            .source =
            \\turn('a', 5);
            \\let c; const r = new ReadableStream({ start(k) { c = k; } }).getReader();
            \\told('r', r.read());
            \\c.close();
            \\told('late', r.closed); told('again', r.closed);
            \\turn('b', 5);
            ,
            .expected = "a5,r end,late,again,b5,a4,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "an error",
            .source =
            \\turn('a', 5);
            \\let c; const r = new ReadableStream({ start(k) { c = k; } }).getReader();
            \\told('early', r.closed); told('r', r.read());
            \\c.error('x');
            \\told('late', r.closed);
            \\turn('b', 5);
            ,
            .expected = "a5,early! x,r! x,late! x,b5,a4,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "a release, read before it and after it",
            .source =
            \\turn('a', 5);
            \\const r = new ReadableStream().getReader(), q = new ReadableStream().getReader();
            \\told('early', r.closed); told('r', r.read());
            \\r.releaseLock(); q.releaseLock();
            \\told('late', r.closed); told('q', q.closed);
            \\turn('b', 5);
            ,
            .expected = "a5,early! TypeError,r! TypeError,late! TypeError,q! TypeError,b5,a4,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "a cancel",
            .source =
            \\turn('a', 5);
            \\const r = new ReadableStream({ cancel() { log.push('cancel'); } }).getReader();
            \\told('early', r.closed); told('cancelled', r.cancel()); told('late', r.closed);
            \\turn('b', 5);
            ,
            .expected = "cancel,a5,early,late,b5,a4,cancelled,b4,a3,b3,a2,b2,a1,b1",
        },
    });
}

test "the turns of a writer's ready and closed" {
    try expectLogs(&.{
        .{
            .name = "ready through two writes and a close",
            .source =
            \\turn('a', 8);
            \\const w = new WritableStream({ write(c) { log.push('write ' + c); return Promise.resolve(); } }, { highWaterMark: 2 }).getWriter();
            \\told('ready0', w.ready); told('w1', w.write(1)); told('ready1', w.ready); told('w2', w.write(2)); told('ready2', w.ready);
            \\told('close', w.close()); told('ready3', w.ready); told('closed', w.closed);
            \\turn('b', 8);
            ,
            .expected = "a8,write 1,ready0,ready1,ready2,ready3,b8,a7,b7,a6,b6,a5,write 2,b5,a4,w1,b4,a3,b3,a2,b2,a1,w2,b1,close,closed",
        },
        .{
            .name = "ready first read in a turn after it changed",
            .source =
            \\turn('a', 9);
            \\const w = new WritableStream({ async write(c) { log.push('write ' + c); } }).getWriter();
            \\told('w1', w.write(1)); told('w2', w.write(2));
            \\const look = (n) => n && Promise.resolve().then(() => { told('ready' + n, w.ready); look(n - 1); });
            \\look(8);
            \\turn('b', 9);
            ,
            .expected = "a9,write 1,b9,a8,b8,a7,b7,a6,write 2,b6,a5,w1,b5,a4,b4,a3,b3,a2,w2,ready8,ready7,ready6,ready5,ready4,ready3,ready2,b2,a1,ready1,b1",
        },
        .{
            .name = "an abort",
            .source =
            \\turn('a', 6);
            \\const w = new WritableStream({ abort() { log.push('abort'); } }).getWriter();
            \\told('closed', w.closed); told('ready', w.ready); told('w1', w.write(1)); told('ready1', w.ready);
            \\told('aborted', w.abort('x')); told('ready2', w.ready); told('closed2', w.closed);
            \\turn('b', 6);
            ,
            .expected = "a6,abort,ready,ready1! x,ready2! x,b6,a5,w1! x,b5,a4,aborted,closed! x,closed2! x,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "a write that fails, nothing read until it has",
            .source =
            \\turn('a', 8);
            \\const w = new WritableStream({ write() { throw 'x'; } }).getWriter();
            \\told('w1', w.write(1));
            \\const look = (n) => n && Promise.resolve().then(() => { told('closed' + n, w.closed); told('ready' + n, w.ready); look(n - 1); });
            \\look(4);
            \\turn('b', 8);
            ,
            .expected = "a8,b8,a7,b7,a6,w1! x,ready4! x,closed4! x,closed3! x,ready3! x,b6,a5,closed2! x,ready2! x,b5,a4,closed1! x,ready1! x,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "a release with a write pending",
            .source =
            \\turn('a', 5);
            \\const w = new WritableStream().getWriter();
            \\told('closed', w.closed); told('w1', w.write(1)); told('ready', w.ready);
            \\w.releaseLock();
            \\told('closed2', w.closed); told('ready2', w.ready);
            \\turn('b', 5);
            ,
            .expected = "a5,ready! TypeError,closed! TypeError,closed2! TypeError,ready2! TypeError,b5,a4,b4,a3,w1,b3,a2,b2,a1,b1",
        },
    });
}

test "the turns of the steps that wait on a pipe's and a tee's own reader and writer" {
    try expectLogs(&.{
        .{
            .name = "a pipe whose source closes, under backpressure",
            .source =
            \\turn('a', 16);
            \\let n = 0;
            \\const dest = new WritableStream({ write(c) { log.push('sink ' + c); return Promise.resolve(); }, close() { log.push('sink close'); } });
            \\told('piped', new ReadableStream({ pull(c) { if (++n < 4) c.enqueue(n); else c.close(); } }).pipeTo(dest));
            \\turn('b', 16);
            ,
            .expected = "a16,b16,a15,sink 1,b15,a14,b14,a13,b13,a12,b12,a11,b11,a10,sink 2,b10,a9,b9,a8,b8,a7,b7,a6,b6,a5,sink 3,b5,a4,b4,a3,b3,a2,b2,a1,sink close,b1,piped",
        },
        .{
            .name = "a pipe whose source errors later",
            .source =
            \\let c; const dest = new WritableStream({ abort(e) { log.push('abort ' + e); } });
            \\told('piped', new ReadableStream({ start(k) { c = k; } }).pipeTo(dest));
            \\const later = (k) => k ? Promise.resolve().then(() => later(k - 1)) : (turn('a', 7), c.error('x'), turn('b', 7));
            \\later(4);
            ,
            .expected = "a7,abort x,b7,a6,b6,a5,b5,a4,piped! x,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "a pipe whose source closes later",
            .source =
            \\let c; const dest = new WritableStream({ close() { log.push('sink close'); } });
            \\told('piped', new ReadableStream({ start(k) { c = k; } }).pipeTo(dest));
            \\const later = (k) => k ? Promise.resolve().then(() => later(k - 1)) : (turn('a', 7), c.close(), turn('b', 7));
            \\later(4);
            ,
            .expected = "a7,sink close,b7,a6,b6,a5,b5,a4,piped,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "a pipe whose destination errors later",
            .source =
            \\let c; const source = new ReadableStream({ cancel(e) { log.push('cancel ' + e); } });
            \\told('piped', source.pipeTo(new WritableStream({ start(k) { c = k; } })));
            \\const later = (k) => k ? Promise.resolve().then(() => later(k - 1)) : (turn('a', 8), c.error('x'), turn('b', 8));
            \\later(4);
            ,
            .expected = "a8,cancel x,b8,a7,b7,a6,b6,a5,piped! x,b5,a4,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "pipes from and into streams already closed or errored",
            .source =
            \\turn('a', 10);
            \\const closed = () => new ReadableStream({ start(c) { c.close(); } }), errored = () => new ReadableStream({ start(c) { c.error('x'); } });
            \\const shut = new WritableStream(); shut.close();
            \\const broken = new WritableStream({ start(c) { c.error('y'); } });
            \\told('closed', closed().pipeTo(new WritableStream())); told('errored', errored().pipeTo(new WritableStream()));
            \\told('into closed', new ReadableStream().pipeTo(shut)); told('into errored', new ReadableStream().pipeTo(broken));
            \\turn('b', 10);
            ,
            .expected = "a10,b10,a9,b9,a8,into closed! TypeError,b8,a7,closed,errored! x,b7,a6,into errored! y,b6,a5,b5,a4,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "a tee whose stream errors, and one that closes",
            .source =
            \\let c, k; const [a, b] = new ReadableStream({ start(x) { c = x; } }).tee(), [d, e] = new ReadableStream({ start(x) { k = x; } }).tee();
            \\const ra = a.getReader(), rb = b.getReader(), rd = d.getReader();
            \\told('a', ra.closed); told('b', rb.read()); told('d', rd.read());
            \\const later = (n) => n ? Promise.resolve().then(() => later(n - 1)) : (turn('a', 6), c.error('x'), k.close(), turn('b', 6));
            \\later(4);
            ,
            .expected = "a6,d end,b6,a5,a! x,b! x,b5,a4,b4,a3,b3,a2,b2,a1,b1",
        },
        .{
            .name = "a byte tee whose stream errors, one branch read into",
            .source =
            \\let c; const [a, b] = new ReadableStream({ type: 'bytes', start(x) { c = x; } }).tee();
            \\const ra = a.getReader({ mode: 'byob' }), rb = b.getReader();
            \\told('a', ra.read(new Uint8Array(1))); told('b', rb.closed); told('closed', ra.closed);
            \\const later = (n) => n ? Promise.resolve().then(() => later(n - 1)) : (turn('a', 6), c.error('x'), turn('b', 6));
            \\later(4);
            ,
            .expected = "a6,b6,a5,closed! x,a! x,b! x,b5,a4,b4,a3,b3,a2,b2,a1,b1",
        },
    });
}
