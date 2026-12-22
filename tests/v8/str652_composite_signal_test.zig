//! A signal of AbortSignal.any() stays while it has something to do when a source is aborted, and no longer (GitHub #820).
//!
//! DOM 3.2.1 "Garbage collection": "A non-aborted dependent AbortSignal object must not be garbage collected while its source signals is
//! non-empty and it has registered event listeners for its abort event or its abort algorithms is non-empty." A page keeps the controller and
//! lets go of the signal it made of it, so nothing but the source can keep that one.
//!
//! The source does, by a link the collector follows and by no root: with sources nobody can reach the signal goes too, and with its last
//! listener and algorithm gone it is any other object. The counts pin that side.

const std = @import("std");
const testing = std.testing;
const protocol = @import("engine");
const rounds_lib = @import("handle_rounds.zig");
const collect_now = @import("collect_now.zig");

fn turns(page: *rounds_lib.Page) !void {
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
}

test "a signal of any() that script let go of hears of the abort, and what it was given to does" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-composite.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    try rounds_lib.expectEval(page.realm,
        \\globalThis.told = { listener: 0, handler: 0, pipe: 0, called: 0, ofAnother: 0, ofTwo: 0, later: 0 };
        \\globalThis.a = new AbortController(); globalThis.b = new AbortController(); globalThis.target = new EventTarget(); globalThis.kept = [];
        \\for (let i = 0; i < 20; i++) {
        \\  AbortSignal.any([a.signal]).addEventListener('abort', () => told.listener++);
        \\  AbortSignal.any([a.signal]).onabort = () => told.handler++;
        \\  new ReadableStream().pipeTo(new WritableStream({ abort() { told.pipe++; } }), { signal: AbortSignal.any([a.signal]) }).catch(() => {});
        \\  target.addEventListener('x', () => told.called++, { signal: AbortSignal.any([a.signal]) });
        \\  AbortSignal.any([AbortSignal.any([a.signal])]).addEventListener('abort', () => told.ofAnother++);
        \\  AbortSignal.any([new AbortController().signal, a.signal, b.signal]).addEventListener('abort', () => told.ofTwo++);
        \\  kept.push(AbortSignal.any([a.signal]));
        \\}
        \\'ok'
    , "ok");
    try turns(&page);
    try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    // One that a collection found with nothing to do, kept by script alone, is the source's from its first listener on.
    try rounds_lib.expectEval(page.realm, "for (const s of kept.splice(0)) s.addEventListener('abort', () => told.later++); 'ok'", "ok");
    for (0..2) |_| {
        try turns(&page);
        try rounds_lib.expectEval(page.realm, "collectNow(); 'ok'", "ok");
    }
    try rounds_lib.expectEval(page.realm, "a.abort(); target.dispatchEvent(new Event('x')); JSON.stringify(told)",
        \\{"listener":20,"handler":20,"pipe":20,"called":0,"ofAnother":20,"ofTwo":20,"later":20}
    );
}

test "a signal of any() goes with sources nobody can reach, with its abort, and with its last listener" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-composite-gone.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    try rounds_lib.expectEval(page.realm, "globalThis.a = new AbortController(); globalThis.target = new EventTarget(); 'ok'", "ok");
    var held = false;
    for ([_]struct { []const u8, usize, []const u8, usize }{
        .{ "of a controller nobody can reach", 10000, "AbortSignal.any([new AbortController().signal]).addEventListener('abort', () => {});", 3 },
        .{ "of a controller only its listener reaches", 2000, "const c = new AbortController(); AbortSignal.any([c.signal]).addEventListener('abort', () => c);", 3 },
        .{ "that a listener was given, of such a controller", 2000, "const t = new EventTarget(); t.addEventListener('x', () => t, { signal: AbortSignal.any([new AbortController().signal]) });", 4 },
        .{ "with nothing to do", 2000, "AbortSignal.any([a.signal]);", 1 },
        .{ "with its listener removed", 2000, "const s = AbortSignal.any([a.signal]), f = () => {}; s.addEventListener('abort', f); s.removeEventListener('abort', f);", 1 },
        .{ "with its handler gone", 2000, "const s = AbortSignal.any([a.signal]); s.onabort = () => {}; s.onabort = null;", 1 },
        .{ "whose listener's target dropped it", 2000, "const f = () => {}; target.addEventListener('x', f, { signal: AbortSignal.any([a.signal]) }); target.removeEventListener('x', f);", 1 },
        .{ "that listens to another event", 2000, "AbortSignal.any([a.signal]).addEventListener('other', () => {});", 1 },
        .{ "that is aborted", 2000, "const c = new AbortController(); AbortSignal.any([c.signal, a.signal]).addEventListener('abort', () => {}); c.abort();", 3 },
    }) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < {d}; i++) {{ {s} }} 'ok'", .{ case[1], case[2] });
        defer testing.allocator.free(source);
        if (!try collect_now.expectCollectedLater(&page, case[0], source, case[1] * case[3])) held = true;
    }
    if (held) return error.HeldForGood;
}
