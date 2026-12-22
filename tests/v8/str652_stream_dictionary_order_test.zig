//! The order script sees a stream's underlying object read in (lane str652,
//! GitHub #777).
//!
//! `new ReadableStream(source)`, `new WritableStream(sink)` and `new
//! TransformStream(transformer)` convert their object to a dictionary first
//! (Streams 4.2.4 step 2, 5.2.4 step 2, 6.2.4 step 2) and look at a member the
//! specification reserves afterwards: "If underlyingSinkDict["type"] exists,
//! throw a RangeError" (5.2.4 step 3), "If transformerDict["readableType"]
//! exists, throw a RangeError" (6.2.4 step 3), and writableType (step 4). The
//! conversion is WebIDL 3.2.18's: every member is read, each once, in
//! lexicographical order, and the first Get or conversion that fails ends it
//! with that failure.
//!
//! A conversion written by hand threw the RangeError at the member itself, so
//! `write` was never read after `type`, and an object whose `write` getter
//! throws threw the wrong error.

const std = @import("std");
const testing = std.testing;
const rounds_lib = @import("handle_rounds.zig");

/// `make(members)`: what constructing a stream over an object with `members`
/// did - "<how it ended> <the members read, in order>". The object is a Proxy
/// that records each key asked of it. An entry of `members` that is a Throw is
/// a getter that throws its error.
const helpers =
    \\globalThis.Throw = class { constructor(error) { this.error = error; } };
    \\globalThis.made = (Stream, members) => {
    \\  const read = [];
    \\  const object = new Proxy(members, { get(target, key) {
    \\    read.push(String(key));
    \\    const value = target[key];
    \\    if (value instanceof Throw) throw value.error;
    \\    return value;
    \\  } });
    \\  let ended = 'made';
    \\  try { new Stream(object); } catch (e) {
    \\    ended = e.constructor === globalThis[e.name] ? e.name : 'an error of another realm';
    \\  }
    \\  return ended + ' ' + read.join();
    \\};
    \\'ok'
;

const readable = "autoAllocateChunkSize,cancel,pull,start,type";
const writable = "abort,close,start,type,write";
const transform = "cancel,flush,readableType,start,transform,writableType";

const Case = struct { script: []const u8, expected: []const u8 };

fn check(cases: []const Case) !void {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, helpers, "ok");
    var wrong = false;
    for (cases) |case| {
        const got = try rounds_lib.evalOwned(page.realm, case.script);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, case.expected, got)) continue;
        wrong = true;
        std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ case.script, case.expected, got });
    }
    if (wrong) return error.WrongOrder;
}

test "#777: a reserved member is refused once the whole object is read" {
    try check(&.{
        .{ .script = "made(WritableStream, { type: 'bytes' })", .expected = "RangeError " ++ writable },
        // Present, whatever its value: null too.
        .{ .script = "made(WritableStream, { type: null })", .expected = "RangeError " ++ writable },
        .{ .script = "made(TransformStream, { readableType: 'bytes' })", .expected = "RangeError " ++ transform },
        .{ .script = "made(TransformStream, { writableType: 0 })", .expected = "RangeError " ++ transform },
    });
}

test "#777: the first member that fails decides the error, a reserved one before it or not" {
    try check(&.{
        .{ .script = "made(WritableStream, { type: 'bytes', write: new Throw(new URIError()) })", .expected = "URIError " ++ writable },
        .{ .script = "made(WritableStream, { type: 'bytes', write: 5 })", .expected = "TypeError " ++ writable },
        .{ .script = "made(TransformStream, { readableType: 1, start: 2, transform: new Throw(new URIError()) })", .expected = "TypeError cancel,flush,readableType,start" },
        .{ .script = "made(TransformStream, { readableType: 1, writableType: new Throw(new EvalError()) })", .expected = "EvalError " ++ transform },
    });
}

test "a stream's object is read once a member, in WebIDL's order" {
    const functions = "{ start() {}, pull() {}, cancel() {}, write() {}, close() {}, abort() {}, transform() {}, flush() {} }";
    try check(&.{
        .{ .script = "made(ReadableStream, {})", .expected = "made " ++ readable },
        .{ .script = "made(WritableStream, {})", .expected = "made " ++ writable },
        .{ .script = "made(TransformStream, {})", .expected = "made " ++ transform },
        .{ .script = "made(ReadableStream, " ++ functions ++ ")", .expected = "made " ++ readable },
        .{ .script = "made(WritableStream, " ++ functions ++ ")", .expected = "made " ++ writable },
        .{ .script = "made(TransformStream, " ++ functions ++ ")", .expected = "made " ++ transform },
        .{ .script = "made(ReadableStream, { type: 'bytes', autoAllocateChunkSize: 1, pull() {} })", .expected = "made " ++ readable },
    });
}

test "a member that fails is the last one read" {
    try check(&.{
        // [EnforceRange] unsigned long long autoAllocateChunkSize.
        .{ .script = "made(ReadableStream, { autoAllocateChunkSize: -1 })", .expected = "TypeError autoAllocateChunkSize" },
        .{ .script = "made(ReadableStream, { autoAllocateChunkSize: Infinity })", .expected = "TypeError autoAllocateChunkSize" },
        .{ .script = "made(ReadableStream, { autoAllocateChunkSize: { valueOf() { throw new URIError(); } } })", .expected = "URIError autoAllocateChunkSize" },
        // A callback function type takes a function: null and an object are none.
        .{ .script = "made(ReadableStream, { cancel: null })", .expected = "TypeError autoAllocateChunkSize,cancel" },
        .{ .script = "made(ReadableStream, { cancel() {}, pull: {}, start: new Throw(new URIError()) })", .expected = "TypeError autoAllocateChunkSize,cancel,pull" },
        .{ .script = "made(ReadableStream, { cancel() {}, pull() {}, start: new Throw(new URIError()), type: 'x' })", .expected = "URIError autoAllocateChunkSize,cancel,pull,start" },
        // An enumeration: ToString, then one of its values.
        .{ .script = "made(ReadableStream, { type: 'other' })", .expected = "TypeError " ++ readable },
        .{ .script = "made(ReadableStream, { type: null })", .expected = "TypeError " ++ readable },
        .{ .script = "made(ReadableStream, { type: { toString() { throw new URIError(); } } })", .expected = "URIError " ++ readable },
        .{ .script = "made(WritableStream, { abort() {}, close: new Throw(new URIError()), start: 5 })", .expected = "URIError abort,close" },
        .{ .script = "made(TransformStream, { cancel() {}, flush: 'x' })", .expected = "TypeError cancel,flush" },
    });
}

test "a conversion that fails leaves no handle of what it had read" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, helpers, "ok");
    const scripts = [_][]const u8{
        "for (let i = 0; i < 10; i++) made(ReadableStream, { cancel() {}, pull() {}, start() {}, type: 'other' }); 'ok'",
        "for (let i = 0; i < 10; i++) made(WritableStream, { abort() {}, close() {}, start() {}, type: {}, write() {} }); 'ok'",
        "for (let i = 0; i < 10; i++) made(WritableStream, { abort() {}, close() {}, start() {}, type: 'x', write: 5 }); 'ok'",
        "for (let i = 0; i < 10; i++) made(TransformStream, { cancel() {}, flush() {}, readableType: Symbol(), start() {}, transform: new Throw(new URIError()) }); 'ok'",
    };
    for (scripts) |script| {
        const left = try rounds_lib.handleBytesPerRound(page.agent, page.realm, script, 8);
        testing.expectEqual(@as(i64, 0), left) catch |err| {
            std.debug.print("{s}\n", .{script});
            return err;
        };
    }
}
