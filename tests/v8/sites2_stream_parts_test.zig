//! What keeps the objects of a stream, seen from a page (GitHub #2051).
//!
//! `response.body.pipeThrough(new TextDecoderStream()).getReader()` makes thirteen objects, of which a page can reach five. The others - the
//! controllers, the TransformStream inside of the decoder, its `writable`, the reader and the writer of the pipe - are the browser's own. Who
//! owns those is ours to choose; what a page sees of it is not, and this file says it:
//! - nobody holds anything: all of it goes, wherever the pipe stands, and in a young collection as well;
//! - a page holds one object alone: that one works on, and so does what it moves;
//! - an object that a page is given again is the one it was given before, with the properties it was given;
//! - `writable` asked for in the middle of a pipe, or after it, is what the pipe has made of it.
//!
//! str652_pipe_cycle_test.zig and streams_gc_midflight_test.zig have the pipes between a page's own streams.

const std = @import("std");
const testing = std.testing;
const protocol = @import("engine");
const rounds_lib = @import("handle_rounds.zig");
const collect_now = @import("collect_now.zig");
const v8 = @import("v8");
const ffi = v8.ffi;

const Page = rounds_lib.Page;

fn turns(page: *Page) !void {
    for (0..8) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}

/// `self` has to stay where it is.
fn open(page: *Page, origin: []const u8) !void {
    try page.start(origin);
    errdefer page.end();
    try collect_now.install(page);
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = []; globalThis.kept = {};
        \\globalThis.bytes = (...of) => new Uint8Array(of);
        \\globalThis.body = (of) => new Response(of).body;
        \\globalThis.failed = (e) => { log.push(e.name ?? e); };
        \\'ok'
    , "ok");
}

fn close(page: *Page) void {
    collect_now.watched = null;
    page.end();
}

/// Runs `source`, collects, and lets its microtasks run, with a collection between two turns of them.
fn step(page: *Page, source: []const u8) !void {
    const whole = try std.fmt.allocPrint(testing.allocator, "{s}\ncollectNow(); 'ok'", .{source});
    defer testing.allocator.free(whole);
    try rounds_lib.expectEval(page.realm, whole, "ok");
    for (0..3) |_| {
        try turns(page);
        try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    }
}

fn expectLog(page: *Page, name: []const u8, expected: []const u8) !void {
    rounds_lib.expectEval(page.realm, "log.splice(0).join()", expected) catch |err| {
        std.debug.print("in: {s}\n", .{name});
        return err;
    };
}

const Case = struct { []const u8, []const u8 };

