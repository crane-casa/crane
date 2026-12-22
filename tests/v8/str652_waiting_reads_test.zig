//! A read that waits, and what it keeps (lane str652, GitHub #652).
//!
//! Streams 4.4.3 read() makes "a new promise" and a read request that settles
//! it. A request that cannot be answered in the call waits in the reader's
//! [[readRequests]], and there it is its promise and nothing else: one hold
//! the reader traces (engine.HeldPromise). A read answered in the call keeps
//! nothing at all. The first test counts it; the others pin what must stay as
//! it was when a request was a record, a capability and two handles:
//! - V8's marking sees a hold made while it marks;
//! - requests taken out of the queue together settle in its order, whatever
//!   script does between two of them, a full collection included;
//! - a reader nobody can reach takes its waiting reads with it;
//! - a page's own `then`, `value` and `done` on Object.prototype see what the
//!   specification's steps show them.
//!
//! tests/html/str652_waiting_reads_page_test.zig has the rest: a removed
//! frame's waiting reads, and a stream only its fetch keeps.

const std = @import("std");
const testing = std.testing;
const protocol = @import("engine");
const ffi = @import("v8").ffi;
const rounds_lib = @import("handle_rounds.zig");
const collect_now = @import("collect_now.zig");

fn turns(page: *rounds_lib.Page) !void {
    for (0..6) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}

/// The C allocator, counting the blocks asked of it.
const Counting = struct {
    blocks: usize = 0,

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.blocks += 1;
        return std.heap.c_allocator.rawAlloc(len, alignment, ret_addr);
    }

    fn resize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        return std.heap.c_allocator.rawResize(memory, alignment, new_len, ret_addr);
    }

    fn remap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        return std.heap.c_allocator.rawRemap(memory, alignment, new_len, ret_addr);
    }

    fn free(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        std.heap.c_allocator.rawFree(memory, alignment, ret_addr);
    }
};

test "a read allocates no block of its own, answered in the call or waiting" {
    var counting: Counting = .{};
    var page: rounds_lib.Page = undefined;
    try page.startWith("https://str652-waiting-count.test", counting.allocator());
    defer page.end();
    // Four queues of 1,000 reads: each one's own growth and the evaluation are what is left.
    for ([_]struct { name: []const u8, setup: []const u8, reads: []const u8, settle: []const u8 }{
        .{
            .name = "queued",
            .setup = "globalThis.reader = new ReadableStream({ start(c) { for (let i = 0; i < 1100; i++) c.enqueue(i); } }, { highWaterMark: 2000 }).getReader(); for (let i = 0; i < 100; i++) reader.read(); 'ok'",
            .reads = "for (let i = 0; i < 1000; i++) reader.read(); 'ok'",
            .settle = "'ok'",
        },
        .{
            .name = "waiting",
            .setup = "globalThis.reader = new ReadableStream({ start(c) { globalThis.ctl = c; } }, { highWaterMark: 0 }).getReader(); for (let i = 0; i < 100; i++) reader.read(); 'ok'",
            .reads = "for (let i = 0; i < 1000; i++) reader.read(); 'ok'",
            .settle = "for (let i = 0; i < 1100; i++) ctl.enqueue(i); 'ok'",
        },
        .{
            .name = "waiting, then closed together",
            .setup = "globalThis.reader = new ReadableStream({ start(c) { globalThis.ctl = c; } }, { highWaterMark: 0 }).getReader(); for (let i = 0; i < 100; i++) reader.read(); 'ok'",
            .reads = "for (let i = 0; i < 1000; i++) reader.read(); 'ok'",
            .settle = "ctl.close(); 'ok'",
        },
    }) |case| {
        try rounds_lib.expectEval(page.realm, case.setup, "ok");
        try turns(&page);
        const before = counting.blocks;
        try rounds_lib.expectEval(page.realm, case.reads, "ok");
        const read = counting.blocks - before;
        try rounds_lib.expectEval(page.realm, case.settle, "ok");
        const settled = counting.blocks - before - read;
        try turns(&page);
        if (read > 100 or settled > 100) {
            std.debug.print("{s}: {d} blocks for 1000 reads, {d} to settle them\n", .{ case.name, read, settled });
            return error.TooManyBlocks;
        }
    }
}

