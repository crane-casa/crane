//! Which microtask each of script's reactions runs in, as a log (lane str652).
//!
//! A case's script reacts to promises (`told`) between two chains of its own
//! reactions (`turn('a', n)` before what is tested, `turn('b', n)` after), one
//! link a turn: a step that comes one turn early or late changes the log. The
//! expected logs are recorded on the code before a change, from the promises
//! the specification writes.

const std = @import("std");
const rounds_lib = @import("handle_rounds.zig");
const protocol = @import("engine");

pub const Case = struct { name: []const u8, source: []const u8, expected: []const u8 };

/// Script every case starts with: `turn('a', n)` logs a<n>..a1, one a turn;
/// `told(name, promise)` logs how the promise settled.
const prelude =
    \\globalThis.log = [];
    \\globalThis.turn = (n, k) => k && Promise.resolve().then(() => { log.push(n + k); turn(n, k - 1); });
    \\globalThis.told = (name, p) => p.then((v) => log.push(name + (v && 'done' in v ? ' ' + (v.done ? 'end' : v.value) : '')), (e) => log.push(name + '! ' + (e?.name ?? e)));
    \\'ok'
;

/// Every case in one page, in order; the logs that are not as expected are
/// printed.
pub fn expect(cases: []const Case) !void {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652.test");
    defer page.end();
    var wrong = false;
    for (cases) |case| {
        try rounds_lib.expectEval(page.realm, prelude, "ok");
        var source: [2500]u8 = undefined;
        const text = try std.fmt.bufPrint(&source, "{{ {s} }}\n'ok'", .{case.source});
        try rounds_lib.expectEval(page.realm, text, "ok");
        for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
        const got = try rounds_lib.evalOwned(page.realm, "log.join()");
        defer std.testing.allocator.free(got);
        if (std.mem.eql(u8, got, case.expected)) continue;
        std.debug.print("in the case: {s}\n  {s}\n", .{ case.name, got });
        wrong = true;
    }
    if (wrong) return error.WrongTurns;
}