/// What a page makes and drops, each standing somewhere else.
const dropped = [_]Case{
    .{ "a body through a decoder, not read", "body('x').pipeThrough(new TextDecoderStream());" },
    .{ "a read that waits for its first chunk", "const r = body('x').pipeThrough(new TextDecoderStream()).getReader(); r.read().then(() => r);" },
    .{ "read to its end", "(async () => { const r = body('x').pipeThrough(new TextDecoderStream()).getReader(); while (!(await r.read()).done); })();" },
    .{ "between two chunks", "const r = new ReadableStream({ start(c) { c.enqueue(bytes(97)); } }).pipeThrough(new TextDecoderStream()).getReader(); r.read().then(() => r.read()).then(() => r);" },
    .{ "a writer that waits for room", "new ReadableStream({ start(c) { for (let k = 0; k < 4; k++) c.enqueue(bytes(97)); } }).pipeThrough(new TextDecoderStream());" },
    .{ "a wrong byte half way", "const r = new ReadableStream({ start(c) { c.enqueue(bytes(97)); c.enqueue(bytes(255)); } }).pipeThrough(new TextDecoderStream('utf-8', { fatal: true })).getReader(); (async () => { while (true) await r.read(); })().catch(() => r);" },
    .{ "two of ours, one behind the other", "body(bytes(75, 4, 0)).pipeThrough(new DecompressionStream('deflate-raw')).pipeThrough(new TextDecoderStream());" },
    .{ "both sides asked for, and no pipe", "const d = new TextDecoderStream(); d.writable; d.readable;" },
    .{ "a write that waits for a reader", "const w = new TextDecoderStream().writable.getWriter(); w.write(bytes(97)); w.write(bytes(98)).then(() => w); w.closed.catch(() => w);" },
    .{ "a tee of a body, one branch canceled", "const [a, b] = body('x').tee(); a.cancel(); b.getReader().read().then(() => b);" },
    .{ "a tee of a page's stream, a read waiting", "const [a, b] = new ReadableStream().tee(); a.getReader().read().then(() => a);" },
    .{ "an iterator with a next() that waits", "const it = new ReadableStream().values(); it.next().then(() => it);" },
    .{ "an iterator that was ended", "const it = new ReadableStream().values(); it.return().then(() => it);" },
    .{ "a request for bytes that nobody answers", "const r = new ReadableStream({ type: 'bytes', pull(c) { this.request = c.byobRequest; } }).getReader({ mode: 'byob' }); r.read(bytes(0)).then(() => r);" },
    .{ "a request for bytes that was answered", "let had; const r = new ReadableStream({ type: 'bytes', pull(c) { had = c.byobRequest; had.view[0] = 1; had.respond(1); } }).getReader({ mode: 'byob' }); r.read(bytes(0)).then(() => had);" },
    .{ "a transformer that keeps its controller", "const t = new TransformStream({ start(c) { this.c = c; c.back = t0; }, transform() {} }); var t0; t.back = t.readable;" },
    .{ "a body through a page's transform", "body('x').pipeThrough(new TransformStream({ transform(x, c) { c.enqueue(x); } })).getReader().read();" },
    .{ "a blob through a decoder", "new Blob(['x']).stream().pipeThrough(new TextDecoderStream());" },
};

test "whatever a page drops of a stream goes, wherever it stands" {
    var page: Page = undefined;
    try open(&page, "https://sites2-parts-dropped.test");
    defer close(&page);
    var held = false;
    for (dropped) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 200; i++) {{ {s} }} 'ok'", .{case[1]});
        defer testing.allocator.free(source);
        // At least three objects each, whoever owns what: a tenth of them may be left.
        if (!try collect_now.expectCollectedLater(&page, case[0], source, 200 * 3)) held = true;
    }
    if (held) return error.HeldForGood;
}

test "a pipe through a decoder makes the six objects that a page can reach" {
    var page: Page = undefined;
    try open(&page, "https://sites2-parts-objects.test");
    defer close(&page);
    const cache: *v8.WrapperCache = @ptrCast(@alignCast(page.realm.getV8WrapperCacheStorage() orelse return error.NoCache));
    for (0..2) |_| {
        const before = cache.size();
        try rounds_lib.expectEval(page.realm, "kept.r = body('ab').pipeThrough(new TextDecoderStream()).getReader(); (async () => { while (!(await kept.r.read()).done); log.push('end'); })(); 'ok'", "ok");
        // The Response, its body's stream, the decoder, `readable`, `writable`, which pipeThrough() reads off it, and the reader.
        try testing.expectEqual(before + 6, cache.size());
        try turns(&page);
        try rounds_lib.expectEval(page.realm, "log.splice(0).join()", "end");
        try testing.expectEqual(before + 6, cache.size());
    }
}