/// `source` run while V8's incremental marking is on, then two full
/// collections. False when the marking ended before `source` did, which
/// proves nothing.
fn whileMarking(page: *rounds_lib.Page, source: []const u8) !bool {
    const isolate = page.isolate();
    ffi.v8_Isolate_Enter(isolate);
    defer ffi.v8_Isolate_Exit(isolate);
    try testing.expect(ffi.v8_test_Isolate_StartIncrementalMarking(isolate));
    try rounds_lib.expectEval(page.realm, source, "ok");
    const marking = ffi.v8_test_Isolate_CppHeapIsMarking(isolate);
    for (0..2) |_| {
        ffi.v8_Isolate_RequestGarbageCollection(isolate);
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
    }
    return marking;
}

test "reads that begin to wait while V8 marks survive two full collections" {
    for (0..4) |_| {
        var page: rounds_lib.Page = undefined;
        try page.start("https://str652-waiting-marking.test");
        defer page.end();
        // Live objects, so that the marking has work left; a reader V8 may have marked by then, one it has not seen, and an iterator.
        try rounds_lib.expectEval(page.realm,
            \\globalThis.ballast = Array.from({ length: 200000 }, (_, i) => ({ i }));
            \\globalThis.told = [];
            \\globalThis.open = () => { let ctl; const stream = new ReadableStream({ start(c) { ctl = c; } }); return { ctl, stream }; };
            \\globalThis.old = open(); old.reader = old.stream.getReader();
            \\globalThis.iterated = open(); iterated.it = iterated.stream.values();
            \\globalThis.bytes = {}; bytes.reader = new ReadableStream({ type: 'bytes', start(c) { bytes.ctl = c; } }).getReader({ mode: 'byob' });
            \\'ok'
        , "ok");
        try turns(&page);
        const marked = try whileMarking(&page,
            \\const tell = (name) => (r) => told.push(name + ' ' + r.value);
            \\globalThis.fresh = open(); fresh.reader = fresh.stream.getReader();
            \\for (let i = 0; i < 20; i++) { old.reader.read().then(tell('old')); fresh.reader.read().then(tell('fresh')); }
            \\iterated.it.next().then(tell('iterated'));
            \\bytes.reader.read(new Uint8Array(1)).then(tell('bytes'));
            \\'ok'
        );
        if (!marked) continue;
        try rounds_lib.expectEval(page.realm,
            \\for (let i = 0; i < 20; i++) { old.ctl.enqueue(i); fresh.ctl.enqueue(i); }
            \\iterated.ctl.enqueue('i'); bytes.ctl.enqueue(new Uint8Array([7]));
            \\'ok'
        , "ok");
        try turns(&page);
        try rounds_lib.expectEval(page.realm,
            \\const of = (name) => told.filter((t) => t.startsWith(name)).map((t) => t.split(' ')[1]).join();
            \\[of('old'), of('fresh'), of('iterated'), of('bytes')].join('|')
        , "0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19|0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19|i|7");
        return;
    }
    return error.Inconclusive;
}

const library =
    \\globalThis.told = [];
    \\globalThis.open = (type) => { let ctl; const stream = new ReadableStream({ type, start(c) { ctl = c; } }); return [stream.getReader(type && { mode: 'byob' }), ctl]; };
    \\globalThis.say = (name, promise) => { promise.then((r) => told.push(name + ' ' + (r.done ? 'done' : r.value)), (e) => told.push(name + ' threw ' + (e.name ?? e))); };
    \\// Script between two settles: each result's `then` is looked up as its promise is resolved.
    \\globalThis.between = (steps, run) => {
    \\  let n = 0;
    \\  Object.defineProperty(Object.prototype, 'then', { configurable: true, get() { n++; const now = n; told.push('settle ' + now); steps(now); return undefined; } });
    \\  try { run(); } finally { delete Object.prototype.then; }
    \\  told.push('settled ' + n);
    \\};
    \\'ok'
