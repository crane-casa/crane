//! A stream's constructor uses the object V8 made for the call (lane str652,
//! GitHub #652).
//!
//! WebIDL 3.7.2 [[Construct]]: "Let O be the result of internally creating a
//! new object implementing I", then the constructor steps "with O as the this
//! value", and O is the result. V8 makes O before the binding is called. A
//! stream's steps draw an edge between the stream and its controller, and an
//! edge needs the stream's wrapper: the binding had not bound O to anything
//! yet, so a second object was made for the edge and became the result, and O
//! was left for the collector - two objects, two prototypes set, for one
//! `new ReadableStream()`. The steps bind O as soon as they have made the
//! stream now (engine.bindConstructed).
//!
//! The first test counts the objects set aside and fails without the change;
//! the others pin what the result must be, and pass with and without it.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const rounds_lib = @import("handle_rounds.zig");
const collect = @import("collect_now.zig");
const protocol = @import("engine");
const v8 = @import("v8");

fn setAside() u64 {
    return v8.protocol_agents.readPathCountsOfCurrent().receivers_set_aside;
}

fn check(cases: []const struct { script: []const u8, expected: []const u8 = "ok" }) !void {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    for (cases) |case| rounds_lib.expectEval(page.realm, case.script, case.expected) catch |err| {
        std.debug.print("{s}\n", .{case.script});
        return err;
    };
}

test "constructing a stream, a reader or a writer makes one object" {
    if (builtin.mode != .debug) return error.SkipZigTest; // the counter is Debug's
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, "globalThis.made = []; for (let i = 0; i < 10; i++) made.push(new ReadableStream({ type: 'bytes' }), new WritableStream()); 'ok'", "ok");
    const constructions = [_][]const u8{
        "new ReadableStream()",
        "new ReadableStream({ type: 'bytes', start() {}, pull() {} })",
        "new WritableStream({ start() {}, write() {} })",
        "new TransformStream({ start() {}, transform() {} })",
        "new ReadableStreamDefaultReader(new ReadableStream())",
        "new ReadableStreamBYOBReader(made[2 * i])",
        "new WritableStreamDefaultWriter(made[2 * i + 1])",
        "new (class extends ReadableStream {})()",
        "Reflect.construct(TransformStream, [], class {})",
    };
    var wrong = false;
    for (constructions) |construction| {
        const script = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 10; i++) {s}; 'ok'", .{construction});
        defer testing.allocator.free(script);
        const before = setAside();
        try rounds_lib.expectEval(page.realm, script, "ok");
        const set_aside = setAside() - before;
        if (set_aside == 0) continue;
        wrong = true;
        std.debug.print("{s}: {d} objects set aside in ten constructions\n", .{ construction, set_aside });
    }
    if (wrong) return error.TwoObjects;
}

test "the result has NewTarget's prototype" {
    try check(&.{
        .{ .script = "globalThis.Mine = class extends ReadableStream { get mine() { return 'mine'; } }; const a = new Mine(); String([Object.getPrototypeOf(a) === Mine.prototype, a.mine, a instanceof ReadableStream, a.locked])", .expected = "true,mine,true,false" },
        .{ .script = "globalThis.Other = function () {}; const b = Reflect.construct(WritableStream, [], Other); String([Object.getPrototypeOf(b) === Other.prototype, Object.getOwnPropertyDescriptor(WritableStream.prototype, 'locked').get.call(b)])", .expected = "true,false" },
        // A `prototype` that is no object: the interface's own.
        .{ .script = "Other.prototype = 5; String(Object.getPrototypeOf(Reflect.construct(TransformStream, [], Other)) === TransformStream.prototype)", .expected = "true" },
        .{ .script = "globalThis.Reader = class extends ReadableStreamDefaultReader { constructor(s) { super(s); this.own = 1; } }; const r = new Reader(a); String([r.own, a.locked, Object.getPrototypeOf(r) === Reader.prototype])", .expected = "1,true,true" },
        .{ .script = "Reader.prototype.release = function () { this.releaseLock(); return this; }; String([r.release() === r, a.locked])", .expected = "true,false" },
    });
}