test "a pipe that nobody holds goes in a young collection" {
    var page: Page = undefined;
    try open(&page, "https://sites2-parts-young.test");
    defer close(&page);
    const alive = struct {
        fn alive(of: *Page) usize {
            return of.scope.slab.stats().currently_allocated;
        }
    }.alive;
    var held = false;
    for ([_]Case{ dropped[0], dropped[2], dropped[4], dropped[7] }) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 200; i++) {{ {s} }} 'ok'", .{case[1]});
        defer testing.allocator.free(source);
        try rounds_lib.expectEval(page.realm, source, "ok");
        for (0..4) |_| try turns(&page);
        try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
        const before = alive(&page);
        try rounds_lib.expectEval(page.realm, source, "ok");
        for (0..4) |_| try turns(&page);
        const made = alive(&page) -| before;
        // What lived through the first is as old as it can be and still young.
        for (0..2) |_| {
            ffi.v8_test_Isolate_MinorGC(page.isolate(), 1);
            _ = ffi.v8_Isolate_RunQueuedFinalizers(page.isolate());
            try turns(&page);
        }
        const left = alive(&page) -| before;
        if (made < 200 or left > made / 10) {
            std.debug.print("{s}: {d} objects made, {d} left by two young collections\n", .{ case[0], made, left });
            held = true;
        }
    }
    if (held) return error.LeftByYoungCollections;
}

