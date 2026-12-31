//! What a style sheet is read into (GitHub #2263).
//!
//! The memory that a sheet's reading touched for the first time was about fourteen times its text: 9,562 pages of 4 KB for the 2.5 MB of a recorded page of a
//! forum. The list of a sheet's rules grew by copying itself, each @media rule had its query parsed for itself into 3.5 KB, though most of them say one of a few,
//! and the list of each name's rules had room for sixteen. What is counted is the bytes that are asked for while a sheet is read and its rules are filed,
//! whether they were given back or not.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const rules = dom.style.rules;
const Contents = dom.style.sheet.Contents;

/// An allocator that counts what is asked of it.
const Counting = struct {
    of: std.mem.Allocator,
    bytes: usize = 0,

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, at: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(context));
        self.bytes += len;
        return self.of.rawAlloc(len, alignment, at);
    }

    // (No list grows where it is: what a heap does with one that is as large as a sheet's.)
    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, at: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(context));
        return len <= memory.len and self.of.rawResize(memory, alignment, len, at);
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, at: usize) void {
        const self: *Counting = @ptrCast(@alignCast(context));
        self.of.rawFree(memory, alignment, at);
    }
};

/// The bytes that are asked for when `text` is read, and when its rules are filed.
const Bytes = struct { rules: usize, index: usize };

fn bytesFor(text: []const u8) !Bytes {
    var counting: Counting = .{ .of = testing.allocator };
    const a = counting.allocator();
    var tree: std.ArrayList(*rules.Rule) = .empty;
    defer {
        for (tree.items) |rule| rule.unref();
        tree.deinit(a);
    }
    _ = try rules.readSheet(.{ .parse = .{ .allocator = a } }, text, .borrowed, &tree, null);
    const read = counting.bytes;
    const contents = try Contents.compile(a, tree.items, .{});
    defer contents.destroy();
    try contents.fileAll();
    return .{ .rules = read, .index = counting.bytes - read };
}

test "the lists by which a sheet's rules are found are made in their size" {
    var text: std.Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    const count = 4000;
    for (0..count) |i| try text.writer.print(".name-{d} .part-{d}{{margin:{d}px 0 0;color:rgb({d},0,0)}}\n", .{ i, i % 900, i % 40, i % 200 });
    const bytes = try bytesFor(text.written());
    // (A record of 96 bytes and an address for each. It was 404 bytes a rule.)
    if (bytes.index > 200 * count) std.debug.print("{d} bytes for the lists of {d} rules\n", .{ bytes.index, count });
    try testing.expect(bytes.index <= 200 * count);
}

test "a sheet whose @media rules say one of a few queries has each of them once" {
    var text: std.Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    const count = 1000;
    for (0..count) |i| try text.writer.print("@media (min-width:{d}px){{.wide-{d}{{margin:{d}px 0 0}}}}\n", .{ 480 + 160 * (i % 6), i, i % 40 });
    const bytes = try bytesFor(text.written());
    // (Of an @media rule with one rule in it: 3,321 it was.)
    if (bytes.rules > 1200 * count) std.debug.print("{d} bytes for {d} @media rules\n", .{ bytes.rules, count });
    try testing.expect(bytes.rules <= 1200 * count);
}

fn listOfItsOwn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>@media (min-width: 1px) { #a { z-index: 1 } } @media (min-width: 1px) { #b { z-index: 2 } } @media (min-width: 1px) { #c { z-index: 3 } } @media print { #a { z-index: 4 } }</style>'; " ++
        "document.body.innerHTML = '<p id=a></p><p id=b></p><p id=c></p>'; const rules = document.styleSheets[0].cssRules; " ++
        "const is = (want, when) => { const got = [a, b, c].map((e) => getComputedStyle(e).zIndex).join() + ' ' + [...rules].map((r) => r.media.mediaText).join(', '); if (got !== want) throw new Error(when + ': ' + got); }; " ++
        "const one = '(min-width: 1px)'; is(`1,2,3 ${one}, ${one}, ${one}, print`, 'at first'); " ++
        "rules[1].media.mediaText = 'print'; is(`1,auto,3 ${one}, print, ${one}, print`, 'one is written to'); rules[3].media.appendMedium(one); is(`4,auto,3 ${one}, print, ${one}, print, ${one}`, 'another gets one more'); " ++
        "document.styleSheets[0].deleteRule(0); is(`4,auto,3 print, ${one}, print, ${one}`, 'the first goes'); document.querySelector('style').remove(); if (getComputedStyle(c).zIndex !== 'auto') throw new Error('without the sheet');");
}

test "a script that writes to the media of one rule leaves the others of the sheet as they were" {
    try helpers.onFreshThread(listOfItsOwn);
}
