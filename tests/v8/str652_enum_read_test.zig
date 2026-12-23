//! WebIDL 3.2.24: a string is one of an enumeration's values exactly, or the conversion throws. A dictionary's member of an enumeration type
//! is compared where it is read (lane str652, GitHub #652): the string took a block of the heap for as long as the comparison. Counted beside
//! the same dictionary without the member.

const std = @import("std");
const testing = std.testing;
const protocol = @import("engine");
const rounds_lib = @import("handle_rounds.zig");
const Counting = @import("counting_allocator.zig").Counting;

test "an enumeration's string is compared with no copy made of it" {
    var counting: Counting = .{};
    var page: rounds_lib.Page = undefined;
    try page.startWith("https://str652-enum-read.test", counting.allocator());
    defer page.end();
    var blocks: [2]usize = undefined;
    for ([_][]const u8{ "{}", "{ endings: 'native' }" }, &blocks) |options, *made| {
        const source = try std.fmt.allocPrint(testing.allocator, "for (let i = 0; i < 1000; i++) new Blob([], {s}); 'ok'", .{options});
        defer testing.allocator.free(source);
        for (0..3) |_| {
            const before = counting.blocks;
            try rounds_lib.expectEval(page.realm, source, "ok");
            made.* = counting.blocks - before;
            for (0..2) |_| try protocol.performMicrotaskCheckpoint(page.agent);
        }
    }
    if (blocks[1] >= blocks[0] + 500) {
        std.debug.print("1,000 Blobs: {d} blocks with no option, {d} with an enumeration's value\n", .{ blocks[0], blocks[1] });
        return error.TooManyBlocks;
    }
}

test "only an enumeration's own values convert, whatever makes the string" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-enum-values.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm,
        \\const read = (endings) => { try { new Blob([], { endings }); return 'read'; } catch (e) { return e.name ?? String(e); } };
        \\[read('native'), read('transparent'), read(undefined), read({ toString() { return 'native'; } }), read(['native']),
        \\ read(''), read('nativ'), read('native '), read('transparent!'), read('transparent'.repeat(1000)), read('nativ\u00e9'), read('na\ud800ive'), read('Native'),
        \\ read(null), read(5), read(Symbol()), read({ toString() { throw new RangeError(); } }), read({ toString() { throw 'thrown'; } })].join()
    , "read,read,read,read,read,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,TypeError,RangeError,thrown");
}