/// What a page keeps alone, what it does with it later - each after collections - and what comes of it.
const kept_alone = [_]struct { name: []const u8, keep: []const u8, then: []const []const u8, log: []const u8 }{
    .{
        .name = "the reader",
        .keep = "kept.r = body('ab').pipeThrough(new TextDecoderStream()).getReader();",
        .then = &.{ "kept.r.read().then((x) => log.push(x.value));", "kept.r.read().then((x) => log.push(x.done));", "kept.r.closed.then(() => log.push('closed'));" },
        .log = "ab,true,closed",
    },
    .{
        .name = "the readable side",
        .keep = "kept.s = body('ab').pipeThrough(new TextDecoderStream());",
        .then = &.{"(async () => { for await (const x of kept.s) log.push(x); log.push('end'); })();"},
        .log = "ab,end",
    },
    .{
        .name = "the decoder",
        .keep = "kept.d = new TextDecoderStream(); body('ab').pipeTo(kept.d.writable).then(() => log.push('piped'));",
        .then = &.{ "log.push(kept.d.writable.locked);", "kept.r = kept.d.readable.getReader(); kept.r.read().then((x) => log.push(x.value));", "kept.r.read().then((x) => log.push(x.done));", "log.push(kept.d.writable.locked);" },
        .log = "true,ab,piped,true,false",
    },
    .{
        .name = "the body",
        .keep = "kept.b = new ReadableStream({ start(c) { c.enqueue(bytes(97)); c.enqueue(bytes(98)); c.close(); } }); kept.b.pipeThrough(new TextDecoderStream()).pipeTo(new WritableStream({ write(x) { log.push(x); } })).then(() => log.push('piped'));",
        .then = &.{"log.push(kept.b.locked);"},
        .log = "a,b,piped,false",
    },
    .{
        .name = "the controller of the source",
        .keep = "new ReadableStream({ start(c) { kept.c = c; } }).pipeThrough(new TextDecoderStream()).pipeTo(new WritableStream({ write(x) { log.push(x); } })).then(() => log.push('piped'));",
        .then = &.{ "kept.c.enqueue(bytes(97));", "log.push(kept.c.desiredSize); kept.c.enqueue(bytes(98)); kept.c.close();" },
        .log = "a,1,b,piped",
    },
    .{
        .name = "the controller of the sink",
        .keep = "new ReadableStream({ cancel(e) { log.push('canceled ' + e); } }).pipeThrough(new TransformStream()).pipeTo(new WritableStream({ start(c) { kept.c = c; } })).catch((e) => log.push('failed ' + e));",
        .then = &.{"kept.c.error('no');"},
        .log = "canceled no,failed no",
    },
    .{
        .name = "the controller of a transformer",
        .keep = "new TransformStream({ start(c) { kept.c = c; } }).readable.pipeThrough(new TransformStream()).pipeTo(new WritableStream({ write(x) { log.push(x); } })).then(() => log.push('piped'));",
        .then = &.{ "kept.c.enqueue('a');", "kept.c.enqueue('b'); kept.c.terminate();" },
        .log = "a,b,piped",
    },
    .{
        .name = "the writable side",
        .keep = "{ const d = new TextDecoderStream(); d.readable.pipeTo(new WritableStream({ write(x) { log.push(x); }, close() { log.push('closed'); } })); kept.w = d.writable; }",
        .then = &.{ "kept.w = kept.w.getWriter(); kept.w.write(bytes(97)).then(() => log.push('written'));", "kept.w.close().then(() => log.push('done'));" },
        .log = "a,written,closed,done",
    },
    .{
        .name = "a branch of a tee",
        .keep = "kept.b = body('ab').tee()[1];",
        .then = &.{"kept.r = kept.b.getReader(); kept.r.read().then((x) => { log.push(x.value.length); return kept.r.read(); }).then((x) => log.push(x.done));"},
        .log = "2,true",
    },
    .{
        .name = "a branch of a tee whose source has closed",
        .keep = "kept.b = new ReadableStream({ start(c) { c.enqueue(1); c.close(); }, cancel(e) { log.push('canceled ' + e); } }).tee(); kept.b[1].cancel('one').then(() => log.push('first')); kept.r = kept.b[0].getReader(); kept.r.read().then((x) => log.push(x.value));",
        .then = &.{"kept.r.read().then((x) => log.push(x.done)); kept.r.cancel('two').then(() => log.push('second'));"},
        .log = "1,first,true,second",
    },
    .{
        .name = "a branch of a tee, canceled long after the other",
        .keep = "kept.b = new ReadableStream({ cancel(e) { log.push('canceled ' + e); } }).tee(); kept.b[1].cancel({ toString() { return 'one'; } }).then(() => log.push('first')); kept.b.pop();",
        .then = &.{"kept.b[0].cancel('two').then(() => log.push('second'));"},
        .log = "canceled two,one,first,second",
    },
    .{
        .name = "a branch of a byte stream's tee, canceled long after the other",
        .keep = "kept.b = new ReadableStream({ type: 'bytes', cancel(e) { log.push('canceled ' + e); } }).tee(); kept.b[1].cancel({ toString() { return 'one'; } }).then(() => log.push('first')); kept.b.pop();",
        .then = &.{"kept.b[0].cancel('two').then(() => log.push('second'));"},
        .log = "canceled two,one,first,second",
    },
    .{
        .name = "a failed stream, whose error reaches it",
        .keep = "kept.s = new ReadableStream({ start(c) { kept.c = c; } }); { const e = new Error('no'); e.s = kept.s; kept.c.error(e); }",
        .then = &.{"kept.s.getReader().closed.catch((e) => log.push(e.s === kept.s));"},
        .log = "true",
    },
    .{
        .name = "an abort that waits for a write, whose reason reaches the stream",
        .keep = "kept.s = new WritableStream({ write() { return new Promise((r) => { kept.wrote = r; }); }, abort(e) { log.push('aborted ' + (e.s === kept.s)); } }); kept.w = kept.s.getWriter(); kept.w.write(1).catch(() => {}); kept.w.closed.catch(() => {});",
        .then = &.{ "kept.w.abort({ s: kept.s }).then(() => log.push('done'));", "kept.wrote();" },
        .log = "aborted true,done",
    },
    .{
        .name = "a transform that is canceled, whose cancel() waits",
        .keep = "kept.t = new TransformStream({ cancel(e) { return new Promise((r) => { kept.done = r; }); } }); kept.w = kept.t.writable.getWriter(); kept.w.closed.catch((e) => log.push('closed ' + (e.t === kept.t)));",
        .then = &.{ "kept.t.readable.cancel({ t: kept.t }).then(() => log.push('canceled'));", "kept.done();" },
        .log = "closed true,canceled",
    },
    .{
        .name = "a pipe whose shutdown waits for a write, with an error that reaches it",
        .keep = "kept.s = new ReadableStream({ start(c) { kept.c = c; c.enqueue(1); } }); kept.s.pipeTo(new WritableStream({ write() { return new Promise((r) => { kept.wrote = r; }); }, abort(e) { log.push('aborted ' + (e.s === kept.s)); } })).catch((e) => log.push('failed ' + (e.s === kept.s)));",
        .then = &.{ "kept.c.error({ s: kept.s });", "kept.wrote();" },
        .log = "aborted true,failed true",
    },
    .{
        .name = "a request for bytes",
        .keep = "new ReadableStream({ type: 'bytes', pull(c) { kept.q = c.byobRequest; } }).getReader({ mode: 'byob' }).read(bytes(0, 0)).then((x) => log.push(x.value.join('/')));",
        .then = &.{ "kept.q.view[0] = 7; kept.q.respond(1);", "log.push(kept.q.view);", "try { kept.q.respond(1); } catch (e) { failed(e); }" },
        .log = "7,,TypeError",
    },
};