;

/// `source`'s log, once its microtasks have run.
fn expectTold(page: *rounds_lib.Page, source: []const u8, want: []const u8) !void {
    try rounds_lib.expectEval(page.realm, "told.length = 0; 'ok'", "ok");
    try rounds_lib.expectEval(page.realm, source, "ok");
    try turns(page);
    rounds_lib.expectEval(page.realm, "told.join('\\n')", want) catch |err| {
        std.debug.print("after: {s}\n", .{source});
        return err;
    };
}

test "requests taken out of the queue together settle in its order, with script between two of them" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-waiting-order.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    try rounds_lib.expectEval(page.realm, library, "ok");
    // ReadableStreamClose steps 6.1 and 6.2 take the list out, then run each request's close steps: a reader released between two of them
    // has none left to reject, and its own next read is refused.
    try expectTold(&page,
        \\{ const [r, c] = open(); for (const n of 'abc') say(n, r.read());
        \\  between((n) => { if (n === 1) { r.releaseLock(); say('late', r.read()); } }, () => c.close()); }
        \\'ok'
    ,
        \\settle 1
        \\settle 2
        \\settle 3
        \\settled 3
        \\late threw TypeError
        \\a done
        \\b done
        \\c done
    );
    // Nothing but the stream's steps knows the promises of the reads yet to settle: a full collection between two leaves them.
    try expectTold(&page,
        \\{ let [r, c] = open(); for (const n of 'abcd') say(n, r.read());
        \\  between((n) => { if (n === 2) { r.releaseLock(); r = null; collectNow(); } }, () => c.close()); }
        \\'ok'
    ,
        \\settle 1
        \\settle 2
        \\settle 3
        \\settle 4
        \\settled 4
        \\a done
        \\b done
        \\c done
        \\d done
    );
    // An error's steps and a release's look up no `then`.
    try expectTold(&page,
        \\{ const [r, c] = open(); for (const n of 'abc') say(n, r.read()); c.error(new RangeError('x')); }
        \\{ const [r] = open(); for (const n of 'def') say(n, r.read()); r.releaseLock(); }
        \\'ok'
    ,
        \\a threw RangeError
        \\b threw RangeError
        \\c threw RangeError
        \\d threw TypeError
        \\e threw TypeError
        \\f threw TypeError
    );
    // One chunk a request, and script between two chunks: the reads still in the queue are the reader's.
    try expectTold(&page,
        \\{ const [r, c] = open(); for (const n of 'abc') say(n, r.read());
        \\  between((n) => { if (n === 1) { collectNow(); c.enqueue('second'); r.releaseLock(); } }, () => c.enqueue('first')); }
        \\'ok'
    ,
        \\settle 1
        \\settle 2
        \\settled 2
        \\b second
        \\c threw TypeError
        \\a first
    );
    // The same with a BYOB reader's requests, which cancel() completes.
    try expectTold(&page,
        \\{ let [r] = open('bytes'); for (const n of 'abc') say(n, r.read(new Uint8Array(1)));
        \\  between((n) => { if (n === 1) { const mine = r; r = null; mine.releaseLock(); collectNow(); } }, () => r.cancel()); }
        \\'ok'
    ,
        \\settle 1
        \\settle 2
        \\settle 3
        \\settled 3
        \\a done
        \\b done
        \\c done
    );
}

