//! A reader's or a writer's release rejects its promises with a TypeError (Streams, ReadableStreamReaderGenericRelease, WritableStreamDefaultWriterRelease),
//! and a page asks for few of them: the error is made for who asks (streams_js.LazyPromise.Released). A pipe releases both at its end.
//!
//! - Counted: a release costs the same however much there is to note in a stack, which is what an error costs.
//! - Said: one error for both promises of a writer, the same at every reading and after a collection; none that script had before the release is another.

const std = @import("std");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const probe = @import("refcount_probe.zig");
const Page = probe.Page;

fn callReleases(page: *const Page) !void {
    try page.run("deep(150, releases);");
}

fn costs() !void {
    var page = try Page.open("");
    defer page.close();
    try page.run(
        \\const readable = new ReadableStream(), writable = new WritableStream();
        \\globalThis.releases = () => { for (let i = 0; i < 300; i++) { readable.getReader().releaseLock(); writable.getWriter().releaseLock(); } };
        \\globalThis.deep = (n, f) => n ? deep(n - 1, f) : f();
        \\deep(150, releases);
    );
    try page.run("Error.stackTraceLimit = 0;");
    const without = try instruction_count.perCall(1, 3, callReleases, .{&page});
    try page.run("Error.stackTraceLimit = 150;");
    const with = try instruction_count.perCall(1, 3, callReleases, .{&page});
    errdefer std.debug.print("300 releases of each: {d} instructions with stacks of 150 calls, {d} without\n", .{ with, without });
    try testing.expect(with < without + without / 5);
}

test "a release makes no error that nobody asks for" {
    try probe.onFreshThread(costs);
}

fn answers() !void {
    const page = try Page.open("");
    defer page.close();
    try page.run(
        \\globalThis.said = [];
        \\const say = (name, ...promises) => Promise.allSettled(promises).then((all) => said.push(`${name}: ${all.map((x) => x.status === 'fulfilled' ? 'fulfilled' : `${x.reason.constructor === TypeError} ${x.reason.message}`).join(', ')} ${new Set(all.map((x) => x.reason)).size}`));
        \\globalThis.reader = new ReadableStream().getReader(); reader.releaseLock();
        \\globalThis.writer = new WritableStream().getWriter(); writer.releaseLock();
        \\say('reader', reader.closed, reader.closed);
        \\say('writer', writer.ready, writer.closed, writer.closed);
        \\globalThis.kept = [reader.closed, writer.ready];
        \\{ const r = new ReadableStream().getReader(), before = r.closed; r.releaseLock(); say('read before', before, r.closed); said.push(before === r.closed); }
        \\{ const w = new WritableStream({}, { highWaterMark: 0 }).getWriter(), ready = w.ready, closed = w.closed; w.releaseLock(); say('both read before', ready, closed); said.push(ready === w.ready && closed === w.closed); }
        \\{ const r = new ReadableStream({ start(c) { c.close(); } }).getReader(), before = r.closed; r.releaseLock(); say('closed before', before, r.closed); said.push(before === r.closed); }
        \\{ const r = new ReadableStream().getReader(); say('a read that waits', r.read(), r.closed); r.releaseLock(); }
        \\// Nobody reads these before the collection.
        \\globalThis.later = new ReadableStream().getReader(); later.releaseLock();
        \\globalThis.laterWriter = new WritableStream().getWriter(); laterWriter.releaseLock();
    );
    for (0..3) |_| _ = try page.browser.runEventLoopBlocking(5);
    try page.settle();
    try page.run("said.push(kept[0] === reader.closed, kept[1] === writer.ready); globalThis.promises = [later.closed, laterWriter.ready];");
    try page.settle();
    try page.run("say('later', later.closed, laterWriter.closed, promises[1]); said.push(promises[0] === later.closed);");
    for (0..3) |_| _ = try page.browser.runEventLoopBlocking(5);
    try page.expect("said.join(' | ')", "true | true | false | reader: true Reader was released, true Reader was released 1 | writer: true Writer was released, true Writer was released, true Writer was released 1 | read before: true Reader was released, true Reader was released 1 | both read before: true Writer was released, true Writer was released 1 | closed before: fulfilled, true Reader was released 2 | a read that waits: true Reader was released, true Reader was released 2 | true | true | true | later: true Reader was released, true Writer was released, true Writer was released 2");
}

test "the promises of a released reader and writer say what they said" {
    try probe.onFreshThread(answers);
}