test "an object of a stream that a page keeps alone works on, and what it moves with it" {
    for (kept_alone) |case| {
        var page: Page = undefined;
        try open(&page, "https://sites2-parts-kept.test");
        defer close(&page);
        try step(&page, case.keep);
        for (case.then) |source| try step(&page, source);
        try expectLog(&page, case.name, case.log);
    }
}

test "what a page is given again is what it was given before" {
    var page: Page = undefined;
    try open(&page, "https://sites2-parts-same.test");
    defer close(&page);
    for ([_]struct { name: []const u8, steps: []const []const u8, log: []const u8 }{
        .{
            .name = "the controller of a source",
            .steps = &.{
                "kept.s = new ReadableStream({ start(c) { c.mine = 'start'; }, pull(c) { log.push(c.mine); c.mine = 'pull'; c.enqueue(1); }, }, { highWaterMark: 0 });",
                "kept.r = kept.s.getReader(); kept.r.read();",
                "kept.r.read();",
            },
            .log = "start,pull",
        },
        .{
            .name = "a controller that is first given late",
            .steps = &.{
                "kept.s = new ReadableStream({ pull(c) { log.push(c.mine); c.mine = 'pull'; c.enqueue(1); } }, { highWaterMark: 0 });",
                "kept.r = kept.s.getReader(); kept.r.read();",
                "kept.r.read();",
            },
            .log = ",pull",
        },
        .{
            .name = "the controller of a sink",
            .steps = &.{
                "kept.w = new WritableStream({ start(c) { c.mine = 'start'; }, write(x, c) { log.push(c.mine + c.signal.aborted); c.mine = 'write'; } }).getWriter();",
                "kept.w.write(1);",
                "kept.w.write(1);",
            },
            .log = "startfalse,writefalse",
        },
        .{
            .name = "the controller of a transformer",
            .steps = &.{
                "kept.t = new TransformStream({ start(c) { c.mine = 'start'; }, transform(x, c) { log.push(c.mine); c.mine = 'transform'; c.enqueue(x); }, flush(c) { log.push(c.mine); } }); kept.w = kept.t.writable.getWriter(); kept.r = kept.t.readable.getReader();",
                "kept.w.write(1); kept.r.read();",
                "kept.w.close(); kept.r.read();",
            },
            .log = "start,transform",
        },
        .{
            .name = "the sides of a transform",
            .steps = &.{
                "kept.all = [new TransformStream(), new TextDecoderStream(), new TextEncoderStream(), new CompressionStream('gzip'), new DecompressionStream('gzip')];",
                "kept.all.forEach((t, i) => { t.writable.mine = 'w' + i; });",
                "kept.all.forEach((t, i) => { t.readable.mine = 'r' + i; });",
                "kept.all.forEach((t) => { log.push(t.writable.mine + t.readable.mine + (t.writable === t.writable)); });",
            },
            .log = "w0r0true,w1r1true,w2r2true,w3r3true,w4r4true",
        },
        .{
            .name = "a request for bytes, while it is one",
            .steps = &.{
                "kept.s = new ReadableStream({ type: 'bytes', pull(c) { c.byobRequest.mine = 1; kept.c = c; } }); kept.r = kept.s.getReader({ mode: 'byob' }); kept.r.read(bytes(0));",
                "log.push(kept.c.byobRequest.mine); kept.c.byobRequest.respond(1);",
                "log.push(kept.c.byobRequest);",
            },
            .log = "1,",
        },
    }) |case| {
        for (case.steps) |source| try step(&page, source);
        try expectLog(&page, case.name, case.log);
    }
}

