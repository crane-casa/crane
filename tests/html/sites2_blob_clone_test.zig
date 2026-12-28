//! A structured clone of a Blob or a File has the bytes of the one it was made of, which never change: they are not copied, however many there are
//! (runtime.SerializedAttachments). A page hands large ones to its workers.
//!
//! - Counted: a clone of a large one costs what a clone of a small one does.
//! - Said: the clone's bytes, type and name, after the first one has gone, and in a message's receiver.

const std = @import("std");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const probe = @import("refcount_probe.zig");
const Page = probe.Page;

fn clone(page: *const Page, comptime which: []const u8) !void {
    try page.run("for (let i = 0; i < 20; i++) structuredClone(" ++ which ++ ");");
}

fn cost() !void {
    var page = try Page.open("");
    defer page.close();
    try page.run(
        \\globalThis.small = { b: new Blob(['x'], { type: 'a/b' }), f: new File(['y'], 'n.txt') };
        \\const bytes = new Uint8Array(1 << 20).fill(7);
        \\globalThis.large = { b: new Blob([bytes], { type: 'a/b' }), f: new File([bytes, 'y'], 'n.txt') };
        \\for (let i = 0; i < 20; i++) structuredClone(small), structuredClone(large);
    );
    const small = try instruction_count.perCall(1, 3, clone, .{ &page, "small" });
    const large = try instruction_count.perCall(1, 3, clone, .{ &page, "large" });
    errdefer std.debug.print("20 clones: {d} instructions for two bytes, {d} for two million\n", .{ small, large });
    try testing.expect(large < small + small / 5);
}

test "a clone of a large Blob costs what one of a small one does" {
    try probe.onFreshThread(cost);
}

fn said() !void {
    const page = try Page.open("");
    defer page.close();
    try page.run(
        \\globalThis.told = [];
        \\const say = async (name, b) => told.push(`${name}: ${b.constructor.name} ${b.type} ${b.size} ${b.name ?? ''} ${b.lastModified ?? ''} ${[...new Uint8Array(await b.slice(-3).arrayBuffer())]}`);
        \\let first = { b: new Blob([new Uint8Array([1, 2, 3, 4])], { type: 'A/b;c=D' }), f: new File(['xyz'], 'n.txt', { type: 'text/plain', lastModified: 5 }) };
        \\const one = structuredClone(first); first = null;
        \\say('blob', one.b); say('file', one.f); say('of a clone', structuredClone(structuredClone(one.f))); say('of a slice', structuredClone(one.b.slice(1, 3, 'c/d')));
        \\{ const { port1, port2 } = new MessageChannel(); port2.onmessage = (e) => { say('message', e.data.b); port2.close(); }; port1.postMessage(one); }
        \\globalThis.later = one;
    );
    try page.settle();
    try page.run("structuredClone(later).f.text().then((text) => told.push(text));");
    for (0..3) |_| _ = try page.browser.runEventLoopBlocking(5);
    try page.expect("told.sort().join(' | ')", "blob: Blob a/b;c=d 4   2,3,4 | file: File text/plain 3 n.txt 5 120,121,122 | message: Blob a/b;c=d 4   2,3,4 | of a clone: File text/plain 3 n.txt 5 120,121,122 | of a slice: Blob c/d 2   2,3 | xyz");
}

test "a clone is of its first one's bytes, type and name, wherever it goes" {
    try probe.onFreshThread(said);
}
