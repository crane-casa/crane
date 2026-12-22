//! A stream's `closed` and `ready` in a page (lane str652, GitHub #652): what
//! the page is told of their rejections, and what a removed frame's reader
//! still answers.
//!
//! The specification sets [[PromiseIsHandled]] of every promise it rejects in
//! those slots (ReadableStreamError step 7, ReadableStreamReaderGenericRelease
//! step 6, WritableStreamRejectCloseAndClosedPromiseIfNeeded step 4.2, the
//! writer's ensure-rejected steps): no `unhandledrejection`, read or not - and
//! one for a promise script derived from it with no rejection handler.
//! Pinned on the code that made each promise with its reader or writer
//! (streams_js.LazyPromise makes it when it is first read).

const std = @import("std");
const probe = @import("refcount_probe.zig");
const Page = probe.Page;

fn rejections() !void {
    const page = try Page.open("");
    defer page.close();
    try page.run(
        \\globalThis.told = [];
        \\addEventListener('unhandledrejection', (e) => { told.push('unhandled ' + e.reason); e.preventDefault(); });
        \\addEventListener('rejectionhandled', () => told.push('handled later'));
        \\globalThis.keep = [];
        \\const each = (name) => {
        \\  let c, k; const r = new ReadableStream({ start(x) { c = x; } }).getReader(), w = new WritableStream({ start(x) { k = x; } }).getWriter();
        \\  const released = new ReadableStream().getReader(), left = new WritableStream().getWriter();
        \\  keep.push([r, w, released, left]);
        \\  return () => { c.error(name + ' r'); k.error(name + ' w'); released.releaseLock(); left.releaseLock(); return [r, w, released, left]; };
        \\};
        \\const read = (objects) => objects.forEach((o) => keep.push(o.closed, o.ready));
        \\// Never read; read before the rejection; read in the same task; read later.
        \\each('never')();
        \\{ const end = each('before'); read(keep.at(-1)); end(); }
        \\read(each('same')());
        \\{ const objects = each('later')(); setTimeout(() => read(objects), 0); setTimeout(() => told.push('read'), 5); }
        \\// A stream already errored when its reader and writer are made.
        \\read([new ReadableStream({ start(c) { c.error('made errored'); } }).getReader(), new WritableStream({ start(c) { c.error('made errored'); } }).getWriter()]);
        \\// What script derives from one is script's own.
        \\{ const [r] = each('derived')(); r.closed.then(() => {}); }
    );
    for (0..4) |_| _ = try page.browser.runEventLoopBlocking(20);
    try page.expect("told.join(', ')", "unhandled derived r, read");
}

test "a rejected closed or ready is never an unhandled rejection, whenever it is first read" {
    try probe.onFreshThread(rejections);
}

fn removedFrame() !void {
    const page = try Page.open("<iframe></iframe>");
    defer page.close();
    try page.run(
        \\const frame = document.querySelector('iframe'), inner = frame.contentWindow;
        \\globalThis.answers = [];
        \\let c; const r = new inner.ReadableStream({ start(k) { c = k; } }).getReader(), w = new inner.WritableStream().getWriter();
        \\const done = new inner.ReadableStream({ start(k) { k.close(); } }).getReader(), late = new inner.ReadableStream().getReader();
        \\const InnerPromise = inner.Promise, closed = r.closed;
        \\answers.push(closed instanceof InnerPromise);
        \\frame.remove();
        \\const ask = (name, object, member) => { try { const p = object[member]; answers.push(name + ' ' + (p instanceof InnerPromise) + ' ' + (p === object[member])); } catch (e) { answers.push(name + ' threw ' + e.name); } };
        \\ask('read before', r, 'closed'); ask('pending', late, 'closed'); ask('settled', done, 'closed'); ask('writer closed', w, 'closed'); ask('writer ready', w, 'ready');
        \\answers.push(r.closed === closed);
    );
    try page.expect("answers.join(', ')", "true, read before true true, pending true true, settled true true, writer closed true true, writer ready true true, true");
}

test "a reader and a writer of a removed frame still answer closed and ready" {
    try probe.onFreshThread(removedFrame);
}