test "a construction inside another binds its own object" {
    try check(&.{
        .{ .script = "globalThis.Outer = class extends ReadableStream {}; globalThis.Inner = class extends ReadableStream {}; const seen = []; 'ok'" },
        // In a member's getter, before the outer stream is made.
        .{ .script = "const o1 = new Outer({ get pull() { seen.push(new Inner()); } }); String([Object.getPrototypeOf(o1) === Outer.prototype, Object.getPrototypeOf(seen[0]) === Inner.prototype, o1 !== seen[0]])", .expected = "true,true,true" },
        // In start(), after it.
        .{ .script = "let c2; const o2 = new Outer({ start(c) { c2 = c; seen.push(new Inner({ start(inner) { inner.enqueue('inner'); } })); c.enqueue('outer'); } }); String([Object.getPrototypeOf(o2) === Outer.prototype, Object.getPrototypeOf(seen[1]) === Inner.prototype, o2 !== seen[1], c2.desiredSize])", .expected = "true,true,true,0" },
        .{ .script = "globalThis.got = []; for (const s of [o2, seen[1]]) s.getReader().read().then((r) => got.push(r.value)); 'ok'" },
        // Streams a platform object's own steps make are no receiver of its.
        .{ .script = "const t = new (class T extends TransformStream {})(); String([Object.getPrototypeOf(t.readable) === ReadableStream.prototype, Object.getPrototypeOf(t.writable) === WritableStream.prototype, t.readable === t.readable])", .expected = "true,true,true" },
        .{ .script = "const d = new TextDecoderStream(); String([d instanceof TextDecoderStream, d.readable instanceof ReadableStream, d.writable instanceof WritableStream, d instanceof TransformStream])", .expected = "true,true,true,false" },
    });
}

test "a constructor that throws once its stream is bound leaves nothing alive" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try collect.install(&page);
    defer collect.watched = null;
    const cases = [_]struct { name: []const u8, source: []const u8, made: usize }{
        .{ .name = "readable", .source = "let n = 0; for (let i = 0; i < 100; i++) try { new ReadableStream({ start() { throw 1; } }); } catch { n++; } collectNow(); String(n)", .made = 200 },
        .{ .name = "bytes", .source = "let n = 0; for (let i = 0; i < 100; i++) try { new ReadableStream({ type: 'bytes', start() { throw 1; } }); } catch { n++; } collectNow(); String(n)", .made = 200 },
        .{ .name = "writable", .source = "let n = 0; for (let i = 0; i < 100; i++) try { new WritableStream({ start() { throw 1; } }); } catch { n++; } collectNow(); String(n)", .made = 200 },
        .{ .name = "subclass", .source = "class S extends ReadableStream {}; let n = 0; for (let i = 0; i < 100; i++) try { new S({ start() { throw 1; } }); } catch { n++; } collectNow(); String(n)", .made = 200 },
    };
    var wrong = false;
    for (cases) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "{{ {s}; }} 'ok'", .{case.source});
        defer testing.allocator.free(source);
        if (!try collect.expectCollected(&page, case.name, source, case.made)) wrong = true;
    }
    // Each side of a transform stream waits a turn for its startPromise, and
    // that turn holds the stream (InternalPromise.reactInJob): it goes after it.
    if (!try collect.expectCollectedLater(&page, "transform", "{ let n = 0; for (let i = 0; i < 100; i++) try { new TransformStream({ start() { throw 1; } }); } catch { n++; } collectNow(); } 'ok'", 600)) wrong = true;
    if (wrong) return error.LeftAlive;
}

test "a controller start() kept outlives a construction that threw, and answers" {
    try check(&.{
        .{ .script = "let kept; try { new ReadableStream({ start(c) { kept = c; throw 1; } }); } catch {} String([kept.desiredSize, kept instanceof ReadableStreamDefaultController])", .expected = "1,true" },
        .{ .script = "kept.enqueue('x'); kept.close(); let threw = 0; try { kept.enqueue('y'); } catch (e) { threw = e.name; } String(threw)", .expected = "TypeError" },
        .{ .script = "let sink; try { new WritableStream({ start(c) { sink = c; throw 1; } }); } catch {} sink.error('e'); String(sink.signal.aborted)", .expected = "false" },
    });
}

test "a refused reader or writer is never made" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, "const r = new ReadableStream(), w = new WritableStream(); r.getReader(); w.getWriter(); globalThis.refused = (f) => { try { f(); return 'made'; } catch (e) { return e.name; } }; 'ok'", "ok");
    const before = page.scope.slab.stats().total_allocated;
    try rounds_lib.expectEval(page.realm, "String([refused(() => new ReadableStreamDefaultReader(r)), refused(() => new ReadableStreamBYOBReader(r)), refused(() => new ReadableStreamBYOBReader(new ReadableStream())), refused(() => new WritableStreamDefaultWriter(w))])", "TypeError,TypeError,TypeError,TypeError");
    // The third's own stream and its controller.
    try testing.expectEqual(before + 2, page.scope.slab.stats().total_allocated);
}