test "the writable side of a decoder is what the pipe has made of it, whenever it is asked for" {
    var page: Page = undefined;
    try open(&page, "https://sites2-parts-writable.test");
    defer close(&page);
    for ([_]struct { name: []const u8, steps: []const []const u8, log: []const u8 }{
        .{
            .name = "in the middle, then after the end",
            .steps = &.{
                "kept.d = new TextDecoderStream(); kept.s = new ReadableStream({ start(c) { kept.c = c; } }); kept.r = kept.s.pipeThrough(kept.d).getReader(); kept.c.enqueue(bytes(97));",
                "log.push(kept.d.writable.locked); try { kept.d.writable.getWriter(); } catch (e) { failed(e); }",
                "kept.d.writable.abort().catch(failed); kept.d.writable.close().catch(failed);",
                "kept.r.read().then((x) => log.push(x.value)); kept.c.close();",
                "log.push(kept.d.writable.locked); kept.w = kept.d.writable.getWriter(); log.push(kept.w.desiredSize); kept.w.closed.then(() => log.push('closed')); kept.w.ready.then(() => log.push('ready'));",
                "kept.w.write(1).catch(failed);",
            },
            .log = "true,TypeError,TypeError,TypeError,a,false,0,closed,ready,TypeError",
        },
        .{
            .name = "first asked for after the end",
            .steps = &.{
                "kept.d = new TextDecoderStream(); kept.r = body('a').pipeThrough(kept.d).getReader(); (async () => { while (!(await kept.r.read()).done); log.push('read'); })();",
                "log.push(kept.d.writable.locked); kept.d.writable.getWriter().closed.then(() => log.push('closed'));",
            },
            .log = "read,false,closed",
        },
        .{
            .name = "first asked for after a wrong byte",
            .steps = &.{
                "kept.d = new TextDecoderStream('utf-8', { fatal: true }); kept.b = body(bytes(255)); kept.r = kept.b.pipeThrough(kept.d).getReader(); kept.r.read().catch((e) => { kept.e = e; failed(e); });",
                "log.push(kept.b.locked, kept.d.writable.locked); kept.b.getReader().read().then((x) => log.push(x.done)); kept.w = kept.d.writable.getWriter(); log.push(kept.w.desiredSize); kept.w.closed.catch((e) => log.push(e === kept.e)); kept.r.closed.catch((e) => log.push(e === kept.e));",
            },
            .log = "TypeError,false,false,,true,true,true",
        },
        .{
            .name = "the end kept from it",
            .steps = &.{
                "kept.d = new TextDecoderStream(); kept.r = body(bytes(97, 0xe2)).pipeThrough(kept.d, { preventClose: true }).getReader(); kept.r.read().then((x) => log.push(x.value));",
                "log.push(kept.d.writable.locked); kept.w = kept.d.writable.getWriter(); kept.w.write(bytes(0x82, 0xac)); kept.w.close(); kept.r.read().then((x) => log.push(x.value));",
            },
            .log = "a,false,\u{20ac}",
        },
    }) |case| {
        for (case.steps) |source| try step(&page, source);
        try expectLog(&page, case.name, case.log);
    }
}
