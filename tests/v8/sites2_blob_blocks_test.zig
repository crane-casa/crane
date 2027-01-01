//! A new Blob and a new File take few blocks of memory beside their objects (GitHub #2433): one for a Blob's data, its type and its bytes, one more for a File's state and
//! name, and none for what the call's arguments say, unless that is long. They took seven and five.
const std = @import("std");
const rounds = @import("handle_rounds.zig");
const Counting = @import("counting_allocator.zig").Counting;

const Row = struct { one: []const u8, blocks: usize };

test "a new Blob takes one block of memory, and a new File two" {
    var counting: Counting = .{};
    var page: rounds.Page = undefined;
    try page.startWith("https://sites2-blob-blocks.test", counting.allocator());
    defer page.end();
    try rounds.expectEval(page.realm, "globalThis.bytes = new Uint8Array(256); globalThis.long = 'x'.repeat(5000); globalThis.whole = new Blob([bytes]); 'ok'", "ok");
    var wrong = false;
    for ([_]Row{
        .{ .one = "new Blob()", .blocks = 1 },
        .{ .one = "new Blob(['head ', bytes, ' tail'], { type: 'text/plain' })", .blocks = 1 },
        .{ .one = "new Blob([bytes, whole, bytes], { type: 'Image/PNG', endings: 'transparent' })", .blocks = 1 },
        .{ .one = "new Blob([whole])", .blocks = 1 },
        .{ .one = "new File([bytes], 'f.bin', { lastModified: 1 })", .blocks = 2 },
        .{ .one = "new File(['some text'], 'a name.txt', { type: 'text/plain' })", .blocks = 2 },
        // The copy of a long text is one more.
        .{ .one = "new Blob([long])", .blocks = 2 },
    }) |row| {
        var source: [256]u8 = undefined;
        const script = try std.fmt.bufPrint(&source, "for (let i = 0; i < 1000; i++) {s}; 'ok'", .{row.one});
        // The first rounds make the realm's interface objects and grow its tables.
        for (0..2) |_| try rounds.expectEval(page.realm, script, "ok");
        const before = counting.blocks;
        try rounds.expectEval(page.realm, script, "ok");
        const made = counting.blocks - before;
        // (A collection's own, among a thousand.)
        if (made >= row.blocks * 1000 and made < row.blocks * 1000 + 100) continue;
        wrong = true;
        std.debug.print("{s}: {d} blocks for 1000\n", .{ row.one, made });
    }
    if (wrong) return error.NotAsManyBlocks;
}