test "a read its own pull() answers is answered in the call, and one that waits is not settled twice" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-waiting-pull.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, library, "ok");
    try expectTold(&page,
        \\{ let i = 0; const r = new ReadableStream({ pull(c) { told.push('pull ' + i); c.enqueue(i++); } }, { highWaterMark: 0 }).getReader();
        \\  Promise.resolve().then(() => { say('a', r.read()); say('b', r.read()); told.push('read'); }); }
        \\'ok'
    ,
        \\pull 0
        \\read
        \\pull 1
        \\a 0
        \\b 1
    );
    // The request is out of the queue when its result's `then` runs: closing the stream from there finds none to settle.
    try expectTold(&page,
        \\{ const [r, c] = open(); say('a', r.read()); between((n) => { if (n === 1) c.close(); }, () => c.enqueue('chunk')); say('b', r.read()); }
        \\'ok'
    ,
        \\settle 1
        \\settled 1
        \\a chunk
        \\b done
    );
}

test "a reader nobody can reach takes its waiting reads with it" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-waiting-collected.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    for ([_]struct { []const u8, []const u8 }{
        .{ "read()", "const reader = new ReadableStream().getReader(); reader.read().then(() => reader); reader.read().then(() => reader);" },
        .{ "read(view)", "const reader = new ReadableStream({ type: 'bytes' }).getReader({ mode: 'byob' }); reader.read(new Uint8Array(1)).then(() => reader);" },
    }) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 500; i++) {{ {s} }} 'ok'", .{case[1]});
        defer testing.allocator.free(source);
        // A stream, its controller and its reader.
        try testing.expect(try collect_now.expectCollectedLater(&page, case[0], source, 1500));
    }
}

test "what a page put on Object.prototype sees of a read's result" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-waiting-prototype.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, library, "ok");
    // CreateDataPropertyOrThrow (WebIDL 3.2.17) calls no setter; Get(resolution, "then") is one look-up at each resolution, in the call that
    // resolves.
    try expectTold(&page,
        \\const own = (o) => Reflect.ownKeys(o).map((k) => k + '=' + Object.getOwnPropertyDescriptor(o, k).value).join();
        \\for (const name of ['value', 'done']) Object.defineProperty(Object.prototype, name, { __proto__: null, configurable: true, get() { return 'inherited'; }, set() { told.push('set ' + name); } });
        \\Object.defineProperty(Object.prototype, 'then', { __proto__: null, configurable: true, get() { told.push('then of ' + own(this)); return undefined; } });
        \\try {
        \\  const queued = new ReadableStream({ start(c) { c.enqueue('q'); c.close(); } }).getReader();
        \\  queued.read(); told.push('queued'); queued.read(); told.push('closed');
        \\  const [waiting, ctl] = open(); waiting.read(); waiting.read(); told.push('waiting'); ctl.enqueue('w'); told.push('enqueued'); ctl.close(); told.push('closed');
        \\  const [byob, bytes] = open('bytes'); byob.read(new Uint8Array(1)); told.push('byob waiting'); bytes.enqueue(new Uint8Array([5])); told.push('enqueued');
        \\  const [, later] = [0, 0], it = new ReadableStream({ start(c) { globalThis.itc = c; } }).values(); it.next(); told.push('next waiting'); itc.enqueue('n'); told.push('enqueued');
        \\} finally { delete Object.prototype.then; delete Object.prototype.value; delete Object.prototype.done; }
        \\'ok'
    ,
        \\then of done=false,value=q
        \\queued
        \\then of done=true,value=undefined
        \\closed
        \\waiting
        \\then of done=false,value=w
        \\enqueued
        \\then of done=true,value=undefined
        \\closed
        \\byob waiting
        \\then of done=false,value=5
        \\enqueued
        \\next waiting
        \\then of value=n,done=false
        \\enqueued
    );
    // A `then` that is a function is called, in a job, with what settles the promise: its answer is the read's.
    try expectTold(&page,
        \\const [r, c] = open(); const read = r.read();
        \\Object.prototype.then = function (resolve) { told.push('called for ' + this.value); delete Object.prototype.then; resolve({ done: false, value: 'another' }); };
        \\c.enqueue('chunk'); told.push('enqueued'); say('read', read);
        \\'ok'
    ,
        \\enqueued
        \\called for chunk
        \\read another
    );
}
