//! A signal's abort steps go over its algorithms where it lists them (GitHub #819).
//!
//! DOM 3.3 "run the abort steps" runs each algorithm of a signal, then empties the list. What one of them does can take another off the
//! signal: a pipe ends, a listener is removed, a response is collected, and its owner frees what the algorithm runs on. So one that is removed
//! before its turn is not run. One that is given to the signal meanwhile is not taken ("add an algorithm" step 1: the signal is aborted). And
//! the signal stays to the end of its steps, and so do the signals whose steps come after its own, though script lets go of them there and
//! collects.

const std = @import("std");
const testing = std.testing;
const protocol = @import("engine");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const dom = @import("dom");
const rounds_lib = @import("handle_rounds.zig");
const collect_now = @import("collect_now.zig");

/// Algorithms of one signal, each telling its name as it runs.
const Algorithms = struct {
    signal: *runtime.Instance,
    each: [names.len]Named = undefined,
    told: [64]u8 = undefined,
    length: usize = 0,

    const names = "abcdef";
    const Named = struct { name: u8, all: *Algorithms };

    fn tell(self: *Algorithms, what: u8) void {
        self.told[self.length] = what;
        self.length += 1;
    }

    fn add(self: *Algorithms, name: u8) !void {
        const named = &self.each[std.mem.indexOfScalar(u8, names, name).?];
        named.* = .{ .name = name, .all = self };
        try dom.abort_algorithms.add(self.signal, .{ .ctx = named, .run = run, .drop = drop });
    }

    /// Whether `name`'s was still the signal's: '+' or '-'.
    fn takeOff(self: *Algorithms, name: u8) void {
        self.tell(if (dom.abort_algorithms.removeListed(self.signal, &self.each[std.mem.indexOfScalar(u8, names, name).?])) '+' else '-');
    }

    fn run(ctx: *anyopaque) void {
        const named: *Named = @ptrCast(@alignCast(ctx));
        const self = named.all;
        self.tell(named.name);
        switch (named.name) {
            // Itself: it runs. One to come, whose owner asks; one to come, whose owner does not. Then one the signal is given now.
            'a' => {
                self.takeOff('a');
                self.takeOff('b');
                dom.abort_algorithms.remove(self.signal, &self.each[2]);
                self.add('f') catch self.tell('?');
            },
            // One that has run, and one the signal did not take.
            'd' => {
                self.takeOff('a');
                self.takeOff('f');
            },
            else => {},
        }
    }

    fn drop(ctx: *anyopaque) void {
        const named: *Named = @ptrCast(@alignCast(ctx));
        named.all.tell('!');
    }
};

test "an algorithm removed before its turn in the abort steps is not run, and none is taken meanwhile" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-signal-walk.test");
    defer page.end();
    const signal = try interfaces.AbortSignal.init(std.heap.c_allocator, page.realm);
    var algorithms: Algorithms = .{ .signal = signal };
    for ("abcde") |name| try algorithms.add(name);
    try dom.abort_algorithms.signalAbort(signal, .undefined, .unasked);
    try testing.expectEqualStrings("a-+d--e", algorithms.told[0..algorithms.length]);
    // The steps are over, and nothing is left to drop.
    runtime.Instance.deinit(signal);
    try testing.expectEqualStrings("a-+d--e", algorithms.told[0..algorithms.length]);
}

test "a signal that is freed with algorithms of its own drops each once" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-signal-drop.test");
    defer page.end();
    const signal = try interfaces.AbortSignal.init(std.heap.c_allocator, page.realm);
    var algorithms: Algorithms = .{ .signal = signal };
    for ("bce") |name| try algorithms.add(name);
    algorithms.takeOff('c');
    algorithms.takeOff('c');
    runtime.Instance.deinit(signal);
    try testing.expectEqualStrings("+-!!", algorithms.told[0..algorithms.length]);
}

test "signals that script lets go of inside their abort steps run them to the end" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-signal-kept.test");
    defer page.end();
    try collect_now.install(&page);
    defer collect_now.watched = null;
    // Nothing keeps the two signals but the steps themselves: an aborted one is nobody's, and each callback collects.
    try rounds_lib.expectEval(page.realm,
        \\globalThis.log = []; globalThis.a = new AbortController();
        \\{
        \\  const first = AbortSignal.any([a.signal]), second = AbortSignal.any([a.signal]);
        \\  for (const [name, signal] of [['one', first], ['two', first], ['three', second], ['four', second]])
        \\    new ReadableStream().pipeTo(new WritableStream({ abort() { collectNow(); log.push(name); } }), { signal }).catch(() => {});
        \\  first.addEventListener('abort', () => { collectNow(); log.push('first'); });
        \\  second.addEventListener('abort', () => { collectNow(); log.push('second'); });
        \\}
        \\'ok'
    , "ok");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "a.abort(); log.join()", "one,two,first,three,four,second");
}
